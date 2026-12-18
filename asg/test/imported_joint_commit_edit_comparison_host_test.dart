// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/imported_joint_commit_copy_request.dart';
import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_copy_observation.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_observation.dart';

import 'imported_linked_commit_source_host_test.dart' show forRoot;
import 'imported_linked_commit_source_wire_test.dart'
    show linkedSourceData, rehashManifest;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_joint_commit_copy_wire_test.dart'
    show jointComparisonForSource, jointCopyReceiptData;

import 'package:asg/models/imported_joint_commit_edit_request.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';

import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckReceiptData;
import 'imported_joint_commit_edit_wire_test.dart' show jointEditReceiptData;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_joint_commit_edit_record.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_observation.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_host_native.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_host_stub.dart';

import 'imported_joint_commit_edit_host_native_test.dart' as edit;
import 'imported_joint_commit_edit_comparison_request_test.dart'
    show jointEditReceipt;
import 'imported_joint_commit_edit_comparison_observation_test.dart'
    show receipt;

class _ComparisonTimer implements Timer {
  @override
  bool isActive = true;
  @override
  int get tick => 0;
  @override
  void cancel() => isActive = false;
}

class Fixture {
  Fixture(this.original, this.request);
  final edit.CopyFixture original;
  final ImportedJointCommitEditComparisonRequest request;
  final children = <edit.CopyProcess>[];
  final temps = <Directory>[];
  final started = Completer<void>();
  void Function(edit.CopyProcess)? respond;
  Future<Map<String, String>> Function()? assets;
  Future<Process> Function(edit.CopyProcess)? startup;
  var starts = 0;
  NativeImportedJointCommitEditComparisonHost host({
    bool supported = true,
    Duration deadline = const Duration(seconds: 10),
    Duration grace = const Duration(milliseconds: 50),
    Timer Function(Duration, void Function())? createTimer,
  }) => NativeImportedJointCommitEditComparisonHost(
    platformSupported: supported,
    createTimer: createTimer,
    deadline: deadline,
    cleanupGrace: grace,
    groupExists: (_) => false,
    killGroup: (_) {},
    loadAssets: () => assets == null
        ? Future.value({
            for (final n in [
              'imported_joint_commit_edit_comparison.py',
              'imported_linked_commit_edit_comparison.py',
              'imported_joint_commit_copy_recheck.py',
              'imported_linked_commit_copy_recheck.py',
              'prepare_self_candidate.py',
            ])
              n: '# trusted fixture',
          })
        : assets!(),
    createTemp: () async {
      final d = await Directory('${original.base.path}/sessions')
          .create(recursive: true);
      final temp = await d.createTemp('comparison-');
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
          expect(await File(args.last).readAsString(), request.requestJson);
          final p = edit.CopyProcess();
          children.add(p);
          await File('$workingDirectory/copy-session')
              .writeAsString('${p.pid}');
          if (!started.isCompleted) {
            started.complete();
          }
          if (startup != null) {
            return startup!(p);
          }
          if (respond != null) {
            respond!(p);
          } else {
            p.output.add(utf8.encode(jsonEncode(refusal())));
            p.finish(2);
          }
          return p;
        },
  );
  Map<String, Object?> refusal([String reason = 'unavailable']) {
    final d = receipt(request)
      ..['status'] = 'refused'
      ..['reason'] = reason;
    for (final k in ImportedJointCommitEditComparisonRequest.observationFacts) {
      d[k] = null;
    }
    return d;
  }

  Future<void> clean() async {
    for (final p in children) {
      p.finish(-9);
    }
    await original.clean();
  }
}

