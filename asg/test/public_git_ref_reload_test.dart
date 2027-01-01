// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'dart:async';

import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart'
    show PublicClient, preparePublic, publicController;
import 'public_git_ref_screen_test.dart' show showBranch, fillPublic;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicSelection;

class _Records extends PublicRecords implements PublicBranchHistoryStorage {
  Future<void> Function()? onRefresh;
  int reads = 0;
  @override
  Future<void> refreshPublicBranch(String root) async {
    expect(root, '/workspace');
    reads++;
    await onRefresh?.call();
  }
}

void main() {
  final key = PublicGitRefSelectionStore.key('/workspace');
  final saved = publicSelection().encode();
  const label = 'Reload saved history';

  testWidgets('reload is local, keeps fields and retires old Save buttons', (
    t,
  ) async {
    final r = _Records(), client = PublicClient();
    final c = await showBranch(t, client, r);
    expect(r.reads, 0);
    final oldReload = c.reloadAction!;
    await c.inspect(preparePublic(c), confirmed: true);
    await t.pumpAndSettle();
    expect(c.canSave, isTrue);
    final oldSave = c.save;
    await oldReload();
    expect(c.canSave, isTrue);
    expect(r.reads, 2);
    r.onRefresh = () async => r.values[key] = saved;
    final reload = find.text(label);
    await t.ensureVisible(reload);
    await t.tap(reload);
    await t.pumpAndSettle();
    expect(c.historical?.encode(), saved);
    expect(c.canSave, isFalse);
    expect(c.observation, isNotNull);
    expect(find.text('feature/fix'), findsOneWidget);
    await oldSave();
    expect(r.values[key], saved);
    expect(r.reads, 3);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  for (final mode in ['stop', 'dispose', 'corrupt', 'removed', 'failure']) {
    test('pending local reload retains previous history on $mode', () async {
      final r = _Records()..values[key] = saved;
      final client = PublicClient();
      final c = publicController(client, r);
      addTearDown(c.dispose);
      final gate = Completer<void>();
      r.onRefresh = () async {
        await gate.future;
        switch (mode) {
          case 'corrupt':
            r.values[key] = 'PRIVATE';
          case 'removed':
            r.values[InspectedFolderStore.key] = '[]';
          case 'failure':
            throw StateError('PRIVATE');
          default:
            r.values.remove(key);
        }
      };
      final work = c.reloadAction!();
      expect(c.busy, isTrue);
      expect(c.reloadAction, isNull);
      if (mode == 'dispose') c.dispose();
      if (mode == 'stop') {
        await c.stopAction!();
        expect(c.stopping, isTrue);
        expect(c.stopAction, isNull);
      }
      gate.complete();
      await work;
      expect(c.busy, isFalse);
      expect(c.historical?.encode(), saved);
      expect(c.canSave, isFalse);
      expect(client.requests, isEmpty);
      expect(client.cancelled, 0);
      if (c.isDisposed) return;
      expect(c.error, isNotNull);
      expect(c.error, isNot(contains('PRIVATE')));
      r.onRefresh = () async {
        r.values[InspectedFolderStore.key] = '["/workspace"]';
        r.values.remove(key);
      };
      await c.reloadAction!();
      expect(c.error, isNull);
      expect(c.historical, isNull);
      expect(client.requests, isEmpty);
    });
  }

  for (final afterReply in [false, true]) {
    test(
      'Stop while checking durable branch inputs afterReply=$afterReply',
      () async {
        final r = _Records(), client = PublicClient();
        final c = publicController(client, r);
        addTearDown(c.dispose);
        final entered = Completer<void>(), release = Completer<void>();
        r.onRefresh = () async {
          if (r.reads == (afterReply ? 2 : 1)) {
            entered.complete();
            await release.future;
          }
        };
        final review = c.inspect(preparePublic(c), confirmed: true);
        await entered.future;
        await c.cancel();
        expect(c.busy, isTrue);
        expect(c.canSave, isFalse);
        release.complete();
        await review;
        expect(c.observation, isNull);
        expect(c.busy, isFalse);
        expect(client.requests.length, afterReply ? 1 : 0);
        expect(client.cancelled, 0);
      },
    );
  }

  test('a failed durable recheck cannot grant a retry', () async {
    final r = _Records(), client = PublicClient();
    final c = publicController(client, r);
    addTearDown(c.dispose);
    await c.inspect(preparePublic(c), confirmed: true);
    r.fail = true;
    r.onRefresh = () async => throw StateError('PRIVATE');
    await c.save();
    expect(c.canSave, isFalse);
    expect(c.error, isNot(contains('PRIVATE')));
    expect(c.observation, isNotNull);
    expect(r.values[key], isNull);
  });

  test('an ordinary storage failure allows a new explicit Save only', () async {
    final r = _Records(), client = PublicClient();
    final c = publicController(client, r);
    addTearDown(c.dispose);
    await c.inspect(preparePublic(c), confirmed: true);
    final old = c.save;
    r.fail = true;
    await old();
    expect(c.canSave, isTrue);
    r.fail = false;
    await old();
    expect(r.values[key], isNull);
    await c.save();
    expect(c.error, isNull);
    expect(r.values[key], isNotNull);
    expect(client.requests, hasLength(1));
  });
  test(
    'a cached conflict cannot be erased by the failed Save refresh',
    () async {
      final r = _Records(), client = PublicClient();
      final c = publicController(client, r);
      addTearDown(c.dispose);
      await c.inspect(preparePublic(c), confirmed: true);
      r.values[key] = saved;
      r.onRefresh = () async {
        r.values.remove(key);
      };
      await c.save();
      expect(c.canSave, isFalse);
      await c.save();
      expect(r.values[key], isNull);
    },
  );

  test(
    'a new review must show a changed history before replacing it',
    () async {
      final r = _Records(), client = PublicClient();
      final c = publicController(client, r);
      addTearDown(c.dispose);
      await c.inspect(preparePublic(c), confirmed: true);
      r.values[key] = saved;
      await c.save();
      expect(c.historical, isNull);
      expect(
        c.prepare(owner: 'Example', repository: 'Repo', branch: 'feature/fix'),
        isNull,
      );
      expect(c.error, contains('Reload'));
      await c.reloadAction!();
      expect(c.historical?.encode(), saved);
      await c.inspect(preparePublic(c), confirmed: true);
      expect(c.canSave, isTrue);
      expect(r.values[key], saved);
      expect(client.requests, hasLength(2));
    },
  );
  for (final afterReply in [false, true]) {
    testWidgets(
      'returning to a withdrawn page during refresh afterReply=$afterReply cannot resume a read',
      (t) async {
        final r = _Records(), client = PublicClient();
        final c = publicController(client, r);
        var active = true;
        final gate = Completer<void>();
        r.onRefresh = () async {
          if (r.reads == (afterReply ? 2 : 1)) await gate.future;
        };
        await t.pumpWidget(
          MaterialApp(
            home: PublicGitRefScreen(
              root: c.root,
              records: r,
              controller: c,
              workspaceCurrent: () => active,
            ),
          ),
        );
        await fillPublic(t);
        final button = find.text('Review public branch');
        Future<void> confirm() async {
          await t.ensureVisible(button);
          await t.pumpAndSettle();
          await t.tap(button);
          await t.pumpAndSettle();
          await t.tap(find.text('Read public branch'));
          await t.pump();
        }

        await confirm();
        expect(c.busy, isTrue);
        expect(r.reads, afterReply ? 2 : 1);
        // A parent may change ownership without rebuilding this page.
        active = false;
        await t.pump();
        active = true;
        await t.pump();
        gate.complete();
        await t.pumpAndSettle();
        expect(client.requests.length, afterReply ? 1 : 0);
        expect(c.observation, isNull);
        expect(c.canSave, isFalse);
        await confirm();
        await t.pumpAndSettle();
        expect(c.canSave, isTrue);
        expect(client.requests.length, afterReply ? 2 : 1);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
}
