// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/app_definition.dart';
import '../models/chat_message.dart';
import '../models/project.dart';
import '../models/model_connection_preset.dart';
import '../models/generation_event.dart';
import '../services/application_store.dart';
import '../services/application_editor.dart';
import '../services/model_settings_store.dart';
import '../services/record_storage.dart';
import 'base_controller.dart';

class AppWorkspaceController extends BaseController {
  AppWorkspaceController(
    this.project, {
    Future<ApplicationStore> Function()? openStore,
    ApplicationEditor? editor,
  }) : _openStore = openStore ?? ApplicationStore.open,
       _editor = editor ?? ApplicationEditor();
  final StudioProject project;
  final Future<ApplicationStore> Function() _openStore;
  final ApplicationEditor _editor;
  ApplicationStore? _store;
  RecordStorage? get records => _store?.records;
  ApplicationSnapshot? _state;
  String? _stateRecord;
  AppDefinition? _runtimeDefinition;
  Future<bool>? _interactionWrite;
  bool get savingInteractions => _interactionWrite != null;
  bool get hasUnsavedInteractions => _runtimeDefinition != null;

  Future<void> recordRuntimeState(AppDefinition value) async {
    if (_busy || isDisposed || _state == null) return;
    _runtimeDefinition = value;
    await saveInteractions();
  }

  Future<bool> saveInteractions() {
    final active = _interactionWrite;
    if (active != null) return active;
    final future = _flushInteractions().whenComplete(() {
      _interactionWrite = null;
      update();
    });
    _interactionWrite = future;
    update();
    return future;
  }

  Future<bool> _flushInteractions() async {
    while (_runtimeDefinition != null) {
      final definition = _runtimeDefinition!;
      final current = _state;
      final store = _store;
      if (current == null || store == null) return false;
      try {
        final snapshot = ApplicationSnapshot(
          definition,
          current.messages,
          current.revision,
        );
        final record = await store.saveExpected(
          project.id,
          snapshot,
          expectedRecord: _stateRecord,
        );
        _stateRecord = record;
        _state = snapshot;
        if (identical(_runtimeDefinition, definition)) {
          _runtimeDefinition = null;
        }
        _error = null;
      } catch (_) {
        if (!isDisposed) {
          _error =
              'Preview changes are not saved. Check local storage and Retry saving '
              'before leaving this project. Your pending preview changes remain available.';
        }
        return false;
      }
    }
    return true;
  }

  AppDefinition? get definition => _runtimeDefinition ?? _state?.definition;
  List<ChatMessage> get messages => List.unmodifiable(_state?.messages ?? []);
  int get revision => _state?.revision ?? 0;
  GenerationPhase _phase = GenerationPhase.idle;
  GenerationPhase get phase => _phase;
  String _draftResponse = '';
  String get draftResponse => _draftResponse;
  String? _pendingInstruction;
  String? get pendingInstruction => _pendingInstruction;
  bool _cancelRequested = false;
  void cancelGeneration() {
    if (!_busy) return;
    _cancelRequested = true;
    _phase = GenerationPhase.cancelling;
    _editor.cancel();
    update();
  }

  bool _busy = false;
  bool get busy => _busy;
  String? _error;
  String? get error => _error;
  ModelConnectionPreset? _connectionPreset;
  ModelConnectionPreset? get connectionPreset => _connectionPreset;
  List<ModelConnectionPreset> _presets = const [];
  List<ModelConnectionPreset> get presets => List.unmodifiable(_presets);
  String? presetError;
  bool get canChooseConnection =>
      _state != null &&
      _store != null &&
      !busy &&
      !savingInteractions &&
      !hasUnsavedInteractions &&
      !isDisposed;

  void refreshPresets() {
    if (!canChooseConnection) return;
    try {
      _presets = ModelSettingsStore(_store!.records).loadPresets();
      presetError = null;
    } catch (_) {
      _presets = const [];
      presetError = 'Connection presets could not be loaded. Current prototype connection and saved data are unchanged.';
    }
    update();
  }

