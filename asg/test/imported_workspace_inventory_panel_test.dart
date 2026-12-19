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
import 'package:asg/controllers/imported_workspace_inventory_controller.dart';

import 'imported_linked_index_wire_test.dart' show linkedRequest, LinkedIndex;
import 'imported_linked_workspace_inventory_wire_test.dart'
    show linkedInventoryIndex, linkedInventoryObservationData;

import 'imported_index_controller_test.dart' as baseline;
import 'imported_workspace_inventory_controller_test.dart';
import 'imported_workspace_inventory_observation_test.dart'
    show inventoryObservationData;

const _review = 'Review scoped name read';
const _read = 'Read names';
const _stop = 'Stop name read';

VoidCallback _press(WidgetTester t, String label) {
  final type = switch (label) {
    _read => FilledButton,
    'Cancel' => TextButton,
    _ => OutlinedButton,
  };
  return t
      .widget<ButtonStyleButton>(find.widgetWithText(type, label))
      .onPressed!;
}

Future<TextEditingController> _show(
  WidgetTester t,
  ImportedWorkspaceInventoryController owner, {
  String Function(String)? select,
}) async {
  addTearDown(owner.dispose);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ImportedWorkspaceInventoryPanel(
            root: owner.root,
            records: owner.store.records,
            index: owner.index,
            controller: owner,
            onFileSelected: select,
          ),
        ),
      ),
    ),
  );
  final field = find.widgetWithText(TextField, 'Directory scopes');
  await t.enterText(field, 'lib');
  return t.widget<TextField>(field).controller!;
}

