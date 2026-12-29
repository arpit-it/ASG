// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/imported_dart_diagnostics_controller.dart';
import 'package:asg/services/imported_dart_diagnostics_store.dart';
import 'package:asg/services/imported_dart_diagnostics_host_native.dart';
import 'package:asg/models/imported_dart_diagnostics.dart';

import 'package:asg/controllers/imported_commit_edit_comparison_controller.dart';
import 'package:asg/services/imported_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_commit_edit_comparison_host_native.dart';
import 'package:asg/models/imported_commit_edit_comparison.dart';

import 'package:asg/controllers/imported_commit_edit_controller.dart';
import 'package:asg/services/imported_commit_edit_store.dart';
import 'package:asg/services/imported_commit_edit_host_native.dart';
import 'package:asg/services/imported_commit_copy_recheck_host_native.dart';
import 'package:asg/models/imported_commit_edit_record.dart';

import 'package:asg/models/imported_commit_context.dart';
import 'package:asg/models/imported_commit_copy_request.dart';
import 'package:asg/models/imported_commit_copy_observation.dart';
import 'package:asg/models/imported_commit_source_observation.dart';
import 'package:asg/models/imported_commit_proposal.dart';
import 'package:asg/models/imported_commit_proposal_record.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:crypto/crypto.dart';
import 'package:asg/services/imported_commit_copy_host_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_commit_copy_controller.dart';
import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/services/imported_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/saved_dart_observation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runNativeDiagnosticsFlow(unresolvedImport: false);
  runNativeDiagnosticsFlow(unresolvedImport: true);
  runNativeDiagnosticsFlow(unresolvedImport: false, typeIssue: true);
  runNativeDiagnosticsFlow(unresolvedImport: false, capturedSupport: true);
  runNativeDiagnosticsFlow(
    unresolvedImport: false,
    capturedSupport: true,
    nestedSupport: true,
  );
}

