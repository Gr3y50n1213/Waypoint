# Design: the automatic check for explicit and violent photos (2026-11-16, for the owner)

The owner asked that explicit sexual and violent posts be caught automatically, without flagging
normal sports photos. Followers-only posts are encrypted, so the check runs on phones.

## What it does
- **Before posting:** the poster's phone checks each photo, each video's still and eight frames
  spread through each video. Above the threshold it says so and offers: post it marked
  sensitive, choose another photo, or cancel. A post marked sensitive is blurred for everyone
  ("Tap to show", already built). Sharing from the finish screen runs the same check.
- **When viewing:** each viewer's phone checks the pictures it opens (photos, map pictures and
  video stills alike, whatever the post calls them) and four frames of a video before it plays.
  Above the threshold the picture is blurred on that phone, whatever the poster's app did. A
  modified app can still try what weakens the model itself (filters, a photo of a screen); a
  file the check cannot read is blurred too.
- **Never alone:** the model's score never hides a post or gives a warning. Optionally a viewer's
  phone adds one small capped report signal (at most 1.0, ADR 0028), so members' reports still
  decide.
- Nothing leaves the phone: no photo, no score.

**Owner's decision (2026-11-16): violence only when posting or reporting.** The violence check
is heavier, so it never runs on every photo viewed:
- When someone posts, their phone checks each photo for nudity and then violence; either gives
  the same warning, naming what was found.
- When someone reports a post as "Sexual content" or "Danger or violence", their phone runs the
  matching check on the photos it already shows and sends only yes or no with the report. A
  yes from a member past the new-account week adds 0.5 to the post's score, all of them
  together at most 1.0 (`PHONE_EACH`, `PHONE_CAP` in server/src/moderation.rs). That is under
  the blur threshold of 1.5, so the check can never blur or hide anything alone; one trusted
  member's report with it reaches 1.5. It only ever helps blur: it never counts toward hiding
  (3.0) or on an appeal's second look (security check 2026-11-17, L1). The owner's report list shows what the check said.
  Never for child-safety reports: those stay with people.

**The violence model as built (2026-11-16).** CLIP B/32 image half, weights stored as 8-bit with
a scale per column (96 MB; answers within 0.03 of full precision on all 824 photos). The first
measurement above used a differently compressed copy whose answers were up to 0.35 off; at full
precision two photos pass 0.75: a 19th-century painting of a fight (0.88) and a 1930 beach
photo (0.77). The threshold is therefore **0.8**: one of 824 flagged (the painting); no modern
sports photo above 0.63 (artistic swimming), boxing 0.61. Smaller CLIP models were tried and
dropped (TinyCLIP 40M/32: 6 flagged at 0.75; 39M/16: 9). In Rust the answers match the PC
exactly (29 photos); 2.7 s per photo and 4 s to load on this PC's Celeron; it holds about 350
MB while loaded and is let go two minutes after its last use.

## What the check sees (safety review 2026-11-17, built on branch safety-fixes)
So that what is checked is what people see (docs/safety-bypass-review-2026-11-17.md):
- **Orientation:** the photo's orientation tag is applied before checking.
- **Borders, strips and collages:** flat one-colour borders are trimmed first; the middle the
  Feed card shows (its shape kept between 4:5 and 16:9) is checked as well when that crops a
  tenth or more; a picture more than twice as long as it is wide is also checked in three or four
  overlapping tiles along it. One "explicit" from any of these counts.
- **Transparency:** the posting app lays every photo over white before writing it, so posted
  photos have none. A hand-made file with transparency is checked over black and over white,
  and every post picture is drawn over a solid ground.
- **Animation:** the app shows only the first frame of an animated file, the one checked.
- **Files that cannot be checked:** a file the check cannot read (damaged, an unusual format,
  out of memory) is shown blurred with "Tap to show", and checked again next time. Only a model
  that cannot load on a phone lets pictures show as before.
