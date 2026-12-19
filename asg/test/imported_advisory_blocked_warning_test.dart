// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/views/imported_advisory_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider, controller, tick;
import 'imported_plan_test.dart' show Records;

void main() {
  for (final release in [
    'external recovery',
    'dismissed confirmation',
    'closed owner',
  ]) {
    final recover = release == 'external recovery';
    final closed = release == 'closed owner';
    testWidgets('blocked warning expires after $release', (tester) async {
      final records = Records();
      final original = AdvisoryProvider()..failClose = recover;
      final owner = await controller(records, original);
      final reply = Completer<bool>();
      final pending = owner.ask(
        'First question',
        confirm: (_) => recover ? Future.value(true) : reply.future,
      );
      if (recover) {
        await tester.runAsync(() async {
          await pending;
          owner.dispose();
          await tick();
        });
        expect(owner.cleanupUncertain, isTrue);
      } else {
        if (!closed) addTearDown(owner.dispose);
      }
      final visible = AdvisoryProvider(), other = AdvisoryProvider();
      final screen = await controller(records, visible);
      final next = await controller(records, other);
      addTearDown(next.dispose);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: screen)),
      );
      await screen.ask('Blocked question', confirm: (_) async => true);
      await tester.pumpAndSettle();
      final warning = find.byWidgetPredicate(
        (w) =>
            w is SelectableText &&
            (w.data?.contains('owns its app connection') ?? false),
      );
      await tester.scrollUntilVisible(
        warning,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(warning, findsOneWidget);
      if (recover) {
        original.failClose = false;
        await tester.runAsync(next.retryStop);
      } else if (closed) {
        owner.dispose();
      } else {
        reply.complete(false);
        await pending;
      }
      await tester.pumpAndSettle();
      final remaining = warning.evaluate().length;
      final later = Completer<bool>();
      final question = next.ask('Later question', confirm: (_) => later.future);
      await tester.pumpAndSettle();
      if (closed) {
        reply.complete(true);
        await pending;
        await tester.pumpAndSettle();
        expect(next.busy, isTrue);
      }
      final resurfaced = warning.evaluate().length;
      later.complete(false);
      await question;
      expect(original.calls, recover ? 1 : 0);
      expect(visible.calls, 0);
      expect(other.calls, 0);
      expect([remaining, resurfaced], [0, 0]);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
