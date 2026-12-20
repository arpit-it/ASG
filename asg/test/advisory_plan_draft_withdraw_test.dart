// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'advisory_plan_draft_store_test.dart' show draftFixture;
import 'imported_linked_commit_context_test.dart' show planningInspection;

void main() {
  for (final scenario in ['idle', 'later save', 'current withdrawal']) {
    testWidgets('draft withdrawal after a failed write: $scenario', (t) async {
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
      final selected = c.selection;
      expect(selected, isNotNull);
      Future<VoidCallback> withdrawButton() async {
        final button = find.widgetWithText(
          TextButton,
          'Withdraw draft confirmation',
        );
        await t.scrollUntilVisible(
          button,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        return t.widget<TextButton>(button).onPressed!;
      }

      final failed = Completer<void>();
      f.records.beforeWrite = () async {
        await failed.future;
        throw StateError('Supplied write failure');
      };
      final initial = c.save(consent: true);
      await t.pumpAndSettle();
      final retained = await withdrawButton();
      failed.complete();
      await initial;
      await t.pumpAndSettle();
      expect(c.error, isNotNull);
      expect(f.records.values, before);
      if (scenario == 'idle') {
        retained();
        expect(c.selection, same(selected));
        expect(f.records.values, before);
      } else {
        final gate = Completer<void>();
        f.records.beforeWrite = () => gate.future;
        final pending = c.save(consent: true);
        await t.pumpAndSettle();
        final current = await withdrawButton();
        if (scenario == 'later save') {
          retained();
        } else {
          current();
        }
        gate.complete();
        await pending;
        if (scenario == 'later save') {
          expect(c.saved?.approved, isFalse);
          expect(c.saved?.text, selected!.text);
        } else {
          expect(c.saved, isNull);
          expect(f.records.values, before);
        }
      }
      await t.pumpWidget(const SizedBox());
    });
  }
}
