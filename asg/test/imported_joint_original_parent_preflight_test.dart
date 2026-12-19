// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
// Pure rejection tests plus explicitly opt-in owned-fixture parent-only tests.
// Native cases capture fixed assets as data; they do not run SDK or staging code.
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/original_dart_staging_request.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';

import 'imported_joint_dart_diagnostics_test.dart' show suppliedRequest;
import 'imported_linked_dart_diagnostics_test.dart' show Fixture;

import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_dart_diagnostics.dart'
    show ImportedDartSdkIdentity;
import 'package:asg/models/imported_joint_dart_diagnostics.dart';
import 'package:asg/models/imported_joint_dart_sdk_review.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/imported_joint_commit_copy_request.dart';
import 'package:asg/models/imported_joint_commit_copy_observation.dart';
import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_observation.dart';
import 'package:asg/models/imported_joint_commit_edit_request.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';
import 'package:asg/models/imported_joint_commit_edit_record.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_observation.dart';
import 'package:asg/models/imported_linked_dart_bootstrap_launch.dart';

import 'imported_linked_commit_source_host_test.dart' show forRoot;
import 'imported_linked_commit_source_wire_test.dart' show linkedSourceData;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_joint_commit_copy_wire_test.dart'
    show jointComparisonForSource, jointCopyReceiptData;
import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckReceiptData;
import 'imported_joint_commit_edit_wire_test.dart' show jointEditReceiptData;
import 'imported_joint_commit_edit_comparison_observation_test.dart'
    as pair_fixture;

class ForbiddenEffect implements Exception {}

Never forbidden() => throw ForbiddenEffect();
final assets = {
  for (final name in [
    'imported_linked_dart_diagnostics.py',
    'imported_linked_commit_edit_comparison.py',
    'imported_linked_commit_copy_recheck.py',
    'prepare_self_candidate.py',
  ])
    name: '# fixed data only\n',
};

// The provider advertises four normal lookups but enumerates its own entries.
// Copying via forEach first would lose this distinction.
class _SuppliedModules extends MapView<String, String> {
  _SuppliedModules(this.listed) : super(assets);

  final Iterable<MapEntry<String, String>> listed;
  int reads = 0;

  @override
  Iterable<MapEntry<String, String>> get entries {
    reads++;
    return listed;
  }
}

Iterable<_SuppliedModules> _inconsistentModules() sync* {
  final all = assets.entries.toList();
  final rest = all.skip(1);
  yield _SuppliedModules([all.last, ...rest]);
  yield _SuppliedModules([const MapEntry('other.py', '# text'), ...rest]);
  yield _SuppliedModules(rest);
  yield _SuppliedModules([...all, all.first]);
}

