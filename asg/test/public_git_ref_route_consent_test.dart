// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart'
    show PublicClient, publicController;
import 'public_git_ref_screen_test.dart' show showBranch, fillPublic;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;

void main() {
  for (final change in [
    'closing',
    'covering',
    'preparing',
    'dispatching',
    'covering the outer route of',
  ]) {
    final closing = change == 'closing';
    testWidgets('$change the branch page after consent prevents dispatch', (
      t,
    ) async {
      final client = PublicClient(), records = PublicRecords();
      final nested = change == 'covering the outer route of';
      final root = GlobalKey<NavigatorState>();
      final c = nested
          ? publicController(client, records)
          : await showBranch(t, client, records);
      if (nested) {
        await t.pumpWidget(
          MaterialApp(
            navigatorKey: root,
            home: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => PublicGitRefScreen(
                  root: c.root,
                  records: records,
                  controller: c,
                ),
              ),
            ),
          ),
        );
        await fillPublic(t);
        await t.pumpAndSettle();
      }
      final before = Map.of(records.values);
      final nav = nested
          ? root.currentState!
          : Navigator.of(t.element(find.byType(PublicGitRefScreen)));
      Future<void> review() async {
        final button = find.text('Review public branch');
        await t.ensureVisible(button);
        await t.tap(button);
        await t.pumpAndSettle();
      }

      final read = find.widgetWithText(FilledButton, 'Read public branch');
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other page')),
      );
      var moved = false;
      void navigate() {
        if (moved) return;
        moved = true;
        if (closing) {
          nav.pushReplacement(route);
        } else {
          nav.push(route);
        }
      }

      void listener() {
        if ((change == 'preparing' && c.confirming) ||
            (change == 'dispatching' && c.busy)) {
          navigate();
        }
      }

      c.addListener(listener);
      await review();
      if (change != 'preparing') {
        t.widget<FilledButton>(read).onPressed!();
        if (change != 'dispatching') navigate();
      }
      await t.pump();
      expect(c.confirming, isFalse);

      await t.pumpAndSettle();
      expect(read, findsNothing);
      expect(find.text('Other page'), findsOneWidget);
      expect(client.requests, isEmpty);
      expect(records.values, before);
      if (!closing) {
        nav.pop();
        await t.pumpAndSettle();
        await review();
        await t.tap(read);
        await t.pumpAndSettle();
        expect(client.requests, hasLength(1));
        expect(c.canSave, isTrue);
      }
      await t.pumpWidget(const SizedBox());
    });
  }
}
