// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'advisory_plan_draft_store_test.dart' show draftFixture;
import 'imported_linked_commit_context_test.dart' show planningInspection;

void main() {
  testWidgets('failed draft write requires a fresh Save action', (t) async {
    final f = draftFixture();
    final before = Map.of(f.records.values);
    final owner = AdvisoryPlanDraftController(
      inspection: planningInspection(),
      answer: f.answer,
      store: f.store,
    );
    await t.pumpWidget(
      MaterialApp(home: AdvisoryPlanDraftScreen(controller: owner)),
    );
    await t.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Save unapproved draft');
    await t.scrollUntilVisible(
      save,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    final previous = t.widget<FilledButton>(save).onPressed!;
    f.records.beforeWrite = () async =>
        throw StateError('Supplied disk failure');
    previous();
    await t.pumpAndSettle();
    expect(owner.error, isNotNull);
    f.records.beforeWrite = null;
    previous();
    await t.pumpAndSettle();
    expect(owner.saved, isNull);
    expect(f.records.values, before);
    t.widget<FilledButton>(save).onPressed!();
    await t.pumpAndSettle();
    expect(owner.saved!.approved, isFalse);
    await t.pumpWidget(const SizedBox());
  });
  for (final covered in [false, true]) {
    for (final save in [false, true]) {
      final action = save ? 'Save unapproved draft' : 'Cancel';
      final reason = covered ? 'covered route' : 'replaced controller';
      testWidgets('retained $action ignores $reason', (t) async {
        final a = draftFixture(), b = draftFixture(answer: 'Second answer');
        final beforeA = Map.of(a.records.values),
            beforeB = Map.of(b.records.values);
        final first = AdvisoryPlanDraftController(
          inspection: planningInspection(),
          answer: a.answer,
          store: a.store,
        );
        final current = covered
            ? first
            : AdvisoryPlanDraftController(
                inspection: planningInspection(),
                answer: b.answer,
                store: b.store,
              );
        final nav = GlobalKey<NavigatorState>();
        final displayed = ValueNotifier(first);
        addTearDown(displayed.dispose);
        await t.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            home: const Scaffold(body: Text('Home')),
          ),
        );
        nav.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => ValueListenableBuilder<AdvisoryPlanDraftController>(
              valueListenable: displayed,
              builder: (_, owner, _) =>
                  AdvisoryPlanDraftScreen(controller: owner),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> reveal(String label) => t.scrollUntilVisible(
          find.text(label),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await reveal(action);
        final retained = save
            ? t
                  .widget<FilledButton>(
                    find.widgetWithText(FilledButton, action),
                  )
                  .onPressed!
            : t
                  .widget<TextButton>(find.widgetWithText(TextButton, action))
                  .onPressed!;
        if (covered) {
          nav.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          );
        } else {
          displayed.value = current;
        }
        await t.pumpAndSettle();
        final selection = current.selection;
        expect(selection, isNotNull);
        retained();
        await t.pumpAndSettle();
        expect(current.saved, isNull);
        expect(current.selection, same(selection));
        expect(a.records.values, beforeA);
        expect(b.records.values, beforeB);
        if (covered) {
          expect(find.text('Other page'), findsOneWidget);
          nav.currentState!.pop();
          await t.pumpAndSettle();
        }
        await reveal('Save unapproved draft');
        await Scrollable.ensureVisible(
          t.element(find.text('Save unapproved draft')),
          alignment: 0.5,
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Save unapproved draft').hitTestable());
        await t.pumpAndSettle();
        expect(current.saved!.approved, isFalse);
        await t.pumpWidget(const SizedBox());
      });
    }
  }
}
