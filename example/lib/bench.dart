import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:semf_bench/compact_tokenizer.dart';
import 'package:semf_bench/e5_session.dart';
import 'package:semf_bench/memory.dart';

/// Entry point of the worker isolate started with `Isolate.spawn`.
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
      'bench' => await bench.embed(
        arena: params[0] == '1',
        pattern: params[1] == '1',
      ),
      'tok' => bench.tokenizer(json: params[0] == 'json'),
      'oom' => await bench.outOfMemory(int.parse(params[0])),
      'killtest' => await bench.killTest(),
      'status' => bench.status(),
      _ => throw ArgumentError('unknown mode $mode'),
    };
    port.send({...result, 'runtime': E5Session.runtime()});
  } on Object catch (e, s) {
    log('error $e');
    port.send({'error': '$e', 'stack': '$s'});
  }
}

final class Bench {
  Bench(this.dir, this.log);

  final String dir;
  final void Function(String) log;

  String get _assets => '$dir/bench';
  File get _marker => File('$dir/semf_loading.marker');

  Map<String, Object?> _tokens() =>
      jsonDecode(File('$_assets/tokens.json').readAsStringSync())
          as Map<String, Object?>;

  static List<List<int>> _ids(Object? list) => [
    for (final ids in list! as List) (ids as List).cast<int>(),
  ];

  static Map<String, double> _pcts(List<double> xs) {
    final s = [...xs]..sort();
    double at(double q) => s[((s.length - 1) * q).round()];
    return {'p50': at(.5), 'p90': at(.9), 'p99': at(.99), 'max': s.last};
  }

  static double _ms(Stopwatch w) => w.elapsedMicroseconds / 1000;

  void _writeMarker() =>
      _marker.writeAsStringSync(DateTime.now().toIso8601String(), flush: true);

  /// SEM-F questions 1, 2, 5 and the release half of 6: one session with
  /// the given memory options, 300 pages one per call, 40 queries, release
  /// with samples 2, 10 and 30 s later, and a reload.
  Future<Map<String, Object?>> embed({
    required bool arena,
    required bool pattern,
  }) async {
    final tokens = _tokens();
    final pages = _ids(tokens['pages']);
    final queries = _ids(tokens['queries']);
    final memory = <String, Object?>{'start': await _memory()};
    final tokenizer = CompactTokenizer.read(
      File('$_assets/tokenizer.bin').readAsBytesSync(),
    );
    memory['tokenizerLoaded'] = await _memory();
    _writeMarker();
    var w = Stopwatch()..start();
    final session = E5Session.load(
      '$_assets/model_quantized.onnx',
      arena: arena,
      pattern: pattern,
    );
    final loadMs = _ms(w);
    memory['modelLoaded'] = await _memory();
    log('loaded in ${loadMs.round()} ms');
    session.embed(pages.first);
    _marker.deleteSync();
    final pageMs = <double>[];
    final vectors = <List<double>>[];
    var highest = 0;
    for (final ids in pages) {
      w = Stopwatch()..start();
      final v = session.embed(ids);
      pageMs.add(_ms(w));
      if (vectors.length < 50) vectors.add(v.toList());
      final m = Memory.read();
      if (m.currentMb > highest) highest = m.currentMb;
      if (pageMs.length % 50 == 0) log('page ${pageMs.length}');
    }
    memory['afterPages'] = await _memory();
    memory['highestCurrentDuringPagesMb'] = highest;
    final queryMs = <double>[];
    for (final ids in queries) {
      w = Stopwatch()..start();
      session.embed(ids);
      queryMs.add(_ms(w));
    }
    session.release();
    memory.addAll(await _releaseSamples());
    w = Stopwatch()..start();
    final again = E5Session.load(
      '$_assets/model_quantized.onnx',
      arena: arena,
      pattern: pattern,
    );
    final reloadMs = _ms(w);
    w = Stopwatch()..start();
    again.embed(pages.first);
    final firstEmbedAfterReloadMs = _ms(w);
    memory['reloaded'] = await _memory();
    again.release();
    memory['releasedAgain'] = await _memory();
    return {
      'mode': 'bench',
      'arena': arena,
      'memPattern': pattern,
      'threads': 2,
      'tokenizerPieces': tokenizer.length,
      'loadMs': loadMs,
      'reloadMs': reloadMs,
      'firstEmbedAfterReloadMs': firstEmbedAfterReloadMs,
      'pages': pageMs.length,
      'pageTokensP50': _pcts([
        for (final p in pages) p.length.toDouble(),
      ])['p50'],
      'pageMs': _pcts(pageMs),
      'queryMs': _pcts(queryMs),
      'memory': memory,
      'vectors': vectors,
    };
  }

