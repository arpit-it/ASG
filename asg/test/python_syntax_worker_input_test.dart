// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/python/python_syntax_review.dart';
import 'package:asg/services/python/python_syntax_transport.dart';
import 'package:asg/services/python/python_syntax_worker_input.dart';
import 'package:asg/services/python/python_syntax_wire_codec.dart';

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

/// Real IOSink target with memory effects only; no file, pipe or process.
class _MemoryConsumer implements StreamConsumer<List<int>> {
  final accepted = <int>[];
  int closes = 0;
  Object? closeError;
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final bytes in stream) {
      accepted.addAll(bytes);
    }
  }

  @override
  Future<void> close() async {
    closes++;
    if (closeError != null) throw closeError!;
  }
}

class _Frames implements PythonSyntaxSupervisorWriter {
  final frames = <List<int>>[];
  int closes = 0;
  Completer<void>? writeGate, closeGate;
  Object? writeError, closeError;
  void Function()? onWrite, onClose;
  @override
  Future<void> write(List<int> bytes) async {
    frames.add(List<int>.of(bytes));
    onWrite?.call();
    if (writeError != null) throw writeError!;
    await writeGate?.future;
  }

  @override
  Future<void> close() async {
    closes++;
    onClose?.call();
    if (closeError != null) throw closeError!;
    await closeGate?.future;
  }
}

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  final request = PythonSyntaxRequest({'main.py': 'print("😀")\n'});

  test(
    'supervisor delivery closes logically and keeps physical Stop available',
    () async {
      final physical = _Frames();
      final control = PythonSyntaxSupervisorInput(physical);
      final delivery = PythonSyntaxWorkerInputDelivery(control);
      await delivery.deliver(request, revoked: () => false);
      expect(physical.frames, [
        PythonSyntaxWireCodec.encodeSupervisorRequest(request),
        PythonSyntaxWireCodec.encodeSupervisorEof(),
      ]);
      expect(delivery.inputClosed, true);
      expect(physical.closes, 0);
      await control.requestStop();
      await control.requestStop();
      expect(
        physical.frames.last,
        PythonSyntaxWireCodec.encodeSupervisorStop(),
      );
      expect(physical.frames.length, 3);
      await control.release();
      expect(physical.closes, 1);
      expect(control.physicalInputReleased, true);
    },
  );

  test(
    'Stop during request serializes after it and suppresses logical EOF',
    () async {
      final physical = _Frames()..writeGate = Completer<void>();
      final control = PythonSyntaxSupervisorInput(physical);
      final delivery = PythonSyntaxWorkerInputDelivery(control);
      final delivering = expectLater(
        delivery.deliver(request, revoked: () => false),
        throwsFormatException,
      );
      await tick();
      final stopped = control.requestStop();
      expect(physical.frames.length, 1);
      physical.writeGate!.complete();
      await stopped;
      await delivering;
      expect(physical.frames, [
        PythonSyntaxWireCodec.encodeSupervisorRequest(request),
        PythonSyntaxWireCodec.encodeSupervisorStop(),
      ]);
      expect(physical.closes, 0);
      await control.release();
    },
  );

  test(
    'uncertain request cannot replay and release supplies fresh settlement',
    () async {
      final physical = _Frames()
        ..writeError = StateError('PRIVATE after effect');
      final control = PythonSyntaxSupervisorInput(physical);
      final delivery = PythonSyntaxWorkerInputDelivery(control);
      await expectLater(
        delivery.deliver(request, revoked: () => false),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      expect(control.writeUncertain, true);
      await expectLater(
        delivery.retryCleanup(),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      await expectLater(
        control.requestStop(),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      expect(physical.frames.length, 1);
      await control.release();
      await delivery.retryCleanup();
      await delivery.inputReleased;
      expect(physical.frames.length, 1);
      expect(delivery.cleanupRequired, false);
    },
  );

  test(
    'logical close fences later writes and writer ownership cannot overlap',
    () async {
      final physical = _Frames();
      final control = PythonSyntaxSupervisorInput(physical);
      expect(() => PythonSyntaxSupervisorInput(physical), throwsStateError);
      expect(() => PythonSyntaxWorkerInputDelivery(physical), throwsStateError);
      final closed = control.close();
      await expectLater(
        control.write(PythonSyntaxWireCodec.encode(request)),
        throwsFormatException,
      );
      await closed;
      expect(physical.frames, isEmpty);
      await control.release();
    },
  );

  test('early Stop and malformed input cannot dispatch a request', () async {
    final physical = _Frames();
    final control = PythonSyntaxSupervisorInput(physical);
    final stopped = control.requestStop();
    await expectLater(
      control.write(PythonSyntaxWireCodec.encode(request)),
      throwsFormatException,
    );
    await stopped;
    expect(physical.frames, [PythonSyntaxWireCodec.encodeSupervisorStop()]);
    await control.close();
    await control.release();
    final invalidPort = _Frames();
    final invalid = PythonSyntaxSupervisorInput(invalidPort);
    await expectLater(invalid.write([255]), throwsFormatException);
    await invalid.close();
    expect(invalidPort.frames, isEmpty);
    expect(invalidPort.closes, 0);
    await invalid.release();
  });

  test(
    'failed logical EOF is sticky until confirmed physical release',
    () async {
      final physical = _Frames();
      physical.onWrite = () {
        if (physical.frames.length == 2) {
          physical.writeError = StateError('PRIVATE EOF effect');
        }
      };
      final control = PythonSyntaxSupervisorInput(physical);
      final delivery = PythonSyntaxWorkerInputDelivery(control);
      await expectLater(
        delivery.deliver(request, revoked: () => false),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      await expectLater(
        delivery.retryCleanup(),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      expect(physical.frames.length, 2);
      expect(control.writeUncertain, true);
      expect(delivery.inputClosed, false);
      await control.release();
      await delivery.retryCleanup();
      expect(delivery.inputClosed, true);
      expect(physical.frames.length, 2);
    },
  );

  test(
    'failed Stop never replays and physical close retry needs fresh evidence',
    () async {
      final physical = _Frames();
      final control = PythonSyntaxSupervisorInput(physical);
      await PythonSyntaxWorkerInputDelivery(control)
          .deliver(request, revoked: () => false);
      physical.writeError = StateError('PRIVATE Stop effect');
      final first = control.requestStop();
      await expectLater(first, throwsA(isA<PythonSyntaxCleanupFailure>()));
      final second = control.requestStop();
      expect(identical(first, second), true);
      await expectLater(second, throwsA(isA<PythonSyntaxCleanupFailure>()));
      expect(physical.frames.length, 3);
      physical.closeError = StateError('PRIVATE physical close');
      await expectLater(
        control.release(),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      expect(control.physicalInputReleased, false);
      physical.closeError = null;
      await control.release();
      expect(control.physicalInputReleased, true);
      expect(physical.closes, 2);
      await control.requestStop();
      expect(physical.frames.length, 3);
    },
  );

  test(
    'physical release waits for write and shares a reentrant close attempt',
    () async {
      final physical = _Frames()
        ..writeGate = Completer<void>()
        ..closeGate = Completer<void>();
      final control = PythonSyntaxSupervisorInput(physical);
      final writing = expectLater(
        control.write(PythonSyntaxWireCodec.encode(request)),
        throwsFormatException,
      );
      await tick();
      Future<void>? nested;
      physical.onClose = () {
        nested = control.release();
      };
      final releasing = control.release();
      expect(identical(releasing, control.release()), true);
      expect(physical.closes, 0);
      physical.writeGate!.complete();
      await writing;
      await tick();
      expect(physical.closes, 1);
      expect(identical(releasing, nested), true);
      expect(control.physicalInputReleased, false);
      physical.closeGate!.complete();
      await releasing;
      expect(control.physicalInputReleased, true);
      expect(physical.frames.length, 1);
    },
  );

  test(
    'reentrant writer Stop uses the reserved queue without a second request',
    () async {
      final physical = _Frames();
      final control = PythonSyntaxSupervisorInput(physical);
      Future<void>? stopping;
      physical.onWrite = () {
        if (physical.frames.length == 1) stopping = control.requestStop();
      };
      await expectLater(
        PythonSyntaxWorkerInputDelivery(control)
            .deliver(request, revoked: () => false),
        throwsFormatException,
      );
      await stopping;
      expect(physical.frames, [
        PythonSyntaxWireCodec.encodeSupervisorRequest(request),
        PythonSyntaxWireCodec.encodeSupervisorStop(),
      ]);
      expect(physical.closes, 0);
      await control.release();
    },
  );

  test('real IOSink write error can follow an accepted memory prefix', () async {
    final consumer = _MemoryConsumer();
    final sink = IOSink(consumer);
    // Observe done before introducing an error, including cleanup paths.
    final done = sink.done.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    Stream<List<int>> interruptedFrame() async* {
      yield [123, 34, 118];
      throw StateError('simulated stream failure after accepted prefix');
    }

    try {
      await expectLater(sink.addStream(interruptedFrame()), throwsStateError);
      expect(consumer.accepted, [123, 34, 118]);
      expect(consumer.closes, 0);
      // A failed write neither rolls back the prefix nor releases this sink.
      // In particular, it supplies no permission to replay a request/EOF frame.
    } finally {
      await sink.close();
      await done;
    }
    expect(consumer.closes, 1);
    expect(consumer.accepted, [123, 34, 118]);
  });

  test('real IOSink repeated close retains the same failed acknowledgement', () async {
    final consumer = _MemoryConsumer()
      ..closeError = StateError('memory close failed');
    final sink = IOSink(consumer);
    final observed = sink.done.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    final first = sink.close();
    await expectLater(first, throwsStateError);
    final second = sink.close();
    expect(identical(first, second), true);
    await expectLater(second, throwsStateError);
    await observed;
    expect(consumer.closes, 1);
    expect(consumer.accepted, isEmpty);
    // Clearing a fixture error cannot make this IOSink's old done future pass.
    consumer.closeError = null;
    await expectLater(sink.close(), throwsStateError);
    expect(consumer.closes, 1);
    // Memory fixture teardown only, not evidence of native resource recovery.
    await consumer.close();
  });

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
