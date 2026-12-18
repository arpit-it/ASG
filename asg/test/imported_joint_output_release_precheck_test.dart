// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
// Pure guards plus explicitly opt-in ORIGINAL no-output release handshake.
// SDK canaries are read as inert bytes; no SDKprogram/grant/job/staging action.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/original_dart_staging_request.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';

import 'imported_joint_dart_diagnostics_test.dart' show suppliedRequest;
import 'imported_linked_dart_diagnostics_test.dart' show Fixture;

import 'dart:io';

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
import 'imported_linked_commit_source_wire_test.dart'
    show linkedSourceData, rehashManifest;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_joint_commit_copy_wire_test.dart'
    show jointComparisonForSource, jointCopyReceiptData;
import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckReceiptData;
import 'imported_joint_commit_edit_wire_test.dart' show jointEditReceiptData;
import 'imported_joint_commit_edit_comparison_observation_test.dart'
    as pair_fixture;

void main() {
  final joint = OriginalDartStagingRequest.joint(suppliedRequest());
  test(
    'native signed pipe inode transports losslessly as canonical uint64 text',
    () {
      expect(
        ImportedDartOriginalParentPolicy.pipeInodeForTesting(
          -4290146879485690366,
        ),
        '14156597194223861250',
      );
      expect(
        ImportedDartOriginalParentPolicy.pipeInodeForTesting(-1),
        '18446744073709551615',
      );
      expect(ImportedDartOriginalParentPolicy.pipeInodeForTesting(2), '2');
    },
  );
  test(
    'closed release purpose rejects every other program and execution flag',
    () {
      for (final p in ImportedDartOriginalParentPolicy.programs) {
        void call() =>
            ImportedDartOriginalParentPolicy.requireOutputReleasePurpose(
              request: joint,
              program: p,
              sourceOnly: true,
            );
        if (p == 'jointOutputReleasePrecheck') {
          call();
        } else {
          expect(call, throwsStateError);
        }
      }
      for (var flag = 0; flag < 6; flag++) {
        expect(
          () => ImportedDartOriginalParentPolicy.requireOutputReleasePurpose(
            request: joint,
            program: 'jointOutputReleasePrecheck',
            sourceOnly: flag != 0,
            preparesWorkspace: flag == 1,
            preparesAnalyzerInputs: flag == 2,
            reviewsPublishers: flag == 3,
            handshakesAnalyzer: flag == 4,
            diagnosesSelectedFile: flag == 5,
          ),
          throwsStateError,
        );
      }
    },
  );
  test('both linked domains refuse new release purpose', () {
    for (final support in [false, true]) {
      final f = Fixture(capturedSupport: support);
      final legacy = OriginalDartStagingRequest.linked(
        f.diagnostics(includeCapturedSupport: support),
      );
      expect(
        () => ImportedDartOriginalParentPolicy.requireOutputReleasePurpose(
          request: legacy,
          program: 'jointOutputReleasePrecheck',
          sourceOnly: !support,
        ),
        throwsStateError,
      );
    }
  });
  test('unprepared original cannot mint input seal before native callback', () {
    expect(
      () => ImportedDartOriginalParentPolicy.attemptUnpreparedOutputSeal(joint),
      throwsStateError,
    );
  });
  test(
    'ready and completion are distinct exact-bound frames with no output grant',
    () {
      String frame(bool ready) =>
          ImportedDartOriginalParentPolicy.outputReleaseFrame(
            request: joint,
            context: 'fixed raw context',
            child: 42,
            nonce: 'a' * 32,
            transport: List.filled(9, 1),
            workspace: List.filled(9, 2),
            staging: List.filled(9, 3),
            ready: ready,
          );
      final ready = frame(true), done = frame(false);
      expect(
        () => ImportedDartOriginalParentPolicy.acceptCapturedFrame(
          expected: done,
          actual: ready,
        ),
        throwsFormatException,
      );
      expect(
        ImportedDartOriginalParentPolicy.acceptCapturedFrame(
          expected: ready,
          actual: ready,
        ),
        true,
      );
      final data = jsonDecode(done) as Map<String, dynamic>;
      expect(data['owner_closed'], true);
      expect(data['release_bound'], true);
      expect(data['output_created'], false);
      expect(data['writable_grant'], false);
      for (final key in data.keys) {
        final value = data[key];
        final changed = {
          ...data,
          key: value is bool
              ? !value
              : value is int
              ? value + 1
              : value is List
              ? [...value, 0]
              : '$value-changed',
        };
        expect(
          () => ImportedDartOriginalParentPolicy.acceptCapturedFrame(
            expected: done,
            actual: '${jsonEncode(changed)}\n',
          ),
          throwsFormatException,
          reason: key,
        );
      }
      expect(
        ImportedDartOriginalParentPolicy.acceptCapturedFrame(
          expected: done,
          actual: done,
        ),
        true,
      );
    },
  );
  _registerOutputReleaseNative();
}

