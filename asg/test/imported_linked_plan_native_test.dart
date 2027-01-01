// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/controllers/imported_advisory_history_controller.dart';
import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/controllers/imported_linked_commit_edit_comparison_controller.dart';
import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/models/imported_linked_head_index_intent.dart';
import 'package:asg/models/imported_linked_index_intent.dart';
import 'package:asg/models/imported_linked_workfile_intent.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/saved_diagnostics_advisory_context.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/imported_head_index_host_native.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_host_native.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_linked_commit_source_host_native.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_factory.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_workfile_host_native.dart';
import 'package:asg/services/project_inspector.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:asg/views/imported_linked_commit_edit_comparison_screen.dart';
import 'package:asg/views/imported_linked_commit_edit_screen.dart';
import 'package:asg/views/imported_linked_dart_diagnostics_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_context_test.dart' show linkedContext;
import 'initial_request_live_readiness.dart';
import 'live_model_config.dart' show liveModelId;
import 'imported_linked_plan_save_test.dart'
    show reviewLinkedPlan, settleLinkedCopy, original, replacement;

const _manifest =
    'name: fixture\nenvironment:\n  sdk: ">=3.6.0 <4.0.0"\ndependencies:\n  flutter:\n    sdk: flutter\ndev_dependencies:\n  flutter_test:\n    sdk: flutter\n';
const _titleTest =
    "import 'package:flutter_test/flutter_test.dart';\nimport 'package:fixture/main.dart' as app;\nvoid main(){testWidgets('title',(tester)async{app.main();await tester.pump();expect(find.text('After'),findsOneWidget);});}\n";
const _baselineFiles = {
  'pubspec.yaml': _manifest,
  'test/title_test.dart': _titleTest,
  'lib/main.dart': original,
};

// The linked checkout has its own index. Stage just the first local change,
// leaving a different version on disk and a file Git has never tracked.
class _LinkedCheckout {
  _LinkedCheckout(this.root, this.git, {required this.dirty});

  final String root;
  final Future<String> Function(List<String>) git;
  final bool dirty;
  static const _staged = '$original// staged local change\n';
  static const _working = '$_staged// additional unstaged edit\n';
  static const _sentinel = 'private-note.txt';
  static const _note = 'Untracked work stays in this checkout.\n';
  String get mainText => dirty ? _working : original;
  late final String head, stagedOid, workingOid;
  late final File _index;
  late final List<int> _indexBytes;

  Future<void> prepare(String metadata) async {
    head = (await git(['rev-parse', 'HEAD'])).trim();
    final source = File('$root/lib/main.dart');
    if (dirty) {
      await source.writeAsString(_staged);
      await git(['add', '--', 'lib/main.dart']);
    }
    stagedOid = (await git(['hash-object', 'lib/main.dart'])).trim();
    if (dirty) {
      await source.writeAsString(_working);
      await File('$root/$_sentinel').writeAsString(_note);
    }
    workingOid = (await git(['hash-object', 'lib/main.dart'])).trim();
    expect(workingOid == stagedOid, !dirty);
    _index = File('$metadata/index');
    _indexBytes = await _index.readAsBytes();
    await verify();
  }

  Future<void> verify({List<String> outputs = const []}) async {
    expect(await _index.readAsBytes(), _indexBytes);
    expect((await git(['rev-parse', 'HEAD'])).trim(), head);
    expect((await git(['rev-parse', ':lib/main.dart'])).trim(), stagedOid);
    expect(
      await git(['cat-file', 'blob', stagedOid]),
      dirty ? _staged : original,
    );
    expect(
      await File('$root/lib/main.dart').readAsBytes(),
      utf8.encode(mainText),
    );
    if (!dirty) return;
    expect(
      (await git(['ls-files', '--others', '--', _sentinel])).trim(),
      _sentinel,
    );
    expect(await File('$root/$_sentinel').readAsBytes(), utf8.encode(_note));
    for (final path in outputs) {
      expect(
        await FileSystemEntity.type('$path/$_sentinel', followLinks: false),
        FileSystemEntityType.notFound,
      );
    }
  }
}

enum _TitleStage { original, edited, recovered }

