import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:characters/characters.dart';

/// `E5TK`, little-endian: the first word of a compact tokenizer file.
const compactMagic = 0x4B543545;

/// The compact file version [E5Tokenizer] reads.
const compactVersion = 2;

/// Bytes before the scores in a compact file.
const compactHeaderBytes = 32;

/// The total length of a compact file with these section sizes.
int compactLength(
  int pieces,
  int blobBytes,
  int tableSize,
  int trieUnits,
  int normalizedBytes,
) =>
    compactHeaderBytes +
    8 * pieces +
    4 * (pieces + 1) +
    pad4(blobBytes) +
    4 * tableSize +
    4 * trieUnits +
    normalizedBytes;

/// [bytes] rounded up to a multiple of 4.
int pad4(int bytes) => (bytes + 3) & ~3;

/// The added tokens of multilingual-e5-small, matched in raw text before
/// normalization, with their ids.
const e5AddedTokens = {
  '<s>': 0,
  '<pad>': 1,
  '</s>': 2,
  '<unk>': 3,
  '<mask>': 250001,
};

/// The FNV-1a offset basis that piece hashes start from.
const fnvBasis = 0x811C9DC5;

/// One FNV-1a step. The 32-bit product is split so every intermediate
/// stays below 2^53 and the hash is the same when compiled to JavaScript.
int fnvStep(int hash, int byte) {
  final h = hash ^ byte;
  return (h * 0x193 + ((h & 0xFF) << 24)) & 0xFFFFFFFF;
}

/// The multilingual-e5-small tokenizer: the XLM-RoBERTa SentencePiece
/// unigram model, giving the same ids as Hugging Face `tokenizers` does
/// for the model's `tokenizer.json`.
///
/// It reads the compact file that `tool/tokenizer/compact.dart` writes
/// from `tokenizer.json` and views it in place, without parsing. Named so
/// it is not confused with Searchlight's `Tokenizer`.
final class E5Tokenizer {
  E5Tokenizer._(
    this._scores,
    this._offsets,
    this._blob,
    this._table,
    this._trie,
    this._normalized,
    this._unkId,
  ) : _maxPieceBytes = _longest(_offsets),
      _unkScore = _scores.reduce(math.min) - 10;

  /// Views [bytes], a compact tokenizer file. Copies them only when they
  /// are not 8-byte aligned. Throws [FormatException] when they are not a
  /// compact tokenizer file.
  factory E5Tokenizer.read(Uint8List bytes) {
    if (bytes.offsetInBytes % 8 != 0) bytes = Uint8List.fromList(bytes);
    if (bytes.length < compactHeaderBytes) {
      throw const FormatException('not an E5 tokenizer file');
    }
    final data = ByteData.sublistView(bytes);
    int word(int index) => data.getUint32(4 * index, Endian.little);
    if (word(0) != compactMagic || word(1) != compactVersion) {
      throw const FormatException('not an E5 tokenizer file');
    }
    final n = word(2);
    final blobBytes = word(3);
    final tableSize = word(4);
    final unkId = word(5);
    final trieUnits = word(6);
    final normalizedBytes = word(7);
    if (n == 0 ||
        unkId >= n ||
        tableSize < n ||
        tableSize & (tableSize - 1) != 0 ||
        trieUnits == 0 ||
        compactLength(n, blobBytes, tableSize, trieUnits, normalizedBytes) !=
            bytes.length) {
      throw const FormatException('E5 tokenizer file has a bad layout');
    }
    final buffer = bytes.buffer;
    var at = bytes.offsetInBytes + compactHeaderBytes;
    final scores = buffer.asFloat64List(at, n);
    at += 8 * n;
    final offsets = buffer.asUint32List(at, n + 1);
    at += 4 * (n + 1);
    final blob = buffer.asUint8List(at, blobBytes);
    at += pad4(blobBytes);
    final table = buffer.asInt32List(at, tableSize);
    at += 4 * tableSize;
    final trie = buffer.asUint32List(at, trieUnits);
    at += 4 * trieUnits;
    final normalized = buffer.asUint8List(at, normalizedBytes);
    // A table with no empty slot would make a failed lookup loop forever.
    if (offsets.last != blobBytes ||
        !table.contains(-1) ||
        table.any((id) => id < -1 || id >= n)) {
      throw const FormatException('E5 tokenizer file has a bad layout');
    }
    return E5Tokenizer._(scores, offsets, blob, table, trie, normalized, unkId);
  }

