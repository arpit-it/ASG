// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_controller_test.dart'
    show CopyHost, FramedCopyStore;
import 'imported_linked_commit_copy_recheck_controller_test.dart'
    show LinkedRecheckHost;
import 'imported_linked_commit_edit_controller_test.dart'
    show HeldLinkedEditStore, LinkedEditHost, linkedReview, waitHeld;
import 'imported_linked_commit_edit_store_test.dart' show readyOriginalCopy;
import 'imported_linked_commit_proposal_state_test.dart' show PreviewFixture;
import 'imported_linked_planning_state_test.dart' show replaceHistory;
import 'saved_dart_observation_native_test.dart' show nativeRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const root = '/project';
  final source = ImportedLinkedCommitSourceStore.key(root);
  late Database db;
  late StudioDatabase session, peer;
  late PreviewFixture fixture;
  late Map<String, String> original;
  late CopyHost copyHost;
  late LinkedRecheckHost reader;
  late LinkedEditHost editHost;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('linked-repair-');
    addTearDown(() => dir.delete(recursive: true));
    db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    peer = await StudioDatabase.migrate(db, prefs);
    fixture = await readyOriginalCopy();
    for (final entry in fixture.records.values.entries) {
      await peer.setString(entry.key, entry.value);
    }
    original = await nativeRows(db);
    session = await StudioDatabase.migrate(db, prefs);
    copyHost = CopyHost();
    reader = LinkedRecheckHost();
    editHost = LinkedEditHost();
  });

  ImportedLinkedCommitProposalController comparison() {
    final owner = ImportedLinkedCommitProposalController(
      inspection: planningInspection(),
      context: fixture.context,
      store: ImportedLinkedCommitProposalStore(session),
    );
    addTearDown(owner.dispose);
    return owner;
  }

  ImportedLinkedCommitCopyController copy(
    ImportedLinkedCommitCopyStore copies,
  ) {
    final inspection = planningInspection();
    final owner = ImportedLinkedCommitCopyController(
      root: root,
      inspection: inspection,
      store: copies,
      host: copyHost,
      expectedHistoryDigest: copies.read(inspection).saved.digest,
    );
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
    });
    return owner;
  }

  ImportedLinkedCommitEditController edit(ImportedLinkedCommitEditStore store) {
    final owner = ImportedLinkedCommitEditController(
      root: root,
      inspection: planningInspection(),
      store: store,
      reader: reader,
      host: editHost,
      expectedCopyDigest: ImportedLinkedCommitCopyStore(session)
          .history(root)
          .record
          .digest,
    );
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
    });
    return owner;
  }

  // A sibling screen sees a peer's change, then its exact repair. The
  // initiating screen never reloads, and may not repaint between the two.
  Future<void> restore({
    required bool removed,
    required Future<void> Function() retained,
    required bool Function() actionable,
  }) async {
    final sibling = comparison();
    final reads = reader.calls;
    void noDispatch() {
      expect([copyHost.calls, reader.calls, editHost.calls], [0, reads, 0]);
    }

    await sibling.load();
    expect(actionable(), isTrue, reason: 'Unchanged reload');
    final row = StoreRef<String, String>('records').record(source);
    if (removed) {
      await row.delete(db);
    } else {
      await row.put(db, '{');
    }
    await sibling.load();
    expect(sibling.canPreview, isFalse);
    if (removed) {
      // No getter or callback on the initiating controller during the gap.
      expect(session.getString(source), isNull);
      expect(await nativeRows(db), Map.of(original)..remove(source));
    } else {
      expect(() => session.getString(source), throwsFormatException);
      await retained();
      noDispatch();
      expect(await nativeRows(db), {...original, source: '{'});
    }
    await peer.setString(source, original[source]!);
    await sibling.load();
    expect(sibling.canPreview, isTrue, reason: sibling.error);
    expect(session.getString(source), original[source]);
    await retained();
    noDispatch();
    expect(await nativeRows(db), original);
    expect(actionable(), isFalse);
  }

  for (final removed in [false, true]) {
    final repair = removed
        ? 'Restoring a deleted original'
        : 'Repairing a corrupt original';

    test('$repair does not renew Save', () async {
      final owner = comparison();
      Future<void> preview() async {
        await owner.load();
        await owner.preview('lib/main.dart', '// pending comparison\n');
        expect(owner.canSave, isTrue, reason: owner.error);
      }

      await preview();
      final old = owner.proposal!;
      await restore(
        removed: removed,
        retained: () => owner.save(old),
        actionable: () => owner.canSave,
      );
      expect(owner.stale, isTrue);
      await preview();
      await owner.save(old);
      expect(owner.canSave, isTrue);
      expect(await nativeRows(db), original);
    });

    test('$repair does not renew original copy consent', () async {
      final owner = copy(ImportedLinkedCommitCopyStore(session));
      Future<void> review() async {
        await owner.load();
        await owner.review('/copies');
        expect(owner.canPrepare, isTrue, reason: owner.error);
      }

      await review();
      final old = owner.draft!;
      final history = owner.history!;
      await restore(
        removed: removed,
        retained: () => owner.prepare(old),
        actionable: () => owner.canPrepare,
      );
      expect(owner.stale, isTrue);
      expect(owner.canReviewReceipt(history), isTrue);
      await review();
      await owner.prepare(old);
      expect(owner.canPrepare, isTrue);
      expect(copyHost.calls, 0);
      expect(await nativeRows(db), original);
    });

    for (final read in [true, false]) {
      final action = read ? 'read' : 'prepare';
      test('$repair does not renew proposed copy $action consent', () async {
        final owner = edit(ImportedLinkedCommitEditStore(session));
        Future<void> review() async {
          await owner.load();
          expect(owner.canReview, isTrue, reason: owner.error);
          if (!read) {
            await linkedReview(owner);
            expect(owner.canPrepare, isTrue, reason: owner.error);
          }
        }

        await review();
        final selection = owner.readReview!;
        final draft = owner.draft;
        Future<void> retained() => read
            ? owner.review(
                '/proposal-output',
                readAuthorized: true,
                expectedReview: selection,
              )
            : owner.prepare(draft!);
        bool actionable() => read ? owner.canReview : owner.canPrepare;
        await restore(
          removed: removed,
          retained: retained,
          actionable: actionable,
        );
        expect(owner.readReview, isNull);
        await review();
        await retained();
        expect(actionable(), isTrue);
        expect(reader.calls, read ? 0 : 2);
        expect(editHost.calls, 0);
        expect(await nativeRows(db), original);
      });
    }
  }

  Future<void> replaceAndRestore() async {
    replaceHistory(fixture.records);
    final changed = fixture.records.values[source]!;
    expect(changed, isNot(original[source]));
    await session.setString(source, changed);
    await session.setString(source, original[source]!);
  }

  for (final prepare in [false, true]) {
    test(
      'a source change during verification blocks proposed copy ${prepare ? 'dispatch' : 'read'}',
      () async {
        final store = HeldLinkedEditStore(session);
        final owner = edit(store);
        await owner.load();
        if (prepare) await linkedReview(owner);
        store.hold = 'inputs';
        final fence = store.fence = Completer<void>();
        final pending = prepare
            ? owner.prepare(owner.draft!)
            : linkedReview(owner);
        try {
          await waitHeld(() => store.entered == 'inputs');
          await replaceAndRestore();
        } finally {
          fence.complete();
          await pending;
        }
        expect(reader.calls, prepare ? 1 : 0);
        expect(editHost.calls, 0);
        expect(owner.canPrepare, isFalse);
        expect(owner.canAcknowledge, prepare);
        expect(store.recovered, prepare);
        expect(await nativeRows(db), {
          ...original,
          if (prepare)
            ImportedLinkedCommitEditStore.key(root): owner.history!.recordJson,
        });
      },
    );
  }

  test(
    'original copy keeps the prior receipt and recovers an interrupted intent',
    () async {
      final store = FramedCopyStore(session);
      final owner = copy(store);
      await owner.load();
      final previous = owner.history!.lastPrepared!.request.digest;
      await owner.review('/copies');
      store.hold = 'postAck';
      final fence = store.fence = Completer<void>();
      final pending = owner.prepare(owner.draft!);
      try {
        await waitHeld(() => store.entered == 'postAck');
        await replaceAndRestore();
      } finally {
        fence.complete();
        await pending;
      }
      expect(copyHost.calls, 0);
      expect(owner.history!.lastPrepared!.request.digest, previous);
      expect(owner.canAcknowledge, isTrue);
      expect(await nativeRows(db), {
        ...original,
        ImportedLinkedCommitCopyStore.key(root): owner.history!.recordJson,
      });
    },
  );

  test(
    'only an observed change of this original retires an active review',
    () async {
      final owner = comparison();
      await owner.load();
      await owner.preview('lib/main.dart', '// current proposal\n');
      final value = original[source]!;
      await session.setString(source, value);
      final other = StoreRef<String, String>('records')
          .record(ImportedLinkedCommitSourceStore.key('/other'));
      await other.put(db, '{');
      await ImportedLinkedCommitSourceStore(session).refresh('/other');
      await other.delete(db);
      await session.commitRecords(
        expected: {source: value},
        updates: {source: value},
        authorize: () {},
      );
      expect(owner.canSave, isTrue);
      replaceHistory(fixture.records);
      final changed = fixture.records.values[source]!;
      await session.commitRecords(
        expected: {source: value},
        updates: {source: changed},
        authorize: () {},
      );
      await session.commitRecords(
        expected: {source: changed},
        updates: {source: value},
        authorize: () {},
      );
      expect(owner.canSave, isFalse);
      expect(await nativeRows(db), original);
    },
  );
}
