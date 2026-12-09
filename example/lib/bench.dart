import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:semf_bench/compact_tokenizer.dart';
import 'package:semf_bench/e5_session.dart';
import 'package:semf_bench/memory.dart';

/// Entry point of the worker isolate started with `Isolate.spawn`.
/// Message: [SendPort, directory, mode, ...params]. Sends progress lines as
/// strings and the result as one map.
Future<void> benchWorker(List<Object?> message) async {
  final port = message[0]! as SendPort;
  final dir = message[1]! as String;
  final mode = message[2]! as String;
  final params = message.skip(3).cast<String>().toList();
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
      'oom' => bench.outOfMemory(int.parse(params[0])),
      'killtest' => await bench.killTest(),
      'status' => bench.status(),
      _ => throw ArgumentError('unknown mode $mode'),
    };
    port.send(result);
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
  /// the given memory options, 300 pages one per call, 40 queries, release,
  /// and a reload.
  Future<Map<String, Object?>> embed({
    required bool arena,
    required bool pattern,
  }) async {
    final tokens = _tokens();
    final pages = _ids(tokens['pages']);
    final queries = _ids(tokens['queries']);
    final memory = <String, Object?>{'start': Memory.read().toJson()};
    final tokenizer = CompactTokenizer.read(
      File('$_assets/tokenizer.bin').readAsBytesSync(),
    );
    memory['tokenizerLoaded'] = Memory.read().toJson();
    _writeMarker();
    var w = Stopwatch()..start();
    final session = E5Session.load(
      '$_assets/model_quantized.onnx',
      arena: arena,
      pattern: pattern,
    );
    final loadMs = _ms(w);
    memory['modelLoaded'] = Memory.read().toJson();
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
    memory['afterPages'] = Memory.read().toJson();
    memory['highestCurrentDuringPagesMb'] = highest;
    final queryMs = <double>[];
    for (final ids in queries) {
      w = Stopwatch()..start();
      session.embed(ids);
      queryMs.add(_ms(w));
    }
    session.release();
    memory['released'] = Memory.read().toJson();
    await Future<void>.delayed(const Duration(seconds: 2));
    memory['released2s'] = Memory.read().toJson();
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
    memory['reloaded'] = Memory.read().toJson();
    again.release();
    memory['releasedAgain'] = Memory.read().toJson();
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

  /// SEM-F question 6: fill memory until the OS reports at most [targetMb]
  /// available, then load the model and embed one page under the marker.
  Map<String, Object?> outOfMemory(int targetMb) {
    const chunk = 32 << 20;
    final ballast = <Pointer<Uint64>>[];
    var seed = 0x9E3779B97F4A7C15;
    final steps = <Map<String, Object?>>[];
    while (true) {
      final m = Memory.read();
      steps.add({'ballastMb': ballast.length * 32, ...m.toJson()});
      log(
        'ballast ${ballast.length * 32} MB available ${m.availableMb} '
        'current ${m.currentMb}',
      );
      if (m.availableMb! <= targetMb) break;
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
    _writeMarker();
    log('loading with ${Memory.read().availableMb} MB available');
    String outcome;
    try {
      final session = E5Session.load(
        '$_assets/model_quantized.onnx',
        arena: true,
        pattern: true,
      );
      log('loaded ${jsonEncode(Memory.read().toJson())}');
      final tokens = _ids(_tokens()['pages']);
      session.embed(tokens.first);
      log('embedded ${jsonEncode(Memory.read().toJson())}');
      _marker.deleteSync();
      session.release();
      outcome = 'survived';
    } on Object catch (e) {
      log('ort error $e');
      outcome = 'error: $e';
    }
    ballast.forEach(malloc.free);
    log('oom outcome $outcome');
    return {
      'mode': 'oom',
      'targetMb': targetMb,
      'outcome': outcome,
      'steps': steps,
      'end': Memory.read().toJson(),
    };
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
