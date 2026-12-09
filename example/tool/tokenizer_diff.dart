import 'dart:convert';
import 'dart:io';

import 'package:semf_bench/compact_tokenizer.dart';

/// dart run tool/tokenizer_diff.dart TOKENIZER_JSON BENCH_DIR
///
/// For each page where the prototype's ids differ from Hugging Face's, prints
/// the kinds of the next three tokens and the non-ASCII code points in them
/// where the two first diverge, so the mismatches can be grouped without
/// copying page text.
void main(List<String> args) {
  final json = jsonDecode(File(args[0]).readAsStringSync()) as Map;
  final vocab = [
    for (final v in (json['model'] as Map)['vocab'] as List) v[0] as String,
  ];
  final tokenizer = CompactTokenizer.read(
    CompactTokenizer.write(json.cast<String, Object?>()),
  );
  final texts = (jsonDecode(
    File('${args[1]}/texts.json').readAsStringSync(),
  ) as List).cast<String>();
  final pages =
      (jsonDecode(File('${args[1]}/tokens.json').readAsStringSync())
              as Map)['pages']
          as List;
  var mismatches = 0;
  for (var i = 0; i < texts.length; i++) {
    final expected = (pages[i] as List).cast<int>();
    final got = tokenizer.encode(texts[i]);
    var at = 0;
    while (at < expected.length && at < got.length && expected[at] == got[at]) {
      at++;
    }
    if (at == expected.length && at == got.length) continue;
    mismatches++;
    String kind(List<int> ids) => ids
        .skip(at)
        .take(3)
        .map((id) {
          if (id == tokenizer.unkId) return '<unk>';
          return vocab[id].runes.every((r) => r < 0x7F || r == 0x2581)
              ? 'ascii'
              : 'other';
        })
        .join(' ');
    String points(List<int> ids) => ids
        .skip(at)
        .take(3)
        .expand((id) => vocab[id].runes)
        .where((r) => r > 0x7E)
        .map((r) => 'U+${r.toRadixString(16).toUpperCase().padLeft(4, '0')}')
        .toSet()
        .join(',');
    stdout.writeln(
      'page $i token $at: hf [${kind(expected)}] ${points(expected)} | '
      'prototype [${kind(got)}] ${points(got)}',
    );
  }
  stdout.writeln('$mismatches of ${texts.length} pages differ');
}
