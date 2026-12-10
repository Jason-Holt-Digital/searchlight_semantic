import 'dart:io';

import 'package:crypto/crypto.dart';

/// Why the embedder could not load or answer.
enum EmbedFailure {
  /// A model file does not exist.
  missingFile,

  /// A model file exists but has the wrong size, so it is cut short or not
  /// the pinned file.
  wrongSize,

  /// ONNX Runtime or the tokenizer reported an error, for example a corrupt
  /// file or a failed allocation.
  runtime,

  /// The worker isolate ended before it answered.
  workerExited,

  /// The worker was closed before the request ran.
  closed,
}

/// A failure of [E5Model] or the embedder, with a plain reason.
final class EmbedException implements Exception {
  /// A failure of kind [failure] with a plain [message].
  const EmbedException(this.failure, this.message);

  /// What kind of failure this is.
  final EmbedFailure failure;

  /// What went wrong, for logs.
  final String message;

  @override
  String toString() => 'EmbedException(${failure.name}): $message';
}

/// The pinned multilingual-e5-small files in one directory: the int8 ONNX
/// export and the compact tokenizer file.
///
/// The ONNX file is Xenova/multilingual-e5-small `onnx/model_quantized.onnx`
/// at revision `761b726dd34fb83930e26aab4e9ac3899aa1fa78`. The tokenizer file
/// is what `tool/tokenizer/compact.dart` writes from intfloat's
/// `tokenizer.json` at revision `614241f622f53c4eeff9890bdc4f31cfecc418b3`.
final class E5Model {
  /// The files in [directory].
  const E5Model(this.directory);

  /// The directory that holds [modelFile] and [tokenizerFile].
  final String directory;

  /// The ONNX file's name.
  static const modelFile = 'model_quantized.onnx';

  /// The ONNX file's size in bytes.
  static const modelBytes = 118308185;

  /// The ONNX file's SHA-256.
  static const modelSha256 =
      'f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193';

  /// The compact tokenizer file's name.
  static const tokenizerFile = 'tokenizer.e5tk';

  /// The compact tokenizer file's size in bytes.
  static const tokenizerBytes = 7916095;

  /// The compact tokenizer file's SHA-256.
  static const tokenizerSha256 =
      'f506f58211e106df29344ebb12ac760c962e03cacb60bd8a44d51b90b3952600';

  /// The model's inputs, each an int64 tensor of shape `[1, tokens]`.
  static const inputNames = ['input_ids', 'attention_mask', 'token_type_ids'];

  /// The model's output, a float32 tensor of shape `[1, tokens, dims]`.
  static const outputName = 'last_hidden_state';

  /// Values per vector.
  static const dims = 384;

  /// The ONNX file's path.
  String get modelPath => '$directory/$modelFile';

  /// The compact tokenizer file's path.
  String get tokenizerPath => '$directory/$tokenizerFile';

  /// Throws [EmbedException] unless both files exist with their pinned
  /// sizes. Cheap enough to run before every load.
  void checkSizes() {
    for (final (path, bytes) in [
      (modelPath, modelBytes),
      (tokenizerPath, tokenizerBytes),
    ]) {
      final int length;
      try {
        length = File(path).lengthSync();
      } on FileSystemException {
        throw EmbedException(EmbedFailure.missingFile, 'missing $path');
      }
      if (length != bytes) {
        throw EmbedException(
          EmbedFailure.wrongSize,
          '$path has $length bytes, expected $bytes',
        );
      }
    }
  }

  /// Whether both files match their pinned SHA-256. Reads 126 MB, so run it
  /// once after a download, not on every load.
  Future<bool> verifyHashes() async {
    for (final (path, hash) in [
      (modelPath, modelSha256),
      (tokenizerPath, tokenizerSha256),
    ]) {
      final file = File(path);
      if (!file.existsSync()) return false;
      final digest = await sha256.bind(file.openRead()).single;
      if (digest.toString() != hash) return false;
    }
    return true;
  }
}
