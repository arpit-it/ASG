// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_host_native.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_host_stub.dart';

import 'imported_linked_commit_edit_host_test.dart' as edit;
import 'imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceipt;
import 'imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt;

class Fixture {
  Fixture(this.original, this.request);
  final edit.CopyFixture original;
  final ImportedLinkedCommitEditComparisonRequest request;
  final children = <edit.CopyProcess>[];
  final temps = <Directory>[];
  final started = Completer<void>();
  void Function(edit.CopyProcess)? respond;
  Future<Map<String, String>> Function()? assets;
  Future<Process> Function(edit.CopyProcess)? startup;
  var starts = 0;
  NativeImportedLinkedCommitEditComparisonHost host({
    bool supported = true,
    Duration deadline = const Duration(seconds: 10),
    Duration grace = const Duration(milliseconds: 50),
  }) => NativeImportedLinkedCommitEditComparisonHost(
    platformSupported: supported,
    deadline: deadline,
    cleanupGrace: grace,
    groupExists: (_) => false,
    killGroup: (_) {},
    loadAssets: () => assets == null
        ? Future.value({
            for (final n in [
              'imported_linked_commit_edit_comparison.py',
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
    for (final k
        in ImportedLinkedCommitEditComparisonRequest.observationFacts) {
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
  final h = ImportedLinkedCommitEditRecord.empty(f.request.root)
      .begin(f.request, DateTime.utc(2026, 11, 22))
      .settle(
        f.request,
        linkedEditReceipt(f.request),
        DateTime.utc(2026, 11, 22),
      );
  return Fixture(
    f,
    ImportedLinkedCommitEditComparisonRequest.create(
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
  test('private three-asset command-free session scopes refusal and cleans before result', () async {
    final host = f.host();
    final o = await host.compare(f.request);
    expect(o.status, ImportedLinkedCommitEditComparisonStatus.refused);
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
        ImportedLinkedCommitEditComparisonStatus.matching,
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
        stub = UnsupportedImportedLinkedCommitEditComparisonHost();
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
  test(
    'receipt cleanup uncertainty remains sticky despite exited worker',
    () async {
      f.respond = (p) {
        p.output.add(utf8.encode(jsonEncode(f.refusal('cleanup_uncertain'))));
        p.finish(2);
      };
      final host = f.host();
      await expectLater(host.compare(f.request), throwsStateError);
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
          'imported_linked_commit_edit_comparison.py',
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
