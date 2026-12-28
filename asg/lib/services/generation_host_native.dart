// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../models/app_definition.dart';
import '../models/generation_capabilities.dart';
import '../models/generation_command_result.dart';
import '../models/artifact_inspection.dart';
import '../models/build_task.dart';
import '../models/project.dart';
import '../models/requirements_board.dart';
import '../models/named_flutter_test_result.dart';
import '../models/source_generation.dart';
import 'flutter_source_template.dart';
import 'generation_host.dart';
import 'generation_process_capture.dart';
import 'generation_directory_creation_native.dart';
import 'generation_preview_launcher_native.dart';
import 'generation_fingerprint_reader_native.dart';
import 'candidate_receipt_native.dart';
import '../models/candidate_verification_run.dart';
import '../models/candidate_operation_receipt.dart';
import '../models/candidate_launch_observation.dart';
import 'generation_toolchain_native.dart';
import '../models/generation_toolchain.dart';
import 'named_test_session.dart';

GenerationHost createGenerationHost() => NativeGenerationHost();

class NativeGenerationHost
    implements
        GenerationHost,
        CandidateVerificationSupport,
        ArtifactInspector,
        NamedTestSession,
        GenerationCapabilitySource,
        GenerationToolchainSource,
        CandidateReceiptHost,
        CandidateLaunchObservationHost,
        CandidateSourceInspectionHost {
  NativeGenerationHost({
    this.loadAsset = _loadAsset,
    CandidateReceiptFiles? receiptFiles,
    NativeGenerationDirectoryCreation? directoryCreation,
    NativeGenerationPreviewLauncher? previewLauncher,
    NativeGenerationFingerprintReader Function()? createPreviewReader,
    Future<GenerationStep> Function(GeneratedProject, String)? runOperation,
  }) : _directoryCreation =
           directoryCreation ?? NativeGenerationDirectoryCreation(),
       _previewLauncher = previewLauncher ?? NativeGenerationPreviewLauncher(),
       _operationOverride = runOperation,
       _createPreviewReader =
           createPreviewReader ?? NativeGenerationFingerprintReader.new,
       _receiptFiles = receiptFiles ?? CandidateReceiptFiles();
  final NativeGenerationDirectoryCreation _directoryCreation;
  final NativeGenerationPreviewLauncher _previewLauncher;
  final Future<String> Function(String) loadAsset;
  final Future<GenerationStep> Function(GeneratedProject, String)?
  _operationOverride;
  final CandidateReceiptFiles _receiptFiles;
  String? _preparedReceiptDirectory;
  CandidateVerificationRun? _preparedReceiptRun;

  @override
  Future<void> prepareCandidateReceipts(
    CandidateVerificationRun run,
    void Function() authorize,
  ) async {
    checkOpen();
    if (_commandRunning) throw StateError('A command is already running.');
    _preparedReceiptDirectory = null;
    _preparedReceiptRun = null;
    final directory = await _receiptFiles.prepare(run, () {
      checkOpen();
      authorize();
    });
    authorize();
    checkOpen();
    _preparedReceiptDirectory = directory;
    _preparedReceiptRun = run;
  }

  @override
  Future<List<CandidateOperationReceipt>> readCandidateReceipts(
    CandidateVerificationRun run,
  ) => _receiptFiles.read(run);

  @override
  Future<List<CandidateLaunchObservation>> readCandidateLaunchObservations(
    CandidateVerificationRun run, {
    void Function()? checkCurrent,
  }) => _receiptFiles.readLaunchObservations(
    run,
    checkCurrent: () {
      checkOpen();
      checkCurrent?.call();
    },
  );

  final _fingerprintReader = NativeGenerationFingerprintReader();
  final _previewInspectionReader = NativeGenerationFingerprintReader();
  bool _closed = false;
  Process? _activeProcess;
  Completer<void>? _activeCaptureCancellation;
  bool _verificationCancelled = false;
  @override
  void cancelVerification() {
    _verificationCancelled = true;
    unawaited(_fingerprintReader.cancel().catchError((Object _) {}));
    _stopCapture();
    _activeProcess?.kill(ProcessSignal.sigterm);
  }

  void _stopCapture() {
    final cancellation = _activeCaptureCancellation;
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.complete();
    }
  }

  void checkVerification() {
    checkOpen();
    if (_verificationCancelled) {
      throw StateError(
        'Verification stopped by user. Existing files are retained.',
      );
    }
  }

  void checkOpen() {
    if (_closed) throw StateError('Generation session closed.');
  }

  final NativeGenerationFingerprintReader Function() _createPreviewReader;
  final _previewReaders = <NativeGenerationFingerprintReader>{};
  final _previewRequests = <Future<void>>{};
  int _previewActiveRequests = 0;
  final _previewStarts = <Future<void>>{};
  StreamSubscription<HttpRequest>? _previewSubscription;
  Future<void>? _previewCloseFuture, _previewStopFuture;
  var _previewIntent = 0;
  bool _previewCleanupUnknown = false;
  HttpServer? _server;
  Uri? _preview;
  @override
  bool get supported => Platform.isMacOS;
  @override
  bool get confinedVerificationSupported => Platform.isMacOS;
  @override
  Future<GenerationToolchain> inspectToolchain(
    String sdk,
    String python,
  ) async {
    checkOpen();
    // Read-only discovery has its own platform boundary; observing paths must
    // not inherit or grant generation/verification support.
    return inspectGenerationToolchain(sdk, python);
  }

  @override
  GenerationCapabilities get capabilities => Platform.isMacOS
      ? const GenerationCapabilities.macOS()
      : GenerationCapabilities.unavailable(switch (Platform.operatingSystem) {
          'linux' => 'Linux',
          'windows' => 'Windows',
          'android' => 'Android',
          'ios' => 'iOS',
          _ => 'Unsupported native host',
        });
  static Future<String> _loadAsset(String name) => rootBundle.loadString(name);

  @override
  Future<GeneratedProject> generate({
    required StudioProject project,
    required AppDefinition definition,
    required String parent,
    required String name,
    required String sdk,
    required String python,
    void Function()? authorizeWrite,
  }) async {
    void checkWrite() {
      checkOpen();
      authorizeWrite?.call();
    }

    checkWrite();
    if (project.type != 'Flutter') {
      throw UnsupportedError('Only the Flutter template is available.');
    }
    if (!RegExp(r'^[a-z][a-z0-9_]{2,50}$').hasMatch(name)) {
      throw const FormatException(
        'Use 3–51 lowercase letters, digits or underscores for a new folder.',
      );
    }
    if (!path.isAbsolute(parent) ||
        !path.isAbsolute(sdk) ||
        python.trim().isEmpty) {
      throw const FormatException(
        'Choose absolute project parent and Flutter SDK directories and a Python executable.',
      );
    }
    final canonicalParent = await Directory(parent).resolveSymbolicLinks();
    final canonicalSdk = await Directory(sdk).resolveSymbolicLinks();
    if (path.normalize(parent) != canonicalParent ||
        path.normalize(sdk) != canonicalSdk) {
      throw const FormatException(
        'Choose real directories, not symbolic links.',
      );
    }
    if (!await File(path.join(canonicalSdk, 'bin', 'flutter')).exists()) {
      throw const MissingFlutterLauncher();
    }
    final destination = path.join(canonicalParent, name);
    if (!path.isWithin(canonicalParent, destination) ||
        await FileSystemEntity.type(destination, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw StateError(
        'Destination already exists. Choose a new folder; nothing was overwritten.',
      );
    }
    // Exclusive single-directory creation prevents races with an existing file.
    await _directoryCreation.create(destination, authorizeWrite: checkWrite);
    if (await Directory(destination).resolveSymbolicLinks() != destination) {
      throw StateError('Destination changed during creation.');
    }
    checkOpen();
    final files = flutterSourceTemplate(
      project,
      definition,
      await loadAsset('lib/models/app_definition.dart'),
      await loadAsset('assets/legal/ASG_NOTICES.txt'),
    );
    checkWrite();
    for (final entry in files.entries) {
      checkWrite();
      final file = File(path.join(destination, entry.key));
      await file.parent.create(recursive: true);
      checkWrite();
      await file.create(exclusive: true);
      checkWrite();
      await file.writeAsString(entry.value, flush: true);
    }
    return GeneratedProject(
      directory: destination,
      sdk: canonicalSdk,
      python: python,
      sources: await _fingerprints(destination, source: true),
    );
  }

  static Future<Map<String, String>> fingerprints(
    String directory, {
    required bool source,
  }) {
    final reader = NativeGenerationFingerprintReader();
    return reader.read(directory, source: source).whenComplete(reader.dispose);
  }

  Future<Map<String, String>> _fingerprints(
    String directory, {
    required bool source,
  }) => _fingerprintReader.read(directory, source: source);

  static bool sameFiles(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
  @override
  Future<void> checkSources(GeneratedProject project) =>
      _checkSourcesWith(project, _fingerprintReader);

  Future<void> _checkSourcesWith(
    GeneratedProject project,
    NativeGenerationFingerprintReader reader,
  ) async {
    checkOpen();
    final actual = await reader.read(project.directory, source: true);
    checkOpen();
    if (!sameFiles(project.sources, actual)) {
      throw StateError(
        'Generated source changed. Verification will not execute modified or unexpected source. Generate into a new folder instead.',
      );
    }
    for (final folder in ['.dart_tool', 'build']) {
      if (await FileSystemEntity.type(
            path.join(project.directory, folder),
            followLinks: false,
          ) ==
          FileSystemEntityType.link) {
        throw StateError('Linked build/cache directories are not accepted.');
      }
      checkOpen();
    }
  }

  static Future<Map<String, String>> resolutionFiles(GeneratedProject project) {
    final reader = NativeGenerationFingerprintReader();
    return reader
        .readResolution(project.directory)
        .whenComplete(reader.dispose);
  }

  Future<Map<String, String>> _resolutionFiles(GeneratedProject project) =>
      _fingerprintReader.readResolution(project.directory);

  Future<void> checkResolution(GeneratedProject project) async {
    checkOpen();
    final actual = await _resolutionFiles(project);
    checkOpen();
    if (!sameFiles(project.resolution, actual)) {
      throw StateError(
        'Dependency resolution metadata changed or was interrupted. Generate a new folder instead of executing changed inputs.',
      );
    }
  }

  @override
  Future<GeneratedProject> verify(
    GeneratedProject project,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    if (project.confined && !confinedVerificationSupported) {
      throw UnsupportedError('Confined candidate verification is unavailable.');
    }
    if (_commandRunning) throw StateError('A command is already running.');
    _verificationCancelled = false;
    final receiptDirectory = _preparedReceiptDirectory;
    final receiptRun = _preparedReceiptRun;
    _preparedReceiptDirectory = null;
    _preparedReceiptRun = null;
    if (receiptRun != null) _receiptFiles.requireSnapshot(receiptRun, project);
    // Validate even programmatically constructed snapshots before trusting a prefix.
    if (resume) {
      GeneratedProject.fromJson(project.toJson());
      final refusal = project.resumeRefusal;
      if (refusal != null) throw StateError('Resume refused. $refusal');
    }
    if (!path.isAbsolute(project.sdk) ||
        project.python.trim().isEmpty ||
        await Directory(project.sdk).resolveSymbolicLinks() !=
            path.normalize(project.sdk)) {
      throw const FormatException(
        'Select a real, installed Flutter SDK and Python executable.',
      );
    }
    if (!await File(path.join(project.sdk, 'bin', 'flutter')).exists()) {
      throw const MissingFlutterLauncher();
    }
    await checkSources(project);
    await checkResolution(project);
    var current = project.copy(
      sdk: path.normalize(project.sdk),
      phase: SourceGenerationPhase.verifying,
      steps: resume ? project.steps : const [],
      checkpointVersion: 1,
      failedOperation: '',
      pendingOperation: '',
      outputs: const {},
    );
    await progress(current);
    // Legacy snapshots retain the same trusted fixed adapter. New snapshots
    // carry its validated named graph in sequential dependency order alongside
    // their exact authorizing approval.
    for (final task in (project.tasks ?? BuildTask.starter).skip(
      current.steps.length,
    )) {
      final operation = task.operation.name;
      late GenerationStep result;
      try {
        // Validation refusal belongs to this task even when no command starts.
        // Preserve completed steps and never fabricate an exit result.
        await checkSources(project);
        if (operation != 'resolve') await checkResolution(current);
        checkVerification();
      } catch (error) {
        await progress(
          current.copy(
            phase: SourceGenerationPhase.failed,
            failedOperation: operation,
            error: '$operation validation failed before execution. $error',
          ),
        );
        rethrow;
      }
      // Approval/persistence refusal must remain outside the validation catch.
      // Revalidate durable consent before starting each trusted command.
      await progress(current);
      checkVerification();
      Future<void> checkpoint() async {
        current = current.copy(pendingOperation: operation);
        await progress(current);
        checkVerification();
      }

      try {
        if (_operationOverride != null) await checkpoint();
        result = _operationOverride != null
            ? await _operationOverride(project, operation)
            : await runFlutterOperation(
                project,
                operation,
                beforeStart: checkpoint,
                receiptDirectory: receiptDirectory,
              );
      } catch (error) {
        // A runner exception has no trustworthy exit result. Keep completed
        // evidence and identify the task separately from GenerationStep.
        current = current.copy(
          phase: SourceGenerationPhase.failed,
          failedOperation: operation,
          error: '$operation could not complete. $error',
        );
        await progress(current);
        rethrow;
      }
      checkOpen();
      if (_verificationCancelled && !result.cancelled) {
        result = GenerationStep(
          operation: result.operation,
          exitCode: result.exitCode,
          output: result.output,
          timedOut: result.timedOut,
          outputLimitExceeded: result.outputLimitExceeded,
          outputIncomplete: result.outputIncomplete,
          cancelled: true,
        );
      }
      current = current.copy(
        steps: [...current.steps, result],
        pendingOperation: '',
      );
      if (!result.succeeded) {
        current = current.copy(
          phase: SourceGenerationPhase.failed,
          error: result.cancelled
              ? '$operation was cancelled. Verification stopped.'
              : result.outputLimitExceeded
              ? '$operation exceeded the 64 KiB output limit. Verification stopped.'
              : result.outputIncomplete
              ? '$operation output capture is incomplete. Verification stopped; retained exit ${result.exitCode}.'
              : result.timedOut
              ? '$operation timed out. Verification stopped. Review the command output before retrying.'
              : '$operation failed. Inspect its output and retry verification after fixing the installed toolchain.',
        );
        await progress(current);
        return current;
      }
      if (operation == 'resolve') {
        try {
          current = current.copy(resolution: await _resolutionFiles(project));
        } catch (_) {
          // Metadata rejection must retain the command's actual result. Keep
          // the prior fingerprint so a retry cannot trust the rejected input.
          await progress(current);
          rethrow;
        }
      }
      await progress(current);
    }
    checkVerification();
    await checkSources(project);
    final output = path.join(project.directory, 'build', 'web');
    final outputs = await _fingerprints(output, source: false);
    if (!outputs.containsKey('index.html') ||
        !outputs.containsKey('main.dart.js')) {
      throw StateError('Flutter did not produce a complete web build.');
    }
    checkVerification();
    current = current.copy(
      phase: SourceGenerationPhase.ready,
      outputs: outputs,
    );
    await progress(current);
    return current;
  }

  Future<GenerationStep> runFlutterOperation(
    GeneratedProject project,
    String operation, {
    Future<void> Function()? beforeStart,
    String? receiptDirectory,
  }) async {
    final data = await _runFlutterCommand(
      project,
      operation,
      beforeStart: beforeStart,
      receiptDirectory: receiptDirectory,
    );
    return data.step(operation);
  }

  @override
  Future<ArtifactInspection> inspectNamedTestInputs(
    GeneratedProject project,
  ) async {
    try {
      await checkSources(project);
      await checkResolution(project);
      return await inspectArtifacts(project);
    } catch (_) {
      return ArtifactInspection.unavailable;
    }
  }

  /// Command evidence only; callers must bind it to durable inputs separately.
  @override
  Future<NamedFlutterTestResult> runNamedFlutterTest(
    GeneratedProject project,
    FlutterTestTarget target, {
    required Future<void> Function() beforeStart,
  }) async {
    target.validate();
    if (!project.confined) {
      throw StateError('Named tests require confined execution.');
    }
    final data = await _runFlutterCommand(
      project,
      'test',
      target: target,
      beforeStart: beforeStart,
    );
    checkVerification();
    return data.namedTest ??
        (throw const FormatException(
          'Named test helper did not return evidence.',
        ));
  }

  Future<GenerationCommandResult> _runFlutterCommand(
    GeneratedProject project,
    String operation, {
    FlutterTestTarget? target,
    Future<void> Function()? beforeStart,
    String? receiptDirectory,
  }) async {
    if (_commandRunning) throw StateError('A command is already running.');
    _commandRunning = true;
    try {
      return await _dispatchFlutterCommand(
        project,
        operation,
        target: target,
        beforeStart: beforeStart,
        receiptDirectory: receiptDirectory,
      );
    } finally {
      _commandRunning = false;
    }
  }

  bool _commandRunning = false;
  Future<GenerationCommandResult> _dispatchFlutterCommand(
    GeneratedProject project,
    String operation, {
    FlutterTestTarget? target,
    Future<void> Function()? beforeStart,
    String? receiptDirectory,
  }) async {
    checkVerification();
    if (!['resolve', 'analyze', 'test', 'build'].contains(operation)) {
      throw ArgumentError('Unapproved generation operation.');
    }
    for (final relative in [
      'bin/cache/flutter_tools.snapshot',
      'bin/cache/dart-sdk/bin/dart',
      'packages/flutter_tools/.dart_tool/package_config.json',
    ]) {
      if (!await File(path.join(project.sdk, relative)).exists()) {
        throw FlutterSdkCacheMissing();
      }
    }
    final helperDirectory = await Directory.systemTemp.createTemp(
      'asg-command-',
    );
    Process? process;
    final cancellation = Completer<void>();
    try {
      final helper = File(
        path.join(helperDirectory.path, 'generation_command.py'),
      );
      await helper.writeAsString(
        await loadAsset('tools/generation_command.py'),
        flush: true,
      );
      // Helper preparation has async gaps. Check consent again at the actual
      // launch boundary; no further awaits occur before starting the process.
      await beforeStart?.call();
      checkVerification();
      _activeCaptureCancellation = cancellation;
      try {
        process = await Process.start(project.python, [
          '-I',
          '-B',
          helper.path,
          '--operation',
          operation,
          '--sdk',
          project.sdk,
          '--directory',
          project.directory,
          '--timeout',
          '${project.limits.commandTimeoutSeconds}',
          '--output-limit',
          '${project.limits.outputLimitBytes}',
          if (project.confined) '--confined',
          if (receiptDirectory != null) ...[
            '--completion-receipts',
            receiptDirectory,
            '--owner-pid',
            '$pid',
          ],
          if (target != null) ...[
            '--test-file',
            target.file,
            '--test-name',
            target.name,
          ],
        ], runInShell: false);
      } on ProcessException {
        throw const VerificationPythonUnavailable();
      }
      _activeProcess = process;
      if (_closed || _verificationCancelled) {
        _stopCapture();
        process.kill(ProcessSignal.sigterm);
      }
      final captured = await captureGenerationProcess(
        process,
        timeout: Duration(seconds: project.limits.commandTimeoutSeconds + 10),
        cancellation: cancellation.future,
      );
      checkOpen();
      final code = captured.exitCode;
      final out = captured.stdout;
      final error = captured.stderr;
      if (code != 0) {
        if (receiptDirectory != null) {
          throw const FormatException(
            'Candidate helper completion delivery is uncertain.',
          );
        }
        if (target != null) {
          throw const FormatException(
            'Named test helper did not return evidence.',
          );
        }
        return GenerationCommandResult(
          exitCode: code,
          output: error.substring(0, min(error.length, 65536)),
        );
      }
      return GenerationCommandResult.decode(out, target: target);
    } finally {
      if (process != null) {
        process.kill(ProcessSignal.sigterm);
        try {
          await process.exitCode.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode.timeout(const Duration(seconds: 3));
        }
      }
      _activeProcess = null;
      _activeCaptureCancellation = null;
      // Release the cancellation listener after normal completion as well.
      if (!cancellation.isCompleted) cancellation.complete();
      await helperDirectory.delete(recursive: true);
    }
  }

  @override
  Future<ArtifactInspection> inspectArtifacts(GeneratedProject project) async {
    if (project.phase != SourceGenerationPhase.ready ||
        project.sources.isEmpty ||
        project.outputs.isEmpty) {
      return ArtifactInspection.unverified;
    }
    try {
      checkOpen();
      final sources = await _fingerprints(project.directory, source: true);
      final outputs = await _fingerprints(
        path.join(project.directory, 'build', 'web'),
        source: false,
      );
      checkOpen();
      if (project.sources.keys.any((key) => !sources.containsKey(key)) ||
          project.outputs.keys.any((key) => !outputs.containsKey(key))) {
        return ArtifactInspection.missing;
      }
      return sameFiles(project.sources, sources) &&
              sameFiles(project.outputs, outputs)
          ? ArtifactInspection.matching
          : ArtifactInspection.stale;
    } on FileSystemException catch (error) {
      // ENOENT only: permissions and other I/O errors remain unavailable.
      return error.osError?.errorCode == 2
          ? ArtifactInspection.missing
          : ArtifactInspection.unavailable;
    } catch (_) {
      return ArtifactInspection.unavailable;
    }
  }

  static Future<List<int>?> verifiedBytes(String filename, String digest) {
    final reader = NativeGenerationFingerprintReader();
    return reader
        .readVerifiedBytes(filename, digest)
        .whenComplete(reader.dispose);
  }

  /// Compatibility entry point; production worker uses the same bounded chunks.
  static Future<List<int>?> verifiedStreamBytes(
    Stream<List<int>> chunks,
    String digest,
  ) async {
    final iterator = StreamIterator(chunks);
    try {
      return await readBoundedPreviewChunks(iterator, digest);
    } finally {
      await iterator.cancel();
    }
  }

  @override
  Future<Uri> startPreview(GeneratedProject project) {
    final intent = ++_previewIntent;
    final result = _startPreview(project, intent);
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _previewStarts.add(settled);
    unawaited(settled.whenComplete(() => _previewStarts.remove(settled)));
    return result;
  }

  void _checkPreviewIntent(int intent) {
    checkOpen();
    if (intent != _previewIntent || _previewCleanupUnknown) {
      throw StateError(
        'Preview stopped or its cleanup could not be confirmed.',
      );
    }
  }

  Future<Uri> _startPreview(GeneratedProject project, int intent) async {
    final stopping = _previewStopFuture;
    if (stopping != null) await stopping;
    _checkPreviewIntent(intent);
    if (project.phase != SourceGenerationPhase.ready) {
      throw StateError('A successful build is required.');
    }
    await _checkSourcesWith(project, _previewInspectionReader);
    _checkPreviewIntent(intent);
    final output = path.join(project.directory, 'build', 'web');
    if (!sameFiles(
      project.outputs,
      await _previewInspectionReader.read(output, source: false),
    )) {
      throw StateError('Built output changed. Verify again before previewing.');
    }
    _checkPreviewIntent(intent);
    await _closePreview();
    _checkPreviewIntent(intent);
    final token = List.generate(
      24,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    checkOpen();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed || intent != _previewIntent) {
      await server.close(force: true);
      throw StateError('Generation session closed.');
    }
    _server = server;
    final origin = 'http://127.0.0.1:${server.port}';
    _preview = Uri.parse('$origin/$token/');
    _previewSubscription = server.listen((request) {
      final serving = _servePreviewRequest(
        request,
        project,
        output,
        origin,
        token,
        server,
        intent,
      );
      _previewRequests.add(serving);
      unawaited(serving.whenComplete(() => _previewRequests.remove(serving)));
    });
    return _preview!;
  }

  void _checkServingPreview(HttpServer server, int intent) {
    _checkPreviewIntent(intent);
    if (!identical(_server, server)) throw StateError('Preview stopped.');
  }

  Future<List<int>?> _readPreviewBytes(String filename, String digest) async {
    final reader = _createPreviewReader();
    _previewReaders.add(reader);
    try {
      return await reader.readVerifiedBytes(filename, digest);
    } finally {
      try {
        await reader.dispose();
      } catch (_) {
        _previewCleanupUnknown = true;
        rethrow;
      } finally {
        if (reader.cleanupConfirmed) _previewReaders.remove(reader);
      }
    }
  }

  Future<void> _servePreviewRequest(
    HttpRequest request,
    GeneratedProject project,
    String output,
    String origin,
    String token,
    HttpServer server,
    int intent,
  ) async {
    var admitted = false;
    try {
      _checkServingPreview(server, intent);
      final segments = request.uri.pathSegments;
      if (!['GET', 'HEAD'].contains(request.method) ||
          segments.isEmpty ||
          segments.first != token ||
          (request.headers.value('sec-fetch-site') == 'cross-site' &&
              !(request.headers.value('sec-fetch-mode') == 'navigate' &&
                  request.headers.value('sec-fetch-dest') == 'document')) ||
          (request.headers.value('origin') != null &&
              request.headers.value('origin') != origin)) {
        request.response.statusCode = HttpStatus.forbidden;
        return;
      }
      final relative = segments.skip(1).where((s) => s.isNotEmpty).join('/');
      if (segments.any(
        (s) =>
            s == '..' ||
            s == '.' ||
            s.contains('\\') ||
            s.contains('/') ||
            s.contains('\u0000'),
      )) {
        request.response.statusCode = 403;
        return;
      }
      final fileName = relative.isEmpty ? 'index.html' : relative;
      if (!project.outputs.containsKey(fileName)) {
        request.response.statusCode = 404;
        return;
      }
      // Retain admission through transport cleanup, not just worker exit.
      if (_previewCleanupUnknown || _previewActiveRequests >= 6) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      _previewActiveRequests++;
      admitted = true;
      final file = File(path.join(output, fileName));
      if (!path.isWithin(output, await file.resolveSymbolicLinks())) {
        request.response.statusCode = 403;
        return;
      }
      _checkServingPreview(server, intent);
      if (_previewCleanupUnknown || _previewReaders.length >= 6) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      final bytes = await _readPreviewBytes(
        file.path,
        project.outputs[fileName]!,
      );
      _checkServingPreview(server, intent);
      if (bytes == null) {
        request.response.statusCode = 409;
        return;
      }
      request.response.headers.set('Cache-Control', 'no-store');
      if (project.confined) {
        request.response.headers.set(
          'Content-Security-Policy',
          "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; "
              "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; "
              "font-src 'self' data:; connect-src 'self'; worker-src 'self' blob:; "
              "base-uri 'self'; frame-ancestors 'none'; form-action 'none'",
        );
      }
      request.response.headers.set('X-Content-Type-Options', 'nosniff');
      request.response.headers.contentType = ContentType.parse(switch (path
          .extension(fileName)) {
        '.html' => 'text/html; charset=utf-8',
        '.js' || '.mjs' => 'application/javascript',
        '.json' => 'application/json',
        '.wasm' => 'application/wasm',
        '.css' => 'text/css',
        '.ttf' => 'font/ttf',
        '.woff2' => 'font/woff2',
        '.png' => 'image/png',
        _ => 'application/octet-stream',
      });
      if (request.method == 'GET') {
        if (fileName == 'index.html') {
          request.response.write(
            utf8
                .decode(bytes)
                .replaceFirst('<base href="/">', '<base href="/$token/">'),
          );
        } else {
          request.response.add(bytes);
        }
      }
    } catch (_) {
      // Stop may already have closed this response. Never publish late bytes.
      try {
        request.response.statusCode = 500;
      } catch (_) {}
    } finally {
      try {
        await request.response.close().catchError((Object _) {});
      } finally {
        if (admitted) _previewActiveRequests--;
      }
    }
  }

  @override
  Future<void> openPreview(Uri uri) async {
    final intent = _previewIntent;
    void authorizeLaunch() {
      _checkPreviewIntent(intent);
      if (_server == null || uri != _preview || !Platform.isMacOS) {
        throw StateError('Start a current local preview first.');
      }
    }

    authorizeLaunch();
    await _previewLauncher.open(uri, authorizeLaunch: authorizeLaunch);
  }

  @override
  Future<void> dispose() async {
    _closed = true;
    final cleanup = Future.wait<void>([
      Future<void>.sync(_previewLauncher.dispose),
      Future<void>.sync(_directoryCreation.dispose),
      Future<void>.sync(_receiptFiles.dispose),
      Future<void>.sync(_fingerprintReader.dispose),
      Future<void>.sync(_previewInspectionReader.dispose),
      Future<void>.sync(stopPreview),
    ]);
    _stopCapture();
    try {
      _activeProcess?.kill(ProcessSignal.sigterm);
    } catch (_) {
      // Other owned cleanup must still settle if verification signalling fails.
    }
    await cleanup;
  }

  @override
  Future<void> stopPreview() {
    ++_previewIntent;
    final existing = _previewStopFuture;
    if (existing != null) return existing;
    final stopping = _stopPreviewAndStarts();
    _previewStopFuture = stopping;
    unawaited(
      stopping.then<void>((_) {
        if (identical(_previewStopFuture, stopping)) _previewStopFuture = null;
      }, onError: (Object _, StackTrace _) {}),
    );
    return stopping;
  }

  Future<void> _stopPreviewAndStarts() async {
    final starts = _previewStarts.toList();
    final inspection = starts.isEmpty
        ? Future<void>.value()
        : _previewInspectionReader.cancel();
    final closing = _closePreview();
    await Future.wait([inspection, closing, ...starts]);
  }

  Future<void> _closePreview() {
    final existing = _previewCloseFuture;
    if (existing != null) return existing;
    final closing = _closePreviewResources();
    _previewCloseFuture = closing;
    unawaited(
      closing.then<void>((_) {
        if (identical(_previewCloseFuture, closing)) _previewCloseFuture = null;
      }, onError: (Object _, StackTrace _) {}),
    );
    return closing;
  }

  Future<void> _closePreviewResources() async {
    final server = _server, subscription = _previewSubscription;
    _server = null;
    _preview = null;
    _previewSubscription = null;
    final readers = _previewReaders.toList();
    final requests = _previewRequests.toList();
    await Future.wait<void>([
      if (subscription != null) subscription.cancel(),
      if (server != null) server.close(force: true).then<void>((_) {}),
      ...readers.map((reader) => reader.dispose()),
      ...requests,
    ]);
    if (_previewCleanupUnknown) {
      throw StateError('Preview read cleanup could not be confirmed.');
    }
  }
}
