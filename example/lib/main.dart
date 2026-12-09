import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:semf_bench/bench.dart';
import 'package:semf_bench/memory.dart';

const _device = MethodChannel('semf/device');

void main() => runApp(
  const Directionality(textDirection: TextDirection.ltr, child: BenchPage()),
);

class BenchPage extends StatefulWidget {
  const BenchPage({super.key});

  @override
  State<BenchPage> createState() => _BenchPageState();
}

class _BenchPageState extends State<BenchPage> {
  final _log = <String>[];

  void _say(String line) {
    debugPrint('SEMF $line');
    if (mounted) setState(() => _log.add(line));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    final args = (await _device.invokeListMethod<String>('args'))!;
    final dir = (await _device.invokeMethod<String>('dir'))!;
    final command = args.isEmpty ? ['bench', '1', '1'] : args;
    try {
      await _bench(dir, command);
    } on Object catch (e) {
      _say('error $e');
      _write(dir, command, {
        'command': command,
        'worker': {'error': '$e'},
      });
    }
  }

  File _write(String dir, List<String> command, Map<String, Object?> result) {
    final out = Directory('$dir/results')..createSync(recursive: true);
    final name =
        '${command.join('-')}-${DateTime.now().millisecondsSinceEpoch}';
    return File('${out.path}/$name.json')
      ..writeAsStringSync(jsonEncode(result));
  }

  Future<void> _bench(String dir, List<String> command) async {
    _say('mode ${command.join(' ')} dir $dir');
    await _device.invokeMethod<void>('keepAwake', true);
    final result = <String, Object?>{
      'platform': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'cpus': Platform.numberOfProcessors,
      'command': command,
      'stateStart': await _device.invokeMethod<Object?>('state'),
      'appStart': Memory.read().toJson(),
    };
    PdfDocument? pdf;
    PdfImage? image;
    if (command.first == 'bench') {
      await pdfrxFlutterInitialize();
      pdf = await PdfDocument.openFile('$dir/bench/srd-5.1.pdf');
      final page = pdf.pages.first;
      image = await page.render(
        fullWidth: page.width * 2,
        fullHeight: page.height * 2,
      );
      result['pdfOpen'] = Memory.read().toJson();
      _say('pdf open, ${pdf.pages.length} pages');
    }

    // The UI isolate keeps a 16 ms timer; its longest gap shows whether the
    // worker ever blocks it.
    var last = DateTime.now();
    var maxGap = Duration.zero;
    var gapsOver50 = 0;
    final heartbeat = Timer.periodic(const Duration(milliseconds: 16), (_) {
      final now = DateTime.now();
      final gap = now.difference(last);
      if (gap > maxGap) maxGap = gap;
      if (gap.inMilliseconds > 50) gapsOver50++;
      last = now;
    });

    final port = ReceivePort();
    final errors = ReceivePort();
    final done = Completer<Map<Object?, Object?>>();
    port.listen((message) {
      if (message is String) _say(message);
      if (message is Map) done.complete(message);
    });
    errors.listen((e) {
      if (!done.isCompleted) done.complete({'error': '$e'});
    });
    await Isolate.spawn(
      benchWorker,
      [port.sendPort, RootIsolateToken.instance!, dir, ...command],
      onError: errors.sendPort,
      debugName: 'semf-worker',
    );
    final worker = await done.future;
    heartbeat.cancel();
    port.close();
    errors.close();
    result
      ..['worker'] = worker
      ..['uiMaxGapMs'] = maxGap.inMicroseconds / 1000
      ..['uiGapsOver50ms'] = gapsOver50
      ..['stateEnd'] = await _device.invokeMethod<Object?>('state');
    image?.dispose();
    await pdf?.dispose();
    final file = _write(dir, command, result);
    await _device.invokeMethod<void>('keepAwake', false);
    _say('DONE ${file.path}');
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xFFFFFFFF),
    child: SafeArea(
      child: DefaultTextStyle(
        style: const TextStyle(color: Color(0xFF000000), fontSize: 12),
        child: ListView(
          children: [
            const Text('SEM-F Bench Test', style: TextStyle(fontSize: 18)),
            for (final l in _log) Text(l),
          ],
        ),
      ),
    ),
  );
}
