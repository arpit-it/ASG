// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/imported_head_index_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_index_flow_test.dart' show LinkedHost;
import 'imported_linked_workfile_flow_test.dart' show LinkedWorkfileHost;
import 'imported_linked_head_index_flow_test.dart' show LinkedHeadHost;
import 'imported_linked_commit_source_controller_test.dart'
    show readyHead, sourceController, SourceHost, closeSource;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'source panel shows exact read scope and dispatches only after fresh consent',
    (t) async {
      final records = await indexRecords(), host = SourceHost();
      final owner = await readyHead(records);
      final c = sourceController(records, owner, host);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: owner,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Review committed-source read'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      expect(find.text('Common metadata: /common'), findsOneWidget);
      expect(find.text('Explicit commit: ${'b' * 40}'), findsOneWidget);
      expect(
        find.textContaining('Working file bodies and HEAD/reference'),
        findsOneWidget,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await t.tap(find.text('Review committed-source read'));
      await t.pumpAndSettle();
      await t.tap(find.text('Read committed source'));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.observationCurrent, true);
      expect(find.text('Completed committed-source read'), findsOneWidget);
      expect(t.takeException(), null);
      await t.pumpWidget(const SizedBox());
      closeSource(c, owner);
      await t.pump();
    },
  );

  test('real database reopen preserves history and requires a new entire upstream consent chain', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final base = await Directory.systemTemp.createTemp(
      'asg-linked-source-durable-',
    );
    var db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
    try {
      var records = await StudioDatabase.migrate(db, preferences);
      await InspectedFolderStore(records).save('/project');
      await RuntimeSetupStore(records)
          .save(const RuntimeSetup(python: '/trusted/python'));
      String? oldRequest;
      final originalInputs = {
        for (final key in [
          InspectedFolderStore.key,
          ImportedLinkedCommitSourceStore.runtimeKey,
        ])
          key: records.getString(key),
      };
      for (var turn = 0; turn < 2; turn++) {
        String nonce(int stage) =>
            (turn * 10 + stage).toRadixString(16).padLeft(32, '0');
        final index = ImportedIndexController(
          root: '/project',
          store: ImportedIndexStore(records),
          host: LinkedHost(),
          readId: () => nonce(1),
        );
        final workfile = ImportedWorkfileController(
          root: '/project',
          store: ImportedWorkfileStore(records),
          host: LinkedWorkfileHost(),
          index: index,
          comparisonId: () => nonce(2),
        );
        final head = ImportedHeadIndexController(
          root: '/project',
          store: ImportedHeadIndexStore(records),
          host: LinkedHeadHost(),
          workfile: workfile,
          readId: () => nonce(3),
        );
        head.setCommonRoot('/common');
        final host = SourceHost();
        final source =
            ImportedLinkedCommitSourceController(
                root: '/project',
                head: head,
                store: ImportedLinkedCommitSourceStore(records),
                host: host,
                readId: () => nonce(4),
              )
              ..setCommit('b' * 40)
              ..setPaths(['lib/main.dart']);
        expect(host.calls, 0);
        expect(source.observationCurrent, false);
        expect(await source.prepare(), null);
        if (turn == 1) expect(source.lastObserved!.observed, true);
        final ir = await index.prepare(metadataRoot: '/common/worktrees/owned');
        await index.inspect(ir!, confirmed: true);
        final wr = await workfile.prepare(['lib/main.dart']);
        await workfile.inspect(wr!, confirmed: true);
        final hr = await head.prepare();
        await head.inspect(hr!, confirmed: true);
        final request = await source.prepare();
        expect(host.calls, 0);
        if (oldRequest != null) expect(request!.digest, isNot(oldRequest));
        await source.inspect(request!, confirmed: true);
        expect(source.error, null);
        expect(source.observationCurrent, true);
        expect(host.calls, 1);
        expect(
          source.observation!.source!.files.single.source.byteLength,
          greaterThan(0),
        );
        expect({
          for (final key in originalInputs.keys) key: records.getString(key),
        }, originalInputs);
        oldRequest = request.digest;
        closeSource(source, head);
        await Future<void>.delayed(Duration.zero);
        if (turn == 0) {
          await db.close();
          db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
          records = await StudioDatabase.migrate(db, preferences);
        }
      }
      final sourceKey = ImportedLinkedCommitSourceStore.key('/project');
      final history = records.getString(sourceKey)!;
      expect(
        () => StudioDatabase.validate(
          ImportedLinkedCommitSourceStore.key('/other'),
          history,
        ),
        throwsFormatException,
      );
      const damaged = '{invalid preserved source history';
      final rawRecords = StoreRef<String, String>('records');
      await rawRecords.record(sourceKey).put(db, damaged);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
      records = await StudioDatabase.migrate(db, preferences);
      expect(() => records.getString(sourceKey), throwsFormatException);
      expect(await rawRecords.record(sourceKey).get(db), damaged);
      expect(
        records.getString(ImportedLinkedCommitSourceStore.runtimeKey),
        originalInputs[ImportedLinkedCommitSourceStore.runtimeKey],
      );
    } finally {
      await db.close();
      await base.delete(recursive: true);
    }
  });
}
