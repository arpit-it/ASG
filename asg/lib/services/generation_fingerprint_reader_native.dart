// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

const _stopped =
    'Generated fingerprint inspection stopped. Existing files are retained.';
const _unknown = 'Generated fingerprint cleanup could not be confirmed.';

final _digestPattern = RegExp(r'^[0-9a-f]{64}$');
bool _validFingerprints(Map<String, String> value) =>
    value.length <= 4096 &&
    value.entries.every((entry) {
      final parts = entry.key.split('/');
      return entry.key.isNotEmpty &&
          !path.isAbsolute(entry.key) &&
          parts.length <= 32 &&
          parts.every(
            (part) => part.isNotEmpty && part != '.' && part != '..',
          ) &&
          _digestPattern.hasMatch(entry.value);
    });

/// A deterministic test starter has the same failure contract as Isolate.spawn:
/// a failed start must not leave a child running. Production always uses start().
typedef GenerationFingerprintWorkerStarter = Future<Isolate> Function(
  GenerationFingerprintWorkerLaunch launch,
);

class GenerationFingerprintWorkerLaunch {
  const GenerationFingerprintWorkerLaunch._(
    this.events,
    this.errors,
    this.directory,
    this.source,
    this.metadata,
    this.previewDigest,
  );
  final SendPort events, errors;
  final String directory;
  final bool source, metadata;
  final String? previewDigest;
  Future<Isolate> start() => Isolate.spawn(
    _readWorker,
    _ReadRequest(events, directory, source, metadata, previewDigest),
    onExit: events,
    onError: errors,
    errorsAreFatal: true,
  );
}

/// A fixed reader owns its worker until resource closure and worker exit.
/// Cancellation requests cooperative closure; native I/O may still be pending.
class NativeGenerationFingerprintReader {
  NativeGenerationFingerprintReader()
    : _startWorker = ((launch) => launch.start());

  /// Only for deterministic worker lifecycle tests, never selected by saved data.
  NativeGenerationFingerprintReader.forTesting(this._startWorker);

  final GenerationFingerprintWorkerStarter _startWorker;
  _ReadJob<Object?>? _job;
  bool _disposed = false;

  bool get cleanupConfirmed => _job == null;

  Future<Map<String, String>> read(String directory, {required bool source}) =>
      _read<Map<String, String>>(directory, source: source, metadata: false);

  /// Fixed optional dependency records, sharing this reader's exclusive lease.
  Future<Map<String, String>> readResolution(String directory) =>
      _read<Map<String, String>>(directory, source: true, metadata: true);

  /// A fixed preview read shares this reader's startup/close ownership.
  Future<List<int>?> readVerifiedBytes(String filename, String digest) =>
      _read<List<int>?>(
        filename,
        source: false,
        metadata: false,
        previewDigest: digest,
      );

  Future<T> _read<T>(
    String directory, {
    required bool source,
    required bool metadata,
    String? previewDigest,
  }) {
    if (_disposed || _job != null) {
      return Future.error(
        StateError('Generated fingerprint reader is unavailable.'),
      );
    }
    final job = _ReadJob<T>(preview: previewDigest != null);
    _job = job;
    unawaited(_start(job, directory, source, metadata, previewDigest));
    return job.result.future;
  }

  Future<void> _start<T>(
    _ReadJob<T> job,
    String directory,
    bool source,
    bool metadata,
    String? previewDigest,
  ) async {
    // Closure and the exit notification use the same ordered mailbox.
    job.messages.listen((message) {
      if (message == null) {
        job.exited = true;
      } else if (message is! List || message.isEmpty) {
        job.uncertain = true;
        job.stop();
      } else if (message.length == 2 &&
          message[0] == 'ready' &&
          message[1] is SendPort &&
          job.control == null) {
        job.control = message[1] as SendPort;
        job.dispatch();
      } else if (message.length == 4 &&
          message[0] == 'closed' &&
          job.control != null &&
          (job.dispatched || job.stopped) &&
          !job.received) {
        final value = message[1], error = message[2], stack = message[3];
        final validValue = job.preview
            ? (value == null ||
                  value is Uint8List && value.length <= 64 * 1024 * 1024)
            : value is Map<String, String> && _validFingerprints(value);
        if ((validValue && error == null && stack == null) ||
            (value == null &&
                (error is Exception || error is Error) &&
                stack is StackTrace)) {
          job.received = true;
          job.value = value;
          job.error = error;
          job.stack = stack as StackTrace?;
        } else {
          job.uncertain = true;
          job.stop();
        }
      } else {
        job.uncertain = true;
        job.stop();
      }
      unawaited(_finish(job));
    });
    job.errors.listen((_) {
      job.uncertain = true;
      job.stop();
      unawaited(_finish(job));
    });
    try {
      await _startWorker(
        GenerationFingerprintWorkerLaunch._(
          job.messages.sendPort,
          job.errors.sendPort,
          directory,
          source,
          metadata,
          previewDigest,
        ),
      );
      job.started = true;
      job.dispatch();
    } catch (error, stack) {
      // The fixed spawn call failed before entry; no arbitrary starter is used.
      job.started = true;
      if (job.control == null) {
        job.received = true;
        job.exited = true;
        job.error = error;
        job.stack = stack;
      } else {
        job.uncertain = true;
        job.stop();
      }
    }
    await _finish(job);
  }

