// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart'
    show PublicClient, preparePublic, publicController;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;

void main() {
  for (final delay in [
    const Duration(milliseconds: 50),
    const Duration(seconds: 1),
  ]) {
    testWidgets('returning after $delay cannot revive a nested Save', (
      t,
    ) async {
      final client = PublicClient(), records = PublicRecords();
      final c = publicController(client, records);
      final root = GlobalKey<NavigatorState>();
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
      await c.inspect(preparePublic(c), confirmed: true);
      await t.pumpAndSettle();
      final before = Map.of(records.values);
      final save = find.widgetWithText(
        FilledButton,
        'Save historical selection',
      );
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      final gate = Completer<void>();
      var entered = false;
      records.beforeAuthorize = () {
        entered = true;
        return gate.future;
      };
      await t.tap(save);
      await t.pump();
      expect(entered, isTrue);
      unawaited(
        root.currentState!.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other workspace')),
          ),
        ),
      );
      await t.pump();
      await t.pump(delay);
      expect(find.text('Other workspace'), findsOneWidget);
      root.currentState!.pop();
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      gate.complete();
      await t.pumpAndSettle();
      expect(records.values, before);
      expect(c.historical, isNull);
      expect(c.canSave, isTrue);
      records.beforeAuthorize = null;
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      await t.tap(save);
      await t.pumpAndSettle();
      expect(c.historical, isNotNull);
      expect(client.requests, hasLength(1));
    });
  }
  testWidgets('parent withdrawal blocks Save before route removal', (t) async {
    final client = PublicClient(), records = PublicRecords();
    final c = publicController(client, records);
    var active = true;
    await t.pumpWidget(
      MaterialApp(
        home: PublicGitRefScreen(
          root: c.root,
          records: records,
          controller: c,
          workspaceCurrent: () => active,
        ),
      ),
    );
    await c.inspect(preparePublic(c), confirmed: true);
    await t.pumpAndSettle();
    final before = Map.of(records.values);
    final gate = Completer<void>();
    var entered = false;
    records.beforeAuthorize = () {
      entered = true;
      return gate.future;
    };
    final save = find.text('Save historical selection');
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    await t.tap(save);
    await t.pump();
    expect(entered, isTrue);
    active = false;
    gate.complete();
    await t.pumpAndSettle();
    expect(c.isDisposed, isFalse);
    expect(c.historical, isNull);
    expect(records.values, before);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('covering after commit still acknowledges saved history', (
    t,
  ) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    await c.inspect(preparePublic(c), confirmed: true);
    await t.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Save historical selection');
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    final nav = Navigator.of(t.element(save));
    final gate = Completer<void>();
    var committed = false;
    records.afterCommit = () {
      committed = true;
      return gate.future;
    };
    await t.tap(save);
    await t.pump();
    expect(committed, isTrue);
    final written = Map.of(records.values);
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other page')),
      ),
    );
    gate.complete();
    await t.pumpAndSettle();
    expect(c.historical, isNotNull);
    expect(c.error, isNull);
    expect(c.canSave, isFalse);
    expect(records.values, written);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });
  for (final closing in [false, true]) {
    final change = closing ? 'closing' : 'covering';
    testWidgets('$change branch review retires pending Save authorization', (
      t,
    ) async {
      final client = PublicClient(), records = PublicRecords();
      final c = await showBranch(t, client, records);
      await c.inspect(preparePublic(c), confirmed: true);
      await t.pumpAndSettle();
      final before = Map.of(records.values);
      final save = find.widgetWithText(
        FilledButton,
        'Save historical selection',
      );
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      final nav = Navigator.of(t.element(save));
      final gate = Completer<void>();
      var entered = false;
      records.beforeAuthorize = () {
        entered = true;
        return gate.future;
      };
      await t.tap(save);
      await t.pump();
      expect(entered, isTrue);
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other page')),
      );
      if (closing) {
        nav.pushReplacement(route);
      } else {
        nav.push(route);
      }
      // Resume before the outgoing page has been disposed.
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text('Other page'), findsOneWidget);
      expect(records.values, before);
      expect(c.historical, isNull);
      if (!closing) {
        nav.pop();
        await t.pumpAndSettle();
        expect(c.canSave, isTrue);
        records.beforeAuthorize = null;
        await t.ensureVisible(save);
        await t.pumpAndSettle();
        await t.tap(save);
        await t.pumpAndSettle();
        expect(c.historical, isNotNull);
      }
      expect(client.requests, hasLength(1));
      await t.pumpWidget(const SizedBox());
    });
  }
}
