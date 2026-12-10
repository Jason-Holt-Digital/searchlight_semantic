import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fonnx/onnx/ort.dart';
import 'package:fonnx/onnx/ort_ffi_bindings.dart' hide calloc, free, malloc;

import 'e5_model.dart';
import 'e5_tokenizer.dart';

/// multilingual-e5-small on its own isolate, with one ONNX Runtime session
/// on the CPU provider, the memory arena on and the memory pattern off.
/// ONNX Runtime's threads sleep while they wait for work instead of
/// spinning, unless [start] is told to spin.
///
/// Each call embeds one text in one ONNX call and returns its mean-pooled,
/// L2-normalized vector. Only one call runs at a time; a waiting [query] runs
/// before any waiting [passage], so a search during indexing waits for at
/// most the page already running.
///
/// Every failure, including the worker isolate dying, completes the
/// returned futures with an [EmbedException].
final class EmbedWorker {
  EmbedWorker._(this._responses);

  /// Loads [model] on a new isolate with [threads] intra-op threads.
  /// [spinning] lets ONNX Runtime's threads busy-wait for work, which ONNX
  /// Runtime documents as costing CPU time and power.
  ///
  /// Checks the file sizes first, not the hashes (see
  /// [E5Model.verifyHashes]). Completes with an [EmbedException] when a file
  /// is missing or has the wrong size, when ONNX Runtime or the tokenizer
  /// reports an error, or when the isolate exits during the load.
  static Future<EmbedWorker> start(
    E5Model model, {
    int threads = 2,
    bool spinning = false,
  }) => startEmbedWorker(model, threads: threads, spinning: spinning);

  final ReceivePort _responses;
  final _ready = Completer<EmbedWorker>();
  final _exited = Completer<void>();
  final _queries = ListQueue<_Job>();
  final _passages = ListQueue<_Job>();
  SendPort? _requests;
  _Job? _running;
  EmbedException? _ended;
  String? _lastError;

  /// The linked ONNX Runtime's version and build commit, for example
  /// `1.31.1+41d4d61`. Vectors are comparable only within one runtime.
  late final String runtime;

  /// Embeds [text] as a search query, ahead of every waiting [passage].
  Future<Float32List> query(String text) => _enqueue('query: $text', _queries);

  /// Embeds [text] as a page. Text past 512 tokens is cut off.
  Future<Float32List> passage(String text) =>
      _enqueue('passage: $text', _passages);

  /// Fails every waiting call with [EmbedFailure.closed], lets the running
  /// call finish, then releases the session and ends the isolate.
  Future<void> close() {
    if (_ended == null) {
      _end(const EmbedException(EmbedFailure.closed, 'the worker is closed'));
      if (_running == null) _requests!.send(null);
    }
    return _exited.future;
  }

  Future<Float32List> _enqueue(String text, ListQueue<_Job> queue) {
    if (_ended case final ended?) return Future.error(ended);
    final job = _Job(text);
    queue.add(job);
    _next();
    return job.done.future;
  }

  void _next() {
    if (_running != null) return;
    if (_ended != null) {
      _requests!.send(null);
      return;
    }
    final job = _queries.isNotEmpty
        ? _queries.removeFirst()
        : _passages.isNotEmpty
        ? _passages.removeFirst()
        : null;
    if (job == null) return;
    _running = job;
    _requests!.send(job.text);
  }

  void _end(EmbedException error) {
    _ended = error;
    for (final job in [..._queries, ..._passages]) {
      job.done.completeError(error);
    }
    _queries.clear();
    _passages.clear();
  }

  void _onMessage(Object? message) {
    switch (message) {
      case _Ready(:final requests, :final runtime):
        _requests = requests;
        this.runtime = runtime;
        _ready.complete(this);
      case _Failed(:final failure, :final message) when !_ready.isCompleted:
        _ready.completeError(EmbedException(failure, message));
      case _Failed(:final failure, :final message):
        _finish(
          (job) => job.done.completeError(EmbedException(failure, message)),
        );
      case Float32List vector:
        _finish((job) => job.done.complete(vector));
      case [final String error, _]:
        _lastError = error;
      case null:
        _onExit();
    }
  }

