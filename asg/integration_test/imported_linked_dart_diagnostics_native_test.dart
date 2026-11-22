// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_copy_observation.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_observation.dart';
import 'package:asg/models/imported_linked_commit_edit_request.dart';
import 'package:asg/models/imported_linked_commit_edit_observation.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';

import '../test/imported_linked_commit_source_host_test.dart' show forRoot;
import '../test/imported_linked_commit_source_wire_test.dart'
    show linkedSourceData, rehashManifest;
import '../test/imported_linked_commit_context_test.dart'
    show linkedContext, planningInspection;
import '../test/imported_linked_commit_proposal_record_test.dart'
    show linkedPreviewRecord;
import '../test/imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceiptData;
import '../test/imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckReceiptData;
import '../test/imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceiptData;
import '../test/imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt;

const _python =
    '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
const _assets = [
  'imported_linked_dart_diagnostics.py',
  'imported_linked_commit_edit_comparison.py',
  'imported_linked_commit_copy_recheck.py',
  'prepare_self_candidate.py',
];
String _object(String type, List<int> body) => sha1.convert([
  ...utf8.encode('$type ${body.length}\u0000'),
  ...body,
]).toString();
List<int> _oid(String value) => [
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
];
({String tree, String fingerprint, int bytes}) _facts(
  Map<String, List<int>> files,
) {
  final fp = BytesBuilder()..add(utf8.encode('ASG candidate tree v1\u0000'));
  final dirs = {'', 'empty', 'lib'};
  String visit(String prefix) {
    final children = <String>{};
    for (final name in [...dirs.where((d) => d.isNotEmpty), ...files.keys]) {
      if (name.startsWith(prefix)) {
        final rest = name.substring(prefix.length);
        if (rest.isNotEmpty) children.add(rest.split('/').first);
      }
    }
    final names = children.toList()..sort(),
        tree = <({String order, List<int> row})>[];
    for (final name in names) {
      final relative = '$prefix$name';
      if (dirs.contains(relative)) {
        fp.add([...ascii.encode('D$relative'), 0]);
        final oid = visit('$relative/');
        tree.add((
          order: '$name/',
          row: [...ascii.encode('40000 $name'), 0, ..._oid(oid)],
        ));
      } else {
        final body = files[relative]!;
        fp.add([
          ...ascii.encode('F$relative'),
          0,
          ...sha256.convert(body).bytes,
        ]);
        tree.add((
          order: name,
          row: [
            ...ascii.encode('100644 $name'),
            0,
            ..._oid(_object('blob', body)),
          ],
        ));
      }
    }
    tree.sort((a, b) => a.order.compareTo(b.order));
    return _object('tree', [for (final entry in tree) ...entry.row]);
  }

  final tree = visit('');
  return (
    tree: tree,
    fingerprint: sha256.convert(fp.takeBytes()).toString(),
    bytes: files.values.fold(0, (a, b) => a + b.length),
  );
}

/// Owned metadata fixtures only. Parent HEAD/source labels are synthetic typed
/// inputs, not physical repository authentication or installed SDK acceptance.
Future<
  ({
    Directory base,
    Directory sdk,
    ImportedLinkedDartSdkReviewRequest request,
    Map<String, List<int>> before,
    Map<String, List<int>> after,
  })
