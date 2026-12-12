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
      'oomindex' => await bench.outOfMemoryIndex(
        int.parse(params[0]),
        int.parse(params[1]),
        params.length > 2 ? int.parse(params[2]) : null,
      ),
      'status' => bench.status(),
      'threads' => await bench.threads(
        int.parse(params[0]),
        int.parse(params[1]),
      ),
      'openbook' => await bench.openBook(
        params[0],
        int.parse(params[1]),
        int.parse(params[2]),
      ),
      'paced' => await bench.paced(
        int.parse(params[0]),
        int.parse(params[1]),
        params[2],
      ),
      'ort' => await bench.ort(int.parse(params[0])),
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
    if (xs.isEmpty) return const {};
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
  /// `os_proc_available_memory` on iOS). Returns the ballast and the steps.
  Future<(List<Pointer<Uint64>>, List<Map<String, Object?>>)> _fill(
    int targetMb,
  ) async {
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
    return (ballast, steps);
  }

  /// Records and clears a load marker a killed sweep run left behind, so it
  /// does not block this load.
  LoadGuardState _clearGuard() {
    final previous = SemanticLoadGuard(dir).state;
    if (previous != LoadGuardState.clear) {
      File('$dir/${SemanticLoadGuard.markerName}').deleteSync();
    }
    return previous;
  }

  /// Loads the worker under the load guard with [targetMb] available, then
  /// embeds every page, closes it, and samples memory 2, 10 and 30 s later
  /// with the ballast still held.
  Future<Map<String, Object?>> outOfMemory(int targetMb) async {
    final (ballast, steps) = await _fill(targetMb);
    try {
      final pages = _pages;
      final memory = <String, Object?>{'beforeLoad': await _memory()};
      final previous = _clearGuard();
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

  /// Full indexing under memory pressure: fills ballast to [targetMb]
  /// available, then indexes up to [limit] pages of `<assets>/pages` into a
  /// new `VectorCollection` with `SemanticPageIndex`, as `index` does,
  /// logging memory every 50 pages so a kill leaves the last reading in
  /// `progress.log`. With [pauseMb], reads memory after every page and,
  /// under it, closes the worker and loads it again once
  /// `SemanticCapability` passes, as an app pausing for low memory does.
  Future<Map<String, Object?>> outOfMemoryIndex(
    int targetMb,
    int limit, [
    int? pauseMb,
  ]) async {
    final (ballast, steps) = await _fill(targetMb);
    try {
      final memory = <String, Object?>{'beforeLoad': await _memory()};
      final previous = _clearGuard();
      final pdf = PdfPageIndex.disk('$_assets/pages');
      final out = Directory('$dir/vectors');
      if (out.existsSync()) out.deleteSync(recursive: true);
      final guard = SemanticLoadGuard(dir)..begin();
      var worker = await EmbedWorker.start(_model);
      var pauses = 0;
      try {
        memory['modelLoaded'] = await _memory();
        log('loaded ${jsonEncode(memory['modelLoaded'])}');
        final vectors = VectorCollection.open(
          out.path,
          spec: SemanticPageIndex.spec(worker.runtime),
        );
        var pages = 0;
        int? lowest;
        Future<Float32List> embed(String text) async {
          final v = await worker.passage(text);
          pages++;
          if (pages == 1) guard.succeeded();
          if (pages % 50 == 0) {
            final m = await _memory();
            lowest = math.min(lowest ?? _available(m), _available(m));
            log('page $pages ${jsonEncode(m)}');
          }
          if (pauseMb != null) {
            var m = await _memory();
            if (_available(m) < pauseMb) {
              pauses++;
              log('pause at page $pages ${jsonEncode(m)}');
              await worker.close();
              final floor =
                  SemanticCapability.minAvailableMemoryMb[Platform.isIOS
                      ? DevicePlatform.iOS
                      : DevicePlatform.android]!;
              final waited = Stopwatch()..start();
              while (_available(m = await _memory()) < floor) {
                if (waited.elapsed > const Duration(minutes: 3)) {
                  log('stayed paused ${jsonEncode(m)}');
                  throw const _StayedPaused();
                }
                await Future<void>.delayed(const Duration(seconds: 2));
              }
              log(
                'resume after ${waited.elapsed.inSeconds} s '
                '${jsonEncode(m)}',
              );
              worker = await EmbedWorker.start(_model);
            }
          }
          return v;
        }

        final indexer = SemanticPageIndex(vectors, embed);
        var left = limit;
        var outcome = 'survived';
        try {
          for (final book in pdf.bookIds) {
            if (left <= 0) break;
            final numbers = pdf.pages(book).take(left).toList();
            left -= numbers.length;
            await indexer
                .index(book, numbers, (n) => pdf.readPages(book, n))
                .drain<void>();
          }
        } on _StayedPaused {
          outcome = 'stayed paused';
        }
        memory
          ..['afterPages'] = await _memory()
          ..['lowestAvailableDuringPagesMb'] = lowest;
        log('oomindex outcome $outcome');
        return {
          'mode': 'oomindex',
          'targetMb': targetMb,
          'guardAtStart': previous.name,
          'outcome': outcome,
          'pages': pages,
          'pauseMb': pauseMb,
          'pauses': pauses,
          'steps': steps,
          'memory': memory,
          'peak': Memory.read().toJson(),
        };
      } finally {
        await worker.close();
      }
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

  /// Memory of the worker alone on Android: loads it and embeds [count]
  /// library pages read up front, sampling `VmRSS`, `VmHWM`, `RssAnon` and
  /// `RssFile` (the memory-mapped weights count as `RssFile`).
  Future<Map<String, Object?>> ort(int count) async {
    Map<String, int> proc() {
      final s = File('/proc/self/status').readAsStringSync();
      int f(String n) =>
          int.parse(
            RegExp('^$n:\\s+(\\d+) kB', multiLine: true).firstMatch(s)![1]!,
          ) >>
          10;
      return {
        for (final n in ['VmRSS', 'VmHWM', 'RssAnon', 'RssFile']) n: f(n),
      };
    }

    await Future<void>.delayed(const Duration(seconds: 3));
    final samples = <String, Object?>{'start': proc()};
    final texts = _libraryPages(PdfPageIndex.disk('$_assets/pages'), count);
    samples['textsRead'] = proc();
    final worker = await EmbedWorker.start(_model);
    samples['started'] = proc();
    for (var i = 0; i < texts.length; i++) {
      await worker.passage(texts[i]);
      if ((i + 1) % 100 == 0) samples['page${i + 1}'] = proc();
    }
    final runtime = worker.runtime;
    await worker.close();
    samples['closed'] = proc();
    await Future<void>.delayed(const Duration(seconds: 10));
    samples['closed10s'] = proc();
    log('ort ${jsonEncode(samples)}');
    return {
      'mode': 'ort',
      'runtime': runtime,
      'pages': texts.length,
      'samples': samples,
    };
  }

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

  /// Process CPU time (user plus system) in seconds, from `getrusage`.
  static double _cpuSeconds() {
    final usage = calloc<Int64>(18);
    try {
      if (_getrusage(0, usage) != 0) throw StateError('getrusage failed');
      // timeval is {seconds; microseconds}; Darwin's microseconds field is
      // 32 bits followed by padding.
      double at(int i) => usage[i] + (usage[i + 1] & 0xffffffff) / 1e6;
      return at(0) + at(2);
    } finally {
      calloc.free(usage);
    }
  }

  static final _getrusage =
      (Platform.isAndroid
              ? DynamicLibrary.open('libc.so')
              : DynamicLibrary.process())
          .lookupFunction<
            Int32 Function(Int32, Pointer<Int64>),
            int Function(int, Pointer<Int64>)
          >('getrusage');

  Future<Map<String, Object?>> _state() async =>
      (await _device.invokeMapMethod<String, Object?>('state'))!;

  static DeviceConditions _conditions(Map<String, Object?> s) {
    final battery = (s['battery']! as num).toDouble();
    return DeviceConditions(
      thermal: switch (s['thermal']) {
        final int status => ThermalState.android(status),
        final String name => ThermalState.values.byName(name),
        _ => throw StateError('no thermal state in $s'),
      },
      powerSaving: s['lowPower']! as bool,
      // Android reports percent, iOS a fraction or -1 when unknown.
      batteryLevel: Platform.isAndroid
          ? battery / 100
          : battery < 0
          ? 1
          : battery,
      charging: s['charging']! as bool,
    );
  }

  /// Waits until the device reads nominal (Android none or light), polling
  /// every 10 s for at most [limit], and returns how long it waited and the
  /// state it ended on.
  Future<Map<String, Object?>> _waitCool({
    Duration limit = const Duration(minutes: 30),
  }) async {
    final w = Stopwatch()..start();
    var state = await _state();
    while (_conditions(state).thermal != ThermalState.nominal &&
        w.elapsed < limit) {
      log('cooling: ${state['thermal']}');
      await Future<void>.delayed(const Duration(seconds: 10));
      state = await _state();
    }
    return {
      'waitedS': w.elapsedMilliseconds / 1000,
      'cooled': _conditions(state).thermal == ThermalState.nominal,
      'state': state,
    };
  }

  /// The first [count] pages of the library, in book order, as text.
  List<String> _libraryPages(PdfPageIndex pdf, int count) {
    final texts = <String>[];
    for (final book in pdf.bookIds) {
      final pages = pdf.pages(book).take(count - texts.length).toList();
      texts.addAll(pdf.readPages(book, pages).values);
      if (texts.length >= count) break;
    }
    return texts;
  }

  /// Thread count and ONNX Runtime spinning: for each of [rounds], starting
  /// cool, embeds the same [count] library pages with 2 threads spinning,
  /// 2 threads not spinning and 1 thread, in an order that rotates each
  /// round. Records page times, process CPU time per page, and CPU time
  /// over 10 s idle after the pages.
  Future<Map<String, Object?>> threads(int count, int rounds) async {
    final pdf = PdfPageIndex.disk('$_assets/pages');
    final texts = _libraryPages(pdf, count);
    const configs = [(2, true), (2, false), (1, false)];
    final runs = <Map<String, Object?>>[];
    for (var round = 0; round < rounds; round++) {
      for (var c = 0; c < configs.length; c++) {
        final (threads, spinning) = configs[(c + round) % configs.length];
        final cool = await _waitCool();
        final worker = await EmbedWorker.start(
          _model,
          threads: threads,
          spinning: spinning,
        );
        final pageMs = <double>[];
        final double cpu0, cpu1, idleCpuS, wallS;
        try {
          await worker.passage(texts.first);
          cpu0 = _cpuSeconds();
          final wall = Stopwatch()..start();
          for (final text in texts) {
            final w = Stopwatch()..start();
            await worker.passage(text);
            pageMs.add(_ms(w));
          }
          wallS = wall.elapsedMilliseconds / 1000;
          cpu1 = _cpuSeconds();
          await Future<void>.delayed(const Duration(seconds: 10));
          idleCpuS = _cpuSeconds() - cpu1;
        } finally {
          await worker.close();
        }
        final end = await _state();
        runs.add({
          'round': round,
          'threads': threads,
          'spinning': spinning,
          'cooledS': cool['waitedS'],
          'cooled': cool['cooled'],
          'start': cool['state'],
          'end': end,
          'pages': pageMs.length,
          'wallS': wallS,
          'pageMs': _pcts(pageMs),
          'cpuMsPerPage': (cpu1 - cpu0) * 1000 / pageMs.length,
          'idleCpuMsPer10s': idleCpuS * 1000,
        });
        log(
          'round $round threads $threads spin $spinning: '
          'p50 ${_pcts(pageMs)['p50']!.toStringAsFixed(1)} ms, '
          'cpu ${((cpu1 - cpu0) * 1000 / pageMs.length).toStringAsFixed(1)} '
          'ms/page, end ${end['thermal']}',
        );
      }
    }
    return {'mode': 'threads', 'pagesPerRun': texts.length, 'runs': runs};
  }

  /// Time to index one opened book: for each of [runs], starting cool and
  /// with no vectors, the time from starting the worker to [book]'s
  /// vectors being complete.
  Future<Map<String, Object?>> openBook(
    String book,
    int runs,
    int threads,
  ) async {
    final pdf = PdfPageIndex.disk('$_assets/pages');
    final pages = pdf.pages(book).toList();
    final out = <Map<String, Object?>>[];
    for (var run = 0; run < runs; run++) {
      final cool = await _waitCool();
      final folder = Directory('$dir/vectors-open');
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      final total = Stopwatch()..start();
      final worker = await EmbedWorker.start(_model, threads: threads);
      final loadMs = _ms(total);
      try {
        final vectors = VectorCollection.open(
          folder.path,
          spec: SemanticPageIndex.spec(worker.runtime),
        );
        final last = await SemanticPageIndex(
          vectors,
          worker.passage,
        ).index(book, pages, (p) => pdf.readPages(book, p)).last;
        final totalMs = _ms(total);
        out.add({
          'loadMs': loadMs,
          'totalMs': totalMs,
          'indexMs': totalMs - loadMs,
          'complete': last.complete,
          'pages': last.pageCount,
          'vectors': vectors.groups[book]!.pages,
          'cooledS': cool['waitedS'],
          'cooled': cool['cooled'],
          'start': cool['state'],
          'end': await _state(),
        });
        log('open book run $run: ${totalMs.round()} ms');
      } finally {
        await worker.close();
      }
    }
    return {
      'mode': 'openbook',
      'pages': pages.length,
      'threads': threads,
      'runs': out,
    };
  }

  /// A throttled run from cool for [minutes]: indexes the library in
  /// `IndexingQueue` order (book [open] first, then the rest of its
  /// series, then the others) with `IndexingPacer` reading the device every
  /// 10 s, and a query every 15 s while it runs. Records pages per hour,
  /// every pause, the thermal state over time, page and query times, CPU
  /// time, memory and battery.
  Future<Map<String, Object?>> paced(
    int minutes,
    int threads,
    String open,
  ) async {
    final cool = await _waitCool();
    final memory = <String, Object?>{'start': await _memory()};
    final pdf = PdfPageIndex.disk('$_assets/pages');
    final queries = _json('queries.json').cast<String>();
    final series = open.replaceFirst(RegExp(r'-\d+$'), '');
    final queue = IndexingQueue()
      ..order(
        open: open,
        set: [
          for (final b in pdf.bookIds)
            if (b.startsWith('$series-')) b,
        ],
        rest: pdf.bookIds,
      );
    final out = Directory('$dir/vectors');
    if (out.existsSync()) out.deleteSync(recursive: true);
    final clock = Stopwatch()..start();
    final deadline = Duration(minutes: minutes);
    final cpu0 = _cpuSeconds();
    final worker = await EmbedWorker.start(_model, threads: threads);
    try {
      final vectors = VectorCollection.open(
        out.path,
        spec: SemanticPageIndex.spec(worker.runtime),
      );
      double at() => clock.elapsedMilliseconds / 1000;

      var state = await _state();
      final samples = <Map<String, Object?>>[];
      final pauses = <Map<String, Object?>>[];
      final pageMsByThermal = <String, List<double>>{};
      final pageMs = <double>[];
      final queryMs = <double>[];
      var pagesSincePause = 0;
      var mostPagesAfterPause = 0;
      var highest = Memory.read();
      late final SemanticPageIndex indexer;
      final pacer = IndexingPacer();

      void pace() {
        final reason = pacer.update(_conditions(state));
        final paused = pauses.isNotEmpty && pauses.last['endS'] == null;
        if (reason != null && !paused) {
          indexer.pause();
          pagesSincePause = 0;
          pauses.add({'startS': at(), 'reason': reason.name, 'endS': null});
          log('pause ${reason.name} at ${state['thermal']}');
        } else if (reason == null && paused) {
          indexer.resume();
          pauses.last['endS'] = at();
          log('resume at ${state['thermal']}');
        }
        samples.add({
          'atS': at(),
          'thermal': state['thermal'],
          'paused': reason?.name,
          'pages': pageMs.length,
          'battery': state['battery'],
          'charging': state['charging'],
          'chargeCounterUah': state['chargeCounterUah'],
        });
      }

      Future<Float32List> embed(String text) async {
        final w = Stopwatch()..start();
        final v = await worker.passage(text);
        final ms = _ms(w);
        pageMs.add(ms);
        (pageMsByThermal['${state['thermal']}'] ??= []).add(ms);
        if (pauses.isNotEmpty && pauses.last['endS'] == null) {
          mostPagesAfterPause = math.max(
            mostPagesAfterPause,
            ++pagesSincePause,
          );
        }
        final m = Memory.read();
        if (m.peakMb > highest.peakMb) highest = m;
        return v;
      }

      indexer = SemanticPageIndex(vectors, embed);
      pace();
      var stopped = false;
      final poll = Timer.periodic(const Duration(seconds: 10), (_) async {
        final next = await _state();
        if (stopped) return;
        state = next;
        pace();
        if (samples.length % 6 == 0) {
          log(
            '${(at() / 60).toStringAsFixed(1)} min: ${pageMs.length} pages, '
            '${state['thermal']}, ${pauses.length} pauses',
          );
        }
      });
      Future<void>? asking;
      var asked = 0;
      final ask = Timer.periodic(const Duration(seconds: 15), (_) {
        if (pauses.isNotEmpty && pauses.last['endS'] == null) return;
        if (asked > queryMs.length) return;
        final w = Stopwatch()..start();
        asking = worker.query(queries[asked++ % queries.length]).then((v) {
          vectors.search(v);
          queryMs.add(_ms(w));
        });
      });
      final stop = Future<void>.delayed(deadline);
      var finished = false;
      try {
        while (queue.next != null) {
          final book = queue.next!;
          final subscription = indexer
              .index(
                book,
                pdf.pages(book).toList(),
                (p) => pdf.readPages(book, p),
              )
              .listen(null);
          final done = await Future.any([
            subscription.asFuture<void>().then((_) => true),
            stop.then((_) => false),
          ]);
          if (!done) {
            await subscription.cancel();
            break;
          }
          queue.remove(book);
        }
        finished = queue.next == null;
      } finally {
        stopped = true;
        poll.cancel();
        ask.cancel();
        await asking;
      }
      if (pauses.isNotEmpty && pauses.last['endS'] == null) {
        pauses.last['endS'] = at();
      }
      final elapsedS = at();
      final cpuS = _cpuSeconds() - cpu0;
      memory['highestPeak'] = highest.toJson();
      memory['end'] = await _memory();
      final pausedS = pauses.fold<double>(
        0,
        (s, p) => s + (p['endS']! as double) - (p['startS']! as double),
      );
      const order = ['nominal', 'fair', 'serious', 'critical'];
      final thermalSeen = {for (final s in samples) '${s['thermal']}'};
      return {
        'mode': 'paced',
        'runtime': worker.runtime,
        'threads': threads,
        'cooledS': cool['waitedS'],
        'cooled': cool['cooled'],
        'minutes': elapsedS / 60,
        'finishedLibrary': finished,
        'pages': pageMs.length,
        'pagesPerHour': pageMs.length / elapsedS * 3600,
        'pagesPerRunningHour': pageMs.length / (elapsedS - pausedS) * 3600,
        'pauseCount': pauses.length,
        'pausedMinutes': pausedS / 60,
        'pauses': pauses,
        'mostPagesAfterPause': mostPagesAfterPause,
        'peakThermal': Platform.isAndroid
            ? thermalSeen.map(int.parse).reduce(math.max)
            : order.lastWhere(thermalSeen.contains),
        'pageMs': _pcts(pageMs),
        'pageMsByThermal': {
          for (final MapEntry(:key, :value) in pageMsByThermal.entries)
            key: {..._pcts(value), 'pages': value.length.toDouble()},
        },
        'queryAndScanMs': _pcts(queryMs),
        'queriesTimed': queryMs.length,
        'cpuMsPerPage': pageMs.isEmpty ? null : cpuS * 1000 / pageMs.length,
        'samples': samples,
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

/// Thrown out of an embed when memory did not come back within the wait.
final class _StayedPaused implements Exception {
  const _StayedPaused();
}
