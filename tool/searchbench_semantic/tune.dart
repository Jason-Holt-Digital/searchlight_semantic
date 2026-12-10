import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';

/// Tunes and accepts `HybridMerge` (SEM-6 in searchlight's semantic search
/// plan) against the private library.
///
///     dart run tool/searchbench_semantic/tune.dart COMMAND PAGES VECTORS MODEL EVAL OUT
///
/// PAGES is a `PdfPageIndex.disk` directory and VECTORS its vectors, from
/// `tool/index_corpus.dart`; MODEL holds the `E5Model` files; EVAL is
/// searchlight's `tool/searchbench/semantic` folder; OUT is a private
/// folder outside git for page text and blind pools.
///
/// Commands, in order:
///
/// - `pool`: every page that text search or any of the 40 settings puts in
///   a top 5, for the 20 tuning questions in all four forms, that
///   `judgments.json` does not already mark relevant. Writes them shuffled,
///   with no hint of which ranking found them, to OUT/pool.jsonl (question
///   and page text, for the judge) and OUT/pool-key.json.
/// - `score`: grades every setting with `judgments.json` plus the blind
///   verdicts in `judged.json` next to this file, picks the winner, and
///   writes `results/tune.json`.
/// - `heldout-pool`: the same pool for the held-out and no-answer questions
///   under the winner (or `protectTop = 5` when given `--fallback`).
/// - `heldout`: grades the winner on the held-out questions and counts
///   no-answer questions with a vector-only page in the top 5; writes
///   `results/heldout.json`.
/// - `perf`: times query embedding plus hybrid search for the 40 English
///   rows over 5 rounds; writes `results/perf.json`.
Future<void> main(List<String> args) async {
  final [command, pagesDir, vectorsDir, modelDir, evalDir, outDir, ...flags] =
      args;
  final bench = await _Bench.open(pagesDir, vectorsDir, modelDir, evalDir);
  try {
    switch (command) {
      case 'pool':
        await bench.pool(outDir, bench.tuningRows(), settings);
      case 'score':
        await bench.score();
      case 'heldout-pool':
        await bench.pool(outDir, bench.heldoutRows(), [bench.chosen(flags)]);
      case 'heldout':
        await bench.heldout(bench.chosen(flags));
      case 'perf':
        await bench.perf(bench.chosen(flags));
      case 'dump':
        await bench.dump(outDir);
      default:
        throw ArgumentError('unknown command $command');
    }
  } finally {
    await bench.close();
  }
}

/// The 40 settings: k 60, vectorWeight 0.5 or 1, protectTop 0, 1, 3 or 5,
/// and five floors.
final settings = [
  for (final w in [0.5, 1.0])
    for (final p in [0, 1, 3, 5])
      for (final m in margins)
        HybridMerge(vectorWeight: w, protectTop: p, minMargin: m),
];

/// The floors: none, then how far a vector hit must beat the median of the
/// query's top 50 scores.
const margins = [double.negativeInfinity, 0.0, 0.01, 0.02, 0.03];

String describe(HybridMerge m) =>
    'w${m.vectorWeight}-p${m.protectTop}-m${m.minMargin.isFinite ? m.minMargin : 'none'}';

/// One question in one form.
typedef Row = ({int id, String form, String text, String expect});

final _here = File.fromUri(Platform.script).parent.path;

final class _Bench {
  _Bench._(this.pdf, this.vectors, this.worker, this.evalDir);

  static Future<_Bench> open(
    String pagesDir,
    String vectorsDir,
    String modelDir,
    String evalDir,
  ) async {
    final pdf = PdfPageIndex.disk(pagesDir);
    final worker = await EmbedWorker.start(E5Model(modelDir));
    final vectors = VectorCollection.open(
      vectorsDir,
      spec: SemanticPageIndex.spec(worker.runtime),
    );
    final missing = [
      for (final book in pdf.bookIds)
        if (vectors.groups[book]?.complete != true) book,
    ];
    if (pdf.bookIds.isEmpty || vectors.needsRebuild || missing.isNotEmpty) {
      await worker.close();
      throw StateError(
        '$vectorsDir does not hold complete vectors for every book in '
        '$pagesDir; missing: ${missing.take(5).join(', ')}',
      );
    }
    return _Bench._(pdf, vectors, worker, evalDir);
  }

