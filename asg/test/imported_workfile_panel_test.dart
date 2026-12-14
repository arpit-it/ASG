// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_head_index_read_journal.dart';
import 'package:asg/services/imported_head_index_read_journal_store.dart';
import 'package:asg/views/imported_head_index_panel.dart';
import 'package:asg/views/imported_head_index_read_history.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/services/imported_workfile_read_journal_store.dart';
import 'package:asg/models/imported_workfile_read_journal.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/views/imported_workfile_panel.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_workfile_controller_test.dart';
import 'imported_workfile_comparison_test.dart' show workfileObservationData;

void main() {
  testWidgets('observed names preserve input without reading files', (
    tester,
  ) async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final host = WorkfileHost();
    final c = workfileController(r, host, index);
    final key = GlobalKey<ImportedWorkfilePanelState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkfilePanel(
              key: key,
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'lib/manual.dart');
    expect(
      key.currentState!.addObservedPath('lib/main.dart'),
      contains('Added'),
    );
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'lib/manual.dart\nlib/main.dart');
    expect(
      key.currentState!.addObservedPath('lib/main.dart'),
      contains('already'),
    );
    key.currentState!.addObservedPath('test/a.dart');
    key.currentState!.addObservedPath('test/b.dart');
    final full = field.controller!.text;
    expect(key.currentState!.addObservedPath('test/c.dart'), contains('four'));
    expect(field.controller!.text, full);
    expect(host.calls, 0);
    expect(
      r.updatesSeen.every(
        (m) => m.keys.every(
          (key) => key == ImportedWorkfileReadJournalStore.key('/project'),
        ),
      ),
      true,
    );
    await tester.enterText(find.byType(TextField), 'lib/main.dart');
    await tester.tap(find.text('Review selected-file read'));
    await tester.pumpAndSettle();
    expect(
      key.currentState!.addObservedPath('test/a.dart'),
      contains('Finish or cancel'),
    );
    expect(field.controller!.text, 'lib/main.dart');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final replacement = workfileController(r, WorkfileHost(), index);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkfilePanel(
              key: key,
              root: '/other',
              records: r,
              index: index,
              controller: replacement,
            ),
          ),
        ),
      ),
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    final disposedState = key.currentState!;
    await tester.pumpWidget(const SizedBox());
    expect(
      disposedState.addObservedPath('lib/late.dart'),
      contains('Finish or cancel'),
    );
    expect(tester.takeException(), isNull);
    index.dispose();
  });

  testWidgets(
    'startup and cancelled consent never read; confirmed selection shows separate comparisons',
    (tester) async {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = WorkfileHost();
      final c = workfileController(r, h, index);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkfilePanel(
                root: '/project',
                records: r,
                index: index,
                controller: c,
              ),
            ),
          ),
        ),
      );
      expect(h.calls, 0);
      await tester.enterText(find.byType(TextField), 'lib/main.dart');
      await tester.tap(find.text('Review selected-file read'));
      await tester.pumpAndSettle();
      expect(find.text('Compare selected working files?'), findsOneWidget);
      expect(h.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await tester.tap(find.text('Review selected-file read'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Compare files'));
      await tester.pumpAndSettle();
      expect(h.calls, 1);
      expect(find.text('Completed selected-file comparison'), findsOneWidget);
      expect(find.text('Raw bytes: match index declaration'), findsOneWidget);
      expect(
        find.text('Executable bit: matches index declaration'),
        findsOneWidget,
      );
      expect(
        r.updatesSeen.every(
          (m) => m.keys.every(
            (key) => key == ImportedWorkfileReadJournalStore.key('/project'),
          ),
        ),
        true,
      );
      await tester.pumpWidget(const SizedBox());
      index.dispose();
    },
  );
  testWidgets('changed runtime while consent open prevents any read', (
    tester,
  ) async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost();
    final c = workfileController(r, h, index);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkfilePanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'lib/main.dart');
    await tester.tap(find.text('Review selected-file read'));
    await tester.pumpAndSettle();
    r.values['studio.runtimeSetup.v1'] = 'changed';
    await tester.tap(find.text('Compare files'));
    await tester.pumpAndSettle();
    expect(h.calls, 0);
    expect(c.observationCurrent, false);
    expect(
      find.textContaining('Previous evidence is historical'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    index.dispose();
  });
  testWidgets('delayed read exposes Stop and never publishes late completion', (
    tester,
  ) async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost()..gate = Completer();
    final c = workfileController(r, h, index);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkfilePanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'lib/main.dart');
    await tester.tap(find.text('Review selected-file read'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compare files'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(h.calls, 1);
    expect(find.text('Stop file comparison'), findsOneWidget);
    await tester.tap(find.text('Stop file comparison'));
    await tester.pumpAndSettle();
    expect(c.observation, null);
    expect(c.busy, false);
    await tester.pumpWidget(const SizedBox());
    index.dispose();
  });
  testWidgets('refused retry retains previous dated comparison as historical', (
    tester,
  ) async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost();
    final c = workfileController(r, h, index);
    var request = await c.prepare(['lib/main.dart']);
    await c.inspect(request!, confirmed: true);
    request = await c.prepare(['lib/main.dart']);
    h.gate = Completer();
    final pending = c.inspect(request!, confirmed: true);
    await tester.pump();
    h.gate!.complete(
      ImportedWorkfileObservation.fromJson(
        jsonEncode({
          ...workfileObservationData(request),
          'status': 'refused',
          'reason': 'changed',
          'index_sha256': null,
          'files': <Object>[],
        }),
        request: request,
      ),
    );
    await pending;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkfilePanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    expect(
      find.text('Previous selected-file comparison — historical'),
      findsOneWidget,
    );
    expect(
      find.textContaining('No selected-file comparisons were accepted'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    index.dispose();
  });
  testWidgets(
    'unsupported narrow scaled panel remains readable with action disabled',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = WorkfileHost()..available = false;
      final c = workfileController(r, h, index);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkfilePanel(
                root: '/project',
                records: r,
                index: index,
                controller: c,
              ),
            ),
          ),
        ),
      );
      expect(
        find.text('Selected-file comparison is unavailable on this platform.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review selected-file read'),
            )
            .onPressed,
        null,
      );
      expect(tester.takeException(), null);
      expect(h.calls, 0);
      await tester.pumpWidget(const SizedBox());
      index.dispose();
    },
  );
  testWidgets('observed narrow scaled fingerprints and paths do not overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost();
    final c = workfileController(r, h, index);
    final request = await c.prepare(['lib/main.dart']);
    await c.inspect(request!, confirmed: true);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkfilePanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Selected-file fingerprints'));
    await tester.tap(find.text('Selected-file fingerprints'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Working-file SHA-256:'), findsOneWidget);
    expect(tester.takeException(), null);
    await tester.pumpWidget(const SizedBox());
    index.dispose();
  });
  testWidgets(
    'restored comparison history is visible with no current index or in-memory last result',
    (t) async {
      t.view.physicalSize = const Size(320, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await baseline.indexRecords();
      final key = ImportedWorkfileReadJournalStore.key('/project');
      final journal =
          ImportedWorkfileReadJournal.empty(
            InspectedFolderStore.workspaceId('/project'),
          ).reserve(
            comparisonId: 'a' * 32,
            requestDigest: 'b' * 64,
            indexRequestDigest: 'c' * 64,
            indexObservationDigest: 'd' * 64,
            inputDigest: 'e' * 64,
            selectedCount: 1,
            linked: false,
            startedAt: DateTime.utc(2026),
          );
      r.values[key] = journal.encode();
      final index = baseline.indexController(
        r,
        baseline.IndexHost()..available = false,
      );
      final host = WorkfileHost()..available = false;
      final c = workfileController(r, host, index);
      final before = Map.of(r.values), writes = r.updatesSeen.length;
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkfilePanel(
                root: '/project',
                records: r,
                index: index,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(c.lastObserved, isNull);
      expect(c.index.observationCurrent, false);
      expect(
        find.text('Previous file-comparison attempts — history only'),
        findsOneWidget,
      );
      await t.ensureVisible(
        find.text('Previous file-comparison attempts — history only'),
      );
      await t.tap(
        find.text('Previous file-comparison attempts — history only'),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Reload session history'));
      await t.tap(find.text('Reload session history'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Comparison 1 · reserved'));
      await t.tap(find.text('Comparison 1 · reserved'));
      await t.pumpAndSettle();
      expect(
        find.text(
          'Completion was not recorded; whether the helper started, finished or cleaned up cannot be determined from this history.',
        ),
        findsOneWidget,
      );
      expect(host.calls, 0);
      expect(c.observationCurrent, false);
      expect(c.resultRequest, isNull);
      expect(r.values, before);
      expect(r.updatesSeen.length, writes);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      index.dispose();
    },
  );
  testWidgets(
    'unavailable current index still exposes private corrupt-history error and read-only reload',
    (t) async {
      final r = await baseline.indexRecords();
      final index = baseline.indexController(
        r,
        baseline.IndexHost()..available = false,
      );
      final host = WorkfileHost()..available = false,
          c = workfileController(r, host, index);
      r.values[ImportedWorkfileReadJournalStore.key('/project')] =
          'PRIVATE_BAD_HISTORY';
      final before = Map.of(r.values);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkfilePanel(
                root: '/project',
                records: r,
                index: index,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.text('Previous file-comparison attempts — history only'),
        findsOneWidget,
      );
      await t.tap(
        find.text('Previous file-comparison attempts — history only'),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Its bytes are preserved'), findsOneWidget);
      expect(find.textContaining('PRIVATE_BAD'), findsNothing);
      await t.ensureVisible(find.text('Reload session history'));
      await t.tap(find.text('Reload session history'));
      await t.pumpAndSettle();
      expect(r.values, before);
      expect(host.calls, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      index.dispose();
    },
  );

  testWidgets(
    'cold parent exposes declared-object section without current workfile evidence',
    (t) async {
      final r = await baseline.indexRecords();
      final index = baseline.indexController(
        r,
        baseline.IndexHost()..available = false,
      );
      final c = workfileController(r, WorkfileHost()..available = false, index);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkfilePanel(
                root: '/project',
                records: r,
                index: index,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(c.lastObserved, isNull);
      expect(find.text('Declared-object read'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      index.dispose();
    },
  );

  for (final corrupt in [false, true]) {
    testWidgets(
      'REAL cold parent reaches scoped declared-object history and reload corrupt=$corrupt',
      (t) async {
        t.view.physicalSize = const Size(320, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final r = await baseline.indexRecords();
        final key = ImportedHeadIndexReadJournalStore.key('/project');
        final j =
            ImportedHeadIndexReadJournal.empty(
              InspectedFolderStore.workspaceId('/project'),
            ).reserve(
              readId: 'a' * 32,
              requestDigest: '1' * 64,
              inputDigest: '2' * 64,
              workfileRequestDigest: '3' * 64,
              workfileObservationDigest: '4' * 64,
              selectedCount: 1,
              linked: false,
              startedAt: DateTime.utc(2026),
            );
        r.values[key] = corrupt ? 'PRIVATE_CORRUPT_HEAD_HISTORY' : j.encode();
        final index = baseline.indexController(
              r,
              baseline.IndexHost()..available = false,
            ),
            host = WorkfileHost()..available = false;
        final c = workfileController(r, host, index),
            before = Map.of(r.values),
            writes = r.updatesSeen.length;
        await t.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: ImportedWorkfilePanel(
                  root: '/project',
                  records: r,
                  index: index,
                  controller: c,
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(c.lastObserved, isNull);
        await t.ensureVisible(find.text('Declared-object read'));
        await t.tap(find.text('Declared-object read'));
        await t.pumpAndSettle();
        final panel = find.byType(ImportedHeadIndexPanel),
            history = find.descendant(
              of: panel,
              matching: find.byType(ImportedHeadIndexReadHistory),
            );
        expect(history, findsOneWidget);
        final title = find.descendant(
          of: history,
          matching: find.text(
            'Previous declared-object attempts — history only',
          ),
        );
        await t.ensureVisible(title);
        await t.tap(title);
        await t.pumpAndSettle();
        final reload = find.descendant(
          of: history,
          matching: find.widgetWithText(TextButton, 'Reload session history'),
        );
        await t.ensureVisible(reload);
        await t.tap(reload);
        await t.pumpAndSettle();
        if (corrupt) {
          expect(
            find.descendant(
              of: history,
              matching: find.textContaining('Its bytes are preserved'),
            ),
            findsOneWidget,
          );
        } else {
          expect(
            find.descendant(
              of: history,
              matching: find.text('Object read 1 · reserved'),
            ),
            findsOneWidget,
          );
        }
        expect(find.textContaining('PRIVATE_CORRUPT'), findsNothing);
        final animated = find.descendant(
          of: panel,
          matching: find.byWidgetPredicate(
            (w) =>
                w is AnimatedBuilder &&
                w.animation is ImportedHeadIndexController,
          ),
        );
        final head =
            t.widget<AnimatedBuilder>(animated.first).animation
                as ImportedHeadIndexController;
        expect(head.commonRoot, isEmpty);
        expect(head.resultRequest, isNull);
        expect(head.confirming, false);
        expect(head.canPrepare, false);
        expect(head.observationCurrent, false);
        expect(head.store.readBusy, false);
        expect(host.calls, 0);
        expect(r.values, before);
        expect(r.updatesSeen.length, writes);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await t.pump();
        index.dispose();
      },
    );
  }
}
