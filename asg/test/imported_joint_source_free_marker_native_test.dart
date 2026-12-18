// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
// Explicitly opt-in ORIGINAL source-free marker baseline; default SKIP.
// SDK canaries are read as inert bytes; no SDKprogram/grant/job/staging action.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';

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

// Supplied typed parent histories over fixed physically materialized pairs.
// This does NOT prove the earlier copy/edit/compare/UI actions actually ran.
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
        '${info.type}:${info.mode & 0xfff}:${info.modified.toUtc().microsecondsSinceEpoch}:${info.changed.toUtc().microsecondsSinceEpoch}:${type == FileSystemEntityType.file ? '${info.size}:${sha256.convert(await File(item.path).readAsBytes())}' : 'directory'}';
  }
  return result;
}

void main() {
  const finalClockCases = [
    'deadline at retirement',
    'clock rewind at retirement',
    'clock failure at retirement',
    'Stop from final clock',
    'foreign file after ACK at clock',
  ];
  const knownTerminalCases = [
    'baseline',
    ...finalClockCases,
    'Stop settled known',
    'Stop at parent close',
    'foreign file after ACK at parent close',
    'ACK mode fault',
  ];
  for (final mode in [
    ...knownTerminalCases,
    'Stop ready',
    'foreign child ready',
    'EOF close uncertain',
  ]) {
    test(
      'Joint original source-free marker native $mode',
      () async {
        Directory? fixture;
        ImportedLinkedDartWorkspaceDirectories? owner;
        Future<void>? pending;
        var completed = false,
            cleaned = false,
            recoveryAttempted = false,
            triggered = false,
            preserve = false;
        String? containerPath;
        final created = <String>[];
        var ackCalls = 0, parentCloses = 0;
        var childSucceededAtClose = false;
        try {
          final configured = Platform.environment['ASG_JOINT_MARKER_PYTHON'];
          expect(
            configured,
            isNotNull,
            reason: 'Root assigned existing interpreter required',
          );
          final python = await File(configured!).resolveSymbolicLinks();
          final made = await Directory.systemTemp.createTemp(
            'asg-joint-marker-phase-',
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
              .writeAsString('SOURCE README CANARY');
          await File('${base.path}/original/last-working')
              .writeAsBytes([0, 255, 1]);
          await File('${base.path}/proposed/last-working')
              .writeAsString('PRESERVE EARLIER OUTPUT');
          _materializeInertSdk(Directory('${base.path}/sdk'));
          await File('${base.path}/sdk-last-working')
              .writeAsString('SDK BYTES NEVER EXECUTE');
          final request = _parentNativeIntent(
            '${base.path}/source',
            '${base.path}/original',
            '${base.path}/proposed',
            '${base.path}/sdk',
            python,
            'baseline',
          );
          final before = await _parentNativeSnapshot(base);
          final fixedAssets = {
            for (final name in ImportedLinkedDartBootstrapLaunch.names)
              name: await File('tools/$name').readAsString(),
          };
          late ImportedLinkedDartWorkspaceDirectories current;
          final useTestClock = finalClockCases.contains(mode);
          final lateChange = mode.startsWith('foreign file after ACK');
          File? lateFile;
          void addForeignFile() {
            if (lateFile != null) return;
            lateFile =
                File('${current.stagingParentForTesting.path}/late-canary')
                  ..createSync(exclusive: true)
                  ..writeAsStringSync('PRESERVE LATE FILE');
            triggered = true;
          }

          final clockError = StateError('Owned marker clock unavailable.');
          Duration clock() {
            const start = Duration(seconds: 1);
            if (ackCalls == 0) return start;
            triggered = true;
            switch (mode) {
              case 'deadline at retirement':
                // Marker probes keep the original five-second startup cap.
                return start + const Duration(seconds: 5);
              case 'clock rewind at retirement':
                return Duration.zero;
              case 'clock failure at retirement':
                throw clockError;
              case 'foreign file after ACK at clock':
                addForeignFile();
                return start;
              case 'Stop from final clock':
                current.stop();
                return start;
              default:
                throw StateError('Unexpected marker clock case.');
            }
          }

          current = ImportedLinkedDartWorkspaceDirectories(
            observerClockForTesting: useTestClock ? clock : null,
            afterParentCloseForTesting: (_) {
              parentCloses++;
              if (mode == 'foreign file after ACK at parent close') {
                childSucceededAtClose =
                    current.stagingPreflightSettledForTesting &&
                    current.stagingPreflightSucceededForTesting;
                addForeignFile();
              }
              if (mode == 'Stop at parent close') {
                childSucceededAtClose =
                    current.stagingPreflightSettledForTesting &&
                    current.stagingPreflightSucceededForTesting;
                triggered = true;
                current.stop();
              }
            },
            afterDirectoryWitnessForTesting: (path) async {
              created.add(path);
            },
            afterMetadataFrameForTesting: () {
              if (mode == 'Stop ready') {
                triggered = true;
                current.stop();
              }
              if (mode == 'foreign child ready') {
                triggered = true;
                final child = Directory(
                  '${current.stagingParentForTesting.path}/output-probe-${'a' * 32}',
                );
                child.createSync();
                File('${child.path}/foreign-canary')
                    .writeAsStringSync('PRESERVE FOREIGN CHILD');
              }
            },
            afterJointReleaseCloseForTesting: () {
              if (mode == 'EOF close uncertain') {
                triggered = true;
                throw StateError('Owned EOF close acknowledgement fault');
              }
            },
            beforeJointMarkerAckForTesting: () {
              ackCalls++;
              if (mode == 'Stop settled known') {
                triggered = true;
                current.stop();
              }
              if (mode == 'ACK mode fault') {
                triggered = true;
                final changed = Process.runSync('/bin/chmod', [
                  '500',
                  current.stagingParentForTesting.path,
                ]);
                if (changed.exitCode != 0) {
                  throw StateError('Owned marker ACK mode fault unavailable');
                }
              }
            },
          );
          owner = current;
          pending = current.prepareJointSourceFreeMarkerOnlyForTesting(
            request: request,
            nonce: 'a' * 32,
            assets: fixedAssets,
            budgetMilliseconds: 30000,
          );
          final failure = throwsA(switch (mode) {
            'clock failure at retirement' => same(clockError),
            'deadline at retirement' => isA<StateError>().having(
              (e) => e.message,
              'reason',
              'Observer startup budget expired.',
            ),
            'clock rewind at retirement' => isA<StateError>().having(
              (e) => e.message,
              'reason',
              'Observer startup clock changed.',
            ),
            'Stop from final clock' => isA<StateError>(),
            'Stop at parent close' => isA<StateError>().having(
              (e) => e.message,
              'reason',
              'Workspace preparation stopped.',
            ),
            _ => anyOf(
              isA<StateError>(),
              isA<FileSystemException>(),
              isA<FormatException>(),
            ),
          });
          if (mode == 'baseline') {
            await pending;
          } else {
            await expectLater(pending, failure);
            expect(triggered, isTrue);
          }
          containerPath = current.transport.parent.path;
          expect(current.stagingPreflightEnteredForTesting, isTrue);
          expect(current.stagingPreflightSettledForTesting, isTrue);
          expect(
            ackCalls,
            knownTerminalCases.contains(mode) ? 1 : 0,
            reason: 'Known-record test boundary is one-use and never runs for unknown/absent protocol facts',
          );
          expect(
            current.stagingPreflightSucceededForTesting,
            mode == 'baseline',
          );
          // Stop during parent close revokes preparation after child success.
          if (mode == 'baseline' || mode.endsWith('at parent close')) {
            await current.stagingPreflightResultForTesting;
          } else {
            await expectLater(
              current.stagingPreflightResultForTesting,
              failure,
            );
          }
          expect(current.producerNativeEnteredForTesting, isFalse);
          expect(current.outputObserverNativeEnteredForTesting, isFalse);
          expect(current.stagingOutputEnteredForTesting, isFalse);
          expect(current.cleanupConfirmed, isFalse);
          expect(await _parentNativeSnapshot(base), before);
          expect(
            await File('${current.transport.path}/request.json').readAsString(),
            request.requestJson,
          );
          for (final entry in fixedAssets.entries) {
            expect(
              await File('${current.transport.path}/${entry.key}')
                  .readAsString(),
              entry.value,
            );
          }
          recoveryAttempted = true;
          if (lateChange ||
              mode == 'foreign child ready' ||
              mode == 'ACK mode fault' ||
              mode == 'EOF close uncertain') {
            if (mode != 'foreign child ready') {
              await expectLater(
                current.retireTransport(),
                throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
              );
            }
            await expectLater(
              current.recoverEmpty(),
              throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
            );
            expect(current.cleanupConfirmed, isFalse);
            preserve = true;
            if (lateChange) {
              expect(await lateFile!.readAsString(), 'PRESERVE LATE FILE');
              expect(ackCalls, 1);
            }
            if (mode == 'foreign child ready') {
              expect(
                await File(
                  '${current.stagingParentForTesting.path}/output-probe-${'a' * 32}/foreign-canary',
                ).readAsString(),
                'PRESERVE FOREIGN CHILD',
              );
            }
            if (mode == 'ACK mode fault') {
              expect(
                (await current.stagingParentForTesting.stat()).mode & 0x1ff,
                0x140,
              );
            }
            if (mode == 'EOF close uncertain') {
              expect(current.jointOutputEOFUncertainForTesting, isTrue);
            }
            // Empty92, if observed, cannot heal absent exact native ACK/EOF proof.
            expect(current.cleanupConfirmed, isFalse);
          } else {
            expect(
              await current.stagingParentForTesting
                  .list(followLinks: false)
                  .isEmpty,
              isTrue,
            );
            await current.retireTransport();
            await current.recoverEmpty();
            expect(current.cleanupConfirmed, isTrue);
            cleaned = true;
            expect(await Directory(containerPath).exists(), isFalse);
          }
          if (mode.endsWith('at parent close')) {
            expect(childSucceededAtClose, isTrue);
            expect(parentCloses, 1);
            expect(ackCalls, 1);
          }
          if (useTestClock) expect(ackCalls, 1);
          expect(await _parentNativeSnapshot(base), before);
          completed = true;
          stdout.writeln(
            'Joint marker phase=$mode entered=true settled=true cleanup=${current.cleanupConfirmed} fixture=${base.path} container=$containerPath preserved=$preserve',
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
          if (completed && cleaned && !preserve && fixture != null) {
            await fixture.delete(recursive: true);
          } else if (fixture != null) {
            stdout.writeln(
              'PRESERVED Joint marker phase=$mode fixture=${fixture.path} container=$containerPath created=$created cleanup=${owner?.cleanupConfirmed}',
            );
          }
        }
      },
      skip:
          !Platform.isMacOS ||
          !const bool.fromEnvironment('ASG_JOINT_MARKER_NATIVE'),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