  final PdfPageIndex pdf;
  final VectorCollection vectors;
  final EmbedWorker worker;
  final String evalDir;
  late final index = SearchIndex([pdf.retriever, Retriever.vectors(vectors)]);
  final _vectorOf = <String, Float32List>{};

  Future<void> close() => worker.close();

  Object? _json(String path) => jsonDecode(File(path).readAsStringSync());

  List<Row> tuningRows() => [
    for (final q
        in (_json('$evalDir/questions.json')! as List)
            .cast<Map<String, Object?>>())
      for (final form in ['question', 'keywords', 'de', 'es'])
        (
          id: q['id']! as int,
          form: form,
          text: q[form]! as String,
          expect: q['expect']! as String,
        ),
  ];

  List<Row> heldoutRows() {
    final json = _json('$evalDir/heldout.json')! as Map<String, Object?>;
    return [
      for (final q in (json['heldOut']! as List).cast<Map<String, Object?>>())
        (
          id: q['id']! as int,
          form: q['lang']! as String,
          text: q['question']! as String,
          expect: q['expect']! as String,
        ),
      for (final q in (json['noAnswer']! as List).cast<Map<String, Object?>>())
        (
          id: q['id']! as int,
          form: 'none',
          text: q['question']! as String,
          expect: 'no answer in the library',
        ),
    ];
  }

  /// Relevant pages per question: SEM-0's judgments plus this run's blind
  /// verdicts.
  Map<int, Set<String>> relevantPages() {
    final out = <int, Set<String>>{
      for (final MapEntry(:key, :value)
          in (_json('$evalDir/judgments.json')! as Map).entries)
        int.parse(key as String): {...(value as List).cast<String>()},
    };
    final judged = File('$_here/judged.json');
    if (judged.existsSync()) {
      final verdicts = jsonDecode(judged.readAsStringSync()) as Map;
      for (final MapEntry(:key, :value)
          in (verdicts['verdicts']! as Map).entries) {
        final set = out[int.parse(key as String)] ??= {};
        for (final MapEntry(key: page, value: yes) in (value as Map).entries) {
          if (yes == true) set.add(page as String);
        }
      }
    }
    return out;
  }

  Set<String> judgedPages(int id) {
    final judged = File('$_here/judged.json');
    if (!judged.existsSync()) return {};
    final verdicts = (jsonDecode(judged.readAsStringSync()) as Map)['verdicts'];
    return {...?((verdicts as Map)['$id'] as Map?)?.keys.cast<String>()};
  }

  Future<Float32List> vectorOf(String text) async =>
      _vectorOf[text] ??= await worker.query(text);

  List<String> textTop5(String text) => [
    for (final h in index.search(Query.parse(text), limit: 5).hits)
      h.id.substring('page:'.length),
  ];

  Future<({List<String> top5, Set<String> vectorOnly})> hybridTop5(
    String text,
    HybridMerge merge,
  ) async {
    final hits = index
        .search(
          Query.parse(text),
          vector: await vectorOf(text),
          merge: merge,
          limit: 5,
        )
        .hits;
    return (
      top5: [for (final h in hits) h.id.substring('page:'.length)],
      vectorOnly: {
        for (final h in hits)
          if (h.vectorOnly) h.id.substring('page:'.length),
      },
    );
  }

  Future<void> pool(
    String outDir,
    List<Row> rows,
    List<HybridMerge> merges,
  ) async {
    final relevant = relevantPages();
    final pool = <(int, String), Row>{};
    for (final row in rows) {
      final pages = {
        ...textTop5(row.text),
        for (final m in merges) ...(await hybridTop5(row.text, m)).top5,
      };
      final known = {...?relevant[row.id], ...judgedPages(row.id)};
      for (final page in pages) {
        if (!known.contains(page)) pool.putIfAbsent((row.id, page), () => row);
      }
    }
    final english = {
      for (final row in rows)
        if (row.form == 'question' || row.form == 'en' || row.form == 'none')
          row.id: row,
    };
    final keys = pool.keys.toList()..shuffle(math.Random(6));
    final lines = <String>[];
    final key = <String, Object>{};
    for (final (i, (id, page)) in keys.indexed) {
      final cut = page.lastIndexOf(':');
      final text = pdf
          .readPages(page.substring(0, cut), [
            int.parse(page.substring(cut + 1)),
          ])
          .values
          .single;
      final q = english[id] ?? pool[(id, page)]!;
      lines.add(
        jsonEncode({
          'item': i,
          'question': q.text,
          'expect': q.expect,
          'page': text,
        }),
      );
      key['$i'] = {'question': id, 'page': page};
    }
    Directory(outDir).createSync(recursive: true);
    File('$outDir/pool.jsonl').writeAsStringSync('${lines.join('\n')}\n');
    File('$outDir/pool-key.json').writeAsStringSync(jsonEncode(key));
    stdout.writeln(
      'pooled ${keys.length} unjudged pages from ${rows.length} rows',
    );
  }

