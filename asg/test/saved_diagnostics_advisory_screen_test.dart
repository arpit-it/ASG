// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:asg/views/imported_linked_dart_diagnostics_screen.dart';

import 'imported_linked_dart_diagnostics_controller_test.dart' as diagnostics;
import 'imported_linked_dart_diagnostics_test.dart' show Fixture;
import 'imported_linked_dart_diagnostics_store_test.dart'
    show recordsForDiagnosticFixture;

import 'saved_diagnostics_advisory_test.dart' show advisoryFixture;

void main() {
  testWidgets('narrow dialog discloses findings before sending', (t) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final f = advisoryFixture();
    await t.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: f.controller)),
    );
    await t.scrollUntilVisible(
      find.byType(TextField),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.enterText(find.byType(TextField), 'Explain findings');
    await t.scrollUntilVisible(
      find.text('Review and send question'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Review and send question'));
    await t.pumpAndSettle();
    expect(
      find.textContaining('saved selected source and diagnostic findings'),
      findsOneWidget,
    );
    expect(f.provider.calls, 0);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(f.provider.calls, 0);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'only a current saved diagnostics button opens advisory without sending',
    (t) async {
      final f = advisoryFixture();
      final fixture = Fixture();
      f.records.values.addAll(recordsForDiagnosticFixture(fixture).values);
      final host = diagnostics.Host();
      final c = diagnostics.controller(f.records, host, fixture: fixture);
      addTearDown(c.dispose);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('Ask about saved observation'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      for (final label in [
        'Reload saved history',
        'Reload current comparison',
      ]) {
        final target = find.widgetWithText(OutlinedButton, label);
        await t.scrollUntilVisible(
          target,
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        final reload = t.widget<OutlinedButton>(target).onPressed!;
        final navigator = Navigator.of(t.element(target));
        final before = c.savedObservation!;
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        );
        await t.pumpAndSettle();
        reload();
        await t.pumpAndSettle();
        expect(identical(c.savedObservation, before), isTrue, reason: label);
        navigator.pop();
        await t.pumpAndSettle();
        t.widget<OutlinedButton>(target).onPressed!();
        await t.pumpAndSettle();
        expect(c.savedObservation, isNotNull);
        expect(c.savedObservation, isNot(same(before)), reason: label);
      }
      await t.scrollUntilVisible(
        find.text('Ask about saved observation'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final button = find.widgetWithText(
        OutlinedButton,
        'Ask about saved observation',
      );
      final previous = t.widget<OutlinedButton>(button).onPressed!;
      final navigator = Navigator.of(t.element(button));
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
      await t.pumpAndSettle();
      previous();
      await t.pumpAndSettle();
      expect(find.byType(ImportedAdvisoryScreen), findsNothing);
      navigator.pop();
      await t.pumpAndSettle();

      final saved = c.savedObservation!;
      await c.reloadSavedObservation();
      await t.pumpAndSettle();
      expect(c.savedObservation, isNot(same(saved)));
      previous();
      await t.pumpAndSettle();
      expect(find.byType(ImportedAdvisoryScreen), findsNothing);
      await t.ensureVisible(button);
      await t.tap(find.text('Ask about saved observation'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedAdvisoryScreen), findsOneWidget);
      expect(find.textContaining('Observation SHA-256:'), findsOneWidget);
      expect(f.provider.calls, 0);
      expect(t.takeException(), isNull);
    },
  );
}
