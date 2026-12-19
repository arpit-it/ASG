// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider, controller, tick;
import 'imported_plan_test.dart' show Records;

void main() {
  testWidgets(
    'Retry Stop disappears when another caller recovers the connection',
    (tester) async {
      final records = Records();
      final old = AdvisoryProvider()..failClose = true;
      final owner = await controller(records, old);
      await tester.runAsync(() async {
        await owner.ask('First question', confirm: (_) async => true);
        owner.dispose();
        await tick();
      });
      expect(owner.cleanupUncertain, isTrue);
      final visible = AdvisoryProvider(), other = AdvisoryProvider();
      final screen = await controller(records, visible);
      final recovery = await controller(records, other);
      addTearDown(recovery.dispose);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: screen)),
      );
      final retry = find.widgetWithText(OutlinedButton, 'Retry Stop');
      await tester.scrollUntilVisible(
        retry,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(retry, findsOneWidget);
      final stale = tester.widget<OutlinedButton>(retry).onPressed!;
      await tester.runAsync(recovery.retryStop);
      await tester.pumpAndSettle();
      expect(screen.canRetryStop, isTrue);
      final current = tester.widget<OutlinedButton>(retry).onPressed!;
      expect(current, isNot(same(stale)));
      final cancels = old.cancels;
      stale();
      await tester.pumpAndSettle();
      expect(old.cancels, cancels);
      await tester.runAsync(() async {
        current();
        await tick();
      });
      await tester.pumpAndSettle();
      expect(old.cancels, cancels + 1);
      expect(screen.canRetryStop, isTrue);
      old.failClose = false;
      await tester.runAsync(recovery.retryStop);
      await tester.pumpAndSettle();
      expect(screen.canRetryStop, isFalse);
      expect(find.textContaining('Retry Stop before'), findsNothing);
      expect(visible.calls, 0);
      expect(other.calls, 0);
      expect(old.calls, 1);
      expect(retry, findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