void main() {
  test('Joint parent checks the same supplied entries as the fixed launch', () {
    final request = OriginalDartStagingRequest.joint(suppliedRequest());
    void check(Map<String, String> modules) =>
        ImportedDartOriginalParentPolicy.requirePreparation(
          request: request,
          hasSealed: true,
          nonce: 'a' * 32,
          sourceOnly: true,
          assets: modules,
        );
    check(assets);
    ImportedDartOriginalParentPolicy.requirePreparation(
      request: OriginalDartStagingRequest.linked(Fixture().diagnostics()),
      hasSealed: true,
      nonce: 'a' * 32,
      sourceOnly: true,
      assets: assets,
    );
    for (final modules in _inconsistentModules()) {
      expect(modules.length, assets.length);
      for (final name in assets.keys) {
        expect(modules[name], assets[name]);
      }
      expect(
        () => ImportedLinkedDartBootstrapLaunch.snapshotAssets(modules),
        throwsFormatException,
      );
      expect(() => check(modules), throwsFormatException);
    }
    final reversed = _SuppliedModules(assets.entries.toList().reversed);
    check(reversed);
    expect(reversed.reads, 1);
  });
  test('ACTUAL shared purpose policy rejects every Joint non-parent program and flag combination', () {
    final request = OriginalDartStagingRequest.joint(suppliedRequest());
    var refused = 0;
    final programs = ImportedDartOriginalParentPolicy.programs;
    for (final program in programs) {
      for (var mask = 0; mask < 64; mask++) {
        final sourceOnly = mask & 1 != 0,
            w = mask & 2 != 0,
            a = mask & 4 != 0,
            p = mask & 8 != 0,
            h = mask & 16 != 0,
            d = mask & 32 != 0;
        void check() => ImportedDartOriginalParentPolicy.requirePurpose(
          request: request,
          program: program,
          sourceOnly: sourceOnly,
          preparesWorkspace: w,
          preparesAnalyzerInputs: a,
          reviewsPublishers: p,
          handshakesAnalyzer: h,
          diagnosesSelectedFile: d,
        );
        if (program == 'jointParentPreflight' && mask == 1) {
          check();
        } // PURE purpose only, never ownership.
        else {
          expect(
            () {
              check();
              forbidden();
            },
            throwsA(isA<StateError>()),
            reason: '$program/$mask',
          );
          refused++;
        }
      }
    }
    expect(refused, programs.length * 64 - 1);
  });
  test('ACTUAL policy keeps explicit legacy purpose table and refuses Joint program', () {
    final source = OriginalDartStagingRequest.linked(Fixture().diagnostics());
    final support = OriginalDartStagingRequest.linked(
      Fixture(capturedSupport: true).diagnostics(includeCapturedSupport: true),
    );
    for (final request in [source, support]) {
      for (var mask = 0; mask < 64; mask++) {
        expect(() {
          ImportedDartOriginalParentPolicy.requirePurpose(
            request: request,
            program: 'jointParentPreflight',
            sourceOnly: mask & 1 != 0,
            preparesWorkspace: mask & 2 != 0,
            preparesAnalyzerInputs: mask & 4 != 0,
            reviewsPublishers: mask & 8 != 0,
            handshakesAnalyzer: mask & 16 != 0,
            diagnosesSelectedFile: mask & 32 != 0,
          );
          forbidden();
        }, throwsStateError);
      }
    }
    for (final row in [
      (source, 'sourceOnlyStagingPreflight', 1),
      (source, 'sourceOnlyDiagnostics', 35),
      (support, 'stagingPreflight', 0),
      (support, 'stagingPrepare', 2),
      (support, 'stagingAnalyzerInputs', 6),
      (support, 'stagingPublisherReview', 10),
      (support, 'stagingAnalyzerHandshake', 18),
      (support, 'stagingSelectedFileDiagnostics', 34),
    ]) {
      final mask = row.$3;
      ImportedDartOriginalParentPolicy.requirePurpose(
        request: row.$1,
        program: row.$2,
        sourceOnly: mask & 1 != 0,
        preparesWorkspace: mask & 2 != 0,
        preparesAnalyzerInputs: mask & 4 != 0,
        reviewsPublishers: mask & 8 != 0,
        handshakesAnalyzer: mask & 16 != 0,
        diagnosesSelectedFile: mask & 32 != 0,
      );
    }
  });
  test('ACTUAL preparation guard refuses Joint unsealed wrong nonce scope assets and budgets', () {
    final request = OriginalDartStagingRequest.joint(suppliedRequest());
    for (final row in [
      (false, 'a' * 32, true, assets, 1000),
      (true, 'a' * 32, false, assets, 1000),
      (true, '0' * 32, true, assets, 1000),
      (true, 'bad', true, assets, 1000),
      (true, null, true, assets, 1000),
      (true, 'a' * 32, true, <String, String>{}, 1000),
      (true, 'a' * 32, true, {...assets, 'foreign.py': 'x'}, 1000),
      (
        true,
        'a' * 32,
        true,
        {...assets, 'prepare_self_candidate.py': ''},
        1000,
      ),
      (true, 'a' * 32, true, assets, 0),
      (true, 'a' * 32, true, assets, 30001),
    ]) {
      expect(() {
        ImportedDartOriginalParentPolicy.requirePreparation(
          request: request,
          hasSealed: row.$1,
          nonce: row.$2,
          sourceOnly: row.$3,
          assets: row.$4,
          budgetMilliseconds: row.$5,
        );
        forbidden();
      }, throwsFormatException);
    }
  });
  test('ACTUAL private prepare rejects invalid Joint before OS or owner/native callbacks', () async {
    var effects = 0;
    Never effect() {
      effects++;
      return forbidden();
    }

    final request = suppliedRequest();
    for (final row in [
      ('bad', assets),
      ('0' * 32, assets),
      ('a' * 32, <String, String>{}),
      ('a' * 32, {...assets, 'foreign.py': 'x'}),
      for (final modules in _inconsistentModules()) ('a' * 32, modules),
    ]) {
      final owner = ImportedLinkedDartWorkspaceDirectories(
        beforePopulationWorkerForTesting: effect,
        afterParentPinForTesting: (_) => effect(),
        beforeDirectoryCreateForTesting: (_, _) => effect(),
        afterMetadataGroupForTesting: effect,
      );
      await IOOverrides.runZoned(
        () async {
          for (final prepare in [
            owner.prepareJointParentOnlyForTesting,
            owner.prepareJointCapturedSnapshotOnlyForTesting,
            owner.prepareJointReadonlyCapsuleOnlyForTesting,
            owner.prepareJointCapturedSdkReadOnlyForTesting,
            owner.prepareJointSourceFreeMarkerOnlyForTesting,
            owner.prepareJointOutputReleaseOnlyForTesting,
            owner.prepareJointOriginalInputCustodyOnlyForTesting,
          ]) {
            final pending = prepare(
              request: request,
              nonce: row.$1,
              assets: row.$2,
              budgetMilliseconds: 1000,
            );
            await expectLater(pending, throwsFormatException);
          }
        },
        createFile: (_) => effect(),
        createDirectory: (_) => effect(),
        getSystemTempDirectory: effect,
      );
    }
    expect(effects, 0);
  });
  _registerOriginalJointParentNative();
}

