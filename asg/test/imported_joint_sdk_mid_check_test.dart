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
  testWidgets(
    'covering the SDK page during verification stops the next check',
    (t) async {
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
      final nav = Navigator.of(t.element(find.text("Show full review")));
      Future<void> tap(String label) async {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }

      await tap('Show full review');
      await tap('Check saved inputs');
      var attempted = false;
      records.beforeCommit = () {
        records.beforeCommit = null;
        attempted = true;
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          ),
        );
      };
      await tap('Check once');
      expect(find.text('Other page'), findsOneWidget);
      nav.pop();
      await t.pumpAndSettle();
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 1);
      expect(attempted, isTrue);
      expect(records.writes, hasLength(writes));
      expect(owner.finalReview?.savedInputsMatched, isNot(isTrue));
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    },
  );
}
