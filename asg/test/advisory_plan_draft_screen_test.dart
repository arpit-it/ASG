// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/views/imported_plan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/views/imported_advisory_screen.dart';

import 'imported_linked_commit_proposal_test.dart' show contextWithText;

import 'package:asg/views/advisory_plan_draft_screen.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'advisory_plan_draft_store_test.dart' show draftFixture;

void main() {
  testWidgets(
    'saved advisory entry reviews a separate source and cancel preserves plans',
    (t) async {
      final f = draftFixture();
      final before = Map.of(f.records.values);
      final owner = ImportedAdvisoryController(
        inspection: planningInspection(),
        context: contextWithText('void main() {}\n'),
        store: ImportedAdvisoryStore(f.records),
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('Review as plan draft'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Review as plan draft'));
      await t.pumpAndSettle();
      expect(find.byType(AdvisoryPlanDraftScreen), findsOneWidget);
      expect(find.textContaining('Original commit:'), findsOneWidget);
      expect(f.records.values, before);
      await t.scrollUntilVisible(
        find.text('Cancel'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedAdvisoryScreen), findsOneWidget);
      expect(f.records.values, before);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow review selects original source and saves no approval automatically',
    (t) async {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final f = draftFixture();
      final before = Map.of(f.records.values);
      final c = AdvisoryPlanDraftController(
        inspection: planningInspection(),
        answer: f.answer,
        store: f.store,
      );
      await t.pumpWidget(
        MaterialApp(home: AdvisoryPlanDraftScreen(controller: c)),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Original commit:'), findsOneWidget);
      expect(f.records.values, before);
      await t.scrollUntilVisible(
        find.text('Save unapproved draft'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Save unapproved draft'));
      await t.pumpAndSettle();
      expect(c.saved!.approved, false);
      final savedText = c.saved!.text;
      final planning = ImportedPlanController(
        '/project',
        ImportedPlanStore(
          f.records,
          capturedLinkedCommit: contextWithText('void main() {}\n'),
        ),
        inspection: planningInspection(),
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedPlanScreen(controller: planning)),
      );
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.byType(TextField),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final field = t.widget<TextField>(find.byType(TextField));
      expect(field.decoration!.labelText, 'Plan draft');
      expect(field.controller!.text, savedText);
      expect(planning.approved, isFalse);
      expect(t.takeException(), isNull);
    },
  );
}
