// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'dart:typed_data';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../models/imported_linked_dart_diagnostics.dart';
import '../models/imported_linked_dart_bootstrap_launch.dart';
import 'imported_linked_dart_bootstrap_entry.dart';
import 'imported_linked_dart_diagnostics_host.dart';

/// Injectable only for deterministic lifecycle tests; production uses Process.start.
typedef ImportedLinkedDartDiagnosticsProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required bool runInShell,
  required bool includeParentEnvironment,
  required Map<String, String> environment,
});

Future<Process> _start(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required bool runInShell,
  required bool includeParentEnvironment,
  required Map<String, String> environment,
}) => Process.start(
  executable,
  arguments,
  workingDirectory: workingDirectory,
  runInShell: runInShell,
  includeParentEnvironment: includeParentEnvironment,
  environment: environment,
);

ImportedLinkedDartDiagnosticsHost createImportedLinkedDartDiagnosticsHost() =>
    NativeImportedLinkedDartDiagnosticsHost();

const _failed =
    'Linked SDK review could not be confirmed. Reopen current copy history before retrying.';
const _stopped = 'Linked SDK review stopped or exceeded its deadline.';
const _cleanupFailed =
    'SDK review worker cleanup could not be confirmed. New work remains blocked.';
const _assets = [
  'imported_linked_dart_diagnostics.py',
  'imported_linked_commit_edit_comparison.py',
  'imported_linked_commit_copy_recheck.py',
  'prepare_self_candidate.py',
];

