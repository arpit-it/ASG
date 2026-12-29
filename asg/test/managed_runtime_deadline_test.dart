// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/services/managed_runtime_native.dart';
import 'package:flutter_test/flutter_test.dart';

// Advance only the receipt deadline, leaving ordinary polling and the real
// private socket exchange alone. The outer timeout also catches a missing bound.
Future<void> _expireRead(
  Future<void> Function() operation,
  bool Function() blocked,
) {
  return runZoned(
    operation,
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, duration, callback) {
        if (blocked() && duration > const Duration(seconds: 5)) {
          expect(duration, lessThanOrEqualTo(const Duration(seconds: 12)));
          return parent.createTimer(zone, Duration.zero, callback);
        }
        return parent.createTimer(zone, duration, callback);
      },
    ),
  ).timeout(const Duration(seconds: 3));
}

void main() {
  for (final restore in [false, true]) {
    final action = restore ? 'restore' : 'startup';
    test(
      'a stalled $action receipt releases control for a fresh attempt',
      () async {
        final root = await Directory.systemTemp.createTemp('asg-deadline-');
        addTearDown(() => root.delete(recursive: true));
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final port = socket.port;
        await socket.close();
        expect(port, isNot(8765));
        for (final name in ['qwen_server.py', 'qwen_backends.py']) {
          await File('tools/$name').copy('${root.path}/$name');
        }
        // No model or public inference handler. Reuse the bridge's real
        // private control and Stop implementation on a disposable port.
        final script = await File('${root.path}/fixture.py').writeAsString("""
import os, signal, sys
from pathlib import Path
signal.signal(signal.SIGALRM, signal.default_int_handler)
signal.alarm(20)
sys.path.insert(0, str(Path(__file__).resolve().parent))
from qwen_server import ThreadingHTTPServer, _managed_control
server = ThreadingHTTPServer(('127.0.0.1', $port), None)
_managed_control(server, os.environ.pop('ASG_MANAGED_RUNTIME_KEY'), $port).set()
signal.pause()
""");
        const python = '/usr/bin/python3';
        final args = ['-I', '-S', '-B', script.path];
        final peerStopped = Completer<void>();
        final first = ManagedRuntimeNative(
          port,
          () async => root,
          (_) {},
          () => peerStopped.complete(),
        );
        addTearDown(() async {
          if (first.ownsProcess) await first.stop();
        });
        await first.start(python, args);
        if (!restore) await first.stop();
        final file = File('${root.path}/managed-$port/service.json');
        final previous = await file.readAsString();
        final delayed = Completer<Directory>();
        var reads = 0;
        var stops = 0;
        final logs = <String>[];
        // Startup first sees the previous launch's stale, well-formed record.
        // Restore instead stalls before reading a genuinely live receipt.
        final stallAt = restore ? 1 : 2;
        final service = ManagedRuntimeNative(
          port,
          () => ++reads == stallAt ? delayed.future : Future.value(root),
          logs.add,
          () => stops++,
        );
        addTearDown(() async {
          if (service.ownsProcess) await service.stop();
        });
        final attempt = _expireRead(
          restore
              ? service.restoreOwnership
              : () => service.start(python, [
                  '-I',
                  '-S',
                  '-B',
                  '-c',
                  'raise SystemExit(2)',
                ]),
          () => reads == stallAt,
        );
        if (restore) {
          await attempt;
        } else {
          await expectLater(
            attempt,
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'message',
                contains('did not confirm ownership'),
              ),
            ),
          );
        }
        expect(reads, stallAt);
        expect(service.ownsProcess, isFalse);
        expect(service.identity, isNull);
        expect(service.loading, isFalse);
        await expectLater(service.stop(), throwsStateError);
        expect(stops, 0);
        expect(logs, isEmpty);
        expect(await file.readAsString() == previous, isTrue);

        // The failed attempt cannot replace or retire the next owner.
        if (restore) {
          await service.restoreOwnership();
        } else {
          await service.start(python, args);
        }
        final owner = service.identity;
        expect(owner, isNotNull);
        final acceptedReads = reads;
        delayed.complete(root);
        expect(await file.readAsString() == previous, restore);
        expect(service.identity, same(owner));
        expect(logs, hasLength(1));
        expect(stops, 0);
        await service.stop();
        expect(stops, 1);
        expect(service.ownsProcess, isFalse);
        expect(reads, acceptedReads);
        await peerStopped.future.timeout(const Duration(seconds: 8));
        expect(first.ownsProcess, isFalse);
      },
      skip: !Platform.isMacOS && !Platform.isLinux,
    );
  }
}
