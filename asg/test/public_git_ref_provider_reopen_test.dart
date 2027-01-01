// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/public_git_ref_controller.dart';
import 'package:asg/models/public_git_ref.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/public_git_ref_client_native.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'public_git_ref_client_test.dart' show PublicHttp, PublicResponse;
import 'public_git_ref_test.dart' show publicObservation, publicReply;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const root = '/workspace';
  final key = PublicGitRefSelectionStore.key(root);
  final rows = StoreRef<String, String>('records');
  late Database db;
  late StudioDatabase records;
  late String saved;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('asg-reopen-branch-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final path = '${dir.path}/records.db';
    final first = await databaseFactoryIo.openDatabase(path);
    try {
      final session = await StudioDatabase.migrate(first, prefs);
      await InspectedFolderStore(session).save(root);
      final store = PublicGitRefSelectionStore(session, root);
      saved = (await store.save(
        publicObservation(),
        store.capture(),
        authorize: () {},
      )).encode();
    } finally {
      await first.close();
    }
    db = await databaseFactoryIo.openDatabase(path);
    addTearDown(db.close);
    records = await StudioDatabase.migrate(db, prefs);
  });

  for (final status in [
    HttpStatus.notFound,
    HttpStatus.tooManyRequests,
    null,
  ]) {
    test(
      'reopened branch needs fresh approval and Save after ${status ?? 'Stop'}',
      () async {
        final listening = Completer<void>();
        final body = status == null
            ? StreamController<List<int>>(onListen: listening.complete)
            : null;
        final first = PublicHttp(
          response: PublicResponse(
            statusCode: status ?? HttpStatus.ok,
            stream: body?.stream,
          ),
        );
        final retry = PublicHttp(
          response: PublicResponse(
            stream: Stream.value(utf8.encode(publicReply(sha: 'b' * 40))),
          ),
        );
        final responses = [first, retry];
        var requests = 0, writes = 0;
        rows.addOnChangesListener(db, (txn, changes) {
          writes += changes.length;
        });
        final controller = PublicGitRefController(
          root: root,
          store: PublicGitRefSelectionStore(records, root),
          client: NativePublicGitRefClient(
            supported: true,
            createClient: () => responses[requests++],
          ),
        );
        addTearDown(controller.dispose);

        Future<void> unchanged() async {
          expect(controller.historical!.encode(), saved);
          expect(records.getString(key), saved);
          expect(await rows.record(key).get(db), saved);
          expect(writes, 0);
        }

        final draft = controller.savedBranchAction!()!;
        expect(draft.branch, 'feature/fix');
        PublicGitRefRequest review() => controller.prepare(
          owner: draft.owner,
          repository: draft.repository,
          branch: draft.branch,
        )!;
        final original = review();
        expect(requests, 0);
        await unchanged();
        final pending = controller.inspect(original, confirmed: true);
        if (body != null) {
          await listening.future.timeout(const Duration(seconds: 3));
          await controller.stopAction!();
          await body.close();
          expect(first.request.aborts, greaterThan(0));
        }
        await pending;
        expect(first.url, draft.endpoint);
        expect(first.request.closes, 1);
        expect(first.closes, greaterThan(0));
        expect(controller.error, isNotNull);
        expect(controller.busy, isFalse);
        expect(controller.cleanupUncertain, isFalse);
        expect(controller.canSave, isFalse);
        expect(controller.observation, isNull);
        expect(controller.savedBranchAction!()!.data, draft.data);
        final obsoleteSave = controller.save;
        final fresh = review();
        await controller.inspect(original, confirmed: true);
        expect(controller.confirming, isTrue);
        expect(requests, 1);
        expect(retry.url, isNull);
        await unchanged();
        await controller.inspect(fresh, confirmed: true);
        expect(retry.url, draft.endpoint);
        expect(retry.request.closes, 1);
        expect(retry.closes, 1);
        expect(requests, 2);
        expect(controller.error, isNull);
        expect(controller.canSave, isTrue);
        expect(controller.observation!.commit, 'b' * 40);
        await obsoleteSave();
        await unchanged();
        await controller.save();
        expect(controller.error, isNull);
        expect(controller.historical!.observation.commit, 'b' * 40);
        expect(await rows.record(key).get(db), controller.historical!.encode());
        expect(writes, 1);
        expect(requests, 2);
      },
    );
  }
}