  Future<void> score() async {
    final relevant = relevantPages();
    final rows = tuningRows();
    final text = {for (final r in rows) r: textTop5(r.text)};
    final unjudged = <String>{};
    final results = <Map<String, Object?>>[];
    for (final m in settings) {
      final verdicts = <String, String>{};
      var rr = 0.0;
      final foreign = {'de': 0, 'es': 0};
      for (final row in rows) {
        final rel = relevant[row.id] ?? const {};
        final hybrid = (await hybridTop5(row.text, m)).top5;
        for (final page in [...hybrid, ...text[row]!]) {
          if (!rel.contains(page) && !judgedPages(row.id).contains(page)) {
            unjudged.add('${row.id}:$page');
          }
        }
        if (row.form case 'de' || 'es') {
          if (hybrid.any(rel.contains)) {
            foreign[row.form] = foreign[row.form]! + 1;
          }
          continue;
        }
        verdicts['${row.id}-${row.form}'] = grade(hybrid, text[row]!, rel).name;
        final first = hybrid.indexWhere(rel.contains);
        if (first >= 0) rr += 1 / (first + 1);
      }
      results.add({
        'setting': describe(m),
        'vectorWeight': m.vectorWeight,
        'protectTop': m.protectTop,
        'minMargin': m.minMargin.isFinite ? m.minMargin : null,
        'question': _tally(verdicts, 'question'),
        'keywords': _tally(verdicts, 'keywords'),
        'mrr': rr / 40,
        'de': foreign['de'],
        'es': foreign['es'],
        'worseRows': [
          for (final MapEntry(:key, :value) in verdicts.entries)
            if (value == 'worse') key,
        ],
      });
    }
    var textRr = 0.0;
    final textForeign = {'de': 0, 'es': 0};
    for (final row in rows) {
      final rel = relevant[row.id] ?? const {};
      final first = text[row]!.indexWhere(rel.contains);
      if (row.form case 'de' || 'es') {
        if (first >= 0) textForeign[row.form] = textForeign[row.form]! + 1;
      } else if (first >= 0) {
        textRr += 1 / (first + 1);
      }
    }
    final eligible =
        results
            .where(
              (r) =>
                  (r['worseRows']! as List).isEmpty &&
                  (r['de']! as int) >= 9 &&
                  (r['es']! as int) >= 11,
            )
            .toList()
          ..sort(
            (a, b) => (b['mrr']! as double).compareTo(a['mrr']! as double),
          );
    final report = {
      'command': 'tune',
      'date': DateTime.now().toUtc().toIso8601String(),
      'runtime': worker.runtime,
      'unjudged': unjudged.toList()..sort(),
      'text': {'mrr': textRr / 40, ...textForeign},
      'winner': eligible.firstOrNull?['setting'],
      'settings': results,
    };
    _write('tune.json', report);
    stdout.writeln(
      'winner ${report['winner']}; ${eligible.length} of 40 eligible; '
      '${unjudged.length} unjudged pages',
    );
  }

  HybridMerge chosen(List<String> flags) {
    if (flags.contains('--fallback')) return const HybridMerge();
    final tune =
        jsonDecode(File('$_here/results/tune.json').readAsStringSync()) as Map;
    return settings.firstWhere((m) => describe(m) == tune['winner']);
  }