void runNativeDiagnosticsFlow({
  required bool unresolvedImport,
  bool typeIssue = false,
  bool capturedSupport = false,
  bool nestedSupport = false,
}) {
  final kind = unresolvedImport
      ? 'incomplete'
      : typeIssue
      ? 'issues'
      : 'clean';
  final label = capturedSupport
      ? 'support-${nestedSupport ? 'nested' : 'root'}'
      : kind;
  final entryPath = nestedSupport ? 'lib/src/main.dart' : 'lib/main.dart';
  final supportPath = nestedSupport ? 'lib/src/helper.dart' : 'lib/helper.dart';
  Future<void> exerciseFlow() async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    if (!await File(python).exists()) {
      markTestSkipped('Existing Mac fixture interpreter unavailable.');
      return;
    }
    final sdk = Directory('/Users/arpitsinha/flutter/bin/cache/dart-sdk');
    if (!await sdk.exists()) {
      markTestSkipped('Existing installed Mac Dart SDK unavailable.');
      return;
    }
    Map<String, Object?>? diagnosticsEvidence;
    final created = await Directory.systemTemp.createTemp(
      'asg-imported-copy-fixture-',
    );
    final base = Directory(await created.resolveSymbolicLinks());
    try {
      final root = await Directory('${base.path}/source').create();
      final output = await Directory('${base.path}/output').create();
      final bundle = await Directory('${base.path}/helpers').create();
      Future<String> git(List<String> args) async {
        final result = await Process.run(
          '/usr/bin/git',
          [
            '--no-replace-objects',
            '-C',
            root.path,
            '-c',
            'core.hooksPath=/dev/null',
            '-c',
            'user.name=Fixture',
            '-c',
            'user.email=fixture@example.invalid',
            '-c',
            'commit.gpgsign=false',
            ...args,
          ],
          environment: const {
            'PATH': '/usr/bin:/bin',
            'GIT_CONFIG_NOSYSTEM': '1',
            'GIT_CONFIG_GLOBAL': '/dev/null',
            'GIT_TERMINAL_PROMPT': '0',
          },
          includeParentEnvironment: false,
        );
        expect(result.exitCode, 0, reason: 'Owned Git fixture setup failed.');
        return result.stdout as String;
      }

      await git(['init', '-q']);
      await Directory('${root.path}/lib').create();
      const original =
          '\ufeff// SPDX-License-Identifier: MPL-2.0\r\n// Copyright 2026 Fixture\r\nvoid main() {}\r\n';
      final source = File('${root.path}/$entryPath');
      await source.parent.create(recursive: true);
      await source.writeAsBytes(utf8.encode(original));
      if (capturedSupport) {
        await File('${root.path}/$supportPath')
            .writeAsString('const answer = 42;\n');
      }
      await File('${root.path}/peer.bin').writeAsBytes([0, 255, 7]);
      await File('${root.path}/pubspec.yaml').writeAsString('name: fixture\n');
      await git(['add', '.']);
      await git(['commit', '-qm', 'synthetic immutable copy']);
      final commit = (await git(['rev-parse', 'HEAD'])).trim();
      final observed = await Process.run(
        python,
        [
          '-I',
          '-S',
          '-B',
          File('tools/imported_commit_source.py').absolute.path,
          '--root',
          root.path,
          '--commit',
          commit,
          '--file',
          entryPath,
          if (capturedSupport) ...['--file', supportPath],
        ],
        environment: const {},
        includeParentEnvironment: false,
      );
      expect(observed.exitCode, 0);
      final readRequest = ImportedCommitReadRequest(
        root: root.path,
        python: python,
        commit: commit,
        selectedPaths: [entryPath, if (capturedSupport) supportPath],
      );
      final context = ImportedCommitContext.capture(
        inspection: ProjectInspection(
          root: root.path,
          packageName: 'fixture',
          dartSdk: '^3.0.0',
          runners: ['web'],
        ),
        requirements: RequirementsBoard(),
        request: readRequest,
        observation: ImportedCommitSourceObservation.fromJson(
          observed.stdout as String,
        ),
      );
      final plan = ImportedPlan(
        text: 'Review original committed baseline copy only',
        context: context.recordJson,
        approved: true,
        recordedAt: DateTime.utc(2026),
      );
      final missingImport = capturedSupport
          ? "import 'helper.dart';\r\n"
          : unresolvedImport
          ? "import 'package:missing_owned_fixture/absent.dart';\r\n"
          : '';
      final body = typeIssue
          ? "void main() { int value = 'not an int'; /* proposed */ }\r\n"
          : capturedSupport
          ? 'void main() { print(answer); /* proposed */ }\r\n'
          : 'void main() { /* proposed */ }\r\n';
      final replacement =
          '\ufeff// SPDX-License-Identifier: MPL-2.0\r\n// Copyright 2026 Fixture\r\n'
          '$missingImport$body';
      final saved = ImportedCommitProposalRecord.create(
        context: context,
        plan: plan,
        proposal: ImportedCommitProposal.create(
          context: context,
          plan: plan,
          path: entryPath,
          replacement: replacement,
        ),
        recordedAt: DateTime.utc(2026),
      );
      final request = ImportedCommitCopyRequest.create(
        saved: saved,
        python: python,
        destination: output.path,
        attemptId: 'a' * 32,
      );
      final compact = ImportedCommitCopyRequest.restore(request.requestJson);
      expect(compact.matches(request), true);
      const dirty = '// keep dirty working bytes\n';
      await source.writeAsString(dirty);
      await File('${root.path}/untracked').writeAsString('keep');
      final before = [
        await git(['rev-parse', 'HEAD']),
        await git(['ls-files', '--stage']),
        await git(['show-ref']),
      ];
      for (final name in [
        'imported_commit_copy.py',
        'imported_commit_source.py',
        'prepare_self_candidate.py',
      ]) {
        await File('tools/$name').copy('${bundle.path}/$name');
      }
      final input = File('${bundle.path}/request.json');
      await input.writeAsString(request.requestJson);
      final copied = await Process.run(
        python,
        [
          '-I',
          '-S',
          '-B',
          '${bundle.path}/imported_commit_copy.py',
          input.path,
        ],
        workingDirectory: bundle.path,
        environment: const {},
        includeParentEnvironment: false,
      ).timeout(const Duration(seconds: 30));
      expect(copied.exitCode, 0, reason: 'Owned baseline copy failed.');
      expect(copied.stderr, '');
      final result = ImportedCommitCopyObservation.fromJson(
        copied.stdout as String,
        request: request,
      );
      expect(result.status, ImportedCommitCopyStatus.prepared);
      expect(result.files, capturedSupport ? 4 : 3);
      expect(
        await File('${result.copyPath}/$entryPath').readAsBytes(),
        utf8.encode(original),
      );
      expect(await File('${result.copyPath}/peer.bin').readAsBytes(), [
        0,
        255,
        7,
      ]);
      expect(await File('${result.copyPath}/untracked').exists(), false);
      expect(await source.readAsString(), '// keep dirty working bytes\n');
      expect(await File('${root.path}/untracked').readAsString(), 'keep');
      expect([
        await git(['rev-parse', 'HEAD']),
        await git(['ls-files', '--stage']),
        await git(['show-ref']),
      ], before);
      expect(
        await File('${result.reportedRun(request)}/.asg-imported-copy-pending')
            .exists(),
        false,
      );
      final nativeRequest = ImportedCommitCopyRequest.create(
        saved: saved,
        python: python,
        destination: output.path,
        attemptId: 'b' * 32,
      );
      final host = NativeImportedCommitCopyHost(
        loadAssets: () async => {
          for (final name in [
            'imported_commit_copy.py',
            'imported_commit_source.py',
            'prepare_self_candidate.py',
          ])
            name: await File('tools/$name').readAsString(),
        },
      );
      final nativeResult = await host.prepare(nativeRequest);
      expect(nativeResult.status, ImportedCommitCopyStatus.prepared);
      expect(host.cleanupConfirmed, true);
      expect(host.lastObservation, same(nativeResult));
      expect(nativeResult.copyPath, isNot(result.copyPath));
      expect(nativeResult.fingerprint, result.fingerprint);
      expect(
        await File('${nativeResult.copyPath}/$entryPath').readAsBytes(),
        utf8.encode(original),
      );
      expect([
        await git(['rev-parse', 'HEAD']),
        await git(['ls-files', '--stage']),
        await git(['show-ref']),
      ], before);
      await host.dispose();
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      var database = await databaseFactoryIo.openDatabase(
        '${base.path}/app.db',
      );
      String? durableCopyFingerprint, durableEditFingerprint;
      String? comparisonRequestDigest, comparisonReceiptDigest;
      try {
        final records = await StudioDatabase.migrate(database, preferences);
        await InspectedFolderStore(records).save(root.path);
        await RuntimeSetupStore(records)
            .save(const RuntimeSetup(python: python));
        await records.setString(
          ImportedPlanStore.key(root.path),
          jsonEncode(plan.toJson()),
        );
        await records.setString(
          ImportedCommitProposalStore.key(root.path),
          saved.encode(),
        );
        final controllerHost = NativeImportedCommitCopyHost(
          loadAssets: () async => {
            for (final name in [
              'imported_commit_copy.py',
              'imported_commit_source.py',
              'prepare_self_candidate.py',
            ])
              name: await File('tools/$name').readAsString(),
          },
        );
        final controller = ImportedCommitCopyController(
          root: root.path,
          inspection: ProjectInspection(
            root: root.path,
            packageName: 'fixture',
            dartSdk: '^3.0.0',
            runners: ['web'],
          ),
          expectedHistoryDigest: saved.digest,
          store: ImportedCommitCopyStore(records),
          host: controllerHost,
          attemptId: () => 'c' * 32,
        );
        await controller.load();
        final outputsBeforeReview = await output.list().length;
        await controller.review(output.path);
        expect(await output.list().length, outputsBeforeReview);
        expect(
          records.getString(ImportedCommitCopyStore.key(root.path)),
          isNull,
        );
        await controller.prepare(controller.draft!);
        expect(controller.error, isNull);
        final completed = controller.history!;
        durableCopyFingerprint =
            completed.lastPrepared!.observation!.fingerprint;
        expect(durableCopyFingerprint, nativeResult.fingerprint);
        expect(
          await File(
            '${completed.lastPrepared!.observation!.copyPath}/$entryPath',
          ).readAsBytes(),
          utf8.encode(original),
        );
        expect([
          await git(['rev-parse', 'HEAD']),
          await git(['ls-files', '--stage']),
          await git(['show-ref']),
        ], before);
        expect(await source.readAsString(), '// keep dirty working bytes\n');
        expect(
          records.getString(ImportedCommitProposalStore.key(root.path)),
          saved.encode(),
        );
        final durableRaw = completed.recordJson;
        final proposedParent = await Directory('${base.path}/proposed')
            .create();
        final editHost = NativeImportedCommitEditHost(
          loadAssets: () async => {
            for (final name in [
              'imported_commit_edit.py',
              'imported_commit_copy_recheck.py',
              'prepare_self_candidate.py',
            ])
              name: await File('tools/$name').readAsString(),
          },
        );
        final reader = NativeImportedCommitCopyRecheckHost(
          loadAssets: () async => {
            for (final name in [
              'imported_commit_copy_recheck.py',
              'prepare_self_candidate.py',
            ])
              name: await File('tools/$name').readAsString(),
          },
        );
        final editController = ImportedCommitEditController(
          root: root.path,
          inspection: ProjectInspection(
            root: root.path,
            packageName: 'fixture',
            dartSdk: '^3.0.0',
            runners: ['web'],
          ),
          expectedCopyDigest: completed.digest,
          store: ImportedCommitEditStore(records),
          host: editHost,
          reader: reader,
          attemptId: () => 'd' * 32,
        );
        await editController.load();
        await editController.review(proposedParent.path);
        expect(editController.draft, isNotNull, reason: editController.error);
        expect(await proposedParent.list().length, 0);
        expect(
          records.getString(ImportedCommitEditStore.key(root.path)),
          isNull,
        );
        await editController.prepare(editController.draft!);
        expect(editController.error, isNull);
        final edited = editController.history!.lastPrepared!;
        durableEditFingerprint = edited.observation!.fingerprint;
        expect(
          await File('${edited.observation!.copyPath}/$entryPath')
              .readAsBytes(),
          utf8.encode(replacement),
        );
        expect(
          await File('${edited.observation!.copyPath}/peer.bin').readAsBytes(),
          [0, 255, 7],
        );
        expect(
          await File(
            '${completed.lastPrepared!.observation!.copyPath}/$entryPath',
          ).readAsBytes(),
          utf8.encode(original),
        );
        expect(
          records.getString(ImportedCommitCopyStore.key(root.path)),
          durableRaw,
        );
        expect(
          records.getString(ImportedCommitProposalStore.key(root.path)),
          saved.encode(),
        );
        expect([
          await git(['rev-parse', 'HEAD']),
          await git(['ls-files', '--stage']),
          await git(['show-ref']),
        ], before);
        expect(await source.readAsString(), '// keep dirty working bytes\n');
        final editRaw = editController.history!.recordJson;
        editController.dispose();

        controller.dispose();
        await database.close();
        database = await databaseFactoryIo.openDatabase('${base.path}/app.db');
        final reopened = await StudioDatabase.migrate(database, preferences);
        expect(
          reopened.getString(ImportedCommitEditStore.key(root.path)),
          editRaw,
        );
        expect(
          ImportedCommitEditRecord.decode(editRaw)
              .lastPrepared!
              .observation!
              .fingerprint,
          durableEditFingerprint,
        );
        final comparisonHost = NativeImportedCommitEditComparisonHost(
          loadAssets: () async => {
            for (final name in [
              'imported_commit_edit_comparison.py',
              'prepare_self_candidate.py',
            ])
              name: await File('tools/$name').readAsString(),
          },
        );
        var comparisonNonce = 0;
        final comparator = ImportedCommitEditComparisonController(
          root: root.path,
          expectedEditHistoryDigest: ImportedCommitEditRecord.decode(editRaw)
              .digest,
          store: ImportedCommitEditComparisonStore(reopened),
          host: comparisonHost,
          comparisonId: () =>
              (++comparisonNonce).toRadixString(16).padLeft(32, '0'),
        );
        final snapshotKeys = [
          ImportedCommitCopyStore.key(root.path),
          ImportedCommitEditStore.key(root.path),
          ImportedCommitProposalStore.key(root.path),
          ImportedPlanStore.key(root.path),
          ImportedCommitEditComparisonStore.runtimeKey,
          InspectedFolderStore.key,
        ];
        final allBefore = {
          for (final key in snapshotKeys) key: reopened.getString(key),
        };
        await comparator.load();
        expect(comparator.canCompare, true, reason: comparator.error);
        expect(comparisonHost.lastObservation, isNull);
        await comparator.compare(comparator.request!);
        expect(comparator.error, isNull);
        expect(
          comparator.result!.status,
          ImportedCommitEditComparisonStatus.matching,
        );
        expect(comparator.resultCurrent, true);
        comparisonRequestDigest = comparator.request!.digest;
        comparisonReceiptDigest = sha256
            .convert(utf8.encode(comparator.result!.recordJson))
            .toString();
        expect(comparisonHost.cleanupConfirmed, true);
        expect(comparator.result!.comparison!.modified, 1);
        final diagnosticHost = NativeImportedDartDiagnosticsHost(
          loadAssets: () async => {
            for (final name in [
              'imported_dart_diagnostics.py',
              'imported_commit_edit_comparison.py',
              'prepare_self_candidate.py',
            ])
              name: await File('tools/$name').readAsString(),
          },
        );
        final diagnostics = ImportedDartDiagnosticsController(
          comparison: comparator.resultRequest!,
          observation: comparator.result!,
          store: ImportedDartDiagnosticsStore(reopened),
          host: diagnosticHost,
        );
        await diagnostics.load();
        expect(diagnostics.canReview, true, reason: diagnostics.error);
        expect(diagnostics.request, isNull);
        if (capturedSupport) {
          expect(diagnostics.canIncludeCapturedSupport, true);
          diagnostics.setIncludeCapturedSupport(true);
        }
        await diagnostics.reviewSdk(await sdk.resolveSymbolicLinks());
        expect(diagnostics.error, isNull);
        final intent = diagnostics.request!;
        expect(intent.supportManifest != null, capturedSupport);
        if (capturedSupport) {
          expect(intent.supportManifest!.selectedPath, entryPath);
          expect(intent.supportManifest!.files.single.path, supportPath);
        }
        expect(intent.comparison.digest, comparator.request!.digest);
        await diagnostics.diagnose(intent);
        expect(diagnostics.error, isNull);
        expect(
          diagnostics.result!.status,
          unresolvedImport
              ? ImportedDartDiagnosticsStatus.incomplete
              : typeIssue
              ? ImportedDartDiagnosticsStatus.issues
              : ImportedDartDiagnosticsStatus.clean,
        );
        expect(
          diagnostics.result!.diagnostics.any((d) => d.code.startsWith('uri_')),
          unresolvedImport,
        );
        expect(
          diagnostics.result!.diagnostics.any(
            (d) => d.code == 'invalid_assignment',
          ),
          typeIssue,
        );
        expect(intent.verifiesProject, isFalse);
        expect(intent.authorizesProjectExecution, isFalse);
        expect(intent.authorizesMutation, isFalse);
        expect(diagnostics.resultCurrent, true);
        expect(diagnosticHost.cleanupConfirmed, true);
        diagnosticsEvidence = {
          'unresolvedImport': unresolvedImport,
          'case': label,
          'capturedSupport': capturedSupport,
          'selectedPath': entryPath,
          'supportManifest': intent.supportManifest?.recordJson,
          'requestSha256': intent.digest,
          'result': jsonDecode(diagnostics.result!.recordJson),
          'sdk': jsonDecode(intent.sdk.recordJson),
          'cleanupConfirmed': diagnosticHost.cleanupConfirmed,
          'helperSha256': sha256
              .convert(
                await File('tools/imported_dart_diagnostics.py').readAsBytes(),
              )
              .toString(),
        };
        expect({
          for (final key in snapshotKeys) key: reopened.getString(key),
        }, allBefore);
        Future<Map<String, String>> rows() async => {
          for (final row in await StoreRef<String, String>(
            'records',
          ).find(database))
            row.key: row.value,
        };
        final beforeSave = await rows();
        final declined = diagnostics.prepareObservationSave()!;
        expect(
          await diagnostics.saveObservation(declined, consent: false),
          isFalse,
        );
        expect(
          await diagnostics.saveObservation(declined, consent: true),
          isFalse,
        );
        expect(await rows(), beforeSave);

        final accepted = diagnostics.prepareObservationSave()!;
        expect(
          await diagnostics.saveObservation(accepted, consent: true),
          isTrue,
          reason: diagnostics.saveError,
        );
        final history = diagnostics.savedObservation!.recordJson;
        final afterSave = {
          ...beforeSave,
          SavedDartObservationStore.key(root.path): history,
        };
        expect(await rows(), afterSave);
        final observation = diagnostics.observation;
        diagnostics.dispose();

        final peer = File('${edited.observation!.copyPath}/peer.bin');
        await peer.writeAsBytes([9, 8, 7]);
        await comparator.load();
        await comparator.compare(comparator.request!);
        expect(
          comparator.result!.status,
          ImportedCommitEditComparisonStatus.changed,
        );
        expect(comparator.result!.comparison!.modified, 2);
        expect(comparator.result!.selectedMatches, true);
        await peer.writeAsBytes([0, 255, 7]);
        await comparator.load();
        await comparator.compare(comparator.request!);
        expect(
          comparator.result!.status,
          ImportedCommitEditComparisonStatus.matching,
        );
        final lastMatching = comparator.lastObserved;
        final marker = File(
          '${Directory(edited.observation!.copyPath!).parent.path}/.asg-imported-edit-pending',
        );
        await marker.writeAsString('owned synthetic pending');
        await comparator.load();
        await comparator.compare(comparator.request!);
        expect(
          comparator.result!.status,
          ImportedCommitEditComparisonStatus.refused,
        );
        expect(comparator.lastObserved, same(lastMatching));
        await marker.delete();
        expect({
          for (final key in snapshotKeys) key: reopened.getString(key),
        }, allBefore);
        expect(
          await File(
            '${completed.lastPrepared!.observation!.copyPath}/$entryPath',
          ).readAsBytes(),
          utf8.encode(original),
        );
        expect(
          await File('${edited.observation!.copyPath}/$entryPath')
              .readAsBytes(),
          utf8.encode(replacement),
        );
        expect([
          await git(['rev-parse', 'HEAD']),
          await git(['ls-files', '--stage']),
          await git(['show-ref']),
        ], before);
        comparator.dispose();
        final idleEditHost = NativeImportedCommitEditHost();
        final historyController = ImportedCommitEditController(
          root: root.path,
          store: ImportedCommitEditStore(reopened),
          host: idleEditHost,
          reader: NativeImportedCommitCopyRecheckHost(),
        );
        final countBeforeReopen = await proposedParent.list().length;
        await historyController.load();
        expect(historyController.history!.recordJson, editRaw);
        expect(historyController.canReview, false);
        expect(idleEditHost.lastObservation, isNull);
        expect(await proposedParent.list().length, countBeforeReopen);
        historyController.dispose();
        final idleHost = NativeImportedCommitCopyHost();
        final reopenedController = ImportedCommitCopyController(
          root: root.path,
          store: ImportedCommitCopyStore(reopened),
          host: idleHost,
        );
        final outputCount = await output.list().length;
        await reopenedController.load();
        expect(reopenedController.history!.recordJson, durableRaw);
        expect(idleHost.lastObservation, isNull);
        expect(await output.list().length, outputCount);
        expect(reopenedController.canReview, false);
        reopenedController.dispose();

        // A fresh controller can display the exact diagnostic record. Neither
        // the previous save nor the SDK approval permits a second operation.
        await database.close();
        database = await databaseFactoryIo.openDatabase('${base.path}/app.db');
        final restored = await StudioDatabase.migrate(database, preferences);
        final idleDiagnostics = NativeImportedDartDiagnosticsHost();
        final viewer = ImportedDartDiagnosticsController(
          comparison: intent.comparison,
          observation: observation,
          store: ImportedDartDiagnosticsStore(restored),
          host: idleDiagnostics,
        );
        try {
          await viewer.load();
          expect(viewer.error, isNull);
          expect(viewer.savedHistoryError, isNull);
          expect(viewer.savedObservation!.recordJson, history);
          expect(viewer.resultCurrent, isFalse);
          expect(viewer.request, isNull);
          expect(viewer.canDiagnose, isFalse);
          expect(viewer.canPrepareSave, isFalse);
          expect(
            await viewer.saveObservation(accepted, consent: true),
            isFalse,
          );
          await viewer.diagnose(intent);
          expect(viewer.result, isNull);
          expect(idleDiagnostics.lastObservation, isNull);
          expect(await rows(), afterSave);
          expect(await source.readAsBytes(), utf8.encode(dirty));
          expect(await File('${root.path}/untracked').readAsString(), 'keep');
          expect(await output.list().length, outputCount);
        } finally {
          viewer.dispose();
          await viewer.cleanupFuture;
        }
      } finally {
        await database.close();
      }
      final event = {
        'isolatedDiagnosticsAfterDatabaseReopen': diagnosticsEvidence,
        'observedAt': DateTime.now().toUtc().toIso8601String(),
        'requestSha256': request.digest,
        'commit': commit,
        'tree': context.tree,
        'manifestSha256': context.manifestDigest,
        'copyFingerprint': result.fingerprint,
        'originalBytesPreserved': true,
        'proposalAppliedToSeparateOutput': true,
        'freshComparisonAfterDatabaseReopen': true,
        'comparisonRequestSha256': comparisonRequestDigest,
        'comparisonReceiptSha256': comparisonReceiptDigest,
        'comparisonHelperSha256': sha256
            .convert(
              await File('tools/imported_commit_edit_comparison.py')
                  .readAsBytes(),
            )
            .toString(),
        'matchingChangedRefusedAndLastObservationRetained': true,
        'durableEditFingerprint': durableEditFingerprint,
        'originalCopyPreserved': true,
        'editHelperSha256': sha256
            .convert(await File('tools/imported_commit_edit.py').readAsBytes())
            .toString(),
        'editRequestSha256': sha256
            .convert(
              await File('lib/models/imported_commit_edit_request.dart')
                  .readAsBytes(),
            )
            .toString(),
        'dirtyAndUntrackedPreserved': true,
        'headIndexRefsPreserved': true,
        'sourceVerified': false,
        'modelRequests': 0,
        'nativeHostCleanupConfirmed': host.cleanupConfirmed,
        'controllerNativeDatabaseReopened': true,
        'durableCopyFingerprint': durableCopyFingerprint,
        'nativeHostFingerprint': nativeResult.fingerprint,
        'nativeHostRequestSha256': nativeRequest.digest,
        'helperSha256': sha256
            .convert(await File('tools/imported_commit_copy.py').readAsBytes())
            .toString(),
        'requestModelSha256': sha256
            .convert(
              await File('lib/models/imported_commit_copy_request.dart')
                  .readAsBytes(),
            )
            .toString(),
        'resultModelSha256': sha256
            .convert(
              await File('lib/models/imported_commit_copy_observation.dart')
                  .readAsBytes(),
            )
            .toString(),
      };
      await File(
        capturedSupport
            ? '/tmp/asg404-diagnostics-$label-native-flow.json'
            : unresolvedImport
            ? '/tmp/asg404-isolated-diagnostics-native-unresolved-flow.json'
            : typeIssue
            ? '/tmp/asg404-isolated-diagnostics-native-issues-flow.json'
            : '/tmp/asg404-isolated-diagnostics-native-flow.json',
      ).writeAsString(jsonEncode(event));
    } finally {
      await base.delete(recursive: true);
    }
  }

  test(
    'native isolated diagnostics $label',
    exerciseFlow,
    skip: !Platform.isMacOS,
    // Let SDK review, isolated analysis and database cleanup settle within
    // their own deadlines before the fixture releases its temporary files.
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
