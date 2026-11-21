// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_index_intent.dart';
import 'package:asg/models/imported_linked_workspace_inventory_intent.dart';

import 'imported_linked_index_wire_test.dart' show linkedObservationData;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workspace_inventory_controller.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_workspace_inventory_host_native.dart';
import 'package:asg/services/imported_workspace_inventory_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/studio_database.dart';

import 'imported_index_flow_test.dart' show nativeIndexFixture;
import 'imported_workspace_inventory_flow_test.dart' show CountingInventoryHost;
import 'imported_index_controller_test.dart' as baseline;
import 'imported_linked_index_flow_test.dart' show LinkedHost;
import 'imported_linked_workspace_inventory_wire_test.dart'
    show linkedInventoryObservationData;
import 'imported_workspace_inventory_controller_test.dart' as flow;
import 'imported_commit_copy_host_test.dart' as process_fixture;

import 'package:asg/views/imported_workspace_inventory_panel.dart';
import 'package:flutter/material.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native inventory refuses interpreter aliases and temporary folders inside declared metadata before launch', () async {
    for (final alias in [false, true]) {
      final f = await process_fixture.fixture();
      final metadata = await Directory('${f.base.path}/private').create();
      var python = f.request.python;
      if (alias) {
        final target = File('${metadata.path}/python');
        await target.writeAsString('owned fixture runtime');
        await Process.run('/bin/chmod', ['0700', target.path]);
        final link = Link('${f.base.path}/outside-python');
        await link.create(target.path);
        python = link.path;
      }
      final upstream = ImportedIndexReadRequest.linked(
        intent: ImportedLinkedIndexIntent(
          root: f.request.root,
          metadataRoot: metadata.path,
          python: python,
        ),
        readId: 'a' * 32,
      );
      final value = ImportedIndexObservation.fromJson(
        jsonEncode(linkedObservationData(upstream)),
        request: upstream,
      );
      final r = ImportedWorkspaceInventoryRequest.linked(
        intent: ImportedLinkedWorkspaceInventoryIntent(
          indexRequest: upstream,
          indexObservation: value,
          scopes: ['lib'],
          inventoryId: 'b' * 32,
        ),
      );
      final foreign = await Directory('${metadata.path}/foreign-worker')
          .create();
      var starts = 0;
      final h = NativeImportedWorkspaceInventoryHost(
        platformSupported: true,
        loadAssets: () async => {
          for (final n in [
            'imported_workspace_inventory.py',
            'imported_index.py',
            'git_head_metadata.py',
            'imported_linked_index.py',
            'imported_linked_workspace_inventory.py',
          ])
            n: '# fixture',
        },
        createTemp: () async => foreign,
        groupExists: (_) => false,
        killGroup: (_) {},
        startProcess:
            (
              exe,
              args, {
              required workingDirectory,
              required runInShell,
              required includeParentEnvironment,
              required environment,
            }) async {
              starts++;
              throw StateError('must not launch');
            },
      );
      try {
        await expectLater(h.inspect(r), throwsStateError);
        expect(starts, 0);
        expect(await foreign.exists(), true);
        expect(h.cleanupConfirmed, true);
      } finally {
        await h.dispose();
        await f.clean();
      }
    }
  });

  test('linked inventory exact consent binds current upstream and durable inputs without writes', () async {
    final records = await baseline.indexRecords();
    final upstream = baseline.indexController(records, LinkedHost());
    final ir = await upstream.prepare(metadataRoot: '/private/metadata');
    await upstream.inspect(ir!, confirmed: true);
    final host = flow.InventoryHost()
      ..reply = (r) => linkedInventoryObservationData(r);
    final c = flow.inventoryController(records, host, upstream);
    final before = Map.of(records.values);
    final cancelled = await c.prepare(['lib']);
    expect(cancelled!.roots!.metadataRoot, '/private/metadata');
    expect(host.calls, 0);
    await c.inspect(cancelled, confirmed: false);
    final r = await c.prepare(['lib']);
    await c.inspect(
      ImportedWorkspaceInventoryRequest.restore(r!.requestJson),
      confirmed: true,
    );
    expect(host.calls, 0);
    await c.inspect(r, confirmed: true);
    expect(host.calls, 1);
    expect(c.observationCurrent, true);
    final previous = c.lastObserved;
    final stale = await c.prepare(['lib']);
    records.values[ImportedWorkspaceInventoryStore.runtimeKey] = 'changed';
    await c.inspect(stale!, confirmed: true);
    expect(host.calls, 1);
    expect(c.observationCurrent, false);
    expect(c.lastObserved, same(previous));
    records.values.clear();
    records.values.addAll(before);
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    c.dispose();
    upstream.dispose();
  });

  test('linked inventory rejects false membership and incomplete missing names retaining prior history', () async {
    final records = await baseline.indexRecords();
    final upstream = baseline.indexController(records, LinkedHost());
    final ir = await upstream.prepare(metadataRoot: '/private/metadata');
    await upstream.inspect(ir!, confirmed: true);
    final host = flow.InventoryHost()
      ..reply = (r) => linkedInventoryObservationData(r);
    final c = flow.inventoryController(records, host, upstream);
    final r = await c.prepare(['lib']);
    await c.inspect(r!, confirmed: true);
    final previous = c.lastObserved;
    for (final missing in [false, true]) {
      host.reply = (r) => {
        ...linkedInventoryObservationData(r),
        'files': missing
            ? <Object?>[]
            : [
                {'path': 'lib/main.dart', 'index_declaration': 'not_declared'},
                {'path': 'lib/new.dart', 'index_declaration': 'not_declared'},
              ],
      };
      final next = await c.prepare(['lib']);
      await c.inspect(next!, confirmed: true);
      expect(c.observationCurrent, false);
      expect(c.lastObserved, same(previous));
      expect(c.error, isNotNull);
    }
    c.dispose();
    upstream.dispose();
  });

  test('shared ownership Stop disposal and replacing linked upstream revoke pending inventory', () async {
    for (final action in ['upstream', 'stop', 'dispose']) {
      final records = await baseline.indexRecords();
      final upstream = baseline.indexController(records, LinkedHost());
      final ir = await upstream.prepare(metadataRoot: '/private/metadata');
      await upstream.inspect(ir!, confirmed: true);
      final host = flow.InventoryHost()
        ..reply = (r) => linkedInventoryObservationData(r);
      final c = flow.inventoryController(records, host, upstream);
      final r = await c.prepare(['lib']);
      if (action == 'upstream') {
        final newer = await upstream.prepare(metadataRoot: '/private/other');
        await upstream.inspect(newer!, confirmed: true);
        await c.inspect(r!, confirmed: true);
        expect(host.calls, 0);
      } else {
        host.gate = Completer();
        final pending = c.inspect(r!, confirmed: true);
        while (host.calls == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(await upstream.prepare(metadataRoot: '/private/other'), null);
        if (action == 'stop') {
          await c.cancel();
        } else {
          c.dispose();
        }
        await pending;
        expect(c.observation, null);
        expect(host.cancels, greaterThan(0));
      }
      expect(c.observationCurrent, false);
      expect(ImportedWorkspaceInventoryStore(records).readBusy, false);
      if (action != 'dispose') c.dispose();
      upstream.dispose();
    }
  });

  testWidgets(
    'linked name consent shows both roots and reviewed scopes before any dispatch',
    (t) async {
      final records = await baseline.indexRecords();
      final upstream = baseline.indexController(records, LinkedHost());
      final ir = await upstream.prepare(metadataRoot: '/private/metadata');
      await upstream.inspect(ir!, confirmed: true);
      final host = flow.InventoryHost()
        ..reply = (r) => linkedInventoryObservationData(r);
      final c = flow.inventoryController(records, host, upstream);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkspaceInventoryPanel(
                root: '/project',
                records: records,
                index: upstream,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.enterText(find.byType(TextField).first, 'lib');
      await t.tap(find.text('Review scoped name read'));
      await t.pumpAndSettle();
      expect(find.text('Read linked workspace names?'), findsOneWidget);
      expect(
        find.text('Declared private metadata: /private/metadata'),
        findsOneWidget,
      );
      expect(find.text('Folder: /project'), findsOneWidget);
      expect(host.calls, 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await t.tap(find.text('Review scoped name read'));
      await t.pumpAndSettle();
      await t.tap(find.text('Read names'));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.observationCurrent, true);
      expect(t.takeException(), null);
      await t.pumpWidget(const SizedBox());
      upstream.dispose();
      await t.pump();
    },
  );

  test('native linked inventory Stop settles exited worker open streams and removes all five assets', () async {
    final f = await process_fixture.fixture();
    final metadata = await Directory('${f.base.path}/private').create();
    final records = await baseline.indexRecords();
    final upstream = baseline.indexController(records, LinkedHost());
    final ir = await upstream.prepare(metadataRoot: '/private/metadata');
    await upstream.inspect(ir!, confirmed: true);
    final c = flow.inventoryController(records, flow.InventoryHost(), upstream);
    final template = await c.prepare(['lib']);
    final d = jsonDecode(template!.requestJson) as Map<String, dynamic>;
    d['root'] = f.request.root;
    d['metadata_root'] = metadata.path;
    d['python'] = f.request.python;
    final marker = utf8.encode('gitdir: ${metadata.path}\n'),
        backlink = utf8.encode('${f.request.root}/.git\n');
    d['layout_acquisition'] = {
      'gitfile_sha256': sha256.convert(marker).toString(),
      'gitfile_byte_length': marker.length,
      'backlink_sha256': sha256.convert(backlink).toString(),
      'backlink_byte_length': backlink.length,
    };
    final r = ImportedWorkspaceInventoryRequest.restore(jsonEncode(d));
    final p = process_fixture.CopyProcess();
    final started = Completer<void>();
    Directory? worker;
    final h = NativeImportedWorkspaceInventoryHost(
      platformSupported: true,
      loadAssets: () async => {
        for (final n in [
          'imported_workspace_inventory.py',
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
          'imported_linked_workspace_inventory.py',
        ])
          n: '# fixture',
      },
      createTemp: () async {
        final d = await f.base.createTemp('worker-');
        await Process.run('/bin/chmod', ['0700', d.path]);
        worker = d;
        return d;
      },
      groupExists: (_) => false,
      killGroup: (_) {},
      startProcess:
          (
            exe,
            args, {
            required workingDirectory,
            required runInShell,
            required includeParentEnvironment,
            required environment,
          }) async {
            await File('$workingDirectory/workspace-inventory-session')
                .writeAsString('${p.pid}');
            p.exited.complete(0);
            started.complete();
            return p;
          },
    );
    try {
      final pending = h.inspect(r);
      final refused = expectLater(pending, throwsStateError);
      await started.future;
      await Future<void>.delayed(Duration.zero);
      await h.cancel().timeout(const Duration(seconds: 2));
      await refused;
      expect(h.cleanupConfirmed, true);
      expect(await worker!.exists(), false);
    } finally {
      p.finish(-9);
      await h.dispose();
      c.dispose();
      upstream.dispose();
      await f.clean();
    }
  });

  test('actual linked scoped name read and database reopen preserve both roots inputs and fresh consent', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    if (!await File(python).exists()) {
      markTestSkipped('Existing Mac fixture interpreter unavailable.');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final created = await Directory.systemTemp.createTemp(
      'asg-linked-inventory-native-',
    );
    final base = Directory(await created.resolveSymbolicLinks());
    try {
      final root = await Directory('${base.path}/source').create();
      final git = await Directory('${base.path}/private-metadata').create();
      await File('${root.path}/.git').writeAsString('gitdir: ${git.path}\n');
      await File('${git.path}/gitdir').writeAsString('${root.path}/.git\n');
      await File('${git.path}/index').writeAsBytes(nativeIndexFixture());
      await File('${git.path}/HEAD').writeAsString('ref: refs/heads/main\n');
      await File('${git.path}/packed-refs')
          .writeAsString('unrelated owned metadata');
      await Directory('${root.path}/lib').create();
      final target = File('${root.path}/lib/main.dart');
      await target.writeAsBytes([0, 255, 7, 13, 10]);
      await File('${root.path}/lib/new.dart')
          .writeAsString('unindexed owned bytes');
      await File('${root.path}/untracked.txt')
          .writeAsString('preserve unrelated owned file');
      final before = <String, List<int>>{};
      await for (final e in root.list(recursive: true, followLinks: false)) {
        if (e is File) before[e.path] = await e.readAsBytes();
      }
      await for (final e in git.list(recursive: true, followLinks: false)) {
        if (e is File) before[e.path] = await e.readAsBytes();
      }
      final assets = {
        for (final n in [
          'imported_workspace_inventory.py',
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
          'imported_linked_workspace_inventory.py',
        ])
          n: await File('tools/$n').readAsString(),
      };
      final indexAssets = {
        for (final n in [
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
        ])
          n: assets[n]!,
      };
      var db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
      ImportedWorkspaceInventoryRequest? oldRequest;
      String? oldDigest;
      Map<String, Object?>? evidence;
      try {
        var records = await StudioDatabase.migrate(db, preferences);
        await InspectedFolderStore(records).save(root.path);
        await RuntimeSetupStore(records)
            .save(const RuntimeSetup(python: python));
        final keys = [
          ImportedWorkspaceInventoryStore.runtimeKey,
          InspectedFolderStore.key,
        ];
        final saved = {for (final k in keys) k: records.getString(k)};
        for (var turn = 0; turn < 2; turn++) {
          final index = ImportedIndexController(
            root: root.path,
            store: ImportedIndexStore(records),
            host: NativeImportedIndexHost(loadAssets: () async => indexAssets),
            readId: () => turn == 0 ? 'a' * 32 : 'b' * 32,
          );
          final host = CountingInventoryHost(
            NativeImportedWorkspaceInventoryHost(
              loadAssets: () async => assets,
            ),
          );
          var nonce = 0;
          final c = ImportedWorkspaceInventoryController(
            root: root.path,
            store: ImportedWorkspaceInventoryStore(records),
            host: host,
            index: index,
            inventoryId: () => ('${turn + 1}${++nonce}').padLeft(32, '0'),
          );
          expect(c.observation, null);
          expect(host.calls, 0);
          expect(await c.prepare(['lib']), null);
          final indexRequest = await index.prepare(metadataRoot: git.path);
          await index.inspect(indexRequest!, confirmed: true);
          expect(index.observationCurrent, true);
          final cancelled = await c.prepare(['lib']);
          await c.inspect(cancelled!, confirmed: false);
          expect(host.calls, 0);
          final request = await c.prepare(['lib']);
          if (oldRequest != null) {
            await c.inspect(oldRequest, confirmed: true);
            expect(host.calls, 0);
          }
          await c.inspect(request!, confirmed: true);
          expect(c.error, null);
          expect(c.observationCurrent, true);
          expect(c.observation!.observed, true);
          expect(c.observation!.directDirectory, false);
          expect(c.observation!.linkedAcquisition, isNotNull);
          expect(c.observation!.files.map((f) => f.path), [
            'lib/main.dart',
            'lib/new.dart',
          ]);
          expect(c.observation!.files.map((f) => f.indexDeclaration), [
            'indexed',
            'not_declared',
          ]);
          expect(c.observation!.indexPathsNotSeen, isEmpty);
          expect(c.observation!.gitUntracked, 'unknown');
          expect(c.observation!.authorizesCommit, false);
          expect(host.calls, 1);
          expect(host.cleanupConfirmed, true);
          expect({for (final k in keys) k: records.getString(k)}, saved);
          for (final e in before.entries) {
            expect(await File(e.key).readAsBytes(), e.value);
          }
          if (turn == 0) {
            oldRequest = request;
            oldDigest = request.digest;
            final previous = c.lastObserved;
            final lock = File('${git.path}/index.lock');
            await lock.writeAsString('owned lock');
            final retry = await c.prepare(['lib']);
            await c.inspect(retry!, confirmed: true);
            expect(c.observation!.observed, false);
            expect(c.observation!.files, isEmpty);
            expect(c.lastObserved, same(previous));
            expect(host.cleanupConfirmed, true);
            expect(await lock.readAsString(), 'owned lock');
            await lock.delete();
          } else {
            expect(request.digest, isNot(oldDigest));
            evidence = {
              'requestSha256': request.digest,
              'result': jsonDecode(c.observation!.recordJson),
              'sourceBytesPreserved': true,
              'durableInputsPreserved': true,
              'nativeCleanupConfirmed': host.cleanupConfirmed,
              'databaseReopenedWithoutReplay': true,
              'helperSha256': sha256
                  .convert(
                    await File('tools/imported_workspace_inventory.py')
                        .readAsBytes(),
                  )
                  .toString(),
              'hostSha256': sha256
                  .convert(
                    await File(
                      'lib/services/imported_workspace_inventory_host_native.dart',
                    ).readAsBytes(),
                  )
                  .toString(),
              'modelSha256': sha256
                  .convert(
                    await File(
                      'lib/models/imported_workspace_inventory_observation.dart',
                    ).readAsBytes(),
                  )
                  .toString(),
              'modelRequests': 0,
            };
          }
          c.dispose();
          index.dispose();
          await Future<void>.delayed(Duration.zero);
          if (turn == 0) {
            await db.close();
            db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
            records = await StudioDatabase.migrate(db, preferences);
            expect({for (final k in keys) k: records.getString(k)}, saved);
          }
        }
      } finally {
        await db.close();
      }
      await File('/tmp/asg404-linked-inventory-native-reopen-receipt.json')
          .writeAsString(jsonEncode(evidence));
    } finally {
      await base.delete(recursive: true);
    }
  }, skip: !Platform.isMacOS);
}
