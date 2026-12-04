// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asg/models/candidate_operation_receipt.dart';
import 'package:asg/models/candidate_launch_observation.dart';

import 'dart:async';

import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/plan_approval.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_receipt_native.dart';
import 'package:asg/services/receipt_permissions_native.dart';
import 'package:asg/services/generation_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

class UnsupportedReceiptHost extends NativeGenerationHost {
  UnsupportedReceiptHost({super.receiptFiles, super.loadAsset});
  @override
  bool get confinedVerificationSupported => false;
}

class GatedReceiptPermissions extends NativeReceiptPermissions {
  final entered = Completer<String>();
  final release = Completer<void>();
  bool disposed = false;
  @override
  Future<void> makePrivate(
    String destination, {
    required void Function() authorizePermissions,
  }) async {
    authorizePermissions();
    entered.complete(destination);
    await release.future;
    authorizePermissions();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class GatedDirectory implements Directory {
  GatedDirectory(this.inner, this.started, this.release);
  final Directory inner;
  final Completer<Directory> started;
  final Completer<void> release;
  @override
  String get path => inner.path;
  @override
  Directory get parent => inner.parent;
  @override
  Directory get absolute => inner.absolute;
  @override
  Future<Directory> create({bool recursive = false}) =>
      inner.create(recursive: recursive);
  @override
  Future<String> resolveSymbolicLinks() => inner.resolveSymbolicLinks();
  @override
  Future<bool> exists() => inner.exists();
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => inner.list(recursive: recursive, followLinks: followLinks);
  @override
  Future<Directory> createTemp([String? prefix]) async {
    final result = await inner.createTemp(prefix);
    await Process.run('/bin/chmod', ['755', result.path]);
    started.complete(result);
    await release.future;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Delay delivery only after the real flushed write completes. This does not
// simulate cancelling a kernel write or establish power-loss durability.
class DelayedContextFile implements File {
  DelayedContextFile(this.inner, this.written, this.release);
  final File inner;
  final Completer<File> written;
  final Completer<void> release;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    await inner.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    written.complete(inner);
    await release.future;
    return inner;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Track data reads separately from required cleanup of an acquired handle.
class TrackedReceiptHandle implements RandomAccessFile {
  TrackedReceiptHandle(this.inner, this.boundary, this.reached, this.release);
  final String boundary;
  final Completer<TrackedReceiptHandle> reached;
  final Completer<void> release;

  Future<void> pause(String current) async {
    if (current != boundary) return;
    reached.complete(this);
    await release.future;
  }

  final RandomAccessFile inner;
  int lengths = 0, reads = 0, closes = 0;

  @override
  Future<int> length() async {
    lengths++;
    final value = await inner.length();
    await pause('length');
    return value;
  }

  @override
  Future<Uint8List> read(int bytes) async {
    reads++;
    final value = await inner.read(bytes);
    await pause('read');
    return value;
  }

  @override
  Future<void> close() {
    closes++;
    return inner.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class DelayedReadFile implements File {
  DelayedReadFile(this.inner, this.boundary, this.opened, this.release);
  final String boundary;
  final File inner;
  final Completer<TrackedReceiptHandle> opened;
  final Completer<void> release;
  @override
  String get path => inner.path;
  @override
  File get absolute => inner.absolute;
  @override
  Future<String> resolveSymbolicLinks() => inner.resolveSymbolicLinks();
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    final handle = TrackedReceiptHandle(
      await inner.open(mode: mode),
      boundary,
      opened,
      release,
    );
    await handle.pause('open');
    return handle;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    test(
      'native receipt fixtures require POSIX file descriptors',
      () {},
      skip: 'Unavailable platform acceptance remains deferred under #400.',
    );
    return;
  }
  final producer = Platform.environment['ASG_RECEIPT_PRODUCER'];
  if (producer != null) {
    test('disposable receipt producer', () async {
      final input = jsonDecode(producer) as Map<String, dynamic>;
      final run = CandidateVerificationRun.fromJson(
        input['run'] as Map<String, dynamic>,
      );
      final files = CandidateReceiptFiles(
        root: () async => Directory(input['root'] as String),
      );
      final directory = await files.prepare(run, () {});
      final tools = Directory('tools').absolute.path;
      final script =
          'import sys; sys.path.insert(0,${jsonEncode(tools)}); '
          'import generation_command as g; '
          'r=g.CompletionReceipt(${jsonEncode(directory)},'
          '${jsonEncode(run.snapshot.directory)},${jsonEncode(run.snapshot.sdk)},"resolve"); '
          'r.publish(g.run(sys.executable,["-c", "print(123)"],'
          '${jsonEncode(run.snapshot.directory)},3)); r.close()';
      final result = await Process.run('python3', ['-I', '-B', '-c', script]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    });
    return;
  }
  late Directory temporary, candidate, sdk, root;
  late CandidateVerificationRun run;
  late CandidateReceiptFiles files;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('asg-receipt-files-');
    temporary = Directory(await temporary.resolveSymbolicLinks());
    candidate = await Directory('${temporary.path}/candidate').create();
    sdk = await Directory('${temporary.path}/sdk').create();
    root = Directory('${temporary.path}/receipts');
    files = CandidateReceiptFiles(root: () async => root);
    run = CandidateVerificationRun(
      number: 1,
      startedAt: DateTime.utc(2026),
      finished: false,
      dispatchId: 'candidate-p-1:3',
      snapshot: GeneratedProject(
        directory: candidate.path,
        sdk: sdk.path,
        python: 'python3',
        sources: {'lib/main.dart': 'a' * 64},
        confined: true,
        checkpointVersion: 1,
        phase: SourceGenerationPhase.verifying,
        pendingOperation: 'resolve',
        approval: PlanApproval(
          messageIndex: 0,
          content: 'recorded approval',
          context: 'inputs',
          approved: true,
          recordedAt: DateTime.utc(2026),
        ),
      ),
    );
  });
  tearDown(() async => temporary.delete(recursive: true));

  test('unsupported confinement refuses prepared verification before helper dispatch', () async {
    var loads = 0;
    final host = UnsupportedReceiptHost(
      receiptFiles: files,
      loadAsset: (_) async {
        loads++;
        throw StateError('Unexpected helper load');
      },
    );
    addTearDown(host.dispose);
    await host.prepareCandidateReceipts(run, () {});
    await expectLater(
      host.verify(run.snapshot, (_) async {}),
      throwsUnsupportedError,
    );
    expect(loads, 0);
    expect(await files.read(run), isEmpty);
    final directory = await root
        .list()
        .where((entry) => entry is Directory)
        .cast<Directory>()
        .single;
    expect(
      await File('${directory.path}/resolve.intent.json').exists(),
      isFalse,
    );
  });

  test('disposal during permission preparation retains reservation without context', () async {
    final permissions = GatedReceiptPermissions();
    final guarded = CandidateReceiptFiles(
      root: () async => root,
      permissions: () => permissions,
    );
    final preparing = guarded.prepare(run, () {});
    final refused = expectLater(preparing, throwsStateError);
    final directory = await permissions.entered.future;
    await guarded.dispose();
    expect(permissions.disposed, isTrue);
    permissions.release.complete();
    await refused;
    expect(await Directory(directory).exists(), isTrue);
    expect(await File('$directory/context.json').exists(), isFalse);
    await expectLater(
      CandidateReceiptFiles(root: () async => root).prepare(run, () {}),
      throwsStateError,
    );
  });

  Future<void> publish(String directory) async {
    final tools = Directory('tools').absolute.path;
    final command = jsonEncode("print('retained actual output')");
    final script =
        'import sys; sys.path.insert(0,${jsonEncode(tools)}); '
        'import generation_command as g; '
        'r=g.CompletionReceipt(${jsonEncode(directory)},${jsonEncode(candidate.path)},${jsonEncode(sdk.path)},"resolve"); '
        'result=g.run(sys.executable,["-c",$command],${jsonEncode(candidate.path)},3); '
        'r.publish(result); r.close()';
    final result = await Process.run('python3', ['-I', '-B', '-c', script]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  Future<File> writeLaunch(
    String directory, {
    Map<String, Object?>? patch,
  }) async {
    final context = jsonDecode(
      await File('$directory/context.json').readAsString(),
    );
    final intent = File('$directory/resolve.intent.json');
    if (!await intent.exists()) {
      await intent.writeAsString(
        jsonEncode({'version': 1, 'context': context, 'operation': 'resolve'}),
      );
    }
    return File('$directory/resolve.launch.json')..writeAsStringSync(
      jsonEncode({
        'version': 1,
        'context': context,
        'operation': 'resolve',
        'observation': 'commandRootCreated',
        ...?patch,
      }),
    );
  }

  test(
    'revocation during directory allocation prevents a new permission process',
    () async {
      final allocated = Completer<Directory>();
      final release = Completer<void>();
      final gated = GatedDirectory(root, allocated, release);
      var revoked = false;
      final preparing = CandidateReceiptFiles(root: () async => gated)
          .prepare(run, () {
            if (revoked) throw StateError('Preparation consent changed.');
          });
      final rejected = expectLater(preparing, throwsStateError);
      try {
        final directory = await allocated.future.timeout(
          const Duration(seconds: 5),
        );
        expect((await directory.stat()).mode & 0x3f, isNot(0));
        revoked = true;
        release.complete();
        await rejected;
        expect(
          (await directory.stat()).mode & 0x3f,
          isNot(0),
          reason:
              'No new permission mutation may start after consent was revoked.',
        );
        expect(await File('${directory.path}/context.json').exists(), isFalse);
        expect(
          await File('${directory.path}/resolve.launch.json').exists(),
          isFalse,
        );
      } finally {
        revoked = true;
        if (!release.isCompleted) release.complete();
        await rejected;
      }
    },
  );

  test(
    'native host closure guards preparation even with a no-op caller guard',
    () async {
      final allocated = Completer<Directory>();
      final release = Completer<void>();
      final gated = GatedDirectory(root, allocated, release);
      final host = NativeGenerationHost(
        receiptFiles: CandidateReceiptFiles(root: () async => gated),
      );
      var closed = false;
      final preparing = host.prepareCandidateReceipts(run, () {});
      final rejected = expectLater(preparing, throwsStateError);
      try {
        final directory = await allocated.future.timeout(
          const Duration(seconds: 5),
        );
        expect((await directory.stat()).mode & 0x3f, isNot(0));
        await host.dispose();
        closed = true;
        release.complete();
        await rejected;
        expect((await directory.stat()).mode & 0x3f, isNot(0));
        expect(await File('${directory.path}/context.json').exists(), isFalse);
        expect(
          await File('${directory.path}/resolve.launch.json').exists(),
          isFalse,
        );
      } finally {
        if (!closed) await host.dispose();
        if (!release.isCompleted) release.complete();
        await rejected;
      }
    },
  );

  test(
    'closed host refuses delayed completed context write without replay',
    () async {
      final written = Completer<File>();
      final release = Completer<void>();
      final parentZone = Zone.current;
      final host = NativeGenerationHost(receiptFiles: files);
      final preparing = IOOverrides.runZoned(
        () => host.prepareCandidateReceipts(run, () {}),
        createFile: (name) {
          final real = parentZone.run(() => File(name));
          return name.startsWith('${root.path}/') &&
                  name.endsWith('/context.json')
              ? DelayedContextFile(real, written, release)
              : real;
        },
      );
      final rejected = expectLater(preparing, throwsStateError);
      try {
        final context = await written.future.timeout(
          const Duration(seconds: 5),
        );
        final bytes = await context.readAsBytes();
        final reservation =
            (await root
                        .list()
                        .where(
                          (entry) =>
                              entry is File && entry.path.endsWith('.reserved'),
                        )
                        .toList())
                    .single
                as File;
        final reservationBytes = await reservation.readAsBytes();
        await host.dispose();
        release.complete();
        await rejected;
        expect(await context.readAsBytes(), bytes);
        expect(await reservation.readAsBytes(), reservationBytes);
        expect(await context.parent.list().length, 1);
        await expectLater(
          host.prepareCandidateReceipts(run, () {}),
          throwsStateError,
        );
        await expectLater(files.prepare(run, () {}), throwsStateError);
        expect(await context.readAsBytes(), bytes);
        expect(await reservation.readAsBytes(), reservationBytes);
        expect(await context.parent.list().length, 1);
      } finally {
        await host.dispose();
        if (!release.isCompleted) release.complete();
        await rejected;
      }
    },
  );

  for (final boundary in ['open', 'length', 'read']) {
    test(
      'revoked launch reader closes delayed $boundary result without further reads',
      () async {
        final directory = await files.prepare(run, () {});
        final context = File('$directory/context.json');
        final original = await context.readAsBytes();
        final opened = Completer<TrackedReceiptHandle>();
        final release = Completer<void>();
        final parentZone = Zone.current;
        var revoked = false;
        final pending = IOOverrides.runZoned(
          () => files.readLaunchObservations(
            run,
            checkCurrent: () {
              if (revoked) throw StateError('revoked');
            },
          ),
          createFile: (name) {
            final real = parentZone.run(() => File(name));
            return name == context.path
                ? DelayedReadFile(real, boundary, opened, release)
                : real;
          },
        );
        final refused = expectLater(pending, throwsStateError);
        try {
          final handle = await opened.future.timeout(
            const Duration(seconds: 5),
          );
          revoked = true;
          release.complete();
          await refused;
          expect(handle.lengths, boundary == 'open' ? 0 : 1);
          expect(handle.reads, boundary == 'read' ? 1 : 0);
          expect(handle.closes, 1);
          await expectLater(
            handle.inner.length(),
            throwsA(isA<FileSystemException>()),
          );
          expect(await context.readAsBytes(), original);
        } finally {
          if (!release.isCompleted) release.complete();
          await refused;
        }
      },
    );
  }

  test('actual helper process creation reopens independently from its completion', () async {
    final directory = await files.prepare(run, () {});
    final marker = File('${candidate.path}/observed-once.txt');
    final original = jsonEncode(run.toJson());
    final tools = Directory('tools').absolute.path;
    final command = jsonEncode(
      'from pathlib import Path; Path(${jsonEncode(marker.path)}).write_text("once")',
    );
    final script =
        'import sys;sys.path.insert(0,${jsonEncode(tools)});import generation_command as g;'
        'r=g.CompletionReceipt(${jsonEncode(directory)},${jsonEncode(candidate.path)},${jsonEncode(sdk.path)},"resolve");'
        'result=g.run(sys.executable,["-c",$command],${jsonEncode(candidate.path)},3,launch_observer=r.observe_launch);'
        'r.publish(result);r.close()';
    final producer = await Process.run('python3', ['-I', '-B', '-c', script]);
    expect(producer.exitCode, 0, reason: '${producer.stderr}');
    expect(await marker.readAsString(), 'once');
    final retained = <String, String>{};
    for (final name in [
      'context.json',
      'resolve.intent.json',
      'resolve.launch.json',
      'resolve.result.json',
    ]) {
      retained[name] = await File('$directory/$name').readAsString();
    }
    final reopened = CandidateReceiptFiles(root: () async => root);
    final launch = (await reopened.readLaunchObservations(run)).single;
    final result = (await reopened.read(run)).single;
    expect(launch.context.matches(result.context), isTrue);
    expect(launch.operation, result.operation);
    expect(result.result.exitCode, 0);
    expect(
      (jsonDecode(retained['resolve.result.json']!) as Map)['cleanup'],
      'unknown',
    );
    expect(jsonEncode(run.toJson()), original);
    expect(run.snapshot.steps, isEmpty);
    await expectLater(reopened.prepare(run, () {}), throwsStateError);
    for (final entry in retained.entries) {
      expect(await File('$directory/${entry.key}').readAsString(), entry.value);
    }
    expect(await marker.readAsString(), 'once');
  });

  test(
    'launch observation is independent from completion and preserves files',
    () async {
      final directory = await files.prepare(run, () {});
      final file = await writeLaunch(directory);
      final before = await file.readAsString();
      final original = jsonEncode(run.toJson());
      final observations = await files.readLaunchObservations(run);
      expect(observations.single.operation.name, 'resolve');
      expect(observations.single.context.dispatchId, run.dispatchId);
      expect(await files.read(run), isEmpty);
      expect(await file.readAsString(), before);
      expect(jsonEncode(run.toJson()), original);
    },
  );

  test(
    'legacy completion survives absent or corrupt optional launch evidence',
    () async {
      final directory = await files.prepare(run, () {});
      await publish(directory);
      final result = File('$directory/resolve.result.json');
      final before = await result.readAsString();
      expect(await files.readLaunchObservations(run), isEmpty);
      final context = jsonDecode(
        await File('$directory/context.json').readAsString(),
      ) as Map<String, dynamic>;
      for (final patch in <Map<String, Object?>>[
        {'version': 1.0},
        {'pid': 1},
        {'operation': 'build'},
        {'observation': 'cleanupConfirmed'},
        {
          'context': {...context, 'sourceFingerprint': 'f' * 64},
        },
        {
          'context': {...context, 'hostSessionId': 'different'},
        },
        {
          'context': {...context, 'dispatchId': 'other:3'},
        },
        {
          'context': {...context, 'approvalFingerprint': 'e' * 64},
        },
        {
          'context': {...context, 'executionFingerprint': 'e' * 64},
        },
      ]) {
        final file = await writeLaunch(directory, patch: patch);
        final bad = await file.readAsString();
        await expectLater(
          files.readLaunchObservations(run),
          throwsFormatException,
        );
        expect(await file.readAsString(), bad);
        expect((await files.read(run)).single.result.exitCode, 0);
        expect(await result.readAsString(), before);
      }
    },
  );

  test(
    'launch fact requires its unchanged matching operation intent',
    () async {
      final directory = await files.prepare(run, () {});
      final launch = await writeLaunch(directory);
      final before = await launch.readAsString();
      final intent = File('$directory/resolve.intent.json');
      final value =
          jsonDecode(await intent.readAsString()) as Map<String, dynamic>;
      await intent.delete();
      await expectLater(
        files.readLaunchObservations(run),
        throwsFormatException,
      );
      expect(await intent.exists(), isFalse);
      await intent.writeAsString(
        jsonEncode({...value, 'operation': 'analyze'}),
      );
      await expectLater(
        files.readLaunchObservations(run),
        throwsFormatException,
      );
      expect(await launch.readAsString(), before);
      expect(await files.read(run), isEmpty);
    },
  );

  test(
    'launch reader refuses duplicate oversized and linked metadata privately',
    () async {
      final directory = await files.prepare(run, () {});
      final file = await writeLaunch(directory);
      final valid = await file.readAsString();
      for (final bad in [
        valid.replaceFirst('{', '{"version":1,'),
        'x' * (CandidateLaunchObservation.metadataByteLimit + 1),
      ]) {
        await file.writeAsString(bad);
        await expectLater(
          files.readLaunchObservations(run),
          throwsA(
            isA<FormatException>().having(
              (error) => error.source,
              'private source',
              isNull,
            ),
          ),
        );
        expect(await file.readAsString(), bad);
      }
      await file.delete();
      final outside = File('${temporary.path}/outside-launch.json');
      await outside.writeAsString(valid);
      final link = await Link(file.path).create(outside.path);
      await expectLater(
        files.readLaunchObservations(run),
        throwsFormatException,
      );
      expect(await link.target(), outside.path);
      expect(await outside.readAsString(), valid);
    },
  );

  test(
    'closed or superseded launch reader stops before further access',
    () async {
      final directory = await files.prepare(run, () {});
      await writeLaunch(directory);
      var rootCalls = 0;
      final gate = Completer<Directory>();
      final guarded = CandidateReceiptFiles(
        root: () {
          rootCalls++;
          return gate.future;
        },
      );
      final host = NativeGenerationHost(receiptFiles: guarded);
      final reading = host.readCandidateLaunchObservations(run);
      expect(rootCalls, 1);
      await host.dispose();
      gate.complete(root);
      await expectLater(reading, throwsStateError);
      await expectLater(
        host.readCandidateLaunchObservations(run),
        throwsStateError,
      );
      expect(rootCalls, 1);
    },
  );

  CandidateReceiptContext budgetContext(int digits) => CandidateReceiptContext(
    dispatchId: 'owned:${'1' * digits}',
    sourceFingerprint: 'a' * 64,
    approvalFingerprint: 'b' * 64,
    executionFingerprint: 'c' * 64,
    hostSessionId: 'd' * 64,
  );
  CandidateVerificationRun budgetRun(int digits) => CandidateVerificationRun(
    number: run.number,
    startedAt: run.startedAt,
    finished: false,
    dispatchId: 'owned:${'1' * digits}',
    snapshot: run.snapshot,
  );
  for (final extra in [0, 100]) {
    test(
      'unpublishable receipt metadata refuses preparation before storage extra=$extra',
      () async {
        final digits =
            4096 -
            utf8.encode(jsonEncode(budgetContext(1).toJson())).length +
            1 +
            extra;
        await expectLater(
          files.prepare(budgetRun(digits), () {}),
          throwsFormatException,
        );
        expect(await root.exists(), isFalse);
      },
    );
  }
  test(
    'intent-only boundary refuses larger launch envelope before storage',
    () async {
      final one = {
        'version': 1,
        'context': budgetContext(1).toJson(),
        'operation': 'resolve',
      };
      final digits = 4096 - utf8.encode(jsonEncode(one)).length + 1;
      await expectLater(
        files.prepare(budgetRun(digits), () {}),
        throwsFormatException,
      );
      expect(await root.exists(), isFalse);
    },
  );

  test('exact maximum observation fits preparation helper publication and reader', () async {
    final one = {
      'version': 1,
      'context': budgetContext(1).toJson(),
      'operation': 'resolve',
      'observation': 'commandRootCreated',
    };
    final digits = 4096 - utf8.encode(jsonEncode(one)).length + 1;
    final value = budgetRun(digits);
    final directory = await files.prepare(value, () {});
    final tools = Directory('tools').absolute.path;
    final script =
        'import sys;sys.path.insert(0,${jsonEncode(tools)});import generation_command as g;'
        'r=g.CompletionReceipt(${jsonEncode(directory)},${jsonEncode(candidate.path)},${jsonEncode(sdk.path)},"resolve");'
        'r.publish({"exitCode":7,"output":"synthetic schema fixture; no command","timedOut":False,"cancelled":False,"outputLimitExceeded":False});r.close()';
    final published = await Process.run('python3', ['-I', '-B', '-c', script]);
    expect(published.exitCode, 0, reason: '${published.stderr}');
    expect(
      await File('$directory/resolve.intent.json').length(),
      lessThanOrEqualTo(4096),
    );
    final saved = await files.read(value);
    expect(saved.single.result.exitCode, 7);
    expect(saved.single.context.dispatchId, value.dispatchId);
    final observation = CandidateLaunchObservation(
      context: saved.single.context,
      operation: saved.single.operation,
    );
    expect(utf8.encode(jsonEncode(observation.toJson())).length, 4096);
  });

  for (final lostOutput in [false, true]) {
    test(
      'native prepared receipt with lost delivery=$lostOutput',
      () async {
        for (final relative in [
          'bin/flutter',
          'bin/cache/flutter_tools.snapshot',
          'bin/cache/dart-sdk/bin/dart',
          'packages/flutter_tools/.dart_tool/package_config.json',
        ]) {
          final file = File('${sdk.path}/$relative');
          await file.parent.create(recursive: true);
          await file.writeAsString('controlled adapter fixture');
        }
        final snapshot = GeneratedProject(
          directory: candidate.path,
          sdk: sdk.path,
          python: 'python3',
          sources: await NativeGenerationHost.fingerprints(
            candidate.path,
            source: true,
          ),
          confined: true,
          approval: run.snapshot.approval,
          checkpointVersion: 1,
        );
        final dispatched = CandidateVerificationRun(
          number: run.number,
          startedAt: run.startedAt,
          snapshot: snapshot,
          finished: false,
          dispatchId: run.dispatchId,
        );
        final tools = Directory('tools').absolute.path;
        final script =
            'import sys,json; sys.path.insert(0,${jsonEncode(tools)}); '
            'import generation_command as g; '
            'args=sys.argv; directory=args[args.index("--directory")+1]; sdk=args[args.index("--sdk")+1]; '
            'operation=args[args.index("--operation")+1]; receipt=args[args.index("--completion-receipts")+1]; '
            'writer=g.CompletionReceipt(receipt,directory,sdk,operation); '
            'result=g.run(sys.executable,["-c","print(123); raise SystemExit(7)"],directory,3); '
            'writer.publish(result); writer.close(); ${lostOutput ? 'raise SystemExit(23)' : 'print(json.dumps(result))'}';
        final host = NativeGenerationHost(
          receiptFiles: files,
          loadAsset: (_) async => script,
        );
        addTearDown(host.dispose);
        await host.prepareCandidateReceipts(dispatched, () {});
        var observedCompletion = false;
        GeneratedProject? pending;
        final verification = host.verify(snapshot, (value) async {
          pending = value;
          if (value.steps.isNotEmpty) {
            observedCompletion = true;
            expect(
              (await host.readCandidateReceipts(dispatched))
                  .single
                  .result
                  .exitCode,
              7,
            );
          }
        });
        if (lostOutput) {
          await expectLater(verification, throwsFormatException);
          expect(observedCompletion, isFalse);
          expect(pending!.pendingOperation, 'resolve');
          expect(pending!.steps, isEmpty);
          expect(
            (await host.readCandidateReceipts(dispatched))
                .single
                .result
                .exitCode,
            7,
          );
        } else {
          final failed = await verification;
          expect(observedCompletion, isTrue);
          expect(failed.steps.single.exitCode, 7);
          expect(failed.steps.single.output, '123\n');
          expect(failed.phase, SourceGenerationPhase.failed);
        }
      },
      skip: Platform.isMacOS ? false : 'Confined native verification requires macOS; unavailable-platform acceptance is deferred under #400.',
    );
  }

  for (final target in [
    'context',
    'intent',
    'result',
    'nested-result',
    'escaped',
  ]) {
    test('native receipt rejects duplicate JSON members in $target', () async {
      final directory = await files.prepare(run, () {});
      final contextFile = File('$directory/context.json');
      final contextRaw = await contextFile.readAsString();
      final context = jsonDecode(contextRaw);
      final intent = File('$directory/resolve.intent.json');
      final result = File('$directory/resolve.result.json');
      await intent.writeAsString(
        jsonEncode({'version': 1, 'context': context, 'operation': 'resolve'}),
      );
      await result.writeAsString(
        jsonEncode({
          'version': 1,
          'context': context,
          'operation': 'resolve',
          'result': {
            'exitCode': 0,
            'output': 'quoted "exitCode": 7',
            'timedOut': false,
            'outputLimitExceeded': false,
            'cancelled': false,
          },
          'cleanup': 'unknown',
        }),
      );
      expect(
        (await files.read(run)).single.result.output,
        'quoted "exitCode": 7',
      );
      final file = target == 'context'
          ? contextFile
          : target == 'intent'
          ? intent
          : result;
      final raw = await file.readAsString();
      final changed = target == 'nested-result'
          ? raw.replaceFirst('"exitCode":0', '"exitCode":9,"exitCode":0')
          : target == 'escaped'
          ? '{${r'"ver\u0073ion":1,'}${raw.substring(1)}'
          : '{"version":1,${raw.substring(1)}';
      await file.writeAsString(changed);
      await expectLater(files.read(run), throwsFormatException);
      expect(await file.readAsString(), changed);
    });
  }

  test('receipt survives disposable Flutter producer process exit', () async {
    final sdkRoot = Platform.environment['FLUTTER_ROOT'];
    expect(
      sdkRoot,
      isNotNull,
      reason: 'The existing Flutter test SDK is required.',
    );
    final before = jsonEncode(run.toJson());
    final journal = File('${temporary.path}/journal.json');
    final working = File('${temporary.path}/last-working.txt');
    await journal.writeAsString(before);
    await working.writeAsString('preserved output');
    final script =
        'import sys,json; sys.path.insert(0,${jsonEncode(Directory('tools').absolute.path)}); '
        'import generation_command as g; '
        'r=g.run(${jsonEncode('$sdkRoot/bin/flutter')},'
        '["test","--no-pub","--timeout","20s",'
        '"test/candidate_receipt_native_test.dart",'
        '"--plain-name","disposable receipt producer"],'
        '${jsonEncode(Directory.current.path)},60); '
        'print(json.dumps(r)); sys.exit(0 if r["exitCode"]==0 else 1)';
    final child = await Process.run(
      'python3',
      ['-I', '-B', '-c', script],
      environment: {
        'ASG_RECEIPT_PRODUCER': jsonEncode({
          'run': run.toJson(),
          'root': root.path,
        }),
      },
    );
    expect(child.exitCode, 0, reason: '${child.stdout} ${child.stderr}');
    // Producer has exited; a new service reads the unchanged serialized journal.
    final restored = CandidateVerificationRun.fromJson(
      jsonDecode(await journal.readAsString()) as Map<String, dynamic>,
    );
    final retained = await CandidateReceiptFiles(root: () async => root)
        .read(restored);
    expect(retained.single.result.exitCode, 0);
    expect(retained.single.result.output, '123\n');
    final results = await root
        .list(recursive: true)
        .where((entry) => entry.path.endsWith('/resolve.result.json'))
        .toList();
    final record = jsonDecode(
      await File(results.single.path).readAsString(),
    ) as Map<String, dynamic>;
    expect(record['cleanup'], 'unknown');
    expect(restored.finished, isFalse);
    expect(restored.snapshot.pendingOperation, 'resolve');
    expect(await journal.readAsString(), before);
    expect(await working.readAsString(), 'preserved output');
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('publisher crash after side effect leaves completion unknown', () async {
    final before = jsonEncode(run.toJson());
    final journal = File('${temporary.path}/interrupted-journal.json');
    await journal.writeAsString(before);
    final working = File('${temporary.path}/last-working.txt');
    await working.writeAsString('preserved output');
    final directory = await files.prepare(run, () {});
    final marker = File('${candidate.path}/actual-side-effect.txt');
    final command =
        'from pathlib import Path; Path(${jsonEncode(marker.path)}).write_text("once")';
    final script =
        'import sys,os; sys.path.insert(0,${jsonEncode(Directory('tools').absolute.path)}); '
        'import generation_command as g; '
        'r=g.CompletionReceipt(${jsonEncode(directory)},${jsonEncode(candidate.path)},${jsonEncode(sdk.path)},"resolve"); '
        'result=g.run(sys.executable,["-c",${jsonEncode(command)}],${jsonEncode(candidate.path)},3); '
        'assert result["exitCode"]==0; os._exit(19)';
    final producer = await Process.run('python3', ['-I', '-B', '-c', script]);
    expect(producer.exitCode, 19);
    expect(await marker.readAsString(), 'once');
    expect(await File('$directory/resolve.intent.json').exists(), isTrue);
    expect(await File('$directory/resolve.result.json').exists(), isFalse);
    final restored = CandidateVerificationRun.fromJson(
      jsonDecode(await journal.readAsString()) as Map<String, dynamic>,
    );
    expect(
      await CandidateReceiptFiles(root: () async => root).read(restored),
      isEmpty,
    );
    expect(jsonEncode(restored.toJson()), before);
    expect(await journal.readAsString(), before);
    expect(restored.finished, isFalse);
    expect(restored.snapshot.pendingOperation, 'resolve');
    expect(await working.readAsString(), 'preserved output');
    await expectLater(files.prepare(restored, () {}), throwsStateError);
    expect(await marker.readAsString(), 'once');
  });

  test('actual Python helper receipt survives a new reader without journal changes', () async {
    final before = jsonEncode(run.toJson());
    final directory = await files.prepare(run, () {});
    await publish(directory);
    final reopened = CandidateReceiptFiles(root: () async => root);
    final restoredRun = CandidateVerificationRun.fromJson(
      jsonDecode(jsonEncode(run.toJson())) as Map<String, dynamic>,
    );
    final receipts = await reopened.read(restoredRun);
    expect(receipts.single.context.dispatchId, run.dispatchId);
    expect(receipts.single.operation.name, 'resolve');
    expect(receipts.single.result.exitCode, 0);
    expect(receipts.single.result.output, 'retained actual output\n');
    expect(jsonEncode(run.toJson()), before);
    expect(run.finished, isFalse);
    expect(run.snapshot.pendingOperation, 'resolve');
    await expectLater(files.prepare(run, () {}), throwsStateError);
  });

  test('missing completion stays absent; corrupt or linked results stay unreadable', () async {
    final directory = await files.prepare(run, () {});
    expect(await files.read(run), isEmpty);
    await publish(directory);
    final result = File('$directory/resolve.result.json');
    final raw = await result.readAsString();
    await result.writeAsString('{private incomplete');
    await expectLater(
      files.read(run),
      throwsA(
        isA<FormatException>()
            .having((error) => error.source, 'source', isNull)
            .having(
              (error) => error.toString(),
              'redacted message',
              isNot(contains('private incomplete')),
            ),
      ),
    );
    expect(await result.readAsString(), '{private incomplete');
    await result.delete();
    final outside = await File('${temporary.path}/outside').writeAsString(raw);
    await Link(result.path).create(outside.path);
    await expectLater(files.read(run), throwsFormatException);
    expect(await outside.readAsString(), raw);
  });

  test('withdrawal after directory allocation publishes neither context nor result', () async {
    await expectLater(
      files.prepare(run, () {
        if (root.existsSync() &&
            root.listSync().any((entry) => entry is Directory)) {
          throw StateError('withdrawn');
        }
      }),
      throwsStateError,
    );
    final allocated = await root
        .list()
        .where((entry) => entry is Directory)
        .cast<Directory>()
        .single;
    expect(await allocated.list().isEmpty, isTrue);
    // Cancellation happens before chmod. Temporary-directory defaults differ by
    // host; both the permission refusal and missing-context refusal stay safe.
    final publicMode = await Process.run('/bin/chmod', ['755', allocated.path]);
    expect(publicMode.exitCode, 0);
    await expectLater(files.read(run), throwsStateError);
    final privateMode = await Process.run('/bin/chmod', [
      '700',
      allocated.path,
    ]);
    expect(privateMode.exitCode, 0);
    await expectLater(files.read(run), throwsFormatException);
    expect(await allocated.list().isEmpty, isTrue);
    expect(run.finished, isFalse);
    expect(run.snapshot.steps, isEmpty);
  });

  test(
    'native prepared identity cannot be applied to another verification',
    () async {
      var helperLoads = 0;
      final host = NativeGenerationHost(
        receiptFiles: files,
        loadAsset: (_) async {
          helperLoads++;
          throw StateError('Unexpected helper dispatch');
        },
      );
      addTearDown(host.dispose);
      await host.prepareCandidateReceipts(run, () {});
      await expectLater(
        host.verify(run.snapshot.copy(python: 'other-python'), (_) async {}),
        throwsStateError,
      );
      expect(helperLoads, 0);
      expect(await files.read(run), isEmpty);
      final directory = await root
          .list()
          .where((entry) => entry is Directory)
          .cast<Directory>()
          .single;
      expect(
        await File('${directory.path}/resolve.intent.json').exists(),
        isFalse,
      );
    },
    skip: Platform.isMacOS ? false : 'Confined native verification requires macOS; unavailable-platform acceptance is deferred under #400.',
  );

  test('changed execution inputs cannot reuse a retained result', () async {
    final directory = await files.prepare(run, () {});
    await publish(directory);
    final changed = CandidateVerificationRun(
      number: run.number,
      startedAt: run.startedAt,
      snapshot: run.snapshot.copy(python: 'different-python'),
      finished: false,
      dispatchId: run.dispatchId,
    );
    await expectLater(files.read(changed), throwsStateError);
    expect((await files.read(run)).single.result.exitCode, 0);
  });

  test(
    'receipt directory with weakened permissions is not trusted on reopen',
    () async {
      final directory = await files.prepare(run, () {});
      await publish(directory);
      final changed = await Process.run('/bin/chmod', ['755', directory]);
      expect(changed.exitCode, 0);
      await expectLater(files.read(run), throwsStateError);
      expect(await File('$directory/resolve.result.json').exists(), isTrue);
    },
  );

  test(
    'mismatched identity and absent intent cannot supply a result',
    () async {
      final directory = await files.prepare(run, () {});
      await publish(directory);
      final result = File('$directory/resolve.result.json');
      final raw =
          jsonDecode(await result.readAsString()) as Map<String, dynamic>;
      (raw['context'] as Map<String, dynamic>)['dispatchId'] = 'other:3';
      await result.writeAsString(jsonEncode(raw));
      await expectLater(files.read(run), throwsFormatException);
      await File('$directory/resolve.intent.json').delete();
      await expectLater(files.read(run), throwsFormatException);
    },
  );

  test('withdrawn authority and candidate-overlapping roots create no receipt storage', () async {
    await expectLater(
      files.prepare(run, () => throw StateError('withdrawn')),
      throwsStateError,
    );
    expect(await root.exists(), isFalse);
    final inside = Directory('${candidate.path}/receipts');
    final unsafe = CandidateReceiptFiles(root: () async => inside);
    await expectLater(unsafe.prepare(run, () {}), throwsStateError);
    expect(await inside.exists(), isFalse);
    final linked = '${temporary.path}/linked';
    await Link(linked).create(candidate.path);
    await expectLater(
      CandidateReceiptFiles(root: () async => Directory(linked))
          .prepare(run, () {}),
      throwsStateError,
    );
    expect(await candidate.list().isEmpty, isTrue);
  });
  final realSdk = Platform.environment['ASG_REAL_RECEIPT_SDK'];
  test(
    'real confined Flutter resolve and analyze retain completion receipts',
    () async {
      final actualSdk = await Directory(realSdk ?? '').resolveSymbolicLinks();
      await File('${candidate.path}/pubspec.yaml').writeAsString(
        'name: asg_receipt_fixture\nenvironment:\n  sdk: ">=3.3.0 <4.0.0"\ndependencies:\n  flutter:\n    sdk: flutter\n',
      );
      final main = File('${candidate.path}/lib/main.dart');
      await main.parent.create();
      await main.writeAsString(
        "import 'package:flutter/widgets.dart';\nvoid main() => runApp(const SizedBox());\n",
      );
      final snapshot = GeneratedProject(
        directory: candidate.path,
        sdk: actualSdk,
        python: 'python3',
        sources: await NativeGenerationHost.fingerprints(
          candidate.path,
          source: true,
        ),
        confined: true,
        approval: run.snapshot.approval,
        checkpointVersion: 1,
      );
      final dispatched = CandidateVerificationRun(
        number: run.number,
        startedAt: run.startedAt,
        snapshot: snapshot,
        finished: false,
        dispatchId: run.dispatchId,
      );
      final directory = await files.prepare(dispatched, () {});
      final host = NativeGenerationHost(receiptFiles: files);
      addTearDown(host.dispose);
      for (final operation in ['resolve', 'analyze']) {
        final step = await host.runFlutterOperation(
          snapshot,
          operation,
          receiptDirectory: directory,
        );
        expect(step.exitCode, 0, reason: step.output);
      }
      final reopened = CandidateReceiptFiles(root: () async => root);
      final saved = await reopened.read(dispatched);
      expect(saved.map((item) => item.operation.name), ['resolve', 'analyze']);
      expect(saved.every((item) => item.result.exitCode == 0), isTrue);
      expect(dispatched.finished, isFalse);
    },
    skip: !Platform.isMacOS || realSdk == null,
  );
}