  Future<void> _finish<T>(_ReadJob<T> job) async {
    if (!job.started || !job.exited || job.finishing) return;
    job.finishing = true;
    job.messages.close();
    job.errors.close();
    if (!job.received || job.uncertain) {
      final failure = StateError(_unknown);
      job.result.completeError(failure);
      job.done.completeError(failure);
      // Retain the job: an unacknowledged exit does not establish cleanup.
      return;
    }
    if (job.stopped) {
      job.result.completeError(StateError(_stopped));
    } else if (job.error != null) {
      job.result.completeError(job.error!, job.stack ?? StackTrace.empty);
    } else {
      job.result.complete(job.value as T);
    }
    if (identical(_job, job)) _job = null;
    job.done.complete();
  }

  Future<void> dispose() {
    _disposed = true;
    return cancel();
  }

  Future<void> cancel() {
    final job = _job;
    if (job == null) return Future.value();
    job.stop();
    return job.done.future;
  }
}

class _ReadJob<T> {
  _ReadJob({required this.preview}) {
    unawaited(
      result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(
      done.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final messages = ReceivePort(), errors = ReceivePort();
  final bool preview;
  final result = Completer<T>();
  final done = Completer<void>();
  SendPort? control;
  bool started = false, dispatched = false, stopped = false;
  bool received = false, exited = false, uncertain = false, finishing = false;
  Object? value;
  Object? error;
  StackTrace? stack;
  void dispatch() {
    final port = control;
    if (port == null) return;
    if (stopped || uncertain) {
      port.send('cancel');
    } else if (started && !dispatched) {
      dispatched = true;
      port.send('begin');
    }
  }

  void stop() {
    stopped = true;
    dispatch();
  }
}

class _ReadRequest {
  const _ReadRequest(
    this.events,
    this.directory,
    this.source,
    this.metadata,
    this.previewDigest,
  );
  final SendPort events;
  final String directory;
  final bool source, metadata;
  final String? previewDigest;
}

class _Resource {
  _Resource(this.cancel);
  final Future<void> Function() cancel;
  Future<void>? _closing;
  Future<void> close() => _closing ??= cancel();
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Hashes bounded chunks without retaining file bytes. The caller owns and must
/// cancel the iterator on every outcome; worker reads do so before closure ack.
Future<({String digest, int bytes})> hashFingerprintChunks(
  StreamIterator<List<int>> chunks, {
  required int fileLimit,
  required int remainingTotalBytes,
  void Function()? check,
}) async {
  final digest = _DigestSink();
  final hashing = sha256.startChunkedConversion(digest);
  var consumed = 0;
  try {
    while (await chunks.moveNext()) {
      check?.call();
      final bytes = chunks.current;
      if (bytes.length > fileLimit - consumed ||
          bytes.length > remainingTotalBytes - consumed) {
        throw StateError(
          'Generated fingerprint bytes exceed inspection limits.',
        );
      }
      consumed += bytes.length;
      hashing.add(bytes);
    }
  } finally {
    hashing.close();
  }
  check?.call();
  return (digest: digest.value!.toString(), bytes: consumed);
}

/// The caller owns iterator cancellation on success, refusal and failure.
Future<Uint8List?> readBoundedPreviewChunks(
  StreamIterator<List<int>> chunks,
  String expected, {
  void Function()? check,
}) async {
  const limit = 64 * 1024 * 1024;
  final retained = BytesBuilder();
  while (await chunks.moveNext()) {
    check?.call();
    final chunk = chunks.current;
    if (chunk.length > limit - retained.length) return null;
    retained.add(chunk);
  }
  check?.call();
  final bytes = retained.takeBytes();
  final matches = sha256.convert(bytes).toString() == expected;
  check?.call();
  return matches ? bytes : null;
}

class _ByteBudget {
  int used = 0;
}

class _Worker {
  bool stopped = false;
  final resources = <_Resource>{};
  void check() {
    if (stopped) throw StateError(_stopped);
  }

  void stop() {
    stopped = true;
    for (final resource in resources.toList()) {
      unawaited(resource.close().catchError((Object _) {}));
    }
  }

  Future<void> release(_Resource resource) async {
    await resource.close();
    resources.remove(resource);
  }

  Future<String> hashFile(
    File entity, {
    required int fileLimit,
    required int totalLimit,
    required _ByteBudget budget,
  }) async {
    check();
    final metadata = await entity.stat();
    check();
    if (metadata.type != FileSystemEntityType.file) {
      throw StateError('Unsupported generated filesystem entry.');
    }
    if (metadata.size > fileLimit || metadata.size > totalLimit - budget.used) {
      throw StateError('Generated fingerprint bytes exceed inspection limits.');
    }
    final chunks = StreamIterator(entity.openRead());
    final stream = _Resource(chunks.cancel);
    resources.add(stream);
    try {
      final result = await hashFingerprintChunks(
        chunks,
        fileLimit: fileLimit,
        remainingTotalBytes: totalLimit - budget.used,
        check: check,
      );
      budget.used += result.bytes;
      return result.digest;
    } finally {
      await release(stream);
    }
  }

  Future<Uint8List?> inspectPreview(String filename, String expected) async {
    check();
    final file = File(filename);
    final kind = await FileSystemEntity.type(filename, followLinks: false);
    check();
    if (kind == FileSystemEntityType.notFound) await file.length();
    if (kind != FileSystemEntityType.file) return null;
    final metadata = await file.stat();
    check();
    const limit = 64 * 1024 * 1024;
    if (metadata.type != FileSystemEntityType.file || metadata.size > limit) {
      return null;
    }
    final chunks = StreamIterator(file.openRead());
    final stream = _Resource(chunks.cancel);
    resources.add(stream);
    try {
      return await readBoundedPreviewChunks(chunks, expected, check: check);
    } finally {
      await release(stream);
    }
  }

  Future<Map<String, String>> inspectResolution(String directory) async {
    check();
    if (await Directory(directory).resolveSymbolicLinks() != directory) {
      throw StateError('Generated project path changed.');
    }
    check();
    final cacheKind = await FileSystemEntity.type(
      path.join(directory, '.dart_tool'),
      followLinks: false,
    );
    check();
    if (cacheKind != FileSystemEntityType.notFound &&
        cacheKind != FileSystemEntityType.directory) {
      throw StateError('Unsupported dependency metadata directory.');
    }
    final values = <String, String>{}, budget = _ByteBudget();
    for (final relative in [
      'pubspec.lock',
      '.dart_tool/package_config.json',
      '.dart_tool/package_graph.json',
    ]) {
      check();
      final file = File(path.join(directory, relative));
      final kind = await FileSystemEntity.type(file.path, followLinks: false);
      check();
      if (kind == FileSystemEntityType.notFound) continue;
      if (kind != FileSystemEntityType.file) {
        throw StateError('Unsupported dependency metadata entry.');
      }
      values[relative] = await hashFile(
        file,
        fileLimit: 8 * 1024 * 1024,
        totalLimit: 32 * 1024 * 1024,
        budget: budget,
      );
    }
    check();
    return values;
  }

  Future<Map<String, String>> inspect(String directory, bool source) async {
    check();
    final root = Directory(directory);
    if (await root.resolveSymbolicLinks() != directory) {
      throw StateError('Generated project path changed.');
    }
    check();
    final values = <String, String>{};
    final fileLimit = (source ? 8 : 64) * 1024 * 1024;
    final totalLimit = (source ? 32 : 256) * 1024 * 1024;
    var entries = 0;
    final budget = _ByteBudget();
    Future<void> visit(Directory folder) async {
      check();
      final iterator = StreamIterator(folder.list(followLinks: false));
      final listing = _Resource(iterator.cancel);
      resources.add(listing);
      try {
        while (await iterator.moveNext()) {
          check();
          final entity = iterator.current;
          final relative = path
              .relative(entity.path, from: directory)
              .replaceAll(path.separator, '/');
          if (source &&
              (relative == 'build' ||
                  relative == '.dart_tool' ||
                  relative == 'pubspec.lock')) {
            continue;
          }
          if (++entries > 4096 || relative.split('/').length > 32) {
            throw StateError(
              'Generated fingerprint tree exceeds inspection limits.',
            );
          }
          if (entity is Link) {
            throw StateError(
              'Symbolic links are not accepted in generated output.',
            );
          }
          if (entity is Directory) {
            await visit(entity);
          } else if (entity is File) {
            values[relative] = await hashFile(
              entity,
              fileLimit: fileLimit,
              totalLimit: totalLimit,
              budget: budget,
            );
          } else {
            throw StateError('Unsupported generated filesystem entry.');
          }
        }
      } finally {
        await release(listing);
      }
      check();
    }

    await visit(root);
    check();
    return values;
  }
}

void _readWorker(_ReadRequest request) async {
  final commands = ReceivePort(), worker = _Worker();
  final begin = Completer<void>();
  final subscription = commands.listen((command) {
    if (command == 'cancel') {
      worker.stop();
      if (!begin.isCompleted) begin.complete();
    } else if (command == 'begin' && !begin.isCompleted) {
      begin.complete();
    } else {
      worker.stop();
      if (!begin.isCompleted) begin.complete();
    }
  });
  request.events.send(['ready', commands.sendPort]);
  Object? value;
  Object? failure;
  StackTrace? stack;
  try {
    await begin.future;
    value = request.previewDigest != null
        ? await worker.inspectPreview(request.directory, request.previewDigest!)
        : request.metadata
        ? await worker.inspectResolution(request.directory)
        : await worker.inspect(request.directory, request.source);
  } catch (error, trace) {
    failure = error;
    stack = trace;
  } finally {
    for (final resource in worker.resources.toList()) {
      await worker.release(resource);
    }
    await subscription.cancel();
    commands.close();
  }
  request.events.send(['closed', value, failure, stack]);
}
