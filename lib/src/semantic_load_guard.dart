import 'dart:io';

/// Where the last model loads ended, read from the marker at start.
enum LoadGuardState {
  /// No load is unfinished; loading is allowed.
  clear,

  /// One load started and never reached its first embed: the process
  /// probably died. Load again only after the reader asks to retry.
  interrupted,

  /// Two loads in a row never reached their first embed. Treat the device
  /// as unsupported.
  blocked,
}

/// A marker file that outlives a process killed while the model loads.
///
/// Call [begin] before starting the embedder and [succeeded] after the
/// first page or query embeds, because memory peaks there and not when the
/// session is created. A marker still present at the next start means the
/// load died. The marker holds the number of loads in a row that never
/// succeeded.
final class SemanticLoadGuard {
  /// Reads the marker in [directory], which must exist.
  SemanticLoadGuard(String directory)
    : _file = File('$directory/$markerName'),
      _temp = File('$directory/$markerName.tmp') {
    _unfinished = _read();
  }

  /// The marker's file name.
  static const markerName = 'semantic_load.marker';

  final File _file;
  final File _temp;
  late int _unfinished;

  /// Loads in a row that started and never reached [succeeded], counting
  /// one that is running now.
  int get unfinishedLoads => _unfinished;

  /// What the marker says about the loads before this one.
  LoadGuardState get state => switch (_unfinished) {
    0 => LoadGuardState.clear,
    1 => LoadGuardState.interrupted,
    _ => LoadGuardState.blocked,
  };

  /// Records a load as started. Throws [StateError] when [state] is
  /// [LoadGuardState.blocked].
  void begin() {
    if (state == LoadGuardState.blocked) {
      throw StateError('two loads in a row did not finish');
    }
    _unfinished++;
    _temp.writeAsStringSync('$_unfinished', flush: true);
    _temp.renameSync(_file.path);
  }

  /// Records the first successful embed and removes the marker.
  void succeeded() {
    _unfinished = 0;
    if (_file.existsSync()) _file.deleteSync();
  }

  int _read() {
    if (!_file.existsSync()) return 0;
    // An unreadable marker still means a load died.
    try {
      return int.tryParse(_file.readAsStringSync().trim()) ?? 1;
    } on FileSystemException {
      return 1;
    }
  }
}
