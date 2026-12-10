import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:semf_bench/memory.dart';

/// Entry point of the bench isolate started with `Isolate.spawn`.
/// Message: [SendPort, RootIsolateToken, directory, mode, ...params]. Sends
/// progress lines as strings and the result as one map.
Future<void> benchWorker(List<Object?> message) async {
  final port = message[0]! as SendPort;
  BackgroundIsolateBinaryMessenger.ensureInitialized(
    message[1]! as RootIsolateToken,
  );
  final dir = message[2]! as String;
  final mode = message[3]! as String;
  final params = message.skip(4).cast<String>().toList();
  final progress = File('$dir/progress.log');
  void log(String line) {
    progress.writeAsStringSync(
      '${DateTime.now().toIso8601String()} $line\n',
      mode: FileMode.append,
      flush: true,
    );
    port.send(line);
  }

  log('worker start $mode ${params.join(' ')}');
  final bench = Bench(dir, log);
  try {
    final result = switch (mode) {
      'bench' => await bench.embed(),
      'tok' => await bench.tokenizer(json: params[0] == 'json'),
      'oom' => await bench.outOfMemory(int.parse(params[0])),
      'status' => bench.status(),
      'index' => await bench.index(
        params.isEmpty ? null : int.parse(params[0]),
      ),
      _ => throw ArgumentError('unknown mode $mode'),
    };
    port.send(result);
  } on Object catch (e, s) {
    log('error $e');
    port.send({'error': '$e', 'stack': '$s'});
  }
}

/// SEM-4 device runs of the package's `EmbedWorker`, `E5Tokenizer` and
/// `SemanticLoadGuard`. Assets live in `<dir>/bench`, written by
/// `tool/prepare.py`; nothing is bundled.
final class Bench {
  Bench(this.dir, this.log);

  final String dir;
  final void Function(String) log;

  String get _assets => '$dir/bench';
  E5Model get _model => E5Model(_assets);

  List<Object?> _json(String name) =>
      jsonDecode(File('$_assets/$name').readAsStringSync()) as List<Object?>;

  List<String> get _pages => _json('pages.json').cast<String>();

  static Map<String, double> _pcts(List<double> xs) {
    final s = [...xs]..sort();
    double at(double q) => s[((s.length - 1) * q).round()];
    return {'p50': at(.5), 'p90': at(.9), 'p99': at(.99), 'max': s.last};
  }

  static double _ms(Stopwatch w) => w.elapsedMicroseconds / 1000;

  /// Loads the worker under the load guard, queues all pages at once and
  /// sends a query every 3 s while they run, then 40 queries on an idle
  /// worker, then closes it with memory samples 0, 2, 10 and 30 s later,
  /// then reloads it once.
  Future<Map<String, Object?>> embed() async {
    final pages = _pages;
    final queries = _json('queries.json').cast<String>();
    final memory = <String, Object?>{'start': await _memory()};
    final guard = SemanticLoadGuard(dir)..begin();
    var w = Stopwatch()..start();
    final worker = await EmbedWorker.start(_model);
    final loadMs = _ms(w);
    memory['modelLoaded'] = await _memory();
    log('loaded in ${loadMs.round()} ms, ${worker.runtime}');
    w = Stopwatch()..start();
    await worker.passage(pages.first);
    final firstEmbedMs = _ms(w);
    guard.succeeded();

    // Page time is the gap between consecutive page completions; a gap
    // that also served a query is left out.
    final clock = Stopwatch()..start();
    final vectors = List<Float32List?>.filled(pages.length, null);
    final completions = <double>[];
    var highest = 0;
    final all = Future.wait([
      for (var i = 0; i < pages.length; i++)
        worker.passage(pages[i]).then((v) {
          vectors[i] = v;
          completions.add(_ms(clock));
          final m = Memory.read();
          if (m.currentMb > highest) highest = m.currentMb;
          if (completions.length % 50 == 0) log('page ${completions.length}');
        }),
    ]);
    final duringMs = <double>[];
    final queryDone = <double>[];
    var q = 0;
    var indexMs = 0.0;
    unawaited(all.then((_) => indexMs = _ms(clock)));
    while (completions.length < pages.length - 5) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (completions.length == pages.length) break;
      final t = Stopwatch()..start();
      await worker.query(queries[q++ % queries.length]);
      duringMs.add(_ms(t));
      queryDone.add(_ms(clock));
    }
    await all;
    memory['afterPages'] = await _memory();
    memory['highestCurrentDuringPagesMb'] = highest;
    final pageMs = <double>[];
    for (var i = 1; i < completions.length; i++) {
      final (a, b) = (completions[i - 1], completions[i]);
      if (!queryDone.any((t) => t > a && t <= b)) pageMs.add(b - a);
    }

