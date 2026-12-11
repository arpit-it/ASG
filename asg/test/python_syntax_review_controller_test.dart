// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/python_syntax_review_controller.dart';
import 'package:asg/models/python/python_syntax_review.dart';
import 'package:asg/services/python/python_syntax_transport.dart';
import 'package:flutter_test/flutter_test.dart';

const files = {'main.py': 'x=1\n'};
String reply(
  PythonSyntaxRequest request, [
  PythonSyntaxStatus status = PythonSyntaxStatus.parsed,
]) => jsonEncode(
  PythonSyntaxReport(
    request: request,
    status: status,
    parserVersion:
        status == PythonSyntaxStatus.parsed ||
            status == PythonSyntaxStatus.syntaxError
        ? '3.12.8'
        : null,
    diagnostics: status == PythonSyntaxStatus.syntaxError
        ? [
            PythonSyntaxDiagnostic(
              file: 'main.py',
              line: 1,
              message: 'invalid syntax',
            ),
          ]
        : [],
  ).toJson(),
);

class Transport extends PythonSyntaxTransport {
  bool available = true, supportedThrows = false;
  int reviews = 0, cancels = 0, disposals = 0;
  final requests = <PythonSyntaxRequest>[];
  final pending = <Completer<String>>[];
  Completer<void>? cancelGate, disposeGate;
  Object? cancelError, disposeError;
  Future<String> Function(PythonSyntaxRequest)? onReview;
  void Function()? onSupported, onCancel, onDispose;
  @override
  bool get supported {
    onSupported?.call();
    if (supportedThrows) throw StateError('PRIVATE support failure');
    return available;
  }

  @override
  Future<String> review(PythonSyntaxRequest request) {
    reviews++;
    requests.add(request);
    if (onReview != null) return onReview!(request);
    final result = Completer<String>();
    pending.add(result);
    return result.future;
  }

  @override
  Future<void> cancel() {
    cancels++;
    onCancel?.call();
    if (cancelError != null) throw cancelError!;
    return cancelGate?.future ?? Future.value();
  }

  @override
  Future<void> dispose() {
    disposals++;
    onDispose?.call();
    if (disposeError != null) throw disposeError!;
    return disposeGate?.future ?? Future.value();
  }

  void complete([PythonSyntaxStatus status = PythonSyntaxStatus.parsed]) =>
      pending.last.complete(reply(requests.last, status));
}

Future<void> pump() => Future<void>.delayed(Duration.zero);
Future<void> finish(
  PythonSyntaxReviewController controller,
  Transport transport,
) async {
  transport.cancelError = null;
  transport.disposeError = null;
  transport.onSupported = null;
  transport.onCancel = null;
  transport.onDispose = null;
  controller.dispose();
  for (var i = 0; i < transport.pending.length; i++) {
    if (!transport.pending[i].isCompleted) {
      transport.pending[i].complete(reply(transport.requests[i]));
    }
  }
  if (transport.cancelGate?.isCompleted == false) {
    transport.cancelGate!.complete();
  }
  if (transport.disposeGate?.isCompleted == false) {
    transport.disposeGate!.complete();
  }
  await pump();
  await controller.retryCleanup();
  await controller.released.timeout(const Duration(seconds: 1));
}

PythonSyntaxReviewController create(
  Transport transport, {
  Duration deadline = const Duration(seconds: 5),
}) {
  final controller = PythonSyntaxReviewController(
    files: files,
    transport: transport,
    deadline: deadline,
  );
  addTearDown(() => finish(controller, transport));
  return controller;
}

