import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';

/// Indexes a corpus with [SemanticPageIndex] and checks the vector top 5.
///
///     dart run tool/index_corpus.dart CORPUS PAGES VECTORS MODEL CHECK [OUT.json]
///
/// CORPUS holds `<book>.txt` files, pages split by form feeds (`pdftotext`
/// output). PAGES is a `PdfPageIndex.disk` directory; books missing from it
/// are indexed from CORPUS first. VECTORS is the vector directory, filled
/// book by book through `PdfPageIndex.readPages` and resumed when it already
/// holds batches. MODEL holds the `E5Model` files.
///
/// CHECK holds `questions.json` (searchlight's tool/searchbench/semantic
/// format) and reference vectors from `tool/embed/corpus_reference.py`:
/// `pages.f32` and `ids.txt` (one float32 row and `<book>:<page>` per
/// page) and `queries.f32` (each question's `question` and `keywords`
/// forms, in that order). The reference vectors go through a
/// `VectorCollection.memory` to give the expected top 5 per query. The report
/// counts the top-5 places that match, the pages per second, and the
/// process's resident memory after each book. It names books and pages,
/// never their text.
Future<void> main(List<String> args) async {
  final [corpus, pagesDir, vectorsDir, modelDir, checkDir, ...rest] = args;
  final books =
      Directory(corpus)
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.txt'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  final pdf = PdfPageIndex.disk(pagesDir);
  for (final file in books) {
    final id = file.uri.pathSegments.last.replaceFirst(RegExp(r'\.txt$'), '');
    if (pdf.bookIds.contains(id)) continue;
    await pdf.index(_TextSource(file), bookId: id).drain<void>();
  }

  if (!File('$checkDir/pages.f32').existsSync()) {
    final dump = File('$checkDir/pages.jsonl');
    final sink = dump.openWrite();
    for (final id in pdf.bookIds.toList()..sort()) {
      pdf.readPages(id, pdf.pages(id)).forEach((page, text) {
        sink.writeln(jsonEncode({'id': '$id:$page', 'text': text}));
      });
    }
    await sink.close();
    Process.runSync('chmod', ['600', dump.path]);
    stdout.writeln(
      'Wrote page text to ${dump.path}. Run tool/embed/corpus_reference.py '
      'on it, delete it, then run this again.',
    );
    return;
  }

  final worker = await EmbedWorker.start(E5Model(modelDir));
  final vectors = VectorCollection.open(
    vectorsDir,
    spec: SemanticPageIndex.spec(worker.runtime),
  );
  final indexer = SemanticPageIndex(vectors, worker.passage);
  final load1Start = _load1();
  final rssStart = ProcessInfo.currentRss;
  final perBook = <Map<String, Object>>[];
  final all = Stopwatch()..start();
  var embedded = 0;
  for (final id in pdf.bookIds.toList()..sort()) {
    final pages = pdf.pages(id);
    final before = vectors.groups[id]?.pages ?? 0;
    final watch = Stopwatch()..start();
    await indexer
        .index(id, pages, (batch) => pdf.readPages(id, batch))
        .drain<void>();
    final added = vectors.groups[id]!.pages - before;
    embedded += added;
    perBook.add({
      'book': id,
      'pages': pages.length,
      'embedded': added,
      'ms': watch.elapsedMilliseconds,
      'rssMb': ProcessInfo.currentRss ~/ (1 << 20),
    });
  }
  all.stop();

  final questions = (jsonDecode(
    File('$checkDir/questions.json').readAsStringSync(),
  ) as List).cast<Map<String, Object?>>();
  final expected = _expected(checkDir, vectors.spec);
  var matched = 0;
  final mismatches = <Map<String, Object>>[];
  var i = 0;
  for (final q in questions) {
    for (final form in ['question', 'keywords']) {
      final hits = vectors.search(
        await worker.query(q[form]! as String),
        limit: 5,
      );
      for (final (rank, hit) in hits.indexed) {
        final got = '${hit.group}:${hit.page}';
        if (got == expected[i][rank]) {
          matched++;
        } else {
          mismatches.add({
            'question': q['id']!,
            'form': form,
            'rank': rank + 1,
            'expected': expected[i][rank],
            'got': got,
          });
        }
      }
      i++;
    }
  }
  await worker.close();

  final rss = [for (final b in perBook) b['rssMb']! as int];
  final report = {
    'command': 'index-corpus',
    'date': DateTime.now().toUtc().toIso8601String(),
    'machine': {
      'os': Platform.operatingSystemVersion,
      'cores': Platform.numberOfProcessors,
      'dart': Platform.version,
    },
    'runtime': worker.runtime,
    'threads': 2,
    'load1': {'start': load1Start, 'end': _load1()},
    'books': perBook.length,
    'pages': vectors.groups.values.fold(0, (n, g) => n + g.pages),
    'embedded': embedded,
    'seconds': all.elapsedMilliseconds / 1000,
    'pagesPerSecond': embedded / (all.elapsedMilliseconds / 1000),
    'rssMb': {
      'start': rssStart ~/ (1 << 20),
      'afterFirstBook': rss.isEmpty ? 0 : rss.first,
      'min': rss.isEmpty ? 0 : rss.reduce((a, b) => a < b ? a : b),
      'max': rss.isEmpty ? 0 : rss.reduce((a, b) => a > b ? a : b),
      'last': rss.isEmpty ? 0 : rss.last,
    },
    'top5Matched': matched,
    'top5Places': i * 5,
    'mismatches': mismatches,
    'perBook': perBook,
  };
  final json = const JsonEncoder.withIndent('  ').convert(report);
  if (rest.isNotEmpty) File(rest.first).writeAsStringSync('$json\n');
  stdout.writeln(
    'matched $matched of ${i * 5}; $embedded pages in ${all.elapsed}',
  );
}

List<List<String>> _expected(String dir, VectorSpec spec) {
  List<Float32List> rows(String name) {
    final all = Float32List.sublistView(File('$dir/$name').readAsBytesSync());
    return [
      for (var i = 0; i < all.length; i += spec.dims)
        Float32List.sublistView(all, i, i + spec.dims),
    ];
  }

  final reference = VectorCollection.memory(spec: spec);
  final pages = rows('pages.f32');
  final byBook = <String, List<PageVector>>{};
  for (final (i, id) in File('$dir/ids.txt').readAsLinesSync().indexed) {
    final cut = id.lastIndexOf(':');
    (byBook[id.substring(0, cut)] ??= []).add(
      PageVector(int.parse(id.substring(cut + 1)), pages[i]),
    );
  }
  byBook.forEach(reference.replaceGroup);
  return [
    for (final q in rows('queries.f32'))
      [for (final h in reference.search(q, limit: 5)) '${h.group}:${h.page}'],
  ];
}

double? _load1() {
  final out = Process.runSync('sysctl', ['-n', 'vm.loadavg']).stdout;
  return double.tryParse(
    '$out'.trim().split(RegExp(r'\s+')).elementAtOrNull(1) ?? '',
  );
}

final class _TextSource implements PdfTextSource {
  _TextSource(File file) : _pages = file.readAsStringSync().split('\f');

  final List<String> _pages;

  @override
  int get pageCount => _pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async => _pages[pageNumber - 1];
}
