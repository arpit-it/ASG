// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_copy_observation.dart';
import 'package:asg/services/imported_linked_commit_copy_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';

import 'imported_linked_commit_source_host_test.dart' show forRoot;
import 'imported_linked_commit_source_wire_test.dart' show linkedSourceData;
import 'imported_linked_commit_context_test.dart'
    show linkedContext, planningInspection;
import 'imported_linked_commit_proposal_record_test.dart'
    show linkedPreviewRecord;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceiptData;

Map<String, dynamic> copyObservationData(
  ImportedLinkedCommitCopyRequest r, {
  bool prepared = true,
  bool knownRun = true,
}) {
  final d = linkedCopyReceiptData(
    r,
    reason: prepared ? null : 'copy_unavailable',
  );
  d['run_name'] = knownRun ? 'asg-self-candidate-1234abcd' : null;
  if (prepared) {
    d['copy_path'] =
        '${r.destination}/asg-self-candidate-1234abcd/source-${r.commit}';
  }
  return d;
}

class CopyProcess implements Process {
  final output = StreamController<List<int>>(),
      errors = StreamController<List<int>>();
  final exited = Completer<int>();
  final signals = <ProcessSignal>[];
  void Function(ProcessSignal)? onKill;
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exited.future;
  @override
  int get pid => 98765421;
  @override
  IOSink get stdin => throw StateError('No stdin protocol');
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    if (onKill != null) {
      onKill!(signal);
    } else {
      finish(-9);
    }
    return true;
  }

  void finish([int code = 2]) {
    if (!exited.isCompleted) exited.complete(code);
    if (!output.isClosed) unawaited(output.close());
    if (!errors.isClosed) unawaited(errors.close());
  }
}

class CopyFixture {
  CopyFixture(this.base, this.request);
  final Directory base;
  final ImportedLinkedCommitCopyRequest request;
  final children = <CopyProcess>[], temps = <Directory>[];
  final started = Completer<void>();
  final assets = {
    for (final name in [
      'imported_linked_commit_copy.py',
      'imported_linked_commit_source.py',
      'imported_linked_head_index.py',
      'imported_linked_index.py',
      'imported_head_index.py',
      'imported_pack_objects.py',
      'imported_commit_source.py',
      'imported_index.py',
      'git_head_metadata.py',
      'prepare_self_candidate.py',
    ])
      name: '# synthetic trusted fixture',
  };
  int starts = 0, assetReads = 0;
  bool groupAlive = false;
  final kills = <int>[];
  void Function(int)? onGroupKill;
  Future<Map<String, String>> Function()? load;
  Future<Process> Function(CopyProcess)? start;
  void Function(CopyProcess)? respond;
  NativeImportedLinkedCommitCopyHost host({
    bool supported = true,
    Duration grace = const Duration(milliseconds: 100),
    Duration deadline = const Duration(seconds: 5),
    Timer Function(Duration, void Function())? createTimer,
  }) => NativeImportedLinkedCommitCopyHost(
    platformSupported: supported,
    cleanupGrace: grace,
    deadline: deadline,
    createTimer: createTimer,
    groupExists: (_) => groupAlive,
    killGroup: (pid) {
      kills.add(pid);
      if (onGroupKill != null) {
        onGroupKill!(pid);
      } else {
        groupAlive = false;
      }
    },
    loadAssets: () async {
      assetReads++;
      return load == null ? assets : await load!();
    },
    createTemp: () async {
      final d = await Directory('${base.path}/temps').create(recursive: true);
      final temp = await d.createTemp('owned-');
      await Process.run('/bin/chmod', ['0700', temp.path]);
      temps.add(temp);
      return temp;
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
          expect(args.last, '$workingDirectory/request.json');
          expect(await File(args.last).readAsString(), request.requestJson);
          final child = CopyProcess();
          children.add(child);
          await File('$workingDirectory/copy-session')
              .writeAsString('${child.pid}');
          if (!started.isCompleted) started.complete();
          if (start != null) return start!(child);
          (respond ??
              (p) {
                p.output.add(
                  utf8.encode(
                    jsonEncode(
                      copyObservationData(
                        request,
                        prepared: false,
                        knownRun: false,
                      ),
                    ),
                  ),
                );
                p.finish();
              })(child);
          return child;
        },
  );
  Future<void> clean() async {
    for (final c in children) {
      c.finish(-9);
    }
    if (await base.exists()) await base.delete(recursive: true);
  }

