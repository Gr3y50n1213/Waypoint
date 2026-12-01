// What leaves the app as a file or a picture, and what can be done with it. Plain data: the
// share sheet (design/wp_share_sheet.dart) and the Backend both use it.

/// The kind of thing being handed out; it decides which sheet rows apply.
enum ShareKind {
  gpx,
  tcx,
  fit,
  picture;

  /// A short name for titles: "GPX file", "picture".
  String get noun => switch (this) {
    ShareKind.gpx => 'GPX file',
    ShareKind.tcx => 'TCX file',
    ShareKind.fit => 'FIT file',
    ShareKind.picture => 'picture',
  };

  static ShareKind forFormat(String format) => switch (format) {
    'tcx' => ShareKind.tcx,
    'fit' => ShareKind.fit,
    _ => ShareKind.gpx,
  };
}

/// One thing the sheet can do with a prepared file.
enum ShareAction {
  /// The Android chooser.
  share,

  /// The system "save as" picker (any folder, SD card, Drive or USB).
  save,

  /// The clipboard: a picture, the text of a GPX or TCX, or a FIT as a file.
  copy,

  /// Hand it to one chosen app.
  open,

  /// Pictures only: the Photos library, in a Waypoint album.
  photos,
}

/// How a delivery ended.
enum ShareOutcome {
  /// The chooser or the other app was opened.
  started,

  /// Written where the person chose.
  saved,

  /// Added to the Photos library.
  savedToPhotos,

  /// Copied as a picture.
  copiedPicture,

  /// Copied as text.
  copiedText,

  /// Copied as a file (a FIT, or a track too long for text).
  copiedFile,

  /// The person closed the save picker.
  cancelled;

  static ShareOutcome parse(String? s) => switch (s) {
    'saved' => ShareOutcome.saved,
    'photos' => ShareOutcome.savedToPhotos,
    'picture' => ShareOutcome.copiedPicture,
    'text' => ShareOutcome.copiedText,
    'file' => ShareOutcome.copiedFile,
    'cancelled' => ShareOutcome.cancelled,
    _ => ShareOutcome.started,
  };
}

/// A file prepared in the app's temporary exports folder. Only its bare [name] is kept: the
/// phone side resolves it inside that folder and refuses anything else.
class ShareFile {
  const ShareFile(this.name);
  final String name;

  @override
  String toString() => 'ShareFile($name)';
}
