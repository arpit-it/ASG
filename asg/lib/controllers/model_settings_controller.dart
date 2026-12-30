// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../models/local_model_config.dart';
import '../models/model_connection_preset.dart';
import '../models/model_profile_notes.dart';
import '../models/model_format_probe.dart';
import '../models/model_test_observation.dart';
import '../models/model_runtime_metrics.dart';
import '../services/model_settings_store.dart';
import '../services/local_model.dart';
import '../services/model_inventory.dart';
import '../services/model_provider.dart';
import 'base_controller.dart';

class ModelSettingsController extends BaseController {
  ModelSettingsController(
    this.store, {
    ProviderFactory? createProvider,
    Duration Function()? elapsed,
    DateTime Function()? now,
    Future<String> Function(LocalModelConfig)? inspectInventory,
  }) : _now = now ?? DateTime.now,
       _elapsed = elapsed ?? _monotonicClock(),
       _inspectInventory = inspectInventory ?? ModelInventory.inspect,
       _createProvider =
           createProvider ??
           ((config) => LocalModelProvider(
             config,
             maxTokens: ModelTestObservation.outputTokens,
           )) {
    try {
      _presets = store.loadPresets();
    } catch (_) {
      presetsLoadFailed = true;
      presetStatus = 'Saved connection presets could not be read. Records are preserved; restore valid presets before editing them.';
    }
  }
  final Future<String> Function(LocalModelConfig) _inspectInventory;
  String? inventoryStatus;
  ModelRuntimeMetrics? runtimeMetrics;

  static const draftChangedGuidance =
      'Connection draft changed. Test again to observe this draft; settings are unchanged.';

  void connectionDraftChanged() {
    if (busy || settingsLoadFailed || isDisposed) return;
    _invalidateDraftEvidence();
    update();
  }

  int _draftRevision = 0;

  void _invalidateDraftEvidence() {
    _draftRevision++;
    inventoryStatus = null;
    runtimeMetrics = null;
    _pendingObservation = null;
    _testedConfig = null;
    status = draftChangedGuidance;
  }

  void clearInventory() {
    if (inventoryStatus == null || isDisposed) return;
    inventoryStatus = null;
    update();
  }

  Future<void> inspectInventory(LocalModelConfig config) async {
    if (busy || settingsLoadFailed || isDisposed) return;
    busy = true;
    inventoryStatus = 'Checking draft model inventory (3 seconds maximum)…';
    // Busy prevents a second request until this one settles. Clearing the
    // status retires this observation without releasing the busy guard.
    bool current() => !isDisposed && inventoryStatus != null;
    update();
    try {
      if (!current()) return;
      final result = await _inspectInventory(config);
      if (current()) inventoryStatus = result;
    } catch (_) {
      if (current()) {
        inventoryStatus =
            'Model inventory check failed. Check the local server and retry.';
      }
    } finally {
      busy = false;
      update();
    }
  }

