@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:test/test.dart';

import 'package:searchlight_semantic/src/e5_tokenizer.dart' show pad4;

import '../tool/tokenizer/compact.dart';

/// [compact] with every slot of its piece table taken.
Uint8List _fullTable(Uint8List compact) {
  final bytes = Uint8List.fromList(compact);
  final data = ByteData.sublistView(bytes);
  final n = data.getUint32(8, Endian.little);
  final tableSize = data.getUint32(16, Endian.little);
  final start =
      32 + 8 * n + 4 * (n + 1) + pad4(data.getUint32(12, Endian.little));
  for (var slot = 0; slot < tableSize; slot++) {
    data.setInt32(start + 4 * slot, slot % n, Endian.little);
  }
  return bytes;
}

void main() {
  late final Map<String, Object?> json;
  late final Uint8List compact;

  setUpAll(() {
    final file = File('test/parity/.cache/tokenizer.json');
    if (!file.existsSync()) {
      fail('missing ${file.path}: run tool/parity/fetch_tokenizer.sh');
    }
    json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    compact = writeCompact(json);
  });

  test('encodes with <s> and </s> and the XLM-R ids', () {
    final tokenizer = E5Tokenizer.read(compact);
    expect(tokenizer.encode(''), [0, 2]);
    expect(tokenizer.encode('query: '), [0, 41, 1294, 12, 6, 2]);
    expect(tokenizer.encode('passage: <s> x'), [0, 46692, 12, 6, 0, 1022, 2]);
  });

  test('truncates to 512 ids and keeps </s>', () {
    final ids = E5Tokenizer.read(compact).encode('passage: ${'word ' * 600}');
    expect(ids, hasLength(E5Tokenizer.maxTokens));
    expect(ids.first, 0);
    expect(ids.last, 2);
  });

  test('reads bytes that are not 8-byte aligned', () {
    final buffer = Uint8List(compact.length + 4)
      ..setRange(4, 4 + compact.length, compact);
    final view = Uint8List.sublistView(buffer, 4);
    expect(
      E5Tokenizer.read(view).encode('query: hello'),
      E5Tokenizer.read(compact).encode('query: hello'),
    );
  });

  test('rejects bytes that are not a compact tokenizer file', () {
    Uint8List changed(int offset, int value) =>
        Uint8List.fromList(compact)..[offset] = value;
    for (final bytes in [
      Uint8List(0),
      Uint8List(64),
      changed(0, 0),
      changed(4, 1),
      Uint8List.sublistView(compact, 0, compact.length - 1),
      _fullTable(compact),
    ]) {
      expect(() => E5Tokenizer.read(bytes), throwsFormatException);
    }
  });

  test('the converter ignores JSON key order', () {
    final reordered = jsonDecode(jsonEncode(json)) as Map<String, Object?>;
    final normalizers =
        (reordered['normalizer']! as Map)['normalizers'] as List;
    normalizers[1] = {
      'content': ' ',
      'pattern': {'Regex': ' {2,}'},
      'type': 'Replace',
    };
    expect(writeCompact(reordered), compact);
  });

  test('the converter refuses a different pipeline', () {
    Map<String, Object?> copy() =>
        jsonDecode(jsonEncode(json)) as Map<String, Object?>;
    final lowercase = copy()..['normalizer'] = {'type': 'Lowercase'};
    final noPrefix = copy();
    (noPrefix['pre_tokenizer']! as Map)['add_prefix_space'] = false;
    final byteFallback = copy();
    (byteFallback['model']! as Map)['byte_fallback'] = true;
    final firstOnly = copy();
    (firstOnly['pre_tokenizer']! as Map)['prepend_scheme'] = 'first';
    final otherBos = copy();
    ((otherBos['post_processor']! as Map)['special_tokens']
        as Map)['<s>']['ids'] = [
      1,
    ];
    for (final tokenizer in [
      lowercase,
      noPrefix,
      byteFallback,
      firstOnly,
      otherBos,
    ]) {
      expect(() => writeCompact(tokenizer), throwsFormatException);
    }
  });
}
