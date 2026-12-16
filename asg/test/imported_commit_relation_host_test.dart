// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_commit_relation.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/services/imported_commit_relation_host_native.dart';
import 'package:asg/models/public_git_ref_local_source_selection.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_commit_copy_host_test.dart'
    show CopyProcess, CopyFixture, fixture;
import 'imported_commit_relation_test.dart' show relationReply;
import 'imported_head_index_observation_test.dart'
    show headIndexRequest, headIndexObservationData;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;
import 'imported_linked_head_index_wire_test.dart'
    show linkedHeadRequest, linkedHeadData;

class HangingCancelProcess extends CopyProcess {
  final hang = Completer<void>();
  late final StreamController<List<int>> held = StreamController(
    onCancel: () => hang.future,
  );
  @override
  Stream<List<int>> get stdout => held.stream;
  @override
  void finish([int code = 2]) {
    super.finish(code);
    if (!held.isClosed) unawaited(held.close());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _registerPackagedRelationCase();
  group('supplied relation host', () {
    late CopyFixture f;
    late ImportedCommitRelationRequest request;
    final children = <CopyProcess>[];
    final temps = <Directory>[];
    setUp(() async {
      f = await fixture();
      final d =
          jsonDecode(headIndexRequest().requestJson) as Map<String, dynamic>;
      d['root'] = f.request.root;
      d['python'] = f.request.python;
      final h = ImportedHeadIndexRequest.restore(jsonEncode(d));
      request = ImportedCommitRelationRequest.create(
        head: h,
        observation: ImportedHeadIndexObservation.fromJson(
          jsonEncode(headIndexObservationData(h)),
          request: h,
        ),
        publicSelection: PublicGitRefLocalSourceSelection.capture(
          publicLocalRecord(root: h.root),
          workspaceId: InspectedFolderStore.workspaceId(h.root),
        ),
      );
    });
    tearDown(() async {
      for (final p in children) {
        p.finish(-9);
        if (p is HangingCancelProcess && !p.hang.isCompleted) p.hang.complete();
      }
      children.clear();
      temps.clear();
      await f.clean();
    });
    NativeImportedCommitRelationHost host({
      CopyProcess? child,
      Completer<void>? startGate,
      Completer<void>? started,
      Duration deadline = const Duration(seconds: 2),
    }) => NativeImportedCommitRelationHost(
      platformSupported: true,
      deadline: deadline,
      cleanupGrace: const Duration(milliseconds: 30),
      groupExists: (_) => false,
      killGroup: (_) {},
      loadAssets: () async => {
        for (final name in [
          'imported_commit_relation.py',
          'imported_head_index.py',
          'imported_pack_objects.py',
          'imported_commit_source.py',
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
          'imported_linked_head_index.py',
        ])
          name: '# supplied inert fixture',
      },
      createTemp: () async {
        final d = await f.base.createTemp('relation-owned-');
        await Process.run('/bin/chmod', ['0700', d.path]);
        temps.add(d);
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
            expect(exe, request.python);
            expect(args.take(3), ['-I', '-S', '-B']);
            expect(runInShell, false);
            expect(includeParentEnvironment, false);
            expect(environment, isEmpty);
            expect(await File(args.last).readAsString(), request.requestJson);
            final p = child ?? CopyProcess();
            children.add(p);
            await File('$workingDirectory/head-index-session')
                .writeAsString('${p.pid}');
            started?.complete();
            await startGate?.future;
            if (startGate == null) {
              (p is HangingCancelProcess ? p.held : p.output).add(
                utf8.encode(jsonEncode(relationReply(request))),
              );
              p.finish(0);
            }
            return p;
          },
    );
    test(
      'fixed isolated injected worker validates reply only after cleanup',
      () async {
        final h = host();
        final result = await h.inspect(request);
        expect(result.observed, true);
        expect(h.cleanupConfirmed, true);
        expect(await temps.single.exists(), false);
        await h.dispose();
      },
    );
    test(
      'late process startup remains owned and Stop prevents publication',
      () async {
        final gate = Completer<void>(), started = Completer<void>();
        final h = host(startGate: gate, started: started);
        final result = h.inspect(request);
        final failure = expectLater(result, throwsStateError);
        await started.future;
        final cancel = h.cancel();
        expect(h.cleanupConfirmed, false);
        gate.complete();
        await failure;
        await cancel;
        expect(children.single.signals, isNotEmpty);
        expect(h.cleanupConfirmed, true);
        expect(await temps.single.exists(), false);
      },
    );
    test('unsettled stream cancellation returns bounded cleanup failure and blocks retry', () async {
      final p = HangingCancelProcess(),
          h = host(child: p, deadline: const Duration(milliseconds: 80));
      await expectLater(
        h.inspect(request).timeout(const Duration(seconds: 1)),
        throwsStateError,
      );
      expect(h.cleanupConfirmed, false);
      expect(await temps.single.exists(), true);
      await expectLater(h.inspect(request), throwsStateError);
      expect(children.length, 1);
      await expectLater(h.dispose(), throwsStateError);
    });
  });
}

({String oid, List<int> framed}) _fixtureCommit(
  String? parent,
  String message,
) {
  final body = utf8.encode(
    'tree ${'a' * 40}\n'
    '${parent == null ? '' : 'parent $parent\n'}'
    'author Fixture <fixture@example.invalid> 0 +0000\n'
    'committer Fixture <fixture@example.invalid> 0 +0000\n\n$message',
  );
  final framed = <int>[...utf8.encode('commit ${body.length}\u0000'), ...body];
  return (oid: sha1.convert(framed).toString(), framed: framed);
}

Future<Map<String, String>> _ownedRelationBytes(Directory base) async {
  final result = <String, String>{};
  await for (final item in base.list(recursive: true, followLinks: false)) {
    final relative = item.path.substring(base.path.length + 1);
    final type = await FileSystemEntity.type(item.path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      result['directory:$relative'] = 'directory';
    } else if (type == FileSystemEntityType.file) {
      result['file:$relative'] = sha256
          .convert(await File(item.path).readAsBytes())
          .toString();
    } else {
      throw StateError('Owned fixture has unexpected indirection.');
    }
  }
  return result;
}

void _registerPackagedRelationCase() {
  test(
    'packaged commit relationship reader checks owned direct and linked objects',
    () async {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      expect(await File(python).exists(), isTrue);
      final created = await Directory.systemTemp.createTemp(
        'asg-commit-relation-native-',
      );
      final base = Directory(await created.resolveSymbolicLinks());
      var preserve = false;
      try {
        for (final linked in [false, true]) {
          final profile = linked ? 'linked' : 'direct';
          final working = await Directory('${base.path}/$profile-working')
              .create();
          final common = await Directory(
            linked ? '${base.path}/$profile-common' : '${working.path}/.git',
          ).create();
          final private = linked
              ? await Directory('${common.path}/worktrees/owned')
                    .create(recursive: true)
              : common;
          final rootCommit = _fixtureCommit(null, 'historical fixture root');
          final tip = _fixtureCommit(rootCommit.oid, 'local fixture tip');
          for (final object in [rootCommit, tip]) {
            final file = File(
              '${common.path}/objects/${object.oid.substring(0, 2)}/'
              '${object.oid.substring(2)}',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(zlib.encode(object.framed), flush: true);
          }
          final reference = File('${common.path}/refs/heads/main');
          await reference.parent.create(recursive: true);
          await reference.writeAsString('${tip.oid}\n', flush: true);
          await File('${private.path}/HEAD')
              .writeAsString('ref: refs/heads/main\n', flush: true);
          // These bodies are not part of this separate read purpose.
          await File('${private.path}/index').writeAsString('PRIVATE_INDEX');
          await File('${common.path}/config')
              .writeAsString('PRIVATE_CREDENTIAL_CONFIG');
          await File('${working.path}/project-source.txt')
              .writeAsString('PRIVATE_WORKING_SOURCE');
          final baseline = jsonDecode(
            (linked ? linkedHeadRequest() : headIndexRequest()).requestJson,
          ) as Map<String, dynamic>;
          baseline['root'] = working.path;
          baseline['python'] = python;
          if (linked) {
            final marker = utf8.encode('gitdir: ${private.path}\n');
            final backlink = utf8.encode('${working.path}/.git\n');
            await File('${working.path}/.git').writeAsBytes(marker);
            await File('${private.path}/gitdir').writeAsBytes(backlink);
            await File('${private.path}/commondir').writeAsString('../..\n');
            baseline['metadata_root'] = private.path;
            baseline['common_root'] = common.path;
            baseline['layout_acquisition'] = {
              'gitfile_sha256': sha256.convert(marker).toString(),
              'gitfile_byte_length': marker.length,
              'backlink_sha256': sha256.convert(backlink).toString(),
              'backlink_byte_length': backlink.length,
            };
          }
          final head = ImportedHeadIndexRequest.restore(jsonEncode(baseline));
          // The prerequisite receipt is supplied. This new reader must freshly
          // acquire the real fixture HEAD/reference, markers and commit objects.
          final proof = linked
              ? linkedHeadData(head)
              : headIndexObservationData(head);
          proof.addAll({
            'head_oid': tip.oid,
            'tree_oid': 'a' * 40,
            'head_form': 'symbolic',
            'declared_ref': 'refs/heads/main',
            'reference_acquisition': {
              'source': 'loose_ref',
              'packed_refs_sha256': null,
              'packed_refs_byte_length': null,
              'packed_refs_entry_count': null,
            },
          });
          final request = ImportedCommitRelationRequest.create(
            head: head,
            observation: ImportedHeadIndexObservation.fromJson(
              jsonEncode(proof),
              request: head,
            ),
            publicSelection: PublicGitRefLocalSourceSelection.capture(
              publicLocalRecord(root: working.path, commit: rootCommit.oid),
              workspaceId: InspectedFolderStore.workspaceId(working.path),
            ),
          );
          final before = await _ownedRelationBytes(base);
          final host = NativeImportedCommitRelationHost();
          try {
            final result = await host.inspect(request);
            expect(result.observed, isTrue, reason: result.reason);
            expect(result.relationship, 'local_descendant');
            expect(result.localDistance, 1);
            expect(result.historicalDistance, 0);
            expect(result.commonOid, rootCommit.oid);
            expect(result.requestDigest, request.digest);
            expect(host.cleanupConfirmed, isTrue);
            expect(await _ownedRelationBytes(base), before);
            // A freshly changed declared reference must not use the old receipt.
            await reference.writeAsString('${rootCommit.oid}\n', flush: true);
            final changed = await _ownedRelationBytes(base);
            final refusal = await host.inspect(request);
            expect(refusal.observed, isFalse);
            expect(refusal.reason, 'changed');
            expect(refusal.localDistance, isNull);
            expect(refusal.commitCount, 0);
            expect(host.cleanupConfirmed, isTrue);
            expect(await _ownedRelationBytes(base), changed);
            await reference.writeAsString('${tip.oid}\n', flush: true);
            if (linked) {
              final commondir = File('${private.path}/commondir');
              await commondir.writeAsString('../..', flush: true);
              final changedMarker = await _ownedRelationBytes(base);
              final markerRefusal = await host.inspect(request);
              expect(markerRefusal.observed, isFalse);
              expect(markerRefusal.localDistance, isNull);
              expect(host.cleanupConfirmed, isTrue);
              expect(await _ownedRelationBytes(base), changedMarker);
              await commondir.writeAsString('../..\n', flush: true);
            }
            expect(await _ownedRelationBytes(base), before);
          } finally {
            try {
              await host.dispose();
              if (!host.cleanupConfirmed) preserve = true;
            } catch (_) {
              preserve = true;
              rethrow;
            }
          }
        }
      } finally {
        if (!preserve) await base.delete(recursive: true);
      }
    },
    skip:
        !Platform.isMacOS ||
        !const bool.fromEnvironment('ASG_COMMIT_RELATION_NATIVE'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