- **Videos:** eight frames when posting, four before one plays (in the Feed and full screen).
- **Cost:** a usual photo is still one check. A transparent or oddly shaped picture takes up to
  twelve; a video four (viewing) or eight (posting, with the violence check as well). To be
  measured on the Tab A7 Lite; the log keeps only the time taken.

## The models (measured on this PC, 2026-11-16)
- **Sexual content: NudeNet 320n** (12 MB ONNX, 320 px; the package says MIT, the repository
  says AGPL-3.0, both fine for Waypoint). It finds body parts as exposed or covered, so
  swimwear, sports bras and shirtless runners are "covered" or not counted. Rule: blur when a
  genital or anus is found exposed with confidence 0.6 or more, or a female breast or buttocks
  with 0.7 or more (raised after the second test set below).
- **Violence and gore: CLIP ViT-B/32** (MIT; 89 MB quantized image half, 224 px; the text half
  stays on this PC: the descriptions are turned into numbers once and shipped as constants). It
  compares the photo with descriptions of graphic content and of normal sport (including scraped
  knees, road rash, red kit, colour runs, mud). Rule: blur when the graphic descriptions take
  0.75 or more of the match.

## False flags on normal sports photos
582 freely licensed Wikimedia Commons photos: 357 from older and general sport categories, 225
modern (parkrun, CrossFit, Ironman, Spartan and obstacle races, surfing, marathons, swimmers,
bodybuilders, beach volleyball).
- Sexual rule: 0.3 to 0.5 flagged one photo (a bodybuilder, 0.59); 0.6 and up flagged none.
- Violence rule: 0.5 flagged 7 (1.2%; mud, surf, old black-and-white group photos); 0.7 and up
  flagged none.
- At the chosen thresholds (0.6 and 0.75): **0 of 582 flagged**.

Second set (2026-11-16, after the build): 242 more, chosen for women's sport and darker skin
tones (basketball, rugby, boxing, netball, water polo, artistic swimming, beach handball,
sprinters, Kenyan and Ethiopian distance runners, cricket, female bodybuilders).
- At 0.6, two false flags: a male artistic swimmer's bare chest read as a female breast (0.62)
  and a bodybuilder's posing suit read as bare buttocks (0.61). Neither genitals nor anus were
  ever found on any of the 824 photos.
- So breasts and buttocks now need 0.7; genitals and anus stay at 0.6. With that: **0 of 824
  flagged**. The cost: a topless photo the model is only 0.6 to 0.7 sure of is not blurred
  (members' reports still catch it).

## What is not known yet, said plainly
- **How much it catches.** No explicit or gory images were downloaded to measure it; published
  results for NudeNet are few, and zero-shot gore checks are known to be weak. Expect it to
  catch clear nudity well and graphic gore only sometimes. Member reports remain the backstop.
- Small faces and distant figures: the 320 px detector sees little in wide shots, which helps
  with false flags but means a small explicit detail in a wide photo can be missed.
- Bias: studies find such models flag women and lighter skin more; the test set should be
  widened (more women's sport, more skin tones) before launch.
- Size and speed: about 100 MB of models in the app and an estimated half second per photo on
  the Tab A7 Lite; to be measured on the phone. A smaller gore model can replace CLIP later.
- Running from Rust: NudeNet should run with tract (pure Rust); CLIP's transformer may need
  ONNX Runtime; to be tried first.
- Known child-abuse images cannot be matched by hash without databases only approved
  organisations get; that stays with reports and the owner.

## To build, once approved
1. The core runs both models (Rust); a test checks the shipped models give the same scores as
   here on the test photos.
2. The post screen: the warning (mock-up, canvas "Waypoint community safety", board 6), and
   posts carry "marked sensitive by the poster".
3. The viewer's check before showing a photo, cached per photo, with the blur already built.
4. Settings: the existing "Posts marked sensitive" choice applies to these too.
5. Measure on the Tab A7 Lite: time per photo, memory, app size.
