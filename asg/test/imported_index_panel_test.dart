// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_index_read_journal.dart';
import 'package:asg/services/imported_index_read_journal_store.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/views/imported_index_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_index_controller_test.dart'
    show indexRecords, indexController, IndexHost;
import 'imported_index_observation_test.dart' show unmergedIndexData;
import 'imported_linked_index_wire_test.dart' show linkedObservationData;

const _direct = 'Review index read';
const _linked = 'Review linked index';
const _both = 'Review both folders';
const _read = 'Read index';

class _PanelHost extends IndexHost {
  @override
  Future<ImportedIndexObservation> inspect(
    ImportedIndexReadRequest request,
  ) async {
    if (request.directDirectory) return super.inspect(request);
    calls++;
    return ImportedIndexObservation.fromJson(
      jsonEncode(linkedObservationData(request)),
      request: request,
    );
  }
}

VoidCallback _action(WidgetTester t, String label) {
  final type = switch (label) {
    _direct || _linked => OutlinedButton,
    'Cancel' => TextButton,
    _ => FilledButton,
  };
  return t
      .widget<ButtonStyleButton>(find.widgetWithText(type, label))
      .onPressed!;
}

Future<void> _show(WidgetTester t, ImportedIndexController owner) async {
  addTearDown(owner.dispose);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ImportedIndexPanel(
          root: owner.root,
          records: owner.store.records,
          controller: owner,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _enterRoot(WidgetTester t, String root) => t.enterText(
  find
      .descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      )
      .last,
  root,
);

void _confirmationTests() {
  for (final foreign in ['folder', 'record store']) {
    testWidgets('owner from a different $foreign cannot enter this panel', (
      t,
    ) async {
      final records = await indexRecords(), host = IndexHost();
      final owner = indexController(records, host);
      addTearDown(owner.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ImportedIndexPanel(
              root: foreign == 'folder' ? '/other' : owner.root,
              records: foreign == 'record store'
                  ? await indexRecords()
                  : records,
              controller: owner,
            ),
          ),
        ),
      );
      expect(t.takeException(), isStateError);
      expect(records.updatesSeen, isEmpty);
      expect(host.calls, 0);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'Stop preserves the prior linked observation and permits fresh approval',
    (t) async {
      final records = await indexRecords(), host = _PanelHost();
      final owner = indexController(records, host);
      await _show(t, owner);
      await t.tap(find.text(_linked));
      await t.pumpAndSettle();
      await _enterRoot(t, '/private/first');
      await t.tap(find.text(_both));
      await t.pumpAndSettle();
      await t.tap(find.text(_read));
      await t.pumpAndSettle();
      final previous = owner.observation!;
      host.gate = Completer();
      await t.tap(find.text(_direct));
      await t.pumpAndSettle();
      await t.tap(find.text(_read));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Stop index read'));
      await t.pumpAndSettle();
      expect(host.cancels, 1);
      expect(owner.observation, same(previous));
      expect(owner.observationCurrent, isFalse);
      expect(owner.canPrepare, isTrue);
      host.gate = null;
      await t.tap(find.text(_direct));
      await t.pumpAndSettle();
      await t.tap(find.text(_read));
      await t.pumpAndSettle();
      expect(host.calls, 3);
      expect(owner.observation!.directDirectory, isTrue);
      expect(owner.observationCurrent, isTrue);
    },
  );
  for (final reply in [_read, 'Cancel']) {
    testWidgets('dismissed $reply cannot answer a different linked read', (
      t,
    ) async {
      final records = await indexRecords(), host = _PanelHost();
      final owner = indexController(records, host);
      await _show(t, owner);
      await t.tap(find.text(_direct));
      await t.pumpAndSettle();
      final stale = _action(t, reply);
      _action(t, 'Cancel')();
      await t.pump();
      // Replace the read before the first dialog has finished leaving.
      _action(t, _linked)();
      await t.pump();
      await _enterRoot(t, '/private/new');
      _action(t, _both)();
      await t.pump();
      expect(owner.confirming, isTrue);
      stale();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(owner.confirming, isTrue);
      expect(
        find.text('Private metadata folder: /private/new'),
        findsOneWidget,
      );
      final approve = _action(t, _read);
      approve();
      approve();
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.resultRequest!.linkedIntent!.metadataRoot, '/private/new');
      expect(owner.observationCurrent, isTrue);
      expect(t.takeException(), isNull);
    });
  }

  for (final reply in [_both, 'Cancel']) {
    testWidgets(
      'dismissed folder $reply cannot complete another folder prompt',
      (t) async {
        final records = await indexRecords(), host = IndexHost();
        final owner = indexController(records, host);
        await _show(t, owner);
        await t.tap(find.text(_linked));
        await t.pumpAndSettle();
        await _enterRoot(t, '/private/old');
        final stale = _action(t, reply);
        _action(t, 'Cancel')();
        await t.pump();
        _action(t, _linked)();
        await t.pump();
        stale();
        await t.pumpAndSettle();
        expect(records.updatesSeen, isEmpty);
        expect(find.text('Review private index folder'), findsOneWidget);
        await _enterRoot(t, '/private/new');
        await t.tap(find.text(_both));
        await t.pumpAndSettle();
        expect(
          find.text('Private metadata folder: /private/new'),
          findsOneWidget,
        );
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
        expect(host.calls, 0);
        expect(owner.canPrepare, isTrue);
      },
    );
  }

  for (final stage in [
    'direct',
    'linked',
    'folder reply',
    'preparation',
    'approval',
  ]) {
    testWidgets('covered panel retires $stage and permits retry', (t) async {
      final records = await indexRecords(), host = IndexHost();
      final owner = indexController(records, host);
      await _show(t, owner);
      final page = t.element(find.byType(ImportedIndexPanel));
      final open = _action(t, stage == 'linked' ? _linked : _direct);
      if (stage == 'preparation') {
        open();
        expect(owner.busy, isTrue);
      } else if (stage == 'approval') {
        open();
        await t.pumpAndSettle();
        _action(t, _read)();
      } else if (stage == 'folder reply') {
        await t.tap(find.text(_linked));
        await t.pumpAndSettle();
        await _enterRoot(t, '/private/metadata');
        _action(t, _both)();
      }
      final other = showDialog<void>(
        context: page,
        builder: (_) => const AlertDialog(title: Text('Other task')),
      );
      if (stage == 'direct' || stage == 'linked') open();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      if (stage != 'preparation' && stage != 'approval') {
        expect(records.updatesSeen, isEmpty);
      }
      expect(owner.canPrepare, isTrue);
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      expect(find.text('Other task'), findsOneWidget);
      Navigator.of(page).pop();
      await t.pumpAndSettle();
      await other;
      await t.tap(find.text(_direct));
      await t.pumpAndSettle();
      await t.tap(find.text(_read));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.observationCurrent, isTrue);
    });
  }

  for (final label in [_direct, _linked]) {
    testWidgets('retained $label stays with its original owner', (t) async {
      final host = IndexHost(), fresh = IndexHost();
      final owner = indexController(await indexRecords(), host);
      await _show(t, owner);
      final old = _action(t, label);
      final records = await indexRecords();
      final replacement = indexController(records, fresh);
      await _show(t, replacement);
      expect(owner.isDisposed, isTrue);
      old();
      await t.pumpAndSettle();
      expect(records.updatesSeen, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      final current = _action(t, label);
      current();
      current();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      final yes = _action(t, label == _linked ? _both : _read);
      final cancel = _action(t, 'Cancel');
      await t.pumpWidget(const SizedBox());
      expect(yes, returnsNormally);
      expect(cancel, returnsNormally);
      expect([host.calls, fresh.calls], [0, 0]);
      expect(t.takeException(), isNull);
    });
  }
}