void main() {
  test('settled review cleanup failure holds admission until successful explicit retry', () async {
    final t = Transport();
    final c = create(t);
    final first = c.check();
    t.complete();
    await first;
    final retained = c.lastCompletedReport;
    final next = c.check();
    t.pending.last.completeError(const PythonSyntaxCleanupFailure());
    await next;
    expect(c.busy, true);
    expect(c.cleanupRequired, true);
    expect(c.canRetryCleanup, true);
    expect(c.report, null);
    expect(c.lastCompletedReport, same(retained));
    await c.check();
    expect(t.reviews, 2);
    expect(t.cancels, 0);
    t.cancelError = StateError('cleanup still owned');
    await c.retryCleanup();
    expect(c.busy, true);
    expect(c.cleanupRequired, true);
    t.cancelError = null;
    await c.retryCleanup();
    expect(c.busy, false);
    expect(c.cleanupRequired, false);
    expect(c.lastCompletedReport, same(retained));
    expect(c.status, contains('settled'));
  });

  test(
    'late cleanup handoff after disposal holds release until explicit retry',
    () async {
      final t = Transport();
      final c = create(t);
      var released = false;
      c.released.then((_) {
        released = true;
      });
      final pending = c.check();
      c.dispose();
      await pump();
      t.pending.last.completeError(const PythonSyntaxCleanupFailure());
      await pending;
      expect(c.cleanupRequired, true);
      expect(c.busy, true);
      expect(released, false);
      expect(t.disposals, 0);
      await c.retryCleanup();
      await c.released;
      expect(released, true);
      expect(t.disposals, 1);
    },
  );

  test('cleanup handoff retains an in-flight cancellation barrier', () async {
    final t = Transport()..cancelGate = Completer<void>();
    final c = create(t);
    final pending = c.check();
    c.stop();
    t.pending.last.completeError(const PythonSyntaxCleanupFailure());
    await pump();
    expect(c.cleanupRequired, true);
    expect(c.canRetryCleanup, false);
    expect(t.cancels, 1);
    await c.retryCleanup();
    expect(t.cancels, 1);
    t.cancelGate!.complete();
    await pending;
    expect(c.busy, true);
    expect(c.canRetryCleanup, true);
    await c.retryCleanup();
    expect(c.busy, false);
    expect(t.cancels, 2);
  });

  test('source construction and edits make no request; explicit review retains immutable evidence', () async {
    final transport = Transport();
    final c = create(transport);
    expect(transport.reviews, 0);
    expect(c.report, isNull);
    c.changeSource(files);
    expect(transport.reviews, 0);
    final pending = c.check();
    expect(c.busy, isTrue);
    expect(transport.reviews, 1);
    await c.check();
    expect(transport.reviews, 1);
    transport.complete();
    await pending;
    expect(c.busy, isFalse);
    expect(c.report!.status, PythonSyntaxStatus.parsed);
    expect(c.report!.grantsExecution, isFalse);
    expect(c.lastCompletedRequest, same(c.request));
    expect(c.lastCompletedReport, same(c.report));
    expect(() => c.lastCompletedRequest!.files.clear(), throwsUnsupportedError);
    c.stop();
    expect(c.report, isNull);
    expect(c.lastCompletedReport!.status, PythonSyntaxStatus.parsed);
  });

  test('invalid edits revoke current source and refuse dispatch', () async {
    final transport = Transport();
    final c = create(transport);
    for (final invalid in <Map<String, String>>[
      {},
      {'main.py': ''},
      {'../main.py': 'x=1'},
      {'main.py': 'x' * 16385},
    ]) {
      c.changeSource(invalid);
      await c.check();
      expect(c.request, isNull);
      expect(c.error, isNotNull);
      expect(transport.reviews, 0);
    }
  });

  test(
    'default and injected unsupported transports dispatch nothing',
    () async {
      final c = PythonSyntaxReviewController(files: files);
      await c.check();
      expect(c.report!.status, PythonSyntaxStatus.unsupported);
      expect(c.lastCompletedReport, isNull);
      c.dispose();
      await c.released;
      final transport = Transport()..available = false;
      final injected = create(transport);
      await injected.check();
      expect(transport.reviews, 0);
      expect(injected.report!.status, PythonSyntaxStatus.unsupported);
    },
  );

  for (final unsupported in [false, true]) {
    test(
      'nondispatch preflight notifications cannot recursively recheck unsupported=$unsupported',
      () async {
        final transport = Transport()..available = !unsupported;
        final c = create(transport);
        if (!unsupported) c.changeSource({});
        var notifications = 0;
        c.addListener(() {
          notifications++;
          if (notifications < 4) unawaited(c.check());
        });
        await c.check();
        expect(notifications, 1);
        expect(transport.reviews, 0);
        expect(c.busy, isFalse);
        if (unsupported) {
          expect(c.report!.status, PythonSyntaxStatus.unsupported);
        } else {
          expect(c.report, isNull);
        }
      },
    );
  }

  test('capability admission blocks recursive checks before querying support again', () async {
    final transport = Transport();
    final c = create(transport);
    var reads = 0;
    transport.onSupported = () {
      reads++;
      if (reads > 3) throw StateError('Recursive capability admission');
      unawaited(c.check());
    };
    final pending = c.check();
    expect(reads, 1);
    expect(transport.reviews, 1);
    transport.complete();
    await pending;
    expect(c.report!.status, PythonSyntaxStatus.parsed);
  });

  for (final throwsAfterInner in [false, true]) {
    test(
      'capability getter reentry cannot overwrite owned job, throws=$throwsAfterInner',
      () async {
        final transport = Transport();
        final c = create(transport);
        var entered = false;
        Future<void>? inner;
        transport.onSupported = () {
          if (entered) return;
          entered = true;
          inner = c.check();
          transport.supportedThrows = throwsAfterInner;
        };
        final outer = c.check();
        if (throwsAfterInner) {
          await outer;
          await inner;
          expect(transport.reviews, 0);
          expect(c.report!.status, PythonSyntaxStatus.toolFailure);
          return;
        }
        expect(transport.reviews, 1);
        expect(c.busy, isTrue);
        transport.complete();
        await inner;
        await outer;
        expect(c.report!.status, PythonSyntaxStatus.parsed);
      },
    );
  }

  for (final action in [
    'dispose',
    'source',
    'source throw',
    'change back',
    'stop',
  ]) {
    test(
      'capability getter $action cannot publish or dispatch a stale result',
      () async {
        final transport = Transport();
        final c = create(transport);
        transport.onSupported = () {
          if (action == 'dispose') {
            c.dispose();
          } else if (action == 'stop') {
            c.stop();
          } else {
            c.changeSource({'main.py': 'changed'});
            if (action == 'change back') c.changeSource(files);
            transport.supportedThrows = action == 'source throw';
          }
        };
        await c.check();
        expect(transport.reviews, 0);
        expect(c.report, isNull);
        if (c.isDisposed) await c.released;
      },
    );
  }

  test(
    'slow capability inspection counts toward the monotonic deadline',
    () async {
      final transport = Transport();
      final c = create(transport, deadline: const Duration(milliseconds: 5));
      transport.onSupported = () {
        final clock = Stopwatch()..start();
        while (clock.elapsedMilliseconds < 15) {}
      };
      await c.check();
      expect(transport.reviews, 0);
      expect(c.report, isNull);
      expect(c.status, contains('deadline'));
    },
  );

  test(
    'a transport has only one lifetime owner, even after disposal',
    () async {
      final transport = Transport();
      final c = create(transport);
      expect(
        () => PythonSyntaxReviewController(files: files, transport: transport),
        throwsStateError,
      );
      c.dispose();
      await c.released;
      expect(
        () => PythonSyntaxReviewController(files: files, transport: transport),
        throwsStateError,
      );
      expect(
        () => PythonSyntaxReviewController(deadline: Duration.zero),
        throwsArgumentError,
      );
    },
  );

  for (final status in PythonSyntaxStatus.values) {
    test(
      '$status is syntax-only and only real syntax evidence is retained',
      () async {
        final transport = Transport();
        final c = create(transport);
        final pending = c.check();
        transport.complete(status);
        await pending;
        expect(c.report!.status, status);
        expect(c.report!.grantsExecution, isFalse);
        expect(
          c.lastCompletedReport != null,
          status == PythonSyntaxStatus.parsed ||
              status == PythonSyntaxStatus.syntaxError,
        );
      },
    );
  }

  for (final failure in [
    'malformed',
    'stale',
    'permission',
    'oversized',
    'async transport',
    'sync transport',
    'support',
  ]) {
    test('$failure never replaces last completed source with a pass', () async {
      final transport = Transport();
      final c = create(transport);
      var pending = c.check();
      transport.complete();
      await pending;
      final retained = c.lastCompletedReport;
      transport.supportedThrows = failure == 'support';
      if (failure == 'sync transport') {
        transport.onReview = (_) => throw StateError('PRIVATE');
      }
      pending = c.check();
      if (failure == 'async transport') {
        transport.pending.last.completeError(StateError('PRIVATE'));
      } else if (!['sync transport', 'support'].contains(failure)) {
        final raw = switch (failure) {
          'malformed' => '{bad JSON',
          'stale' => reply(PythonSyntaxRequest({'main.py': 'different'})),
          'permission' => jsonEncode({
            ...jsonDecode(reply(c.request!)) as Map<String, dynamic>,
            'executed': true,
          }),
          _ => 'x' * 16385,
        };
        transport.pending.last.complete(raw);
      }
      await pending;
      expect(c.report!.status, PythonSyntaxStatus.toolFailure);
      expect(c.lastCompletedReport, same(retained));
      expect(c.error, isNot(contains('PRIVATE')));
      expect(c.busy, isFalse);
    });
  }

  for (final action in ['stop', 'change back', 'invalid', 'dispose']) {
    test('$action from busy listener prevents dispatch', () async {
      final transport = Transport();
      final c = create(transport);
      var applied = false;
      c.addListener(() {
        if (!c.busy || applied) return;
        applied = true;
        switch (action) {
          case 'stop':
            c.stop();
          case 'change back':
            c.changeSource({'main.py': 'changed'});
            c.changeSource(files);
          case 'invalid':
            c.changeSource({});
          case 'dispose':
            c.dispose();
        }
      });
      await c.check();
      expect(transport.reviews, 0);
      expect(transport.cancels, 0);
      expect(c.report, isNull);
      expect(c.lastCompletedReport, isNull);
      if (c.isDisposed) await c.released;
      expect(c.busy, isFalse);
    });
  }

  for (final action in ['stop', 'change back', 'dispose']) {
    test(
      '$action retains last completed source read-only after a replacement',
      () async {
        final transport = Transport();
        final c = create(transport);
        var pending = c.check();
        transport.complete();
        await pending;
        final retainedRequest = c.lastCompletedRequest;
        final retainedReport = c.lastCompletedReport;
        pending = c.check();
        switch (action) {
          case 'stop':
            c.stop();
          case 'change back':
            c.changeSource({'main.py': 'changed'});
            c.changeSource(files);
          case 'dispose':
            c.dispose();
        }
        transport.complete(PythonSyntaxStatus.syntaxError);
        await pending;
        expect(c.report, isNull);
        expect(c.lastCompletedRequest, same(retainedRequest));
        expect(c.lastCompletedReport, same(retainedReport));
        expect(c.lastCompletedReport!.grantsExecution, isFalse);
      },
    );
  }

  for (final action in ['stop', 'change back', 'dispose']) {
    test(
      'synchronous transport $action cannot publish its returned source',
      () async {
        final transport = Transport();
        final c = create(transport);
        transport.onReview = (request) {
          switch (action) {
            case 'stop':
              c.stop();
            case 'change back':
              c.changeSource({'main.py': 'changed'});
              c.changeSource(files);
            case 'dispose':
              c.dispose();
          }
          return Future.value(reply(request));
        };
        await c.check();
        if (c.isDisposed) await c.released;
        expect(transport.reviews, 1);
        expect(transport.cancels, 1);
        expect(c.report, isNull);
        expect(c.lastCompletedReport, isNull);
      },
    );
  }

  for (final cleanupFirst in [false, true]) {
    test(
      'Stop keeps request and cleanup ownership, cleanup first=$cleanupFirst',
      () async {
        final transport = Transport()..cancelGate = Completer<void>();
        final c = create(transport);
        final pending = c.check();
        c.stop();
        c.stop();
        expect(transport.cancels, 1);
        expect(c.busy, isTrue);
        if (cleanupFirst) {
          transport.cancelGate!.complete();
          await pump();
          expect(c.busy, isTrue);
          transport.complete();
        } else {
          transport.complete();
          await pump();
          expect(c.busy, isTrue);
          transport.cancelGate!.complete();
        }
        await pending;
        expect(c.report, isNull);
        expect(c.lastCompletedReport, isNull);
        expect(c.busy, isFalse);
        expect(c.status, isNot(contains('Waiting')));
      },
    );
  }

  test('source change and change-back reject a late passing reply', () async {
    final transport = Transport()..cancelGate = Completer<void>();
    final c = create(transport);
    final pending = c.check();
    c.changeSource({'main.py': 'changed'});
    c.changeSource(files);
    transport.complete();
    await pump();
    expect(c.busy, isTrue);
    expect(c.report, isNull);
    expect(transport.cancels, 1);
    transport.cancelGate!.complete();
    await pending;
    expect(c.report, isNull);
    expect(c.lastCompletedReport, isNull);
  });

  for (final requestFirst in [false, true]) {
    test(
      'failed cleanup blocks new reviews until explicit retry, request first=$requestFirst',
      () async {
        final transport = Transport()..cancelError = StateError('PRIVATE');
        final c = create(transport);
        final pending = c.check();
        c.stop();
        await pump();
        if (requestFirst) {
          transport.complete();
          await pending;
        }
        expect(c.cleanupRequired, isTrue);
        expect(c.canRetryCleanup, isTrue);
        expect(c.busy, isTrue);
        await c.check();
        expect(transport.reviews, 1);
        c.changeSource({});
        transport.cancelError = null;
        transport.cancelGate = Completer<void>();
        final retry = c.retryCleanup();
        await c.retryCleanup();
        expect(transport.cancels, 2);
        expect(c.busy, isTrue);
        transport.cancelGate!.complete();
        await retry;
        expect(c.cleanupRequired, isFalse);
        expect(c.error, contains('bounded main.py'));
        if (!requestFirst) {
          expect(c.busy, isTrue);
          transport.complete();
          await pending;
        }
        expect(c.busy, isFalse);
        c.changeSource(files);
        final fresh = c.check();
        transport.complete();
        await fresh;
        expect(transport.reviews, 2);
        expect(c.error, isNull);
        expect(c.report!.status, PythonSyntaxStatus.parsed);
      },
    );
  }

  test(
    'asynchronous cancel failure retains ownership until successful retry',
    () async {
      final transport = Transport()..cancelGate = Completer<void>();
      final c = create(transport);
      final pending = c.check();
      c.stop();
      transport.cancelGate!.completeError(StateError('PRIVATE'));
      await pump();
      expect(c.cleanupRequired, isTrue);
      expect(c.error, isNot(contains('PRIVATE')));
      transport.cancelGate = null;
      await c.retryCleanup();
      expect(c.cleanupRequired, isFalse);
      expect(c.busy, isTrue);
      expect(c.error, isNull);
      transport.complete();
      await pending;
      expect(c.busy, isFalse);
    },
  );

  test(
    'asynchronous disposal failure remains owned and can be retried',
    () async {
      final transport = Transport()..disposeGate = Completer<void>();
      final c = create(transport);
      c.dispose();
      transport.disposeGate!.completeError(StateError('PRIVATE'));
      await pump();
      expect(c.busy, isTrue);
      expect(c.cleanupRequired, isTrue);
      transport.disposeGate = null;
      await c.retryCleanup();
      await c.released;
      expect(c.busy, isFalse);
      expect(c.error, isNull);
    },
  );

  test('cancellation reentry cannot duplicate cancel or dispose before request settlement', () async {
    final transport = Transport()..cancelGate = Completer<void>();
    final c = create(transport);
    transport.onCancel = () {
      c.stop();
      c.changeSource(files);
      c.dispose();
    };
    final pending = c.check();
    c.stop();
    expect(transport.cancels, 1);
    expect(transport.disposals, 0);
    transport.cancelGate!.complete();
    await pump();
    expect(transport.disposals, 0);
    transport.complete();
    await pending;
    await c.released;
    c.dispose();
    expect(transport.disposals, 1);
  });

  test('reentrant disposal suppresses remaining listeners and safely destroys notifier', () async {
    final transport = Transport();
    final c = create(transport);
    var after = 0;
    c.addListener(c.dispose);
    c.addListener(() => after++);
    await c.check();
    await c.released;
    expect(after, 0);
    expect(c.isDisposed, isTrue);
    expect(transport.reviews, 0);
    expect(transport.disposals, 1);
    c.dispose();
    c.notifyListeners();
    expect(after, 0);
  });

  test(
    'duplicate listener slots are removed on first reentrant disposal',
    () async {
      final transport = Transport();
      final c = create(transport);
      var calls = 0;
      void listener() {
        calls++;
        c.dispose();
      }

      c.addListener(listener);
      c.addListener(listener);
      await c.check();
      await c.released;
      expect(calls, 1);
      expect(() => c.addListener(listener), throwsStateError);
      expect(() => c.removeListener(listener), returnsNormally);
      c.notifyListeners();
      expect(calls, 1);
    },
  );

  test('nested notification disposal waits for outer unwind and suppresses remaining slots', () async {
    final transport = Transport();
    final c = create(transport);
    var nested = false;
    var after = 0;
    c.addListener(() {
      if (!nested) {
        nested = true;
        c.notifyListeners();
      } else {
        c.dispose();
      }
    });
    c.addListener(() => after++);
    await c.check();
    await c.released;
    expect(after, 0);
    expect(transport.reviews, 0);
    expect(transport.disposals, 1);
  });

  test(
    'dispose rejects late results and notifications while holding both futures',
    () async {
      final transport = Transport()..cancelGate = Completer<void>();
      final c = create(transport);
      var notifications = 0;
      c.addListener(() => notifications++);
      final pending = c.check();
      final before = notifications;
      c.dispose();
      c.dispose();
      transport.complete();
      await pump();
      expect(transport.disposals, 0);
      expect(c.busy, isTrue);
      transport.cancelGate!.complete();
      await pending;
      await c.released;
      expect(notifications, before);
      expect(c.report, isNull);
      expect(c.lastCompletedReport, isNull);
      expect(transport.cancels, 1);
      expect(transport.disposals, 1);
    },
  );

  test(
    'failed disposal is explicit and retryable without notifications',
    () async {
      final transport = Transport()..disposeError = StateError('PRIVATE');
      final c = create(transport);
      var released = false;
      unawaited(c.released.then((_) => released = true));
      c.dispose();
      await pump();
      expect(released, isFalse);
      expect(c.busy, isTrue);
      expect(c.cleanupRequired, isTrue);
      expect(c.error, contains('Retry cleanup'));
      transport.disposeError = null;
      await c.retryCleanup();
      await c.released;
      expect(c.busy, isFalse);
      expect(c.error, isNull);
      expect(transport.disposals, 2);
    },
  );

  test('failed cancellation remains retryable after disposal', () async {
    final transport = Transport()..cancelError = StateError('PRIVATE');
    final c = create(transport);
    final pending = c.check();
    c.dispose();
    transport.complete();
    await pending;
    expect(transport.disposals, 0);
    expect(c.cleanupRequired, isTrue);
    transport.cancelError = null;
    await c.retryCleanup();
    await c.released;
    expect(transport.disposals, 1);
    expect(c.lastCompletedReport, isNull);
  });

  test('deadline retains ownership and rejects the late reply', () async {
    final transport = Transport()..cancelGate = Completer<void>();
    final c = create(transport, deadline: const Duration(milliseconds: 5));
    final pending = c.check();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(transport.cancels, 1);
    expect(c.busy, isTrue);
    transport.complete();
    transport.cancelGate!.complete();
    await pending;
    expect(c.report, isNull);
    expect(c.lastCompletedReport, isNull);
    expect(c.status, contains('deadline'));
    expect(c.status, isNot(contains('Waiting')));
  });

  test(
    'elapsed deadline before dispatch rejects delayed timer delivery',
    () async {
      final transport = Transport();
      final c = create(transport, deadline: const Duration(milliseconds: 5));
      c.addListener(() {
        if (!c.busy) return;
        final clock = Stopwatch()..start();
        while (clock.elapsedMilliseconds < 15) {}
      });
      await c.check();
      expect(transport.reviews, 0);
      expect(c.report, isNull);
      expect(c.status, contains('deadline'));
    },
  );

  test(
    'elapsed deadline after synchronous transport work rejects a pass',
    () async {
      final transport = Transport();
      final c = create(transport, deadline: const Duration(milliseconds: 5));
      transport.onReview = (request) {
        final clock = Stopwatch()..start();
        while (clock.elapsedMilliseconds < 15) {}
        return Future.value(reply(request));
      };
      await c.check();
      expect(transport.reviews, 1);
      expect(transport.cancels, 1);
      expect(c.report, isNull);
      expect(c.lastCompletedReport, isNull);
    },
  );

  test('cancel settlement starts a fresh job without an extra stale busy notification', () async {
    final transport = Transport()..cancelGate = Completer<void>();
    final c = create(transport);
    var stopped = false;
    var newBusyNotifications = 0;
    var startingNew = false, startedNew = false;
    Future<void>? second;
    c.addListener(() {
      if (!c.busy && stopped && transport.reviews == 1) {
        startingNew = true;
        second = c.check();
        startingNew = false;
        startedNew = true;
        return;
      }
      if (c.busy && (startingNew || startedNew)) {
        // The new check notifies before it dispatches to the transport.
        newBusyNotifications++;
      }
    });
    final first = c.check();
    c.stop();
    stopped = true;
    transport.complete();
    await pump();
    transport.cancelGate!.complete();
    await first;
    expect(transport.reviews, 2);
    expect(newBusyNotifications, 1);
    transport.complete();
    await second;
    expect(transport.cancels, 1);
  });

  test(
    'completion notification may start a new review without stale cancellation',
    () async {
      final transport = Transport();
      final c = create(transport);
      Future<void>? second;
      c.addListener(() {
        if (!c.busy && c.report != null && transport.reviews == 1) {
          second = c.check();
        }
      });
      final first = c.check();
      transport.complete();
      await first;
      expect(transport.reviews, 2);
      transport.complete();
      await second;
      expect(transport.cancels, 0);
      expect(c.report!.status, PythonSyntaxStatus.parsed);
    },
  );
}
