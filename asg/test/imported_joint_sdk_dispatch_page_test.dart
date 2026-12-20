// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;
import 'imported_joint_dart_sdk_review_controller_test.dart'
    show controller, SdkHost;

void main() {
  for (final onBusy in [false, true]) {
    final phase = onBusy ? 'before dispatch' : 'at confirmation';
    testWidgets('covering SDK review $phase retires the read', (t) async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = controller(records, host);
      await owner.load('/sdk');
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final review = find.widgetWithText(FilledButton, 'Review SDK identity');
      final confirm = find.widgetWithText(FilledButton, 'Read SDK identity');
      final nav = Navigator.of(t.element(review));
      await t.tap(review);
      await t.pumpAndSettle();
      var covered = false;
      void cover() {
        if (covered || (onBusy && !owner.busy)) return;
        covered = true;
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          ),
        );
      }

      if (onBusy) owner.addListener(cover);
      t.widget<FilledButton>(confirm).onPressed!();
      if (!onBusy) cover();
      await t.pumpAndSettle();
      if (onBusy) owner.removeListener(cover);
      expect(find.text('Other page'), findsOneWidget);
      final premature = host.calls;
      expect(owner.store.readBusy, isFalse);
      expect(owner.busy, isFalse);
      nav.pop();
      await t.pumpAndSettle();
      await owner.load('/sdk');
      await t.pumpAndSettle();
      await t.tap(review);
      await t.pumpAndSettle();
      await t.tap(confirm);
      await t.pumpAndSettle();
      expect(host.calls, premature + 1);
      expect(owner.result, isNotNull);
      expect(records.writes, everyElement(isEmpty));
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
      expect(premature, 0);
    });
  }
}
