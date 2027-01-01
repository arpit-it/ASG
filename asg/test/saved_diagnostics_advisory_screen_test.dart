// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:asg/models/imported_advisory_record.dart';
import 'package:asg/models/imported_advisory_request.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/saved_diagnostics_advisory_context.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:asg/views/imported_linked_dart_diagnostics_screen.dart';

import 'imported_linked_dart_diagnostics_controller_test.dart' as diagnostics;
import 'imported_linked_dart_diagnostics_test.dart' show Fixture;
import 'imported_linked_dart_diagnostics_store_test.dart'
    show recordsForDiagnosticFixture;

import 'saved_diagnostics_advisory_test.dart' show advisoryFixture;
import 'saved_linked_dart_observation_store_test.dart' show linkedSavedFixture;

void main() {
  testWidgets(
    'diagnostic draft requires an answer for the displayed observation',
    (t) async {
      final f = advisoryFixture();
      final c = f.controller;
      final key = ImportedAdvisoryStore.key(c.inspection.root);
      Future<void> reload(
        SavedDiagnosticsAdvisoryContext context,
        String answer,
      ) async {
        final request = ImportedAdvisoryRequest.prepare(
          question: 'Explain these findings',
          context: context,
          config: const LocalModelConfig(),
        );
        final record = ImportedAdvisoryRecord.complete(
          request,
          answer,
          request.config.model,
        );
        expect(record.root, c.inspection.root);
        f.records.values[key] = record.encode();
        await c.load();
        await t.pumpAndSettle();
      }

      await t.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
      );
      await reload(f.context, 'Matching answer');
      final review = find.widgetWithText(
        OutlinedButton,
        'Review as plan draft',
      );
      Future<VoidCallback?> action() async {
        await t.scrollUntilVisible(
          review,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        return t.widget<OutlinedButton>(review).onPressed;
      }

      final retained = (await action())!;
      await reload(
        SavedDiagnosticsAdvisoryContext(linkedSavedFixture(status: 'issues')),
        'Different findings',
      );
      final previous = f.records.values[key];
      expect(c.saved?.answer, 'Different findings');
      expect(c.canAsk, isTrue);
      expect(
        () => AdvisoryPlanDraftController.fromAdvisory(c),
        throwsStateError,
      );
      expect(await action(), isNull);
      expect(find.textContaining('different context'), findsOneWidget);
      retained();
      await t.pumpAndSettle();
      expect(find.byType(AdvisoryPlanDraftScreen), findsNothing);
      expect(f.records.values[key], previous);
      await reload(f.context, 'New matching answer');
      (await action())!();
      await t.pumpAndSettle();
      final draft = t.widget<AdvisoryPlanDraftScreen>(
        find.byType(AdvisoryPlanDraftScreen),
      );
      expect(draft.controller.answer.answer, 'New matching answer');
      expect(f.provider.calls, 0);
      expect(f.records.saves, 0);
    },
  );
  testWidgets('incomplete URI guidance is visible before advisory consent', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final f = advisoryFixture(status: 'incomplete');
    await t.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: f.controller)),
    );
    await t.pumpAndSettle();
    final warning = find.textContaining(
      'Check the full project before changing imports.',
    );
    expect(warning, findsOneWidget);
    final scrollable = find.byType(Scrollable).first;
    final input = find.byType(TextField);
    await t.scrollUntilVisible(input, 200, scrollable: scrollable);
    await t.enterText(input, 'Explain the missing import');
    final review = find.text('Review and send question');
    await t.scrollUntilVisible(review, 150, scrollable: scrollable);
    await t.tap(review);
    await t.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(AlertDialog), matching: warning),
      findsOneWidget,
    );
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(f.provider.calls, 0);
    expect(f.records.saves, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('narrow dialog discloses findings before sending', (t) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final f = advisoryFixture();
    await t.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: f.controller)),
    );
    expect(
      find.textContaining('Check the full project before changing imports.'),
      findsNothing,
    );
    final source = f.context.saved.request.comparison;
    final details = [
      'Saved file: ${source.selectedPath}',
      'Source commit: ${source.commit}',
      'Edited file SHA-256: ${source.afterHash}',
    ];
    for (final label in details) {
      expect(find.text(label), findsOneWidget);
    }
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
    for (final label in details) {
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
    }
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