void _inventoryConfirmations() {
  testWidgets('returning to the original index requires fresh approval', (
    t,
  ) async {
    final records = await baseline.indexRecords(), host = InventoryHost();
    final owner = await journalController(records, host);
    final other = baseline.indexController(records, baseline.IndexHost());
    addTearDown(other.dispose);
    await _show(t, owner);
    _press(t, _review)();
    await t.pumpAndSettle();
    for (final index in [other, owner.index]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkspaceInventoryPanel(
                root: owner.root,
                records: records,
                index: index,
                controller: owner,
              ),
            ),
          ),
        ),
      );
    }
    _press(t, _read)();
    await t.pumpAndSettle();
    expect(host.calls, 0);
    expect(records.updatesSeen, everyElement(isEmpty));
    expect(owner.canPrepare, isTrue);
  });
  for (final reply in [_read, 'Cancel']) {
    testWidgets('dismissed $reply cannot answer a linked whole-root review', (
      t,
    ) async {
      final records = await baseline.indexRecords();
      final request = linkedRequest();
      final index = LinkedIndex(
        records,
        request,
        linkedInventoryIndex(request),
      );
      addTearDown(index.dispose);
      final host = InventoryHost()..reply = linkedInventoryObservationData;
      final owner = inventoryController(records, host, index);
      final paths = await _show(t, owner);
      _press(t, _review)();
      await t.pumpAndSettle();
      final stale = _press(t, reply);
      _press(t, 'Cancel')();
      await t.pump();
      paths.text = '.';
      _press(t, _review)();
      await t.pump();
      expect(owner.confirming, isTrue);
      stale();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(owner.confirming, isTrue);
      expect(
        find.text('Declared private metadata: /private/metadata'),
        findsOneWidget,
      );
      final approve = _press(t, _read);
      approve();
      approve();
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.resultRequest!.scopes, ['.']);
      expect(owner.observationCurrent, isTrue);
    });
  }

  for (final stage in ['entry', 'preparation', 'approval']) {
    testWidgets('covered $stage requires fresh approval', (t) async {
      final records = await baseline.indexRecords(), host = InventoryHost();
      final owner = await journalController(records, host);
      await _show(t, owner);
      final page = t.element(find.byType(ImportedWorkspaceInventoryPanel));
      final open = _press(t, _review);
      if (stage != 'entry') open();
      if (stage == 'approval') {
        await t.pumpAndSettle();
        _press(t, _read)();
      }
      final other = showDialog<void>(
        context: page,
        builder: (_) => const AlertDialog(title: Text('Other task')),
      );
      if (stage == 'entry') open();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(owner.canPrepare, isTrue);
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      Navigator.of(page).pop();
      await t.pumpAndSettle();
      await other;
      await t.tap(find.text(_review));
      await t.pumpAndSettle();
      await t.tap(find.text(_read));
      await t.pumpAndSettle();
      expect(owner.observationCurrent, isTrue);
    });
  }

  for (final stage in ['preparation', 'edit', 'restore']) {
    testWidgets('scope $stage retires approval but filter changes keep it', (
      t,
    ) async {
      final records = await baseline.indexRecords(), host = InventoryHost();
      final owner = await journalController(records, host);
      await owner.inspect((await owner.prepare(['lib']))!, confirmed: true);
      final previous = owner.observation!;
      records.updatesSeen.clear();
      final paths = await _show(t, owner);
      final filter = t
          .widget<TextField>(
            find.widgetWithText(TextField, 'Filter observed file names'),
          )
          .controller!;
      _press(t, _review)();
      if (stage != 'preparation') await t.pumpAndSettle();
      paths.text = '.';
      if (stage != 'edit') paths.text = 'lib';
      if (stage != 'preparation') _press(t, _read)();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(host.calls, 1);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(owner.store.readBusy, isFalse);
      expect(owner.observation, same(previous));
      expect(owner.canPrepare, isTrue);
      expect(paths.text, stage == 'edit' ? '.' : 'lib');
      paths.text = 'lib';
      _press(t, _review)();
      await t.pumpAndSettle();
      filter.text = 'main';
      paths.selection = const TextSelection.collapsed(offset: 1);
      _press(t, _read)();
      await t.pumpAndSettle();
      expect(host.calls, 2);
      expect(owner.observationCurrent, isTrue);
    });
  }

  testWidgets(
    'old entry and add-name callbacks cannot transfer to a replacement panel',
    (t) async {
      final host = InventoryHost(), replacement = InventoryHost();
      final owner = await journalController(
        await baseline.indexRecords(),
        host,
      );
      await owner.inspect((await owner.prepare(['lib']))!, confirmed: true);
      final names = <String>[];
      String select(String path) {
        names.add(path);
        return 'Added';
      }

      await _show(t, owner, select: select);
      final open = _press(t, _review);
      final add = t
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Add lib/main.dart to file review'),
          )
          .onPressed!;
      final records = await baseline.indexRecords();
      final next = await journalController(records, replacement);
      await _show(t, next, select: select);
      add();
      open();
      await t.pumpAndSettle();
      expect(names, isEmpty);
      expect(records.updatesSeen, isEmpty);
      expect(next.canPrepare, isTrue);
      _press(t, _review)();
      await t.pumpAndSettle();
      final yes = _press(t, _read), no = _press(t, 'Cancel');
      await t.pumpWidget(const SizedBox());
      expect(yes, returnsNormally);
      expect(no, returnsNormally);
      expect([host.calls, replacement.calls], [1, 0]);
    },
  );

  testWidgets('Stop stays with its read across two operations in one frame', (
    t,
  ) async {
    final host = InventoryHost();
    final owner = await journalController(await baseline.indexRecords(), host);
    await _show(t, owner);
    host.gate = Completer();
    final first = owner.inspect(
      (await owner.prepare(['lib']))!,
      confirmed: true,
    );
    await t.pump();
    expect(host.calls, 1);
    final stale = _press(t, _stop);
    await owner.cancel();
    await first;
    host.gate = Completer();
    final next = owner.inspect(
      (await owner.prepare(['lib']))!,
      confirmed: true,
    );
    await t.idle();
    expect(host.calls, 2);
    stale();
    await t.pump();
    expect(host.cancels, 1);
    expect(owner.canStop, isTrue);
    _press(t, _stop)();
    await t.pumpAndSettle();
    await next;
    expect(host.cancels, 2);
    expect(owner.store.readBusy, isFalse);
    expect(owner.canPrepare, isTrue);
  });
}

void main() {
  group('inventory confirmation', _inventoryConfirmations);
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
