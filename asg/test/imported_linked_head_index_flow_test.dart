// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_workfile_host_native.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/imported_head_index_host_native.dart';
import 'package:asg/services/imported_head_index_store.dart';
import 'package:asg/services/imported_head_index_read_journal_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/studio_database.dart';

import 'imported_index_flow_test.dart' show nativeIndexFixture;

import 'imported_head_index_flow_test.dart'
    show nativeHeadFixture, packNativeFixture, CountingHeadIndexHost;

import 'dart:async';

import 'imported_commit_copy_host_test.dart' as process_fixture;

import 'package:flutter/material.dart';
import 'package:asg/views/imported_head_index_panel.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_linked_index_flow_test.dart' show LinkedHost;
import 'imported_linked_workfile_flow_test.dart' show LinkedWorkfileHost;
import 'imported_workfile_controller_test.dart' as workfile_flow;
import 'imported_head_index_controller_test.dart' as head_flow;
import 'imported_linked_head_index_wire_test.dart'
    show linkedHeadData, linkedHeadRequest;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;

class LinkedHeadHost extends head_flow.HeadIndexHost {
  Map<String, Object?> patch = {};
  @override
  Future<ImportedHeadIndexObservation> inspect(
    ImportedHeadIndexRequest r,
  ) async {
    calls++;
    onRead?.call();
    if (this.fail) throw StateError('private fixture');
    return gate == null
        ? ImportedHeadIndexObservation.fromJson(
            jsonEncode({...linkedHeadData(r), ...patch}),
            request: r,
          )
        : await gate!.future;
  }
}

Future<ImportedWorkfileController> readyLinked(ProposalRecords records) async {
  final index = baseline.indexController(records, LinkedHost());
  final ir = await index.prepare(metadataRoot: '/common/worktrees/owned');
  await index.inspect(ir!, confirmed: true);
  final c = workfile_flow.workfileController(
    records,
    LinkedWorkfileHost(),
    index,
  );
  final r = await c.prepare(['lib/main.dart']);
  await c.inspect(r!, confirmed: true);
  expect(c.observationCurrent, true);
  return c;
}

