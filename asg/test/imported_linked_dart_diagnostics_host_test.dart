// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_stub.dart'
    show UnsupportedImportedLinkedDartDiagnosticsHost;

import 'imported_linked_commit_edit_comparison_host_test.dart' as comparison;
import 'imported_linked_commit_edit_host_test.dart' show CopyProcess;
import 'imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt;

import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';

import 'imported_linked_dart_diagnostics_test.dart' show reviewData, Fixture;

const sdkAssets = [
  'imported_linked_dart_diagnostics.py',
  'imported_linked_commit_edit_comparison.py',
  'imported_linked_commit_copy_recheck.py',
  'prepare_self_candidate.py',
];

final class _PlatformIo extends IOOverrides {}

class _InterceptedDirectory implements Directory {
  _InterceptedDirectory(this.delegate, {this.creating, this.resolving});
  final Directory delegate;
  final Future<Directory> Function(String?)? creating;
  final Future<String> Function()? resolving;
  @override
  String get path => delegate.path;
  @override
  Future<Directory> createTemp([String? prefix]) =>
      creating?.call(prefix) ?? delegate.createTemp(prefix);
  @override
  Future<String> resolveSymbolicLinks() =>
      resolving?.call() ?? delegate.resolveSymbolicLinks();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class SdkFixture {
  SdkFixture(this.pair, this.sdk, this.request);
  final comparison.Fixture pair;
  final Directory sdk;
  final ImportedLinkedDartSdkReviewRequest request;
  final processes = <CopyProcess>[], temps = <Directory>[];
  int starts = 0, loads = 0, tempCalls = 0;
  bool groupAlive = false;
  final kills = <int>[];
  void Function(int)? groupKill;
  Future<Map<String, String>> Function()? loading;
  Future<Directory> Function()? temporary;
  Future<Process> Function(CopyProcess)? startup;
  void Function(CopyProcess)? response;
  NativeImportedLinkedDartDiagnosticsHost host({
    bool supported = true,
    bool defaultTemp = false,
    Duration deadline = const Duration(seconds: 10),
    Timer Function(Duration, void Function())? timer,
  }) => NativeImportedLinkedDartDiagnosticsHost(
    platformSupported: supported,
    deadline: deadline,
    cleanupGrace: const Duration(milliseconds: 50),
    createTimer: timer,
    groupExists: (_) => groupAlive,
    killGroup: (pid) {
      kills.add(pid);
      if (groupKill == null) {
        groupAlive = false;
      } else {
        groupKill!(pid);
      }
    },
    loadAssets: () async {
      loads++;
      return loading == null
          ? {for (final name in sdkAssets) name: '# trusted fixed asset'}
          : await loading!();
    },
    createTemp: defaultTemp
        ? null
        : () async {
            tempCalls++;
            if (temporary != null) return temporary!();
            final d = await Directory('${pair.original.base.path}/sessions')
                .create(recursive: true);
            final temp = await d.createTemp('sdk-review-');
            temps.add(temp);
            return temp;
          },
    startProcess:
        (
          python,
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
          expect(args[3], '-c');
          final launch = jsonDecode(args[5]) as Map<String, dynamic>;
          expect(launch['root'], workingDirectory);
          expect(launch['nonce'], args[6]);
          expect(launch['request_sha256'], args[7]);
          expect(
            await File('$workingDirectory/request.json').readAsString(),
            request.requestJson,
          );
          final names = await Directory(workingDirectory)
              .list()
              .map((e) => e.path.split('/').last)
              .toList();
          expect(names.toSet(), {...sdkAssets, 'request.json'});
          final process = CopyProcess();
          processes.add(process);
          await File('$workingDirectory/sdk-session')
              .writeAsString('${process.pid}');
          if (startup != null) return startup!(process);
          if (response != null) {
            response!(process);
          } else {
            process.output.add(utf8.encode(jsonEncode(refusal())));
            process.finish(2);
          }
          return process;
        },
  );
  Map<String, Object?> refusal([String reason = 'unavailable']) {
    final data = reviewData(request)
      ..['status'] = 'refused'
      ..['reason'] = reason;
    for (final k in [
      'sdk_identity',
      'descriptor_peak',
      'read_bytes',
      'metadata_bytes',
    ]) {
      data[k] = null;
    }
    return data;
  }

  Future<void> clean() async {
    for (final p in processes) {
      p.finish(-9);
    }
    await pair.clean();
  }
}

Future<SdkFixture> sdkFixture() async {
  final pair = await comparison.fixture(),
      sdk = await Directory('${pair.original.base.path}/installed/dart-sdk')
          .create(recursive: true);
  await Directory('${sdk.path}/bin/snapshots').create(recursive: true);
  await Directory('${sdk.path}/lib').create();
  await File('${sdk.path}/version').writeAsString('3.10.0\n');
  await File('${sdk.path}/bin/dartaotruntime')
      .writeAsString('not an executable SDK');
  await Process.run('/bin/chmod', ['0700', '${sdk.path}/bin/dartaotruntime']);
  await File('${sdk.path}/bin/snapshots/analysis_server_aot.dart.snapshot')
      .writeAsString('owned metadata fixture');
  await File('${sdk.path}/lib/core.dart').writeAsString('library owned;\n');
  final observed = ImportedLinkedCommitEditComparisonObservation.fromJson(
    jsonEncode(receipt(pair.request)),
    request: pair.request,
  );
  final request = ImportedLinkedDartSdkReviewRequest.create(
    copyHistory: pair.request.copyHistory,
    editHistory: pair.request.editHistory,
    compared: pair.request,
    observation: observed,
    python: pair.request.python,
    sdkRoot: sdk.path,
    reviewId: 'a' * 32,
  );
  return SdkFixture(pair, sdk, request);
}

class CancelFaultStream extends Stream<List<int>> {
  CancelFaultStream(this.source, this.fault);
  final Stream<List<int>> source;
  final bool Function() fault;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => CancelFaultSubscription(
    source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
    fault,
  );
}

class CancelFaultSubscription implements StreamSubscription<List<int>> {
  CancelFaultSubscription(this.source, this.fault);
  final StreamSubscription<List<int>> source;
  final bool Function() fault;
  @override
  Future<void> cancel() async {
    if (fault()) throw StateError('Owned stream close fault');
    await source.cancel();
  }

