// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show SourceHost, closeSource, readSource, readyHead;
import 'saved_dart_observation_native_test.dart' show nativeRows;

class _ControlledRefresh extends ImportedLinkedCommitSourceStore {
  _ControlledRefresh(super.records);
  final refreshed = Completer<void>();
  Completer<void>? pause;
  int refreshes = 0;

  @override
  Future<void> refresh(String root, {bool includePlan = false}) async {
    refreshes++;
    expect(includePlan, isFalse);
    await super.refresh(root, includePlan: includePlan);
    if (!refreshed.isCompleted) refreshed.complete();
    await pause?.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final key = ImportedLinkedCommitSourceStore.key('/project');
  late Database db;
  late StudioDatabase writer, reader;
  late ImportedHeadIndexController head;
  late ImportedLinkedCommitSourceController peer, first;
  late SourceHost host;
  late _ControlledRefresh store;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('asg-source-retry-');
    addTearDown(() => dir.delete(recursive: true));
    db = await databaseFactoryIo.openDatabase('${dir.path}/source.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final setup = await indexRecords();
    head = await readyHead(setup);
    writer = await StudioDatabase.migrate(db, prefs);
    for (final row in setup.values.entries) {
      await writer.setString(row.key, row.value);
    }
    var nonce = 0;
    ImportedLinkedCommitSourceController open(
      ImportedLinkedCommitSourceStore sourceStore,
      SourceHost host,
    ) =>
        ImportedLinkedCommitSourceController(
            root: '/project',
            head: head,
            store: sourceStore,
            host: host,
            readId: () => (++nonce).toRadixString(16).padLeft(32, '0'),
          )
          ..setCommit('b' * 40)
          ..setPaths(['lib/main.dart']);

    peer = open(ImportedLinkedCommitSourceStore(writer), SourceHost());
    addTearDown(() => closeSource(peer, head));
    await readSource(peer);
    expect(peer.observationCurrent, isTrue, reason: peer.error);
    reader = await StudioDatabase.migrate(db, prefs);
    host = SourceHost();
    store = _ControlledRefresh(reader);
    first = open(store, host);
    addTearDown(first.dispose);
  });

  test(
    'a new source review recovers after a peer replaces the original',
    () async {
      final previous = reader.getString(key)!;
      final stale = (await first.prepare())!;

      await readSource(peer);
      expect(peer.observationCurrent, isTrue, reason: peer.error);
      final after = await nativeRows(db);
      expect(after[key], isNot(previous));
      expect(reader.getString(key), previous);
      await first.inspect(stale, confirmed: true);
      expect(first.error, isNotNull);
      expect(first.observationCurrent, isFalse);
      expect(first.canPreparePlanning, isFalse);
      expect(first.canPrepare, isTrue);
      expect(host.calls, 0);
      expect(await nativeRows(db), after);
      expect(store.refreshes, 1);

      final retry = await first.prepare();
      expect(retry, isNotNull, reason: first.error);
      expect(retry!.readId, isNot(stale.readId));
      await first.inspect(stale, confirmed: true);
      expect(first.confirming, isTrue);
      await first.inspect(retry, confirmed: false);
      expect(first.observationCurrent, isFalse);
      expect(first.canPreparePlanning, isFalse);
      expect(host.calls, 0);
      expect(await nativeRows(db), after);
      final fresh = (await first.prepare())!;
      await first.inspect(retry, confirmed: true);
      expect(first.confirming, isTrue);
      expect(host.calls, 0);
      expect(await nativeRows(db), after);
      await first.inspect(fresh, confirmed: true);
      expect(host.calls, 1);
      expect(store.refreshes, 3);
      expect(first.observationCurrent, isTrue, reason: first.error);
      expect(first.resultRequest, same(fresh));
      expect(reader.getString(key), isNot(after[key]));
      expect(await nativeRows(db), {...after, key: reader.getString(key)!});
    },
  );

  test(
    'a second replacement during refresh still needs a new review',
    () async {
      final pause = store.pause = Completer<void>();
      final pending = first.prepare();
      await store.refreshed.future;
      await readSource(peer);
      expect(peer.observationCurrent, isTrue, reason: peer.error);
      final after = await nativeRows(db);
      pause.complete();
      expect(await pending, isNull);
      expect(first.confirming, isFalse);
      expect(first.observationCurrent, isFalse);
      final retry = (await first.prepare())!;
      await first.inspect(retry, confirmed: false);
      expect(host.calls, 0);
      expect(await nativeRows(db), after);
    },
  );