void main() {
  testWidgets('Stop stays with its read across two operations in one frame', (
    t,
  ) async {
    final records = await indexRecords(), host = IndexHost();
    final owner = indexController(records, host);
    await _show(t, owner);
    host.gate = Completer();
    final first = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.pump();
    expect(host.calls, 1);
    final stale = t
        .widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Stop index read'),
        )
        .onPressed!;
    await owner.cancel();
    await first;

    // Start again before Flutter has removed or rebuilt the Stop button.
    host.gate = Completer();
    final next = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.idle();
    expect(host.calls, 2);
    stale();
    await t.pump();
    expect(host.cancels, 1);
    expect(owner.canStop, isTrue);
    t
        .widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Stop index read'),
        )
        .onPressed!();
    await t.pumpAndSettle();
    await next;
    expect(host.cancels, 2);
    expect(owner.store.readBusy, isFalse);
    expect(owner.canPrepare, isTrue);
  });

  group('index confirmation', _confirmationTests);
  testWidgets(
    'panel never starts automatically; Cancel is inert and confirmed read shows dated declarations',
    (t) async {
      final r = await indexRecords(), h = IndexHost();
      final c = indexController(r, h);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedIndexPanel(
                root: '/project',
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(h.calls, 0);
      await t.tap(find.text('Review index read'));
      await t.pumpAndSettle();
      expect(find.text('Read local index declarations?'), findsOneWidget);
      expect(h.calls, 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(h.calls, 0);
      expect(c.confirming, false);
      await t.tap(find.text('Review index read'));
      await t.pumpAndSettle();
      await t.tap(find.text('Read index'));
      await t.pumpAndSettle();
      expect(h.calls, 1);
      expect(find.text('Completed index read'), findsOneWidget);
      expect(c.observationCurrent, true);
      await t.tap(find.text('Index read details'));
      await t.pumpAndSettle();
      expect(find.text('lib/main.dart'), findsOneWidget);
      expect(find.textContaining('Index SHA-256:'), findsOneWidget);
      expect(
        r.updatesSeen.every(
          (m) => m.keys.every(
            (k) => k == ImportedIndexReadJournalStore.key('/project'),
          ),
        ),
        true,
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets('runtime changed during open consent cannot dispatch a reader', (
    t,
  ) async {
    final r = await indexRecords(), h = IndexHost();
    final c = indexController(r, h);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedIndexPanel(
              root: '/project',
              records: r,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Review index read'));
    await t.pumpAndSettle();
    r.values[ImportedIndexStore.runtimeKey] = 'changed';
    await t.tap(find.text('Read index'));
    await t.pumpAndSettle();
    expect(h.calls, 0);
    expect(c.observation, isNull);
    expect(c.error, isNotNull);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });
  testWidgets(
    'Stop is available during a delayed read and cannot publish a late result',
    (t) async {
      final r = await indexRecords(), h = IndexHost()..gate = Completer();
      final c = indexController(r, h);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedIndexPanel(
                root: '/project',
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Review index read'));
      await t.pumpAndSettle();
      await t.tap(find.text('Read index'));
      await t.pump(const Duration(milliseconds: 300));
      expect(h.calls, 1);
      expect(find.text('Stop index read'), findsOneWidget);
      await t.tap(find.text('Stop index read'));
      await t.pumpAndSettle();
      expect(c.busy, false);
      expect(c.observation, isNull);
      expect(h.cancels, 1);
      expect(ImportedIndexStore(r).readBusy, false);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets(
    'unsupported narrow enlarged-text panel stays readable with action disabled',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await indexRecords(), h = IndexHost()..available = false;
      final c = indexController(r, h);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedIndexPanel(
                root: '/project',
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.text('Local index inspection is unavailable on this platform.'),
        findsOneWidget,
      );
      expect(
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review index read'),
            )
            .onPressed,
        isNull,
      );
      expect(h.calls, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets('observed details wrap at narrow width and enlarged text', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final r = await indexRecords(), h = IndexHost();
    final c = indexController(r, h);
    await t.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedIndexPanel(
              root: '/project',
              records: r,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Review index read'));
    await t.pumpAndSettle();
    await t.tap(find.text('Read index'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('Index read details'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await t.ensureVisible(find.text('Index read details'));
    await t.tap(find.text('Index read details'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('lib/main.dart'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('lib/main.dart'), findsOneWidget);
    expect(c.observationCurrent, true);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });
  testWidgets(
    'history reload remains independent of unavailable input admission at narrow text scale',
    (t) async {
      t.view.physicalSize = const Size(320, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await indexRecords(), h = IndexHost();
      final first = indexController(r, h);
      await first.inspect((await first.prepare())!, confirmed: true);
      first.dispose();
      await first.cleanupFuture;
      r.values[ImportedIndexStore.runtimeKey] = 'PRIVATE_BAD_RUNTIME';
      final host = IndexHost()..available = false;
      final c = indexController(r, host);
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
              child: ImportedIndexPanel(
                root: '/project',
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(
        find.text('Previous index-read attempts — history only'),
      );
      await t.tap(find.text('Previous index-read attempts — history only'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Reload session history'));
      await t.tap(find.text('Reload session history'));
      await t.pumpAndSettle();
      expect(find.textContaining('Writer-recorded metadata'), findsOneWidget);
      expect(find.text('Attempt 1 · returned'), findsOneWidget);
      expect(c.observationCurrent, false);
      expect(c.resultRequest, isNull);
      expect(host.calls, 0);
      expect(r.values, before);
      expect(r.updatesSeen.length, writes);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets(
    'corrupt history remains private visible and session reload performs no writes',
    (t) async {
      final r = await indexRecords(), h = IndexHost()..available = false;
      r.values[ImportedIndexReadJournalStore.key('/project')] =
          'PRIVATE_BAD_JOURNAL';
      final c = indexController(r, h), before = Map.of(r.values);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedIndexPanel(
                root: '/project',
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Previous index-read attempts — history only'));
      await t.pumpAndSettle();
      expect(find.textContaining('Its bytes are preserved'), findsOneWidget);
      expect(find.textContaining('PRIVATE_BAD'), findsNothing);
      await t.ensureVisible(find.text('Reload session history'));
      await t.tap(find.text('Reload session history'));
      await t.pumpAndSettle();
      expect(r.values, before);
      expect(h.calls, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );

  testWidgets(
    'uncompleted history states dispatch and cleanup are unknowable and has no replay',
    (t) async {
      final r = await indexRecords(), host = IndexHost()..available = false;
      final journal =
          ImportedIndexReadJournal.empty(
            InspectedFolderStore.workspaceId('/project'),
          ).reserve(
            readId: 'a' * 32,
            requestDigest: 'b' * 64,
            inputDigest: 'c' * 64,
            linked: false,
            startedAt: DateTime.utc(2026),
          );
      r.values[ImportedIndexReadJournalStore.key('/project')] = journal
          .encode();
      final c = indexController(r, host);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedIndexPanel(
                root: '/project',
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Previous index-read attempts — history only'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Attempt 1 · reserved'));
      await t.tap(find.text('Attempt 1 · reserved'));
      await t.pumpAndSettle();
      expect(
        find.text(
          'Completion was not recorded; whether the helper started, finished or cleaned up cannot be determined from this history.',
        ),
        findsOneWidget,
      );
      expect(host.calls, 0);
      expect(c.observationCurrent, false);
      expect(find.textContaining('Replay'), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );

  testWidgets(
    'compact standard-density parent keeps refusal Stop and history reachable',
    (t) async {
      for (final platform in [TargetPlatform.linux, TargetPlatform.macOS]) {
        for (final stop in [false, true]) {
          final records = await indexRecords(), host = IndexHost();
          if (stop) host.gate = Completer();
          final c = indexController(records, host);
          await t.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                platform: platform,
                visualDensity: VisualDensity.standard,
              ),
              home: Scaffold(
                body: ImportedIndexPanel(
                  root: '/project',
                  records: records,
                  controller: c,
                ),
              ),
            ),
          );
          await t.pumpAndSettle();
          await t.tap(find.text('Review index read'));
          await t.pumpAndSettle();
          if (!stop) records.values[ImportedIndexStore.runtimeKey] = 'changed';
          await t.tap(find.text('Read index'));
          await t.pump(const Duration(milliseconds: 300));
          if (stop) {
            await t.ensureVisible(find.text('Stop index read'));
            await t.tap(find.text('Stop index read'));
          }
          await t.pumpAndSettle();
          expect(t.takeException(), isNull, reason: '$platform Stop=$stop');
          expect(c.observation, isNull);
          expect(c.busy, false);
          expect(host.calls, stop ? 1 : 0);
          expect(
            find.textContaining('Previous index-read attempts'),
            findsOneWidget,
          );
          await t.ensureVisible(
            find.text('Previous index-read attempts — history only'),
          );
          await t.tap(find.text('Previous index-read attempts — history only'));
          await t.pumpAndSettle();
          await t.ensureVisible(find.text('Reload session history'));
          await t.tap(find.text('Reload session history'));
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          expect(host.calls, stop ? 1 : 0);
          await t.pumpWidget(const SizedBox());
          await t.pump();
        }
      }
    },
  );
  testWidgets(
    'bounded narrow scaled parent scrolls to retained history and original review control',
    (t) async {
      t.view.physicalSize = const Size(320, 480);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final records = await indexRecords(),
          host = IndexHost()..available = false;
      final c = indexController(records, host), before = Map.of(records.values);
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(visualDensity: VisualDensity.standard),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: ImportedIndexPanel(
              root: '/project',
              records: records,
              controller: c,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.ensureVisible(
        find.text('Previous index-read attempts — history only'),
      );
      await t.tap(find.text('Previous index-read attempts — history only'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Reload session history'));
      await t.tap(find.text('Reload session history'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Review index read'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(host.calls, 0);
      expect(records.values, before);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets(
    'unmerged refusal explains external reconciliation without claiming Git conflict',
    (t) async {
      final records = await indexRecords(), host = IndexHost();
      final controller = indexController(records, host);
      final request = (await controller.prepare())!;
      host.gate = Completer<ImportedIndexObservation>()
        ..complete(
          ImportedIndexObservation.fromJson(
            jsonEncode(unmergedIndexData(request)),
            request: request,
          ),
        );
      await controller.inspect(request, confirmed: true);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedIndexPanel(
                root: '/project',
                records: records,
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.textContaining('Reconcile the index outside this app'),
        findsOneWidget,
      );
      expect(
        find.textContaining('does not establish current Git conflicts'),
        findsOneWidget,
      );
      expect(controller.observationCurrent, true);
      expect(controller.observation!.observed, false);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
