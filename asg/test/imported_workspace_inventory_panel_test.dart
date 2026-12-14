// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/imported_workspace_inventory_read_journal_store.dart';
import 'package:asg/models/imported_workspace_inventory_read_journal.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:asg/views/imported_workspace_inventory_panel.dart';
import 'package:asg/views/imported_index_panel.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_workspace_inventory_controller_test.dart';
import 'imported_workspace_inventory_observation_test.dart'
    show inventoryObservationData;

void main() {
  testWidgets(
    'saved file search is case insensitive, clearable and never rereads',
    (tester) async {
      tester.view.physicalSize = const Size(360, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = InventoryHost();
      final c = inventoryController(r, h, index);
      final request = await c.prepare(['lib']);
      await c.inspect(request!, confirmed: true);
      final saved = Map.of(r.values);
      final observation = c.observation;
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkspaceInventoryPanel(
                root: '/project',
                records: r,
                index: index,
                controller: c,
                onFileSelected: (path) {
                  selected = path;
                  return "Added to form only";
                },
              ),
            ),
          ),
        ),
      );
      final add = find.text('Add lib/main.dart to file review');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(selected, 'lib/main.dart');
      expect(find.text('Added to form only'), findsOneWidget);
      expect(find.text('Add lib/new.dart to file review'), findsNothing);
      expect(h.calls, 1);
      expect(r.values, saved);
      final filter = find.widgetWithText(
        TextField,
        'Filter observed file names',
      );
      await tester.ensureVisible(filter);
      await tester.enterText(filter, ' MAIN.DART ');
      await tester.pumpAndSettle();
      expect(find.text('Showing 1 of 2 observed file names'), findsOneWidget);
      expect(find.text('lib/main.dart — indexed declaration'), findsOneWidget);
      expect(
        find.text('lib/new.dart — not declared by this index'),
        findsNothing,
      );
      await tester.enterText(filter, 'absent');
      await tester.pumpAndSettle();
      expect(find.text('Showing 0 of 2 observed file names'), findsOneWidget);
      expect(
        find.textContaining('No observed file names match'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byTooltip('Clear file filter'));
      await tester.tap(find.byTooltip('Clear file filter'));
      await tester.pumpAndSettle();
      expect(find.text('Showing 2 of 2 observed file names'), findsOneWidget);
      expect(
        find.text('lib/new.dart — not declared by this index'),
        findsOneWidget,
      );
      expect(c.observation, same(observation));
      expect(r.values, saved);
      expect(h.calls, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      index.dispose();
    },
  );
  testWidgets(
    'startup and cancelled consent never read; confirmed selection shows separate comparisons',
    (tester) async {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = InventoryHost();
      final c = inventoryController(r, h, index);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkspaceInventoryPanel(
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
      await tester.enterText(find.byType(TextField), 'lib');
      await tester.tap(find.text('Review scoped name read'));
      await tester.pumpAndSettle();
      expect(find.text('Read scoped workspace names?'), findsOneWidget);
      expect(h.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await tester.tap(find.text('Review scoped name read'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read names'));
      await tester.pumpAndSettle();
      expect(h.calls, 1);
      expect(find.text('Completed scoped name read'), findsOneWidget);
      expect(find.text('lib/main.dart — indexed declaration'), findsOneWidget);
      expect(
        find.text('lib/new.dart — not declared by this index'),
        findsOneWidget,
      );
      expect(
        r.updatesSeen.every(
          (m) => m.keys.every(
            (key) =>
                key ==
                ImportedWorkspaceInventoryReadJournalStore.key('/project'),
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
    final h = InventoryHost();
    final c = inventoryController(r, h, index);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkspaceInventoryPanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'lib');
    await tester.tap(find.text('Review scoped name read'));
    await tester.pumpAndSettle();
    r.values['studio.runtimeSetup.v1'] = 'changed';
    await tester.tap(find.text('Read names'));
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
    final h = InventoryHost()..gate = Completer();
    final c = inventoryController(r, h, index);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedWorkspaceInventoryPanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'lib');
    await tester.tap(find.text('Review scoped name read'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read names'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(h.calls, 1);
    expect(find.text('Stop name read'), findsOneWidget);
    await tester.tap(find.text('Stop name read'));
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
    final h = InventoryHost();
    final c = inventoryController(r, h, index);
    var request = await c.prepare(['lib']);
    await c.inspect(request!, confirmed: true);
    request = await c.prepare(['lib']);
    h.gate = Completer();
    final pending = c.inspect(request!, confirmed: true);
    await tester.pump();
    h.gate!.complete(
      ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode({
          ...inventoryObservationData(request),
          'status': 'changed',
          'reason': 'changed',
          'index_sha256': null,
          'index_byte_length': null,
          'scope_paths': <String>[],
          'index_paths_not_seen': <String>[],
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
            child: ImportedWorkspaceInventoryPanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Previous scoped name read — historical'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Filter observed file names'),
      'NEW.DART',
    );
    await tester.pumpAndSettle();
    expect(find.text('Showing 1 of 2 observed file names'), findsOneWidget);
    expect(find.text('lib/main.dart — indexed declaration'), findsNothing);
    expect(h.calls, 2);
    expect(
      find.textContaining('No workspace names were accepted'),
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
      final h = InventoryHost()..available = false;
      final c = inventoryController(r, h, index);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkspaceInventoryPanel(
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
        find.text('Workspace name reading is unavailable on this platform.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review scoped name read'),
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
    final h = InventoryHost();
    final c = inventoryController(r, h, index);
    final request = await c.prepare(['lib']);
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
            child: ImportedWorkspaceInventoryPanel(
              root: '/project',
              records: r,
              index: index,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Name-read identity'));
    await tester.tap(find.text('Name-read identity'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Index SHA-256:'), findsOneWidget);
    expect(tester.takeException(), null);
    await tester.pumpWidget(const SizedBox());
    index.dispose();
  });
  testWidgets(
    'compact index parent remains usable during refusal and Stop with standard density',
    (tester) async {
      for (final platform in [TargetPlatform.linux, TargetPlatform.macOS]) {
        for (final stop in [false, true]) {
          final r = await baseline.indexRecords();
          final h = baseline.IndexHost();
          if (stop) h.gate = Completer();
          final c = baseline.indexController(r, h);
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                platform: platform,
                visualDensity: VisualDensity.standard,
              ),
              home: Scaffold(
                body: ImportedIndexPanel(
                  root: '/project',
                  records: r,
                  controller: c,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Review index read'));
          await tester.pumpAndSettle();
          if (!stop) r.values['studio.runtimeSetup.v1'] = 'changed';
          await tester.tap(find.text('Read index'));
          await tester.pump(const Duration(milliseconds: 300));
          if (stop) {
            await tester.tap(find.text('Stop index read'));
          }
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '$platform Stop=$stop',
          );
          expect(c.observation, isNull);
          expect(c.busy, isFalse);
          expect(h.calls, stop ? 1 : 0);
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }
      }
    },
  );
  testWidgets(
    'restored inventory history is visible with no current index or in-memory last result',
    (t) async {
      t.view.physicalSize = const Size(320, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await baseline.indexRecords();
      final key = ImportedWorkspaceInventoryReadJournalStore.key('/project');
      final journal =
          ImportedWorkspaceInventoryReadJournal.empty(
            InspectedFolderStore.workspaceId('/project'),
          ).reserve(
            inventoryId: 'a' * 32,
            requestDigest: 'b' * 64,
            indexRequestDigest: 'c' * 64,
            indexObservationDigest: 'd' * 64,
            inputDigest: 'e' * 64,
            selectedScopeCount: 1,
            linked: false,
            startedAt: DateTime.utc(2026),
          );
      r.values[key] = journal.encode();
      final index = baseline.indexController(
        r,
        baseline.IndexHost()..available = false,
      );
      final host = InventoryHost()..available = false;
      final c = inventoryController(r, host, index);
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
              child: ImportedWorkspaceInventoryPanel(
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
        find.text('Previous workspace-name attempts — history only'),
        findsOneWidget,
      );
      await t.ensureVisible(
        find.text('Previous workspace-name attempts — history only'),
      );
      await t.tap(find.text('Previous workspace-name attempts — history only'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Reload session history'));
      await t.tap(find.text('Reload session history'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Inventory 1 · reserved'));
      await t.tap(find.text('Inventory 1 · reserved'));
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
      final host = InventoryHost()..available = false,
          c = inventoryController(r, host, index);
      r.values[ImportedWorkspaceInventoryReadJournalStore.key('/project')] =
          'PRIVATE_BAD_HISTORY';
      final before = Map.of(r.values);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkspaceInventoryPanel(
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
        find.text('Previous workspace-name attempts — history only'),
        findsOneWidget,
      );
      await t.tap(find.text('Previous workspace-name attempts — history only'));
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
}
