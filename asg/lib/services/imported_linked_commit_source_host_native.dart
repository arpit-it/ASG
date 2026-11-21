// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../models/imported_linked_commit_source_observation.dart';
import '../models/imported_linked_commit_source_intent.dart';
import 'imported_linked_commit_source_host.dart';

/// Injectable only for deterministic lifecycle tests; production uses Process.start.
typedef ImportedLinkedCommitSourceProcessStarter = Future<Process> Function(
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

ImportedLinkedCommitSourceHost createImportedLinkedCommitSourceHost() =>
    NativeImportedLinkedCommitSourceHost();

const _failed =
    'Immutable source read could not be confirmed. Review the inputs before retrying.';
const _stopped = 'Immutable source read stopped or exceeded its deadline.';
const _cleanupFailed =
    'Immutable source worker cleanup could not be confirmed. New work remains blocked.';
const _assets = [
  'imported_linked_commit_source.py',
  'imported_linked_head_index.py',
  'imported_linked_index.py',
  'imported_head_index.py',
  'imported_pack_objects.py',
  'imported_commit_source.py',
  'imported_index.py',
  'git_head_metadata.py',
];

final class _Reply {
  const _Reply(this.raw, this.code);
  final String raw;
  final int code;
}

class _LinkedSourceJob {
  _LinkedSourceJob() {
    // Keep the original futures observable while also draining disposal races.
    unawaited(
      result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(
      done.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final result = Completer<_Reply>();
  final done = Completer<void>(), stop = Completer<void>();
  Timer? timer;
  Process? process;
  Future<int>? exit;
  bool exited = false, cleanupUncertain = false, sessionConfirmed = false;
  Directory? temp;
  List<String> assetNames = const [];
  Future<void>? reaping;
  bool get stopped => stop.isCompleted;
  void check() {
    if (stopped) throw StateError(_stopped);
  }

  void interrupt() {
    if (!stop.isCompleted) stop.complete();
  }
}

/// Owns only bundled command-free immutable-source readers and their process group.
/// It never runs Git or project code; descriptor checks are not an OS sandbox.
class NativeImportedLinkedCommitSourceHost
    implements ImportedLinkedCommitSourceHost {
  NativeImportedLinkedCommitSourceHost({
    Future<Map<String, String>> Function()? loadAssets,
    Future<Directory> Function()? createTemp,
    ImportedLinkedCommitSourceProcessStarter? startProcess,
    bool? platformSupported,
    Timer Function(Duration, void Function())? createTimer,
    this.deadline = const Duration(seconds: 15),
    this.cleanupGrace = const Duration(seconds: 2),
    bool Function(int)? groupExists,
    void Function(int)? killGroup,
  }) : _loadAssets =
           loadAssets ??
           (() async => {
             for (final name in _assets)
               name: await rootBundle.loadString('tools/$name'),
           }),
       _createTemp =
           createTemp ??
           (() async {
             final created = await Directory.systemTemp.createTemp(
               'asg-linked-source-read-',
             );
             return Directory(await created.resolveSymbolicLinks());
           }),
       _startProcess = startProcess ?? _start,
       _supported = platformSupported ?? Platform.isMacOS,
       _createTimer = createTimer ?? Timer.new,
       _groupExists =
           groupExists ?? ((pid) => _ProcessGroups.instance.exists(pid)),
       _killGroup = killGroup ?? ((pid) => _ProcessGroups.instance.kill(pid));

  final Future<Map<String, String>> Function() _loadAssets;
  final Future<Directory> Function() _createTemp;
  final ImportedLinkedCommitSourceProcessStarter _startProcess;
  final bool _supported;
  final Timer Function(Duration, void Function()) _createTimer;
  final Duration deadline, cleanupGrace;
  final bool Function(int) _groupExists;
  final void Function(int) _killGroup;
  _LinkedSourceJob? _job;
  bool _disposed = false, _helperCleanupUncertain = false;
  ImportedLinkedCommitSourceObservation? _lastObservation;
  @override
  ImportedLinkedCommitSourceObservation? get lastObservation =>
      _lastObservation;
  @override
  bool get cleanupConfirmed => _job == null && !_helperCleanupUncertain;
  @override
  bool get supported => _supported;

  bool _inside(String root, String value) =>
      path.equals(root.toLowerCase(), value.toLowerCase()) ||
      path.isWithin(root.toLowerCase(), value.toLowerCase());

  bool _valid(ImportedLinkedCommitSourceIntent request) {
    final restored = ImportedLinkedCommitSourceIntent.restore(
      request.requestJson,
      headRequest: request.headRequest,
      headObservation: request.headObservation,
    );
    return restored.digest == request.digest;
  }

  Future<String> _inputs(ImportedLinkedCommitSourceIntent request) async {
    if (!_valid(request)) {
      throw const FormatException();
    }
    for (final root in [
      request.roots.root,
      request.roots.metadataRoot,
      request.commonRoot,
    ]) {
      if (await FileSystemEntity.type(root, followLinks: false) !=
              FileSystemEntityType.directory ||
          await Directory(root).resolveSymbolicLinks() != root) {
        throw const FormatException();
      }
    }
    final python = await File(request.roots.python).resolveSymbolicLinks();
    final info = await File(python).stat();
    if (!path.isAbsolute(python) ||
        [
          request.roots.root,
          request.roots.metadataRoot,
          request.commonRoot,
        ].any((root) => _inside(root, python) || _inside(python, root)) ||
        info.type != FileSystemEntityType.file ||
        info.mode & 0x49 == 0) {
      throw const FormatException();
    }
    return python;
  }

  @override
  Future<ImportedLinkedCommitSourceObservation> inspect(
    ImportedLinkedCommitSourceIntent request,
  ) async {
    if (!_valid(request)) {
      throw const FormatException();
    }
    final reply = await _run(request);
    if (_disposed) throw StateError(_stopped);
    final value = ImportedLinkedCommitSourceObservation.fromJson(
      reply.raw,
      request: request,
    );
    if (value.reason == 'cleanup_uncertain') {
      _helperCleanupUncertain = true;
      throw StateError(_cleanupFailed);
    }
    if ((reply.code == 0) != value.observed) throw StateError(_failed);
    _lastObservation = value;
    return value;
  }

  Future<_Reply> _run(ImportedLinkedCommitSourceIntent request) {
    if (_helperCleanupUncertain ||
        !_supported ||
        _disposed ||
        _job != null ||
        deadline <= Duration.zero ||
        cleanupGrace <= Duration.zero) {
      return Future.error(StateError(_failed));
    }
    final job = _LinkedSourceJob();
    _job = job;
    job.timer = _createTimer(deadline, job.interrupt);
    unawaited(_execute(job, request));
    return job.result.future;
  }

  Future<_Reply> _capture(
    _LinkedSourceJob job,
    Process process,
    ImportedLinkedCommitSourceIntent request,
  ) async {
    final output = BytesBuilder(copy: false),
        errors = BytesBuilder(copy: false);
    final failure = Completer<Never>();
    final subscriptions = <StreamSubscription<List<int>>>[];
    final ends = <Future<void>>[];
    void fail(Object _, [StackTrace? _]) {
      if (!failure.isCompleted) failure.completeError(StateError(_failed));
    }

    final failed = failure.future;
    unawaited(failed.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    try {
      for (final (stream, buffer, limit) in [
        (
          process.stdout,
          output,
          ImportedLinkedCommitSourceObservation.responseByteLimit,
        ),
        (process.stderr, errors, 4096),
      ]) {
        final end = Completer<void>();
        ends.add(end.future);
        subscriptions.add(
          stream.listen(
            (chunk) {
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
      final complete = () async {
        final code = await job.exit!;
        await Future.wait(ends);
        if ((code != 0 && code != 2) || errors.length != 0) {
          throw StateError(_failed);
        }
        return _Reply(utf8.decode(output.takeBytes()), code);
      }();
      // Drain bounded output while owned cleanup settles. Stop prevents
      // publication of any late reply.
      unawaited(
        job.stop.future.then<void>((_) => _reap(job, process)).catchError(fail),
      );
      final stopped = job.stop.future.then<_Reply>(
        (_) => throw StateError(_stopped),
      );
      return await Future.any([complete, failed, stopped]);
    } finally {
      await Future.wait(subscriptions.map((s) => s.cancel()));
    }
  }

  Future<void> _execute(
    _LinkedSourceJob job,
    ImportedLinkedCommitSourceIntent request,
  ) async {
    _Reply? value;
    Object? failure;
    var cleaned = false;
    try {
      job.check();
      final python = await _inputs(request);
      job.check();
      final assets = await _loadAssets();
      const names = _assets;
      if (assets.length != names.length ||
          assets.keys.any((name) => !_assets.contains(name)) ||
          names.any(
            (name) =>
                !assets.containsKey(name) ||
                utf8.encode(assets[name]!).length > 1024 * 1024,
          )) {
        throw const FormatException();
      }
      job.assetNames = names;
      job.check();
      final created = await _createTemp();
      // A rejected injected/foreign directory is never adopted for deletion.
      if (await FileSystemEntity.type(created.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException();
      }
      final temp = Directory(await created.resolveSymbolicLinks());
      if (created.path != temp.path ||
          [
            request.roots.root,
            request.roots.metadataRoot,
            request.commonRoot,
          ].any(
            (root) => _inside(root, temp.path) || _inside(temp.path, root),
          ) ||
          (await temp.stat()).mode & 0x3f != 0 ||
          !await temp.list(followLinks: false).isEmpty) {
        throw const FormatException();
      }
      job.temp = temp;
      job.check();
      for (final name in names) {
        final helper = File(path.join(temp.path, name));
        await helper.create(exclusive: true);
        await helper.writeAsString(assets[name]!, flush: true);
      }
      final payload = File(path.join(temp.path, 'request.json'));
      await payload.create(exclusive: true);
      await payload.writeAsString(request.requestJson, flush: true);
      final entry = File(
        path.join(temp.path, 'imported_linked_commit_source_entry.py'),
      );
      await entry.create(exclusive: true);
      await entry.writeAsString(_entry, flush: true);
      job.check();
      if (await _inputs(request) != python) {
        throw const FormatException();
      }
      job.check();
      final process = await _startProcess(
        python,
        ['-I', '-S', '-B', entry.path, payload.path],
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
      if (await _inputs(request) != python) throw const FormatException();
      // Bind helper uncertainty while this job still owns cleanup, including
      // disposal racing the result continuation after process reaping.
      final parsed = ImportedLinkedCommitSourceObservation.fromJson(
        value.raw,
        request: request,
      );
      if (parsed.reason == 'cleanup_uncertain') {
        _helperCleanupUncertain = true;
        throw StateError(_cleanupFailed);
      }
      job.check();
    } catch (_) {
      failure = StateError(
        _helperCleanupUncertain
            ? _cleanupFailed
            : job.stopped
            ? _stopped
            : _failed,
      );
    } finally {
      try {
        final process = job.process;
        if (process != null) await _reap(job, process);
        if (job.cleanupUncertain) throw StateError(_cleanupFailed);
        final temp = job.temp;
        if (temp != null) {
          if (await FileSystemEntity.type(temp.path, followLinks: false) !=
                  FileSystemEntityType.directory ||
              await temp.resolveSymbolicLinks() != temp.path) {
            throw const FileSystemException();
          }
          for (final name in [
            ...job.assetNames,
            'imported_linked_commit_source_entry.py',
            'request.json',
            'linked-source-session',
            'linked-source-session.pending',
          ]) {
            final file = File(path.join(temp.path, name));
            final type = await FileSystemEntity.type(
              file.path,
              followLinks: false,
            );
            if (type != FileSystemEntityType.notFound) {
              if (type != FileSystemEntityType.file) {
                throw const FileSystemException();
              }
              await file.delete();
            }
          }
          // Never recursively delete unexpected entries or a retargeted directory.
          await temp.delete();
        }
        cleaned = true;
      } catch (_) {
        failure = StateError(_cleanupFailed);
      }
      job.timer?.cancel();
      // Stop can arrive while final process-group or file cleanup is awaiting.
      // A late reply must not become a current observation.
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

  Future<bool> _session(_LinkedSourceJob job, int pid) async {
    if (pid <= 1) throw StateError(_cleanupFailed);
    final temp = job.temp;
    if (temp == null ||
        await temp.resolveSymbolicLinks() != temp.path ||
        await FileSystemEntity.type(temp.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw StateError(_cleanupFailed);
    }
    final marker = File(path.join(temp.path, 'linked-source-session'));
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
      job.sessionConfirmed = true;
      return true;
    } finally {
      await file.close();
    }
  }

  Future<void> _reap(_LinkedSourceJob job, Process process) =>
      job.reaping ??= _reapOwned(job, process);

  Future<void> _reapOwned(_LinkedSourceJob job, Process process) async {
    if (!job.exited) {
      process.kill(ProcessSignal.sigterm);
      try {
        await job.exit!.timeout(cleanupGrace);
      } on TimeoutException {
        // Session marker precedes all bundled reader entry.
        // Give its finally blocks grace to kill/reap children before group kill.
        if (await _session(job, process.pid)) _killGroup(process.pid);
        if (!job.exited) process.kill(ProcessSignal.sigkill);
        await job.exit!.timeout(cleanupGrace);
      }
    }
    final session = await _session(job, process.pid);
    if (session && _groupExists(process.pid)) {
      _killGroup(process.pid);
      final elapsed = Stopwatch()..start();
      while (_groupExists(process.pid)) {
        if (elapsed.elapsed >= cleanupGrace) throw StateError(_cleanupFailed);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
  }

  @override
  Future<void> cancel() async {
    if (_helperCleanupUncertain) throw StateError(_cleanupFailed);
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

  void kill(int pid) {
    if (pid <= 1) throw StateError(_cleanupFailed);
    if (_kill(-pid, 9) == 0 || _errno().value == 3) return;
    throw StateError(_cleanupFailed);
  }
}

const _entry = r'''import os, runpy
os.setsid()
marker = os.path.join(os.path.dirname(__file__), 'linked-source-session')
pending = marker + '.pending'
fd = os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
with os.fdopen(fd, 'w') as target:
    target.write(str(os.getpid()))
    target.flush()
    os.fsync(target.fileno())
# Publish a complete session identity atomically without replacing another entry.
os.link(pending, marker)
os.unlink(pending)
runpy.run_path(os.path.join(os.path.dirname(__file__), 'imported_linked_commit_source.py'), run_name='__main__')
''';
