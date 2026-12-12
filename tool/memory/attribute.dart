import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';

/// Where indexing memory goes on a Mac: one arm per process, so each peak
/// is its own.
///
///     dart run tool/memory/attribute.dart ARM PAGES MODEL OUT.json [LIMIT]
///
/// Arms: `tokenizer` (the compact tokenizer on this isolate), `load` (the
/// worker and one embed), `read` (every page read through
/// `PdfPageIndex.readPages`, text dropped), `fake` (`SemanticPageIndex` over
/// the library with an embedder that returns a fixed vector), `ort` (the
/// worker embedding the first LIMIT library pages, read up front), `full`
/// (`SemanticPageIndex` with the worker). Memory is `phys_footprint` and its
/// lifetime peak, sampled after each book.
Future<void> main(List<String> args) async {
  final [arm, pagesDir, modelDir, out, ...rest] = args;
  final limit = rest.isEmpty ? 1 << 30 : int.parse(rest.first);
  final model = E5Model(modelDir);
  final samples = <Map<String, Object?>>[];
  void sample(String at, [Map<String, Object?> extra = const {}]) =>
      samples.add({'at': at, ..._footprint(), ...extra});

  await Future<void>.delayed(const Duration(seconds: 2));
  sample('start');
  final clock = Stopwatch()..start();
  var pagesDone = 0;
  switch (arm) {
    case 'tokenizer':
      final t = E5Tokenizer.read(File(model.tokenizerPath).readAsBytesSync());
      sample('loaded', {'ids': t.encode('passage: x').length});
    case 'load':
      final worker = await EmbedWorker.start(model);
      sample('started');
      await worker.passage('warm up');
      sample('firstEmbed');
      await worker.close();
      sample('closed');
    case 'read':
      final pdf = PdfPageIndex.disk(pagesDir);
      sample('opened');
      var chars = 0;
      for (final book in pdf.bookIds.toList()..sort()) {
        final pages = pdf.pages(book);
        for (var i = 0; i < pages.length; i += SemanticPageIndex.batchSize) {
          final batch = pages.sublist(
            i,
            (i + SemanticPageIndex.batchSize).clamp(0, pages.length),
          );
          for (final text in pdf.readPages(book, batch).values) {
            chars += text.length;
            pagesDone++;
          }
        }
        if (pagesDone >= limit) break;
      }
      sample('read', {'chars': chars});
    case 'fake' || 'full':
      final pdf = PdfPageIndex.disk(pagesDir);
      sample('opened');
      final worker = arm == 'full' ? await EmbedWorker.start(model) : null;
      if (worker != null) sample('started');
      final dir = Directory.systemTemp.createTempSync('mem13_vectors');
      final vectors = VectorCollection.open(
        dir.path,
        spec: SemanticPageIndex.spec(worker?.runtime ?? 'fake'),
      );
      final fixed = Float32List(E5Model.dims)..[0] = 1;
      final indexer = SemanticPageIndex(
        vectors,
        worker?.passage ?? (_) async => fixed,
      );
      for (final book in pdf.bookIds.toList()..sort()) {
        final pages = pdf.pages(book).take(limit - pagesDone).toList();
        await indexer
            .index(book, pages, (p) => pdf.readPages(book, p))
            .drain<void>();
        pagesDone += pages.length;
        sample('book', {'pages': pagesDone});
        if (pagesDone >= limit) break;
      }
      await worker?.close();
      sample('closed');
      dir.deleteSync(recursive: true);
    case 'ort':
      final pdf = PdfPageIndex.disk(pagesDir);
      final texts = <String>[];
      for (final book in pdf.bookIds.toList()..sort()) {
        texts.addAll(pdf.readPages(book, pdf.pages(book)).values);
        if (texts.length >= limit) break;
      }
      sample('textsRead', {'pages': texts.length});
      final worker = await EmbedWorker.start(model);
      sample('started');
      for (final text in texts.take(limit)) {
        await worker.passage(text);
        if (++pagesDone % 500 == 0) sample('pages', {'pages': pagesDone});
      }
      sample('embedded', {'pages': pagesDone});
      await worker.close();
      sample('closed');
    default:
      throw ArgumentError('unknown arm $arm');
  }
  await Future<void>.delayed(const Duration(seconds: 2));
  sample('end');
  final start = samples.first;
  final result = {
    'arm': arm,
    'pages': pagesDone,
    'seconds': clock.elapsedMilliseconds / 1000,
    'addedPeakMb':
        (samples.last['peakMb']! as int) - (start['currentMb']! as int),
    'samples': samples,
  };
  File(out).writeAsStringSync(jsonEncode(result));
  stdout.writeln(
    '$arm: added peak ${result['addedPeakMb']} MB, '
    '${samples.map((s) => '${s['at']}=${s['currentMb']}/${s['peakMb']}').join(' ')}',
  );
}

final _process = DynamicLibrary.process();
final _taskInfo = _process
    .lookupFunction<
      Int32 Function(Uint32, Int32, Pointer<Uint8>, Pointer<Uint32>),
      int Function(int, int, Pointer<Uint8>, Pointer<Uint32>)
    >('task_info');
final _self = _process.lookup<Uint32>('mach_task_self_');

// task_vm_info_data_t: phys_footprint at byte 144, its lifetime peak at 168.
Map<String, int> _footprint() {
  final buffer = calloc<Uint8>(1024);
  final count = calloc<Uint32>()..value = 256;
  try {
    final kr = _taskInfo(_self.value, 22, buffer, count);
    if (kr != 0) throw StateError('task_info failed: $kr');
    final data = buffer.cast<Uint64>();
    return {'currentMb': data[144 ~/ 8] >> 20, 'peakMb': data[168 ~/ 8] >> 20};
  } finally {
    calloc
      ..free(buffer)
      ..free(count);
  }
}
