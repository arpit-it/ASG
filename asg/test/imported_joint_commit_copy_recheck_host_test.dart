// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_joint_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';

import 'imported_linked_commit_source_host_test.dart' show forRoot;
import 'imported_linked_commit_source_wire_test.dart' show linkedSourceData;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_joint_commit_copy_wire_test.dart'
    show jointComparisonForSource, jointCopyReceiptData;

import 'package:asg/models/imported_joint_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_observation.dart';
import 'package:asg/services/imported_joint_commit_copy_recheck_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_copy_observation.dart';

import 'imported_joint_commit_copy_host_native_test.dart' as original;
import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckReceiptData;

Map<String, Object?> copyObservationData(
  ImportedJointCommitCopyRecheckRequest r, {
  bool prepared = true,
  bool knownRun = true,
  String? reason,
}) {
  final data = jointRecheckReceiptData(r);
  if (!prepared || reason != null) {
    data.addAll({
      'status': 'refused',
      'reason': reason ?? 'unavailable',
      'observed_tree': null,
      'observed_fingerprint': null,
      'files': null,
      'directories': null,
      'bytes': null,
      'descriptor_peak': null,
    });
  }
  return data;
}

class CopyProcess implements Process {
  final output = StreamController<List<int>>(),
      errors = StreamController<List<int>>();
  final exited = Completer<int>();
  final signals = <ProcessSignal>[];
  void Function(ProcessSignal)? onKill;
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exited.future;
  @override
  int get pid => 98765421;
  @override
  IOSink get stdin => throw StateError('No stdin protocol');
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    if (onKill != null) {
      onKill!(signal);
    } else {
      finish(-9);
    }
    return true;
  }

  void finish([int code = 2]) {
    if (!exited.isCompleted) exited.complete(code);
    if (!output.isClosed) unawaited(output.close());
    if (!errors.isClosed) unawaited(errors.close());
  }
}

class CopyFixture {
  CopyFixture(this.base, this.request);
  final Directory base;
  final ImportedJointCommitCopyRecheckRequest request;
  final children = <CopyProcess>[], temps = <Directory>[];
  final started = Completer<void>();
  final assets = {
    for (final name in [
      'imported_joint_commit_copy_recheck.py',
      'imported_linked_commit_copy_recheck.py',
      'prepare_self_candidate.py',
    ])
      name: '# synthetic trusted fixture',
  };
  int starts = 0, assetReads = 0;
  bool groupAlive = false;
  final kills = <int>[];
  void Function(int)? onGroupKill;
  Future<Map<String, String>> Function()? load;
  Future<Process> Function(CopyProcess)? start;
  void Function(CopyProcess)? respond;
  NativeImportedJointCommitCopyRecheckHost host({
    bool supported = true,
    Duration grace = const Duration(milliseconds: 100),
    Duration deadline = const Duration(seconds: 5),
    Timer Function(Duration, void Function())? createTimer,
  }) => NativeImportedJointCommitCopyRecheckHost(
    platformSupported: supported,
    cleanupGrace: grace,
    deadline: deadline,
    createTimer: createTimer,
    groupExists: (_) => groupAlive,
    killGroup: (pid) {
      kills.add(pid);
      if (onGroupKill != null) {
        onGroupKill!(pid);
      } else {
        groupAlive = false;
      }
    },
    loadAssets: () async {
      assetReads++;
      return load == null ? assets : await load!();
    },
    createTemp: () async {
      final d = await Directory('${base.path}/temps').create(recursive: true);
      final temp = await d.createTemp('owned-');
      await Process.run('/bin/chmod', ['0700', temp.path]);
      temps.add(temp);
      return temp;
    },
    startProcess:
        (
          exe,
          args, {
          required workingDirectory,
          required runInShell,
          required includeParentEnvironment,
          required environment,
        }) async {
          starts++;
          expect(runInShell, false);
          expect(includeParentEnvironment, false);
          expect(environment, isEmpty);
          expect(args.take(3), ['-I', '-S', '-B']);
          expect(args.last, '$workingDirectory/request.json');
          expect(await File(args.last).readAsString(), request.requestJson);
          final child = CopyProcess();
          children.add(child);
          await File('$workingDirectory/copy-session')
              .writeAsString('${child.pid}');
          if (!started.isCompleted) started.complete();
          if (start != null) return start!(child);
          (respond ??
              (p) {
                p.output.add(
                  utf8.encode(
                    jsonEncode(
                      copyObservationData(
                        request,
                        prepared: false,
                        knownRun: false,
                      ),
                    ),
                  ),
                );
                p.finish();
              })(child);
          return child;
        },
  );
  Future<void> clean() async {
    for (final c in children) {
      c.finish(-9);
    }
    if (await base.exists()) await base.delete(recursive: true);
  }

