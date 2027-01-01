// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/public_git_ref_controller.dart';
import 'package:asg/models/public_git_ref.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'public_git_ref_controller_test.dart' show PublicClient, preparePublic;
import 'public_git_ref_test.dart'
    show publicObservation, publicReply, publicRequest;
import 'saved_dart_observation_native_test.dart' show nativeRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const root = '/workspace';
  final key = PublicGitRefSelectionStore.key(root);
  late Database db;
  late StudioDatabase reader, peer;
  late PublicClient client;
  late PublicGitRefController current;

  PublicGitRefController openReview(PublicClient provider) {
    final controller = PublicGitRefController(
      root: root,
      client: provider,
      store: PublicGitRefSelectionStore(reader, root),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<void> selectOnPeer(String digit) async {
    final store = PublicGitRefSelectionStore(
      peer,
      root,
      now: () => DateTime.utc(2026, 12, 18),
    );
    final observation = PublicGitRefObservation.parse(
      publicReply(sha: digit * 40),
      request: publicRequest(),
      observedAt: DateTime.utc(2026, 12, 17),
    );
    await store.save(observation, store.capture(), authorize: () {});
  }

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('asg-branch-peer-');
    addTearDown(() => temp.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = await databaseFactoryIo.openDatabase('${temp.path}/records.db');
    addTearDown(db.close);
    peer = await StudioDatabase.migrate(db, prefs);
    await InspectedFolderStore(peer).save(root);
    await selectOnPeer('b');
    // Each window has a separate cache over the same durable records.
    reader = await StudioDatabase.migrate(db, prefs);
    client = PublicClient();
    current = openReview(client);
    expect(current.historical!.observation.commit, 'b' * 40);
    expect(client.requests, isEmpty);
  });

  Future<void> review() async {
    await current.inspect(preparePublic(current), confirmed: true);
    expect(current.canSave, isTrue);
    expect(current.observation!.commit, 'a' * 40);
  }

  test(
    'restoring prior selection bytes cannot revive a rejected Save',
    () async {
      await review();
      final before = await nativeRows(db);
      final save = current.save;
      await selectOnPeer('c');
      final changed = await nativeRows(db);
      await save();
      expect(await nativeRows(db), changed);
      expect(current.error, isNotNull);
      final allowedAfterFailure = current.canSave;
      await selectOnPeer('b');
      expect(await nativeRows(db), before);
      await save();
      await current.save();
      expect(await nativeRows(db), before);
      expect(allowedAfterFailure, isFalse);
      expect(current.canSave, isFalse);
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'reopen after a conflict sees the peer and allows a new explicit Save',
    () async {
      await review();
      await selectOnPeer('c');
      final before = await nativeRows(db);
      await current.save();
      expect(current.error, isNotNull);
      current.dispose();
      final provider = PublicClient();
      final reopened = openReview(provider);
      expect(reopened.historical!.encode(), before[key]);
      expect(reopened.canSave, isFalse);
      expect(reopened.observation, isNull);
      expect(provider.requests, isEmpty);
      await reopened.inspect(preparePublic(reopened), confirmed: true);
      expect(reopened.canSave, isTrue);
      expect(await nativeRows(db), before);
      await reopened.save();
      expect(reopened.error, isNull);
      expect(reopened.historical!.observation.commit, 'a' * 40);
      expect(await nativeRows(db), {
        ...before,
        key: reopened.historical!.encode(),
      });
      expect(provider.requests, hasLength(1));
    },
  );

  test(
    'withdrawn workspace membership prevents retry of a reviewed Save',
    () async {
      await review();
      await peer.setString(InspectedFolderStore.key, '["/other"]');
      final before = await nativeRows(db);
      await current.save();
      expect(current.error, isNotNull);
      expect(current.canSave, isFalse);
      expect(await nativeRows(db), before);
      expect(client.requests, hasLength(1));
    },
  );

  test(
    'peer replacement before confirmation prevents provider dispatch',
    () async {
      final pending = preparePublic(current);
      await selectOnPeer('c');
      final before = await nativeRows(db);
      await current.inspect(pending, confirmed: true);
      expect(client.requests, isEmpty);
      expect(current.observation, isNull);
      expect(current.canSave, isFalse);
      expect(await nativeRows(db), before);
    },
  );

  test(
    'a peer replacement during a lookup leaves its reply ineligible',
    () async {
      client.read = (request) async {
        await selectOnPeer('c');
        return publicObservation(request);
      };
      await current.inspect(preparePublic(current), confirmed: true);
      expect(client.requests, hasLength(1));
      expect(current.observation, isNull);
      expect(current.canSave, isFalse);
      expect((await nativeRows(db))[key], peer.getString(key));
    },
  );
}
