// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../models/local_model_config.dart';
import '../models/cpu_checkpoint_inspection.dart';
import '../models/model_download.dart';
import '../services/model_download_host.dart';
import '../models/model_catalog.dart';
import '../models/runtime_setup.dart';
import '../models/runtime_capabilities.dart';
import '../services/model_hardware.dart';
import '../services/model_provider.dart';
import '../services/model_settings_store.dart';
import '../services/record_storage.dart';
import '../services/runtime_setup_store.dart';
import '../services/runtime_connection.dart';
import '../services/runtime_host.dart';
import '../services/cpu_checkpoint_inspection_host.dart';
import '../services/cpu_environment_preparation_host.dart';
import '../services/cpu_runtime_launch_host.dart';
import 'base_controller.dart';
import 'runtime_recovery_controller.dart';
import 'model_settings_controller.dart';

// All setup screens that use the same host control one managed process.
class _RuntimeLifecycle {
  Object attempt = Object();
  RuntimeSetupController? starting;
  bool stopRequested = false;
  int stopGeneration = 0;
  int pendingStops = 0;
}

// Kept in memory only. Separate setup screens may share a download host.
typedef _DownloadedFolder = ({
  String path,
  Object transfer,
  int draft,
  int stop,
});

class RuntimeSetupController extends BaseController {
  RuntimeSetupController({
    required this.store,
    required this.modelStore,
    required this.host,
    RuntimeConnection? connection,
    ProviderFactory? createProvider,
    Future<ModelHardware> Function()? inspectMemory,
  }) : inspectMemory = inspectMemory ?? probeModelHardware,
       connection = connection ?? RuntimeConnection(),
       _probe = ModelSettingsController(
         modelStore,
         createProvider: createProvider,
       ) {
    _probe.addListener(_probeChanged);
  }
  final RuntimeSetupStore store;
  final ModelSettingsStore modelStore;
  final RuntimeHost host;
  final Future<ModelHardware> Function() inspectMemory;
  final RuntimeConnection connection;
  RuntimeSetup _setup = const RuntimeSetup();
  RuntimeSetup get setup => _setup;
  LocalModelConfig _connectionConfig = const LocalModelConfig();
  LocalModelConfig get connectionConfig => _connectionConfig;
  List<ModelCandidate> _candidates = [];
  List<ModelCandidate> get candidates => List.unmodifiable(_candidates);
  ModelCandidate? _selected;
  ModelCandidate? get selected => _selected;
  final List<String> _logs = [];
  List<String> get logs => List.unmodifiable(_logs);
  RuntimeHealth _health = const RuntimeHealth(
    ready: false,
    detail: 'Checking runtime…',
  );
  RuntimeHealth get health => _health;
  bool _busy = false, _settingsLoadFailed = false;
  Object? _healthCheck;
  int? _confirmingConnection;
  bool _cpuLaunching = false;
  bool get cpuLaunching => _cpuLaunching;
  bool get canLaunchCpuRuntime =>
      host.supported && host is CpuRuntimeLaunchHost;

  bool get busy => _busy || host.working;
  RuntimeRecoveryController? get recovery {
    final value = RuntimeRecoveryController.instance;
    return identical(value?.host, host) ? value : null;
  }

  bool get managedLoading =>
      recovery?.service.serviceLoading == true || recovery?.loading == true;
  ({String message, bool draftOnly})? _problem;
  String? get error => _problem?.message;
  set _error(String? message) {
    _problem = message == null ? null : (message: message, draftOnly: false);
  }

  String _runtimeStatus = 'Choose local model files or download a repository.';
  String? _probeStatus;
  String get _status => _probeStatus ?? _runtimeStatus;
  set _status(String value) {
    // A newer setup action owns the message even if the draft changes later.
    _probeStatus = null;
    _runtimeStatus = value;
  }

  String get status => _status;
  ModelDownloadHost? get _transfer =>
      host is ModelDownloadHost ? host as ModelDownloadHost : null;
  ModelDownloadProgress get downloadProgress =>
      _transfer?.downloadProgress ?? const ModelDownloadProgress();
  bool get transferControls => _transfer != null;
  StreamSubscription<ModelDownloadProgress>? _downloadSubscription;
  // A newer control or a setup action boundary retires pending control results.
  int _controlGeneration = 0;

  // Setup screens share a host. Bind controls to its attempt, independent of
  // progress updates and retries of a failed control on the same transfer.
  static final _transferAttempts = Expando<Object>();

  Future<void> Function() get pauseDownload =>
      _transferControl((transfer) => transfer.pauseDownload());

  Future<void> Function() get stopDownload =>
      _transferControl((transfer) => transfer.stopDownload());

  Future<void> Function() _transferControl(
    Future<void> Function(ModelDownloadHost) action,
  ) {
    final attempt = _transferAttempts[host];
    bool stale() => isDisposed || attempt != _transferAttempts[host];
    return () async {
      if (stale()) return;
      final transfer = _transfer;
      if (transfer == null || !transfer.downloadProgress.canInterrupt) return;
      final generation = ++_controlGeneration;
      try {
        await action(transfer);
        if (stale() || generation != _controlGeneration) return;
        _error = null;
      } catch (_) {
        if (stale() || generation != _controlGeneration) return;
        _error = 'Model download control failed. Check the transfer status before retrying.';
      }
      update();
    };
  }

  Timer? _timer;
  StreamSubscription<String>? _subscription;
  final ModelSettingsController _probe;
  bool get testing => _probe.testing;
  static const requestLimits = ModelSettingsController.requestLimits;

  void _probeChanged() {
    if (isDisposed) return;
    _probeStatus = _probe.status;
    update();
  }

  // Only refusals before a save depend solely on the submitted draft.
  void _refuseConnectionDraft(String message) {
    _status = 'Project chat connection unchanged.';
    _problem = (message: message, draftOnly: true);
  }

