import 'dart:convert';
import 'dart:io';

import 'package:searchlight_pdf/searchlight_pdf.dart';

/// dart run tool/sample_pages.dart CORPUS_DIR OUT_JSONL
///
/// The SL-5 trial's sample: every 35th non-blank page of the `pdftotext`
/// corpus (files sorted by name, pages split on form feeds), 300 pages.
void main(List<String> args) {
  final files =
      Directory(args[0])
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.txt'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final pages = <Map<String, Object>>[];
  for (final file in files) {
    final book = file.uri.pathSegments.last.replaceAll('.txt', '');
    final raw = file.readAsStringSync().split('\f');
    for (var i = 0; i < raw.length; i++) {
      final text = normalizePdfPageText(raw[i]).text;
      if (text.isNotEmpty) {
        pages.add({'book': book, 'page': i + 1, 'text': text});
      }
    }
  }
  final sample = [for (var i = 0; i < pages.length; i += 35) pages[i]]
      .take(300);
  File(args[1]).writeAsStringSync(sample.map(jsonEncode).join('\n'));
  stdout.writeln('${pages.length} pages, ${sample.length} sampled');
}