  Future<void> heldout(HybridMerge m) async {
    final relevant = relevantPages();
    final rows = heldoutRows();
    final out = <Map<String, Object?>>[];
    for (final row in rows) {
      final rel = relevant[row.id] ?? const {};
      final text = textTop5(row.text);
      final hybrid = await hybridTop5(row.text, m);
      out.add({
        'id': row.id,
        'form': row.form,
        if (row.form != 'none') 'verdict': grade(hybrid.top5, text, rel).name,
        if (row.form == 'none') 'vectorOnlyInTop5': hybrid.vectorOnly.length,
        'unjudged': [
          for (final p in {...hybrid.top5, ...text})
            if (!rel.contains(p) && !judgedPages(row.id).contains(p)) p,
        ],
      });
    }
    final graded = out.where((r) => r['form'] != 'none');
    final report = {
      'command': 'heldout',
      'date': DateTime.now().toUtc().toIso8601String(),
      'setting': describe(m),
      'better': graded.where((r) => r['verdict'] == 'better').length,
      'same': graded.where((r) => r['verdict'] == 'same').length,
      'worse': graded.where((r) => r['verdict'] == 'worse').length,
      'noAnswerWithVectorOnly': out
          .where(
            (r) => r['form'] == 'none' && (r['vectorOnlyInTop5']! as int) > 0,
          )
          .length,
      'rows': out,
    };
    _write('heldout.json', report);
    stdout.writeln(
      'held-out ${report['better']}/${report['same']}/${report['worse']}; '
      'no-answer with a vector-only page: ${report['noAnswerWithVectorOnly']} of 10',
    );
  }

  Future<void> dump(String outDir) async {
    final out = <String, Object>{};
    for (final row in [...tuningRows(), ...heldoutRows()]) {
      final t = index.search(Query.parse(row.text), limit: 20);
      out['${row.id}-${row.form}'] = {
        'textTotal': t.total,
        'text': [for (final h in t.hits) h.id.substring(5)],
        'vector': [
          for (final h in vectors.search(await vectorOf(row.text), limit: 20))
            '${h.group}:${h.page}',
        ],
        for (final m in settings)
          describe(m): [
            for (final h
                in index
                    .search(
                      Query.parse(row.text),
                      vector: await vectorOf(row.text),
                      merge: m,
                      limit: 20,
                    )
                    .hits)
              '${h.vectorOnly ? '*' : ''}${h.id.substring(5)}',
          ],
      };
    }
    File('$outDir/ranked.json').writeAsStringSync(jsonEncode(out));
  }

  Future<void> perf(HybridMerge m) async {
    final rows = tuningRows().where(
      (r) => r.form == 'question' || r.form == 'keywords',
    );
    final times = <double>[];
    for (var round = 0; round < 6; round++) {
      for (final row in rows) {
        final watch = Stopwatch()..start();
        final vector = await worker.query(row.text);
        index.search(Query.parse(row.text), vector: vector, merge: m, limit: 5);
        if (round > 0) times.add(watch.elapsedMicroseconds / 1000);
      }
    }
    times.sort();
    double at(double q) => times[((times.length - 1) * q).round()];
    final report = {
      'command': 'hybrid-perf',
      'date': DateTime.now().toUtc().toIso8601String(),
      'machine': {
        'os': Platform.operatingSystemVersion,
        'cores': Platform.numberOfProcessors,
      },
      'setting': describe(m),
      'vectors': vectors.groups.values.fold(0, (n, g) => n + g.pages),
      'queries': times.length,
      'p50Ms': at(0.5),
      'p90Ms': at(0.9),
      'maxMs': times.last,
    };
    _write('perf.json', report);
    stdout.writeln('hybrid query p50 ${at(0.5)} ms over ${times.length}');
  }

  void _write(String name, Object report) {
    Directory('$_here/results').createSync(recursive: true);
    File('$_here/results/$name').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
    );
  }
}

Map<String, int> _tally(Map<String, String> verdicts, String form) => {
  for (final v in Verdict.values)
    v.name: verdicts.entries
        .where((e) => e.key.endsWith('-$form') && e.value == v.name)
        .length,
};

/// How a ranking compares with text search for one question; the rule in
/// searchlight's `tool/searchbench/semantic/grade.dart`.
enum Verdict { better, same, worse }

/// Better: the first relevant page in the top 5 moves up, or at least two
/// more relevant pages appear. Worse: the opposite. Both or neither: same.
Verdict grade(
  List<String> candidate,
  List<String> baseline,
  Set<String> relevant,
) {
  ({int first, int count}) stats(List<String> ranking) {
    final top = ranking.take(5).toList();
    final first = top.indexWhere(relevant.contains);
    return (
      first: first < 0 ? 5 : first,
      count: top.where(relevant.contains).length,
    );
  }

  final (first: newFirst, count: newCount) = stats(candidate);
  final (first: oldFirst, count: oldCount) = stats(baseline);
  final better = newFirst < oldFirst || newCount - oldCount >= 2;
  final worse = newFirst > oldFirst || oldCount - newCount >= 2;
  if (better == worse) return Verdict.same;
  return better ? Verdict.better : Verdict.worse;
}
