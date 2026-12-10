@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:test/test.dart';

import '../../tool/tokenizer/compact.dart';

/// Ids from Hugging Face `tokenizers`, written by `tool/parity/generate.py`.
/// `tool/parity/fetch_tokenizer.sh` downloads the pinned `tokenizer.json`.
void main() {
  final tokenizerJson = File('test/parity/.cache/tokenizer.json');
  late final E5Tokenizer tokenizer;
  late final Map<String, Object?> fixtures;

  setUpAll(() {
    if (!tokenizerJson.existsSync()) {
      fail('missing ${tokenizerJson.path}: run tool/parity/fetch_tokenizer.sh');
    }
    tokenizer = E5Tokenizer.read(
      writeCompact(
        jsonDecode(tokenizerJson.readAsStringSync()) as Map<String, Object?>,
      ),
    );
    fixtures = jsonDecode(
      utf8.decode(
        gzip.decode(File('test/parity/fixtures.json.gz').readAsBytesSync()),
      ),
    ) as Map<String, Object?>;
  });

  test('the fixtures were generated from the tokenizer file loaded here', () {
    expect(
      sha256.convert(tokenizerJson.readAsBytesSync()).toString(),
      fixtures['tokenizerSha256'],
    );
  });

  test('ids equal Hugging Face tokenizers on every fixture text', () {
    final cases = (fixtures['cases']! as List).cast<Map<String, Object?>>();
    expect(cases.length, greaterThanOrEqualTo(10000));
    final failures = <String>[];
    for (final c in cases) {
      for (final prefix in ['query', 'passage']) {
        final got = tokenizer.encode('$prefix: ${c['text']}');
        final want = (c[prefix]! as List).cast<int>();
        if (!_equal(got, want)) {
          var at = 0;
          while (at < got.length && at < want.length && got[at] == want[at]) {
            at++;
          }
          failures.add(
            '${c['source']} ($prefix): first difference at id $at, '
            'got ${got.skip(at).take(5).toList()}, '
            'want ${want.skip(at).take(5).toList()}',
          );
        }
      }
    }
    expect(failures, isEmpty, reason: failures.take(30).join('\n'));
  });
}

bool _equal(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
