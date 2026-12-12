import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:searchlight/searchlight.dart';

import 'e5_model.dart';

/// Reads the stored text of [pages] of one book, keyed by page number.
/// Pages without stored text are left out.
///
/// For a `PdfPageIndex` from searchlight_pdf:
/// `(pages) => pdfIndex.readPages(bookId, pages)`.
typedef PageBatchReader = Map<int, String> Function(List<int> pages);

/// How far a book's vectors are.
final class SemanticProgress {
  /// Creates a progress report.
  const SemanticProgress({
    required this.bookId,
    required this.pagesDone,
    required this.pageCount,
    required this.complete,
  });

  /// The book, which is also its group in the [VectorCollection].
  final String bookId;

  /// Pages in committed batches.
  final int pagesDone;

  /// Pages the book has to embed.
  final int pageCount;

  /// Whether every batch is committed and the group is finished.
  final bool complete;
}

/// Adds one vector per page to a [VectorCollection], one book at a time, in
/// batches of [batchSize] pages.
///
/// Each book is a group named by its id. Each batch is committed as one
/// [VectorCollection.putBatch], including a batch with no text, and the
/// group is finished once every batch is in. A run that stops early resumes
/// from the committed batches, so a crash or a cancel loses at most the
/// batch in progress.
///
/// Open [vectors] with [spec] for the runtime the embedder reports. A
/// collection written with another spec opens empty with
/// [VectorCollection.needsRebuild] set: index every book again, then call
/// [VectorCollection.finishRebuild]. Until a book is complete again, search
/// it with text alone.
final class SemanticPageIndex {
  /// Writes to [vectors] the vectors [embed] returns for page text, such as
  /// [EmbedWorker.passage].
  SemanticPageIndex(this.vectors, this.embed);

  /// Pages per batch. Fixed, so a resumed run maps each committed batch to
  /// the same pages.
  static const batchSize = 32;

  /// The spec of vectors from [E5Model]'s files run on ONNX Runtime
  /// [runtime] (see [EmbedWorker.runtime]): the first 512 tokens of each
  /// page, int8. It names [E5Model.sourceModelSha256], so vectors written
  /// with 0.1.0's single model file stay valid.
  static VectorSpec spec(String runtime) => VectorSpec(
    model: 'multilingual-e5-small',
    modelSha256: E5Model.sourceModelSha256,
    tokenizerSha256: E5Model.tokenizerSha256,
    runtime: runtime,
    dims: E5Model.dims,
    windows: 'first512',
  );

  /// Where the vectors go.
  final VectorCollection vectors;

  /// Turns one page's text into its vector.
  final Future<Float32List> Function(String text) embed;

  Completer<void>? _paused;

  /// Holds every running [index] after the page it is embedding.
  void pause() => _paused ??= Completer<void>();

  /// Lets indexing continue after [pause].
  void resume() {
    _paused?.complete();
    _paused = null;
  }

  /// Embeds book [bookId]'s [pages] (ascending page numbers, as
  /// `PdfPageIndex.pages` returns them), reading their text through [read]
  /// one batch at a time and skipping committed batches. Emits progress
  /// after each batch and once more when the book is complete; a complete
  /// book is left as it is.
  ///
  /// Cancelling the subscription stops after the page being embedded and
  /// drops the batch in progress. An error from [embed], [read] or the
  /// collection ends the stream with that error; committed batches stay.
  Stream<SemanticProgress> index(
    String bookId,
    List<int> pages,
    PageBatchReader read,
  ) {
    final stop = Completer<void>();
    Future<void>? running;
    late final StreamController<SemanticProgress> out;
    out = StreamController(
      onListen: () => running = _index(
        bookId,
        pages,
        read,
        out,
        stop,
      ).catchError(out.addError).whenComplete(() => unawaited(out.close())),
      onCancel: () {
        if (!stop.isCompleted) stop.complete();
        return running;
      },
    );
    return out.stream;
  }

  Future<void> _index(
    String bookId,
    List<int> pages,
    PageBatchReader read,
    StreamController<SemanticProgress> out,
    Completer<void> stop,
  ) async {
    SemanticProgress progress() {
      final group = vectors.groups[bookId];
      final complete = group?.complete ?? false;
      return SemanticProgress(
        bookId: bookId,
        pagesDone: complete
            ? pages.length
            : (group?.batches ?? const <int>[]).fold(
                0,
                (n, b) => n + _batch(pages, b).length,
              ),
        pageCount: pages.length,
        complete: complete,
      );
    }

    // An empty book still commits batch 0, so it can be finished.
    final batchCount = math.max(1, (pages.length + batchSize - 1) ~/ batchSize);
    // A write can find an earlier batch damaged and drop it, which leaves
    // the group unfinished; the next pass embeds it again.
    for (var pass = 1; ; pass++) {
      final group = vectors.groups[bookId];
      if (group != null && group.complete) {
        out.add(progress());
        return;
      }
      final committed = {...?group?.batches};
      for (var batch = 0; batch < batchCount; batch++) {
        if (committed.contains(batch)) continue;
        final vectorsOfBatch = <PageVector>[];
        for (final MapEntry(key: page, value: text) in read(
          _batch(pages, batch),
        ).entries) {
          if (_paused case final paused?) {
            await Future.any([paused.future, stop.future]);
          }
          if (stop.isCompleted) return;
          vectorsOfBatch.add(PageVector(page, await embed(text)));
        }
        if (stop.isCompleted) return;
        vectors.putBatch(bookId, batch, vectorsOfBatch);
        out.add(progress());
      }
      vectors.finishGroup(bookId);
      if (vectors.groups[bookId]!.complete) {
        out.add(progress());
        return;
      }
      if (pass == 3) {
        throw StateError(
          'Could not complete $bookId: its batches kept being lost',
        );
      }
    }
  }

  static List<int> _batch(List<int> pages, int batch) => pages.sublist(
    math.min(batch * batchSize, pages.length),
    math.min((batch + 1) * batchSize, pages.length),
  );
}
