// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:asg/views/imported_joint_commit_edit_comparison_screen.dart';

import 'imported_joint_commit_edit_comparison_controller_test.dart' as pair;
import 'imported_joint_commit_edit_comparison_screen_test.dart' show reveal;
import 'imported_joint_dart_sdk_review_controller_test.dart'
    show controller, SdkHost;
import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;
import 'imported_joint_dart_review_intent_test.dart' show previewOwner;

void main() {
  const sourceLimit = 'The proposed file is limited to 16384 UTF-8 bytes.';
  const resultLimit =
      'The result is limited to 100 findings and 32768 UTF-8 bytes, '
      'including messages and metadata. '
      'If either limit is exceeded, no findings are accepted.';
  const privateContent = [
    'String greeting()',
    'literal untrusted source',
    '/PRIVATE_LITERAL/document',
    'Review greeting only',
  ];

  testWidgets('file review compares both copies without showing their contents', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 800);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final records = ready(), host = SdkHost()..reviewed = true;
    final initial = Map.of(records.values);
    final owner = previewOwner(records, host);
    await owner.load('/sdk');
    await owner.reviewSdk(owner.request!);
    final receipt = owner.result!;
    await owner.previewDiagnostics(receipt);
    final preview = owner.diagnosticsPreview!;
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final action = find.text('Review file changes');
    final identities = find.text('Git file details and interpreter');
    final check = find.text('Recheck this request');
    await reveal(t, check);
    expect(action, findsNothing);
    expect(find.text('Diagnostics scope'), findsNothing);
    expect(find.text(resultLimit), findsNothing);
    await t.tap(check);
    await t.pumpAndSettle();
    await reveal(t, action);
    expect(owner.fileReview, isNull);
    expect(identities, findsNothing);
    final lease = owner.store.acquire();
    final busy = find.textContaining('Another source worker');
    try {
      await t.tap(action);
      await t.pumpAndSettle();
      await reveal(t, action);
      expect(busy.hitTestable(), findsOneWidget);
      expect(owner.fileReview, isNull);
      owner.store.requireLease(lease);
    } finally {
      owner.store.release(lease);
    }
    await t.tap(action);
    await t.pumpAndSettle();
    expect(busy, findsNothing);
    final pair = owner.compared;
    final request = owner.resultRequest!;
    for (final label in [
      'Compared file: ${pair.selectedPath}',
      'Original copy: ${pair.originalCopy}',
      'Original size: ${pair.beforeByteLength} UTF-8 bytes',
      'Original SHA-256: ${pair.beforeHash}',
      'Proposed copy: ${pair.proposedCopy}',
      'Proposed size: ${pair.afterByteLength} UTF-8 bytes',
      'Proposed SHA-256: ${pair.afterHash}',
      'Compared: ${request.comparisonObservation.recordedAt.toIso8601String()}',
      'Comparison receipt SHA-256: ${request.comparisonReceiptDigest}',
      'Reviewed request SHA-256: ${preview.digest}',
      'Diagnostics scope',
      'Compared commit: ${pair.commit}',
      'Profile: explicit-joint-source-only-diagnostics-v1',
      'Only the proposed file is included. Missing imports can make results incomplete.',
      sourceLimit,
      resultLimit,
      'This review did not modify either copy or authorize staging or analysis.',
    ]) {
      final field = find.text(label);
      await reveal(t, field);
      expect(field.hitTestable(), findsOneWidget);
    }
    await reveal(t, identities);
    final writes = records.writes.length;
    expect(find.textContaining('Original Git blob'), findsNothing);
    await t.tap(identities);
    await t.pumpAndSettle();
    for (final label in [
      'Original Git blob: ${pair.beforeGitBlob}',
      'Original file mode: ${pair.beforeMode}',
      'Proposed Git blob: ${pair.afterGitBlob}',
      'Proposed file mode: ${pair.afterMode}',
      'Python interpreter: ${request.python}',
      'The proposed ID is calculated from the edited bytes. No Git object was written.',
    ]) {
      final field = find.text(label);
      await reveal(t, field);
      expect(field.hitTestable(), findsOneWidget);
    }
    expect(records.writes, hasLength(writes));
    for (final hidden in [
      ...privateContent,
      request.requestJson,
      receipt.recordJson,
      'run_id',
    ]) {
      expect(
        find.textContaining(hidden, findRichText: true, skipOffstage: false),
        findsNothing,
      );
    }
    expect(host.calls, 1);
    expect(records.values, initial);
    expect(records.writes.every((m) => m.isEmpty), isTrue);
    owner.sdkFolderEdited();
    await t.pumpAndSettle();
    expect(owner.fileReview, isNull);
    expect(action, findsNothing);
    expect(find.textContaining('Original SHA-256:'), findsNothing);
    expect(identities, findsNothing);
    expect(find.textContaining(pair.afterGitBlob), findsNothing);
    expect(find.textContaining('Python interpreter:'), findsNothing);
    expect(find.text(resultLimit), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  testWidgets('blocked recheck keeps the reviewed file available for retry', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 800);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final records = ready(), host = SdkHost()..reviewed = true;
    final owner = previewOwner(records, host);
    await owner.load('/sdk');
    await owner.reviewSdk(owner.request!);
    final receipt = owner.result!;
    await owner.previewDiagnostics(receipt);
    final preview = owner.diagnosticsPreview!;
    await owner.recheckDiagnostics(receipt, preview);
    await owner.reviewFileChanges(receipt, preview);
    final file = owner.fileReview!;
    final writes = records.writes.length;
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final check = find.text('Recheck this request');
    final hint = find.textContaining('Another source worker');
    await reveal(t, check);
    final lease = owner.store.acquire();
    try {
      await t.tap(check);
      await t.pumpAndSettle();
      expect(hint.hitTestable(), findsOneWidget);
      expect(owner.fileReview, file);
      expect(owner.diagnosticsPreview, preview);
      expect(records.writes, hasLength(writes));
      owner.store.requireLease(lease);
    } finally {
      owner.store.release(lease);
    }
    await t.tap(check);
    await t.pumpAndSettle();
    expect(hint, findsNothing);
    expect(owner.diagnosticsPreview, preview);
    expect(owner.fileReview, isNull);
    await reveal(t, find.text('Review file changes'));
    expect(host.calls, 1);
    expect(records.writes, everyElement(isEmpty));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  for (final action in [
    'confirm',
    'repeat',
    'cancel',
    'dismiss',
    'replace',
    'busy',
    'changed',
    'changed-cancel',
  ]) {
    testWidgets('check full review against saved inputs: $action', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 800);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = ready(), host = SdkHost()..reviewed = true;
      final initial = Map.of(records.values);
      final owner = previewOwner(records, host);
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      await owner.previewDiagnostics(receipt);
      final shown = owner.diagnosticsPreview!;
      await owner.recheckDiagnostics(receipt, shown);
      await owner.reviewFileChanges(receipt, shown);
      final review = owner.finalReview!;
      final writes = records.writes.length;
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final open = find.text('Show full review');
      final verify = find.text('Check saved inputs');
      final confirm = find.text('Check once');
      final matched = find.text(
        'Saved inputs matched this review at the last check.',
      );

      Future<void> ask() async {
        await reveal(t, open);
        expect(verify, findsNothing);
        await t.tap(open);
        await t.pumpAndSettle();
        await reveal(t, verify);
        if (action == 'repeat') {
          final press = t
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Check saved inputs'),
              )
              .onPressed!;
          press();
          press();
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
          await t.tap(find.text('Cancel'));
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(records.writes, hasLength(writes));
          expect(owner.isFinalReviewCurrent(review), isTrue);
        }
        await t.tap(verify);
        await t.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        for (final field in [shown.selectedPath, shown.digest]) {
          expect(
            find.descendant(of: dialog, matching: find.textContaining(field)),
            findsOneWidget,
          );
        }
        for (final secret in [
          ...privateContent,
          receipt.recordJson,
          'run_id',
        ]) {
          expect(find.textContaining(secret, findRichText: true), findsNothing);
        }
        expect(records.writes, hasLength(writes));
      }

      await ask();
      if (action == 'replace') {
        await owner.reviewFileChanges(receipt, shown);
        await t.pumpAndSettle();
        expect(owner.finalReview!.preview, review.preview);
        expect(owner.isFinalReviewCurrent(review), isFalse);
      }
      final changed = action == 'changed' || action == 'changed-cancel';
      if (changed) records.values[InspectedFolderStore.key] = '[]';
      if (action == 'busy') {
        final lease = owner.store.acquire();
        try {
          await t.tap(confirm);
          await t.pumpAndSettle();
          expect(records.writes, hasLength(writes));
          expect(matched, findsNothing);
          expect(owner.fileReview, review.file);
          await t.scrollUntilVisible(
            find.textContaining('Another source worker'),
            -300,
            scrollable: find.byType(Scrollable).first,
          );
          await t.pumpAndSettle();
          owner.store.requireLease(lease);
        } finally {
          owner.store.release(lease);
        }
        await ask();
      }
      final before = records.writes.length;
      if (action == 'dismiss') {
        await t.tapAt(const Offset(5, 5));
      } else {
        final cancel = action == 'cancel' || action == 'changed-cancel';
        await t.tap(cancel ? find.text('Cancel') : confirm);
      }
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      if (action == 'confirm' || action == 'busy' || action == 'repeat') {
        await reveal(t, matched);
        expect(matched.hitTestable(), findsOneWidget);
        expect(owner.isFinalReviewCurrent(review), isFalse);
        expect(owner.fileReview, review.file);
        expect(records.writes, hasLength(before + 2));
        await owner.reviewFileChanges(receipt, shown);
        await t.pumpAndSettle();
        expect(matched, findsNothing);
      } else {
        expect(matched, findsNothing);
        expect(records.writes, hasLength(before));
        if (changed) {
          expect(owner.finalReview, isNull);
          expect(owner.resultCurrent, isFalse);
          records.values.addAll(initial);
        } else {
          expect(owner.fileReview, review.file);
          expect(owner.isFinalReviewCurrent(review), action != 'replace');
        }
      }
      expect(host.calls, 1);
      expect(records.values, initial);
      expect(records.writes, everyElement(isEmpty));
      expect(owner.store.readBusy, isFalse);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    });
  }

  testWidgets('full review can retry after another worker releases its lease', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 2800);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final records = ready(), host = SdkHost()..reviewed = true;
    final owner = previewOwner(records, host);
    await owner.load('/sdk');
    await owner.reviewSdk(owner.request!);
    final receipt = owner.result!;
    await owner.previewDiagnostics(receipt);
    final shown = owner.diagnosticsPreview!;
    await owner.recheckDiagnostics(receipt, shown);
    await owner.reviewFileChanges(receipt, shown);
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final open = find.text('Show full review');
    final collapse = find.text('Collapse review');
    final busy = find.textContaining('Another source worker');
    final review = owner.finalReview!;
    final writes = records.writes.length;
    final lease = owner.store.acquire();
    try {
      await t.tap(open);
      await t.pumpAndSettle();
      expect(busy, findsOneWidget);
      expect(collapse, findsNothing);
      expect(owner.finalReview, isNull);
      owner.store.requireLease(lease);
    } finally {
      owner.store.release(lease);
    }
    // Releasing an unrelated worker does not trigger a screen rebuild.
    expect(open.hitTestable(), findsOneWidget);
    await t.tap(open);
    await t.pumpAndSettle();
    expect(collapse, findsOneWidget);
    expect(busy, findsNothing);
    expect(owner.isFinalReviewCurrent(review), isTrue);
    expect(owner.fileReview, review.file);
    expect(records.writes, hasLength(writes));
    expect(host.calls, 1);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  for (final replace in [false, true]) {
    testWidgets('full review stays with one file review (replace $replace)', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 800);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = previewOwner(records, host);
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      await owner.previewDiagnostics(receipt);
      final shown = owner.diagnosticsPreview!;
      await owner.recheckDiagnostics(receipt, shown);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final open = find.text('Show full review');
      final collapse = find.text('Collapse review');
      await reveal(t, find.text('Review file changes'));
      expect(open, findsNothing);
      await owner.reviewFileChanges(receipt, shown);
      await t.pumpAndSettle();
      await reveal(t, open);
      final writes = records.writes.length;
      await t.tap(open);
      await t.pumpAndSettle();
      expect(collapse, findsOneWidget);
      final review = owner.finalReview!;
      if (replace) {
        await owner.recheckDiagnostics(receipt, shown);
        await owner.reviewFileChanges(receipt, shown);
        await t.pumpAndSettle();
        expect(owner.finalReview!.preview.digest, shown.digest);
        expect(open, findsOneWidget);
        expect(collapse, findsNothing);
        expect(find.textContaining('SDK folder:'), findsNothing);
      } else {
        await t.tap(collapse);
        await t.pumpAndSettle();
        expect(open, findsOneWidget);
        expect(find.textContaining('SDK folder:'), findsNothing);
        await t.tap(open);
        await t.pumpAndSettle();
        for (final value in [
          'SDK folder: ${review.details.sdkRoot}',
          'SDK receipt SHA-256: ${review.details.sdkReviewReceiptDigest}',
          'Compared file: ${review.file.selectedPath}',
          'Reviewed request SHA-256: ${shown.digest}',
          'Original Git blob: ${review.file.beforeGitBlob}',
          'Proposed Git blob: ${review.file.afterGitBlob}',
          'Python interpreter: ${owner.compared.python}',
        ]) {
          final field = find.text(value);
          await reveal(t, field);
          expect(field.hitTestable(), findsOneWidget);
        }
        expect(records.writes, hasLength(writes));
        for (final hidden in [...privateContent, 'run_id']) {
          expect(find.textContaining(hidden, findRichText: true), findsNothing);
        }
      }
      expect(host.calls, 1);
      expect(records.writes, everyElement(isEmpty));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    });
  }

  for (final action in [
    'Preview diagnostics request',
    'Recheck this request',
    'Review file changes',
    'Discard request',
  ]) {
    for (final change in ['same digest', 'covered', 'closing']) {
      testWidgets('retained preview control ($action, $change)', (t) async {
        final records = ready(), host = SdkHost()..reviewed = true;
        final owner = previewOwner(records, host);
        await owner.load('/sdk');
        await owner.reviewSdk(owner.request!);
        final receipt = owner.result!;
        await owner.previewDiagnostics(receipt);
        final shown = owner.diagnosticsPreview!;
        await owner.recheckDiagnostics(receipt, shown);
        final screen = ImportedJointDartSdkReviewScreen(controller: owner);
        if (change == 'closing') {
          await t.pumpWidget(const MaterialApp(home: Scaffold()));
          unawaited(
            Navigator.of(t.element(find.byType(Scaffold)))
                .push(MaterialPageRoute<void>(builder: (_) => screen)),
          );
          await t.pumpAndSettle();
        } else {
          await t.pumpWidget(MaterialApp(home: screen));
        }
        final button = find.widgetWithText(
          action == 'Discard request' ? TextButton : OutlinedButton,
          action,
        );
        await reveal(t, button);
        final press = t.widget<ButtonStyleButton>(button).onPressed!;
        if (change == 'same digest') {
          await owner.recheckDiagnostics(receipt, shown);
          await owner.reviewFileChanges(receipt, shown);
          final matched = (await owner.verifyFinalReview(owner.finalReview!))!;
          expect(matched.preview, shown);
          final writes = records.writes.length;
          // The old buttons are still on screen until the next frame.
          press();
          await t.pumpAndSettle();
          expect(records.writes, hasLength(writes));
          expect(owner.isFinalReviewCurrent(matched), isTrue);
          expect(await owner.takeVerifiedOriginalRequest(matched), isNotNull);
        } else if (change == 'covered') {
          final writes = records.writes.length;
          final dialog = showDialog<void>(
            context: t.element(button),
            builder: (_) => const AlertDialog(title: Text('Another route')),
          );
          await t.pumpAndSettle();
          press();
          await t.pumpAndSettle();
          expect(records.writes, hasLength(writes));
          expect(owner.diagnosticsPreview, shown);
          expect(owner.fileReview, isNull);
          Navigator.pop(t.element(find.byType(AlertDialog)));
          await t.pumpAndSettle();
          await dialog;
          await t.tap(button);
          await t.pumpAndSettle();
          if (action == 'Discard request') {
            expect(owner.diagnosticsPreview, isNull);
          } else {
            expect(records.writes, hasLength(writes + 2));
            expect(owner.fileReview != null, action == 'Review file changes');
            expect(
              owner.diagnosticsPreview == shown,
              action != 'Preview diagnostics request',
            );
          }
        } else {
          final writes = records.writes.length;
          final page = t.element(find.byType(ImportedJointDartSdkReviewScreen));
          Navigator.pop(page);
          expect(page.mounted, isTrue);
          expect(ModalRoute.of(page)!.isCurrent, isFalse);
          press();
          expect(owner.diagnosticsPreview, shown);
          await t.pumpAndSettle();
          expect(page.mounted, isFalse);
          press();
          expect(records.writes, hasLength(writes));
        }
        expect(host.calls, 1);
        expect(records.writes, everyElement(isEmpty));
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      });
    }
  }

  testWidgets(
    'retained preview control cannot follow a receipt to another owner',
    (t) async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = previewOwner(records, host);
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final button = find.widgetWithText(
        OutlinedButton,
        'Preview diagnostics request',
      );
      await reveal(t, button);
      final press = t.widget<OutlinedButton>(button).onPressed!;
      final otherHost = SdkHost()..held = Completer();
      otherHost.held!.complete(receipt);
      final other = previewOwner(records, otherHost);
      await other.load('/sdk');
      await other.reviewSdk(other.request!);
      expect(other.result, same(receipt));
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: other)),
      );
      await owner.cleanupFuture;
      final writes = records.writes.length;
      press();
      await t.pumpAndSettle();
      expect(other.diagnosticsPreview, isNull);
      expect(records.writes, hasLength(writes));
      await reveal(t, button);
      await t.tap(button);
      await t.pumpAndSettle();
      expect(other.diagnosticsPreview, isNotNull);
      expect(otherHost.calls, 1);
      await t.pumpWidget(const SizedBox());
      await other.cleanupFuture;
    },
  );

  testWidgets('discard clears only the current request and keeps SDK review', (
    t,
  ) async {
    final records = ready(), host = SdkHost()..reviewed = true;
    final owner = previewOwner(records, host);
    await owner.load('/sdk');
    await owner.reviewSdk(owner.request!);
    final receipt = owner.result!;
    await owner.previewDiagnostics(receipt);
    final first = owner.diagnosticsPreview!;
    await owner.recheckDiagnostics(receipt, first);
    await owner.reviewFileChanges(receipt, first);
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final discard = find.text('Discard request');
    final writes = records.writes.length;
    await reveal(t, find.text(resultLimit));
    expect(find.text(resultLimit).hitTestable(), findsOneWidget);
    final details = find.text('Git file details and interpreter');
    await reveal(t, details);
    await t.tap(details);
    await t.pumpAndSettle();
    final blob = find.text('Proposed Git blob: ${owner.compared.afterGitBlob}');
    await reveal(t, blob);
    expect(blob.hitTestable(), findsOneWidget);
    await reveal(t, discard);
    await t.tap(discard);
    await t.pumpAndSettle();
    expect(discard, findsNothing);
    expect(find.text('Diagnostics scope'), findsNothing);
    expect(find.text(resultLimit), findsNothing);
    expect(find.text(sourceLimit), findsNothing);
    expect(find.textContaining(first.digest), findsNothing);
    expect(details, findsNothing);
    expect(blob, findsNothing);
    expect(owner.diagnosticsReview, isNull);
    expect(owner.result, same(receipt));
    expect(owner.resultCurrent, isTrue);
    expect(records.writes, hasLength(writes));

    final preview = find.text('Preview diagnostics request');
    await reveal(t, preview);
    await t.tap(preview);
    await t.pumpAndSettle();
    expect(owner.diagnosticsPreview!.digest, isNot(first.digest));
    expect(owner.fileReview, isNull);
    expect(find.text('Diagnostics scope'), findsNothing);
    expect(find.text(resultLimit), findsNothing);
    expect(host.calls, 1);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  for (final panel in [
    'SDK details for this request',
    'Git file details and interpreter',
  ]) {
    testWidgets('opening $panel withdraws a silently changed pair', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 3200);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = previewOwner(records, host);
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      await owner.previewDiagnostics(receipt);
      final shown = owner.diagnosticsPreview!;
      await owner.recheckDiagnostics(receipt, shown);
      await owner.reviewFileChanges(receipt, shown);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final action = find.text(panel);
      expect(find.text(resultLimit), findsOneWidget);
      await reveal(t, action);
      final calls = records.writes.length;
      final folders = records.values[InspectedFolderStore.key]!;
      records.values[InspectedFolderStore.key] = '[]';
      await t.tap(action);
      await t.pump();
      expect(action, findsNothing);
      expect(find.text(resultLimit), findsNothing);
      expect(find.text(sourceLimit), findsNothing);
      expect(find.textContaining('Original Git blob'), findsNothing);
      expect(find.textContaining('SDK folder:'), findsNothing);
      expect(find.textContaining('Historical SDK observation'), findsOneWidget);
      records.values[InspectedFolderStore.key] = folders;
      await t.pumpAndSettle();
      expect(owner.resultCurrent, isFalse);
      expect(owner.result, same(receipt));
      expect(owner.fileReview, isNull);
      expect(records.writes, hasLength(calls));
      expect(host.calls, 1);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    });
  }

  testWidgets('a file review tap withdraws a silently changed saved pair', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 2000);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final records = ready(), host = SdkHost()..reviewed = true;
    final owner = previewOwner(records, host);
    await owner.load('/sdk');
    await owner.reviewSdk(owner.request!);
    final receipt = owner.result!;
    await owner.previewDiagnostics(receipt);
    await owner.recheckDiagnostics(receipt, owner.diagnosticsPreview!);
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final action = find.text('Review file changes');
    await reveal(t, action);
    expect(find.text('SDK details for this request'), findsOneWidget);
    final writes = records.writes.length;
    records.values[InspectedFolderStore.key] = '[]';
    await t.tap(action);
    await t.pumpAndSettle();
    expect(action, findsNothing);
    expect(find.text('SDK details for this request'), findsNothing);
    expect(find.textContaining('Historical SDK observation'), findsOneWidget);
    expect(find.textContaining('Saved inputs changed.'), findsOneWidget);
    expect(owner.fileReview, isNull);
    expect(owner.result, same(receipt));
    expect(records.writes, hasLength(writes));
    expect(host.calls, 1);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  for (final action in ['Review SDK identity', 'Read SDK identity', 'Cancel']) {
    testWidgets('a silent SDK input change is shown on $action', (t) async {
      final records = ready(), host = SdkHost();
      final owner = controller(records, host);
      await owner.load('/sdk');
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final digest = find.text('Review SHA-256: ${owner.request!.digest}');
      final provenance = find.textContaining('Joint/document provenance:');
      final review = find.widgetWithText(FilledButton, 'Review SDK identity');
      await reveal(t, review);
      expect(digest, findsOneWidget);
      expect(provenance, findsOneWidget);
      if (action != 'Review SDK identity') {
        await t.tap(review);
        await t.pumpAndSettle();
        expect(find.text('Read SDK identity?'), findsOneWidget);
      }

      // The action is the first witness. No storage notification or rebuild.
      final writes = records.writes.length;
      records.values[InspectedFolderStore.key] = '[]';
      await t.tap(find.text(action));
      await t.pumpAndSettle();
      expect(owner.request, isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(digest, findsNothing);
      expect(provenance, findsNothing);
      expect(t.widget<FilledButton>(review).onPressed, isNull);
      expect(find.textContaining('Saved inputs changed.'), findsOneWidget);
      expect(host.calls, 0);
      expect(records.writes, hasLength(writes));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    });
  }

  testWidgets('a changed selection hides the SDK request in the same frame', (
    t,
  ) async {
    final records = ready(), host = SdkHost();
    final owner = controller(records, host);
    await owner.load('/sdk');
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final digest = find.text('Review SHA-256: ${owner.request!.digest}');
    final provenance = find.textContaining('Joint/document provenance:');
    final read = find.widgetWithText(FilledButton, 'Review SDK identity');
    await reveal(t, digest);
    expect(digest, findsOneWidget);
    expect(provenance, findsOneWidget);
    expect(t.widget<FilledButton>(read).onPressed, isNotNull);
    records.values[InspectedFolderStore.key] = '[]';
    owner.update();
    await t.pump();
    expect(owner.request, isNull);
    expect(digest, findsNothing);
    expect(provenance, findsNothing);
    expect(t.widget<FilledButton>(read).onPressed, isNull);
    expect(find.textContaining('Saved inputs changed.'), findsOneWidget);
    expect(host.calls, 0);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  testWidgets(
    'a diagnostics preview needs a current SDK review and never runs analysis',
    (t) async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final c = previewOwner(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: c)),
      );
      final preview = find.text('Preview diagnostics request');
      final recheck = find.text('Recheck this request');
      final matched = find.text(
        'The request matched the saved inputs at the last check.',
      );
      await t.enterText(find.byType(TextField), '/sdk');
      await t.pump();
      await t.tap(find.text('Prepare SDK identity review'));
      await t.pumpAndSettle();
      expect(preview, findsNothing);
      await t.tap(find.text('Review SDK identity'));
      await t.pumpAndSettle();
      await t.tap(find.text('Read SDK identity'));
      await t.pumpAndSettle();
      expect(c.resultCurrent, isTrue);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 800);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpAndSettle();
      await reveal(t, preview);
      final size = find.text(
        'Proposed file size (UTF-8 bytes): ${c.compared.afterByteLength}',
      );
      final digest = find.text(
        'Proposed file SHA-256: ${c.compared.afterHash}',
      );
      expect(size, findsNothing);
      expect(digest, findsNothing);
      expect(find.textContaining('Request SHA-256:'), findsNothing);
      expect(recheck, findsNothing);
      expect(matched, findsNothing);
      await t.tap(preview);
      await t.pumpAndSettle();
      await reveal(t, find.textContaining('Request SHA-256:'));
      expect(
        find.text('Selected file: ${c.compared.selectedPath}'),
        findsOneWidget,
      );
      expect(size, findsOneWidget);
      expect(digest, findsOneWidget);
      expect(
        find.text('Request SHA-256: ${c.diagnosticsPreview!.digest}'),
        findsOneWidget,
      );
      final initial = c.diagnosticsPreview!;
      final details = find.text('SDK details for this request');
      expect(details, findsNothing);
      expect(recheck, findsOneWidget);
      expect(matched, findsNothing);
      await reveal(t, recheck);
      await t.tap(recheck);
      await t.pumpAndSettle();
      expect(matched, findsOneWidget);
      expect(c.diagnosticsPreview, initial);
      expect(find.text('Request SHA-256: ${initial.digest}'), findsOneWidget);
      for (final body in privateContent) {
        expect(
          find.textContaining(body, findRichText: true, skipOffstage: false),
          findsNothing,
        );
      }
      expect(t.takeException(), isNull);
      expect(find.textContaining('No analysis ran'), findsOneWidget);
      await reveal(t, details);
      await t.tap(details);
      await t.pumpAndSettle();
      final receipt = c.result!, review = c.resultRequest!;
      String digestOf(String raw) =>
          sha256.convert(utf8.encode(raw)).toString();
      for (final text in [
        'SDK folder: ${receipt.sdk!.root}',
        'Observed: ${receipt.recordedAt.toIso8601String()}',
        'SDK identity SHA-256: ${digestOf(receipt.sdk!.recordJson)}',
        'SDK request SHA-256: ${digestOf(review.requestJson)}',
        'SDK receipt SHA-256: ${digestOf(receipt.recordJson)}',
        'Comparison SHA-256: ${digestOf(c.compared.requestJson)}',
      ]) {
        final field = find.text(text);
        await t.ensureVisible(field);
        await t.pumpAndSettle();
        expect(field.hitTestable(), findsOneWidget);
      }
      expect(
        find.text('No staging or diagnostics are authorized.'),
        findsOneWidget,
      );
      for (final hidden in [
        ...privateContent,
        review.requestJson,
        receipt.recordJson,
      ]) {
        expect(
          find.textContaining(hidden, findRichText: true, skipOffstage: false),
          findsNothing,
        );
      }
      expect(t.takeException(), isNull);
      expect(host.calls, 1);
      expect(records.writes.every((m) => m.isEmpty), isTrue);
      c.sdkFolderEdited();
      await t.pumpAndSettle();
      expect(recheck, findsNothing);
      expect(matched, findsNothing);
      expect(details, findsNothing);
      expect(find.textContaining('SDK receipt SHA-256:'), findsNothing);
      expect(size, findsNothing);
      expect(digest, findsNothing);
      expect(find.textContaining('Request SHA-256:'), findsNothing);
      expect(preview, findsNothing);
      await t.pumpWidget(const SizedBox());
      await c.cleanupFuture;
    },
  );

  for (final first in ['SDK read', 'preparation']) {
    for (final second in ['SDK read', 'preparation']) {
      testWidgets('old Stop $first cannot interrupt a new $second', (t) async {
        final records = ready(), host = SdkHost()..reviewed = true;
        var gate = Completer<void>();
        final c = previewOwner(
          records,
          host,
          runner: (job) async {
            await gate.future;
            return runJointDiagnosticsIntentJob(job);
          },
        );
        await c.load('/sdk');
        await c.reviewSdk(c.request!);
        final receipt = c.result!;
        await t.pumpWidget(
          MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: c)),
        );

        Future<void> start(String operation) async {
          if (operation == 'SDK read') {
            await c.load('/sdk');
            host.held = Completer();
            await c.reviewSdk(c.request!);
          } else {
            gate = Completer<void>();
            await c.previewDiagnostics(receipt);
          }
        }

        void finish(String operation) {
          if (operation == 'SDK read') {
            host.held!.complete(receipt);
          } else {
            gate.complete();
          }
        }

        VoidCallback stop(String operation) => t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Stop $operation'),
            )
            .onPressed!;

        final previous = start(first);
        await t.idle();
        await t.pump();
        final retained = stop(first);
        finish(first);
        await previous;

        // Another operation starts before the button has been repainted.
        final pending = start(second);
        await t.idle();
        expect(c.store.readBusy, isTrue);
        expect(c.canStop, isTrue);
        retained();
        await t.pump();
        expect(host.cancels, 0);
        expect(c.preparationStopped, isFalse);
        expect(c.canStop, isTrue);

        // A queued Stop for this same operation loses consent under a new page.
        final covered = stop(second);
        final navigator = Navigator.of(t.element(find.text('Stop $second')));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          ),
        );
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(find.text('Other page'), findsOneWidget);
        covered();
        await t.idle();
        expect(host.cancels, 0);
        expect(c.preparationStopped, isFalse);
        expect(c.canStop, isTrue);
        navigator.pop();
        await t.pump();
        await t.pump(const Duration(seconds: 1));

        final current = stop(second);
        if (second == 'SDK read') {
          // A queued edit invalidates the result but the read still owns cleanup.
          c.sdkFolderEdited();
          expect(c.request, isNull);
        }
        current();
        current();
        await t.idle();
        expect(host.cancels, second == 'SDK read' ? 1 : 0);
        expect(c.preparationStopped, second == 'preparation');
        expect(c.canStop, isFalse);
        expect(c.store.readBusy, isTrue);
        finish(second);
        await pending;
        expect(c.store.readBusy, isFalse);
        expect(c.result, same(receipt));
        expect(c.resultCurrent, second == 'preparation');
        expect(c.diagnosticsPreview, isNull);
        await t.pumpWidget(const SizedBox());
        await c.cleanupFuture;
        retained();
        current();
        await t.idle();
        expect(host.cancels, second == 'SDK read' ? 1 : 0);
      });
    }
  }

  testWidgets(
    'Stop preparation keeps the SDK review and rejects a late preview',
    (t) async {
      final host = SdkHost()..reviewed = true;
      final held = Completer<void>();
      var attempts = 0;
      final c = previewOwner(
        ready(),
        host,
        runner: (job) async {
          attempts++;
          await held.future;
          return runJointDiagnosticsIntentJob(job);
        },
      );
      await c.load('/sdk');
      await c.reviewSdk(c.request!);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: c)),
      );
      final preview = find.text('Preview diagnostics request');
      await reveal(t, preview);
      await t.tap(preview);
      await t.pump();
      await t.pump();
      expect(attempts, 1);
      final stop = find.text('Stop preparation');
      await t.ensureVisible(stop);
      await t.pump();
      await t.tap(stop);
      await t.pump();
      expect(c.store.readBusy, isTrue);
      expect(c.canStop, isFalse);
      expect(host.cancels, 0);
      held.complete();
      await t.pumpAndSettle();
      expect(find.text('Preparation stopped.'), findsOneWidget);
      expect(c.store.readBusy, isFalse);
      expect(c.diagnosticsPreview, isNull);
      expect(c.resultCurrent, isTrue);
      await reveal(t, preview);
      await t.tap(preview);
      await t.pumpAndSettle();
      expect(c.diagnosticsPreview, isNotNull);
      expect(attempts, 2);
      expect(host.calls, 1);
      await t.pumpWidget(const SizedBox());
      await c.cleanupFuture;
    },
  );

  testWidgets('a withdrawn SDK preview cannot be confirmed by a late dialog', (
    t,
  ) async {
    final host = SdkHost(), c = controller(ready(), host);
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: c)),
    );
    await t.enterText(find.byType(TextField), '/sdk');
    await t.pump();
    await t.tap(find.text('Prepare SDK identity review'));
    await t.pumpAndSettle();
    await t.tap(find.text('Review SDK identity'));
    await t.pumpAndSettle();
    expect(find.text('Read SDK identity?'), findsOneWidget);
    c.sdkFolderEdited();
    await t.tap(find.text('Read SDK identity'));
    await t.pumpAndSettle();
    expect(host.calls, 0);
    expect(c.request, isNull);
    expect(c.canReview, isFalse);
    await t.pumpWidget(const SizedBox());
    await c.cleanupFuture;
  });

  testWidgets(
    'editing the folder withdraws the prepared read until a fresh preview',
    (t) async {
      final host = SdkHost(), c = controller(ready(), host);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: c)),
      );
      final folder = find.byType(TextField);
      final prepare = find.text('Prepare SDK identity review');
      final review = find.widgetWithText(FilledButton, 'Review SDK identity');
      await t.enterText(folder, '/sdk');
      await t.pump();
      await t.tap(prepare);
      await t.pumpAndSettle();
      expect(t.widget<FilledButton>(review).onPressed, isNotNull);
      expect(find.text('SDK: /sdk'), findsOneWidget);
      final prior = c.request!;
      for (final text in ['/other', '/sdk', '/new-sdk']) {
        await t.enterText(folder, text);
        await t.pumpAndSettle();
        expect(t.widget<FilledButton>(review).onPressed, isNull);
        expect(find.text('SDK: /sdk'), findsNothing);
        expect(c.request, isNull);
      }
      await c.reviewSdk(prior);
      expect(host.calls, 0);
      await t.tap(prepare);
      await t.pumpAndSettle();
      expect(c.request!.sdkRoot, '/new-sdk');
      await t.tap(find.text('Review SDK identity'));
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('SDK: /new-sdk'),
        ),
        findsOneWidget,
      );
      expect(host.calls, 0);
      await t.tap(find.text('Read SDK identity'));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.resultRequest!.sdkRoot, '/new-sdk');
      await t.pumpWidget(const SizedBox());
      await c.cleanupFuture;
    },
  );

  testWidgets(
    'a narrow dialog identifies the complete read before separate consent',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 640);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final host = SdkHost()..reviewed = true;
      final records = ready(), active = controller(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: active)),
      );
      await t.enterText(find.byType(TextField), '/sdk');
      await t.pump();
      await t.tap(find.text('Prepare SDK identity review'));
      await t.pumpAndSettle();
      final request = active.request!;
      expect(host.calls, 0);
      final review = find.text('Review SDK identity');
      await reveal(t, review);
      await t.tap(review);
      await t.pumpAndSettle();
      expect(find.text('Read SDK identity?'), findsOneWidget);
      final dialog = find.byType(AlertDialog);
      for (final limit in [
        'both complete copies',
        'within size limits',
        'No project or SDK code runs',
        'does not authorize diagnostics',
      ]) {
        expect(
          find.descendant(of: dialog, matching: find.textContaining(limit)),
          findsOneWidget,
        );
      }
      for (final detail in [
        'Original copy: ${request.originalCopy}',
        'Proposed copy: ${request.proposedCopy}',
        'Selected file: ${request.comparison.selectedPath}',
        'SDK: ${request.sdkRoot}',
        'Python interpreter: ${request.python}',
        'Pair SHA-256: ${request.comparison.digest}',
        'Receipt SHA-256: ${request.comparisonReceiptDigest}',
        'Review SHA-256: ${request.digest}',
      ]) {
        final field = find.descendant(of: dialog, matching: find.text(detail));
        expect(field, findsOneWidget);
        await t.ensureVisible(field);
        await t.pumpAndSettle();
        expect(field.hitTestable(), findsOneWidget);
      }
      for (final hidden in [
        ...privateContent,
        request.root,
        request.comparison.metadataRoot,
        request.comparison.commonRoot,
      ]) {
        expect(
          find.descendant(
            of: dialog,
            matching: find.textContaining(hidden, findRichText: true),
          ),
          findsNothing,
        );
      }
      expect(t.takeException(), isNull);
      expect(host.calls, 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await t.tap(review);
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await t.tap(find.text('Read SDK identity'));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(active.resultRequest, same(request));
      expect(records.writes, everyElement(isEmpty));
      await t.pumpWidget(const SizedBox());
      await active.cleanupFuture;
    },
  );

  for (final saved in [false, true]) {
    final approve = saved ? 'Check once' : 'Read SDK identity';
    for (final answer in [approve, 'Cancel']) {
      testWidgets('retired $answer cannot answer a new $approve prompt', (
        t,
      ) async {
        final records = ready(), host = SdkHost()..reviewed = true;
        final owner = previewOwner(records, host);
        await owner.load('/sdk');
        if (saved) {
          await owner.reviewSdk(owner.request!);
          final receipt = owner.result!;
          await owner.previewDiagnostics(receipt);
          final preview = owner.diagnosticsPreview!;
          await owner.recheckDiagnostics(receipt, preview);
          await owner.reviewFileChanges(receipt, preview);
        }
        await t.pumpWidget(
          MaterialApp(
            home: ImportedJointDartSdkReviewScreen(controller: owner),
          ),
        );
        if (saved) {
          final open = find.text('Show full review');
          await reveal(t, open);
          await t.tap(open);
          await t.pumpAndSettle();
        }
        final button = saved
            ? find.widgetWithText(OutlinedButton, 'Check saved inputs')
            : find.widgetWithText(FilledButton, 'Review SDK identity');
        await reveal(t, button);
        final ask = t.widget<ButtonStyleButton>(button).onPressed!;
        final writes = records.writes.length, calls = host.calls;
        ask();
        await t.pumpAndSettle();
        final outgoing = t.element(find.byType(AlertDialog));
        final yes = t
            .widget<FilledButton>(find.widgetWithText(FilledButton, approve))
            .onPressed!;
        final cancel = t
            .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
            .onPressed!;
        final stale = answer == approve ? yes : cancel;
        cancel();
        await t.pump();
        ask();
        await t.pump();
        // The dismissed dialog is still mounted during its exit animation.
        expect(outgoing.mounted, isTrue);
        expect(ModalRoute.of(outgoing)!.isCurrent, isFalse);
        expect(find.byType(AlertDialog, skipOffstage: false), findsNWidgets(2));
        stale();
        await t.pumpAndSettle();
        expect(host.calls, calls);
        expect(records.writes, hasLength(writes));
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.tap(find.text(approve));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        if (saved) {
          expect(owner.finalReview!.savedInputsMatched, isTrue);
          expect(records.writes, hasLength(writes + 2));
          expect(host.calls, calls);
        } else {
          expect(host.calls, calls + 1);
          expect(owner.resultCurrent, isTrue);
        }
        expect(records.writes, everyElement(isEmpty));
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
        expect(outgoing.mounted, isFalse);
        stale();
        expect(t.takeException(), isNull);
      });
    }
  }

  for (final prepare in [false, true]) {
    final action = prepare ? 'Prepare' : 'folder edit';
    testWidgets('retired $action leaves a replacement SDK owner untouched', (
      t,
    ) async {
      final previous = controller(ready(), SdkHost());
      await t.pumpWidget(
        MaterialApp(
          home: ImportedJointDartSdkReviewScreen(controller: previous),
        ),
      );
      final field = find.byType(TextField);
      final button = find.widgetWithText(
        OutlinedButton,
        'Prepare SDK identity review',
      );
      final edit = t.widget<TextField>(field).onChanged!;
      final load = t.widget<OutlinedButton>(button).onPressed!;
      void stale() => prepare ? load() : edit('/old');

      final records = ready(), host = SdkHost();
      final owner = controller(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      await previous.cleanupFuture;
      await t.enterText(field, '/current');
      await t.pump();
      await t.tap(button);
      await t.pumpAndSettle();
      final request = owner.request!;
      final writes = records.writes.length;
      stale();
      await t.pumpAndSettle();
      expect(owner.request, same(request));
      expect(owner.canReview, isTrue);
      expect(records.writes, hasLength(writes));
      expect(host.calls, 0);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
      stale();
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'queued folder edit withdraws preparation but cursor movement preserves it',
    (t) async {
      final records = ready(), host = SdkHost();
      final owner = controller(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final field = find.byType(TextField);
      final prepare = find.widgetWithText(
        OutlinedButton,
        'Prepare SDK identity review',
      );
      await t.enterText(field, '/sdk');
      await t.pump();
      final edit = t.widget<TextField>(field).onChanged!;
      t.widget<OutlinedButton>(prepare).onPressed!();
      expect(owner.busy, isTrue);
      edit('/queued');
      await t.pumpAndSettle();
      expect(owner.request, isNull);
      expect(owner.store.readBusy, isFalse);
      await t.enterText(field, '/queued');
      await t.pump();
      await t.tap(prepare);
      await t.pumpAndSettle();
      final request = owner.request!;
      t.widget<TextField>(field).controller!.selection =
          const TextSelection.collapsed(offset: 2);
      await t.pumpAndSettle();
      expect(owner.request, same(request));
      expect(owner.canReview, isTrue);
      expect(host.calls, 0);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    },
  );

  testWidgets('rapid SDK review actions open one prompt and allow retry', (
    t,
  ) async {
    final records = ready(), host = SdkHost()..reviewed = true;
    final owner = controller(records, host);
    await owner.load('/sdk');
    final request = owner.request!;
    final writes = records.writes.length;
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    final review = find.widgetWithText(FilledButton, 'Review SDK identity');
    final press = t.widget<FilledButton>(review).onPressed!;
    press();
    press();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(host.calls, 0);
    expect(records.writes, hasLength(writes));
    await t.tap(review);
    await t.pumpAndSettle();
    await t.tap(find.text('Read SDK identity'));
    await t.pumpAndSettle();
    expect(host.calls, 1);
    expect(owner.resultRequest, same(request));
    expect(records.writes, everyElement(isEmpty));
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });

  for (final change in ['replacement', 'closure']) {
    testWidgets('retained SDK action is inert after $change', (t) async {
      final records = ready(), host = SdkHost();
      final owner = controller(records, host);
      await owner.load('/sdk');
      final original = owner.request!;
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final review = find.widgetWithText(FilledButton, 'Review SDK identity');
      final press = t.widget<FilledButton>(review).onPressed!;
      if (change == 'replacement') {
        await owner.load('/sdk');
        await t.pumpAndSettle();
        expect(owner.request, isNot(same(original)));
        expect(owner.request!.digest, original.digest);
      } else {
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      }
      final writes = records.writes.length;
      if (change == 'closure') {
        await Future<void>.sync(press);
      } else {
        press();
      }
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(host.calls, 0);
      expect(records.writes, hasLength(writes));
      if (change == 'replacement') {
        await t.tap(review);
        await t.pumpAndSettle();
        expect(find.text('Read SDK identity?'), findsOneWidget);
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
        expect(host.calls, 0);
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      }
    });
  }

  testWidgets('a replacement request needs consent even for identical bytes', (
    t,
  ) async {
    final host = SdkHost(), c = controller(ready(), host);
    await c.load('/sdk');
    final original = c.request!;
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: c)),
    );
    await t.tap(find.text('Review SDK identity'));
    await t.pumpAndSettle();
    await c.load('/sdk');
    expect(c.request, isNot(same(original)));
    expect(c.request!.digest, original.digest);
    expect(c.canReview, isTrue);
    await t.tap(find.text('Read SDK identity'));
    await t.pumpAndSettle();
    expect(host.calls, 0);
    expect(c.result, isNull);
    await t.pumpWidget(const SizedBox());
    await c.cleanupFuture;
  });

  testWidgets(
    'pair owner disposal during entry dialog cannot construct SDK route',
    (t) async {
      final c = pair.controller(ready(), pair.Host());
      await t.pumpWidget(
        MaterialApp(
          home: ImportedJointCommitEditComparisonScreen(controller: c),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Compare current copies'));
      await t.tap(find.text('Compare current copies'));
      await t.pumpAndSettle();
      await t.tap(find.text('Allow one comparison read'));
      await t.pumpAndSettle();
      await reveal(t, find.text('Open separate SDK identity review'));
      await t.tap(find.text('Open separate SDK identity review'));
      await t.pumpAndSettle();
      c.dispose();
      await c.cleanupFuture;
      await t.tap(find.text('Open SDK review'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedJointDartSdkReviewScreen), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
