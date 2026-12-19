// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider, controller;
import 'imported_plan_test.dart' show Records;

void main() {
  testWidgets('retained Retry Stop cannot release a later failed cleanup', (
    tester,
  ) async {
    final provider = AdvisoryProvider();
    final c = await controller(Records(), provider);
    await tester.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
    );
    final retry = find.widgetWithText(OutlinedButton, 'Retry Stop');

    Future<VoidCallback> failCleanup(String question) async {
      provider.failClose = true;
      await tester.runAsync(() => c.ask(question, confirm: (_) async => true));
      await tester.pumpAndSettle();
      expect(c.cleanupUncertain, isTrue);
      await tester.scrollUntilVisible(
        retry,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      provider.failClose = false;
      return tester.widget<OutlinedButton>(retry).onPressed!;
    }

    Future<void> invoke(VoidCallback action) async {
      await tester.runAsync(() async {
        action();
        await Future<void>.delayed(Duration.zero);
      });
    }

    final previous = await failCleanup('First question');
    await invoke(previous);
    await tester.pumpAndSettle();
    expect(c.canAsk, isTrue);

    final current = await failCleanup('Second question');
    final cancels = provider.cancels;
    await invoke(previous);
    await tester.pumpAndSettle();
    expect(c.cleanupUncertain, isTrue);
    expect(c.canAsk, isFalse);
    expect(provider.cancels, cancels);

    await invoke(current);
    await tester.pumpAndSettle();
    expect(c.cleanupUncertain, isFalse);
    expect(c.canAsk, isTrue);
    expect(provider.cancels, cancels + 1);
    expect(provider.calls, 2);
    await tester.pumpWidget(const SizedBox());
  });
}