  test(
    'corrupt original blocks review until the peer repairs its bytes',
    () async {
      final previous = first.lastObserved;
      final initial = await nativeRows(db);
      await StoreRef<String, String>('records').record(key).put(db, '{');
      expect(await first.prepare(), isNull);
      expect(first.error, isNotNull);
      expect(first.lastObserved, same(previous));
      expect(first.observationCurrent, isFalse);
      expect(first.confirming, isFalse);
      expect(host.calls, 0);
      expect(await nativeRows(db), {...initial, key: '{'});

      await writer.setString(key, initial[key]!);
      final retry = await first.prepare();
      expect(retry, isNotNull, reason: first.error);
      await first.inspect(retry!, confirmed: false);
      expect(host.calls, 0);
      expect(await nativeRows(db), initial);
      expect(first.lastObserved, same(previous));
      expect(first.observationCurrent, isFalse);
    },
  );

  for (final dispose in [false, true]) {
    test(
      'peer waits for delayed ${dispose ? 'disposal' : 'Stop'} cleanup',
      () async {
        final started = Completer<void>();
        final cleanup = Completer<void>();
        host.onRead = started.complete;
        host.gate = Completer<ImportedLinkedCommitSourceObservation>();
        if (dispose) {
          host.onDispose = () => cleanup.future;
        } else {
          host.onCancel = () => cleanup.future;
        }
        final request = (await first.prepare())!;
        final pending = first.inspect(request, confirmed: true);
        await started.future;
        final other = ImportedLinkedCommitSourceStore(writer);
        expect(other.readBusy, isFalse);
        final changes = <bool>[];
        peer.addListener(() => changes.add(peer.workerBlocked));
        if (dispose) {
          first.dispose();
        } else {
          unawaited(first.cancel());
        }
        try {
          expect(other.readBusy, isTrue);
          expect(other.acquire, throwsStateError);
          await Future<void>.delayed(Duration.zero);
          expect(changes, contains(true));
        } finally {
          cleanup.complete();
        }
        await pending;
        await Future<void>.delayed(Duration.zero);
        expect(changes.last, isFalse);
        expect(peer.canPrepare, isTrue);
        await readSource(peer);
        expect(peer.observationCurrent, isTrue);
      },
    );
  }

  test('peer change during inspection rejects the late result', () async {
    final previous = first.lastObserved;
    final started = Completer<void>();
    host.onRead = started.complete;
    host.gate = Completer<ImportedLinkedCommitSourceObservation>();
    final request = (await first.prepare())!;
    final pending = first.inspect(request, confirmed: true);
    await started.future;
    await readSource(peer);
    expect(peer.observationCurrent, isTrue, reason: peer.error);
    final after = await nativeRows(db);
    host.gate!.complete(await SourceHost().inspect(request));
    await pending;
    expect(store.refreshes, 1);
    expect(first.error, isNotNull);
    expect(first.lastObserved, same(previous));
    expect(first.observationCurrent, isFalse);
    expect(first.canPreparePlanning, isFalse);
    expect(store.readBusy, isFalse);
    final retry = (await first.prepare())!;
    await first.inspect(retry, confirmed: false);
    expect(host.calls, 1);
    expect(await nativeRows(db), after);
  });

  for (final action in ['Stop', 'dispose', 'paths', 'HEAD', 'new HEAD']) {
    test(
      '$action during original refresh cannot expose a late review',
      () async {
        final before = await nativeRows(db);
        final previous = first.lastObserved;
        final pause = store.pause = Completer<void>();
        final pending = first.prepare();
        expect(first.busy, isTrue);
        expect(store.refreshes, 1);
        expect(await first.prepare(), isNull);
        switch (action) {
          case 'Stop':
            await first.stopAction!();
          case 'dispose':
            first.dispose();
          case 'paths':
            first.setPaths(['lib/other.dart']);
            first.setPaths(['lib/main.dart']);
          case 'HEAD':
            head.setCommonRoot('/other');
          case 'new HEAD':
            final old = head.resultRequest;
            final next = (await head.prepare())!;
            await head.inspect(next, confirmed: true);
            expect(head.observationCurrent, isTrue, reason: head.error);
            expect(head.resultRequest, isNot(same(old)));
        }
        pause.complete();
        expect(await pending, isNull);
        expect(first.confirming, isFalse);
        expect(first.lastObserved, same(previous));
        expect(first.observationCurrent, isFalse);
        expect(host.calls, 0);
        expect(await nativeRows(db), before);
      },
    );
  }
}