  /// Explicit workspace-session choice; completed requests retain provenance.
  void choosePreset(ModelConnectionPreset? preset) {
    if (!canChooseConnection ||
        (preset != null && !_presets.contains(preset))) {
      return;
    }
    _connectionPreset = preset;
    update();
  }

  Future<void> load() async {
    try {
      final store = await _openStore();
      final loaded = store.loadForUpdate(project);
      if (isDisposed) return;
      _store = store;
      _state = loaded.state;
      _stateRecord = loaded.record;
      _error = null;
      refreshPresets();
    } catch (_) {
      if (!isDisposed) {
        _error =
            'Application could not be restored. Check local storage and reopen '
            'the project to retry. Saved records have not been replaced.';
      }
    }
    update();
  }

  Future<bool> apply(String instruction) async {
    final text = instruction.trim();
    final store = _store;
    if (_busy ||
        _state == null ||
        store == null ||
        text.isEmpty ||
        isDisposed) {
      return false;
    }
    _busy = true;
    _cancelRequested = false;
    _phase = GenerationPhase.applying;
    update();
    if (!await saveInteractions() || isDisposed || _cancelRequested) {
      _busy = false;
      _phase = GenerationPhase.idle;
      update();
      return false;
    }
    final current = _state!;
    final expectedRecord = _stateRecord;
    _phase = GenerationPhase.thinking;
    _draftResponse = '';
    _pendingInstruction = text;
    _error = null;
    update();
    try {
      if (_cancelRequested || isDisposed) return false;
      final change = await _editor.applyInWorkspace(
        store.records,
        _connectionPreset?.config,
        _runtimeDefinition ?? current.definition,
        text,
        isActive: () => !_cancelRequested && !isDisposed,
        onProgress: (event) {
          if (isDisposed || _cancelRequested) return;
          _phase = event.phase;
          if (event.text.isNotEmpty) _draftResponse = event.text;
          update();
        },
      );
      if (_cancelRequested) return false;
      if (isDisposed) return false;
      final updated = ApplicationSnapshot(change.definition, [
        ...current.messages,
        ChatMessage(role: 'user', content: text),
        ChatMessage(
          role: 'assistant',
          content: change.summary,
          modelRequest: change.modelRequest,
        ),
      ], current.revision + 1);
      _phase = GenerationPhase.applying;
      update();
      final record = await store.saveExpected(
        project.id,
        updated,
        expectedRecord: expectedRecord,
        authorize: () {
          if (_cancelRequested || isDisposed) {
            throw StateError('Application update was cancelled.');
          }
        },
      );
      if (isDisposed) return false;
      _state = updated;
      _stateRecord = record;
      _runtimeDefinition = null;
      return true;
    } on PrototypeConnectionUnconfirmed {
      if (!isDisposed && !_cancelRequested) {
        _error =
            'The saved model connection could not be confirmed. '
            'Reopen ASG and review your settings before retrying. '
            'Your last working version is unchanged.';
      }
      return false;
    } on PrototypeEditsDisabled {
      if (!isDisposed) {
        _error =
            'Model-assisted prototype edits are disabled for this connection. '
            'Use a built-in edit or change the connection in Settings.';
      }
      return false;
    } catch (_) {
      if (!isDisposed) {
        _error = _cancelRequested
            ? 'Generation cancelled. Your last working version is unchanged.'
            : 'Update could not be applied. Your last working version is unchanged. '
                  'Check the model connection and local storage, then retry the instruction.';
      }
      return false;
    } finally {
      _busy = false;
      _phase = GenerationPhase.idle;
      _pendingInstruction = null;
      _draftResponse = '';
      update();
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    try {
      super.dispose();
    } finally {
      _editor.cancel();
    }
  }
}
