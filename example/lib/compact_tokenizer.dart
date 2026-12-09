import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Prototype of the compact tokenizer file: the XLM-R unigram vocabulary of
/// `tokenizer.json` stored as flat typed arrays, so loading is a few views
/// over one buffer instead of parsing 17 MB of JSON.
///
/// Layout, little-endian, every section 4-byte aligned:
/// `E5TK`, version, piece count n, blob bytes, table size t, unknown id;
/// scores f32[n]; offsets u32[n + 1] into the blob; UTF-8 blob, padded;
/// open-addressing table i32[t] of piece ids (-1 empty), FNV-1a keyed.
final class CompactTokenizer {
  CompactTokenizer._(
    this._scores,
    this._offsets,
    this._blob,
    this._table,
    this.unkId,
    this._maxPieceBytes,
    this._unkScore,
  );

  /// Views [bytes] without copying. Throws [FormatException] on a bad file.
  factory CompactTokenizer.read(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    if (bytes.length < _header ||
        data.getUint32(0, Endian.little) != _magic ||
        data.getUint32(4, Endian.little) != _version) {
      throw const FormatException('not a compact tokenizer file');
    }
    final n = data.getUint32(8, Endian.little);
    final blobBytes = data.getUint32(12, Endian.little);
    final tableSize = data.getUint32(16, Endian.little);
    final unkId = data.getUint32(20, Endian.little);
    var at = bytes.offsetInBytes + _header;
    final buffer = bytes.buffer;
    final scores = buffer.asFloat32List(at, n);
    at += 4 * n;
    final offsets = buffer.asUint32List(at, n + 1);
    at += 4 * (n + 1);
    final blob = buffer.asUint8List(at, blobBytes);
    at += _pad(blobBytes);
    final table = buffer.asInt32List(at, tableSize);
    if (at + 4 * tableSize != bytes.offsetInBytes + bytes.length) {
      throw const FormatException('compact tokenizer length mismatch');
    }
    var maxBytes = 0;
    var minScore = double.infinity;
    for (var i = 0; i < n; i++) {
      maxBytes = math.max(maxBytes, offsets[i + 1] - offsets[i]);
      minScore = math.min(minScore, scores[i]);
    }
    return CompactTokenizer._(
      scores,
      offsets,
      blob,
      table,
      unkId,
      maxBytes,
      minScore - 10,
    );
  }

  static const _magic = 0x4B543545; // 'E5TK'
  static const _version = 1;
  static const _header = 24;
  static const bosId = 0;
  static const eosId = 2;

  final Float32List _scores;
  final Uint32List _offsets;
  final Uint8List _blob;
  final Int32List _table;
  final int unkId;
  final int _maxPieceBytes;
  final double _unkScore;

  int get length => _scores.length;

  /// The id of the piece in [bytes] from [start] to [end], or -1.
  int lookup(Uint8List bytes, int start, int end) {
    final mask = _table.length - 1;
    var slot = _fnv(bytes, start, end) & mask;
    while (true) {
      final id = _table[slot];
      if (id < 0) return -1;
      final from = _offsets[id];
      if (_offsets[id + 1] - from == end - start) {
        var same = true;
        for (var i = 0; i < end - start; i++) {
          if (_blob[from + i] != bytes[start + i]) {
            same = false;
            break;
          }
        }
        if (same) return id;
      }
      slot = (slot + 1) & mask;
    }
  }

  /// Unigram Viterbi over UTF-8 bytes with Metaspace splitting, `<s>` and
  /// `</s>`, truncated to [maxTokens]. Not Hugging Face exact: the
  /// `Precompiled` normalizer is not applied.
  List<int> encode(String text, {int maxTokens = 512}) {
    final ids = <int>[bosId];
    final words = text.trim().split(RegExp(r'\s+'));
    for (final word in words) {
      if (word.isEmpty) continue;
      _viterbi(utf8.encode('\u2581$word'), ids);
      if (ids.length >= maxTokens - 1) break;
    }
    if (ids.length > maxTokens - 1) ids.length = maxTokens - 1;
    return ids..add(eosId);
  }