>
syntheticSdkReviewFixture() async {
  final created = await Directory.systemTemp.createTemp(
        'asg-linked-sdk-native-',
      ),
      base = Directory(await created.resolveSymbolicLinks());
  final root = await Directory('${base.path}/source').create();
  await Directory('${base.path}/common/worktrees/owned')
      .create(recursive: true);
  final before = <String, List<int>>{
    'README.md': [0, 255, 10],
    'lib/main.dart': utf8.encode('\ufeff// café\r\n'),
  };
  final first = _facts(before), intent = forRoot(root.path, _python, 'a');
  final data = linkedSourceData(intent)
    ..['tree'] = first.tree
    ..['manifest_directories'] = 3;
  (data['manifest'] as List).first['git_blob'] = _object(
    'blob',
    before['README.md']!,
  );
  rehashManifest(data);
  final source = ImportedLinkedCommitSourceRecord.capture(
    intent,
    ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(data),
      request: intent,
    ),
  );
  final saved = linkedPreviewRecord(
    context: linkedContext(
      source: source,
      inspection: planningInspection(root: root.path),
    ),
  );
  final original = await Directory('${base.path}/original').create();
  final copy = ImportedLinkedCommitCopyRequest.create(
    saved: saved,
    destination: original.path,
    attemptId: 'a' * 32,
  );
  final copyData = linkedCopyReceiptData(copy)
    ..['fingerprint'] = first.fingerprint
    ..['bytes'] = first.bytes;
  final copied = ImportedLinkedCommitCopyObservation.fromJson(
    jsonEncode(copyData),
    request: copy,
  );
  final at = DateTime.utc(2026, 11, 22),
      copies = ImportedLinkedCommitCopyRecord.empty(root.path)
          .begin(copy, at)
          .settle(copy, copied, at);
  Future<void> materialize(String target, Map<String, List<int>> files) async {
    await Directory('$target/empty').create(recursive: true);
    await Directory('$target/lib').create();
    for (final entry in files.entries) {
      await File('$target/${entry.key}').writeAsBytes(entry.value);
    }
    final mode = await Process.run('/bin/chmod', [
      '0700',
      Directory(target).parent.path,
    ]);
    expect(mode.exitCode, 0);
  }

  await materialize(copied.copyPath!, before);
  final recheck = ImportedLinkedCommitCopyRecheckRequest.create(
    history: copies,
    python: _python,
    recheckId: 'b' * 32,
  );
  final rechecked = ImportedLinkedCommitCopyRecheckObservation.fromJson(
    jsonEncode(linkedRecheckReceiptData(recheck)),
    request: recheck,
  );
  final proposed = await Directory('${base.path}/proposed').create();
  final edit = ImportedLinkedCommitEditRequest.create(
    copyHistory: copies,
    saved: saved,
    currentPlan: saved.plan,
    reviewed: recheck,
    observation: rechecked,
    python: _python,
    destination: proposed.path,
    attemptId: 'c' * 32,
  );
  final after = <String, List<int>>{
        ...before,
        'lib/main.dart': utf8.encode(edit.replacement),
      },
      second = _facts(after);
  final editData = linkedEditReceiptData(edit)
    ..['fingerprint'] = second.fingerprint
    ..['tree'] = second.tree;
  final edited = ImportedLinkedCommitEditObservation.fromJson(
    jsonEncode(editData),
    request: edit,
  );
  await materialize(edited.copyPath!, after);
  final edits = ImportedLinkedCommitEditRecord.empty(root.path)
      .begin(edit, at)
      .settle(edit, edited, at);
  final compared = ImportedLinkedCommitEditComparisonRequest.create(
    copyHistory: copies,
    editHistory: edits,
    selectedAttemptId: edit.attemptId,
    python: _python,
    comparisonId: 'd' * 32,
  );
  final comparison = ImportedLinkedCommitEditComparisonObservation.fromJson(
    jsonEncode(receipt(compared)),
    request: compared,
  );
  final sdk = await Directory('${base.path}/installed/dart-sdk')
      .create(recursive: true);
  await Directory('${sdk.path}/bin/snapshots').create(recursive: true);
  await Directory('${sdk.path}/lib').create();
  await File('${sdk.path}/version').writeAsString('3.10.0\n');
  await File('${sdk.path}/bin/dartaotruntime')
      .writeAsString('Owned metadata fixture; never execute.\n');
  final mode = await Process.run('/bin/chmod', [
    '0700',
    '${sdk.path}/bin/dartaotruntime',
  ]);
  expect(mode.exitCode, 0);
  await File('${sdk.path}/bin/snapshots/analysis_server_aot.dart.snapshot')
      .writeAsString('Owned synthetic snapshot, not executable.\n');
  await File('${sdk.path}/lib/core.dart')
      .writeAsString('library owned_fixture;\n');
  final request = ImportedLinkedDartSdkReviewRequest.create(
    copyHistory: copies,
    editHistory: edits,
    compared: compared,
    observation: comparison,
    python: _python,
    sdkRoot: sdk.path,
    reviewId: 'e' * 32,
  );
  return (base: base, sdk: sdk, request: request, before: before, after: after);
}

