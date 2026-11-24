// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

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
  );
  final SendPort events, errors;
  final String directory;
  final bool source;
  Future<Isolate> start() => Isolate.spawn(
    _readWorker,
    _ReadRequest(events, directory, source),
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
  _ReadJob? _job;
  bool _disposed = false;

  bool get cleanupConfirmed => _job == null;

  Future<Map<String, String>> read(String directory, {required bool source}) {
    if (_disposed || _job != null) {
      return Future.error(
        StateError('Generated fingerprint reader is unavailable.'),
      );
    }
    final job = _ReadJob();
    _job = job;
    unawaited(_start(job, directory, source));
    return job.result.future;
  }

  Future<void> _start(_ReadJob job, String directory, bool source) async {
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
        if ((value is Map<String, String> &&
                _validFingerprints(value) &&
                error == null &&
                stack == null) ||
            (value == null &&
                (error is Exception || error is Error) &&
                stack is StackTrace)) {
          job.received = true;
          job.value = value as Map<String, String>?;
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

  Future<void> _finish(_ReadJob job) async {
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
      job.result.complete(job.value!);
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

class _ReadJob {
  _ReadJob() {
    unawaited(
      result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(
      done.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final messages = ReceivePort(), errors = ReceivePort();
  final result = Completer<Map<String, String>>();
  final done = Completer<void>();
  SendPort? control;
  bool started = false, dispatched = false, stopped = false;
  bool received = false, exited = false, uncertain = false, finishing = false;
  Map<String, String>? value;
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
  const _ReadRequest(this.events, this.directory, this.source);
  final SendPort events;
  final String directory;
  final bool source;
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
    var entries = 0, totalBytes = 0;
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
            final metadata = await entity.stat();
            check();
            if (metadata.type != FileSystemEntityType.file) {
              throw StateError('Unsupported generated filesystem entry.');
            }
            final length = metadata.size;
            if (length > fileLimit || length > totalLimit - totalBytes) {
              throw StateError(
                'Generated fingerprint bytes exceed inspection limits.',
              );
            }
            final chunks = StreamIterator(entity.openRead());
            final stream = _Resource(chunks.cancel);
            resources.add(stream);
            final digest = _DigestSink();
            final hashing = sha256.startChunkedConversion(digest);
            var fileBytes = 0;
            try {
              while (await chunks.moveNext()) {
                check();
                final bytes = chunks.current;
                fileBytes += bytes.length;
                totalBytes += bytes.length;
                if (fileBytes > fileLimit || totalBytes > totalLimit) {
                  throw StateError(
                    'Generated fingerprint bytes exceed inspection limits.',
                  );
                }
                hashing.add(bytes);
              }
            } finally {
              hashing.close();
              await release(stream);
            }
            check();
            values[relative] = digest.value!.toString();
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
  Map<String, String>? value;
  Object? failure;
  StackTrace? stack;
  try {
    await begin.future;
    value = await worker.inspect(request.directory, request.source);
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