  static Duration Function() _monotonicClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsed;
  }

  final DateTime Function() _now;
  final Duration Function() _elapsed;
  ModelTestObservation? _pendingObservation;
  LocalModelConfig? _testedConfig;

  static bool _sameConnection(LocalModelConfig a, LocalModelConfig b) =>
      a.baseUrl == b.baseUrl &&
      a.model == b.model &&
      a.chatOutputTokens == b.chatOutputTokens;

  bool canSaveProfileNotes(LocalModelConfig draft) =>
      !busy &&
      !isDisposed &&
      !settingsLoadFailed &&
      !presetsLoadFailed &&
      _presets.any(
        (p) => p.name == selectedPreset && _sameConnection(p.config, draft),
      );

  Future<void> saveProfileNotes(
    LocalModelConfig draft,
    ModelProfileNotes? notes,
  ) async {
    if (!canSaveProfileNotes(draft)) return;
    await _writePresets(
      [
        for (final p in _presets)
          if (p.name == selectedPreset)
            ModelConnectionPreset(
              name: p.name,
              config: p.config,
              profileNotes: notes?.isEmpty == true ? null : notes,
              testObservation: p.testObservation,
            )
          else
            p,
      ],
      'Profile notes saved to selected preset. Connection, historical test and active settings are unchanged.',
    );
  }

  bool canSaveTestObservation(LocalModelConfig draft) =>
      !busy &&
      !isDisposed &&
      !settingsLoadFailed &&
      !presetsLoadFailed &&
      _pendingObservation != null &&
      _testedConfig != null &&
      _sameConnection(draft, _testedConfig!) &&
      _presets.any(
        (p) => p.name == selectedPreset && _sameConnection(p.config, draft),
      );

  // A new test can replace the result without changing the preset or draft.
  Future<void> Function(LocalModelConfig) get saveTestObservation {
    final observation = _pendingObservation;
    final selected = selectedPreset;
    return (draft) async {
      if (observation == null ||
          !identical(observation, _pendingObservation) ||
          selected != selectedPreset ||
          !canSaveTestObservation(draft)) {
        return;
      }
      await _writePresets(
        [
          for (final p in _presets)
            if (p.name == selectedPreset)
              ModelConnectionPreset(
                name: p.name,
                config: p.config,
                profileNotes: p.profileNotes,
                testObservation: observation,
              )
            else
              p,
        ],
        'Historical test observation saved to selected preset. Active settings are unchanged.',
      );
    };
  }

  bool get canRemoveTestObservation =>
      !busy &&
      !isDisposed &&
      !settingsLoadFailed &&
      !presetsLoadFailed &&
      _presets.any(
        (p) => p.name == selectedPreset && p.testObservation != null,
      );

  Future<void> removeTestObservation() async {
    if (!canRemoveTestObservation) return;
    await _writePresets(
      [
        for (final p in _presets)
          if (p.name == selectedPreset)
            ModelConnectionPreset(
              name: p.name,
              config: p.config,
              profileNotes: p.profileNotes,
            )
          else
            p,
      ],
      'Saved historical test removed from selected preset. Connection, profile notes and active settings are unchanged.',
      clearPendingObservation: true,
    );
  }

  static const timingGuidance =
      'Successful tests show temporary client-observed latency from dispatch to '
      'first nonblank text and completed response, including connection and '
      'transport overhead. These are not model token speed or capacity measurements.';

  final ModelSettingsStore store;
  final ProviderFactory _createProvider;
  ModelProvider? _provider;
  StreamSubscription<String>? _subscription;
  Timer? _deadline;
  Completer<void>? _completion;
  int _request = 0;
  bool get testing => _completion != null;
  static const probeTimeout = Duration(seconds: 30);
  static const probeOutputLimit = 4096;
  static const requestLimits =
      'Connection test: 30 seconds total, 4096 text characters, ${ModelTestObservation.outputTokens} output tokens. '
      'Transport startup: 15 seconds; inactivity: 30 seconds. '
      'Stop closes this app connection; server-side inference may continue.';
  bool settingsLoadFailed = false;
  ActiveSettingsSnapshot? _active;
  LocalModelConfig get initial =>
      _loadActive()?.config ?? const LocalModelConfig();

  ActiveSettingsSnapshot? _loadActive() {
    try {
      return _active ??= store.loadForUpdate();
    } catch (_) {
      settingsLoadFailed = true;
      status = 'Saved model settings could not be loaded. Records have not been overwritten. Restore valid settings before saving or testing.';
      return null;
    }
  }

  bool get canRecoverSettings =>
      settingsLoadFailed && !busy && !isDisposed && store.supportsRecovery;

  String? prepareSettingsRecovery() {
    if (!canRecoverSettings) return null;
    try {
      return store.unreadableActiveRecord();
    } catch (_) {
      status =
          'Unreadable settings could not be inspected. Records are preserved.';
      update();
      return null;
    }
  }

  Future<bool> recoverSettings(String confirmedRaw) async {
    if (!canRecoverSettings) return false;
    busy = true;
    void authorize() {
      if (isDisposed || !settingsLoadFailed || !busy) {
        throw StateError('Settings recovery authority changed.');
      }
    }

    try {
      update();
      authorize();
      final recovered = await store.recoverActive(
        expectedRaw: confirmedRaw,
        authorize: authorize,
      );
      authorize();
      _active = recovered;
      settingsLoadFailed = false;
      status = 'Unreadable settings retained in a local recovery backup. Default connection settings saved with model-assisted prototype edits disabled. No model was started or tested.';
      return true;
    } catch (_) {
      if (!isDisposed) {
        status = 'Settings recovery did not publish success. Reopen settings to inspect current data; retained records were not deliberately overwritten.';
      }
      return false;
    } finally {
      busy = false;
      update();
    }
  }

  List<ModelConnectionPreset> _presets = const [];
  List<ModelConnectionPreset> get presets => List.unmodifiable(_presets);
  bool presetsLoadFailed = false;
  String? selectedPreset;
  String presetStatus =
      'Presets restore a draft only. Save applies the connection to later requests; Test checks the server separately. No model is loaded or verified by a preset.';

  LocalModelConfig? selectPreset(String name) {
    if (busy || presetsLoadFailed || settingsLoadFailed || isDisposed) {
      return null;
    }
    for (final preset in _presets) {
      if (preset.name == name) {
        _invalidateDraftEvidence();
        final revision = _draftRevision;
        selectedPreset = name;
        presetStatus = 'Preset restored into the draft. Choose Save to apply it or Test model to check the connection.';
        update();
        // Listeners may have edited or replaced the draft during notification.
        if (isDisposed || busy || revision != _draftRevision) return null;
        return preset.config;
      }
    }
    return null;
  }

  Future<void> savePreset(
    String name,
    LocalModelConfig config, {
    bool replace = false,
    ModelProfileNotes? profileNotes,
  }) async {
    if (busy || presetsLoadFailed || settingsLoadFailed || isDisposed) return;
    final preset = ModelConnectionPreset(
      name: name.trim(),
      config: config,
      profileNotes: profileNotes,
    );
    final exists = _presets.any((p) => p.name == preset.name);
    if ((replace && (!exists || selectedPreset != preset.name)) ||
        (!replace && exists)) {
      presetStatus = 'That name already exists or is not selected. Select it and use Replace selected, or choose a new name.';
      update();
      return;
    }
    await _writePresets(
      [
        for (final p in _presets)
          if (p.name != preset.name) p,
        preset,
      ],
      'Connection preset saved. Active settings are unchanged.',
      selectNewPreset: replace ? null : preset.name,
    );
  }

  Future<void> removePreset() async {
    if (busy ||
        presetsLoadFailed ||
        settingsLoadFailed ||
        isDisposed ||
        selectedPreset == null) {
      return;
    }
    await _writePresets([
      for (final p in _presets)
        if (p.name != selectedPreset) p,
    ], 'Selected preset removed. Draft and active settings are unchanged.');
  }

  Future<void> _writePresets(
    List<ModelConnectionPreset> next,
    String message, {
    bool clearPendingObservation = false,
    String? selectNewPreset,
  }) async {
    busy = true;
    update();
    try {
      if (isDisposed) return;
      await store.savePresets(
        next,
        expected: _presets,
        authorize: () {
          if (isDisposed || !busy || settingsLoadFailed || presetsLoadFailed) {
            throw StateError('Preset save authority changed.');
          }
        },
      );
      if (isDisposed) return;
      _presets = List.unmodifiable(next);
      // Saving this draft does not restore it or discard a completed test.
      if (selectNewPreset != null) selectedPreset = selectNewPreset;
      if (clearPendingObservation) {
        _pendingObservation = null;
        _testedConfig = null;
      }
      if (!_presets.any((p) => p.name == selectedPreset)) selectedPreset = null;
      presetStatus = message;
    } on FormatException {
      if (!isDisposed) presetStatus = 'Invalid preset. Use a unique name (1–64 characters), local URL (up to 512), model ID (up to 256) and supported token limit; at most 20 presets. Profile notes must be trimmed text of up to 256 characters each, with a declared context limit of 1–1048576 tokens.';
    } catch (_) {
      if (!isDisposed) presetStatus = 'Preset save could not be confirmed. Changes may already have been saved. Previously loaded presets and the draft are retained locally. Keep any unsaved draft or test details you need before closing settings. Reopen to check saved values before retrying.';
    } finally {
      busy = false;
      if (!isDisposed) update();
    }
  }

  String status = 'Confirm the exact server model ID before testing.';
  bool busy = false;
  Future<void> save(LocalModelConfig config) async {
    if (busy || settingsLoadFailed || isDisposed) return;
    final loaded = _loadActive();
    if (loaded == null) {
      update();
      return;
    }
    busy = true;
    update();
    try {
      if (isDisposed) return;
      final saved = await store.saveExpected(
        config,
        expectedRecord: loaded.record,
        authorize: () {
          if (isDisposed || !busy || settingsLoadFailed) {
            throw StateError('Settings save authority changed.');
          }
        },
      );
      if (isDisposed) return;
      _active = saved;
      status = 'Settings saved. Model availability has not been verified.';
    } on FormatException {
      if (!isDisposed) status = 'Invalid connection settings. Use a local HTTP URL without credentials, query or fragment, a nonempty model ID and a supported chat token limit.';
    } catch (_) {
      if (!isDisposed) {
        status = 'Settings save could not be confirmed. Changes may already have been saved. The connection draft remains here. Keep any unsaved draft or test details you need before closing settings. Reopen to check the saved connection before retrying.';
      }
    } finally {
      busy = false;
      update();
    }
  }

  // Both screens send a fixed test prompt and output budget. Chat settings
  // cannot correct a refusal, and a server may enforce a lower output limit.
  static String _probeFailure(
    Object error, {
    required String fallback,
  }) => switch (error) {
    ModelRequestLimitFailure(inputCeiling: true) =>
      'The fixed test prompt exceeds the server’s input token limit. '
          'Choose a model that accepts a longer input.',
    ModelRequestLimitFailure() =>
      'The server rejected the test’s token budget. Check the model’s '
          'context limit for the fixed prompt plus ${ModelTestObservation.outputTokens} '
          'output tokens. Chat settings do not change this test.',
    ModelOutputLimitFailure() =>
      'The test reply was truncated at the model’s output limit. '
          'This test requests up to ${ModelTestObservation.outputTokens} output tokens '
          'regardless of chat settings. Retry the test or choose another model.',
    ModelNotReadyFailure() =>
      'The local runtime is not ready. No test prompt was sent. '
          'Check the model, checkpoint and device in Runtime setup, then retry the test.',
    ModelBusyFailure() =>
      'Connection test failed. ${ModelBusyFailure.guidance}',
    TimeoutException() =>
      'Connection test timed out. Check the runtime and retry.',
    _ => fallback,
  };

  Future<void> test(LocalModelConfig config, {bool jsonFormat = false}) async {
    if (busy || settingsLoadFailed || isDisposed) return;
    busy = true;
    runtimeMetrics = null;
    _pendingObservation = null;
    _testedConfig = null;
    // Snapshot only saved notes from the exact selected connection before any
    // asynchronous work. Later note edits must not rewrite test-time context.
    ModelProfileNotes? testedNotes;
    for (final preset in _presets) {
      if (preset.name == selectedPreset &&
          _sameConnection(preset.config, config)) {
        testedNotes = preset.profileNotes;
        break;
      }
    }
    final request = ++_request;
    final completion = Completer<void>();
    _completion = completion;
    bool current() =>
        !isDisposed &&
        request == _request &&
        identical(_completion, completion);
    T? readMetadata<T>(T? Function() read) {
      try {
        return read();
      } catch (_) {
        if (current()) {
          _finish(
            'Connection test failed. Could not verify the model response. Check the runtime and retry.',
          );
        }
        return null;
      }
    }

    status = 'Connection test active. Waiting for a completed model response…';
    update();
    if (!current()) return;
    final started = readMetadata<Duration>(_elapsed);
    if (!current() || started == null) return;
    Duration? firstText;
    var characters = 0;
    var hasText = false;
    final response = StringBuffer();
    try {
      if (!current()) return;
      // Validate before creating a provider, including injected providers.
      config.endpoint;
      config.validateChatLimit();
      final provider = _createProvider(config);
      if (!current()) {
        unawaited(_ignoreCleanup(provider.cancel));
        return;
      }
      _provider = provider;
      _deadline = Timer(probeTimeout, () {
        if (current()) {
          _finish('Connection test timed out. Check the runtime and retry.');
        }
      });
      final output = provider.generate(
        jsonFormat ? ModelFormatProbe.prompt : 'Reply with one short sentence confirming you can help plan a software project.',
      );
      if (!current()) return;
      final subscription = output.listen(
        (text) {
          if (!current()) return;
          characters += text.length;
          if (text.trim().isNotEmpty) {
            if (firstText == null) {
              final arrival = readMetadata<Duration>(_elapsed);
              if (!current() || arrival == null) return;
              if (arrival < started) {
                _finish(
                  'Connection test failed. Invalid response timing. Retry the test.',
                );
                return;
              }
              firstText = arrival - started;
            }
            hasText = true;
          }
          if (characters > probeOutputLimit) {
            _finish(
              'Connection test stopped: response exceeded the text limit.',
            );
          } else if (jsonFormat) {
            response.write(text);
          }
        },
        onError: (Object error) {
          if (!current()) return;
          _finish(
            _probeFailure(
              error,
              fallback: 'Connection test failed. Check the local server, model ID and streaming API, then retry.',
            ),
          );
        },
        onDone: () {
          if (!current()) return;
          // Stream completion can run before an overdue deadline timer.
          final end = readMetadata<Duration>(_elapsed);
          if (!current() || end == null) return;
          final completed = end - started;
          if (completed < (firstText ?? Duration.zero)) {
            _finish(
              'Connection test failed. Invalid response timing. Retry the test.',
            );
            return;
          }
          if (completed > probeTimeout) {
            _finish('Connection test timed out. Check the runtime and retry.');
            return;
          }
          final responseModel = provider is ModelResponseIdentityProvider
              ? readMetadata<String>(() => provider.completedResponseModel)
              : null;
          if (!current()) return;
          if (responseModel != null && responseModel != config.model) {
            _finish(
              'Connection test failed: the server reported a different model ID. Check the configured model ID and retry.',
            );
            return;
          }
          final successful = jsonFormat
              ? ModelFormatProbe.accepts(response.toString())
              : hasText;
          final firstTextLatency = firstText;
          final fitsPreset =
              config.model.length <= ModelTestObservation.maxPresetModelIdUnits;
          if (successful && firstTextLatency != null) {
            final metrics = provider is ModelMetricsProvider
                ? readMetadata<ModelRuntimeMetrics>(
                    () => provider.completedMetrics?.forCompletedResponse(
                      outputLimit: ModelTestObservation.outputTokens,
                    ),
                  )
                : null;
            if (!current()) return;
            final observedAt = readMetadata<DateTime>(() => _now().toUtc());
            if (!current() || observedAt == null) return;
            final observation = ModelTestObservation(
              jsonFormat: jsonFormat,
              profileNotes: testedNotes,
              observedAt: observedAt,
              firstTextMilliseconds: firstTextLatency.inMilliseconds,
              completedMilliseconds: completed.inMilliseconds,
              runtimeMetrics: metrics,
              responseModel: responseModel,
            );
            final validated = readMetadata<ModelTestObservation>(
              () => observation..validateCompletedTest(),
            );
            if (!current() || validated == null) return;
            // A matching ID can be valid for testing but too long for a preset.
            if (fitsPreset) {
              _pendingObservation = validated;
              _testedConfig = config;
            }
            runtimeMetrics = metrics;
          }
          final identity = responseModel == null
              ? 'Response model ID unavailable.'
              : 'Server-reported model ID: $responseModel. Loaded weights remain unverified.';
          final timing = successful && firstTextLatency != null
              ? ' Client-observed first text: ${firstTextLatency.inMilliseconds} ms; completed response: ${completed.inMilliseconds} ms. '
                    'Requested model ID: ${config.model}. $identity This observation is not saved automatically.'
              : '';
          _finish(
            (jsonFormat
                    ? successful
                          ? 'Draft connection returned the expected JSON object in one completed response. General schema and tool compatibility remain unverified. Settings are unchanged.'
                          : 'JSON format test failed: response did not match the expected JSON object. Response text is omitted. Check the model and retry; settings are unchanged.'
                    : hasText
                    ? 'Local server completed the connection test. Response text is omitted.'
                    : 'Connection test failed: the server returned no text. Check the model ID and runtime.') +
                timing +
                (successful && !fitsPreset
                    ? ' This result is temporary. Preset model IDs are limited to '
                          '${ModelTestObservation.maxPresetModelIdUnits} UTF-16 units.'
                    : ''),
          );
        },
      );
      if (!current()) {
        unawaited(_ignoreCleanup(subscription.cancel));
        return;
      }
      _subscription = subscription;
    } on FormatException {
      if (current()) {
        _finish(
          'Invalid connection settings. Use a local HTTP URL without credentials, query or fragment, a nonempty model ID and a supported chat token limit.',
        );
      }
    } catch (error) {
      if (current()) {
        _finish(
          _probeFailure(
            error,
            fallback: 'Connection test failed. Check the local server and model ID, then retry.',
          ),
        );
      }
    }
    await completion.future;
  }

  void Function() get stopTest {
    final request = _request;
    return () {
      if (request != _request || !testing || isDisposed) return;
      runtimeMetrics = null;
      _finish(
        'Connection test stopped. App connection closed; server-side inference may continue.',
      );
    };
  }

  void _finish(String message) {
    final finished = ++_request;
    final deadline = _deadline;
    final subscription = _subscription;
    final provider = _provider;
    final completion = _completion;
    _deadline = null;
    _subscription = null;
    _provider = null;
    _completion = null;
    busy = false;
    status = message;
    if (completion != null && !completion.isCompleted) completion.complete();
    // Detach and settle only the captured request before external cleanup can
    // reenter and start another test. Never publish old state over that test.
    deadline?.cancel();
    if (subscription != null) unawaited(_ignoreCleanup(subscription.cancel));
    if (provider != null) unawaited(_ignoreCleanup(provider.cancel));
    if (_request == finished) update();
  }

  Future<void> _ignoreCleanup(Future<void> Function() cleanup) async {
    try {
      await cleanup();
    } catch (_) {
      // Never render transport errors: they can contain private response text.
    }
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

  // Revoke immediately; superclass teardown waits only for own notifications.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    try {
      runtimeMetrics = null;
      _finish('Connection test closed.');
    } finally {
      _disposeNotifier();
    }
  }
}
