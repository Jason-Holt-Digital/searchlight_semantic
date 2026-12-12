import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:test/test.dart';

// A stand-in for the model: a unit vector seeded by the text.
Future<Float32List> fakeEmbed(String text) async {
  final random = math.Random(text.hashCode);
  final v = Float32List(384);
  var norm = 0.0;
  for (var i = 0; i < v.length; i++) {
    v[i] = random.nextDouble() * 2 - 1;
    norm += v[i] * v[i];
  }
  norm = math.sqrt(norm);
  for (var i = 0; i < v.length; i++) {
    v[i] /= norm;
  }
  return v;
}

// Pages 1..count with text, except every tenth, which has none stored.
final book = {
  for (var p = 1; p <= 100; p++)
    if (p % 10 != 0) p: 'page $p of the book',
};
final pages = book.keys.toList();
Map<int, String> read(List<int> wanted) => {
  for (final p in wanted) p: ?book[p],
};

// Every page's search result for a fixed set of queries.
Future<List<String>> snapshot(VectorCollection vectors) async => [
  for (var q = 0; q < 5; q++)
    for (final hit in vectors.search(await fakeEmbed('query $q'), limit: 200))
      '${hit.group}:${hit.page}:${hit.score}',
];

void main() {
  late Directory tmp;
  final spec = SemanticPageIndex.spec('test-runtime');

  setUp(() => tmp = Directory.systemTemp.createTempSync('semantic_index'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('indexes every stored page in 32-page batches and finishes', () async {
    final vectors = VectorCollection.open(tmp.path, spec: spec);
    final progress = await SemanticPageIndex(
      vectors,
      fakeEmbed,
    ).index('book', pages, read).toList();

    expect(progress.map((p) => p.pagesDone), [32, 64, 90, 90]);
    expect(progress.last.complete, isTrue);
    expect(progress.last.pageCount, 90);
    final group = vectors.groups['book']!;
    expect(group.complete, isTrue);
    expect(group.pages, 90);
    final own = vectors.search(await fakeEmbed('page 57 of the book'));
    expect(own.first.page, 57);
    expect(own.first.score, closeTo(1, 0.01));
  });

  test('an interrupted run resumes to the same vectors', () async {
    final whole = VectorCollection.open('${tmp.path}/whole', spec: spec);
    await SemanticPageIndex(
      whole,
      fakeEmbed,
    ).index('book', pages, read).drain<void>();

    final dir = '${tmp.path}/resumed';
    var calls = 0;
    final cut = Completer<void>();
    Future<Float32List> countingEmbed(String text) {
      if (++calls == 40 && !cut.isCompleted) cut.complete();
      return fakeEmbed(text);
    }

    final first = SemanticPageIndex(
      VectorCollection.open(dir, spec: spec),
      countingEmbed,
    ).index('book', pages, read).listen(null);
    await cut.future;
    await first.cancel();
    // Batch 0 is committed; batch 1 was in progress and is dropped.
    final reopened = VectorCollection.open(dir, spec: spec);
    expect(reopened.groups['book']!.batches, [0]);
    expect(calls, lessThanOrEqualTo(41));

    calls = 0;
    final progress = await SemanticPageIndex(
      reopened,
      countingEmbed,
    ).index('book', pages, read).toList();
    expect(calls, 90 - 32);
    expect(progress.last.complete, isTrue);
    expect(
      await snapshot(VectorCollection.open(dir, spec: spec)),
      await snapshot(whole),
    );
  });

  test('pause stops after the page being embedded', () async {
    final vectors = VectorCollection.memory(spec: spec);
    var calls = 0;
    final started = StreamController<int>();
    final release = <Completer<void>>[];
    Future<Float32List> slowEmbed(String text) async {
      calls++;
      final gate = Completer<void>();
      release.add(gate);
      started.add(calls);
      await gate.future;
      return fakeEmbed(text);
    }

    final indexer = SemanticPageIndex(vectors, slowEmbed);
    final done = indexer.index('book', pages, read).toList();
    final starts = StreamIterator(started.stream);
    for (var i = 0; i < 3; i++) {
      await starts.moveNext();
      if (i < 2) release.last.complete();
    }
    // Page 3 is being embedded when the pause comes.
    indexer.pause();
    release.last.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(calls, 3);

    indexer.resume();
    unawaited(() async {
      while (await starts.moveNext()) {
        release.last.complete();
      }
    }());
    final progress = await done;
    expect(progress.last.complete, isTrue);
    expect(calls, 90);
    await started.close();
  });

  test('cancel while paused ends the run', () async {
    final vectors = VectorCollection.memory(spec: spec);
    final indexer = SemanticPageIndex(vectors, fakeEmbed)..pause();
    final subscription = indexer.index('book', pages, read).listen(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await subscription.cancel();
    expect(vectors.groups, isEmpty);
  });

  test('vectors written by 0.1.0 stay valid after the model split', () async {
    // The spec 0.1.0 wrote for one runtime, from its single model file.
    const written = VectorSpec(
      model: 'multilingual-e5-small',
      modelSha256:
          'f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193',
      tokenizerSha256:
          'f506f58211e106df29344ebb12ac760c962e03cacb60bd8a44d51b90b3952600',
      runtime: 'test-runtime',
      dims: 384,
      windows: 'first512',
    );
    await SemanticPageIndex(
      VectorCollection.open(tmp.path, spec: written),
      fakeEmbed,
    ).index('book', pages, read).drain<void>();

    final reopened = VectorCollection.open(tmp.path, spec: spec);
    expect(reopened.needsRebuild, isFalse);
    expect(reopened.groups['book']!.complete, isTrue);
    expect(reopened.groups['book']!.pages, 90);
  });

  test('a spec change starts the book over', () async {
    var vectors = VectorCollection.open(tmp.path, spec: spec);
    await SemanticPageIndex(
      vectors,
      fakeEmbed,
    ).index('book', pages, read).drain<void>();

    final other = SemanticPageIndex.spec('another-runtime');
    vectors = VectorCollection.open(tmp.path, spec: other);
    expect(vectors.groups, isEmpty);
    expect(vectors.needsRebuild, isTrue);

    var calls = 0;
    final progress = await SemanticPageIndex(vectors, (text) {
      calls++;
      return fakeEmbed(text);
    }).index('book', pages, read).toList();
    expect(calls, 90);
    expect(progress.last.complete, isTrue);
    expect(vectors.needsRebuild, isTrue);
    vectors.finishRebuild();
    expect(vectors.needsRebuild, isFalse);
    expect(VectorCollection.open(tmp.path, spec: other).needsRebuild, isFalse);
  });

  test('a complete book is left as it is', () async {
    final vectors = VectorCollection.memory(spec: spec);
    await SemanticPageIndex(
      vectors,
      fakeEmbed,
    ).index('book', pages, read).drain<void>();
    var calls = 0;
    final progress = await SemanticPageIndex(vectors, (text) {
      calls++;
      return fakeEmbed(text);
    }).index('book', pages, read).toList();
    expect(calls, 0);
    expect(progress, hasLength(1));
    expect(progress.single.complete, isTrue);
    expect(progress.single.pagesDone, 90);
  });

  test('a book without stored pages finishes empty', () async {
    final vectors = VectorCollection.memory(spec: spec);
    final progress = await SemanticPageIndex(
      vectors,
      fakeEmbed,
    ).index('empty', const [], read).toList();
    expect(progress.last.complete, isTrue);
    expect(vectors.groups['empty']!.complete, isTrue);
    expect(vectors.groups['empty']!.pages, 0);
  });

  test(
    'an embed failure ends the stream and keeps committed batches',
    () async {
      final vectors = VectorCollection.memory(spec: spec);
      var calls = 0;
      final stream = SemanticPageIndex(vectors, (text) {
        if (++calls == 40) {
          throw const EmbedException(EmbedFailure.workerExited, 'gone');
        }
        return fakeEmbed(text);
      }).index('book', pages, read);
      await expectLater(
        stream,
        emitsInOrder([
          isA<SemanticProgress>().having((p) => p.pagesDone, 'pagesDone', 32),
          emitsError(isA<EmbedException>()),
          emitsDone,
        ]),
      );
      expect(vectors.groups['book']!.batches, [0]);
    },
  );
}
