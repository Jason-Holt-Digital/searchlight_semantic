/// The order books get vectors in, so what the reader is looking at is
/// ready first: the open book, then its Set, then recently opened books,
/// then the rest.
///
/// Holds only books whose vectors are not complete. Index [next], [remove]
/// it once its vectors are complete, and when [next] changes while a book
/// is running, cancel that book's `SemanticPageIndex.index` stream (it
/// keeps its committed batches) and start the new one.
final class IndexingQueue {
  final _books = <String>{};

  /// The books in the order they will be indexed.
  List<String> get books => List.unmodifiable(_books);

  /// The book to index now, or null when none is left.
  String? get next => _books.firstOrNull;

  /// Replaces the order with [open], then [set] (the open book's Set),
  /// then [recent] (most recently opened first), then [rest]. A book listed
  /// twice keeps its first place.
  void order({
    String? open,
    Iterable<String> set = const [],
    Iterable<String> recent = const [],
    Iterable<String> rest = const [],
  }) {
    _books
      ..clear()
      ..addAll([?open, ...set, ...recent, ...rest]);
  }

  /// Moves [books] to the front, in their order, for example a Set the
  /// reader searched before its vectors were complete. Books not queued
  /// are added.
  void bump(Iterable<String> books) {
    final rest = _books.difference(books.toSet());
    _books
      ..clear()
      ..addAll(books)
      ..addAll(rest);
  }

  /// Takes [book] out, for example once its vectors are complete or it was
  /// deleted.
  void remove(String book) => _books.remove(book);
}