Future<Fixture> fixture() async {
  final f = await edit.fixture();
  await f.readyDirectory();
  final h = ImportedJointCommitEditRecord.empty(f.request.root)
      .begin(f.request, DateTime.utc(2026, 11, 22))
      .settle(
        f.request,
        jointEditReceipt(f.request),
        DateTime.utc(2026, 11, 22),
      );
  return Fixture(
    f,
    ImportedJointCommitEditComparisonRequest.create(
      copyHistory: f.request.copyHistory,
      editHistory: h,
      selectedAttemptId: f.request.attemptId,
      python: f.request.python,
      comparisonId: 'f' * 32,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Fixture f;
  setUp(() async {
    f = await fixture();
  });
  tearDown(() async => f.clean());
  test(
    'default packaged joint comparison reads owned pair with supplied historical parent receipts',
    () async {
      Directory? owned;
      NativeImportedJointCommitEditComparisonHost? host, stoppedHost;
      try {
        final python = Platform.environment['ASG_JOINT_COMPARISON_PYTHON'];
        expect(Platform.isMacOS, isTrue);
        expect(
          python,
          isNotNull,
          reason: 'Assigned existing interpreter required.',
        );
        expect(await File(python!).exists(), isTrue);
        final created = await Directory.systemTemp.createTemp(
          'asg-joint-pair-native-',
        );
        owned = created;
        final base = Directory(await created.resolveSymbolicLinks());
        owned = base;
        final root = await Directory('${base.path}/source').create();
        final output = await Directory('${base.path}/original').create();
        final proposed = await Directory('${base.path}/proposed').create();
        await Directory('${base.path}/common/worktrees/owned')
            .create(recursive: true);
        await File('${root.path}/AGENTS.md')
            .writeAsString('SEPARATE_DOCUMENT_CANARY_NEVER_INJECT');
        await File('${proposed.path}/prior')
            .writeAsString('keep earlier output');
        final intent = forRoot(root.path, python, 'a'),
            data = linkedSourceData(intent);
        final body = base64Decode(
              (data['files'] as List).single['content_base64'] as String,
            ),
            readme = utf8.encode('original README\n');
        List<int> object(String kind, List<int> bytes) => sha1.convert([
          ...utf8.encode('$kind ${bytes.length}\u0000'),
          ...bytes,
        ]).bytes;
        final mainBlob = object('blob', body),
            readmeBlob = object('blob', readme);
        final lib = object('tree', [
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
          ...lib,
        ]).toString();
        (data['files'] as List).single['git_blob'] = sha1.convert([
          ...utf8.encode('blob ${body.length}\u0000'),
          ...body,
        ]).toString();
        data['manifest'] = [
          {
            'path': 'README.md',
            'mode': '100644',
            'git_blob': sha1.convert([
              ...utf8.encode('blob ${readme.length}\u0000'),
              ...readme,
            ]).toString(),
          },
          {
            'path': 'lib/main.dart',
            'mode': '100644',
            'git_blob': (data['files'] as List).single['git_blob'],
          },
        ];
        rehashManifest(data);
        data['tree'] = tree;
        data['manifest_directories'] = 2;
        final source = ImportedLinkedCommitSourceRecord.capture(
          intent,
          ImportedLinkedCommitSourceObservation.fromJson(
            jsonEncode(data),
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
        final run = await Directory(
          '${output.path}/asg-self-candidate-1234abcd',
        ).create();
        expect(
          (await Process.run('/bin/chmod', ['0700', run.path])).exitCode,
          0,
        );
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
          ..['fingerprint'] = fingerprint
          ..['bytes'] = body.length + readme.length
          ..['files'] = 2
          ..['directories'] = 2
          ..['run_name'] = 'asg-self-candidate-1234abcd'
          ..['copy_path'] = target.path;
        final receipt = ImportedJointCommitCopyObservation.fromJson(
              jsonEncode(receiptData),
              request: copy,
            ),
            at = DateTime.utc(2026, 12, 18);
        final history = ImportedJointCommitCopyRecord.empty(root.path)
            .begin(copy, at)
            .settle(copy, receipt, at);
        final read = ImportedJointCommitCopyRecheckRequest.create(
          history: history,
          python: python,
          recheckId: 'b' * 32,
        );
        Future<Map<String, String>> snapshot(List<Directory> roots) async {
          final result = <String, String>{};
          for (final watched in roots) {
            for (final entity in [
              watched,
              ...await watched
                  .list(recursive: true, followLinks: false)
                  .toList(),
            ]) {
              final stat = await entity.stat();
              result[entity.path] =
                  '${stat.type}:${stat.mode & 0xfff}:${entity is File ? "${stat.size}:${sha256.convert(await entity.readAsBytes())}:${base64Encode(await entity.readAsBytes())}" : "directory"}';
            }
          }
          return result;
        }

        final observed = ImportedJointCommitCopyRecheckObservation.fromJson(
          jsonEncode(jointRecheckReceiptData(read)),
          request: read,
        );
        final change = ImportedJointCommitEditRequest.create(
          copyHistory: history,
          saved: copy.saved,
          currentPlan: copy.saved.proposal.plan,
          reviewed: read,
          observation: observed,
          python: python,
          destination: proposed.path,
          attemptId: 'd' * 32,
        );
        final proposedRun = await Directory(
          '${proposed.path}/asg-self-candidate-1234abcd',
        ).create();
        expect(
          (await Process.run('/bin/chmod', [
            '0700',
            proposedRun.path,
          ])).exitCode,
          0,
        );
        final changedRoot = await Directory(
          '${proposedRun.path}/source-${copy.commit}',
        ).create();
        await Directory('${changedRoot.path}/lib').create();
        final replacement = utf8.encode(change.replacement);
        await File('${changedRoot.path}/lib/main.dart')
            .writeAsBytes(replacement);
        await File('${changedRoot.path}/README.md').writeAsBytes(readme);
        final replacementBlob = object('blob', replacement);
        final changedLib = object('tree', [
          ...utf8.encode('100644 main.dart\u0000'),
          ...replacementBlob,
        ]);
        final changedTree = sha1.convert([
          ...utf8.encode(
            'tree ${utf8.encode('100644 README.md\u0000').length + 20 + utf8.encode('40000 lib\u0000').length + 20}\u0000',
          ),
          ...utf8.encode('100644 README.md\u0000'),
          ...readmeBlob,
          ...utf8.encode('40000 lib\u0000'),
          ...changedLib,
        ]).toString();
        final changedFingerprint = sha256.convert([
          ...utf8.encode('ASG candidate tree v1\u0000FREADME.md\u0000'),
          ...sha256.convert(readme).bytes,
          ...utf8.encode('Dlib\u0000Flib/main.dart\u0000'),
          ...sha256.convert(replacement).bytes,
        ]).toString();
        final editData = jointEditReceiptData(change)
          ..['tree'] = changedTree
          ..['fingerprint'] = changedFingerprint
          ..['copy_path'] = changedRoot.path;
        final editReceipt = ImportedJointCommitEditObservation.fromJson(
          jsonEncode(editData),
          request: change,
        );
        final edits = ImportedJointCommitEditRecord.empty(root.path)
            .begin(change, at)
            .settle(change, editReceipt, at);
        final request = ImportedJointCommitEditComparisonRequest.create(
          copyHistory: history,
          editHistory: edits,
          selectedAttemptId: change.attemptId,
          python: python,
          comparisonId: 'f' * 32,
        );
        final watched = [
          root,
          Directory('${base.path}/common'),
          output,
          proposed,
        ];
        final before = await snapshot(watched);
        host = NativeImportedJointCommitEditComparisonHost();
        final matching = await host.compare(request);
        expect(
          matching.status,
          ImportedJointCommitEditComparisonStatus.matching,
        );
        expect(matching.comparison!.modified, 1);
        expect(matching.requestDigest, request.digest);
        expect(host.cleanupConfirmed, isTrue);
        expect(await snapshot(watched), before);
        await File('${changedRoot.path}/README.md')
            .writeAsString('second manual change\n');
        final changedBefore = await snapshot(watched);
        final actualChanged = await host.compare(request);
        expect(
          actualChanged.status,
          ImportedJointCommitEditComparisonStatus.changed,
        );
        expect(actualChanged.comparison!.modified, 2);
        expect(await snapshot(watched), changedBefore);
        await File('${proposedRun.path}/.asg-linked-edit-pending')
            .writeAsString('owned unknown pending marker retained');
        final pendingBefore = await snapshot(watched);
        final refused = await host.compare(request);
        expect(refused.reason, 'pending_copy');
        expect(refused.comparison, isNull);
        expect(await snapshot(watched), pendingBefore);
        stoppedHost = NativeImportedJointCommitEditComparisonHost();
        final stopped = expectLater(
          stoppedHost.compare(request),
          throwsStateError,
        );
        await stoppedHost.cancel();
        await stopped;
        expect(stoppedHost.cleanupConfirmed, isTrue);
        expect(await snapshot(watched), pendingBefore);
      } finally {
        var clean = true;
        for (final worker in [host, stoppedHost]) {
          if (worker == null) continue;
          try {
            await worker.dispose();
          } catch (_) {
            clean = false;
          }
          clean = clean && worker.cleanupConfirmed;
        }
        if (clean && owned != null && await owned.exists()) {
          await owned.delete(recursive: true);
        }
        expect(
          clean,
          isTrue,
          reason: 'Preserve owned fixture on uncertain cleanup.',
        );
      }
    },
    skip: !const bool.fromEnvironment('ASG_JOINT_COMPARISON_NATIVE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test('never-settling stream cancellation fails bounded and retains owned session', () async {
    f.respond = (p) {
      p.output.onCancel = () => Completer<void>().future;
      p.output.add(utf8.encode(jsonEncode(f.refusal('unavailable'))));
      p.finish(2);
    };
    final host = f.host(
      deadline: const Duration(seconds: 5),
      grace: const Duration(milliseconds: 30),
    );
    final failed = expectLater(
      host.compare(f.request).timeout(const Duration(seconds: 3)),
      throwsStateError,
    );
    await f.started.future;
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      host.cancel().timeout(const Duration(seconds: 2)),
      throwsStateError,
    );
    await failed;
    expect(host.cleanupConfirmed, isFalse);
    expect(f.temps.single.existsSync(), isTrue);
    await expectLater(host.compare(f.request), throwsStateError);
    expect(f.starts, 1);
  });
  test('private three-asset command-free session scopes refusal and cleans before result', () async {
    final host = f.host();
    final o = await host.compare(f.request);
    expect(o.status, ImportedJointCommitEditComparisonStatus.refused);
    expect(f.starts, 1);
    expect(f.temps.every((v) => !v.existsSync()), true);
    await host.dispose();
  });
  test(
    'matching result checks both actual runs and all pending markers',
    () async {
      f.respond = (p) {
        p.output.add(utf8.encode(jsonEncode(receipt(f.request))));
        p.finish(0);
      };
      final host = f.host();
      expect(
        (await host.compare(f.request)).status,
        ImportedJointCommitEditComparisonStatus.matching,
      );
      for (final run in [
        '${f.request.originalDestination}/${f.request.originalRun}',
        '${f.request.proposedDestination}/${f.request.proposedRun}',
      ]) {
        for (final marker in [
          '.asg-linked-edit-pending',
          '.asg-linked-copy-pending',
          '.asg-preparation-pending',
          '.asg-imported-copy-pending',
        ]) {
          final pending = Link('$run/$marker');
          await pending.create('/missing-target');
          await expectLater(host.compare(f.request), throwsStateError);
          await pending.delete();
        }
      }
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('unsupported native and browser stub never launch', () async {
    final native = f.host(supported: false),
        stub = UnsupportedImportedJointCommitEditComparisonHost();
    await expectLater(native.compare(f.request), throwsStateError);
    await expectLater(stub.compare(f.request), throwsStateError);
    expect(f.starts, 0);
    expect(stub.cleanupConfirmed, true);
    await native.dispose();
    await stub.dispose();
  });
  test(
    'malformed oversized stderr and exit-status mismatch refuse boundedly',
    () async {
      final host = f.host();
      for (final code in [0, 2, 7]) {
        f.respond = (p) {
          p.output.add(utf8.encode(jsonEncode(f.refusal())));
          p.finish(code);
        };
        if (code == 2) {
          await host.compare(f.request);
        } else {
          await expectLater(host.compare(f.request), throwsStateError);
        }
      }
      for (final mode in ['malformed', 'overflow', 'stderr']) {
        f.respond = (p) {
          if (mode == 'stderr') {
            p.errors.add([1]);
          }
          p.output.add(utf8.encode(mode == 'overflow' ? 'x' * 32769 : '{}'));
          p.finish();
        };
        await expectLater(host.compare(f.request), throwsStateError);
        expect(host.cleanupConfirmed, true);
      }
      await host.dispose();
    },
  );
  test(
    'Stop reaps owned process even when borrowed streams do not close',
    () async {
      f.respond = (p) {
        p.onKill = (_) {
          if (!p.exited.isCompleted) {
            p.exited.complete(-9);
          }
        };
      };
      final host = f.host(), pending = host.compare(f.request);
      final failed = expectLater(pending, throwsStateError);
      await f.started.future;
      await host.cancel();
      await failed;
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test(
    'late startup after disposal is owned and reaped before completion',
    () async {
      final gate = Completer<void>();
      f.startup = (p) async {
        await gate.future;
        return p;
      };
      final host = f.host(), pending = host.compare(f.request);
      final failed = expectLater(pending, throwsStateError);
      await f.started.future;
      final disposed = host.dispose();
      gate.complete();
      await disposed;
      await failed;
      expect(f.children.single.signals, isNotEmpty);
      expect(host.cleanupConfirmed, true);
    },
  );
  for (final mode in ['failure', 'Stop', 'disposal', 'immediate deadline']) {
    test('comparison timer setup settles on $mode before any read', () async {
      late NativeImportedJointCommitEditComparisonHost host;
      Future<void>? settlement;
      var attempts = 0, loads = 0;
      f.assets = () async {
        loads++;
        throw StateError('Unexpected asset load');
      };
      final timers = <_ComparisonTimer>[];
      host = f.host(
        createTimer: (_, fire) {
          if (++attempts == 1) {
            if (mode == 'Stop') settlement = host.cancel();
            if (mode == 'disposal') settlement = host.dispose();
            if (mode != 'immediate deadline') {
              throw StateError('private timer details');
            }
            fire();
          }
          final timer = _ComparisonTimer();
          timers.add(timer);
          return timer;
        },
      );

      final message = mode == 'failure'
          ? 'Linked copy comparison could not be confirmed'
          : 'Linked copy comparison stopped';
      final error = isA<StateError>().having(
        (e) => e.message,
        'message',
        allOf(startsWith(message), isNot(contains('private timer details'))),
      );
      await expectLater(host.compare(f.request), throwsA(error));
      if (mode == 'Stop' || mode == 'disposal') {
        await settlement!.timeout(const Duration(seconds: 1));
      }
      expect(host.cleanupConfirmed, isTrue);
      expect(host.lastObservation, isNull);
      expect((loads, f.temps.length, f.starts), (0, 0, 0));
      expect(timers.every((timer) => !timer.isActive), isTrue);

      f.assets = null;
      if (mode == 'disposal') {
        await expectLater(host.compare(f.request), throwsStateError);
        expect((attempts, f.starts), (1, 0));
      } else {
        final retry = await host.compare(f.request);
        expect(retry.reason, 'unavailable');
        expect((attempts, f.starts), (2, 1));
        expect(timers.last.isActive, isFalse);
        expect(host.cleanupConfirmed, isTrue);
      }
      await host.dispose().timeout(const Duration(seconds: 1));
    });
  }

  test(
    'receipt cleanup uncertainty remains sticky despite exited worker',
    () async {
      f.respond = (p) {
        p.output.add(utf8.encode(jsonEncode(f.refusal('cleanup_uncertain'))));
        p.finish(2);
      };
      final timer = _ComparisonTimer();
      final host = f.host(createTimer: (_, _) => timer);
      await expectLater(host.compare(f.request), throwsStateError);
      expect(timer.isActive, isFalse);
      expect(host.lastObservation!.cleanupUncertain, true);
      expect(host.cleanupConfirmed, false);
      await expectLater(host.compare(f.request), throwsStateError);
      expect(f.starts, 1);
      await expectLater(host.dispose(), throwsStateError);
    },
  );
  test(
    'deadline spans asset acquisition and avoids late process dispatch',
    () async {
      final gate = Completer<Map<String, String>>();
      f.assets = () => gate.future;
      final host = f.host(deadline: const Duration(milliseconds: 50));
      final pending = host.compare(f.request),
          failed = expectLater(host.compare(f.request), throwsStateError);
      await failed;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      gate.complete({
        for (final n in [
          'imported_joint_commit_edit_comparison.py',
          'imported_linked_commit_edit_comparison.py',
          'imported_joint_commit_copy_recheck.py',
          'imported_linked_commit_copy_recheck.py',
          'prepare_self_candidate.py',
        ])
          n: '# trusted fixture',
      });
      await expectLater(pending, throwsStateError);
      expect(f.starts, 0);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
}
