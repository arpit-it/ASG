// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import '../models/app_definition.dart';
import '../models/local_model_config.dart';
import '../models/model_request_provenance.dart';
import 'local_model.dart';
import 'model_provider.dart';
import 'model_settings_store.dart';
import 'record_storage.dart';
import 'local_application_actions.dart';
import '../models/generation_event.dart';
import 'streamed_summary.dart';

class ApplicationUpdate {
  const ApplicationUpdate(this.definition, this.summary, {this.modelRequest});
  final ModelRequestProvenance? modelRequest;
  final AppDefinition definition;
  final String summary;
}

class PrototypeEditsDisabled implements Exception {
  const PrototypeEditsDisabled();
}

class PrototypeConnectionUnconfirmed implements Exception {
  const PrototypeConnectionUnconfirmed();
}

class ApplicationEditor {
  ApplicationEditor({
    ProviderFactory? createProvider,
    this.allowBuiltInEdits = true,
  }) : _createProvider =
           createProvider ??
           ((config) => LocalModelProvider(config, maxTokens: outputTokens));
  static const outputTokens = 2048;
  final ProviderFactory _createProvider;
  final bool allowBuiltInEdits;
  ModelProvider? _provider;
  Completer<void>? _stopCheck;
  void Function()? _checkDispatch;

  // Keep the injected apply entry point. Only model-backed workspace edits
  // need a destination, and a session preset never depends on global settings.
  Future<ApplicationUpdate> applyInWorkspace(
    RecordStorage records,
    LocalModelConfig? selected,
    AppDefinition current,
    String instruction, {
    required bool Function() isActive,
    required void Function(GenerationEvent) onProgress,
  }) async {
    if (_checkDispatch != null || _stopCheck != null || _provider != null) {
      throw StateError('Editor is busy.');
    }
    final direct = _builtIn(current, instruction, onProgress);
    if (direct != null) return direct;

    const key = ModelSettingsStore.activeKey;
    final raw = selected == null ? records.getString(key) : null;
    final config = selected ?? ModelSettingsStore(records).load();
    void check() {
      if (!isActive() || (selected == null && records.getString(key) != raw)) {
        throw const PrototypeConnectionUnconfirmed();
      }
    }

    try {
      if (selected == null &&
          !config.disablePrototypeEdits &&
          records is ConditionalRecordStorage) {
        final stop = _stopCheck = Completer<void>();
        try {
          await Future.any([
            records.commitRecords(
              expected: {key: raw},
              updates: const {},
              authorize: check,
            ),
            stop.future,
          ]).timeout(const Duration(seconds: 15));
          if (stop.isCompleted) throw const PrototypeConnectionUnconfirmed();
        } catch (_) {
          throw const PrototypeConnectionUnconfirmed();
        } finally {
          _stopCheck = null;
        }
      }
      check();
      _checkDispatch = check;
      return await apply(config, current, instruction, onProgress: onProgress);
    } finally {
      _checkDispatch = null;
    }
  }

  ApplicationUpdate? _builtIn(
    AppDefinition current,
    String instruction,
    void Function(GenerationEvent)? onProgress,
  ) {
    if (!allowBuiltInEdits) return null;
    final direct = LocalApplicationActions().apply(current, instruction);
    if (direct == null) return null;
    onProgress?.call(const GenerationEvent.phase(GenerationPhase.applying));
    return ApplicationUpdate(direct.definition, direct.summary);
  }