// Supplied historical labels only. The native test below proves ORIGINAL
// parent ownership, not a real Git/copy/doc-owner chain or an SDK observation.
ImportedJointDartDiagnosticsRequest _parentNativeIntent(
  String root,
  String original,
  String proposed,
  String sdk,
  String python,
) {
  final sourceIntent = forRoot(root, python, 'a');
  final source = ImportedLinkedCommitSourceRecord.capture(
    sourceIntent,
    ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(linkedSourceData(sourceIntent)),
      request: sourceIntent,
    ),
  );
  final copy = ImportedJointCommitCopyRequest.create(
    saved: jointComparisonForSource(source, planningInspection(root: root)),
    sourceRecord: source,
    destination: original,
    attemptId: 'a' * 32,
  );
  final at = DateTime.utc(2026, 12, 18);
  final copies = ImportedJointCommitCopyRecord.empty(root)
      .begin(copy, at)
      .settle(
        copy,
        ImportedJointCommitCopyObservation.fromJson(
          jsonEncode(jointCopyReceiptData(copy)),
          request: copy,
        ),
        at,
      );
  final read = ImportedJointCommitCopyRecheckRequest.create(
    history: copies,
    python: python,
    recheckId: 'b' * 32,
  );
  final edit = ImportedJointCommitEditRequest.create(
    copyHistory: copies,
    saved: copy.saved,
    currentPlan: copy.saved.proposal.plan,
    reviewed: read,
    observation: ImportedJointCommitCopyRecheckObservation.fromJson(
      jsonEncode(jointRecheckReceiptData(read)),
      request: read,
    ),
    python: python,
    destination: proposed,
    attemptId: 'd' * 32,
  );
  final edits = ImportedJointCommitEditRecord.empty(root)
      .begin(edit, at)
      .settle(
        edit,
        ImportedJointCommitEditObservation.fromJson(
          jsonEncode(jointEditReceiptData(edit)),
          request: edit,
        ),
        at,
      );
  final pair = ImportedJointCommitEditComparisonRequest.create(
    copyHistory: copies,
    editHistory: edits,
    selectedAttemptId: edit.attemptId,
    python: python,
    comparisonId: 'f' * 32,
  );
  final observed = ImportedJointCommitEditComparisonObservation.fromJson(
    jsonEncode(pair_fixture.receipt(pair)),
    request: pair,
  );
  final review = ImportedJointDartSdkReviewRequest.create(
    copyHistory: copies,
    editHistory: edits,
    compared: pair,
    observation: observed,
    python: python,
    sdkRoot: sdk,
    reviewId: 'c' * 32,
  );
  final identity = ImportedDartSdkIdentity.create(
    root: sdk,
    version: '3.12.0',
    runtimeHash: '1' * 64,
    analyzerHash: '2' * 64,
    libraryHash: '3' * 64,
    libraryFiles: 1,
    libraryBytes: 0,
  );
  final sdkObservation = ImportedJointDartSdkReviewObservation.fromJson(
    jsonEncode({
      ...review.responseBinding,
      'status': 'reviewed',
      'reason': null,
      'sdk_identity': identity.recordJson,
      'descriptor_peak': 16,
      'read_bytes': 0,
      'metadata_bytes': 0,
      'source_verified': false,
      'project_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
      'recorded_at': at.toIso8601String(),
    }),
    request: review,
  );
  return ImportedJointDartDiagnosticsRequest.create(
    copyHistory: copies,
    editHistory: edits,
    compared: pair,
    observation: observed,
    python: python,
    sdkReviewRequest: review,
    sdkReviewObservation: sdkObservation,
    runId: 'a' * 32,
  );
}