void _materializeInertSdk(Directory sdk) {
  Directory('${sdk.path}/bin/snapshots').createSync(recursive: true);
  Directory('${sdk.path}/lib/core').createSync(recursive: true);
  File('${sdk.path}/bin/dartaotruntime')
      .writeAsStringSync('INERT SDK RUNTIME CANARY; NEVER EXECUTED\n');
  File('${sdk.path}/bin/snapshots/analysis_server_aot.dart.snapshot')
      .writeAsBytesSync([...utf8.encode('INERT SNAPSHOT CANARY'), 0, 255]);
  File('${sdk.path}/version').writeAsStringSync('3.12.0\n');
  File('${sdk.path}/lib/core/core.dart')
      .writeAsStringSync('library inert_core;\n');
  File('${sdk.path}/lib/empty.dart').writeAsBytesSync(const <int>[]);
  final permission = Process.runSync('/bin/chmod', [
    '755',
    '${sdk.path}/bin/dartaotruntime',
  ]);
  if (permission.exitCode != 0) {
    throw StateError('Owned inert SDK fixture permissions unavailable.');
  }
}

Digest _capsuleOid(String kind, List<int> bytes) =>
    sha1.convert([...utf8.encode('$kind ${bytes.length}'), 0, ...bytes]);
void _materializeCapsulePair(Directory folder, List<int> selected) {
  Directory('${folder.path}/lib').createSync(recursive: true);
  final run = folder.parent;
  final mode = Process.runSync('/bin/chmod', ['700', run.path]);
  if (mode.exitCode != 0) {
    throw StateError('Owned fixture run permission unavailable.');
  }
  File('${folder.path}/README.md').writeAsStringSync('FIXED COPY README\n');
  File('${folder.path}/lib/main.dart').writeAsBytesSync(selected);
}

Map<String, Object> _capsuleFacts(Directory root) {
  final fingerprint = <int>[...utf8.encode('ASG candidate tree v1'), 0];
  var files = 0, directories = 0, bytes = 0;
  List<int> visit(Directory parent, String prefix) {
    directories++;
    final entries = parent.listSync(
      followLinks: false,
    )..sort((a, b) => a.path.split('/').last.compareTo(b.path.split('/').last));
    final rows = <(String, List<int>)>[];
    for (final entry in entries) {
      final name = entry.path.split('/').last, relative = '$prefix$name';
      if (entry is Directory) {
        fingerprint.addAll([...utf8.encode('D$relative'), 0]);
        final tree = visit(entry, '$relative/');
        rows.add(('$name/', [...utf8.encode('40000 $name'), 0, ...tree]));
      } else if (entry is File) {
        final body = entry.readAsBytesSync();
        files++;
        bytes += body.length;
        fingerprint.addAll([
          ...utf8.encode('F$relative'),
          0,
          ...sha256.convert(body).bytes,
        ]);
        rows.add((
          name,
          [
            ...utf8.encode('100644 $name'),
            0,
            ..._capsuleOid('blob', body).bytes,
          ],
        ));
      } else {
        throw StateError('Fixture symlink unavailable.');
      }
    }
    rows.sort((a, b) => a.$1.compareTo(b.$1));
    return _capsuleOid('tree', [for (final row in rows) ...row.$2]).bytes;
  }

  final tree = visit(root, '');
  return {
    'files': files,
    'directories': directories,
    'bytes': bytes,
    'tree': Digest(tree).toString(),
    'fingerprint': sha256.convert(fingerprint).toString(),
  };
}