  Future<void> readyDirectory() async {
    final run = await Directory(
      '${request.destination}/asg-self-candidate-1234abcd',
    ).create();
    await Process.run('/bin/chmod', ['0700', run.path]);
    await Directory('${run.path}/source-${request.commit}').create();
  }
}

Future<CopyFixture> fixture() async {
  final f = await original.fixture();
  final receipt = ImportedJointCommitCopyObservation.fromJson(
    jsonEncode(original.copyObservationData(f.request)),
    request: f.request,
  );
  final at = DateTime.utc(2026, 11, 22);
  final history = ImportedJointCommitCopyRecord.empty(f.request.root)
      .begin(f.request, at)
      .settle(f.request, receipt, at);
  return CopyFixture(
    f.base,
    ImportedJointCommitCopyRecheckRequest.create(
      history: history,
      python: f.request.python,
      recheckId: 'c' * 32,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CopyFixture f;
  setUp(() async {
    f = await fixture();
  });
  tearDown(() async => f.clean());
  test('packaged joint recheck fixed host reads only owned historical output', () async {
    final python = Platform.environment['ASG_JOINT_RECHECK_PYTHON'];
    expect(
      python,
      isNotNull,
      reason: 'Assigned existing Python path is required.',
    );
    expect(Platform.isMacOS, isTrue);
    expect(await File(python!).exists(), isTrue);
    final created = await Directory.systemTemp.createTemp(
      'asg-joint-recheck-native-',
    );
    final base = Directory(await created.resolveSymbolicLinks());
    final hosts = <NativeImportedJointCommitCopyRecheckHost>[];
    try {
      final root = await Directory('${base.path}/source').create();
      final output = await Directory('${base.path}/output').create();
      await Directory('${base.path}/common/worktrees/owned')
          .create(recursive: true);
      await File('${root.path}/canary')
          .writeAsString('PROTECTED SOURCE BODY MUST NOT CHANGE');
      final intent = forRoot(root.path, python, 'a');
      final sourceData = linkedSourceData(intent);
      final body = base64Decode(
            (sourceData['files'] as List).single['content_base64'] as String,
          ),
          readme = utf8.encode('original baseline\n');
      List<int> object(String kind, List<int> bytes) => sha1.convert([
        ...utf8.encode('$kind ${bytes.length}\u0000'),
        ...bytes,
      ]).bytes;
      final mainBlob = object('blob', body),
          readmeBlob = object('blob', readme);
      final libTree = object('tree', [
        ...utf8.encode('100644 main.dart\u0000'),
        ...mainBlob,
      ]);
      final tree = sha1.convert([
        ...utf8.encode(
          'tree ${utf8.encode('100644 README.md\u0000').length + 20 + utf8.encode('40000 lib\u0000').length + 20}\u0000',
        ),
        ...utf8.encode('100644 README.md\u0000'),
        ...readmeBlob,
        ...utf8.encode('40000 lib\u0000'),
        ...libTree,
      ]).toString();
      sourceData['tree'] = tree;
      final source = ImportedLinkedCommitSourceRecord.capture(
        intent,
        ImportedLinkedCommitSourceObservation.fromJson(
          jsonEncode(sourceData),
          request: intent,
        ),
      );
      final copy = ImportedJointCommitCopyRequest.create(
        saved: jointComparisonForSource(
          source,
          planningInspection(root: root.path),
        ),
        sourceRecord: source,
        destination: output.path,
        attemptId: 'a' * 32,
      );
      final run = await Directory('${output.path}/asg-self-candidate-1234abcd')
          .create();
      await Process.run('/bin/chmod', ['0700', run.path]);
      final target = await Directory('${run.path}/source-${copy.commit}')
          .create();
      await Directory('${target.path}/lib').create();
      await File('${target.path}/README.md').writeAsBytes(readme);
      await File('${target.path}/lib/main.dart').writeAsBytes(body);
      final fingerprint = sha256.convert([
        ...utf8.encode('ASG candidate tree v1\u0000FREADME.md\u0000'),
        ...sha256.convert(readme).bytes,
        ...utf8.encode('Dlib\u0000Flib/main.dart\u0000'),
        ...sha256.convert(body).bytes,
      ]).toString();
      final receiptData = jointCopyReceiptData(copy)
        ..['tree'] = tree
        ..['fingerprint'] = fingerprint
        ..['bytes'] = body.length + readme.length
        ..['run_name'] = 'asg-self-candidate-1234abcd'
        ..['copy_path'] = target.path;
      final receipt = ImportedJointCommitCopyObservation.fromJson(
        jsonEncode(receiptData),
        request: copy,
      );
      final at = DateTime.utc(2026);
      final history = ImportedJointCommitCopyRecord.empty(root.path)
          .begin(copy, at)
          .settle(copy, receipt, at);
      final request = ImportedJointCommitCopyRecheckRequest.create(
        history: history,
        python: python,
        recheckId: 'b' * 32,
      );
      Future<Map<String, String>> snapshot() async {
        final result = <String, String>{};
        for (final entity in [
          base,
          ...await base.list(recursive: true, followLinks: false).toList(),
        ]) {
          final info = await entity.stat();
          result[entity.path] =
              '${info.type}:${info.mode & 0xfff}:${info.type == FileSystemEntityType.file ? info.size : "directory"}:${entity is File ? sha256.convert(await entity.readAsBytes()) : ""}';
        }
        return result;
      }

      final before = await snapshot();
      final host = NativeImportedJointCommitCopyRecheckHost();
      hosts.add(host);
      final matching = await host.recheck(request);
      expect(matching.status, ImportedJointCommitCopyRecheckStatus.matching);
      expect(matching.requestDigest, request.digest);
      expect(host.cleanupConfirmed, isTrue);
      expect(await snapshot(), before);
      final stopHost = NativeImportedJointCommitCopyRecheckHost();
      hosts.add(stopHost);
      final stopped = expectLater(stopHost.recheck(request), throwsStateError);
      await stopHost.cancel();
      await stopped;
      expect(stopHost.cleanupConfirmed, isTrue);
      expect(await snapshot(), before);
      await stopHost.dispose();
      await File('${target.path}/README.md')
          .writeAsString('manually changed baseline\n');
      final changedBefore = await snapshot();
      final changed = await host.recheck(request);
      expect(changed.status, ImportedJointCommitCopyRecheckStatus.changed);
      expect(await snapshot(), changedBefore);
      final marker = File('${run.path}/.asg-linked-copy-pending');
      await marker.writeAsString('unknown pending preserved');
      final pendingBefore = await snapshot();
      final refused = await host.recheck(request);
      expect(refused.reason, 'pending_copy');
      expect(refused.files, isNull);
      expect(await snapshot(), pendingBefore);
      expect(host.cleanupConfirmed, isTrue);
    } finally {
      var cleanupConfirmed = true;
      for (final host in hosts) {
        try {
          await host.dispose();
        } catch (_) {
          cleanupConfirmed = false;
        }
        cleanupConfirmed = cleanupConfirmed && host.cleanupConfirmed;
      }
      if (cleanupConfirmed && await base.exists()) {
        await base.delete(recursive: true);
      }
      expect(
        cleanupConfirmed,
        isTrue,
        reason: 'Owned native cleanup must settle.',
      );
    }
  }, skip: !const bool.fromEnvironment('ASG_JOINT_RECHECK_NATIVE'));
  test('never-settling borrowed stream cancellation fails bounded and retains ownership', () async {
    void Function()? fireDeadline;
    final listening = Completer<void>();
    final host = f.host(
      grace: const Duration(milliseconds: 30),
      createTimer: (_, fire) {
        fireDeadline = fire;
        return Timer(const Duration(days: 1), () {});
      },
    );
    f.respond = (p) {
      p.output.onListen = listening.complete;
      p.output.onCancel = () => Completer<void>().future;
      p.output.add(
        utf8.encode(
          jsonEncode(copyObservationData(f.request, prepared: false)),
        ),
      );
      p.exited.complete(2); // Borrowed streams deliberately remain open.
    };
    final checked = expectLater(host.recheck(f.request), throwsStateError);
    // Trigger the deadline only after stream ownership is established. Slow
    // filesystem startup must not accidentally test pre-dispatch cancellation.
    await listening.future.timeout(const Duration(seconds: 10));
    expect(f.starts, 1);
    fireDeadline!();
    await checked.timeout(const Duration(seconds: 2));
    expect(host.cleanupConfirmed, isFalse);
    expect(f.temps.single.existsSync(), isTrue);
    expect(f.children.single.exited.isCompleted, isTrue);
    await expectLater(host.recheck(f.request), throwsStateError);
    expect(f.starts, 1);
  });
  test('isolated arguments private assets and scoped refusal are cleaned before completion', () async {
    final host = f.host();
    final result = await host.recheck(f.request);
    expect(result.status, ImportedJointCommitCopyRecheckStatus.refused);
    expect(host.lastObservation, same(result));
    expect(host.cleanupConfirmed, true);
    expect(f.starts, 1);
    expect(f.temps.every((d) => !d.existsSync()), true);
    await host.dispose();
  });
  test('prepared receipt requires an actual scoped directory and no pending marker', () async {
    final host = f.host();
    f.respond = (p) {
      p.output.add(utf8.encode(jsonEncode(copyObservationData(f.request))));
      p.finish(0);
    };
    await expectLater(host.recheck(f.request), throwsStateError);
    expect(
      host.lastObservation!.status,
      ImportedJointCommitCopyRecheckStatus.matching,
    );
    await f.readyDirectory();
    final result = await host.recheck(f.request);
    expect(result.status, ImportedJointCommitCopyRecheckStatus.matching);
    expect(host.cleanupConfirmed, true);
    await File(
      '${f.request.destination}/asg-self-candidate-1234abcd/.asg-linked-copy-pending',
    ).writeAsString('pending');
    await expectLater(host.recheck(f.request), throwsStateError);
    expect(
      host.lastObservation!.status,
      ImportedJointCommitCopyRecheckStatus.matching,
    );
    await host.dispose();
  });
  test(
    'unsupported host and changed destination refuse before asset or dispatch',
    () async {
      final unsupported = f.host(supported: false);
      await expectLater(unsupported.recheck(f.request), throwsStateError);
      expect(f.assetReads, 0);
      await unsupported.dispose();
      await Directory(f.request.destination).delete();
      await Link(f.request.destination).create(f.request.root);
      final host = f.host();
      await expectLater(host.recheck(f.request), throwsStateError);
      expect(f.starts, 0);
      expect(f.assetReads, 0);
      await host.dispose();
    },
  );
  test(
    'Stop during asset loading prevents startup and waits for settlement',
    () async {
      final gate = Completer<Map<String, String>>();
      final loaded = Completer<void>();
      f.load = () {
        loaded.complete();
        return gate.future;
      };
      final host = f.host();
      final pending = host.recheck(f.request);
      final checked = expectLater(pending, throwsStateError);
      await loaded.future;
      var stopped = false;
      final stop = host.cancel().then((_) => stopped = true);
      await Future<void>.delayed(Duration.zero);
      expect(stopped, false);
      gate.complete(f.assets);
      await stop;
      await checked;
      expect(f.starts, 0);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('late startup after Stop is still captured reaped and excluded from overlap', () async {
    final gate = Completer<Process>();
    f.start = (child) => gate.future;
    final host = f.host();
    final pending = host.recheck(f.request);
    final checked = expectLater(pending, throwsStateError);
    await f.started.future;
    final stop = host.cancel();
    await expectLater(host.recheck(f.request), throwsStateError);
    expect(f.starts, 1);
    gate.complete(f.children.single);
    await stop;
    await checked;
    expect(f.children.single.signals, isNotEmpty);
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'Stop retains a bounded refusal receipt only as recovery data',
    () async {
      f.respond = (p) {
        p.onKill = (_) {
          p.output.add(
            utf8.encode(
              jsonEncode(copyObservationData(f.request, prepared: false)),
            ),
          );
          p.finish();
        };
      };
      final host = f.host();
      final pending = host.recheck(f.request);
      final checked = expectLater(pending, throwsStateError);
      await f.started.future;
      await host.cancel();
      await checked;
      expect(
        host.lastObservation!.status,
        ImportedJointCommitCopyRecheckStatus.refused,
      );
      expect(host.lastObservation!.copyPath, f.request.copyPath);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('Stop during final cleanup revokes a prepared receipt but retains recovery evidence', () async {
    await f.readyDirectory();
    final entered = Completer<void>();
    f.groupAlive = true;
    f.onGroupKill = (_) {
      if (!entered.isCompleted) entered.complete();
    };
    f.respond = (p) {
      p.output.add(utf8.encode(jsonEncode(copyObservationData(f.request))));
      p.finish(0);
    };
    final host = f.host(grace: const Duration(seconds: 2));
    final pending = host.recheck(f.request);
    final checked = expectLater(pending, throwsStateError);
    await entered.future;
    final stopped = host.cancel();
    f.groupAlive = false;
    await stopped;
    await checked;
    expect(
      host.lastObservation!.status,
      ImportedJointCommitCopyRecheckStatus.matching,
    );
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'residual owned group is killed and uncertain cleanup remains sticky',
    () async {
      f.groupAlive = true;
      final host = f.host(grace: const Duration(milliseconds: 20));
      await host.recheck(f.request);
      expect(f.kills, [98765421]);
      expect(host.cleanupConfirmed, true);
      f.groupAlive = true;
      f.onGroupKill = (_) {};
      await expectLater(host.recheck(f.request), throwsStateError);
      expect(host.cleanupConfirmed, false);
      final starts = f.starts;
      await expectLater(host.recheck(f.request), throwsStateError);
      expect(f.starts, starts);
      await expectLater(host.dispose(), throwsStateError);
    },
  );
  test('malformed foreign oversized or stderr data never becomes a prepared receipt', () async {
    final host = f.host();
    for (final kind in ['foreign', 'oversized', 'stderr']) {
      f.respond = (p) {
        if (kind == 'stderr') {
          p.errors.add(utf8.encode('private source details'));
          p.finish();
        } else {
          final data = copyObservationData(f.request, prepared: false);
          data['request_sha256'] = 'b' * 64;
          p.output.add(
            utf8.encode(kind == 'oversized' ? 'x' * 32769 : jsonEncode(data)),
          );
          p.finish();
        }
      };
      await expectLater(
        host.recheck(f.request),
        throwsA(
          isA<StateError>().having(
            (e) => '$e',
            'private error',
            isNot(contains('private source details')),
          ),
        ),
      );
      expect(host.lastObservation, isNull);
      expect(host.cleanupConfirmed, true);
    }
    await host.dispose();
  });
  test(
    'cleanup-uncertain helper refusal outranks Stop and remains sticky',
    () async {
      final host = f.host();
      f.respond = (p) {
        p.onKill = (_) {
          p.output.add(
            utf8.encode(
              jsonEncode(
                copyObservationData(f.request, reason: 'cleanup_uncertain'),
              ),
            ),
          );
          p.finish(2);
        };
      };
      final result = host.recheck(f.request);
      final failure = expectLater(
        result,
        throwsA(
          isA<StateError>().having((e) => '$e', 'cleanup', contains('cleanup')),
        ),
      );
      await f.started.future;
      await expectLater(host.cancel(), throwsStateError);
      await failure;
      expect(host.lastObservation!.cleanupUncertain, true);
      expect(host.cleanupConfirmed, false);
      final starts = f.starts;
      await expectLater(host.recheck(f.request), throwsStateError);
      expect(f.starts, starts);
      await expectLater(host.dispose(), throwsStateError);
    },
  );
  test('linked metadata retarget refuses before assets', () async {
    final original = f.request.metadataRoot;
    final metadata = Directory(original);
    final moved = '$original-moved';
    await metadata.rename(moved);
    await Link(original).create(moved);
    final host = f.host();
    await expectLater(host.recheck(f.request), throwsStateError);
    expect(f.starts, 0);
    expect(f.assetReads, 0);
    await host.dispose();
  });
  test('canonical response framing rejects trailing newline instead of normalizing evidence', () async {
    final host = f.host();
    f.respond = (p) {
      p.output.add(
        utf8.encode(
          '${jsonEncode(copyObservationData(f.request, prepared: false))}\n',
        ),
      );
      p.finish(2);
    };
    await expectLater(host.recheck(f.request), throwsStateError);
    expect(host.lastObservation, isNull);
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'exited process with open streams settles Stop deadline and disposal',
    () async {
      for (final mode in ['stop', 'deadline', 'dispose']) {
        void Function()? fireDeadline;
        final listening = Completer<void>();
        final host = f.host(
          deadline: const Duration(seconds: 15),
          createTimer: mode == 'deadline'
              ? (duration, fire) {
                  fireDeadline = fire;
                  return Timer(const Duration(days: 1), () {});
                }
              : null,
        );
        f.respond = (p) {
          p.output.onListen = listening.complete;
          p.output.add(
            utf8.encode(
              jsonEncode(copyObservationData(f.request, prepared: false)),
            ),
          );
          p.exited.complete(2); // Intentionally retain both stream controllers.
        };
        final initialStarts = f.starts;
        final result = host.recheck(f.request);
        final failed = expectLater(result, throwsStateError);
        await listening.future.timeout(const Duration(seconds: 10));
        expect(f.starts, initialStarts + 1);
        await Future<void>.delayed(Duration.zero);
        if (mode == 'deadline') {
          fireDeadline!();
        }
        if (mode == 'stop') {
          await host.cancel().timeout(const Duration(seconds: 2));
        }
        if (mode == 'dispose') {
          await host.dispose().timeout(const Duration(seconds: 2));
        }
        await failed.timeout(const Duration(seconds: 2));
        expect(host.cleanupConfirmed, true, reason: mode);
        expect(
          host.lastObservation?.status,
          ImportedJointCommitCopyRecheckStatus.refused,
          reason: mode,
        );
        await host.dispose();
      }
    },
  );
  test('resolved interpreter inside common storage refuses before assets or dispatch', () async {
    final actual = File('${f.request.commonRoot}/unsafe-python');
    await actual.writeAsString('# synthetic executable');
    await Process.run('/bin/chmod', ['0700', actual.path]);
    await File(f.request.python).delete();
    await Link(f.request.python).create(actual.path);
    final host = f.host();
    await expectLater(host.recheck(f.request), throwsStateError);
    expect(f.starts, 0);
    expect(f.assetReads, 0);
    await host.dispose();
  });
}
