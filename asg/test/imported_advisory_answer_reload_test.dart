// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/controllers/imported_advisory_history_controller.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/saved_diagnostics_advisory_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider, controller;
import 'imported_plan_test.dart' show Records;
import 'saved_diagnostics_advisory_test.dart' show advisoryFixture;

class PausedAnswers extends Records implements AdvisoryHistoryStorage {
  Completer<void>? pause;
  int reads = 0;

  @override
  Future<void> refreshAdvisoryHistory(String key) async {
    expect(key, ImportedAdvisoryStore.key('/project'));
    reads++;
    await pause?.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final existing in [false, true]) {
    test(
      'native peer replaces ${existing ? "prior" : "empty"} answer without replay',
      () async {
        final f = advisoryFixture();
        final folder = await Directory.systemTemp.createTemp(
          'asg-history-advice-',
        );
        addTearDown(() => folder.delete(recursive: true));
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final db = await databaseFactoryIo.openDatabase(
          '${folder.path}/app.db',
        );
        addTearDown(db.close);
        final viewer = await StudioDatabase.migrate(db, prefs);
        for (final entry in f.records.values.entries) {
          await viewer.setString(entry.key, entry.value);
        }
        final context = f.context, root = context.saved.root;
        ImportedAdvisoryController open(
          StudioDatabase records,
          AdvisoryProvider provider,
        ) {
          final c = ImportedAdvisoryController(
            inspection: context.inspection,
            context: context,
            store: SavedDiagnosticsAdvisoryStore(records, context.saved),
            createProvider: (_) => provider,
          );
          addTearDown(c.dispose);
          return c;
        }

        final provider = AdvisoryProvider();
        final c = open(viewer, provider);
        await c.load();
        if (existing) {
          await c.ask('First saved finding', confirm: (_) async => true);
          expect(c.error, isNull);
        }
        final count = provider.calls;
        final history = ImportedAdvisoryHistoryController(
          root: root,
          store: ImportedAdvisoryStore(await StudioDatabase.migrate(db, prefs)),
          inspection: context.inspection,
        );
        addTearDown(history.dispose);
        await history.load();
        expect(history.saved?.encode(), c.saved?.encode());

        final peer = AdvisoryProvider()..text = 'Newer synthetic reply';
        final writer = open(await StudioDatabase.migrate(db, prefs), peer);
        await writer.load();
        await writer.ask('New question from peer', confirm: (_) async => true);
        expect(writer.error, isNull);
        expect(peer.calls, 1);
        final expected = writer.saved!.encode();
        expect(c.saved?.encode(), isNot(expected));
        await c.ask('Stale confirmation', confirm: (_) async => true);
        expect(provider.calls, count);
        expect(c.error, isNotNull);

        final key = ImportedAdvisoryStore.key(root);
        final row = StoreRef<String, String>('records').record(key);
        expect(await row.get(db), expected);
        await c.load();
        await history.load();
        expect(c.saved?.encode(), expected);
        expect(c.canAsk, isTrue);
        expect(history.saved?.encode(), expected);
        expect(history.canReviewDraft, isTrue);
        expect(await row.get(db), expected);

        await row.put(db, 'damaged');
        await c.load();
        await history.load();
        expect(c.error, isNotNull);
        expect(c.canAsk, isFalse);
        expect(history.canReviewDraft, isFalse);
        expect(c.saved?.encode(), expected);
        expect(history.saved?.encode(), expected);
        expect(await row.get(db), 'damaged');

        await row.delete(db);
        await c.load();
        await history.load();
        expect(c.saved, isNull);
        expect(history.saved, isNull);
        expect(c.canAsk, isTrue);
        expect(history.error, isNull);
        expect(await row.get(db), isNull);
        expect(provider.calls, count);
        expect(peer.calls, 1);
        await expectLater(
          viewer.refreshAdvisoryHistory('studio.localModel.v1'),
          throwsArgumentError,
        );
      },
    );
  }

  test(
    'late reads cannot dispatch, update retired screens or create a plan',
    () async {
      final records = PausedAnswers(), provider = AdvisoryProvider();
      final c = await controller(records, provider);
      final history = ImportedAdvisoryHistoryController(
        root: c.inspection.root,
        inspection: c.inspection,
        store: c.store,
      );
      await c.ask('Seed an answer', confirm: (_) async => true);
      await history.load();
      expect(history.canReviewDraft, isTrue);
      final pause = records.pause = Completer<void>();
      final reads = records.reads;
      final future = c.load(), other = history.load();
      await c.load();
      await history.load();
      await c.ask('No share', confirm: (_) async => fail('No consent request'));
      expect(c.canAsk, isFalse);
      expect(c.stopAction, isNull);
      expect(history.createPlanDraftReview(), isNull);
      expect(records.reads, reads + 2);
      c.dispose();
      history.dispose();
      pause.completeError(StateError('Late read failure'));
      await Future.wait([future, other]);
      expect(c.error, isNull);
      expect(history.error, isNull);
      expect(provider.calls, 1);
    },
  );

  for (final scenario in ['covered', 'empty', 'failed', 'disposed']) {
    testWidgets('active advisory rejects a retained reload when $scenario', (
      t,
    ) async {
      final records = PausedAnswers(), provider = AdvisoryProvider();
      final c = await controller(records, provider);
      await t.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Pending question');
      final button = find.widgetWithText(OutlinedButton, 'Reload saved answer');
      await t.ensureVisible(button);
      VoidCallback action() => t.widget<OutlinedButton>(button).onPressed!;
      final retained = action();
      final nav = Navigator.of(t.element(button));
      if (scenario == 'covered') {
        nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold()));
        await t.pumpAndSettle();
      } else if (scenario == 'disposed') {
        await t.pumpWidget(const SizedBox());
      } else {
        if (scenario == 'failed') {
          final pause = records.pause = Completer<void>();
          final pending = c.load();
          pause.completeError(StateError('History unavailable'));
          await pending;
          expect(c.error, isNotNull);
          records.pause = null;
        } else {
          await c.load();
        }
      }
      final reads = records.reads;
      retained();
      expect(records.reads, reads);
      if (scenario == 'disposed') return;
      if (scenario == 'covered') nav.pop();
      await t.pumpAndSettle();
      final fresh = action();
      fresh();
      await t.pumpAndSettle();
      fresh();
      await t.pumpAndSettle();
      expect(records.reads, reads + 1);
      expect(c.canAsk, isTrue);
      expect(c.error, isNull);
      expect(find.text('Pending question'), findsOneWidget);
      expect(provider.calls, 0);
    });
  }

  testWidgets('idle reload retains the question and does not send it', (
    tester,
  ) async {
    final records = PausedAnswers(), provider = AdvisoryProvider();
    final c = await controller(records, provider);
    await tester.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Unsent question');
    final pause = records.pause = Completer<void>();
    final reload = find.text('Reload saved answer');
    await tester.ensureVisible(reload);
    await tester.tap(reload);
    await tester.pump();
    expect(find.text('Loading saved advisory answer'), findsOneWidget);
    expect(c.canAsk, isFalse);
    pause.complete();
    await tester.pumpAndSettle();
    expect(c.canAsk, isTrue);
    expect(find.text('Unsent question'), findsOneWidget);
    expect(provider.calls, 0);
  });
}
