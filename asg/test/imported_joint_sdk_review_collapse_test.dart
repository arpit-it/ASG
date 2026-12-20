// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;
import 'imported_joint_dart_sdk_review_controller_test.dart' show SdkHost;
import 'imported_joint_dart_review_intent_test.dart' show previewOwner;

void main() {
  testWidgets('collapse retires delayed Show and Check actions', (t) async {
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
    final writes = records.writes.length;
    await t.pumpWidget(
      MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
    );
    VoidCallback button(String label) => t
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
        .onPressed!;
    const show = 'Show full review', check = 'Check saved inputs';
    final oldShow = button(show);
    oldShow();
    await t.pumpAndSettle();
    final oldCheck = button(check);
    button('Collapse review')();
    await t.pumpAndSettle();
    expect(find.text(show), findsOneWidget);
    oldShow();
    await t.pumpAndSettle();
    oldCheck();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(show), findsOneWidget);
    button(show)();
    await t.pumpAndSettle();
    oldCheck();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    button(check)();
    await t.pumpAndSettle();
    expect(find.text('Check saved inputs?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(records.writes, hasLength(writes));
    expect(host.calls, 1);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });
}
