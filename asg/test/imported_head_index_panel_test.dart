// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/services/imported_head_index_store.dart';
import 'package:asg/services/imported_head_index_read_journal_store.dart';
import 'package:asg/models/imported_head_index_read_journal.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_workfile_controller_test.dart' as previous;

import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/views/imported_head_index_panel.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_head_index_controller_test.dart';
import 'imported_object_acquisition_test.dart' show objectAcquisitionData;
import 'imported_head_index_observation_test.dart'
    show headIndexObservationData;

void main() {
  testWidgets(
    'startup and cancelled consent never read; confirmed selection shows separate comparisons',
    (tester) async {
      final r = await baseline.indexRecords();
      final workfile = await readyWorkfile(r);
      final h = HeadIndexHost();
      final c = headIndexController(r, h, workfile);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedHeadIndexPanel(
                root: '/project',
                records: r,
                workfile: workfile,
                controller: c,
              ),
            ),
          ),
        ),
      );
      expect(h.calls, 0);
      await tester.tap(find.text('Review declared-object read'));
      await tester.pumpAndSettle();
      expect(find.text('Read declared HEAD object facts?'), findsOneWidget);
      expect(h.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await tester.tap(find.text('Review declared-object read'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read declared objects'));
      await tester.pumpAndSettle();
      expect(h.calls, 1);
      expect(find.text('Completed declared-object read'), findsOneWidget);
      expect(find.text('Working bytes: match observed tree'), findsOneWidget);
      expect(
        find.text('Executable bit: matches observed tree'),
        findsOneWidget,
      );
      expect(
        r.updatesSeen.every(
          (m) => m.keys.every(
            (key) => key == ImportedHeadIndexReadJournalStore.key('/project'),
          ),
        ),
        true,
      );
      await tester.pumpWidget(const SizedBox());
      closeWorkfile(workfile);
    },
  );
  testWidgets('changed runtime while consent open prevents any read', (
    tester,
  ) async {
    final r = await baseline.indexRecords();
    final workfile = await readyWorkfile(r);
    final h = HeadIndexHost();
    final c = headIndexController(r, h, workfile);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedHeadIndexPanel(
              root: '/project',
              records: r,
              workfile: workfile,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Review declared-object read'));
    await tester.pumpAndSettle();
    r.values['studio.runtimeSetup.v1'] = 'changed';
    await tester.tap(find.text('Read declared objects'));
    await tester.pumpAndSettle();
    expect(h.calls, 0);
    expect(c.observationCurrent, false);
    expect(
      find.textContaining('Previous evidence is historical'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    closeWorkfile(workfile);
  });
  testWidgets('delayed read exposes Stop and never publishes late completion', (
    tester,
  ) async {
    final r = await baseline.indexRecords();
    final workfile = await readyWorkfile(r);
    final h = HeadIndexHost()..gate = Completer();
    final c = headIndexController(r, h, workfile);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedHeadIndexPanel(
              root: '/project',
              records: r,
              workfile: workfile,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Review declared-object read'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read declared objects'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(h.calls, 1);
    expect(find.text('Stop declared-object read'), findsOneWidget);
    await tester.tap(find.text('Stop declared-object read'));
    await tester.pumpAndSettle();
    expect(c.observation, null);
    expect(c.busy, false);
    await tester.pumpWidget(const SizedBox());
    closeWorkfile(workfile);
  });
  testWidgets('refused retry retains previous dated comparison as historical', (
    tester,
  ) async {
    final r = await baseline.indexRecords();
    final workfile = await readyWorkfile(r);
    final h = HeadIndexHost();
    final c = headIndexController(r, h, workfile);
    var request = await c.prepare();
    await c.inspect(request!, confirmed: true);
    request = await c.prepare();
    h.gate = Completer();
    final pending = c.inspect(request!, confirmed: true);
    await tester.pump();
    h.gate!.complete(
      ImportedHeadIndexObservation.fromJson(
        jsonEncode({
          ...headIndexObservationData(request),
          'status': 'refused',
          'reason': 'changed',
          'acquisition': null,
          'reference_acquisition': null,
          'head_form': null,
          'declared_ref': null,
          'head_oid': null,
          'tree_oid': null,
          'index_sha256': null,
          'object_count': 0,
          'object_acquisition': null,
          'object_bytes': 0,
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
            child: ImportedHeadIndexPanel(
              root: '/project',
              records: r,
              workfile: workfile,
              controller: c,
            ),
          ),
        ),
      ),
    );
    expect(
      find.text('Previous declared-object read — historical'),
      findsOneWidget,
    );
    expect(
      find.textContaining('No declared-object joins were accepted'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    closeWorkfile(workfile);
  });
  testWidgets(
    'unsupported narrow scaled panel remains readable with action disabled',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final r = await baseline.indexRecords();
      final workfile = await readyWorkfile(r);
      final h = HeadIndexHost()..available = false;
      final c = headIndexController(r, h, workfile);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedHeadIndexPanel(
                root: '/project',
                records: r,
                workfile: workfile,
                controller: c,
              ),
            ),
          ),
        ),
      );
      expect(
        find.text('Declared-object reading is unavailable on this platform.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(
                OutlinedButton,
                'Review declared-object read',
              ),
            )
            .onPressed,
        null,
      );
      expect(tester.takeException(), null);
      expect(h.calls, 0);
      await tester.pumpWidget(const SizedBox());
      closeWorkfile(workfile);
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
    final workfile = await readyWorkfile(r);
    final h = HeadIndexHost();
    final c = headIndexController(r, h, workfile);
    final request = await c.prepare();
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
            child: ImportedHeadIndexPanel(
              root: '/project',
              records: r,
              workfile: workfile,
              controller: c,
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Declared-object fingerprints'));
    await tester.tap(find.text('Declared-object fingerprints'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Declared HEAD ID:'), findsOneWidget);
    expect(tester.takeException(), null);
    await tester.pumpWidget(const SizedBox());
    closeWorkfile(workfile);
  });
  testWidgets(
    'packed provenance and table fingerprints remain distinct under loose precedence',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final source in ['packed_ref', 'loose_ref']) {
        final r = await baseline.indexRecords();
        final workfile = await readyWorkfile(r);
        final h = HeadIndexHost()..gate = Completer();
        final c = headIndexController(r, h, workfile);
        final request = await c.prepare();
        final reading = c.inspect(request!, confirmed: true);
        h.gate!.complete(
          ImportedHeadIndexObservation.fromJson(
            jsonEncode({
              ...headIndexObservationData(request),
              'object_acquisition': objectAcquisitionData(),
              'head_form': 'symbolic',
              'declared_ref': 'refs/heads/main',
              'reference_acquisition': {
                'source': source,
                'packed_refs_sha256': 'e' * 64,
                'packed_refs_byte_length': 100,
                'packed_refs_entry_count': 1,
              },
            }),
            request: request,
          ),
        );
        await reading;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: ImportedHeadIndexPanel(
                  root: '/project',
                  records: r,
                  workfile: workfile,
                  controller: c,
                ),
              ),
            ),
          ),
        );
        expect(
          find.text(
            source == 'packed_ref'
                ? 'Reference source: packed declaration'
                : 'Reference source: loose declaration',
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(find.text('Declared-object fingerprints'));
        await tester.tap(find.text('Declared-object fingerprints'));
        await tester.pumpAndSettle();
        expect(
          find.text('Packed references SHA-256: ${'e' * 64}'),
          findsOneWidget,
        );
        expect(
          find.text('100 packed-reference bytes · 1 declaration'),
          findsOneWidget,
        );
        expect(
          find.text('Declared reference: refs/heads/main'),
          findsOneWidget,
        );
        expect(find.text('Loose reference: refs/heads/main'), findsNothing);
        expect(
          find.text('Objects: 1 loose, 3 packed including bases'),
          findsOneWidget,
        );
        expect(
          find.text('Inspected index SHA-256: ${'1' * 64}'),
          findsOneWidget,
        );
        expect(
          find.text(
            'Declared pack checksum: ${'2' * 40} (unread contents unverified)',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        expect(
          r.updatesSeen.every(
            (m) => m.keys.every(
              (key) => key == ImportedHeadIndexReadJournalStore.key('/project'),
            ),
          ),
          true,
        );
        await tester.pumpWidget(const SizedBox());
        closeWorkfile(workfile);
      }
    },
  );

  testWidgets(
    'replaced root records and controller load only the new owner history',
    (t) async {
      final a = await baseline.indexRecords(),
          b = await baseline.indexRecords();
      ImportedHeadIndexReadJournal seed(String root, String id) =>
          ImportedHeadIndexReadJournal.empty(
            InspectedFolderStore.workspaceId(root),
          ).reserve(
            readId: id * 32,
            requestDigest: '1' * 64,
            inputDigest: '2' * 64,
            workfileRequestDigest: '3' * 64,
            workfileObservationDigest: '4' * 64,
            selectedCount: 1,
            linked: false,
            startedAt: DateTime.utc(2026),
          );
      a.values[ImportedHeadIndexReadJournalStore.key('/project')] = seed(
        '/project',
        'a',
      ).encode();
      b.values[ImportedHeadIndexReadJournalStore.key(
        '/other',
      )] = seed('/other', 'b')
          .finish(
            1,
            state: ImportedHeadIndexReadState.failedLocally,
            finishedAt: DateTime.utc(2026),
          )
          .encode();
      final ai = baseline.indexController(
            a,
            baseline.IndexHost()..available = false,
          ),
          bi = baseline.indexController(
            b,
            baseline.IndexHost()..available = false,
          );
      final aw = previous.workfileController(
            a,
            previous.WorkfileHost()..available = false,
            ai,
          ),
          bw = previous.workfileController(
            b,
            previous.WorkfileHost()..available = false,
            bi,
          );
      final ah = HeadIndexHost()..available = false,
          bh = HeadIndexHost()..available = false;
      final ac = ImportedHeadIndexController(
            root: '/project',
            store: ImportedHeadIndexStore(a),
            host: ah,
            workfile: aw,
          ),
          bc = ImportedHeadIndexController(
            root: '/other',
            store: ImportedHeadIndexStore(b),
            host: bh,
            workfile: bw,
          );
      final beforeA = Map.of(a.values), beforeB = Map.of(b.values);
      Widget page(bool useB) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedHeadIndexPanel(
              key: const ValueKey('owner'),
              root: useB ? '/other' : '/project',
              records: useB ? b : a,
              workfile: useB ? bw : aw,
              controller: useB ? bc : ac,
            ),
          ),
        ),
      );
      await t.pumpWidget(page(false));
      await t.pumpAndSettle();
      await t.tap(
        find.text('Previous declared-object attempts — history only'),
      );
      await t.pumpAndSettle();
      expect(find.text('Object read 1 · reserved'), findsOneWidget);
      await t.pumpWidget(page(true));
      await t.pumpAndSettle();
      expect(find.text('Object read 1 · failedLocally'), findsOneWidget);
      expect(find.text('Object read 1 · reserved'), findsNothing);
      expect(ac.isDisposed, true);
      expect(bc.observationCurrent, false);
      expect(bc.resultRequest, isNull);
      expect(bc.commonRoot, isEmpty);
      expect(ah.calls, 0);
      expect(bh.calls, 0);
      expect(a.values, beforeA);
      expect(b.values, beforeB);
      expect(bc.store.readBusy, false);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      aw.dispose();
      bw.dispose();
      ai.dispose();
      bi.dispose();
    },
  );
}
