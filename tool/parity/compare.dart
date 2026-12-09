import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:searchlight_semantic/searchlight_semantic.dart';

/// Compares `E5Tokenizer` with Hugging Face ids and times it.
///
///     dart run tool/parity/compare.dart TOKENIZER_FILE IDS_JSONL [OUT_JSON]
///
/// TOKENIZER_FILE is a compact file from `tool/tokenizer/compact.dart`.
/// IDS_JSONL is the output of `generate.py pages`: one `{text, ids}` per
/// line. Prints how many texts give equal ids and, for the rest, only the
/// line number and the first differing position, never text. Then encodes
/// every text again, timing each, and reports p50, p99 and max.
void main(List<String> args) {
  final loadWatch = Stopwatch()..start();
  final bytes = File(args[0]).readAsBytesSync();
  final tokenizer = E5Tokenizer.read(bytes);
  final loadMs = loadWatch.elapsedMicroseconds / 1000;

  final lines = File(args[1]).readAsLinesSync();
  final texts = <String>[];
  var equal = 0;
  for (var i = 0; i < lines.length; i++) {
    final row = jsonDecode(lines[i]) as Map<String, Object?>;
    final text = row['text']! as String;
    texts.add(text);
    final want = (row['ids']! as List).cast<int>();
    final got = tokenizer.encode(text);
    var at = 0;
    while (at < got.length && at < want.length && got[at] == want[at]) {
      at++;
    }
    if (at == got.length && at == want.length) {
      equal++;
    } else {
      stdout.writeln('line ${i + 1}: first difference at id $at');
    }
  }

  final micros = Float64List(texts.length);
  final watch = Stopwatch()..start();
  for (var i = 0; i < texts.length; i++) {
    final start = watch.elapsedMicroseconds;
    tokenizer.encode(texts[i]);
    micros[i] = (watch.elapsedMicroseconds - start).toDouble();
  }
  micros.sort();
  double percentile(double p) =>
      micros[((micros.length - 1) * p).round()] / 1000;
  final report = {
    'texts': texts.length,
    'equal': equal,
    'fileBytes': bytes.length,
    'loadMs': loadMs,
    'p50Ms': percentile(0.5),
    'p99Ms': percentile(0.99),
    'maxMs': micros.last / 1000,
    'totalMs': watch.elapsedMicroseconds / 1000,
    'machine': {
      'os': Platform.operatingSystemVersion,
      'cores': Platform.numberOfProcessors,
      'dart': Platform.version,
    },
  };
  final json = const JsonEncoder.withIndent('  ').convert(report);
  if (args.length > 2) File(args[2]).writeAsStringSync('$json\n');
  stdout.writeln(json);
}
