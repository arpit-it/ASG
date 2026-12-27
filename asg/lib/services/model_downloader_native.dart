// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import '../models/model_download.dart';

/// Owns only the download helper, never the inference process.
class NativeModelDownloader {
  final _events = StreamController<ModelDownloadProgress>.broadcast();
  Stream<ModelDownloadProgress> get events => _events.stream;
  ModelDownloadProgress progress = const ModelDownloadProgress();
  Process? _process;
  Future<void>? _finished;
  DownloadPhase? _interruption;
  bool _reserved = false;
  Future<void> Function()? _closeOutput;
  void _publish(ModelDownloadProgress value) {
    progress = value;
    _events.add(value);
  }

  void clearInactiveProgress() {
    if (_reserved || progress.phase == DownloadPhase.idle) return;
    _publish(const ModelDownloadProgress());
  }

  Future<void> run(
    String python,
    String script,
    String repository,
    String revision,
    String destination, {
    bool resume = false,
    Future<({String script, String destination})> Function()? prepare,
    Duration timeout = const Duration(hours: 6),
  }) async {
    if (_reserved) throw StateError('A model transfer is already active.');
    if (timeout <= Duration.zero) {
      throw ArgumentError('Model transfer timeout must be positive.');
    }
    final elapsed = Stopwatch()..start();
    _reserved = true;
    _interruption = null;
    _publish(const ModelDownloadProgress(phase: DownloadPhase.starting));
    final done = Completer<void>();
    _finished = done.future;
    StreamSubscription<List<int>>? output, errors;
    String? failure;
    try {
      if (prepare != null) {
        try {
          final command = await prepare();
          script = command.script;
          destination = command.destination;
        } catch (error) {
          if (_interruption == null) {
            if (error is InvalidDownloadParent) {
              failure = ModelDownloadProgress.invalidParent;
            } else if (error is DownloadDestinationExists) {
              failure = ModelDownloadProgress.destinationExists;
            }
            rethrow;
          }
          _publish(progress.withPhase(_interruption!));
          throw const DownloadInterrupted();
        }
      }
      if (_interruption != null) {
        _publish(progress.withPhase(_interruption!));
        throw const DownloadInterrupted();
      }
      if (elapsed.elapsed >= timeout) {
        throw TimeoutException(
          'Model download preparation exceeded its deadline.',
        );
      }
      final process = await Process.start(python, [
        '-u',
        script,
        '--repository',
        repository,
        '--revision',
        revision,
        '--destination',
        destination,
        if (resume) '--resume',
      ], runInShell: false);
      _process = process;
      // Bounded incremental framing: arbitrary output cannot grow a line buffer.
      var line = '', overflow = false;
      var metadataRefused = false, receivedProgress = false;
      var firstLine = true, missingResumeFolder = false;
      final outputDone = Completer<void>(), errorsDone = Completer<void>();
      output = process.stdout.listen(
        (chunk) {
          for (final byte in chunk) {
            if (byte == 10) {
              // Any second line, including an invalid one, rules this out.
              missingResumeFolder =
                  resume &&
                  firstLine &&
                  !overflow &&
                  line == '{"v":1,"event":"missing_resume_folder"}';
              firstLine = false;
              if (!overflow && _interruption == null) {
                final parsed = ModelDownloadProgress.parse(line);
                if (parsed != null) {
                  receivedProgress = true;
                  _publish(parsed);
                } else if (line ==
                    '{"v":1,"event":"invalid_checkpoint_metadata"}') {
                  // Wait for a failed exit so Stop or a timeout takes priority.
                  metadataRefused = true;
                } else if (line == '{"v":1,"event":"missing_dependency"}') {
                  _publish(
                    progress.withPhase(
                      DownloadPhase.starting,
                      problem: ModelDownloadProgress.missingDependency,
                    ),
                  );
                }
              }
              line = '';
              overflow = false;
            } else if (line.length < 1024 && byte < 128) {
              line += String.fromCharCode(byte);
            } else {
              overflow = true;
            }
          }
        },
        onError: (_) {
          firstLine = false;
          missingResumeFolder = false;
        },
        onDone: outputDone.complete,
      );
      errors = process.stderr.listen(
        (_) {},
        onError: (_) {},
        onDone: errorsDone.complete,
      );
      _closeOutput = () async {
        await output?.cancel();
        await errors?.cancel();
        if (!outputDone.isCompleted) outputDone.complete();
        if (!errorsDone.isCompleted) errorsDone.complete();
      };
      // Stop may precede delivery of the owned process handle. Apply the same
      // bounded escalation once ownership arrives, even if TERM is ignored.
      if (_interruption != null) await _terminate(process);
      int code;
      try {
        code = await process.exitCode.timeout(timeout - elapsed.elapsed);
      } on TimeoutException {
        await _terminate(process);
        rethrow;
      }
      // A descendant may inherit pipes after the helper exits. Neither normal
      // completion nor Stop may wait indefinitely for those unrelated handles.
      final remaining = timeout - elapsed.elapsed;
      final drainLimit = remaining < const Duration(seconds: 2)
          ? (remaining.isNegative ? Duration.zero : remaining)
          : const Duration(seconds: 2);
      try {
        await Future.wait([outputDone.future, errorsDone.future])
            .timeout(drainLimit);
      } on TimeoutException {
        await _closeOutput?.call();
        if (_interruption == null) rethrow;
      }
      if (_interruption != null) {
        _publish(progress.withPhase(_interruption!));
        throw const DownloadInterrupted();
      }
      if (code != 0) {
        // Require the helper's refusal exit and no trailing partial line.
        if (code == 2 && missingResumeFolder && !overflow && line.isEmpty) {
          failure = ModelDownloadProgress.missingResumeFolder;
        } else {
          // Only a pre-transfer refusal can promise partial files are unchanged.
          failure = metadataRefused && !receivedProgress
              ? ModelDownloadProgress.invalidCheckpointMetadata
              : progress.problem;
        }
        throw StateError(
          failure ?? 'Download failed. Verify Python dependencies, network, permissions and the matching partial-download destination, then Resume.',
        );
      }
      _publish(
        ModelDownloadProgress(
          phase: DownloadPhase.complete,
          bytes: progress.total ?? progress.bytes,
          total: progress.total,
        ),
      );
    } on DownloadInterrupted {
      rethrow;
    } catch (_) {
      _publish(
        progress.withPhase(
          DownloadPhase.failed,
          problem:
              failure ??
              progress.problem ??
              ModelDownloadProgress.transferFailure,
        ),
      );
      rethrow;
    } finally {
      await output?.cancel();
      await errors?.cancel();
      _closeOutput = null;
      _process = null;
      _reserved = false;
      done.complete();
    }
  }

  Future<void> _terminate(Process process) async {
    process.kill(ProcessSignal.sigterm);
    try {
      await process.exitCode.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    }
  }

  Future<void> interrupt({required bool pause}) async {
    if (!_reserved || _interruption != null || !progress.canInterrupt) return;
    _interruption = pause ? DownloadPhase.paused : DownloadPhase.stopped;
    _publish(
      progress.withPhase(
        pause ? DownloadPhase.pausing : DownloadPhase.stopping,
      ),
    );
    final process = _process;
    // No process exists during preparation. Latch the request without waiting
    // on uninterruptible asset/filesystem work; run checks it before launch.
    if (process == null) return;
    await _terminate(process);
    await _closeOutput?.call();
    await _finished;
  }
}
