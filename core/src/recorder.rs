//! Crash-safe recording journal and auto-pause.
//!
//! While recording, every sample is appended to a journal file as a framed record:
//! `[len: u32 LE][payload][crc32 of payload: u32 LE]`. If the app is killed, the phone
//! dies, or the last write is cut short, [`recover`] keeps every complete record, drops
//! the damaged tail, and reports how much was lost. Recording can then resume by
//! appending to the same file.
//!
//! The journal is plain (not encrypted): it is a short-lived working file in app-private
//! storage, deleted after the activity is saved to the encrypted store. See
//! docs/threat-model.md (stolen-device section) for the accepted risk window.

use crate::model::{Activity, Sport, TrackPoint};
use std::fs::{File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::Path;

/// Frames larger than this are treated as corruption, not data.
const MAX_FRAME: usize = 1 << 20;

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub enum Entry {
    /// Always the first record.
    Start {
        sport: Sport,
        start_ms: i64,
    },
    Point(TrackPoint),
    Pause {
        time_ms: i64,
    },
    Resume {
        time_ms: i64,
    },
    Lap {
        time_ms: i64,
    },
    /// The sport's number when it is past the launch eight, written right after Start (which
    /// stores those as Other, ADR 0026). Always the last variant, so older entries keep their
    /// numbers.
    SportCode {
        code: u16,
    },
    /// The strength workout so far (workout.rs stored form), written after every change; the
    /// last one is the workout. After SportCode, so older entries keep their numbers.
    Workout {
        data: Vec<u8>,
    },
}

#[derive(Debug, thiserror::Error)]
pub enum RecorderError {
    #[error("i/o error: {0}")]
    Io(#[from] io::Error),
    #[error("record too large")]
    TooLarge,
    #[error("journal has no start record")]
    NoStart,
}

fn frame(entry: &Entry) -> Result<Vec<u8>, RecorderError> {
    let payload = postcard::to_stdvec(entry).map_err(|_| RecorderError::TooLarge)?;
    if payload.len() > MAX_FRAME {
        return Err(RecorderError::TooLarge);
    }
    let mut out = Vec::with_capacity(payload.len() + 8);
    out.extend_from_slice(&(payload.len() as u32).to_le_bytes());
    out.extend_from_slice(&payload);
    out.extend_from_slice(&crc32fast::hash(&payload).to_le_bytes());
    Ok(out)
}

pub struct Journal {
    file: File,
    /// The bytes of whole frames written: where the next one goes.
    len: u64,
}

/// What a journal is written to: its file, or in a test one that fails part way.
trait Sink: Write + Seek {
    /// Drops everything after the first `len` bytes.
    fn cut(&mut self, len: u64) -> io::Result<()>;
}

impl Sink for File {
    fn cut(&mut self, len: u64) -> io::Result<()> {
        self.set_len(len)
    }
}

/// Writes one frame after the first `len` bytes: all of it or, when the write fails part way
/// (the phone's storage is full), none. Recovery stops at the first damaged frame, so half a
/// frame left in place would lose everything written after it once there is room again.
fn put_frame(to: &mut impl Sink, len: &mut u64, frame: &[u8]) -> io::Result<()> {
    to.seek(SeekFrom::Start(*len))?;
    if let Err(e) = to.write_all(frame).and_then(|()| to.flush()) {
        // Should cutting fail too, the next frame still starts at `len`, over the half one.
        let _ = to.cut(*len);
        return Err(e);
    }
    *len += frame.len() as u64;
    Ok(())
}

impl Journal {
    /// Starts a new journal (fails if the file already exists, so a crashed recording is
    /// never overwritten by accident).
    pub fn create(path: &Path, sport: Sport, start_ms: i64) -> Result<Self, RecorderError> {
        Self::create_with(path, |j| {
            j.append(&Entry::Start { sport, start_ms })?;
            if sport.needs_key() {
                j.append(&Entry::SportCode { code: sport.code() })?;
            }
            j.sync()
        })
    }

    /// Makes the file at `path`, which must not exist yet, and writes its first records. When
    /// that fails (the phone's storage is full) the file just made goes again: left behind it
    /// holds no recording to recover, and every later start would be refused because it exists.
    fn create_with(
        path: &Path,
        first: impl FnOnce(&mut Self) -> Result<(), RecorderError>,
    ) -> Result<Self, RecorderError> {
        let file = OpenOptions::new().write(true).create_new(true).open(path)?;
        let mut j = Self { file, len: 0 };
        if let Err(e) = first(&mut j) {
            drop(j);
            // The first error is the one to tell; if removing fails too, nothing more helps.
            let _ = std::fs::remove_file(path);
            return Err(e);
        }
        Ok(j)
    }

    /// Reopens an existing journal to continue recording. The damaged tail (if any) is
    /// cut off first, so new records are never written after garbage.
    pub fn resume(path: &Path) -> Result<(Self, Recovered), RecorderError> {
        let rec = recover(path)?;
        let file = OpenOptions::new().write(true).open(path)?;
        file.set_len(rec.valid_len)?;
        let len = rec.valid_len;
        Ok((Self { file, len }, rec))
    }

    /// Appends one record. The data reaches the operating system immediately (survives an
    /// app kill); call [`Journal::sync`] periodically to also survive a power loss.
    pub fn append(&mut self, entry: &Entry) -> Result<(), RecorderError> {
        let f = frame(entry)?;
        put_frame(&mut self.file, &mut self.len, &f)?;
        Ok(())
    }

    /// Forces data to disk.
    pub fn sync(&mut self) -> Result<(), RecorderError> {
        self.file.sync_data()?;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Recovered {
    pub sport: Sport,
    pub start_ms: i64,
    pub entries: Vec<Entry>,
    /// Length in bytes of the valid prefix of the file.
    pub valid_len: u64,
    /// Bytes after the valid prefix that were discarded (0 for a clean file).
    pub dropped_bytes: u64,
}

impl Recovered {
    /// The last workout written to the journal, if any.
    pub fn workout(&self) -> Option<crate::workout::WorkoutLog> {
        self.entries.iter().rev().find_map(|e| match e {
            Entry::Workout { data } => crate::workout::WorkoutLog::decode(data),
            _ => None,
        })
    }

    /// Builds an activity from the recovered samples.
    pub fn to_activity(&self, name: &str) -> Activity {
        let mut points: Vec<TrackPoint> = Vec::new();
        let mut after_break = false;
        for e in &self.entries {
            match e {
                Entry::Resume { .. } => after_break = true,
                Entry::Point(p) => {
                    let mut p = p.clone();
                    // The first sample after a pause or a crash-resume starts a new segment.
                    if after_break && !points.is_empty() {
                        p.new_segment = true;
                    }
                    after_break = false;
                    points.push(p);
                }
                _ => {}
            }
        }
        Activity {
            name: name.to_string(),
            sport: self.sport,
            points,
        }
    }

    pub fn lap_times_ms(&self) -> Vec<i64> {
        self.entries
            .iter()
            .filter_map(|e| match e {
                Entry::Lap { time_ms } => Some(*time_ms),
                _ => None,
            })
            .collect()
    }
}

/// Reads every complete, checksum-valid record from the start of the file and stops at
/// the first damaged or incomplete one.
pub fn recover(path: &Path) -> Result<Recovered, RecorderError> {
    let mut data = Vec::new();
    File::open(path)?.read_to_end(&mut data)?;
    recover_bytes(&data)
}

/// Same as [`recover`] but over bytes already in memory.
pub fn recover_bytes(data: &[u8]) -> Result<Recovered, RecorderError> {
    let mut pos = 0usize;
    let mut entries = Vec::new();
    while pos + 4 <= data.len() {
        let len =
            u32::from_le_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]]) as usize;
        if len == 0 || len > MAX_FRAME || pos + 4 + len + 4 > data.len() {
            break;
        }
        let payload = &data[pos + 4..pos + 4 + len];
        let crc_bytes = &data[pos + 4 + len..pos + 8 + len];
        let crc = u32::from_le_bytes([crc_bytes[0], crc_bytes[1], crc_bytes[2], crc_bytes[3]]);
        if crc != crc32fast::hash(payload) {
            break;
        }
        // A frame whose checksum is right but which this version cannot read was written by a
        // newer one: skip it, never treat it as damage (resuming truncates at the damage).
        if let Ok(e) = postcard::from_bytes::<Entry>(payload) {
            entries.push(e);
        }
        pos += 8 + len;
    }
    let (mut sport, start_ms) = match entries.first() {
        Some(Entry::Start { sport, start_ms }) => (*sport, *start_ms),
        _ => return Err(RecorderError::NoStart),
    };
    if let Some(Entry::SportCode { code }) = entries.get(1) {
        if sport == Sport::Other {
            sport = Sport::from_code(*code).unwrap_or(Sport::Other);
        }
    }
    Ok(Recovered {
        sport,
        start_ms,
        entries,
        valid_len: pos as u64,
        dropped_bytes: (data.len() - pos) as u64,
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MoveState {
    Moving,
    Paused,
}

/// Auto-pause: pauses after speed stays below `stop_speed_ms` for `hold_ms`, resumes as
/// soon as speed reaches `resume_speed_ms` (a higher value avoids flicker at the edge).
#[derive(Debug, Clone)]
pub struct AutoPause {
    stop_speed_ms: f64,
    resume_speed_ms: f64,
    hold_ms: i64,
    state: MoveState,
    slow_since_ms: Option<i64>,
}

impl AutoPause {
    pub fn new(stop_speed_ms: f64, resume_speed_ms: f64, hold_ms: i64) -> Self {
        Self {
            stop_speed_ms,
            resume_speed_ms,
            hold_ms,
            state: MoveState::Moving,
            slow_since_ms: None,
        }
    }

    /// Sensible defaults per sport, after 5 seconds: runners pause below 0.8 m/s, cyclists below
    /// 1.5 m/s. Walkers and hikers pause only below 0.5 m/s and resume from 0.7 m/s, because a
    /// steep climb is often slower than 1 m/s and must keep recording (metrics audit F03).
    pub fn for_sport(sport: Sport) -> Self {
        match sport {
            Sport::Ride => Self::new(1.5, 2.0, 5000),
            Sport::Walk | Sport::Hike => Self::new(0.5, 0.7, 5000),
            _ => Self::new(0.8, 1.2, 5000),
        }
    }

    pub fn state(&self) -> MoveState {
        self.state
    }

    /// True when [speed_ms] counts as standing still.
    pub fn is_still(&self, speed_ms: f64) -> bool {
        speed_ms < self.stop_speed_ms
    }

    /// Feeds the current speed. Returns the (possibly changed) state.
    pub fn update(&mut self, speed_ms: f64, time_ms: i64) -> MoveState {
        match self.state {
            MoveState::Moving => {
                if speed_ms < self.stop_speed_ms {
                    let since = *self.slow_since_ms.get_or_insert(time_ms);
                    if time_ms - since >= self.hold_ms {
                        self.state = MoveState::Paused;
                        self.slow_since_ms = None;
                    }
                } else {
                    self.slow_since_ms = None;
                }
            }
            MoveState::Paused => {
                if speed_ms >= self.resume_speed_ms {
                    self.state = MoveState::Moving;
                    self.slow_since_ms = None;
                }
            }
        }
        self.state
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp(name: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("waypoint-rec-{}-{}", std::process::id(), name));
        let _ = std::fs::remove_file(&d);
        d
    }

    fn point(i: i64) -> TrackPoint {
        let mut p = TrackPoint::new(1_767_254_400_000 + i * 1000, 47.0 + i as f64 * 1e-5, 8.0);
        p.hr_bpm = Some(140);
        p
    }

    fn write_journal(path: &Path, n: i64) {
        let mut j = Journal::create(path, Sport::Run, 1_767_254_400_000).unwrap();
        for i in 0..n {
            j.append(&Entry::Point(point(i))).unwrap();
        }
    }

    #[test]
    fn killed_recording_recovers_every_sample() {
        let path = tmp("kill");
        write_journal(&path, 500); // writer dropped without any "finish": simulates app kill
        let r = recover(&path).unwrap();
        assert_eq!(r.dropped_bytes, 0);
        let act = r.to_activity("Run");
        assert_eq!(act.points.len(), 500);
        assert_eq!(act.points[499], point(499));
        assert_eq!(act.sport, Sport::Run);
        std::fs::remove_file(path).unwrap();
    }

    /// The entry numbers are part of the file: they must never move.
    #[test]
    fn entry_numbers_are_fixed() {
        assert_eq!(
            postcard::to_stdvec(&Entry::Lap { time_ms: 0 }).unwrap()[0],
            4
        );
        assert_eq!(
            postcard::to_stdvec(&Entry::SportCode { code: 9 }).unwrap()[0],
            5
        );
    }

    /// A frame a newer version wrote (sound checksum, unknown entry) is skipped, not taken for
    /// damage, so resuming never cuts the recording short there.
    #[test]
    fn a_frame_from_a_newer_version_is_skipped() {
        let mut bytes = Vec::new();
        bytes.extend(
            frame(&Entry::Start {
                sport: Sport::Run,
                start_ms: 0,
            })
            .unwrap(),
        );
        let unknown = [42u8, 1, 2, 3];
        bytes.extend((unknown.len() as u32).to_le_bytes());
        bytes.extend(unknown);
        bytes.extend(crc32fast::hash(&unknown).to_le_bytes());
        bytes.extend(frame(&Entry::Point(point(1))).unwrap());
        let r = recover_bytes(&bytes).unwrap();
        assert_eq!(r.dropped_bytes, 0);
        assert_eq!(r.valid_len as usize, bytes.len());
        assert_eq!(r.to_activity("Run").points.len(), 1);
    }

    /// A recording of a sport past the launch eight comes back as that sport after a crash.
    #[test]
    fn a_new_sport_survives_a_crash() {
        let path = tmp("newsport");
        {
            let mut j = Journal::create(&path, Sport::Kayak, 1_767_254_400_000).unwrap();
            for i in 0..5 {
                j.append(&Entry::Point(point(i))).unwrap();
            }
        }
        let r = recover(&path).unwrap();
        assert_eq!(r.sport, Sport::Kayak);
        assert_eq!(r.to_activity("Paddle").sport, Sport::Kayak);
        assert_eq!(r.to_activity("Paddle").points.len(), 5);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn existing_journal_is_never_overwritten() {
        let path = tmp("noclobber");
        write_journal(&path, 3);
        assert!(Journal::create(&path, Sport::Ride, 0).is_err());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn truncation_at_every_length_recovers_a_clean_prefix() {
        let path = tmp("trunc-src");
        write_journal(&path, 40);
        let full = std::fs::read(&path).unwrap();
        let mut last_count = 0usize;
        for cut in 0..=full.len() {
            match recover_bytes(&full[..cut]) {
                Ok(r) => {
                    let n = r.to_activity("").points.len();
                    assert!(
                        n >= last_count,
                        "recovered count must never shrink as the file grows"
                    );
                    last_count = n;
                    assert_eq!(r.valid_len + r.dropped_bytes, cut as u64);
                }
                Err(RecorderError::NoStart) => assert!(cut < 20, "start record lost at cut {cut}"),
                Err(e) => panic!("unexpected error {e}"),
            }
        }
        assert_eq!(last_count, 40);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn corruption_stops_recovery_at_the_damaged_record() {
        let path = tmp("corrupt");
        write_journal(&path, 50);
        let mut bytes = std::fs::read(&path).unwrap();
        let mid = bytes.len() / 2;
        bytes[mid] ^= 0xFF;
        std::fs::write(&path, &bytes).unwrap();
        let r = recover(&path).unwrap();
        let n = r.to_activity("").points.len();
        assert!(n > 0 && n < 50, "got {n}");
        assert!(r.dropped_bytes > 0);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn resume_after_torn_write_appends_cleanly() {
        let path = tmp("resume");
        write_journal(&path, 10);
        // Tear the last record in half.
        let len = std::fs::metadata(&path).unwrap().len();
        let f = OpenOptions::new().write(true).open(&path).unwrap();
        f.set_len(len - 5).unwrap();
        drop(f);

        let (mut j, rec) = Journal::resume(&path).unwrap();
        assert_eq!(rec.to_activity("").points.len(), 9);
        assert!(rec.dropped_bytes > 0);
        j.append(&Entry::Pause { time_ms: 1 }).unwrap();
        j.append(&Entry::Resume { time_ms: 2 }).unwrap();
        j.append(&Entry::Lap { time_ms: 3 }).unwrap();
        j.append(&Entry::Point(point(100))).unwrap();
        drop(j);

        let r = recover(&path).unwrap();
        assert_eq!(r.dropped_bytes, 0, "no garbage left in the middle");
        assert_eq!(r.to_activity("").points.len(), 10);
        assert_eq!(r.lap_times_ms(), vec![3]);
        std::fs::remove_file(path).unwrap();
    }

    /// A file in memory whose next write stops after `room` bytes, as on a full phone, and
    /// which has room again afterwards.
    struct FillsUp {
        held: io::Cursor<Vec<u8>>,
        room: Option<usize>,
    }

    impl Write for FillsUp {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            match self.room {
                None => self.held.write(buf),
                Some(0) => {
                    self.room = None;
                    Err(io::Error::other("No space left on device"))
                }
                Some(n) => {
                    let took = n.min(buf.len());
                    self.room = Some(n - took);
                    self.held.write(&buf[..took])
                }
            }
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    impl Seek for FillsUp {
        fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
            self.held.seek(to)
        }
    }

    impl Sink for FillsUp {
        fn cut(&mut self, len: u64) -> io::Result<()> {
            self.held.get_mut().truncate(len as usize);
            Ok(())
        }
    }

    #[test]
    fn a_write_that_stops_half_way_leaves_nothing_behind() {
        let framed = |e: Entry| frame(&e).unwrap();
        let mut file = FillsUp {
            held: io::Cursor::new(Vec::new()),
            room: None,
        };
        let mut len = 0;
        let start = framed(Entry::Start {
            sport: Sport::Run,
            start_ms: 0,
        });
        put_frame(&mut file, &mut len, &start).unwrap();
        put_frame(&mut file, &mut len, &framed(Entry::Point(point(1)))).unwrap();
        file.room = Some(7);
        assert!(put_frame(&mut file, &mut len, &framed(Entry::Point(point(2)))).is_err());
        assert_eq!(file.held.get_ref().len() as u64, len, "the half frame goes");
        put_frame(&mut file, &mut len, &framed(Entry::Point(point(3)))).unwrap();
        let r = recover_bytes(file.held.get_ref()).unwrap();
        assert_eq!(r.dropped_bytes, 0);
        assert_eq!(r.to_activity("").points, vec![point(1), point(3)]);
    }

    #[test]
    fn a_start_that_cannot_be_written_leaves_no_file_to_block_the_next() {
        let path = tmp("full-start");
        // The disk fills while the first record goes out: part of it reaches the file.
        let failed = Journal::create_with(&path, |j| {
            j.file.write_all(&[9, 0, 0])?;
            Err(io::Error::from_raw_os_error(28).into())
        });
        let Err(e) = failed else {
            panic!("the start should fail");
        };
        assert!(e.to_string().contains("os error 28"), "{e}");
        assert!(!path.exists());
        drop(Journal::create(&path, Sport::Run, 0).unwrap());
        // A journal that was already there is never removed.
        assert!(Journal::create(&path, Sport::Run, 0).is_err());
        assert!(recover(&path).is_ok());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn missing_or_garbage_file_is_an_error_not_a_panic() {
        assert!(recover(&tmp("does-not-exist")).is_err());
        let p = tmp("garbage");
        std::fs::write(&p, b"this is not a journal at all").unwrap();
        assert!(recover(&p).is_err());
        std::fs::write(&p, [0xFF; 64]).unwrap();
        assert!(recover(&p).is_err());
        std::fs::remove_file(p).unwrap();
    }

    #[test]
    fn auto_pause_waits_then_pauses_and_resumes_with_hysteresis() {
        let mut a = AutoPause::new(0.8, 1.2, 5000);
        // Moving fine.
        assert_eq!(a.update(3.0, 0), MoveState::Moving);
        // Slow, but not for long enough yet.
        assert_eq!(a.update(0.2, 1000), MoveState::Moving);
        assert_eq!(a.update(0.2, 5999), MoveState::Moving);
        assert_eq!(a.update(0.2, 6000), MoveState::Paused);
        // Between stop and resume speeds: stays paused (no flicker).
        assert_eq!(a.update(1.0, 7000), MoveState::Paused);
        assert_eq!(a.update(1.3, 8000), MoveState::Moving);
    }

    #[test]
    fn brief_slowdown_resets_the_hold_timer() {
        let mut a = AutoPause::new(0.8, 1.2, 5000);
        a.update(0.1, 0);
        a.update(0.1, 4000);
        a.update(2.0, 4500); // speeds up again: timer must reset
        a.update(0.1, 5000);
        assert_eq!(
            a.update(0.1, 9000),
            MoveState::Moving,
            "only 4 s slow since reset"
        );
        assert_eq!(a.update(0.1, 10_000), MoveState::Paused);
    }
}