  Future<void> readyDirectory() async {
    final run = await Directory(
      '${request.destination}/asg-self-candidate-1234abcd',
    ).create();
    await Process.run('/bin/chmod', ['0700', run.path]);
    await Directory('${run.path}/source-${request.commit}').create();
  }
}

Future<CopyFixture> fixture() async {
  final created = await Directory.systemTemp.createTemp('asg-copy-host-test-');
  final base = Directory(await created.resolveSymbolicLinks());
  final root = await Directory('${base.path}/source').create(),
      output = await Directory('${base.path}/outputs').create();
  await Directory('${base.path}/trusted').create();
  await Directory('${base.path}/common/worktrees/owned')
      .create(recursive: true);
  final python = File('${base.path}/trusted/python');
  await python.writeAsString('# trusted synthetic executable');
  await Process.run('/bin/chmod', ['0700', python.path]);
  final request = forRoot(root.path, python.path, 'a');
  final source = ImportedLinkedCommitSourceRecord.capture(
    request,
    ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(linkedSourceData(request)),
      request: request,
    ),
  );
  final saved = linkedPreviewRecord(
    context: linkedContext(
      source: source,
      inspection: planningInspection(root: root.path),
    ),
  );
  return CopyFixture(
    base,
    ImportedLinkedCommitCopyRequest.create(
      saved: saved,
      destination: output.path,
      attemptId: 'a' * 32,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CopyFixture f;
  setUp(() async {
    f = await fixture();
  });
  tearDown(() async => f.clean());
  test('isolated arguments private assets and scoped refusal are cleaned before completion', () async {
    final host = f.host();
    final result = await host.prepare(f.request);
    expect(result.status, ImportedLinkedCommitCopyStatus.refused);
    expect(host.lastObservation, same(result));
    expect(host.cleanupConfirmed, true);
    expect(f.starts, 1);
    expect(f.temps.every((d) => !d.existsSync()), true);
    await host.dispose();
  });
  test('prepared receipt requires an actual scoped directory and no pending marker', () async {
    final host = f.host();
    f.respond = (p) {
      p.output.add(utf8.encode(jsonEncode(copyObservationData(f.request))));
      p.finish(0);
    };
    await expectLater(host.prepare(f.request), throwsStateError);
    expect(
      host.lastObservation!.status,
      ImportedLinkedCommitCopyStatus.prepared,
    );
    await f.readyDirectory();
    final result = await host.prepare(f.request);
    expect(result.status, ImportedLinkedCommitCopyStatus.prepared);
    expect(host.cleanupConfirmed, true);
    await File(
      '${f.request.destination}/asg-self-candidate-1234abcd/.asg-linked-copy-pending',
    ).writeAsString('pending');
    await expectLater(host.prepare(f.request), throwsStateError);
    expect(
      host.lastObservation!.status,
      ImportedLinkedCommitCopyStatus.prepared,
    );
    await host.dispose();
  });
  test(
    'unsupported host and changed destination refuse before asset or dispatch',
    () async {
      final unsupported = f.host(supported: false);
      await expectLater(unsupported.prepare(f.request), throwsStateError);
      expect(f.assetReads, 0);
      await unsupported.dispose();
      await Directory(f.request.destination).delete();
      await Link(f.request.destination).create(f.request.root);
      final host = f.host();
      await expectLater(host.prepare(f.request), throwsStateError);
      expect(f.starts, 0);
      expect(f.assetReads, 0);
      await host.dispose();
    },
  );
  test(
    'Stop during asset loading prevents startup and waits for settlement',
    () async {
      final gate = Completer<Map<String, String>>();
      final loaded = Completer<void>();
      f.load = () {
        loaded.complete();
        return gate.future;
      };
      final host = f.host();
      final pending = host.prepare(f.request);
      final checked = expectLater(pending, throwsStateError);
      await loaded.future;
      var stopped = false;
      final stop = host.cancel().then((_) => stopped = true);
      await Future<void>.delayed(Duration.zero);
      expect(stopped, false);
      gate.complete(f.assets);
      await stop;
      await checked;
      expect(f.starts, 0);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('late startup after Stop is still captured reaped and excluded from overlap', () async {
    final gate = Completer<Process>();
    f.start = (child) => gate.future;
    final host = f.host();
    final pending = host.prepare(f.request);
    final checked = expectLater(pending, throwsStateError);
    await f.started.future;
    final stop = host.cancel();
    await expectLater(host.prepare(f.request), throwsStateError);
    expect(f.starts, 1);
    gate.complete(f.children.single);
    await stop;
    await checked;
    expect(f.children.single.signals, isNotEmpty);
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'Stop retains a bounded refusal receipt only as recovery data',
    () async {
      f.respond = (p) {
        p.onKill = (_) {
          p.output.add(
            utf8.encode(
              jsonEncode(copyObservationData(f.request, prepared: false)),
            ),
          );
          p.finish();
        };
      };
      final host = f.host();
      final pending = host.prepare(f.request);
      final checked = expectLater(pending, throwsStateError);
      await f.started.future;
      await host.cancel();
      await checked;
      expect(
        host.lastObservation!.status,
        ImportedLinkedCommitCopyStatus.refused,
      );
      expect(host.lastObservation!.runName, 'asg-self-candidate-1234abcd');
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('Stop during final cleanup revokes a prepared receipt but retains recovery evidence', () async {
    await f.readyDirectory();
    final entered = Completer<void>();
    f.groupAlive = true;
    f.onGroupKill = (_) {
      if (!entered.isCompleted) entered.complete();
    };
    f.respond = (p) {
      p.output.add(utf8.encode(jsonEncode(copyObservationData(f.request))));
      p.finish(0);
    };
    final host = f.host(grace: const Duration(seconds: 2));
    final pending = host.prepare(f.request);
    final checked = expectLater(pending, throwsStateError);
    await entered.future;
    final stopped = host.cancel();
    f.groupAlive = false;
    await stopped;
    await checked;
    expect(
      host.lastObservation!.status,
      ImportedLinkedCommitCopyStatus.prepared,
    );
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'residual owned group is killed and uncertain cleanup remains sticky',
    () async {
      f.groupAlive = true;
      final host = f.host(grace: const Duration(milliseconds: 20));
      await host.prepare(f.request);
      expect(f.kills, [98765421]);
      expect(host.cleanupConfirmed, true);
      f.groupAlive = true;
      f.onGroupKill = (_) {};
      await expectLater(host.prepare(f.request), throwsStateError);
      expect(host.cleanupConfirmed, false);
      final starts = f.starts;
      await expectLater(host.prepare(f.request), throwsStateError);
      expect(f.starts, starts);
      await expectLater(host.dispose(), throwsStateError);
    },
  );
  test('malformed foreign oversized or stderr data never becomes a prepared receipt', () async {
    final host = f.host();
    for (final kind in ['foreign', 'oversized', 'stderr']) {
      f.respond = (p) {
        if (kind == 'stderr') {
          p.errors.add(utf8.encode('private source details'));
          p.finish();
        } else {
          final data = copyObservationData(f.request, prepared: false);
          data['request_sha256'] = 'b' * 64;
          p.output.add(
            utf8.encode(kind == 'oversized' ? 'x' * 32769 : jsonEncode(data)),
          );
          p.finish();
        }
      };
      await expectLater(
        host.prepare(f.request),
        throwsA(
          isA<StateError>().having(
            (e) => '$e',
            'private error',
            isNot(contains('private source details')),
          ),
        ),
      );
      expect(host.lastObservation, isNull);
      expect(host.cleanupConfirmed, true);
    }
    await host.dispose();
  });
  test(
    'cleanup-uncertain helper refusal outranks Stop and remains sticky',
    () async {
      final host = f.host();
      f.respond = (p) {
        p.onKill = (_) {
          p.output.add(
            utf8.encode(
              jsonEncode(
                linkedCopyReceiptData(f.request, reason: 'cleanup_uncertain'),
              ),
            ),
          );
          p.finish(2);
        };
      };
      final result = host.prepare(f.request);
      final failure = expectLater(
        result,
        throwsA(
          isA<StateError>().having((e) => '$e', 'cleanup', contains('cleanup')),
        ),
      );
      await f.started.future;
      await expectLater(host.cancel(), throwsStateError);
      await failure;
      expect(host.lastObservation!.cleanupUncertain, true);
      expect(host.cleanupConfirmed, false);
      final starts = f.starts;
      await expectLater(host.prepare(f.request), throwsStateError);
      expect(f.starts, starts);
      await expectLater(host.dispose(), throwsStateError);
    },
  );
  test('linked metadata retarget refuses before assets', () async {
    final original = f.request.metadataRoot;
    final metadata = Directory(original);
    final moved = '$original-moved';
    await metadata.rename(moved);
    await Link(original).create(moved);
    final host = f.host();
    await expectLater(host.prepare(f.request), throwsStateError);
    expect(f.starts, 0);
    expect(f.assetReads, 0);
    await host.dispose();
  });
  test('canonical response framing rejects trailing newline instead of normalizing evidence', () async {
    final host = f.host();
    f.respond = (p) {
      p.output.add(
        utf8.encode(
          '${jsonEncode(copyObservationData(f.request, prepared: false))}\n',
        ),
      );
      p.finish(2);
    };
    await expectLater(host.prepare(f.request), throwsStateError);
    expect(host.lastObservation, isNull);
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'exited process with open streams settles Stop deadline and disposal',
    () async {
      for (final mode in ['stop', 'deadline', 'dispose']) {
        void Function()? fireDeadline;
        final host = f.host(
          createTimer: mode == 'deadline'
              ? (duration, fire) {
                  fireDeadline = fire;
                  return Timer(const Duration(days: 1), () {});
                }
              : null,
        );
        f.respond = (p) {
          p.output.add(
            utf8.encode(
              jsonEncode(copyObservationData(f.request, prepared: false)),
            ),
          );
          p.exited.complete(2); // Intentionally retain both stream controllers.
        };
        final initialStarts = f.starts;
        final result = host.prepare(f.request);
        final failed = expectLater(result, throwsStateError);
        for (
          var i = 0;
          i < 100 &&
              (f.starts == initialStarts ||
                  !f.children.last.output.hasListener);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(f.starts, initialStarts + 1);
        expect(f.children.last.output.hasListener, true);
        await Future<void>.delayed(Duration.zero);
        if (mode == 'deadline') {
          fireDeadline!();
        }
        if (mode == 'stop') {
          await host.cancel().timeout(const Duration(seconds: 2));
        }
        if (mode == 'dispose') {
          await host.dispose().timeout(const Duration(seconds: 2));
        }
        await failed.timeout(const Duration(seconds: 2));
        expect(host.cleanupConfirmed, true, reason: mode);
        expect(
          host.lastObservation?.status,
          ImportedLinkedCommitCopyStatus.refused,
          reason: mode,
        );
        await host.dispose();
      }
    },
  );
  test('resolved interpreter inside common storage refuses before assets or dispatch', () async {
    final actual = File('${f.request.commonRoot}/unsafe-python');
    await actual.writeAsString('# synthetic executable');
    await Process.run('/bin/chmod', ['0700', actual.path]);
    await File(f.request.python).delete();
    await Link(f.request.python).create(actual.path);
    final host = f.host();
    await expectLater(host.prepare(f.request), throwsStateError);
    expect(f.starts, 0);
    expect(f.assetReads, 0);
    await host.dispose();
  });
}
