// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/models/imported_index_observation.dart';

import 'imported_index_observation_test.dart' show unmergedIndexData;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/models/imported_index_read_journal.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/imported_index_read_journal_store.dart';
import 'package:asg/views/imported_index_panel.dart';

import 'imported_index_controller_test.dart'
    show indexRecords, indexController, IndexHost;

void main() {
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
