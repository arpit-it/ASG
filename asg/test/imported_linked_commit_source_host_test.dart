// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:crypto/crypto.dart';
import 'package:asg/services/imported_linked_commit_source_host_native.dart';

import 'imported_commit_copy_host_test.dart' as original;
import 'imported_linked_head_index_wire_test.dart'
    show linkedHeadRequest, linkedHeadData;
import 'imported_linked_commit_source_wire_test.dart' show linkedSourceData;
import 'imported_head_index_flow_test.dart'
    show nativeHeadFixture, packNativeFixture;
import 'imported_index_flow_test.dart' show nativeIndexFixture;

const sourceAssets = [
  'imported_linked_commit_source.py',
  'imported_linked_head_index.py',
  'imported_linked_index.py',
  'imported_head_index.py',
  'imported_pack_objects.py',
  'imported_commit_source.py',
  'imported_index.py',
  'git_head_metadata.py',
];

ImportedLinkedCommitSourceIntent forRoot(
  String root,
  String python,
  String id, {
  String? commit,
  String? indexHash,
  int? indexLength,
}) {
  final d = jsonDecode(linkedHeadRequest().requestJson) as Map<String, dynamic>;
  final common = '${Directory(root).parent.path}/common',
      metadata = '$common/worktrees/owned';
  final marker = utf8.encode('gitdir: $metadata\n'),
      backlink = utf8.encode('$root/.git\n');
  if (indexHash != null) {
    d['index_sha256'] = indexHash;
  }
  if (indexLength != null) {
    d['index_byte_length'] = indexLength;
  }
  final parent = ImportedHeadIndexRequest.restore(
    jsonEncode({
      ...d,
      'selected_files': [(d['selected_files'] as List).first],
      'root': root,
      'python': python,
      'read_id': id * 32,
      'metadata_root': metadata,
      'common_root': common,
      'layout_acquisition': {
        'gitfile_sha256': sha256.convert(marker).toString(),
        'gitfile_byte_length': marker.length,
        'backlink_sha256': sha256.convert(backlink).toString(),
        'backlink_byte_length': backlink.length,
      },
    }),
  );
  return ImportedLinkedCommitSourceIntent(
    headRequest: parent,
    headObservation: ImportedHeadIndexObservation.fromJson(
      jsonEncode(linkedHeadData(parent)),
      request: parent,
    ),
    commit: commit ?? 'b' * 40,
    paths: ['lib/main.dart'],
    readId: 'c' * 32,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late original.CopyFixture f;
  late ImportedLinkedCommitSourceIntent request;
  final children = <original.CopyProcess>[];
  bool group = false;
  void Function(original.CopyProcess)? respond;
  void Function(int)? kill;
  int starts = 0;
  Completer<void>? started;
  NativeImportedLinkedCommitSourceHost host({
    Duration deadline = const Duration(seconds: 3),
    Duration grace = const Duration(milliseconds: 50),
    Future<Process> Function(original.CopyProcess)? start,
    Timer Function(Duration, void Function())? createTimer,
  }) => NativeImportedLinkedCommitSourceHost(
    platformSupported: true,
    deadline: deadline,
    cleanupGrace: grace,
    createTimer: createTimer,
    groupExists: (_) => group,
    killGroup: (pid) {
      if (kill != null) {
        kill!(pid);
      } else {
        group = false;
      }
    },
    loadAssets: () async => {
      for (final name in sourceAssets) name: '# trusted fixture',
    },
    createTemp: () async {
      final d = await f.base.createTemp('recheck-owned-');
      await Process.run('/bin/chmod', ['0700', d.path]);
      return d;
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
          starts++;
          expect(runInShell, false);
          expect(includeParentEnvironment, false);
          expect(environment, isEmpty);
          expect(args.take(3), ['-I', '-S', '-B']);
          expect(await File(args.last).readAsString(), request.requestJson);
          for (final name in sourceAssets) {
            expect(
              await File('$workingDirectory/$name').readAsString(),
              '# trusted fixture',
            );
          }
          expect(
            await File(
              '$workingDirectory/imported_linked_commit_source_entry.py',
            ).readAsString(),
            contains("'imported_linked_commit_source.py'"),
          );
          final p = original.CopyProcess();
          children.add(p);
          await File('$workingDirectory/linked-source-session')
              .writeAsString('${p.pid}');
          if (started != null && !started!.isCompleted) started!.complete();
          if (start != null) return start(p);
          if (respond != null) {
            respond!(p);
          } else {
            p.output.add(utf8.encode(jsonEncode(linkedSourceData(request))));
            p.finish(0);
          }
          return p;
        },
  );
  setUp(() async {
    f = await original.fixture();
    await f.readyDirectory();
    await Directory('${f.base.path}/common/worktrees/owned')
        .create(recursive: true);
    request = forRoot(f.request.root, f.request.python, 'a');
    children.clear();
    group = false;
    respond = null;
    kill = null;
    starts = 0;
    started = null;
  });
  tearDown(() async {
    for (final p in children) {
      p.finish(-9);
    }
    await f.clean();
  });
  test(
    'owned index read uses isolated trusted assets and cleanup precedes result',
    () async {
      final h = host();
      final value = await h.inspect(request);
      expect(value.status, ImportedLinkedCommitSourceStatus.observed);
      expect(h.cleanupConfirmed, true);
      expect(starts, 1);
      await h.dispose();
    },
  );
  test('changed root blocks another worker and preserves previous dated observation', () async {
    respond = (p) {
      p.output.add(utf8.encode(jsonEncode(linkedSourceData(request))));
      p.finish(0);
    };
    final h = host();
    await h.inspect(request);
    final retained = h.lastObservation;
    await Directory(request.roots.root).rename('${request.roots.root}-moved');
    await expectLater(h.inspect(request), throwsStateError);
    expect(h.lastObservation, same(retained));
    expect(h.cleanupConfirmed, true);
    await h.dispose();
  });
  test('late startup after Stop is reaped and overlap refused', () async {
    started = Completer();
    final gate = Completer<Process>();
    final h = host(start: (p) => gate.future);
    final pending = h.inspect(request),
        checked = expectLater(h.inspect(request), throwsStateError);
    await started!.future;
    final stopping = h.cancel();
    await checked;
    gate.complete(children.single);
    await expectLater(pending, throwsStateError);
    await stopping;
    expect(children.single.signals, isNotEmpty);
    expect(h.cleanupConfirmed, true);
    await h.dispose();
  });
  test(
    'deadline before startup or during owned read retains no current result',
    () async {
      for (final beforeStartup in [true, false]) {
        started = Completer<void>();
        respond = (_) {};
        late void Function() expire;
        final h = host(
          createTimer: (duration, callback) {
            expect(duration, const Duration(seconds: 3));
            expire = callback;
            if (beforeStartup) callback();
            // Cleanup cancels this owned timer. Wall-clock setup speed cannot
            // decide which lifecycle boundary this test exercises.
            return Timer(const Duration(days: 1), () {});
          },
        );
        final pending = h.inspect(request);
        final checked = expectLater(pending, throwsStateError);
        if (!beforeStartup) {
          await started!.future;
          expire();
        }
        await checked;
        expect(starts, beforeStartup ? 0 : 1);
        if (!beforeStartup) expect(children.single.signals, isNotEmpty);
        expect(h.lastObservation, isNull);
        expect(h.cleanupConfirmed, true);
        await h.dispose();
      }
    },
  );
  test(
    'Stop while final cleanup awaits excludes otherwise matching receipt',
    () async {
      group = true;
      final entered = Completer<void>();
      kill = (_) {
        if (!entered.isCompleted) entered.complete();
      };
      final h = host(grace: const Duration(seconds: 2));
      final pending = h.inspect(request);
      final checked = expectLater(pending, throwsStateError);
      await entered.future;
      final stopping = h.cancel();
      group = false;
      await stopping;
      await checked;
      expect(h.lastObservation, isNull);
      expect(h.cleanupConfirmed, true);
      await h.dispose();
    },
  );
  test('foreign oversized or private stderr data never becomes current observation', () async {
    final h = host();
    for (final kind in ['foreign', 'oversized', 'stderr']) {
      respond = (p) {
        if (kind == 'stderr') {
          p.errors.add(utf8.encode('private'));
        } else {
          final data = linkedSourceData(request);
          data['request_sha256'] = 'e' * 64;
          p.output.add(
            utf8.encode(
              kind == 'oversized'
                  ? 'x' *
                        (ImportedLinkedCommitSourceObservation
                                .responseByteLimit +
                            1)
                  : jsonEncode(data),
            ),
          );
        }
        p.finish(0);
      };
      await expectLater(
        h.inspect(request),
        throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
      );
      expect(h.cleanupConfirmed, true);
    }
    await h.dispose();
  });
  test(
    'unknown descendant cleanup remains sticky and prevents overlap',
    () async {
      group = true;
      kill = (_) {};
      final h = host();
      await expectLater(h.inspect(request), throwsStateError);
      expect(h.cleanupConfirmed, false);
      final count = starts;
      await expectLater(h.inspect(request), throwsStateError);
      expect(starts, count);
      await expectLater(h.dispose(), throwsStateError);
    },
  );
  test(
    'interpreter alias into original source refuses before launch',
    () async {
      final target = File('${request.roots.root}/copied-python');
      await target.writeAsString('original authored');
      await Process.run('/bin/chmod', ['0700', target.path]);
      final alias = Link('${f.base.path}/runtime-alias');
      await alias.create(target.path);
      request = forRoot(request.roots.root, alias.path, 'b');
      final h = host();
      await expectLater(h.inspect(request), throwsStateError);
      expect(starts, 0);
      expect(h.cleanupConfirmed, true);
      await h.dispose();
    },
  );
  test(
    'helper cleanup uncertainty stays sticky after process and temp cleanup',
    () async {
      final data = linkedSourceData(request);
      data.addAll({
        'status': 'refused',
        'reason': 'cleanup_uncertain',
        'commit': null,
        'tree': null,
        'index_sha256': null,
        'index_byte_length': null,
        'layout_acquisition': null,
        'manifest_sha256': null,
        'manifest_files': null,
        'manifest_directories': null,
        'manifest': <Object>[],
        'files': <Object>[],
        'object_acquisition': null,
        'object_count': 0,
        'object_bytes': 0,
      });
      respond = (p) {
        p.output.add(utf8.encode(jsonEncode(data)));
        p.finish(2);
      };
      final h = host();
      await expectLater(h.inspect(request), throwsStateError);
      expect(h.cleanupConfirmed, false);
      expect(h.lastObservation, isNull);
      await expectLater(h.cancel(), throwsStateError);
      await expectLater(h.inspect(request), throwsStateError);
      expect(starts, 1);
      await expectLater(h.dispose(), throwsStateError);
    },
  );

  test('Stop settles an exited process whose streams remain open', () async {
    started = Completer<void>();
    respond = (p) {
      p.exited.complete(0);
    };
    final h = host();
    final pending = h.inspect(request);
    final checked = expectLater(pending, throwsStateError);
    await started!.future;
    await h.cancel().timeout(const Duration(seconds: 2));
    await checked;
    expect(h.cleanupConfirmed, true);
    expect(h.lastObservation, isNull);
    await h.dispose();
  });

  test('dispose during startup refuses late result and future work', () async {
    started = Completer<void>();
    final gate = Completer<Process>();
    final h = host(start: (p) => gate.future);
    final pending = h.inspect(request),
        refused = expectLater(h.inspect(request), throwsStateError);
    await started!.future;
    final disposing = h.dispose();
    gate.complete(children.single);
    await expectLater(pending, throwsStateError);
    await refused;
    await disposing;
    await expectLater(h.inspect(request), throwsStateError);
    expect(h.cleanupConfirmed, true);
  });

  test(
    'partial output and contradictory exit preserve historical observation',
    () async {
      final h = host();
      await h.inspect(request);
      final retained = h.lastObservation;
      for (final partial in [true, false]) {
        respond = (p) {
          p.output.add(
            utf8.encode(
              partial ? '{"version":1' : jsonEncode(linkedSourceData(request)),
            ),
          );
          p.finish(2);
        };
        await expectLater(
          h.inspect(request),
          throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
        );
        expect(h.lastObservation, same(retained));
        expect(h.cleanupConfirmed, true);
      }
      await h.dispose();
    },
  );

  test(
    'runtime aliases into private or common roots refuse before process launch',
    () async {
      for (final root in [request.roots.metadataRoot, request.commonRoot]) {
        final target = File('$root/python-copy');
        await target.writeAsString('not run');
        await Process.run('/bin/chmod', ['0700', target.path]);
        final alias = Link('${f.base.path}/alias-$starts');
        await alias.create(target.path);
        final r = forRoot(request.roots.root, alias.path, 'd');
        final h = host();
        await expectLater(h.inspect(r), throwsStateError);
        expect(starts, 0);
        expect(h.cleanupConfirmed, true);
        await h.dispose();
        await alias.delete();
      }
    },
  );
  test(
    'temp containment and symlink aliases are never adopted or deleted',
    () async {
      final foreign = await Directory('${f.base.path}/foreign-temp').create();
      await Process.run('/bin/chmod', ['0700', foreign.path]);
      final alias = Link('${f.base.path}/temp-alias');
      await alias.create(foreign.path);
      for (final rejected in [
        Directory(request.roots.root),
        Directory(request.roots.metadataRoot),
        Directory(request.commonRoot),
        f.base,
        Directory(alias.path),
      ]) {
        final h = NativeImportedLinkedCommitSourceHost(
          platformSupported: true,
          loadAssets: () async => {
            for (final name in sourceAssets) name: '# trusted fixture',
          },
          createTemp: () async => rejected,
          startProcess: (
            exe,
            args, {
            required workingDirectory,
            required runInShell,
            required includeParentEnvironment,
            required environment,
          }) async => throw StateError('Must not launch'),
        );
        await expectLater(h.inspect(request), throwsStateError);
        expect(
          await FileSystemEntity.type(rejected.path, followLinks: false),
          isNot(FileSystemEntityType.notFound),
        );
        expect(h.cleanupConfirmed, true);
        await h.dispose();
      }
    },
  );

  test('missing or extra assets refuse before creating a worker', () async {
    for (final extra in [false, true]) {
      var created = false;
      final h = NativeImportedLinkedCommitSourceHost(
        platformSupported: true,
        loadAssets: () async => {
          for (final name in sourceAssets)
            if (extra || name != sourceAssets.first) name: '# fixture',
          if (extra) 'unexpected.py': '# refuse',
        },
        createTemp: () async {
          created = true;
          return f.base;
        },
      );
      await expectLater(h.inspect(request), throwsStateError);
      expect(created, false);
      expect(h.cleanupConfirmed, true);
      await h.dispose();
    }
  });

  test('actual packed and mixed immutable sources preserve owned roots', () async {
    if (!Platform.isMacOS) {
      markTestSkipped('Mac held-root profile');
      return;
    }
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    if (!await File(python).exists()) {
      markTestSkipped('Existing fixture interpreter unavailable');
      return;
    }
    final created = await Directory.systemTemp.createTemp(
      'asg-source-host-native-',
    );
    final base = Directory(await created.resolveSymbolicLinks());
    try {
      final root = await Directory('${base.path}/source').create();
      final common = await Directory('${base.path}/common').create();
      final metadata = await Directory('${common.path}/worktrees/owned')
          .create(recursive: true);
      final bytes = utf8.encode('﻿// immutable source\r\nvoid main() {}\r\n');
      final ids = await nativeHeadFixture(common, bytes);
      final commitFile = File(
        '${common.path}/objects/${ids.$1.substring(0, 2)}/${ids.$1.substring(2)}',
      );
      final commitBytes = await commitFile.readAsBytes();
      await File('${common.path}/HEAD').rename('${metadata.path}/HEAD');
      await File('${root.path}/.git')
          .writeAsString('gitdir: ${metadata.path}\n');
      await File('${metadata.path}/gitdir')
          .writeAsString('${root.path}/.git\n');
      await File('${metadata.path}/commondir').writeAsString('../..\n');
      final rawIndex = nativeIndexFixture();
      await File('${metadata.path}/index').writeAsBytes(rawIndex);
      await File('${root.path}/working-canary.txt')
          .writeAsString('never read working source');
      await packNativeFixture(common, python);
      final assets = {
        for (final name in sourceAssets)
          name: await File('tools/$name').readAsString(),
      };
      for (final mixed in [false, true]) {
        if (mixed) await commitFile.writeAsBytes(commitBytes);
        final intent = forRoot(
          root.path,
          python,
          mixed ? 'e' : 'd',
          commit: ids.$1,
          indexHash: sha256.convert(rawIndex).toString(),
          indexLength: rawIndex.length,
        );
        final before = <String, List<int>>{};
        for (final dir in [root, common]) {
          await for (final entry in dir.list(
            recursive: true,
            followLinks: false,
          )) {
            if (entry is File) before[entry.path] = await entry.readAsBytes();
          }
        }
        final h = NativeImportedLinkedCommitSourceHost(
          loadAssets: () async => assets,
        );
        try {
          final value = await h.inspect(intent);
          expect(value.observed, true);
          expect(h.cleanupConfirmed, true);
          expect(value.manifest.single.path, 'lib/main.dart');
          final record = jsonDecode(value.recordJson) as Map<String, dynamic>;
          final file = (record['files'] as List).single as Map<String, dynamic>;
          expect(base64Decode(file['content_base64'] as String), bytes);
          expect(value.acquisition!.looseObjectCount, mixed ? 1 : 0);
          expect(value.acquisition!.packedObjectCount, greaterThan(0));
          expect(value.acquisition!.maxDeltaDepth, 2);
          expect(value.sourceVerified, false);
          for (final entry in before.entries) {
            expect(await File(entry.key).readAsBytes(), entry.value);
          }
        } finally {
          await h.dispose();
        }
      }
    } finally {
      await base.delete(recursive: true);
    }
  });
}