class _SnapshotMutationProcess implements Process {
  _SnapshotMutationProcess(this.source, this.transport);
  final Process source;
  final File transport;
  bool changed = false;
  @override
  int get pid => source.pid;
  @override
  Future<int> get exitCode => source.exitCode;
  @override
  IOSink get stdin => source.stdin;
  @override
  Stream<List<int>> get stderr => source.stderr;
  @override
  Stream<List<int>> get stdout => source.stdout.map((chunk) {
    if (!changed) {
      changed = true;
      transport.writeAsStringSync('changed AFTER original snapshot result');
    }
    return chunk;
  });
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      source.kill(signal);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'actual fixed four-asset metadata helper joins synthetic copies and SDK without running SDK code',
    () async {
      final f = await syntheticSdkReviewFixture(), temps = <Directory>[];
      var starts = 0;
      final host = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () async {
          return {
            for (final n in _assets) n: await File('tools/$n').readAsString(),
          };
        },
        createTemp: () async {
          final parent = await Directory('${f.base.path}/sessions').create();
          final temp = await parent.createTemp('owned-');
          temps.add(temp);
          return temp;
        },
        startProcess:
            (
              executable,
              args, {
              required workingDirectory,
              required runInShell,
              required includeParentEnvironment,
              required environment,
            }) async {
              starts++;
              expect(executable, _python);
              expect(executable.startsWith(f.sdk.path), false);
              expect(runInShell, false);
              expect(includeParentEnvironment, false);
              expect(environment, isEmpty);
              expect(args.take(4), ['-I', '-S', '-B', '-c']);
              final launch = jsonDecode(args[5]) as Map<String, dynamic>;
              expect(launch['root'], workingDirectory);
              expect(launch['nonce'], args[6]);
              expect(launch['request_sha256'], args[7]);
              expect(
                await File(
                  '$workingDirectory/imported_linked_dart_sdk_review_entry.py',
                ).exists(),
                false,
              );
              return Process.start(
                executable,
                args,
                workingDirectory: workingDirectory,
                runInShell: runInShell,
                includeParentEnvironment: includeParentEnvironment,
                environment: environment,
              );
            },
      );
      try {
        expect(host.analysisSupported, false);
        final o = await host.reviewSdk(f.request);
        expect(o.reviewed, true);
        expect(o.sdk!.root, f.sdk.path);
        expect(o.sdk!.libraryFiles, 1);
        expect(
          o.sdk!.libraryBytes,
          utf8.encode('library owned_fixture;\n').length,
        );
        expect(
          o.sdk!.runtimeHash,
          sha256
              .convert(utf8.encode('Owned metadata fixture; never execute.\n'))
              .toString(),
        );
        expect(o.descriptorPeak, inInclusiveRange(16, 128));
        final fixedBytes =
            (await Future.wait(
              _assets.map((name) => File('tools/$name').length()),
            )).fold<int>(0, (sum, size) => sum + size) +
            utf8.encode(f.request.requestJson).length +
            1;
        // Adoption validation + two GLOBAL fences all charge the same budget.
        expect(o.readBytes!, greaterThanOrEqualTo(3 * fixedBytes));
        expect(host.cleanupConfirmed, true);
        expect(temps.single.existsSync(), false);
        final c = f.request.comparison;
        for (final side in [
          (c.originalCopy, f.before),
          (c.proposedCopy, f.after),
        ]) {
          for (final entry in side.$2.entries) {
            expect(
              await File('${side.$1}/${entry.key}').readAsBytes(),
              entry.value,
            );
          }
          expect(await Directory('${side.$1}/empty').exists(), true);
        }
        await File('${c.proposedCopy}/lib/main.dart')
            .writeAsString('changed after confirmed review');
        final changed = await host.reviewSdk(f.request);
        expect(changed.reviewed, false);
        expect(changed.reason, 'input_changed');
        expect(changed.sdk, isNull);
        expect(host.cleanupConfirmed, true);
        expect(starts, 2);
        final evidence = File(
          '/tmp/asg404-linked-sdk-native-${DateTime.now().microsecondsSinceEpoch}-receipt.json',
        );
        await evidence.writeAsString(
          jsonEncode({
            'sdk_review_request': f.request.requestJson,
            'sdk_review_receipt': o.recordJson,
            'changed_copy_refusal': changed.recordJson,
            'worker_starts': starts,
            'sdk_execution': false,
            'analysis_execution': false,
            'fixture_parent_labels': 'synthetic; not repository authentication',
          }),
        );
        stdout.writeln(
          'OWNED_SDK_REVIEW ${jsonEncode({'receipt': evidence.path, 'descriptor_peak': o.descriptorPeak, 'read_bytes': o.readBytes, 'metadata_bytes': o.metadataBytes})}',
        );
        expect(temps.every((d) => !d.existsSync()), true);
        final diagnostic = ImportedLinkedDartDiagnosticsRequest.create(
          copyHistory: c.copyHistory,
          editHistory: c.editHistory,
          compared: c,
          observation: f.request.comparisonObservation,
          python: _python,
          sdkReviewRequest: f.request,
          sdkReviewObservation: o,
          runId: 'f' * 32,
        );
        await expectLater(host.diagnose(diagnostic), throwsStateError);
        expect(starts, 2);
      } finally {
        await host.dispose();
        await f.base.delete(recursive: true);
      }
    },
    skip: !Platform.isMacOS || !File(_python).existsSync(),
    timeout: const Timeout(Duration(minutes: 2)),
  );
  for (final mode in ['canonical', 'alias', 'actual-os']) {
    test(
      'actual SDK metadata worker uses owned default scratch with $mode prefix',
      () async {
        final f = await syntheticSdkReviewFixture();
        final actual = Directory.systemTemp.path;
        final parent = await Directory('${f.base.path}/default-scratch')
            .create();
        final alias = await Link('${f.base.path}/default-scratch-alias')
            .create(parent.path);
        final prefix = mode == 'canonical'
            ? parent.path
            : mode == 'alias'
            ? alias.path
            : actual;
        final scratch = <String>[];
        final sdkBefore = <String, List<int>>{
          for (final name in [
            'version',
            'bin/dartaotruntime',
            'bin/snapshots/analysis_server_aot.dart.snapshot',
            'lib/core.dart',
          ])
            name: await File('${f.sdk.path}/$name').readAsBytes(),
        };
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async => {
            for (final name in _assets)
              name: await File('tools/$name').readAsString(),
          },
          startProcess:
              (
                executable,
                arguments, {
                required workingDirectory,
                required runInShell,
                required includeParentEnvironment,
                required environment,
              }) {
                expect(executable, _python);
                expect(executable.startsWith(f.sdk.path), false);
                scratch.add(workingDirectory);
                return Process.start(
                  executable,
                  arguments,
                  workingDirectory: workingDirectory,
                  runInShell: runInShell,
                  includeParentEnvironment: includeParentEnvironment,
                  environment: environment,
                );
              },
        );
        try {
          final value = await IOOverrides.runZoned(
            () => host.reviewSdk(f.request),
            getSystemTempDirectory: () => Directory(prefix),
          );
          expect(value.reviewed, true);
          expect(value.authorizesExecution, false);
          expect(host.cleanupConfirmed, true);
          expect(scratch, hasLength(1));
          expect(await Directory(scratch.single).exists(), false);
          for (final entry in sdkBefore.entries) {
            expect(
              await File('${f.sdk.path}/${entry.key}').readAsBytes(),
              entry.value,
            );
          }
          final c = f.request.comparison;
          for (final entry in f.before.entries) {
            expect(
              await File('${c.originalCopy}/${entry.key}').readAsBytes(),
              entry.value,
            );
          }
          for (final entry in f.after.entries) {
            expect(
              await File('${c.proposedCopy}/${entry.key}').readAsBytes(),
              entry.value,
            );
          }
          expect(await Directory('${c.originalCopy}/empty').exists(), true);
          expect(await Directory('${c.proposedCopy}/empty').exists(), true);
        } finally {
          await host.dispose();
          await f.base.delete(recursive: true);
        }
      },
      skip: !Platform.isMacOS || !File(_python).existsSync(),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
  for (final name in [
    'request.json',
    'imported_linked_commit_edit_comparison.py',
  ]) {
    test(
      'actual snapshot SDK success cannot admit changed postcapture $name',
      () async {
        final f = await syntheticSdkReviewFixture();
        Directory? scratch;
        _SnapshotMutationProcess? worker;
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async => {
            for (final n in _assets) n: await File('tools/$n').readAsString(),
          },
          createTemp: () async {
            final parent = await Directory('${f.base.path}/postcapture')
                .create();
            scratch = await parent.createTemp('owned-');
            return scratch!;
          },
          startProcess:
              (
                executable,
                arguments, {
                required workingDirectory,
                required runInShell,
                required includeParentEnvironment,
                required environment,
              }) async {
                expect(arguments.take(4), ['-I', '-S', '-B', '-c']);
                final actual = await Process.start(
                  executable,
                  arguments,
                  workingDirectory: workingDirectory,
                  runInShell: runInShell,
                  includeParentEnvironment: includeParentEnvironment,
                  environment: environment,
                );
                return worker = _SnapshotMutationProcess(
                  actual,
                  File('$workingDirectory/$name'),
                );
              },
        );
        try {
          await expectLater(host.reviewSdk(f.request), throwsStateError);
          expect(worker!.changed, true);
          expect(host.lastObservation!.reviewed, true);
          expect(host.cleanupConfirmed, false);
          expect(host.analysisSupported, false);
          expect(
            await File('${scratch!.path}/$name').readAsString(),
            'changed AFTER original snapshot result',
          );
          await expectLater(host.recover(), throwsStateError);
        } finally {
          try {
            await expectLater(host.dispose(), throwsStateError);
          } finally {
            await f.base.delete(recursive: true);
          }
        }
      },
      skip: !Platform.isMacOS || !File(_python).existsSync(),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
  for (final action in [
    'stop-late-start',
    'dispose-late-start',
    'foreign-marker',
  ]) {
    test(
      'actual fixed bootstrap lifecycle $action',
      () async {
        final f = await syntheticSdkReviewFixture();
        final started = Completer<void>(), release = Completer<void>();
        Directory? scratch;
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async => {
            for (final n in _assets) n: await File('tools/$n').readAsString(),
          },
          createTemp: () async {
            final parent = await Directory('${f.base.path}/lifecycle').create();
            return scratch = await parent.createTemp('owned-');
          },
          startProcess:
              (
                executable,
                arguments, {
                required workingDirectory,
                required runInShell,
                required includeParentEnvironment,
                required environment,
              }) async {
                if (action == 'foreign-marker') {
                  await File('$workingDirectory/sdk-session')
                      .writeAsString('FOREIGN PRESERVED');
                }
                final process = await Process.start(
                  executable,
                  arguments,
                  workingDirectory: workingDirectory,
                  runInShell: runInShell,
                  includeParentEnvironment: includeParentEnvironment,
                  environment: environment,
                );
                started.complete();
                if (action != 'foreign-marker') await release.future;
                return process;
              },
        );
        try {
          final result = expectLater(
            host.reviewSdk(f.request),
            throwsStateError,
          );
          await started.future;
          if (action != 'foreign-marker') {
            final stopping = action == 'stop-late-start'
                ? host.cancel()
                : host.dispose();
            release.complete();
            try {
              await stopping;
            } on StateError {
              expect(host.cleanupConfirmed, false);
            }
          }
          await result;
          expect(host.analysisSupported, false);
          if (action == 'foreign-marker') {
            expect(host.cleanupConfirmed, false);
            expect(
              await File('${scratch!.path}/sdk-session').readAsString(),
              'FOREIGN PRESERVED',
            );
          } else {
            if (!host.cleanupConfirmed) await host.recover();
            expect(host.cleanupConfirmed, true);
            expect(await scratch!.exists(), false);
          }
        } finally {
          try {
            if (action == 'foreign-marker') {
              await expectLater(host.dispose(), throwsStateError);
            } else {
              await host.dispose();
            }
          } finally {
            await f.base.delete(recursive: true);
          }
        }
      },
      skip: !Platform.isMacOS || !File(_python).existsSync(),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