Future<Map<String, String>> _parentNativeSnapshot(Directory root) async {
  final result = <String, String>{};
  for (final item in [
    root,
    ...await root.list(recursive: true, followLinks: false).toList(),
  ]) {
    final type = await FileSystemEntity.type(item.path, followLinks: false),
        info = await item.stat();
    if (type == FileSystemEntityType.link) {
      throw StateError('Unexpected fixture symlink');
    }
    result[item.path] =
        '${info.type}:${info.mode & 0xfff}:${type == FileSystemEntityType.file ? '${info.size}:${sha256.convert(await File(item.path).readAsBytes())}' : 'directory'}';
  }
  return result;
}

void _registerOriginalJointParentNative() {
  test(
    'parent native fixture supplies strict data without restoring authority',
    () {
      final request = _parentNativeIntent(
        '/fixture-parent/source',
        '/fixture-parent/original',
        '/fixture-parent/proposed',
        '/fixture-parent/sdk',
        '/trusted/python',
      );
      expect(request.root, '/fixture-parent/source');
      expect(request.authorizesExecution, false);
      expect(request.sourceVerified, false);
    },
  );

  for (final mode in [
    'baseline',
    'deadline after settlement',
    'Stop before',
    'Stop stage witness',
    'Stop group',
    'Stop frame',
    'foreign stage',
  ]) {
    test(
      'Joint original parent-only native $mode',
      () async {
        Directory? fixture;
        ImportedLinkedDartWorkspaceDirectories? owner;
        Future<void>? pending;
        var completed = false,
            cleaned = false,
            recoveryAttempted = false,
            preserveForeign = false,
            triggered = false;
        String? containerPath;
        final createdPaths = <String>[];
        try {
          final configured =
              Platform.environment['ASG_JOINT_PARENT_PREFLIGHT_PYTHON'];
          expect(
            configured,
            isNotNull,
            reason: 'Explicit existing interpreter assignment required',
          );
          final python = await File(configured!).resolveSymbolicLinks();
          expect(await File(python).exists(), true);
          final made = await Directory.systemTemp.createTemp(
            'asg-joint-parent-native-',
          );
          fixture = made;
          final base = Directory(await made.resolveSymbolicLinks());
          fixture = base;
          for (final name in [
            'source',
            'common/worktrees/owned',
            'original',
            'proposed',
            'sdk',
          ]) {
            await Directory('${base.path}/$name').create(recursive: true);
          }
          await File('${base.path}/source/AGENTS.md')
              .writeAsString('SEPARATE DOC CANARY NEVER EXECUTED');
          await File('${base.path}/source/README.md')
              .writeAsString('OWNER SOURCE CANARY');
          await File('${base.path}/original/last-working')
              .writeAsBytes([0, 255, 1]);
          await File('${base.path}/proposed/last-working')
              .writeAsString('PRESERVE EARLIER OUTPUT');
          await File('${base.path}/sdk/INERT_CANARY')
              .writeAsString('NO SDK RUNTIME EXISTS OR MAY RUN');
          final before = await _parentNativeSnapshot(base);
          final request = _parentNativeIntent(
            '${base.path}/source',
            '${base.path}/original',
            '${base.path}/proposed',
            '${base.path}/sdk',
            python,
          );
          late ImportedLinkedDartWorkspaceDirectories current;
          void stopAt(String phase) {
            if (mode == 'Stop $phase' &&
                current.stagingPreflightEnteredForTesting &&
                !triggered) {
              triggered = true;
              current.stop();
            }
          }

          final expiresAfterSettlement = mode == 'deadline after settlement';
          bool? successAtDeadline;
          Duration settlementClock() {
            // An unstarted child also counts as settled. Wait for both facts
            // so the five-second budget expires only on the final check.
            if (!current.stagingPreflightEnteredForTesting ||
                !current.stagingPreflightSettledForTesting) {
              return Duration.zero;
            }
            triggered = true;
            successAtDeadline ??= current.stagingPreflightSucceededForTesting;
            return const Duration(seconds: 5);
          }

          current = ImportedLinkedDartWorkspaceDirectories(
            observerClockForTesting: expiresAfterSettlement
                ? settlementClock
                : null,
            afterDirectoryWitnessForTesting: (path) async {
              createdPaths.add(path);
              if (path.split('/').last.startsWith('stage-parent-') &&
                  mode == 'Stop stage witness') {
                triggered = true;
                current.stop();
              }
            },
            afterMetadataGroupForTesting: () => stopAt('group'),
            afterMetadataFrameForTesting: () {
              stopAt('frame');
              if (mode == 'foreign stage' &&
                  current.stagingPreflightEnteredForTesting &&
                  !triggered) {
                triggered = true;
                File('${current.stagingParentForTesting.path}/foreign-canary')
                    .writeAsStringSync('PRESERVE FOREIGN');
              }
            },
          );
          owner = current;
          if (mode == 'Stop before') {
            current.stop();
            triggered = true;
          }
          final fixedAssets = {
            for (final name in ImportedLinkedDartBootstrapLaunch.names)
              name: await File('tools/$name').readAsString(),
          };
          pending = current.prepareJointParentOnlyForTesting(
            request: request,
            nonce: 'a' * 32,
            assets: fixedAssets,
            budgetMilliseconds: 30000,
          );
          if (mode == 'baseline') {
            await pending;
            await current.stagingPreflightResultForTesting;
          } else if (expiresAfterSettlement) {
            final expired = throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'reason',
                'Observer startup budget expired.',
              ),
            );
            await expectLater(pending, expired);
            await expectLater(
              current.stagingPreflightResultForTesting,
              expired,
            );
          } else {
            await expectLater(
              pending,
              throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
            );
          }
          expect(current.producerNativeEnteredForTesting, false);
          expect(current.outputObserverNativeEnteredForTesting, false);
          if (mode != 'baseline') expect(triggered, true);
          final succeeded = current.stagingPreflightSucceededForTesting;
          final entered =
              mode == 'baseline' ||
              expiresAfterSettlement ||
              mode == 'Stop group' ||
              mode == 'Stop frame' ||
              mode == 'foreign stage';
          expect(current.stagingPreflightEnteredForTesting, entered);
          if (entered) {
            expect(current.stagingPreflightSettledForTesting, true);
          }
          if (mode != 'Stop before') {
            containerPath = current.transport.parent.path;
            expect(current.workspace.parent.path, containerPath);
            expect(
              current.stagingParentForTesting.parent.path,
              current.workspace.path,
            );
            for (final dir in [
              current.transport,
              current.workspace,
              current.stagingParentForTesting,
            ]) {
              expect((await dir.stat()).mode & 0x3f, 0);
            }
          }
          if (mode == 'baseline' || expiresAfterSettlement) {
            expect(await current.stagingParentForTesting.list().isEmpty, true);
            final files = await current.transport
                .list(followLinks: false)
                .toList();
            expect(
              files
                  .map(
                    (f) => f.uri.pathSegments.where((p) => p.isNotEmpty).last,
                  )
                  .toSet(),
              {...fixedAssets.keys, 'request.json'},
            );
            expect(
              await File('${current.transport.path}/request.json')
                  .readAsString(),
              request.requestJson,
            );
            for (final row in fixedAssets.entries) {
              expect(
                await File('${current.transport.path}/${row.key}')
                    .readAsString(),
                row.value,
              );
            }
          }
          if (mode == 'foreign stage') {
            recoveryAttempted = true;
            await expectLater(
              current.recoverEmpty(),
              throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
            );
            expect(current.cleanupConfirmed, false);
            expect(
              await File(
                '${current.stagingParentForTesting.path}/foreign-canary',
              ).readAsString(),
              'PRESERVE FOREIGN',
            );
            preserveForeign = true;
          } else {
            recoveryAttempted = true;
            if (current.transportPopulated) {
              await current.retireTransport();
            }
            await current.recoverEmpty();
            expect(current.cleanupConfirmed, true);
            cleaned = true;
            if (containerPath != null) {
              expect(await Directory(containerPath).exists(), false);
            }
          }
          expect(await _parentNativeSnapshot(base), before);
          if (expiresAfterSettlement) {
            expect(
              successAtDeadline,
              isFalse,
              reason: 'The final clock must not observe premature success.',
            );
          }
          expect(
            succeeded,
            mode == 'baseline',
            reason: 'The settled success flag must agree with the result.',
          );
          completed = true;
          // This is actual owned-fixture observation, not a staging/SDK/CI capability.
          stdout.writeln(
            'Joint parent native case=$mode entered=$entered settled=${current.stagingPreflightSettledForTesting} cleanup=${current.cleanupConfirmed} fixture=${base.path} container=$containerPath foreignPreserved=$preserveForeign',
          );
        } finally {
          if (!completed && !recoveryAttempted && owner != null) {
            try {
              await pending;
            } catch (_) {}
            try {
              recoveryAttempted = true;
              await owner.recoverEmpty();
              cleaned = owner.cleanupConfirmed;
            } catch (_) {}
          }
          if (completed && cleaned && !preserveForeign && fixture != null) {
            await fixture.delete(recursive: true);
          } else if (fixture != null) {
            stdout.writeln(
              'PRESERVED Joint parent diagnostic fixture=${fixture.path} container=$containerPath created=$createdPaths',
            );
          }
        }
      },
      skip:
          !Platform.isMacOS ||
          !const bool.fromEnvironment('ASG_JOINT_PARENT_PREFLIGHT_NATIVE'),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