  /// The most ids [encode] returns, `<s>` and `</s>` included.
  static const maxTokens = 512;

  static const _bos = 0;
  static const _eos = 2;
  static const _metaspace = [0xE2, 0x96, 0x81];

  final Float64List _scores;
  final Uint32List _offsets;
  final Uint8List _blob;
  final Int32List _table;
  final Uint32List _trie;
  final Uint8List _normalized;
  final int _unkId;
  final int _maxPieceBytes;
  final double _unkScore;

  /// The ids of [text] between `<s>` and `</s>`, truncated to [maxTokens].
  ///
  /// [text] includes the `query: ` or `passage: ` prefix the model expects.
  List<int> encode(String text) {
    final ids = <int>[];
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) != 0x3C) continue;
      final token = _addedTokenAt(text, i);
      if (token == null) continue;
      _encodeSegment(text.substring(start, i), ids);
      ids.add(e5AddedTokens[token]!);
      start = i + token.length;
      i = start - 1;
    }
    _encodeSegment(text.substring(start), ids);
    if (ids.length > maxTokens - 2) ids.length = maxTokens - 2;
    return [_bos, ...ids, _eos];
  }

  static String? _addedTokenAt(String text, int at) {
    String? longest;
    for (final token in e5AddedTokens.keys) {
      if (text.startsWith(token, at) &&
          (longest == null || token.length > longest.length)) {
        longest = token;
      }
    }
    return longest;
  }

  void _encodeSegment(String segment, List<int> ids) {
    if (segment.isEmpty) return;
    final (bytes, starts) = _metaspaceWords(_precompiled(segment));
    for (var w = 0; w + 1 < starts.length; w++) {
      _viterbi(Uint8List.sublistView(bytes, starts[w], starts[w + 1]), ids);
    }
  }

  /// SentencePiece's normalization as Hugging Face applies it: a grapheme
  /// shorter than 6 bytes is replaced whole by the entry for its shortest
  /// mapped prefix, if it has one; otherwise each character is replaced by
  /// its own entry or kept.
  Uint8List _precompiled(String segment) {
    final source = utf8.encode(segment);
    final out = BytesBuilder(copy: false);
    var at = 0;
    for (final grapheme in segment.characters) {
      final end = at + _utf8Length(grapheme);
      final whole = end - at < 6 ? _transform(source, at, end) : null;
      if (whole != null) {
        out.add(whole);
      } else {
        for (var c = at; c < end;) {
          final next = c + _charBytes(source[c]);
          out.add(
            _transform(source, c, next) ??
                Uint8List.sublistView(source, c, next),
          );
          c = next;
        }
      }
      at = end;
    }
    return out.takeBytes();
  }

  /// The replacement for the shortest prefix of [key] from [start] to
  /// [end] that the normalizer's double-array trie maps, or null.
  /// Replacements are NUL-terminated runs of [_normalized].
  Uint8List? _transform(Uint8List key, int start, int end) {
    var node = _unitOffset(_trie[0]);
    for (var i = start; i < end; i++) {
      final c = key[i];
      if (c == 0) return null;
      node ^= c;
      final unit = _trie[node];
      if (unit & 0x800000FF != c) return null;
      node ^= _unitOffset(unit);
      if ((unit >> 8) & 1 == 1) {
        final from = _trie[node] & 0x7FFFFFFF;
        var to = from;
        while (to < _normalized.length && _normalized[to] != 0) {
          to++;
        }
        return Uint8List.sublistView(_normalized, from, to);
      }
    }
    return null;
  }

  static int _unitOffset(int unit) => (unit >> 10) << ((unit & 0x200) >> 6);

  /// Runs of spaces collapsed to one (the `Replace` step), each space
  /// turned into `▁`, a `▁` put in front when there is none, and the
  /// byte offset of every `▁` as a word start, then the length.
  static (Uint8List, List<int>) _metaspaceWords(Uint8List normalized) {
    final builder = BytesBuilder(copy: false);
    var space = false;
    for (final b in normalized) {
      if (b != 0x20) {
        builder.addByte(b);
      } else if (!space) {
        builder.add(_metaspace);
      }
      space = b == 0x20;
    }
    var bytes = builder.takeBytes();
    if (bytes.isEmpty) return (bytes, const []);
    if (!_metaspaceAt(bytes, 0)) {
      bytes = Uint8List.fromList([..._metaspace, ...bytes]);
    }
    final starts = [
      for (var i = 0; i < bytes.length; i++)
        if (_metaspaceAt(bytes, i)) i,
      bytes.length,
    ];
    return (bytes, starts);
  }

  static bool _metaspaceAt(Uint8List bytes, int i) =>
      i + 2 < bytes.length &&
      bytes[i] == 0xE2 &&
      bytes[i + 1] == 0x96 &&
      bytes[i + 2] == 0x81;

  /// Hugging Face's unigram Viterbi over the UTF-8 bytes of one word.
  /// Pieces are tried shortest first and the first of equal scores wins; a
  /// character with no one-character piece also gets an unknown piece
  /// scored 10 below the lowest piece; adjacent unknown pieces are fused
  /// and the fused text is looked up again.
  void _viterbi(Uint8List word, List<int> ids) {
    final n = word.length;
    final best = Float64List(n + 1);
    final from = Int32List(n + 1)..fillRange(0, n + 1, -1);
    final piece = Int32List(n + 1);
    void offer(int start, int end, int id, double score) {
      if (from[end] < 0 || score > best[end]) {
        best[end] = score;
        from[end] = start;
        piece[end] = id;
      }
    }

    for (var start = 0; start < n;) {
      final charBytes = _charBytes(word[start]);
      var single = false;
      var hash = fnvBasis;
      final limit = math.min(n, start + _maxPieceBytes);
      for (var end = start + 1; end <= limit; end++) {
        hash = fnvStep(hash, word[end - 1]);
        if (end < n && word[end] & 0xC0 == 0x80) continue;
        final id = _lookup(hash, word, start, end);
        if (id < 0) continue;
        offer(start, end, id, _scores[id] + best[start]);
        if (end - start == charBytes) single = true;
      }
      if (!single) {
        offer(start, start + charBytes, _unkId, _unkScore + best[start]);
      }
      start += charBytes;
    }
    final reversed = <int>[];
    var unkEnd = -1;
    for (var end = n; end > 0; end = from[end]) {
      if (piece[end] != _unkId) {
        reversed.add(piece[end]);
        continue;
      }
      if (unkEnd < 0) unkEnd = end;
      final start = from[end];
      if (start > 0 && piece[start] == _unkId) continue;
      reversed.add(_fusedId(word, start, unkEnd));
      unkEnd = -1;
    }
    ids.addAll(reversed.reversed);
  }

  int _fusedId(Uint8List word, int start, int end) {
    var hash = fnvBasis;
    for (var i = start; i < end; i++) {
      hash = fnvStep(hash, word[i]);
    }
    final id = _lookup(hash, word, start, end);
    return id < 0 ? _unkId : id;
  }

  int _lookup(int hash, Uint8List bytes, int start, int end) {
    final mask = _table.length - 1;
    final length = end - start;
    for (var slot = hash & mask; ; slot = (slot + 1) & mask) {
      final id = _table[slot];
      if (id < 0) return -1;
      final from = _offsets[id];
      if (_offsets[id + 1] - from != length) continue;
      var i = 0;
      while (i < length && _blob[from + i] == bytes[start + i]) {
        i++;
      }
      if (i == length) return id;
    }
  }

  static int _longest(Uint32List offsets) {
    var longest = 0;
    for (var i = 0; i + 1 < offsets.length; i++) {
      longest = math.max(longest, offsets[i + 1] - offsets[i]);
    }
    return longest;
  }

  static int _charBytes(int lead) => lead < 0x80
      ? 1
      : lead < 0xE0
      ? 2
      : lead < 0xF0
      ? 3
      : 4;

  static int _utf8Length(String s) {
    var length = 0;
    for (final rune in s.runes) {
      length += rune < 0x80
          ? 1
          : rune < 0x800
          ? 2
          : rune < 0x10000
          ? 3
          : 4;
    }
    return length;
  }
}