  @override
  void onData(void Function(List<int>)? value) => source.onData(value);
  @override
  void onDone(void Function()? value) => source.onDone(value);
  @override
  void onError(Function? value) => source.onError(value);
  @override
  void pause([Future<void>? resumeSignal]) => source.pause(resumeSignal);
  @override
  void resume() => source.resume();
  @override
  bool get isPaused => source.isPaused;
  @override
  Future<E> asFuture<E>([E? value]) => source.asFuture(value);
}

class StreamFaultProcess implements Process {
  StreamFaultProcess(this.source, this.fault);
  final CopyProcess source;
  final bool Function() fault;
  @override
  Stream<List<int>> get stdout => CancelFaultStream(source.stdout, fault);
  @override
  Stream<List<int>> get stderr => source.stderr;
  @override
  Future<int> get exitCode => source.exitCode;
  @override
  int get pid => source.pid;
  @override
  IOSink get stdin => source.stdin;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      source.kill(signal);
}

Future<void> until(bool Function() check) async {
  for (var i = 0; i < 2000 && !check(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(check(), true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isMacOS) {
    test('non-Mac override fails closed before native metadata assets or processes', () async {
      final host = NativeImportedLinkedDartDiagnosticsHost(
        platformSupported: true,
        loadAssets: () async => throw StateError('No assets'),
        createTemp: () async => throw StateError('No temp'),
      );
      expect(host.supported, false);
      expect(host.analysisSupported, false);
      await expectLater(host.reviewSdk(Fixture().review()), throwsStateError);
      await expectLater(
        host.diagnose(Fixture().diagnostics()),
        throwsStateError,
      );
      await host.dispose();
    });
    return;
  }
  late SdkFixture f;
  setUp(() async {
    f = await sdkFixture();
  });
  tearDown(() async => f.clean());
  test(
    'default-owned scratch admits canonical and OS-aliased parent spellings',
    () async {
      final parent = await Directory(
        '${f.pair.original.base.path}/default-scratch',
      ).create();
      final alias = await Link(
        '${f.pair.original.base.path}/default-scratch-alias',
      ).create(parent.path);
      for (final prefix in [parent.path, alias.path]) {
        final host = f.host(defaultTemp: true), starts = f.starts;
        final value = await IOOverrides.runZoned(
          () => host.reviewSdk(f.request),
          getSystemTempDirectory: () => Directory(prefix),
        );
        expect(value.reason, 'unavailable');
        expect(f.starts, starts + 1);
        expect(f.tempCalls, 0);
        expect(host.cleanupConfirmed, true);
        expect(await parent.list().isEmpty, true);
        await host.dispose();
      }
    },
  );
  test('default scratch parent inside protected roots refuses before directory creation', () async {
    for (final parent in [
      f.sdk.path,
      f.request.root,
      f.request.comparison.originalDestination,
    ]) {
      final before = await Directory(parent).list().map((e) => e.path).toList();
      final host = f.host(defaultTemp: true), starts = f.starts;
      await IOOverrides.runZoned(
        () => expectLater(host.reviewSdk(f.request), throwsStateError),
        getSystemTempDirectory: () => Directory(parent),
      );
      expect(f.starts, starts);
      expect(
        await Directory(parent).list().map((e) => e.path).toList(),
        unorderedEquals(before),
      );
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    }
  });
  for (final phase in ['create', 'resolve']) {
    test(
      'default parent replacement during $phase retains uncertain scratch',
      () async {
        final io = _PlatformIo();
        final parent = await Directory(
          '${f.pair.original.base.path}/retarget-parent',
        ).create();
        final moved = Directory('${parent.path}-moved');
        final host = f.host(defaultTemp: true);
        late Directory child;
        final wrapped = _InterceptedDirectory(
          parent,
          creating: (prefix) async {
            if (phase == 'create') {
              await parent.rename(moved.path);
              await io.createDirectory(parent.path).create();
            }
            child = await io.createDirectory(parent.path).createTemp(prefix);
            if (phase == 'create') return child;
            return _InterceptedDirectory(
              child,
              resolving: () async {
                await parent.rename(moved.path);
                await io.createLink(parent.path).create(moved.path);
                return io.createDirectory(child.path).resolveSymbolicLinks();
              },
            );
          },
        );
        try {
          await IOOverrides.runZoned(
            () => expectLater(host.reviewSdk(f.request), throwsStateError),
            getSystemTempDirectory: () => parent,
            createDirectory: (value) =>
                value == parent.path ? wrapped : io.createDirectory(value),
          );
          expect(f.starts, 0);
          expect(host.cleanupConfirmed, false);
          expect(await moved.exists(), true);
          final scratch = await io.createDirectory(parent.path).list().toList();
          expect(scratch, hasLength(1));
          expect(
            scratch.single.path.split('/').last,
            startsWith('asg-linked-sdk-review-'),
          );
          await expectLater(host.recover(), throwsStateError);
          expect(await io.createDirectory(parent.path).list().length, 1);
        } finally {
          try {
            await host.dispose();
          } catch (_) {}
        }
      },
    );
  }
  test(
    'default child identity is not recaptured after admission-time replacement',
    () async {
      final io = _PlatformIo();
      final parent = await Directory(
        '${f.pair.original.base.path}/child-handoff',
      ).create();
      final host = f.host(defaultTemp: true);
      Directory? child, moved;
      var replaced = false;
      final wrapped = _InterceptedDirectory(
        parent,
        creating: (prefix) async {
          child = await io.createDirectory(parent.path).createTemp(prefix);
          return child!;
        },
      );
      try {
        await IOOverrides.runZoned(
          () => expectLater(host.reviewSdk(f.request), throwsStateError),
          getSystemTempDirectory: () => parent,
          createDirectory: (value) =>
              value == parent.path ? wrapped : io.createDirectory(value),
          fseIdentical: (a, b) async {
            if (!replaced &&
                child != null &&
                (a == child!.path || b == child!.path)) {
              replaced = true;
              moved = await child!.rename('${child!.path}-original');
              final replacement = await io
                  .createDirectory(parent.path)
                  .createTemp('replacement-');
              await replacement.rename(child!.path);
            }
            return io.fseIdentical(a, b);
          },
        );
        expect(replaced, true);
        expect(f.starts, 0);
        expect(host.cleanupConfirmed, false);
        expect(await moved!.exists(), true);
        expect(await child!.exists(), true);
        await expectLater(host.recover(), throwsStateError);
        expect(await child!.exists(), true);
      } finally {
        try {
          await host.dispose();
        } catch (_) {}
      }
    },
  );
  test('fixed four-asset bounded refusal cleans before completion and factory admits read-only supported Mac', () async {
    final host = f.host();
    final o = await host.reviewSdk(f.request);
    expect(o.status, ImportedLinkedDartSdkReviewStatus.refused);
    expect(f.starts, 1);
    expect(host.cleanupConfirmed, true);
    expect(f.temps.every((d) => !d.existsSync()), true);
    expect(host.analysisSupported, false);
    final production = createImportedLinkedDartDiagnosticsHost();
    expect(production.supported, Platform.isMacOS);
    expect(production.analysisSupported, false);
    expect(production.cleanupConfirmed, true);
    await production.dispose();
    await host.dispose();
  });
  test('positive bound SDK receipt survives strict parsing and checks both copies and all markers', () async {
    f.response = (p) {
      p.output.add(utf8.encode(jsonEncode(reviewData(f.request))));
      p.finish(0);
    };
    final host = f.host();
    expect((await host.reviewSdk(f.request)).reviewed, true);
    for (final run in [
      f.request.comparison.originalCopy,
      f.request.comparison.proposedCopy,
    ]) {
      for (final name in [
        '.asg-linked-edit-pending',
        '.asg-linked-copy-pending',
        '.asg-imported-copy-pending',
        '.asg-preparation-pending',
      ]) {
        final marker = Link('${Directory(run).parent.path}/$name');
        await marker.create('/missing-target');
        await expectLater(host.reviewSdk(f.request), throwsStateError);
        await marker.delete();
      }
    }
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test('unsupported and analysis-disabled routes have zero asset temp or process IO', () async {
    final native = f.host(supported: false),
        stub = UnsupportedImportedLinkedDartDiagnosticsHost();
    await expectLater(native.reviewSdk(f.request), throwsStateError);
    await expectLater(stub.reviewSdk(f.request), throwsStateError);
    final d = ImportedLinkedDartDiagnosticsRequest.create(
      copyHistory: f.request.comparison.copyHistory,
      editHistory: f.request.comparison.editHistory,
      compared: f.request.comparison,
      observation: f.request.comparisonObservation,
      python: f.request.python,
      sdkReviewRequest: f.request,
      sdkReviewObservation: ImportedLinkedDartSdkReviewObservation.fromJson(
        jsonEncode(reviewData(f.request)),
        request: f.request,
      ),
      runId: 'b' * 32,
    );
    await expectLater(f.host().diagnose(d), throwsStateError);
    expect((f.starts, f.loads, f.tempCalls), (0, 0, 0));
    await native.dispose();
    await stub.dispose();
  });
  test('SDK directory file links case aliases and executable metadata fail before temp or assets', () async {
    final runtime = File('${f.sdk.path}/bin/dartaotruntime');
    await runtime.delete();
    await Link(runtime.path).create(f.request.python);
    await expectLater(f.host().reviewSdk(f.request), throwsStateError);
    expect((f.loads, f.tempCalls, f.starts), (0, 0, 0));
  });
  test('SDK symlink root and resolved Python storage aliases refuse before asset loading', () async {
    final moved = Directory('${f.sdk.path}-moved');
    await f.sdk.rename(moved.path);
    await Link(f.sdk.path).create(moved.path);
    await expectLater(f.host().reviewSdk(f.request), throwsStateError);
    expect(f.loads, 0);
    await Link(f.sdk.path).delete();
    await moved.rename(f.sdk.path);
    final old = File(f.request.python);
    await old.delete();
    await Link(old.path).create('${f.sdk.path}/bin/dartaotruntime');
    await expectLater(f.host().reviewSdk(f.request), throwsStateError);
    expect(f.loads, 0);
  });
  test('malformed whole-wire overflow stderr and mismatched exit status are bounded failures', () async {
    final host = f.host();
    for (final mode in ['bad', 'output', 'stderr', 'exit']) {
      f.response = (p) {
        if (mode == 'stderr') p.errors.add(List.filled(4097, 1));
        p.output.add(
          utf8.encode(
            mode == 'output'
                ? 'x' * 32769
                : mode == 'bad'
                ? '{}'
                : jsonEncode(f.refusal()),
          ),
        );
        p.finish(mode == 'exit' ? 0 : 2);
      };
      await expectLater(host.reviewSdk(f.request), throwsStateError);
      if (mode == 'output' || mode == 'stderr') {
        expect(host.cleanupConfirmed, false);
        await host.recover();
      }
      expect(host.cleanupConfirmed, true);
    }
    await host.dispose();
  });
  test(
    'Stop while loading assets waits settlement and prevents process startup',
    () async {
      final gate = Completer<Map<String, String>>();
      f.loading = () => gate.future;
      final host = f.host(),
          pending = host.reviewSdk(f.request),
          failed = expectLater(pending, throwsStateError);
      await until(() => f.loads == 1);
      final stopping = host.cancel();
      gate.complete({for (final n in sdkAssets) n: '# fixture'});
      await stopping;
      await failed;
      expect(f.starts, 0);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test(
    'Stop reaps exited child with open streams without waiting for EOF',
    () async {
      f.response = (p) {
        p.exited.complete(2);
      };
      final host = f.host(),
          pending = host.reviewSdk(f.request),
          failed = expectLater(pending, throwsStateError);
      await until(() => f.starts == 1);
      await expectLater(
        host.cancel().timeout(const Duration(seconds: 1)),
        throwsStateError,
      );
      await failed;
      expect(host.cleanupConfirmed, false);
      f.processes.single.finish(2);
      await host.recover();
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test(
    'late startup after Stop is captured and reaped before cleanup completes',
    () async {
      final gate = Completer<Process>();
      f.startup = (p) => gate.future;
      final host = f.host(),
          pending = host.reviewSdk(f.request),
          failed = expectLater(pending, throwsStateError);
      await until(() => f.processes.isNotEmpty);
      final stopping = host.cancel();
      gate.complete(f.processes.single);
      await stopping;
      await failed;
      expect(f.processes.single.signals, isNotEmpty);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('receipt cleanup uncertainty is sticky across Stop dispose and retries until explicit recovery', () async {
    f.response = (p) {
      p.output.add(utf8.encode(jsonEncode(f.refusal('cleanup_uncertain'))));
      p.finish(2);
    };
    final host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(host.cleanupConfirmed, false);
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    await expectLater(host.cancel(), throwsStateError);
    await expectLater(host.dispose(), throwsStateError);
    expect(host.cleanupConfirmed, false);
    await host.recover();
    expect(host.cleanupConfirmed, true);
    expect(f.temps.every((d) => !d.existsSync()), true);
  });
  test(
    'unexpected temp entries are preserved and recovery never deletes them',
    () async {
      f.response = (p) {
        File('${f.temps.single.path}/foreign').writeAsStringSync('keep');
        p.output.add(utf8.encode(jsonEncode(f.refusal())));
        p.finish(2);
      };
      final host = f.host();
      await expectLater(host.reviewSdk(f.request), throwsStateError);
      expect(host.cleanupConfirmed, false);
      await expectLater(host.recover(), throwsStateError);
      final foreign = File('${f.temps.single.path}/foreign');
      expect(await foreign.readAsString(), 'keep');
      await foreign.delete();
      await host.recover();
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('changed owned asset or replacement temp identity is preserved rather than recursively removed', () async {
    f.response = (p) {
      File('${f.temps.single.path}/request.json').writeAsStringSync('changed');
      p.output.add(utf8.encode(jsonEncode(f.refusal())));
      p.finish(2);
    };
    final host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(host.cleanupConfirmed, false);
    expect(f.temps.single.existsSync(), true);
    await expectLater(host.recover(), throwsStateError);
  });
  test('owned group cleanup failure remains blocked and a later explicit recovery can confirm it', () async {
    f.groupAlive = true;
    f.groupKill = (_) {};
    final host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(host.cleanupConfirmed, false);
    expect(f.kills, isEmpty);
    f.groupAlive = false;
    await host.recover();
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'SDK root replacement during asset await is refused before startup',
    () async {
      final gate = Completer<Map<String, String>>();
      f.loading = () => gate.future;
      final host = f.host(),
          pending = host.reviewSdk(f.request),
          failed = expectLater(pending, throwsStateError);
      await until(() => f.loads == 1);
      await f.sdk.rename('${f.sdk.path}-old');
      await Directory(f.sdk.path).create();
      gate.complete({for (final n in sdkAssets) n: '# fixture'});
      await failed;
      expect(f.starts, 0);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
  test('late header hardlink before dispatch or after native response revokes SDK success', () async {
    final target = '${f.sdk.path}/bin/dartaotruntime',
        alias = '${f.pair.original.base.path}/header-alias';
    f.loading = () async {
      expect((await Process.run('/bin/ln', [target, alias])).exitCode, 0);
      return {for (final n in sdkAssets) n: '# fixture'};
    };
    var host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(f.starts, 0);
    expect(host.cleanupConfirmed, true);
    await host.dispose();
    await File(alias).delete();
    f.loading = null;
    f.startup = (p) async {
      expect((await Process.run('/bin/ln', [target, alias])).exitCode, 0);
      p.output.add(utf8.encode(jsonEncode(reviewData(f.request))));
      p.finish(0);
      return p;
    };
    host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(f.starts, 1);
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test('unknown temp creation and rejected foreign ownership remain cleanup-blocked', () async {
    f.temporary = () async => throw StateError('Creation effect unknown');
    var host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(host.cleanupConfirmed, false);
    await expectLater(host.recover(), throwsStateError);
    expect(f.starts, 0);
    f.temporary = () async => f.sdk;
    host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(host.cleanupConfirmed, false);
    await expectLater(host.recover(), throwsStateError);
    expect(await File('${f.sdk.path}/version').readAsString(), '3.10.0\n');
  });
  test(
    'replaced temp identity cannot authorize session signalling or deletion',
    () async {
      f.startup = (p) async {
        final temp = f.temps.single;
        await temp.rename('${temp.path}-retained');
        await Directory(temp.path).create();
        await File('${temp.path}/sdk-session').writeAsString('${p.pid}');
        await File('${temp.path}/foreign').writeAsString('keep');
        p.output.add(utf8.encode(jsonEncode(f.refusal())));
        p.finish(2);
        return p;
      };
      f.groupAlive = true;
      final host = f.host();
      await expectLater(host.reviewSdk(f.request), throwsStateError);
      expect(host.cleanupConfirmed, false);
      expect(f.kills, isEmpty);
      await expectLater(host.recover(), throwsStateError);
      expect(
        await File('${f.temps.single.path}/foreign').readAsString(),
        'keep',
      );
    },
  );
  test(
    'same-number group reappearance after confirmed absence is never signalled',
    () async {
      f.response = (p) {
        p.output.add(utf8.encode(jsonEncode(f.refusal('cleanup_uncertain'))));
        p.finish(2);
      };
      final host = f.host();
      await expectLater(host.reviewSdk(f.request), throwsStateError);
      expect(f.kills, isEmpty);
      f.groupAlive = true;
      await expectLater(host.recover(), throwsStateError);
      expect(f.kills, isEmpty);
      expect(host.cleanupConfirmed, false);
      f.groupAlive = false;
      await host.recover();
      expect(host.cleanupConfirmed, true);
      expect(host.lastObservation!.reviewed, false);
      await host.dispose();
    },
  );
  test('throwing timer factory settles before any acquisition and never strands recovery', () async {
    final host = f.host(timer: (_, _) => throw StateError('Owned timer fault'));
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(host.cleanupConfirmed, true);
    await host.recover().timeout(const Duration(seconds: 1));
    expect((f.loads, f.tempCalls, f.starts), (0, 0, 0));
    await host.dispose();
  });
  test(
    'unknown startup ownership cannot be cleared by temp cleanup alone',
    () async {
      f.startup = (p) async => throw StateError('Startup effect unknown');
      final host = f.host();
      await expectLater(host.reviewSdk(f.request), throwsStateError);
      expect(host.cleanupConfirmed, false);
      await expectLater(host.recover(), throwsStateError);
      expect(f.temps.single.existsSync(), true);
    },
  );
  test('stream cancellation failure retains handles and requires explicit confirmed retry', () async {
    var fault = true;
    f.startup = (p) async {
      p.output.add(utf8.encode(jsonEncode(f.refusal())));
      p.finish(2);
      return StreamFaultProcess(p, () => fault);
    };
    final host = f.host();
    await expectLater(host.reviewSdk(f.request), throwsStateError);
    expect(host.cleanupConfirmed, false);
    await expectLater(host.recover(), throwsStateError);
    expect(host.cleanupConfirmed, false);
    fault = false;
    await host.recover();
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });
  test(
    'fixed bootstrap cleanup uncertainty stays blocked after transport exit',
    () async {
      final f = await sdkFixture();
      final host = f.host();
      f.response = (p) {
        p.errors.add(utf8.encode('Linked SDK bootstrap cleanup uncertain.\n'));
        p.finish(2);
      };
      try {
        await expectLater(host.reviewSdk(f.request), throwsStateError);
        expect(host.cleanupConfirmed, false);
        expect(host.lastObservation, null);
        expect(f.kills, isEmpty);
        await host.recover();
        expect(host.cleanupConfirmed, true);
        expect(host.lastObservation, null);
      } finally {
        await host.dispose();
        await f.clean();
      }
    },
  );
  for (final mode in ['chunked', 'late-stop', 'error', 'overflow']) {
    test(
      'partial or hidden bootstrap stderr uncertainty remains sticky $mode',
      () async {
        f.response = (p) {
          if (mode == 'late-stop') {
            p.exited.complete(2);
            return;
          }
          if (mode == 'chunked') {
            p.errors.add(utf8.encode('Linked SDK bootstrap clean'));
            p.errors.add(utf8.encode('up uncertain.\n'));
          } else if (mode == 'error') {
            p.errors.addError(StateError('unknown stderr stream'));
          } else {
            p.errors.add(List.filled(4097, 120));
          }
          p.finish(2);
        };
        final host = f.host();
        final failed = expectLater(host.reviewSdk(f.request), throwsStateError);
        if (mode == 'late-stop') {
          await until(() => f.starts == 1);
          await expectLater(
            host.cancel().timeout(const Duration(seconds: 1)),
            throwsStateError,
          );
          // Borrowed stream may report only after bounded Stop cancelled listeners.
          f.processes.single.errors.add(
            utf8.encode('Linked SDK bootstrap cleanup uncertain.\n'),
          );
          f.processes.single.finish(2);
        }
        await failed;
        expect(host.cleanupConfirmed, false);
        expect(f.temps.single.existsSync(), true);
        expect(host.lastObservation, null);
        await expectLater(host.cancel(), throwsStateError);
        await host.recover();
        expect(host.cleanupConfirmed, true);
        await host.dispose();
      },
    );
  }
  test(
    'launch uses original trusted asset memory despite provider map mutation',
    () async {
      final supplied = {
        for (final name in sdkAssets) name: '# ORIGINAL ASG asset',
      };
      f.loading = () async => supplied;
      f.temporary = () async {
        supplied[sdkAssets.first] = '# REPLACED provider value';
        final parent = await Directory(
          '${f.pair.original.base.path}/mutable-provider',
        ).create();
        final temp = await parent.createTemp('owned-');
        f.temps.add(temp);
        return temp;
      };
      f.startup = (p) async {
        expect(
          await File('${f.temps.single.path}/${sdkAssets.first}')
              .readAsString(),
          '# ORIGINAL ASG asset',
        );
        p.output.add(utf8.encode(jsonEncode(f.refusal())));
        p.finish(2);
        return p;
      };
      final host = f.host();
      await host.reviewSdk(f.request);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
  );
}
