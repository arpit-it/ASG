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

import 'imported_linked_head_index_wire_test.dart' show linkedHeadData;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;

const _review = 'Review declared-object read';
const _read = 'Read declared objects';
const _stop = 'Stop declared-object read';

VoidCallback _action(WidgetTester t, String text) {
  final button = switch (text) {
    _read => FilledButton,
    'Cancel' => TextButton,
    _ => OutlinedButton,
  };
  return t
      .widget<ButtonStyleButton>(find.widgetWithText(button, text))
      .onPressed!;
}

Future<(ProposalRecords, HeadIndexHost, ImportedHeadIndexController)> _show(
  WidgetTester t, {
  bool linked = false,
}) async {
  final records = await baseline.indexRecords();
  final actual = await readyWorkfile(records);
  final workfile = linked
      ? SuppliedLinkedWorkfile(records, actual.index)
      : actual;
  final host = HeadIndexHost();
  final owner = headIndexController(records, host, workfile);
  if (linked) {
    host.reply = linkedHeadData;
    owner.setCommonRoot('/common');
  }
  addTearDown(() {
    owner.dispose();
    if (linked) workfile.dispose();
    closeWorkfile(actual);
  });
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ImportedHeadIndexPanel(
            root: '/project',
            records: records,
            workfile: workfile,
            controller: owner,
          ),
        ),
      ),
    ),
  );
  return (records, host, owner);
}

Future<void> _approve(WidgetTester t) async {
  _action(t, _review)();
  await t.pumpAndSettle();
  _action(t, _read)();
  await t.pump();
}

