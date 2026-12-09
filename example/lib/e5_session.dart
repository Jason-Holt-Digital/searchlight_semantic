import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fonnx/onnx/ort.dart';
import 'package:fonnx/onnx/ort_ffi_bindings.dart' hide calloc, free, malloc;

typedef _OptionsFn = Pointer<OrtStatus> Function(Pointer<OrtSessionOptions>);

/// An ONNX Runtime session for multilingual-e5-small with the options SEM-F
/// varies. fonnx's `createOrtSession` sets no thread count or memory options,
/// so this builds the session from fonnx's raw bindings. No execution
/// provider is appended, so ORT runs on its CPU provider only.
final class E5Session {
  E5Session._(this._api, this._env, this._session);

  factory E5Session.load(
    String modelPath, {
    required bool arena,
    required bool pattern,
    int threads = 2,
  }) {
    final api = OrtGetApiBase().ref.GetApi
        .asFunction<Pointer<OrtApi> Function(int)>()(ORT_API_VERSION)
        .ref;
    final env = calloc<Pointer<OrtEnv>>();
    final options = calloc<Pointer<OrtSessionOptions>>();
    final session = calloc<Pointer<OrtSession>>();
    try {
      _check(api, api.createEnv(env));
      api.createSessionOptions(options);
      api
        ..setIntraOpNumThreads(options.value, threads)
        ..setInterOpNumThreads(options.value, 1);
      final o = options.value;
      _check(
        api,
        (arena ? api.EnableCpuMemArena : api.DisableCpuMemArena)
            .asFunction<_OptionsFn>()(o),
      );
      _check(
        api,
        (pattern ? api.EnableMemPattern : api.DisableMemPattern)
            .asFunction<_OptionsFn>()(o),
      );
      _check(
        api,
        api.createSession(
          env: env.value,
          modelPath: modelPath,
          sessionOptions: o,
          session: session,
        ),
      );
      return E5Session._(api, env, session);
    } catch (_) {
      if (session.value != nullptr) api.releaseSession(session.value);
      if (env.value != nullptr) api.releaseEnv(env.value);
      calloc
        ..free(session)
        ..free(env);
      rethrow;
    } finally {
      if (options.value != nullptr) api.releaseSessionOptions(options.value);
      calloc.free(options);
    }
  }

  /// The linked ONNX Runtime's version and build string.
  static Map<String, String> runtime() {
    final base = OrtGetApiBase().ref;
    final api = base.GetApi.asFunction<Pointer<OrtApi> Function(int)>()(
      ORT_API_VERSION,
    ).ref;
    String read(Pointer<NativeFunction<Pointer<Char> Function()>> f) =>
        f.asFunction<Pointer<Char> Function()>()().cast<Utf8>().toDartString();
    return {
      'version': read(base.GetVersionString),
      'buildInfo': read(api.GetBuildInfoString),
    };
  }

  static const dims = 384;
  static const _inputs = ['input_ids', 'attention_mask', 'token_type_ids'];

  final OrtApi _api;
  final Pointer<Pointer<OrtEnv>> _env;
  final Pointer<Pointer<OrtSession>> _session;

  static void _check(OrtApi api, Pointer<OrtStatus> status) {
    if (status.isError) throw StateError(api.consumeErrorMessage(status));
  }

  /// Mean-pooled, L2-normalized embedding of one token sequence.
  Float32List embed(List<int> ids) {
    final api = _api;
    final memoryInfo = calloc<Pointer<OrtMemoryInfo>>();
    final values = [for (final _ in _inputs) calloc<Pointer<OrtValue>>()];
    final names = calloc<Pointer<Char>>(_inputs.length);
    final nameStrings = [
      ..._inputs,
      'last_hidden_state',
    ].map((n) => n.toNativeUtf8()).toList();
    final inputValues = calloc<Pointer<OrtValue>>(_inputs.length);
    final outputNames = calloc<Pointer<Char>>(1);
    final outputValues = calloc<Pointer<OrtValue>>(1);
    final runOptions = calloc<Pointer<OrtRunOptions>>();
    final data = calloc<Pointer<Void>>();
    final buffers = <Pointer<Int64>>[];
    try {
      api.createCpuMemoryInfo(memoryInfo);
      final feeds = [
        ids,
        List.filled(ids.length, 1),
        List.filled(ids.length, 0),
      ];
      for (var i = 0; i < _inputs.length; i++) {
        buffers.add(
          api.createInt64Tensor(
            values[i],
            memoryInfo: memoryInfo.value,
            values: feeds[i],
          ),
        );
        names[i] = nameStrings[i].cast<Char>();
        inputValues[i] = values[i].value;
      }
      outputNames[0] = nameStrings.last.cast<Char>();
      api.createRunOptions(runOptions);
      _check(
        api,
        api.run(
          session: _session.value,
          runOptions: runOptions.value,
          inputNames: names,
          inputValues: inputValues,
          inputCount: _inputs.length,
          outputNames: outputNames,
          outputCount: 1,
          outputValues: outputValues,
        ),
      );
      api.getTensorMutableData(outputValues.value, data);
      final all = data.value.cast<Float>().asTypedList(ids.length * dims);
      final v = Float32List(dims);
      for (var t = 0; t < ids.length; t++) {
        for (var d = 0; d < dims; d++) {
          v[d] += all[t * dims + d];
        }
      }
      var norm = 0.0;
      for (final x in v) {
        norm += x * x;
      }
      norm = math.sqrt(norm);
      for (var d = 0; d < dims; d++) {
        v[d] /= norm;
      }
      return v;
    } finally {
      if (outputValues.value != nullptr) api.releaseValue(outputValues.value);
      if (runOptions.value != nullptr) api.releaseRunOptions(runOptions.value);
      for (final v in values) {
        if (v.value != nullptr) api.releaseValue(v.value);
        calloc.free(v);
      }
      if (memoryInfo.value != nullptr) api.releaseMemoryInfo(memoryInfo.value);
      buffers.forEach(calloc.free);
      nameStrings.forEach(malloc.free);
      for (final p in [
        memoryInfo,
        names,
        inputValues,
        outputNames,
        outputValues,
        runOptions,
        data,
      ]) {
        calloc.free(p);
      }
    }
  }

  void release() {
    _api
      ..releaseSession(_session.value)
      ..releaseEnv(_env.value);
    calloc
      ..free(_session)
      ..free(_env);
  }
}
