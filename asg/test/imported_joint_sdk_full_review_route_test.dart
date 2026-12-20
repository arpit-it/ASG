// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;
import 'imported_joint_dart_review_intent_test.dart' show previewOwner;
import 'imported_joint_dart_sdk_review_controller_test.dart' show SdkHost;

void main() {
  const show = 'Show full review',
      collapse = 'Collapse review',
      check = 'Check once',
      busy = 'Check once at busy notification';
  for (final action in [show, collapse, check, busy]) {
    testWidgets('covered SDK review ignores delayed $action', (t) async {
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
      final review = owner.finalReview!;
      final writes = records.writes.length;
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final nav = Navigator.of(t.element(find.text(show)));
      Future<void> tap(String label) async {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }

      if (action != show) await tap(show);
      final checking = action == check || action == busy;
      if (checking) await tap('Check saved inputs');
      final retained = checking
          ? t
                .widget<FilledButton>(find.widgetWithText(FilledButton, check))
                .onPressed!
          : t
                .widget<OutlinedButton>(
                  find.widgetWithText(OutlinedButton, action),
                )
                .onPressed!;
      void cover() {
        if (action == busy && !owner.busy) return;
        if (action == busy) owner.removeListener(cover);
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          ),
        );
      }

      if (action == busy) owner.addListener(cover);
      if (checking) retained();
      if (action != busy) cover();
      await t.pumpAndSettle();
      expect(find.text('Other page'), findsOneWidget);
      if (!checking) retained();
      await t.pumpAndSettle();
      nav.pop();
      await t.pumpAndSettle();
      expect(records.writes, hasLength(writes));
      if (action == busy) {
        expect(owner.store.readBusy, isFalse);
        expect(owner.finalReview!.savedInputsMatched, isFalse);
        if (find.text(show).evaluate().isNotEmpty) await tap(show);
      } else {
        expect(owner.isFinalReviewCurrent(review), isTrue);
      }
      if (checking) {
        await tap('Check saved inputs');
        await tap(check);
        expect(records.writes, hasLength(writes + 2));
        expect(owner.finalReview!.savedInputsMatched, isTrue);
      } else {
        expect(find.text(action), findsOneWidget);
        await tap(action);
        expect(find.text(action == show ? collapse : show), findsOneWidget);
      }
      expect(host.calls, 1);
      expect(owner.store.readBusy, isFalse);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    });
  }
}
