// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;
import 'imported_joint_dart_sdk_review_controller_test.dart'
    show controller, SdkHost;

void main() {
  for (final reverse in [false, true]) {
    final change = reverse ? 'folder reversal' : 'folder change';
    testWidgets('queued SDK Prepare expires after $change', (t) async {
      final host = SdkHost();
      final owner = controller(ready(), host);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: owner)),
      );
      final field = find.byType(TextField);
      VoidCallback prepare() => t
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Prepare SDK identity review'),
          )
          .onPressed!;
      await t.enterText(field, '/sdk');
      await t.pumpAndSettle();
      final old = prepare();
      await t.enterText(field, '/other');
      await t.pumpAndSettle();
      if (reverse) {
        await t.enterText(field, '/sdk');
        await t.pumpAndSettle();
      }
      old();
      final started = owner.busy;
      await t.pumpAndSettle();
      final unexpected = owner.request;
      final fresh = prepare();
      t.widget<TextField>(field).controller!.selection =
          const TextSelection.collapsed(offset: 2);
      await t.pumpAndSettle();
      fresh();
      await t.pumpAndSettle();
      expect(owner.request?.sdkRoot, reverse ? '/sdk' : '/other');
      expect(owner.canReview, isTrue);
      expect(host.calls, 0);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
      expect(unexpected, isNull);
      expect(started, isFalse);
    });
  }
}