  void _viterbi(Uint8List bytes, List<int> out) {
    final n = bytes.length;
    final best = Float64List(n + 1)..fillRange(1, n + 1, -double.infinity);
    final from = Int32List(n + 1);
    final piece = Int32List(n + 1);
    for (var start = 0; start < n; start++) {
      if (best[start] == -double.infinity) continue;
      if (start > 0 && bytes[start] & 0xC0 == 0x80) continue;
      var matched = false;
      final limit = math.min(n, start + _maxPieceBytes);
      for (var end = start + 1; end <= limit; end++) {
        if (end < n && bytes[end] & 0xC0 == 0x80) continue;
        final id = lookup(bytes, start, end);
        if (id < 0) continue;
        matched = true;
        final score = best[start] + _scores[id];
        if (score > best[end]) {
          best[end] = score;
          from[end] = start;
          piece[end] = id;
        }
      }
      if (!matched) {
        var end = start + 1;
        while (end < n && bytes[end] & 0xC0 == 0x80) {
          end++;
        }
        final score = best[start] + _unkScore;
        if (score > best[end]) {
          best[end] = score;
          from[end] = start;
          piece[end] = unkId;
        }
      }
    }
    final reversed = <int>[];
    for (var at = n; at > 0; at = from[at]) {
      final id = piece[at];
      if (id == unkId && reversed.isNotEmpty && reversed.last == unkId) {
        continue;
      }
      reversed.add(id);
    }
    out.addAll(reversed.reversed);
  }

  /// Builds the file from a decoded Hugging Face `tokenizer.json`.
  static Uint8List write(Map<String, Object?> tokenizerJson) {
    final model = tokenizerJson['model']! as Map<String, Object?>;
    final vocab = (model['vocab']! as List).cast<List<Object?>>();
    final unkId = model['unk_id']! as int;
    final pieces = [for (final v in vocab) utf8.encode(v[0]! as String)];
    final n = pieces.length;
    final blobBytes = pieces.fold<int>(0, (s, p) => s + p.length);
    var tableSize = 1;
    while (tableSize < n * 2) {
      tableSize <<= 1;
    }
    final total =
        _header + 4 * n + 4 * (n + 1) + _pad(blobBytes) + 4 * tableSize;
    final out = Uint8List(total);
    final data = ByteData.sublistView(out)
      ..setUint32(0, _magic, Endian.little)
      ..setUint32(4, _version, Endian.little)
      ..setUint32(8, n, Endian.little)
      ..setUint32(12, blobBytes, Endian.little)
      ..setUint32(16, tableSize, Endian.little)
      ..setUint32(20, unkId, Endian.little);
    var at = _header;
    for (final v in vocab) {
      data.setFloat32(at, (v[1]! as num).toDouble(), Endian.little);
      at += 4;
    }
    final blobStart = at + 4 * (n + 1);
    var offset = 0;
    for (var i = 0; i <= n; i++) {
      data.setUint32(at + 4 * i, offset, Endian.little);
      if (i < n) {
        out.setRange(
          blobStart + offset,
          blobStart + offset + pieces[i].length,
          pieces[i],
        );
        offset += pieces[i].length;
      }
    }
    final tableStart = blobStart + _pad(blobBytes);
    final table = Int32List(tableSize)..fillRange(0, tableSize, -1);
    for (var id = 0; id < n; id++) {
      var slot = _fnv(pieces[id], 0, pieces[id].length) & (tableSize - 1);
      while (table[slot] >= 0) {
        slot = (slot + 1) & (tableSize - 1);
      }
      table[slot] = id;
    }
    for (var i = 0; i < tableSize; i++) {
      data.setInt32(tableStart + 4 * i, table[i], Endian.little);
    }
    return out;
  }

  static int _pad(int bytes) => (bytes + 3) & ~3;

  static int _fnv(List<int> bytes, int start, int end) {
    var h = 0x811C9DC5;
    for (var i = start; i < end; i++) {
      h = ((h ^ bytes[i]) * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }
}
