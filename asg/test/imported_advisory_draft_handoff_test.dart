// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider, controller;
import 'imported_plan_test.dart' show Records;

void main() {
  for (final covered in [false, true]) {
    final reason = covered ? 'a covering route' : 'a newer saved answer';
    testWidgets('draft review ignores retained action after $reason', (
      tester,
    ) async {
      final provider = AdvisoryProvider();
      final c = await controller(Records(), provider);
      final nav = GlobalKey<NavigatorState>();
      Future<void> save(String label) async {
        provider.text = 'Answer $label';
        await tester.runAsync(
          () => c.ask('Question $label', confirm: (_) async => true),
        );
        await tester.pumpAndSettle();
        expect(c.saved?.answer, provider.text);
      }

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: ImportedAdvisoryScreen(controller: c),
        ),
      );
      final review = find.widgetWithText(
        OutlinedButton,
        'Review as plan draft',
      );
      final draft = find.byType(AdvisoryPlanDraftScreen, skipOffstage: false);
      Future<VoidCallback> action() async {
        await tester.scrollUntilVisible(
          review,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        return tester.widget<OutlinedButton>(review).onPressed!;
      }

      await save('A');
      final retained = await action();
      if (covered) {
        nav.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
        await tester.pumpAndSettle();
      } else {
        await save('B');
      }
      retained();
      await tester.pumpAndSettle();
      expect(draft, findsNothing);
      if (covered) {
        expect(find.text('Other page'), findsOneWidget);
        nav.currentState!.pop();
        await tester.pumpAndSettle();
        await save('B');
      }
      final current = await action();
      current();
      current();
      await tester.pumpAndSettle();
      expect(draft, findsOneWidget);
      expect(
        tester.widget<AdvisoryPlanDraftScreen>(draft).controller.answer,
        same(c.saved),
      );
      expect(provider.calls, 2);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
