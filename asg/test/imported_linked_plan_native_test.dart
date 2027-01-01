// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/controllers/imported_linked_commit_edit_comparison_controller.dart';
import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_head_index_intent.dart';
import 'package:asg/models/imported_linked_index_intent.dart';
import 'package:asg/models/imported_linked_workfile_intent.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/services/imported_head_index_host_native.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_host_native.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_host_native.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_linked_commit_edit_host_native.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_linked_commit_source_host_native.dart';
import 'package:asg/services/imported_workfile_host_native.dart';
import 'package:asg/services/project_inspector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_context_test.dart' show linkedContext;
import 'imported_linked_plan_save_test.dart'
    show reviewLinkedPlan, settleLinkedCopy, original, replacement;

const _manifest =
    'name: fixture\nenvironment:\n  sdk: ">=3.6.0 <4.0.0"\ndependencies:\n  flutter:\n    sdk: flutter\ndev_dependencies:\n  flutter_test:\n    sdk: flutter\n';
const _titleTest =
    "import 'package:flutter_test/flutter_test.dart';\nimport 'package:fixture/main.dart' as app;\nvoid main(){testWidgets('title',(tester)async{app.main();await tester.pump();expect(find.text('After'),findsOneWidget);});}\n";

// Exercise only the three known fixture files. Flutter writes its own metadata
// in a scratch project, never in the original, baseline or edited copy.
Future<void> _stageTitleFixture(
  Directory scratch,
  String copy, {
  required bool edited,
}) async {
  final expected = {
    'pubspec.yaml': _manifest,
    'test/title_test.dart': _titleTest,
    'lib/main.dart': edited ? replacement : original,
  };
  for (final entry in expected.entries) {
    final bytes = await File('$copy/${entry.key}').readAsBytes();
    expect(bytes, utf8.encode(entry.value), reason: entry.key);
    final file = File('${scratch.path}/${entry.key}');
    if (edited && entry.key != 'lib/main.dart') {
      expect(await file.readAsBytes(), bytes, reason: entry.key);
      continue;
    }
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  }
}

Future<void> _checkTitle(Directory scratch, {required bool edited}) async {
  Future<ProcessResult> flutter(List<String> arguments) => Process.run(
    'flutter',
    ['--no-version-check', ...arguments],
    workingDirectory: scratch.path,
  );
  if (!edited) {
    final setup = await flutter(['pub', 'get', '--offline']);
    expect(setup.exitCode, 0, reason: '${setup.stdout}\n${setup.stderr}');
  }
  final result = await flutter([
    'test',
    '--no-pub',
    '--reporter=expanded',
    '--timeout=30s',
    'test/title_test.dart',
  ]);
  final output = '${result.stdout}\n${result.stderr}';
  expect(result.exitCode, edited ? 0 : 1, reason: output);
  if (edited) {
    expect(output, contains('+1: All tests passed!'));
  } else {
    expect(output, contains('Found 0 widgets with text "After"'));
    expect(output, contains('test/title_test.dart: title'));
  }
}

Future<ImportedLinkedCommitCopyRecord> _createBaseline(
  WidgetTester t,
  ImportedLinkedCommitCopyController owner,
  String destination,
) async {
  final records = owner.store.records;
  final key = ImportedLinkedCommitProposalStore.key(owner.root);
  final saved = records.getString(key);
  final copyKey = ImportedLinkedCommitCopyStore.key(owner.root);
  Future<void> reveal(Finder target) async {
    await t.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.ensureVisible(target);
    await t.pumpAndSettle();
  }

  try {
    expect(owner.canReview, isTrue, reason: owner.error);
    final field = find.byType(TextField);
    await reveal(field);
    await t.enterText(field, destination);
    await t.pump();
    final review = find.text('Review original copy');
    await reveal(review);
    await t.tap(review);
    await settleLinkedCopy(t, owner);
    expect(owner.canPrepare, isTrue, reason: owner.error);
    final request = owner.draft!;
    expect(request.destination, destination);
    expect(request.historyDigest, owner.expectedHistoryDigest);
    for (final decision in ['Cancel', 'Create copy']) {
      final prepare = find.text('Prepare original copy');
      await reveal(prepare);
      await t.tap(prepare);
      await t.pumpAndSettle();
      expect(find.text('Create original commit copy?'), findsOneWidget);
      expect(
        find.text('Destination parent: ${request.destination}'),
        findsOneWidget,
      );
      expect(records.getString(copyKey), isNull);
      await t.tap(find.text(decision));
      await settleLinkedCopy(t, owner);
      expect(records.getString(key), saved);
      if (decision == 'Cancel') {
        expect(owner.canPrepare, true);
        expect(owner.draft, same(request));
        expect(owner.host.lastObservation, isNull);
        expect(records.getString(copyKey), isNull);
        await t.runAsync(() async {
          expect(await Directory(destination).list().isEmpty, isTrue);
        });
      }
    }
    expect(owner.history?.lastPrepared, isNotNull, reason: owner.error);
    final copies = owner.history!;
    expect(copies.attempts.single.request.digest, request.digest);
    expect(records.getString(copyKey), copies.recordJson);
    return copies;
  } finally {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async => await owner.cleanupFuture);
  }
}

