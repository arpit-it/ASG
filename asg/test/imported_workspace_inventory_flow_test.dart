// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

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
import 'package:asg/services/imported_workspace_inventory_host.dart';
import 'package:asg/services/imported_workspace_inventory_host_native.dart';
import 'package:asg/services/imported_workspace_inventory_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/studio_database.dart';

import 'imported_index_flow_test.dart' show nativeIndexFixture;

class CountingInventoryHost implements ImportedWorkspaceInventoryHost {
  CountingInventoryHost(this.native);
  final NativeImportedWorkspaceInventoryHost native;
  int calls = 0;
  @override
  bool get supported => native.supported;
  @override
  bool get cleanupConfirmed => native.cleanupConfirmed;
  @override
  ImportedWorkspaceInventoryObservation? get lastObservation =>
      native.lastObservation;
  @override
  Future<ImportedWorkspaceInventoryObservation> inspect(
    ImportedWorkspaceInventoryRequest r,
  ) {
    calls++;
    return native.inspect(r);
  }

  @override
  Future<void> cancel() => native.cancel();
  @override
  Future<void> dispose() => native.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual scoped name read and database reopen preserve bytes inputs and fresh consent', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    if (!await File(python).exists()) {
      markTestSkipped('Existing Mac fixture interpreter unavailable.');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final created = await Directory.systemTemp.createTemp(
      'asg-inventory-native-',
    );
    final base = Directory(await created.resolveSymbolicLinks());
    try {
      final root = await Directory('${base.path}/source').create();
      final git = await Directory('${root.path}/.git').create();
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
      final assets = {
        for (final n in [
          'imported_workspace_inventory.py',
          'imported_index.py',
          'git_head_metadata.py',
        ])
          n: await File('tools/$n').readAsString(),
      };
      final indexAssets = {
        for (final n in ['imported_index.py', 'git_head_metadata.py'])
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
          final indexRequest = await index.prepare();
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
      await File('/tmp/asg404-literal-inventory-native-reopen-receipt.json')
          .writeAsString(jsonEncode(evidence));
    } finally {
      await base.delete(recursive: true);
    }
  }, skip: !Platform.isMacOS);
}
