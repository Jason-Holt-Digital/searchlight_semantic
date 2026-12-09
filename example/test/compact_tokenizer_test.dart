import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:semf_bench/compact_tokenizer.dart';

void main() {
  final json = {
    'model': {
      'unk_id': 3,
      'vocab': [
        ['<s>', 0.0],
        ['<pad>', 0.0],
        ['</s>', 0.0],
        ['<unk>', 0.0],
        ['\u2581', -2.0],
        ['\u2581fire', -3.0],
        ['ball', -3.0],
        ['\u2581fireball', -4.0],
        ['\u2581f', -5.0],
        ['i', -5.0],
        ['é', -4.0],
      ],
    },
  };
  final tokenizer = CompactTokenizer.read(CompactTokenizer.write(json));

  test('looks up every piece by its UTF-8 bytes', () {
    final vocab = (json['model']!['vocab']! as List).cast<List<Object>>();
    for (var id = 0; id < vocab.length; id++) {
      final bytes = utf8.encode(vocab[id][0] as String);
      expect(tokenizer.lookup(bytes, 0, bytes.length), id);
    }
    expect(tokenizer.lookup(utf8.encode('nope'), 0, 4), -1);
  });

  test('encodes with the highest-scoring split, unknowns fused', () {
    expect(tokenizer.encode('fireball  fire'), [0, 7, 5, 2]);
    expect(tokenizer.encode('fé'), [0, 8, 10, 2]);
    expect(tokenizer.encode('fxyz'), [0, 8, 3, 2]);
  });

  test('truncates to the token limit, keeping </s>', () {
    final ids = tokenizer.encode(
      List.filled(10, 'fireball').join(' '),
      maxTokens: 5,
    );
    expect(ids, [0, 7, 7, 7, 2]);
  });

  test('rejects a file that is not a compact tokenizer', () {
    expect(() => CompactTokenizer.read(Uint8List(40)), throwsFormatException);
  });
}
