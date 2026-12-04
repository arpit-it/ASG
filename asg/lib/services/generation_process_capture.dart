// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Captures the helper protocol, including pipe EOF, within one deadline.
/// The caller owns process termination; closing pipes does not prove descendant
/// cleanup. The 512 KiB ceiling accommodates JSON escaping of 64 KiB tool output.
Future<({int exitCode, String stdout, String stderr})> captureGenerationProcess(
  Process process, {
  required Duration timeout,
  Future<void>? cancellation,
  // Confirms only owned subscription release, never process/descendant exit.
  void Function()? onOutputReleased,
}) async {
  const byteLimit = 512 * 1024;
  final output = BytesBuilder(copy: false);
  final error = BytesBuilder(copy: false);
  var captured = 0;
  final failure = Completer<Never>();
  Timer? cancellationDeadline;
  final streams = <StreamSubscription<List<int>>>[];
  final ends = <Future<void>>[];
  void fail(Object reason, [StackTrace? stack]) {
    if (!failure.isCompleted) failure.completeError(reason, stack);
  }

  // Install the error handler before subscribing to either process stream.
  final failed = failure.future;
  final deadline = Timer(timeout, () {
    fail(const FormatException('Generation helper exceeded its deadline.'));
  });
  try {
    for (final entry in [(process.stdout, output), (process.stderr, error)]) {
      final end = Completer<void>();
      ends.add(end.future);
      streams.add(
        entry.$1.listen(
          (chunk) {
            if (failure.isCompleted) return;
            captured += chunk.length;
            if (captured > byteLimit) {
              fail(
                const FormatException(
                  'Generation helper exceeded its output limit.',
                ),
              );
              return;
            }
            entry.$2.add(chunk);
          },
          onError: fail,
          onDone: end.complete,
        ),
      );
    }
    final completed = () async {
      final exitCode = await process.exitCode;
      await Future.wait(ends);
      return (
        exitCode: exitCode,
        stdout: utf8.decode(output.takeBytes()),
        stderr: utf8.decode(error.takeBytes(), allowMalformed: true),
      );
    }();
    var listening = true;
    unawaited(
      cancellation?.then<void>(
        (_) {
          if (!listening) return;
          // Give the trusted helper a bounded chance to report cancellation and
          // clean its owned tool group before interrupting protocol capture.
          cancellationDeadline = Timer(const Duration(seconds: 3), () {
            fail(
              StateError(
                'Generation helper capture stopped. Process cleanup is required.',
              ),
            );
          });
        },
        onError: (Object _, StackTrace _) {
          // Observe late errors too, without changing an already settled result.
          if (!listening) return;
          fail(
            StateError(
              'Generation helper cancellation failed. Process cleanup is required.',
            ),
          );
        },
      ),
    );
    try {
      return await Future.any([completed, failed]);
    } finally {
      listening = false;
    }
  } finally {
    deadline.cancel();
    cancellationDeadline?.cancel();
    try {
      // Request every owned release even if a subscription throws synchronously.
      // A stalled cleanup cannot retain capture beyond one bounded grace.
      final released = Future.wait<void>([
        for (final stream in streams) Future<void>.sync(stream.cancel),
      ]);
      if (streams.length == 2 && onOutputReleased != null) {
        // Observe a late successful release too, without changing a settled
        // capture result. Partial subscription setup cannot confirm both pipes.
        unawaited(
          released.then<void>((_) {
            try {
              onOutputReleased();
            } catch (_) {
              // Observation callbacks cannot escape into unrelated async work.
            }
          }, onError: (Object _, StackTrace _) {}),
        );
      }
      await released.timeout(const Duration(seconds: 2));
    } catch (_) {
      throw StateError(
        'Generation helper output cleanup failed. Process cleanup is required.',
      );
    }
  }
}
