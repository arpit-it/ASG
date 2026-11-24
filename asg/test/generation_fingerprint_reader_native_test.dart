// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:asg/services/generation_fingerprint_reader_native.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void faultWorker(List<Object?> args) {
  throw StateError('private worker error');
}

void invalidWorker(List<Object?> request) async {
  final events = request[0] as SendPort, mode = request[1] as String;
  final commands = ReceivePort();
  events.send(['ready', commands.sendPort]);
  await for (final command in commands) {
    if (command == 'cancel') {
      commands.close();
      return;
    }
    if (command == 'begin') {
      if (mode == 'bad-frame') {
        events.send(['unexpected']);
      } else {
        events.send([
          'closed',
          <String, String>{
            mode == 'bad-key' ? '../foreign' : 'main.dart': mode == 'bad-key'
                ? 'a' * 64
                : 'not-a-digest',
          },
          null,
          null,
        ]);
      }
    }
  }
}

void prematureWorker(List<Object?> request) async {
  final events = request[0] as SendPort, witness = request[1] as SendPort;
  final commands = ReceivePort();
  events.send(['ready', commands.sendPort]);
  events.send(['closed', <String, String>{}, null, null]);
  witness.send(await commands.first);
  commands.close();
}

void closedButAliveWorker(List<Object?> request) async {
  final events = request[0] as SendPort, witness = request[1] as SendPort;
  final commands = ReceivePort();
  events.send(['ready', commands.sendPort]);
  await for (final command in commands) {
    if (command == 'begin') {
      events.send(['closed', <String, String>{}, null, null]);
      witness.send('candidate-closed');
    } else if (command == 'cancel') {
      commands.close();
      return;
    }
  }
}

void previewCandidateWorker(List<Object?> request) async {
  final events = request[0] as SendPort, witness = request[1] as SendPort;
  final commands = ReceivePort();
  events.send(['ready', commands.sendPort]);
  await for (final command in commands) {
    if (command == 'begin') {
      events.send([
        'closed',
        Uint8List.fromList([1]),
        null,
        null,
      ]);
      witness.send('candidate');
    } else if (command == 'cancel') {
      commands.close();
      return;
    }
  }
}