const linkedHeadAssetNames = [
  'imported_head_index.py',
  'imported_pack_objects.py',
  'imported_commit_source.py',
  'imported_index.py',
  'git_head_metadata.py',
  'imported_linked_index.py',
  'imported_linked_head_index.py',
];
ImportedHeadIndexRequest nativeRequest(
  String root,
  String private,
  String common,
  String python,
) {
  final d = jsonDecode(linkedHeadRequest().requestJson) as Map<String, dynamic>;
  final marker = utf8.encode('gitdir: $private\n'),
      backlink = utf8.encode('$root/.git\n');
  return ImportedHeadIndexRequest.restore(
    jsonEncode({
      ...d,
      'root': root,
      'python': python,
      'metadata_root': private,
      'common_root': common,
      'layout_acquisition': {
        'gitfile_sha256': sha256.convert(marker).toString(),
        'gitfile_byte_length': marker.length,
        'backlink_sha256': sha256.convert(backlink).toString(),
        'backlink_byte_length': backlink.length,
      },
    }),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native linked HEAD rejects resolved runtime aliases and temporary output in common metadata', () async {
    for (final mode in ['runtime', 'temp']) {
      final f = await process_fixture.fixture();
      final common = await Directory('${f.base.path}/common').create();
      final private = await Directory('${common.path}/worktrees/owned')
          .create(recursive: true);
      var python = f.request.python;
      if (mode == 'runtime') {
        final copied = await File(python).copy('${common.path}/owned-python');
        await Process.run('/bin/chmod', ['0700', copied.path]);
        final alias = await Link('${f.base.path}/runtime-alias')
            .create(copied.path);
        python = alias.path;
      }
      final r = nativeRequest(
        f.request.root,
        private.path,
        common.path,
        python,
      );
      var launches = 0, assetReads = 0;
      Directory? rejected;
      final h = NativeImportedHeadIndexHost(
        platformSupported: true,
        loadAssets: () async {
          assetReads++;
          return {for (final n in linkedHeadAssetNames) n: '# trusted fixture'};
        },
        createTemp: () async {
          rejected = await Directory('${common.path}/rejected-output').create();
          await Process.run('/bin/chmod', ['0700', rejected!.path]);
          return rejected!;
        },
        startProcess:
            (
              exe,
              args, {
              required workingDirectory,
              required runInShell,
              required includeParentEnvironment,
              required environment,
            }) async {
              launches++;
              throw StateError('must not launch');
            },
      );
      try {
        await expectLater(h.inspect(r), throwsStateError);
        expect(launches, 0);
        expect(h.cleanupConfirmed, true);
        expect(assetReads, mode == 'runtime' ? 0 : 1);
        if (rejected != null) {
          expect(await rejected!.exists(), true);
          expect(await rejected!.list().isEmpty, true);
        }
      } finally {
        await h.dispose();
        await f.clean();
      }
    }
  });

  test('native Stop settles exited linked HEAD worker with open streams and seven assets', () async {
    final f = await process_fixture.fixture();
    final common = await Directory('${f.base.path}/common').create();
    final private = await Directory('${common.path}/worktrees/owned')
        .create(recursive: true);
    final r = nativeRequest(
      f.request.root,
      private.path,
      common.path,
      f.request.python,
    );
    final p = process_fixture.CopyProcess(), started = Completer<void>();
    Directory? worker;
    final h = NativeImportedHeadIndexHost(
      platformSupported: true,
      loadAssets: () async => {
        for (final n in linkedHeadAssetNames) n: '# trusted fixture',
      },
      createTemp: () async {
        final d = await f.base.createTemp('head-worker-');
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
            for (final n in linkedHeadAssetNames) {
              expect(await File('$workingDirectory/$n').exists(), true);
            }
            expect(
              await File('$workingDirectory/imported_head_index_entry.py')
                  .readAsString(),
              contains("'imported_linked_head_index.py'"),
            );
            await File('$workingDirectory/head-index-session')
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
      await f.clean();
    }
  });

  test('linked HEAD exact consent replay and changed common input preserve records', () async {
    final records = await baseline.indexRecords();
    final workfile = await readyLinked(records), host = LinkedHeadHost();
    final before = Map<String, String>.of(records.values);
    records.updatesSeen.clear();
    final c = head_flow.headIndexController(records, host, workfile);
    expect(await c.prepare(), null);
    c.setCommonRoot('/common');
    final cancelled = await c.prepare();
    expect(host.calls, 0);
    await c.inspect(cancelled!, confirmed: false);
    final r = await c.prepare();
    await c.inspect(
      ImportedHeadIndexRequest.restore(r!.requestJson),
      confirmed: true,
    );
    expect(host.calls, 0);
    expect(records.values, before);
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    await c.inspect(r, confirmed: true);
    expect(c.error, null);
    expect(host.calls, 1);
    expect(c.observationCurrent, true);
    final journalKey = ImportedHeadIndexReadJournalStore.key('/project');
    final journal = ImportedHeadIndexReadJournalStore(
      records,
      '/project',
    ).load();
    expect(journal.attempts, hasLength(1));
    expect(journal.attempts.single.state.name, 'returned');
    expect(journal.lastReturnedSequence, 1);
    expect(journal.nextSequence, 2);
    expect(records.values.keys.toSet().difference(before.keys.toSet()), {
      journalKey,
    });
    for (final entry in before.entries) {
      expect(records.values[entry.key], entry.value);
    }
    final afterRead = Map<String, String>.of(records.values);
    final writesAfterRead = records.updatesSeen
        .where((m) => m.isNotEmpty)
        .length;
    expect(writesAfterRead, greaterThan(0));
    final previous = c.lastObserved;
    await c.inspect(r, confirmed: true);
    expect(host.calls, 1);
    final stale = await c.prepare();
    c.setCommonRoot('/other');
    await c.inspect(stale!, confirmed: true);
    expect(host.calls, 1);
    expect(c.lastObserved, same(previous));
    expect(c.observationCurrent, false);
    expect(records.values, afterRead);
    expect(
      records.updatesSeen.where((m) => m.isNotEmpty).length,
      writesAfterRead,
    );
    expect(
      records.updatesSeen.every(
        (m) => m.keys.every((key) => key == journalKey),
      ),
      true,
    );
    c.dispose();
    head_flow.closeWorkfile(workfile);
  });

  test('changed common runtime upstream Stop and disposal fence pending HEAD results', () async {
    for (final action in ['common', 'runtime', 'upstream', 'stop', 'dispose']) {
      final records = await baseline.indexRecords();
      final workfile = await readyLinked(records), host = LinkedHeadHost();
      final c = head_flow.headIndexController(records, host, workfile)
        ..setCommonRoot('/common');
      final first = await c.prepare();
      await c.inspect(first!, confirmed: true);
      final previous = c.lastObserved;
      host.gate = Completer();
      final r = await c.prepare();
      final pending = c.inspect(r!, confirmed: true);
      await waitUntil(() => host.calls == 2);
      if (action == 'common') {
        c.setCommonRoot('/other');
      } else if (action == 'runtime') {
        records.values[ImportedHeadIndexStore.runtimeKey] = 'changed';
      } else if (action == 'upstream') {
        workfile.dispose();
      } else if (action == 'stop') {
        await c.cancel();
      } else {
        c.dispose();
      }
      if (!host.gate!.isCompleted) {
        host.gate!.complete(
          ImportedHeadIndexObservation.fromJson(
            jsonEncode(linkedHeadData(r)),
            request: r,
          ),
        );
      }
      await pending;
      expect(c.lastObserved, same(previous));
      expect(c.observationCurrent, false);
      expect(ImportedHeadIndexStore(records).readBusy, false);
      if (action != 'dispose') c.dispose();
      if (action != 'upstream') workfile.dispose();
      workfile.index.dispose();
    }
  });

  test('forged linked common proof and comparison facts retain last successful evidence', () async {
    final records = await baseline.indexRecords();
    final workfile = await readyLinked(records), host = LinkedHeadHost();
    final c = head_flow.headIndexController(records, host, workfile)
      ..setCommonRoot('/common');
    final first = await c.prepare();
    await c.inspect(first!, confirmed: true);
    final previous = c.lastObserved;
    for (final patch in <Map<String, Object?>>[
      {'common_root': '/other'},
      {'index_byte_length': 0},
      {'layout_acquisition': null},
      {'files': <Object?>[]},
    ]) {
      host.patch = patch;
      final r = await c.prepare();
      await c.inspect(r!, confirmed: true);
      expect(c.lastObserved, same(previous));
      expect(c.observationCurrent, false);
      expect(c.error, isNotNull);
    }
    c.dispose();
    head_flow.closeWorkfile(workfile);
  });

  testWidgets(
    'linked HEAD consent names three roots proof and limits before dispatch',
    (t) async {
      final records = await baseline.indexRecords();
      final workfile = await readyLinked(records), host = LinkedHeadHost();
      final c = head_flow.headIndexController(records, host, workfile);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedHeadIndexPanel(
                root: '/project',
                records: records,
                workfile: workfile,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.enterText(find.byType(TextField), '/common');
      await t.pumpAndSettle();
      await t.tap(find.text('Review declared-object read'));
      await t.pumpAndSettle();
      expect(
        find.text('Private metadata: /common/worktrees/owned'),
        findsOneWidget,
      );
      expect(find.text('Explicit common metadata: /common'), findsOneWidget);
      expect(
        find.textContaining('Expected .git declaration SHA-256:'),
        findsOneWidget,
      );
      expect(find.textContaining('128 descriptors'), findsOneWidget);
      expect(host.calls, 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await t.tap(find.text('Review declared-object read'));
      await t.pumpAndSettle();
      await t.tap(find.text('Read declared objects'));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.observationCurrent, true);
      expect(t.takeException(), null);
      await t.pumpWidget(const SizedBox());
      head_flow.closeWorkfile(workfile);
      await t.pump();
    },
  );

  test('actual three-root linked HEAD packed read and database reopen preserve inputs and fresh consent', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    if (!await File(python).exists()) {
      markTestSkipped('Existing Mac fixture interpreter unavailable.');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final created = await Directory.systemTemp.createTemp(
      'asg-head-index-native-',
    );
    final base = Directory(await created.resolveSymbolicLinks());
    try {
      final root = await Directory('${base.path}/source').create();
      final git = await Directory('${base.path}/common').create();
      final private = await Directory('${git.path}/worktrees/owned')
          .create(recursive: true);
      await File('${root.path}/.git')
          .writeAsString('gitdir: ${private.path}\n');
      await File('${private.path}/gitdir').writeAsString('${root.path}/.git\n');
      await File('${private.path}/commondir').writeAsString('../..\n');
      final source = utf8.encode('void main() {}\r\n');
      final ids = await nativeHeadFixture(git, source);
      await File('${git.path}/HEAD').rename('${private.path}/HEAD');
      final commitFile = File(
        '${git.path}/objects/${ids.$1.substring(0, 2)}/${ids.$1.substring(2)}',
      );
      final commitBytes = await commitFile.readAsBytes();
      await packNativeFixture(git, python);
      final packed = File('${git.path}/packed-refs');
      final loose = File('${git.path}/refs/heads/main');
      await packed.writeAsString(
        '# pack-refs with: peeled fully-peeled sorted \n${ids.$1} refs/heads/main\n',
      );
      await loose.delete();
      await File('${private.path}/index').writeAsBytes(nativeIndexFixture());
      await Directory('${root.path}/lib').create();
      final target = File('${root.path}/lib/main.dart');
      await target.writeAsBytes(source);
      await Process.run('/bin/chmod', ['0600', target.path]);
      await File('${root.path}/untracked.bin').writeAsBytes([0, 255, 7]);
      final before = <String, List<int>>{};
      await for (final e in root.list(recursive: true, followLinks: false)) {
        if (e is File) before[e.path] = await e.readAsBytes();
      }
      await for (final e in git.list(recursive: true, followLinks: false)) {
        if (e is File) before[e.path] = await e.readAsBytes();
      }
      final assets = {
        for (final n in [
          'imported_head_index.py',
          'imported_linked_index.py',
          'imported_linked_head_index.py',
          'imported_pack_objects.py',
          'imported_index.py',
          'git_head_metadata.py',
          'imported_commit_source.py',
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
      final workfileAssets = {
        ...indexAssets,
        'imported_linked_workfile_comparison.py': await File(
          'tools/imported_linked_workfile_comparison.py',
        ).readAsString(),
        'imported_workfile_comparison.py': await File(
          'tools/imported_workfile_comparison.py',
        ).readAsString(),
      };
      var db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
      ImportedHeadIndexRequest? oldRequest;
      String? oldDigest;
      Map<String, Object?>? evidence;
      try {
        var records = await StudioDatabase.migrate(db, preferences);
        await InspectedFolderStore(records).save(root.path);
        await RuntimeSetupStore(records)
            .save(const RuntimeSetup(python: python));
        final keys = [
          ImportedHeadIndexStore.runtimeKey,
          InspectedFolderStore.key,
        ];
        final saved = {for (final k in keys) k: records.getString(k)};
        for (var turn = 0; turn < 2; turn++) {
          if (turn == 1) {
            // Owned fixture transition: loose commit and ref precedence after reopen.
            await commitFile.writeAsBytes(commitBytes);
            before[commitFile.path] = await commitFile.readAsBytes();
            await loose.writeAsString('${ids.$1}\n');
            await packed.writeAsString(
              '# pack-refs with: peeled fully-peeled sorted \n${'b' * 40} refs/heads/main\n',
            );
            before[loose.path] = await loose.readAsBytes();
            before[packed.path] = await packed.readAsBytes();
          }
          final index = ImportedIndexController(
            root: root.path,
            store: ImportedIndexStore(records),
            host: NativeImportedIndexHost(loadAssets: () async => indexAssets),
            readId: () => turn == 0 ? 'a' * 32 : 'b' * 32,
          );
          final workfile = ImportedWorkfileController(
            root: root.path,
            store: ImportedWorkfileStore(records),
            host: NativeImportedWorkfileHost(
              loadAssets: () async => workfileAssets,
            ),
            index: index,
            comparisonId: () => turn == 0 ? 'c' * 32 : 'd' * 32,
          );
          final host = CountingHeadIndexHost(
            NativeImportedHeadIndexHost(loadAssets: () async => assets),
          );
          var nonce = 0;
          final c = ImportedHeadIndexController(
            root: root.path,
            store: ImportedHeadIndexStore(records),
            host: host,
            workfile: workfile,
            readId: () => ('${turn + 1}${++nonce}').padLeft(32, '0'),
          );
          c.setCommonRoot(git.path);
          expect(c.observation, null);
          expect(host.calls, 0);
          expect(await c.prepare(), null);
          final ir = await index.prepare(metadataRoot: private.path);
          await index.inspect(ir!, confirmed: true);
          expect(index.observationCurrent, true);
          expect(await c.prepare(), null);
          final wr = await workfile.prepare(['lib/main.dart']);
          await workfile.inspect(wr!, confirmed: true);
          expect(workfile.error, null);
          expect(workfile.observationCurrent, true);
          final cancelled = await c.prepare();
          await c.inspect(cancelled!, confirmed: false);
          expect(host.calls, 0);
          final request = await c.prepare();
          if (oldRequest != null) {
            await c.inspect(oldRequest, confirmed: true);
            expect(host.calls, 0);
          }
          await c.inspect(request!, confirmed: true);
          expect(c.error, null);
          expect(c.observationCurrent, true);
          expect(c.observation!.observed, true);
          expect(request.directDirectory, false);
          expect(request.commonRoot, git.path);
          expect(request.linkedRoots!.metadataRoot, private.path);
          expect(c.observation!.linkedAcquisition!.commondirByteLength, 6);
          expect(c.observation!.headOid, ids.$1);
          expect(c.observation!.treeOid, ids.$2);
          expect(c.observation!.declaredRef, 'refs/heads/main');
          final acquisition = c.observation!.objectAcquisition!;
          expect(acquisition.packedObjectCount, greaterThan(0));
          expect(acquisition.looseObjectCount, turn == 0 ? 0 : 1);
          expect(acquisition.maxDeltaDepth, 2);
          expect(acquisition.wholePackIntegrityVerified, false);
          expect(acquisition.indexes.length, 1);
          final packIndex =
              (await Directory('${git.path}/objects/pack').list().toList())
                  .whereType<File>()
                  .singleWhere((file) => file.path.endsWith('.idx'));
          expect(
            acquisition.indexes.single.indexHash,
            sha256.convert(await packIndex.readAsBytes()).toString(),
          );
          final reference = c.observation!.referenceAcquisition!;
          expect(reference.source.name, turn == 0 ? 'packedRef' : 'looseRef');
          expect(
            reference.packedRefsHash,
            sha256.convert(await packed.readAsBytes()).toString(),
          );
          expect(reference.packedRefsByteLength, await packed.length());
          expect(reference.packedRefsEntryCount, 1);
          expect(c.observation!.files.single.indexMatchesTree, false);
          expect(c.observation!.files.single.workingBytesMatchTree, true);
          expect(
            c.observation!.files.single.workingExecutableMatchesTree,
            true,
          );
          expect(
            c.observation!.authorizesCommit ||
                c.observation!.gitStateVerified ||
                c.observation!.repositoryAuthenticated,
            false,
          );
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
            final lock = File('${git.path}/packed-refs.lock');
            await lock.writeAsString('owned lock');
            final retry = await c.prepare();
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
              'sourceAndObjectsPreserved': true,
              'durableInputsPreserved': true,
              'nativeCleanupConfirmed': host.cleanupConfirmed,
              'databaseReopenedWithoutReplay': true,
              'helperSha256': sha256
                  .convert(
                    await File('tools/imported_linked_head_index.py')
                        .readAsBytes(),
                  )
                  .toString(),
              'hostSha256': sha256
                  .convert(
                    await File(
                      'lib/services/imported_head_index_host_native.dart',
                    ).readAsBytes(),
                  )
                  .toString(),
              'modelSha256': sha256
                  .convert(
                    await File(
                      'lib/models/imported_head_index_observation.dart',
                    ).readAsBytes(),
                  )
                  .toString(),
              'packHelperSha256': sha256
                  .convert(
                    await File('tools/imported_pack_objects.py').readAsBytes(),
                  )
                  .toString(),
              'objectAcquisitionModelSha256': sha256
                  .convert(
                    await File('lib/models/imported_object_acquisition.dart')
                        .readAsBytes(),
                  )
                  .toString(),
              'modelRequests': 0,
              'fixtureObjectTransition': 'packed depth2 objects then loose commit with packed trees and blobs after reopen',
              'fixtureReferenceTransition': 'packed fallback then loose precedence with differing packed label after reopen',
              'referenceModelSha256': sha256
                  .convert(
                    await File('lib/models/imported_reference_acquisition.dart')
                        .readAsBytes(),
                  )
                  .toString(),
            };
          }
          c.dispose();
          workfile.dispose();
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
      await File('/tmp/asg404-linked-head-native-reopen-receipt.json')
          .writeAsString(jsonEncode(evidence));
    } finally {
      await base.delete(recursive: true);
    }
  }, skip: !Platform.isMacOS);
}
