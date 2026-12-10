import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:searchlight_semantic/src/e5_tokenizer.dart';

/// Writes the compact tokenizer file that `E5Tokenizer.read` views.
///
///     dart run tool/tokenizer/compact.dart TOKENIZER_JSON OUT
///
/// TOKENIZER_JSON is multilingual-e5-small's `tokenizer.json`. The tool
/// refuses any other pipeline, because `E5Tokenizer` implements only this
/// one.
void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: compact.dart TOKENIZER_JSON OUT');
    exit(64);
  }
  final json = jsonDecode(File(args[0]).readAsStringSync());
  final bytes = writeCompact(json as Map<String, Object?>);
  File(args[1]).writeAsBytesSync(bytes);
  stdout.writeln('${args[1]}: ${bytes.length} bytes');
}

/// The compact file for a decoded `tokenizer.json`.
///
/// Layout, little-endian: a 32-byte header (magic, version, piece count n,
/// blob bytes, table size, unknown id, trie units, normalized bytes);
/// scores f64[n]; offsets u32[n + 1] into the blob; the UTF-8 blob of
/// pieces, padded to 4 bytes; an open-addressing table i32[size] of piece
/// ids (-1 empty) keyed by FNV-1a; the normalizer's double-array trie
/// u32[units]; its NUL-separated replacement strings.
Uint8List writeCompact(Map<String, Object?> tokenizer) {
  _checkPipeline(tokenizer);
  final model = tokenizer['model']! as Map<String, Object?>;
  final vocab = (model['vocab']! as List).cast<List<Object?>>();
  final pieces = [for (final v in vocab) utf8.encode(v[0]! as String)];
  final n = pieces.length;
  final blobBytes = pieces.fold<int>(0, (sum, p) => sum + p.length);
  var tableSize = 1;
  while (tableSize < n * 2) {
    tableSize <<= 1;
  }
  final charsmap = base64.decode(_precompiledMap(tokenizer));
  final charsmapData = ByteData.sublistView(charsmap);
  final trieBytes = charsmapData.getUint32(0, Endian.little);
  final trieUnits = trieBytes ~/ 4;
  final normalized = Uint8List.sublistView(charsmap, 4 + trieBytes);

  final out = Uint8List(
    compactLength(n, blobBytes, tableSize, trieUnits, normalized.length),
  );
  final data = ByteData.sublistView(out);
  final header = [
    compactMagic,
    compactVersion,
    n,
    blobBytes,
    tableSize,
    model['unk_id']! as int,
    trieUnits,
    normalized.length,
  ];
  for (var i = 0; i < header.length; i++) {
    data.setUint32(4 * i, header[i], Endian.little);
  }
  var at = compactHeaderBytes;
  for (final v in vocab) {
    data.setFloat64(at, (v[1]! as num).toDouble(), Endian.little);
    at += 8;
  }
  final blobStart = at + 4 * (n + 1);
  var offset = 0;
  for (var i = 0; i <= n; i++) {
    data.setUint32(at + 4 * i, offset, Endian.little);
    if (i == n) break;
    out.setRange(
      blobStart + offset,
      blobStart + offset + pieces[i].length,
      pieces[i],
    );
    offset += pieces[i].length;
  }
  at = blobStart + pad4(blobBytes);
  final table = Int32List(tableSize)..fillRange(0, tableSize, -1);
  for (var id = 0; id < n; id++) {
    var hash = fnvBasis;
    for (final b in pieces[id]) {
      hash = fnvStep(hash, b);
    }
    var slot = hash & (tableSize - 1);
    while (table[slot] >= 0) {
      slot = (slot + 1) & (tableSize - 1);
    }
    table[slot] = id;
  }
  for (final id in table) {
    data.setInt32(at, id, Endian.little);
    at += 4;
  }
  out.setRange(at, at + trieBytes, charsmap, 4);
  at += trieBytes;
  out.setRange(at, at + normalized.length, normalized);
  return out;
}

String _precompiledMap(Map<String, Object?> tokenizer) {
  final normalizers =
      (tokenizer['normalizer']! as Map<String, Object?>)['normalizers']!
          as List;
  return (normalizers[0] as Map<String, Object?>)['precompiled_charsmap']!
      as String;
}

/// Deep equality of decoded JSON, ignoring map key order.
bool _same(Object? a, Object? b) => switch ((a, b)) {
  (final Map a, final Map b) =>
    a.length == b.length &&
        a.keys.every((k) => b.containsKey(k) && _same(a[k], b[k])),
  (final List a, final List b) =>
    a.length == b.length &&
        Iterable.generate(a.length).every((i) => _same(a[i], b[i])),
  _ => a == b,
};

void _checkPipeline(Map<String, Object?> tokenizer) {
  void expect(bool ok, String what) {
    if (!ok) throw FormatException('unsupported tokenizer.json: $what');
  }

  final added = tokenizer['added_tokens']! as List;
  expect(
    added.length == e5AddedTokens.length &&
        added.every(
          (t) =>
              t is Map &&
              e5AddedTokens[t['content']] == t['id'] &&
              t['single_word'] == false &&
              t['lstrip'] == false &&
              t['rstrip'] == false &&
              t['normalized'] == false,
        ),
    'added tokens',
  );
  final normalizer = tokenizer['normalizer'];
  expect(
    normalizer is Map &&
        normalizer['type'] == 'Sequence' &&
        normalizer['normalizers'] is List &&
        (normalizer['normalizers'] as List).length == 2 &&
        _same((normalizer['normalizers'] as List)[1], {
          'type': 'Replace',
          'pattern': {'Regex': ' {2,}'},
          'content': ' ',
        }) &&
        ((normalizer['normalizers'] as List)[0] as Map)['type'] ==
            'Precompiled',
    'normalizer',
  );
  final pre = tokenizer['pre_tokenizer'];
  expect(
    pre is Map &&
        pre['type'] == 'Metaspace' &&
        pre['replacement'] == '\u2581' &&
        pre['add_prefix_space'] != false &&
        (pre['prepend_scheme'] ?? 'always') == 'always' &&
        pre['split'] != false,
    'pre-tokenizer',
  );
  final post = tokenizer['post_processor'];
  expect(
    post is Map &&
        post['type'] == 'TemplateProcessing' &&
        _same(post['single'], [
          {
            'SpecialToken': {'id': '<s>', 'type_id': 0},
          },
          {
            'Sequence': {'id': 'A', 'type_id': 0},
          },
          {
            'SpecialToken': {'id': '</s>', 'type_id': 0},
          },
        ]) &&
        _same((post['special_tokens'] as Map?)?['<s>']?['ids'], [0]) &&
        _same((post['special_tokens'] as Map?)?['</s>']?['ids'], [2]),
    'post-processor',
  );
  final model = tokenizer['model'];
  expect(
    model is Map &&
        model['type'] == 'Unigram' &&
        model['unk_id'] == 3 &&
        model['byte_fallback'] != true,
    'model',
  );
  final vocab = (model as Map)['vocab'] as List;
  for (final MapEntry(key: token, value: id) in e5AddedTokens.entries) {
    expect((vocab[id] as List)[0] == token, 'vocabulary id of $token');
  }
}