void _confirmationTests() {
  for (final reply in [_read, 'Cancel']) {
    testWidgets('dismissed $reply cannot settle another HEAD review', (
      t,
    ) async {
      final (r, host, owner) = await _show(t);
      final before = Map.of(r.values);
      _action(t, _review)();
      await t.pumpAndSettle();
      final retained = _action(t, reply);
      _action(t, 'Cancel')();
      await t.pump();
      // Reopen during the first dialog's exit animation.
      _action(t, _review)();
      await t.pump();
      expect(owner.confirming, isTrue);
      retained();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      expect(owner.confirming, isTrue);
      expect(r.values, before);
      expect(r.updatesSeen, everyElement(isEmpty));
      expect(owner.store.readBusy, isFalse);
      _action(t, _read)();
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.observationCurrent, isTrue);
      expect(owner.history!.attempts.single.readId, '2'.padLeft(32, '0'));
      expect(
        owner.history!.attempts.single.state,
        ImportedHeadIndexReadState.returned,
      );
      expect(t.takeException(), isNull);
    });
  }

  for (final phase in ['entry', 'preparation', 'agreement']) {
    testWidgets('covered HEAD $phase starts no attempt and permits retry', (
      t,
    ) async {
      final (r, host, owner) = await _show(t);
      final before = Map.of(r.values);
      final page = t.element(find.byType(ImportedHeadIndexPanel));
      final open = _action(t, _review);
      if (phase == 'preparation') {
        open();
        expect(owner.busy, isTrue);
      } else if (phase == 'agreement') {
        open();
        await t.pumpAndSettle();
        _action(t, _read)();
      }
      final covering = showDialog<void>(
        context: page,
        builder: (_) => const AlertDialog(title: Text('Other task')),
      );
      if (phase == 'entry') open();
      await t.pumpAndSettle();
      if (phase == 'entry') expect(r.updatesSeen, isEmpty);
      expect(host.calls, 0);
      expect(r.values, before);
      expect(r.updatesSeen, everyElement(isEmpty));
      expect(owner.canPrepare, isTrue);
      expect(owner.store.readBusy, isFalse);
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      Navigator.of(page).pop();
      await t.pumpAndSettle();
      await covering;
      await _approve(t);
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.history!.attempts, hasLength(1));
      expect(owner.observationCurrent, isTrue);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'a withdrawn linked common folder never presents the old review',
    (t) async {
      final (r, host, owner) = await _show(t, linked: true);
      final before = Map.of(r.values);
      void revoke() {
        if (owner.confirming) owner.setCommonRoot('');
      }

      owner.addListener(revoke);
      _action(t, _review)();
      await t.pumpAndSettle();
      owner.removeListener(revoke);
      expect(owner.confirming, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
      expect(host.calls, 0);
      expect(r.values, before);
      expect(r.updatesSeen, everyElement(isEmpty));
      owner.setCommonRoot('/common');
      await t.pump();
      await _approve(t);
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.observationCurrent, isTrue);
      expect(owner.history!.attempts.single.linked, isTrue);
    },
  );

  testWidgets('a retained HEAD entry cannot transfer to the next owner', (
    t,
  ) async {
    final (_, first, previous) = await _show(t);
    final retained = _action(t, _review);
    final (r, host, owner) = await _show(t);
    expect(previous.isDisposed, isTrue);
    retained();
    await t.pumpAndSettle();
    expect(r.updatesSeen, isEmpty);
    expect(first.calls, 0);
    expect(owner.canPrepare, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    final open = _action(t, _review);
    open();
    open();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
    _action(t, _read)();
    await t.pumpAndSettle();
    expect(host.calls, 1);
    expect(owner.history!.attempts, hasLength(1));
  });

  testWidgets('a disposed HEAD review ignores both retained answers', (
    t,
  ) async {
    final (r, host, _) = await _show(t);
    _action(t, _review)();
    await t.pumpAndSettle();
    final yes = _action(t, _read), no = _action(t, 'Cancel');
    await t.pumpWidget(const SizedBox());
    expect(yes, returnsNormally);
    expect(no, returnsNormally);
    expect(host.calls, 0);
    expect(r.updatesSeen, everyElement(isEmpty));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'the visible Stop button also cancels an external controller read',
    (t) async {
      final (_, host, owner) = await _show(t);
      host.gate = Completer();
      final request = await owner.prepare();
      final pending = owner.inspect(request!, confirmed: true);
      await t.pump();
      expect(host.calls, 1);
      _action(t, _stop)();
      await t.pumpAndSettle();
      await pending;
      expect(host.cancels, 1);
      expect(
        owner.history!.attempts.single.state,
        ImportedHeadIndexReadState.stoppedLocally,
      );
      expect(owner.store.readBusy, isFalse);
      expect(owner.canPrepare, isTrue);
    },
  );

  testWidgets('old Stop cannot cancel a new HEAD read or replace its history', (
    t,
  ) async {
    final (_, host, owner) = await _show(t);
    await _approve(t);
    await t.pumpAndSettle();
    final prior = owner.lastObserved!;
    host.gate = Completer();
    await _approve(t);
    expect(host.calls, 2);
    final stop = _action(t, _stop);
    stop();
    await t.pumpAndSettle();
    expect(host.cancels, 1);
    expect(owner.lastObserved, same(prior));
    expect(owner.canPrepare, isTrue);
    host.gate = Completer();
    await _approve(t);
    expect(host.calls, 3);
    stop();
    await t.pump();
    expect(host.cancels, 1);
    expect(owner.canStop, isTrue);
    _action(t, _stop)();
    await t.pumpAndSettle();
    expect(host.cancels, 2);
    expect(owner.lastObserved, same(prior));
    expect(owner.history!.attempts.map((a) => a.state), [
      ImportedHeadIndexReadState.returned,
      ImportedHeadIndexReadState.stoppedLocally,
      ImportedHeadIndexReadState.stoppedLocally,
    ]);
    expect(owner.store.readBusy, isFalse);
    host.gate = null;
    await _approve(t);
    await t.pumpAndSettle();
    expect(owner.observationCurrent, isTrue);
  });

  testWidgets('an injected HEAD owner must match the displayed workfile', (
    t,
  ) async {
    final r = await baseline.indexRecords(), host = HeadIndexHost();
    final first = await readyWorkfile(r);
    final second = previous.workfileController(
      r,
      previous.WorkfileHost(),
      first.index,
    );
    final owner = headIndexController(r, host, first);
    addTearDown(() {
      owner.dispose();
      second.dispose();
      closeWorkfile(first);
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedHeadIndexPanel(
              root: '/project',
              records: r,
              workfile: second,
              controller: owner,
            ),
          ),
        ),
      ),
    );
    expect(t.takeException(), isStateError);
    expect(host.calls, 0);
    expect(r.updatesSeen, isEmpty);
  });
}

void main() {
  testWidgets('Stop stays with its read across two operations in one frame', (
    t,
  ) async {
    final (_, host, owner) = await _show(t);
    host.gate = Completer();
    final first = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.pump();
    expect(host.calls, 1);
    final stale = _action(t, _stop);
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
    _action(t, _stop)();
    await t.pumpAndSettle();
    await next;
    expect(host.cancels, 2);
    expect(owner.store.readBusy, isFalse);
    expect(owner.canPrepare, isTrue);
  });

  group('HEAD consent', _confirmationTests);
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
