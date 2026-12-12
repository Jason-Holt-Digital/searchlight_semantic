@TestOn('vm')
@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:searchlight_semantic/src/embed_worker.dart';
import 'package:test/test.dart';

import '../tool/tokenizer/compact.dart';

/// Needs `tool/embed/fetch_model.sh` for the model files and
/// `tool/embed/reference.py` for `test/.cache/reference.json`.
void main() {
  const model = E5Model('test/.cache/model');
  late Directory temp;

  setUpAll(() {
    if (!File(model.modelPath).existsSync()) {
      fail('missing ${model.modelPath}: run tool/embed/fetch_model.sh');
    }
  });
  setUp(() => temp = Directory.systemTemp.createTempSync('embed_test'));
  tearDown(() => temp.deleteSync(recursive: true));

  Matcher fails(EmbedFailure failure) => throwsA(
    isA<EmbedException>().having((e) => e.failure, 'failure', failure),
  );

  /// A model directory with the real weights, tokenizer and license, and a
  /// graph file of [modelBytes] zero bytes.
  E5Model zeros(int modelBytes) {
    for (final name in [
      E5Model.weightsFile,
      E5Model.tokenizerFile,
      E5Model.licenseFile,
    ]) {
      Link('${temp.path}/$name')
          .createSync(File('${model.directory}/$name').absolute.path);
    }
    File('${temp.path}/${E5Model.modelFile}').openSync(mode: FileMode.write)
      ..truncateSync(modelBytes)
      ..closeSync();
    return E5Model(temp.path);
  }

  group('E5Model', () {
    test('the pinned tokenizer file is what compact.dart writes', () {
      final bytes = writeCompact(
        jsonDecode(File('test/parity/.cache/tokenizer.json').readAsStringSync())
            as Map<String, Object?>,
      );
      expect(bytes.length, E5Model.tokenizerBytes);
      expect(sha256.convert(bytes).toString(), E5Model.tokenizerSha256);
    });

    test(
      'verifyHashes accepts the pinned files and rejects a changed one',
      () async {
        expect(await model.verifyHashes(), isTrue);
        final copy = zeros(E5Model.modelBytes);
        expect(await copy.verifyHashes(), isFalse);
      },
    );

    test('checkSizes needs the weights file next to the graph', () {
      final copy = zeros(E5Model.modelBytes);
      File('${copy.directory}/${E5Model.weightsFile}').deleteSync();
      expect(copy.checkSizes, fails(EmbedFailure.missingFile));
    });
  });

  group('EmbedWorker.start fails without throwing past the caller', () {
    test('on a missing file', () {
      expect(
        EmbedWorker.start(E5Model(temp.path)),
        fails(EmbedFailure.missingFile),
      );
    });

    test('on a truncated model file', () {
      expect(
        EmbedWorker.start(zeros(E5Model.modelBytes - 1)),
        fails(EmbedFailure.wrongSize),
      );
    });

    test('on an ONNX Runtime error', () async {
      final error = EmbedWorker.start(zeros(E5Model.modelBytes));
      await expectLater(error, fails(EmbedFailure.runtime));
    });

    test('when the worker isolate is killed during the load', () {
      expect(
        startEmbedWorker(
          model,
          onSpawn: (isolate) => isolate.kill(priority: Isolate.immediate),
        ),
        fails(EmbedFailure.workerExited),
      );
    });
  });

  group('EmbedWorker with the model', () {
    test('vectors match Python ONNX Runtime on 500 texts', () async {
      final reference = File('test/.cache/reference.json');
      if (!reference.existsSync()) {
        fail('missing ${reference.path}: run tool/embed/reference.py');
      }
      final rows =
          ((jsonDecode(reference.readAsStringSync()) as Map)['cases'] as List)
              .cast<Map<String, Object?>>();
      final texts = {
        for (final c
            in (jsonDecode(
                  utf8.decode(
                    gzip.decode(
                      File('test/parity/fixtures.json.gz').readAsBytesSync(),
                    ),
                  ),
                ) as Map)['cases']
                as List)
          (c as Map)['source']: c['text'] as String,
      };
      final worker = await EmbedWorker.start(model);
      addTearDown(worker.close);
      var lowest = 1.0;
      String? lowestSource;
      for (final row in rows) {
        final text = texts[row['source']]!;
        final v = row['prefix'] == 'query'
            ? await worker.query(text)
            : await worker.passage(text);
        final c = _cosine(v, (row['vector']! as List).cast<num>());
        expect(c.isFinite, isTrue, reason: '${row['source']}');
        if (c < lowest) {
          lowest = c;
          lowestSource = row['source']! as String;
        }
      }
      expect(rows, hasLength(500));
      expect(
        lowest,
        greaterThanOrEqualTo(0.999),
        reason: 'lowest at $lowestSource, runtime ${worker.runtime}',
      );
      print('minimum cosine $lowest at $lowestSource, ${worker.runtime}');
    });

    test(
      'a query sent during a passage batch returns before the next page',
      () async {
        final worker = await EmbedWorker.start(model);
        addTearDown(worker.close);
        final order = <String>[];
        final pages = [
          for (var i = 0; i < 4; i++)
            worker.passage('page $i ' * 300).then((_) => order.add('page $i')),
        ];
        final query = worker.query('how far can a character jump');
        await query.then((_) => order.add('query'));
        await Future.wait(pages);
        expect(order, ['page 0', 'query', 'page 1', 'page 2', 'page 3']);
      },
    );

    test('thread count and spinning leave the vectors unchanged', () async {
      final texts = [
        'how far can a character jump',
        'A character jumps up to 10 feet. ' * 60,
      ];
      Future<List<Float32List>> embed(EmbedWorker worker) async {
        addTearDown(worker.close);
        return [for (final t in texts) await worker.passage(t)];
      }

      final quiet = await embed(await EmbedWorker.start(model, threads: 1));
      final spinning = await embed(
        await EmbedWorker.start(model, threads: 2, spinning: true),
      );
      for (var i = 0; i < texts.length; i++) {
        expect(
          _cosine(quiet[i], spinning[i]),
          greaterThan(0.9999),
          reason: texts[i],
        );
      }
    });

    test('the worker reports the runtime it loaded', () async {
      final worker = await EmbedWorker.start(model);
      addTearDown(worker.close);
      expect(worker.runtime, matches(RegExp(r'^1\.31\.1\+')));
    });

    test('close fails waiting calls and later calls', () async {
      final worker = await EmbedWorker.start(model);
      final running = worker.passage('first');
      final waiting = worker.passage('second');
      final closed = worker.close();
      await expectLater(waiting, fails(EmbedFailure.closed));
      expect(await running, hasLength(E5Model.dims));
      await closed;
      await expectLater(worker.query('after'), fails(EmbedFailure.closed));
    });

    test('a worker isolate that dies fails its waiting calls', () async {
      late Isolate isolate;
      final worker = await startEmbedWorker(model, onSpawn: (i) => isolate = i);
      final calls = [for (var i = 0; i < 3; i++) worker.passage('page $i')];
      isolate.kill(priority: Isolate.immediate);
      await Future.wait([
        for (final call in calls)
          expectLater(call, fails(EmbedFailure.workerExited)),
      ]);
      await expectLater(
        worker.query('after'),
        fails(EmbedFailure.workerExited),
      );
    });
  });
}

double _cosine(Float32List a, List<num> b) {
  var dot = 0.0, na = 0.0, nb = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    na += a[i] * a[i];
    nb += b[i] * b[i];
  }
  return dot / math.sqrt(na * nb);
}