ImportedJointDartDiagnosticsRequest _parentNativeIntent(
  String root,
  String original,
  String proposed,
  String sdk,
  String python,
  String mode,
) {
  final sourceIntent = forRoot(root, python, 'a');
  final sourceData = linkedSourceData(sourceIntent);
  final selected = (sourceData['files'] as List).single as Map;
  final selectedBytes = base64Decode(selected['content_base64'] as String);
  final originalFolder = Directory(
    '$original/asg-self-candidate-abcdef12/source-${sourceIntent.commit}',
  );
  _materializeCapsulePair(originalFolder, selectedBytes);
  final originalFacts = _capsuleFacts(originalFolder);
  final manifest = sourceData['manifest'] as List;
  (manifest.first as Map)['git_blob'] = _capsuleOid(
    'blob',
    utf8.encode('FIXED COPY README\n'),
  ).toString();
  sourceData['tree'] = originalFacts['tree'];
  rehashManifest(sourceData);
  final source = ImportedLinkedCommitSourceRecord.capture(
    sourceIntent,
    ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(sourceData),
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
          jsonEncode({...jointCopyReceiptData(copy), ...originalFacts}),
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
  final proposedFolder = Directory(
    '$proposed/asg-self-candidate-1234abcd/source-${edit.commit}',
  );
  _materializeCapsulePair(proposedFolder, utf8.encode(edit.replacement));
  final proposedFacts = _capsuleFacts(proposedFolder);
  final edits = ImportedJointCommitEditRecord.empty(root)
      .begin(edit, at)
      .settle(
        edit,
        ImportedJointCommitEditObservation.fromJson(
          jsonEncode({...jointEditReceiptData(edit), ...proposedFacts}),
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
  // Expected identity independently computed from declared inert fixture bytes.
  final runtime = utf8.encode('INERT SDK RUNTIME CANARY; NEVER EXECUTED\n');
  final analyzer = <int>[...utf8.encode('INERT SNAPSHOT CANARY'), 0, 255];
  final core = utf8.encode('library inert_core;\n');
  final libraryManifest = <int>[
    ...utf8.encode('ASG Dart SDK libraries v1'),
    0,
    ...utf8.encode('Dcore'),
    0,
    ...utf8.encode('Fcore/core.dart'),
    0,
    ...sha256.convert(core).bytes,
    ...utf8.encode('Fempty.dart'),
    0,
    ...sha256.convert(const <int>[]).bytes,
  ];
  final identity = ImportedDartSdkIdentity.create(
    root: sdk,
    version: mode == 'identity version mismatch' ? '3.12.1' : '3.12.0',
    runtimeHash: mode == 'identity runtime mismatch'
        ? '0' * 64
        : sha256.convert(runtime).toString(),
    analyzerHash: mode == 'identity analyzer mismatch'
        ? '0' * 64
        : sha256.convert(analyzer).toString(),
    libraryHash: mode == 'identity library mismatch'
        ? '0' * 64
        : sha256.convert(libraryManifest).toString(),
    libraryFiles: mode == 'identity files mismatch' ? 3 : 2,
    libraryBytes: core.length + (mode == 'identity bytes mismatch' ? 1 : 0),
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

void _registerOutputReleaseNative() {
  for (final mode in [
    'baseline',
    'Stop before',
    'Stop stage witness',
    'Stop group',
    'Stop frame',
    'Stop EOF close',
    'uncertain EOF close',
    'foreign stage',
    'identity runtime mismatch',
    'identity analyzer mismatch',
    'identity library mismatch',
    'identity version mismatch',
    'identity files mismatch',
    'identity bytes mismatch',
  ]) {
    test(
      'Joint original output-release native $mode',
      () async {
        Directory? fixture;
        ImportedLinkedDartWorkspaceDirectories? owner;
        Future<void>? pending;
        var completed = false,
            cleaned = false,
            recoveryAttempted = false,
            preserveForeign = false,
            preserveUnknownClose = false,
            triggered = false;
        String? containerPath;
        final createdPaths = <String>[];
        try {
          final configured =
              Platform.environment['ASG_JOINT_OUTPUT_RELEASE_PYTHON'];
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
          _materializeInertSdk(Directory('${base.path}/sdk'));
          await File('${base.path}/sdk-last-working')
              .writeAsString('SDK BYTES MUST NEVER EXECUTE');
          final request = _parentNativeIntent(
            '${base.path}/source',
            '${base.path}/original',
            '${base.path}/proposed',
            '${base.path}/sdk',
            python,
            mode,
          );
          if (mode.startsWith('identity ')) {
            triggered = true;
          }
          final before = await _parentNativeSnapshot(base);
          late ImportedLinkedDartWorkspaceDirectories current;
          void stopAt(String phase) {
            if (mode == 'Stop $phase' &&
                current.stagingPreflightEnteredForTesting &&
                !triggered) {
              triggered = true;
              current.stop();
            }
          }

          current = ImportedLinkedDartWorkspaceDirectories(
            afterDirectoryWitnessForTesting: (path) async {
              createdPaths.add(path);
              if (path.split('/').last.startsWith('stage-parent-') &&
                  mode == 'Stop stage witness') {
                triggered = true;
                current.stop();
              }
            },
            afterMetadataGroupForTesting: () => stopAt('group'),
            afterJointReleaseCloseForTesting: () {
              if (mode == 'Stop EOF close' || mode == 'uncertain EOF close') {
                triggered = true;
                if (mode == 'Stop EOF close') {
                  current.stop();
                } else {
                  throw StateError('Owned EOF close acknowledgement fault');
                }
              }
            },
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
          pending = current.prepareJointOutputReleaseOnlyForTesting(
            request: request,
            nonce: 'a' * 32,
            assets: fixedAssets,
            budgetMilliseconds: 30000,
          );
          if (mode == 'baseline') {
            await pending;
          } else {
            await expectLater(
              pending,
              throwsA(
                mode.startsWith('identity ')
                    ? anyOf(
                        isA<StateError>(),
                        isA<FileSystemException>(),
                        isA<FormatException>(),
                      )
                    : anyOf(isA<StateError>(), isA<FileSystemException>()),
              ),
            );
          }
          expect(current.producerNativeEnteredForTesting, false);
          expect(current.outputObserverNativeEnteredForTesting, false);
          if (mode != 'baseline') {
            expect(triggered, true);
            expect(current.stagingPreflightSucceededForTesting, false);
          }
          final entered =
              mode == 'baseline' ||
              mode == 'Stop group' ||
              mode == 'Stop frame' ||
              mode == 'Stop EOF close' ||
              mode == 'uncertain EOF close' ||
              mode == 'foreign stage' ||
              mode.startsWith('identity ');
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
          if (mode == 'baseline') {
            expect(current.stagingPreflightSucceededForTesting, true);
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
          if (mode == 'uncertain EOF close') {
            expect(current.jointOutputEOFUncertainForTesting, true);
            recoveryAttempted = true;
            if (current.transportPopulated) {
              await current.retireTransport();
            }
            await expectLater(
              current.recoverEmpty(),
              throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
            );
            expect(current.cleanupConfirmed, false);
            preserveUnknownClose = true;
          } else if (mode == 'foreign stage') {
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
          completed = true;
          // This is actual owned-fixture observation, not a staging/SDK/CI capability.
          stdout.writeln(
            'Joint output-release precheck native case=$mode entered=$entered settled=${current.stagingPreflightSettledForTesting} cleanup=${current.cleanupConfirmed} fixture=${base.path} container=$containerPath foreignPreserved=$preserveForeign unknownClosePreserved=$preserveUnknownClose',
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
          if (completed &&
              cleaned &&
              !preserveForeign &&
              !preserveUnknownClose &&
              fixture != null) {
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
          !const bool.fromEnvironment('ASG_JOINT_OUTPUT_RELEASE_NATIVE'),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
