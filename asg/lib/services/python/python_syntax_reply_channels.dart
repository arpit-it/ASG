// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../../models/python/python_syntax_review.dart';
import 'python_syntax_wire_codec.dart';

/// Concurrent data consumption only; this does not launch or stop a process.
///
/// The owner must enforce deadline/Stop, stop refused workers and settle their
/// streams and exit. A notification is not proof of process cleanup. This future
/// deliberately stays pending while any supplied channel/exit remains unsettled.
class PythonSyntaxReplyChannels {
  static Future<PythonSyntaxReport> read({
    required PythonSyntaxRequest request,
    required Stream<List<int>> stdout,
    required Stream<List<int>> stderr,
    required Future<int> exitCode,
    required FutureOr<void> Function() onRefused,
  }) async {
    final collector = PythonSyntaxReplyCollector(request);
    var failed = false;
    Future<void>? notification;
    void refuse() {
      if (failed) return;
      failed = true;
      collector.abort();
      // Observe synchronous AND asynchronous callback failures. Settlement of
      // the callback is still not proof that an actual process was cleaned up.
      notification = Future<void>.sync(onRefused)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {});
    }

    Future<void> drain(Stream<List<int>> stream, {required bool error}) {
      final done = Completer<void>();
      try {
        stream.listen(
          (bytes) {
            if (failed) return;
            try {
              if (error) {
                collector.addStderr(bytes);
                if (bytes.isNotEmpty) refuse();
              } else {
                collector.addStdout(bytes);
              }
            } catch (_) {
              refuse();
            }
          },
          // Notify BEFORE any owner-driven cancellation. Await-for would first
          // await subscription cancellation, which can need this notification
          // to stop the worker and can therefore deadlock.
          onError: (Object _, StackTrace _) {
            refuse();
          },
          onDone: () {
            try {
              if (!failed) {
                if (error) {
                  collector.closeStderr();
                } else {
                  collector.closeStdout();
                }
              }
            } catch (_) {
              refuse();
            }
            done.complete();
          },
          cancelOnError: false,
        );
      } catch (_) {
        refuse();
        done.complete();
      }
      return done.future;
    }

    Future<int> observeExit() async {
      try {
        final code = await exitCode;
        if (code != 0) refuse();
        return code;
      } catch (_) {
        refuse();
        return -1;
      }
    }

    // Install the exit error handler before touching either supplied stream.
    final exited = observeExit();
    await Future.wait([
      drain(stdout, error: false),
      drain(stderr, error: true),
    ]);
    final code = await exited;
    if (failed) {
      await notification;
      throw const FormatException(
        'Python syntax worker channels were refused.',
      );
    }
    try {
      return collector.finish(exitCode: code);
    } catch (_) {
      refuse();
      await notification;
      throw const FormatException(
        'Python syntax worker channels were refused.',
      );
    }
  }
}
