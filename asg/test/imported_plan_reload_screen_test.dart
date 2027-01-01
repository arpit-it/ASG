// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/views/imported_plan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_plan_test.dart' show Records, create, finding;

void main() {
  const approved = 'Approved for captured planning context';
  const localEdits = 'Only the saved plan is approved. Your edits are unsaved.';
  final reload = find.widgetWithText(TextButton, 'Reload plan');
  final save = find.widgetWithText(FilledButton, 'Save draft');
  final field = find.byType(TextField);

  for (final draft in [null, 'My local edits', '']) {
    testWidgets(
      'idle reload replaces saved approval and respects draft "$draft"',
      (tester) async {
        final records = Records();
        final owner = await create(records);
        await owner.saveDraft('Previous plan');
        await owner.decide(true);
        await tester.pumpWidget(
          MaterialApp(home: ImportedPlanScreen(controller: owner)),
        );
        await tester.pumpAndSettle();
        expect(find.text(approved), findsOneWidget);
        if (draft != null) {
          await tester.enterText(field, draft);
          await tester.pump();
          expect(find.text(approved), findsNothing);
          expect(find.text(localEdits), findsOneWidget);
        }

        final peer = await create(records);
        addTearDown(peer.dispose);
        await peer.saveDraft('Updated draft');
        expect(peer.error, isNull);
        final saved = Map.of(records.values);
        final writes = records.writes;
        await tester.ensureVisible(reload);
        await tester.tap(reload);
        await tester.pumpAndSettle();
        expect(owner.error, isNull);
        expect(owner.approved, isFalse);
        expect(find.text('Saved plan: Updated draft'), findsOneWidget);
        expect(find.text('Saved draft · not approved'), findsOneWidget);
        expect(
          tester.widget<TextField>(field).controller!.text,
          draft ?? 'Updated draft',
        );
        expect(records.values, saved);
        expect(records.writes, writes);
      },
    );
  }

  for (final failed in [true, false]) {
    for (final saving in [true, false]) {
      final action = saving ? 'Save draft' : 'Reload plan';
      final result = failed ? 'a failed' : 'an empty';
      testWidgets('$action expires after $result reload', (t) async {
        final records = Records();
        var inspections = 0;
        final owner = await create(
          records,
          inspect: (_) async {
            inspections++;
            return finding();
          },
        );
        if (failed) {
          await owner.saveDraft('Approved plan');
          await owner.decide(true);
        }
        await t.pumpWidget(
          MaterialApp(home: ImportedPlanScreen(controller: owner)),
        );
        await t.pumpAndSettle();
        if (failed) {
          expect(owner.approved, isTrue);
        } else {
          expect(owner.plan, isNull);
        }
        await t.enterText(field, 'Local edits');
        await t.pumpAndSettle();
        final target = saving ? save : reload;
        final stale = t.widget<ButtonStyleButton>(target).onPressed!;
        final previous = owner.plan;
        final saved = Map.of(records.values);
        final writes = records.writes;
        final beforeReload = inspections;
        if (failed) records.failure = 'Read unavailable';
        await t.ensureVisible(reload);
        await t.tap(reload);
        await t.pumpAndSettle();
        expect(inspections, beforeReload + 1);
        expect(owner.plan, same(previous));
        expect(owner.error != null, failed);
        records.failure = null;
        final afterReload = inspections;

        stale();
        await t.pumpAndSettle();
        expect(records.writes, writes);
        expect(inspections, afterReload);
        expect(records.values, saved);
        expect(owner.error != null, failed);
        expect(t.widget<TextField>(field).controller!.text, 'Local edits');

        await t.ensureVisible(target);
        await t.tap(target);
        await t.pumpAndSettle();
        expect(owner.error, isNull);
        expect(records.writes, writes + (saving ? 1 : 0));
        expect(inspections, afterReload + 1);
        expect(owner.approved, saving ? false : previous?.approved ?? false);
        expect(owner.plan?.text, saving ? 'Local edits' : previous?.text);
        expect(t.widget<TextField>(field).controller!.text, 'Local edits');
      });
    }
  }

  testWidgets(
    'pending and superseded reload actions cannot start another read',
    (tester) async {
      var inspections = 0;
      Completer<void>? pending;
      final records = Records();
      final owner = await create(
        records,
        inspect: (_) async {
          inspections++;
          await pending?.future;
          return finding();
        },
      );
      await owner.saveDraft('First draft');
      await tester.pumpWidget(
        MaterialApp(home: ImportedPlanScreen(controller: owner)),
      );
      await tester.pumpAndSettle();
      final stale = tester.widget<TextButton>(reload).onPressed!;
      final peer = await create(records);
      addTearDown(peer.dispose);
      await peer.saveDraft('Other session');
      await peer.decide(true);
      await tester.enterText(field, 'Local work');
      final before = inspections;
      pending = Completer<void>();
      stale();
      stale();
      await tester.pump();
      expect(inspections, before + 1);
      expect(tester.widget<TextButton>(reload).onPressed, isNull);
      pending.complete();
      await tester.pumpAndSettle();
      expect(owner.approved, isTrue);
      expect(find.text(localEdits), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, 'Local work');
      stale();
      await tester.pumpAndSettle();
      expect(inspections, before + 1);
      expect(tester.widget<TextButton>(reload).onPressed, isNotNull);
    },
  );
}
