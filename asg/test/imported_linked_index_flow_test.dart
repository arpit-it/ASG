// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_index_intent.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_index_panel.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_linked_index_wire_test.dart' show linkedObservationData;
import 'imported_index_flow_test.dart'
    show nativeIndexFixture, CountingIndexHost;
import 'imported_commit_copy_host_test.dart' as process_fixture;

class LinkedHost extends baseline.IndexHost {
  @override
  Future<ImportedIndexObservation> inspect(ImportedIndexReadRequest r) async {
    calls++;
    onRead?.call();
    if (this.fail) throw StateError('private error');
    return gate == null
        ? ImportedIndexObservation.fromJson(
            jsonEncode(linkedObservationData(r)),
            request: r,
          )
        : await gate!.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('two-root prepare uses app records only; exact consent and durable inputs fence dispatch', () async {
    final records = await baseline.indexRecords();
    final before = Map.of(records.values);
    final host = LinkedHost();
    final c = baseline.indexController(records, host);
    expect(await c.prepare(metadataRoot: '/PROJECT/private'), null);
    expect(host.calls, 0);
    final first = await c.prepare(metadataRoot: '/private/metadata');
    expect(first!.linkedIntent!.metadataRoot, '/private/metadata');
    await c.inspect(
      ImportedIndexReadRequest.restore(first.requestJson),
      confirmed: true,
    );
    expect(host.calls, 0);
    await c.inspect(first, confirmed: false);
    final next = await c.prepare(metadataRoot: '/private/other');
    expect(next!.digest, isNot(first.digest));
    records.values[ImportedIndexStore.runtimeKey] = 'changed';
    await c.inspect(next, confirmed: true);
    expect(host.calls, 0);
    records.values.clear();
    records.values.addAll(before);
    final fresh = await c.prepare(metadataRoot: '/private/metadata');
    await c.inspect(fresh!, confirmed: true);
    expect(c.observationCurrent, true);
    expect(c.observation!.directDirectory, false);
    expect(host.calls, 1);
    expect(records.values, before);
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    c.dispose();
  });

  test('Stop and disposal cannot publish a delayed linked result', () async {
    for (final dispose in [false, true]) {
      final records = await baseline.indexRecords();
      final h = LinkedHost()..gate = Completer();
      final c = baseline.indexController(records, h);
      final r = await c.prepare(metadataRoot: '/private/metadata');
      final pending = c.inspect(r!, confirmed: true);
      while (h.calls == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      if (dispose) {
        c.dispose();
      } else {
        await c.cancel();
      }
      await pending;
      expect(c.observation, null);
      expect(h.cancels, greaterThan(0));
      expect(ImportedIndexStore(records).readBusy, false);
      if (!dispose) c.dispose();
    }
  });

  testWidgets(
    'linked dialog reviews both roots before dispatch and explains separate file consent',
    (t) async {
      final records = await baseline.indexRecords();
      final h = LinkedHost();
      final c = baseline.indexController(records, h);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedIndexPanel(
                root: '/project',
                records: records,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Review linked index'));
      await t.pumpAndSettle();
      expect(h.calls, 0);
      await t.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '/private/metadata',
      );
      await t.tap(find.text('Review both folders'));
      await t.pumpAndSettle();
      expect(
        find.text('Read linked-worktree index declarations?'),
        findsOneWidget,
      );
      expect(
        find.text('Private metadata folder: /private/metadata'),
        findsOneWidget,
      );
      expect(find.text('Folder: /project'), findsOneWidget);
      expect(h.calls, 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(h.calls, 0);
      await t.tap(find.text('Review linked index'));
      await t.pumpAndSettle();
      await t.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '/private/metadata',
      );
      await t.tap(find.text('Review both folders'));
      await t.pumpAndSettle();
      await t.tap(find.text('Read index'));
      await t.pumpAndSettle();
      expect(h.calls, 1);
      expect(c.observationCurrent, true);
      expect(
        find.textContaining(
          'Selected files and scoped workspace names each require',
        ),
        findsOneWidget,
      );
      expect(t.takeException(), null);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );

  testWidgets(
    'busy compact linked read keeps Stop visible without an extra disabled profile action',
    (t) async {
      for (final platform in [TargetPlatform.linux, TargetPlatform.macOS]) {
        final records = await baseline.indexRecords();
        final h = LinkedHost()..gate = Completer();
        final c = baseline.indexController(records, h);
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              platform: platform,
              visualDensity: VisualDensity.standard,
            ),
            home: Scaffold(
              body: ImportedIndexPanel(
                root: '/project',
                records: records,
                controller: c,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final request = await c.prepare(metadataRoot: '/private/metadata');
        final pending = c.inspect(request!, confirmed: true);
        for (var i = 0; i < 20 && h.calls == 0; i++) {
          await t.pump();
        }
        expect(h.calls, 1);
        await t.pump();
        expect(find.text('Review linked index'), findsNothing);
        expect(find.text('Stop index read'), findsOneWidget);
        expect(t.takeException(), isNull, reason: '$platform busy');
        await t.tap(find.text('Stop index read'));
        await t.pumpAndSettle();
        await pending;
        expect(c.busy, false);
        expect(find.text('Review linked index'), findsOneWidget);
        expect(t.takeException(), isNull, reason: '$platform stopped');
        await t.pumpWidget(const SizedBox());
        await t.pump();
      }
    },
  );

  test('native Stop settles exited worker with still-open streams and awaits cleanup', () async {
    final f = await process_fixture.fixture();
    final metadata = await Directory('${f.base.path}/linked-metadata').create();
    final r = ImportedIndexReadRequest.linked(
      intent: ImportedLinkedIndexIntent(
        root: f.request.root,
        metadataRoot: metadata.path,
        python: f.request.python,
      ),
      readId: 'a' * 32,
    );
    final p = process_fixture.CopyProcess();
    final started = Completer<void>();
    final h = NativeImportedIndexHost(
      platformSupported: true,
      loadAssets: () async => {
        for (final n in [
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
        ])
          n: '# trusted fixture',
      },
      createTemp: () async {
        final d = await f.base.createTemp('worker-');
        await Process.run('/bin/chmod', ['0700', d.path]);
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
            await File('$workingDirectory/index-session')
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
    } finally {
      p.finish(-9);
      await h.dispose();
      await f.clean();
    }
  });

  test('actual owned two-root native read after database reopen preserves all inputs', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    if (!Platform.isMacOS || !await File(python).exists()) {
      markTestSkipped('Mac owned fixture interpreter unavailable.');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final created = await Directory.systemTemp.createTemp(
      'asg-linked-index-native-',
    );
    final base = Directory(await created.resolveSymbolicLinks());
    try {
      final root = await Directory('${base.path}/source').create();
      final metadata = await Directory('${base.path}/private').create();
      await File('${root.path}/.git')
          .writeAsString('gitdir: ${metadata.path}\n');
      await File('${metadata.path}/gitdir')
          .writeAsString('${root.path}/.git\n');
      await File('${metadata.path}/index').writeAsBytes(nativeIndexFixture());
      await File('${root.path}/keep.dart').writeAsString('owned working bytes');
      await File('${metadata.path}/HEAD').writeAsString('unread head');
      await Link('${metadata.path}/commondir')
          .create('${base.path}/never-traversed');
      final savedBytes = <String, List<int>>{};
      for (final d in [root, metadata]) {
        await for (final e in d.list(followLinks: false)) {
          if (e is File) savedBytes[e.path] = await e.readAsBytes();
        }
      }
      final assets = {
        for (final n in [
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
        ])
          n: await File('tools/$n').readAsString(),
      };
      CountingIndexHost host() => CountingIndexHost(
        NativeImportedIndexHost(loadAssets: () async => assets),
      );
      var database = await databaseFactoryIo.openDatabase(
        '${base.path}/app.db',
      );
      try {
        var records = await StudioDatabase.migrate(database, preferences);
        await InspectedFolderStore(records).save(root.path);
        await RuntimeSetupStore(records)
            .save(const RuntimeSetup(python: python));
        final keys = [ImportedIndexStore.runtimeKey, InspectedFolderStore.key];
        final durable = {for (final k in keys) k: records.getString(k)};
        final h = host();
        final c = ImportedIndexController(
          root: root.path,
          store: ImportedIndexStore(records),
          host: h,
          readId: () => 'a' * 32,
        );
        final cancelled = await c.prepare(metadataRoot: metadata.path);
        await c.inspect(cancelled!, confirmed: false);
        expect(h.calls, 0);
        final first = await c.prepare(metadataRoot: metadata.path);
        await c.inspect(first!, confirmed: true);
        expect(c.error, null);
        expect(c.observationCurrent, true);
        expect(c.observation!.directDirectory, false);
        final hash = c.observation!.indexHash;
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        await database.close();
        database = await databaseFactoryIo.openDatabase('${base.path}/app.db');
        records = await StudioDatabase.migrate(database, preferences);
        final second = host();
        final next = ImportedIndexController(
          root: root.path,
          store: ImportedIndexStore(records),
          host: second,
          readId: () => 'b' * 32,
        );
        expect(next.observation, null);
        final fresh = await next.prepare(metadataRoot: metadata.path);
        await next.inspect(first, confirmed: true);
        expect(second.calls, 0);
        await next.inspect(fresh!, confirmed: true);
        expect(next.error, null);
        expect(next.observation!.indexHash, hash);
        expect(second.cleanupConfirmed, true);
        final receipt = {
          'request': jsonDecode(fresh.requestJson),
          'response': jsonDecode(next.observation!.recordJson),
          'reopened': true,
          'cleanupConfirmed': true,
          'modelRequests': 0,
          'sourceAndMetadataBytesPreserved': true,
        };
        await File('${metadata.path}/index.lock')
            .writeAsString('owned fixture lock');
        final locked = await next.prepare(metadataRoot: metadata.path);
        await next.inspect(locked!, confirmed: true);
        expect(next.observation!.observed, false);
        expect(next.lastObserved!.indexHash, hash);
        await File('${metadata.path}/index.lock').delete();
        expect({for (final k in keys) k: records.getString(k)}, durable);
        for (final e in savedBytes.entries) {
          expect(await File(e.key).readAsBytes(), e.value);
        }
        expect(
          await Link('${metadata.path}/commondir').target(),
          '${base.path}/never-traversed',
        );
        receipt['helpers'] = {
          for (final e in assets.entries)
            e.key: sha256.convert(utf8.encode(e.value)).toString(),
        };
        await File('/tmp/asg404-linked-index-native-reopen-receipt.json')
            .writeAsString(jsonEncode(receipt));
        next.dispose();
        await Future<void>.delayed(Duration.zero);
      } finally {
        await database.close();
      }
    } finally {
      await base.delete(recursive: true);
    }
  });
}