// Exercise only the three known fixture files. Flutter writes its own metadata
// in a scratch project, never in the original, baseline or edited copy.
Future<void> _stageTitleFixture(
  Directory scratch,
  String copy, {
  required _TitleStage stage,
  required bool checkTitle,
}) async {
  final edited = stage != _TitleStage.original;
  for (final entry in _baselineFiles.entries) {
    final bytes = await File('$copy/${entry.key}').readAsBytes();
    final expected = edited && entry.key == 'lib/main.dart'
        ? replacement
        : entry.value;
    expect(bytes, utf8.encode(expected), reason: entry.key);
    final file = File('${scratch.path}/${entry.key}');
    if (stage == _TitleStage.edited && entry.key != 'lib/main.dart') {
      expect(await file.readAsBytes(), bytes, reason: entry.key);
      continue;
    }
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  }
  if (!checkTitle) return;

  Future<ProcessResult> flutter(List<String> arguments) => Process.run(
    'flutter',
    ['--no-version-check', ...arguments],
    workingDirectory: scratch.path,
  );
  if (stage != _TitleStage.edited) {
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

Future<void> _reveal(WidgetTester t, Finder target) async {
  await t.scrollUntilVisible(
    target,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await t.ensureVisible(target);
  await t.pumpAndSettle();
}

Future<void> _settleReview(
  WidgetTester t,
  bool Function() busy, {
  int maxTicks = 1000,
}) async {
  await t.pump();
  for (int i = 0; i < maxTicks && busy(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(busy(), false);
  await t.pumpAndSettle();
}

Future<void> _compareCopies(
  WidgetTester t,
  ImportedLinkedCommitEditComparisonController owner,
  ImportedLinkedCommitCopyRecord copies,
  ImportedLinkedCommitEditRecord edits,
) async {
  await _settleReview(t, () => owner.busy);
  expect(owner.canCompare, isTrue, reason: owner.error);
  final selected = owner.request!;
  expect(selected.copyHistoryDigest, copies.digest);
  expect(selected.editHistoryDigest, edits.digest);
  expect(selected.editAttemptId, edits.lastPrepared!.request.attemptId);
  expect(selected.originalCopy, copies.lastPrepared!.observation!.copyPath);
  expect(selected.proposedCopy, edits.lastPrepared!.observation!.copyPath);
  final records = owner.store.records;
  final compare = find.text('Compare current copies');
  final sdk = find.widgetWithText(OutlinedButton, 'Review linked SDK read');
  for (final decision in ['Cancel', 'Allow one comparison read']) {
    await _reveal(t, compare);
    expect(t.widget<OutlinedButton>(sdk).onPressed, isNull);
    expect(owner.lastObserved, isNull);
    await t.tap(compare);
    await t.pumpAndSettle();
    expect(find.text('Read both complete saved copies?'), findsOneWidget);
    expect(owner.request, same(selected));
    await t.tap(find.text(decision));
    await _settleReview(t, () => owner.busy);
    expect(
      records.getString(ImportedLinkedCommitCopyStore.key(owner.root)),
      copies.recordJson,
    );
    expect(
      records.getString(ImportedLinkedCommitEditStore.key(owner.root)),
      edits.recordJson,
    );
    if (decision == 'Cancel') {
      expect(owner.canCompare, isTrue);
      expect(owner.result, isNull);
      expect(owner.lastObserved, isNull);
    }
  }
  expect(owner.resultCurrent, isTrue, reason: owner.error);
  expect(owner.result?.status.name, 'matching');
  expect(owner.result?.selectedMatches, isTrue);
  expect(owner.cleanupUncertain, isFalse);
  expect(t.widget<OutlinedButton>(sdk).onPressed, isNotNull);
}

Future<String?> _reviewSdkRead(
  WidgetTester t,
  ImportedLinkedDartDiagnosticsController owner,
  ImportedLinkedCommitEditComparisonController comparison,
) async {
  await _settleReview(t, () => owner.busy);
  expect(owner.compared, same(comparison.request));
  expect(owner.observation, same(comparison.result));
  expect(owner.canPrepareSdkReview, isTrue, reason: owner.error);
  expect(owner.preparedSdkRequest, isNull);
  expect(owner.sdkReview, isNull);
  expect(owner.result, isNull);
  expect(owner.savedObservation, isNull);

  final installed = Platform.environment['ASG_PUBLISHER_SDK'];
  // Without an explicitly supplied SDK, exercise only the consent dialog.
  final folder = installed ?? '/unread/dart-sdk';
  final field = find.byType(TextField);
  await _reveal(t, field);
  await t.enterText(field, folder);
  await t.pump();
  String? cancelled;
  for (final decision in [
    'Cancel',
    if (installed != null) 'Allow one SDK review read',
  ]) {
    final review = find.text('Review SDK read scope');
    await _reveal(t, review);
    await t.tap(review);
    await _settleReview(t, () => owner.busy);
    expect(
      find.text('Read SDK identity and both saved copies?'),
      findsOneWidget,
    );
    final request = owner.preparedSdkRequest!;
    expect(request.reviewId, isNot(cancelled));
    expect(request.comparison.digest, owner.compared.digest);
    expect(
      request.comparisonObservation.recordJson,
      owner.observation.recordJson,
    );
    expect(find.text('SDK folder: $folder'), findsOneWidget);
    expect(
      find.text('Original copy: ${owner.compared.originalCopy}'),
      findsOneWidget,
    );
    expect(
      find.text('Proposed copy: ${owner.compared.proposedCopy}'),
      findsOneWidget,
    );
    expect(find.text('SDK review SHA-256: ${request.digest}'), findsOneWidget);
    expect(owner.lastSdkReview, isNull);
    await t.tap(find.text(decision));
    await _settleReview(t, () => owner.busy, maxTicks: 9500);
    expect(owner.preparedSdkRequest, isNull);
    expect(owner.cleanupUncertain, isFalse);
    if (decision == 'Cancel') {
      cancelled = request.reviewId;
      expect(owner.sdkReview, isNull);
      expect(owner.canDiagnose, isFalse);
      continue;
    }
    expect(owner.sdkReviewCurrent, isTrue, reason: owner.error);
    expect(owner.sdkReview!.requestDigest, request.digest);
    expect(owner.sdkReview!.sdk!.root, installed);
    expect(owner.canDiagnose, isTrue, reason: owner.error);
  }
  expect(owner.result, isNull);
  expect(owner.savedObservation, isNull);
  if (installed == null) return null;
  return _analyzeAndSave(t, owner);
}

Future<String> _analyzeAndSave(
  WidgetTester t,
  ImportedLinkedDartDiagnosticsController owner,
) async {
  final selected = owner.diagnosticRequest!;
  expect(selected.replacement, replacement);
  expect(selected.supportManifest, isNull);
  final records = owner.store.records;
  final key = SavedLinkedDartObservationStore.key(owner.compared.root);
  for (final decision in ['Cancel', 'Allow one isolated analysis']) {
    final analyze = find.text('Review isolated analysis scope');
    await _reveal(t, analyze);
    await t.tap(analyze);
    await t.pumpAndSettle();
    expect(
      find.text('Run isolated selected-file diagnostics?'),
      findsOneWidget,
    );
    expect(
      find.text('Diagnostic request SHA-256: ${selected.digest}'),
      findsOneWidget,
    );
    expect(find.text(replacement), findsOneWidget);
    expect(owner.diagnosticRequest, same(selected));
    expect(owner.lastObserved, isNull);
    expect(owner.result, isNull);
    expect(records.getString(key), isNull);
    await t.tap(find.text(decision));
    await _settleReview(t, () => owner.busy, maxTicks: 11500);
    expect(owner.savedObservation, isNull);
    expect(records.getString(key), isNull);
    if (decision == 'Cancel') {
      expect(owner.diagnosticRequest, same(selected));
      expect(owner.canDiagnose, isTrue);
      expect(owner.result, isNull);
      expect(owner.lastObserved, isNull);
    }
  }
  expect(owner.resultCurrent, isTrue, reason: owner.error);
  expect(owner.diagnosticRequest, isNull);
  expect(owner.canDiagnose, isFalse);
  expect(owner.cleanupUncertain, isFalse);
  final result = owner.result!;
  expect(result.requestDigest, selected.digest);
  // The isolated file has no Flutter package configuration.
  expect(result.status, ImportedLinkedDartDiagnosticsStatus.incomplete);
  expect(result.diagnostics.map((d) => d.code), contains('uri_does_not_exist'));
  expect(result.authorizesExecution, isFalse);
  expect(result.verifiesProject, isFalse);

  for (final decision in ['Cancel', 'Save observation locally']) {
    expect(owner.canPrepareSave, isTrue, reason: owner.saveError);
    final save = find.text('Review observation save');
    await _reveal(t, save);
    await t.tap(save);
    await _settleReview(t, () => owner.busy);
    expect(find.text('Save historical observation?'), findsOneWidget);
    expect(find.text('Observed result: incomplete'), findsOneWidget);
    expect(
      find.text('Observation request SHA-256: ${selected.digest}'),
      findsOneWidget,
    );
    expect(find.text(replacement), findsOneWidget);
    expect(owner.savedObservation, isNull);
    expect(records.getString(key), isNull);
    await t.tap(find.text(decision));
    await _settleReview(t, () => owner.busy);
    expect(owner.result, same(result));
    if (decision == 'Cancel') {
      expect(owner.savedObservation, isNull);
      expect(records.getString(key), isNull);
    }
  }
  expect(owner.savedObservation, isNotNull, reason: owner.saveError);
  final saved = owner.savedObservation!;
  expect(saved.observation.recordJson, result.recordJson);
  expect(saved.request.replacement, replacement);
  expect(records.getString(key), saved.recordJson);
  await _openSavedAdvice(t, owner);
  expect(records.getString(key), saved.recordJson);
  return saved.recordJson;
}

Future<void> _openSavedAdvice(
  WidgetTester t,
  ImportedLinkedDartDiagnosticsController owner,
) async {
  final saved = owner.savedObservation!;
  final records = owner.store.records;
  final answerKey = ImportedAdvisoryStore.key(saved.root);
  final prior = records.getString(answerKey);
  final ask = find.text('Ask about saved observation');
  await _reveal(t, ask);
  await t.tap(ask);
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
  expect(find.byType(ImportedAdvisoryScreen), findsOneWidget);
  final advisory = t
      .widget<ImportedAdvisoryScreen>(find.byType(ImportedAdvisoryScreen))
      .controller;
  await _settleReview(t, () => advisory.busy);
  expect(advisory.canAsk, isTrue, reason: advisory.error);
  final context = advisory.context as SavedDiagnosticsAdvisoryContext;
  expect(context.saved.recordJson, saved.recordJson);
  expect(context.sourceVerified, isFalse);
  final digest = find.text('Observation SHA-256: ${context.observationDigest}');
  await _reveal(t, digest);
  expect(digest, findsOneWidget);
  final status = find.text('Observed result: incomplete');
  await _reveal(t, status);
  expect(status, findsOneWidget);
  expect(find.byType(AlertDialog), findsNothing);
  expect(advisory.draft, isEmpty);
  expect(advisory.unsaved, isNull);
  await t.pageBack();
  await t.pumpAndSettle();
  expect(advisory.isDisposed, isTrue);
  expect(records.getString(answerKey), prior);
}

Future<void> _reviewSavedDraft(
  ImportedAdvisoryController advisory,
  String previousPlan,
) async {
  final records = advisory.store.records;
  final key = ImportedPlanStore.key(advisory.inspection.root);
  final context = advisory.context as SavedDiagnosticsAdvisoryContext;
  expect(advisory.canReviewDraft, isTrue);
  final draft = AdvisoryPlanDraftController.fromAdvisory(advisory);
  try {
    await draft.prepare();
    expect(draft.error, isNull);
    final reviewed = draft.selection!;
    expect(reviewed.source.digest, context.base.digest);
    expect(reviewed.previous!.approved, isTrue);
    expect(reviewed.previousPlanRaw, previousPlan);
    expect(reviewed.answerRaw, advisory.saved!.encode());
    expect(reviewed.text, endsWith(advisory.saved!.answer));
    await draft.save(consent: false);
    expect(draft.selection, isNull);
    await draft.save(consent: true);
    expect(draft.saved, isNull);
    expect(records.getString(key), previousPlan);

    // A cold history entry has no reference to the original advisory owner.
    final history = ImportedAdvisoryHistoryController(
      root: advisory.inspection.root,
      inspection: advisory.inspection,
      store: ImportedAdvisoryStore(records),
    );
    try {
      await history.load();
      final reopened = history.createPlanDraftReview()!;
      try {
        await reopened.prepare();
        expect(reopened.error, isNull);
        expect(
          reopened.diagnostic?.observationDigest,
          context.observationDigest,
        );
        expect(reopened.diagnostic?.saved.recordJson, context.saved.recordJson);
        expect(reopened.diagnostic?.sourceVerified, isFalse);
        expect(reopened.selection?.text, reviewed.text);
        expect(reopened.selection?.previousPlanRaw, previousPlan);
        await reopened.save(consent: false);
        expect(reopened.selection, isNull);
        expect(reopened.diagnostic, isNull);
        expect(records.getString(key), previousPlan);
      } finally {
        reopened.dispose();
      }
    } finally {
      history.dispose();
    }

    await draft.prepare();
    expect(draft.selection?.text, reviewed.text, reason: draft.error);
    await draft.save(consent: true);
    expect(draft.error, isNull);
    expect(draft.saved!.approved, isFalse);
    expect(draft.saved!.text, reviewed.text);
    expect(
      ImportedPlanStore(records).load(advisory.inspection.root)!.text,
      reviewed.text,
    );
  } finally {
    draft.dispose();
  }
}

Future<String> _checkSavedAdvice(
  ImportedLinkedDartDiagnosticsController reopened,
  String? previousAnswer, {
  required bool reviewDraft,
}) async {
  final advisory = reopened.advisoryForSavedObservation()!;
  final records = reopened.store.records;
  final root = reopened.compared.root;
  final plan = records.getString(ImportedPlanStore.key(root));
  final answerKey = ImportedAdvisoryStore.key(root);
  try {
    await advisory.load();
    expect(advisory.canAsk, isTrue, reason: advisory.error);
    expect(plan, isNotNull);
    if (previousAnswer != null) {
      expect(advisory.saved?.encode(), previousAnswer);
      expect(advisory.diagnosticAnswerMismatch, isFalse);
      if (reviewDraft) {
        await _reviewSavedDraft(advisory, plan!);
      }
      return previousAnswer;
    }
    // This folder already has the earlier title suggestion. Cancelling
    // diagnostics sharing must keep that answer and the approved plan.
    final original = records.getString(answerKey);
    expect(original, isNotNull);
    expect(advisory.diagnosticAnswerMismatch, isTrue);
    const question =
        'In one sentence, explain what this isolated result tells '
        'us about the Flutter import and whether the project builds.';
    await advisory.ask(question, confirm: (_) async => false);
    expect(advisory.error, isNull);
    expect(records.getString(answerKey), original);
    expect(records.getString(ImportedPlanStore.key(root)), plan);
    await checkSourceRequestLiveReadiness(timeout: const Duration(seconds: 3));
    String? approvedDigest;
    await advisory.ask(
      question,
      confirm: (request) async {
        if (request.config.model != liveModelId ||
            request.contextDigest != advisory.context.digest ||
            request.config.endpoint != Uri.parse('http://127.0.0.1:8765/v1/') ||
            !request.prompt.contains(
              'The isolated Dart check was incomplete.',
            )) {
          return false;
        }
        approvedDigest = request.digest;
        return true;
      },
    );
    expect(approvedDigest, isNotNull);
    expect(advisory.error, isNull);
    final answer = advisory.saved!;
    expect(answer.requestDigest, approvedDigest);
    expect(answer.contextDigest, advisory.context.digest);
    expect(answer.responseModel, liveModelId);
    expect(answer.answer.trim(), isNotEmpty);
    expect(records.getString(answerKey), answer.encode());
    expect(records.getString(ImportedPlanStore.key(root)), plan);
    expect(reopened.canDiagnose, isFalse);
    return answer.encode();
  } finally {
    advisory.dispose();
  }
}

Future<String?> _verifyReopenedHistory(
  RecordStorage records,
  String root,
  String? savedJson, {
  required bool live,
  required String? previousAnswer,
  required bool reviewDraft,
}) async {
  expect(
    records.getString(SavedLinkedDartObservationStore.key(root)),
    savedJson,
  );
  if (savedJson == null) return null;
  final captured = SavedLinkedDartObservationStore(records).load(root)!;
  final reopened = ImportedLinkedDartDiagnosticsController(
    compared: captured.request.comparison,
    observation: captured.request.sdkReviewRequest.comparisonObservation,
    store: ImportedLinkedDartDiagnosticsStore(records),
    host: createImportedLinkedDartDiagnosticsHost(),
  );
  try {
    await reopened.load();
    expect(reopened.error, isNull);
    expect(
      reopened.savedObservation?.recordJson,
      savedJson,
      reason: reopened.savedHistoryError,
    );
    expect(
      captured.observation.status,
      ImportedLinkedDartDiagnosticsStatus.incomplete,
    );
    expect(captured.request.replacement, replacement);
    expect(captured.observation.authorizesExecution, isFalse);
    expect(captured.observation.verifiesProject, isFalse);
    expect(reopened.preparedSdkRequest, isNull);
    expect(reopened.sdkReviewCurrent, isFalse);
    expect(reopened.canDiagnose, isFalse);
    expect(reopened.diagnosticRequest, isNull);
    expect(reopened.result, isNull);
    expect(reopened.canPrepareSave, isFalse);
    if (!live) return null;
    return await _checkSavedAdvice(
      reopened,
      previousAnswer,
      reviewDraft: reviewDraft,
    );
  } finally {
    reopened.dispose();
    await reopened.cleanupFuture;
  }
}

Future<ImportedLinkedCommitEditRecord> _createProposed(
  WidgetTester t,
  ImportedLinkedCommitEditController owner,
  ImportedLinkedCommitCopyRecord copies,
  String destination,
  _LinkedCheckout checkout,
) async {
  final records = owner.store.records;
  final copyKey = ImportedLinkedCommitCopyStore.key(owner.root);
  final editKey = ImportedLinkedCommitEditStore.key(owner.root);
  final proposalKey = ImportedLinkedCommitProposalStore.key(owner.root);
  final saved = records.getString(proposalKey);
  final baseline = copies.lastPrepared!.observation!.copyPath!;

  Future<void> settle() async {
    await _settleReview(t, () => owner.busy);
    expect(owner.error, isNull);
  }

  Future<void> unchanged() async {
    expect(owner.host.lastObservation, isNull);
    expect(records.getString(copyKey), copies.recordJson);
    expect(records.getString(editKey), isNull);
    expect(records.getString(proposalKey), saved);
    await t.runAsync(() async {
      expect(await Directory(destination).list().isEmpty, isTrue);
      await checkout.verify(outputs: [baseline]);
      for (final folder in [owner.root, baseline]) {
        for (final entry in _baselineFiles.entries) {
          final bytes = await File('$folder/${entry.key}').readAsBytes();
          final expected = folder == owner.root && entry.key == 'lib/main.dart'
              ? checkout.mainText
              : entry.value;
          expect(bytes, utf8.encode(expected), reason: entry.key);
        }
      }
    });
  }

  await settle();
  expect(owner.expectedCopyDigest, copies.digest);
  expect(owner.originalCopyPath, baseline);
  expect(owner.canReview, isTrue, reason: owner.error);
  final field = find.byType(TextField);
  await _reveal(t, field);
  await t.enterText(field, destination);
  await t.pump();
  for (final decision in ['Cancel', 'Read original copy']) {
    final review = find.text('Review proposed copy');
    await _reveal(t, review);
    await t.tap(review);
    await t.pumpAndSettle();
    expect(find.text('Read the complete original copy?'), findsOneWidget);
    expect(find.text('Original copy: $baseline'), findsOneWidget);
    expect(owner.reader.lastObservation, isNull);
    await t.tap(find.text(decision));
    await settle();
    if (decision == 'Cancel') {
      expect(owner.reader.lastObservation, isNull);
      expect(owner.draft, isNull);
      await unchanged();
    }
  }
  expect(owner.canPrepare, isTrue, reason: owner.error);
  final request = owner.draft!;
  expect(request.destination, destination);
  expect(request.copyHistoryDigest, copies.digest);
  final read = owner.reader.lastObservation;
  expect(read, isNotNull);
  for (final decision in ['Cancel', 'Create proposed copy']) {
    final prepare = find.text('Prepare proposed copy');
    await _reveal(t, prepare);
    await t.tap(prepare);
    await t.pumpAndSettle();
    expect(find.text('Create isolated proposed copy?'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Destination parent: $destination'),
      ),
      findsOneWidget,
    );
    expect(records.getString(editKey), isNull);
    await t.tap(find.text(decision));
    await settle();
    expect(owner.reader.lastObservation, same(read));
    if (decision == 'Cancel') {
      expect(owner.canPrepare, isTrue);
      expect(owner.draft, same(request));
      await unchanged();
    }
  }
  expect(owner.history?.lastPrepared, isNotNull, reason: owner.error);
  final edits = owner.history!;
  expect(edits.attempts.single.request.digest, request.digest);
  expect(records.getString(editKey), edits.recordJson);
  expect(records.getString(copyKey), copies.recordJson);
  return edits;
}

Future<
  (ImportedLinkedCommitCopyRecord, ImportedLinkedCommitEditRecord, String?)
>
_createCopies(
  WidgetTester t,
  ImportedLinkedCommitCopyController owner,
  String destination, {
  required _LinkedCheckout checkout,
  required bool checkTitle,
}) async {
  final records = owner.store.records;
  final key = ImportedLinkedCommitProposalStore.key(owner.root);
  final saved = records.getString(key);
  final copyKey = ImportedLinkedCommitCopyStore.key(owner.root);
  ImportedLinkedCommitEditController? editOwner;
  ImportedLinkedCommitEditComparisonController? comparison;
  ImportedLinkedDartDiagnosticsController? diagnostics;
  try {
    expect(owner.canReview, isTrue, reason: owner.error);
    final field = find.byType(TextField);
    await _reveal(t, field);
    await t.enterText(field, destination);
    await t.pump();
    final review = find.text('Review original copy');
    await _reveal(t, review);
    await t.tap(review);
    await settleLinkedCopy(t, owner);
    expect(owner.canPrepare, isTrue, reason: owner.error);
    final request = owner.draft!;
    expect(request.destination, destination);
    expect(request.historyDigest, owner.expectedHistoryDigest);
    for (final decision in ['Cancel', 'Create copy']) {
      final prepare = find.text('Prepare original copy');
      await _reveal(t, prepare);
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
          await checkout.verify();
        });
      }
    }
    expect(owner.history?.lastPrepared, isNotNull, reason: owner.error);
    final copies = owner.history!;
    expect(copies.attempts.single.request.digest, request.digest);
    expect(records.getString(copyKey), copies.recordJson);
    final editDestination = '$destination-edited';
    await t.runAsync(() async {
      final copy = copies.lastPrepared!.observation!;
      await checkout.verify(outputs: [copy.copyPath!]);
      final scratch = await Directory('$destination-check').create();
      await _stageTitleFixture(
        scratch,
        copy.copyPath!,
        stage: _TitleStage.original,
        checkTitle: checkTitle,
      );
      await Directory(editDestination).create();
    });
    final openEdit = find.text('Review a separate linked proposed copy');
    await _reveal(t, openEdit);
    await t.tap(openEdit);
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    editOwner = t
        .widget<ImportedLinkedCommitEditScreen>(
          find.byType(ImportedLinkedCommitEditScreen),
        )
        .controller;
    final edits = await _createProposed(
      t,
      editOwner,
      copies,
      editDestination,
      checkout,
    );
    await t.runAsync(
      () => checkout.verify(
        outputs: [
          copies.lastPrepared!.observation!.copyPath!,
          edits.lastPrepared!.observation!.copyPath!,
        ],
      ),
    );
    final openComparison = find.text('Compare saved linked proposed copy');
    await _reveal(t, openComparison);
    await t.tap(openComparison);
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    comparison = t
        .widget<ImportedLinkedCommitEditComparisonScreen>(
          find.byType(ImportedLinkedCommitEditComparisonScreen),
        )
        .controller;
    await _compareCopies(t, comparison, copies, edits);
    final sdk = find.text('Review linked SDK read');
    await _reveal(t, sdk);
    await t.tap(sdk);
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    diagnostics = t
        .widget<ImportedLinkedDartDiagnosticsScreen>(
          find.byType(ImportedLinkedDartDiagnosticsScreen),
        )
        .controller;
    final savedJson = await _reviewSdkRead(t, diagnostics, comparison);
    expect(records.getString(copyKey), copies.recordJson);
    expect(
      records.getString(ImportedLinkedCommitEditStore.key(owner.root)),
      edits.recordJson,
    );

    expect(records.getString(key), saved);
    return (copies, edits, savedJson);
  } finally {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      await diagnostics?.cleanupFuture;
      await comparison?.cleanupFuture;
      await editOwner?.cleanupFuture;
      await owner.cleanupFuture;
    });
  }
}