    final idleMs = <double>[];
    for (final text in queries) {
      final t = Stopwatch()..start();
      await worker.query(text);
      idleMs.add(_ms(t));
    }
    final cosine = _cosine(vectors.cast<Float32List>());
    final runtime = worker.runtime;
    await worker.close();
    memory.addAll(await _releaseSamples());

    w = Stopwatch()..start();
    final again = await EmbedWorker.start(_model);
    final reloadMs = _ms(w);
    w = Stopwatch()..start();
    await again.passage(pages.first);
    final firstEmbedAfterReloadMs = _ms(w);
    memory['reloaded'] = await _memory();
    await again.close();
    memory['releasedAgain'] = await _memory();
    return {
      'mode': 'bench',
      'runtime': runtime,
      'loadMs': loadMs,
      'firstEmbedMs': firstEmbedMs,
      'reloadMs': reloadMs,
      'firstEmbedAfterReloadMs': firstEmbedAfterReloadMs,
      'pages': pages.length,
      'indexMs': indexMs,
      'pageMs': _pcts(pageMs),
      'pageGapsCounted': pageMs.length,
      'queryDuringIndexingMs': _pcts(duringMs),
      'queriesDuringIndexing': duringMs.length,
      'queryIdleMs': _pcts(idleMs),
      'cosine': cosine,
      'memory': memory,
    };
  }

  /// Cosine of each page vector against Python ONNX Runtime's vector of the
  /// same page (`reference.json`, written with KleidiAI off to match phone
  /// kernels).
  Map<String, Object?> _cosine(List<Float32List> vectors) {
    final ref =
        (jsonDecode(File('$_assets/reference.json').readAsStringSync())
                as Map)['vectors']
            as List;
    final cs = <double>[];
    for (var i = 0; i < vectors.length; i++) {
      final r = (ref[i] as List).cast<num>();
      var dot = 0.0;
      for (var d = 0; d < r.length; d++) {
        dot += vectors[i][d] * r[d];
      }
      cs.add(dot);
    }
    return {
      'min': cs.reduce(math.min),
      'mean': cs.reduce((a, b) => a + b) / cs.length,
      'count': cs.length,
    };
  }

  /// Load time and memory of the compact tokenizer file against parsing
  /// `tokenizer.json`; for the compact file, also encode time and whether
  /// the ids equal Hugging Face's (`tokens.json`). Waits 5 s first: the
  /// app's memory still moves by tens of MB just after launch.
  Future<Map<String, Object?>> tokenizer({required bool json}) async {
    await Future<void>.delayed(const Duration(seconds: 5));
    final before = Memory.read();
    final w = Stopwatch()..start();
    final Object loaded = json
        ? jsonDecode(File('$_assets/tokenizer.json').readAsStringSync())
              as Object
        : E5Tokenizer.read(
            File('$_assets/${E5Model.tokenizerFile}').readAsBytesSync(),
          );
    final loadMs = _ms(w);
    final after = Memory.read();
    final result = <String, Object?>{
      'mode': 'tok',
      'format': json ? 'json' : 'compact',
      'loadMs': loadMs,
      'before': before.toJson(),
      'after': after.toJson(),
    };
    if (loaded is E5Tokenizer) {
      final pages = _pages;
      final expected = _json('tokens.json');
      final encodeMs = <double>[];
      var exact = 0;
      for (var i = 0; i < pages.length; i++) {
        final t = Stopwatch()..start();
        final ids = loaded.encode('passage: ${pages[i]}');
        encodeMs.add(_ms(t));
        final want = (expected[i]! as List).cast<int>();
        if (ids.length == want.length &&
            Iterable.generate(ids.length).every((j) => ids[j] == want[j])) {
          exact++;
        }
      }
      result
        ..['encodeMs'] = _pcts(encodeMs)
        ..['exactMatches'] = exact
        ..['texts'] = pages.length;
    }
    return result;
  }

  /// Fills memory with incompressible ballast until the OS reports at most
  /// [targetMb] available (ActivityManager's availMem on Android,
  /// `os_proc_available_memory` on iOS), then loads the worker under the
  /// load guard, embeds every page, closes it, and samples memory 2, 10 and
  /// 30 s later with the ballast still held.
  Future<Map<String, Object?>> outOfMemory(int targetMb) async {
    const chunk = 32 << 20;
    final ballast = <Pointer<Uint64>>[];
    var seed = 0x9E3779B97F4A7C15;
    final steps = <Map<String, Object?>>[];
    while (true) {
      final m = await _memory();
      steps.add({'ballastMb': ballast.length * 32, ...m});
      final available = _available(m);
      log(
        'ballast ${ballast.length * 32} MB available $available '
        'current ${m['currentMb']}',
      );
      if (available <= targetMb) break;
      // Random bytes, so Android's zram and the iOS memory compressor
      // cannot shrink the ballast.
      final p = malloc<Uint64>(chunk ~/ 8);
      final words = p.asTypedList(chunk ~/ 8);
      for (var i = 0; i < words.length; i++) {
        seed ^= seed << 13;
        seed ^= seed >>> 7;
        seed ^= seed << 17;
        words[i] = seed;
      }
      ballast.add(p);
    }
    try {
      final pages = _pages;
      final memory = <String, Object?>{'beforeLoad': await _memory()};
      // A sweep kills the app on purpose, so a marker left by the run
      // before is recorded and cleared instead of blocking this load.
      final previous = SemanticLoadGuard(dir).state;
      if (previous != LoadGuardState.clear) {
        File('$dir/${SemanticLoadGuard.markerName}').deleteSync();
      }
      final guard = SemanticLoadGuard(dir)..begin();
      log(
        'loading with ${_available(memory['beforeLoad']! as Map)} MB available',
      );
      final worker = await EmbedWorker.start(_model);
      memory['modelLoaded'] = await _memory();
      log('loaded ${jsonEncode(memory['modelLoaded'])}');
      final pageMs = <double>[];
      int? lowest;
      for (final text in pages) {
        final w = Stopwatch()..start();
        await worker.passage(text);
        pageMs.add(_ms(w));
        if (pageMs.length == 1) guard.succeeded();
        if (pageMs.length % 50 == 0 || pageMs.length == pages.length) {
          final m = await _memory();
          lowest = math.min(lowest ?? _available(m), _available(m));
          log('page ${pageMs.length} ${jsonEncode(m)}');
        }
      }
      memory
        ..['afterPages'] = await _memory()
        ..['lowestAvailableDuringPagesMb'] = lowest;
      await worker.close();
      memory.addAll(await _releaseSamples());
      log('oom outcome survived');
      return {
        'mode': 'oom',
        'targetMb': targetMb,
        'guardAtStart': previous.name,
        'outcome': 'survived',
        'pages': pageMs.length,
        'pageMs': _pcts(pageMs),
        'steps': steps,
        'memory': memory,
        'end': await _memory(),
      };
    } finally {
      ballast.forEach(malloc.free);
    }
  }

  /// Memory 0, 2, 10 and 30 s after a release.
  Future<Map<String, Object?>> _releaseSamples() async {
    final samples = <String, Object?>{'released': await _memory()};
    var waited = 0;
    for (final s in const [2, 10, 30]) {
      await Future<void>.delayed(Duration(seconds: s - waited));
      waited = s;
      samples['released${s}s'] = await _memory();
    }
    return samples;
  }

  Future<Map<String, Object?>> _memory() async => {
    ...Memory.read().toJson(),
    'activityManager': await Memory.androidMemoryInfo(),
  };

  static int _available(Map<Object?, Object?> m) {
    final am = m['activityManager'] as Map?;
    return (am?['availMemMb'] ?? m['availableMb'])! as int;
  }

  static const _device = MethodChannel('semf/device');

  /// SEM-EX: adds a vector for each page of the `PdfPageIndex.disk` in
  /// `<assets>/pages` to a new `VectorCollection` with `SemanticPageIndex`,
  /// book by book, stopping after [limit] pages when given. Records each
  /// page's embed time, the highest memory, and the device state after
  /// every book; then times each of the 40 queries embedded and scanned
  /// against the vectors written.
  Future<Map<String, Object?>> index(int? limit) async {
    final memory = <String, Object?>{'start': await _memory()};
    final pdf = PdfPageIndex.disk('$_assets/pages');
    final queries = _json('queries.json').cast<String>();
    memory['pagesOpen'] = await _memory();
    final out = Directory('$dir/vectors');
    if (out.existsSync()) out.deleteSync(recursive: true);
    final clock = Stopwatch()..start();
    final worker = await EmbedWorker.start(_model);
    try {
      final vectors = VectorCollection.open(
        out.path,
        spec: SemanticPageIndex.spec(worker.runtime),
      );
      final pageMs = <double>[];
      var highest = Memory.read();
      Future<Float32List> embed(String text) async {
        final w = Stopwatch()..start();
        final v = await worker.passage(text);
        pageMs.add(_ms(w));
        final m = Memory.read();
        if (m.peakMb > highest.peakMb) highest = m;
        return v;
      }

      final indexer = SemanticPageIndex(vectors, embed);
      final books = <Map<String, Object?>>[];
      // Pages of each book count under the thermal state read when it ends.
      final pageMsByThermal = <String, List<double>>{};
      var left = limit ?? 1 << 30;
      for (final book in pdf.bookIds) {
        if (left <= 0) break;
        final pages = pdf.pages(book).take(left).toList();
        left -= pages.length;
        final before = pageMs.length;
        await indexer
            .index(book, pages, (numbers) => pdf.readPages(book, numbers))
            .drain<void>();
        final state = await _device.invokeMethod<Map<Object?, Object?>>(
          'state',
        );
        (pageMsByThermal['${state!['thermal']}'] ??= []).addAll(
          pageMs.skip(before),
        );
        books.add({
          'pages': pageMs.length - before,
          'atS': clock.elapsedMilliseconds / 1000,
          'state': state,
        });
        log(
          'book ${books.length}: ${pageMs.length} pages, '
          '${(clock.elapsedMilliseconds / 60000).toStringAsFixed(1)} min',
        );
      }
      final indexMinutes = clock.elapsedMilliseconds / 60000;
      memory['afterPages'] = await _memory();
      memory['highestPeak'] = highest.toJson();
      final searchMs = <double>[];
      for (var round = 0; round < 3; round++) {
        for (final q in queries) {
          final w = Stopwatch()..start();
          vectors.search(await worker.query(q));
          searchMs.add(_ms(w));
        }
      }
      return {
        'mode': 'index',
        'runtime': worker.runtime,
        'pages': pageMs.length,
        'vectors': vectors.groups.values.fold<int>(0, (n, g) => n + g.pages),
        'indexMinutes': indexMinutes,
        'pageMs': _pcts(pageMs),
        'pageMsByThermal': {
          for (final MapEntry(:key, :value) in pageMsByThermal.entries)
            if (value.isNotEmpty)
              key: {..._pcts(value), 'pages': value.length.toDouble()},
        },
        'queryAndScanMs': _pcts(searchMs),
        'queriesTimed': searchMs.length,
        'books': books,
        'memory': memory,
      };
    } finally {
      await worker.close();
    }
  }

  /// The load guard's state and the end of the progress log, after a
  /// relaunch.
  Map<String, Object?> status() {
    final progress = File('$dir/progress.log');
    final lines = progress.existsSync()
        ? progress.readAsLinesSync()
        : const <String>[];
    final guard = SemanticLoadGuard(dir);
    return {
      'mode': 'status',
      'guard': guard.state.name,
      'unfinishedLoads': guard.unfinishedLoads,
      'progressTail': lines
          .skip(lines.length > 40 ? lines.length - 40 : 0)
          .toList(),
    };
  }
}
