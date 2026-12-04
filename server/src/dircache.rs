//! The directories of a map archive held in memory, up to a size. The library's own cache keeps
//! every one it ever read, and anyone may ask for tiles anywhere in the world.

use crate::lock;
use pmtiles::{DirEntry, Directory, DirectoryCache, PmtResult, TileId};
use std::collections::HashMap;
use std::future::Future;
use std::sync::Mutex;

/// What a kept directory costs beside its entries.
const OVERHEAD: usize = 128;

pub(crate) struct Directories {
    /// Directories by where they start, and the bytes they take.
    kept: Mutex<(HashMap<u64, Directory>, usize)>,
    room: usize,
}

impl Directories {
    /// A cache of at most about `room` bytes.
    pub(crate) fn new(room: usize) -> Self {
        Directories {
            kept: Mutex::new((HashMap::new(), 0)),
            room,
        }
    }

    fn keep(&self, offset: u64, directory: Directory) {
        let size = directory.get_approx_byte_size() + OVERHEAD;
        if size > self.room {
            return;
        }
        let mut kept = lock(&self.kept);
        // Full: start again. What is in use is read again at once.
        if kept.1 + size > self.room {
            *kept = (HashMap::new(), 0);
        }
        if kept.0.insert(offset, directory).is_none() {
            kept.1 += size;
        }
    }
}

impl DirectoryCache for Directories {
    async fn get_dir_entry_or_insert(
        &self,
        offset: u64,
        tile_id: TileId,
        fetcher: impl Future<Output = PmtResult<Directory>> + Send,
    ) -> PmtResult<Option<DirEntry>> {
        let held = lock(&self.kept)
            .0
            .get(&offset)
            .map(|d| d.find_tile_id(tile_id).copied());
        if let Some(entry) = held {
            return Ok(entry);
        }
        let directory = fetcher.await?;
        let entry = directory.find_tile_id(tile_id).copied();
        self.keep(offset, directory);
        Ok(entry)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_kept_stays_within_its_room() {
        let cache = Directories::new(10 * OVERHEAD);
        for offset in 0..1_000 {
            cache.keep(offset, Directory::default());
            cache.keep(offset, Directory::default());
            let kept = lock(&cache.kept);
            assert!(kept.1 <= 10 * OVERHEAD && kept.0.len() <= 10);
        }
        let none = Directories::new(0);
        none.keep(1, Directory::default());
        assert!(lock(&none.kept).0.is_empty());
    }
}