void main() {
  Future<Directory> temporary() async {
    final root = await Directory.systemTemp.createTemp('asg-reader-lifecycle-');
    addTearDown(() => root.delete(recursive: true));
    final directory = Directory(await root.resolveSymbolicLinks());
    await File('${directory.path}/main.dart').writeAsString('owned');
    return directory;
  }

  void own(NativeGenerationFingerprintReader reader, {bool uncertain = false}) {
    addTearDown(
      () => expectLater(
        reader.dispose(),
        uncertain ? throwsStateError : completes,
      ),
    );
  }

  test(
    'normal reader closes before publishing exact hashes and can read again',
    () async {
      final root = await temporary(),
          reader = NativeGenerationFingerprintReader();
      own(reader);
      final expected = {
        'main.dart': sha256.convert('owned'.codeUnits).toString(),
      };
      expect(await reader.read(root.path, source: true), expected);
      expect(reader.cleanupConfirmed, isTrue);
      expect(await reader.read(root.path, source: false), expected);
    },
  );
  test('typed filesystem failure closes the job and permits retry', () async {
    final root = await temporary(),
        reader = NativeGenerationFingerprintReader();
    own(reader);
    await expectLater(
      reader.read('${root.path}/missing', source: true),
      throwsA(isA<FileSystemException>()),
    );
    expect(reader.cleanupConfirmed, isTrue);
    expect(await reader.read(root.path, source: true), isNotEmpty);
  });
  test('cancellation closes owned work and keeps reader reusable', () async {
    final root = await temporary(),
        reader = NativeGenerationFingerprintReader();
    own(reader);
    final result = expectLater(
      reader.read(root.path, source: true),
      throwsStateError,
    );
    await reader.cancel();
    await result;
    expect(reader.cleanupConfirmed, isTrue);
    expect(await reader.read(root.path, source: true), isNotEmpty);
  });
  test(
    'disposal permanently refuses new reads after owned work settles',
    () async {
      final root = await temporary(),
          reader = NativeGenerationFingerprintReader();
      own(reader);
      final result = expectLater(
        reader.read(root.path, source: true),
        throwsStateError,
      );
      await reader.dispose();
      await result;
      expect(reader.cleanupConfirmed, isTrue);
      await expectLater(reader.read(root.path, source: true), throwsStateError);
    },
  );
  test(
    'reservation covers delayed startup and cancel before acquisition',
    () async {
      final root = await temporary();
      final entered = Completer<void>(), release = Completer<void>();
      var starts = 0;
      final reader = NativeGenerationFingerprintReader.forTesting((
        launch,
      ) async {
        if (++starts == 1) {
          entered.complete();
          await release.future;
        }
        return launch.start();
      });
      own(reader);
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final result = expectLater(
        reader.read(root.path, source: true),
        throwsStateError,
      );
      await entered.future;
      await expectLater(reader.read(root.path, source: true), throwsStateError);
      var cancelled = false;
      final cleanup = reader.cancel().then((_) {
        cancelled = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, isFalse);
      expect(reader.cleanupConfirmed, isFalse);
      release.complete();
      await cleanup;
      await result;
      expect(reader.cleanupConfirmed, isTrue);
      expect(await reader.read(root.path, source: true), isNotEmpty);
      expect(starts, 2);
    },
  );
  test('late worker handle remains owned after cancellation exit', () async {
    final root = await temporary();
    final spawned = Completer<void>(), release = Completer<void>();
    final reader = NativeGenerationFingerprintReader.forTesting((launch) async {
      final owned = await launch.start();
      spawned.complete();
      await release.future;
      return owned;
    });
    own(reader);
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final result = expectLater(
      reader.read(root.path, source: true),
      throwsStateError,
    );
    await spawned.future;
    var disposed = false;
    final disposal = reader.dispose().then((_) {
      disposed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(disposed, isFalse);
    expect(reader.cleanupConfirmed, isFalse);
    release.complete();
    await disposal;
    await result;
    expect(reader.cleanupConfirmed, isTrue);
  });
  test(
    'known failure to spawn preserves failure and releases reservation',
    () async {
      final root = await temporary();
      var starts = 0;
      final reader = NativeGenerationFingerprintReader.forTesting((launch) {
        if (++starts == 1) {
          return Future.error(const FileSystemException('failed start'));
        }
        return launch.start();
      });
      own(reader);
      await expectLater(
        reader.read(root.path, source: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(reader.cleanupConfirmed, isTrue);
      expect(await reader.read(root.path, source: true), isNotEmpty);
    },
  );
  test(
    'unacknowledged worker fault stays private and retains unknown cleanup',
    () async {
      final root = await temporary();
      final reader = NativeGenerationFingerprintReader.forTesting(
        (launch) => Isolate.spawn(
          faultWorker,
          <Object?>[],
          onExit: launch.events,
          onError: launch.errors,
          errorsAreFatal: true,
        ),
      );
      own(reader, uncertain: true);
      await expectLater(
        reader.read(root.path, source: true),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Generated fingerprint cleanup could not be confirmed.',
          ),
        ),
      );
      expect(reader.cleanupConfirmed, isFalse);
      await expectLater(reader.read(root.path, source: true), throwsStateError);
    },
  );
  for (final mode in ['bad-frame', 'bad-key', 'bad-hash']) {
    test('$mode never authorizes a result or overlapping read', () async {
      final root = await temporary();
      final reader = NativeGenerationFingerprintReader.forTesting(
        (launch) => Isolate.spawn(
          invalidWorker,
          [launch.events, mode],
          onExit: launch.events,
          onError: launch.errors,
          errorsAreFatal: true,
        ),
      );
      own(reader, uncertain: true);
      await expectLater(reader.read(root.path, source: true), throwsStateError);
      expect(reader.cleanupConfirmed, isFalse);
      await expectLater(reader.read(root.path, source: true), throwsStateError);
    });
  }
  test(
    'close before begin is refused while spawn handoff is pending',
    () async {
      final root = await temporary(), witness = ReceivePort();
      addTearDown(witness.close);
      final release = Completer<void>();
      final reader = NativeGenerationFingerprintReader.forTesting((
        launch,
      ) async {
        final owned = await Isolate.spawn(
          prematureWorker,
          [launch.events, witness.sendPort],
          onExit: launch.events,
          onError: launch.errors,
          errorsAreFatal: true,
        );
        await release.future;
        return owned;
      });
      own(reader, uncertain: true);
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final result = expectLater(
        reader.read(root.path, source: true),
        throwsStateError,
      );
      expect(await witness.first.timeout(const Duration(seconds: 3)), 'cancel');
      expect(reader.cleanupConfirmed, isFalse);
      release.complete();
      await result;
      expect(reader.cleanupConfirmed, isFalse);
    },
  );
  test(
    'closed candidate is quarantined until worker exit and Stop wins',
    () async {
      final root = await temporary();
      final witness = ReceivePort();
      addTearDown(witness.close);
      final reader = NativeGenerationFingerprintReader.forTesting(
        (launch) => Isolate.spawn(
          closedButAliveWorker,
          [launch.events, witness.sendPort],
          onExit: launch.events,
          onError: launch.errors,
          errorsAreFatal: true,
        ),
      );
      own(reader);
      var completed = false;
      final result = expectLater(
        reader.read(root.path, source: true).whenComplete(() {
          completed = true;
        }),
        throwsStateError,
      );
      expect(
        await witness.first.timeout(const Duration(seconds: 3)),
        'candidate-closed',
      );
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      expect(reader.cleanupConfirmed, isFalse);
      await expectLater(reader.read(root.path, source: true), throwsStateError);
      await reader.cancel();
      await result;
      expect(reader.cleanupConfirmed, isTrue);
    },
  );
  test(
    'metadata shares startup reservation and cancellation with source reads',
    () async {
      final root = await temporary();
      final entered = Completer<void>(), release = Completer<void>();
      final reader = NativeGenerationFingerprintReader.forTesting((
        launch,
      ) async {
        entered.complete();
        await release.future;
        return launch.start();
      });
      own(reader);
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final checking = expectLater(
        reader.readResolution(root.path),
        throwsStateError,
      );
      await entered.future;
      await expectLater(reader.read(root.path, source: true), throwsStateError);
      var settled = false;
      final cleanup = reader.cancel().then((_) {
        settled = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      release.complete();
      await cleanup;
      await checking;
      expect(reader.cleanupConfirmed, isTrue);
    },
  );
  test('actual owned preview bytes preserve digest decisions and typed failures across modes', () async {
    final root = await temporary(),
        reader = NativeGenerationFingerprintReader();
    own(reader);
    final filename = '${root.path}/main.dart';
    expect(
      await reader.readVerifiedBytes(
        filename,
        sha256.convert('owned'.codeUnits).toString(),
      ),
      'owned'.codeUnits,
    );
    expect(reader.cleanupConfirmed, isTrue);
    expect(await reader.readVerifiedBytes(filename, '0' * 64), isNull);
    await expectLater(
      reader.readVerifiedBytes('${root.path}/missing', '0' * 64),
      throwsA(isA<FileSystemException>()),
    );
    expect(reader.cleanupConfirmed, isTrue);
    expect(await reader.read(root.path, source: true), isNotEmpty);
  });
  test(
    'preview mode refuses special and oversized files before acquisition',
    () async {
      final root = await temporary(),
          reader = NativeGenerationFingerprintReader();
      own(reader);
      final pipe = '${root.path}/pipe';
      expect((await Process.run('/usr/bin/mkfifo', [pipe])).exitCode, 0);
      expect(
        await reader
            .readVerifiedBytes(pipe, '0' * 64)
            .timeout(const Duration(seconds: 3)),
        isNull,
      );
      final file = File('${root.path}/large');
      final handle = await file.open(mode: FileMode.write);
      try {
        await handle.truncate(65 * 1024 * 1024);
      } finally {
        await handle.close();
      }
      expect(await reader.readVerifiedBytes(file.path, '0' * 64), isNull);
      expect(reader.cleanupConfirmed, isTrue);
      expect(await file.length(), 65 * 1024 * 1024);
    },
  );
  test(
    'preview candidate remains quarantined until exit and cancellation wins',
    () async {
      final root = await temporary(), witness = ReceivePort();
      addTearDown(witness.close);
      final reader = NativeGenerationFingerprintReader.forTesting(
        (launch) => Isolate.spawn(
          previewCandidateWorker,
          [launch.events, witness.sendPort],
          onExit: launch.events,
          onError: launch.errors,
          errorsAreFatal: true,
        ),
      );
      own(reader);
      var settled = false;
      final checked = expectLater(
        reader
            .readVerifiedBytes('${root.path}/main.dart', '0' * 64)
            .whenComplete(() => settled = true),
        throwsStateError,
      );
      expect(
        await witness.first.timeout(const Duration(seconds: 3)),
        'candidate',
      );
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      await expectLater(reader.readResolution(root.path), throwsStateError);
      await reader.cancel();
      await checked;
      expect(reader.cleanupConfirmed, isTrue);
    },
  );
  test(
    'a map acknowledgment never authorizes preview bytes or confirmed cleanup',
    () async {
      final root = await temporary(), witness = ReceivePort();
      addTearDown(witness.close);
      final reader = NativeGenerationFingerprintReader.forTesting(
        (launch) => Isolate.spawn(
          closedButAliveWorker,
          [launch.events, witness.sendPort],
          onExit: launch.events,
          onError: launch.errors,
          errorsAreFatal: true,
        ),
      );
      own(reader, uncertain: true);
      await expectLater(
        reader.readVerifiedBytes('${root.path}/main.dart', '0' * 64),
        throwsStateError,
      );
      expect(reader.cleanupConfirmed, isFalse);
      await expectLater(reader.read(root.path, source: true), throwsStateError);
    },
  );
}
