// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/imported_advisory_history_controller.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:asg/views/imported_advisory_history_screen.dart';
import 'package:asg/views/project_source_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_advisory_history_controller_test.dart'
    show HistoryRecords, savedHistory;

void main() {
  testWidgets('history opens without inspection or source capture', (
    tester,
  ) async {
    final records = HistoryRecords()..raw = savedHistory();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ProjectSourcePanel(root: '/history', records: records),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('View saved advisory answer'));
    await tester.tap(find.text('View saved advisory answer'));
    await tester.pumpAndSettle();
    expect(find.text('Retained historical answer'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Review as plan draft'), findsNothing);
    expect(records.reads, greaterThanOrEqualTo(1));
  });
  testWidgets('replacement and removal dispose owned history controllers', (
    tester,
  ) async {
    final records = HistoryRecords();
    final first = ImportedAdvisoryHistoryController(
      root: '/history',
      store: ImportedAdvisoryStore(records),
    );
    final second = ImportedAdvisoryHistoryController(
      root: '/history',
      store: ImportedAdvisoryStore(records),
    );
    await tester.pumpWidget(
      MaterialApp(home: ImportedAdvisoryHistoryScreen(controller: first)),
    );
    await tester.pumpWidget(
      MaterialApp(home: ImportedAdvisoryHistoryScreen(controller: second)),
    );
    expect(first.isDisposed, isTrue);
    expect(second.isDisposed, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(second.isDisposed, isTrue);
  });
  testWidgets(
    'corrupt reload keeps historical answer but disables draft button',
    (t) async {
      final records = HistoryRecords()..raw = savedHistory();
      final c = ImportedAdvisoryHistoryController(
        root: '/history',
        store: ImportedAdvisoryStore(records),
        inspection: ProjectInspection(
          root: '/history',
          packageName: 'fixture',
          dartSdk: '^3.0.0',
          runners: const ['web'],
        ),
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedAdvisoryHistoryScreen(controller: c)),
      );
      expect(
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review as plan draft'),
            )
            .onPressed,
        isNotNull,
      );
      records.raw = 'PRIVATE corrupt';
      c.load();
      await t.pump();
      expect(find.text('Retained historical answer'), findsOneWidget);
      expect(
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review as plan draft'),
            )
            .onPressed,
        isNull,
      );
      expect(find.textContaining('PRIVATE'), findsNothing);
    },
  );

  for (final scenario in ['reload', 'covered', 'duplicate']) {
    testWidgets('history draft review guards $scenario', (t) async {
      final records = HistoryRecords()..raw = savedHistory();
      final c = ImportedAdvisoryHistoryController(
        root: '/history',
        store: ImportedAdvisoryStore(records),
        inspection: ProjectInspection(
          root: '/history',
          packageName: 'fixture',
          dartSdk: '^3.0.0',
          runners: const ['web'],
        ),
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedAdvisoryHistoryScreen(controller: c)),
      );

      final button = find.widgetWithText(
        OutlinedButton,
        'Review as plan draft',
      );
      VoidCallback action() => t.widget<OutlinedButton>(button).onPressed!;
      final retained = action();
      final nav = Navigator.of(t.element(button));
      final draft = find.byType(AdvisoryPlanDraftScreen, skipOffstage: false);
      if (scenario == 'reload') {
        records.raw = savedHistory().replaceFirst(
          'Retained historical answer',
          'Updated answer',
        );
        c.load();
        await t.pumpAndSettle();
        expect(c.saved!.answer, 'Updated answer');
      } else if (scenario == 'covered') {
        nav.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Cover')),
          ),
        );
        await t.pumpAndSettle();
      }
      if (scenario != 'duplicate') {
        retained();
        await t.pumpAndSettle();
        expect(draft, findsNothing);
      }
      if (scenario == 'covered') {
        nav.pop();
        await t.pumpAndSettle();
      }
      final current = action();
      current();
      current();
      await t.pumpAndSettle();
      expect(draft, findsOneWidget);
      expect(
        t.widget<AdvisoryPlanDraftScreen>(draft).controller.answer,
        same(c.saved),
      );
      await t.pumpWidget(const SizedBox());
    });
  }
}