  void _finish(void Function(_Job job) complete) {
    final job = _running!;
    _running = null;
    complete(job);
    _next();
  }

  void _onExit() {
    _responses.close();
    final error =
        _ended ??
        EmbedException(
          EmbedFailure.workerExited,
          'the embed worker exited${_lastError == null ? '' : ': $_lastError'}',
        );
    if (_ended == null) _end(error);
    if (!_ready.isCompleted) _ready.completeError(error);
    _running?.done.completeError(error);
    _running = null;
    _exited.complete();
  }
}

/// [EmbedWorker.start], with [onSpawn] receiving the worker isolate so a
/// test can kill it.
Future<EmbedWorker> startEmbedWorker(
  E5Model model, {
  int threads = 2,
  bool spinning = false,
  void Function(Isolate isolate)? onSpawn,
}) async {
  model.checkSizes();
  final responses = ReceivePort();
  final worker = EmbedWorker._(responses);
  // Exit and error notices share the response port, so they arrive after
  // everything the worker sent before it ended.
  responses.listen(worker._onMessage);
  try {
    final isolate = await Isolate.spawn(
      _workerMain,
      (
        responses.sendPort,
        model.modelPath,
        model.tokenizerPath,
        threads,
        spinning,
      ),
      onExit: responses.sendPort,
      onError: responses.sendPort,
      debugName: 'embed-worker',
    );
    onSpawn?.call(isolate);
  } on Object catch (e) {
    responses.close();
    throw EmbedException(EmbedFailure.runtime, 'could not start: $e');
  }
  return worker._ready.future;
}

final class _Job {
  _Job(this.text);

  final String text;
  final done = Completer<Float32List>();
}

final class _Ready {
  const _Ready(this.requests, this.runtime);

  final SendPort requests;
  final String runtime;
}

final class _Failed {
  const _Failed(this.failure, this.message);

  final EmbedFailure failure;
  final String message;
}

Future<void> _workerMain((SendPort, String, String, int, bool) args) async {
  final (responses, modelPath, tokenizerPath, threads, spinning) = args;
  (E5Tokenizer, _Session) loaded;
  try {
    loaded = (
      E5Tokenizer.read(File(tokenizerPath).readAsBytesSync()),
      _Session.load(modelPath, threads, spinning: spinning),
    );
  } on Object catch (e) {
    responses.send(_Failed(EmbedFailure.runtime, '$e'));
    return;
  }
  final (tokenizer, session) = loaded;
  final requests = ReceivePort();
  responses.send(_Ready(requests.sendPort, _Session.runtime()));
  await for (final text in requests) {
    if (text == null) break;
    try {
      responses.send(session.embed(tokenizer.encode(text as String)));
    } on Object catch (e) {
      responses.send(_Failed(EmbedFailure.runtime, '$e'));
    }
  }
  requests.close();
  session.release();
}

typedef _OptionsFn = Pointer<OrtStatus> Function(Pointer<OrtSessionOptions>);

/// An ONNX Runtime session built from fonnx's raw bindings, because fonnx's
/// own session helper sets no thread count or memory options. No execution
/// provider is appended, so ORT runs on its CPU provider only.
final class _Session {
  _Session._(this._api, this._env, this._session);