void main() {
  const live = bool.fromEnvironment('ASG_REAL_INFERENCE');
  const checkTitle = live || bool.fromEnvironment('ASG_LINKED_FLUTTER_TEST');
  // Keep the opt-in run visible to the serial macOS live test selector.
  const prefix = live ? 'real local Qwen: ' : '';
  testWidgets(
    '${prefix}linked Git source survives approval, copy, recheck, edit and comparison without changing the original',
    (t) async {
      late String root, dest;
      late ProjectInspection inspection;
      late ImportedLinkedCommitContext native;
      await t.runAsync(() async {
        final base = await Directory.systemTemp.createTemp(
          'asg-native-context-',
        );
        addTearDown(() => base.delete(recursive: true));
        final folder = await base.resolveSymbolicLinks();
        final repo = await Directory('$folder/repo').create();
        root = '$folder/linked';
        dest = (await Directory('$folder/destination').create()).path;
        Future<String> git(List<String> args) async {
          final r = await Process.run(
            'git',
            [
              '-c',
              'core.hooksPath=/dev/null',
              '-c',
              'commit.gpgsign=false',
              '-c',
              'user.name=ASG is working',
              '-c',
              'user.email=fixture@example.invalid',
              ...args,
            ],
            workingDirectory: repo.path,
            includeParentEnvironment: false,
            environment: {
              'PATH': Platform.environment['PATH']!,
              'HOME': folder,
              'GIT_CONFIG_NOSYSTEM': '1',
            },
          );
          expect(r.exitCode, 0, reason: r.stderr.toString());
          return r.stdout.toString().trim();
        }

        await git(['init', '-q']);
        await Directory('${repo.path}/lib').create();
        await File('${repo.path}/lib/main.dart').writeAsString(original);
        await File('${repo.path}/pubspec.yaml').writeAsString(_manifest);
        await Directory('${repo.path}/test').create();
        await File('${repo.path}/test/title_test.dart')
            .writeAsString(_titleTest);
        await git(['add', 'lib', 'test', 'pubspec.yaml']);
        await git(['commit', '-qm', 'fixture']);
        await git(['worktree', 'add', '--detach', root, 'HEAD']);
        final common = '${repo.path}/.git';
        final python = await File(
          (await Process.run('which', ['python3'])).stdout.toString().trim(),
        ).resolveSymbolicLinks();
        final inspector = ProjectInspector();
        try {
          inspection = await inspector.inspect(root, python: python);
          expect(inspection.packageName, 'fixture');
        } finally {
          await inspector.dispose();
        }
        final indexRequest = ImportedIndexReadRequest.linked(
          intent: ImportedLinkedIndexIntent(
            root: root,
            metadataRoot: '$common/worktrees/linked',
            python: python,
          ),
          readId: 'a' * 32,
        );
        final indexObservation = await NativeImportedIndexHost().inspect(
          indexRequest,
        );
        final workfileRequest = ImportedWorkfileRequest.linked(
          intent: ImportedLinkedWorkfileIntent(
            indexRequest: indexRequest,
            indexObservation: indexObservation,
            paths: ['lib/main.dart'],
            comparisonId: 'b' * 32,
          ),
        );
        final workfileObservation = await NativeImportedWorkfileHost().inspect(
          workfileRequest,
        );
        final headRequest = ImportedHeadIndexRequest.linked(
          intent: ImportedLinkedHeadIndexIntent(
            workfileRequest: workfileRequest,
            workfileObservation: workfileObservation,
            commonRoot: common,
            readId: 'c' * 32,
          ),
        );
        final headObservation = await NativeImportedHeadIndexHost().inspect(
          headRequest,
        );
        expect(
          headObservation.headOid,
          await git(['rev-parse', 'HEAD']),
          reason: headObservation.reason,
        );
        final sourceRequest = ImportedLinkedCommitSourceIntent(
          headRequest: headRequest,
          headObservation: headObservation,
          commit: headObservation.headOid!,
          paths: ['lib/main.dart'],
          readId: 'd' * 32,
        );
        final observation = await NativeImportedLinkedCommitSourceHost()
            .inspect(sourceRequest);
        native = linkedContext(
          source: ImportedLinkedCommitSourceRecord.capture(
            sourceRequest,
            observation,
          ),
          inspection: inspection,
        );
      });

      final reviewed = await reviewLinkedPlan(
        t,
        inspection,
        source: native,
        live: live,
      );
      final copies = await _createBaseline(t, reviewed.copy, dest);
      // The widget loaded this shared asset on the fake test clock. Reload
      // it on the real clock used by the native recheck and edit below.
      rootBundle.evict('tools/prepare_self_candidate.py');
      await t.runAsync(() async {
        final copy = copies.lastPrepared!.observation!;
        final scratch = await Directory('$dest-check').create();
        await _stageTitleFixture(scratch, copy.copyPath!, edited: false);
        if (checkTitle) await _checkTitle(scratch, edited: false);
        final destination = await Directory('$dest-edited').create();
        final editOwner = ImportedLinkedCommitEditController(
          root: root,
          inspection: inspection,
          expectedCopyDigest: copies.digest,
          store: ImportedLinkedCommitEditStore(await reviewed.reopen()),
          reader: NativeImportedLinkedCommitCopyRecheckHost(),
          host: NativeImportedLinkedCommitEditHost(),
        );
        late ImportedLinkedCommitEditRecord edits;
        try {
          await editOwner.load();
          expect(editOwner.canReview, isTrue, reason: editOwner.error);
          final selection = editOwner.readReview;
          await editOwner.review(
            destination.path,
            readAuthorized: false,
            expectedReview: selection,
          );
          expect(editOwner.draft, isNull);
          await editOwner.review(
            destination.path,
            readAuthorized: true,
            expectedReview: selection,
          );
          expect(editOwner.canPrepare, isTrue, reason: editOwner.error);
          await editOwner.prepare(editOwner.draft!);
          expect(
            editOwner.history?.lastPrepared,
            isNotNull,
            reason: editOwner.error,
          );
          edits = editOwner.history!;
        } finally {
          editOwner.dispose();
          await editOwner.cleanupFuture;
        }
        final edited = edits.lastPrepared!.observation!;
        final edit = edits.lastPrepared!.request;
        final copyKey = ImportedLinkedCommitCopyStore.key(root);
        final editKey = ImportedLinkedCommitEditStore.key(root);
        Future<void> verify(String id, String status) async {
          final viewer = await reviewed.reopen();
          final owner = ImportedLinkedCommitEditComparisonController(
            root: root,
            selectedAttemptId: edit.attemptId,
            expectedEditHistoryDigest: edits.digest,
            store: ImportedLinkedCommitEditComparisonStore(viewer),
            host: NativeImportedLinkedCommitEditComparisonHost(),
            comparisonId: () => id * 32,
          );
          try {
            await owner.load();
            expect(owner.canCompare, isTrue, reason: owner.error);
            expect(owner.result, isNull);
            await owner.compare(owner.request!);
            expect(owner.result?.status.name, status, reason: owner.error);
            expect(owner.cleanupUncertain, isFalse);
            expect(owner.result?.selectedMatches, status == 'matching');
            expect(viewer.getString(copyKey), copies.recordJson);
            expect(viewer.getString(editKey), edits.recordJson);
          } finally {
            owner.dispose();
            await owner.cleanupFuture;
          }
        }

        await _stageTitleFixture(scratch, edited.copyPath!, edited: true);
        if (checkTitle) await _checkTitle(scratch, edited: true);
        await verify('2', 'matching');
        final candidate = File('${edited.copyPath}/lib/main.dart');
        final lastGood = await candidate.readAsBytes();
        expect(await candidate.readAsString(), replacement);
        await candidate.writeAsString('// peer edit');
        await verify('3', 'changed');
        expect(await candidate.readAsString(), '// peer edit');
        await candidate.delete();
        await verify('4', 'changed');
        expect(await candidate.exists(), isFalse);
        await candidate.writeAsBytes(lastGood);
        await verify('5', 'matching');
        expect(
          await File('${edited.copyPath}/lib/main.dart').readAsString(),
          replacement,
        );
        expect(
          await File('${copy.copyPath}/lib/main.dart').readAsString(),
          original,
        );
        expect(await File('$root/lib/main.dart').readAsString(), original);

        expect(
          await File('${edited.copyPath}/test/title_test.dart').readAsBytes(),
          await File('$root/test/title_test.dart').readAsBytes(),
        );
      });
    },
    skip: !Platform.isMacOS,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
