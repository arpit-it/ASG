// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/services/self_snapshot.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class PreparationDirectory implements Directory {
  PreparationDirectory(this.real, this.resolve, this.observe, this.hold);
  final Directory real;
  final Future<String> Function(Directory) resolve;
  final void Function(String) observe;
  final Future<void> Function(String) hold;
  @override
  String get path => real.path;
  @override
  Future<String> resolveSymbolicLinks() => resolve(real);
  @override
  Future<Directory> createTemp([String? prefix]) async {
    observe('temporaryAllocation');
    final directory = await real.createTemp(prefix);
    await hold('temporary');
    return directory;
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      real.delete(recursive: recursive);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class PreparationFile implements File {
  PreparationFile(this.real, this.observe, this.hold, this.afterWrite);
  final File real;
  final void Function(String) observe;
  final Future<void> Function(String) hold;
  final void Function()? afterWrite;
  @override
  String get path => real.path;
  @override
  Future<String> resolveSymbolicLinks() async {
    observe('fileResolve');
    final resolved = await real.resolveSymbolicLinks();
    await hold('interpreter');
    return resolved;
  }

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    observe('helperWrite');
    final file = await real.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    afterWrite?.call();
    return file;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Stop during bundled helper delivery prevents new helper write',
    () async {
      const asset = 'tools/prepare_self_candidate.py';
      final expectedText = await rootBundle.loadString(asset);
      final savedBytes = await rootBundle.load(asset);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final previous = messenger.allMessagesHandler;
      final entered = Completer<void>(),
          release = Completer<void>(),
          stop = Completer<void>();
      final root = await Directory.systemTemp.createTemp('asg406-asset-stop-');
      final parent = await root.resolveSymbolicLinks();
      final snapshot = await Directory('$parent/snapshot').create();
      final scratch = await Directory('$parent/scratch').create();
      final interpreter = await File('$parent/inert-python')
          .writeAsString('INERT NONEXECUTABLE FILE');
      var stopped = false, assetRequests = 0;
      final events = <String>[];
      Future<void> noGate(String _) async {}
      void observe(String event) {
        events.add(event);
      }

      void requestStop() {
        stopped = true;
        if (!stop.isCompleted) stop.complete();
      }

      rootBundle.evict(asset);
      messenger.allMessagesHandler = (channel, handler, message) {
        if (channel == 'flutter/assets' &&
            message != null &&
            utf8.decode(
                  message.buffer.asUint8List(
                    message.offsetInBytes,
                    message.lengthInBytes,
                  ),
                ) ==
                asset) {
          assetRequests++;
          if (!entered.isCompleted) entered.complete();
          return release.future.then((_) => savedBytes);
        }
        if (previous != null) return previous(channel, handler, message);
        if (handler != null) return handler(message);
        return messenger.delegate.send(channel, message);
      };
      try {
        await IOOverrides.runZoned(
          () async {
            final result = readCandidateProposalSource(
              snapshot: snapshot.path,
              file: 'asg/lib/main.dart',
              python: interpreter.path,
              stop: stop.future,
              stopped: () => stopped,
            );
            final outcome = result.then<Object?>(
              (_) => null,
              onError: (Object error) => error,
            );
            try {
              await Future.any<void>([
                entered.future,
                outcome.then<void>(
                  (_) => throw StateError(
                    'Preparation returned before asset gate.',
                  ),
                ),
              ]).timeout(const Duration(seconds: 5));
              expect(await scratch.list().toList(), hasLength(1));
              requestStop();
              release.complete();
              expect(
                await outcome.timeout(const Duration(seconds: 5)),
                isA<StateError>(),
              );
            } finally {
              requestStop();
              if (!release.isCompleted) release.complete();
              await outcome.timeout(const Duration(seconds: 5));
            }
          },
          createDirectory: (value) => PreparationDirectory(
            Zone.root.run(() => Directory(value)),
            (directory) {
              observe('directoryResolve');
              return directory.resolveSymbolicLinks();
            },
            observe,
            noGate,
          ),
          createFile: (value) => PreparationFile(
            Zone.root.run(() => File(value)),
            observe,
            noGate,
            null,
          ),
          getSystemTempDirectory: () => PreparationDirectory(
            scratch,
            (directory) => directory.resolveSymbolicLinks(),
            observe,
            noGate,
          ),
        );
        expect(assetRequests, 1);
        expect(events, [
          'directoryResolve',
          'fileResolve',
          'temporaryAllocation',
        ]);
        expect(await scratch.list().toList(), isEmpty);
        expect(await interpreter.readAsString(), 'INERT NONEXECUTABLE FILE');
      } finally {
        requestStop();
        if (!release.isCompleted) release.complete();
        messenger.allMessagesHandler = previous;
        rootBundle.evict(asset);
        // Reestablish the exact reviewed warm-cache state through the untouched
        // original asset handler, then prove the global interceptor was restored.
        expect(await rootBundle.loadString(asset), expectedText);
        expect(identical(messenger.allMessagesHandler, previous), true);
        await root.delete(recursive: true);
      }
    },
    skip: Platform.isMacOS ? false : 'Native proposal preparation requires macOS; #400 acceptance deferred.',
  );

  for (final phase in [
    'admittedPreparation',
    'alreadyStopped',
    'heldResolution',
    'heldInterpreter',
    'heldTemp',
  ]) {
    test(
      'native proposal preparation Stop $phase',
      () async {
        // Warm the existing reviewed bundled asset outside IOOverrides. This is
        // fixed helper text only; the helper and inert interpreter are never run.
        await rootBundle.loadString('tools/prepare_self_candidate.py');
        final root = await Directory.systemTemp.createTemp(
          'asg406-native-stop-',
        );
        final parent = await root.resolveSymbolicLinks();
        final snapshot = await Directory('$parent/snapshot').create();
        final scratch = await Directory('$parent/scratch').create();
        final interpreter = await File('$parent/inert-python')
            .writeAsString('INERT NONEXECUTABLE FILE');
        final entered = Completer<void>(),
            release = Completer<void>(),
            stop = Completer<void>();
        var stopped = phase == 'alreadyStopped';
        if (stopped) stop.complete();
        final afterStop = <String>[], allEvents = <String>[];
        void requestStop() {
          stopped = true;
          if (!stop.isCompleted) stop.complete();
        }

        void observe(String event) {
          allEvents.add(event);
          if (stopped) afterStop.add(event);
        }

        Future<void> hold(String boundary) async {
          if ((phase == 'heldInterpreter' && boundary == 'interpreter') ||
              (phase == 'heldTemp' && boundary == 'temporary')) {
            if (!entered.isCompleted) entered.complete();
            await release.future;
          }
        }

        Future<String> resolve(Directory directory) async {
          observe('directoryResolve');
          final value = await directory.resolveSymbolicLinks();
          if (phase == 'heldResolution' && directory.path == snapshot.path) {
            entered.complete();
            await release.future;
          }
          return value;
        }

        try {
          await IOOverrides.runZoned(
            () async {
              final result = readCandidateProposalSource(
                snapshot: snapshot.path,
                file: 'asg/lib/main.dart',
                python: interpreter.path,
                stop: stop.future,
                stopped: () => stopped,
              );
              // Observe errors immediately: a correct early refusal must never leave
              // the fixture waiting for a metadata boundary that was not entered.
              final outcome = result.then<Object?>(
                (_) => null,
                onError: (Object error) => error,
              );
              try {
                if (phase.startsWith('held')) {
                  await Future.any<void>([
                    entered.future,
                    outcome.then<void>(
                      (_) => throw StateError(
                        'Preparation returned before the intended gate.',
                      ),
                    ),
                  ]).timeout(const Duration(seconds: 5));
                  requestStop();
                  release.complete();
                }
                expect(
                  await outcome.timeout(const Duration(seconds: 5)),
                  isA<StateError>(),
                );
              } finally {
                requestStop();
                if (!release.isCompleted) release.complete();
                await outcome.timeout(const Duration(seconds: 5));
              }
            },
            createDirectory: (value) => PreparationDirectory(
              Zone.root.run(() => Directory(value)),
              resolve,
              observe,
              hold,
            ),
            createFile: (value) => PreparationFile(
              Zone.root.run(() => File(value)),
              observe,
              hold,
              phase == 'admittedPreparation' ? requestStop : null,
            ),
            getSystemTempDirectory: () =>
                PreparationDirectory(scratch, resolve, observe, hold),
          );
          expect(await interpreter.readAsString(), 'INERT NONEXECUTABLE FILE');
          expect(await scratch.list().toList(), isEmpty);
          if (phase == 'admittedPreparation') {
            expect(allEvents, [
              'directoryResolve',
              'fileResolve',
              'temporaryAllocation',
              'helperWrite',
            ]);
          }
          expect(afterStop, isEmpty);
        } finally {
          requestStop();
          if (!release.isCompleted) release.complete();
          await root.delete(recursive: true);
        }
      },
      skip: Platform.isMacOS ? false : 'Native proposal preparation requires macOS; #400 acceptance deferred.',
    );
  }
}