  factory _Session.load(
    String modelPath,
    int threads, {
    required bool spinning,
  }) {
    final api = OrtGetApiBase().ref.GetApi
        .asFunction<Pointer<OrtApi> Function(int)>()(ORT_API_VERSION)
        .ref;
    final env = calloc<Pointer<OrtEnv>>();
    final options = calloc<Pointer<OrtSessionOptions>>();
    final session = calloc<Pointer<OrtSession>>();
    try {
      _check(api, api.createEnv(env));
      _check(api, api.createSessionOptions(options));
      final o = options.value;
      _check(api, api.setIntraOpNumThreads(o, threads));
      _check(api, api.setInterOpNumThreads(o, 1));
      _check(api, api.EnableCpuMemArena.asFunction<_OptionsFn>()(o));
      _check(api, api.DisableMemPattern.asFunction<_OptionsFn>()(o));
      for (final pool in ['intra', 'inter']) {
        api.addSessionConfigEntry(
          o,
          key: 'session.${pool}_op.allow_spinning',
          value: spinning ? '1' : '0',
        );
      }
      _check(
        api,
        api.createSession(
          env: env.value,
          modelPath: modelPath,
          sessionOptions: o,
          session: session,
        ),
      );
      return _Session._(api, env, session);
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

  /// `<version>+<commit>` from `GetVersionString` and `GetBuildInfoString`;
  /// the whole build string stands in for the commit when it names none.
  static String runtime() {
    final base = OrtGetApiBase().ref;
    final api = base.GetApi.asFunction<Pointer<OrtApi> Function(int)>()(
      ORT_API_VERSION,
    ).ref;
    String read(Pointer<NativeFunction<Pointer<Char> Function()>> f) =>
        f.asFunction<Pointer<Char> Function()>()().cast<Utf8>().toDartString();
    final build = read(api.GetBuildInfoString);
    final commit =
        RegExp(r'git-commit-id=([0-9a-f]+)').firstMatch(build)?[1] ?? build;
    return '${read(base.GetVersionString)}+$commit';
  }

  final OrtApi _api;
  final Pointer<Pointer<OrtEnv>> _env;
  final Pointer<Pointer<OrtSession>> _session;

  static void _check(OrtApi api, Pointer<OrtStatus> status) {
    if (status.isError) throw StateError(api.consumeErrorMessage(status));
  }

  Float32List embed(List<int> ids) {
    const dims = E5Model.dims;
    const inputs = E5Model.inputNames;
    final api = _api;
    final memoryInfo = calloc<Pointer<OrtMemoryInfo>>();
    final values = [for (final _ in inputs) calloc<Pointer<OrtValue>>()];
    final names = calloc<Pointer<Char>>(inputs.length);
    final nameStrings = [
      ...inputs,
      E5Model.outputName,
    ].map((n) => n.toNativeUtf8()).toList();
    final inputValues = calloc<Pointer<OrtValue>>(inputs.length);
    final outputNames = calloc<Pointer<Char>>(1);
    final outputValues = calloc<Pointer<OrtValue>>(1);
    final runOptions = calloc<Pointer<OrtRunOptions>>();
    final data = calloc<Pointer<Void>>();
    final buffers = <Pointer<Int64>>[];
    try {
      _check(api, api.createCpuMemoryInfo(memoryInfo));
      final feeds = [
        ids,
        List.filled(ids.length, 1),
        List.filled(ids.length, 0),
      ];
      for (var i = 0; i < inputs.length; i++) {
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
      _check(api, api.createRunOptions(runOptions));
      _check(
        api,
        api.run(
          session: _session.value,
          runOptions: runOptions.value,
          inputNames: names,
          inputValues: inputValues,
          inputCount: inputs.length,
          outputNames: outputNames,
          outputCount: 1,
          outputValues: outputValues,
        ),
      );
      _check(api, api.getTensorMutableData(outputValues.value, data));
      final all = data.value.cast<Float>().asTypedList(ids.length * dims);
      final v = Float32List(dims);
      for (var t = 0; t < ids.length; t++) {
        for (var d = 0; d < dims; d++) {
          v[d] += all[t * dims + d];
        }
      }
      // Mean pooling divides every value by the token count, which the
      // L2 normalization below cancels, so it is skipped.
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
