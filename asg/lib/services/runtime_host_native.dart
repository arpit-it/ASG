// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/local_model_config.dart';
import '../models/runtime_setup.dart';
import '../models/structured_proposal_json.dart';
import '../models/runtime_capabilities.dart';
import 'runtime_host.dart';
import 'managed_runtime_native.dart';
import 'managed_runtime_service.dart';
import 'cpu_checkpoint_inspection_host.dart';
import 'cpu_environment_preparation_host.dart';
import 'cpu_runtime_launch_host.dart';
import '../models/cpu_checkpoint_inspection.dart';
import 'model_download_host.dart';
import 'model_downloader_native.dart';
import '../models/model_download.dart';

RuntimeHost createRuntimeHost() => _host;
final _host = NativeRuntimeHost(persistent: true);

class _ExternalCheckpointMetadata implements Exception {
  const _ExternalCheckpointMetadata();
}

class NativeRuntimeHost
    implements
        RuntimeHost,
        ManagedRuntimeService,
        ModelDownloadHost,
        CpuCheckpointInspectionHost,
        CpuEnvironmentPreparationHost,
        CpuRuntimeLaunchHost {
  NativeRuntimeHost({
    this.port = 8765,
    this.persistent = false,
    this.supportDirectory,
    this.loadAsset,
    this.discoveryTimeout = const Duration(seconds: 10),
  });
  final bool persistent;
  late final _managed = ManagedRuntimeNative(
    port,
    _support,
    _log,
    () => _stopRequests.add(null),
  );
  final _stopRequests = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get stopRequests => _stopRequests.stream;

  @override
  Future<bool> observePeer() async {
    if (!persistent || !supported || _process != null) return false;
    return _managed.observePeer();
  }

  @override
  Future<void> restoreOwnership() async {
    if (persistent && supported && _process == null) {
      await _managed.restoreOwnership();
    }
  }

  final Duration discoveryTimeout;
  final int port;
  final Future<Directory> Function()? supportDirectory;
  final Future<String> Function(String)? loadAsset;
  final _downloader = NativeModelDownloader();
  @override
  ModelDownloadProgress get downloadProgress => _downloader.progress;
  @override
  Stream<ModelDownloadProgress> get downloadEvents => _downloader.events;
  @override
  Future<void> pauseDownload() => _downloader.interrupt(pause: true);
  @override
  Future<void> stopDownload() => _downloader.interrupt(pause: false);
  @override
  Future<String> resumeDownload(RuntimeSetup setup) =>
      _download(setup, resume: true);
  final _events = StreamController<String>.broadcast();
  Process? _process;
  bool _loading = false, _working = false;
  @override
  bool get supported => Platform.isMacOS;
  @override
  bool get ownsProcess => _process != null || _managed.ownsProcess;
  @override
  bool get loading => _loading || _managed.loading;
  @override
  bool get serviceLoading => _managed.loading;
  @override
  Object? get serviceIdentity => _managed.identity;
  @override
  bool get working => _working;
  @override
  Stream<String> get events => _events.stream;
  void _check() {
    if (!supported) {
      throw UnsupportedError('Managed inference currently requires macOS.');
    }
  }

  @override
  Future<String?> chooseDirectory() async {
    _check();
    return getDirectoryPath();
  }

  @override
  Future<String?> choosePython() async {
    _check();
    return (await openFile())?.path;
  }

  Future<Directory> _support() async {
    final createDirectory = supportDirectory;
    if (createDirectory != null) return createDirectory();
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/runtime').create(recursive: true);
  }

  Future<String> _script(String name) async {
    final root = await _support();
    final file = File('${root.path}/$name');
    Future<void> checkTarget() async {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw const FileSystemException(
          'Runtime helper target is not a regular file.',
        );
      }
    }

    await checkTarget();
    final content =
        await (loadAsset?.call(name) ?? rootBundle.loadString('tools/$name'));
    await checkTarget();
    final staging = await root.createTemp('helper-stage-');
    final staged = File('${staging.path}/helper.py');
    try {
      await staged.writeAsString(content, flush: true);
      // Replace the directory entry, never write through an existing linked inode.
      await checkTarget();
      await staged.rename(file.path);
    } finally {
      if (await staged.exists()) await staged.delete();
      await staging.delete();
    }
    return file.path;
  }

  void _log(String value) {
    _events.add(value.length > 600 ? value.substring(0, 600) : value);
  }

  void _observe(Process process) {
    for (final stream in [process.stdout, process.stderr]) {
      var reported = false;
      // Child output is untrusted and may contain prompts, credentials or paths.
      // Consume bytes without decoding or forwarding them, with one activity
      // notice per stream so verbose processes cannot flood the setup log.
      stream.listen((bytes) {
        if (bytes.isEmpty || reported) return;
        reported = true;
        _log(
          'Runtime process output received. Raw output is hidden for privacy.',
        );
      }, onError: (_) => _log('Runtime output could not be read.'));
    }
  }

  Future<void> _run(
    String executable,
    List<String> arguments, {
    Duration timeout = const Duration(minutes: 3),
    Map<String, String>? environment,
  }) async {
    final process = await Process.start(
      executable,
      arguments,
      environment: environment,
      runInShell: false,
    );
    _observe(process);
    final code = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        throw TimeoutException(
          'Operation timed out; partial files were retained.',
        );
      },
    );
    if (code != 0) {
      throw StateError('Operation failed (exit $code). Check the setup log.');
    }
  }

  Future<T> _job<T>(Future<T> Function() action) async {
    _check();
    if (_working) {
      throw StateError('A runtime operation is already in progress.');
    }
    _working = true;
    try {
      return await action();
    } finally {
      _working = false;
    }
  }

  Future<Map<String, dynamic>> _checkpointMetadata(File file, int limit) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, limit + 1)) {
      buffer.add(chunk);
    }
    if (buffer.length > limit) {
      throw const FormatException('Checkpoint metadata too large.');
    }
    final value = decodeUniqueJsonBytes(
      buffer.takeBytes(),
      allowLeadingBom: false,
    );
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Invalid checkpoint metadata.');
    }
    return value;
  }

  // Tokenizers can be large. Only read enough to recognize a Git LFS
  // pointer, after the caller has verified containment within the checkpoint.
  Future<bool> _missingTokenizerData(File file) async {
    const pointer = 'version https://git-lfs.github.com/spec/v1';
    final header = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, pointer.length)) {
      header.add(chunk);
    }
    return header.isEmpty ||
        String.fromCharCodes(header.takeBytes()) == pointer;
  }

  MlxCheckpointIssue? _mlxIssue(
    Map<String, dynamic> config,
    String folder,
    bool hasMlxWeights,
  ) {
    if (config['model_file'] != null) return MlxCheckpointIssue.customModelFile;
    // The loader expands the entire resolved path as a glob.
    if (folder.contains('*') || folder.contains('?') || folder.contains('[')) {
      return MlxCheckpointIssue.wildcardFolder;
    }
    return hasMlxWeights ? null : MlxCheckpointIssue.missingWeights;
  }

  @override
  Future<List<ModelCandidate>> scan(String path) => _job(() async {
    // A rescan must inspect the selected directory, even if its name ends
    // in whitespace and a trimmed sibling exists.
    final root = Directory(path);
    if (path.trim().isEmpty || !await root.exists()) {
      throw const FormatException(
        'Select an existing model folder or repository.',
      );
    }
    final canonical = await root.resolveSymbolicLinks();
    final directories = <String>[canonical];
    // Bounded scanning finds models in a repository or model collection.
    var frontier = <String>[canonical];
    for (var depth = 0; depth < 3 && directories.length < 200; depth++) {
      final next = <String>[];
      for (final parent in frontier) {
        await for (final entry in Directory(parent).list(followLinks: false)) {
          if (entry is Directory &&
              !entry.path.split(Platform.pathSeparator).last.startsWith('.')) {
            directories.add(entry.path);
            next.add(entry.path);
            if (directories.length >= 200) break;
          }
        }
        if (directories.length >= 200) break;
      }
      frontier = next;
    }
    final result = <ModelCandidate>[];
    for (final folder in directories) {
      final config = File('$folder/config.json');
      if (!await config.exists()) continue;
      final name = folder.split(Platform.pathSeparator).last;
      if (!LocalModelConfig.isValidModelId(name)) {
        result.add(
          ModelCandidate(
            path: folder,
            name: 'Invalid checkpoint name',
            supported: false,
            detail: 'The folder name cannot be used as a model ID. Rename the folder and scan again.',
          ),
        );
        continue;
      }
      try {
        // Metadata follows the same checkpoint boundary as weights/tokenizers.
        // Check before reading: even valid external JSON is not this checkpoint.
        if (!(await config.resolveSymbolicLinks()).startsWith('$folder/')) {
          throw const _ExternalCheckpointMetadata();
        }
        final data = await _checkpointMetadata(config, 1024 * 1024);
        // Match declared_context_limit in qwen_backends.py. A missing text
        // limit stays unknown even when the outer model declares one.
        final text = data.containsKey('text_config')
            ? data['text_config']
            : data;
        if (text is! Map<String, dynamic>) {
          throw const FormatException('Invalid text configuration.');
        }
        if (text.containsKey('max_position_embeddings')) {
          final limit = text['max_position_embeddings'];
          if (limit is! int || limit < 1) {
            throw const FormatException('Invalid declared context limit.');
          }
        }
        // Torch requires unquantized weights in both the model and text tower.
        final quantized =
            data['quantization'] != null ||
            data['quantization_config'] != null ||
            text['quantization'] != null ||
            text['quantization_config'] != null;
        final architecture = data['architectures'];
        final known =
            architecture is List &&
            architecture.length == 1 &&
            architecture.single == 'Qwen3_5ForConditionalGeneration';
        String? problem;
        if (!known) {
          problem = 'Unsupported architecture. Choose a checkpoint whose config.json lists only Qwen3_5ForConditionalGeneration under architectures.';
        }
        final indexPath = '$folder/model.safetensors.index.json';
        final files = <String>{};
        // A broken index cannot fall back to standalone weights.
        final entry = await FileSystemEntity.type(
          indexPath,
          followLinks: false,
        );
        if (entry != FileSystemEntityType.notFound) {
          final resolved = await File(indexPath).resolveSymbolicLinks();
          if (!resolved.startsWith('$folder/')) {
            throw const _ExternalCheckpointMetadata();
          }
          if (await FileSystemEntity.type(resolved, followLinks: false) !=
              FileSystemEntityType.file) {
            throw const FormatException('Expected a regular weight index.');
          }
          final index = await _checkpointMetadata(
            File(resolved),
            8 * 1024 * 1024,
          );
          final weights = index['weight_map'];
          if (weights is! Map<String, dynamic> ||
              weights.keys.any(isBlankTensorName)) {
            throw const FormatException('Invalid weight index mapping.');
          }
          for (final name in weights.values) {
            // Native paths can truncate at NUL or replace a lone surrogate
            // with U+FFFD. Runes combine valid UTF-16 pairs before this check.
            if (name is! String ||
                name.runes.any(
                  (rune) => rune == 0 || (rune >= 0xd800 && rune <= 0xdfff),
                )) {
              throw const FormatException('Invalid weight index path.');
            }
            files.add(name);
          }
          if (files.isEmpty) problem = 'Weight index contains no shards.';
        }
        // A loader can see standalone weights even beside an index. Include
        // dangling links so they fail the same checks as indexed shards.
        const standalone = 'model.safetensors';
        if (entry == FileSystemEntityType.notFound ||
            await FileSystemEntity.type(
                  '$folder/$standalone',
                  followLinks: false,
                ) !=
                FileSystemEntityType.notFound) {
          files.add(standalone);
        }
        // MLX reads every top-level model*.safetensors, even beside an
        // index. Include links and non-files so invalid matches fail closed.
        // Bound this additional listing like the catalog file inventory.
        var entries = 0;
        var hasMlxWeights = false;
        await for (final item in Directory(folder).list(followLinks: false)) {
          if (++entries > 2000) {
            problem = 'Too many checkpoint folder entries to verify weights. Select a model folder with at most 2000 entries.';
            break;
          }
          final name = item.path.split(Platform.pathSeparator).last;
          if (name.startsWith('model') && name.endsWith('.safetensors')) {
            hasMlxWeights = true;
            files.add(name);
          }
        }
        if (files.any((name) => !name.endsWith('.safetensors'))) {
          throw const FormatException(
            'Weight index must reference Safetensors shards.',
          );
        }
        final metadataPaths = <String>{};
        for (final name in [
          'config.json',
          'model.safetensors.index.json',
          'tokenizer.json',
          'tokenizer_config.json',
        ]) {
          final metadata = File('$folder/$name');
          if (await metadata.exists()) {
            final resolved = await metadata.resolveSymbolicLinks();
            if (!resolved.startsWith('$folder/')) {
              throw const _ExternalCheckpointMetadata();
            }
            metadataPaths.add(resolved);
          }
        }
        final weightPaths = <String>{};
        var weightBytes = 0;
        for (final name in [
          ...files,
          'tokenizer.json',
          'tokenizer_config.json',
        ]) {
          if (name.startsWith('/') ||
              name.replaceAll('\\', '/').split('/').contains('..')) {
            throw const FormatException('Unsafe model file path.');
          }
          final file = File('$folder/$name');
          if (!await file.exists()) {
            problem = 'Required checkpoint files are missing. Download the complete model, not just its config.';
            break;
          }
          final resolved = await file.resolveSymbolicLinks();
          if (!resolved.startsWith('$folder/')) {
            problem = 'Linked model files outside the checkpoint folder are not supported. Select a self-contained downloaded checkpoint.';
            break;
          }
          if (!files.contains(name)) {
            if (await FileSystemEntity.type(resolved, followLinks: false) !=
                    FileSystemEntityType.file ||
                await _missingTokenizerData(File(resolved))) {
              problem = 'A tokenizer file is missing, empty or a Git LFS pointer. Download the complete tokenizer files and scan again.';
              break;
            }
            continue;
          }
          if (await FileSystemEntity.type(resolved, followLinks: false) !=
              FileSystemEntityType.file) {
            throw const FormatException('Expected a regular weight file.');
          }
          // Hard links have different paths but identify the same file.
          for (final metadata in metadataPaths) {
            if (await FileSystemEntity.identical(resolved, metadata)) {
              throw const FormatException(
                'Weight shard aliases checkpoint metadata.',
              );
            }
          }
          final length = await file.length();
          if (length < 512) {
            problem = 'Weights are empty or Git LFS pointers. Download actual model weights.';
            break;
          }
          if (weightPaths.add(resolved)) {
            weightBytes += length;
          }
        }
        final mlxIssue = _mlxIssue(data, folder, hasMlxWeights);
        result.add(
          ModelCandidate(
            path: folder,
            name: name,
            supported: problem == null && known,
            mlxIssue: mlxIssue,
            weightBytes: problem == null && known ? weightBytes : null,
            quantized: quantized,
            detail:
                problem ?? mlxIssue?.guidance ?? 'Local Safetensors checkpoint',
          ),
        );
      } catch (error) {
        result.add(
          ModelCandidate(
            path: folder,
            name: name,
            supported: false,
            detail: error is _ExternalCheckpointMetadata
                ? 'Linked model metadata outside the checkpoint folder is not supported. Select a self-contained downloaded checkpoint.'
                : 'Model metadata could not be validated. Check config.json and the weight index, then select a complete compatible checkpoint.',
          ),
        );
      }
    }
    if (result.isEmpty) {
      throw const FormatException(
        'No checkpoint config.json found. For MLX, select a checkpoint folder containing config.json, Safetensors weights and tokenizer files. A standalone weight file or GGUF file is insufficient.',
      );
    }
    return result;
  });
  @override
  Future<RuntimeCapabilities> discover(String python) => _job(() async {
    if (python.trim().isEmpty) {
      throw const FormatException('Choose a Python interpreter.');
    }
    await _script('qwen_backends.py');
    final script = await _script('qwen_server.py');
    final report = await _inspectionReport(
      RuntimeSetup.pythonExecutable(python),
      ['-B', script, '--capabilities', '--probe-devices'],
    );
    return RuntimeCapabilities.fromJson(report);
  });

  @override
  Future<CpuCheckpointInspection> inspectCpuCheckpoint(
    String python,
    String modelPath, {
    required bool experimentalCpu,
    int? maxWeightBytes,
  }) => _job(() async {
    if (!experimentalCpu) {
      throw const FormatException(
        'Explicit experimental CPU consent is required.',
      );
    }
    if (python.trim().isEmpty ||
        modelPath.trim().isEmpty ||
        (maxWeightBytes != null &&
            (maxWeightBytes < 1 || maxWeightBytes > 9007199254740991))) {
      throw const FormatException(
        'Choose Python, a checkpoint and a positive exact disk-byte ceiling.',
      );
    }
    try {
      await _script('qwen_backends.py');
      final script = await _script('qwen_server.py');
      final report = CpuCheckpointInspection.fromJson(
        await _inspectionReport(RuntimeSetup.pythonExecutable(python), [
          '-B',
          script,
          '--inspect-cpu-checkpoint',
          '--backend',
          'cpu',
          '--experimental-cpu',
          '--model',
          modelPath,
          if (maxWeightBytes != null) ...[
            '--cpu-max-weight-bytes',
            '$maxWeightBytes',
          ],
        ]),
      );
      if (maxWeightBytes != null && report.weightBytes > maxWeightBytes) {
        throw const FormatException(
          'CPU checkpoint exceeds the disk-byte ceiling.',
        );
      }
      return report;
    } catch (_) {
      // Never expose subprocess, filesystem or untrusted JSON diagnostics.
      throw StateError(
        'CPU checkpoint inspection failed. Check the Python environment, complete unquantized checkpoint and disk-byte ceiling, then retry. No model was loaded.',
      );
    }
  });

  @override
  Future<void> prepareCpuEnvironment(
    String python, {
    required bool experimentalCpu,
  }) => _job(() async {
    if (!experimentalCpu || python.trim().isEmpty) {
      throw const FormatException(
        'Choose Python and explicitly consent to experimental CPU preparation.',
      );
    }
    try {
      final script = await _script('qwen_backends.py');
      final output = await _inspectionOutput(
        RuntimeSetup.pythonExecutable(python),
        ['-B', script, '--prepare', 'cpu', '--experimental-cpu'],
      );
      if (output.trim() !=
          'cpu runtime dependencies checked; model loading and memory adequacy remain unverified.') {
        throw const FormatException('Invalid CPU preparation report.');
      }
    } catch (_) {
      throw StateError(
        'CPU environment check failed. Check installed Torch, Transformers and safetensors in the selected Python environment, then retry. Model loading and memory adequacy remain unverified.',
      );
    }
  });

  Future<Object?> _inspectionReport(
    String python,
    List<String> arguments,
  ) async {
    final raw = await _inspectionOutput(python, arguments);
    final report = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    return report;
  }

  Future<String> _inspectionOutput(
    String python,
    List<String> arguments,
  ) async {
    final process = await Process.start(python, arguments, runInShell: false);
    var exited = false;
    final exit = process.exitCode.then((code) {
      exited = true;
      return code;
    });
    final bytes = <int>[];
    var overflow = false;
    var outputFailed = false;
    final outputDone = Completer<void>();
    final errorsDone = Completer<void>();
    final output = process.stdout.listen(
      (chunk) {
        if (bytes.length + chunk.length > 65536) {
          overflow = true;
          process.kill(ProcessSignal.sigkill);
        } else if (!overflow) {
          bytes.addAll(chunk);
        }
      },
      onDone: () {
        if (!outputDone.isCompleted) outputDone.complete();
      },
      onError: (_) {
        outputFailed = true;
        process.kill(ProcessSignal.sigkill);
        if (!outputDone.isCompleted) outputDone.complete();
      },
    );
    // Consume without retaining stderr, which can contain private environment data.
    final errors = process.stderr.listen(
      (_) {},
      onDone: () {
        if (!errorsDone.isCompleted) errorsDone.complete();
      },
      onError: (_) {
        outputFailed = true;
        if (!errorsDone.isCompleted) errorsDone.complete();
      },
    );
    try {
      final result = await Future.wait<Object?>([
        exit,
        outputDone.future,
        errorsDone.future,
      ]).timeout(discoveryTimeout);
      final code = result.first;
      if (code != 0 || overflow || outputFailed) {
        throw StateError(
          'Capability discovery failed. Check the Python environment and retry.',
        );
      }
      return utf8.decode(bytes);
    } finally {
      try {
        if (!exited) {
          process.kill(ProcessSignal.sigkill);
          await exit.timeout(const Duration(seconds: 2));
        }
      } finally {
        await output.cancel();
        await errors.cancel();
      }
    }
  }

  @override
  Future<void> prepare(
    String python, {
    RuntimeBackend backend = RuntimeBackend.auto,
  }) => _job(() async {
    if (python.trim().isEmpty) {
      throw const FormatException('Choose a Python interpreter.');
    }
    final support = await _support();
    final script = await _script('qwen_backends.py');
    await _run(python, [
      script,
      '--prepare',
      backend.argument,
      '--helper-target',
      '${support.path}/.runtime-deps',
    ]);
    _log('Runtime environment checked. Existing packages were not replaced.');
  });
  @override
  Future<String> download(RuntimeSetup setup) => _download(setup);

  Future<String> _download(RuntimeSetup setup, {bool resume = false}) => _job(
    () async {
      final repo = ModelRepository.parse(setup.repository);
      Future<Directory> prepareDestination() async {
        if (setup.downloadParent.trim().isEmpty ||
            !await Directory(setup.downloadParent).exists()) {
          throw const InvalidDownloadParent();
        }
        setup.validateDownloadRevision();
        final parent = await Directory(setup.downloadParent)
            .resolveSymbolicLinks();
        final destination = Directory('$parent/${repo.name}');
        if (!resume &&
            await FileSystemEntity.type(destination.path, followLinks: false) !=
                FileSystemEntityType.notFound) {
          throw const DownloadDestinationExists();
        }
        return destination;
      }

      late Directory destination;
      if (repo.huggingFace) {
        await _downloader.run(
          setup.python,
          '',
          repo.location,
          setup.revision,
          '',
          resume: resume,
          prepare: () async {
            destination = await prepareDestination();
            final script = await _script('download_model.py');
            return (script: script, destination: destination.path);
          },
        );
      } else {
        // Git does not emit artifact progress, even if preparation fails.
        _downloader.clearInactiveProgress();
        destination = await prepareDestination();
        if (resume) {
          throw const FormatException(
            'Resume is available for Hugging Face artifact downloads only.',
          );
        }
        await _run(
          'git',
          [
            '-c',
            'core.hooksPath=/dev/null',
            'clone',
            '--depth',
            '1',
            '--branch',
            setup.revision,
            '--',
            repo.location,
            destination.path,
          ],
          timeout: const Duration(hours: 6),
          environment: {
            'GIT_TERMINAL_PROMPT': '0',
            'GIT_CONFIG_GLOBAL': '/dev/null',
            'GIT_CONFIG_SYSTEM': '/dev/null',
          },
        );
        _log(
          'Git clone finished. LFS pointers will be rejected during validation; use the Hugging Face URL for LFS-hosted models.',
        );
      }
      _log('Download finished. Validating local checkpoint next.');
      return destination.path;
    },
  );
  @override
  Future<void> startCpuRuntime(
    RuntimeSetup setup,
    String modelId, {
    required bool experimentalCpu,
    int threads = 2,
    int? maxWeightBytes,
    Duration loadTimeout = const Duration(seconds: 180),
  }) => _job(() async {
    if (!experimentalCpu ||
        setup.python.trim().isEmpty ||
        setup.modelPath.trim().isEmpty ||
        !LocalModelConfig.isValidModelId(modelId) ||
        threads < 1 ||
        threads > 32 ||
        (maxWeightBytes != null &&
            (maxWeightBytes < 1 || maxWeightBytes > 9007199254740991)) ||
        loadTimeout <= Duration.zero ||
        loadTimeout > const Duration(hours: 1) ||
        port < 1 ||
        port > 65535) {
      throw const FormatException(
        'Explicit experimental CPU consent, Python, checkpoint, model ID and valid CPU limits are required.',
      );
    }
    try {
      await _start(
        setup,
        modelId,
        backend: 'cpu',
        extraArguments: [
          '--experimental-cpu',
          '--cpu-threads',
          '$threads',
          '--cpu-load-timeout-seconds',
          '${loadTimeout.inMicroseconds / Duration.microsecondsPerSecond}',
          if (maxWeightBytes != null) ...[
            '--cpu-max-weight-bytes',
            '$maxWeightBytes',
          ],
        ],
      );
    } catch (_) {
      throw StateError(
        'Experimental CPU launch failed. Check the selected environment, checkpoint, limits and managed port. Stop an owned runtime before retrying. Real-host inference remains unverified.',
      );
    }
  });

  @override
  Future<void> start(RuntimeSetup setup, String modelId) =>
      _job(() => _start(setup, modelId, backend: setup.backend.argument));

  Future<void> _start(
    RuntimeSetup setup,
    String modelId, {
    required String backend,
    List<String> extraArguments = const [],
  }) async {
    if (ownsProcess) {
      throw StateError(
        'Stop the runtime started by this app before starting another.',
      );
    }
    if (!LocalModelConfig.isValidModelId(modelId)) {
      throw const FormatException('Choose a valid model ID before launch.');
    }
    // Reserve/check the fixed managed port before loading any large weights.
    final managed = persistent && backend != 'cpu';
    try {
      final socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await socket.close();
    } on SocketException {
      // The other window can Stop before the next recovery poll. Preserve
      // that notice without treating an occupied port as a successful start.
      if (managed) await observePeer();
      rethrow;
    }
    // The inference bridge imports this sibling module after asset extraction.
    await _script('qwen_backends.py');
    final script = await _script('qwen_server.py');
    final arguments = [
      '-B',
      script,
      '--backend',
      backend,
      ...extraArguments,
      '--model',
      setup.modelPath,
      '--port',
      '$port',
      // Keep IDs such as --help literal when argparse reads the launch options.
      '--model-id=$modelId',
    ];
    if (managed) {
      await _managed.start(setup.python, arguments);
      return;
    }
    final process = await Process.start(setup.python, [
      ...arguments,
      '--parent-pid',
      '$pid',
    ], runInShell: false);
    _process = process;
    _loading = true;
    _observe(process);
    unawaited(
      process.exitCode.then((code) {
        if (identical(_process, process)) {
          _process = null;
          _loading = false;
          _log('Runtime exited ($code).');
        }
      }),
    );
    _log('Runtime process started. Waiting for model readiness…');
  }

  void markReady() {
    _loading = false;
  }

  @override
  Future<void> stop() async {
    _check();
    if (_managed.ownsProcess) {
      await _managed.stop();
      return;
    }
    final process = _process;
    if (process == null) {
      throw StateError(
        'This app does not own the running runtime. Stop externally started runtimes in their terminal.',
      );
    }
    process.kill(ProcessSignal.sigterm);
    await process.exitCode.timeout(
      const Duration(seconds: 8),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return process.exitCode;
      },
    );
    _process = null;
    _loading = false;
    _stopRequests.add(null);
    _log('Managed runtime stopped.');
  }
}