  Future<ApplicationUpdate> apply(
    LocalModelConfig config,
    AppDefinition current,
    String instruction, {
    void Function(GenerationEvent)? onProgress,
  }) async {
    if (_stopCheck != null || _provider != null) {
      throw StateError('Editor is busy.');
    }
    final check = _checkDispatch;
    if (check == null) {
      final direct = _builtIn(current, instruction, onProgress);
      if (direct != null) return direct;
    }
    if (config.disablePrototypeEdits) {
      throw const PrototypeEditsDisabled();
    }
    // Prototype edits use their own fixed ceiling, independent of chat limits.
    final modelRequest = ModelRequestProvenance(
      model: config.model,
      outputTokens: outputTokens,
    );
    config.endpoint;
    modelRequest.validate();
    _provider = _createProvider(config);
    try {
      final compact = current.toJson();
      compact['elements'] = current.elements
          .map(
            (e) => e.toJson()
              ..removeWhere(
                (key, value) =>
                    value == '' ||
                    value is List && value.isEmpty ||
                    key == 'action' && e.kind != ElementKind.button,
              ),
          )
          .toList();
      final prompt =
          'Edit this app. Put summary FIRST. Return JSON only: {"summary":"brief description","edits":[...]}. '
          'Edits: {"op":"setTitle","value":"title"}, {"op":"setTheme","value":"indigo|green|orange|pink"}, '
          '{"op":"addElement","element":{"id":"unique_id","type":"heading|text|taskList|counter|notes|button","label":"text"}}, '
          '{"op":"removeElement","id":"existing_id"}, or {"op":"replaceElement","element":{...}}. '
          'Optional element fields: items (strings), value (string), action (message|increment|clear|addItem), target (element id). '
          'Current: ${jsonEncode(compact)}. Instruction: $instruction';
      final buffer = StringBuffer();
      final activeProvider = _provider!;
      if (activeProvider is StreamingModelProvider) {
        check?.call();
        await for (final event in activeProvider.generateEvents(prompt)) {
          if (event.text.isEmpty) {
            onProgress?.call(event);
          } else {
            buffer.write(event.text);
            onProgress?.call(
              GenerationEvent.text(streamedSummary(buffer.toString())),
            );
          }
        }
      } else {
        onProgress?.call(const GenerationEvent.phase(GenerationPhase.thinking));
        check?.call();
        await for (final chunk in activeProvider.generate(prompt)) {
          buffer.write(chunk);
          onProgress?.call(
            GenerationEvent.text(streamedSummary(buffer.toString())),
          );
        }
      }
      onProgress?.call(const GenerationEvent.phase(GenerationPhase.validating));
      final responseModel = activeProvider is ModelResponseIdentityProvider
          ? activeProvider.completedResponseModel
          : null;
      if (responseModel != null && responseModel != modelRequest.model) {
        throw const FormatException(
          'Prototype edit reported a different model ID.',
        );
      }
      var jsonText = buffer.toString().trim();
      if (jsonText.startsWith('```') && jsonText.endsWith('```')) {
        jsonText = jsonText
            .substring(jsonText.indexOf('\n') + 1, jsonText.lastIndexOf('```'))
            .trim();
      }
      final data = jsonDecode(jsonText) as Map<String, dynamic>;
      final definition = data.containsKey('edits')
          ? applyEdits(current, data['edits'])
          : AppDefinition.fromJson(data['app'] as Map<String, dynamic>);
      final summary = data['summary'];
      if (summary is! String ||
          summary.trim().isEmpty ||
          summary.length > 1000) {
        throw const FormatException(
          'Model did not return a valid update summary.',
        );
      }
      return ApplicationUpdate(
        definition,
        summary,
        modelRequest: modelRequest.withResponseModel(responseModel),
      );
    } finally {
      try {
        await _provider?.cancel();
      } finally {
        _provider = null;
      }
    }
  }

  AppDefinition applyEdits(AppDefinition current, Object? raw) {
    if (raw is! List || raw.isEmpty || raw.length > 24) {
      throw const FormatException('Invalid edit list.');
    }
    final data = current.toJson();
    final elements = List<Map<String, dynamic>>.from(
      current.elements.map((e) => e.toJson()),
    );
    for (final entry in raw) {
      final edit = Map<String, dynamic>.from(entry as Map);
      switch (edit['op']) {
        case 'setTitle':
          data['title'] = edit['value'];
        case 'setTheme':
          data['theme'] = edit['value'];
        case 'addElement':
          elements.add(Map<String, dynamic>.from(edit['element'] as Map));
        case 'replaceElement':
          final element = Map<String, dynamic>.from(edit['element'] as Map);
          final index = elements.indexWhere((e) => e['id'] == element['id']);
          if (index < 0) {
            throw const FormatException('Cannot replace a missing element.');
          }
          elements[index] = element;
        case 'removeElement':
          final index = elements.indexWhere((e) => e['id'] == edit['id']);
          if (index < 0) {
            throw const FormatException('Cannot remove a missing element.');
          }
          elements.removeAt(index);
        default:
          throw const FormatException('Unsupported application edit.');
      }
    }
    data['elements'] = elements;
    return AppDefinition.fromJson(data);
  }

  void cancel() {
    final stop = _stopCheck;
    if (stop != null && !stop.isCompleted) stop.complete();
    final provider = _provider;
    if (provider == null) return;
    // Entry-point cancellation must not expose provider cleanup errors or wait.
    // The request's awaited finalization still reports failure to its owner.
    unawaited(Future<void>.sync(provider.cancel).catchError((Object _) {}));
  }
}