class _ReviewJob {
  _ReviewJob() {
    // Keep the original futures observable while also draining disposal races.
    unawaited(
      result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(
      done.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final result = Completer<ImportedLinkedDartSdkReviewObservation>();
  final done = Completer<void>(), stop = Completer<void>();
  Timer? timer;
  Process? process;
  Future<int>? exit;
  bool exited = false, cleanupUncertain = false, sessionConfirmed = false;
  bool tempAttempted = false, startAttempted = false, groupAbsent = false;
  final subscriptions = <StreamSubscription<List<int>>>{};
  Directory? temp;
  _Stamp? tempStamp;
  final files = <String, _Stamp>{};
  _Stamp? sessionStamp;
  Future<void>? reaping;
  bool get stopped => stop.isCompleted;
  void check() {
    if (stopped) throw StateError(_stopped);
  }

  void interrupt() {
    if (!stop.isCompleted) stop.complete();
  }
}

/// Fixed metadata-only SDK review in an owned process group. It never starts SDK
/// binaries or an analyzer and is not an OS execution sandbox.
class NativeImportedLinkedDartDiagnosticsHost
    implements ImportedLinkedDartDiagnosticsHost {
  NativeImportedLinkedDartDiagnosticsHost({
    Future<Map<String, String>> Function()? loadAssets,
    this._createTemp,
    ImportedLinkedDartDiagnosticsProcessStarter? startProcess,
    bool? platformSupported,
    Timer Function(Duration, void Function())? createTimer,
    this.deadline = const Duration(seconds: 90),
    this.cleanupGrace = const Duration(seconds: 2),
    bool Function(int)? groupExists,
    void Function(int)? killGroup,
  }) : _loadAssets =
           loadAssets ??
           (() async => {
             for (final name in _assets)
               name: await rootBundle.loadString('tools/$name'),
           }),
       _startProcess = startProcess ?? _start,
       _supported = (platformSupported ?? Platform.isMacOS) && _Stamp.supported,
       _createTimer = createTimer ?? Timer.new,
       _groupExists =
           groupExists ?? ((pid) => _ProcessGroups.instance.exists(pid));

  final Future<Map<String, String>> Function() _loadAssets;
  final Future<Directory> Function()? _createTemp;
  final ImportedLinkedDartDiagnosticsProcessStarter _startProcess;
  final bool _supported;
  final Timer Function(Duration, void Function()) _createTimer;
  final Duration deadline, cleanupGrace;
  final bool Function(int) _groupExists;
  _ReviewJob? _job;
  Future<void>? _recovery;
  bool _disposed = false;
  ImportedLinkedDartSdkReviewObservation? _lastObservation;
  ImportedLinkedDartSdkReviewObservation? get lastObservation =>
      _lastObservation;
  @override
  bool get cleanupConfirmed => _job == null && _recovery == null;
  @override
  bool get supported => _supported;
  @override
  bool get analysisSupported => false;
  @override
  Future<ImportedLinkedDartDiagnosticsObservation> diagnose(
    ImportedLinkedDartDiagnosticsRequest request,
  ) => Future.error(StateError('Linked isolated diagnostics are unavailable.'));

  bool _inside(String root, String value) =>
      path.equals(root.toLowerCase(), value.toLowerCase()) ||
      path.isWithin(root.toLowerCase(), value.toLowerCase());

  Future<_Inputs> _inputs(ImportedLinkedDartSdkReviewRequest request) async {
    await compute(_validateRequest, request);
    final c = request.comparison;
    final directoryPaths = <String>{
      ...c.protectedRoots,
      c.originalDestination,
      c.proposedDestination,
      path.join(c.originalDestination, c.originalRun),
      path.join(c.proposedDestination, c.proposedRun),
      c.originalCopy,
      c.proposedCopy,
    };
    final stamps = <String, _Stamp>{};
    for (final value in directoryPaths) {
      stamps[value] = await _directory(value);
    }
    final python = await File(c.python).resolveSymbolicLinks();
    final info = await File(python).stat();
    if (!path.isAbsolute(python) ||
        info.type != FileSystemEntityType.file ||
        info.mode & 0x49 == 0) {
      throw const FormatException();
    }
    final storage = path.dirname(python);
    stamps[storage] = await _directory(storage);
    for (final root in [
      ...c.protectedRoots,
      c.originalDestination,
      c.proposedDestination,
    ]) {
      if (_overlaps(root, python) || _overlaps(root, storage)) {
        throw const FormatException();
      }
      await _disjoint(root, storage);
    }
    final sdk = request.sdkRoot;
    stamps[sdk] = await _directory(sdk);
    for (final root in {...directoryPaths, storage, path.dirname(c.python)}) {
      if (_overlaps(sdk, root)) throw const FormatException();
      await _disjoint(sdk, root);
    }
    for (final relative in ['bin', 'bin/snapshots', 'lib']) {
      final directory = path.join(sdk, relative);
      stamps[directory] = await _directory(directory);
    }
    for (final (relative, limit, executable) in [
      ('version', 256, false),
      ('bin/dartaotruntime', 33554432, true),
      ('bin/snapshots/analysis_server_aot.dart.snapshot', 33554432, false),
    ]) {
      final file = File(path.join(sdk, relative));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.resolveSymbolicLinks() != file.path) {
        throw const FormatException();
      }
      final stat = await file.stat();
      final stamp = _Stamp.read(file.path);
      if (stamp.links != 1 ||
          stat.size < 0 ||
          stat.size > limit ||
          (executable && (stat.size == 0 || stat.mode & 0x49 == 0))) {
        throw const FormatException();
      }
      stamps[file.path] = stamp;
    }
    stamps[python] = _Stamp.read(python);
    return _Inputs(python, stamps);
  }

  bool _overlaps(String a, String b) => _inside(a, b) || _inside(b, a);
  Future<_Stamp> _directory(String value) async {
    if (!path.isAbsolute(value) ||
        value == path.separator ||
        path.normalize(value) != value ||
        await FileSystemEntity.type(value, followLinks: false) !=
            FileSystemEntityType.directory ||
        await Directory(value).resolveSymbolicLinks() != value) {
      throw const FormatException();
    }
    return _Stamp.read(value);
  }

  Future<(Directory, _Stamp)> _defaultTempParent(
    ImportedLinkedDartSdkReviewRequest request,
    String python,
    _ReviewJob job,
  ) async {
    // Normalize the OS-provided parent before creating any scratch. Caller-
    // supplied directory callbacks keep their separate strict admission below.
    final parent = Directory(await Directory.systemTemp.resolveSymbolicLinks());
    job.check();
    final identity = await _directory(parent.path);
    for (final protected in {
      ...request.comparison.protectedRoots,
      request.comparison.originalDestination,
      request.comparison.proposedDestination,
      request.sdkRoot,
      path.dirname(python),
      path.dirname(request.python),
    }) {
      if (_inside(protected, parent.path)) throw const FormatException();
      var current = parent.path;
      for (var depth = 0; depth < 2049; depth++) {
        job.check();
        if (await FileSystemEntity.identical(current, protected)) {
          throw const FormatException();
        }
        final ancestor = path.dirname(current);
        if (ancestor == current) break;
        current = ancestor;
        if (depth == 2048) throw const FormatException();
      }
    }
    job.check();
    return (parent, identity);
  }

  Future<(Directory, _Stamp)> _createDefaultTemp(
    Directory parent,
    _Stamp parentIdentity,
  ) async {
    if (!_Stamp.read(parent.path).sameIdentity(parentIdentity)) {
      throw const FormatException();
    }
    final created = await parent.createTemp('asg-linked-sdk-review-');
    if (!_Stamp.read(parent.path).sameIdentity(parentIdentity)) {
      throw const FormatException();
    }
    final before = _Stamp.read(created.path);
    final canonical = await created.resolveSymbolicLinks();
    if (!_Stamp.read(parent.path).sameIdentity(parentIdentity) ||
        before.mode & 0xf000 != 0x4000 ||
        before.mode & 0x3f != 0 ||
        !before.sameFile(_Stamp.read(canonical)) ||
        !before.sameFile(_Stamp.read(created.path))) {
      throw const FormatException();
    }
    return (Directory(canonical), before);
  }

  Future<void> _disjoint(String a, String b) async {
    for (final (start, other) in [(a, b), (b, a)]) {
      var current = start;
      for (var depth = 0; depth < 2049; depth++) {
        if (await FileSystemEntity.identical(current, other)) {
          throw const FormatException();
        }
        final parent = path.dirname(current);
        if (parent == current) break;
        current = parent;
        if (depth == 2048) throw const FormatException();
      }
    }
  }

  @override
  Future<ImportedLinkedDartSdkReviewObservation> reviewSdk(
    ImportedLinkedDartSdkReviewRequest request,
  ) {
    if (!_supported ||
        _disposed ||
        _job != null ||
        _recovery != null ||
        deadline <= Duration.zero ||
        cleanupGrace <= Duration.zero) {
      return Future.error(StateError(_failed));
    }
    _lastObservation = null;
    final job = _ReviewJob();
    _job = job;
    try {
      job.timer = _createTimer(deadline, job.interrupt);
    } catch (_) {
      // No input or temp acquisition has begun; settle both observable futures.
      if (identical(_job, job)) _job = null;
      job.result.completeError(StateError(_failed));
      job.done.complete();
      return job.result.future;
    }
    unawaited(_execute(job, request));
    return job.result.future;
  }

  Future<ImportedLinkedDartSdkReviewObservation> _capture(
    _ReviewJob job,
    Process process,
    ImportedLinkedDartSdkReviewRequest request,
  ) async {
    final output = BytesBuilder(copy: false),
        errors = BytesBuilder(copy: false);
    final failure = Completer<Never>();
    final subscriptions = job.subscriptions;
    final ends = <Completer<void>>[];
    void fail(Object _, [StackTrace? _]) {
      job.cleanupUncertain = true;
      if (!failure.isCompleted) failure.completeError(StateError(_failed));
    }

    final failed = failure.future;
    unawaited(failed.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    try {
      for (final (stream, buffer, limit) in [
        (
          process.stdout,
          output,
          ImportedLinkedDartSdkReviewObservation.responseLimit,
        ),
        (process.stderr, errors, 4096),
      ]) {
        final end = Completer<void>();
        ends.add(end);
        subscriptions.add(
          stream.listen(
            (chunk) {
              // Any stderr byte may be a partial/late uncertainty report. Do not
              // rely on whole-token equality or ignore it after another failure.
              if (identical(buffer, errors) && chunk.isNotEmpty) {
                job.cleanupUncertain = true;
              }
              if (failure.isCompleted) return;
              if (chunk.length > limit - buffer.length) {
                fail(StateError(_failed));
                return;
              }
              buffer.add(chunk);
            },
            onError: fail,
            onDone: end.complete,
          ),
        );
      }
      Future<ImportedLinkedDartSdkReviewObservation> decode() async {
        final code = await job.exit!;
        if ((code != 0 && code != 2) || errors.length != 0) {
          throw StateError(_failed);
        }
        final observation = await compute(_decodeObservation, (
          utf8.decode(output.toBytes()),
          request,
        ));
        if ((code == 0) ==
            (observation.status == ImportedLinkedDartSdkReviewStatus.refused)) {
          throw StateError(_failed);
        }
        return observation;
      }

      final complete = () async {
        await job.exit!;
        await Future.wait(ends.map((end) => end.future));
        return decode();
      }();
      final stopped = () async {
        await job.stop.future;
        await _reap(job, process);
        // Drain already queued EOF once, never wait indefinitely on borrowed
        // streams. Without BOTH EOFs, hidden/split worker uncertainty cannot be
        // excluded: preserve scratch for explicit proven recovery instead.
        await Future.any<void>([
          Future.wait(ends.map((end) => end.future)).then((_) {}),
          Future<void>.delayed(Duration.zero),
        ]);
        if (ends.any((end) => !end.isCompleted)) job.cleanupUncertain = true;
        try {
          return await decode();
        } catch (_) {
          throw StateError(_stopped);
        }
      }();
      return await Future.any([complete, failed, stopped]);
    } finally {
      await _closeStreams(job);
    }
  }

  Future<void> _execute(
    _ReviewJob job,
    ImportedLinkedDartSdkReviewRequest request,
  ) async {
    ImportedLinkedDartSdkReviewObservation? value;
    Object? failure;
    var cleaned = false;
    try {
      job.check();
      final inputs = await _inputs(request);
      final python = inputs.python;
      job.check();
      final assets = Map<String, String>.unmodifiable(await _loadAssets());
      if (assets.length != _assets.length ||
          _assets.any(
            (name) =>
                !assets.containsKey(name) ||
                utf8.encode(assets[name]!).length > 1024 * 1024,
          )) {
        throw const FormatException();
      }
      job.check();
      final defaultParent = _createTemp == null
          ? await _defaultTempParent(request, python, job)
          : null;
      job.check();
      job.tempAttempted = true;
      final Directory created;
      _Stamp? defaultIdentity;
      if (defaultParent == null) {
        created = await _createTemp!();
      } else {
        final owned = await _createDefaultTemp(
          defaultParent.$1,
          defaultParent.$2,
        );
        created = owned.$1;
        defaultIdentity = owned.$2;
      }
      // A rejected injected/foreign directory is never adopted for deletion.
      if (await FileSystemEntity.type(created.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException();
      }
      final canonical = await created.resolveSymbolicLinks();
      if (canonical != created.path) throw const FormatException();
      final temp = Directory(canonical);
      for (final protected in [
        ...request.comparison.protectedRoots,
        request.comparison.originalDestination,
        request.comparison.proposedDestination,
        request.sdkRoot,
        path.dirname(python),
        path.dirname(request.python),
      ]) {
        await _disjoint(temp.path, protected);
      }
      if ([
            ...request.comparison.protectedRoots,
            request.comparison.proposedDestination,
            request.comparison.originalDestination,
            request.sdkRoot,
            path.dirname(request.python),
            path.dirname(python),
          ].any(
            (root) => _inside(root, temp.path) || _inside(temp.path, root),
          ) ||
          (await temp.stat()).mode & 0x3f != 0 ||
          !await temp.list(followLinks: false).isEmpty) {
        throw const FormatException();
      }
      final admittedIdentity = _Stamp.read(temp.path);
      if (defaultIdentity != null &&
          !admittedIdentity.sameFile(defaultIdentity)) {
        throw const FormatException();
      }
      job.temp = temp;
      // Retain the original default-created child, never a replacement sampled
      // after asynchronous path/scope admission.
      job.tempStamp = defaultIdentity ?? admittedIdentity;
      job.check();
      for (final name in _assets) {
        final helper = File(path.join(temp.path, name));
        await helper.create(exclusive: true);
        await helper.writeAsString(assets[name]!, flush: true);
        job.files[name] = _Stamp.read(helper.path);
      }
      final payload = File(path.join(temp.path, 'request.json'));
      await payload.create(exclusive: true);
      await payload.writeAsString(request.requestJson, flush: true);
      job.files['request.json'] = _Stamp.read(payload.path);
      // Retain the ORIGINAL default-creation witness. Injected creators remain
      // explicit trusted-test assumptions; this packet grants only continuity,
      // never transferable creator authority or a workspace capability.
      final random = Random.secure();
      final launch = ImportedLinkedDartBootstrapLaunch.create(
        root: temp.path,
        device: job.tempStamp!.device,
        inode: job.tempStamp!.inode,
        nonce: List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
        request: request.requestJson,
        assets: assets,
        budgetMilliseconds: min(30000, deadline.inMilliseconds),
      );
      job.check();
      await inputs.verify();
      if ((await _inputs(request)).python != python) {
        throw const FormatException();
      }
      job.check();
      job.startAttempted = true;
      final process = await _startProcess(
        python,
        [
          '-I',
          '-S',
          '-B',
          '-c',
          importedLinkedDartBootstrapEntry,
          launch.contextJson,
          launch.nonce,
          launch.requestDigest,
        ],
        workingDirectory: temp.path,
        runInShell: false,
        includeParentEnvironment: false,
        environment: const {},
      );
      job.process = process;
      job.exit = process.exitCode.then((code) {
        job.exited = true;
        return code;
      });
      // Even a late startup is captured and then killed/reaped by this job.
      value = await _capture(job, process, request);
      if (!await _session(job, process.pid)) throw const FormatException();
      // A request-bound receipt from the owned session remains useful when
      // subsequent physical validation fails; it is never current success then.
      _lastObservation = value;
      if (value.cleanupUncertain) job.cleanupUncertain = true;
      await inputs.verify();
      await _validateObservation(value, request);
      job.check();
    } catch (_) {
      if ((job.tempAttempted && job.temp == null) ||
          (job.startAttempted && job.process == null)) {
        job.cleanupUncertain = true;
      }
      failure = StateError(job.stopped ? _stopped : _failed);
    } finally {
      try {
        final process = job.process;
        if (process != null) await _reap(job, process);
        if (job.cleanupUncertain) throw StateError(_cleanupFailed);
        await _cleanFiles(job);
        cleaned = true;
      } catch (_) {
        failure = StateError(_cleanupFailed);
      }
      job.timer?.cancel();
      // Stop can arrive while final process-group or file cleanup is awaiting.
      // The retained receipt is then recovery evidence, never current success.
      if (job.stopped && cleaned) failure = StateError(_stopped);
      if (!job.result.isCompleted) {
        if (failure != null || value == null) {
          job.result.completeError(failure ?? StateError(_failed));
        } else {
          job.result.complete(value);
        }
      }
      if (cleaned) {
        if (identical(_job, job)) _job = null;
        job.done.complete();
      } else {
        // Failed cleanup is sticky: a later operation cannot overlap unknown work.
        job.done.completeError(StateError(_cleanupFailed));
      }
    }
  }

  Future<void> _closeStreams(_ReviewJob job) async {
    var uncertain = false;
    for (final subscription in job.subscriptions.toList()) {
      try {
        await subscription.cancel();
        job.subscriptions.remove(subscription);
      } catch (_) {
        uncertain = true;
        job.cleanupUncertain = true;
      }
    }
    if (uncertain || job.subscriptions.isNotEmpty) {
      throw StateError(_cleanupFailed);
    }
  }

  Future<void> _cleanFiles(_ReviewJob job) async {
    final temp = job.temp;
    if (temp == null) return;
    if (await FileSystemEntity.type(temp.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await temp.resolveSymbolicLinks() != temp.path ||
        (!_Stamp.read(temp.path).sameIdentity(job.tempStamp!) ||
            _Stamp.read(temp.path).mode & 0x3f != 0)) {
      throw StateError(_cleanupFailed);
    }
    final allowed = {...job.files.keys, 'sdk-session', 'sdk-session.pending'};
    final present = <String>[];
    await for (final entry in temp.list(followLinks: false)) {
      final name = path.basename(entry.path);
      if (!allowed.contains(name) ||
          present.length >= allowed.length ||
          await FileSystemEntity.type(entry.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw StateError(_cleanupFailed);
      }
      final stamp = _Stamp.read(entry.path);
      final expected = job.files[name];
      if (expected != null) {
        if (!stamp.sameFile(expected) || stamp.links != 1) {
          throw StateError(_cleanupFailed);
        }
      } else {
        if (job.process == null ||
            stamp.links < 1 ||
            stamp.links > 2 ||
            await File(entry.path).length() > 32 ||
            await File(entry.path).readAsString() !=
                job.process!.pid.toString()) {
          throw StateError(_cleanupFailed);
        }
        if (name == 'sdk-session' &&
            job.sessionStamp != null &&
            !stamp.sameIdentity(job.sessionStamp!)) {
          throw StateError(_cleanupFailed);
        }
      }
      present.add(name);
    }
    for (final name in present) {
      if (!_Stamp.read(temp.path).sameIdentity(job.tempStamp!)) {
        throw StateError(_cleanupFailed);
      }
      final file = File(path.join(temp.path, name));
      final expected = job.files[name];
      if (expected != null && !_Stamp.read(file.path).sameFile(expected)) {
        throw StateError(_cleanupFailed);
      }
      await file.delete();
    }
    if (!_Stamp.read(temp.path).sameIdentity(job.tempStamp!)) {
      throw StateError(_cleanupFailed);
    }
    await temp.delete();
    job.temp = null;
  }

  Future<bool> _session(_ReviewJob job, int pid) async {
    if (pid <= 1) throw StateError(_cleanupFailed);
    final temp = job.temp;
    if (temp == null ||
        job.tempStamp == null ||
        !_Stamp.read(temp.path).sameIdentity(job.tempStamp!) ||
        await temp.resolveSymbolicLinks() != temp.path ||
        await FileSystemEntity.type(temp.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw StateError(_cleanupFailed);
    }
    final marker = File(path.join(temp.path, 'sdk-session'));
    final type = await FileSystemEntity.type(marker.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      if (job.sessionConfirmed) throw StateError(_cleanupFailed);
      return false;
    }
    if (type != FileSystemEntityType.file) throw StateError(_cleanupFailed);
    final file = await marker.open();
    try {
      final bytes = await file.read(32);
      if (utf8.decode(bytes) != pid.toString() ||
          await file.length() != bytes.length) {
        throw StateError(_cleanupFailed);
      }
      final stamp = _Stamp.read(marker.path);
      if (job.sessionStamp != null && !stamp.sameIdentity(job.sessionStamp!)) {
        throw StateError(_cleanupFailed);
      }
      job.sessionStamp ??= stamp;
      job.sessionConfirmed = true;
      return true;
    } finally {
      await file.close();
    }
  }

  Future<void> _validateObservation(
    ImportedLinkedDartSdkReviewObservation value,
    ImportedLinkedDartSdkReviewRequest request,
  ) async {
    if (value.status == ImportedLinkedDartSdkReviewStatus.refused) {
      return;
    }
    for (final copy in [
      request.comparison.originalCopy,
      request.comparison.proposedCopy,
    ]) {
      final run = path.dirname(copy);
      if (await FileSystemEntity.type(copy, followLinks: false) !=
              FileSystemEntityType.directory ||
          await Directory(copy).resolveSymbolicLinks() != copy ||
          await Directory(run).resolveSymbolicLinks() != run ||
          (await Directory(run).stat()).mode & 0x3f != 0) {
        throw const FormatException();
      }
      for (final name in [
        '.asg-linked-edit-pending',
        '.asg-linked-copy-pending',
        '.asg-preparation-pending',
        '.asg-imported-copy-pending',
      ]) {
        if (await FileSystemEntity.type(
              path.join(run, name),
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound) {
          throw const FormatException();
        }
      }
    }
  }

  Future<void> _reap(_ReviewJob job, Process process) =>
      job.reaping ??= _reapOwned(job, process);

  Future<void> _reapOwned(_ReviewJob job, Process process) async {
    if (!job.exited) {
      process.kill(ProcessSignal.sigterm);
      try {
        await job.exit!.timeout(cleanupGrace);
      } on TimeoutException {
        // This fixed read-only helper has no children. Only its owned Process
        // handle may be terminated; a delayed same-number group is not authority.
        if (!job.exited) process.kill(ProcessSignal.sigkill);
        await job.exit!.timeout(cleanupGrace);
      }
    }
    await _session(job, process.pid);
    final present = _groupExists(process.pid);
    if (job.groupAbsent && present) throw StateError(_cleanupFailed);
    if (present) {
      // Includes PID/PGID reuse after prior confirmed absence. Never signal it.
      throw StateError(_cleanupFailed);
    }
    job.groupAbsent = true;
  }

  @override
  Future<void> cancel() async {
    final job = _job;
    if (job == null) return;
    job.interrupt();
    try {
      await job.done.future;
    } catch (_) {
      throw StateError(_cleanupFailed);
    }
  }

  @override
  Future<void> recover() {
    final pending = _recovery;
    if (pending != null) return pending;
    final future = _recoverOwned();
    _recovery = future;
    return future.whenComplete(() {
      if (identical(_recovery, future)) _recovery = null;
    });
  }

  Future<void> _recoverOwned() async {
    final job = _job;
    if (job == null) return;
    // Settlement is distinct from cleanup confirmation. Never race a late frame.
    try {
      await job.done.future;
    } catch (_) {}
    if (!identical(_job, job)) return;
    if ((job.tempAttempted && job.temp == null) ||
        (job.startAttempted && job.process == null)) {
      throw StateError(_cleanupFailed);
    }
    final process = job.process;
    job.reaping = null;
    try {
      if (process != null) await _reap(job, process);
      await _closeStreams(job);
      await _cleanFiles(job);
      job.cleanupUncertain = false;
      if (identical(_job, job)) _job = null;
    } catch (_) {
      throw StateError(_cleanupFailed);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await cancel();
  }
}

// Loaded only by a supported native host, never by the browser/stub path.
class _ProcessGroups {
  _ProcessGroups()
    : _kill = DynamicLibrary.process()
          .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
            'kill',
            isLeaf: true,
          ),
      _errno = DynamicLibrary.process()
          .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
            Platform.isMacOS ? '__error' : '__errno_location',
            isLeaf: true,
          );
  static final instance = _ProcessGroups();
  final int Function(int, int) _kill;
  final Pointer<Int32> Function() _errno;
  bool exists(int pid) {
    if (pid <= 1) throw StateError(_cleanupFailed);
    if (_kill(-pid, 0) == 0) return true;
    if (_errno().value == 3) return false; // ESRCH: no owned process group.
    throw StateError(_cleanupFailed);
  }
}

String _validateRequest(ImportedLinkedDartSdkReviewRequest request) {
  final c = request.comparison;
  final rebuilt = ImportedLinkedDartSdkReviewRequest.restore(
    request.requestJson,
    copyHistory: c.copyHistory,
    editHistory: c.editHistory,
    compared: c,
    observation: request.comparisonObservation,
    python: c.python,
  );
  if (!rebuilt.matches(request)) throw const FormatException();
  return rebuilt.requestJson;
}

ImportedLinkedDartSdkReviewObservation _decodeObservation(
  (String, ImportedLinkedDartSdkReviewRequest) input,
) => ImportedLinkedDartSdkReviewObservation.fromJson(
  input.$1,
  request: input.$2,
);

class _Inputs {
  _Inputs(this.python, this.stamps);
  final String python;
  final Map<String, _Stamp> stamps;
  Future<void> verify() async {
    for (final entry in stamps.entries) {
      if (!_Stamp.read(entry.key).sameIdentity(entry.value)) {
        throw const FormatException();
      }
      if (await FileSystemEntity.type(entry.key, followLinks: false) ==
          FileSystemEntityType.directory) {
        if (await Directory(entry.key).resolveSymbolicLinks() != entry.key) {
          throw const FormatException();
        }
      } else if (!_Stamp.read(entry.key).sameFile(entry.value)) {
        throw const FormatException();
      }
    }
  }
}

/// Fixed native metadata only: device/inode and link count are absent from Dart's
/// FileStat. A bounded lstat buffer lets cleanup refuse replaced owned entries.
class _Stamp {
  _Stamp(
    this.device,
    this.inode,
    this.links,
    this.mode,
    this.size,
    this.modified,
    this.changed,
  );
  final int device, inode, links, mode, size;
  final String modified, changed;
  static bool get supported =>
      Platform.isMacOS &&
      (Abi.current() == Abi.macosArm64 || Abi.current() == Abi.macosX64);
  bool sameIdentity(_Stamp other) =>
      device == other.device && inode == other.inode;
  bool sameFile(_Stamp other) =>
      sameIdentity(other) &&
      links == other.links &&
      mode == other.mode &&
      size == other.size &&
      modified == other.modified &&
      changed == other.changed;
  static final _lib = DynamicLibrary.process();
  static final _allocate = _lib
      .lookupFunction<
        Pointer<Void> Function(IntPtr),
        Pointer<Void> Function(int)
      >('malloc');
  static final _free = _lib
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  // Apple SDK sys/stat.h __DARWIN_STRUCT_STAT64 is 144 bytes on these ABIs.
  // sys/cdefs.h gives arm64 a plain symbol; x64 needs the INODE64 suffix.
  static final _stat = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Void>),
        int Function(Pointer<Uint8>, Pointer<Void>)
      >(Abi.current() == Abi.macosArm64 ? 'lstat' : r'lstat$INODE64');
  static _Stamp read(String name) {
    if (!supported) {
      throw const FileSystemException('Unsupported native metadata ABI.');
    }
    final bytes = utf8.encode(name);
    if (bytes.length > 4096 || bytes.contains(0)) {
      throw const FileSystemException();
    }
    final string = _allocate(bytes.length + 1).cast<Uint8>(),
        buffer = _allocate(144);
    if (string.address == 0 || buffer.address == 0) {
      if (string.address != 0) _free(string.cast());
      if (buffer.address != 0) _free(buffer);
      throw const FileSystemException();
    }
    try {
      string.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      if (_stat(string, buffer) != 0) throw const FileSystemException();
      final data = ByteData.sublistView(buffer.cast<Uint8>().asTypedList(144));
      final msec = data.getInt64(48, Endian.host),
          mnano = data.getInt64(56, Endian.host),
          csec = data.getInt64(64, Endian.host),
          cnano = data.getInt64(72, Endian.host);
      if (mnano < 0 ||
          mnano >= 1000000000 ||
          cnano < 0 ||
          cnano >= 1000000000) {
        throw const FileSystemException();
      }
      return _Stamp(
        data.getUint32(0, Endian.host),
        data.getUint64(8, Endian.host),
        data.getUint16(6, Endian.host),
        data.getUint16(4, Endian.host),
        data.getInt64(96, Endian.host),
        '$msec:$mnano',
        '$csec:$cnano',
      );
    } finally {
      _free(string.cast());
      _free(buffer);
    }
  }
}
