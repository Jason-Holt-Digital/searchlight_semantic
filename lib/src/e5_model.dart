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
/// graph, its weights, the compact tokenizer file and the model's license.
///
/// The graph and weights are Xenova/multilingual-e5-small
/// `onnx/model_quantized.onnx` at revision
/// `761b726dd34fb83930e26aab4e9ac3899aa1fa78` ([sourceModelSha256]), split
/// by `tool/model/split.py` so that ONNX Runtime memory-maps the weights
/// instead of copying them. The tokenizer file is what
/// `tool/tokenizer/compact.dart` writes from intfloat's `tokenizer.json` at
/// revision `614241f622f53c4eeff9890bdc4f31cfecc418b3`. The license is the
/// MIT license of microsoft/unilm, which intfloat/multilingual-e5-small
/// declares.
final class E5Model {
  /// The files in [directory].
  const E5Model(this.directory);

  /// The directory that holds [files].
  final String directory;

  /// The ONNX graph's file name. It names [weightsFile] for its weights.
  static const modelFile = 'model.onnx';

  /// The ONNX graph's size in bytes.
  static const modelBytes = 633292;

  /// The ONNX graph's SHA-256.
  static const modelSha256 =
      '3c4191517ee97b6721d6b2a6847452dfa90bb08d028793fc400fd84b9975c222';

  /// The weights file's name: every initializer of 1,024 bytes or more,
  /// each on a 64 KiB boundary.
  static const weightsFile = 'model.onnx.data';

  /// The weights file's size in bytes.
  static const weightsBytes = 127860736;

  /// The weights file's SHA-256.
  static const weightsSha256 =
      '99a98b9ad7c53cfb265878082e13c12c754a39c250c92f725e8c92027eaef8e4';

  /// The compact tokenizer file's name.
  static const tokenizerFile = 'tokenizer.e5tk';

  /// The compact tokenizer file's size in bytes.
  static const tokenizerBytes = 7916095;

  /// The compact tokenizer file's SHA-256.
  static const tokenizerSha256 =
      'f506f58211e106df29344ebb12ac760c962e03cacb60bd8a44d51b90b3952600';

  /// The license file's name.
  static const licenseFile = 'LICENSE';

  /// The license file's size in bytes.
  static const licenseBytes = 1104;

  /// The license file's SHA-256.
  static const licenseSha256 =
      '904dc4d8749877f1dba1cda48200d2462dccbeb7c134d5e4ef6fa75e0198c8fe';

  /// The SHA-256 of the single-file export the graph and weights were split
  /// from. Both layouts give the same vectors, so vectors name this hash
  /// (see `SemanticPageIndex.spec`) and stay valid across the split.
  static const sourceModelSha256 =
      'f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193';

  /// Every pinned file: its name, size in bytes and SHA-256.
  static const files = [
    (modelFile, modelBytes, modelSha256),
    (weightsFile, weightsBytes, weightsSha256),
    (tokenizerFile, tokenizerBytes, tokenizerSha256),
    (licenseFile, licenseBytes, licenseSha256),
  ];

  /// The model's inputs, each an int64 tensor of shape `[1, tokens]`.
  static const inputNames = ['input_ids', 'attention_mask', 'token_type_ids'];

  /// The model's output, a float32 tensor of shape `[1, tokens, dims]`.
  static const outputName = 'last_hidden_state';

  /// Values per vector.
  static const dims = 384;

  /// The ONNX graph's path.
  String get modelPath => '$directory/$modelFile';

  /// The compact tokenizer file's path.
  String get tokenizerPath => '$directory/$tokenizerFile';

  /// Throws [EmbedException] unless every file exists with its pinned size.
  /// Cheap enough to run before every load.
  void checkSizes() {
    for (final (name, bytes, _) in files) {
      final path = '$directory/$name';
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

  /// Whether every file matches its pinned SHA-256. Reads 136 MB, so run it
  /// once after a download, not on every load.
  Future<bool> verifyHashes() async {
    for (final (name, _, hash) in files) {
      final file = File('$directory/$name');
      if (!file.existsSync()) return false;
      final digest = await sha256.bind(file.openRead()).single;
      if (digest.toString() != hash) return false;
    }
    return true;
  }
}
