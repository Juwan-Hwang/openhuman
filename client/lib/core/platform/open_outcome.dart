/// What happened when a file was handed to the system to open.
library;

enum OpenOutcome {
  /// An app took it.
  opened,

  /// Nothing on this device opens this kind of file.
  noApp,

  /// Handing it over failed for some other reason.
  failed,
}
