// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/python/python_syntax_review.dart';
import 'package:asg/services/python/python_syntax_transport.dart';
import 'package:asg/services/python/python_syntax_worker_input.dart';

class _Input implements PythonSyntaxWorkerInput {
  int writes = 0, closes = 0;
  List<int>? bytes;
  Completer<void>? writeGate, closeGate;
  Object? writeError, closeError;
  void Function()? onWrite, onClose;
  @override
  Future<void> write(List<int> value) {
    writes++;
    bytes = value;
    onWrite?.call();
    if (writeError != null) throw writeError!;
    return writeGate?.future ?? Future.value();
  }

  @override
  Future<void> close() {
    closes++;
    onClose?.call();
    if (closeError != null) throw closeError!;
    return closeGate?.future ?? Future.value();
  }
}

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  final request = PythonSyntaxRequest({'main.py': 'print("😀")\n'});

  test('canonical immutable request settles write before one EOF', () async {
    final port = _Input()..writeGate = Completer<void>();
    final delivery = PythonSyntaxWorkerInputDelivery(port);
    final pending = delivery.deliver(request, revoked: () => false);
    expect(port.writes, 1);
    expect(port.closes, 0);
    expect(jsonDecode(utf8.decode(port.bytes!)), {
      'version': 1,
      'requestDigest': request.digest,
      'files': request.files,
    });
    expect(() => port.bytes!.add(0), throwsUnsupportedError);
    port.writeGate!.complete();
    await pending;
    await delivery.inputReleased;
    expect(port.closes, 1);
    expect(delivery.inputClosed, true);
    expect(delivery.cleanupRequired, false);
  });

  test(
    'revoked before delivery makes no write and closes only owned input',
    () async {
      final port = _Input();
      final delivery = PythonSyntaxWorkerInputDelivery(port);
      await expectLater(
        delivery.deliver(request, revoked: () => true),
        throwsFormatException,
      );
      expect(port.writes, 0);
      expect(port.closes, 1);
      expect(delivery.inputClosed, true);
    },
  );

  test(
    'revoked while writing cannot finish before write and closure settle',
    () async {
      final port = _Input()
        ..writeGate = Completer<void>()
        ..closeGate = Completer<void>();
      final delivery = PythonSyntaxWorkerInputDelivery(port);
      var revoked = false, settled = false;
      final result = delivery
          .deliver(request, revoked: () => revoked)
          .then<void>(
            (_) {
              fail('Must revoke');
            },
            onError: (Object e) {
              expect(e, isFormatException);
            },
          )
          .whenComplete(() {
            settled = true;
          });
      revoked = true;
      await tick();
      expect(port.closes, 0);
      port.writeGate!.complete();
      await tick();
      expect(port.closes, 1);
      expect(settled, false);
      port.closeGate!.complete();
      await result;
      expect(delivery.inputClosed, true);
    },
  );

  test('failed write is observed and still closes input', () async {
    final port = _Input()..writeError = StateError('private details');
    final delivery = PythonSyntaxWorkerInputDelivery(port);
    await expectLater(
      delivery.deliver(request, revoked: () => false),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'safe error',
          isNot(contains('private')),
        ),
      ),
    );
    expect(port.closes, 1);
    expect(delivery.inputClosed, true);
  });

  test(
    'failed closure retains ownership until explicit successful retry',
    () async {
      final port = _Input()..closeError = StateError('still owned');
      final delivery = PythonSyntaxWorkerInputDelivery(port);
      var released = false;
      delivery.inputReleased.then((_) {
        released = true;
      });
      await expectLater(
        delivery.deliver(request, revoked: () => false),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      expect(delivery.cleanupRequired, true);
      expect(delivery.inputClosed, false);
      expect(released, false);
      await expectLater(
        delivery.retryCleanup(),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      expect(released, false);
      port.closeError = null;
      await delivery.retryCleanup();
      await delivery.inputReleased;
      expect(port.closes, 3);
      expect(released, true);
      expect(delivery.cleanupRequired, false);
    },
  );

  test(
    'pending closure and reentrant retry share one reserved attempt',
    () async {
      final port = _Input()..closeGate = Completer<void>();
      final delivery = PythonSyntaxWorkerInputDelivery(port);
      Future<void>? nested;
      port.onClose = () {
        nested = delivery.retryCleanup();
      };
      final pending = delivery.deliver(request, revoked: () => false);
      await tick();
      final retry = delivery.retryCleanup();
      expect(port.closes, 1);
      port.closeGate!.complete();
      await Future.wait([pending, retry, nested!]);
      expect(port.closes, 1);
    },
  );

  test('delayed write failure is observed before owned input closes', () async {
    final port = _Input()..writeGate = Completer<void>();
    final delivery = PythonSyntaxWorkerInputDelivery(port);
    final pending = expectLater(
      delivery.deliver(request, revoked: () => false),
      throwsFormatException,
    );
    expect(port.closes, 0);
    port.writeGate!.completeError(StateError('async write error'));
    await pending;
    expect(port.closes, 1);
    expect(delivery.inputClosed, true);
  });

  test('delayed close failure is shared without unhandled errors or implicit retry', () async {
    final port = _Input()..closeGate = Completer<void>();
    final delivery = PythonSyntaxWorkerInputDelivery(port);
    final pending = expectLater(
      delivery.deliver(request, revoked: () => false),
      throwsA(isA<PythonSyntaxCleanupFailure>()),
    );
    await tick();
    final retry = expectLater(
      delivery.retryCleanup(),
      throwsA(isA<PythonSyntaxCleanupFailure>()),
    );
    expect(port.closes, 1);
    port.closeGate!.completeError(StateError('async close error'));
    await Future.wait([pending, retry]);
    expect(delivery.cleanupRequired, true);
    expect(delivery.inputClosed, false);
    expect(port.closes, 1);
    port.closeGate = null;
    await delivery.retryCleanup();
    expect(port.closes, 2);
    expect(delivery.inputClosed, true);
  });

  test(
    'delivery and port ownership cannot be reused even after release',
    () async {
      final port = _Input();
      final delivery = PythonSyntaxWorkerInputDelivery(port);
      await delivery.deliver(request, revoked: () => false);
      await expectLater(
        delivery.deliver(request, revoked: () => false),
        throwsStateError,
      );
      expect(() => PythonSyntaxWorkerInputDelivery(port), throwsStateError);
      expect(port.writes, 1);
      expect(port.closes, 1);
    },
  );
}
