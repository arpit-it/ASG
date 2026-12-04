// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/receipt_permissions_native.dart';

import 'generation_directory_creation_test.dart' show OwnedDirectoryProcess;

Future<Object?> outcome(Future<void> work) async {
  try {
    await work;
    return null;
  } catch (error) {
    return error;
  }
}

void main() {
  test(
    'private directory requires authorization, exit and both pipe releases',
    () async {
      final process = OwnedDirectoryProcess();
      final destinations = <String>[];
      final service = NativeReceiptPermissions(
        startPermissionProcess: (value) async {
          destinations.add(value);
          process.finish();
          return process;
        },
      );
      var guards = 0;
      await service.makePrivate(
        '/fixture/receipt',
        authorizePermissions: () => guards++,
      );
      expect(destinations, ['/fixture/receipt']);
      expect(guards, 3);
      expect(service.busy, isFalse);
      expect(process.outputCancels, 1);
      expect(process.errorCancels, 1);
      expect(process.signals, isEmpty);
      await service.dispose();
    },
  );

  test(
    'invalid paths and withdrawn consent never dispatch or expose values',
    () async {
      var starts = 0;
      final service = NativeReceiptPermissions(
        startPermissionProcess: (_) async {
          starts++;
          throw StateError('PRIVATE_START');
        },
      );
      for (final destination in ['relative', '/bad\u0000path']) {
        final error = await outcome(
          service.makePrivate(destination, authorizePermissions: () {}),
        );
        expect(
          error.toString(),
          'Bad state: Receipt permission helper unavailable.',
        );
      }
      final error = await outcome(
        service.makePrivate(
          '/fixture/receipt',
          authorizePermissions: () {
            throw StateError('PRIVATE_APPROVAL');
          },
        ),
      );
      expect(
        error.toString(),
        'Bad state: Receipt permission helper unavailable.',
      );
      expect(starts, 0);
      await service.dispose();
    },
  );

  test(
    'late acquired handle remains owned and reserves location until settled',
    () async {
      final acquired = Completer<Process>();
      final entered = Completer<void>();
      final process = OwnedDirectoryProcess();
      var starts = 0;
      final service = NativeReceiptPermissions(
        startPermissionProcess: (_) {
          starts++;
          entered.complete();
          return acquired.future;
        },
        timeout: const Duration(milliseconds: 30),
        cleanupTimeout: const Duration(milliseconds: 20),
      );
      try {
        final result = outcome(
          service.makePrivate('/fixture/receipt', authorizePermissions: () {}),
        );
        await entered.future;
        expect(await result, isA<StateError>());
        expect(service.busy, isTrue);
        expect(service.pendingDestination, '/fixture/receipt');
        expect(
          await outcome(
            service.makePrivate('/fixture/other', authorizePermissions: () {}),
          ),
          isA<StateError>(),
        );
        expect(starts, 1);
        acquired.complete(process);
        await process.exit.future;
        for (var turn = 0; turn < 20 && service.busy; turn++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(process.signals, [ProcessSignal.sigkill]);
        expect(process.outputCancels, 1);
        expect(process.errorCancels, 1);
        expect(service.busy, isFalse);
        await service.dispose();
      } finally {
        if (!acquired.isCompleted) acquired.complete(process);
        process.releaseFixture();
      }
    },
  );

  test(
    'unknown exit and release retain reservation after bounded refusal',
    () async {
      final heldRelease = Completer<void>();
      final process = OwnedDirectoryProcess(
        exitOnKill: false,
        exitOnTerm: false,
        outputCleanup: () => heldRelease.future,
      );
      final service = NativeReceiptPermissions(
        startPermissionProcess: (_) async => process,
        timeout: const Duration(milliseconds: 30),
        cleanupTimeout: const Duration(milliseconds: 20),
      );
      try {
        expect(
          await outcome(
            service.makePrivate(
              '/fixture/receipt',
              authorizePermissions: () {},
            ),
          ),
          isA<StateError>(),
        );
        expect(service.busy, isTrue);
        expect(await outcome(service.dispose()), isA<StateError>());
        expect(service.busy, isTrue);
        expect(process.signals.contains(ProcessSignal.sigkill), isTrue);
      } finally {
        heldRelease.complete();
        process.releaseFixture();
      }
    },
  );
}
