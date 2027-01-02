// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:asg/models/saved_linked_dart_observation.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/approved_source_proposer.dart';

import 'repair_source_edit_fixture.dart';
import 'initial_request_live_readiness.dart';
import 'live_model_config.dart' show liveModelId, selectLiveModel;
import 'advisory_plan_draft_store_test.dart' show draftFixture;
import 'imported_advisory_test.dart' show AdvisoryProvider;
import 'planning_conversation_test.dart' as repair_project;

import 'saved_dart_observation_native_test.dart' show nativeRows;

import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/controllers/imported_linked_commit_copy_recheck_controller.dart';
import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/controllers/imported_linked_commit_edit_comparison_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/project_inspector.dart';
import 'package:asg/services/imported_head_index_host_native.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_workfile_host_native.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_index_intent.dart';
import 'package:asg/models/imported_linked_workfile_intent.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/imported_linked_head_index_intent.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/services/project_metadata_host_native.dart';

import 'saved_linked_dart_observation_store_test.dart'
    show SavingRecords, linkedSavedFixture;

import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/models/saved_diagnostics_advisory_context.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/saved_diagnostics_advisory_store.dart';

import 'package:asg/services/imported_linked_commit_source_host_native.dart';
import 'package:asg/services/imported_linked_commit_copy_host_native.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_host_native.dart';
import 'package:asg/services/imported_linked_commit_edit_host_native.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_host_native.dart';

import 'imported_linked_commit_source_host_test.dart' as source_fixture;
import 'imported_head_index_flow_test.dart'
    show nativeHeadFixture, looseObject, oidBytes;
import 'imported_index_flow_test.dart' show nativeIndexFixture;

import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_linked_dart_bootstrap_launch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/services/imported_linked_dart_bootstrap_entry.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_stub.dart'
    show UnsupportedImportedLinkedDartDiagnosticsHost;

import 'imported_linked_commit_edit_comparison_host_test.dart' as comparison;
import 'imported_linked_commit_edit_comparison_controller_test.dart'
    as copy_check;
import 'imported_linked_commit_edit_host_test.dart' show CopyProcess;

import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_copy_observation.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_observation.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_edit_observation.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';

import 'imported_linked_commit_context_test.dart'
    show linkedContext, planningInspection;
import 'imported_linked_commit_source_wire_test.dart' show rehashManifest;
import 'imported_linked_commit_proposal_test.dart'
    show linkedApprovedPlan, preview;
import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceiptData;
import 'imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckReceiptData;
import 'imported_linked_commit_edit_request_test.dart' show editRequest, Basis;
import 'imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceiptData;
import 'imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt;

import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';

import 'imported_linked_dart_diagnostics_test.dart'
    show reviewData, diagnosticsData, Fixture, supportContext;

const sdkAssets = [
  'imported_linked_dart_diagnostics.py',
  'imported_linked_commit_edit_comparison.py',
  'imported_linked_commit_copy_recheck.py',
  'prepare_self_candidate.py',
];

final class _NativeRoleFixture {
  _NativeRoleFixture._(this.root);
  static final lib = DynamicLibrary.process();
  static final malloc = lib
      .lookupFunction<
        Pointer<Void> Function(IntPtr),
        Pointer<Void> Function(int)
      >('malloc');
  static final free = lib
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  static final open = lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Int32, VarArgs<()>),
        int Function(Pointer<Uint8>, int)
      >('open');
  static final closeFd = lib
      .lookupFunction<Int32 Function(Int32), int Function(int)>('close');
  static final chmod = lib
      .lookupFunction<Int32 Function(Int32, Uint16), int Function(int, int)>(
        'fchmod',
      );
  static final pipe = lib
      .lookupFunction<
        Int32 Function(Pointer<Int32>),
        int Function(Pointer<Int32>)
      >('pipe');
  static final setFlags = lib
      .lookupFunction<
        Int32 Function(Int32, Int32, VarArgs<(Int32,)>),
        int Function(int, int, int)
      >('fcntl');
  static final flags = lib
      .lookupFunction<
        Int32 Function(Int32, Int32, VarArgs<()>),
        int Function(int, int)
      >('fcntl');
  factory _NativeRoleFixture() {
    final root = Directory.systemTemp.createTempSync('asg404-role-fixture-');
    final value = _NativeRoleFixture._(root);
    try {
      value.workspace = value.directory('workspace');
      value.transport = value.directory('transport');
      final a = value.pair(), b = value.pair(), c = value.pair();
      value.input = a[0];
      value.output = b[1];
      value.error = c[1];
      return value;
    } catch (_) {
      value.close();
      rethrow;
    }
  }
  final Directory root;
  final owned = <int>{};
  late final int workspace, transport, input, output, error;
  int openPath(String path, int mode) {
    final bytes = utf8.encode(path),
        p = malloc(utf8.encode(path).length + 1).cast<Uint8>();
    try {
      p.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      final fd = open(p, mode);
      expect(fd, greaterThanOrEqualTo(0));
      owned.add(fd);
      return fd;
    } finally {
      free(p.cast());
    }
  }

  int directory(String name) {
    final path = Directory('${root.path}/$name')..createSync();
    final fd = openPath(path.path, 0x00100000 | 0x100 | 0x01000000);
    expect(chmod(fd, 0x1c0), 0);
    return fd;
  }

  List<int> pair() {
    final p = malloc(8).cast<Int32>();
    try {
      expect(pipe(p), 0);
      final result = [p[0], p[1]];
      owned.addAll(result);
      for (final fd in result) {
        expect(setFlags(fd, 2, 1), 0);
      }
      return result;
    } finally {
      free(p.cast());
    }
  }

  static void changeMode(String path, int mode) {
    final bytes = utf8.encode(path),
        pointer = malloc(utf8.encode(path).length + 1).cast<Uint8>();
    int? fd;
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      fd = open(pointer, 0x100 | 0x01000000);
      expect(fd, greaterThanOrEqualTo(0));
      expect(chmod(fd, mode), 0);
    } finally {
      if (fd != null && fd >= 0) expect(closeFd(fd), 0);
      free(pointer.cast());
    }
  }

  void closeOne(int fd) {
    expect(owned.remove(fd), true);
    expect(closeFd(fd), 0);
  }

  void close() {
    for (final fd in owned.toList().reversed) {
      closeOne(fd);
    }
    if (root.existsSync()) root.deleteSync(recursive: true);
  }
}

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
  String resolveSymbolicLinksSync() => delegate.resolveSymbolicLinksSync();
  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => delegate.listSync(recursive: recursive, followLinks: followLinks);
  @override
  void deleteSync({bool recursive = false}) =>
      delegate.deleteSync(recursive: recursive);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Concrete fixture bytes, never a product read grant or synthetic receipt.
final class _OwnedCopyFixtureFacts {
  _OwnedCopyFixtureFacts(
    Map<String, List<int>> files, {
    Set<String> executable = const {},
  }) : contents = Map.unmodifiable(
         files.map(
           (path, bytes) => MapEntry(path, List<int>.unmodifiable(bytes)),
         ),
       ),
       executable = Set.unmodifiable(executable) {
    final fingerprintBytes = BytesBuilder()
      ..add(utf8.encode('ASG candidate tree v1\u0000'));
    final directories = <String>{''};
    for (final path in contents.keys) {
      final parts = path.split('/');
      for (var i = 1; i < parts.length; i++) {
        directories.add(parts.take(i).join('/'));
      }
    }
    List<int> walk(String prefix) {
      final names =
          contents.keys
              .where((p) => p.startsWith(prefix))
              .map((p) => p.substring(prefix.length).split('/').first)
              .toSet()
              .toList()
            ..sort();
      final rows = <({String order, List<int> bytes})>[];
      for (final name in names) {
        final path = '$prefix$name', directory = directories.contains(path);
        late List<int> object;
        if (directory) {
          fingerprintBytes.add(utf8.encode('D$path\u0000'));
          object = walk('$path/');
        } else {
          final body = contents[path]!;
          object = sha1.convert([
            ...utf8.encode('blob ${body.length}\u0000'),
            ...body,
          ]).bytes;
          fingerprintBytes.add(
            utf8.encode('${executable.contains(path) ? 'X' : 'F'}$path\u0000'),
          );
          fingerprintBytes.add(sha256.convert(body).bytes);
        }
        final mode = directory
            ? '40000'
            : executable.contains(path)
            ? '100755'
            : '100644';
        rows.add((
          order: directory ? '$name/' : name,
          bytes: [...utf8.encode('$mode $name\u0000'), ...object],
        ));
      }
      rows.sort((a, b) => a.order.compareTo(b.order));
      final body = rows.expand((row) => row.bytes).toList();
      return sha1.convert([
        ...utf8.encode('tree ${body.length}\u0000'),
        ...body,
      ]).bytes;
    }

    tree = walk('').map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    fingerprint = sha256.convert(fingerprintBytes.takeBytes()).toString();
    directoryCount = directories.length;
    byteLength = contents.values.fold(0, (total, body) => total + body.length);
  }
  final Map<String, List<int>> contents;
  final Set<String> executable;
  late final String tree, fingerprint;
  late final int directoryCount, byteLength;
  int get fileCount => contents.length;
  Future<void> materialize(Directory root) async {
    await root.create(recursive: true);
    for (final entry in contents.entries) {
      final file = File('${root.path}/${entry.key}');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(entry.value, flush: true);
      final result = await Process.run('/bin/chmod', [
        executable.contains(entry.key) ? '0755' : '0644',
        file.path,
      ]);
      if (result.exitCode != 0) {
        throw StateError('Fixture file mode was not applied.');
      }
    }
  }
}

class SdkFixture {
  SdkFixture(this.pair, this.sdk, this.request);
  final comparison.Fixture pair;
  final Directory sdk;
  final ImportedLinkedDartSdkReviewRequest request;
  final processes = <CopyProcess>[], temps = <Directory>[];
  int starts = 0, loads = 0, tempCalls = 0;
  bool groupAlive = false;
  bool preserveForRecovery = false;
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
    // matchingNativeSupportDiagnostic materializes copies beneath this exact
    // pair.original.base; the real host's default scratch is separate and is
    // never in temps. Preserve both fixture inputs and its fake SDK if original
    // native cleanup is still uncertain, rather than recursively deleting them.
    if (preserveForRecovery) return;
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
  final Process source;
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

class NoNewRecoveryHost extends UnsupportedImportedLinkedDartDiagnosticsHost {
  int workCalls = 0;
  @override
  Future<ImportedLinkedDartSdkReviewObservation> reviewSdk(
    ImportedLinkedDartSdkReviewRequest r,
  ) async {
    workCalls++;
    throw StateError('New host must not review.');
  }

  @override
  Future<ImportedLinkedDartDiagnosticsObservation> diagnose(
    ImportedLinkedDartDiagnosticsRequest r,
  ) async {
    workCalls++;
    throw StateError('New host must not analyze.');
  }

  @override
  Future<void> cancel() async {
    workCalls++;
  }

  @override
  Future<void> recover() async {
    workCalls++;
  }
}

Future<void> until(bool Function() check) async {
  for (var i = 0; i < 2000 && !check(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(check(), true);
}

// An answer can seed a draft, but cannot approve a plan or supply the edit.
Future<({String answer, String text})> reviewDiagnosticDraft(
  ImportedAdvisoryController ask,
  SavedLinkedDartObservation saved, {
  required String question,
  required String expectedModel,
}) async {
  final context = SavedDiagnosticsAdvisoryContext(saved);
  final records = ask.store.records;
  final key = ImportedPlanStore.key(saved.root);
  final original = records.getString(key);
  await ask.load();
  expect(ask.error, isNull);
  expect(ask.saved, isNull);
  await ask.ask(question, confirm: (_) async => false);
  expect(ask.saved, isNull);
  expect(ImportedAdvisoryStore(records).load(saved.root), isNull);
  var confirmations = 0;
  await ask.ask(
    question,
    confirm: (request) async {
      confirmations++;
      expect(request.contextDigest, context.digest);
      expect(
        request.prompt,
        contains(saved.observation.diagnostics.first.code),
      );
      return true;
    },
  );
  expect(confirmations, 1);
  expect(ask.error, isNull);
  final answer = ask.saved!;
  expect(answer.responseModel, expectedModel);
  expect(answer.contextDigest, context.digest);
  expect(answer.answer.trim(), isNotEmpty);
  final draft = AdvisoryPlanDraftController.fromAdvisory(ask);
  try {
    await draft.prepare();
    expect(draft.error, isNull);
    expect(draft.selection!.source.digest, context.base.digest);
    expect(draft.selection!.previous!.approved, true);
    await draft.save(consent: false);
    expect(draft.selection, isNull);
    await draft.save(consent: true);
    expect(draft.saved, isNull);
    expect(records.getString(key), original);
    await draft.prepare();
    await draft.save(consent: true);
    expect(draft.error, isNull);
    final plan = draft.saved!;
    expect(plan.approved, false);
    expect(plan.text, contains(answer.answer));
    expect(
      records.getString(SavedLinkedDartObservationStore.key(saved.root)),
      saved.recordJson,
    );
    return (answer: answer.encode(), text: plan.text);
  } finally {
    draft.dispose();
  }
}

Future<void> approveDiagnosticDraft(
  ConditionalRecordStorage records,
  SavedLinkedDartObservation saved,
  ({String answer, String text}) draft,
) async {
  final context = SavedDiagnosticsAdvisoryContext(saved);
  final store = ImportedPlanStore(records, capturedLinkedCommit: context.base);
  final reviewer = ImportedPlanController(
    saved.root,
    store,
    inspection: context.inspection,
  );
  try {
    await reviewer.load();
    expect(reviewer.current, true);
    expect(reviewer.plan!.text, draft.text);
    expect(reviewer.approved, false);
    await reviewer.decide(true);
    expect(reviewer.error, isNull);
    expect(reviewer.approved, true);
    expect(store.load(saved.root)!.text, draft.text);
    expect(
      ImportedAdvisoryStore(records).load(saved.root)!.encode(),
      draft.answer,
    );
    expect(
      records.getString(SavedLinkedDartObservationStore.key(saved.root)),
      saved.recordJson,
    );
  } finally {
    reviewer.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'saved diagnostic requires separate send, draft and plan decisions',
    () async {
      final saved = linkedSavedFixture(status: 'issues');
      final context = SavedDiagnosticsAdvisoryContext(saved);
      final records = draftFixture(captured: context.base).records;
      records.values.remove(ImportedAdvisoryStore.key(saved.root));
      records.values[SavedLinkedDartObservationStore.key(saved.root)] =
          saved.recordJson;
      final provider = AdvisoryProvider()..text = 'Review this fix.  \n';
      final ask = ImportedAdvisoryController(
        inspection: context.inspection,
        context: context,
        store: SavedDiagnosticsAdvisoryStore(records, saved),
        createProvider: (_) => provider,
      );
      addTearDown(ask.dispose);
      final draft = await reviewDiagnosticDraft(
        ask,
        saved,
        question: 'Explain the saved finding.',
        expectedModel: LocalModelConfig.defaultModel,
      );
      expect(provider.calls, 1);
      expect(
        ImportedAdvisoryStore(records).load(saved.root)!.encode(),
        draft.answer,
      );
      expect(draft.text, endsWith(provider.text));
      await approveDiagnosticDraft(records, saved, draft);
    },
  );

  test(
    'fixed workspace program purposes are literal, distinct and bounded',
    () {
      const preflightPrefix = '_publication_probe=False\n';
      const publicationPrefix = '_publication_probe=True\n';
      expect(
        importedLinkedDartWorkspaceBootstrapPreflight,
        startsWith(preflightPrefix),
      );
      expect(
        importedLinkedDartWorkspacePublicationProbe,
        startsWith(publicationPrefix),
      );
      expect(
        importedLinkedDartWorkspaceBootstrapPreflight.substring(
          preflightPrefix.length,
        ),
        importedLinkedDartWorkspacePublicationProbe.substring(
          publicationPrefix.length,
        ),
      );
      for (final program in [
        importedLinkedDartWorkspaceBootstrapPreflight,
        importedLinkedDartWorkspacePublicationProbe,
      ]) {
        expect(utf8.encode(program).length, lessThanOrEqualTo(32768));
        expect(program.contains('\u0000'), false);
      }
    },
  );

  Uint8List nativeStatBytes({int uid = 501, int gid = 20}) {
    final raw = Uint8List(144), data = ByteData.sublistView(raw);
    data.setUint32(0, 1, Endian.host);
    data.setUint16(4, 0x41c0, Endian.host);
    data.setUint16(6, 2, Endian.host);
    data.setUint64(8, 21, Endian.host);
    data.setUint32(16, uid, Endian.host);
    data.setUint32(20, gid, Endian.host);
    data.setInt64(48, 10, Endian.host);
    data.setInt64(56, 123, Endian.host);
    data.setInt64(64, 11, Endian.host);
    data.setInt64(72, 456, Endian.host);
    data.setInt64(96, 128, Endian.host);
    return raw;
  }

  test('native observation comparison refuses changed uid despite equal inode and timestamps', () {
    expect(
      ImportedLinkedDartNativePublicationFrame.statMatchesForTesting(
        nativeStatBytes(),
        nativeStatBytes(),
      ),
      true,
    );
    expect(
      ImportedLinkedDartNativePublicationFrame.statMatchesForTesting(
        nativeStatBytes(),
        nativeStatBytes(uid: 502),
      ),
      false,
    );
  });
  test('native observation comparison refuses changed gid despite equal inode and timestamps', () {
    expect(
      ImportedLinkedDartNativePublicationFrame.statMatchesForTesting(
        nativeStatBytes(),
        nativeStatBytes(gid: 21),
      ),
      false,
    );
  });

  test('native publication observations preserve owner and exact bounded nanoseconds', () {
    final raw = nativeStatBytes();
    final observed =
        ImportedLinkedDartNativePublicationFrame.statObservationForTesting(raw);
    expect(observed, [
      1,
      21,
      0x41c0,
      2,
      128,
      10000000123,
      11000000456,
      501,
      20,
    ]);
    raw[16] = 0;
    expect(observed.last, 20);
    expect(observed[7], 501);
    expect(() => observed[7] = 0, throwsUnsupportedError);
    expect(
      () => ImportedLinkedDartNativePublicationFrame.statObservationForTesting(
        Uint8List(143),
      ),
      throwsA(isA<FileSystemException>()),
    );
    final invalid = nativeStatBytes();
    ByteData.sublistView(invalid).setInt64(56, 1000000000, Endian.host);
    expect(
      () => ImportedLinkedDartNativePublicationFrame.statObservationForTesting(
        invalid,
      ),
      throwsA(isA<FileSystemException>()),
    );
    final overflow = nativeStatBytes();
    ByteData.sublistView(overflow)
        .setInt64(48, 0x7fffffffffffffff, Endian.host);
    expect(
      () => ImportedLinkedDartNativePublicationFrame.statObservationForTesting(
        overflow,
      ),
      throwsA(isA<FileSystemException>()),
    );
  });

  Uint8List catalogRecord(String name, {int type = 8, int inode = 1}) {
    final nameBytes = ascii.encode(name),
        length = (22 + nameBytes.length + 3) & ~3;
    final raw = Uint8List(length), data = ByteData.sublistView(raw);
    data.setUint64(0, inode, Endian.host);
    data.setUint16(16, length, Endian.host);
    data.setUint16(18, nameBytes.length, Endian.host);
    raw[20] = type;
    raw.setAll(21, nameBytes);
    return raw;
  }

  List<String> catalogNames(ImportedLinkedDartNativeCatalogShape shape) => [
    if (shape != ImportedLinkedDartNativeCatalogShape.workspaceEmpty) ...[
      ...sdkAssets,
      'request.json',
      if (shape == ImportedLinkedDartNativeCatalogShape.pending ||
          shape == ImportedLinkedDartNativeCatalogShape.linked)
        'sdk-session.pending',
      if (shape == ImportedLinkedDartNativeCatalogShape.published ||
          shape == ImportedLinkedDartNativeCatalogShape.linked)
        'sdk-session',
    ],
  ];
  List<Uint8List> catalogRows(ImportedLinkedDartNativeCatalogShape shape) => [
    catalogRecord('.', type: 4),
    catalogRecord('..', type: 4),
    for (final name in catalogNames(shape)) catalogRecord(name),
  ];
  test('bounded catalog validates only each fixed phase and retires before completing', () {
    for (final shape in ImportedLinkedDartNativeCatalogShape.values) {
      final frame = ImportedLinkedDartNativeCatalogFrame.forTesting(shape);
      var retired = 0;
      frame.consumeForTesting(
        catalogRows(shape),
        check: () {},
        retire: () {
          retired++;
          expect(frame.complete, false);
        },
      );
      expect(frame.complete, true);
      expect(frame.names, catalogNames(shape).toSet());
      expect(frame.observedRecords, lessThanOrEqualTo(9));
      expect(retired, 1);
      expect(frame.establishesOwnership, false);
      expect(frame.authorizesExecution, false);
      expect(() => frame.names.clear(), throwsUnsupportedError);
      expect(
        () => frame.consumeForTesting(
          [],
          check: () => fail('No replay IO'),
          retire: () => fail('No repeated retirement'),
        ),
        throwsStateError,
      );
    }
  });
  test('bounded catalog rejects missing foreign duplicate and overflowing records lazily', () {
    const shape = ImportedLinkedDartNativeCatalogShape.sealed;
    for (final rows in <Iterable<Uint8List>>[
      catalogRows(shape).take(3),
      [...catalogRows(shape), catalogRecord('foreign')],
      [catalogRecord('.'), ...catalogRows(shape)],
      [
        catalogRecord('.', type: 4),
        catalogRecord('.', type: 4),
        ...catalogRows(shape),
      ],
      [catalogRecord('request.json'), catalogRecord('request.json')],
    ]) {
      final frame = ImportedLinkedDartNativeCatalogFrame.forTesting(shape);
      var retired = 0;
      expect(
        () => frame.consumeForTesting(
          rows,
          check: () {},
          retire: () {
            retired++;
          },
        ),
        throwsFormatException,
      );
      expect(frame.complete, false);
      expect(retired, 1);
      expect(() => frame.names, throwsStateError);
    }
    var visits = 0, retired = 0;
    Iterable<Uint8List> flood() sync* {
      for (final row in catalogRows(shape)) {
        visits++;
        yield row;
      }
      for (var i = 0; i < 1000000; i++) {
        visits++;
        yield catalogRecord('foreign');
      }
    }

    final frame = ImportedLinkedDartNativeCatalogFrame.forTesting(shape);
    expect(
      () => frame.consumeForTesting(
        flood(),
        check: () {},
        retire: () {
          retired++;
        },
      ),
      throwsFormatException,
    );
    expect(visits, 8);
    expect(frame.observedRecords, 8);
    expect(retired, 1);
  });
  test(
    'bounded catalog refuses malformed Darwin entries without source adoption',
    () {
      final badLength = catalogRecord('request.json');
      ByteData.sublistView(badLength).setUint16(16, 65535, Endian.host);
      final badName = catalogRecord('request.json');
      ByteData.sublistView(badName).setUint16(18, 129, Endian.host);
      final badTerminator = catalogRecord('request.json');
      badTerminator[21 + 'request.json'.length] = 1;
      final nonAscii = catalogRecord('request.json');
      nonAscii[21] = 255;
      for (final row in [
        Uint8List(21),
        Uint8List(1049),
        badLength,
        badName,
        badTerminator,
        nonAscii,
        catalogRecord('request.json', inode: 0),
        catalogRecord('request.json', type: 10),
        catalogRecord('../outside'),
      ]) {
        final frame = ImportedLinkedDartNativeCatalogFrame.forTesting(
          ImportedLinkedDartNativeCatalogShape.sealed,
        );
        var retired = 0;
        expect(
          () => frame.consumeForTesting(
            [row],
            check: () {},
            retire: () {
              retired++;
            },
          ),
          throwsFormatException,
        );
        expect(frame.complete, false);
        expect(retired, 1);
        expect(frame.establishesOwnership, false);
      }
    },
  );
  test(
    'bounded catalog source failure or Stop still attempts retirement once',
    () {
      Iterable<Uint8List> failing() sync* {
        yield catalogRecord('request.json');
        throw StateError('Source failed');
      }

      for (final stop in [false, true]) {
        final frame = ImportedLinkedDartNativeCatalogFrame.forTesting(
          ImportedLinkedDartNativeCatalogShape.sealed,
        );
        var retired = 0;
        expect(
          () => frame.consumeForTesting(
            failing(),
            check: () {
              if (stop) throw StateError('Stop');
            },
            retire: () {
              retired++;
            },
          ),
          throwsStateError,
        );
        expect(retired, 1);
        expect(frame.complete, false);
        expect(frame.retirementAttempted, true);
      }
    },
  );
  test(
    'bounded catalog lost close acknowledgement is sticky and never retried',
    () {
      final frame = ImportedLinkedDartNativeCatalogFrame.forTesting(
        ImportedLinkedDartNativeCatalogShape.sealed,
      );
      var retired = 0;
      expect(
        () => frame.consumeForTesting(
          catalogRows(ImportedLinkedDartNativeCatalogShape.sealed),
          check: () {},
          retire: () {
            retired++;
            throw StateError('Close acknowledgement lost');
          },
        ),
        throwsStateError,
      );
      expect(retired, 1);
      expect(frame.complete, false);
      expect(frame.retirementReturned, false);
      expect(
        () => frame.consumeForTesting(
          [],
          check: () => fail('No replay IO'),
          retire: () {
            retired++;
          },
        ),
        throwsStateError,
      );
      expect(retired, 1);
    },
  );
  test('bounded catalog retirement Stop and hidden reentry cannot report completion', () {
    for (final reentry in [false, true]) {
      final frame = ImportedLinkedDartNativeCatalogFrame.forTesting(
        ImportedLinkedDartNativeCatalogShape.sealed,
      );
      var stopped = false, retired = 0;
      expect(
        () => frame.consumeForTesting(
          catalogRows(ImportedLinkedDartNativeCatalogShape.sealed),
          check: () {
            if (stopped) throw StateError('Stop');
          },
          retire: () {
            retired++;
            if (reentry) {
              try {
                frame.consumeForTesting(
                  [],
                  check: () {},
                  retire: () => fail('No reentrant close'),
                );
              } on StateError {
                /* Owner catches a callback failure. */
              }
            } else {
              stopped = true;
            }
          },
        ),
        throwsStateError,
      );
      expect(retired, 1);
      expect(frame.complete, false);
      expect(frame.retirementReturned, true);
    }
  });

  Uint8List filesystemBytes({
    String name = 'apfs',
    int flags = 0x1000,
    int type = 17,
    int fsidA = 1,
    int fsidB = 2,
  }) {
    final bytes = Uint8List(2168), data = ByteData.sublistView(bytes);
    data.setInt32(48, fsidA, Endian.host);
    data.setInt32(52, fsidB, Endian.host);
    data.setUint32(60, type, Endian.host);
    data.setUint32(64, flags, Endian.host);
    bytes.setAll(72, ascii.encode(name));
    return bytes;
  }

  test(
    'catalog filesystem profile requires identified local non-union APFS',
    () {
      expect(
        ImportedLinkedDartNativeCatalogFrame.filesystemAdmittedForTesting(
          filesystemBytes(),
        ),
        true,
      );
      for (final bytes in [
        filesystemBytes(flags: 0x1020),
        filesystemBytes(flags: 0),
        filesystemBytes(name: 'nfs'),
        filesystemBytes(name: 'hfs'),
        filesystemBytes(type: 0),
        filesystemBytes(fsidA: 0, fsidB: 0),
      ]) {
        expect(
          ImportedLinkedDartNativeCatalogFrame.filesystemAdmittedForTesting(
            bytes,
          ),
          false,
        );
      }
    },
  );
  test('catalog filesystem profile refuses truncated and malformed native metadata', () {
    final noTerminator = filesystemBytes(name: 'abcdefghijklmnop');
    final invalid = filesystemBytes();
    invalid[72] = 255;
    for (final bytes in [
      Uint8List(2167),
      Uint8List(2169),
      filesystemBytes(name: ''),
      noTerminator,
      invalid,
    ]) {
      expect(
        () => ImportedLinkedDartNativeCatalogFrame.filesystemAdmittedForTesting(
          bytes,
        ),
        throwsFormatException,
      );
    }
  });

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
  Future<void> exerciseChain(String scope, {bool liveRepair = false}) async {
    final withdrawBaseline = scope == 'withdrawn';
    final captured = scope == 'captured' || scope == 'peer-withdrawn';
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    final created = await Directory.systemTemp.createTemp('asg-copy-chain-');
    final base = Directory(await created.resolveSymbolicLinks());
    addTearDown(() async => base.delete(recursive: true));
    final root = await Directory('${base.path}/source').create();
    final common = await Directory('${base.path}/common').create();
    final metadata = await Directory('${common.path}/worktrees/owned')
        .create(recursive: true);
    final sourceBytes = utf8.encode('void main() {}\n');
    late (String, String) ids;
    if (captured) {
      final mainBlob = await looseObject(common, 'blob', sourceBytes);
      final helperBlob = await looseObject(
        common,
        'blob',
        utf8.encode('const answer = 42;\n'),
      );
      final lib = await looseObject(common, 'tree', [
        ...ascii.encode('100644 helper.dart'),
        0,
        ...oidBytes(helperBlob),
        ...ascii.encode('100644 main.dart'),
        0,
        ...oidBytes(mainBlob),
      ]);
      final tree = await looseObject(common, 'tree', [
        ...ascii.encode('40000 lib'),
        0,
        ...oidBytes(lib),
      ]);
      final commit = await looseObject(
        common,
        'commit',
        ascii.encode(
          'tree $tree\nauthor Fixture\ncommitter Fixture\n\nowned\n',
        ),
      );
      await Directory('${common.path}/refs/heads').create(recursive: true);
      await File('${common.path}/refs/heads/main').writeAsString('$commit\n');
      await File('${common.path}/HEAD').writeAsString('ref: refs/heads/main\n');
      ids = (commit, tree);
    } else {
      ids = await nativeHeadFixture(common, sourceBytes);
    }
    await File('${common.path}/HEAD').rename('${metadata.path}/HEAD');
    await File('${root.path}/.git').writeAsString('gitdir: ${metadata.path}\n');
    await File('${metadata.path}/gitdir').writeAsString('${root.path}/.git\n');
    await File('${metadata.path}/commondir').writeAsString('../..\n');
    final index = nativeIndexFixture();
    await File('${metadata.path}/index').writeAsBytes(index);
    await Directory('${root.path}/lib').create();
    await File('${root.path}/lib/main.dart').writeAsBytes(sourceBytes);
    final indexRequest = ImportedIndexReadRequest.linked(
      intent: ImportedLinkedIndexIntent(
        root: root.path,
        metadataRoot: metadata.path,
        python: python,
      ),
      readId: 'a' * 32,
    );
    final indexHost = NativeImportedIndexHost(
      loadAssets: () async => {
        for (final name in [
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
        ])
          name: File('tools/$name').readAsStringSync(),
      },
    );
    addTearDown(indexHost.dispose);
    final indexObservation = await indexHost.inspect(indexRequest);
    expect(indexObservation.observed, true, reason: indexObservation.reason);
    expect(indexHost.cleanupConfirmed, true);
    final workfileRequest = ImportedWorkfileRequest.linked(
      intent: ImportedLinkedWorkfileIntent(
        indexRequest: indexRequest,
        indexObservation: indexObservation,
        paths: ['lib/main.dart'],
        comparisonId: 'b' * 32,
      ),
    );
    final workfileHost = NativeImportedWorkfileHost(
      loadAssets: () async => {
        for (final name in [
          'imported_workfile_comparison.py',
          'imported_index.py',
          'git_head_metadata.py',
          'imported_linked_index.py',
          'imported_linked_workfile_comparison.py',
        ])
          name: File('tools/$name').readAsStringSync(),
      },
    );
    addTearDown(workfileHost.dispose);
    final workfileObservation = await workfileHost.inspect(workfileRequest);
    expect(
      workfileObservation.observed,
      true,
      reason: workfileObservation.reason,
    );
    expect(workfileHost.cleanupConfirmed, true);
    final acquiredHead = ImportedHeadIndexRequest.linked(
      intent: ImportedLinkedHeadIndexIntent(
        workfileRequest: workfileRequest,
        workfileObservation: workfileObservation,
        commonRoot: common.path,
        readId: 'c' * 32,
      ),
    );
    final headHost = NativeImportedHeadIndexHost(
      loadAssets: () async => {
        for (final name in source_fixture.sourceAssets.where(
          (name) => name != 'imported_linked_commit_source.py',
        ))
          name: File('tools/$name').readAsStringSync(),
      },
    );
    addTearDown(headHost.dispose);
    if (scope == 'head-withdrawn') {
      final changed = [...index]..[0] ^= 1;
      await File('${metadata.path}/index').writeAsBytes(changed);
    }
    final headObservation = await headHost.inspect(acquiredHead);
    if (scope == 'head-withdrawn') {
      expect(headObservation.observed, false);
      expect(headObservation.reason, 'index_changed');
      expect(headHost.cleanupConfirmed, true);
      expect(headObservation.authorizesMutation, false);
      expect(await Directory('${base.path}/copies').exists(), false);
      return;
    }

    expect(headObservation.observed, true, reason: headObservation.reason);
    expect(headHost.cleanupConfirmed, true);
    expect(headObservation.repositoryAuthenticated, false);
    expect(headObservation.authorizesMutation, false);
    final intent = ImportedLinkedCommitSourceIntent(
      headRequest: acquiredHead,
      headObservation: headObservation,
      commit: ids.$1,
      paths: captured
          ? ['lib/main.dart', 'lib/helper.dart']
          : ['lib/main.dart'],
      readId: 'd' * 32,
    );
    final sourceHost = NativeImportedLinkedCommitSourceHost(
      loadAssets: () async => {
        for (final name in source_fixture.sourceAssets)
          name: File('tools/$name').readAsStringSync(),
      },
    );
    addTearDown(sourceHost.dispose);
    final observed = await sourceHost.inspect(intent);
    expect(observed.observed, true);
    expect(sourceHost.cleanupConfirmed, true);
    final record = ImportedLinkedCommitSourceRecord.capture(intent, observed);
    const manifest =
        'name: owned_fixture\nenvironment:\n  sdk: ^3.0.0\ndependencies:\n  flutter:\n    sdk: flutter\n';
    await File('${root.path}/pubspec.yaml').writeAsString(manifest);
    await Directory('${root.path}/web').create();
    final inspector = ProjectInspector(
      host: NativeProjectMetadataHost(
        loadAsset: () => File('tools/project_metadata.py').readAsString(),
      ),
    );
    addTearDown(inspector.dispose);
    final inspection = await inspector.inspect(root.path, python: python);
    expect(inspection.packageName, 'owned_fixture');
    expect(inspection.dartSdk, '^3.0.0');
    expect(inspection.runners, ['web']);
    expect(await File('${root.path}/pubspec.yaml').readAsString(), manifest);
    final context = linkedContext(source: record, inspection: inspection);
    final initial = {
      ImportedLinkedCommitSourceStore.key(
        root.path,
      ): ImportedLinkedCommitSourceHistory(
        latest: record,
        lastObserved: record,
      ).recordJson,
      InspectedFolderStore.key: jsonEncode([root.path]),
      ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
        const RuntimeSetup(python: python).toJson(),
      ),
    };
    // Persist both complete chains from the original source receipt.
    // Keep deliberate withdrawals on the injectable fixture.
    final durable = scope == 'selected' || scope == 'captured';
    final injected = SavingRecords();
    final databasePath = '${base.path}/chain.db';
    late Database database;
    late SharedPreferences preferences;
    final ConditionalRecordStorage initialRecords;
    if (durable) {
      SharedPreferences.setMockInitialValues({});
      preferences = await SharedPreferences.getInstance();
      database = await databaseFactoryIo.openDatabase(databasePath);
      addTearDown(() => database.close());
      initialRecords = await StudioDatabase.migrate(database, preferences);
      for (final entry in initial.entries) {
        await initialRecords.setString(entry.key, entry.value);
      }
    } else {
      initialRecords = injected..values.addAll(initial);
    }
    final planningStore = ImportedPlanStore(
      initialRecords,
      capturedLinkedCommit: context,
    );
    final planning = ImportedPlanController(
      root.path,
      planningStore,
      inspection: inspection,
    );
    addTearDown(planning.dispose);
    await planning.load();
    expect(planning.error, isNull);
    expect(planning.approved, false);
    await planning.saveDraft('Review linked historical source');
    expect(planning.error, isNull);
    expect(planning.current, true);
    expect(planning.approved, false);
    await planning.decide(true);
    expect(planning.error, isNull);
    expect(planning.approved, true);
    var currentRecords = initialRecords;
    late String failedEdit, failedBaseline;
    const broken = 'void main() { print(missingTitle); }\n';
    for (final repairing in [false, if (liveRepair) true]) {
      final planningRecords = currentRecords;
      final before = repairing ? await nativeRows(database) : initial;
      final observationKey = SavedLinkedDartObservationStore.key(root.path);
      final plan = ImportedPlanStore(
        planningRecords,
        capturedLinkedCommit: context,
      ).load(root.path)!;
      expect(plan.context, context.recordJson);
      expect(plan.approved, true);
      final findingExpected = liveRepair && !repairing;
      // Both edits are fixed fixtures. Never execute or apply generated text.
      final replacement = switch ((captured, findingExpected)) {
        (true, _) => "import 'helper.dart'; void main() { print(answer); }\n",
        (_, true) => broken,
        _ => 'void main() { print(42); }\n',
      };
      final prefix = repairing ? 'repaired-' : '';
      final proposalStore = ImportedLinkedCommitProposalStore(planningRecords);
      final proposalReview = ImportedLinkedCommitProposalController(
        inspection: inspection,
        context: context,
        store: proposalStore,
      );
      addTearDown(proposalReview.dispose);
      await proposalReview.load();
      expect(proposalReview.error, isNull);
      expect(proposalReview.canPreview, true);
      if (!repairing) expect(proposalReview.saved, isNull);
      await proposalReview.preview('lib/main.dart', replacement);
      expect(proposalReview.error, isNull);
      expect(proposalReview.canSave, true);
      final reviewedProposal = proposalReview.proposal!;
      await proposalReview.save(reviewedProposal);
      expect(proposalReview.error, isNull);
      final proposal = proposalReview.saved!;
      expect(
        proposalStore.history(root.path).record!.encode(),
        proposal.encode(),
      );
      expect(proposalReview.canSave, false);
      final destination = await Directory('${base.path}/${prefix}copies')
          .create();

      final copyHost = NativeImportedLinkedCommitCopyHost(
        loadAssets: () async => {
          for (final name in [
            ...source_fixture.sourceAssets,
            'imported_linked_commit_copy.py',
            'prepare_self_candidate.py',
          ])
            name: File('tools/$name').readAsStringSync(),
        },
      );
      addTearDown(copyHost.dispose);
      final copyStore = ImportedLinkedCommitCopyStore(planningRecords);
      final copyAdmission = ImportedLinkedCommitCopyController(
        root: root.path,
        inspection: inspection,
        expectedHistoryDigest: proposal.digest,
        store: copyStore,
        host: copyHost,
        attemptId: () => (repairing ? '1' : 'e') * 32,
      );
      addTearDown(copyAdmission.dispose);
      await copyAdmission.load();
      expect(copyAdmission.error, isNull);
      expect(copyAdmission.canReview, true);
      expect(copyAdmission.canPrepare, false);
      await copyAdmission.review(destination.path);
      expect(copyAdmission.error, isNull);
      expect(copyAdmission.canPrepare, true);
      final request = copyAdmission.draft!;
      await copyAdmission.prepare(request);
      expect(copyAdmission.error, isNull);
      final copied = copyAdmission.reported!;
      expect(copied.status, ImportedLinkedCommitCopyStatus.prepared);
      expect(copyHost.cleanupConfirmed, true);
      final history = copyAdmission.history!;
      expect(
        copyStore.history(root.path).record.recordJson,
        history.recordJson,
      );
      expect(copyAdmission.canPrepare, false);
      expect(history.lastPrepared, isNotNull);
      expect(
        File('${copied.copyPath}/lib/main.dart').readAsBytesSync(),
        sourceBytes,
      );
      final recheckHost = NativeImportedLinkedCommitCopyRecheckHost(
        loadAssets: () async => {
          for (final name in [
            'imported_linked_commit_copy_recheck.py',
            'prepare_self_candidate.py',
          ])
            name: File('tools/$name').readAsStringSync(),
        },
      );
      addTearDown(recheckHost.dispose);
      final recheckAdmission = ImportedLinkedCommitCopyRecheckController(
        root: root.path,
        store: ImportedLinkedCommitCopyRecheckStore(planningRecords),
        host: recheckHost,
        expectedHistoryDigest: history.digest,
        recheckId: () => (repairing ? '3' : 'b') * 32,
      );
      addTearDown(recheckAdmission.dispose);
      await recheckAdmission.load();
      expect(recheckAdmission.error, isNull);
      expect(recheckAdmission.canRecheck, true);
      expect(recheckAdmission.resultCurrent, false);
      final recheckRequest = recheckAdmission.request!;
      final historyRecord = history.recordJson;
      if (withdrawBaseline) {
        await File('${copied.copyPath}/lib/main.dart')
            .writeAsString('const changedAfterCopyReceipt = 1;\n');
      }
      await recheckAdmission.recheck(recheckRequest);
      final rechecked = recheckAdmission.result!;
      expect(recheckAdmission.resultRequest, same(recheckRequest));
      expect(copyStore.history(root.path).record.recordJson, historyRecord);
      if (withdrawBaseline) {
        expect(rechecked.status, ImportedLinkedCommitCopyRecheckStatus.changed);
        expect(recheckHost.cleanupConfirmed, true);
        expect(history.recordJson, historyRecord);
        expect(Directory('${base.path}/${prefix}proposed').existsSync(), false);
        return;
      }
      expect(rechecked.status, ImportedLinkedCommitCopyRecheckStatus.matching);
      expect(recheckAdmission.error, isNull);
      expect(recheckAdmission.resultCurrent, true);
      expect(recheckHost.cleanupConfirmed, true);
      final proposedDestination = await Directory(
        '${base.path}/${prefix}proposed',
      ).create();
      final editHost = NativeImportedLinkedCommitEditHost(
        loadAssets: () async => {
          for (final name in [
            'imported_linked_commit_edit.py',
            'imported_linked_commit_copy_recheck.py',
            'prepare_self_candidate.py',
          ])
            name: File('tools/$name').readAsStringSync(),
        },
      );
      addTearDown(editHost.dispose);
      final editStore = ImportedLinkedCommitEditStore(planningRecords);
      final editAdmission = ImportedLinkedCommitEditController(
        root: root.path,
        inspection: inspection,
        expectedCopyDigest: history.digest,
        store: editStore,
        host: editHost,
        reader: recheckHost,
        attemptId: () => (repairing ? '2' : 'f') * 32,
      );
      addTearDown(editAdmission.dispose);
      await editAdmission.load();
      expect(editAdmission.error, isNull);
      expect(editAdmission.canReview, true);
      expect(editAdmission.canPrepare, false);
      final readReview = editAdmission.readReview!;
      await editAdmission.review(
        proposedDestination.path,
        readAuthorized: true,
        expectedReview: readReview,
      );
      expect(editAdmission.error, isNull);
      expect(editAdmission.canPrepare, true);
      final edit = editAdmission.draft!;
      await editAdmission.prepare(edit);
      expect(editAdmission.error, isNull);
      final edited = editAdmission.reported!;
      expect(edited.status, ImportedLinkedCommitEditStatus.prepared);
      expect(editHost.cleanupConfirmed, true);
      expect(recheckHost.cleanupConfirmed, true);
      final edits = editAdmission.history!;
      expect(
        (await editStore.history(root.path)).record.recordJson,
        edits.recordJson,
      );
      expect(editAdmission.canPrepare, false);
      final comparisonHost = NativeImportedLinkedCommitEditComparisonHost(
        loadAssets: () async => {
          for (final name in [
            'imported_linked_commit_edit_comparison.py',
            'imported_linked_commit_copy_recheck.py',
            'prepare_self_candidate.py',
          ])
            name: File('tools/$name').readAsStringSync(),
        },
      );
      addTearDown(comparisonHost.dispose);
      final comparisonAdmission = ImportedLinkedCommitEditComparisonController(
        root: root.path,
        selectedAttemptId: edit.attemptId,
        expectedEditHistoryDigest: edits.digest,
        store: ImportedLinkedCommitEditComparisonStore(planningRecords),
        host: comparisonHost,
        comparisonId: () => (repairing ? '2' : 'f') * 32,
      );
      addTearDown(comparisonAdmission.dispose);
      await comparisonAdmission.load();
      expect(comparisonAdmission.error, isNull);
      expect(comparisonAdmission.canCompare, true);
      expect(comparisonAdmission.resultCurrent, false);
      final compared = comparisonAdmission.request!;
      expect(
        File('${compared.originalCopy}/lib/main.dart').readAsBytesSync(),
        sourceBytes,
      );
      expect(
        File('${compared.proposedCopy}/lib/main.dart').readAsStringSync(),
        replacement,
      );
      await comparisonAdmission.compare(compared);
      expect(comparisonAdmission.error, isNull);
      expect(comparisonAdmission.resultRequest, same(compared));
      expect(comparisonAdmission.resultCurrent, true);
      expect(comparisonAdmission.canCompare, false);
      final comparisonObserved = comparisonAdmission.result!;
      expect(
        comparisonObserved.status,
        ImportedLinkedCommitEditComparisonStatus.matching,
      );
      expect(comparisonHost.cleanupConfirmed, true);
      if (scope == 'peer-withdrawn') {
        final oldComparison = comparisonObserved.recordJson;
        final oldCopies = history.recordJson, oldEdits = edits.recordJson;
        await File('${compared.proposedCopy}/lib/helper.dart')
            .writeAsString('const answer = 99;\n');
        await comparisonAdmission.load();
        expect(comparisonAdmission.error, isNull);
        expect(comparisonAdmission.resultCurrent, false);
        final changedRequest = comparisonAdmission.request!;
        await comparisonAdmission.compare(changedRequest);
        expect(comparisonAdmission.error, isNull);
        final changed = comparisonAdmission.result!;
        expect(
          changed.status,
          ImportedLinkedCommitEditComparisonStatus.changed,
        );
        expect(comparisonHost.cleanupConfirmed, true);
        expect(comparisonObserved.recordJson, oldComparison);
        expect(history.recordJson, oldCopies);
        expect(edits.recordJson, oldEdits);
        expect(
          () => ImportedLinkedDartSdkReviewRequest.create(
            copyHistory: history,
            editHistory: edits,
            compared: compared,
            observation: changed,
            python: python,
            sdkRoot: f.request.sdkRoot,
            reviewId: 'a' * 32,
          ),
          throwsFormatException,
        );
        return;
      }
      final chain = {
        ...before,
        ImportedPlanStore.key(root.path): jsonEncode(plan.toJson()),
        ImportedLinkedCommitProposalStore.key(root.path): proposal.encode(),
        ImportedLinkedCommitCopyStore.key(root.path): history.recordJson,
        ImportedLinkedCommitEditStore.key(root.path): edits.recordJson,
      };
      Future<void> checkRows(Map<String, String> expected) async {
        final actual = await nativeRows(database);
        expect(actual.keys, unorderedEquals(expected.keys));
        for (final entry in expected.entries) {
          expect(actual[entry.key] == entry.value, isTrue, reason: entry.key);
        }
      }

      Future<StudioDatabase> reopen(Map<String, String> expected) async {
        await checkRows(expected);
        await database.close();
        database = await databaseFactoryIo.openDatabase(databasePath);
        final reopened = await StudioDatabase.migrate(database, preferences);
        await checkRows(expected);
        for (final entry in expected.entries) {
          expect(
            reopened.getString(entry.key) == entry.value,
            isTrue,
            reason: entry.key,
          );
        }
        return reopened;
      }

      if (!Platform.environment.containsKey('ASG_PUBLISHER_SDK') &&
          scope != 'journal-withdrawn') {
        if (durable) await reopen(chain);
        return;
      }
      final records = planningRecords;
      expect(
        records.getString(ImportedLinkedCommitCopyStore.key(root.path)),
        history.recordJson,
      );
      expect(
        records.getString(ImportedLinkedCommitEditStore.key(root.path)),
        edits.recordJson,
      );
      var loads = 0;
      final diagnosticsHost = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () async {
          loads++;
          return {
            for (final name in sdkAssets)
              name: File('tools/$name').readAsStringSync(),
          };
        },
      );
      final controller = ImportedLinkedDartDiagnosticsController(
        compared: compared,
        observation: comparisonObserved,
        store: ImportedLinkedDartDiagnosticsStore(records),
        host: diagnosticsHost,
      );
      addTearDown(() async {
        controller.dispose();
        await controller.cleanupFuture;
      });
      await controller.load();
      expect(loads, 0);
      expect(controller.includeCapturedSupport, false);
      if (scope == 'journal-withdrawn') {
        final key = ImportedLinkedCommitEditStore.key(root.path);
        final editJournal = injected.values.remove(key)!;
        final prepared = await controller.prepareSdkReview(f.request.sdkRoot);
        expect(prepared, isNull);
        expect(loads, 0);
        expect(controller.sdkReviewCurrent, false);
        expect(controller.canDiagnose, false);
        expect(controller.diagnosticRequest, isNull);
        expect(edits.recordJson, editJournal);
        injected.values[key] = editJournal;
        await controller.load();
        expect(records.getString(key), editJournal);
        expect(controller.sdkReviewCurrent, false);
        expect(controller.canDiagnose, false);
        expect(loads, 0);
        return;
      }
      if (captured) {
        expect(controller.canIncludeCapturedSupport, true);
        controller.setIncludeCapturedSupport(true);
      }
      final sdkReview = await controller.prepareSdkReview(
        Platform.environment['ASG_PUBLISHER_SDK']!,
      );
      expect(sdkReview, isNotNull);
      expect(loads, 0);
      await controller.reviewSdk(sdkReview!);
      expect(controller.sdkReviewCurrent, true);
      final diagnostic = controller.diagnosticRequest!;
      if (scope == 'sdk-copy-withdrawn') {
        final copiesBefore = history.recordJson;
        final editsBefore = edits.recordJson;
        await File('${compared.proposedCopy}/lib/main.dart')
            .writeAsString('void main() { print(99); }\n');
        await controller.diagnose(diagnostic);
        expect(controller.result, isNull);
        expect(controller.error, isNotNull);
        expect(controller.canDiagnose, false);
        expect(controller.resultCurrent, false);
        expect(
          records.getString(ImportedLinkedCommitCopyStore.key(root.path)),
          copiesBefore,
        );
        expect(
          records.getString(ImportedLinkedCommitEditStore.key(root.path)),
          editsBefore,
        );
        expect(loads, 2);
        expect(diagnosticsHost.cleanupConfirmed, false);
        expect(controller.cleanupUncertain, true);
        await File('${compared.proposedCopy}/lib/main.dart')
            .writeAsString(replacement);
        await controller.load();
        await controller.diagnose(diagnostic);
        expect(loads, 2);
        expect(controller.cleanupUncertain, true);
        expect(diagnosticsHost.cleanupConfirmed, false);
        expect(controller.canDiagnose, false);
        expect(controller.result, isNull);
        expect(controller.resultCurrent, false);
        expect(
          records.getString(ImportedLinkedCommitCopyStore.key(root.path)),
          copiesBefore,
        );
        expect(
          records.getString(ImportedLinkedCommitEditStore.key(root.path)),
          editsBefore,
        );
        return;
      }
      if (scope == 'sdk-journal-withdrawn') {
        expect(loads, 1);
        final key = ImportedLinkedCommitEditStore.key(root.path);
        final savedJournal = injected.values.remove(key)!;
        await controller.diagnose(diagnostic);
        expect(controller.error, isNotNull);
        expect(loads, 1);
        expect(controller.result, isNull);
        expect(controller.resultCurrent, false);
        expect(controller.sdkReviewCurrent, false);
        expect(controller.canDiagnose, false);
        expect(diagnosticsHost.cleanupConfirmed, true);
        injected.values[key] = savedJournal;
        await controller.load();
        expect(records.getString(key), edits.recordJson);
        expect(controller.sdkReviewCurrent, false);
        expect(controller.canDiagnose, false);
        expect(loads, 1);
        return;
      }

      if (captured) {
        final peer = diagnostic.supportManifest!.files.single;
        expect(peer.path, 'lib/helper.dart');
        expect(
          peer.digest,
          sha256.convert(utf8.encode('const answer = 42;\n')).toString(),
        );
      } else {
        expect(diagnostic.supportManifest, isNull);
      }
      await controller.diagnose(diagnostic);
      expect(controller.error, isNull);
      expect(
        controller.result!.status,
        findingExpected
            ? ImportedLinkedDartDiagnosticsStatus.issues
            : ImportedLinkedDartDiagnosticsStatus.clean,
      );
      expect(controller.resultCurrent, true);
      expect(loads, 2);
      expect(diagnosticsHost.cleanupConfirmed, true);
      expect(controller.result!.authorizesExecution, false);
      expect(controller.canPrepareSave, true);
      final result = controller.result!;
      final declined = await controller.prepareObservationSave();
      expect(
        await controller.saveObservation(declined!, consent: false),
        false,
      );
      expect(await controller.saveObservation(declined, consent: true), false);
      expect(controller.savedObservation?.recordJson, before[observationKey]);
      expect(controller.savedComparisonDiffers, repairing);
      await checkRows(chain);
      final accepted = await controller.prepareObservationSave();
      expect(accepted!.previous?.recordJson, before[observationKey]);
      expect(await controller.saveObservation(accepted, consent: true), true);
      expect(controller.savedComparisonDiffers, false);
      final saved = controller.savedObservation!;
      expect(saved.observation.recordJson, result.recordJson);
      expect(loads, 2);
      controller.dispose();
      await controller.cleanupFuture;
      expect(diagnosticsHost.cleanupConfirmed, true);

      // Reconstruct the comparison solely from persisted evidence.
      final expected = {...chain, observationKey: saved.recordJson};
      final fresh = await reopen(expected);
      final restored = SavedLinkedDartObservationStore(fresh).load(root.path)!;
      final review = restored.request.sdkReviewRequest;
      expect(
        review.comparisonObservation.recordJson,
        comparisonObserved.recordJson,
      );
      expect(restored.request.comparison.requestJson, compared.requestJson);
      expect(restored.request.digest, diagnostic.digest);
      expect(restored.request.selectedPath, 'lib/main.dart');
      expect(
        restored.request.supportManifest?.recordJson,
        diagnostic.supportManifest?.recordJson,
      );
      final reopened = ImportedLinkedDartDiagnosticsController(
        compared: restored.request.comparison,
        observation: review.comparisonObservation,
        store: ImportedLinkedDartDiagnosticsStore(fresh),
        host: NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async {
            loads++;
            throw StateError('History must not dispatch native work.');
          },
        ),
      );
      try {
        await reopened.load();
        expect(reopened.error, isNull);
        expect(reopened.savedObservation!.recordJson, saved.recordJson);
        final historical = reopened.savedObservation!.observation;
        expect(historical.recordJson, result.recordJson);
        expect(historical.authorizesExecution, false);
        expect(historical.authorizesProjectExecution, false);
        expect(historical.authorizesMutation, false);
        expect(historical.authorizesRead, false);
        expect(historical.verifiesProject, false);
        expect(reopened.includeCapturedSupport, false);
        expect(reopened.canIncludeCapturedSupport, captured);
        expect(
          reopened.capturedSupportManifest?.recordJson,
          diagnostic.supportManifest?.recordJson,
        );
        expect(reopened.sdkReviewCurrent, false);
        expect(reopened.canReviewSdk, false);
        expect(reopened.diagnosticRequest, isNull);
        expect(reopened.canDiagnose, false);
        expect(reopened.resultCurrent, false);
        expect(reopened.canPrepareSave, false);
        expect(loads, 2);
        // A restored request is historical even when its bytes still match.
        await reopened.diagnose(restored.request);
        expect(reopened.error, isNotNull);
        expect(reopened.result, isNull);
        expect(reopened.savedObservation!.recordJson, saved.recordJson);
        expect(loads, 2);
        await checkRows(expected);
        expect(
          await File('${root.path}/lib/main.dart').readAsBytes(),
          sourceBytes,
        );
        expect(
          await File('${compared.originalCopy}/lib/main.dart').readAsBytes(),
          sourceBytes,
        );
        expect(
          await File('${compared.proposedCopy}/lib/main.dart').readAsString(),
          replacement,
        );
        if (repairing) {
          expect(historical.diagnostics, isEmpty);
          expect(compared.proposedCopy, isNot(failedEdit));
          expect(compared.originalCopy, isNot(failedBaseline));
          expect(
            await File('$failedEdit/lib/main.dart').readAsString(),
            broken,
          );
          expect(
            await File('$failedBaseline/lib/main.dart').readAsBytes(),
            sourceBytes,
          );
        }
        if (!findingExpected) continue;

        expect(
          historical.diagnostics.any(
            (d) => d.code.toLowerCase() == 'undefined_identifier',
          ),
          true,
        );
        failedEdit = compared.proposedCopy;
        failedBaseline = compared.originalCopy;
        final previous = HttpOverrides.current;
        final ({String answer, String text}) draft;
        try {
          HttpOverrides.global = null;
          await selectLiveModel(fresh);
          final ask = reopened.advisoryForSavedObservation()!;
          try {
            draft = await reviewDiagnosticDraft(
              ask,
              restored,
              question: 'Suggest a one-sentence correction to display 42 instead of missingTitle. Do not execute anything.',
              expectedModel: liveModelId,
            );
          } finally {
            ask.dispose();
          }
        } finally {
          HttpOverrides.global = previous;
        }

        final drafted = await nativeRows(database);
        for (final entry in expected.entries) {
          if (entry.key == ImportedPlanStore.key(root.path)) continue;
          expect(drafted[entry.key] == entry.value, isTrue, reason: entry.key);
        }
        final again = await reopen(drafted);
        expect(
          ImportedAdvisoryStore(again).load(root.path)!.encode(),
          draft.answer,
        );
        await approveDiagnosticDraft(again, restored, draft);
        expect(loads, 2);
        currentRecords = again;
      } finally {
        reopened.dispose();
        await reopened.cleanupFuture;
      }
    }
  }

  test(
    'real local Qwen saved diagnostic draft and approved linked repair reopen clean',
    () => exerciseChain('selected', liveRepair: true),
    skip:
        !Platform.environment.containsKey('ASG_PUBLISHER_SDK') ||
        !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 6)),
  );

  for (final scope in [
    'selected',
    'withdrawn',
    'captured',
    'peer-withdrawn',
    'journal-withdrawn',
    'sdk-journal-withdrawn',
    'sdk-copy-withdrawn',
    'head-withdrawn',
  ]) {
    test(
      'production source receipt original chain scope=$scope',
      () => exerciseChain(scope),
      // SDK review and analysis have separate bounded production deadlines.
      // Let both finish cleanup before the test releases its owned directory.
      timeout: Platform.environment.containsKey('ASG_PUBLISHER_SDK')
          ? const Timeout(Duration(minutes: 3))
          : null,
    );
  }

  test('actual fixture facts match trusted readonly scanner including modes and Git directory ordering', () async {
    final facts = _OwnedCopyFixtureFacts(
      {
        'README.md': utf8.encode('owned fixture\n'),
        'lib.dart': utf8.encode('library root;\n'),
        'lib/main.dart': [
          0xef,
          0xbb,
          0xbf,
          ...utf8.encode('void main() {}\r\n'),
        ],
        'lib/helper.dart': utf8.encode('const answer = 42;\n'),
        'bin/tool': utf8.encode('# fixture bytes; never executed\n'),
      },
      executable: {'bin/tool'},
    );
    final candidate = Directory(
      '${f.pair.original.base.path}/facts/asg-self-candidate-1234abcd/source-${'b' * 40}',
    );
    await facts.materialize(candidate);
    const probe = r'''
import sys,json
from pathlib import Path
sys.path.insert(0,sys.argv[1])
import prepare_self_candidate as candidate
from test_imported_linked_commit_edit_comparison import tree
root=Path(sys.argv[2])
fingerprint,index=candidate.scan_candidate(root)
print(json.dumps(dict(fingerprint=fingerprint,tree=tree(root),files=len(index),
 directories=1+sum(p.is_dir() for p in root.rglob('*')),
 bytes=sum(p.stat().st_size for p in root.rglob('*') if p.is_file()),
 executable=index['bin/tool'][0])))
''';
    final observed = await Process.run(
      '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
      [
        '-I',
        '-S',
        '-B',
        '-c',
        probe,
        Directory('tools').resolveSymbolicLinksSync(),
        candidate.resolveSymbolicLinksSync(),
      ],
    );
    expect(observed.exitCode, 0, reason: observed.stderr.toString());
    final data = jsonDecode(observed.stdout.toString()) as Map<String, dynamic>;
    expect(data['fingerprint'], facts.fingerprint);
    expect(data['tree'], facts.tree);
    expect(data['files'], facts.fileCount);
    expect(data['directories'], facts.directoryCount);
    expect(data['bytes'], facts.byteLength);
    expect(data['executable'], '100755');
  });

  ImportedLinkedDartDiagnosticsRequest nativeDiagnostic({
    String runId = 'b',
    String? sdkRoot,
  }) {
    final compared = f.request.comparison;
    final observed = ImportedLinkedCommitEditComparisonObservation.fromJson(
      jsonEncode(receipt(compared)),
      request: compared,
    );
    final sdkRequest = sdkRoot == null
        ? f.request
        : ImportedLinkedDartSdkReviewRequest.create(
            copyHistory: compared.copyHistory,
            editHistory: compared.editHistory,
            compared: compared,
            observation: observed,
            python: compared.python,
            sdkRoot: sdkRoot,
            reviewId: f.request.reviewId,
          );
    final reviewed = ImportedLinkedDartSdkReviewObservation.fromJson(
      jsonEncode(reviewData(sdkRequest)),
      request: sdkRequest,
    );
    return ImportedLinkedDartDiagnosticsRequest.create(
      copyHistory: compared.copyHistory,
      editHistory: compared.editHistory,
      compared: compared,
      observation: observed,
      python: compared.python,
      sdkReviewRequest: sdkRequest,
      sdkReviewObservation: reviewed,
      runId: runId * 32,
    );
  }

  Future<ImportedLinkedDartDiagnosticsRequest> matchingNativeSupportDiagnostic({
    String? selectedText,
    String? supportText,
    bool includeCapturedSupport = true,
  }) async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    final before = _OwnedCopyFixtureFacts({
      'lib/main.dart': utf8.encode('void main() {}\n'),
      'lib/helper.dart': utf8.encode(supportText ?? 'const answer = 42;\n'),
    });
    final replacement =
        selectedText ??
        "import 'helper.dart';\nvoid main() { print(answer); }\n";
    final after = _OwnedCopyFixtureFacts({
      ...before.contents,
      'lib/main.dart': utf8.encode(replacement),
    });
    final basis = f.request.comparison;
    final seed = supportContext(
      source: basis
          .copyHistory
          .lastPrepared!
          .request
          .saved
          .context
          .sourceRecord
          .request,
    ).sourceRecord;
    final data =
        jsonDecode(seed.observation.recordJson) as Map<String, dynamic>;
    final paths = before.contents.keys.toList()..sort();
    final rows = [
      for (final path in paths)
        {
          'path': path,
          'mode': '100644',
          'git_blob': sha1.convert([
            ...utf8.encode('blob ${before.contents[path]!.length}\u0000'),
            ...before.contents[path]!,
          ]).toString(),
          'byte_length': before.contents[path]!.length,
          'sha256': sha256.convert(before.contents[path]!).toString(),
          'content_base64': base64Encode(before.contents[path]!),
        },
    ];
    data['tree'] = before.tree;
    data['manifest_directories'] = before.directoryCount;
    data['files'] = rows;
    data['manifest'] = [
      for (final row in rows)
        {'path': row['path'], 'mode': row['mode'], 'git_blob': row['git_blob']},
    ];
    rehashManifest(data);
    final source = ImportedLinkedCommitSourceRecord.capture(
      seed.request,
      ImportedLinkedCommitSourceObservation.fromJson(
        jsonEncode(data),
        request: seed.request,
      ),
    );
    final context = linkedContext(
      source: source,
      inspection: planningInspection(root: source.request.roots.root),
    );
    final plan = linkedApprovedPlan(context), at = DateTime.utc(2026, 11, 22);
    final saved = ImportedLinkedCommitProposalRecord.create(
      context: context,
      plan: plan,
      proposal: preview(context, plan: plan, replacement: replacement),
      recordedAt: at,
    );
    final copyRequest = linkedCopyIntent(
      saved: saved,
      destination: basis.originalDestination,
    );
    final copyData = linkedCopyReceiptData(copyRequest)
      ..['fingerprint'] = before.fingerprint
      ..['bytes'] = before.byteLength
      ..['files'] = before.fileCount
      ..['directories'] = before.directoryCount
      ..['object_count'] = 8;
    (copyData['object_acquisition'] as Map)['loose_object_count'] = 8;
    final copyObserved = ImportedLinkedCommitCopyObservation.fromJson(
      jsonEncode(copyData),
      request: copyRequest,
    );
    final copies = ImportedLinkedCommitCopyRecord.empty(saved.root)
        .begin(copyRequest, at)
        .settle(copyRequest, copyObserved, at);
    final read = ImportedLinkedCommitCopyRecheckRequest.create(
      history: copies,
      python: python,
      recheckId: 'b' * 32,
    );
    final readObserved = ImportedLinkedCommitCopyRecheckObservation.fromJson(
      jsonEncode(linkedRecheckReceiptData(read)),
      request: read,
    );
    final Basis editBasis = (
      saved: saved,
      history: copies,
      read: read,
      observed: readObserved,
    );
    final edit = editRequest(
      editBasis,
      destination: basis.proposedDestination,
      python: python,
    );
    final editData = linkedEditReceiptData(edit)
      ..['fingerprint'] = after.fingerprint
      ..['tree'] = after.tree;
    final editObserved = ImportedLinkedCommitEditObservation.fromJson(
      jsonEncode(editData),
      request: edit,
    );
    final edits = ImportedLinkedCommitEditRecord.empty(saved.root)
        .begin(edit, at)
        .settle(edit, editObserved, at);
    final compared = ImportedLinkedCommitEditComparisonRequest.create(
      copyHistory: copies,
      editHistory: edits,
      selectedAttemptId: edit.attemptId,
      python: python,
      comparisonId: 'f' * 32,
    );
    await before.materialize(Directory(compared.originalCopy));
    await after.materialize(Directory(compared.proposedCopy));
    for (final path in [compared.originalCopy, compared.proposedCopy]) {
      final applied = await Process.run('/bin/chmod', [
        '0700',
        Directory(path).parent.path,
      ]);
      if (applied.exitCode != 0) {
        throw StateError('Fixture run privacy was not applied.');
      }
    }
    final observed = ImportedLinkedCommitEditComparisonObservation.fromJson(
      jsonEncode(receipt(compared)),
      request: compared,
    );
    final review = ImportedLinkedDartSdkReviewRequest.create(
      copyHistory: copies,
      editHistory: edits,
      compared: compared,
      observation: observed,
      python: python,
      sdkRoot: f.request.sdkRoot,
      reviewId: 'a' * 32,
    );
    final reviewed = ImportedLinkedDartSdkReviewObservation.fromJson(
      jsonEncode(reviewData(review)),
      request: review,
    );
    return ImportedLinkedDartDiagnosticsRequest.create(
      copyHistory: copies,
      editHistory: edits,
      compared: compared,
      observation: observed,
      python: python,
      sdkReviewRequest: review,
      sdkReviewObservation: reviewed,
      runId: 'b' * 32,
      includeCapturedSupport: includeCapturedSupport,
    );
  }

  ImportedLinkedDartDiagnosticsRequest nativeSupportDiagnostic() {
    final compared = f.request.comparison;
    final support = Fixture(
      python: compared.python,
      capturedSupport: true,
      supportSource: compared
          .copyHistory
          .lastPrepared!
          .request
          .saved
          .context
          .sourceRecord
          .request,
      copyDestination: compared.originalDestination,
      editDestination: compared.proposedDestination,
    );
    final reviewed = support.review(root: f.request.sdkRoot);
    final observation = ImportedLinkedDartSdkReviewObservation.fromJson(
      jsonEncode(reviewData(reviewed)),
      request: reviewed,
    );
    return support.diagnostics(
      reviewed: reviewed,
      observation: observation,
      includeCapturedSupport: true,
    );
  }

  test(
    'actual native publication stat matches existing Python owner and nanosecond observations',
    () async {
      final fixture = _NativeRoleFixture();
      addTearDown(fixture.close);
      final fd = fixture.directory('stat-observation');
      final buffer = _NativeRoleFixture.malloc(144);
      expect(buffer.address, isNot(0));
      try {
        final fstat = _NativeRoleFixture.lib
            .lookupFunction<
              Int32 Function(Int32, Pointer<Void>),
              int Function(int, Pointer<Void>)
            >(Abi.current() == Abi.macosArm64 ? 'fstat' : r'fstat$INODE64');
        expect(fstat(fd, buffer), 0);
        final observed =
            ImportedLinkedDartNativePublicationFrame.statObservationForTesting(
              buffer.cast<Uint8>().asTypedList(144),
            );
        final child = await Process.start(
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
          [
            '-I',
            '-S',
            '-B',
            '-c',
            'import os,json,sys; s=os.lstat(sys.argv[1]); print(json.dumps([s.st_dev,s.st_ino,s.st_mode,s.st_nlink,s.st_size,s.st_mtime_ns,s.st_ctime_ns,s.st_uid,s.st_gid]))',
            '${fixture.root.path}/stat-observation',
          ],
          runInShell: false,
          includeParentEnvironment: false,
          environment: const {
            'PATH': '/usr/bin:/bin',
            'PYTHONDONTWRITEBYTECODE': '1',
          },
        );
        var exited = false;
        final exit = child.exitCode.then((code) {
          exited = true;
          return code;
        });
        Future<String> boundedOutput(Stream<List<int>> stream) async {
          final bytes = BytesBuilder();
          await for (final chunk in stream) {
            if (bytes.length + chunk.length > 1024) {
              throw StateError('ABI fixture output limit.');
            }
            bytes.add(chunk);
          }
          return utf8.decode(bytes.takeBytes());
        }

        try {
          final result = await Future.wait<Object>([
            boundedOutput(child.stdout),
            boundedOutput(child.stderr),
            exit,
          ]).timeout(const Duration(seconds: 5));
          expect(result[2], 0);
          expect(result[1], '');
          expect(observed, jsonDecode(result[0] as String));
        } finally {
          if (!exited) {
            child.kill(
              ProcessSignal.sigkill,
            ); // This fixture's owned child only.
          }
          await exit.timeout(const Duration(seconds: 5));
        }
      } finally {
        _NativeRoleFixture.free(buffer);
      }
    },
    skip:
        !File(
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
        ).existsSync()
        ? 'Owner-existing Python3.12 fixture unavailable; native ABI acceptance pending.'
        : false,
  );

  test('current sealed original handle observes filesystem profile without opening a scanner', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late ImportedLinkedDartOriginalHandoff saved;
    await owned.prepareWithSealedHandoffForTesting(
      request: nativeDiagnostic(),
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        saved = borrow;
        final admitted = borrow.catalogFilesystemAdmittedForTesting;
        if (!admitted) {
          markTestSkipped(
            'Owner local non-union APFS profile unavailable; storage acceptance pending.',
          );
          return;
        }
        expect(admitted, true);
        expect(borrow.authorizesExecution, false);
        expect(owned.transport.listSync().length, 5);
        expect(owned.workspace.listSync(), isEmpty);
        expect(borrow.catalogFilesystemAdmittedForTesting, true);
      },
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(() => saved.catalogFilesystemAdmittedForTesting, throwsStateError);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('independent catalog handle preserves original flags and retires before callback expiry', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late ImportedLinkedDartOriginalHandoff saved;
    await owned.prepareWithSealedHandoffForTesting(
      request: nativeDiagnostic(),
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        saved = borrow;
        if (!borrow.catalogFilesystemAdmittedForTesting) {
          markTestSkipped(
            'Owner local non-union APFS unavailable; storage acceptance pending.',
          );
          return;
        }
        borrow.verifyIndependentCatalogHandleForTesting();
        expect(owned.catalogHandleVerifiedForTesting, true);
        expect(owned.catalogStreamTransferredForTesting, true);
        expect(owned.catalogNamesForTesting, {...sdkAssets, 'request.json'});
        expect(owned.catalogHandleRetiredForTesting, true);
        borrow.verify();
        expect(borrow.authorizesExecution, false);
        expect(
          borrow.verifyIndependentCatalogHandleForTesting,
          throwsStateError,
        );
        expect(owned.transport.listSync().length, 5);
        expect(owned.workspace.listSync(), isEmpty);
      },
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(saved.verifyIndependentCatalogHandleForTesting, throwsStateError);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });
  test('independent catalog handle closes known source after Stop or witness callback error', () async {
    for (final stop in [false, true]) {
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterCatalogWitnessForTesting: () {
          if (stop) {
            owned.stop();
          } else {
            throw StateError('Injected witness callback error');
          }
        },
      );
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.verifyIndependentCatalogHandleForTesting();
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(owned.catalogHandleVerifiedForTesting, false);
      expect(owned.catalogHandleRetiredForTesting, true);
    }
  });

  test(
    'transferred catalog stream closes after Stop or callback error',
    () async {
      for (final stop in [false, true]) {
        late ImportedLinkedDartWorkspaceDirectories owned;
        owned = ImportedLinkedDartWorkspaceDirectories(
          afterCatalogStreamForTesting: () {
            if (stop) {
              owned.stop();
            } else {
              throw StateError('Injected witness callback error');
            }
          },
        );
        await expectLater(
          owned.prepareWithSealedHandoffForTesting(
            request: nativeDiagnostic(),
            nonce: 'a' * 32,
            assets: {for (final name in sdkAssets) name: '# fixed'},
            budgetMilliseconds: 30000,
            handoff: (borrow) async {
              borrow.verifyIndependentCatalogHandleForTesting();
            },
          ),
          throwsStateError,
        );
        final container = owned.transport.parent;
        addTearDown(() {
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        expect(owned.catalogHandleVerifiedForTesting, false);
        expect(owned.catalogHandleRetiredForTesting, true);
        expect(owned.catalogStreamTransferredForTesting, true);
      }
    },
  );

  test('swallowed catalog reentry still invalidates acquisition and retires source', () async {
    late ImportedLinkedDartOriginalHandoff active;
    var refused = false;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      afterCatalogWitnessForTesting: () {
        try {
          active.verifyIndependentCatalogHandleForTesting();
        } on StateError {
          refused = true;
        }
      },
    );
    await expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: nativeDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          active = borrow;
          borrow.verifyIndependentCatalogHandleForTesting();
        },
      ),
      throwsStateError,
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(refused, true);
    expect(owned.catalogHandleVerifiedForTesting, false);
    expect(owned.catalogHandleRetiredForTesting, true);
  });

  test(
    'native catalog record Stop error and swallowed reentry close the stream',
    () async {
      for (final mode in ['stop', 'error', 'reentry']) {
        late ImportedLinkedDartWorkspaceDirectories owned;
        late ImportedLinkedDartOriginalHandoff active;
        var records = 0;
        owned = ImportedLinkedDartWorkspaceDirectories(
          afterCatalogRecordForTesting: () {
            records++;
            if (mode == 'stop') {
              owned.stop();
            } else if (mode == 'error') {
              throw StateError('Injected native record callback error');
            } else {
              try {
                active.verifyIndependentCatalogHandleForTesting();
              } on StateError {
                // Deliberately swallowed; outer observation must still fail.
              }
            }
          },
        );
        await expectLater(
          owned.prepareWithSealedHandoffForTesting(
            request: nativeDiagnostic(),
            nonce: 'a' * 32,
            assets: {for (final name in sdkAssets) name: '# fixed'},
            budgetMilliseconds: 30000,
            handoff: (borrow) async {
              active = borrow;
              borrow.verifyIndependentCatalogHandleForTesting();
            },
          ),
          throwsStateError,
        );
        final container = owned.transport.parent;
        addTearDown(() {
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        expect(records, 1);
        expect(owned.catalogStreamTransferredForTesting, true);
        expect(owned.catalogHandleVerifiedForTesting, false);
        expect(owned.catalogHandleRetiredForTesting, true);
        expect(() => owned.catalogNamesForTesting, throwsStateError);
      }
    },
  );

  test('bulk catalog supplied profile preserves ordered immutable entries', () {
    Uint8List record(String name, int type, {int alignment = 4}) {
      final value = Uint8List(
        ((37 + name.length + alignment - 1) ~/ alignment) * alignment,
      );
      final data = ByteData.sublistView(value);
      data.setUint32(0, value.length, Endian.host);
      data.setUint32(4, 0x80000009, Endian.host);
      data.setInt32(24, 12, Endian.host);
      data.setUint32(28, name.length + 1, Endian.host);
      data.setUint32(32, type, Endian.host);
      value.setAll(36, name.codeUnits);
      return value;
    }

    final bytes = Uint8List.fromList([
      ...record('request.json', 1),
      ...record('.', 2),
      ...List.filled(32, 0),
    ]);
    final entries = ImportedLinkedDartNativeBulkCatalog.decodeForTesting(
      bytes,
      2,
    );
    expect(entries, [('request.json', 1), ('.', 2)]);
    expect(
      ImportedLinkedDartNativeBulkCatalog.decodeForTesting(
        record('abcde', 1, alignment: 8),
        1,
      ),
      [('abcde', 1)],
    );
    expect(() => entries.add(('foreign', 1)), throwsUnsupportedError);
    bytes.fillRange(0, bytes.length, 0);
    expect(entries.first, ('request.json', 1));
    expect(
      ImportedLinkedDartNativeBulkCatalog.decodeForTesting(Uint8List(64), 0),
      isEmpty,
    );
  });

  test(
    'bulk catalog refuses malformed offsets masks counts names and tails',
    () {
      final good = Uint8List(40);
      final d = ByteData.sublistView(good);
      d.setUint32(0, 40, Endian.host);
      d.setUint32(4, 0x80000009, Endian.host);
      d.setInt32(24, 12, Endian.host);
      d.setUint32(28, 2, Endian.host);
      d.setUint32(32, 1, Endian.host);
      good[36] = 97;
      for (final patch in <void Function(ByteData)>[
        (x) => x.setUint32(0, 0, Endian.host),
        (x) => x.setUint32(0, 4096, Endian.host),
        (x) => x.setUint32(0, 39, Endian.host),
        (x) => x.setUint32(4, 0x80000001, Endian.host),
        (x) => x.setUint32(8, 1, Endian.host),
        (x) => x.setInt32(24, -1, Endian.host),
        (x) => x.setInt32(24, 8, Endian.host),
        (x) => x.setInt32(24, 0x7fffffff, Endian.host),
        (x) => x.setUint32(28, 0, Endian.host),
        (x) => x.setUint32(28, 130, Endian.host),
        (x) => x.setUint32(32, 5, Endian.host),
        (x) => x.setUint8(36, 0),
        (x) => x.setUint8(36, 47),
        (x) => x.setUint8(36, 255),
        (x) => x.setUint8(37, 97),
        (x) => x.setUint8(39, 1),
      ]) {
        final changed = Uint8List.fromList(good);
        patch(ByteData.sublistView(changed));
        expect(
          () =>
              ImportedLinkedDartNativeBulkCatalog.decodeForTesting(changed, 1),
          throwsFormatException,
        );
      }
      for (final count in [-1, 0, 2, 9, 1000000]) {
        expect(
          () =>
              ImportedLinkedDartNativeBulkCatalog.decodeForTesting(good, count),
          throwsFormatException,
        );
      }
      expect(
        () => ImportedLinkedDartNativeBulkCatalog.decodeForTesting(
          Uint8List(4097),
          0,
        ),
        throwsFormatException,
      );
      expect(
        () => ImportedLinkedDartNativeBulkCatalog.decodeForTesting(
          Uint8List(35),
          1,
        ),
        throwsFormatException,
      );
      expect(
        () => ImportedLinkedDartNativeBulkCatalog.decodeForTesting(
          Uint8List.fromList([...good, ...good]),
          2,
        ),
        throwsFormatException,
      );
    },
  );

  test('scoped observer launch derives current original parents and consumes original startup time', () async {
    var elapsed = Duration.zero;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      observerClockForTesting: () => elapsed,
    );
    late ImportedLinkedDartOriginalHandoff saved;
    await owned.prepareWithSealedHandoffForTesting(
      request: nativeDiagnostic(),
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        saved = borrow;
        elapsed = const Duration(milliseconds: 4990);
        final launch = borrow.createObserverLaunchForTesting();
        final wire = jsonDecode(launch.contextJson) as Map<String, dynamic>;
        expect(wire['budget_ms'], 10);
        expect((wire['transport'] as List)[2], 0x41c0);
        expect((wire['workspace'] as List)[2], 0x41c0);
        expect(
          (wire['transport'] as List).take(2),
          isNot((wire['workspace'] as List).take(2)),
        );
        expect(launch.authorizesExecution, false);
        expect(launch.establishesOwnership, false);
        expect(borrow.createObserverLaunchForTesting, throwsStateError);
      },
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(saved.createObserverLaunchForTesting, throwsStateError);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('observer startup expiry or clock rollback cannot create or renew scoped launch', () async {
    for (final backwards in [false, true]) {
      var elapsed = const Duration(milliseconds: 100);
      final owned = ImportedLinkedDartWorkspaceDirectories(
        observerClockForTesting: () => elapsed,
      );
      await owned.prepareWithSealedHandoffForTesting(
        request: nativeDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          elapsed = Duration(milliseconds: backwards ? 99 : 5100);
          expect(borrow.createObserverLaunchForTesting, throwsStateError);
          elapsed = const Duration(milliseconds: 101);
          expect(borrow.createObserverLaunchForTesting, throwsStateError);
        },
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await owned.retireTransport();
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
    }
  });

  test('observer startup Stop and swallowed reentry during clock observation cannot publish context', () async {
    for (final stop in [false, true]) {
      late ImportedLinkedDartWorkspaceDirectories owned;
      late ImportedLinkedDartOriginalHandoff active;
      var ticks = 0, refused = false;
      owned = ImportedLinkedDartWorkspaceDirectories(
        observerClockForTesting: () {
          ticks++;
          if (ticks == 2) {
            if (stop) {
              owned.stop();
            } else {
              try {
                active.createObserverLaunchForTesting();
              } on StateError {
                refused = true;
              }
            }
          }
          return Duration.zero;
        },
      );
      final future = owned.prepareWithSealedHandoffForTesting(
        request: nativeDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          active = borrow;
          expect(borrow.createObserverLaunchForTesting, throwsStateError);
          expect(borrow.createObserverLaunchForTesting, throwsStateError);
        },
      );
      if (stop) {
        await expectLater(future, throwsStateError);
      } else {
        await future;
        expect(refused, true);
      }
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(ticks, 2);
      if (!stop) {
        await owned.retireTransport();
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
      }
    }
  });

  test('unused observer borrow expiry refuses before reading the retained startup clock', () async {
    var ticks = 0;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      observerClockForTesting: () {
        ticks++;
        return Duration.zero;
      },
    );
    late ImportedLinkedDartOriginalHandoff saved;
    await owned.prepareWithSealedHandoffForTesting(
      request: nativeDiagnostic(),
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        saved = borrow;
      },
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(saved.createObserverLaunchForTesting, throwsStateError);
    expect(ticks, 1);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('native observer admission rejection settles before physical handoff retirement', () async {
    for (final unawaitedThrow in [false, true]) {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            final future = borrow.runFixedCatalogObserverForTesting();
            if (unawaitedThrow) {
              throw StateError('Callback left owned observer pending');
            }
            await expectLater(future, throwsStateError);
            expect(borrow.runFixedCatalogObserverForTesting, throwsStateError);
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(owned.observerProcessSettledForTesting, true);
      expect(owned.observerNativeEnteredForTesting, false);
    }
  });

  test('original immutable input fence tolerates only root metadata changes without admitting publication', () async {
    for (final corrupt in [false, true]) {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      late ImportedLinkedDartOriginalHandoff saved;
      var transitionChecked = false, corruptionChecked = false;
      var stage = 'initial';
      Object? guardError;
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            saved = borrow;
            try {
              borrow.verifyImmutableInputsForTesting();
            } catch (error) {
              guardError = error;
              rethrow;
            }
            stage = 'marker';
            final marker = File('${owned.transport.path}/sdk-session');
            marker.writeAsStringSync('fixture-only');
            try {
              borrow.verifyImmutableInputsForTesting();
            } catch (error) {
              guardError = error;
              rethrow;
            }
            transitionChecked = true;
            expect(
              borrow.verify,
              throwsStateError,
            ); // Existing sealed catalog/root fence stays strict.
            expect(borrow.authorizesExecution, false);
            if (corrupt) {
              final input = File('${owned.transport.path}/${sdkAssets.first}');
              final original = input.lastModifiedSync();
              input.setLastModifiedSync(
                original.add(const Duration(seconds: 1)),
              );
              expect(borrow.verifyImmutableInputsForTesting, throwsStateError);
              input.setLastModifiedSync(original);
              expect(
                borrow.verifyImmutableInputsForTesting,
                throwsStateError,
              ); // Restoring mtime cannot restore the original ctime.
              corruptionChecked = true;
            }
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(transitionChecked, true, reason: '$stage: $guardError');
      expect(corruptionChecked, corrupt);
      expect(saved.verifyImmutableInputsForTesting, throwsStateError);
    }
  });

  test('original session readback verifies exact PID and closes its independent source without publication admission', () async {
    for (final body in ['12345', '99999', '12345x']) {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      var observed = false;
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            final marker = File('${owned.transport.path}/sdk-session')
              ..writeAsStringSync(body);
            _NativeRoleFixture.changeMode(marker.path, 0x180);
            if (body == '12345') {
              borrow.readSessionForTesting(12345);
              observed = true;
            } else {
              expect(
                () => borrow.readSessionForTesting(12345),
                throwsStateError,
              );
              observed = true;
            }
            expect(owned.sessionReadbackRetiredForTesting, true);
            expect(owned.sessionReadbackVerifiedForTesting, body == '12345');
            expect(() => borrow.readSessionForTesting(12345), throwsStateError);
            expect(borrow.verify, throwsStateError);
            expect(borrow.authorizesExecution, false);
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(observed, true);
    }
  });

  test('session readback Stop or callback error retires the known source without success', () async {
    for (final stop in [false, true]) {
      late ImportedLinkedDartWorkspaceDirectories owned;
      var reached = false;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterSessionWitnessForTesting: () {
          reached = true;
          if (stop) {
            owned.stop();
          } else {
            throw StateError('Injected session witness error');
          }
        },
      );
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            final marker = File('${owned.transport.path}/sdk-session')
              ..writeAsStringSync('12345');
            _NativeRoleFixture.changeMode(marker.path, 0x180);
            borrow.readSessionForTesting(12345);
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(reached, true);
      expect(owned.sessionReadbackRetiredForTesting, true);
      expect(owned.sessionReadbackVerifiedForTesting, false);
    }
  });

  test('session readback lost close acknowledgement blocks retirement without retry or deleting output', () async {
    var closes = 0;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      afterSessionCloseForTesting: () {
        closes++;
        throw StateError('Injected lost close acknowledgement');
      },
    );
    await expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: nativeDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          final marker = File('${owned.transport.path}/sdk-session')
            ..writeAsStringSync('12345');
          _NativeRoleFixture.changeMode(marker.path, 0x180);
          borrow.readSessionForTesting(12345);
        },
      ),
      throwsStateError,
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(closes, 1);
    expect(owned.sessionReadbackVerifiedForTesting, false);
    expect(owned.sessionReadbackRetiredForTesting, false);
    await expectLater(owned.retireTransport(), throwsStateError);
    expect(closes, 1);
    expect(
      File('${owned.transport.path}/sdk-session').readAsStringSync(),
      '12345',
    );
  });

  test('session readback hidden reentry before owner publication at witness and at close remains sticky', () async {
    for (final phase in ['before-owner', 'witness', 'close']) {
      late ImportedLinkedDartWorkspaceDirectories owned;
      late ImportedLinkedDartOriginalHandoff active;
      var ticks = 0, closes = 0, refused = false;
      void reenter() {
        try {
          active.readSessionForTesting(12345);
        } on StateError {
          refused = true;
        }
      }

      owned = ImportedLinkedDartWorkspaceDirectories(
        observerClockForTesting: () {
          ticks++;
          if (phase == 'before-owner' && ticks == 2) reenter();
          return Duration.zero;
        },
        afterSessionWitnessForTesting: () {
          if (phase == 'witness') reenter();
        },
        afterSessionCloseForTesting: () {
          closes++;
          if (phase == 'close') reenter();
        },
      );
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            active = borrow;
            final marker = File('${owned.transport.path}/sdk-session')
              ..writeAsStringSync('12345');
            _NativeRoleFixture.changeMode(marker.path, 0x180);
            expect(() => borrow.readSessionForTesting(12345), throwsStateError);
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(refused, true, reason: phase);
      expect(owned.sessionReadbackVerifiedForTesting, false, reason: phase);
      expect(closes, phase == 'before-owner' ? 0 : 1, reason: phase);
      expect(
        owned.sessionReadbackRetiredForTesting,
        phase != 'before-owner',
        reason: phase,
      );
    }
  });

  test('unused expired session borrow refuses before startup clock or resource owner publication', () async {
    var ticks = 0;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      observerClockForTesting: () {
        ticks++;
        return Duration.zero;
      },
    );
    late ImportedLinkedDartOriginalHandoff saved;
    await owned.prepareWithSealedHandoffForTesting(
      request: nativeDiagnostic(),
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        saved = borrow;
      },
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(() => saved.readSessionForTesting(12345), throwsStateError);
    expect(ticks, 1);
    expect(owned.sessionReadbackRetiredForTesting, false);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('retained session observations reject changed bytes Stop and hidden revalidation reentry', () async {
    for (final mode in ['mutate', 'stop', 'reentry']) {
      late ImportedLinkedDartWorkspaceDirectories owned;
      late ImportedLinkedDartOriginalHandoff active;
      var armed = false,
          clocks = 0,
          closes = 0,
          reentered = false,
          checked = false;
      owned = ImportedLinkedDartWorkspaceDirectories(
        observerClockForTesting: () {
          if (armed) {
            clocks++;
            if (mode == 'stop' && clocks == 2) {
              armed = false;
              owned.stop();
            }
            if (mode == 'reentry' && clocks == 1) {
              armed = false;
              try {
                active.verifySessionReadbackForTesting();
              } on StateError {
                reentered = true;
              }
            }
          }
          return Duration.zero;
        },
        afterSessionCloseForTesting: () {
          closes++;
        },
      );
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            active = borrow;
            final marker = File('${owned.transport.path}/sdk-session')
              ..writeAsStringSync('12345');
            _NativeRoleFixture.changeMode(marker.path, 0x180);
            borrow.readSessionForTesting(12345);
            borrow.verifySessionReadbackForTesting();
            expect(owned.sessionReadbackVerifiedForTesting, true);
            if (mode == 'mutate') {
              marker.writeAsStringSync('99999');
            } else {
              armed = true;
            }
            expect(borrow.verifySessionReadbackForTesting, throwsStateError);
            if (mode == 'mutate') {
              marker.writeAsStringSync('12345');
            }
            expect(borrow.verifySessionReadbackForTesting, throwsStateError);
            checked = true;
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(checked, true, reason: mode);
      expect(closes, 1);
      expect(owned.sessionReadbackRetiredForTesting, true);
      expect(owned.sessionReadbackVerifiedForTesting, false);
      if (mode == 'reentry') expect(reentered, true);
      if (mode == 'stop') expect(clocks, 2);
    }
  });

  test('retained session observations cannot be restored through an expired borrow', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late ImportedLinkedDartOriginalHandoff saved;
    var checked = false;
    await expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: nativeDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          saved = borrow;
          final marker = File('${owned.transport.path}/sdk-session')
            ..writeAsStringSync('12345');
          _NativeRoleFixture.changeMode(marker.path, 0x180);
          borrow.readSessionForTesting(12345);
          borrow.verifySessionReadbackForTesting();
          checked = true;
        },
      ),
      throwsStateError,
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(checked, true);
    expect(saved.verifySessionReadbackForTesting, throwsStateError);
    expect(owned.sessionReadbackVerifiedForTesting, false);
    expect(owned.sessionReadbackRetiredForTesting, true);
  });

  test('original sealed v2 owner runs only fixed metadata producer and independent observer', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    expect(
      File(python).existsSync(),
      true,
      reason: 'Owner-existing Python3.12 fixture prerequisite.',
    );
    final request = nativeSupportDiagnostic();
    File(request.python).deleteSync();
    Link(
      request.python,
    ).createSync(python); // Replace only this test-owned synthetic interpreter.
    final owned = ImportedLinkedDartWorkspaceDirectories();
    var completed = false;
    late ImportedLinkedDartOriginalHandoff expired;
    addTearDown(() {
      if (!completed) {
        return; // Preserve failed native scratch for explicit investigation.
      }
      expect(owned.producerProcessSettledForTesting, true);
      expect(owned.outputObserverProcessSettledForTesting, true);
      final container = owned.transport.parent;
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    await owned.prepareWithSealedHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        expired = borrow;
        borrow.installFixedActions();
        try {
          await borrow.runFixedWorkspaceLifecycleForTesting();
          borrow.verifyPublishedOutputForTesting();
          expect(owned.publishedOutputObservedForTesting, true);
          expect(owned.publishedDirectoryAnchorRetiredForTesting, false);
        } catch (_) {
          stdout.writeln(
            jsonEncode({
              'owned_fixture': owned.transport.path,
              'producer_entered': owned.producerNativeEnteredForTesting,
              'producer_settled': owned.producerProcessSettledForTesting,
              'readback': owned.sessionReadbackVerifiedForTesting,
              'observer_started': owned.outputObserverStartedForTesting,
              'observer_entered': owned.outputObserverNativeEnteredForTesting,
              'observer_settled': owned.outputObserverProcessSettledForTesting,
            }),
          );
          rethrow;
        }
      },
    );
    completed = true;
    expect(expired.authorizesExecution, false);
    expect(expired.runFixedWorkspaceLifecycleForTesting, throwsStateError);
    expect(owned.producerNativeEnteredForTesting, true);
    expect(owned.producerProcessSettledForTesting, true);
    expect(owned.sessionReadbackVerifiedForTesting, true);
    expect(owned.sessionReadbackRetiredForTesting, true);
    expect(owned.publishedDirectoryAnchorRetiredForTesting, true);
    expect(owned.outputObserverStartedForTesting, true);
    expect(owned.outputObserverNativeEnteredForTesting, true);
    expect(owned.outputObserverProcessSettledForTesting, true);
    expect(owned.outputObserverResourcesPreparedForTesting, false);
    expect(owned.transport.listSync().length, 6);
    expect(
      File('${owned.transport.path}/sdk-session').readAsStringSync(),
      matches(RegExp(r'^[0-9]{1,10}$')),
    );
    final published = {
      for (final entry in owned.transport.listSync())
        entry.path: File(entry.path).readAsBytesSync(),
    };
    for (var attempt = 0; attempt < 2; attempt++) {
      await expectLater(
        owned.retireTransport(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'reason',
            'Published output requires scoped retirement; preserve outputs.',
          ),
        ),
      );
      expect({
        for (final entry in owned.transport.listSync())
          entry.path: File(entry.path).readAsBytesSync(),
      }, published);
    }
    expect(owned.workspace.listSync(), isEmpty);
    expect(expired.verifyPublishedOutputForTesting, throwsStateError);
    expect(owned.publishedOutputObservedForTesting, false);
  });

  test('published directory lost close acknowledgement and swallowed reentry preserve outputs without retry', () async {
    for (final mode in ['lost acknowledgement', 'reentry']) {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      final request = nativeSupportDiagnostic();
      File(request.python).deleteSync();
      Link(request.python).createSync(python);
      var closes = 0, reachedOutput = false, completed = false;
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterPublishedAnchorCloseForTesting: () {
          closes++;
          if (mode == 'reentry') {
            expect(
              owned.closePublishedDirectoryAnchorForTesting,
              throwsStateError,
            );
          } else {
            throw StateError('Deliberately lost anchor close acknowledgement');
          }
        },
      );
      addTearDown(() {
        if (!completed) return;
        // Harness-only removal after positive native close and both reapers;
        // module acknowledgement intentionally remains unknown.
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            await borrow.runFixedWorkspaceLifecycleForTesting();
            borrow.verifyPublishedOutputForTesting();
            reachedOutput = true;
          },
        ),
        throwsStateError,
      );
      expect(reachedOutput, true, reason: mode);
      expect(closes, 1);
      expect(owned.publishedDirectoryAnchorRetiredForTesting, false);
      expect(owned.producerProcessSettledForTesting, true);
      expect(owned.outputObserverProcessSettledForTesting, true);
      final before = {
        for (final entry in owned.transport.listSync())
          entry.path: File(entry.path).readAsBytesSync(),
      };
      expect(before.length, 6);
      for (var attempt = 0; attempt < 2; attempt++) {
        expect(owned.closePublishedDirectoryAnchorForTesting, throwsStateError);
        await expectLater(owned.retireTransport(), throwsStateError);
        expect(closes, 1);
        expect(owned.publishedDirectoryAnchorRetiredForTesting, false);
        expect({
          for (final entry in owned.transport.listSync())
            entry.path: File(entry.path).readAsBytesSync(),
        }, before);
      }
      completed = true;
    }
  });

  test(
    'original published handle transfers only to closed-scope metadata checks',
    () async {
      for (final mode in [
        'positive',
        'marker',
        'extra',
        'Stop',
        'close Stop',
        'close failure',
        'premature',
        'replay',
      ]) {
        const python =
            '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
        final request = nativeSupportDiagnostic();
        File(request.python).deleteSync();
        Link(request.python).createSync(python);
        late ImportedLinkedDartWorkspaceDirectories owned;
        owned = ImportedLinkedDartWorkspaceDirectories(
          afterParentCloseForTesting: (_) {
            if (mode == 'close Stop') owned.stop();
            if (mode == 'close failure') {
              throw StateError(
                'Deliberately lost creator close acknowledgement',
              );
            }
          },
        );
        var reachedOutput = false, completed = false;
        late ImportedLinkedDartOriginalHandoff expired;
        addTearDown(() {
          if (!completed) return;
          expect(owned.publishedDirectoryAnchorRetiredForTesting, true);
          final container = owned.transport.parent;
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        final preparation = owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            expired = borrow;
            borrow.installFixedActions();
            await borrow.runFixedWorkspaceLifecycleForTesting();
            borrow.retainPublishedDirectoryForTesting();
            reachedOutput = true;
            if (mode == 'premature') {
              expect(
                owned.verifyRetainedPublishedDirectoryForTesting,
                throwsStateError,
              );
            } else if (mode == 'replay') {
              expect(
                borrow.retainPublishedDirectoryForTesting,
                throwsStateError,
              );
            }
          },
        );
        if (mode == 'premature' ||
            mode == 'replay' ||
            mode == 'close failure') {
          await expectLater(preparation, throwsStateError);
          expect(owned.publishedDirectoryAnchorRetiredForTesting, true);
          expect(
            owned.verifyRetainedPublishedDirectoryForTesting,
            throwsStateError,
          );
        } else if (mode == 'close Stop') {
          await preparation;
          expect(owned.publishedDirectoryAnchorRetiredForTesting, true);
          expect(
            owned.verifyRetainedPublishedDirectoryForTesting,
            throwsStateError,
          );
        } else {
          await preparation;
          expect(owned.publishedDirectoryAnchorRetiredForTesting, false);
          owned.verifyRetainedPublishedDirectoryForTesting();
          expect(expired.retainPublishedDirectoryForTesting, throwsStateError);
          owned.verifyRetainedPublishedDirectoryForTesting();
          if (mode != 'positive') {
            final marker = File('${owned.transport.path}/sdk-session');
            final before = marker.readAsBytesSync();
            final extra = File('${owned.transport.path}/unexpected');
            if (mode == 'marker') {
              marker.writeAsBytesSync(List.filled(before.length, 48));
            } else if (mode == 'extra') {
              extra.writeAsStringSync('extra');
            } else {
              owned.stop();
            }
            expect(
              owned.verifyRetainedPublishedDirectoryForTesting,
              throwsStateError,
            );
            if (mode == 'marker') marker.writeAsBytesSync(before);
            if (mode == 'extra') extra.deleteSync();
            expect(
              owned.verifyRetainedPublishedDirectoryForTesting,
              throwsStateError,
            );
          }
          owned.closePublishedDirectoryAnchorForTesting();
          expect(owned.publishedDirectoryAnchorRetiredForTesting, true);
          owned.closePublishedDirectoryAnchorForTesting(); // Known close is idempotent.
        }
        expect(reachedOutput, true, reason: mode);
        expect(owned.producerProcessSettledForTesting, true);
        expect(owned.outputObserverProcessSettledForTesting, true);
        expect(owned.transport.listSync().length, 6);
        await expectLater(owned.retireTransport(), throwsStateError);
        expect(owned.transport.listSync().length, 6);
        completed = true;
      }
    },
  );

  test('original held directory retires only six witnessed files and preserves uncertain remainder', () async {
    for (final mode in [
      'positive',
      'Stop',
      'lost unlink acknowledgement',
      'extra',
      'reentry',
      'prechange',
      'lost close acknowledgement',
    ]) {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      final request = nativeSupportDiagnostic();
      File(request.python).deleteSync();
      Link(request.python).createSync(python);
      var unlinks = 0, closes = 0, completed = false;
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterPublishedUnlinkForTesting: (_) {
          unlinks++;
          if (unlinks != 1) return;
          if (mode == 'Stop') owned.stop();
          if (mode == 'lost unlink acknowledgement') {
            throw StateError('Lost unlink acknowledgement');
          }
          if (mode == 'extra') {
            File('${owned.transport.path}/unexpected')
                .writeAsStringSync('preserve');
          }
          if (mode == 'reentry') {
            expect(owned.retirePublishedFilesForTesting, throwsStateError);
          }
        },
        afterPublishedAnchorCloseForTesting: () {
          closes++;
          if (mode == 'lost close acknowledgement') {
            throw StateError('Lost retirement close acknowledgement');
          }
        },
      );
      addTearDown(() {
        if (!completed) return; // Preserve unexpected failed scratch.
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          await borrow.runFixedWorkspaceLifecycleForTesting();
          borrow.retainPublishedDirectoryForTesting();
        },
      );
      owned.verifyRetainedPublishedDirectoryForTesting();
      expect(owned.producerProcessSettledForTesting, true);
      expect(owned.outputObserverProcessSettledForTesting, true);
      final originals = {
        for (final entry in owned.transport.listSync())
          entry.path: File(entry.path).readAsBytesSync(),
      };
      expect(originals.length, 6);
      if (mode == 'prechange') {
        File('${owned.transport.path}/unexpected')
            .writeAsStringSync('preserve');
      }
      if (mode == 'positive') {
        owned.retirePublishedFilesForTesting();
        expect(owned.publishedFilesRetiredForTesting, true);
        expect(owned.transport.listSync(), isEmpty);
      } else {
        expect(
          owned.retirePublishedFilesForTesting,
          throwsStateError,
          reason: mode,
        );
        expect(owned.publishedFilesRetiredForTesting, false);
      }
      final remaining = {
        for (final entry in owned.transport.listSync())
          entry.path: File(entry.path).readAsBytesSync(),
      };
      for (final entry in originals.entries) {
        if (remaining.containsKey(entry.key)) {
          expect(remaining[entry.key], entry.value);
        }
      }
      if (mode == 'positive' || mode == 'lost close acknowledgement') {
        expect(unlinks, 6);
        expect(remaining, isEmpty);
      } else if (mode == 'prechange') {
        expect(unlinks, 0);
        expect(remaining.length, 7);
        owned.closePublishedDirectoryAnchorForTesting();
      } else {
        expect(unlinks, 1);
        expect(remaining.length, mode == 'extra' ? 6 : 5);
      }
      expect(closes, 1);
      expect(
        owned.publishedDirectoryAnchorRetiredForTesting,
        mode != 'lost close acknowledgement',
      );
      for (var attempt = 0; attempt < 2; attempt++) {
        expect(owned.retirePublishedFilesForTesting, throwsStateError);
        expect({
          for (final entry in owned.transport.listSync())
            entry.path: File(entry.path).readAsBytesSync(),
        }, remaining);
        expect(closes, 1);
      }
      completed =
          true; // Harness cleanup is separate from lost module acknowledgement.
    }
  });

  test('acknowledged published empty-root cleanup removes only unchanged original parents', () async {
    for (final mode in [
      'positive',
      'transport extra',
      'transport metadata',
      'workspace extra',
      'container extra',
      'Stop',
      'lost close',
    ]) {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      final request = nativeSupportDiagnostic();
      File(request.python).deleteSync();
      Link(request.python).createSync(python);
      var closes = 0, completed = false, forbidEnumeration = false;
      var enumerations = 0;
      final owned = ImportedLinkedDartWorkspaceDirectories(
        beforeContainerEnumerationForTesting: () {
          if (forbidEnumeration) throw StateError('Cleanup must not enumerate');
          enumerations++;
        },
        afterPublishedAnchorCloseForTesting: () {
          closes++;
          if (mode == 'lost close') {
            throw StateError('Lost final close acknowledgement');
          }
        },
      );
      addTearDown(() {
        if (!completed) return;
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          await borrow.runFixedWorkspaceLifecycleForTesting();
          borrow.retainPublishedDirectoryForTesting();
        },
      );
      expect(owned.producerProcessSettledForTesting, true);
      expect(owned.outputObserverProcessSettledForTesting, true);
      if (mode == 'lost close') {
        expect(owned.retirePublishedFilesForTesting, throwsStateError);
        expect(owned.publishedFilesRetiredForTesting, false);
      } else {
        owned.retirePublishedFilesForTesting();
        expect(owned.publishedFilesRetiredForTesting, true);
      }
      expect(owned.transport.listSync(), isEmpty);
      expect(closes, 1);
      expect(
        enumerations,
        greaterThan(0),
      ); // Prove the fault seam was active during preparation.
      final beforeCleanup = enumerations;
      forbidEnumeration = true;
      final container = owned.transport.parent;
      if (mode == 'transport extra' || mode == 'transport metadata') {
        final file = File('${owned.transport.path}/preserve');
        file.writeAsStringSync('preserve');
        if (mode == 'transport metadata') file.deleteSync();
      } else if (mode == 'workspace extra') {
        File('${owned.workspace.path}/preserve').writeAsStringSync('preserve');
      } else if (mode == 'container extra') {
        File('${container.path}/preserve').writeAsStringSync('preserve');
      } else if (mode == 'Stop') {
        owned.stop();
      }
      if (mode == 'positive') {
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
        expect(container.existsSync(), false);
        await owned.recoverEmpty(); // Acknowledged completion is idempotent.
      } else {
        for (var attempt = 0; attempt < 2; attempt++) {
          await expectLater(
            owned.recoverEmpty(),
            throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
          );
          expect(owned.cleanupConfirmed, false);
          expect(container.existsSync(), true);
          expect(owned.transport.existsSync(), true);
          expect(owned.workspace.existsSync(), true);
          expect(closes, 1);
        }
        if (mode == 'transport extra') {
          expect(
            File('${owned.transport.path}/preserve').readAsStringSync(),
            'preserve',
          );
        }
        if (mode == 'workspace extra') {
          expect(
            File('${owned.workspace.path}/preserve').readAsStringSync(),
            'preserve',
          );
        }
        if (mode == 'container extra') {
          expect(
            File('${container.path}/preserve').readAsStringSync(),
            'preserve',
          );
        }
      }
      expect(enumerations, beforeCleanup);
      completed = true;
    }
  });

  test('anchor close callback cannot queue recovery that observes a later retirement', () async {
    for (final loseClose in [false, true]) {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      final request = nativeSupportDiagnostic();
      File(request.python).deleteSync();
      Link(request.python).createSync(python);
      Future<void>? premature;
      var closes = 0, completed = false;
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterPublishedAnchorCloseForTesting: () {
          closes++;
          premature = expectLater(owned.recoverEmpty(), throwsStateError);
          if (loseClose) {
            throw StateError('Deliberately lost outer close acknowledgement');
          }
        },
      );
      addTearDown(() {
        if (!completed) return;
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          await borrow.runFixedWorkspaceLifecycleForTesting();
          borrow.retainPublishedDirectoryForTesting();
        },
      );
      if (loseClose) {
        expect(owned.retirePublishedFilesForTesting, throwsStateError);
      } else {
        owned.retirePublishedFilesForTesting();
      }
      expect(premature, isNotNull);
      await premature!; // Observe the callback's deliberately unawaited action.
      expect(closes, 1);
      expect(owned.producerProcessSettledForTesting, true);
      expect(owned.outputObserverProcessSettledForTesting, true);
      expect(owned.transport.existsSync(), true);
      expect(owned.workspace.existsSync(), true);
      expect(owned.transport.listSync(), isEmpty);
      expect(owned.publishedFilesRetiredForTesting, !loseClose);
      if (loseClose) {
        await expectLater(owned.recoverEmpty(), throwsStateError);
        expect(owned.cleanupConfirmed, false);
      } else {
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
      }
      expect(closes, 1);
      completed = true;
    }
  });

  test('lost original parent removal acknowledgement never adopts restored paths or retries', () async {
    for (final index in [1, 2, 3]) {
      for (final restore in [false, true]) {
        const python =
            '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
        final request = nativeSupportDiagnostic();
        File(request.python).deleteSync();
        Link(request.python).createSync(python);
        var removals = 0, completed = false;
        String? removed;
        final owned = ImportedLinkedDartWorkspaceDirectories(
          afterPublishedParentRemovalForTesting: (name) {
            removals++;
            if (removals != index) return;
            removed = name;
            expect(Directory(name).existsSync(), false);
            if (restore) {
              Directory(name).createSync();
              File('$name/preserve').writeAsStringSync('new fixture bytes');
            }
            throw StateError(
              'Deliberately lost parent removal acknowledgement',
            );
          },
        );
        addTearDown(() {
          if (!completed) return;
          final container = owned.transport.parent;
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        await owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            await borrow.runFixedWorkspaceLifecycleForTesting();
            borrow.retainPublishedDirectoryForTesting();
          },
        );
        owned.retirePublishedFilesForTesting();
        expect(owned.publishedFilesRetiredForTesting, true);
        expect(owned.publishedDirectoryAnchorRetiredForTesting, true);
        expect(owned.producerProcessSettledForTesting, true);
        expect(owned.outputObserverProcessSettledForTesting, true);
        await expectLater(owned.recoverEmpty(), throwsStateError);
        expect(removed, isNotNull);
        final remaining = [
          owned.workspace.existsSync(),
          owned.transport.existsSync(),
          owned.transport.parent.existsSync(),
        ];
        for (var attempt = 0; attempt < 2; attempt++) {
          await expectLater(owned.recoverEmpty(), throwsStateError);
          expect(removals, index);
          expect(owned.cleanupConfirmed, false);
          expect([
            owned.workspace.existsSync(),
            owned.transport.existsSync(),
            owned.transport.parent.existsSync(),
          ], remaining);
          expect(Directory(removed!).existsSync(), restore);
          if (restore) {
            expect(
              File('$removed/preserve').readAsStringSync(),
              'new fixture bytes',
            );
          }
        }
        completed = true; // Harness owns any restored replacement fixture.
      }
    }
  });

  test('original native snapshot precheck binds real app helpers without SDK execution', () async {
    for (final mode in [
      'positive',
      'malformed helper',
      'input mutation',
      'Stop',
    ]) {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      final request = nativeSupportDiagnostic();
      File(request.python).deleteSync();
      Link(request.python).createSync(python);
      final assets = {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      };
      if (mode == 'malformed helper') {
        assets[sdkAssets.first] = 'not valid Python @';
      }
      var mutated = false, stopped = false, completed = false;
      final watch = Stopwatch()..start();
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterSessionWitnessForTesting: () {
          if (mode == 'input mutation') {
            mutated = true;
            File('${owned.transport.path}/request.json')
                .setLastModifiedSync(DateTime.utc(2001));
          }
        },
        observerClockForTesting: () {
          if (mode == 'Stop' &&
              !stopped &&
              owned.outputObserverNativeEnteredForTesting) {
            stopped = true;
            owned.stop();
          }
          return watch.elapsed;
        },
      );
      late ImportedLinkedDartOriginalHandoff expired;
      addTearDown(() {
        if (!completed) return; // Preserve unexpected native failure scratch.
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      final prepared = owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: assets,
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          expired = borrow;
          borrow.installFixedActions();
          await borrow.runFixedSnapshotPrecheckForTesting();
          expect(borrow.authorizesExecution, false);
          borrow.verifyPublishedOutputForTesting();
          borrow.retainPublishedDirectoryForTesting();
        },
      );
      if (mode == 'positive') {
        await prepared;
        expect(owned.publishedOutputObservedForTesting, true);
        expect(owned.transport.listSync().length, 6);
        expect(expired.runFixedSnapshotPrecheckForTesting, throwsStateError);
        owned.verifyRetainedPublishedDirectoryForTesting();
        owned.retirePublishedFilesForTesting();
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
        expect(owned.transport.parent.existsSync(), false);
      } else {
        await expectLater(prepared, throwsStateError);
        expect(owned.publishedOutputObservedForTesting, false);
        expect(owned.transport.existsSync(), true);
        expect(
          owned.transport.listSync().length,
          mode == 'malformed helper' ? 5 : 6,
        );
        if (mode == 'malformed helper') {
          expect(owned.outputObserverStartedForTesting, false);
        }
        if (mode == 'input mutation') expect(mutated, true);
        if (mode == 'Stop') expect(stopped, true);
      }
      expect(owned.producerNativeEnteredForTesting, true);
      expect(owned.producerProcessSettledForTesting, true);
      if (owned.outputObserverStartedForTesting) {
        expect(owned.outputObserverProcessSettledForTesting, true);
      }
      completed = true;
    }
  });

  test('original native ownership purpose reaches only its fixed captured phase and settles refusal', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    final request = nativeSupportDiagnostic();
    File(request.python).deleteSync();
    Link(request.python).createSync(python);
    final assets = {
      for (final name in sdkAssets)
        name: File('tools/$name').readAsStringSync(),
    };
    assets[sdkAssets.first] =
        '${assets[sdkAssets.first]}\n'
        'def _preflight_captured_sdk_owner(*args):\n'
        '    raise ValueError("fixed ownership phase fixture refusal")\n';
    final owned = ImportedLinkedDartWorkspaceDirectories();
    var settled = false;
    addTearDown(() {
      if (!settled) {
        return; // Preserve scratch until the actual child is reaped.
      }
      final container = owned.transport.parent;
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    await expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: assets,
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          await borrow.runFixedOwnershipPrecheckForTesting();
        },
      ),
      throwsStateError,
    );
    expect(owned.producerNativeEnteredForTesting, true);
    expect(owned.producerProcessSettledForTesting, true);
    expect(owned.outputObserverStartedForTesting, false);
    expect(owned.transport.listSync().length, 5);
    expect(File('${owned.transport.path}/sdk-session').existsSync(), false);
    expect(
      owned.cleanupConfirmed,
      false,
    ); // Fixture removal is not ASG cleanup evidence.
    settled = true;
  });

  Future<ImportedLinkedDartDiagnosticsRequest> currentNativeStagingRequest({
    Map<String, List<int>>? signedComponents,
    String? actualSdkRoot,
    String? selectedText,
    String? supportText,
    bool sourceOnly = false,
  }) async {
    var seed = await matchingNativeSupportDiagnostic(
      selectedText: selectedText,
      supportText: supportText,
      includeCapturedSupport: !sourceOnly,
    );
    if (actualSdkRoot != null) {
      final compared = seed.comparison;
      final observed = seed.sdkReviewRequest.comparisonObservation;
      final sdkRequest = ImportedLinkedDartSdkReviewRequest.create(
        copyHistory: compared.copyHistory,
        editHistory: compared.editHistory,
        compared: compared,
        observation: observed,
        python: seed.python,
        sdkRoot: actualSdkRoot,
        reviewId: seed.sdkReviewRequest.reviewId,
      );
      // Placeholder historical labels only. The original native review below
      // MUST freshly acquire this SDK before the staging request is returned.
      seed = ImportedLinkedDartDiagnosticsRequest.create(
        copyHistory: compared.copyHistory,
        editHistory: compared.editHistory,
        compared: compared,
        observation: observed,
        python: seed.python,
        sdkReviewRequest: sdkRequest,
        sdkReviewObservation: ImportedLinkedDartSdkReviewObservation.fromJson(
          jsonEncode(reviewData(sdkRequest)),
          request: sdkRequest,
        ),
        runId: 'd' * 32,
        includeCapturedSupport: !sourceOnly,
      );
    }
    if (signedComponents != null) {
      // Only owned fixture files change; library/version data stays synthetic.
      for (final entry in signedComponents.entries) {
        await File('${seed.sdkReviewRequest.sdkRoot}/${entry.key}')
            .writeAsBytes(entry.value);
      }
    }
    late ImportedLinkedDartSdkReviewObservation reviewed;
    if (sourceOnly) {
      final reviewHost = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () async => {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
      );
      reviewed = await reviewHost.reviewSdk(seed.sdkReviewRequest);
      expect(reviewHost.cleanupConfirmed, true);
      await reviewHost.dispose();
    } else {
      final reviewOwner = ImportedLinkedDartWorkspaceDirectories();
      await reviewOwner.prepareWithSealedHandoffForTesting(
        request: seed,
        nonce: 'c' * 32,
        assets: {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          await expectLater(
            borrow.runFixedStagingAnalyzerInputsForTesting,
            throwsStateError,
          );
          await expectLater(
            borrow.runFixedStagingAnalyzerHandshakeForTesting,
            throwsStateError,
          );
          reviewed = await borrow.runFixedSdkReviewForTesting();
          borrow.retainPublishedDirectoryForTesting();
        },
      );
      reviewOwner.retirePublishedFilesForTesting();
      await reviewOwner.recoverEmpty();
      expect(reviewOwner.cleanupConfirmed, true);
    }
    expect(reviewed.status, ImportedLinkedDartSdkReviewStatus.reviewed);
    final compared = seed.comparison;
    return ImportedLinkedDartDiagnosticsRequest.create(
      copyHistory: compared.copyHistory,
      editHistory: compared.editHistory,
      compared: compared,
      observation: seed.sdkReviewRequest.comparisonObservation,
      python: seed.python,
      sdkReviewRequest: seed.sdkReviewRequest,
      sdkReviewObservation: reviewed,
      runId: 'd' * 32,
      includeCapturedSupport: !sourceOnly,
    );
  }

  test(
    'owner Qwen repaired source passes original fixed SDK diagnostics',
    () async {
      final sdk = Platform.environment['ASG_PUBLISHER_SDK']!;
      final context = await repairSourceEditContext();
      final before = Map.of(context.records.values);
      // Keep all owned input fixtures until every native owner confirms cleanup.
      f.preserveForRecovery = true;
      var nativeClean = true;
      Future<void>? settled;
      Future<void> inspect(
        String text,
        ImportedLinkedDartDiagnosticsStatus expected,
      ) async {
        nativeClean = false;
        final request = await currentNativeStagingRequest(
          actualSdkRoot: sdk,
          selectedText: text,
          sourceOnly: true,
        );
        expect(
          sha256.convert(utf8.encode(request.replacement)).toString(),
          sha256.convert(utf8.encode(text)).toString(),
        );
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async => {
            for (final name in sdkAssets)
              name: File('tools/$name').readAsStringSync(),
          },
        );
        try {
          final result = await host.diagnose(request);
          expect(result.status, expected);
          expect(result.verifiesProject, false);
          expect(result.authorizesExecution, false);
          if (expected == ImportedLinkedDartDiagnosticsStatus.issues) {
            expect(
              result.diagnostics.any(
                (d) =>
                    d.code == 'undefined_identifier' &&
                    d.offset == text.indexOf('READY'),
              ),
              true,
            );
          }
          expect(host.cleanupConfirmed, true);
          if (expected == ImportedLinkedDartDiagnosticsStatus.clean) {
            expect(result.diagnostics, isEmpty);
          }
        } finally {
          await host.dispose();
          nativeClean = host.cleanupConfirmed;
          if (!nativeClean) {
            throw StateError('Retain native diagnostic fixtures for recovery.');
          }
        }
      }

      ApprovedSourceProposer? proposer;
      final previous = HttpOverrides.current;
      try {
        await inspect(
          repairOriginals['lib/main.dart']!,
          ImportedLinkedDartDiagnosticsStatus.issues,
        );
        HttpOverrides.global = null;
        await checkInitialRequestLiveReadiness();
        proposer = ApprovedSourceProposer(context.records);
        final pending = proposer.propose(
          project: repair_project.project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(
            baseUrl: 'http://127.0.0.1:8765/v1',
            model: liveModelId,
          ),
          originals: repairOriginals,
          repairCandidate: context.failed,
          repairSessionBinding: context.binding,
          repairWorkingRecord: context.working,
        );
        settled = pending.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        );
        final evidence = await pending.timeout(const Duration(minutes: 2));
        expect(evidence.modelRequest!.responseModel, liveModelId);
        expect(evidence.proposal.changes, hasLength(1));
        final change = evidence.proposal.changes.single;
        expect(change.path, 'lib/main.dart');
        expect(change.before, repairOriginals[change.path]);
        await inspect(change.after, ImportedLinkedDartDiagnosticsStatus.clean);
        final retained = Map.of(context.records.values)
          ..remove('studio.repairAttempts.v1.${repair_project.project.id}')
          ..remove(
            'studio.selectedRepairRequest.v1.${repair_project.project.id}.1',
          );
        expect(retained, before);
      } finally {
        HttpOverrides.global = previous;
        var proposerClean = false;
        try {
          await proposer?.cancel();
          await settled?.timeout(const Duration(seconds: 10));
          proposerClean = true;
        } finally {
          if (nativeClean && proposerClean) f.preserveForRecovery = false;
        }
      }
    },
    skip:
        !Platform.environment.containsKey('ASG_PUBLISHER_SDK') ||
        !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 5)),
  );

  Map<String, String> suppliedPublisherAssets() {
    final assets = {
      for (final name in sdkAssets)
        name: File('tools/$name').readAsStringSync(),
    };
    // Supplied OS outcome exercises the native purpose/result lifecycle only.
    // Actual signed-component checks remain separately explicit opt-in.
    assets[sdkAssets.first] =
        '${assets[sdkAssets.first]}\n'
        'def _supplied_publisher_component(self,relative,identifier):\n'
        '    expected={"bin/dartaotruntime":"dartaotruntime","bin/snapshots/analysis_server_aot.dart.snapshot":"analysis_server_aot.dart"}\n'
        '    if expected.get(relative)!=identifier:raise ValueError("fixed publisher component")\n'
        'NonexecutingJobWorkspace._review_publisher_component=_supplied_publisher_component\n';
    return assets;
  }

  test('original native supplied publisher purpose consumes result only after retirement', () async {
    final request = await currentNativeStagingRequest();
    final owned = ImportedLinkedDartWorkspaceDirectories();
    final assets = suppliedPublisherAssets();
    late ImportedLinkedDartOriginalHandoff expired;
    await owned.prepareWithSealedStagingHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: assets,
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        expired = borrow;
        borrow.installFixedActions();
        await borrow.runFixedStagingPublisherReviewForTesting();
        expect(owned.stagingPreflightSucceededForTesting, true);
        expect(owned.stagingPreflightSettledForTesting, true);
        expect(owned.stagingParentForTesting.listSync(), isEmpty);
        expect(borrow.authorizesExecution, false);
        await expectLater(
          borrow.runFixedStagingPublisherReviewForTesting,
          throwsStateError,
        );
      },
    );
    expect(owned.stagingOutputRetiredForTesting, true);
    await expectLater(
      expired.runFixedStagingPublisherReviewForTesting,
      throwsStateError,
    );
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('original native publisher signed components verify and retire without SDK execution', () async {
    final root = Platform.environment['ASG_PUBLISHER_SDK']!;
    final components = <String, List<int>>{};
    for (final path in [
      'bin/dartaotruntime',
      'bin/snapshots/analysis_server_aot.dart.snapshot',
    ]) {
      final source = File('$root/$path');
      expect(
        FileSystemEntity.typeSync(source.path, followLinks: false),
        FileSystemEntityType.file,
      );
      expect(source.lengthSync(), inInclusiveRange(1, 64 * 1024 * 1024));
      components[path] = source.readAsBytesSync();
    }
    final request = await currentNativeStagingRequest(
      signedComponents: components,
    );
    final owned = ImportedLinkedDartWorkspaceDirectories();
    await owned.prepareWithSealedStagingHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        await borrow.runFixedStagingPublisherReviewForTesting();
        expect(borrow.authorizesExecution, false);
      },
    );
    expect(owned.stagingPreflightSucceededForTesting, true);
    expect(owned.stagingPreflightSettledForTesting, true);
    expect(owned.stagingOutputRetiredForTesting, true);
    expect(owned.stagingParentForTesting.listSync(), isEmpty);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    for (final entry in components.entries) {
      expect(File('$root/${entry.key}').readAsBytesSync(), entry.value);
    }
  }, skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'));

  test('original native analyzer handshake existing SDK reaches fixed version and clean shutdown', () async {
    final root = Platform.environment['ASG_PUBLISHER_SDK']!;
    final request = await currentNativeStagingRequest(actualSdkRoot: root);
    final owned = ImportedLinkedDartWorkspaceDirectories();
    await owned.prepareWithSealedStagingHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        await borrow.runFixedStagingAnalyzerHandshakeForTesting();
        expect(
          borrow.authorizesExecution,
          false,
        ); // No general execution grant.
      },
    );
    expect(owned.stagingPreflightSucceededForTesting, true);
    expect(owned.stagingPreflightSettledForTesting, true);
    expect(owned.stagingOutputRetiredForTesting, true);
    expect(owned.stagingParentForTesting.listSync(), isEmpty);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  }, skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'));

  test(
    'actual native SDK transport cancellation refusal recovers only original owner after navigation',
    () async {
      final seed = await matchingNativeSupportDiagnostic(
        includeCapturedSupport: false,
      );
      final compared = seed.comparison;
      // The helper consumes global f.request and materializes ONLY this pair's
      // owned copy destinations. Installed SDK metadata is a separate read-only
      // request, and default native scratch is owned exclusively by the host.
      final fixtureBase = f.pair.original.base.path;
      expect(compared.originalDestination, startsWith('$fixtureBase/'));
      expect(compared.proposedDestination, startsWith('$fixtureBase/'));
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final databaseRoot = await Directory.systemTemp.createTemp(
        'asg-native-retained-cleanup-',
      );
      final database = await databaseFactoryIo.openDatabase(
        '${databaseRoot.path}/records.db',
      );
      final records = await StudioDatabase.migrate(database, preferences);
      final initial = {
        ImportedLinkedCommitCopyStore.key(compared.root):
            compared.copyHistory.recordJson,
        ImportedLinkedCommitEditStore.key(compared.root):
            compared.editHistory.recordJson,
        InspectedFolderStore.key: jsonEncode([compared.root]),
        ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
          RuntimeSetup(python: seed.python).toJson(),
        ),
      };
      for (final entry in initial.entries) {
        await records.setString(entry.key, entry.value);
      }
      final before = await nativeRows(database);
      var refuseCancellation = true, starts = 0;
      Process? original;
      String? originalTemp;
      // Only stdout subscription cancellation is refused BEFORE underlyingcancel.
      // This is an adapter fault, not a real OS failure or an analyzer execution.
      final host = NativeImportedLinkedDartDiagnosticsHost(
        deadline: const Duration(seconds: 30),
        loadAssets: () async => {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
        startProcess:
            (
              executable,
              arguments, {
              required workingDirectory,
              required runInShell,
              required includeParentEnvironment,
              required environment,
            }) async {
              expect(executable, seed.python);
              expect(arguments.take(4), ['-I', '-S', '-B', '-c']);
              expect(arguments[4], importedLinkedDartBootstrapEntry);
              expect(arguments, hasLength(8));
              expect(runInShell, false);
              expect(includeParentEnvironment, false);
              expect(environment, isEmpty);
              starts++;
              expect(starts, 1);
              originalTemp = workingDirectory;
              final child = await Process.start(
                executable,
                arguments,
                workingDirectory: workingDirectory,
                runInShell: runInShell,
                includeParentEnvironment: includeParentEnvironment,
                environment: environment,
              );
              original = child;
              return StreamFaultProcess(child, () => refuseCancellation);
            },
      );
      final old = ImportedLinkedDartDiagnosticsController(
        compared: compared,
        observation: seed.sdkReviewRequest.comparisonObservation,
        store: ImportedLinkedDartDiagnosticsStore(records),
        host: host,
      );
      final nextHost = NoNewRecoveryHost();
      final next = ImportedLinkedDartDiagnosticsController(
        compared: compared,
        observation: seed.sdkReviewRequest.comparisonObservation,
        store: ImportedLinkedDartDiagnosticsStore(records),
        host: nextHost,
      );
      try {
        await old.load();
        final scope = await old.prepareSdkReview(
          Platform.environment['ASG_PUBLISHER_SDK']!,
        );
        expect(scope, isNotNull);
        await old.reviewSdk(scope!);
        expect(starts, 1);
        expect(await original!.exitCode, 0);
        expect(
          File('$originalTemp/sdk-session').readAsStringSync(),
          original!.pid.toString(),
        );
        expect(host.cleanupConfirmed, false);
        expect(old.store.readBusy, true);
        expect(old.sdkReviewCurrent, false);
        old.dispose();
        await old.cleanupFuture;
        await next.load();
        expect(next.workerBlocked, true);
        expect(next.canRecoverRetainedCleanup, true);
        await next.recoverRetainedCleanup();
        expect(host.cleanupConfirmed, false);
        expect(next.store.readBusy, true);
        expect(Directory(originalTemp!).existsSync(), true);
        expect(await nativeRows(database), before);
        expect(nextHost.workCalls, 0);
        refuseCancellation = false;
        await next.recoverRetainedCleanup();
        expect(host.cleanupConfirmed, true);
        expect(next.store.readBusy, false);
        expect(Directory(originalTemp!).existsSync(), false);
        expect(nextHost.workCalls, 0);
        expect(starts, 1);
        expect(next.sdkReviewCurrent, false);
        expect(next.canDiagnose, false);
        expect(next.result, isNull);
        expect(next.lastObserved, isNull);
        expect(await nativeRows(database), before);
      } finally {
        // Preserve before ANY await: failed cleanup or database close must not
        // let global teardown remove inputs still held by the original owner.
        f.preserveForRecovery = true;
        // Known original capability only; never reset a lease or recursively
        // remove uncertain native scratch.
        refuseCancellation = false;
        if (!old.isDisposed) {
          old.dispose();
          await old.cleanupFuture;
        }
        if (next.canRecoverRetainedCleanup) await next.recoverRetainedCleanup();
        // Cleanup proof is independent of happy-path assertion success.
        var safelyRetired = host.cleanupConfirmed && !old.store.readBusy;
        if (safelyRetired) {
          next.dispose();
          await next.cleanupFuture;
          safelyRetired = host.cleanupConfirmed && !old.store.readBusy;
        }
        await database.close();
        if (safelyRetired) {
          await databaseRoot.delete(recursive: true);
          f.preserveForRecovery = false;
        }
      }
    },
    skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test('original native selected-file diagnostics existing SDK returns typed retired findings', () async {
    final root = Platform.environment['ASG_PUBLISHER_SDK']!;
    final request = await currentNativeStagingRequest(actualSdkRoot: root);
    final owned = ImportedLinkedDartWorkspaceDirectories();
    await owned.prepareWithSealedStagingHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        expect(
          () => owned.selectedFileDiagnosticsObservationForTesting,
          throwsStateError,
        );
        await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
        expect(
          borrow.authorizesExecution,
          false,
        ); // No general execution grant.
      },
    );
    expect(owned.stagingPreflightSucceededForTesting, true);
    expect(owned.stagingPreflightSettledForTesting, true);
    expect(owned.stagingOutputRetiredForTesting, true);
    expect(owned.stagingParentForTesting.listSync(), isEmpty);
    await owned.retireTransport();
    await owned.recoverEmpty();
    final observation = owned.selectedFileDiagnosticsObservationForTesting;
    expect(observation.completed, true);
    expect(observation.verifiesProject, false);
    expect(observation.authorizesExecution, false);
    expect(owned.cleanupConfirmed, true);
  }, skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'));

  for (final captured in [false, true]) {
    test(
      'production controller native durable journals and cold reopen captured=$captured',
      () async {
        final seed = await currentNativeStagingRequest(
          actualSdkRoot: Platform.environment['ASG_PUBLISHER_SDK']!,
          sourceOnly: !captured,
          selectedText: captured
              ? "import 'helper.dart'; void main() { print(answer); }"
              : 'void main() {}',
        );
        final compared = seed.comparison;
        final initial = {
          ImportedLinkedCommitCopyStore.key(compared.root):
              compared.copyHistory.recordJson,
          ImportedLinkedCommitEditStore.key(compared.root):
              compared.editHistory.recordJson,
          InspectedFolderStore.key: jsonEncode([compared.root]),
          ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
            RuntimeSetup(python: seed.python).toJson(),
          ),
        };
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        final durableRoot = await Directory.systemTemp.createTemp(
          'asg-native-durable-',
        );
        final databasePath = '${durableRoot.path}/records.db';
        var database = await databaseFactoryIo.openDatabase(databasePath);
        addTearDown(() async {
          await database.close();
          await durableRoot.delete(recursive: true);
        });
        var records = await StudioDatabase.migrate(database, preferences);
        for (final entry in initial.entries) {
          await records.setString(entry.key, entry.value);
        }
        var loads = 0;
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async {
            loads++;
            return {
              for (final name in sdkAssets)
                name: File('tools/$name').readAsStringSync(),
            };
          },
        );
        final c = ImportedLinkedDartDiagnosticsController(
          compared: compared,
          observation: seed.sdkReviewRequest.comparisonObservation,
          store: ImportedLinkedDartDiagnosticsStore(records),
          host: host,
        );
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
        });
        await c.load();
        expect(loads, 0);
        expect(c.includeCapturedSupport, false);
        if (captured) c.setIncludeCapturedSupport(true);
        expect(loads, 0);
        final review = await c.prepareSdkReview(seed.sdkReviewRequest.sdkRoot);
        expect(review, isNotNull);
        expect(loads, 0);
        await c.reviewSdk(review!);
        expect(c.sdkReviewCurrent, true);
        expect(loads, 1);
        final request = c.diagnosticRequest!;
        if (captured) {
          expect(
            request.supportManifest!.recordJson,
            seed.supportManifest!.recordJson,
          );
          expect(request.supportManifest!.files.single.path, 'lib/helper.dart');
        } else {
          expect(request.supportManifest, isNull);
        }
        await c.diagnose(request);
        expect(c.result!.status, ImportedLinkedDartDiagnosticsStatus.clean);
        expect(c.resultCurrent, true);
        expect(loads, 2);
        expect(host.cleanupConfirmed, true);
        final retained = c.lastObserved;
        final beforeSave = await nativeRows(database);
        final withdrawnSave = await c.prepareObservationSave();
        expect(withdrawnSave, isNotNull);
        expect(await c.saveObservation(withdrawnSave!, consent: false), false);
        expect(await nativeRows(database), beforeSave);
        final acceptedSave = await c.prepareObservationSave();
        expect(acceptedSave, isNotNull);
        expect(await c.saveObservation(acceptedSave!, consent: true), true);
        final savedRecord = c.savedObservation!.recordJson;
        final nativeObservation = c.result!.recordJson;
        expect(c.savedObservation!.observation.recordJson, nativeObservation);
        expect(c.savedObservation!.observation.requestDigest, request.digest);
        expect(c.savedObservation!.observation.authorizesExecution, false);
        expect(c.savedObservation!.observation.verifiesProject, false);
        expect(await nativeRows(database), {
          ...beforeSave,
          SavedLinkedDartObservationStore.key(compared.root): savedRecord,
        });
        expect(loads, 2);
        await c.diagnose(request);
        expect(loads, 2);
        expect(identical(c.lastObserved, retained), true);
        final nextReview = await c.prepareSdkReview(
          seed.sdkReviewRequest.sdkRoot,
        );
        expect(nextReview, isNotNull);
        await c.reviewSdk(nextReview!);
        expect(c.sdkReviewCurrent, true);
        expect(loads, 3);
        final staleRequest = c.diagnosticRequest!;
        await records.setString(
          InspectedFolderStore.key,
          jsonEncode(<String>[]),
        );
        await c.diagnose(staleRequest);
        expect(loads, 3);
        expect(c.resultCurrent, false);
        expect(identical(c.lastObserved, retained), true);
        expect(c.error, isNotNull);
        c.dispose();
        await c.cleanupFuture;
        expect(host.cleanupConfirmed, true);
        final beforeClose = await nativeRows(database);
        await database.close();
        database = await databaseFactoryIo.openDatabase(databasePath);
        records = await StudioDatabase.migrate(database, preferences);
        expect(await nativeRows(database), beforeClose);
        var reopenedLoads = 0;
        final reopenedHost = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async {
            reopenedLoads++;
            return {
              for (final name in sdkAssets)
                name: File('tools/$name').readAsStringSync(),
            };
          },
        );
        final reopened = ImportedLinkedDartDiagnosticsController(
          compared: compared,
          observation: seed.sdkReviewRequest.comparisonObservation,
          store: ImportedLinkedDartDiagnosticsStore(records),
          host: reopenedHost,
        );
        addTearDown(() async {
          reopened.dispose();
          await reopened.cleanupFuture;
        });
        await reopened.load();
        expect(reopened.savedObservation!.recordJson, savedRecord);
        expect(
          reopened.savedObservation!.observation.recordJson,
          nativeObservation,
        );
        expect(
          reopened.savedObservation!.observation.authorizesExecution,
          false,
        );
        expect(reopened.savedObservation!.observation.verifiesProject, false);
        expect(reopened.sdkReviewCurrent, false);
        expect(reopened.canDiagnose, false);
        expect(reopenedLoads, 0);
        expect(await nativeRows(database), beforeClose);
      },
      skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
    );
    test(
      'production controller refuses changed physical input captured=$captured',
      () async {
        final seed = await currentNativeStagingRequest(
          actualSdkRoot: Platform.environment['ASG_PUBLISHER_SDK']!,
          sourceOnly: !captured,
          selectedText: captured
              ? "import 'helper.dart'; void main() { print(answer); }"
              : 'void main() {}',
        );
        final compared = seed.comparison;
        final records = SavingRecords()
          ..values.addAll({
            ImportedLinkedCommitCopyStore.key(compared.root):
                compared.copyHistory.recordJson,
            ImportedLinkedCommitEditStore.key(compared.root):
                compared.editHistory.recordJson,
            InspectedFolderStore.key: jsonEncode([compared.root]),
            ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
              RuntimeSetup(python: seed.python).toJson(),
            ),
          });
        var loads = 0;
        late ImportedLinkedDartWorkspaceDirectories owner;
        final host = NativeImportedLinkedDartDiagnosticsHost(
          createDiagnosticsWorkspace: () =>
              owner = ImportedLinkedDartWorkspaceDirectories(),
          loadAssets: () async {
            loads++;
            return {
              for (final name in sdkAssets)
                name: File('tools/$name').readAsStringSync(),
            };
          },
        );
        final c = ImportedLinkedDartDiagnosticsController(
          compared: compared,
          observation: seed.sdkReviewRequest.comparisonObservation,
          store: ImportedLinkedDartDiagnosticsStore(records),
          host: host,
        );
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
        });
        await c.load();
        expect(loads, 0);
        expect(c.includeCapturedSupport, false);
        if (captured) c.setIncludeCapturedSupport(true);
        expect(loads, 0);
        final review = await c.prepareSdkReview(seed.sdkReviewRequest.sdkRoot);
        expect(review, isNotNull);
        expect(loads, 0);
        await c.reviewSdk(review!);
        expect(c.sdkReviewCurrent, true);
        expect(loads, 1);
        final request = c.diagnosticRequest!;
        final changed = File(
          '${compared.proposedCopy}/lib/${captured ? 'helper.dart' : 'main.dart'}',
        );
        final original = changed.readAsBytesSync();
        final before = Map.of(records.values);
        try {
          changed.writeAsStringSync('const changedAfterConsent = 99;\n');
          await c.diagnose(request);
          expect(c.lastObserved, isNull);
          expect(c.result?.completed ?? false, false);
          expect(c.savedObservation, isNull);
          expect(records.values, before);
          expect(host.cleanupConfirmed, false);
          expect(c.cleanupUncertain, true);
          expect(c.canDiagnose, false);
          final dispatches = loads;
          await c.diagnose(request);
          expect(loads, dispatches);
        } finally {
          changed.writeAsBytesSync(original);
          await c.recover();
        }
        expect(owner.stagingPreflightEnteredForTesting, true);
        expect(owner.stagingPreflightSettledForTesting, true);
        expect(owner.stagingPreflightSucceededForTesting, false);
        expect(owner.stagingOutputEnteredForTesting, true);
        expect(owner.stagingOutputRetiredForTesting, false);
        await expectLater(owner.recoverEmpty(), throwsStateError);
        expect(host.cleanupConfirmed, false);
        expect(c.cleanupUncertain, true);
        expect(c.sdkReviewCurrent, false);
        expect(c.canDiagnose, false);
      },
      skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
    );
  }

  test(
    'production captured dispatch existing SDK resolves frozen helper',
    () async {
      final request = await currentNativeStagingRequest(
        actualSdkRoot: Platform.environment['ASG_PUBLISHER_SDK']!,
      );
      final host = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () async => {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
      );
      expect(request.supportManifest!.files.single.path, 'lib/helper.dart');
      final result = await host.diagnose(request);
      expect(result.status, ImportedLinkedDartDiagnosticsStatus.clean);
      expect(result.diagnostics, isEmpty);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
    skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
  );

  for (final (mode, text, support, status) in [
    (
      'selected-error',
      'void main() { missing(); }',
      'const answer = 42;',
      ImportedLinkedDartDiagnosticsStatus.issues,
    ),
    (
      'support-error',
      'void main() {}',
      'void broken() { missing(); }',
      ImportedLinkedDartDiagnosticsStatus.clean,
    ),
    (
      'utf16-error',
      "void main() { print('😀'); missing(); }",
      'const answer = 42;',
      ImportedLinkedDartDiagnosticsStatus.issues,
    ),
  ]) {
    test('production captured dispatch existing SDK $mode control', () async {
      final request = await currentNativeStagingRequest(
        actualSdkRoot: Platform.environment['ASG_PUBLISHER_SDK']!,
        selectedText: text,
        supportText: support,
      );
      final host = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () async => {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
      );
      final result = await host.diagnose(request);
      expect(result.status, status);
      if (mode == 'support-error') {
        expect(result.diagnostics, isEmpty);
      } else {
        final row = result.diagnostics.singleWhere(
          (row) => row.code == 'undefined_function',
        );
        expect(row.offset, text.indexOf('missing'));
        expect(row.column, row.offset + 1);
      }
      expect(result.verifiesProject, false);
      expect(result.authorizesExecution, false);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    }, skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'));
  }

  test(
    'production source-only dispatch existing SDK empty completes with cleanup',
    () async {
      final request = await currentNativeStagingRequest(
        actualSdkRoot: Platform.environment['ASG_PUBLISHER_SDK']!,
        sourceOnly: true,
        selectedText: '',
      );
      final host = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () async => {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
      );
      final result = await host.diagnose(request);
      expect(result.status, ImportedLinkedDartDiagnosticsStatus.clean);
      expect(result.diagnostics, isEmpty);
      expect(host.cleanupConfirmed, true);
      await host.dispose();
    },
    skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
  );

  for (final (mode, text, status) in [
    (
      'error',
      'void main() { missing(); }',
      ImportedLinkedDartDiagnosticsStatus.issues,
    ),
    (
      'incomplete',
      "import 'helper.dart'; void main() { print(answer); }",
      ImportedLinkedDartDiagnosticsStatus.incomplete,
    ),
    (
      'utf16',
      "void main() { print('😀'); missing(); }",
      ImportedLinkedDartDiagnosticsStatus.issues,
    ),
  ]) {
    test(
      'production source-only dispatch existing SDK $mode control',
      () async {
        final request = await currentNativeStagingRequest(
          actualSdkRoot: Platform.environment['ASG_PUBLISHER_SDK']!,
          sourceOnly: true,
          selectedText: text,
        );
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async => {
            for (final name in sdkAssets)
              name: File('tools/$name').readAsStringSync(),
          },
        );
        final result = await host.diagnose(request);
        expect(result.status, status);
        if (mode != 'incomplete') {
          final row = result.diagnostics.singleWhere(
            (row) => row.code == 'undefined_function',
          );
          expect(row.offset, text.indexOf('missing'));
          expect(row.column, row.offset + 1);
        }
        expect(host.cleanupConfirmed, true);
        await host.dispose();
      },
      skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
    );
  }

  for (final stop in [false, true]) {
    test(
      '${stop ? "Stop" : "Changed input"} before diagnostics staging releases clean reader',
      () async {
        final entered = Completer<void>(), gate = Completer<void>();
        final reader = copy_check.Host()
          ..action = (r) async {
            entered.complete();
            if (stop) await gate.future;
            return copy_check.observed(r, 'input_changed');
          };
        reader.cancellation = () async {
          gate.complete();
        };
        var owners = 0;
        final host = NativeImportedLinkedDartDiagnosticsHost(
          platformSupported: true,
          createCopyCheck: () => reader,
          loadAssets: () async => {
            for (final name in sdkAssets) name: '# fixed',
          },
          createDiagnosticsWorkspace: () {
            owners++;
            throw StateError('unexpected staging');
          },
        );
        final pending = expectLater(
          host.diagnose(Fixture().diagnostics()),
          throwsStateError,
        );
        await entered.future.timeout(const Duration(seconds: 3));
        if (stop) await host.cancel();
        await pending;
        expect(reader.cancels, stop ? 1 : 0);
        expect(reader.disposals, 1);
        expect(owners, 0);
        expect(host.cleanupConfirmed, true);
        await host.dispose();
      },
    );
  }
  test(
    'unknown reader cleanup before diagnostics staging stays blocked',
    () async {
      final reader = copy_check.Host()..cleanupConfirmed = false;
      var owners = 0;
      final host = NativeImportedLinkedDartDiagnosticsHost(
        platformSupported: true,
        createCopyCheck: () => reader,
        loadAssets: () async => {for (final name in sdkAssets) name: '# fixed'},
        createDiagnosticsWorkspace: () {
          owners++;
          throw StateError('unexpected staging');
        },
      );
      await expectLater(
        host.diagnose(Fixture().diagnostics()),
        throwsStateError,
      );
      expect(reader.calls, 1);
      expect(reader.disposals, 1);
      expect(owners, 0);
      expect(host.cleanupConfirmed, false);
      await expectLater(host.recover(), throwsStateError);
      await expectLater(
        host.diagnose(Fixture().diagnostics()),
        throwsStateError,
      );
      expect(reader.calls, 1);
      await expectLater(host.dispose(), throwsStateError);
    },
  );
  test('unsupported captured diagnostics refuse before assets or original acquisition', () async {
    var loads = 0, owners = 0;
    final host = NativeImportedLinkedDartDiagnosticsHost(
      platformSupported: false,
      loadAssets: () async {
        loads++;
        return {};
      },
      createDiagnosticsWorkspace: () {
        owners++;
        return ImportedLinkedDartWorkspaceDirectories();
      },
    );
    expect(host.analysisSupported, false);
    await expectLater(
      host.diagnose(
        Fixture(capturedSupport: true)
            .diagnostics(includeCapturedSupport: true),
      ),
      throwsStateError,
    );
    expect((loads, owners), (0, 0));
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });

  test('production dispose during pending diagnostics keeps ownership until settlement', () async {
    final assets = Completer<Map<String, String>>();
    final host = NativeImportedLinkedDartDiagnosticsHost(
      loadAssets: () => assets.future,
    );
    final failure = expectLater(
      host.diagnose(Fixture().diagnostics()),
      throwsStateError,
    );
    var disposed = false;
    final disposal = host.dispose().then((_) {
      disposed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(disposed, false);
    expect(host.cleanupConfirmed, false);
    await expectLater(host.diagnose(Fixture().diagnostics()), throwsStateError);
    assets.complete({});
    await failure;
    await disposal;
    expect(host.cleanupConfirmed, true);
  });

  test('production diagnostics Stop during asset load joins before releasing ownership', () async {
    final assets = Completer<Map<String, String>>();
    var owners = 0;
    final host = NativeImportedLinkedDartDiagnosticsHost(
      loadAssets: () => assets.future,
      createDiagnosticsWorkspace: () {
        owners++;
        return ImportedLinkedDartWorkspaceDirectories();
      },
    );
    final pending = host.diagnose(Fixture().diagnostics());
    final failure = expectLater(pending, throwsStateError);
    expect(host.cleanupConfirmed, false);
    var cancelled = false;
    final cancel = host.cancel().then((_) {
      cancelled = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, false);
    assets.complete({});
    await failure;
    await cancel;
    expect(owners, 0);
    expect(host.cleanupConfirmed, true);
    await host.dispose();
  });

  test(
    'production diagnostics unknown owner acquisition remains recovery blocked',
    () async {
      final host = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () async => {
          for (final name in sdkAssets) name: '# fixed\n',
        },
        createDiagnosticsWorkspace: () =>
            throw StateError('Unknown acquisition'),
      );
      await expectLater(
        host.diagnose(Fixture().diagnostics()),
        throwsStateError,
      );
      expect(host.cleanupConfirmed, false);
      await expectLater(host.recover(), throwsStateError);
      await expectLater(host.reviewSdk(Fixture().review()), throwsStateError);
      await expectLater(
        host.diagnose(Fixture().diagnostics()),
        throwsStateError,
      );
      await expectLater(host.dispose(), throwsStateError);
    },
  );

  test('original native source-only diagnostics existing SDK returns typed retired findings', () async {
    final root = Platform.environment['ASG_PUBLISHER_SDK']!;
    final request = await currentNativeStagingRequest(
      actualSdkRoot: root,
      sourceOnly: true,
    );
    final owned = ImportedLinkedDartWorkspaceDirectories();
    await owned.prepareWithSealedSourceOnlyHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        expect(
          () => owned.selectedFileDiagnosticsObservationForTesting,
          throwsStateError,
        );
        await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
        expect(
          borrow.authorizesExecution,
          false,
        ); // No general execution grant.
      },
    );
    expect(owned.stagingPreflightSucceededForTesting, true);
    expect(owned.stagingPreflightSettledForTesting, true);
    expect(owned.stagingOutputRetiredForTesting, true);
    expect(owned.stagingParentForTesting.listSync(), isEmpty);
    await owned.retireTransport();
    await owned.recoverEmpty();
    final observation = owned.selectedFileDiagnosticsObservationForTesting;
    expect(observation.completed, true);
    expect(observation.verifiesProject, false);
    expect(observation.authorizesExecution, false);
    expect(owned.cleanupConfirmed, true);
  }, skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'));

  test(
    'original native source-only diagnostics existing SDK empty control',
    () async {
      final root = Platform.environment['ASG_PUBLISHER_SDK']!;
      final request = await currentNativeStagingRequest(
        actualSdkRoot: root,
        sourceOnly: true,
        selectedText: '',
      );
      final owned = ImportedLinkedDartWorkspaceDirectories();
      await owned.prepareWithSealedSourceOnlyHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          expect(
            () => owned.selectedFileDiagnosticsObservationForTesting,
            throwsStateError,
          );
          await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
          expect(
            borrow.authorizesExecution,
            false,
          ); // No general execution grant.
        },
      );
      expect(owned.stagingPreflightSucceededForTesting, true);
      expect(owned.stagingPreflightSettledForTesting, true);
      expect(owned.stagingOutputRetiredForTesting, true);
      expect(owned.stagingParentForTesting.listSync(), isEmpty);
      await owned.retireTransport();
      await owned.recoverEmpty();
      final observation = owned.selectedFileDiagnosticsObservationForTesting;
      expect(observation.completed, true);
      expect(observation.status, ImportedLinkedDartDiagnosticsStatus.clean);
      expect(observation.diagnostics, isEmpty);
      expect(observation.verifiesProject, false);
      expect(observation.authorizesExecution, false);
      expect(owned.cleanupConfirmed, true);
    },
    skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
  );

  test('original native source-only diagnostics existing SDK selected-error control', () async {
    final root = Platform.environment['ASG_PUBLISHER_SDK']!;
    final request = await currentNativeStagingRequest(
      actualSdkRoot: root,
      sourceOnly: true,
      selectedText: 'void main() { missing(); }',
    );
    final owned = ImportedLinkedDartWorkspaceDirectories();
    await owned.prepareWithSealedSourceOnlyHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        expect(
          () => owned.selectedFileDiagnosticsObservationForTesting,
          throwsStateError,
        );
        await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
        expect(
          borrow.authorizesExecution,
          false,
        ); // No general execution grant.
      },
    );
    expect(owned.stagingPreflightSucceededForTesting, true);
    expect(owned.stagingPreflightSettledForTesting, true);
    expect(owned.stagingOutputRetiredForTesting, true);
    expect(owned.stagingParentForTesting.listSync(), isEmpty);
    await owned.retireTransport();
    await owned.recoverEmpty();
    final observation = owned.selectedFileDiagnosticsObservationForTesting;
    expect(observation.completed, true);
    expect(observation.status, ImportedLinkedDartDiagnosticsStatus.issues);
    final row = observation.diagnostics.singleWhere(
      (row) => row.code == 'undefined_function',
    );
    expect(row.offset, request.replacement.indexOf('missing'));
    expect(row.column, row.offset + 1);
    expect(observation.verifiesProject, false);
    expect(observation.authorizesExecution, false);
    expect(owned.cleanupConfirmed, true);
  }, skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'));

  test('original native source-only diagnostics existing SDK missing-import control', () async {
    final root = Platform.environment['ASG_PUBLISHER_SDK']!;
    final request = await currentNativeStagingRequest(
      actualSdkRoot: root,
      sourceOnly: true,
      selectedText: "import 'helper.dart'; void main() { print(answer); }",
    );
    final owned = ImportedLinkedDartWorkspaceDirectories();
    await owned.prepareWithSealedSourceOnlyHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        expect(
          () => owned.selectedFileDiagnosticsObservationForTesting,
          throwsStateError,
        );
        await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
        expect(
          borrow.authorizesExecution,
          false,
        ); // No general execution grant.
      },
    );
    expect(owned.stagingPreflightSucceededForTesting, true);
    expect(owned.stagingPreflightSettledForTesting, true);
    expect(owned.stagingOutputRetiredForTesting, true);
    expect(owned.stagingParentForTesting.listSync(), isEmpty);
    await owned.retireTransport();
    await owned.recoverEmpty();
    final observation = owned.selectedFileDiagnosticsObservationForTesting;
    expect(observation.completed, true);
    expect(observation.status, ImportedLinkedDartDiagnosticsStatus.incomplete);
    expect(
      observation.diagnostics.map((row) => row.code),
      contains('uri_does_not_exist'),
    );
    expect(observation.verifiesProject, false);
    expect(observation.authorizesExecution, false);
    expect(owned.cleanupConfirmed, true);
  }, skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'));

  test(
    'original native source-only diagnostics existing SDK utf16-error control',
    () async {
      final root = Platform.environment['ASG_PUBLISHER_SDK']!;
      final request = await currentNativeStagingRequest(
        actualSdkRoot: root,
        sourceOnly: true,
        selectedText: "void main() { print('😀'); missing(); }",
      );
      final owned = ImportedLinkedDartWorkspaceDirectories();
      await owned.prepareWithSealedSourceOnlyHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          expect(
            () => owned.selectedFileDiagnosticsObservationForTesting,
            throwsStateError,
          );
          await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
          expect(
            borrow.authorizesExecution,
            false,
          ); // No general execution grant.
        },
      );
      expect(owned.stagingPreflightSucceededForTesting, true);
      expect(owned.stagingPreflightSettledForTesting, true);
      expect(owned.stagingOutputRetiredForTesting, true);
      expect(owned.stagingParentForTesting.listSync(), isEmpty);
      await owned.retireTransport();
      await owned.recoverEmpty();
      final observation = owned.selectedFileDiagnosticsObservationForTesting;
      expect(observation.completed, true);
      expect(observation.status, ImportedLinkedDartDiagnosticsStatus.issues);
      final row = observation.diagnostics.singleWhere(
        (row) => row.code == 'undefined_function',
      );
      expect(row.offset, request.replacement.indexOf('missing'));
      expect(row.column, row.offset + 1);
      expect(observation.verifiesProject, false);
      expect(observation.authorizesExecution, false);
      expect(owned.cleanupConfirmed, true);
    },
    skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
  );

  for (final mode in ['selected-error', 'support-error', 'utf16-error']) {
    test(
      'original native selected-file diagnostics existing SDK $mode control',
      () async {
        final root = Platform.environment['ASG_PUBLISHER_SDK']!;
        final text = mode == 'utf16-error'
            ? 'void main() { print("😀"); missingName(); }'
            : mode == 'selected-error'
            ? 'void main() { missingName(); }'
            : 'void main() {}';
        final request = await currentNativeStagingRequest(
          actualSdkRoot: root,
          selectedText: text,
          supportText: mode == 'support-error' ? 'const answer = ;' : null,
        );
        final owned = ImportedLinkedDartWorkspaceDirectories();
        await owned.prepareWithSealedStagingHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {
            for (final name in sdkAssets)
              name: File('tools/$name').readAsStringSync(),
          },
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
            expect(
              () => owned.selectedFileDiagnosticsObservationForTesting,
              throwsStateError,
            );
          },
        );
        final observation = owned.selectedFileDiagnosticsObservationForTesting;
        expect(observation.completed, true);
        expect(observation.verifiesProject, false);
        expect(observation.authorizesExecution, false);
        if (mode == 'support-error') {
          expect(observation.diagnostics, isEmpty);
        } else {
          final row = observation.diagnostics.single;
          expect(row.code, 'undefined_function');
          final offset = text.indexOf(
            'missingName',
          ); // Dart indexes are UTF-16.
          expect(row.offset, offset);
          expect(row.column, offset + 1);
        }
        expect(owned.stagingOutputRetiredForTesting, true);
        await owned.retireTransport();
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
      },
      skip: !Platform.environment.containsKey('ASG_PUBLISHER_SDK'),
    );
  }

  Map<String, String> suppliedHandshakeAssets() {
    final assets = suppliedPublisherAssets();
    assets[sdkAssets.first] =
        '${assets[sdkAssets.first]}\n'
        'def _supplied_analyzer_handshake(self):\n'
        '    if not self._analyzer_inputs:raise ValueError("fixed inputs required")\n'
        '    self.fence()\n'
        '    return dict(publisher_checked=True,components=2,protocol_version="1.40.1",shutdown_completed=True)\n'
        'NonexecutingJobWorkspace.analyzer_handshake=_supplied_analyzer_handshake\n';
    return assets;
  }

  Map<String, String> suppliedSelectedFileAssets() {
    final assets = suppliedPublisherAssets();
    assets[sdkAssets.first] =
        '${assets[sdkAssets.first]}\n'
        'def _supplied_selected_file(self):\n'
        ' if not self._analyzer_inputs: raise self.reader.Refusal("invalid_output")\n'
        ' self.fence()\n'
        ' return dict(publisher_checked=True,components=2,protocol_version="1.40.1",shutdown_completed=True,selected_file_only=True,findings=[])\n'
        'NonexecutingJobWorkspace.selected_file_diagnostics=_supplied_selected_file\n';
    return assets;
  }

  test('original native analyzer handshake cannot restart the sealed operation deadline', () async {
    final request = await currentNativeStagingRequest();
    var elapsed = Duration.zero;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      observerClockForTesting: () => elapsed,
    );
    await expectLater(
      owned.prepareWithSealedStagingHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: suppliedHandshakeAssets(),
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          elapsed = const Duration(milliseconds: 30001);
          await borrow.runFixedStagingAnalyzerHandshakeForTesting();
        },
      ),
      throwsStateError,
    );
    expect(owned.stagingPreflightEnteredForTesting, false);
    expect(owned.stagingPreflightSucceededForTesting, false);
    expect(owned.stagingParentForTesting.listSync(), isEmpty);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  for (final boundary in ['output', 'result']) {
    test(
      'production diagnostics Stop at $boundary retains uncertain original cleanup',
      () async {
        final request = await currentNativeStagingRequest(sourceOnly: true);
        late ImportedLinkedDartWorkspaceDirectories owner;
        owner = ImportedLinkedDartWorkspaceDirectories(
          afterStagingOutputForTesting: boundary == 'output'
              ? () => owner.stop()
              : null,
          afterStagingResultForTesting: boundary == 'result'
              ? () => owner.stop()
              : null,
        );
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async => suppliedSelectedFileAssets(),
          createDiagnosticsWorkspace: () => owner,
        );
        await expectLater(host.diagnose(request), throwsStateError);
        expect(host.cleanupConfirmed, false);
        expect(owner.stagingPreflightSettledForTesting, true);
        expect(owner.stagingOutputRetiredForTesting, false);
        await expectLater(host.recover(), throwsStateError);
        await expectLater(host.dispose(), throwsStateError);
      },
    );
  }

  for (final boundary in ['output', 'result']) {
    test(
      'production captured diagnostics Stop at $boundary retains uncertain original cleanup',
      () async {
        final request = await currentNativeStagingRequest();
        late ImportedLinkedDartWorkspaceDirectories owner;
        owner = ImportedLinkedDartWorkspaceDirectories(
          afterStagingOutputForTesting: boundary == 'output'
              ? () => owner.stop()
              : null,
          afterStagingResultForTesting: boundary == 'result'
              ? () => owner.stop()
              : null,
        );
        final host = NativeImportedLinkedDartDiagnosticsHost(
          loadAssets: () async => suppliedSelectedFileAssets(),
          createDiagnosticsWorkspace: () => owner,
        );
        await expectLater(host.diagnose(request), throwsStateError);
        expect(host.cleanupConfirmed, false);
        expect(owner.stagingPreflightSettledForTesting, true);
        expect(owner.stagingOutputRetiredForTesting, false);
        await expectLater(host.recover(), throwsStateError);
        await expectLater(host.dispose(), throwsStateError);
      },
    );
  }

  for (final mode in [
    'staging',
    'analyzer inputs',
    'publisher review',
    'analyzer handshake',
    'selected-file diagnostics',
    'source-only diagnostics',
  ]) {
    final sourceOnly = mode == 'source-only diagnostics';
    final selectedFile = mode == 'selected-file diagnostics' || sourceOnly;
    final analyzerInputs = mode == 'analyzer inputs';
    final publisherReview = mode == 'publisher review';
    final analyzerHandshake = mode == 'analyzer handshake';
    Future<void> runStaging(ImportedLinkedDartOriginalHandoff borrow) =>
        selectedFile
        ? borrow.runFixedStagingSelectedFileDiagnosticsForTesting()
        : analyzerHandshake
        ? borrow.runFixedStagingAnalyzerHandshakeForTesting()
        : publisherReview
        ? borrow.runFixedStagingPublisherReviewForTesting()
        : analyzerInputs
        ? borrow.runFixedStagingAnalyzerInputsForTesting()
        : borrow.runFixedStagingPrepareForTesting();
    test(
      'original native $mode prepares and retires only its original ${sourceOnly ? 'selected-only' : 'support'} workspace',
      () async {
        final request = await currentNativeStagingRequest(
          sourceOnly: sourceOnly,
        );
        final owned = ImportedLinkedDartWorkspaceDirectories();
        late ImportedLinkedDartOriginalHandoff expired;
        await (sourceOnly
            ? owned.prepareWithSealedSourceOnlyHandoffForTesting
            : owned.prepareWithSealedStagingHandoffForTesting)(
          request: request,
          nonce: 'a' * 32,
          assets: selectedFile
              ? suppliedSelectedFileAssets()
              : analyzerHandshake
              ? suppliedHandshakeAssets()
              : publisherReview
              ? suppliedPublisherAssets()
              : {
                  for (final name in sdkAssets)
                    name: File('tools/$name').readAsStringSync(),
                },
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            expired = borrow;
            borrow.installFixedActions();
            await runStaging(borrow);
            expect(owned.stagingPreflightEnteredForTesting, true);
            expect(owned.stagingPreflightSettledForTesting, true);
            expect(owned.stagingPreflightSucceededForTesting, true);
            expect(owned.stagingParentForTesting.listSync(), isEmpty);
            expect(borrow.authorizesExecution, false);
            await expectLater(owned.retireTransport, throwsStateError);
            expect(owned.transport.listSync().length, 5);
            await expectLater(() => runStaging(borrow), throwsStateError);
          },
        );
        if (selectedFile) {
          expect(
            owned.selectedFileDiagnosticsObservationForTesting.completed,
            true,
          );
          expect(
            owned.selectedFileDiagnosticsObservationForTesting.diagnostics,
            isEmpty,
          );
        }
        await expectLater(() => runStaging(expired), throwsStateError);
        expect(owned.transport.listSync().length, 5);
        await owned.retireTransport();
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
        expect(owned.transport.parent.existsSync(), false);
      },
    );

    test(
      'original native $mode joins a forgotten await before confirming retirement',
      () async {
        final request = await currentNativeStagingRequest(
          sourceOnly: sourceOnly,
        );
        final owned = ImportedLinkedDartWorkspaceDirectories();
        Future<void>? running;
        await (sourceOnly
            ? owned.prepareWithSealedSourceOnlyHandoffForTesting
            : owned.prepareWithSealedStagingHandoffForTesting)(
          request: request,
          nonce: 'a' * 32,
          assets: selectedFile
              ? suppliedSelectedFileAssets()
              : analyzerHandshake
              ? suppliedHandshakeAssets()
              : publisherReview
              ? suppliedPublisherAssets()
              : {
                  for (final name in sdkAssets)
                    name: File('tools/$name').readAsStringSync(),
                },
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            running = runStaging(borrow);
          },
        );
        await running;
        expect(owned.stagingOutputEnteredForTesting, true);
        expect(owned.stagingOutputRetiredForTesting, true);
        expect(owned.stagingPreflightSettledForTesting, true);
        await owned.retireTransport();
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
      },
    );

    for (final boundary in ['output', 'result', 'settled']) {
      test(
        'original native $mode Stop at $boundary preserves inputs and refuses retirement',
        () async {
          final request = await currentNativeStagingRequest(
            sourceOnly: sourceOnly,
          );
          late ImportedLinkedDartWorkspaceDirectories owned;
          var stopped = false, confirmed = false;
          void stop() {
            stopped = true;
            owned.stop();
          }

          owned = ImportedLinkedDartWorkspaceDirectories(
            afterStagingOutputForTesting: boundary == 'output' ? stop : null,
            afterStagingResultForTesting: boundary == 'result' ? stop : null,
            beforeContainerEnumerationForTesting: boundary == 'settled'
                ? () {
                    if (owned.stagingOutputEnteredForTesting &&
                        !owned.stagingOutputRetiredForTesting &&
                        owned.stagingPreflightSucceededForTesting &&
                        owned.stagingPreflightSettledForTesting) {
                      stop();
                    }
                  }
                : null,
          );
          addTearDown(() {
            if (confirmed && owned.transport.parent.existsSync()) {
              owned.transport.parent.deleteSync(
                recursive: true,
              ); // Disposable owned fixture only.
            }
          });
          await expectLater(
            (sourceOnly
                ? owned.prepareWithSealedSourceOnlyHandoffForTesting
                : owned.prepareWithSealedStagingHandoffForTesting)(
              request: request,
              nonce: 'a' * 32,
              assets: selectedFile
                  ? suppliedSelectedFileAssets()
                  : analyzerHandshake
                  ? suppliedHandshakeAssets()
                  : publisherReview
                  ? suppliedPublisherAssets()
                  : {
                      for (final name in sdkAssets)
                        name: File('tools/$name').readAsStringSync(),
                    },
              budgetMilliseconds: 30000,
              handoff: (borrow) async {
                borrow.installFixedActions();
                await runStaging(borrow);
                if (boundary != 'settled') {
                  fail('Stopped staging returned success.');
                }
                // Parent confirmation runs only after this handoff returns.
                expect(stopped, isFalse);
                expect(owned.stagingPreflightSettledForTesting, isTrue);
                expect(owned.stagingPreflightSucceededForTesting, isTrue);
                expect(owned.stagingOutputRetiredForTesting, isFalse);
              },
            ),
            throwsStateError,
          );
          expect(stopped, true);
          expect(owned.stagingOutputEnteredForTesting, true);
          expect(owned.stagingOutputRetiredForTesting, false);
          expect(owned.stagingPreflightSettledForTesting, true);
          expect(owned.stagingPreflightSucceededForTesting, false);
          expect(owned.transport.listSync().length, 5);
          expect(owned.stagingParentForTesting.listSync(), isEmpty);
          await expectLater(owned.retireTransport, throwsA(anything));
          expect(owned.transport.listSync().length, 5);
          confirmed = true;
        },
      );
    }

    test(
      'original native $mode independently refuses a foreign entry after child result',
      () async {
        final request = await currentNativeStagingRequest(
          sourceOnly: sourceOnly,
        );
        late ImportedLinkedDartWorkspaceDirectories owned;
        var confirmed = false;
        owned = ImportedLinkedDartWorkspaceDirectories(
          afterStagingResultForTesting: () {
            File('${owned.stagingParentForTesting.path}/foreign')
                .writeAsStringSync('preserve');
          },
        );
        addTearDown(() {
          if (confirmed && owned.transport.parent.existsSync()) {
            owned.transport.parent.deleteSync(
              recursive: true,
            ); // Disposable owned fixture only.
          }
        });
        await expectLater(
          (sourceOnly
              ? owned.prepareWithSealedSourceOnlyHandoffForTesting
              : owned.prepareWithSealedStagingHandoffForTesting)(
            request: request,
            nonce: 'a' * 32,
            assets: selectedFile
                ? suppliedSelectedFileAssets()
                : analyzerHandshake
                ? suppliedHandshakeAssets()
                : publisherReview
                ? suppliedPublisherAssets()
                : {
                    for (final name in sdkAssets)
                      name: File('tools/$name').readAsStringSync(),
                  },
            budgetMilliseconds: 30000,
            handoff: (borrow) async {
              borrow.installFixedActions();
              await runStaging(borrow);
            },
          ),
          throwsStateError,
        );
        expect(owned.stagingOutputEnteredForTesting, true);
        expect(owned.stagingOutputRetiredForTesting, false);
        expect(owned.stagingPreflightSettledForTesting, true);
        expect(
          File('${owned.stagingParentForTesting.path}/foreign')
              .readAsStringSync(),
          'preserve',
        );
        expect(owned.transport.listSync().length, 5);
        confirmed = true;
      },
    );

    for (final change in ['SDK', 'support']) {
      test(
        'original native $mode refuses changed $change before output creation',
        () async {
          final request = await currentNativeStagingRequest(
            sourceOnly: sourceOnly,
          );
          if (change == 'SDK') {
            File('${request.sdkReviewRequest.sdkRoot}/version')
                .writeAsStringSync('3.10.1\n');
          } else {
            File('${request.comparison.proposedCopy}/lib/helper.dart')
                .writeAsStringSync('const answer = 99;\n');
          }
          final owned = ImportedLinkedDartWorkspaceDirectories();
          var confirmed = false;
          addTearDown(() {
            if (confirmed && owned.transport.parent.existsSync()) {
              owned.transport.parent.deleteSync(
                recursive: true,
              ); // Disposable owned fixture only.
            }
          });
          await expectLater(
            (sourceOnly
                ? owned.prepareWithSealedSourceOnlyHandoffForTesting
                : owned.prepareWithSealedStagingHandoffForTesting)(
              request: request,
              nonce: 'a' * 32,
              assets: selectedFile
                  ? suppliedSelectedFileAssets()
                  : analyzerHandshake
                  ? suppliedHandshakeAssets()
                  : publisherReview
                  ? suppliedPublisherAssets()
                  : {
                      for (final name in sdkAssets)
                        name: File('tools/$name').readAsStringSync(),
                    },
              budgetMilliseconds: 30000,
              handoff: (borrow) async {
                borrow.installFixedActions();
                await runStaging(borrow);
                fail('Changed original $change returned success.');
              },
            ),
            throwsStateError,
          );
          expect(owned.stagingPreflightEnteredForTesting, true);
          expect(owned.stagingPreflightSettledForTesting, true);
          expect(owned.stagingPreflightSucceededForTesting, false);
          expect(owned.stagingOutputRetiredForTesting, false);
          expect(owned.stagingParentForTesting.listSync(), isEmpty);
          expect(owned.transport.listSync().length, 5);
          await expectLater(owned.retireTransport, throwsStateError);
          expect(owned.transport.listSync().length, 5);
          confirmed = true;
        },
      );
    }
  }

  test('original native v3 preflight captures sealed data with the same stage-parent owner', () async {
    final request = await matchingNativeSupportDiagnostic();
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late ImportedLinkedDartOriginalHandoff expired;
    await owned.prepareWithSealedStagingHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        expired = borrow;
        borrow.installFixedActions();
        await borrow.runFixedStagingPreflightForTesting();
        expect(owned.stagingPreflightEnteredForTesting, true);
        expect(owned.stagingPreflightSettledForTesting, true);
        expect(owned.stagingPreflightSucceededForTesting, true);
        expect(borrow.authorizesExecution, false);
        expect(owned.stagingParentForTesting.listSync(), isEmpty);
        await expectLater(
          borrow.runFixedStagingPreflightForTesting,
          throwsStateError,
        );
      },
    );
    await expectLater(
      expired.runFixedStagingPreflightForTesting,
      throwsStateError,
    );
    expect(owned.transport.listSync().length, 5);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(owned.transport.parent.existsSync(), false);
  });

  test('original native v3 preflight joins forgotten await and refuses premature input retirement', () async {
    final request = await matchingNativeSupportDiagnostic();
    Future<void>? premature;
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = ImportedLinkedDartWorkspaceDirectories(
      afterMetadataGroupForTesting: () {
        premature = owned.retireTransport();
        unawaited(
          premature!.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
      },
    );
    await owned.prepareWithSealedStagingHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        unawaited(borrow.runFixedStagingPreflightForTesting());
      },
    );
    expect(premature, isNotNull);
    await expectLater(premature!, throwsStateError);
    expect(owned.transport.listSync().length, 5);
    expect(owned.stagingPreflightEnteredForTesting, true);
    expect(owned.stagingPreflightSettledForTesting, true);
    expect(owned.stagingPreflightSucceededForTesting, true);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(owned.transport.parent.existsSync(), false);
  });

  for (final boundary in ['group', 'frame']) {
    test(
      'original native v3 preflight Stop at $boundary joins its known child and preserves sealed inputs',
      () async {
        final request = await matchingNativeSupportDiagnostic();
        var stopped = false, confirmed = false;
        late ImportedLinkedDartWorkspaceDirectories owned;
        void stopCurrent() {
          if (owned.stagingPreflightEnteredForTesting && !stopped) {
            stopped = true;
            owned.stop();
          }
        }

        owned = ImportedLinkedDartWorkspaceDirectories(
          afterMetadataGroupForTesting: boundary == 'group'
              ? stopCurrent
              : null,
          afterMetadataFrameForTesting: boundary == 'frame'
              ? stopCurrent
              : null,
        );
        addTearDown(() {
          if (!confirmed) return; // Preserve uncertain native fixtures.
          final container = owned.transport.parent;
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        await expectLater(
          owned.prepareWithSealedStagingHandoffForTesting(
            request: request,
            nonce: 'a' * 32,
            assets: {
              for (final name in sdkAssets)
                name: File('tools/$name').readAsStringSync(),
            },
            budgetMilliseconds: 30000,
            handoff: (borrow) async {
              borrow.installFixedActions();
              await borrow.runFixedStagingPreflightForTesting();
              fail('Stopped original staging preflight returned success.');
            },
          ),
          throwsStateError,
        );
        expect(stopped, true);
        expect(owned.stagingPreflightEnteredForTesting, true);
        expect(owned.stagingPreflightSettledForTesting, true);
        expect(owned.stagingPreflightSucceededForTesting, false);
        expect(owned.transport.listSync().length, 5);
        expect(owned.stagingParentForTesting.listSync(), isEmpty);
        confirmed = true;
      },
    );
  }

  test('original native stage parent is created before context sealing and retires empty exactly once', () async {
    final request = nativeSupportDiagnostic();
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late Directory stage;
    await owned.prepareStagingParentForTesting(
      request: request,
      nonce: 'a' * 32,
      prepared: () async {
        stage = owned.stagingParentForTesting;
        expect(stage.path, '${owned.workspace.path}/stage-parent-${'a' * 32}');
        expect(stage.listSync(), isEmpty);
        owned.verifyEmpty();
        final launch = owned.launch(
          request: request,
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
        );
        final data = jsonDecode(launch.contextJson) as Map<String, dynamic>;
        expect(data['version'], 3);
        expect(data['staging_root'], stage.path);
        expect(launch.authorizesRead, false);
        expect(launch.authorizesExecution, false);
        expect(owned.producerNativeEnteredForTesting, false);
      },
    );
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(stage.existsSync(), false);
    expect(owned.transport.parent.existsSync(), false);
    await owned.recoverEmpty();
    expect(stage.existsSync(), false);
  });

  test('original native stage parent refuses foreign descendants without deleting either parent', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late File canary;
    await expectLater(
      owned.prepareStagingParentForTesting(
        request: nativeSupportDiagnostic(),
        nonce: 'a' * 32,
        prepared: () async {
          canary = File('${owned.stagingParentForTesting.path}/foreign')
            ..writeAsStringSync('preserve foreign stage bytes');
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      owned.recoverEmpty(),
      throwsA(isA<FileSystemException>()),
    );
    expect(owned.cleanupConfirmed, false);
    expect(canary.readAsStringSync(), 'preserve foreign stage bytes');
    expect(owned.transport.existsSync(), true);
    expect(owned.workspace.existsSync(), true);
    expect(owned.producerNativeEnteredForTesting, false);
  });

  test('original native stage parent preserves unknown first-witness ownership without a cleanup retry', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories(
      beforeDirectoryWitnessForTesting: (value) {
        if (value.split('/').last.startsWith('stage-parent-')) {
          throw const FileSystemException(
            'Injected stage first-witness failure.',
          );
        }
      },
    );
    await expectLater(
      owned.prepareStagingParentForTesting(
        request: nativeSupportDiagnostic(),
        nonce: 'a' * 32,
        prepared: () async =>
            fail('Unknown stage creator exposed its callback.'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    final stage = owned.stagingParentForTesting;
    expect(stage.existsSync(), true);
    expect(stage.listSync(), isEmpty);
    await expectLater(owned.recoverEmpty(), throwsStateError);
    expect(stage.existsSync(), true);
    expect(owned.cleanupConfirmed, false);
    expect(owned.producerNativeEnteredForTesting, false);
  });

  test('Stop after original stage witness permits only known empty retirement and never dispatch', () async {
    var stopped = false;
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = ImportedLinkedDartWorkspaceDirectories(
      afterDirectoryWitnessForTesting: (value) async {
        if (value.split('/').last.startsWith('stage-parent-')) {
          stopped = true;
          owned.stop();
        }
      },
    );
    await expectLater(
      owned.prepareStagingParentForTesting(
        request: nativeSupportDiagnostic(),
        nonce: 'a' * 32,
        prepared: () async =>
            fail('Stopped stage preparation exposed a callback.'),
      ),
      throwsStateError,
    );
    expect(stopped, true);
    expect(owned.producerNativeEnteredForTesting, false);
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(owned.transport.parent.existsSync(), false);
  });

  test('original SDK purpose rejects an ungranted workspace descendant before native dispatch', () async {
    final request = await matchingNativeSupportDiagnostic();
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late File canary;
    await IOOverrides.runZoned(() async {
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {
            for (final name in sdkAssets)
              name: File('tools/$name').readAsStringSync(),
          },
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            final ungranted = Directory(
              '${owned.workspace.path}/stage-ungranted',
            )..createSync();
            canary = File('${ungranted.path}/keep')
              ..writeAsStringSync('owned canary');
            await borrow.runFixedSdkReviewForTesting();
            fail(
              'A saved SDK purpose admitted an ungranted staging directory.',
            );
          },
        ),
        throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
      );
      expect(owned.producerNativeEnteredForTesting, false);
      expect(owned.outputObserverNativeEnteredForTesting, false);
      expect(owned.cleanupConfirmed, false);
      expect(canary.readAsStringSync(), 'owned canary');
      await expectLater(
        owned.recoverEmpty(),
        throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())),
      );
      expect(canary.readAsStringSync(), 'owned canary');
    }, getSystemTempDirectory: () => Directory(f.pair.original.base.path));
  });

  test('original native SDK review returns readonly facts after ordered output and observer settlement', () async {
    final request = await matchingNativeSupportDiagnostic();
    final owned = ImportedLinkedDartWorkspaceDirectories();
    ImportedLinkedDartSdkReviewObservation? result;
    late ImportedLinkedDartOriginalHandoff expired;
    var completed = false;
    addTearDown(() {
      if (!completed) return; // Preserve uncertain native output for recovery.
      final container = owned.transport.parent;
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    await owned.prepareWithSealedHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        expired = borrow;
        borrow.installFixedActions();
        await expectLater(
          borrow.runFixedStagingPreflightForTesting,
          throwsStateError,
        );
        expect(owned.stagingPreflightEnteredForTesting, false);
        result = await borrow.runFixedSdkReviewForTesting();
        expect(owned.producerProcessSettledForTesting, true);
        expect(owned.outputObserverProcessSettledForTesting, true);
        expect(owned.sessionReadbackVerifiedForTesting, true);
        expect(borrow.authorizesExecution, false);
        borrow.verifyPublishedOutputForTesting();
        borrow.retainPublishedDirectoryForTesting();
      },
    );
    expect(result!.status, ImportedLinkedDartSdkReviewStatus.reviewed);
    expect(result!.sdk!.version, '3.10.0');
    expect(expired.runFixedSdkReviewForTesting, throwsStateError);
    owned.verifyRetainedPublishedDirectoryForTesting();
    owned.retirePublishedFilesForTesting();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(owned.transport.parent.existsSync(), false);
    completed = true;
  });

  test('original native SDK refusal retains supplied historical seed through durable cold reopen', () async {
    final seed = await matchingNativeSupportDiagnostic();
    final compared = seed.comparison;
    // Supplied historical fixture only: this is not a prior native analysis result.
    final historical = SavedLinkedDartObservation.capture(
      ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(diagnosticsData(seed)),
        request: seed,
      ),
    );
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final root = await Directory.systemTemp.createTemp(
      'asg-native-refusal-history-',
    );
    final databasePath = '${root.path}/records.db';
    var database = await databaseFactoryIo.openDatabase(databasePath);
    addTearDown(() async {
      await database.close();
      await root.delete(recursive: true);
    });
    var records = await StudioDatabase.migrate(database, preferences);
    final initial = {
      ImportedLinkedCommitCopyStore.key(compared.root):
          compared.copyHistory.recordJson,
      ImportedLinkedCommitEditStore.key(compared.root):
          compared.editHistory.recordJson,
      InspectedFolderStore.key: jsonEncode([compared.root]),
      ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
        RuntimeSetup(python: seed.python).toJson(),
      ),
      SavedLinkedDartObservationStore.key(compared.root): historical.recordJson,
    };
    for (final entry in initial.entries) {
      await records.setString(entry.key, entry.value);
    }
    final before = await nativeRows(database);
    // Change only the disposable SDK fixture. No installed SDK is read or changed.
    File('${seed.sdkReviewRequest.sdkRoot}/version')
        .writeAsStringSync('not-a-version\n');
    var loads = 0, analysisOwners = 0;
    final host = NativeImportedLinkedDartDiagnosticsHost(
      loadAssets: () async {
        loads++;
        return {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        };
      },
      createDiagnosticsWorkspace: () {
        analysisOwners++;
        throw StateError('Analysis must not start after SDK refusal.');
      },
    );
    final c = ImportedLinkedDartDiagnosticsController(
      compared: compared,
      observation: seed.sdkReviewRequest.comparisonObservation,
      store: ImportedLinkedDartDiagnosticsStore(records),
      host: host,
    );
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load();
    expect(c.savedObservation!.recordJson, historical.recordJson);
    expect(loads, 0);
    final review = await c.prepareSdkReview(seed.sdkReviewRequest.sdkRoot);
    expect(review, isNotNull);
    expect(loads, 0);
    await c.reviewSdk(review!);
    expect(c.sdkReview!.status, ImportedLinkedDartSdkReviewStatus.refused);
    expect(c.sdkReview!.sdk, isNull);
    expect(c.lastSdkReview, isNull);
    expect(c.sdkReviewCurrent, false);
    expect(c.result, isNull);
    expect(c.lastObserved, isNull);
    expect(c.canDiagnose, false);
    expect(c.canPrepareSave, false);
    expect(await c.prepareObservationSave(), isNull);
    await c.diagnose(seed);
    expect((loads, analysisOwners), (1, 0));
    expect(c.savedObservation!.recordJson, historical.recordJson);
    expect(await nativeRows(database), before);
    expect(host.cleanupConfirmed, true);
    expect(c.cleanupUncertain, false);
    expect(c.store.readBusy, false);
    c.dispose();
    await c.cleanupFuture;
    expect(host.cleanupConfirmed, true);
    await database.close();
    database = await databaseFactoryIo.openDatabase(databasePath);
    records = await StudioDatabase.migrate(database, preferences);
    var reopenedLoads = 0;
    final reopenedHost = NativeImportedLinkedDartDiagnosticsHost(
      loadAssets: () async {
        reopenedLoads++;
        throw StateError('Historical loading must not start a native worker.');
      },
    );
    final reopened = ImportedLinkedDartDiagnosticsController(
      compared: compared,
      observation: seed.sdkReviewRequest.comparisonObservation,
      store: ImportedLinkedDartDiagnosticsStore(records),
      host: reopenedHost,
    );
    addTearDown(() async {
      reopened.dispose();
      await reopened.cleanupFuture;
    });
    await reopened.load();
    expect(reopened.savedObservation!.recordJson, historical.recordJson);
    expect(
      reopened.savedObservation!.observation.recordJson,
      historical.observation.recordJson,
    );
    expect(reopened.savedObservation!.observation.authorizesExecution, false);
    expect(reopened.savedObservation!.observation.verifiesProject, false);
    expect(reopened.sdkReviewCurrent, false);
    expect(reopened.canDiagnose, false);
    expect(reopened.canPrepareSave, false);
    expect(reopenedLoads, 0);
    expect(await nativeRows(database), before);
  });

  test('original native SDK review returns a bound refusal for invalid synthetic SDK bytes', () async {
    final request = await matchingNativeSupportDiagnostic();
    File('${request.sdkReviewRequest.sdkRoot}/version')
        .writeAsStringSync('not-a-version\n');
    final owned = ImportedLinkedDartWorkspaceDirectories();
    ImportedLinkedDartSdkReviewObservation? result;
    late ImportedLinkedDartOriginalHandoff expired;
    var completed = false;
    addTearDown(() {
      if (!completed) return; // Preserve uncertain native output for recovery.
      final container = owned.transport.parent;
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    await owned.prepareWithSealedHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        expired = borrow;
        borrow.installFixedActions();
        result = await borrow.runFixedSdkReviewForTesting();
        expect(owned.producerProcessSettledForTesting, true);
        expect(owned.outputObserverProcessSettledForTesting, true);
        expect(owned.sessionReadbackVerifiedForTesting, true);
        expect(borrow.authorizesExecution, false);
        borrow.verifyPublishedOutputForTesting();
        borrow.retainPublishedDirectoryForTesting();
      },
    );
    expect(result!.status, ImportedLinkedDartSdkReviewStatus.refused);
    expect(result!.sdk, isNull);
    expect(expired.runFixedSdkReviewForTesting, throwsStateError);
    owned.verifyRetainedPublishedDirectoryForTesting();
    owned.retirePublishedFilesForTesting();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(owned.transport.parent.existsSync(), false);
    completed = true;
  });

  test('original native SDK review Stop exposes no result and joins owned processes', () async {
    for (final boundary in ['producer', 'observer']) {
      final request = await matchingNativeSupportDiagnostic();
      var stopped = false, confirmed = false;
      final watch = Stopwatch()..start();
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        observerClockForTesting: () {
          if (!stopped &&
              (boundary == 'producer'
                  ? owned.producerNativeEnteredForTesting
                  : owned.outputObserverNativeEnteredForTesting)) {
            stopped = true;
            owned.stop();
          }
          return watch.elapsed; // Original real monotonic budget, never frozen.
        },
      );
      addTearDown(() {
        if (!confirmed) return;
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {
            for (final name in sdkAssets)
              name: File('tools/$name').readAsStringSync(),
          },
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            await borrow.runFixedSdkReviewForTesting();
            fail('Stopped SDK invocation exposed a result.');
          },
        ),
        throwsStateError,
      );
      expect(stopped, true);
      expect(owned.producerNativeEnteredForTesting, true);
      expect(owned.producerProcessSettledForTesting, true);
      expect(
        owned.outputObserverNativeEnteredForTesting,
        boundary == 'observer',
      );
      if (boundary == 'observer') {
        expect(owned.outputObserverProcessSettledForTesting, true);
      }
      expect(owned.transport.listSync().length, boundary == 'observer' ? 6 : 5);
      expect(owned.workspace.listSync(), isEmpty);
      if (boundary == 'observer') {
        // Publication may complete before an output witness exists. Stop must
        // preserve those files even though the witness was never captured.
        expect(owned.publishedOutputObservedForTesting, false);
        final marker = File('${owned.transport.path}/sdk-session');
        final before = marker.readAsBytesSync();
        await expectLater(owned.retireTransport(), throwsStateError);
        expect(marker.readAsBytesSync(), before);
        expect(owned.transport.listSync().length, 6);
      }
      confirmed = true;
    }
  });

  test('original native ownership precheck accepts actual matching typed copy histories', () async {
    final request = await matchingNativeSupportDiagnostic();
    const qualify = r'''
import sys,json
sys.path.insert(0,sys.argv[1])
import imported_linked_dart_diagnostics as diagnostic
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
import prepare_self_candidate as candidate
data,_,compared,_=diagnostic.diagnostics_request(sys.argv[2],comparison,reader)
owner=diagnostic.acquisition_owner_class(comparison,reader)(compared,candidate)
actual=[]
original=owner.classify
def classify(*args):
 actual.extend(args[0])
 return original(*args)
owner.classify=classify
try:
 try:
  owner.acquire_copies_readonly()
  print(json.dumps(dict(matching=True)))
 except reader.Refusal as error:
  print(json.dumps(dict(matching=False,reason=error.reason,actual=actual,expected=compared)))
finally:owner.finish_cleanup()
''';
    final qualification = await Process.run(
      '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
      [
        '-I',
        '-S',
        '-B',
        '-c',
        qualify,
        Directory('tools').resolveSymbolicLinksSync(),
        request.requestJson,
      ],
    );
    expect(qualification.exitCode, 0, reason: qualification.stderr.toString());
    final checked =
        jsonDecode(qualification.stdout.toString()) as Map<String, dynamic>;
    expect(checked['matching'], true, reason: qualification.stdout.toString());
    final owned = ImportedLinkedDartWorkspaceDirectories();
    var completed = false;
    addTearDown(() {
      if (!completed) return;
      final container = owned.transport.parent;
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    await owned.prepareWithSealedHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {
        for (final name in sdkAssets)
          name: File('tools/$name').readAsStringSync(),
      },
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        borrow.installFixedActions();
        await borrow.runFixedOwnershipPrecheckForTesting();
        expect(borrow.authorizesExecution, false);
        borrow.verifyPublishedOutputForTesting();
        borrow.retainPublishedDirectoryForTesting();
      },
    );
    expect(owned.producerProcessSettledForTesting, true);
    expect(owned.publishedOutputObservedForTesting, true);
    owned.verifyRetainedPublishedDirectoryForTesting();
    owned.retirePublishedFilesForTesting();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(owned.transport.parent.existsSync(), false);
    completed = true;
  });

  test(
    'native matching ownership refuses Stop and copy or sealed input mutation',
    () async {
      for (final mode in ['Stop', 'copy mutation', 'sealed mutation']) {
        final request = await matchingNativeSupportDiagnostic();
        var stopped = false, mutated = false, settled = false;
        final watch = Stopwatch()..start();
        late ImportedLinkedDartWorkspaceDirectories owned;
        owned = ImportedLinkedDartWorkspaceDirectories(
          afterSessionWitnessForTesting: () {
            if (mode == 'sealed mutation') {
              File('${owned.transport.path}/request.json')
                  .setLastModifiedSync(DateTime.utc(2001));
              mutated = true;
            }
          },
          observerClockForTesting: () {
            if (mode == 'Stop' &&
                !stopped &&
                owned.producerNativeEnteredForTesting) {
              stopped = true;
              owned.stop();
            }
            return watch.elapsed;
          },
        );
        addTearDown(() {
          if (!settled) return;
          final container = owned.transport.parent;
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        await expectLater(
          owned.prepareWithSealedHandoffForTesting(
            request: request,
            nonce: 'a' * 32,
            assets: {
              for (final name in sdkAssets)
                name: File('tools/$name').readAsStringSync(),
            },
            budgetMilliseconds: 30000,
            handoff: (borrow) async {
              borrow.installFixedActions();
              if (mode == 'copy mutation') {
                File(
                  '${request.comparison.proposedCopy}/${request.selectedPath}',
                ).writeAsStringSync('changed fixture bytes\n');
                mutated = true;
              }
              await borrow.runFixedOwnershipPrecheckForTesting();
            },
          ),
          throwsStateError,
        );
        expect(owned.producerNativeEnteredForTesting, true);
        expect(owned.producerProcessSettledForTesting, true);
        if (owned.outputObserverStartedForTesting) {
          expect(owned.outputObserverProcessSettledForTesting, true);
        }
        expect(owned.publishedOutputObservedForTesting, false);
        expect(owned.cleanupConfirmed, false);
        expect(owned.workspace.listSync(), isEmpty);
        expect(
          owned.transport.listSync().length,
          mode == 'sealed mutation' ? 6 : 5,
        );
        if (mode == 'Stop') expect(stopped, true);
        if (mode != 'Stop') expect(mutated, true);
        if (mode == 'sealed mutation') {
          final marker = File('${owned.transport.path}/sdk-session');
          final bytes = marker.readAsBytesSync();
          await expectLater(owned.retireTransport(), throwsStateError);
          expect(marker.readAsBytesSync(), bytes);
          expect(owned.transport.listSync().length, 6);
        }
        settled = true;
      }
    },
  );

  test('native ownership refuses parser-only copy labels with actual missing selected files', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    final request = nativeSupportDiagnostic();
    expect(
      File('${request.comparison.originalCopy}/${request.selectedPath}')
          .existsSync(),
      false,
    );
    expect(
      File('${request.comparison.proposedCopy}/${request.selectedPath}')
          .existsSync(),
      false,
    );
    File(request.python).deleteSync();
    Link(request.python).createSync(python);
    final owned = ImportedLinkedDartWorkspaceDirectories();
    var settled = false;
    addTearDown(() {
      if (!settled) {
        return; // Keep unconfirmed failure scratch for recovery.
      }
      final container = owned.transport.parent;
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    await expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: {
          for (final name in sdkAssets)
            name: File('tools/$name').readAsStringSync(),
        },
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          await borrow.runFixedOwnershipPrecheckForTesting();
        },
      ),
      throwsStateError,
    );
    expect(owned.producerNativeEnteredForTesting, true);
    expect(owned.producerProcessSettledForTesting, true);
    expect(owned.outputObserverStartedForTesting, false);
    expect(owned.transport.listSync().length, 5);
    expect(File('${owned.transport.path}/sdk-session').existsSync(), false);
    expect(owned.cleanupConfirmed, false);
    settled = true;
  });

  test('native ownership precheck refuses legacy profile and missing original actions before child ownership', () async {
    for (final legacy in [true, false]) {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      await owned.prepareWithSealedHandoffForTesting(
        request: legacy ? nativeDiagnostic() : nativeSupportDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          if (legacy) borrow.installFixedActions();
          expect(borrow.runFixedOwnershipPrecheckForTesting, throwsStateError);
          expect(borrow.authorizesExecution, false);
        },
      );
      expect(owned.producerNativeEnteredForTesting, false);
      expect(owned.outputObserverStartedForTesting, false);
      await owned.retireTransport();
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
    }
  });

  test('native snapshot precheck refuses legacy profile and missing original actions before child ownership', () async {
    for (final legacy in [true, false]) {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      await owned.prepareWithSealedHandoffForTesting(
        request: legacy ? nativeDiagnostic() : nativeSupportDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          if (legacy) borrow.installFixedActions();
          expect(borrow.runFixedSnapshotPrecheckForTesting, throwsStateError);
          expect(borrow.authorizesExecution, false);
        },
      );
      expect(owned.producerNativeEnteredForTesting, false);
      expect(owned.producerProcessSettledForTesting, false);
      expect(owned.outputObserverStartedForTesting, false);
      expect(owned.transport.listSync().length, 5);
      await owned.retireTransport();
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
    }
  });

  test('original fixed metadata lifecycle Stop joins producer and observer before fixture retirement', () async {
    for (final boundary in ['producer', 'observer']) {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      final request = nativeSupportDiagnostic();
      File(request.python).deleteSync();
      Link(request.python).createSync(python);
      var stopped = false, confirmed = false;
      final watch = Stopwatch()..start();
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        observerClockForTesting: () {
          if (!stopped &&
              (boundary == 'producer'
                  ? owned.producerNativeEnteredForTesting
                  : owned.outputObserverNativeEnteredForTesting)) {
            stopped = true;
            owned.stop();
          }
          return watch.elapsed; // Original real monotonic budget, never frozen.
        },
      );
      addTearDown(() {
        if (!confirmed) return;
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            await borrow.runFixedWorkspaceLifecycleForTesting();
          },
        ),
        throwsStateError,
      );
      expect(stopped, true);
      expect(owned.producerNativeEnteredForTesting, true);
      expect(owned.producerProcessSettledForTesting, true);
      expect(
        owned.outputObserverNativeEnteredForTesting,
        boundary == 'observer',
      );
      if (boundary == 'observer') {
        expect(owned.outputObserverProcessSettledForTesting, true);
      }
      expect(owned.transport.listSync().length, boundary == 'observer' ? 6 : 5);
      expect(owned.workspace.listSync(), isEmpty);
      if (boundary == 'observer') {
        // Publication may complete before an output witness exists. Stop must
        // preserve those files even though the witness was never captured.
        expect(owned.publishedOutputObservedForTesting, false);
        final marker = File('${owned.transport.path}/sdk-session');
        final before = marker.readAsBytesSync();
        await expectLater(owned.retireTransport(), throwsStateError);
        expect(marker.readAsBytesSync(), before);
        expect(owned.transport.listSync().length, 6);
      }
      confirmed = true;
    }
  });

  test('unentered observer keeps strict pipe payload snapshots before positive native group', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final resources = ImportedLinkedDartObserverResources.forTesting(
      request: nativeDiagnostic(),
      issuer: Object(),
      checkOwner: () {},
    );
    addTearDown(() {
      if (!resources.cleanupConfirmed) resources.close();
    });
    resources.prepare();
    resources.installDescriptorsForTesting(
      workspace: f.workspace,
      transport: f.transport,
    );
    final buffer = _NativeRoleFixture.malloc(1).cast<Uint8>();
    try {
      buffer.value = 65;
      final write = _NativeRoleFixture.lib
          .lookupFunction<
            IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
            int Function(int, Pointer<Uint8>, int)
          >('write');
      expect(write(resources.endpointsForTesting[1], buffer, 1), 1);
      expect(resources.verify, throwsStateError);
      expect(resources.observerNativeEnteredForTesting, false);
      expect(resources.descriptorsInstalled, false);
    } finally {
      _NativeRoleFixture.free(buffer.cast());
    }
    resources.close();
    expect(resources.cleanupConfirmed, true);
  });

  test('original native source close acknowledgement loss preserves outputs and never retries', () async {
    const python =
        '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
    final request = nativeSupportDiagnostic();
    File(request.python).deleteSync();
    Link(request.python).createSync(python);
    var closes = 0;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      afterSessionCloseForTesting: () {
        closes++;
        throw StateError(
          'Deliberately lost outer source-close acknowledgement',
        );
      },
    );
    await expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          try {
            await borrow.runFixedWorkspaceLifecycleForTesting();
          } catch (error) {
            stdout.writeln(
              jsonEncode({
                'unknown_close_fixture': owned.transport.path,
                'error': error.toString(),
                'closes': closes,
                'producer_entered': owned.producerNativeEnteredForTesting,
                'producer_settled': owned.producerProcessSettledForTesting,
              }),
            );
            rethrow;
          }
        },
      ),
      throwsStateError,
    );
    final container = owned.transport.parent;
    addTearDown(() {
      // Harness-only cleanup after this intentional callback fault: the hook is
      // reached AFTER positive native close, and the original child is reaped.
      if (owned.producerProcessSettledForTesting &&
          closes == 1 &&
          container.existsSync()) {
        container.deleteSync(recursive: true);
      }
    });
    expect(owned.producerNativeEnteredForTesting, true);
    expect(owned.producerProcessSettledForTesting, true);
    expect(closes, 1);
    expect(owned.sessionReadbackVerifiedForTesting, false);
    expect(owned.sessionReadbackRetiredForTesting, false);
    expect(owned.outputObserverStartedForTesting, false);
    expect(owned.cleanupConfirmed, false);
    final names = owned.transport.listSync().map((entry) => entry.path).toSet();
    expect(names.length, 6);
    expect(File('${owned.transport.path}/sdk-session').existsSync(), true);
    await expectLater(owned.retireTransport(), throwsStateError);
    expect(closes, 1);
    expect(
      owned.transport.listSync().map((entry) => entry.path).toSet(),
      names,
    );
    expect(owned.cleanupConfirmed, false);
  });

  test('current native output witness rejects marker changes extra names Stop and hidden reentry permanently', () async {
    for (final mode in ['marker', 'extra', 'stop', 'reentry']) {
      const python =
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
      final request = nativeSupportDiagnostic();
      File(request.python).deleteSync();
      Link(request.python).createSync(python);
      final watch = Stopwatch()..start();
      var armed = false, checked = false, reentered = false, confirmed = false;
      late ImportedLinkedDartOriginalHandoff active;
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        observerClockForTesting: () {
          if (armed) {
            armed = false;
            try {
              active.verifyPublishedOutputForTesting();
            } on StateError {
              reentered = true;
            }
          }
          return watch.elapsed;
        },
      );
      addTearDown(() {
        if (!confirmed) return;
        final container = owned.transport.parent;
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            active = borrow;
            borrow.installFixedActions();
            await borrow.runFixedWorkspaceLifecycleForTesting();
            borrow.verifyPublishedOutputForTesting();
            expect(owned.publishedOutputObservedForTesting, true);
            checked = true;
            final marker = File('${owned.transport.path}/sdk-session');
            final body = marker.readAsStringSync();
            final extra = File('${owned.transport.path}/owned-extra');
            if (mode == 'marker') {
              marker.writeAsStringSync(
                '${body.startsWith('9') ? '8' : '9'}${body.substring(1)}',
              );
            }
            if (mode == 'extra') extra.writeAsStringSync('owned fixture');
            if (mode == 'stop') owned.stop();
            if (mode == 'reentry') armed = true;
            expect(borrow.verifyPublishedOutputForTesting, throwsStateError);
            if (mode == 'marker') marker.writeAsStringSync(body);
            if (mode == 'extra') extra.deleteSync();
            expect(borrow.verifyPublishedOutputForTesting, throwsStateError);
            expect(owned.publishedOutputObservedForTesting, false);
          },
        ),
        throwsStateError,
      );
      expect(checked, true, reason: mode);
      expect(reentered, mode == 'reentry');
      expect(owned.publishedOutputObservedForTesting, false);
      expect(owned.publishedDirectoryAnchorRetiredForTesting, true);
      expect(owned.producerProcessSettledForTesting, true);
      expect(owned.outputObserverProcessSettledForTesting, true);
      confirmed = true;
    }
  });

  test(
    'native producer legacy profile refuses before retaining any child owner',
    () async {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      var refused = false;
      await owned.prepareWithSealedHandoffForTesting(
        request: nativeDiagnostic(),
        nonce: 'a' * 32,
        assets: {for (final name in sdkAssets) name: '# fixed'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          expect(borrow.runFixedPublicationProbeForTesting, throwsStateError);
          refused = true;
        },
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(refused, true);
      expect(owned.producerNativeEnteredForTesting, false);
      expect(
        owned.producerProcessSettledForTesting,
        false,
      ); // No child owner exists.
      expect(owned.outputObserverStartedForTesting, false);
      expect(owned.transport.listSync().length, 5);
      await owned.retireTransport();
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
    },
  );

  test('native producer v2 fixture seals exact support request and inert captured assets', () async {
    final request = nativeSupportDiagnostic();
    final wire = jsonDecode(request.requestJson) as Map<String, dynamic>;
    expect(wire['version'], 2);
    expect(request.supportManifest!.files.single.path, 'lib/helper.dart');
    expect(wire['execution_authorized'], false);
    final owned = ImportedLinkedDartWorkspaceDirectories();
    var prepared = false;
    await owned.prepareWithSealedHandoffForTesting(
      request: request,
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        expect(
          File('${owned.transport.path}/request.json').readAsStringSync(),
          request.requestJson,
        );
        for (final name in sdkAssets) {
          expect(
            File('${owned.transport.path}/$name').readAsStringSync(),
            '# fixed',
          );
        }
        borrow.installFixedActions();
        borrow.verifyFixedPublicationArgumentsForTesting();
        prepared = true;
      },
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(prepared, true);
    expect(owned.producerNativeEnteredForTesting, false);
    expect(owned.outputObserverStartedForTesting, false);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('native producer admission rejection joins owned settlement even when callback leaves result unawaited', () async {
    for (final leave in [false, true]) {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: nativeSupportDiagnostic(),
          nonce: 'a' * 32,
          assets: {for (final name in sdkAssets) name: '# fixed'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            borrow.installFixedActions();
            final future = borrow.runFixedPublicationProbeForTesting();
            if (leave) throw StateError('Callback left producer pending');
            await expectLater(future, throwsStateError);
            expect(borrow.runFixedPublicationProbeForTesting, throwsStateError);
          },
        ),
        throwsStateError,
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      expect(owned.producerProcessSettledForTesting, true);
      expect(owned.producerNativeEnteredForTesting, false);
      expect(owned.outputObserverResourcesPreparedForTesting, false);
      expect(owned.outputObserverStartedForTesting, false);
      expect(owned.outputObserverNativeEnteredForTesting, false);
      expect(owned.sessionReadbackVerifiedForTesting, false);
      expect(owned.sessionReadbackRetiredForTesting, false);
      expect(owned.transport.listSync().length, 5);
      expect(owned.workspace.listSync(), isEmpty);
    }
  });

  test(
    'producer Stop deadline and swallowed replay never enter session readback',
    () async {
      for (final phase in ['stop', 'deadline', 'replay']) {
        late ImportedLinkedDartWorkspaceDirectories owned;
        late ImportedLinkedDartOriginalHandoff active;
        var armed = false, visited = false, replayRefused = false;
        owned = ImportedLinkedDartWorkspaceDirectories(
          observerClockForTesting: () {
            if (armed) {
              armed = false;
              visited = true;
              if (phase == 'stop') owned.stop();
              if (phase == 'replay') {
                try {
                  active.runFixedPublicationProbeForTesting();
                } on StateError {
                  replayRefused = true;
                }
              }
              if (phase == 'deadline') return const Duration(seconds: 6);
            }
            return Duration.zero;
          },
        );
        await expectLater(
          owned.prepareWithSealedHandoffForTesting(
            request: nativeSupportDiagnostic(),
            nonce: 'a' * 32,
            assets: {for (final name in sdkAssets) name: '# fixed'},
            budgetMilliseconds: 30000,
            handoff: (borrow) async {
              active = borrow;
              borrow.installFixedActions();
              armed = true;
              await expectLater(
                borrow.runFixedPublicationProbeForTesting(),
                throwsStateError,
              );
            },
          ),
          throwsStateError,
        );
        final container = owned.transport.parent;
        addTearDown(() {
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        expect(visited, true, reason: phase);
        expect(replayRefused, phase == 'replay');
        expect(owned.producerNativeEnteredForTesting, false);
        expect(owned.producerProcessSettledForTesting, true);
        expect(owned.sessionReadbackVerifiedForTesting, false);
        expect(owned.sessionReadbackRetiredForTesting, false);
        expect(File('${owned.transport.path}/sdk-session').existsSync(), false);
        expect(owned.workspace.listSync(), isEmpty);
      }
    },
  );

  test('unused expired catalog borrow cannot start acquisition or publish an owner', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late ImportedLinkedDartOriginalHandoff saved;
    await owned.prepareWithSealedHandoffForTesting(
      request: nativeDiagnostic(),
      nonce: 'a' * 32,
      assets: {for (final name in sdkAssets) name: '# fixed'},
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        saved = borrow;
      },
    );
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(saved.verifyIndependentCatalogHandleForTesting, throwsStateError);
    expect(owned.catalogHandleVerifiedForTesting, false);
    expect(owned.catalogHandleRetiredForTesting, false);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('protected and aliased temporary parents refuse before any scratch creation', () async {
    final io = _PlatformIo(), request = nativeDiagnostic();
    final c = request.comparison;
    final roots = {
      ...c.protectedRoots,
      c.originalDestination,
      c.proposedDestination,
      request.sdkReviewRequest.sdkRoot,
    };
    var index = 0;
    for (final protected in roots) {
      final nested = await Directory('$protected/admission-parent-${index++}')
          .create();
      for (final parent in [Directory(protected), nested]) {
        final before = parent
            .listSync(followLinks: false)
            .map((entry) => entry.path)
            .toSet();
        var calls = 0;
        final wrapper = _InterceptedDirectory(
          parent,
          creating: (_) async {
            calls++;
            throw StateError('No creator call');
          },
        );
        final owned = ImportedLinkedDartWorkspaceDirectories();
        await IOOverrides.runZoned(
          () async {
            await expectLater(
              owned.prepare(request: request),
              throwsFormatException,
            );
            await owned.recoverEmpty();
          },
          getSystemTempDirectory: () => wrapper,
          createDirectory: (value) =>
              value == parent.path ? wrapper : io.createDirectory(value),
        );
        expect(calls, 0);
        expect(
          parent
              .listSync(followLinks: false)
              .map((entry) => entry.path)
              .toSet(),
          before,
        );
        expect(owned.cleanupConfirmed, true);
      }
    }
    final target = Directory(c.root);
    final alias = await Link('${f.pair.original.base.path}/protected-tmp-alias')
        .create(target.path);
    var calls = 0;
    final wrapper = _InterceptedDirectory(
      target,
      creating: (_) async {
        calls++;
        throw StateError('No alias creator');
      },
    );
    final owned = ImportedLinkedDartWorkspaceDirectories();
    await IOOverrides.runZoned(
      () async {
        await expectLater(
          owned.prepare(request: request),
          throwsFormatException,
        );
        await owned.recoverEmpty();
      },
      getSystemTempDirectory: () => io.createDirectory(alias.path),
      createDirectory: (value) =>
          value == target.path ? wrapper : io.createDirectory(value),
    );
    expect(calls, 0);
    expect(owned.cleanupConfirmed, true);
  });
  test(
    'workspace admission cannot be reused for a different diagnostic request',
    () async {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      await owned.prepare(request: nativeDiagnostic());
      final container = owned.transport.parent;
      addTearDown(() async {
        if (await container.exists()) await container.delete(recursive: true);
      });
      final request = nativeDiagnostic(runId: 'c');
      final assets = {for (final name in sdkAssets) name: '# fixed source\n'};
      expect(
        () => owned.launch(
          request: request,
          nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          assets: assets,
          budgetMilliseconds: 30000,
        ),
        throwsStateError,
      );
      await expectLater(
        owned.populateTransport(
          request: request,
          nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          assets: assets,
          budgetMilliseconds: 30000,
        ),
        throwsStateError,
      );
      expect(await owned.transport.list().isEmpty, true);
      owned.closeEmpty();
      expect(owned.cleanupConfirmed, true);
    },
  );
  test('Stop during temporary parent admission creates no scratch and drains before recovery', () async {
    final io = _PlatformIo(), root = f.pair.original.base;
    final entered = Completer<void>(), release = Completer<void>();
    final owned = ImportedLinkedDartWorkspaceDirectories();
    var calls = 0;
    final wrapper = _InterceptedDirectory(
      root,
      resolving: () async {
        entered.complete();
        await release.future;
        return root.resolveSymbolicLinks();
      },
      creating: (_) async {
        calls++;
        throw StateError('No stopped creator');
      },
    );
    await IOOverrides.runZoned(
      () async {
        final failed = expectLater(
          owned.prepare(request: nativeDiagnostic()),
          throwsStateError,
        );
        await entered.future;
        owned.stop();
        var recovered = false;
        final recovery = owned.recoverEmpty().then((_) {
          recovered = true;
        });
        await Future<void>.delayed(Duration.zero);
        expect(recovered, false);
        release.complete();
        await failed;
        await recovery;
        expect(calls, 0);
        expect(owned.cleanupConfirmed, true);
      },
      getSystemTempDirectory: () => wrapper,
      createDirectory: (value) =>
          value == root.path ? wrapper : io.createDirectory(value),
    );
  });
  test('retargeted admitted parent refuses before creation and closes its held handle', () async {
    final root = await Directory('${f.pair.original.base.path}/pinned-parent')
        .create();
    final moved = Directory('${root.path}-original');
    var calls = 0;
    final io = _PlatformIo();
    final owned = ImportedLinkedDartWorkspaceDirectories(
      afterParentPinForTesting: (_) {
        root.renameSync(moved.path);
        root.createSync();
        File('${root.path}/replacement-canary').writeAsStringSync('keep');
      },
    );
    final wrapper = _InterceptedDirectory(
      root,
      creating: (_) async {
        calls++;
        throw StateError('No retargeted creator');
      },
    );
    await IOOverrides.runZoned(
      () async {
        await expectLater(
          owned.prepare(request: nativeDiagnostic()),
          throwsA(isA<FormatException>()),
        );
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
        expect(calls, 0);
        expect(moved.listSync(), isEmpty);
        expect(
          File('${root.path}/replacement-canary').readAsStringSync(),
          'keep',
        );
        expect(root.listSync().length, 1);
      },
      getSystemTempDirectory: () => root,
      createDirectory: (value) =>
          value == root.path ? wrapper : io.createDirectory(value),
    );
  });

  test(
    'Stop after parent pin closes the handle without creating scratch',
    () async {
      final root = await Directory('${f.pair.original.base.path}/pin-stop')
          .create();
      late ImportedLinkedDartWorkspaceDirectories owned;
      var closes = 0;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterParentPinForTesting: (_) => owned.stop(),
        afterParentCloseForTesting: (_) => closes++,
      );
      await IOOverrides.runZoned(() async {
        await expectLater(
          owned.prepare(request: nativeDiagnostic()),
          throwsStateError,
        );
        await owned.recoverEmpty();
        await owned.recoverEmpty();
        expect(closes, 1);
        expect(root.listSync(), isEmpty);
        expect(owned.cleanupConfirmed, true);
      }, getSystemTempDirectory: () => root);
    },
  );

  test(
    'native spawn binds one attempt to request issuer Stop and deadline',
    () async {
      final request = nativeDiagnostic(), issuer = Object();
      var now = Duration.zero, calls = 0;
      ImportedLinkedDartSpawnAttempt make() => ImportedLinkedDartSpawnAttempt(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        pollExit: (_) {
          calls++;
          return 0;
        },
        signalChild: (_, _) {
          calls++;
        },
        clockForTesting: () => now,
      );
      for (final variant in ['issuer', 'request', 'stop', 'deadline']) {
        now = Duration.zero;
        final value = make();
        if (variant == 'stop') value.stop();
        if (variant == 'deadline') now = const Duration(seconds: 30);
        expect(
          () => value.begin(
            request: variant == 'request'
                ? nativeDiagnostic(runId: 'c')
                : request,
            issuer: variant == 'issuer' ? Object() : issuer,
          ),
          throwsStateError,
        );
        await value.settle();
        expect(value.processSettled, true);
      }
      expect(calls, 0);
      now = Duration.zero;
      final value = make()..begin(request: request, issuer: issuer);
      expect(
        () => value.begin(request: request, issuer: issuer),
        throwsStateError,
      );
      value.observeResult(code: 2, childPid: 0);
      await value.settle();
      expect(value.processSettled, true);
      expect(value.authorizesExecution, false);
      expect(calls, 0);
    },
  );

  test(
    'native unknown PID publication never signals and settlement cannot renew',
    () async {
      final request = nativeDiagnostic(), issuer = Object();
      for (final fault in [
        'missing-return',
        'zero',
        'init',
        'own-pid',
        'overflow',
        'error-with-pid',
      ]) {
        var calls = 0;
        final value = ImportedLinkedDartSpawnAttempt(
          request: request,
          issuer: issuer,
          checkOwner: () {},
          pollExit: (_) {
            calls++;
            return null;
          },
          signalChild: (_, _) {
            calls++;
          },
        );
        value.begin(request: request, issuer: issuer);
        if (fault != 'missing-return') {
          expect(
            () => value.observeResult(
              code: fault == 'error-with-pid' ? 2 : 0,
              childPid: switch (fault) {
                'zero' => 0,
                'init' => 1,
                'own-pid' => pid,
                'overflow' => 0xffffffff,
                _ => 424242,
              },
            ),
            throwsStateError,
          );
        }
        final first = value.settle(), second = value.settle();
        expect(identical(first, second), true);
        await expectLater(first, throwsStateError);
        expect(value.ownershipUnknown, true);
        expect(value.processSettled, false);
        expect(calls, 0);
      }
    },
  );

  test('native settlement retains PID after Stop and requires terminal wait status', () async {
    final request = nativeDiagnostic(), issuer = Object();
    for (final status in [0, 7 << 8, 15, 0x7f, 0xffff, -1]) {
      final signals = <int>[];
      final value = ImportedLinkedDartSpawnAttempt(
        request: request,
        issuer: issuer,
        checkOwner: () {
          throw StateError('Owner stopped');
        },
        pollExit: (child) {
          expect(child, 424242);
          return status;
        },
        signalChild: (_, signal) => signals.add(signal),
      );
      // Retained PID publication must not call current-owner/Stop checks.
      final active = ImportedLinkedDartSpawnAttempt(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        pollExit: (child) {
          expect(child, 424242);
          return status;
        },
        signalChild: (_, signal) => signals.add(signal),
      );
      expect(
        () => value.begin(request: request, issuer: issuer),
        throwsStateError,
      );
      active.begin(request: request, issuer: issuer);
      active.stop();
      active.observeResult(code: 0, childPid: 424242);
      expect(
        () => active.observeGroup(childPid: 424243, observedGroup: 424242),
        throwsStateError,
      );
      expect(
        () => active.observeGroup(childPid: 424242, observedGroup: 1),
        throwsStateError,
      );
      active.observeGroup(childPid: 424242, observedGroup: 424242);
      expect(active.groupVerified, true);
      if ([0, 7 << 8, 15].contains(status)) {
        await active.settle();
        expect(active.processSettled, true);
        expect(active.exitStatus, status);
      } else {
        await expectLater(active.settle(), throwsStateError);
        expect(active.processSettled, false);
      }
      expect(signals, isEmpty);
    }
  });

  test('native drain checks wait ownership before signalling and ignores Stop for cleanup', () async {
    final request = nativeDiagnostic(), issuer = Object();
    final signals = <(int, int)>[];
    var now = Duration.zero;
    final value = ImportedLinkedDartSpawnAttempt(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      pollExit: (_) => signals.length == 2 ? 9 : null,
      signalChild: (child, signal) => signals.add((child, signal)),
      clockForTesting: () => now,
      delayForTesting: (d) async {
        now += d;
      },
    );
    value.begin(request: request, issuer: issuer);
    value.observeResult(code: 0, childPid: 424242);
    value.stop();
    await value.settle();
    expect(signals, [(424242, 15), (424242, 9)]);
    expect(now, const Duration(milliseconds: 500));
    expect(value.processSettled, true);
    final lost = ImportedLinkedDartSpawnAttempt(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      pollExit: (_) => throw StateError('ECHILD'),
      signalChild: (child, signal) => signals.add((child, signal)),
    );
    lost.begin(request: request, issuer: issuer);
    lost.observeResult(code: 0, childPid: 424243);
    await expectLater(lost.settle(), throwsStateError);
    expect(signals.length, 2);
    expect(lost.ownershipUnknown, true);
    var failedSignals = 0;
    final failedSignal = ImportedLinkedDartSpawnAttempt(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      pollExit: (_) => null,
      signalChild: (_, _) {
        failedSignals++;
        throw StateError('Native signal failed');
      },
    );
    failedSignal.begin(request: request, issuer: issuer);
    failedSignal.observeResult(code: 0, childPid: 424244);
    await expectLater(failedSignal.settle(), throwsStateError);
    await expectLater(failedSignal.settle(), throwsStateError);
    expect(failedSignals, 1);
    expect(failedSignal.ownershipUnknown, true);
    expect(failedSignal.processSettled, false);
  });

  test('native unsuccessful drain has one shared cleanup budget and cannot restart', () async {
    final request = nativeDiagnostic(), issuer = Object();
    var now = Duration.zero, polls = 0;
    final signals = <(int, int)>[];
    late ImportedLinkedDartSpawnAttempt value;
    Future<void>? reentered;
    value = ImportedLinkedDartSpawnAttempt(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      pollExit: (_) {
        polls++;
        reentered ??= value.settle();
        return null;
      },
      signalChild: (child, signal) => signals.add((child, signal)),
      clockForTesting: () => now,
      delayForTesting: (d) async {
        now += d;
      },
    );
    value.begin(request: request, issuer: issuer);
    value.observeResult(code: 0, childPid: 424242);
    final first = value.settle();
    await expectLater(first, throwsStateError);
    expect(identical(first, reentered), true);
    expect(now, const Duration(milliseconds: 2500));
    expect(signals, [(424242, 15), (424242, 9)]);
    final before = polls;
    await expectLater(value.settle(), throwsStateError);
    expect(polls, before);
    expect(value.processSettled, false);
    expect(value.ownershipUnknown, true);
  });

  test(
    'fresh observer resources own six pipes and opaque setup without execution',
    () {
      final resources = ImportedLinkedDartObserverResources.forTesting(
        request: nativeDiagnostic(),
        issuer: Object(),
        checkOwner: () {},
      );
      addTearDown(() {
        if (!resources.cleanupConfirmed) resources.close();
      });
      resources.prepare();
      resources.verify();
      expect(resources.prepared, true);
      expect(resources.authorizesExecution, false);
      final endpoints = resources.endpointsForTesting;
      expect(endpoints.length, 6);
      expect(endpoints.toSet().length, 6);
      expect(resources.prepare, throwsStateError);
      expect(resources.prepared, false);
      resources.close();
      resources.close();
      expect(resources.cleanupConfirmed, true);
      expect(resources.verify, throwsStateError);
      for (final fd in endpoints) {
        expect(_NativeRoleFixture.flags(fd, 1), -1);
      }
    },
  );

  test(
    'fresh observer resources retain and drain partial Stop and setup failures',
    () {
      for (final phase in ['before', 'pipe', 'attrs-stop', 'attrs-throw']) {
        late ImportedLinkedDartObserverResources resources;
        var visited = false;
        resources = ImportedLinkedDartObserverResources.forTesting(
          request: nativeDiagnostic(),
          issuer: Object(),
          checkOwner: () {
            if (phase == 'before') {
              visited = true;
              resources.stop();
            }
          },
          afterPipeForTesting: (_, _) {
            if (phase == 'pipe') {
              visited = true;
              resources.stop();
            }
          },
          beforeSetupOperationForTesting: (name) {
            if (name == 'attrs-init' && phase.startsWith('attrs-')) {
              visited = true;
              if (phase == 'attrs-throw') {
                throw StateError('Known partial setup');
              }
              resources.stop();
            }
          },
        );
        addTearDown(() {
          if (!resources.cleanupConfirmed) resources.close();
        });
        expect(resources.prepare, throwsStateError);
        expect(visited, true, reason: phase);
        expect(resources.prepared, false);
        final endpoints = resources.endpointsForTesting;
        expect(
          endpoints.length,
          phase == 'before'
              ? 0
              : phase == 'pipe'
              ? 2
              : 6,
        );
        resources.close();
        resources.close();
        expect(resources.cleanupConfirmed, true);
        for (final fd in endpoints) {
          expect(_NativeRoleFixture.flags(fd, 1), -1);
        }
      }
    },
  );

  test('fresh observer descriptor roles install only fixed actions and preserve borrowed parents', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final calls = <String>[];
    final resources = ImportedLinkedDartObserverResources.forTesting(
      request: nativeDiagnostic(),
      issuer: Object(),
      checkOwner: () {},
      beforeSetupOperationForTesting: calls.add,
    );
    addTearDown(() {
      if (!resources.cleanupConfirmed) resources.close();
    });
    resources.prepare();
    resources.installDescriptorsForTesting(
      workspace: f.workspace,
      transport: f.transport,
    );
    resources.verify();
    expect(resources.descriptorsInstalled, true);
    expect(resources.actionMutationCount, 10);
    expect(resources.authorizesExecution, false);
    expect(calls.skip(4), [
      'dup-91',
      'dup-90',
      'dup-0',
      'dup-1',
      'dup-2',
      'close-91',
      'close-90',
      'close-0',
      'close-1',
      'close-2',
    ]);
    expect(
      () => resources.installDescriptorsForTesting(
        workspace: f.workspace,
        transport: f.transport,
      ),
      throwsStateError,
    );
    expect(resources.descriptorsInstalled, false);
    resources.close();
    expect(resources.cleanupConfirmed, true);
    expect(_NativeRoleFixture.flags(f.workspace, 1), greaterThanOrEqualTo(0));
    expect(_NativeRoleFixture.flags(f.transport, 1), greaterThanOrEqualTo(0));
  });

  test(
    'fresh observer descriptor snapshot rejects changed parent metadata',
    () {
      final f = _NativeRoleFixture();
      addTearDown(f.close);
      final resources = ImportedLinkedDartObserverResources.forTesting(
        request: nativeDiagnostic(),
        issuer: Object(),
        checkOwner: () {},
      );
      addTearDown(() {
        if (!resources.cleanupConfirmed) resources.close();
      });
      resources.prepare();
      resources.installDescriptorsForTesting(
        workspace: f.workspace,
        transport: f.transport,
      );
      resources.verify();
      File('${f.root.path}/transport/changed').writeAsStringSync('changed');
      expect(resources.verify, throwsStateError);
      expect(resources.descriptorsInstalled, false);
      resources.close();
      expect(resources.cleanupConfirmed, true);
    },
  );

  test('fresh observer descriptor Stop and swallowed replay refuse the next action', () {
    for (final phase in ['stop', 'replay']) {
      final f = _NativeRoleFixture();
      addTearDown(f.close);
      late ImportedLinkedDartObserverResources resources;
      var visited = false, refused = false;
      resources = ImportedLinkedDartObserverResources.forTesting(
        request: nativeDiagnostic(),
        issuer: Object(),
        checkOwner: () {},
        beforeSetupOperationForTesting: (name) {
          if (name == 'dup-0') {
            visited = true;
            if (phase == 'stop') {
              resources.stop();
            } else {
              try {
                resources.installDescriptorsForTesting(
                  workspace: f.workspace,
                  transport: f.transport,
                );
              } on StateError {
                refused = true;
              }
            }
          }
        },
      );
      addTearDown(() {
        if (!resources.cleanupConfirmed) resources.close();
      });
      resources.prepare();
      expect(
        () => resources.installDescriptorsForTesting(
          workspace: f.workspace,
          transport: f.transport,
        ),
        throwsStateError,
      );
      expect(visited, true);
      expect(refused, phase == 'replay');
      expect(resources.actionMutationCount, 2);
      expect(resources.descriptorsInstalled, false);
      resources.close();
      expect(resources.cleanupConfirmed, true);
      expect(_NativeRoleFixture.flags(f.workspace, 1), greaterThanOrEqualTo(0));
      expect(_NativeRoleFixture.flags(f.transport, 1), greaterThanOrEqualTo(0));
    }
  });

  test(
    'fresh observer resources swallowed owner replay cannot create pipes',
    () {
      late ImportedLinkedDartObserverResources resources;
      var calls = 0, refused = false;
      resources = ImportedLinkedDartObserverResources.forTesting(
        request: nativeDiagnostic(),
        issuer: Object(),
        checkOwner: () {
          calls++;
          try {
            resources.prepare();
          } on StateError {
            refused = true;
          }
        },
      );
      expect(resources.prepare, throwsStateError);
      expect(calls, 1);
      expect(refused, true);
      expect(resources.endpointsForTesting, isEmpty);
      expect(resources.prepared, false);
      resources.close();
      expect(resources.cleanupConfirmed, true);
    },
  );

  test('native opaque setup configures only close-default attributes and retires once', () {
    final request = nativeDiagnostic(), issuer = Object();
    final calls = <String>[];
    for (var i = 0; i < 12; i++) {
      final setup = ImportedLinkedDartSpawnSetup(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        failureForTesting: (name) {
          calls.add(name);
          return null;
        },
      );
      setup.prepare(request: request, issuer: issuer);
      expect(setup.prepared, true);
      expect(setup.authorizesExecution, false);
      setup.close();
      setup.close();
      expect(setup.cleanupConfirmed, true);
      expect(setup.prepared, false);
    }
    expect(
      calls,
      List.generate(
        12,
        (_) => [
          'actions-init',
          'attrs-init',
          'attrs-flags',
          'attrs-group',
          'attrs-destroy',
          'actions-destroy',
        ],
      ).expand((e) => e).toList(),
    );
  });

  test(
    'native opaque setup swallowed prepare reentry revokes outer configuration',
    () {
      final request = nativeDiagnostic(), issuer = Object();
      for (final phase in ['first-owner', 'after-actions', 'before-attrs']) {
        late ImportedLinkedDartSpawnSetup setup;
        var checks = 0, nestedRefused = false;
        final calls = <String>[];
        void reenter() {
          try {
            setup.prepare(request: request, issuer: issuer);
          } on StateError {
            nestedRefused = true;
          }
        }

        setup = ImportedLinkedDartSpawnSetup(
          request: request,
          issuer: issuer,
          checkOwner: () {
            checks++;
            if (phase == 'first-owner' && checks == 1 ||
                phase == 'after-actions' && checks == 4) {
              reenter();
            }
          },
          beforeOperationForTesting: (name) {
            if (phase == 'before-attrs' && name == 'attrs-init') reenter();
          },
          failureForTesting: (name) {
            calls.add(name);
            return null;
          },
        );
        addTearDown(() {
          if (!setup.cleanupConfirmed) setup.close();
        });
        expect(
          () => setup.prepare(request: request, issuer: issuer),
          throwsStateError,
        );
        expect(nestedRefused, true);
        expect(setup.prepared, false);
        expect(setup.descriptorsInstalled, false);
        expect(setup.actionMutationCount, 0);
        expect(calls, phase == 'first-owner' ? isEmpty : ['actions-init']);
        setup.close();
        setup.close();
        expect(setup.cleanupConfirmed, true);
        expect(
          calls,
          phase == 'first-owner'
              ? isEmpty
              : ['actions-init', 'actions-destroy'],
        );
      }
    },
  );

  test('native opaque setup rejects stale ownership and Stop before any allocation', () {
    final request = nativeDiagnostic(), issuer = Object();
    for (final fault in ['issuer', 'request', 'stop', 'owner']) {
      final calls = <String>[];
      final setup = ImportedLinkedDartSpawnSetup(
        request: request,
        issuer: issuer,
        checkOwner: () {
          if (fault == 'owner') throw StateError('Owner revoked');
        },
        failureForTesting: (name) {
          calls.add(name);
          return null;
        },
      );
      if (fault == 'stop') setup.stop();
      expect(
        () => setup.prepare(
          request: fault == 'request' ? nativeDiagnostic(runId: 'c') : request,
          issuer: fault == 'issuer' ? Object() : issuer,
        ),
        throwsStateError,
      );
      setup.close();
      expect(setup.cleanupConfirmed, true);
      expect(calls, isEmpty);
    }
  });

  test('native opaque partial Stop drains initialized resources without owner rechecks', () {
    final request = nativeDiagnostic(), issuer = Object();
    for (final phase in [
      'actions-init',
      'attrs-init',
      'attrs-flags',
      'attrs-group',
    ]) {
      final calls = <String>[];
      var ownerRevoked = false;
      late ImportedLinkedDartSpawnSetup setup;
      setup = ImportedLinkedDartSpawnSetup(
        request: request,
        issuer: issuer,
        checkOwner: () {
          if (ownerRevoked) throw StateError('No current owner IO');
        },
        beforeOperationForTesting: (name) {
          if (name == phase) {
            ownerRevoked = true;
            setup.stop();
          }
        },
        failureForTesting: (name) {
          calls.add(name);
          return null;
        },
      );
      expect(
        () => setup.prepare(request: request, issuer: issuer),
        throwsStateError,
      );
      setup.close();
      setup.close();
      expect(setup.cleanupConfirmed, true);
      final expected = switch (phase) {
        'actions-init' => <String>[],
        'attrs-init' => ['actions-init', 'actions-destroy'],
        'attrs-group' => [
          'actions-init',
          'attrs-init',
          'attrs-flags',
          'attrs-destroy',
          'actions-destroy',
        ],
        _ => ['actions-init', 'attrs-init', 'attrs-destroy', 'actions-destroy'],
      };
      expect(calls, expected);
    }
  });

  test(
    'native configuration faults retain only initialized cleanup authority',
    () {
      final request = nativeDiagnostic(), issuer = Object();
      for (final phase in ['attrs-flags', 'attrs-group']) {
        final calls = <String>[];
        final setup = ImportedLinkedDartSpawnSetup(
          request: request,
          issuer: issuer,
          checkOwner: () {},
          failureForTesting: (name) {
            calls.add(name);
            return name == phase ? 22 : null;
          },
        );
        expect(
          () => setup.prepare(request: request, issuer: issuer),
          throwsStateError,
        );
        expect(setup.prepared, false);
        setup.close();
        expect(calls.sublist(calls.length - 2), [
          'attrs-destroy',
          'actions-destroy',
        ]);
        expect(setup.cleanupConfirmed, true);
        expect(
          () => setup.prepare(request: request, issuer: issuer),
          throwsStateError,
        );
      }
    },
  );

  test(
    'native uncertain init never destroys or recaptures that opaque lifetime',
    () {
      final request = nativeDiagnostic(), issuer = Object();
      for (final phase in ['actions-init', 'attrs-init']) {
        final calls = <String>[];
        final setup = ImportedLinkedDartSpawnSetup(
          request: request,
          issuer: issuer,
          checkOwner: () {},
          failureForTesting: (name) {
            calls.add(name);
            return name == phase ? 12 : null;
          },
        );
        expect(
          () => setup.prepare(request: request, issuer: issuer),
          throwsStateError,
        );
        expect(setup.close, throwsStateError);
        final first = List<String>.of(calls);
        expect(setup.close, throwsStateError);
        expect(calls, first);
        expect(
          calls.contains(
            phase == 'actions-init' ? 'actions-destroy' : 'attrs-destroy',
          ),
          false,
        );
        expect(setup.cleanupConfirmed, false);
        expect(
          () => setup.prepare(request: request, issuer: issuer),
          throwsStateError,
        );
      }
    },
  );

  test(
    'native uncertain destructor drains other handles once and never retries',
    () {
      final request = nativeDiagnostic(), issuer = Object();
      for (final phase in ['attrs-destroy', 'actions-destroy']) {
        final calls = <String>[];
        final setup = ImportedLinkedDartSpawnSetup(
          request: request,
          issuer: issuer,
          checkOwner: () {},
          failureForTesting: (name) {
            calls.add(name);
            return name == phase ? 22 : null;
          },
        );
        setup.prepare(request: request, issuer: issuer);
        expect(setup.close, throwsStateError);
        expect(calls.sublist(calls.length - 2), [
          'attrs-destroy',
          'actions-destroy',
        ]);
        final first = List<String>.of(calls);
        expect(setup.close, throwsStateError);
        expect(calls, first);
        expect(setup.cleanupConfirmed, false);
        expect(setup.prepared, false);
      }
    },
  );

  test('native callbacks cannot revive stopped admission or configure retired handles', () async {
    final request = nativeDiagnostic(), issuer = Object();
    late ImportedLinkedDartSpawnAttempt attempt;
    attempt = ImportedLinkedDartSpawnAttempt(
      request: request,
      issuer: issuer,
      checkOwner: () => attempt.stop(),
      pollExit: (_) => throw StateError('No wait'),
      signalChild: (_, _) => throw StateError('No signal'),
    );
    expect(
      () => attempt.begin(request: request, issuer: issuer),
      throwsStateError,
    );
    await attempt.settle();
    expect(attempt.processSettled, true);
    for (final via in ['owner', 'failure']) {
      for (final phase in ['attrs-flags', 'attrs-group']) {
        final calls = <String>[];
        var current = '';
        late ImportedLinkedDartSpawnSetup setup;
        setup = ImportedLinkedDartSpawnSetup(
          request: request,
          issuer: issuer,
          beforeOperationForTesting: (name) => current = name,
          checkOwner: () {
            if (via == 'owner' && current == phase) setup.close();
          },
          failureForTesting: (name) {
            calls.add(name);
            if (via == 'failure' && name == phase) setup.close();
            return null;
          },
        );
        expect(
          () => setup.prepare(request: request, issuer: issuer),
          throwsA(
            predicate(
              (e) =>
                  e is StateError &&
                  e.message == 'Native spawn setup inactive.',
            ),
          ),
        );
        expect(setup.cleanupConfirmed, true);
        expect(setup.prepared, false);
        setup.close();
        expect(calls.where((name) => name == 'attrs-destroy').length, 1);
        expect(calls.where((name) => name == 'actions-destroy').length, 1);
        if (via == 'owner') expect(calls.contains(phase), false);
      }
    }
  });

  test('staging descriptor actions retain the original extra parent and reserve FD92 without launching', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final stage = f.directory('stage-parent');
    final request = nativeDiagnostic(), issuer = Object();
    final plan = ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
      request: request,
      issuer: issuer,
      checkOriginalLifetimes: () {},
      workspace: f.workspace,
      transport: f.transport,
      staging: stage,
      input: f.input,
      output: f.output,
      error: f.error,
    );
    final calls = <String>[];
    final setup = ImportedLinkedDartSpawnSetup(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      failureForTesting: (name) {
        calls.add(name);
        return null;
      },
    );
    addTearDown(setup.close);
    setup.prepare(request: request, issuer: issuer);
    setup.installDescriptors(request: request, issuer: issuer, plan: plan);
    expect(plan.childTargets, {0, 1, 2, 90, 91, 92});
    expect(plan.authorizesExecution, false);
    expect(setup.actionMutationCount, 12);
    final actions = calls
        .where((name) => name.startsWith('dup-') || name.startsWith('close-'))
        .toList();
    expect(actions.take(6).every((name) => name.startsWith('dup-')), true);
    expect(actions.skip(6).every((name) => name.startsWith('close-')), true);
    expect(actions.where((name) => name == 'dup-92').length, 1);
    expect(actions.where((name) => name == 'close-92').length, 1);
    setup.close();
    expect(_NativeRoleFixture.flags(stage, 1) & 1, 1);
    expect(setup.cleanupConfirmed, true);
  });

  test('staging descriptor plan refuses parent aliases pipe kinds inherited sources and FD92 collisions', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final stage = f.directory('stage-parent');
    final request = nativeDiagnostic(), issuer = Object();
    ImportedLinkedDartSpawnDescriptorPlan plan({int? parent, int? input}) =>
        ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
          request: request,
          issuer: issuer,
          checkOriginalLifetimes: () {},
          workspace: f.workspace,
          transport: f.transport,
          staging: parent ?? stage,
          input: input ?? f.input,
          output: f.output,
          error: f.error,
        );
    for (final parent in [f.workspace, f.transport, f.input, 0, 90, 91, 92]) {
      expect(() => plan(parent: parent), throwsStateError);
    }
    expect(() => plan(input: 92), throwsStateError);
    final alias = f.openPath(
      '${f.root.path}/workspace',
      0x00100000 | 0x100 | 0x01000000,
    );
    expect(() => plan(parent: alias), throwsStateError);
    expect(_NativeRoleFixture.setFlags(stage, 2, 0), 0);
    try {
      expect(plan, throwsStateError);
    } finally {
      expect(_NativeRoleFixture.setFlags(stage, 2, 1), 0);
    }
  });

  test(
    'fixed native role actions leave original descriptors owned and unchanged',
    () {
      final f = _NativeRoleFixture();
      addTearDown(f.close);
      final request = nativeDiagnostic(), issuer = Object();
      final plan = ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
        request: request,
        issuer: issuer,
        checkOriginalLifetimes: () {},
        workspace: f.workspace,
        transport: f.transport,
        input: f.input,
        output: f.output,
        error: f.error,
      );
      final calls = <String>[];
      final setup = ImportedLinkedDartSpawnSetup(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        failureForTesting: (op) {
          calls.add(op);
          return null;
        },
      );
      setup.prepare(request: request, issuer: issuer);
      setup.installDescriptors(request: request, issuer: issuer, plan: plan);
      expect(setup.descriptorsInstalled, true);
      expect(plan.authorizesExecution, false);
      expect(plan.childTargets, {0, 1, 2, 90, 91});
      expect(calls.skip(4), [
        'dup-91',
        'dup-90',
        'dup-0',
        'dup-1',
        'dup-2',
        'close-91',
        'close-90',
        'close-0',
        'close-1',
        'close-2',
      ]);
      expect(
        () => setup.installDescriptors(
          request: request,
          issuer: issuer,
          plan: plan,
        ),
        throwsStateError,
      );
      setup.close();
      expect(setup.cleanupConfirmed, true);
      for (final fd in f.owned) {
        expect(_NativeRoleFixture.flags(fd, 1) & 1, 1);
      }
    },
  );

  test('native descriptor roles reject aliases kinds access inheritance and target collisions', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final request = nativeDiagnostic(), issuer = Object();
    ImportedLinkedDartSpawnDescriptorPlan plan({
      int? workspace,
      int? transport,
      int? input,
      int? output,
    }) => ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
      request: request,
      issuer: issuer,
      checkOriginalLifetimes: () {},
      workspace: workspace ?? f.workspace,
      transport: transport ?? f.transport,
      input: input ?? f.input,
      output: output ?? f.output,
      error: f.error,
    );
    expect(() => plan(transport: f.workspace), throwsStateError);
    expect(() => plan(workspace: f.input), throwsStateError);
    expect(() => plan(input: f.output), throwsStateError);
    expect(() => plan(output: f.input), throwsStateError);
    expect(() => plan(workspace: 0), throwsStateError);
    expect(() => plan(workspace: 90), throwsStateError);
    expect(() => plan(workspace: 91), throwsStateError);
    final alias = f.openPath(
      '${f.root.path}/workspace',
      0x00100000 | 0x100 | 0x01000000,
    );
    expect(() => plan(transport: alias), throwsStateError);
    expect(_NativeRoleFixture.setFlags(f.input, 2, 0), 0);
    expect(plan, throwsStateError);
    expect(_NativeRoleFixture.setFlags(f.input, 2, 1), 0);
    final original = _NativeRoleFixture.flags(f.input, 3);
    expect(_NativeRoleFixture.setFlags(f.input, 4, original | 4), 0);
    expect(plan, throwsStateError);
    expect(_NativeRoleFixture.setFlags(f.input, 4, original), 0);
    final file = File('${f.root.path}/regular')..writeAsStringSync('keep');
    final regular = f.openPath(file.path, 0x100 | 0x01000000);
    expect(() => plan(input: regular), throwsStateError);
    expect(plan, returnsNormally);
  });

  test(
    'native role action errors are one shot and drain only opaque setup',
    () {
      final f = _NativeRoleFixture();
      addTearDown(f.close);
      final request = nativeDiagnostic(), issuer = Object();
      final plan = ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
        request: request,
        issuer: issuer,
        checkOriginalLifetimes: () {},
        workspace: f.workspace,
        transport: f.transport,
        input: f.input,
        output: f.output,
        error: f.error,
      );
      for (final phase in ['dup-91', 'dup-0', 'close-91', 'close-2']) {
        final calls = <String>[];
        final setup = ImportedLinkedDartSpawnSetup(
          request: request,
          issuer: issuer,
          checkOwner: () {},
          failureForTesting: (op) {
            calls.add(op);
            return op == phase ? 22 : null;
          },
        );
        setup.prepare(request: request, issuer: issuer);
        expect(
          () => setup.installDescriptors(
            request: request,
            issuer: issuer,
            plan: plan,
          ),
          throwsStateError,
        );
        expect(setup.descriptorsInstalled, false);
        final before = List<String>.of(calls);
        expect(
          () => setup.installDescriptors(
            request: request,
            issuer: issuer,
            plan: plan,
          ),
          throwsStateError,
        );
        expect(calls, before);
        setup.close();
        expect(setup.cleanupConfirmed, true);
        for (final fd in f.owned) {
          expect(_NativeRoleFixture.flags(fd, 1), greaterThanOrEqualTo(0));
        }
      }
    },
  );

  test('native roles enforce original lifetime revocation and callback retirement before actions', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final request = nativeDiagnostic(), issuer = Object();
    for (final fault in [
      'revoked',
      'stop',
      'close',
      'same-inode-reuse',
      'wrong-issuer',
      'source-closed',
    ]) {
      var revoked = false;
      final plan = ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
        request: request,
        issuer: issuer,
        checkOriginalLifetimes: () {
          if (revoked) throw StateError('Original lifetime ended');
        },
        workspace: f.workspace,
        transport: f.transport,
        input: f.input,
        output: f.output,
        error: f.error,
      );
      final calls = <String>[];
      late ImportedLinkedDartSpawnSetup setup;
      setup = ImportedLinkedDartSpawnSetup(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        failureForTesting: (op) {
          calls.add(op);
          return null;
        },
        beforeOperationForTesting: (op) {
          if (op == 'dup-91') {
            if (fault == 'revoked') revoked = true;
            if (fault == 'stop') setup.stop();
            if (fault == 'close') setup.close();
            if (fault == 'same-inode-reuse') {
              f.closeOne(f.workspace);
              final reopened = f.openPath(
                '${f.root.path}/workspace',
                0x00100000 | 0x100 | 0x01000000,
              );
              expect(reopened, f.workspace);
              revoked =
                  true; // Same inode/integer, different original lifetime.
            }
            if (fault == 'source-closed') f.closeOne(f.error);
          }
        },
      );
      setup.prepare(request: request, issuer: issuer);
      expect(
        () => setup.installDescriptors(
          request: request,
          issuer: fault == 'wrong-issuer' ? Object() : issuer,
          plan: plan,
        ),
        throwsStateError,
      );
      expect(calls.contains('dup-91'), false);
      setup.close();
      expect(setup.cleanupConfirmed, true);
      if (fault == 'source-closed') {
        break; // Later fixtures must not recapture ended lifetime.
      }
    }
  });

  test('original lifetime callback Stop cannot mutate native actions after source fences', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final request = nativeDiagnostic(), issuer = Object();
    var armed = false;
    late ImportedLinkedDartSpawnSetup setup;
    final plan = ImportedLinkedDartSpawnDescriptorPlan.captureForTesting(
      request: request,
      issuer: issuer,
      checkOriginalLifetimes: () {
        if (armed) setup.stop();
      },
      workspace: f.workspace,
      transport: f.transport,
      input: f.input,
      output: f.output,
      error: f.error,
    );
    setup = ImportedLinkedDartSpawnSetup(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      failureForTesting: (op) {
        if (op == 'dup-91') armed = true;
        return null;
      },
    );
    setup.prepare(request: request, issuer: issuer);
    expect(
      () => setup.installDescriptors(
        request: request,
        issuer: issuer,
        plan: plan,
      ),
      throwsStateError,
    );
    expect(setup.actionMutationCount, 0);
    expect(setup.descriptorsInstalled, false);
    setup.close();
    expect(setup.cleanupConfirmed, true);
    for (final fd in f.owned) {
      expect(_NativeRoleFixture.flags(fd, 1), greaterThanOrEqualTo(0));
    }
  });

  test('owned native pipes register six endpoints with isolated direction flags and close once', () {
    final request = nativeDiagnostic(), issuer = Object();
    final before = <int>[];
    late ImportedLinkedDartOwnedPipes pipes;
    pipes = ImportedLinkedDartOwnedPipes(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      beforeWitnessForTesting: (role) {
        expect(pipes.endpointsForTesting.length, isIn([2, 4, 6]));
      },
      afterCloseForTesting: (_, fd) => before.add(fd),
    );
    pipes.prepare(request: request, issuer: issuer);
    expect(pipes.prepared, true);
    expect(pipes.authorizesExecution, false);
    final ends = pipes.endpointsForTesting;
    expect(ends.length, 6);
    expect(ends.toSet().length, 6);
    for (var i = 0; i < 6; i++) {
      expect(_NativeRoleFixture.flags(ends[i], 1) & 1, 1);
      expect(
        _NativeRoleFixture.flags(ends[i], 3) & 4 != 0,
        ![0, 3, 5].contains(i),
      );
    }
    pipes.stop();
    pipes.close();
    pipes.close();
    expect(pipes.cleanupConfirmed, true);
    expect(before, ends.reversed.toList());
    for (final fd in ends) {
      expect(_NativeRoleFixture.flags(fd, 1), -1);
    }
  });

  test('owned native pipe Stop before creation and after publication retains safe cleanup', () {
    final request = nativeDiagnostic(), issuer = Object();
    for (final phase in ['before', 'after', 'witness']) {
      var creations = 0;
      late ImportedLinkedDartOwnedPipes pipes;
      pipes = ImportedLinkedDartOwnedPipes(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        pipeForTesting: (p) {
          creations++;
          return _NativeRoleFixture.pipe(p);
        },
        afterPipeForTesting: (_, _) {
          if (phase == 'after') pipes.stop();
        },
        beforeWitnessForTesting: (_) {
          if (phase == 'witness') pipes.stop();
        },
      );
      if (phase == 'before') pipes.stop();
      expect(
        () => pipes.prepare(request: request, issuer: issuer),
        throwsStateError,
      );
      pipes.close();
      expect(pipes.cleanupConfirmed, true);
      expect(creations, phase == 'before' ? 0 : 1);
    }
  });

  test('owned native pipe unknown first witness never recaptures and known mate drains', () {
    final request = nativeDiagnostic(), issuer = Object();
    late List<int> pair;
    final closed = <int>[];
    final pipes = ImportedLinkedDartOwnedPipes(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      afterPipeForTesting: (_, fds) => pair = fds,
      beforeWitnessForTesting: (role) {
        if (role == 'input-read') throw StateError('First fstat unavailable');
      },
      afterCloseForTesting: (_, fd) => closed.add(fd),
    );
    expect(
      () => pipes.prepare(request: request, issuer: issuer),
      throwsStateError,
    );
    expect(pipes.close, throwsStateError);
    expect(closed, [pair[1]]);
    expect(_NativeRoleFixture.flags(pair[0], 1), greaterThanOrEqualTo(0));
    expect(pipes.close, throwsStateError);
    expect(closed.length, 1);
    expect(pipes.cleanupConfirmed, false);
    expect(
      _NativeRoleFixture.closeFd(pair[0]),
      0,
    ); // Harness owns original unseen endpoint.
  });

  test('owned pipe failed partial return and unknown syscall retain reported identities', () {
    final request = nativeDiagnostic(), issuer = Object();
    for (final fault in [
      'empty-error',
      'partial',
      'throw',
      'duplicate',
      'standard-fd',
    ]) {
      final actual = <int>[];
      final pipes = ImportedLinkedDartOwnedPipes(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        pipeForTesting: (p) {
          if (fault == 'empty-error') return -1;
          expect(_NativeRoleFixture.pipe(p), 0);
          actual.addAll([p[0], p[1]]);
          if (fault == 'partial') {
            p[1] = -1;
            return -1;
          }
          if (fault == 'throw') throw StateError('Unknown native return');
          if (fault == 'duplicate') p[1] = p[0];
          if (fault == 'standard-fd') p[0] = 0;
          return 0;
        },
      );
      final standard = _NativeRoleFixture.flags(0, 1);
      expect(
        () => pipes.prepare(request: request, issuer: issuer),
        throwsStateError,
      );
      if (fault == 'empty-error') {
        pipes.close();
        expect(pipes.cleanupConfirmed, true);
      } else {
        expect(pipes.close, throwsStateError);
        expect(pipes.close, throwsStateError);
        expect(pipes.cleanupConfirmed, false);
      }
      expect(_NativeRoleFixture.flags(0, 1), standard);
      for (final fd in actual) {
        expect(_NativeRoleFixture.flags(fd, 1), greaterThanOrEqualTo(0));
        expect(_NativeRoleFixture.closeFd(fd), 0);
      }
    }
  });

  test('owned pipe same-inode descriptor replacement after close is never closed again', () {
    final request = nativeDiagnostic(), issuer = Object();
    final lib = DynamicLibrary.process();
    final dup = lib
        .lookupFunction<
          Int32 Function(Int32, Int32, VarArgs<(Int32,)>),
          int Function(int, int, int)
        >('fcntl');
    final dup2 = lib
        .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
          'dup2',
        );
    int? held, replacement;
    final pipes = ImportedLinkedDartOwnedPipes(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      afterCloseForTesting: (role, fd) {
        if (role != 'input-read') return;
        expect(dup2(held!, fd), fd);
        replacement = fd;
        expect(_NativeRoleFixture.setFlags(fd, 2, 1), 0);
      },
    );
    pipes.prepare(request: request, issuer: issuer);
    held = dup(pipes.endpointsForTesting[0], 0, 100);
    expect(held, greaterThanOrEqualTo(100));
    try {
      expect(pipes.close, throwsStateError);
      expect(replacement, isNotNull);
      expect(pipes.cleanupConfirmed, false);
      expect(pipes.close, throwsStateError);
      expect(
        _NativeRoleFixture.flags(replacement!, 1),
        greaterThanOrEqualTo(0),
      );
    } finally {
      if (replacement != null) {
        expect(_NativeRoleFixture.closeFd(replacement!), 0);
      }
      expect(_NativeRoleFixture.closeFd(held), 0);
    }
  });

  test(
    'owned pipe owner callback retirement cannot revive native preparation',
    () {
      final request = nativeDiagnostic(), issuer = Object();
      var calls = 0;
      late ImportedLinkedDartOwnedPipes pipes;
      pipes = ImportedLinkedDartOwnedPipes(
        request: request,
        issuer: issuer,
        checkOwner: () => pipes.close(),
        pipeForTesting: (p) {
          calls++;
          return _NativeRoleFixture.pipe(p);
        },
      );
      expect(
        () => pipes.prepare(request: request, issuer: issuer),
        throwsStateError,
      );
      expect(calls, 0);
      expect(pipes.cleanupConfirmed, true);
    },
  );

  test('owned pipe swallowed owner reentry revokes creation and later flag mutation', () {
    final request = nativeDiagnostic(), issuer = Object();
    for (final trigger in [1, 4]) {
      var checks = 0, creations = 0, nestedRefused = false;
      final closed = <int>[];
      late ImportedLinkedDartOwnedPipes pipes;
      pipes = ImportedLinkedDartOwnedPipes(
        request: request,
        issuer: issuer,
        checkOwner: () {
          checks++;
          if (checks == trigger) {
            try {
              pipes.prepare(request: request, issuer: issuer);
            } on StateError {
              nestedRefused = true;
            }
          }
        },
        pipeForTesting: (slot) {
          creations++;
          return _NativeRoleFixture.pipe(slot);
        },
        afterCloseForTesting: (_, fd) => closed.add(fd),
      );
      addTearDown(() {
        if (!pipes.cleanupConfirmed) pipes.close();
      });
      expect(
        () => pipes.prepare(request: request, issuer: issuer),
        throwsStateError,
      );
      expect(nestedRefused, true);
      expect(creations, trigger == 1 ? 0 : 1);
      expect(pipes.prepared, false);
      final endpoints = pipes.endpointsForTesting;
      for (final fd in endpoints) {
        expect(_NativeRoleFixture.flags(fd, 1), 0); // No CLOEXEC mutation.
        expect(
          _NativeRoleFixture.flags(fd, 3) & 4,
          0,
        ); // No nonblocking mutation.
      }
      pipes.close();
      pipes.close();
      expect(pipes.cleanupConfirmed, true);
      expect(closed, endpoints.reversed.toList());
      expect(closed.toSet().length, closed.length);
      for (final fd in endpoints) {
        expect(_NativeRoleFixture.flags(fd, 1), -1);
      }
    }
  });

  test('owned pipe retirement during native publication never claims cleanup or adopts late FDs', () {
    final request = nativeDiagnostic(), issuer = Object();
    final actual = <int>[];
    late ImportedLinkedDartOwnedPipes pipes;
    pipes = ImportedLinkedDartOwnedPipes(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      pipeForTesting: (p) {
        expect(_NativeRoleFixture.pipe(p), 0);
        actual.addAll([p[0], p[1]]);
        expect(pipes.close, throwsStateError);
        expect(pipes.cleanupConfirmed, false);
        return 0;
      },
    );
    expect(
      () => pipes.prepare(request: request, issuer: issuer),
      throwsStateError,
    );
    expect(pipes.endpointsForTesting, actual);
    expect(pipes.close, throwsStateError);
    expect(pipes.cleanupConfirmed, false);
    for (final fd in actual) {
      expect(_NativeRoleFixture.flags(fd, 1), greaterThanOrEqualTo(0));
      expect(_NativeRoleFixture.closeFd(fd), 0);
    }
  });

  test('original directory and pipe handoff installs fixed actions only while live', () async {
    final request = nativeDiagnostic();
    final flags = DynamicLibrary.process()
        .lookupFunction<
          Int32 Function(Int32, Int32, VarArgs<()>),
          int Function(int, int)
        >('fcntl');
    int census() => [
      for (var fd = 0; fd < 4096; fd++)
        if (flags(fd, 1) >= 0) fd,
    ].length;
    final before = census();
    for (var i = 0; i < 3; i++) {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      late ImportedLinkedDartOriginalHandoff saved;
      var callbacks = 0;
      await owned.prepareWithOriginalHandoffForTesting(
        request: request,
        handoff: (borrow) async {
          callbacks++;
          saved = borrow;
          borrow.verify();
          expect(borrow.authorizesExecution, false);
          expect(borrow.descriptorsInstalled, false);
          borrow.installFixedActions();
          expect(borrow.descriptorsInstalled, true);
          expect(borrow.installFixedActions, throwsStateError);
        },
      );
      expect(callbacks, 1);
      expect(saved.verify, throwsStateError);
      expect(saved.installFixedActions, throwsStateError);
      await expectLater(
        owned.prepareWithOriginalHandoffForTesting(
          request: request,
          handoff: (_) async {
            callbacks++;
          },
        ),
        throwsStateError,
      );
      owned.closeEmpty();
      expect(owned.cleanupConfirmed, true);
      expect(callbacks, 1);
    }
    expect(census(), before);
  });

  test(
    'Stop revokes original handle borrow before draining settled preparation',
    () async {
      final owned = ImportedLinkedDartWorkspaceDirectories();
      final entered = Completer<void>(), release = Completer<void>();
      late ImportedLinkedDartOriginalHandoff saved;
      final failed = expectLater(
        owned.prepareWithOriginalHandoffForTesting(
          request: nativeDiagnostic(),
          handoff: (borrow) async {
            saved = borrow;
            borrow.verify();
            entered.complete();
            await release.future;
            expect(borrow.verify, throwsStateError);
          },
        ),
        throwsStateError,
      );
      await entered.future;
      owned.stop();
      expect(saved.installFixedActions, throwsStateError);
      var recovered = false;
      final recovery = owned.recoverEmpty().then((_) {
        recovered = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(recovered, false);
      release.complete();
      await failed;
      await recovery;
      expect(owned.cleanupConfirmed, true);
      expect(saved.verify, throwsStateError);
    },
  );

  test('failed original handoff callback preserves revocation and drains all known resources', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late ImportedLinkedDartOriginalHandoff saved;
    await expectLater(
      owned.prepareWithOriginalHandoffForTesting(
        request: nativeDiagnostic(),
        handoff: (borrow) async {
          saved = borrow;
          borrow.installFixedActions();
          throw StateError('Injected callback failure');
        },
      ),
      throwsStateError,
    );
    expect(saved.verify, throwsStateError);
    expect(saved.installFixedActions, throwsStateError);
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('retargeted original handoff refuses success and preserves both workspace trees', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories();
    late Directory container, moved, replacement;
    late ImportedLinkedDartOriginalHandoff saved;
    await expectLater(
      owned.prepareWithOriginalHandoffForTesting(
        request: nativeDiagnostic(),
        handoff: (borrow) async {
          saved = borrow;
          container = owned.transport.parent;
          replacement = owned.workspace;
          moved = replacement.renameSync('${replacement.path}-original');
          replacement.createSync();
          File('${replacement.path}/canary').writeAsStringSync('keep');
          expect(borrow.verify, throwsA(isA<FileSystemException>()));
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(saved.verify, throwsStateError);
    await expectLater(
      owned.recoverEmpty(),
      throwsA(isA<FileSystemException>()),
    );
    expect(owned.cleanupConfirmed, false);
    expect(moved.existsSync(), true);
    expect(moved.listSync(), isEmpty);
    expect(File('${replacement.path}/canary').readAsStringSync(), 'keep');
    expect(owned.transport.existsSync(), true);
  });

  test(
    'handoff failure joins unawaited population before original parent closure',
    () async {
      final observations = <bool>[];
      late ImportedLinkedDartWorkspaceDirectories owned;
      owned = ImportedLinkedDartWorkspaceDirectories(
        afterParentCloseForTesting: (_) =>
            observations.add(owned.transportPopulated),
      );
      final request = nativeDiagnostic();
      Future<void>? population;
      await expectLater(
        owned.prepareWithOriginalHandoffForTesting(
          request: request,
          handoff: (_) async {
            population = owned
                .populateTransport(
                  request: request,
                  nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                  assets: {for (final name in sdkAssets) name: '# fixed\n'},
                  budgetMilliseconds: 30000,
                )
                .then<void>((_) {});
            throw StateError('Trusted callback failed after starting worker.');
          },
        ),
        throwsStateError,
      );
      await population;
      expect(observations, isNotEmpty);
      expect(observations.every((settled) => settled), true);
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await owned.retireTransport();
    },
  );

  test('handoff failure joins unawaited sealed readback before original parent closure', () async {
    final observations = <bool>[];
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = ImportedLinkedDartWorkspaceDirectories(
      afterParentCloseForTesting: (_) =>
          observations.add(owned.sealedReadbackVerifiedForTesting),
    );
    final request = nativeDiagnostic();
    final assets = {for (final name in sdkAssets) name: '# fixed\n'};
    const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    Future<void>? readback;
    await expectLater(
      owned.prepareWithOriginalHandoffForTesting(
        request: request,
        handoff: (_) async {
          await owned.populateTransport(
            request: request,
            nonce: nonce,
            assets: assets,
            budgetMilliseconds: 30000,
          );
          readback = owned.verifyPopulatedTransportForTesting(
            request: request,
            nonce: nonce,
            assets: assets,
          );
          throw StateError('Trusted callback failed after starting readback.');
        },
      ),
      throwsStateError,
    );
    await readback;
    expect(observations, isNotEmpty);
    expect(observations.every((settled) => settled), true);
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    await owned.retireTransport();
  });

  for (final boundary in [
    'normal',
    'publication-stop',
    'group-stop',
    'spawn-error',
    'before-stop',
    'unawaited-throw',
    'frame-stop',
    'deadline-before-spawn',
    'deadline-after-frame',
    'clock-rollback-after-frame',
  ]) {
    test(
      'fixed native metadata child settles original resources $boundary',
      () async {
        const python =
            '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12';
        final request = nativeDiagnostic();
        if (boundary != 'spawn-error') {
          expect(
            File(python).existsSync(),
            true,
            reason: 'Owner-existing Python3.12 fixture prerequisite.',
          );
          File(request.python).deleteSync();
          Link(request.python).createSync(python);
        }
        final canary = _NativeRoleFixture();
        addTearDown(canary.close);
        expect(canary.workspace, lessThan(4096));
        expect(_NativeRoleFixture.setFlags(canary.workspace, 2, 0), 0);
        var published = false;
        var elapsed = boundary == 'deadline-before-spawn'
            ? const Duration(seconds: 5)
            : const Duration(seconds: 1);
        late ImportedLinkedDartWorkspaceDirectories owned;
        owned = ImportedLinkedDartWorkspaceDirectories(
          metadataClockForTesting:
              boundary.startsWith('deadline-') || boundary.startsWith('clock-')
              ? () => elapsed
              : null,
          afterMetadataPublicationForTesting: () {
            published = true;
            if (boundary == 'publication-stop') owned.stop();
          },
          afterMetadataGroupForTesting: boundary == 'group-stop'
              ? () => owned.stop()
              : null,
          afterMetadataFrameForTesting: () {
            if (boundary == 'frame-stop') owned.stop();
            if (boundary == 'deadline-after-frame') {
              elapsed = const Duration(seconds: 5);
            }
            if (boundary == 'clock-rollback-after-frame') {
              elapsed = Duration.zero;
            }
          },
        );
        late ImportedLinkedDartOriginalHandoff saved;
        final pending = owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          assets: {for (final name in sdkAssets) name: '# fixed\n'},
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            saved = borrow;
            borrow.installFixedActions();
            if (boundary == 'before-stop') owned.stop();
            if (boundary == 'unawaited-throw') {
              unawaited(borrow.runFixedMetadataProbeForTesting());
              throw StateError('Trusted caller did not await its probe.');
            }
            await borrow.runFixedMetadataProbeForTesting();
            expect(borrow.verify, throwsStateError);
            expect(borrow.runFixedMetadataProbeForTesting, throwsStateError);
          },
        );
        if (boundary == 'normal') {
          await pending;
        } else {
          await expectLater(pending, throwsStateError);
        }
        expect(
          published,
          ![
            'before-stop',
            'deadline-before-spawn',
            'spawn-error',
          ].contains(boundary),
        );
        final container = owned.transport.parent;
        addTearDown(() {
          if (container.existsSync()) container.deleteSync(recursive: true);
        });
        expect(saved.runFixedMetadataProbeForTesting, throwsStateError);
        expect(_NativeRoleFixture.flags(canary.workspace, 1), 0);
        expect(owned.transport.listSync().length, 5);
        expect(owned.workspace.listSync(), isEmpty);
        await owned.retireTransport();
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
      },
      skip:
          boundary != 'spawn-error' &&
              !File(
                '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
              ).existsSync()
          ? 'Owner-existing Python3.12 fixture unavailable; native acceptance pending.'
          : false,
    );
  }

  test('fixed metadata frame compares immutable UTF8 bytes across arbitrary chunks', () {
    final expected = utf8.encode('{"nonce":"😀"}\n');
    for (var split = 0; split <= expected.length; split++) {
      final frame = ImportedLinkedDartNativeMetadataFrame.forTesting(
        '{"nonce":"😀"}\n',
      );
      frame.add(expected.sublist(0, split));
      frame.add(expected.sublist(split));
      expect(frame.complete, true);
      frame.finish();
      expect(() => frame.add([]), throwsStateError);
    }
  });

  test('fixed metadata frame rejects trailing, malformed and partial responses permanently', () {
    for (final bytes in [
      utf8.encode('{}'),
      utf8.encode('{}\nextra'),
      utf8.encode('{"pid":1}\n'),
      [-1],
      [256],
    ]) {
      final frame = ImportedLinkedDartNativeMetadataFrame.forTesting('{}\n');
      try {
        frame.add(bytes);
        expect(frame.finish, throwsFormatException);
      } on FormatException {
        // A mismatch may be detected before the terminal-frame check.
      }
      expect(frame.complete, false);
      expect(() => frame.add(utf8.encode('{}\n')), throwsStateError);
    }
    final frame = ImportedLinkedDartNativeMetadataFrame.forTesting('{}\n');
    frame.add(utf8.encode('{}\n'));
    expect(() => frame.add([10]), throwsFormatException);
    expect(frame.complete, false);
  });

  test('finished metadata framing permanently revokes completion on rejected input', () {
    for (final bytes in <List<int>>[
      [],
      [10],
      utf8.encode('{}\n'),
    ]) {
      final frame = ImportedLinkedDartNativeMetadataFrame.forTesting('{}\n')
        ..add(utf8.encode('{}\n'));
      frame.finish();
      expect(frame.complete, true);
      expect(() => frame.add(bytes), throwsStateError);
      expect(frame.complete, false);
      expect(frame.finish, throwsFormatException);
    }
  });

  test('fixed metadata framing has a fixed 1024 byte cap and no multiline expectations', () {
    for (final expected in ['', '{}', '{}\n{}\n', '${'a' * 1024}\n']) {
      expect(
        () => ImportedLinkedDartNativeMetadataFrame.forTesting(expected),
        throwsFormatException,
      );
    }
    final frame = ImportedLinkedDartNativeMetadataFrame.forTesting(
      '${'a' * 1023}\n',
    );
    expect(() => frame.add(List.filled(1025, 97)), throwsFormatException);
    expect(frame.complete, false);
    final exact = ImportedLinkedDartNativeMetadataFrame.forTesting(
      '${'a' * 1023}\n',
    );
    exact.add(utf8.encode('${'a' * 1023}\n'));
    exact.finish();
    expect(exact.finish, throwsFormatException);
  });

  ImportedLinkedDartWorkspaceLaunch publicationLaunch({
    int budget = 30000,
    ImportedLinkedDartDiagnosticsRequest? request,
  }) => ImportedLinkedDartWorkspaceLaunch.create(
    transportRoot: '/private/tmp/asg-receipt/transport-Abcdef12',
    transportDevice: 1,
    transportInode: 21,
    workspaceRoot: '/private/tmp/asg-receipt/workspace-parent-Abcdef12',
    workspaceDevice: 1,
    workspaceInode: 22,
    nonce: 'a' * 32,
    request: request ?? nativeDiagnostic(),
    assets: {for (final name in sdkAssets) name: '# fixed'},
    budgetMilliseconds: budget,
  );
  Map<String, Object?> selectedFileResultData(
    ImportedLinkedDartDiagnosticsRequest request,
    ImportedLinkedDartWorkspaceLaunch launch, {
    List<Map<String, Object?>> rows = const [],
  }) => {
    'version': 1,
    'scope': 'asg-linked-staging-diagnostics-result',
    'child_pid': 123,
    'nonce': launch.nonce,
    'context_sha256': sha256
        .convert(utf8.encode(launch.contextJson))
        .toString(),
    'request_sha256': request.digest,
    'staged': true,
    'retired': true,
    'source_files': request.supportManifest!.files.length + 1,
    'source_bytes': request.supportManifest!.aggregateBytes,
    'publisher_checked': true,
    'components': 2,
    'shutdown_completed': true,
    'result': {
      ...request.responseBinding,
      'status': rows.isEmpty ? 'clean' : 'issues',
      'reason': null,
      'protocol_version': '1.40.1',
      'diagnostics': rows,
      'source_verified': false,
      'project_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
      'recorded_at': DateTime.utc(2026, 12, 12).toIso8601String(),
    },
  };

  test(
    'native source-only result binds empty source and refuses captured scope',
    () {
      final request = Fixture(replacement: '').diagnostics();
      final launch = ImportedLinkedDartWorkspaceLaunch.createSourceOnlyStaging(
        transportRoot: '/private/tmp/owned-job/transport-abc123',
        transportDevice: 1,
        transportInode: 2,
        workspaceRoot: '/private/tmp/owned-job/workspace-parent-def456',
        workspaceDevice: 1,
        workspaceInode: 3,
        stagingDevice: 1,
        stagingInode: 4,
        nonce: 'a' * 32,
        request: request,
        assets: {
          for (final name in ImportedLinkedDartBootstrapLaunch.names)
            name: '# fixed\n',
        },
        budgetMilliseconds: 30000,
      );
      final data = <String, Object?>{
        'version': 1,
        'scope': 'asg-linked-source-only-diagnostics-result',
        'child_pid': 123,
        'nonce': launch.nonce,
        'context_sha256': sha256
            .convert(utf8.encode(launch.contextJson))
            .toString(),
        'request_sha256': request.digest,
        'staged': true,
        'retired': true,
        'source_files': 1,
        'source_bytes': 0,
        'publisher_checked': true,
        'components': 2,
        'shutdown_completed': true,
        'result': {
          ...request.responseBinding,
          'status': 'clean',
          'reason': null,
          'protocol_version': '1.40.1',
          'diagnostics': [],
          'source_verified': false,
          'project_verified': false,
          'mutation_authorized': false,
          'execution_authorized': false,
          'recorded_at': DateTime.utc(2026, 12, 12).toIso8601String(),
        },
      };
      for (final change in [
        <String, Object?>{},
        {'source_files': 2},
        {'source_bytes': 1},
        {'scope': 'asg-linked-staging-diagnostics-result'},
      ]) {
        final frame =
            ImportedLinkedDartNativeDiagnosticsResultFrame.sourceOnlyForTesting(
              request: request,
              launch: launch,
              childPid: 123,
            );
        frame.add(utf8.encode('${jsonEncode({...data, ...change})}\n'));
        if (change.isEmpty) {
          frame.finish();
          expect(frame.observation.completed, true);
          expect(frame.authorizesExecution, false);
          expect(frame.establishesOwnership, false);
        } else {
          expect(frame.finish, throwsFormatException);
        }
      }
      expect(
        () => ImportedLinkedDartNativeDiagnosticsResultFrame.forTesting(
          request: request,
          launch: launch,
          childPid: 123,
        ),
        throwsFormatException,
      );
    },
  );

  test('native selected-file result parser supports bounded variable data without ownership', () {
    final request = nativeSupportDiagnostic();
    final launch = publicationLaunch(request: request);
    final row = <String, Object?>{
      'severity': 'ERROR',
      'type': 'COMPILE_TIME_ERROR',
      'code': 'undefined_function',
      'message': 'x' * 2048,
      'offset': 0,
      'length': 1,
      'line': 1,
      'column': 1,
    };
    final bytes = utf8.encode(
      '${jsonEncode(selectedFileResultData(request, launch, rows: [row, row]))}\n',
    );
    expect(bytes.length, greaterThan(2048));
    for (final split in [
      0,
      1,
      bytes.length ~/ 2,
      bytes.length - 1,
      bytes.length,
    ]) {
      final frame = ImportedLinkedDartNativeDiagnosticsResultFrame.forTesting(
        request: request,
        launch: launch,
        childPid: 123,
      );
      expect(() => frame.observation, throwsStateError);
      frame.add(bytes.sublist(0, split));
      frame.add(bytes.sublist(split));
      expect(frame.complete, false);
      frame.finish();
      expect(frame.observation.diagnostics.length, 2);
      expect(frame.observation.requestDigest, request.digest);
      expect(frame.authorizesExecution, false);
      expect(frame.establishesOwnership, false);
      expect(() => frame.add([]), throwsStateError);
      expect(frame.finish, throwsFormatException);
      expect(() => frame.observation, throwsStateError);
    }
  });

  test('native selected-file result parser refuses stale nested facts and output limits', () {
    final request = nativeSupportDiagnostic();
    final launch = publicationLaunch(request: request);
    final original = selectedFileResultData(request, launch);
    final nested = Map<String, Object?>.from(original['result']! as Map);
    final row = <String, Object?>{
      'severity': 'ERROR',
      'type': 'COMPILE_TIME_ERROR',
      'code': 'undefined_function',
      'message': 'x' * 2048,
      'offset': 0,
      'length': 1,
      'line': 1,
      'column': 1,
    };
    for (final value in [
      {...original, 'version': 1.0},
      {...original, 'child_pid': 124},
      {...original, 'nonce': 'd' * 32},
      {...original, 'context_sha256': 'd' * 64},
      {...original, 'request_sha256': 'd' * 64},
      {...original, 'retired': false},
      {...original, 'source_files': 999},
      {...original, 'components': 1},
      {...original, 'publisher_checked': false},
      {...original, 'shutdown_completed': false},
      {...original, 'extra': true},
      {
        ...original,
        'result': {...nested, 'execution_authorized': true},
      },
      {
        ...original,
        'result': {...nested, 'request_sha256': 'd' * 64},
      },
      {
        ...original,
        'result': {
          ...nested,
          'status': 'issues',
          'diagnostics': List.filled(9, row),
        },
      },
    ]) {
      final frame = ImportedLinkedDartNativeDiagnosticsResultFrame.forTesting(
        request: request,
        launch: launch,
        childPid: 123,
      );
      frame.add(utf8.encode('${jsonEncode(value)}\n'));
      expect(frame.finish, throwsFormatException);
      expect(() => frame.observation, throwsStateError);
      expect(() => frame.add([]), throwsStateError);
    }
    for (final wire in [
      '${jsonEncode(original)}\nextra',
      '${jsonEncode(original).replaceFirst('{', '{"version":1,')}\n',
    ]) {
      final frame = ImportedLinkedDartNativeDiagnosticsResultFrame.forTesting(
        request: request,
        launch: launch,
        childPid: 123,
      );
      expect(() {
        frame.add(utf8.encode(wire));
        frame.finish();
      }, throwsFormatException);
    }
    final frame = ImportedLinkedDartNativeDiagnosticsResultFrame.forTesting(
      request: request,
      launch: launch,
      childPid: 123,
    );
    expect(() => frame.add(List.filled(34817, 32)), throwsFormatException);
    expect(() => frame.observation, throwsStateError);
  });

  Map<String, Object?> sdkResultData(
    ImportedLinkedDartDiagnosticsRequest request,
    ImportedLinkedDartWorkspaceLaunch launch,
  ) => {
    'version': 1,
    'scope': 'asg-linked-workspace-sdk-review-result',
    'child_pid': 123,
    'nonce': launch.nonce,
    'context_sha256': sha256
        .convert(utf8.encode(launch.contextJson))
        .toString(),
    'request_sha256': request.digest,
    'sdk_review_request_sha256': request.sdkReviewRequest.digest,
    'result': reviewData(request.sdkReviewRequest),
  };

  test(
    'native SDK result parser binds typed result but grants no child ownership',
    () {
      final request = nativeDiagnostic(), launch = publicationLaunch();
      final bytes = utf8.encode(
        '${jsonEncode(sdkResultData(request, launch))}\n',
      );
      for (final split in [
        0,
        1,
        bytes.length ~/ 2,
        bytes.length - 1,
        bytes.length,
      ]) {
        final frame = ImportedLinkedDartNativeSdkResultFrame.forTesting(
          request: request,
          launch: launch,
          childPid: 123,
        );
        expect(() => frame.observation, throwsStateError);
        frame.add(bytes.sublist(0, split));
        frame.add(bytes.sublist(split));
        expect(frame.complete, false);
        frame.finish();
        expect(frame.complete, true);
        expect(frame.observation.reviewed, true);
        expect(
          frame.observation.requestDigest,
          request.sdkReviewRequest.digest,
        );
        expect(frame.authorizesExecution, false);
        expect(frame.establishesOwnership, false);
        expect(() => frame.add([]), throwsStateError);
        expect(frame.finish, throwsFormatException);
        expect(frame.complete, false);
        expect(() => frame.observation, throwsStateError);
      }
    },
  );

  test(
    'native SDK result parser rejects stale bindings and invalid nested facts',
    () {
      final request = nativeDiagnostic(), launch = publicationLaunch();
      final original = sdkResultData(request, launch);
      final nested = Map<String, Object?>.from(original['result']! as Map);
      final variants = <Map<String, Object?>>[
        {...original, 'version': 1.0},
        {...original, 'child_pid': 124},
        {...original, 'nonce': 'd' * 32},
        {...original, 'context_sha256': 'd' * 64},
        {...original, 'request_sha256': 'd' * 64},
        {...original, 'sdk_review_request_sha256': 'd' * 64},
        {...original, 'scope': 'asg-linked-workspace-publication-probe'},
        {...original, 'extra': false},
        {
          ...original,
          'result': {...nested, 'execution_authorized': true},
        },
        {
          ...original,
          'result': {...nested, 'source_verified': true},
        },
        {
          ...original,
          'result': {...nested, 'request_sha256': 'd' * 64},
        },
        {
          ...original,
          'result': {...nested, 'descriptor_peak': true},
        },
        {
          ...original,
          'result': {...nested, 'recorded_at': 'invalid'},
        },
      ];
      for (final value in variants) {
        final frame = ImportedLinkedDartNativeSdkResultFrame.forTesting(
          request: request,
          launch: launch,
          childPid: 123,
        );
        frame.add(utf8.encode('${jsonEncode(value)}\n'));
        expect(frame.finish, throwsFormatException);
        expect(frame.complete, false);
        expect(() => frame.observation, throwsStateError);
        expect(() => frame.add([]), throwsStateError);
      }
      expect(
        () => ImportedLinkedDartNativeSdkResultFrame.forTesting(
          request: nativeDiagnostic(runId: 'd'),
          launch: launch,
          childPid: 123,
        ),
        throwsFormatException,
      );
    },
  );

  test('native SDK result parser refuses duplicate malformed extra and oversized frames', () {
    final request = nativeDiagnostic(), launch = publicationLaunch();
    final raw = jsonEncode(sdkResultData(request, launch));
    for (final bytes in <List<int>>[
      utf8.encode(raw),
      utf8.encode('$raw\n$raw\n'),
      utf8.encode(' {"version":1}\n'),
      utf8.encode('${raw.replaceFirst('{', '{"version":1,')}\n'),
      utf8.encode(
        '${raw.replaceFirst('"result":{', '"result":{"status":"refused",')}\n',
      ),
      [255, 10],
      [-1],
      [256],
      List.filled(32769, 32),
    ]) {
      final frame = ImportedLinkedDartNativeSdkResultFrame.forTesting(
        request: request,
        launch: launch,
        childPid: 123,
      );
      try {
        frame.add(bytes);
        expect(frame.finish, throwsFormatException);
      } on FormatException {
        // Bounded framing may reject before the decoding attempt.
      }
      expect(frame.complete, false);
      expect(() => frame.observation, throwsStateError);
      expect(() => frame.add([]), throwsStateError);
    }
  });

  test(
    'finished SDK codecs permanently revoke observations after trailing input',
    () {
      final request = nativeDiagnostic(), launch = publicationLaunch();
      final bytes = utf8.encode(
        '${jsonEncode(sdkResultData(request, launch))}\n',
      );
      for (final trailing in <List<int>>[
        [],
        [10],
        bytes,
      ]) {
        final frame = ImportedLinkedDartNativeSdkResultFrame.forTesting(
          request: request,
          launch: launch,
          childPid: 123,
        )..add(bytes);
        frame.finish();
        expect(frame.complete, true);
        expect(() => frame.add(trailing), throwsStateError);
        expect(frame.complete, false);
        expect(() => frame.observation, throwsStateError);
        final output = ImportedLinkedDartOrderedSdkOutput.forTesting(
          readiness: '{}\n',
          request: request,
          launch: launch,
          childPid: 123,
        )..add(utf8.encode('{}\n'));
        output.acknowledgeRelease();
        output.add([...utf8.encode('{}\n'), ...bytes]);
        output.finish();
        expect(output.complete, true);
        expect(() => output.add(trailing), throwsStateError);
        expect(output.complete, false);
        expect(output.framesComplete, false);
        expect(() => output.observation, throwsStateError);
        expect(() => output.publicationBytes, throwsStateError);
      }
    },
  );

  test('ordered SDK output preserves coalesced publication and result across chunk boundaries', () {
    final request = nativeDiagnostic(), launch = publicationLaunch();
    const readiness = '{"ready":true}\n', publication = '{"published":true}\n';
    final tail = utf8.encode(
      '$publication${jsonEncode(sdkResultData(request, launch))}\n',
    );
    for (final split in [
      0,
      1,
      publication.length - 1,
      publication.length,
      publication.length + 1,
      tail.length ~/ 2,
      tail.length - 1,
      tail.length,
    ]) {
      final output = ImportedLinkedDartOrderedSdkOutput.forTesting(
        readiness: readiness,
        request: request,
        launch: launch,
        childPid: 123,
      );
      for (final byte in utf8.encode(readiness)) {
        output.add([byte]);
      }
      expect(output.readinessComplete, true);
      expect(() => output.observation, throwsStateError);
      output.acknowledgeRelease();
      output.add(tail.sublist(0, split));
      output.add(tail.sublist(split));
      expect(output.framesComplete, true);
      expect(output.complete, false);
      expect(output.publicationBytes, utf8.encode(publication));
      expect(() => output.publicationBytes.add(1), throwsUnsupportedError);
      expect(() => output.observation, throwsStateError);
      output.finish();
      expect(output.observation.reviewed, true);
      expect(output.establishesOwnership, false);
      expect(output.authorizesExecution, false);
      expect(() => output.add([]), throwsStateError);
    }
  });

  test('ordered SDK output rejects premature or repeated release and pre-release suffix', () {
    final request = nativeDiagnostic(), launch = publicationLaunch();
    ImportedLinkedDartOrderedSdkOutput create() =>
        ImportedLinkedDartOrderedSdkOutput.forTesting(
          readiness: '{}\n',
          request: request,
          launch: launch,
          childPid: 123,
        );
    final early = create();
    expect(early.acknowledgeRelease, throwsFormatException);
    expect(() => early.add([]), throwsStateError);
    final repeated = create()..add(utf8.encode('{}\n'));
    repeated.acknowledgeRelease();
    expect(repeated.acknowledgeRelease, throwsFormatException);
    expect(() => repeated.add([]), throwsStateError);
    final premature = create();
    expect(() => premature.add(utf8.encode('{}\n{}\n')), throwsFormatException);
    expect(premature.readinessComplete, false);
    expect(premature.acknowledgeRelease, throwsFormatException);
  });

  test('ordered SDK output enforces per-frame and total limits and refuses incomplete or trailing data', () {
    final request = nativeDiagnostic(), launch = publicationLaunch();
    final result = utf8.encode(
      '${jsonEncode(sdkResultData(request, launch))}\n',
    );
    ImportedLinkedDartOrderedSdkOutput create({String readiness = '{}\n'}) =>
        ImportedLinkedDartOrderedSdkOutput.forTesting(
          readiness: readiness,
          request: request,
          launch: launch,
          childPid: 123,
        );
    final exactMetadata = create(readiness: '${'a' * 1023}\n');
    exactMetadata.add(utf8.encode('${'a' * 1023}\n'));
    exactMetadata.acknowledgeRelease();
    exactMetadata.add([...utf8.encode('${'b' * 1023}\n'), ...result]);
    exactMetadata.finish();
    expect(exactMetadata.complete, true);
    for (final tail in <List<int>>[
      List.filled(1025, 32),
      [...utf8.encode('{}\n'), ...List.filled(32769, 32)],
      [...utf8.encode('{}\n'), ...result, 10],
      [...utf8.encode('{}\n'), ...result, ...result],
      [...utf8.encode('{}\n'), ...utf8.encode('{}\n')],
    ]) {
      final output = create()..add(utf8.encode('{}\n'));
      output.acknowledgeRelease();
      expect(() => output.add(tail), throwsFormatException);
      expect(output.framesComplete, false);
      expect(() => output.observation, throwsStateError);
      expect(() => output.add([]), throwsStateError);
    }
    final oversized = create();
    expect(() => oversized.add(List.filled(34817, 32)), throwsFormatException);
    final partial = create()..add(utf8.encode('{}\n'));
    partial.acknowledgeRelease();
    partial.add(utf8.encode('{}\n'));
    expect(partial.finish, throwsFormatException);
    expect(() => partial.observation, throwsStateError);
  });

  test('ordered SDK output Stop permanently revokes every partial and finished phase', () {
    final request = nativeDiagnostic(), launch = publicationLaunch();
    final result = utf8.encode(
      '${jsonEncode(sdkResultData(request, launch))}\n',
    );
    for (var phase = 0; phase <= 5; phase++) {
      final output = ImportedLinkedDartOrderedSdkOutput.forTesting(
        readiness: '{}\n',
        request: request,
        launch: launch,
        childPid: 123,
      );
      if (phase >= 1) {
        output.add(utf8.encode('{}\n'));
      }
      if (phase >= 2) {
        output.acknowledgeRelease();
      }
      if (phase >= 3) {
        output.add(utf8.encode('{}\n'));
      }
      if (phase >= 4) {
        output.add(result);
      }
      if (phase >= 5) {
        output.finish();
      }
      output.stop();
      output.stop(); // Idempotent, with no callback or process operation.
      expect(output.readinessComplete, false);
      expect(output.framesComplete, false);
      expect(output.complete, false);
      expect(() => output.publicationBytes, throwsStateError);
      expect(() => output.observation, throwsStateError);
      expect(() => output.add([]), throwsStateError);
      expect(output.acknowledgeRelease, throwsFormatException);
      expect(output.finish, throwsFormatException);
    }
  });

  test('ordered SDK output preserves typed refusals without promoting review or authority', () {
    final request = nativeDiagnostic(), launch = publicationLaunch();
    for (final reason in [
      'input_changed',
      'cleanup_uncertain',
      'stopped',
      'deadline',
    ]) {
      final data = sdkResultData(request, launch);
      data['result'] = {
        ...Map<String, Object?>.from(data['result']! as Map),
        'status': 'refused',
        'reason': reason,
        'sdk_identity': null,
        'descriptor_peak': null,
        'read_bytes': null,
        'metadata_bytes': null,
      };
      final output = ImportedLinkedDartOrderedSdkOutput.forTesting(
        readiness: '{}\n',
        request: request,
        launch: launch,
        childPid: 123,
      );
      output.add(utf8.encode('{}\n'));
      output.acknowledgeRelease();
      output.add(utf8.encode('{}\n${jsonEncode(data)}\n'));
      output.finish();
      final observation = output.observation;
      expect(observation.reviewed, false);
      expect(observation.reason, reason);
      expect(observation.cleanupUncertain, reason == 'cleanup_uncertain');
      expect(observation.sdk, isNull);
      expect(observation.descriptorPeak, isNull);
      expect(observation.readBytes, isNull);
      expect(observation.metadataBytes, isNull);
      expect(observation.authorizesRead, false);
      expect(observation.authorizesExecution, false);
      expect(observation.authorizesMutation, false);
      expect(output.establishesOwnership, false);
    }
  });

  test(
    'ordered SDK output preserves UTF8 inside split multibyte SDK root labels',
    () {
      final request = nativeDiagnostic(sdkRoot: '/private/tmp/sdk-é-😀');
      final launch = publicationLaunch(request: request);
      final raw = '${jsonEncode(sdkResultData(request, launch))}\n';
      final bytes = utf8.encode(raw);
      expect(bytes.length, greaterThan(raw.length));
      final splits = <int>{0, bytes.length};
      for (var index = 0; index < bytes.length; index++) {
        if (bytes[index] >= 128) {
          splits.add(index);
          splits.add(index + 1);
        }
      }
      for (final split in splits) {
        final output = ImportedLinkedDartOrderedSdkOutput.forTesting(
          readiness: '{}\n',
          request: request,
          launch: launch,
          childPid: 123,
        );
        output.add(utf8.encode('{}\n'));
        output.acknowledgeRelease();
        output.add([...utf8.encode('{}\n'), ...bytes.sublist(0, split)]);
        output.add([]);
        output.add(bytes.sublist(split));
        output.finish();
        expect(output.observation.sdk!.root, request.sdkReviewRequest.sdkRoot);
        expect(output.observation.authorizesExecution, false);
      }
    },
  );

  test('SDK result UTF8 byte bound precedes decoding and malformed sequences stay refused', () {
    final request = nativeDiagnostic(sdkRoot: '/private/tmp/sdk-é-😀');
    final launch = publicationLaunch(request: request);
    final raw = '${jsonEncode(sdkResultData(request, launch))}\n';
    final valid = utf8.encode(raw);
    final multibyte = valid.indexWhere((byte) => byte >= 128);
    expect(multibyte, greaterThan(0));
    final oversizedText = '{"x":"${'😀' * 8192}"}\n';
    expect(oversizedText.length, lessThan(32768));
    final oversized = ImportedLinkedDartNativeSdkResultFrame.forTesting(
      request: request,
      launch: launch,
      childPid: 123,
    );
    expect(
      () => oversized.add(utf8.encode(oversizedText)),
      throwsFormatException,
    );
    expect(() => oversized.observation, throwsStateError);
    for (final replacement in <List<int>>[
      [255],
      [192, 175],
      [237, 160, 128],
    ]) {
      final malformed = [
        ...valid.take(multibyte),
        ...replacement,
        ...valid.skip(multibyte + 1),
      ];
      final frame = ImportedLinkedDartNativeSdkResultFrame.forTesting(
        request: request,
        launch: launch,
        childPid: 123,
      );
      frame.add(malformed);
      expect(frame.finish, throwsFormatException);
      expect(frame.complete, false);
      expect(() => frame.add(valid), throwsStateError);
    }
  });

  test('actual Python SDK envelope is accepted byte-exactly by Dart without SDK acquisition', () async {
    final request = nativeDiagnostic(sdkRoot: '/private/tmp/sdk-é-😀');
    final launch = publicationLaunch(request: request);
    const source = r'''
import sys,json,hashlib,os,subprocess
sys.path.insert(0,sys.argv[1])
import imported_linked_dart_diagnostics as diagnostic
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
wire=sys.stdin.buffer.read(131073)
if len(wire)>131072:raise ValueError('fixture_input_limit')
data=json.loads(wire.decode('utf-8'),object_pairs_hook=reader.unique)
def forbidden(*args,**kwargs):raise AssertionError('No SDK/candidate execution or acquisition')
os.open=os.read=os.stat=os.fstat=os.scandir=forbidden
subprocess.Popen=forbidden
diagnostic.acquisition_owner_class=diagnostic.SdkAcquisition=forbidden
raw=data['sdk_request']
reviewed,compared=diagnostic.sdk_review_request(raw,comparison,reader)
digest=hashlib.sha256(raw.encode('utf-8')).hexdigest()
value=diagnostic.sdk_review_response(reviewed,compared,digest,reader,reason='input_changed')
class Producer:
 def __init__(self):self.checked=0
 def verify_input_entries(self):self.checked+=1
producer=Producer()
frame=diagnostic._captured_sdk_result_frame(producer,
 (diagnostic,comparison,reader,object(),raw),reader.canonical(value),
 data['nonce'],data['context_digest'],data['request_digest'])
assert producer.checked>=2
sys.stdout.buffer.write(frame.encode('utf-8'))
''';
    final child = await Process.start(
      '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
      ['-I', '-S', '-B', '-c', source, Directory('tools').absolute.path],
    );
    Future<List<int>> bounded(Stream<List<int>> stream, int limit) async {
      final bytes = <int>[];
      await for (final chunk in stream) {
        if (chunk.length > limit - bytes.length) {
          throw StateError('Formatter fixture output exceeded its bound.');
        }
        bytes.addAll(chunk);
      }
      return bytes;
    }

    final output = bounded(child.stdout, 32768);
    final errors = bounded(child.stderr, 1024);
    var settled = false;
    try {
      child.stdin.add(
        utf8.encode(
          jsonEncode({
            'sdk_request': request.sdkReviewRequest.requestJson,
            'nonce': launch.nonce,
            'context_digest': sha256
                .convert(utf8.encode(launch.contextJson))
                .toString(),
            'request_digest': launch.requestDigest,
          }),
        ),
      );
      await child.stdin.close();
      final status = await child.exitCode.timeout(const Duration(seconds: 10));
      settled = true;
      final bytes = await output;
      final stderr = await errors;
      expect(status, 0, reason: utf8.decode(stderr));
      expect(stderr, isEmpty);
      final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      expect(decoded['child_pid'], child.pid);
      expect(
        decoded['context_sha256'],
        sha256.convert(utf8.encode(launch.contextJson)).toString(),
      );
      expect('${jsonEncode(decoded)}\n', utf8.decode(bytes));
      final splits = <int>{0, bytes.length};
      for (var index = 0; index < bytes.length; index++) {
        if (bytes[index] >= 128) {
          splits.add(index);
          splits.add(index + 1);
        }
      }
      for (final split in splits) {
        final parser = ImportedLinkedDartNativeSdkResultFrame.forTesting(
          request: request,
          launch: launch,
          childPid: child.pid,
        );
        parser.add(bytes.sublist(0, split));
        parser.add(bytes.sublist(split));
        parser.finish();
        expect(parser.observation.reason, 'input_changed');
        expect(parser.observation.reviewed, false);
        expect(parser.observation.sdk, isNull);
        expect(parser.observation.authorizesExecution, false);
        expect(parser.establishesOwnership, false);
      }
    } finally {
      if (!settled) {
        child.kill(ProcessSignal.sigkill);
        await child.exitCode;
      }
    }
  });

  test('SDK result deeply nested bounded JSON and escaped duplicate keys refuse permanently', () {
    final request = nativeDiagnostic(), launch = publicationLaunch();
    final raw = jsonEncode(sdkResultData(request, launch));
    final resultAt = raw.indexOf('"result":') + '"result":'.length;
    expect(resultAt, greaterThan('"result":'.length));
    final prefix = raw.substring(0, resultAt);
    final deepArray = '${'[' * 10000}0${']' * 10000}';
    final deepObject = '${'{"x":' * 4000}0${'}' * 4000}';
    final escapedTop = raw.replaceFirst('{', r'{"\u0076ersion":1,');
    final escapedNested = raw.replaceFirst(
      '"status":"reviewed"',
      r'"sta\u0074us":"refused","status":"reviewed"',
    );
    expect(escapedTop, isNot(raw));
    expect(escapedNested, isNot(raw));
    for (final payload in [
      '$prefix$deepArray}\n',
      '$prefix$deepObject}\n',
      '$escapedTop\n',
      '$escapedNested\n',
      '$prefix"unterminated\n',
      '$prefix]}}\n',
    ]) {
      final bytes = utf8.encode(payload);
      expect(bytes.length, lessThanOrEqualTo(32768));
      final frame = ImportedLinkedDartNativeSdkResultFrame.forTesting(
        request: request,
        launch: launch,
        childPid: 123,
      );
      frame.add(bytes);
      expect(frame.finish, throwsFormatException);
      expect(frame.complete, false);
      expect(() => frame.observation, throwsStateError);
      expect(() => frame.add(utf8.encode('$raw\n')), throwsStateError);
      expect(frame.finish, throwsFormatException);
    }
    // Refused malformed instances cannot poison a separate valid invocation.
    final valid = ImportedLinkedDartNativeSdkResultFrame.forTesting(
      request: request,
      launch: launch,
      childPid: 123,
    );
    valid.add(utf8.encode('$raw\n'));
    valid.finish();
    expect(valid.observation.reviewed, true);
  });

  ImportedLinkedDartWorkspaceLaunch fixtureObserverLaunch(
    List<int> t,
    List<int> w,
  ) => ImportedLinkedDartWorkspaceLaunch.create(
    transportRoot: '/private/tmp/asg-receipt/transport-Abcdef12',
    transportDevice: t[0],
    transportInode: t[1],
    workspaceRoot: '/private/tmp/asg-receipt/workspace-parent-Abcdef12',
    workspaceDevice: w[0],
    workspaceInode: w[1],
    nonce: 'a' * 32,
    request: nativeDiagnostic(),
    assets: {for (final name in sdkAssets) name: '# fixed'},
    budgetMilliseconds: 30000,
  );

  test('retained observer context binds native role snapshots and remaining budget once', () {
    final f = _NativeRoleFixture();
    addTearDown(f.close);
    final resources = ImportedLinkedDartObserverResources.forTesting(
      request: nativeDiagnostic(),
      issuer: Object(),
      checkOwner: () {},
    );
    addTearDown(() {
      if (!resources.cleanupConfirmed) resources.close();
    });
    resources.prepare();
    resources.installDescriptorsForTesting(
      workspace: f.workspace,
      transport: f.transport,
    );
    late ImportedLinkedDartWorkspaceLaunch source;
    late List<int> transport, workspace;
    var clocks = 0;
    final context = resources.createContextForTesting(
      launchForTesting: (t, w) {
        transport = List.of(t);
        workspace = List.of(w);
        expect(() => t.add(0), throwsUnsupportedError);
        expect(() => w[0] = 0, throwsUnsupportedError);
        return source = fixtureObserverLaunch(t, w);
      },
      remainingNativeBudget: () =>
          Duration(milliseconds: ++clocks == 1 ? 1200 : 900),
    );
    final wire = jsonDecode(context.contextJson) as Map<String, dynamic>;
    expect(wire['transport'], transport);
    expect(wire['workspace'], workspace);
    expect(wire['budget_ms'], 1200);
    expect(
      wire['context_sha256'],
      sha256.convert(utf8.encode(source.contextJson)).toString(),
    );
    expect(clocks, 2);
    expect(context.authorizesExecution, false);
    expect(context.establishesOwnership, false);
    expect(resources.contextJsonForTesting, context.contextJson);
    expect(resources.observerStartedForTesting, false);
    expect(resources.observerNativeEnteredForTesting, false);
    expect(
      () => resources.createContextForTesting(
        launchForTesting: fixtureObserverLaunch,
        remainingNativeBudget: () => const Duration(seconds: 5),
      ),
      throwsStateError,
    );
    expect(resources.contextJsonForTesting, isNull);
    resources.close();
    expect(resources.cleanupConfirmed, true);
  });

  test('retained observer context final fences reject expiry mutation Stop and hidden replay', () {
    for (final phase in [
      'deadline',
      'mutate',
      'late-mutate',
      'stop',
      'replay',
    ]) {
      final f = _NativeRoleFixture();
      addTearDown(f.close);
      final resources = ImportedLinkedDartObserverResources.forTesting(
        request: nativeDiagnostic(),
        issuer: Object(),
        checkOwner: () {},
      );
      addTearDown(() {
        if (!resources.cleanupConfirmed) resources.close();
      });
      resources.prepare();
      resources.installDescriptorsForTesting(
        workspace: f.workspace,
        transport: f.transport,
      );
      var visited = false, refused = false, clocks = 0;
      expect(
        () => resources.createContextForTesting(
          launchForTesting: (t, w) {
            visited = true;
            if (phase == 'mutate') {
              File('${f.root.path}/transport/changed').writeAsStringSync('x');
            }
            if (phase == 'stop') resources.stop();
            if (phase == 'replay') {
              try {
                resources.createContextForTesting(
                  launchForTesting: fixtureObserverLaunch,
                  remainingNativeBudget: () => const Duration(seconds: 5),
                );
              } on StateError {
                refused = true;
              }
            }
            return fixtureObserverLaunch(t, w);
          },
          remainingNativeBudget: () {
            clocks++;
            if (clocks == 2 && phase == 'deadline') return Duration.zero;
            if (clocks == 2 && phase == 'late-mutate') {
              File('${f.root.path}/transport/changed').writeAsStringSync('x');
            }
            return const Duration(seconds: 1);
          },
        ),
        throwsStateError,
      );
      expect(visited, true);
      expect(refused, phase == 'replay');
      if (phase == 'deadline' || phase == 'late-mutate') expect(clocks, 2);
      expect(resources.contextJsonForTesting, isNull);
      expect(resources.prepared, false);
      resources.close();
      expect(resources.cleanupConfirmed, true);
    }
  });

  test('retained observer context without installed roles refuses before source or clock', () {
    final resources = ImportedLinkedDartObserverResources.forTesting(
      request: nativeDiagnostic(),
      issuer: Object(),
      checkOwner: () {},
    );
    addTearDown(() {
      if (!resources.cleanupConfirmed) resources.close();
    });
    resources.prepare();
    var calls = 0;
    expect(
      () => resources.createContextForTesting(
        launchForTesting: (t, w) {
          calls++;
          return fixtureObserverLaunch(t, w);
        },
        remainingNativeBudget: () {
          calls++;
          return const Duration(seconds: 1);
        },
      ),
      throwsStateError,
    );
    expect(calls, 0);
    expect(resources.contextJsonForTesting, isNull);
    resources.close();
    expect(resources.cleanupConfirmed, true);
  });

  const publicationTransport = [1, 21, 0x41c0, 2, 128, 100, 101, 501, 20];
  const publicationWorkspace = [1, 22, 0x41c0, 2, 128, 100, 100, 501, 20];
  const publicationSession = [1, 23, 0x8180, 1, 5, 100, 102, 501, 20];
  test('observer launch binds full source context immutable parents and remaining budget', () {
    final t = List<int>.from(publicationTransport);
    final w = List<int>.from(publicationWorkspace);
    final source = publicationLaunch();
    final launch = ImportedLinkedDartCatalogObserverLaunch.forTesting(
      launch: source,
      transport: t,
      workspace: w,
      remainingNativeBudget: const Duration(milliseconds: 1234),
    );
    final wire = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    expect(wire.keys, [
      'version',
      'scope',
      'nonce',
      'context_sha256',
      'budget_ms',
      'transport',
      'workspace',
    ]);
    expect(wire['budget_ms'], 1234);
    expect(
      wire['context_sha256'],
      sha256.convert(utf8.encode(source.contextJson)).toString(),
    );
    expect(wire['context_sha256'], isNot(source.requestDigest));
    t[1] = 999;
    w[7] = 999;
    expect(jsonDecode(launch.contextJson)['transport'], publicationTransport);
    expect(launch.authorizesExecution, false);
    expect(launch.establishesOwnership, false);
    expect(utf8.encode(launch.contextJson).length, lessThanOrEqualTo(2048));
    for (final (original, remaining, expected) in [
      (30000, 9000, 5000),
      (100, 5000, 100),
      (30000, 1, 1),
    ]) {
      final capped = ImportedLinkedDartCatalogObserverLaunch.forTesting(
        launch: publicationLaunch(budget: original),
        transport: publicationTransport,
        workspace: publicationWorkspace,
        remainingNativeBudget: Duration(milliseconds: remaining),
      );
      expect(jsonDecode(capped.contextJson)['budget_ms'], expected);
    }
  });

  test('observer launch refuses mismatched parent identity owner mode and expired budget', () {
    for (final row in [
      <int>[],
      [...publicationTransport, 0],
      [...publicationTransport]..[1] = 22,
      [...publicationTransport]..[2] = 0x41ff,
      [...publicationTransport]..[3] = 0,
      [...publicationTransport]..[7] = 999,
      [...publicationTransport]..[8] = 999,
      [...publicationTransport]..[5] = -1,
    ]) {
      expect(
        () => ImportedLinkedDartCatalogObserverLaunch.forTesting(
          launch: publicationLaunch(),
          transport: row,
          workspace: publicationWorkspace,
          remainingNativeBudget: const Duration(seconds: 1),
        ),
        throwsFormatException,
      );
    }
    for (final remaining in [
      Duration.zero,
      const Duration(microseconds: 999),
      const Duration(milliseconds: -1),
    ]) {
      expect(
        () => ImportedLinkedDartCatalogObserverLaunch.forTesting(
          launch: publicationLaunch(),
          transport: publicationTransport,
          workspace: publicationWorkspace,
          remainingNativeBudget: remaining,
        ),
        throwsFormatException,
      );
    }
  });

  test('observer fixed arguments allocate only app source and propagate expired owner', () {
    final request = nativeDiagnostic(), issuer = Object();
    final setup = ImportedLinkedDartSpawnSetup(
      request: request,
      issuer: issuer,
      checkOwner: () {},
    );
    final launch = ImportedLinkedDartCatalogObserverLaunch.forTesting(
      launch: publicationLaunch(),
      transport: publicationTransport,
      workspace: publicationWorkspace,
      remainingNativeBudget: const Duration(seconds: 1),
    );
    var checks = 0;
    launch.verifyFixedArgumentsForTesting(
      python: '/usr/bin/python3',
      setup: setup,
      check: () {
        checks++;
      },
    );
    expect(checks, 2);
    expect(setup.descriptorsInstalled, false);
    for (final python in ['x' * 1024, 'bad\u0000python']) {
      expect(
        () => launch.verifyFixedArgumentsForTesting(
          python: python,
          setup: setup,
          check: () {},
        ),
        throwsFormatException,
      );
    }
    expect(
      () => launch.verifyFixedArgumentsForTesting(
        python: '/usr/bin/python3',
        setup: setup,
        check: () {
          throw StateError('expired');
        },
      ),
      throwsStateError,
    );
    expect(
      utf8.encode(importedLinkedDartCatalogObserver).length,
      lessThanOrEqualTo(8192),
    );
  });

  ImportedLinkedDartCatalogObserverLaunch observerLaunch() =>
      ImportedLinkedDartCatalogObserverLaunch.forTesting(
        launch: publicationLaunch(),
        transport: publicationTransport,
        workspace: publicationWorkspace,
        remainingNativeBudget: const Duration(seconds: 1),
      );
  Map<String, dynamic> observerWire(
    ImportedLinkedDartCatalogObserverLaunch launch,
  ) {
    final c = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    return {
      'version': 1,
      'scope': 'asg-linked-catalog-observation',
      'observer_pid': 12345,
      'nonce': c['nonce'],
      'context_sha256': c['context_sha256'],
      'transport': c['transport'],
      'workspace': c['workspace'],
      'names': [...sdkAssets, 'request.json', 'sdk-session']..sort(),
      'workspace_names': <String>[],
    };
  }

  ImportedLinkedDartCatalogObservationFrame observerFrame(
    ImportedLinkedDartCatalogObserverLaunch launch,
  ) => ImportedLinkedDartCatalogObservationFrame.forTesting(
    launch: launch,
    observerPid: 12345,
  );

  test('observer frame matches every split and never establishes ownership closure or execution', () {
    final launch = observerLaunch();
    final bytes = utf8.encode('${jsonEncode(observerWire(launch))}\n');
    for (var at = 0; at <= bytes.length; at++) {
      final frame = observerFrame(launch);
      frame.add(bytes.sublist(0, at));
      frame.add(bytes.sublist(at));
      frame.finish();
      expect(frame.complete, true);
      expect(frame.establishesOwnership, false);
      expect(frame.establishesSourceClosure, false);
      expect(frame.authorizesExecution, false);
      expect(() => frame.add([0]), throwsStateError);
    }
    for (final invalid in [0, 1, -1, 0x80000000, pid]) {
      expect(
        () => ImportedLinkedDartCatalogObservationFrame.forTesting(
          launch: launch,
          observerPid: invalid,
        ),
        throwsFormatException,
      );
    }
  });

  test('observer frame refuses changed identity catalog context framing and replay', () {
    final launch = observerLaunch();
    for (final change in <void Function(Map<String, dynamic>)>[
      (v) => v['observer_pid'] = 12346,
      (v) => v['nonce'] = 'b' * 32,
      (v) => v['context_sha256'] = '0' * 64,
      (v) => v['scope'] = 'asg-linked-workspace-publication-probe',
      (v) => (v['transport'] as List<dynamic>)[1] = 999,
      (v) => (v['workspace'] as List<dynamic>)[7] = 999,
      (v) => (v['names'] as List<String>).removeLast(),
      (v) => (v['names'] as List<String>).add('foreign'),
      (v) => v['workspace_names'] = ['foreign'],
      (v) => v['source_closed'] = true,
    ]) {
      final wire = observerWire(launch);
      change(wire);
      final frame = observerFrame(launch);
      expect(
        () => frame.add(utf8.encode('${jsonEncode(wire)}\n')),
        throwsFormatException,
      );
      expect(frame.complete, false);
    }
    final good = '${jsonEncode(observerWire(launch))}\n';
    for (final raw in [
      ' $good',
      good + good,
      good.replaceFirst('{', '{"version":1,'),
      '${good}x',
    ]) {
      final frame = observerFrame(launch);
      expect(() => frame.add(utf8.encode(raw)), throwsFormatException);
    }
    final partial = observerFrame(launch)
      ..add(utf8.encode(good.substring(0, good.length - 1)));
    expect(partial.finish, throwsFormatException);
    final complete = observerFrame(launch)..add(utf8.encode(good));
    complete.finish();
    expect(complete.finish, throwsFormatException);
    expect(complete.complete, false);
    expect(
      () => observerFrame(launch).add(List.filled(1048576, 0)),
      throwsFormatException,
    );
  });

  test('observer result collector drains fragmented output and waits for original exit', () async {
    final launch = observerLaunch();
    final bytes = utf8.encode('${jsonEncode(observerWire(launch))}\n');
    var reads = 0, polls = 0, checks = 0;
    final pump = ImportedLinkedDartObserverResultPump.forTesting(
      launch: launch,
      observerPid: 12345,
      readStdout: () {
        reads++;
        return reads == 1
            ? bytes.sublist(0, 10)
            : reads == 2
            ? bytes.sublist(10)
            : null;
      },
      readStderr: () => null,
      pollExit: () {
        polls++;
        return polls == 1 ? null : 0;
      },
      checkOwner: () {
        checks++;
      },
      elapsed: () => Duration.zero,
    );
    await pump.run();
    expect(pump.succeeded, true);
    expect(reads, 3);
    expect(polls, 2);
    expect(checks, greaterThan(10));
    expect(pump.establishesOwnership, false);
    expect(pump.authorizesExecution, false);
    await expectLater(pump.run(), throwsStateError);
    expect(pump.succeeded, false);
  });

  test('observer result collector refuses stderr extra stdout EOF failed exit and missing frame', () async {
    final launch = observerLaunch();
    final bytes = utf8.encode('${jsonEncode(observerWire(launch))}\n');
    for (final mode in [
      'stderr',
      'extra',
      'eof',
      'status',
      'missing',
      'invalid-status',
    ]) {
      var reads = 0;
      final pump = ImportedLinkedDartObserverResultPump.forTesting(
        launch: launch,
        observerPid: 12345,
        readStdout: () {
          reads++;
          if (mode == 'missing') return null;
          if (mode == 'eof') return <int>[];
          return reads == 1
              ? bytes
              : mode == 'extra'
              ? <int>[1]
              : null;
        },
        readStderr: () => mode == 'stderr' ? <int>[1] : null,
        pollExit: () => mode == 'status'
            ? 256
            : mode == 'invalid-status'
            ? 999999
            : 0,
        checkOwner: () {},
        elapsed: () => Duration.zero,
      );
      await expectLater(pump.run(), throwsStateError);
      expect(pump.succeeded, false);
    }
  });

  test('observer result collector Stop deadline and hidden replay invalidate in-flight reads', () async {
    final launch = observerLaunch();
    final bytes = utf8.encode('${jsonEncode(observerWire(launch))}\n');
    for (final mode in [
      'stop',
      'deadline',
      'replay',
      'owner',
      'owner-deadline',
    ]) {
      var elapsed = Duration.zero, reads = 0;
      late ImportedLinkedDartObserverResultPump pump;
      pump = ImportedLinkedDartObserverResultPump.forTesting(
        launch: launch,
        observerPid: 12345,
        readStdout: () {
          reads++;
          if (mode == 'stop') pump.stop();
          if (mode == 'deadline') elapsed = const Duration(seconds: 5);
          if (mode == 'replay') unawaited(pump.run().catchError((Object _) {}));
          if (mode == 'owner') throw StateError('Original owner lost');
          return bytes;
        },
        readStderr: () => null,
        pollExit: () => 0,
        checkOwner: () {
          if (mode == 'owner-deadline') elapsed = const Duration(seconds: 5);
        },
        elapsed: () => elapsed,
      );
      await expectLater(pump.run(), throwsStateError);
      expect(pump.succeeded, false);
      expect(reads, mode == 'owner-deadline' ? 0 : 1);
    }
  });

  test('observer result collector Stop across an async pause prevents another read', () async {
    late ImportedLinkedDartObserverResultPump pump;
    var reads = 0;
    pump = ImportedLinkedDartObserverResultPump.forTesting(
      launch: observerLaunch(),
      observerPid: 12345,
      readStdout: () {
        reads++;
        scheduleMicrotask(pump.stop);
        return null;
      },
      readStderr: () => null,
      pollExit: () => null,
      checkOwner: () {},
      elapsed: () => Duration.zero,
    );
    await expectLater(pump.run(), throwsStateError);
    expect(reads, 1);
    expect(pump.succeeded, false);
  });

  test('observer continuity release binds observer PID and complete observer context', () {
    final launch = observerLaunch();
    final raw = launch.releaseForTesting(12345);
    final wire = jsonDecode(raw) as Map<String, dynamic>;
    expect(wire.keys, [
      'version',
      'scope',
      'observer_pid',
      'nonce',
      'observer_context_sha256',
    ]);
    expect(wire['observer_pid'], 12345);
    expect(
      wire['observer_context_sha256'],
      sha256.convert(utf8.encode(launch.contextJson)).toString(),
    );
    expect(
      wire['observer_context_sha256'],
      isNot(jsonDecode(launch.contextJson)['context_sha256']),
    );
    expect(raw, endsWith('\n'));
    expect(utf8.encode(raw).length, lessThanOrEqualTo(1024));
    for (final invalid in [0, 1, -1, 0x80000000, pid]) {
      expect(() => launch.releaseForTesting(invalid), throwsFormatException);
    }
  });

  Map<String, Object> producerPreflightWire(
    ImportedLinkedDartWorkspaceLaunch launch,
  ) => {
    'version': 1,
    'scope': 'asg-linked-workspace-parent-preflight',
    'pid': 12345,
    'nonce': launch.nonce,
    'request_sha256': launch.requestDigest,
    'transport': publicationTransport,
    'workspace': publicationWorkspace,
    'captured_files': 5,
  };
  ImportedLinkedDartWorkspacePreflightFrame producerPreflight(
    ImportedLinkedDartWorkspaceLaunch launch,
  ) => ImportedLinkedDartWorkspacePreflightFrame.forTesting(
    launch: launch,
    childPid: 12345,
    transport: publicationTransport,
    workspace: publicationWorkspace,
  );

  test('producer preflight accepts exact chunked input frame and releases complete source context once', () {
    final launch = publicationLaunch();
    final bytes = utf8.encode('${jsonEncode(producerPreflightWire(launch))}\n');
    final frame = producerPreflight(launch);
    for (var index = 0; index < bytes.length; index += 7) {
      frame.add(
        bytes.sublist(
          index,
          index + 7 < bytes.length ? index + 7 : bytes.length,
        ),
      );
    }
    frame.finish();
    expect(frame.complete, true);
    expect(frame.establishesOwnership, false);
    expect(frame.authorizesExecution, false);
    final release = frame.releaseForTesting();
    final packet = jsonDecode(release) as Map<String, dynamic>;
    expect(packet.keys, ['version', 'scope', 'pid', 'nonce', 'context_sha256']);
    expect(packet['scope'], 'asg-linked-workspace-source-release');
    expect(packet['pid'], 12345);
    expect(
      packet['context_sha256'],
      sha256.convert(utf8.encode(launch.contextJson)).toString(),
    );
    expect(packet['context_sha256'], isNot(launch.requestDigest));
    expect(release, endsWith('\n'));
    expect(utf8.encode(release).length, lessThanOrEqualTo(1024));
    expect(frame.releaseForTesting, throwsStateError);
  });

  test('producer preflight rejects premature releases mismatched input evidence and unsafe parent profiles', () {
    final launch = publicationLaunch();
    final bytes = utf8.encode('${jsonEncode(producerPreflightWire(launch))}\n');
    final early = producerPreflight(launch);
    expect(early.releaseForTesting, throwsStateError);
    early.add(bytes);
    early.finish();
    expect(early.releaseForTesting, throwsStateError);
    final unfinished = producerPreflight(launch)..add(bytes);
    expect(unfinished.releaseForTesting, throwsStateError);
    for (final field in [
      'pid',
      'nonce',
      'request_sha256',
      'captured_files',
      'scope',
    ]) {
      final wire = producerPreflightWire(launch);
      wire[field] = field == 'captured_files'
          ? 4
          : field == 'pid'
          ? 12346
          : 'wrong';
      expect(
        () =>
            producerPreflight(launch).add(utf8.encode('${jsonEncode(wire)}\n')),
        throwsFormatException,
      );
    }
    for (final root in [
      <int>[],
      [...publicationTransport]..[1] = 999,
      [...publicationTransport]..[2] = 0x41ff,
      [...publicationTransport]..[3] = 0,
      [...publicationTransport]..[7] = 999,
      [...publicationTransport]..[8] = 999,
    ]) {
      expect(
        () => ImportedLinkedDartWorkspacePreflightFrame.forTesting(
          launch: launch,
          childPid: 12345,
          transport: root,
          workspace: publicationWorkspace,
        ),
        throwsFormatException,
      );
    }
    for (final child in [0, 1, -1, 0x80000000, pid]) {
      expect(
        () => ImportedLinkedDartWorkspacePreflightFrame.forTesting(
          launch: launch,
          childPid: child,
          transport: publicationTransport,
          workspace: publicationWorkspace,
        ),
        throwsFormatException,
      );
    }
  });

  test('publication receipt expectation refuses foreign parent or session group ownership', () {
    for (final sessionChanged in [false, true]) {
      expect(
        () => ImportedLinkedDartNativePublicationFrame.forTesting(
          launch: publicationLaunch(),
          childPid: 12345,
          transport: publicationTransport,
          workspace: sessionChanged
              ? publicationWorkspace
              : ([...publicationWorkspace]..[8] = 999),
          session: sessionChanged
              ? ([...publicationSession]..[8] = 999)
              : publicationSession,
        ),
        throwsFormatException,
      );
    }
  });

  test(
    'bounded release writer preserves offsets across partial EINTR and EAGAIN',
    () async {
      final calls = <(int, int)>[];
      final returns = <(int, int)>[(2, 999), (-1, 4), (-1, 35), (3, 0)];
      var fences = 0, pauses = 0;
      final writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
        byteCount: 5,
        write: (offset, remaining) {
          calls.add((offset, remaining));
          return returns.removeAt(0);
        },
        checkOwner: () => fences++,
        pause: () async {
          pauses++;
        },
      );
      await writer.run();
      expect(calls, [(0, 5), (2, 3), (2, 3), (2, 3)]);
      expect(pauses, 1);
      expect(fences, greaterThan(calls.length * 2));
      expect(writer.succeeded, true);
      expect(writer.authorizesExecution, false);
      await expectLater(writer.run(), throwsStateError);
      expect(writer.succeeded, false);
    },
  );

  test(
    'bounded release writer refuses invalid lengths and native results',
    () async {
      for (final length in [0, -1, 1025]) {
        expect(
          () => ImportedLinkedDartBoundedReleaseWrite.forTesting(
            byteCount: length,
            write: (_, _) => throw StateError('No write permitted'),
            checkOwner: () {},
            pause: () async {},
          ),
          throwsFormatException,
        );
      }
      for (final response in [(0, 0), (6, 0), (-2, 35), (-1, 32)]) {
        var calls = 0;
        final writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
          byteCount: 5,
          write: (_, _) {
            calls++;
            return response;
          },
          checkOwner: () {},
          pause: () async {
            fail('No retry on invalid native result');
          },
        );
        await expectLater(writer.run(), throwsStateError);
        expect(calls, 1);
        expect(writer.succeeded, false);
        await expectLater(writer.run(), throwsStateError);
        expect(calls, 1);
      }
    },
  );

  test('bounded release writer caps interrupted writes without treating them as pending', () async {
    var calls = 0;
    final writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
      byteCount: 1024,
      write: (_, remaining) {
        calls++;
        expect(remaining, 1024);
        return (-1, 4);
      },
      checkOwner: () {},
      pause: () async {
        fail('EINTR never means pending');
      },
    );
    await expectLater(writer.run(), throwsStateError);
    expect(calls, 8);
    expect(writer.succeeded, false);
  });

  test('bounded release writer Stop before during and after final write stays sticky', () async {
    for (final phase in ['before', 'write', 'pause', 'final']) {
      late ImportedLinkedDartBoundedReleaseWrite writer;
      var calls = 0;
      writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
        byteCount: 5,
        write: (_, _) {
          calls++;
          if (phase == 'write' || phase == 'final') writer.stop();
          return phase == 'final' ? (5, 0) : (-1, 35);
        },
        checkOwner: () {},
        pause: () async {
          writer.stop();
        },
      );
      if (phase == 'before') writer.stop();
      await expectLater(writer.run(), throwsStateError);
      expect(calls, phase == 'before' ? 0 : 1);
      expect(writer.succeeded, false);
    }
  });

  test('bounded release writer uses original owner deadline across awaited readiness', () async {
    var expired = false, calls = 0;
    final writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
      byteCount: 5,
      write: (_, _) {
        calls++;
        return (-1, 35);
      },
      checkOwner: () {
        if (expired) throw StateError('Original deadline expired');
      },
      pause: () async {
        expired = true;
      },
    );
    await expectLater(writer.run(), throwsStateError);
    expect(calls, 1);
    expect(writer.succeeded, false);
  });

  test(
    'bounded release writer swallowed reentry cannot acknowledge bytes',
    () async {
      late ImportedLinkedDartBoundedReleaseWrite writer;
      Future<void>? nested;
      var calls = 0;
      writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
        byteCount: 5,
        write: (_, _) {
          calls++;
          nested = expectLater(writer.run(), throwsStateError);
          return (5, 0);
        },
        checkOwner: () {},
        pause: () async {},
      );
      await expectLater(writer.run(), throwsStateError);
      expect(nested, isNotNull);
      await nested;
      expect(calls, 1);
      expect(writer.succeeded, false);
    },
  );

  test(
    'bounded release writer callback failures cannot retry or retain success',
    () async {
      for (final phase in ['owner', 'write', 'pause']) {
        var calls = 0, pauses = 0;
        final writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
          byteCount: 5,
          write: (_, _) {
            calls++;
            if (phase == 'write') {
              throw StateError('Native write callback failed');
            }
            return (-1, 35);
          },
          checkOwner: () {
            if (phase == 'owner') {
              throw StateError('Original owner unavailable');
            }
          },
          pause: () async {
            pauses++;
            throw StateError('Readiness wait failed');
          },
        );
        await expectLater(writer.run(), throwsStateError);
        expect(calls, phase == 'owner' ? 0 : 1);
        expect(pauses, phase == 'pause' ? 1 : 0);
        expect(writer.succeeded, false);
        await expectLater(writer.run(), throwsStateError);
        expect(calls, phase == 'owner' ? 0 : 1);
      }
    },
  );

  test(
    'bounded release writer checks original owner after final acknowledgement',
    () async {
      var calls = 0, fences = 0;
      final writer = ImportedLinkedDartBoundedReleaseWrite.forTesting(
        byteCount: 1024,
        write: (offset, remaining) {
          calls++;
          expect(offset, 0);
          expect(remaining, 1024);
          return (1024, 0);
        },
        checkOwner: () {
          fences++;
          if (fences == 3) throw StateError('Owner expired at final fence');
        },
        pause: () async {
          fail('Full write does not wait');
        },
      );
      await expectLater(writer.run(), throwsStateError);
      expect(calls, 1);
      expect(fences, 3);
      expect(writer.succeeded, false);
    },
  );

  test('opaque producer receipt is bounded immutable and supplies no decoded authority', () {
    final receipt = ImportedLinkedDartOpaqueReceipt.forTesting();
    expect(() => receipt.bytes, throwsStateError);
    receipt.add(ascii.encode('{"opaque":'));
    receipt.add(ascii.encode('true}\n'));
    receipt.finish();
    expect(ascii.decode(receipt.bytes), '{"opaque":true}\n');
    expect(() => receipt.bytes.add(0), throwsUnsupportedError);
    expect(receipt.establishesOwnership, false);
    expect(receipt.authorizesExecution, false);
    expect(() => receipt.add([32]), throwsFormatException);
    expect(() => receipt.bytes, throwsStateError);
  });

  test('opaque producer receipt rejects excess data duplicate lines controls and incomplete EOF', () {
    for (final bytes in [
      List.filled(1025, 65),
      <int>[10],
      <int>[123, 10, 125],
      <int>[123, 0, 125, 10],
      <int>[123, 255, 125, 10],
      ascii.encode('{}\n{}\n'),
    ]) {
      expect(
        () => ImportedLinkedDartOpaqueReceipt.forTesting().add(bytes),
        throwsFormatException,
      );
    }
    final missing = ImportedLinkedDartOpaqueReceipt.forTesting()
      ..add(ascii.encode('{}'));
    expect(missing.finish, throwsFormatException);
    final exact = ImportedLinkedDartOpaqueReceipt.forTesting()
      ..add([...List.filled(1023, 65), 10]);
    exact.finish();
    expect(exact.bytes.length, 1024);
    expect(exact.finish, throwsFormatException);
  });

  Map<String, Object> publicationWire(
    ImportedLinkedDartWorkspaceLaunch launch,
  ) => {
    'version': 1,
    'scope': 'asg-linked-workspace-publication-probe',
    'child_pid': 12345,
    'nonce': launch.nonce,
    'context_sha256': sha256
        .convert(utf8.encode(launch.contextJson))
        .toString(),
    'transport': publicationTransport,
    'workspace': publicationWorkspace,
    'session': publicationSession,
    'captured_files': 5,
  };
  ImportedLinkedDartNativePublicationFrame publicationFrame(
    ImportedLinkedDartWorkspaceLaunch launch, {
    int childPid = 12345,
    List<int> transport = publicationTransport,
    List<int> workspace = publicationWorkspace,
    List<int> session = publicationSession,
  }) => ImportedLinkedDartNativePublicationFrame.forTesting(
    launch: launch,
    childPid: childPid,
    transport: transport,
    workspace: workspace,
    session: session,
  );

  test('publication frame snapshots observed facts and binds complete context across chunks', () {
    final launch = publicationLaunch(),
        bytes = utf8.encode(
          '${jsonEncode(publicationWire(publicationLaunch()))}\n',
        );
    for (var split = 0; split <= bytes.length; split++) {
      final transport = [...publicationTransport];
      final frame = publicationFrame(launch, transport: transport);
      transport[1] =
          999; // Later caller mutation cannot redefine the expectation.
      frame.add(bytes.sublist(0, split));
      frame.add(bytes.sublist(split));
      frame.finish();
      expect(frame.complete, true);
      expect(frame.authorizesExecution, false);
      expect(frame.establishesOwnership, false);
      expect(() => frame.add([]), throwsStateError);
    }
    final changed = publicationLaunch(budget: 29999),
        frame = publicationFrame(changed);
    expect(() => frame.add(bytes), throwsFormatException);
    expect(frame.complete, false);
  });

  test('publication frame rejects relabelled, replayed and noncanonical receipts permanently', () {
    final launch = publicationLaunch(),
        wire = publicationWire(publicationLaunch());
    final canonical = '${jsonEncode(wire)}\n';
    final variants = [
      for (final change in <Map<String, Object>>[
        {'child_pid': 12346},
        {'nonce': 'b' * 32},
        {'context_sha256': 'b' * 64},
        {'scope': 'asg-linked-workspace-parent-preflight'},
        {'captured_files': 6},
        {
          'session': [1, 24, 0x8180, 1, 5, 100, 102, 501, 20],
        },
      ])
        '${jsonEncode({...wire, ...change})}\n',
      '$canonical$canonical',
      jsonEncode(wire),
      '${jsonEncode(wire)} \n',
      '${jsonEncode(Map.fromEntries(wire.entries.toList().reversed))}\n',
      canonical.replaceFirst('{', '{"version":1,'),
    ];
    for (final value in variants) {
      final frame = publicationFrame(launch);
      try {
        frame.add(utf8.encode(value));
        expect(frame.finish, throwsFormatException);
      } on FormatException {
        /* Mismatch may precede the terminal check. */
      }
      expect(frame.complete, false);
      expect(() => frame.add(utf8.encode(canonical)), throwsStateError);
    }
  });

  test('publication expectation refuses malformed or foreign physical observations', () {
    final launch = publicationLaunch();
    for (final stamp in <List<int>>[
      [], [...publicationSession, -1],
      [1, 23, 0x8184, 1, 5, 100, 102, 501, 20], // Public file.
      [1, 23, 0x8180, 2, 5, 100, 102, 501, 20], // Still hard-linked.
      [1, 23, 0x8180, 1, 4, 100, 102, 501, 20], // Wrong PID body length.
      [1, 23, 0x8180, 1, 5, 100, 102, 502, 20], // Foreign owner.
      [1, 21, 0x8180, 1, 5, 100, 102, 501, 20], // Parent inode alias.
    ]) {
      expect(
        () => publicationFrame(launch, session: stamp),
        throwsFormatException,
      );
    }
    for (final pid in [0, 1, -1, 0x80000000]) {
      expect(
        () => publicationFrame(launch, childPid: pid),
        throwsFormatException,
      );
    }
    expect(
      () => publicationFrame(
        launch,
        transport: [1, 99, 0x41c0, 2, 128, 100, 101, 501, 20],
      ),
      throwsFormatException,
    );
    expect(
      () => publicationFrame(
        launch,
        workspace: [1, 99, 0x41c0, 2, 128, 100, 100, 501, 20],
      ),
      throwsFormatException,
    );
  });

  test('sealed live handoff uses verified output transition and original creator lifetimes', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories(),
        request = nativeDiagnostic();
    final assets = {for (final name in sdkAssets) name: '# fixed 😀\n'};
    const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    late ImportedLinkedDartOriginalHandoff saved;
    final pending = owned.prepareWithSealedHandoffForTesting(
      request: request,
      nonce: nonce,
      assets: assets,
      budgetMilliseconds: 30000,
      handoff: (borrow) async {
        saved = borrow;
        expect(owned.transportPopulated, true);
        expect(owned.sealedReadbackVerifiedForTesting, true);
        expect(owned.transport.listSync().length, 5);
        expect(owned.workspace.listSync(), isEmpty);
        for (final file in owned.transport.listSync()) {
          expect(File(file.path).statSync().mode & 0x1ff, 0x100);
        }
        borrow.verify();
        expect(borrow.verifyFixedMetadataArgumentsForTesting, throwsStateError);
        expect(
          borrow.verifyFixedWorkspaceArgumentsForTesting,
          throwsStateError,
        );
        expect(
          borrow.verifyFixedPublicationArgumentsForTesting,
          throwsStateError,
        );
        borrow.installFixedActions();
        borrow.verifyFixedMetadataArgumentsForTesting();
        borrow.verifyFixedWorkspaceArgumentsForTesting();
        borrow.verifyFixedPublicationArgumentsForTesting();
        expect(
          borrow.verifyFixedPublicationArgumentsForTesting,
          throwsStateError,
        );
        expect(
          borrow.verifyFixedWorkspaceArgumentsForTesting,
          throwsStateError,
        );
        expect(borrow.verifyFixedMetadataArgumentsForTesting, throwsStateError);
        expect(borrow.descriptorsInstalled, true);
        expect(borrow.authorizesExecution, false);
      },
    );
    assets
        .clear(); // Provider mutation after entry cannot change bound payload.
    await pending;
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    expect(saved.verify, throwsStateError);
    expect(saved.verifyFixedMetadataArgumentsForTesting, throwsStateError);
    expect(saved.verifyFixedWorkspaceArgumentsForTesting, throwsStateError);
    expect(saved.verifyFixedPublicationArgumentsForTesting, throwsStateError);
    expect(saved.installFixedActions, throwsStateError);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test(
    'fixed native arguments refuse interpreter replacement before allocation',
    () async {
      final owned = ImportedLinkedDartWorkspaceDirectories(),
          request = nativeDiagnostic();
      await owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        assets: {for (final name in sdkAssets) name: '# fixed\n'},
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          borrow.installFixedActions();
          File(request.python).writeAsStringSync('# changed interpreter\n');
          expect(
            borrow.verifyFixedPublicationArgumentsForTesting,
            throwsA(isA<FileSystemException>()),
          );
          expect(
            borrow.verifyFixedPublicationArgumentsForTesting,
            throwsStateError,
          );
          expect(
            borrow.verifyFixedWorkspaceArgumentsForTesting,
            throwsA(isA<FileSystemException>()),
          );
          expect(
            borrow.verifyFixedWorkspaceArgumentsForTesting,
            throwsStateError,
          );
          expect(
            borrow.verifyFixedMetadataArgumentsForTesting,
            throwsA(isA<FileSystemException>()),
          );
          expect(
            borrow.verifyFixedMetadataArgumentsForTesting,
            throwsStateError,
          );
        },
      );
      final container = owned.transport.parent;
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      await owned.retireTransport();
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
    },
  );

  test('sealed handoff Stop revokes borrows while recovery waits all known resource settlement', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories(),
        request = nativeDiagnostic();
    final assets = {for (final name in sdkAssets) name: '# fixed\n'};
    final entered = Completer<void>(), release = Completer<void>();
    late ImportedLinkedDartOriginalHandoff saved;
    final failed = expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        assets: assets,
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          saved = borrow;
          borrow.verify();
          entered.complete();
          await release.future;
          expect(borrow.verify, throwsStateError);
        },
      ),
      throwsStateError,
    );
    await entered.future;
    owned.stop();
    expect(saved.installFixedActions, throwsStateError);
    var recovered = false;
    final recovery = owned.recoverEmpty().then((_) {
      recovered = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(recovered, false);
    release.complete();
    await failed;
    await recovery;
    expect(owned.cleanupConfirmed, true);
  });

  test('sealed handoff refuses file or catalog tampering and preserves every output', () async {
    for (final fault in ['body', 'foreign']) {
      final owned = ImportedLinkedDartWorkspaceDirectories(),
          request = nativeDiagnostic();
      final assets = {for (final name in sdkAssets) name: '# fixed\n'};
      late Directory container;
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          assets: assets,
          budgetMilliseconds: 30000,
          handoff: (borrow) async {
            container = owned.transport.parent;
            if (fault == 'body') {
              final file = File('${owned.transport.path}/${sdkAssets.first}');
              _NativeRoleFixture.changeMode(file.path, 0x180);
              file.writeAsStringSync('# other\n');
              _NativeRoleFixture.changeMode(file.path, 0x100);
            } else {
              File('${owned.transport.path}/foreign').writeAsStringSync('keep');
            }
            expect(borrow.verify, throwsStateError);
            expect(borrow.installFixedActions, throwsStateError);
          },
        ),
        throwsStateError,
      );
      addTearDown(() {
        if (container.existsSync()) container.deleteSync(recursive: true);
      });
      final before = {
        for (final file in owned.transport.listSync())
          file.path: File(file.path).readAsBytesSync(),
      };
      await expectLater(owned.retireTransport(), throwsStateError);
      for (final file in before.entries) {
        expect(File(file.key).readAsBytesSync(), file.value);
      }
      expect(owned.cleanupConfirmed, false);
    }
  });

  test('sealed borrowed plan cannot outlive population retirement even with original FD still held', () async {
    final owned = ImportedLinkedDartWorkspaceDirectories(),
        request = nativeDiagnostic();
    final assets = {for (final name in sdkAssets) name: '# fixed\n'};
    late ImportedLinkedDartOriginalHandoff saved;
    await expectLater(
      owned.prepareWithSealedHandoffForTesting(
        request: request,
        nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        assets: assets,
        budgetMilliseconds: 30000,
        handoff: (borrow) async {
          saved = borrow;
          borrow.verify();
          await owned.retireTransport();
          expect(borrow.verify, throwsStateError);
          expect(borrow.installFixedActions, throwsStateError);
        },
      ),
      throwsStateError,
    );
    expect(saved.verify, throwsStateError);
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('sealed preparation never hands out a borrow after Stop or invalid asset admission', () async {
    final request = nativeDiagnostic();
    for (final fault in ['stop', 'assets']) {
      late ImportedLinkedDartWorkspaceDirectories owned;
      var callbacks = 0;
      owned = ImportedLinkedDartWorkspaceDirectories(
        beforePopulationWorkerForTesting: () {
          if (fault == 'stop') owned.stop();
        },
      );
      final assets = {for (final name in sdkAssets) name: '# fixed\n'};
      if (fault == 'assets') assets.remove(sdkAssets.first);
      await expectLater(
        owned.prepareWithSealedHandoffForTesting(
          request: request,
          nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          assets: assets,
          budgetMilliseconds: 30000,
          handoff: (_) async {
            callbacks++;
          },
        ),
        fault == 'stop' ? throwsStateError : throwsFormatException,
      );
      expect(callbacks, 0);
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
    }
  });

  test('native child return adapter accepts only original terminal PID and ignores stale errno', () {
    for (final bad in [0, 1, pid, 0xffffffff]) {
      expect(
        () => ImportedLinkedDartNativeChildOperations.forTesting(
          childPid: bad,
          waitPid: (_, _, _) => 0,
          killPid: (_, _) => 0,
          readErrno: () => 0,
        ),
        throwsFormatException,
      );
    }
    var waits = 0;
    final ops = ImportedLinkedDartNativeChildOperations.forTesting(
      childPid: 424242,
      waitPid: (child, status, options) {
        expect(child, 424242);
        expect(options, 1);
        waits++;
        status.value = waits == 1 ? 0xffff : 7 << 8;
        return waits == 1 ? 0 : child;
      },
      killPid: (_, _) => throw StateError('No kill'),
      readErrno: () => throw StateError('No errno on success'),
    );
    expect(ops.pollExit(424242), isNull);
    expect(ops.pollExit(424242), 7 << 8);
    expect(ops.pollExit(424242), 7 << 8);
    ops.signalChild(424242, 15);
    expect(waits, 2);
    expect(ops.authorizesExecution, false);
  });

  test(
    'native child EINTR retries are bounded and never become pending ownership',
    () {
      for (final exhausted in [false, true]) {
        var waits = 0, kills = 0;
        final ops = ImportedLinkedDartNativeChildOperations.forTesting(
          childPid: 424242,
          waitPid: (child, status, options) {
            expect(options, 1);
            waits++;
            if (exhausted || waits < 3) return -1;
            status.value = 15;
            return child;
          },
          killPid: (_, _) {
            kills++;
            return 0;
          },
          readErrno: () => 4,
        );
        if (exhausted) {
          expect(() => ops.pollExit(424242), throwsStateError);
          expect(waits, 8);
          expect(() => ops.pollExit(424242), throwsStateError);
          expect(() => ops.signalChild(424242, 15), throwsStateError);
          expect(waits, 8);
          expect(ops.ownershipUnknown, true);
        } else {
          expect(ops.pollExit(424242), 15);
          expect(waits, 3);
        }
        expect(kills, 0);
      }
    },
  );

  test('native ECHILD wrong returned PID invalid status and lost return never permit signalling', () {
    for (final fault in [
      'ECHILD',
      'other-pid',
      'stopped',
      'continued',
      'throw',
    ]) {
      var waits = 0, kills = 0;
      final ops = ImportedLinkedDartNativeChildOperations.forTesting(
        childPid: 424242,
        waitPid: (child, status, options) {
          waits++;
          if (fault == 'throw') throw StateError('Native wait result lost');
          status.value = fault == 'stopped'
              ? 0x7f
              : fault == 'continued'
              ? 0xffff
              : 0;
          return fault == 'ECHILD'
              ? -1
              : fault == 'other-pid'
              ? 424243
              : child;
        },
        killPid: (_, _) {
          kills++;
          return 0;
        },
        readErrno: () => 10,
      );
      expect(() => ops.signalChild(424242, 15), throwsStateError);
      expect(waits, 1);
      expect(kills, 0);
      expect(ops.ownershipUnknown, true);
      expect(() => ops.pollExit(424242), throwsStateError);
      expect(waits, 1);
    }
  });

  test('native positive child signals are one attempt and reject arbitrary targets or signals', () {
    for (final fault in ['repeat', 'target', 'signal', 'kill-error']) {
      var waits = 0, kills = 0;
      final ops = ImportedLinkedDartNativeChildOperations.forTesting(
        childPid: 424242,
        waitPid: (_, _, _) {
          waits++;
          return 0;
        },
        killPid: (child, signal) {
          expect(child, 424242);
          expect(signal, 15);
          kills++;
          return fault == 'kill-error' ? -1 : 0;
        },
        readErrno: () => fault == 'kill-error' ? 4 : 0,
      );
      if (fault == 'repeat') {
        ops.signalChild(424242, 15);
        expect(() => ops.signalChild(424242, 15), throwsStateError);
        expect(kills, 1);
        expect(waits, 1);
      } else if (fault == 'kill-error') {
        expect(() => ops.signalChild(424242, 15), throwsStateError);
        expect(() => ops.signalChild(424242, 9), throwsStateError);
        expect(kills, 1);
        expect(waits, 1);
        expect(ops.ownershipUnknown, true);
      } else {
        expect(
          () => ops.signalChild(
            fault == 'target' ? 424243 : 424242,
            fault == 'signal' ? 0 : 15,
          ),
          throwsStateError,
        );
        expect(kills, 0);
        expect(waits, 0);
      }
    }
  });

  test('native ESRCH requires exact-child terminal wait proof and ECHILD remains unknown', () {
    for (final lost in [false, true]) {
      var waits = 0, kills = 0, error = 0;
      final ops = ImportedLinkedDartNativeChildOperations.forTesting(
        childPid: 424242,
        waitPid: (child, status, options) {
          waits++;
          if (waits == 1) return 0;
          if (lost) {
            error = 10;
            return -1;
          }
          status.value = 9;
          return child;
        },
        killPid: (child, signal) {
          expect(child, greaterThan(1));
          kills++;
          error = 3;
          return -1;
        },
        readErrno: () => error,
      );
      if (lost) {
        expect(() => ops.signalChild(424242, 15), throwsStateError);
        expect(ops.ownershipUnknown, true);
      } else {
        ops.signalChild(424242, 15);
        expect(ops.terminalStatus, 9);
        ops.signalChild(424242, 9);
      }
      expect(kills, 1);
      expect(waits, 2);
    }
  });

  test('native child adapter shares existing bounded settlement without renewing on EINTR', () async {
    final request = nativeDiagnostic(), issuer = Object();
    var now = Duration.zero, waits = 0, lastSignal = 0;
    final signals = <int>[];
    final ops = ImportedLinkedDartNativeChildOperations.forTesting(
      childPid: 424242,
      waitPid: (child, status, options) {
        waits++;
        if (waits == 1) return -1;
        if (lastSignal == 9) {
          status.value = 9;
          return child;
        }
        return 0;
      },
      killPid: (child, signal) {
        expect(child, 424242);
        signals.add(signal);
        lastSignal = signal;
        return 0;
      },
      readErrno: () => 4,
    );
    final attempt = ImportedLinkedDartSpawnAttempt(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      pollExit: ops.pollExit,
      signalChild: ops.signalChild,
      clockForTesting: () => now,
      delayForTesting: (d) async {
        now += d;
      },
    );
    attempt.begin(request: request, issuer: issuer);
    attempt.observeResult(code: 0, childPid: 424242);
    attempt.stop();
    await attempt.settle();
    expect(signals, [15, 9]);
    expect(now, const Duration(milliseconds: 500));
    expect(attempt.processSettled, true);
    expect(ops.ownershipUnknown, false);
    final before = waits;
    await attempt.settle();
    expect(waits, before);
  });

  test('native callback reentry cannot hide lost ownership behind a successful return', () {
    var waits = 0, kills = 0;
    late ImportedLinkedDartNativeChildOperations ops;
    ops = ImportedLinkedDartNativeChildOperations.forTesting(
      childPid: 424242,
      waitPid: (_, _, _) {
        waits++;
        expect(() => ops.pollExit(424242), throwsStateError);
        return 0;
      },
      killPid: (_, _) {
        kills++;
        return 0;
      },
      readErrno: () => 0,
    );
    expect(() => ops.pollExit(424242), throwsStateError);
    expect(ops.ownershipUnknown, true);
    expect(waits, 1);
    expect(kills, 0);
  });

  test(
    'native PID publication precedes Stop owner and output failure checks',
    () async {
      final request = nativeDiagnostic(), issuer = Object();
      for (final fault in ['stop', 'owner', 'hook']) {
        var spawned = 0, killed = 0, exited = false, ownerRevoked = false;
        late ImportedLinkedDartSpawnPublication publication;
        publication = ImportedLinkedDartSpawnPublication.forTesting(
          request: request,
          issuer: issuer,
          checkOwner: () {
            if (ownerRevoked) throw StateError('Owner revoked');
          },
          nativeSpawn: (slot) {
            expect(slot.value, 0);
            spawned++;
            slot.value = 424242;
            return 0;
          },
          waitPid: (child, status, options) {
            expect(child, 424242);
            expect(options, 1);
            if (exited) {
              status.value = 15;
              return child;
            }
            return 0;
          },
          killPid: (child, signal) {
            expect(child, 424242);
            expect(signal, 15);
            killed++;
            exited = true;
            return 0;
          },
          readErrno: () => 0,
          afterPublicationForTesting: () {
            expect(publication.publishedPidForTesting, 424242);
            expect(publication.returnCodeForTesting, 0);
            if (fault == 'stop') publication.stop();
            if (fault == 'owner') ownerRevoked = true;
            if (fault == 'hook') {
              throw StateError('Postpublication output failure');
            }
          },
        );
        expect(
          () => publication.start(request: request, issuer: issuer),
          throwsStateError,
        );
        expect(publication.processSettled, false);
        await publication.settle();
        expect(publication.processSettled, true);
        expect(publication.ownershipUnknown, false);
        expect(publication.authorizesExecution, false);
        expect(spawned, 1);
        expect(killed, 1);
      }
    },
  );

  test(
    'known native spawn error with zero PID creates no child and cannot retry',
    () async {
      final request = nativeDiagnostic(), issuer = Object();
      var calls = 0;
      final publication = ImportedLinkedDartSpawnPublication.forTesting(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        nativeSpawn: (slot) {
          expect(slot.value, 0);
          calls++;
          return 2;
        },
        waitPid: (_, _, _) => throw StateError('No wait'),
        killPid: (_, _) => throw StateError('No kill'),
        readErrno: () => 0,
      );
      expect(
        () => publication.start(request: request, issuer: issuer),
        throwsStateError,
      );
      expect(publication.publishedPidForTesting, 0);
      expect(publication.returnCodeForTesting, 2);
      await publication.settle();
      expect(publication.processSettled, true);
      expect(
        () => publication.start(request: request, issuer: issuer),
        throwsStateError,
      );
      expect(calls, 1);
    },
  );

  test('malformed native PID publication remains unknown and never supplies signal authority', () async {
    final request = nativeDiagnostic(), issuer = Object();
    for (final reported in [0, 1, pid, -1, 424242]) {
      var calls = 0;
      final publication = ImportedLinkedDartSpawnPublication.forTesting(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        nativeSpawn: (slot) {
          slot.value = reported;
          return reported == 424242 ? 2 : 0;
        },
        waitPid: (_, _, _) {
          calls++;
          return 0;
        },
        killPid: (_, _) {
          calls++;
          return 0;
        },
        readErrno: () => 0,
      );
      expect(
        () => publication.start(request: request, issuer: issuer),
        throwsStateError,
      );
      expect(publication.publishedPidForTesting, reported);
      await expectLater(publication.settle(), throwsStateError);
      expect(publication.ownershipUnknown, true);
      expect(publication.processSettled, false);
      expect(calls, 0);
    }
  });

  test('throw after native PID slot write retains label but cannot adopt unknown result', () async {
    final request = nativeDiagnostic(), issuer = Object();
    for (final reported in [0, 424242]) {
      var calls = 0;
      final publication = ImportedLinkedDartSpawnPublication.forTesting(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        nativeSpawn: (slot) {
          slot.value = reported;
          throw StateError('Native return lost');
        },
        waitPid: (_, _, _) {
          calls++;
          return 0;
        },
        killPid: (_, _) {
          calls++;
          return 0;
        },
        readErrno: () => 0,
      );
      expect(
        () => publication.start(request: request, issuer: issuer),
        throwsStateError,
      );
      expect(publication.publishedPidForTesting, reported);
      expect(publication.returnCodeForTesting, isNull);
      expect(publication.ownershipUnknown, true);
      await expectLater(publication.settle(), throwsStateError);
      expect(publication.ownershipUnknown, true);
      expect(publication.processSettled, false);
      expect(calls, 0);
    }
  });

  test('retirement during native PID publication cannot turn a late label into ownership', () async {
    final request = nativeDiagnostic(), issuer = Object();
    var calls = 0;
    late ImportedLinkedDartSpawnPublication publication;
    Future<void>? retired, handled;
    publication = ImportedLinkedDartSpawnPublication.forTesting(
      request: request,
      issuer: issuer,
      checkOwner: () {},
      nativeSpawn: (slot) {
        slot.value = 424242;
        retired = publication.settle();
        handled = expectLater(retired!, throwsStateError);
        expect(publication.processSettled, false);
        return 0;
      },
      waitPid: (_, _, _) {
        calls++;
        return 0;
      },
      killPid: (_, _) {
        calls++;
        return 0;
      },
      readErrno: () => 0,
    );
    expect(
      () => publication.start(request: request, issuer: issuer),
      throwsStateError,
    );
    await handled;
    expect(identical(retired, publication.settle()), true);
    expect(publication.publishedPidForTesting, 424242);
    expect(publication.returnCodeForTesting, 0);
    expect(publication.ownershipUnknown, true);
    expect(publication.processSettled, false);
    expect(calls, 0);
  });

  test(
    'Stop in final native admission clock cannot enter the spawn seam',
    () async {
      final request = nativeDiagnostic(), issuer = Object();
      var ownerChecks = 0, spawns = 0, fired = false;
      late ImportedLinkedDartSpawnPublication publication;
      publication = ImportedLinkedDartSpawnPublication.forTesting(
        request: request,
        issuer: issuer,
        checkOwner: () {
          ownerChecks++;
        },
        clockForTesting: () {
          if (ownerChecks >= 2 && !fired) {
            fired = true;
            publication.stop();
          }
          return Duration.zero;
        },
        nativeSpawn: (slot) {
          spawns++;
          slot.value = 424242;
          return 0;
        },
        waitPid: (child, status, options) {
          status.value = 0;
          return child;
        },
        killPid: (_, _) => throw StateError('No child may require signalling'),
        readErrno: () => 0,
      );
      expect(
        () => publication.start(request: request, issuer: issuer),
        throwsStateError,
      );
      expect(fired, true);
      expect(spawns, 0);
      await publication.settle();
      expect(publication.processSettled, true);
      expect(publication.ownershipUnknown, false);
    },
  );

  test('inactive native publication never enters kernel seam and preserves no-child cleanup', () async {
    final request = nativeDiagnostic(), issuer = Object();
    for (final fault in ['stop', 'issuer', 'request', 'deadline']) {
      var calls = 0, now = Duration.zero;
      final publication = ImportedLinkedDartSpawnPublication.forTesting(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        nativeSpawn: (_) {
          calls++;
          return 2;
        },
        waitPid: (_, _, _) {
          calls++;
          return 0;
        },
        killPid: (_, _) {
          calls++;
          return 0;
        },
        readErrno: () => 0,
        clockForTesting: () => now,
      );
      if (fault == 'stop') publication.stop();
      if (fault == 'deadline') now = const Duration(seconds: 30);
      expect(
        () => publication.start(
          request: fault == 'request' ? nativeDiagnostic(runId: 'c') : request,
          issuer: fault == 'issuer' ? Object() : issuer,
        ),
        throwsStateError,
      );
      await publication.settle();
      expect(publication.processSettled, true);
      expect(calls, 0);
    }
  });

  test(
    'native publication reentry cannot invoke native spawn a second time',
    () async {
      final request = nativeDiagnostic(), issuer = Object();
      var spawns = 0, waits = 0;
      late ImportedLinkedDartSpawnPublication publication;
      publication = ImportedLinkedDartSpawnPublication.forTesting(
        request: request,
        issuer: issuer,
        checkOwner: () {},
        nativeSpawn: (slot) {
          spawns++;
          expect(
            () => publication.start(request: request, issuer: issuer),
            throwsStateError,
          );
          slot.value = 424242;
          return 0;
        },
        waitPid: (child, status, options) {
          waits++;
          status.value = 0;
          return child;
        },
        killPid: (_, _) => throw StateError('No kill'),
        readErrno: () => 0,
      );
      publication.start(request: request, issuer: issuer);
      await publication.settle();
      expect(spawns, 1);
      expect(waits, 1);
      expect(publication.processSettled, true);
    },
  );

  Future<ImportedLinkedDartWorkspaceDirectories> parents({
    void Function()? beforePopulationWorker,
    int? stopAfterBytes,
  }) async {
    final value = ImportedLinkedDartWorkspaceDirectories(
      beforePopulationWorkerForTesting: beforePopulationWorker,
      stopAfterPopulationBytesForTesting: stopAfterBytes,
    );
    await value.prepare(request: nativeDiagnostic());
    final container = value.transport.parent;
    addTearDown(() async {
      if (await container.exists()) await container.delete(recursive: true);
    });
    return value;
  }

  test('sealed transport verification binds exact current payload and drains read-only descriptors', () async {
    final owned = await parents(), request = nativeDiagnostic();
    final assets = {
      for (final name in sdkAssets)
        name: name == sdkAssets.first
            ? '${List.filled(66000, 'x').join()}😀'
            : '# fixed 😀\n',
    };
    const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await owned.populateTransport(
      request: request,
      nonce: nonce,
      assets: assets,
      budgetMilliseconds: 30000,
    );
    final before = {
      for (final f in owned.transport.listSync())
        f.path: File(f.path).readAsBytesSync(),
    };
    final flags = DynamicLibrary.process()
        .lookupFunction<
          Int32 Function(Int32, Int32, VarArgs<()>),
          int Function(int, int)
        >('fcntl');
    int census() => [
      for (var fd = 0; fd < 4096; fd++)
        if (flags(fd, 1) >= 0) fd,
    ].length;
    final count = census();
    await owned.verifyPopulatedTransportForTesting(
      request: request,
      nonce: nonce,
      assets: assets,
    );
    expect(census(), count);
    for (final file in before.entries) {
      expect(File(file.key).readAsBytesSync(), file.value);
      expect(File(file.key).statSync().mode & 0x1ff, 0x100);
    }
    await expectLater(
      owned.verifyPopulatedTransportForTesting(
        request: request,
        nonce: nonce,
        assets: assets,
      ),
      throwsStateError,
    );
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('sealed verification rejects stale request nonce or asset snapshot before consuming readback', () async {
    final owned = await parents(), request = nativeDiagnostic();
    final assets = {for (final name in sdkAssets) name: '# fixed\n'};
    const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await owned.populateTransport(
      request: request,
      nonce: nonce,
      assets: assets,
      budgetMilliseconds: 30000,
    );
    await expectLater(
      owned.verifyPopulatedTransportForTesting(
        request: nativeDiagnostic(runId: 'c'),
        nonce: nonce,
        assets: assets,
      ),
      throwsStateError,
    );
    await expectLater(
      owned.verifyPopulatedTransportForTesting(
        request: request,
        nonce: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        assets: assets,
      ),
      throwsStateError,
    );
    await expectLater(
      owned.verifyPopulatedTransportForTesting(
        request: request,
        nonce: nonce,
        assets: {...assets, sdkAssets.first: '# changed'},
      ),
      throwsFormatException,
    );
    await owned.verifyPopulatedTransportForTesting(
      request: request,
      nonce: nonce,
      assets: assets,
    );
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('sealed verification refuses changed body or foreign entry without deleting any outputs', () async {
    for (final fault in ['body', 'foreign']) {
      final owned = await parents(), request = nativeDiagnostic();
      final assets = {for (final name in sdkAssets) name: '# fixed\n'};
      const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      await owned.populateTransport(
        request: request,
        nonce: nonce,
        assets: assets,
        budgetMilliseconds: 30000,
      );
      if (fault == 'body') {
        final file = File('${owned.transport.path}/${sdkAssets.last}');
        _NativeRoleFixture.changeMode(file.path, 0x180);
        file.writeAsStringSync('# other\n');
        _NativeRoleFixture.changeMode(file.path, 0x100);
      } else {
        File('${owned.transport.path}/foreign').writeAsStringSync('keep');
      }
      final before = {
        for (final f in owned.transport.listSync())
          f.path: File(f.path).readAsBytesSync(),
      };
      await expectLater(
        owned.verifyPopulatedTransportForTesting(
          request: request,
          nonce: nonce,
          assets: assets,
        ),
        throwsStateError,
      );
      await expectLater(owned.retireTransport(), throwsStateError);
      for (final file in before.entries) {
        expect(File(file.key).readAsBytesSync(), file.value);
      }
      expect(owned.cleanupConfirmed, false);
    }
  });

  test('Stop while sealed readback settles blocks acceptance and preserves known retirement', () async {
    final owned = await parents(), request = nativeDiagnostic();
    final assets = {
      for (final name in sdkAssets) name: List.filled(70000, 'x').join(),
    };
    const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await owned.populateTransport(
      request: request,
      nonce: nonce,
      assets: assets,
      budgetMilliseconds: 30000,
    );
    final failed = expectLater(
      owned.verifyPopulatedTransportForTesting(
        request: request,
        nonce: nonce,
        assets: assets,
      ),
      throwsStateError,
    );
    owned.stop();
    await failed;
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('sealed postjoin container retarget cannot reuse successful byte readback as admission', () async {
    late ImportedLinkedDartWorkspaceDirectories owned;
    late Directory moved, original;
    owned = ImportedLinkedDartWorkspaceDirectories(
      afterSealedVerificationForTesting: () {
        original = owned.transport.parent;
        moved = original.renameSync('${original.path}-moved');
        Link(original.path).createSync(moved.path);
      },
    );
    final request = nativeDiagnostic();
    await owned.prepare(request: request);
    final assets = {for (final name in sdkAssets) name: '# fixed\n'};
    const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await owned.populateTransport(
      request: request,
      nonce: nonce,
      assets: assets,
      budgetMilliseconds: 30000,
    );
    await expectLater(
      owned.verifyPopulatedTransportForTesting(
        request: request,
        nonce: nonce,
        assets: assets,
      ),
      throwsA(isA<FileSystemException>()),
    );
    addTearDown(() {
      Link(original.path).deleteSync();
      if (moved.existsSync()) moved.deleteSync(recursive: true);
    });
    expect(owned.sealedReadbackVerifiedForTesting, true);
    await expectLater(owned.retireTransport(), throwsStateError);
    expect(
      Directory('${moved.path}/${owned.transport.path.split('/').last}')
          .listSync()
          .length,
      5,
    );
    expect(owned.cleanupConfirmed, false);
  });

  test('Stop after successful sealed worker readback still refuses current acceptance', () async {
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = ImportedLinkedDartWorkspaceDirectories(
      afterSealedVerificationForTesting: () => owned.stop(),
    );
    final request = nativeDiagnostic();
    await owned.prepare(request: request);
    final container = owned.transport.parent;
    addTearDown(() {
      if (container.existsSync()) container.deleteSync(recursive: true);
    });
    final assets = {for (final name in sdkAssets) name: '# fixed\n'};
    const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await owned.populateTransport(
      request: request,
      nonce: nonce,
      assets: assets,
      budgetMilliseconds: 30000,
    );
    await expectLater(
      owned.verifyPopulatedTransportForTesting(
        request: request,
        nonce: nonce,
        assets: assets,
      ),
      throwsStateError,
    );
    expect(owned.sealedReadbackVerifiedForTesting, true);
    await owned.retireTransport();
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
  });

  test('native fixed writer exclusively seals exactly five snapshot files without dispatch', () async {
    final owned = await parents();
    final request = nativeDiagnostic();
    final provider = {
      for (final name in sdkAssets) name: '# fixed snapshot 😀\n',
    };
    final expected = Map<String, String>.of(provider);
    final pending = owned.populateTransport(
      request: request,
      nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      assets: provider,
      budgetMilliseconds: 30000,
    );
    provider.clear();
    final launch = await pending;
    expect(launch.authorizesExecution, false);
    expect(owned.transportPopulated, true);
    expect(
      (await owned.transport.list(followLinks: false).toList())
          .map((entry) => entry.path.split('/').last)
          .toSet(),
      {...sdkAssets, 'request.json'},
    );
    for (final entry in expected.entries) {
      final file = File('${owned.transport.path}/${entry.key}');
      expect(await file.readAsString(), entry.value);
      expect((await file.stat()).mode & 0x1ff, 0x100);
    }
    expect(
      await File('${owned.transport.path}/request.json').readAsString(),
      request.requestJson,
    );
    expect(await owned.workspace.list().isEmpty, true);
    expect(() => owned.closeEmpty(), throwsStateError);
    expect(owned.cleanupConfirmed, false);
  });
  for (final count in [0, 1]) {
    test(
      'positively witnessed partial output of $count bytes retires without adopting fresh metadata',
      () async {
        final owned = await parents(stopAfterBytes: count);
        await expectLater(
          owned.populateTransport(
            request: nativeDiagnostic(),
            nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            assets: {
              for (final name in sdkAssets) name: '# fixed partial snapshot\n',
            },
            budgetMilliseconds: 30000,
          ),
          throwsStateError,
        );
        final entries = await owned.transport.list(followLinks: false).toList();
        expect(entries.length, 1);
        final file = File(entries.single.path);
        expect(await file.length(), count);
        expect(await file.readAsString(), count == 0 ? '' : '#');
        expect(owned.transportPopulated, false);
        await owned.recoverEmpty();
        expect(owned.cleanupConfirmed, true);
        expect(await owned.transport.exists(), false);
        expect(await owned.workspace.exists(), false);
      },
    );
  }
  test('witnessed prefix crossing 64KiB and an astral UTF8 boundary retires exactly', () async {
    final owned = await parents(stopAfterBytes: 65537);
    final body = '# ${'😀' * 20000}\n';
    await expectLater(
      owned.populateTransport(
        request: nativeDiagnostic(),
        nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        assets: {for (final name in sdkAssets) name: body},
        budgetMilliseconds: 30000,
      ),
      throwsStateError,
    );
    final entry = (await owned.transport.list().toList()).single;
    final actual = await File(entry.path).readAsBytes();
    expect(actual.length, 65537);
    expect(actual, utf8.encode(body).sublist(0, 65537));
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(await owned.transport.exists(), false);
  });
  test('sealed first file and witnessed partial second file retire as one exact catalog', () async {
    final owned = await parents(stopAfterBytes: 4);
    await expectLater(
      owned.populateTransport(
        request: nativeDiagnostic(),
        nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        assets: {for (final name in sdkAssets) name: '#0\n'},
        budgetMilliseconds: 30000,
      ),
      throwsStateError,
    );
    final lengths = [
      for (final entry in await owned.transport.list().toList())
        await File(entry.path).length(),
    ]..sort();
    expect(lengths, [1, 3]);
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(await owned.transport.exists(), false);
    expect(await owned.workspace.exists(), false);
  });
  test('changed witnessed partial metadata preserves its file and all parent outputs', () async {
    final owned = await parents(stopAfterBytes: 1);
    await expectLater(
      owned.populateTransport(
        request: nativeDiagnostic(),
        nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        assets: {
          for (final name in sdkAssets) name: '# fixed partial snapshot\n',
        },
        budgetMilliseconds: 30000,
      ),
      throwsStateError,
    );
    final entry = (await owned.transport.list().toList()).single;
    await File(entry.path)
        .setLastModified(DateTime.fromMillisecondsSinceEpoch(1));
    await expectLater(owned.recoverEmpty(), throwsStateError);
    expect(await File(entry.path).readAsString(), '#');
    expect(owned.cleanupConfirmed, false);
    expect(await owned.transport.exists(), true);
    expect(await owned.workspace.exists(), true);
  });
  test('foreign entry blocks all transport retirement before deleting any known file', () async {
    final owned = await parents();
    await owned.populateTransport(
      request: nativeDiagnostic(),
      nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      assets: {for (final name in sdkAssets) name: '# fixed sealed bytes\n'},
      budgetMilliseconds: 30000,
    );
    final foreign = File('${owned.transport.path}/foreign');
    await foreign.writeAsString('preserve unknown');
    await expectLater(owned.retireTransport(), throwsStateError);
    expect(await foreign.readAsString(), 'preserve unknown');
    for (final name in [...sdkAssets, 'request.json']) {
      expect(await File('${owned.transport.path}/$name').exists(), true);
    }
    expect(owned.cleanupConfirmed, false);
  });
  test('last owned file metadata mutation blocks retirement before deleting the first file', () async {
    final owned = await parents();
    await owned.populateTransport(
      request: nativeDiagnostic(),
      nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      assets: {for (final name in sdkAssets) name: '# fixed sealed bytes\n'},
      budgetMilliseconds: 30000,
    );
    await File('${owned.transport.path}/request.json')
        .setLastModified(DateTime.fromMillisecondsSinceEpoch(1));
    await expectLater(owned.retireTransport(), throwsStateError);
    for (final name in [...sdkAssets, 'request.json']) {
      expect(await File('${owned.transport.path}/$name').exists(), true);
    }
    expect(owned.cleanupConfirmed, false);
  });
  test('Stop at fixed population worker admission recovers only the original empty parents', () async {
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = await parents(beforePopulationWorker: () => owned.stop());
    final pending = owned.populateTransport(
      request: nativeDiagnostic(),
      nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      assets: {for (final name in sdkAssets) name: '# fixed snapshot\n'},
      budgetMilliseconds: 30000,
    );
    await expectLater(pending, throwsStateError);
    expect(owned.cleanupConfirmed, false);
    await owned.recoverEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(await owned.transport.exists(), false);
    expect(await owned.workspace.exists(), false);
  });
  test(
    'repeated held transport descriptor fences leave no native descriptor leak',
    () async {
      final owned = await parents();
      final flags = DynamicLibrary.process()
          .lookupFunction<
            Int32 Function(Int32, Int32, VarArgs<()>),
            int Function(int, int)
          >('fcntl');
      int census() => [
        for (var fd = 0; fd < 4096; fd++)
          if (flags(fd, 1) >= 0) fd,
      ].length;
      final before = census();
      for (var i = 0; i < 20; i++) {
        owned.verifyEmpty();
      }
      expect(census(), before);
      owned.closeEmpty();
      expect(owned.cleanupConfirmed, true);
    },
  );
  test('same-directory descriptor reuse after close is never closed again during recovery', () async {
    final lib = DynamicLibrary.process();
    final malloc = lib
        .lookupFunction<
          Pointer<Void> Function(IntPtr),
          Pointer<Void> Function(int)
        >('malloc');
    final free = lib
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('free');
    final open = lib
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Int32, VarArgs<()>),
          int Function(Pointer<Uint8>, int)
        >('open');
    final close = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
      'close',
    );
    final flags = lib
        .lookupFunction<
          Int32 Function(Int32, Int32, VarArgs<()>),
          int Function(int, int)
        >('fcntl');
    int? replacement;
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = ImportedLinkedDartWorkspaceDirectories(
      afterTransportCloseForTesting: (fd) {
        if (replacement != null) return;
        final bytes = utf8.encode(owned.transport.path);
        final string = malloc(bytes.length + 1).cast<Uint8>();
        try {
          string.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
          final opened = open(string, 0x00100000 | 0x00000100 | 0x01000000);
          if (opened < 0) throw StateError('Owned test reopen failed.');
          replacement = opened;
          expect(
            opened,
            fd,
          ); // Reused integer AND inode: identity alone is insufficient.
        } finally {
          free(string.cast());
        }
      },
    );
    addTearDown(() async {
      if (replacement != null) close(replacement!);
      final container = owned.transport.parent;
      if (await container.exists()) await container.delete(recursive: true);
    });
    await expectLater(
      owned.prepare(request: nativeDiagnostic()),
      throwsA(isA<FileSystemException>()),
    );
    expect(replacement, isNotNull);
    await expectLater(
      owned.recoverEmpty(),
      throwsA(isA<FileSystemException>()),
    );
    expect(flags(replacement!, 1), greaterThanOrEqualTo(0));
    expect(owned.cleanupConfirmed, false);
    expect(await owned.transport.exists(), true);
    expect(await owned.workspace.exists(), true);
  });
  test('admitted parent descriptor reuse after close is never closed again during recovery', () async {
    final lib = DynamicLibrary.process();
    final malloc = lib
        .lookupFunction<
          Pointer<Void> Function(IntPtr),
          Pointer<Void> Function(int)
        >('malloc');
    final free = lib
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('free');
    final open = lib
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Int32, VarArgs<()>),
          int Function(Pointer<Uint8>, int)
        >('open');
    final close = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
      'close',
    );
    final flags = lib
        .lookupFunction<
          Int32 Function(Int32, Int32, VarArgs<()>),
          int Function(int, int)
        >('fcntl');
    int? replacement;
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = ImportedLinkedDartWorkspaceDirectories(
      afterParentCloseForTesting: (fd) {
        if (replacement != null) return;
        final bytes = utf8.encode(
          Directory.systemTemp.resolveSymbolicLinksSync(),
        );
        final string = malloc(bytes.length + 1).cast<Uint8>();
        try {
          string.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
          final opened = open(string, 0x00100000 | 0x00000100 | 0x01000000);
          if (opened < 0) throw StateError('Owned test reopen failed.');
          replacement = opened;
          expect(
            opened,
            fd,
          ); // Reused integer AND inode: identity alone is insufficient.
        } finally {
          free(string.cast());
        }
      },
    );
    addTearDown(() async {
      if (replacement != null) close(replacement!);
      final container = owned.transport.parent;
      if (await container.exists()) await container.delete(recursive: true);
    });
    await expectLater(
      owned.prepare(request: nativeDiagnostic()),
      throwsA(isA<FileSystemException>()),
    );
    expect(replacement, isNotNull);
    await expectLater(
      owned.recoverEmpty(),
      throwsA(isA<FileSystemException>()),
    );
    expect(flags(replacement!, 1), greaterThanOrEqualTo(0));
    expect(owned.cleanupConfirmed, false);
    expect(await owned.transport.exists(), true);
    expect(await owned.workspace.exists(), true);
  });
  test('native separate parents retain exact creation witnesses and delete only empty outputs', () async {
    final owned = await parents();
    final container = owned.transport.parent;
    expect(owned.workspace.parent.path, container.path);
    expect(owned.transport.path, isNot(owned.workspace.path));
    expect((await owned.transport.stat()).mode & 0x3f, 0);
    expect((await owned.workspace.stat()).mode & 0x3f, 0);
    owned.verifyEmpty();
    final request = nativeDiagnostic();
    final launch = owned.launch(
      request: request,
      nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      assets: {for (final name in sdkAssets) name: '# fixed owned source\n'},
      budgetMilliseconds: 30000,
    );
    final context = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    expect(context['root'], owned.transport.path);
    expect(context['workspace_root'], owned.workspace.path);
    expect(context['request_sha256'], request.digest);
    expect(launch.authorizesExecution, false);
    final provider = {
      for (final name in sdkAssets) name: '# trusted native bytes\n',
    };
    final payload = owned.transportPayload(
      request: request,
      nonce: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      assets: provider,
      budgetMilliseconds: 30000,
    );
    provider.clear();
    expect(payload.files.length, 5);
    expect(payload.launch.requestDigest, request.digest);
    expect(utf8.decode(payload.files.first.bytes), '# trusted native bytes\n');
    expect(await owned.transport.list().isEmpty, true);

    await expectLater(
      owned.prepare(request: nativeDiagnostic()),
      throwsStateError,
    );
    owned.closeEmpty();
    expect(owned.cleanupConfirmed, true);
    expect(await container.exists(), false);
    expect(() => owned.closeEmpty(), throwsStateError);
  });
  test('foreign parent contents preserve both siblings and revoke cleanup confirmation', () async {
    final owned = await parents();
    final foreign = File('${owned.workspace.path}/foreign');
    await foreign.writeAsString('preserve foreign data');
    expect(() => owned.verifyEmpty(), throwsA(isA<FileSystemException>()));
    expect(() => owned.closeEmpty(), throwsA(isA<FileSystemException>()));
    expect(owned.cleanupConfirmed, false);
    expect(await foreign.readAsString(), 'preserve foreign data');
    expect(await owned.transport.exists(), true);
    expect(await owned.workspace.exists(), true);
  });
  test('replaced parent identity or unexpected common-container entry is never adopted', () async {
    final owned = await parents();
    final moved = await owned.workspace.rename(
      '${owned.workspace.path}-original',
    );
    await Directory(owned.workspace.path).create();
    expect(() => owned.closeEmpty(), throwsA(isA<FileSystemException>()));
    expect(owned.cleanupConfirmed, false);
    expect(await moved.exists(), true);
    expect(await owned.workspace.exists(), true);
    expect(await owned.transport.exists(), true);
  });
  for (final phase in ['create', 'resolve']) {
    test(
      'Stop during native parent $phase settles before witnessed partial recovery',
      () async {
        final io = _PlatformIo();
        final root = await Directory(
          '${f.pair.original.base.path}/parent-stop-$phase',
        ).create();
        final entered = Completer<void>(), release = Completer<void>();
        late Directory container;
        final prefixes = <String>[];
        final owned = ImportedLinkedDartWorkspaceDirectories(
          afterDirectoryWitnessForTesting: (value) async {
            if (!value.split('/').last.startsWith('transport-')) return;
            container = io.createDirectory(value).parent;
            prefixes.add('transport-');
            if (phase == 'create') {
              entered.complete();
              await release.future;
            }
          },
        );
        await IOOverrides.runZoned(
          () async {
            final failed = expectLater(
              owned.prepare(request: nativeDiagnostic()),
              throwsStateError,
            );
            await entered.future;
            owned.stop();
            var recovered = false;
            final recovery = owned.recoverEmpty().then((_) {
              recovered = true;
            });
            await Future<void>.delayed(Duration.zero);
            expect(recovered, false);
            expect(await container.exists(), true);
            release.complete();
            await failed;
            await recovery;
            await owned.recoverEmpty();
            expect(owned.cleanupConfirmed, true);
            expect(await container.exists(), false);
            expect(prefixes, ['transport-']);
            expect(() => owned.workspace, throwsStateError);
          },
          getSystemTempDirectory: () => root,
          createDirectory: (value) {
            final directory = io.createDirectory(value);
            if (phase != 'resolve' ||
                !value.split('/').last.startsWith('transport-')) {
              return directory;
            }
            return _InterceptedDirectory(
              directory,
              resolving: () async {
                entered.complete();
                await release.future;
                return directory.resolveSymbolicLinks();
              },
            );
          },
        );
      },
    );
  }
  test(
    'Stop before preparation creates no directory and cannot launch',
    () async {
      final owned = ImportedLinkedDartWorkspaceDirectories()..stop();
      await expectLater(
        owned.prepare(request: nativeDiagnostic()),
        throwsStateError,
      );
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
      expect(() => owned.transport, throwsStateError);
    },
  );
  test('unknown native creation before first identity read remains preserved during recovery', () async {
    final root = await Directory('${f.pair.original.base.path}/parent-unknown')
        .create();
    late Directory actual;
    final owned = ImportedLinkedDartWorkspaceDirectories(
      beforeDirectoryWitnessForTesting: (value) {
        actual = Directory(value);
        throw const FileSystemException('Injected first metadata failure');
      },
    );
    await IOOverrides.runZoned(() async {
      await expectLater(
        owned.prepare(request: nativeDiagnostic()),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(owned.recoverEmpty(), throwsStateError);
      expect(owned.cleanupConfirmed, false);
      expect(await actual.exists(), true);
      expect(actual.listSync(), isEmpty);
    }, getSystemTempDirectory: () => root);
  });

  test(
    'held parent mkdirat cannot write into a retargeted replacement',
    () async {
      final root = await Directory(
        '${f.pair.original.base.path}/mkdirat-parent',
      ).create();
      final moved = Directory('${root.path}-original');
      String? name;
      final owned = ImportedLinkedDartWorkspaceDirectories(
        beforeDirectoryCreateForTesting: (parent, child) {
          if (name != null) return;
          name = child;
          root.renameSync(moved.path);
          root.createSync();
          File('${root.path}/canary').writeAsStringSync('keep');
        },
      );
      await IOOverrides.runZoned(() async {
        await expectLater(
          owned.prepare(request: nativeDiagnostic()),
          throwsA(isA<FormatException>()),
        );
        expect(File('${root.path}/canary').readAsStringSync(), 'keep');
        expect(root.listSync().length, 1);
        expect(Directory('${moved.path}/$name').existsSync(), true);
        await expectLater(
          owned.recoverEmpty(),
          throwsA(isA<FileSystemException>()),
        );
        expect(owned.cleanupConfirmed, false);
        expect(Directory('${moved.path}/$name').existsSync(), true);
        expect(root.listSync().length, 1);
      }, getSystemTempDirectory: () => root);
    },
  );

  test(
    'held container mkdirat preserves a replacement container and its contents',
    () async {
      final root = await Directory(
        '${f.pair.original.base.path}/mkdirat-container',
      ).create();
      Directory? moved, replacement;
      String? childName;
      final owned = ImportedLinkedDartWorkspaceDirectories(
        beforeDirectoryCreateForTesting: (parent, name) {
          if (!name.startsWith('transport-')) return;
          replacement = Directory(parent);
          moved = replacement!.renameSync('$parent-original');
          replacement!.createSync();
          File('$parent/canary').writeAsStringSync('keep');
          childName = name;
        },
      );
      await IOOverrides.runZoned(() async {
        await expectLater(
          owned.prepare(request: nativeDiagnostic()),
          throwsA(isA<FileSystemException>()),
        );
        expect(File('${replacement!.path}/canary').readAsStringSync(), 'keep');
        expect(replacement!.listSync().length, 1);
        expect(Directory('${moved!.path}/$childName').existsSync(), true);
        await expectLater(
          owned.recoverEmpty(),
          throwsA(isA<FileSystemException>()),
        );
        expect(owned.cleanupConfirmed, false);
        expect(replacement!.listSync().length, 1);
        expect(Directory('${moved!.path}/$childName').existsSync(), true);
      }, getSystemTempDirectory: () => root);
    },
  );

  test('Stop immediately before native mkdirat creates nothing', () async {
    final root = await Directory('${f.pair.original.base.path}/mkdirat-stop')
        .create();
    late ImportedLinkedDartWorkspaceDirectories owned;
    owned = ImportedLinkedDartWorkspaceDirectories(
      beforeDirectoryCreateForTesting: (_, _) => owned.stop(),
    );
    await IOOverrides.runZoned(() async {
      await expectLater(
        owned.prepare(request: nativeDiagnostic()),
        throwsStateError,
      );
      await owned.recoverEmpty();
      expect(owned.cleanupConfirmed, true);
      expect(root.listSync(), isEmpty);
    }, getSystemTempDirectory: () => root);
  });

  test(
    'exclusive native names retry collisions without changing existing entries',
    () async {
      final root = await Directory(
        '${f.pair.original.base.path}/mkdirat-collision',
      ).create();
      final collision = await Directory(
        '${root.path}/asg-linked-diagnostics-collision',
      ).create();
      final canary = File('${collision.path}/canary')
        ..writeAsStringSync('keep');
      final alias = Link('${root.path}/asg-linked-diagnostics-linked')
        ..createSync(collision.path);
      var attempt = 0;
      final owned = ImportedLinkedDartWorkspaceDirectories(
        directorySuffixForTesting: () => switch (attempt++) {
          0 => 'collision',
          1 => 'linked',
          _ => 'freshname',
        },
      );
      await IOOverrides.runZoned(() async {
        await owned.prepare(request: nativeDiagnostic());
        expect(attempt, 5);
        expect(canary.readAsStringSync(), 'keep');
        owned.closeEmpty();
        expect(owned.cleanupConfirmed, true);
        expect(root.listSync().map((e) => e.path).toSet(), {
          collision.path,
          alias.path,
        });
        expect(alias.targetSync(), collision.path);
      }, getSystemTempDirectory: () => root);
    },
  );

  test(
    'exclusive native name exhaustion is bounded and never adopts collisions',
    () async {
      final root = await Directory(
        '${f.pair.original.base.path}/mkdirat-exhaustion',
      ).create();
      final collision = await Directory(
        '${root.path}/asg-linked-diagnostics-collision',
      ).create();
      var attempts = 0;
      final owned = ImportedLinkedDartWorkspaceDirectories(
        directorySuffixForTesting: () {
          attempts++;
          return 'collision';
        },
      );
      await IOOverrides.runZoned(() async {
        await expectLater(
          owned.prepare(request: nativeDiagnostic()),
          throwsA(isA<FileSystemException>()),
        );
        await owned.recoverEmpty();
        expect(attempts, 32);
        expect(owned.cleanupConfirmed, true);
        expect(root.listSync().map((e) => e.path), [collision.path]);
      }, getSystemTempDirectory: () => root);
    },
  );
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
    expect(host.analysisSupported, true);
    final production = createImportedLinkedDartDiagnosticsHost();
    expect(production.supported, Platform.isMacOS);
    expect(production.analysisSupported, Platform.isMacOS);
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
  test('unsupported routes have zero asset temp or process IO', () async {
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
    await expectLater(native.diagnose(d), throwsStateError);
    await expectLater(stub.diagnose(d), throwsStateError);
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