void main() {
  // Cached asset futures belong to the previous widget test's simulated clock.
  setUp(rootBundle.clear);
  const live = bool.fromEnvironment('ASG_REAL_INFERENCE');
  // Always run both offline. Select just one case for a serial live run.
  const dirtyLive = bool.fromEnvironment('ASG_LINKED_DIRTY_PLAN');
  for (final dirty in [false, true]) {
    if (!live || dirty == dirtyLive) _linkedPlan(live: live, dirty: dirty);
  }
}

void _linkedPlan({required bool live, required bool dirty}) {
  final checkTitle =
      live || const bool.fromEnvironment('ASG_LINKED_FLUTTER_TEST');
  final prefix = live ? 'real local Qwen: ' : '';
  final scenario = dirty
      ? 'dirty linked Git source preserves staged, unstaged and untracked work across copy and recovery'
      : 'linked Git source survives approval, copy, recheck, edit, comparison and SDK review without changing the original';
  testWidgets(
    '$prefix$scenario',
    (t) async {
      if (live &&
          (Platform.environment['ASG_PUBLISHER_SDK'] ?? '').trim().isEmpty) {
        fail(
          'Set ASG_PUBLISHER_SDK to the installed Dart SDK for live diagnostic and draft review.',
        );
      }
      late String root, dest;
      late _LinkedCheckout checkout;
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
          return r.stdout.toString();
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
        final metadata = '$common/worktrees/linked';
        checkout = _LinkedCheckout(
          root,
          (args) => git(['-C', root, ...args]),
          dirty: dirty,
        );
        await checkout.prepare(metadata);
        expect(checkout.head, (await git(['rev-parse', 'HEAD'])).trim());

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
            metadataRoot: metadata,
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
          checkout.head,
          reason: headObservation.reason,
        );
        expect(headRequest.files.single.indexOid, checkout.stagedOid);
        expect(headRequest.files.single.workingRawBlob, checkout.workingOid);
        expect(headObservation.files.single.indexMatchesTree, !dirty);
        expect(headObservation.files.single.workingBytesMatchTree, !dirty);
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
        expect(native.capturedFiles.single.text, original);
        await checkout.verify();
      });

      final reviewed = await reviewLinkedPlan(
        t,
        inspection,
        source: native,
        live: live,
      );
      final (copies, edits, savedJson) = await _createCopies(
        t,
        reviewed.copy,
        dest,
        checkout: checkout,
        checkTitle: checkTitle,
      );
      // Reopened controllers use the real clock. Discard their three
      // helper futures cached on the simulated widget clock.
      rootBundle.evict('tools/imported_linked_commit_edit_comparison.py');
      rootBundle.evict('tools/imported_linked_commit_copy_recheck.py');
      rootBundle.evict('tools/prepare_self_candidate.py');
      await t.runAsync(() async {
        final copy = copies.lastPrepared!.observation!;
        final scratch = Directory('$dest-check');
        final edited = edits.lastPrepared!.observation!;
        final outputs = [copy.copyPath!, edited.copyPath!];
        final edit = edits.lastPrepared!.request;
        final copyKey = ImportedLinkedCommitCopyStore.key(root);
        final editKey = ImportedLinkedCommitEditStore.key(root);
        String? savedAdvice;
        Future<void> verify(
          String id,
          String status, {
          bool reviewDraft = false,
        }) async {
          final viewer = await reviewed.reopen();
          savedAdvice = await _verifyReopenedHistory(
            viewer,
            root,
            savedJson,
            live: live,
            previousAnswer: savedAdvice,
            reviewDraft: reviewDraft,
          );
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
            await checkout.verify(outputs: outputs);
          } finally {
            owner.dispose();
            await owner.cleanupFuture;
          }
        }

        await _stageTitleFixture(
          scratch,
          edited.copyPath!,
          stage: _TitleStage.edited,
          checkTitle: checkTitle,
        );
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
        await verify('5', 'matching', reviewDraft: true);
        // No files or build state from the earlier passing check may carry over.
        final recovered = await scratch.parent.createTemp('recovered-title-');
        await _stageTitleFixture(
          recovered,
          edited.copyPath!,
          stage: _TitleStage.recovered,
          checkTitle: checkTitle,
        );
        if (live) {
          expect(savedJson, isNotNull);
          expect(savedAdvice, isNotNull);
          final viewer = await reviewed.reopen();
          final draft = ImportedPlanStore(viewer).load(root)!;
          final answer = ImportedAdvisoryStore(viewer).load(root)!;
          expect(draft.approved, isFalse);
          expect(draft.text, endsWith(answer.answer));
          expect(answer.encode(), savedAdvice);
          expect(
            viewer.getString(SavedLinkedDartObservationStore.key(root)),
            savedJson,
          );
          expect(viewer.getString(copyKey), copies.recordJson);
          expect(viewer.getString(editKey), edits.recordJson);
        }
        await checkout.verify(outputs: outputs);
        for (final entry in _baselineFiles.entries) {
          for (final path in [root, copy.copyPath!, edited.copyPath!]) {
            final expected = switch (entry.key) {
              'lib/main.dart' when path == root => checkout.mainText,
              'lib/main.dart' when path == edited.copyPath => replacement,
              _ => entry.value,
            };
            expect(
              await File('$path/${entry.key}').readAsBytes(),
              utf8.encode(expected),
              reason: entry.key,
            );
          }
        }
      });
    },
    skip: !Platform.isMacOS,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