  void connectionDraftChanged() {
    if (isDisposed || busy) return;
    if (_problem?.draftOnly == true) {
      _error = null;
      _status = ModelSettingsController.draftChangedGuidance;
      update();
    } else if (_probeStatus != null) {
      _probe.connectionDraftChanged();
    }
  }

  void Function() get stopTest => _probe.stopTest;
  void initialize() {
    if (isDisposed) return;
    try {
      _setup = store.load();
      _connectionConfig = modelStore.load();
    } catch (_) {
      _settingsLoadFailed = true;
      _error = 'Saved runtime settings could not be loaded. Records have not been overwritten. Restore valid settings before continuing.';
    }
    _downloadSubscription = _transfer?.downloadEvents.listen((_) => update());
    _subscription = host.events.listen((line) {
      _logs.add(line);
      if (_logs.length > 60) _logs.removeAt(0);
      update();
    });
    unawaited(refresh());
    if (!_settingsLoadFailed &&
        recovery != null &&
        _setup.modelPath.isNotEmpty) {
      unawaited(_restoreSelection());
    }
    _timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(refresh()),
    );
  }

  Future<void> _restoreSelection() async {
    final path = _setup.modelPath;
    final epoch = _folderEpoch;
    final generation = _controlGeneration;
    if (busy || recovery?.launching == true) return;
    _scanningFolder = true;
    try {
      final found = await host.scan(path);
      if (isDisposed ||
          generation != _controlGeneration ||
          epoch != _folderEpoch ||
          busy ||
          _selected != null) {
        return;
      }
      final exact = found.where((item) => item.path == path);
      if (exact.length == 1 &&
          exact.single.supported &&
          LocalModelConfig.isValidModelId(exact.single.name)) {
        _candidates = [exact.single];
        _selected = exact.single;
        update();
      }
    } catch (_) {
      // Keep the saved draft intact. An explicit scan offers diagnostics.
    } finally {
      if (generation == _controlGeneration) _scanningFolder = false;
    }
  }

  static final _lifecycles = Expando<_RuntimeLifecycle>();
  late final _runtime = _lifecycles[host] ??= _RuntimeLifecycle();
  int get _stopGeneration => _runtime.stopGeneration;
  int get _pendingStops => _runtime.pendingStops;

  /// Observe a known runtime identity without assigning repository provenance.
  /// Download source fields describe the next launch and may have changed.
  Future<RunningCatalogModel?> inspectRunningCatalogModel() async {
    if (_pendingStops != 0) return null;
    final generation = _stopGeneration;
    final setup = _setup;
    final config = _connectionConfig;
    if (isDisposed || busy || _settingsLoadFailed) return null;
    final endpoint = config.endpoint;
    if (!['localhost', '127.0.0.1', '::1'].contains(endpoint.host)) return null;
    final current = recovery?.captureConnectionGuard(config);
    final result = await connection.check(config);
    if (isDisposed ||
        busy ||
        generation != _stopGeneration ||
        current?.call() == false ||
        !identical(setup, _setup) ||
        !identical(config, _connectionConfig) ||
        !result.ready ||
        !result.idle ||
        result.loadedDevice != LoadedRuntimeDevice.mlxMetal ||
        setup.modelPath.isEmpty ||
        result.modelPath != setup.modelPath ||
        result.model != config.model) {
      return null;
    }
    return RunningCatalogModel(config.model);
  }

  Future<void> refresh() async {
    // A periodic health response alone cannot confirm a just-saved model.
    // A newer Stop can still refresh its own result.
    if (isDisposed ||
        managedLoading ||
        _confirmingConnection == _stopGeneration) {
      return;
    }
    // A different setup screen may have stopped or replaced this runtime.
    final check = _runtime.attempt;
    if (identical(check, _healthCheck)) return;
    _healthCheck = check;
    final checkedConfig = _connectionConfig;
    try {
      final current = recovery?.captureConnectionGuard(checkedConfig);
      final result = await connection.check(checkedConfig);
      // A newly connected or started runtime owns its verified health. A late
      // poll of the previous connection must not replace that result.
      if (!isDisposed &&
          identical(check, _runtime.attempt) &&
          identical(checkedConfig, _connectionConfig)) {
        _health = current?.call() == false
            ? const RuntimeHealth(
                ready: false,
                detail: 'Runtime changed. Refresh to check status.',
              )
            : result;
      }
    } finally {
      if (identical(check, _healthCheck)) _healthCheck = null;
      update();
    }
  }

  Future<void> _action(Future<void> Function() operation) async {
    if (busy || isDisposed) return;
    // A pending picker must not change inputs or errors after a newer action.
    _invalidatePickers();
    _controlGeneration++;
    _failedScan = null;
    _busy = true;
    _error = null;
    update();
    try {
      if (isDisposed) return;
      await operation();
    } catch (e) {
      if (isDisposed) return;
      _error = '$e';
    } finally {
      if (identical(_runtime.starting, this)) {
        _runtime.starting = null;
        recovery?.manualLaunch(false);
      }
      _controlGeneration++;
      _busy = false;
      update();
    }
  }

  void _invalidatePickers() {
    _directoryRequest++;
    _pythonRequest++;
  }

  // A field edit or source switch supersedes an outstanding folder choice.
  void invalidateDirectoryPicker() => _directoryRequest++;
  void pythonEdited() => _pythonRequest++;

  int _directoryRequest = 0;

  Future<String?> chooseDirectory() async {
    if (isDisposed || busy || _pendingStops != 0) return null;
    final request = ++_directoryRequest;
    invalidateDownloadRetry();
    if (isDisposed || request != _directoryRequest) return null;
    try {
      final path = await host.chooseDirectory();
      if (path == null) return null;
      if (isDisposed || request != _directoryRequest) return null;
      _error = null;
      update();
      return path;
    } catch (_) {
      if (isDisposed || request != _directoryRequest) return null;
      _error = 'The model folder picker could not be opened. Try again and check that file selection is available on this device.';
      update();
      return null;
    }
  }

  int _pythonRequest = 0;

  Future<String?> choosePython() async {
    if (isDisposed || busy || _pendingStops != 0) return null;
    final request = ++_pythonRequest;
    invalidateDownloadRetry();
    if (isDisposed || request != _pythonRequest) return null;
    try {
      final path = await host.choosePython();
      if (path == null) return null;
      if (isDisposed || request != _pythonRequest) return null;
      _error = null;
      update();
      return path;
    } catch (_) {
      if (isDisposed || request != _pythonRequest) return null;
      _error = 'The Python interpreter picker could not be opened. Try again and check that file selection is available on this device.';
      update();
      return null;
    }
  }

  int _folderEpoch = 0;
  bool _scanningFolder = false;

  Future<List<ModelCandidate>> _scan(String path, {int? folderEpoch}) async {
    try {
      return await host.scan(path);
    } catch (_) {
      if (folderEpoch != null && folderEpoch != _folderEpoch) return const [];
      if (!isDisposed) _status = 'Model folder scan failed.';
      // Filesystem errors may embed private paths and host diagnostics.
      throw StateError(
        'Could not inspect model files. Check the selected folder and read '
        'permissions, then retry the scan.',
      );
    }
  }

  Future<void> inspect(String path) => _action(() async {
    final epoch = _folderEpoch;
    _scanningFolder = true;
    try {
      invalidateCapabilities();
      if (isDisposed || epoch != _folderEpoch) return;
      final found = await _scan(path, folderEpoch: epoch);
      if (isDisposed || epoch != _folderEpoch) return;
      _applyScan(found, downloaded: false);
    } finally {
      _scanningFolder = false;
    }
  });

  void _applyScan(List<ModelCandidate> found, {required bool downloaded}) {
    final byPath = <String, ModelCandidate>{};
    for (final item in found) {
      if (byPath.containsKey(item.path)) {
        byPath[item.path] = ModelCandidate(
          path: item.path,
          name: 'Ambiguous checkpoint',
          supported: false,
          detail: 'Multiple scan results share this path. Check the folder and scan again.',
        );
      } else if (!LocalModelConfig.isValidModelId(item.name)) {
        byPath[item.path] = ModelCandidate(
          path: item.path,
          name: 'Invalid checkpoint name',
          supported: false,
          detail: 'The checkpoint has an invalid model ID. Correct the name and scan again.',
        );
      } else {
        byPath[item.path] = item;
      }
    }
    _candidates = List.unmodifiable(byPath.values);
    _selected = _candidates.where((item) => item.supported).firstOrNull;
    final prefix = downloaded ? 'Download complete. ' : '';
    if (found.isEmpty) {
      _status = '$prefix$_emptyFolder';
    } else if (_selected == null) {
      _status =
          '${prefix}No supported checkpoint found. Review the folder '
          'details below or choose another checkpoint.';
    } else {
      _status = downloaded
          ? 'Download complete. Check compatibility before starting inference.'
          : '${_candidates.length} model folder(s) found. Select a compatible checkpoint.';
    }
  }

  static const _emptyFolder =
      'No model folders found. Choose a folder containing '
      'config.json and the model weights.';
  static const _selectionCleared =
      'Checkpoint selection cleared. Scan again or select another checkpoint.';
  static const _checkpointChanged =
      'Selected checkpoint changed or is no longer valid. Scan and select it again before starting.';

  void modelFolderChanged() {
    if (isDisposed) return;
    invalidateDownloadRetry();
    if (!_scanningFolder && _candidates.isEmpty && _status != _emptyFolder) {
      return;
    }
    _folderEpoch++;
    _candidates = const [];
    _selected = null;
    _status = 'Model folder changed. Scan the new folder before starting.';
    invalidateCapabilities();
  }

  void select(ModelCandidate value) {
    if (!isDisposed &&
        !busy &&
        value.supported &&
        _candidates.any((candidate) => identical(candidate, value))) {
      _failedScan = null;
      _selected = value;
      if (error == _checkpointChanged || error == _downloadScanGuidance) {
        _error = null;
      }
      if (_status == _selectionCleared ||
          _status.startsWith(_downloadScanFailed)) {
        _status = 'Checkpoint selected. Check compatibility before starting inference.';
      }
      // Notify last so a listener can replace or clear this selection.
      invalidateCapabilities();
    }
  }

  ModelHardware? _memory;
  ModelHardware? get memory => _memory;
  RuntimeCapabilities? _capabilities;
  RuntimeCapabilities? get capabilities => _capabilities;
  CpuCheckpointInspection? _cpuCheckpointInspection;
  CpuCheckpointInspection? get cpuCheckpointInspection =>
      _cpuCheckpointInspection;
  bool get canInspectCpuCheckpoint =>
      host.supported && host is CpuCheckpointInspectionHost;
  static const _hostInspection =
      'Inspecting host, dependencies and device availability without loading weights…';
  static const _checkpointInspection =
      'Inspecting experimental CPU checkpoint structure and disk bytes without loading weights…';
  static const _hostInspected =
      'Host, dependency and device inspection complete. Model loading and memory adequacy remain unverified.';
  static const _checkpointInspected =
      'Experimental CPU checkpoint inspected. ${CpuCheckpointInspection.scope}';
  int _discoveryEpoch = 0;

  void invalidateCapabilities() {
    if (_status == _hostInspection ||
        _status == _checkpointInspection ||
        _status == _hostInspected ||
        _status == _checkpointInspected) {
      _status =
          'Inspection discarded. Run the check again for the current inputs.';
    }
    _discoveryEpoch++;
    _capabilities = null;
    _memory = null;
    _cpuCheckpointInspection = null;
    update();
  }

  Future<void> discover(String python) => _action(() async {
    invalidateCapabilities();
    if (isDisposed) return;
    final epoch = _discoveryEpoch;
    _status = _hostInspection;
    update();
    if (isDisposed || epoch != _discoveryEpoch) return;
    try {
      final report = await host.discover(RuntimeSetup.pythonExecutable(python));
      if (isDisposed || epoch != _discoveryEpoch) return;
      // A memory-only failure must not discard useful dependency/device results.
      ModelHardware memory;
      try {
        memory = await inspectMemory();
      } catch (_) {
        memory = const ModelHardware(appleSilicon: false);
      }
      if (isDisposed || epoch != _discoveryEpoch) return;
      _capabilities = report;
      _memory = memory;
      _status = _hostInspected;
    } catch (_) {
      if (isDisposed || epoch != _discoveryEpoch) return;
      _status = 'Capability discovery failed.';
      throw StateError(
        'Could not inspect runtime capabilities. Check the selected Python interpreter and installed packages, then retry. No weights were loaded or settings changed.',
      );
    }
  });

  // A trailing space can distinguish two absolute macOS checkpoint paths.
  static String _cpuCheckpointPath(String path) =>
      path.startsWith('/') ? path : path.trim();

  /// Structural observation. Call invalidateCapabilities when input
  /// context changes; observations never establish compatibility or readiness.
  Future<void> inspectCpuCheckpoint(
    String python,
    String modelPath, {
    required bool experimentalCpu,
    int? maxWeightBytes,
  }) => _action(() async {
    if (!experimentalCpu ||
        python.trim().isEmpty ||
        modelPath.trim().isEmpty ||
        (maxWeightBytes != null &&
            (maxWeightBytes < 1 || maxWeightBytes > 9007199254740991))) {
      throw const FormatException(
        'Explicit experimental CPU consent, Python, checkpoint and a valid optional disk-byte ceiling are required.',
      );
    }
    final target = host;
    if (!target.supported || target is! CpuCheckpointInspectionHost) {
      throw StateError(
        'Experimental CPU checkpoint inspection is unavailable on this host.',
      );
    }
    invalidateCapabilities();
    if (isDisposed) return;
    final epoch = _discoveryEpoch;
    _status = _checkpointInspection;
    update();
    if (isDisposed || epoch != _discoveryEpoch) return;
    try {
      final report = await (target as CpuCheckpointInspectionHost)
          .inspectCpuCheckpoint(
            RuntimeSetup.pythonExecutable(python),
            _cpuCheckpointPath(modelPath),
            experimentalCpu: true,
            maxWeightBytes: maxWeightBytes,
          );
      if (isDisposed || epoch != _discoveryEpoch) return;
      _cpuCheckpointInspection = report;
      _status = _checkpointInspected;
    } catch (_) {
      if (isDisposed || epoch != _discoveryEpoch) return;
      _status = 'Experimental CPU checkpoint inspection failed.';
      throw StateError(
        'Could not inspect the experimental CPU checkpoint. Check Python, '
        'checkpoint structure, read permissions and the optional disk-byte ceiling, '
        'then retry. Inference and memory adequacy remain unverified.',
      );
    }
  });

  Future<void> prepare(
    String python, {
    RuntimeBackend backend = RuntimeBackend.auto,
  }) => _action(() async {
    invalidateCapabilities();
    if (isDisposed) return;
    _status = 'Checking Python and preparing the helper…';
    update();
    if (isDisposed) return;
    try {
      await host.prepare(
        RuntimeSetup.pythonExecutable(python),
        backend: backend,
      );
    } catch (_) {
      if (isDisposed) return;
      _status = 'Runtime helper preparation failed.';
      // Host errors may contain private filesystem paths or process arguments.
      throw StateError(
        'Could not prepare the runtime helper. Check the selected Python '
        'interpreter, required packages and local storage permissions, then retry.',
      );
    }
    if (isDisposed) return;
    _status =
        'Runtime helper ready for ${backend.label}. Model loading and memory adequacy remain unverified.';
  });

  bool get canPrepareCpuEnvironment =>
      host.supported && host is CpuEnvironmentPreparationHost;

  /// Explicit opt-in; preparation never establishes CPU inference support.
  Future<void> prepareCpuEnvironment(
    String python, {
    required bool experimentalCpu,
  }) => _action(() async {
    if (!experimentalCpu || python.trim().isEmpty) {
      throw const FormatException(
        'Choose Python and explicitly consent to experimental CPU preparation.',
      );
    }
    final target = host;
    if (!target.supported || target is! CpuEnvironmentPreparationHost) {
      throw StateError(
        'Experimental CPU preparation is unavailable on this host.',
      );
    }
    invalidateCapabilities();
    if (isDisposed) return;
    _status = 'Checking installed experimental CPU dependencies without loading weights…';
    update();
    if (isDisposed) return;
    try {
      await (target as CpuEnvironmentPreparationHost).prepareCpuEnvironment(
        RuntimeSetup.pythonExecutable(python),
        experimentalCpu: true,
      );
    } catch (_) {
      if (isDisposed) return;
      _status = 'Experimental CPU preparation failed.';
      throw StateError(
        'Could not check experimental CPU dependencies. Check the selected Python '
        'interpreter, installed Torch, Transformers and safetensors, then retry. '
        'Model loading and memory adequacy remain unverified.',
      );
    }
    if (isDisposed) return;
    _status =
        'Experimental CPU dependencies checked. Model loading, memory '
        'adequacy and inference remain unverified. Connection settings are unchanged.';
  });

  /// Launch-only opt-in for controlled CPU validation. Does not save settings,
  /// connect chat, or establish model readiness or real-host inference support.
  Future<void> startCpuRuntime(
    RuntimeSetup values,
    String modelId, {
    required bool experimentalCpu,
    int threads = 2,
    int? maxWeightBytes,
    Duration loadTimeout = const Duration(seconds: 180),
  }) => _action(() async {
    if (!experimentalCpu ||
        values.python.trim().isEmpty ||
        values.modelPath.trim().isEmpty ||
        !LocalModelConfig.isValidModelId(modelId) ||
        threads < 1 ||
        threads > 32 ||
        (maxWeightBytes != null &&
            (maxWeightBytes < 1 || maxWeightBytes > 9007199254740991)) ||
        loadTimeout <= Duration.zero ||
        loadTimeout > const Duration(hours: 1)) {
      throw const FormatException(
        'Explicit experimental CPU consent, Python, checkpoint, model ID and valid CPU limits are required.',
      );
    }
    final target = host;
    if (!target.supported || target is! CpuRuntimeLaunchHost) {
      throw StateError('Experimental CPU launch is unavailable on this host.');
    }
    if (_health.ready || host.ownsProcess) {
      throw StateError(
        'A runtime is already running. Stop it before an experimental CPU launch.',
      );
    }
    if (_pendingStops != 0) return;
    _beginRuntimeAttempt();
    invalidateCapabilities();
    if (_startupCancelled) return;
    _cpuLaunching = true;
    _status = 'Starting experimental CPU process…';
    update();
    try {
      // A listener can stop or close setup during the starting notification.
      if (_startupCancelled) return;
      await (target as CpuRuntimeLaunchHost).startCpuRuntime(
        RuntimeSetup(
          python: RuntimeSetup.pythonExecutable(values.python),
          modelPath: _cpuCheckpointPath(values.modelPath),
        ),
        modelId.trim(),
        experimentalCpu: true,
        threads: threads,
        maxWeightBytes: maxWeightBytes,
        loadTimeout: loadTimeout,
      );
    } catch (_) {
      if (_startupCancelled) return;
      _status = 'Experimental CPU launch failed.';
      throw StateError(
        'Could not launch experimental CPU. Check Python, installed dependencies, '
        'checkpoint, limits and port, then retry. Stop an owned process before retrying.',
      );
    } finally {
      _cpuLaunching = false;
    }
    // Stop may precede asynchronous acquisition of the process. Disposal also
    // cleans a late process, without publishing completion to a closed view.
    if (_startupCancelled) {
      if (host.ownsProcess) await _stopManaged();
      return;
    }
    _status =
        'Experimental CPU launch requested. Verify health separately before '
        'connecting. Model readiness, memory adequacy and real-host inference '
        'remain unverified. Connection settings are unchanged.';
  });
  Future<void> saveSetup(RuntimeSetup values) => _action(() async {
    await _saveSetup(values);
    if (isDisposed) return;
    _setup = values;
    _status = 'Runtime setup saved for the next launch. The connected runtime is unchanged.';
  });

  bool canResumeRepository(String input) {
    if (!transferControls) return false;
    try {
      return ModelRepository.parse(input).huggingFace;
    } on FormatException {
      return false;
    }
  }

  Future<void> download(
    RuntimeSetup values, {
    bool resume = false,
  }) => _action(() async {
    final draft = _downloadDraft;
    final transfer = _transfer;
    if (resume && transfer == null) {
      throw StateError(
        'Resume is unavailable on this host. No new download was started.',
      );
    }
    final repository = ModelRepository.parse(values.repository);
    if (resume && !repository.huggingFace) {
      throw StateError(
        'Resume is available for Hugging Face artifact downloads only.',
      );
    }
    values.validateDownloadRevision();
    invalidateCapabilities();
    if (isDisposed) return;
    await _saveSetup(values);
    // The settings write may finish after closure; it grants no new transfer.
    if (isDisposed) return;
    _setup = values;
    _status = 'Downloading model artifacts. This may be a large transfer; see the log.';
    update();
    if (isDisposed) return;
    // Another screen may have started a transfer during the settings write.
    if (host.working || downloadProgress.active) {
      _status =
          'Download not started. A runtime operation is already in progress.';
      return;
    }
    final transferId = Object();
    _transferAttempts[host] = transferId;
    final String path;
    try {
      path = resume
          ? await transfer!.resumeDownload(values)
          : await host.download(values);
    } on InvalidDownloadParent {
      if (isDisposed) return;
      _status = 'Download not started.';
      _error = ModelDownloadProgress.invalidParent;
      return;
    } on DownloadDestinationExists {
      if (isDisposed) return;
      _status = 'Download not started.';
      _error = ModelDownloadProgress.destinationExists;
      return;
    } on DownloadInterrupted {
      if (!isDisposed) {
        // Preparation can be interrupted before the destination exists.
        final result = downloadProgress.phase == DownloadPhase.paused
            ? 'paused'
            : 'stopped';
        _status =
            'Download $result. Use Resume if a matching partial folder exists. '
            'Otherwise start a new download.';
      }
      return;
    } catch (_) {
      if (isDisposed) return;
      _status = 'Model download failed.';
      if (downloadProgress.problem != null) {
        throw StateError(downloadProgress.problem!);
      }
      // Host failures can embed private paths, repository URLs or arguments.
      throw StateError(
        'Could not download model files. Check the repository, revision, Python '
        'environment, network and destination permissions, then retry. Existing '
        'folders are retained; inspect downloaded files or choose a different '
        'destination if a partial folder already exists.',
      );
    }
    if (isDisposed) return;
    // A changed draft can retire inspection after the transfer has succeeded.
    _status = 'Download complete.';
    await _scanDownloadedFolder((
      path: path,
      transfer: transferId,
      draft: draft,
      stop: _stopGeneration,
    ));
  });

  static const _downloadScanFailed =
      'Download complete. Model folder scan failed.';
  static const _downloadScanGuidance =
      'Check read permissions, then retry the scan. You can also open '
      'Local files, choose the newly downloaded model folder and select '
      'Find local models.';

  int _downloadDraft = 0;
  _DownloadedFolder? _failedScan;

  void invalidateDownloadRetry() {
    _downloadDraft++;
    if (_failedScan == null) return;
    _failedScan = null;
    update();
  }

  bool _currentDownload(_DownloadedFolder folder) =>
      !isDisposed &&
      folder.transfer == _transferAttempts[host] &&
      folder.draft == _downloadDraft &&
      folder.stop == _stopGeneration;

  Future<void> Function()? get retryFolderScan {
    final folder = _failedScan;
    if (folder == null || !_currentDownload(folder)) return null;
    // Even a repeated failure on the same folder requires a fresh action.
    final generation = _controlGeneration;
    return () async {
      if (generation != _controlGeneration ||
          _failedScan == null ||
          !_currentDownload(folder) ||
          downloadProgress.active) {
        return;
      }
      await _action(() async {
        if (!_currentDownload(folder)) return;
        _status = 'Download complete.';
        await _scanDownloadedFolder(folder);
      });
    };
  }

  Future<void> _scanDownloadedFolder(_DownloadedFolder folder) async {
    if (!_currentDownload(folder)) return;
    invalidateCapabilities();
    if (!_currentDownload(folder)) return;
    final List<ModelCandidate> found;
    try {
      found = await host.scan(folder.path);
    } catch (_) {
      if (!_currentDownload(folder)) return;
      _failedScan = folder;
      // The transfer succeeded. The selected folder may belong to an older
      // checkpoint, and a new transfer cannot overwrite the download.
      final selection = _selected == null
          ? 'No checkpoint selected.'
          : 'Your previous selection is unchanged.';
      _status = '$_downloadScanFailed $selection';
      _error = _downloadScanGuidance;
      return;
    }
    if (!_currentDownload(folder)) return;
    _applyScan(found, downloaded: true);
  }

  bool get _startupCancelled => isDisposed || _runtime.stopRequested;

  void _requireAvailableRuntime() {
    if (_health.ready || host.ownsProcess) {
      throw StateError(
        'A runtime is already running. Use it or stop it before starting another. Externally started runtimes must be stopped in their terminal.',
      );
    }
  }

  Future<void> start(RuntimeSetup values) => _action(() async {
    if (_pendingStops != 0) return;
    final candidate = _selected;
    if (candidate == null || !candidate.supported) {
      throw StateError('Scan and select a compatible checkpoint first.');
    }
    _requireAvailableRuntime();
    final initial = _loadSavedConnection().config;
    _beginRuntimeAttempt();
    // Revalidate immediately before launch, in case files changed after scanning.
    final validated = await _scan(candidate.path);
    if (_startupCancelled || !identical(_selected, candidate)) return;
    _requireAvailableRuntime();
    final matches = validated
        .where((m) => m.path == candidate.path)
        .take(2)
        .toList();
    if (matches.length != 1 ||
        !matches.single.supported ||
        matches.single.name != candidate.name ||
        matches.single.quantized != candidate.quantized ||
        matches.single.weightBytes != candidate.weightBytes) {
      _selected = null;
      _candidates = _candidates
          .where((item) => item.path != candidate.path)
          .toList(growable: false);
      _status = _selectionCleared;
      _error = _checkpointChanged;
      invalidateCapabilities();
      return;
    }
    final fresh = matches.single;
    if (fresh.mlxIssue != candidate.mlxIssue) {
      _selected = fresh;
      _candidates = List.unmodifiable(
        _candidates.map((item) => identical(item, candidate) ? fresh : item),
      );
    }
    final issue = fresh.formatIssue(values.backend);
    if (issue != null) {
      _status = 'Runtime setup unchanged.';
      throw StateError(issue);
    }
    final saved = RuntimeSetup(
      python: RuntimeSetup.pythonExecutable(values.python),
      modelPath: candidate.path,
      repository: values.repository,
      downloadParent: values.downloadParent,
      revision: values.revision,
      backend: values.backend,
    );
    await _saveSetup(saved);
    if (_startupCancelled) return;
    _setup = saved;
    _requireAvailableRuntime();
    final config = LocalModelConfig(
      baseUrl: 'http://127.0.0.1:8765/v1',
      model: candidate.name,
    );
    try {
      await host.start(saved, candidate.name);
    } catch (_) {
      if (_startupCancelled) return;
      _status = 'Managed runtime launch failed.';
      // Process failures may include private interpreter paths and arguments.
      throw StateError(
        'Could not launch the managed runtime. Check the selected Python '
        'interpreter, required packages and local port availability, then retry. '
        'If a process started, Stop is available before retrying.',
      );
    }
    if (_startupCancelled) {
      // Stop may have run before the asynchronous launch acquired its process.
      // Reuse Stop's private failure/retry state for this late cleanup too.
      if (_runtime.stopRequested && host.ownsProcess) await _stopManaged();
      return;
    }
    final lifecycle = recovery;
    final current = lifecycle?.captureConnectionGuard(config);
    // Persist chat configuration only after the runtime reports the selected path.
    var waitingForIdle = false;
    _status = 'Loading selected model…';
    update();
    final now = lifecycle?.now ?? DateTime.now;
    final deadline = now().add(const Duration(minutes: 3));
    bool expired() => !now().isBefore(deadline);
    while (!_startupCancelled && host.ownsProcess && !expired()) {
      // A retired worker can still hold the loading slot while the native
      // monitor checks for a peer Stop. Leave that check to recovery.
      _requireCurrentRuntime(current);
      if (recovery?.service.serviceLoading == true) {
        await Future<void>.delayed(const Duration(seconds: 1));
        continue;
      }
      final result = await connection.check(config);
      if (_startupCancelled) return;
      if (!host.ownsProcess) break;
      _requireCurrentRuntime(current);
      // A probe started in time can finish after the readiness deadline.
      if (expired()) break;
      final selectedReady =
          result.ready &&
          result.model == candidate.name &&
          result.modelPath == candidate.path;
      if (selectedReady && !result.matchesManagedBackend(saved.backend)) {
        _status = 'Project chat connection unchanged.';
        _error =
            'The runtime reported an incompatible backend or device. '
            'Use Stop, check the backend selection and retry.';
        return;
      }
      // Legacy servers may omit phase. Once a request is observed, only
      // explicit idle on the selected model can confirm that work ended.
      if (result.requestActive && !waitingForIdle) {
        waitingForIdle = true;
        _status = 'The runtime is busy. Waiting for the selected model to report idle before connecting.';
        update();
        if (_startupCancelled) return;
      }
      if (selectedReady && (!waitingForIdle || result.idle)) {
        if (lifecycle != null) {
          final verified =
              result.idle &&
              result.loadedDevice != null &&
              (config.model != LocalModelConfig.defaultModel ||
                  result.loadedDevice == LoadedRuntimeDevice.mlxMetal) &&
              await lifecycle.inventory(config);
          if (_startupCancelled) return;
          if (!host.ownsProcess) break;
          _requireCurrentRuntime(current);
          if (expired()) break;
          if (!verified) {
            _status = 'Project chat connection unchanged.';
            _error = 'Cannot verify model, backend and inventory. Check setup and retry.';
            return;
          }
        }
        final savedConfig = await _saveConnection(
          config,
          initial: initial,
          current: current,
          managed: true,
        );
        if (_startupCancelled) return;
        if (savedConfig == null || !host.ownsProcess) break;
        _requireCurrentRuntime(current);
        _connectionConfig = savedConfig;
        if (lifecycle != null) {
          // The connection is committed. Only this worker can confirm readiness
          // after the separate automatic startup record finishes saving.
          final worker = lifecycle.service.serviceIdentity;
          final saving = lifecycle.remember(
            saved,
            candidate.name,
            result.loadedDevice!,
          );
          // remember starts a new recovery generation before awaiting storage.
          final active = lifecycle.captureConnectionGuard(config);
          var remembered = true;
          try {
            await saving;
          } catch (_) {
            remembered = false;
          }
          if (_startupCancelled) return;
          if (!host.ownsProcess) break;
          _requireCurrentRuntime(
            () =>
                identical(lifecycle, recovery) &&
                identical(worker, lifecycle.service.serviceIdentity) &&
                active(),
          );
          if (!remembered) {
            _error = 'Connected, but automatic startup was not saved. Select an absolute Python executable and start again.';
          }
        }
        _health = result;
        _status = 'Runtime ready. Project chat now uses ${candidate.name}.';
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (isDisposed || _runtime.stopRequested) return;
    if (!host.ownsProcess) {
      if (lifecycle?.phase == RecoveryPhase.stopped) {
        _status = 'Managed runtime stopped.';
        return;
      }
      _status = 'Managed runtime exited.';
      throw StateError(
        'Runtime exited before becoming ready. Inspect the log and Python environment.',
      );
    }
    _requireCurrentRuntime(current);
    _status = 'Project chat connection unchanged.';
    _error = waitingForIdle
        ? 'The runtime timed out waiting for the selected model to become idle. Check its status before connecting. Stop is available.'
        : 'Runtime startup timed out. Check the runtime status before connecting. Stop is available.';
  });

  void _beginRuntimeAttempt() {
    // Before process acquisition, another view can still see an idle host.
    // Only the first launch may replace Stop until its action finishes.
    if (_runtime.starting != null || recovery?.launching == true) {
      throw StateError('A runtime is already starting. Wait for it to finish.');
    }
    _runtime.starting = this;
    recovery?.manualLaunch(true);
    _runtime.stopRequested = false;
    _runtime.attempt = Object();
  }

  Future<void> Function() get stop {
    // A retained Stop must not cancel a replacement launch on the same host.
    final attempt = _runtime.attempt;
    final worker = recovery?.service.serviceIdentity;
    // A parent-bound process is already owned even without a detached
    // service identity. Only pre-acquisition controls may follow a launch.
    final bound = host.ownsProcess || worker != null;
    return () async {
      if (isDisposed ||
          _pendingStops != 0 ||
          attempt != _runtime.attempt ||
          (bound && !identical(worker, recovery?.service.serviceIdentity))) {
        return;
      }
      // Stop remains available before the host acquires the process and
      // after a failed stop. Late acquisition cleanup calls _stopManaged directly.
      await _stopManaged();
    };
  }

  Future<void> _stopManaged() async {
    _invalidatePickers();
    if (!isDisposed) _error = null;
    try {
      _runtime.stopRequested = true;
      // Stop can leave both saved identities unchanged.
      _runtime.stopGeneration++;
      _runtime.pendingStops++;
      try {
        await host.stop();
        // Only a successful Stop retires pending health checks and controls
        // on every screen. A failed Stop must leave the current retry usable.
        _runtime.attempt = Object();
      } finally {
        _runtime.pendingStops--;
      }
      if (isDisposed) return;
      _status = 'Managed runtime stopped.';
      await refresh();
    } catch (_) {
      if (isDisposed) return;
      _status = 'Managed runtime stop failed.';
      _error = 'Could not stop the managed runtime. Check the local runtime process and retry Stop. Externally started runtimes must be stopped in their terminal.';
    }
    update();
  }

  Future<void> connect(LocalModelConfig config) => _action(() async {
    if (_pendingStops != 0) return;
    final generation = _stopGeneration;
    try {
      config.endpoint;
    } on FormatException {
      // URI parser exceptions can include the private input URL.
      _refuseConnectionDraft(
        'Invalid connection settings. Use a local HTTP URL without credentials, query or fragment and a nonempty model ID.',
      );
      return;
    }
    final initial = _loadSavedConnection().config;
    final lifecycle = recovery;
    final current = lifecycle?.captureConnectionGuard(config);
    final result = await connection.check(config);
    if (isDisposed || generation != _stopGeneration) return;
    _requireCurrentRuntime(current);
    if (!result.ready || result.model != config.model) {
      _refuseConnectionDraft(
        'No ready runtime reporting this model ID. Check the URL and model ID.',
      );
      return;
    }
    if (result.requestActive) {
      _refuseConnectionDraft(
        'The runtime is busy. Wait for its current request to finish, then retry Connect & save.',
      );
      return;
    }
    if (lifecycle != null) {
      final verified = await lifecycle.canConnect(config, result);
      if (isDisposed || generation != _stopGeneration) return;
      // Keep a peer Stop or worker change visible across draft edits.
      _requireCurrentRuntime(current);
      if (!verified) {
        _refuseConnectionDraft(
          'Cannot verify the saved checkpoint, backend and model inventory. Connection unchanged.',
        );
        return;
      }
    }
    final savedConfig = await _saveConnection(
      config,
      initial: initial,
      current: current,
    );
    // A write already dispatched before Stop or disposal may complete.
    // Its health check can no longer establish a live connection.
    if (savedConfig == null || isDisposed || generation != _stopGeneration) {
      return;
    }
    _requireCurrentRuntime(current);
    _connectionConfig = savedConfig;
    if (lifecycle != null) {
      // The write stands even if the peer stops or inventory changes during
      // the recovery poll. Only that poll can admit the saved connection.
      _status = 'Connection settings saved. Check runtime status before using project chat.';
      _health = const RuntimeHealth(
        ready: false,
        detail: 'Saved connection has not been verified.',
      );
      _confirmingConnection = generation;
      try {
        final verification = lifecycle.connected(savedConfig);
        update();
        await verification;
      } finally {
        _confirmingConnection = null;
      }
      if (isDisposed ||
          generation != _stopGeneration ||
          !identical(lifecycle, recovery) ||
          !lifecycle.canDispatch(savedConfig)) {
        return;
      }
    }
    _health = result;
    _status = 'Connected. Project chat uses ${config.model}.';
  });
  Future<void> _saveSetup(RuntimeSetup values) async {
    if (_settingsLoadFailed) {
      throw StateError(
        'Saved runtime settings are invalid. Restore valid settings and reopen setup before saving. Records have not been overwritten.',
      );
    }
    try {
      await store.save(values);
    } catch (_) {
      // Storage exceptions can include private paths or serialized setup data.
      throw StateError(
        'Runtime setup save could not be confirmed. Changes may already have been saved. Keep any unsaved setup details you need before closing. Reopen to check saved values before retrying. '
        'No download or runtime launch was started.',
      );
    }
  }

  ActiveSettingsSnapshot _loadSavedConnection() {
    try {
      return modelStore.loadForUpdate();
    } catch (_) {
      throw StateError(
        'Saved model settings could not be loaded. Restore valid settings before connecting or starting a model. Records have not been overwritten.',
      );
    }
  }

  void _requireCurrentRuntime(bool Function()? current) {
    if (current != null && !current()) {
      _status = 'Connection not verified.';
      throw StateError(
        'Runtime changed. Check the saved connection and runtime status before retrying.',
      );
    }
  }

  Future<LocalModelConfig?> _saveConnection(
    LocalModelConfig config, {
    required LocalModelConfig initial,
    required bool Function()? current,
    bool managed = false,
  }) async {
    final generation = _stopGeneration;
    bool withdrawn() =>
        isDisposed ||
        generation != _stopGeneration ||
        _pendingStops != 0 ||
        (managed && !host.ownsProcess);

    // Merge newer preferences, but never replace a connection another action
    // selected while this one was launching or checking the runtime.
    final previous = _loadSavedConnection();
    if (withdrawn()) return null;
    _requireCurrentRuntime(current);
    if (previous.config.baseUrl != initial.baseUrl ||
        previous.config.model != initial.model) {
      _status = 'Project chat connection unchanged.';
      const message =
          'The saved model connection changed. Reopen setup to review the current settings before retrying.';
      throw StateError(managed ? '$message Stop is available.' : message);
    }
    final saved = LocalModelConfig(
      baseUrl: config.baseUrl,
      model: config.model,
      chatOutputTokens: previous.config.chatOutputTokens,
      disablePrototypeEdits: previous.config.disablePrototypeEdits,
    );
    try {
      if (modelStore.records is ConditionalRecordStorage) {
        // The session cache may lag another writer. Compare the exact record
        // and recheck runtime ownership inside the storage transaction.
        await modelStore.saveExpected(
          saved,
          expectedRecord: previous.record,
          authorize: () {
            if (withdrawn() || current?.call() == false) {
              throw StateError('Connection retired.');
            }
          },
        );
      } else {
        await modelStore.save(saved);
      }
    } catch (_) {
      if (withdrawn()) return null;
      _requireCurrentRuntime(current);
      // Storage errors may contain private paths or serialized record content.
      _status = 'Connection save unconfirmed.';
      throw StateError(
        'Connection settings save could not be confirmed. Changes may already have been saved. Keep any unsaved connection details you need before closing. Reopen to check saved values before retrying. '
        'A started managed runtime can still be stopped with Stop.',
      );
    }
    return saved;
  }

  Future<void> test(LocalModelConfig config) => _action(() async {
    await _probe.test(config);
  });

  void _disposeCleanup(FutureOr<void> Function() cleanup) {
    // Cleanup failures are private and must not skip another owned resource.
    unawaited(Future<void>.sync(cleanup).catchError((Object _) {}));
  }

  bool _retired = false;
  int _notificationDepth = 0;
  bool _notifierDisposed = false;

  @override
  bool get isDisposed => _retired || super.isDisposed;

  @override
  void update() {
    if (isDisposed) return;
    _notificationDepth++;
    try {
      super.update();
    } finally {
      _notificationDepth--;
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (_retired && _notificationDepth == 0 && !_notifierDisposed) {
      _notifierDisposed = true;
      super.dispose();
    }
  }

  // Original cleanup runs now; only notifier teardown waits for dispatch unwind.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _failedScan = null;
    try {
      final transfer = _transfer;
      final stopTransfer = downloadProgress.active;
      final downloadSubscription = _downloadSubscription;
      final subscription = _subscription;
      _downloadSubscription = null;
      _subscription = null;
      _timer?.cancel();
      _timer = null;
      if (stopTransfer && transfer != null) {
        _disposeCleanup(transfer.stopDownload);
      }
      if (downloadSubscription != null) {
        _disposeCleanup(downloadSubscription.cancel);
      }
      if (subscription != null) _disposeCleanup(subscription.cancel);
      _probe.removeListener(_probeChanged);
      _disposeCleanup(_probe.dispose);
      _disposeCleanup(connection.close);
    } finally {
      _disposeNotifier();
    }
  }
}
