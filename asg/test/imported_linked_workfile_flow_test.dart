// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_workfile_host_native.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/studio_database.dart';

import 'imported_index_flow_test.dart' show nativeIndexFixture;
import 'imported_workfile_flow_test.dart' show CountingWorkfileHost;
import 'imported_index_controller_test.dart' as baseline;
import 'imported_linked_index_flow_test.dart' show LinkedHost;
import 'imported_linked_workfile_wire_test.dart' show linkedWorkfileData;
import 'imported_workfile_controller_test.dart' as flow;
import 'imported_commit_copy_host_test.dart' as process_fixture;

import 'package:asg/views/imported_workfile_panel.dart';
import 'package:flutter/material.dart';

class LinkedWorkfileHost extends flow.WorkfileHost {
  @override
  Future<ImportedWorkfileObservation> inspect(ImportedWorkfileRequest r) async {
    calls++;
    onRead?.call();
    if (this.fail) throw StateError('private error');
    return gate == null
        ? ImportedWorkfileObservation.fromJson(
            jsonEncode(linkedWorkfileData(r)),
            request: r,
          )
        : await gate!.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('linked prepare uses current captured index and exact single-use consent with zero writes', () async {
    final records = await baseline.indexRecords();
    final before = Map.of(records.values);
    final ih = LinkedHost();
    final index = baseline.indexController(records, ih);
    final h = LinkedWorkfileHost();
    final c = flow.workfileController(records, h, index);
    expect(await c.prepare(['lib/main.dart']), null);
    final ir = await index.prepare(metadataRoot: '/private/metadata');
    await index.inspect(ir!, confirmed: true);
    final cancelled = await c.prepare(['lib/main.dart']);
    expect(cancelled!.roots!.metadataRoot, '/private/metadata');
    expect(h.calls, 0);
    await c.inspect(cancelled, confirmed: false);
    final request = await c.prepare(['lib/main.dart']);
    await c.inspect(
      ImportedWorkfileRequest.restore(request!.requestJson),
      confirmed: true,
    );
    expect(h.calls, 0);
    await c.inspect(request, confirmed: true);
    expect(c.observationCurrent, true);
    expect(c.observation!.directDirectory, false);
    expect(h.calls, 1);
    final previous = c.lastObserved;
    final stale = await c.prepare(['lib/main.dart']);
    records.values[ImportedWorkfileStore.runtimeKey] = 'changed';
    await c.inspect(stale!, confirmed: true);
    expect(h.calls, 1);
    expect(c.lastObserved, same(previous));
    expect(c.observationCurrent, false);
    records.values.clear();
    records.values.addAll(before);
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    c.dispose();
    index.dispose();
  });

  test(
    'shared ownership Stop and disposal fence pending linked workfile results',
    () async {
      for (final action in ['index', 'stop', 'dispose']) {
        final records = await baseline.indexRecords();
        final index = baseline.indexController(records, LinkedHost());
        final ir = await index.prepare(metadataRoot: '/private/metadata');
        await index.inspect(ir!, confirmed: true);
        final h = LinkedWorkfileHost()..gate = Completer();
        final c = flow.workfileController(records, h, index);
        final r = await c.prepare(['lib/main.dart']);
        final pending = c.inspect(r!, confirmed: true);
        while (h.calls == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        if (action == 'index') {
          // Shared ownership blocks upstream replacement until cleanup settles.
          expect(await index.prepare(metadataRoot: '/private/other'), null);
          await c.cancel();
        } else if (action == 'stop') {
          await c.cancel();
        } else {
          c.dispose();
        }
        await pending;
        expect(c.observation, null);
        expect(c.observationCurrent, false);
        expect(h.cancels, greaterThan(0));
        expect(ImportedWorkfileStore(records).readBusy, false);
        if (action != 'dispose') c.dispose();
        index.dispose();
      }
    },
  );

  testWidgets(
    'linked consent names both roots cancellation and exact confirmation precede dispatch',
    (t) async {
      final records = await baseline.indexRecords();
      final index = baseline.indexController(records, LinkedHost());
      final ir = await index.prepare(metadataRoot: '/private/metadata');
      await index.inspect(ir!, confirmed: true);
      final h = LinkedWorkfileHost();
      final c = flow.workfileController(records, h, index);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedWorkfilePanel(
                root: '/project',
                records: records,
                index: index,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.enterText(find.byType(TextField).first, 'lib/main.dart');
      await t.tap(find.text('Review selected-file read'));
      await t.pumpAndSettle();
      expect(find.text('Compare linked working files?'), findsOneWidget);
      expect(
        find.text('Declared private metadata: /private/metadata'),
        findsOneWidget,
      );
      expect(find.text('Folder: /project'), findsOneWidget);
      expect(h.calls, 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(h.calls, 0);
      await t.tap(find.text('Review selected-file read'));
      await t.pumpAndSettle();
      await t.tap(find.text('Compare files'));
      await t.pumpAndSettle();
      expect(h.calls, 1);
      expect(c.observationCurrent, true);
      expect(t.takeException(), null);
      await t.pumpWidget(const SizedBox());
      index.dispose();
      await t.pump();
    },
  );

  test('native Stop settles an exited linked worker with open streams and cleans all five assets', () async {
    final f = await process_fixture.fixture();
    final metadata = await Directory('${f.base.path}/linked-metadata').create();
    final records = await baseline.indexRecords();
    final index = baseline.indexController(records, LinkedHost());
    final ir = await index.prepare(metadataRoot: '/private/metadata');
    await index.inspect(ir!, confirmed: true);
    final c = flow.workfileController(records, LinkedWorkfileHost(), index);
    final template = await c.prepare(['lib/main.dart']);
    final d = jsonDecode(template!.requestJson) as Map<String, dynamic>;
    d['root'] = f.request.root;
    d['metadata_root'] = metadata.path;
    d['python'] = f.request.python;
    // Recompute literal path proof lengths/hashes using the production index model.
    final marker = utf8.encode('gitdir: ${metadata.path}\n');
    final backlink = utf8.encode('${f.request.root}/.git\n');
    d['layout_acquisition'] = {
      'gitfile_sha256': sha256.convert(marker).toString(),
      'gitfile_byte_length': marker.length,
      'backlink_sha256': sha256.convert(backlink).toString(),
      'backlink_byte_length': backlink.length,
    };
    final r = ImportedWorkfileRequest.restore(jsonEncode(d));
    final p = process_fixture.CopyProcess();
    final started = Completer<void>();
    Directory? worker;
    final h = NativeImportedWorkfileHost(
      platformSupported: true,
      loadAssets: () async => {
        for (final n in [
          'imported_workfile_comparison.py',
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
          'imported_linked_workfile_comparison.py',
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
            await File('$workingDirectory/workfile-session')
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
      index.dispose();
      await f.clean();
    }
  });

  test('actual linked selected-file comparison and database reopen preserve both roots inputs and fresh consent', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    if (!await File(python).exists()) {
      markTestSkipped('Existing Mac fixture interpreter unavailable.');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final created = await Directory.systemTemp.createTemp(
      'asg-linked-workfile-native-',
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
      await Process.run('/bin/chmod', ['0600', target.path]);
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
          'imported_workfile_comparison.py',
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
          'imported_linked_workfile_comparison.py',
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
      ImportedWorkfileRequest? oldRequest;
      String? oldDigest;
      Map<String, Object?>? evidence;
      try {
        var records = await StudioDatabase.migrate(db, preferences);
        await InspectedFolderStore(records).save(root.path);
        await RuntimeSetupStore(records)
            .save(const RuntimeSetup(python: python));
        final keys = [
          ImportedWorkfileStore.runtimeKey,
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
          final host = CountingWorkfileHost(
            NativeImportedWorkfileHost(loadAssets: () async => assets),
          );
          var nonce = 0;
          final c = ImportedWorkfileController(
            root: root.path,
            store: ImportedWorkfileStore(records),
            host: host,
            index: index,
            comparisonId: () => ('${turn + 1}${++nonce}').padLeft(32, '0'),
          );
          expect(c.observation, null);
          expect(host.calls, 0);
          expect(await c.prepare(['lib/main.dart']), null);
          final indexRequest = await index.prepare(metadataRoot: git.path);
          await index.inspect(indexRequest!, confirmed: true);
          expect(index.observationCurrent, true);
          final cancelled = await c.prepare(['lib/main.dart']);
          await c.inspect(cancelled!, confirmed: false);
          expect(host.calls, 0);
          final request = await c.prepare(['lib/main.dart']);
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
          expect(c.observation!.files.single.rawBlobMatches, false);
          expect(c.observation!.files.single.executableMatches, true);
          expect(
            c.observation!.files.single.hash,
            sha256.convert(await target.readAsBytes()).toString(),
          );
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
            final retry = await c.prepare(['lib/main.dart']);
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
                    await File('tools/imported_workfile_comparison.py')
                        .readAsBytes(),
                  )
                  .toString(),
              'hostSha256': sha256
                  .convert(
                    await File(
                      'lib/services/imported_workfile_host_native.dart',
                    ).readAsBytes(),
                  )
                  .toString(),
              'modelSha256': sha256
                  .convert(
                    await File('lib/models/imported_workfile_comparison.dart')
                        .readAsBytes(),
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
      await File('/tmp/asg404-linked-workfile-native-reopen-receipt.json')
          .writeAsString(jsonEncode(evidence));
    } finally {
      await base.delete(recursive: true);
    }
  }, skip: !Platform.isMacOS);
}
