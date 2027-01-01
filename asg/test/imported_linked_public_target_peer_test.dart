// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show SourceHost, closeSource, readSource, readyHead;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;
import 'saved_dart_observation_native_test.dart' show nativeRows;

class _HeldTargetStore extends ImportedLinkedCommitSourceStore {
  _HeldTargetStore(super.records);
  Completer<void>? wait;
  int refreshes = 0;

  @override
  Future<void> refreshPublicTarget(String root) async {
    refreshes++;
    await wait?.future;
    await super.refreshPublicTarget(root);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const root = '/project';
  final key = PublicGitRefSelectionStore.key(root);
  final before = publicLocalRecord();
  Future<
    (
      Database,
      StudioDatabase,
      StudioDatabase,
      SourceHost,
      ImportedLinkedCommitSourceController,
    )
  >
  openPair() async {
    final temp = await Directory.systemTemp.createTemp('asg-linked-target-');
    addTearDown(() => temp.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${temp.path}/records.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final setup = await indexRecords();
    final head = await readyHead(setup);
    final peer = await StudioDatabase.migrate(db, prefs);
    for (final row in setup.values.entries) {
      await peer.setString(row.key, row.value);
    }
    await peer.setString(key, before);
    final reader = await StudioDatabase.migrate(db, prefs);
    final host = SourceHost();
    final source = ImportedLinkedCommitSourceController(
      root: root,
      head: head,
      store: ImportedLinkedCommitSourceStore(reader),
      host: host,
    )..setPaths(['lib/main.dart']);
    addTearDown(() => closeSource(source, head));
    return (db, peer, reader, host, source);
  }

  for (final change in ['branch', 'deletion', 'corruption']) {
    test(
      'source review requires reselecting a saved target after peer $change',
      () async {
        final (db, peer, reader, host, source) = await openPair();
        source.setCommit('d' * 40);
        await readSource(source);
        final prior = source.lastObserved!;
        final target = (await source.preparePublicTarget())!;
        await source.acceptPublicTarget(target, confirmed: true);
        final replacement = publicLocalRecord(branch: 'release/v2');
        final row = StoreRef<String, String>('records').record(key);
        switch (change) {
          case 'branch':
            await peer.setString(key, replacement);
          case 'deletion':
            await row.delete(db);
          case 'corruption':
            await row.put(db, 'PRIVATE_INVALID');
        }
        final durable = await nativeRows(db);
        expect(reader.getString(key), before);
        expect(await source.prepare(), isNull);
        expect(source.error, contains('Review saved public commit target'));
        expect(source.error, isNot(contains('PRIVATE_INVALID')));
        expect(source.confirming, isFalse);
        expect(source.canReviewPublicTarget, isTrue);
        expect(source.lastObserved, same(prior));
        expect(source.observationCurrent, isFalse);
        expect(source.commit, target.commit);
        expect(source.paths, ['lib/main.dart']);
        expect(source.publicTarget, same(target));
        expect(host.calls, 1);
        expect(await nativeRows(db), durable);

        if (change != 'branch') await peer.setString(key, replacement);
        final fresh = (await source.preparePublicTarget())!;
        expect(fresh.commit, target.commit);
        expect(fresh.recordJson, replacement);
        await source.acceptPublicTarget(fresh, confirmed: true);
        final review = (await source.prepare())!;
        expect(source.preparedPublicTarget, same(fresh));
        expect(host.calls, 1);
        expect(await nativeRows(db), {...durable, key: replacement});
        await source.inspect(review, confirmed: true);
        expect(host.calls, 2);
        expect(source.observationCurrent, isTrue, reason: source.error);
        expect(source.resultRequest, same(review));
        expect(await row.get(db), replacement);
      },
    );
  }

  for (final action in ['Stop', 'edit', 'dispose', 'HEAD']) {
    test(
      '$action retires the public target check in a source review',
      () async {
        final records = await indexRecords();
        records.values[key] = before;
        final head = await readyHead(records);
        final host = SourceHost();
        final store = _HeldTargetStore(records);
        final source = ImportedLinkedCommitSourceController(
          root: root,
          head: head,
          store: store,
          host: host,
        )..setPaths(['lib/main.dart']);
        addTearDown(() => closeSource(source, head));
        final target = (await source.preparePublicTarget())!;
        await source.acceptPublicTarget(target, confirmed: true);
        final pause = store.wait = Completer<void>();
        final pending = source.prepare();
        expect(store.refreshes, 3);
        switch (action) {
          case 'Stop':
            await source.stopAction!();
            pause.completeError(StateError('PRIVATE_REFRESH'));
          case 'edit':
            source.setCommit('c' * 40);
          case 'dispose':
            source.dispose();
          case 'HEAD':
            head.setCommonRoot('/other');
        }
        if (!pause.isCompleted) pause.complete();
        expect(await pending, isNull);
        expect(source.busy, isFalse);
        expect(source.confirming, isFalse);
        expect(host.calls, 0);
        expect(source.error, isNot(contains('PRIVATE_REFRESH')));
        if (action == 'Stop') expect(source.error, contains('stopped'));
        if (action == 'edit') {
          expect(source.commit, 'c' * 40);
          final manual = (await source.prepare())!;
          expect(source.preparedPublicTarget, isNull);
          expect(store.refreshes, 3);
          await source.inspect(manual, confirmed: false);
        }
      },
    );
  }

  test('explicit public target review recovers after a peer replaces the saved commit', () async {
    final (db, peer, reader, host, source) = await openPair();
    final replacement = publicLocalRecord(commit: 'c' * 40);

    final first = (await source.preparePublicTarget())!;
    expect(first.commit, 'b' * 40);
    await source.acceptPublicTarget(first, confirmed: true);
    final stale = (await source.prepare())!;
    await peer.setString(key, replacement);
    final durable = await nativeRows(db);
    expect(durable[key], replacement);
    expect(reader.getString(key), before);
    await source.inspect(stale, confirmed: true);
    expect(source.error, isNotNull);
    expect(source.canReviewPublicTarget, isTrue);
    expect(host.calls, 0);
    expect(await nativeRows(db), durable);

    // The new target is valid and readable from an independent snapshot.
    final reopened = await StudioDatabase.migrate(
      db,
      await SharedPreferences.getInstance(),
    );
    final control = PublicGitRefSelectionStore(
      reopened,
      root,
    ).captureLocalSource();
    expect(control.commit, 'c' * 40);
    expect(control.recordJson, replacement);

    final retry = (await source.preparePublicTarget())!;
    await source.acceptPublicTarget(retry, confirmed: true);
    final request = await source.prepare();
    expect(host.calls, 0);
    expect(await nativeRows(db), durable);
    expect(
      retry.commit,
      control.commit,
      reason: 'New source confirmation available: ${request != null}',
    );
    expect(retry.recordJson, replacement);
    expect(request, isNotNull, reason: source.error);
    expect(source.preparedPublicTarget, same(retry));
    await source.inspect(stale, confirmed: true);
    expect(source.confirming, isTrue);
    await source.inspect(request!, confirmed: false);
    expect(host.calls, 0);
    expect(await nativeRows(db), durable);

    // A change while the dialog is up must not overwrite the manual draft.
    source.setCommit('d' * 40);
    final offered = (await source.preparePublicTarget())!;
    await peer.setString(key, before);
    final latest = await nativeRows(db);
    await source.acceptPublicTarget(offered, confirmed: true);
    expect(source.commit, 'd' * 40);
    expect(source.publicTarget, isNull);
    expect(source.error, isNotNull);
    final fresh = (await source.preparePublicTarget())!;
    expect(fresh.commit, 'b' * 40);
    await source.acceptPublicTarget(offered, confirmed: true);
    expect(source.reviewingPublicTarget(fresh), isTrue);
    await source.acceptPublicTarget(fresh, confirmed: false);
    expect(source.commit, 'd' * 40);
    expect(host.calls, 0);
    expect(await nativeRows(db), latest);
  });

  for (final accepting in [false, true]) {
    testWidgets(
      'an outer page withdrawal during target refresh accepting=$accepting is final',
      (tester) async {
        final records = await indexRecords();
        final head = await readyHead(records);
        final store = _HeldTargetStore(records);
        final host = SourceHost();
        const root = '/project';
        records.values[PublicGitRefSelectionStore.key(root)] =
            publicLocalRecord();
        final source = ImportedLinkedCommitSourceController(
          root: root,
          head: head,
          store: store,
          host: host,
        )..setCommit('d' * 40);
        addTearDown(() => closeSource(source, head));
        final outer = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: outer,
            home: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: SingleChildScrollView(
                    child: ImportedLinkedCommitSourcePanel(
                      root: root,
                      head: head,
                      records: records,
                      controller: source,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final review = find.text('Review saved public commit target');
        final use = find.text('Use draft commit target');
        if (accepting) {
          await tester.tap(review);
          await tester.pumpAndSettle();
        }
        final pause = store.wait = Completer<void>();
        await tester.tap(accepting ? use : review);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(source.checkingTarget, isTrue);
        expect(find.text('Stop target review'), findsOneWidget);
        outer.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        outer.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        pause.complete();
        await tester.pumpAndSettle();
        expect(source.confirming, isFalse);
        expect(source.commit, 'd' * 40);
        expect(source.publicTarget, isNull);
        expect(use, findsNothing);
        expect(host.calls, 0);
        await tester.pumpWidget(const SizedBox());
      },
    );

    for (final reason in [
      'stop',
      'dispose',
      'HEAD',
      'edit',
      'failure',
      if (accepting) 'page',
    ]) {
      test(
        'target refresh retires on $reason during ${accepting ? "accept" : "open"}',
        () async {
          const root = '/project';
          final records = await indexRecords();
          final head = await readyHead(records);
          records.values[PublicGitRefSelectionStore.key(root)] =
              publicLocalRecord();
          final before = Map.of(records.values);
          final host = SourceHost();
          final store = _HeldTargetStore(records);
          final source = ImportedLinkedCommitSourceController(
            root: root,
            head: head,
            store: store,
            host: host,
          )..setCommit('d' * 40);
          addTearDown(() => closeSource(source, head));

          final offered = accepting
              ? (await source.preparePublicTarget())!
              : null;
          final pause = store.wait = Completer<void>();
          final pending = offered == null
              ? source.preparePublicTarget()
              : source.acceptPublicTarget(
                  offered,
                  confirmed: true,
                  stillCurrent: () => reason != 'page',
                );
          expect(source.checkingTarget, isTrue);
          expect(source.canReviewPublicTarget, isFalse);
          expect(await source.preparePublicTarget(), isNull);
          final stop = source.stopAction!;
          switch (reason) {
            case 'stop':
              await stop();
              expect(source.stopAction, isNull);
            case 'dispose':
              source.dispose();
            case 'HEAD':
              head.setCommonRoot('/other');
            case 'edit':
              source.setCommit('e' * 40);
              source.setCommit('d' * 40);
            case 'failure':
              pause.completeError(StateError('PRIVATE_FAILURE'));
          }
          if (!pause.isCompleted) pause.complete();
          await pending;
          expect(source.error, isNot(contains('PRIVATE_FAILURE')));
          if (reason == 'failure') expect(source.error, isNotNull);
          expect(source.busy, isFalse);
          expect(source.confirming, isFalse);
          expect(source.commit, 'd' * 40);
          expect(source.publicTarget, isNull);
          if (reason != 'HEAD' && reason != 'dispose') {
            final again = store.wait = Completer<void>();
            final next = source.preparePublicTarget();
            await stop();
            again.complete();
            final current = (await next)!;
            await source.acceptPublicTarget(current, confirmed: false);
            expect(host.cancels, 0);
          }
          expect(host.calls, 0);
          expect(records.values, before);
        },
      );
    }
  }
}