  /// SEM-F question 3: load time and memory of `tokenizer.json` parsed as
  /// JSON against the compact file, plus the compact prototype's encode
  /// speed and how often it already matches Hugging Face's ids.
  Map<String, Object?> tokenizer({required bool json}) {
    final before = Memory.read();
    final w = Stopwatch()..start();
    Object? loaded;
    if (json) {
      loaded = jsonDecode(File('$_assets/tokenizer.json').readAsStringSync());
    } else {
      loaded = CompactTokenizer.read(
        File('$_assets/tokenizer.bin').readAsBytesSync(),
      );
    }
    final loadMs = _ms(w);
    final after = Memory.read();
    final result = <String, Object?>{
      'mode': 'tok',
      'format': json ? 'json' : 'compact',
      'loadMs': loadMs,
      'before': before.toJson(),
      'after': after.toJson(),
    };
    if (loaded is CompactTokenizer) {
      final texts = (jsonDecode(
        File('$_assets/texts.json').readAsStringSync(),
      ) as List).cast<String>();
      final expected = _ids(_tokens()['pages']);
      final encodeMs = <double>[];
      var exact = 0;
      for (var i = 0; i < texts.length; i++) {
        final t = Stopwatch()..start();
        final ids = loaded.encode(texts[i]);
        encodeMs.add(_ms(t));
        if (_same(ids, expected[i])) exact++;
      }
      result['encodeMs'] = _pcts(encodeMs);
      result['exactMatches'] = exact;
      result['texts'] = texts.length;
    } else {
      result['entries'] = (loaded! as Map).length;
    }
    return result;
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// SEM-F question 6: fill memory with incompressible ballast until the OS
  /// reports at most [targetMb] available (ActivityManager's availMem on
  /// Android, `os_proc_available_memory` on iOS), then load the model with
  /// the recommended options (arena on, memory pattern off), embed every
  /// page under the marker, release, and sample memory 2, 10 and 30 s later
  /// with the ballast still held.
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
      final pages = _ids(_tokens()['pages']);
      final memory = <String, Object?>{'beforeLoad': await _memory()};
      _writeMarker();
      log(
        'loading with ${_available(memory['beforeLoad']! as Map)} MB available',
      );
      final session = E5Session.load(
        '$_assets/model_quantized.onnx',
        arena: true,
        pattern: false,
      );
      memory['modelLoaded'] = await _memory();
      log('loaded ${jsonEncode(memory['modelLoaded'])}');
      final pageMs = <double>[];
      int? lowest;
      for (final ids in pages) {
        final w = Stopwatch()..start();
        session.embed(ids);
        pageMs.add(_ms(w));
        if (pageMs.length % 50 == 0 || pageMs.length == pages.length) {
          final m = await _memory();
          lowest = math.min(lowest ?? _available(m), _available(m));
          log('page ${pageMs.length} ${jsonEncode(m)}');
        }
      }
      _marker.deleteSync();
      memory
        ..['afterPages'] = await _memory()
        ..['lowestAvailableDuringPagesMb'] = lowest;
      session.release();
      memory.addAll(await _releaseSamples());
      log('oom outcome survived');
      return {
        'mode': 'oom',
        'targetMb': targetMb,
        'arena': true,
        'memPattern': false,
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

  /// Loads and releases the model in a loop under the marker, for an
  /// external `kill -9`. Stops by itself after two minutes.
  Future<Map<String, Object?>> killTest() async {
    final tokens = _ids(_tokens()['pages']);
    _writeMarker();
    final end = DateTime.now().add(const Duration(minutes: 2));
    var loads = 0;
    while (DateTime.now().isBefore(end)) {
      log('killtest load ${loads + 1}');
      E5Session.load(
          '$_assets/model_quantized.onnx',
          arena: true,
          pattern: true,
        )
        ..embed(tokens.first)
        ..release();
      loads++;
      await Future<void>.delayed(Duration.zero);
    }
    return {'mode': 'killtest', 'loads': loads, 'killed': false};
  }

  /// Reports the marker and the end of the progress log after a relaunch.
  Map<String, Object?> status() {
    final progress = File('$dir/progress.log');
    final lines = progress.existsSync()
        ? progress.readAsLinesSync()
        : const <String>[];
    return {
      'mode': 'status',
      'markerPresent': _marker.existsSync(),
      'marker': _marker.existsSync() ? _marker.readAsStringSync() : null,
      'progressTail': lines
          .skip(lines.length > 40 ? lines.length - 40 : 0)
          .toList(),
    };
  }
}
