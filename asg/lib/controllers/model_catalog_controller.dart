// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/model_catalog.dart';
import '../services/model_catalog_service.dart';
import '../services/model_hardware.dart';
import 'base_controller.dart';

class ModelCatalogController extends BaseController {
  ModelCatalogController({
    ModelCatalogService? service,
    Future<ModelHardware> Function()? probe,
    this.inspectRunning,
  }) : service = service ?? ModelCatalogService(),
       _probe = probe ?? probeModelHardware;
  final Future<RunningCatalogModel?> Function()? inspectRunning;
  RunningCatalogModel? _running;
  bool _retired = false, _notifierDisposed = false;
  int _notificationDepth = 0;
  int _catalogRevision = 0;
  @override
  bool get isDisposed => _retired || super.isDisposed;
  @override
  void update() {
    if (isDisposed) return;
    // Retire displayed actions immediately, before the next frame rebuilds.
    _catalogRevision++;
    _notificationDepth++;
    try {
      super.update();
    } finally {
      _notificationDepth--;
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (!_retired || _notificationDepth != 0 || _notifierDisposed) return;
    _notifierDisposed = true;
    super.dispose();
  }

  final ModelCatalogService service;
  final Future<ModelHardware> Function() _probe;
  ModelHardware _hardware = const ModelHardware(
    appleSilicon: false,
    detail: 'Detecting host memory…',
  );
  ModelHardware get hardware => _hardware;
  final _metadata = <String, ModelCatalogMetadata>{};
  final _errors = <String, String>{};
  String? _checking;
  final _entries = [...codingModelCatalog];
  bool _discovering = false;
  String? _searchError;
  String? get searchError => _searchError;
  bool _initializing = false;
  bool get busy =>
      _refreshing || _initializing || _checking != null || _discovering;
  String? get checking => _checking;
  String _query = '';
  String get query => _query;
  int _searchRevision = 0;

  void _retireSearch() {
    _searchRevision++;
    _searchError = null;
  }

  bool _preferredOnly = true;
  bool get preferredOnly => _preferredOnly;
  bool _refreshing = false;
  bool get refreshing => _refreshing;

  // Deliberate quality tiers for the currently enabled architecture, not a
  // parameter-count ranking of arbitrary public search results.
  static const preferredRepositories = [
    'mlx-community/Qwen3.8-27B-4bit',
    'mlx-community/Qwen3.5-27B-4bit',
  ];
  List<ModelCatalogEntry> get preferredEntries {
    for (final repository in preferredRepositories) {
      final entry = _entries.firstWhere((e) => e.repository == repository);
      if (assessment(entry).fit == ModelFit.estimatedFit) return [entry];
    }
    return const [];
  }

  /// Explain rejected new loads even when the picker shows only the fallback.
  /// Keep runtime identity and the set of selectable cards independent.
  List<String> get preferredCheckReasons {
    if (!_preferredOnly || busy) return const [];
    final reasons = <String>[];
    for (final repository in preferredRepositories) {
      final entry = _entries.firstWhere((e) => e.repository == repository);
      final info = metadata(entry);
      final failure = error(entry);
      if (failure != null) {
        reasons.add('${entry.name} — $failure');
        continue;
      }
      if (info == null) continue;
      final result = assessment(entry);
      if (result.fit == ModelFit.estimatedFit) continue;
      final detail = switch (result.fit) {
        ModelFit.runtimeUnsupported when !info.mlxFormat => 'MLX layout could not be confirmed. Choose a checkpoint with verified MLX packaging.',
        ModelFit.runtimeUnsupported when info.bits != 4 => 'Unsupported or unknown quantization. Choose a compatible 4-bit MLX checkpoint.',
        ModelFit.runtimeUnsupported when !info.runtimeCompatible => 'Unsupported architecture. Choose a model enabled in the current runtime.',
        ModelFit.runtimeUnsupported => 'A new local MLX load requires Apple Silicon. Check this device or use a compatible runtime connection.',
        _ => result.detail,
      };
      reasons.add('${entry.name} — $detail');
    }
    return List.unmodifiable(reasons);
  }

  void showPreferredOnly(bool value) {
    if (_preferredOnly == value || isDisposed) return;
    _retireSearch();
    _preferredOnly = value;
    update();
  }

  Future<void> refreshPreferred() async {
    if (isDisposed || busy) return;
    _refreshing = true;
    update();
    try {
      if (isDisposed) return;
      _running = null;
      final hardware = await _probe();
      if (isDisposed) return;
      _hardware = hardware;
      await _observeRunning();
      if (isDisposed) return;
      for (final repository in preferredRepositories) {
        if (isDisposed) return;
        final entry = _entries.firstWhere((e) => e.repository == repository);
        await _checkEntry(entry);
      }
    } catch (_) {
      _running = null;
      _hardware = const ModelHardware(
        appleSilicon: false,
        detail: 'Device inspection failed. Retry the preferred check.',
      );
    } finally {
      _refreshing = false;
      update();
    }
  }

  bool _compatibleOnly = true;
  bool get compatibleOnly => _compatibleOnly;
  List<ModelCatalogEntry> get entries => List.unmodifiable(
    (_preferredOnly ? preferredEntries : _entries).where((entry) {
      final model = _metadata[entry.repository];
      return (!_compatibleOnly || model == null || model.runtimeCompatible) &&
          '${entry.name} ${entry.repository} ${entry.description}'
              .toLowerCase()
              .contains(_query);
    }),
  );
  ModelCatalogMetadata? metadata(ModelCatalogEntry entry) =>
      _metadata[entry.repository];
  String? error(ModelCatalogEntry entry) => _errors[entry.repository];
  // Render only known catalog labels, never arbitrary server-provided text.
  ModelCatalogEntry? get runningEntry {
    final id = _running?.model;
    for (final entry in _entries) {
      if (!preferredRepositories.contains(entry.repository)) continue;
      final name = entry.repository.split('/').last;
      if (id == name || id == name.replaceFirst('-4bit', '')) return entry;
    }
    return null;
  }

  ModelAssessment assessment(ModelCatalogEntry entry) =>
      ModelAssessment.assess(_hardware, metadata(entry));

  void search(String query) {
    final next = query.trim().toLowerCase();
    if (next == _query || isDisposed) return;
    _retireSearch();
    _query = next;
    update();
  }

  void showCompatibleOnly(bool value) {
    _compatibleOnly = value;
    update();
  }

  /// The current connection is observed independently of public source checks.
  Future<void> initialize() async {
    if (isDisposed || busy) return;
    _initializing = true;
    _running = null;
    update();
    try {
      if (isDisposed) return;
      try {
        final value = await _probe();
        if (isDisposed) return;
        _hardware = value;
      } catch (_) {
        if (isDisposed) return;
        _hardware = const ModelHardware(
          appleSilicon: false,
          detail: 'Hardware detection failed. Retry the runtime check.',
        );
      }
      await _observeRunning();
    } finally {
      _initializing = false;
      update();
    }
  }

  Future<void> _observeRunning() async {
    _running = null;
    try {
      final value = await inspectRunning?.call();
      if (!isDisposed) _running = value;
    } catch (_) {
      // Offline/stale observations must not retain a previous model identity.
    }
  }

  ModelCatalogEntry? get preferredRunningEntry {
    final entry = runningEntry;
    if (entry == null ||
        entry.repository != preferredRepositories.first ||
        !_hardware.appleSilicon ||
        _hardware.memoryBytes == null) {
      return null;
    }
    final model = metadata(entry);
    if (model != null &&
        (!model.runtimeCompatible || assessment(entry).fitsMemory != true)) {
      return null;
    }
    return entry;
  }

  bool _displayed(int revision, ModelCatalogEntry? entry) =>
      !isDisposed &&
      revision == _catalogRevision &&
      (entry == null ? _preferredOnly : entries.contains(entry));

  /// Bind a card check, or the preferred batch, to the displayed catalog.
  Future<void> Function()? sourceCheckAction({ModelCatalogEntry? entry}) {
    if (isDisposed || busy || (entry == null && !_preferredOnly)) return null;
    final revision = _catalogRevision;
    return () async {
      if (!_displayed(revision, entry)) return;
      if (entry == null) {
        await refreshPreferred();
      } else {
        await check(entry);
      }
    };
  }

  Future<void> check(ModelCatalogEntry entry) async {
    if (isDisposed || busy) return;
    await _checkEntry(entry);
  }

  Future<void> _checkEntry(ModelCatalogEntry entry) async {
    _checking = entry.repository;
    _metadata.remove(entry.repository);
    _errors.remove(entry.repository);
    update();
    try {
      if (isDisposed) return;
      final result = await service.check(entry);
      if (!isDisposed) _metadata[entry.repository] = result;
    } catch (failure) {
      if (!isDisposed) {
        // Only these fixed service messages are safe to display.
        // Transport and unexpected failures can contain private details.
        final guidance = switch (failure) {
          ModelCatalogFailure(:final message)
              when const {
                ModelCatalogFailure.oversizedConfig,
                ModelCatalogFailure.oversizedIndex,
                ModelCatalogFailure.oversizedMetadata,
              }.contains(message) =>
            '$message Choose a checkpoint with smaller metadata.',
          ModelCatalogFailure(:final message)
              when const {
                'Required model artifacts are empty. Choose a complete checkpoint.',
                'This repository has no complete model artifacts. Documentation-only GitHub projects are not downloadable checkpoints.',
                ModelCatalogFailure.undersizedWeights,
                ModelCatalogFailure.unsupportedWeightPath,
                ModelCatalogFailure.conflictingNames,
                ModelCatalogFailure.customModelFile,
                ModelCatalogFailure.missingTokenizer,
                ModelCatalogFailure.invalidShards,
                ModelCatalogFailure.blankTensorName,
                'Missing weight index or standalone model.safetensors.',
              }.contains(message) =>
            message,
          _ => 'Source check failed. Retry when online. No settings or files were changed.',
        };
        _errors[entry.repository] = guidance;
      }
    } finally {
      _checking = null;
      update();
    }
  }

  /// An old button must never submit a newly typed query.
  Future<void> Function()? get discoveryAction {
    if (busy || isDisposed || _preferredOnly) return null;
    final revision = _searchRevision;
    return () async {
      if (revision == _searchRevision) await discover();
    };
  }

  Future<void> discover() async {
    if (isDisposed || busy || _preferredOnly) return;
    final term = _query.isEmpty ? 'coder' : _query;
    final revision = ++_searchRevision;
    bool current() => !isDisposed && revision == _searchRevision;
    _discovering = true;
    _searchError = null;
    update();
    try {
      if (!current()) return;
      final found = await service.search(term);
      if (!current()) return;
      for (final entry in found) {
        if (!_entries.any((e) => e.repository == entry.repository)) {
          _entries.add(entry);
        }
      }
      if (found.isEmpty) {
        _searchError =
            'No matching MLX 4-bit candidates found. Try another model family.';
      }
    } catch (failure) {
      if (!current()) return;
      _searchError = switch (failure) {
        ModelCatalogFailure(message: ModelCatalogFailure.oversizedMetadata) => 'Search results exceed the 2 MiB catalog limit. Try a narrower model name.',
        ModelCatalogFailure(message: ModelCatalogService.invalidSearchTerm) =>
          ModelCatalogService.invalidSearchTerm,
        _ => 'Public search failed. Retry with a model name when online.',
      };
    } finally {
      _discovering = false;
      update();
    }
  }

  ModelCatalogChoice? Function() choiceAction(ModelCatalogEntry entry) {
    final revision = _catalogRevision;
    return () => _displayed(revision, entry) ? choose(entry) : null;
  }

  ModelCatalogChoice? choose(ModelCatalogEntry entry) {
    if (isDisposed || busy || !assessment(entry).canChoose) return null;
    final value = metadata(entry);
    return value == null ? null : ModelCatalogChoice(entry, value);
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    try {
      _disposeNotifier();
    } finally {
      // External client cleanup can reenter this controller. Revoke first.
      service.close();
    }
  }
}
