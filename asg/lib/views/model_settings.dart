// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/asg_worker.dart';
import '../services/model_provider.dart';
import '../services/model_settings_store.dart';
import '../controllers/model_settings_controller.dart';

import '../models/local_model_config.dart';
import '../models/model_profile_notes.dart';
import '../models/model_format_probe.dart';
import 'model_runtime_metrics_view.dart';
import 'model_profile_notes_fields.dart';
import 'model_test_observation_view.dart';
import 'model_profile_comparison.dart';

class ModelSettings extends StatefulWidget {
  const ModelSettings({
    super.key,
    required this.store,
    this.inspectInventory,
    this.createProvider,
  });
  final ModelSettingsStore store;
  final ProviderFactory? createProvider;
  final Future<String> Function(LocalModelConfig)? inspectInventory;
  @override
  State<ModelSettings> createState() => _ModelSettingsState();
}

class _ModelSettingsState extends State<ModelSettings> {
  late final controller = ModelSettingsController(
    widget.store,
    createProvider: widget.createProvider,
    inspectInventory: widget.inspectInventory,
  );
  late final initial = controller.initial;
  late final url = TextEditingController(text: initial.baseUrl);
  late final model = TextEditingController(text: initial.model);
  final presetName = TextEditingController();
  final profileFields = List.generate(6, (_) => TextEditingController());
  ModelProfileNotes? get profileNotes {
    final notes = ModelProfileNotes(
      revision: profileFields[0].text.trim(),
      license: profileFields[1].text.trim(),
      architecture: profileFields[2].text.trim(),
      quantization: profileFields[3].text.trim(),
      backend: profileFields[4].text.trim(),
      contextTokens: ModelProfileNotes.parseContextDraft(profileFields[5].text),
    );
    return notes.isEmpty ? null : notes;
  }

  void restoreNotes(ModelProfileNotes? notes) {
    final values = [
      notes?.revision ?? '',
      notes?.license ?? '',
      notes?.architecture ?? '',
      notes?.quantization ?? '',
      notes?.backend ?? '',
      notes?.contextTokens?.toString() ?? '',
    ];
    for (var i = 0; i < profileFields.length; i++) {
      profileFields[i].text = values[i];
    }
  }

  late int chatOutputTokens = initial.chatOutputTokens;
  late bool disablePrototypeEdits = initial.disablePrototypeEdits;
  LocalModelConfig get config => LocalModelConfig(
    baseUrl: url.text.trim(),
    // Surrounding spaces can be part of the exact server ID.
    model: model.text,
    chatOutputTokens: chatOutputTokens,
    disablePrototypeEdits: disablePrototypeEdits,
  );
  int? get fixedChatOutputTokens {
    if (!LocalModelConfig.isValidModelId(model.text)) return null;
    try {
      return config.checkpointChat ? null : chatOutputTokens;
    } on FormatException {
      // A partially entered endpoint has no known output policy yet.
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    controller.addListener(refresh);
    lastUrl = url.text;
    lastModel = model.text;
    url.addListener(connectionTextChanged);
    model.addListener(connectionTextChanged);
  }

  late String lastUrl = url.text;
  late String lastModel = model.text;

  void connectionTextChanged() {
    if (lastUrl == url.text && lastModel == model.text) return;
    lastUrl = url.text;
    lastModel = model.text;
    controller.connectionDraftChanged();
  }

  // A dismissed route can remain mounted throughout its exit animation.
  bool get _currentDialog =>
      mounted && ModalRoute.of(context)?.isCurrent == true;

  VoidCallback _dialogAction(VoidCallback action) => () {
    if (_currentDialog) action();
  };

  Future<void> recoverSettings() async {
    if (!_currentDialog) return;
    final raw = controller.prepareSettingsRecovery();
    if (raw == null) return;
    void answer(BuildContext dialog, bool accepted) {
      if (!dialog.mounted || ModalRoute.of(dialog)?.isCurrent != true) return;
      Navigator.pop(dialog, accepted);
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Recover unreadable settings?'),
        content: const Text(
          'Keep an exact local backup of the unreadable record and replace it '
          'with the default local connection settings. Model-assisted prototype '
          'edits will be disabled. This does not start, test or download a model.',
        ),
        actions: [
          TextButton(
            onPressed: () => answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => answer(context, true),
            child: const Text('Keep backup and recover'),
          ),
        ],
      ),
    );
    if (!_currentDialog || confirmed != true) return;
    if (!await controller.recoverSettings(raw) || !mounted) return;
    final restored = controller.initial;
    setState(() {
      lastUrl = restored.baseUrl;
      lastModel = restored.model;
      url.text = restored.baseUrl;
      model.text = restored.model;
      chatOutputTokens = restored.chatOutputTokens;
      disablePrototypeEdits = restored.disablePrototypeEdits;
    });
  }

  final _statusKey = GlobalKey();
  bool _wasTesting = false;

  void refresh() {
    if (!mounted) return;
    final finished = _wasTesting && !controller.testing;
    _wasTesting = controller.testing;
    setState(() {});
    if (!finished) return;

    // The test buttons stay visible while the result can be far below the fold.
    final result = controller.status;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_currentDialog || controller.busy || controller.status != result) {
        return;
      }
      final target = _statusKey.currentContext;
      if (target != null) unawaited(Scrollable.ensureVisible(target));
    });
  }

  @override
  void dispose() {
    controller.removeListener(refresh);
    controller.dispose();
    url.dispose();
    model.dispose();
    presetName.dispose();
    for (final field in profileFields) {
      field.dispose();
    }
    super.dispose();
  }

  bool get canEditPreference =>
      mounted && !controller.busy && !controller.settingsLoadFailed;

  void changePrototypeEdits(bool disabled) {
    if (!canEditPreference) return;
    setState(() => disablePrototypeEdits = disabled);
  }

  // Even restoring the same preset retires the controls for the prior draft.
  int _presetRestore = 0;

  VoidCallback _draftAction(VoidCallback action) {
    final restore = _presetRestore;
    return _dialogAction(() {
      if (restore == _presetRestore) action();
    });
  }

  ValueChanged<T> _draftChange<T>(ValueChanged<T> change) {
    final restore = _presetRestore;
    return (value) {
      if (_currentDialog && restore == _presetRestore) change(value);
    };
  }

  VoidCallback? _saveObservationAction() {
    if (!controller.canSaveTestObservation(config)) return null;
    final save = controller.saveTestObservation;
    return presetAction(() => save(config));
  }

  VoidCallback? presetAction(VoidCallback action) {
    final selected = controller.selectedPreset;
    final target = controller.presets
        .where((p) => p.name == selected)
        .firstOrNull;
    if (target == null) return null;
    return _draftAction(() {
      if (controller.selectedPreset != selected ||
          !controller.presets.any((p) => identical(p, target))) {
        return;
      }
      action();
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Local model connection'),
    content: SizedBox(
      width: 540,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(AsgWorker.description),
          const SizedBox(height: 8),
          const Text(
            'Connect to a local server that supports /v1/chat/completions. '
            'In the macOS app, open Set up runtime to choose or download a model. '
            'ASG can restart it automatically after a verified launch with an absolute Python path.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: url,
            enabled: !controller.busy && !controller.settingsLoadFailed,
            decoration: const InputDecoration(labelText: 'Local API base URL'),
          ),
          TextField(
            controller: model,
            enabled: !controller.busy && !controller.settingsLoadFailed,
            decoration: const InputDecoration(
              labelText: 'Exact server model ID',
            ),
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            title: const Text('Disable model-assisted prototype edits'),
            value: disablePrototypeEdits,
            onChanged: canEditPreference
                ? _draftChange(changePrototypeEdits)
                : null,
          ),
          DropdownButtonFormField<int>(
            key: ValueKey(chatOutputTokens),
            initialValue: chatOutputTokens,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Fixed output tokens'),
            items: LocalModelConfig.chatTokenOptions
                .map(
                  (value) =>
                      DropdownMenuItem(value: value, child: Text('$value')),
                )
                .toList(),
            onChanged: !canEditPreference
                ? null
                : _draftChange<int?>((value) {
                    if (canEditPreference && value != null) {
                      controller.connectionDraftChanged();
                      setState(() => chatOutputTokens = value);
                    }
                  }),
          ),
          const Text(
            'On managed Qwen, Ask and project chat request the remaining checkpoint context. '
            'This limit applies to other chat connections. '
            'ASG uses the saved limit for imported project advisory questions you approve. '
            'Connection tests, source edits and repairs use separate limits.',
          ),
          const SizedBox(height: 16),
          const Text(
            'On Android Emulator, use 10.0.2.2 instead of 127.0.0.1 to reach this Mac. Physical phones need a separate secured connection; it is not configured here.',
          ),
          const SizedBox(height: 16),
          const Text('Saved connection presets'),
          DropdownButton<String>(
            value: controller.selectedPreset,
            hint: const Text('Restore a preset into draft'),
            isExpanded: true,
            items: controller.presets
                .map(
                  (p) => DropdownMenuItem(
                    value: p.name,
                    child: Text(p.name, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged:
                controller.busy ||
                    controller.presetsLoadFailed ||
                    controller.settingsLoadFailed
                ? null
                : _draftChange<String?>((name) {
                    if (name == null) return;
                    final restored = controller.selectPreset(name);
                    if (restored == null) return;
                    setState(() {
                      _presetRestore++;
                      url.text = restored.baseUrl;
                      model.text = restored.model;
                      chatOutputTokens = restored.chatOutputTokens;
                      disablePrototypeEdits = restored.disablePrototypeEdits;
                      presetName.text = name;
                      restoreNotes(
                        controller.presets
                            .firstWhere((p) => p.name == name)
                            .profileNotes,
                      );
                    });
                  }),
          ),
          TextField(
            controller: presetName,
            enabled:
                !controller.busy &&
                !controller.presetsLoadFailed &&
                !controller.settingsLoadFailed,
            decoration: InputDecoration(
              labelText: 'New preset name',
              counter: PresetLengthCounter(controller: presetName, limit: 64),
            ),
          ),
          ModelProfileNotesFields(
            fields: profileFields,
            chatOutputTokens: fixedChatOutputTokens,
            enabled:
                !controller.busy &&
                !controller.presetsLoadFailed &&
                !controller.settingsLoadFailed,
          ),
          OutlinedButton(
            onPressed: controller.canSaveProfileNotes(config)
                ? presetAction(
                    () => controller.saveProfileNotes(config, profileNotes),
                  )
                : null,
            child: const Text('Save profile notes only'),
          ),
          const Text(
            'Select a preset with matching connection fields to update or clear its notes. This keeps its saved historical test. Blank notes remove the notes only; active settings are unchanged.',
          ),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed:
                    controller.busy ||
                        controller.presetsLoadFailed ||
                        controller.settingsLoadFailed
                    ? null
                    : _draftAction(
                        () => controller.savePreset(
                          presetName.text,
                          config,
                          profileNotes: profileNotes,
                        ),
                      ),
                child: const Text('Save new preset'),
              ),
              OutlinedButton(
                onPressed:
                    controller.busy ||
                        controller.presetsLoadFailed ||
                        controller.settingsLoadFailed ||
                        controller.selectedPreset == null
                    ? null
                    : presetAction(
                        () => controller.savePreset(
                          controller.selectedPreset!,
                          config,
                          replace: true,
                          profileNotes: profileNotes,
                        ),
                      ),
                child: const Text('Replace selected'),
              ),
              TextButton(
                onPressed:
                    controller.busy ||
                        controller.presetsLoadFailed ||
                        controller.settingsLoadFailed ||
                        controller.selectedPreset == null
                    ? null
                    : presetAction(controller.removePreset),
                child: const Text('Remove selected'),
              ),
            ],
          ),
          Text(controller.presetStatus),
          const Text(
            'After a successful test, explicitly save its observation to a selected '
            'preset with the same connection draft. Replacing a preset clears its '
            'historical observation. Only the latest saved test is retained.',
          ),
          OutlinedButton(
            onPressed: _saveObservationAction(),
            child: const Text('Save test observation to selected preset'),
          ),
          OutlinedButton(
            onPressed: controller.canRemoveTestObservation
                ? presetAction(controller.removeTestObservation)
                : null,
            child: const Text('Remove saved test observation only'),
          ),
          for (final preset in controller.presets)
            if (preset.name == controller.selectedPreset)
              ModelTestObservationView(preset: preset),
          if (!controller.presetsLoadFailed)
            ModelProfileComparison(presets: controller.presets),
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: controller.busy || controller.settingsLoadFailed
                ? null
                : _draftAction(() => controller.inspectInventory(config)),
            child: const Text('Inspect draft model ID'),
          ),
          if (controller.inventoryStatus != null)
            Text(controller.inventoryStatus!),
          const SizedBox(height: 16),
          const Text(ModelSettingsController.requestLimits),
          const SizedBox(height: 8),
          const Text(ModelFormatProbe.guidance),
          const SizedBox(height: 8),
          const Text(ModelSettingsController.timingGuidance),
          const SizedBox(height: 16),
          SelectableText(controller.status, key: _statusKey),
          if (controller.settingsLoadFailed) ...[
            if (!controller.store.supportsRecovery)
              const Text(
                'Recovery requires storage that can retain a backup and replace settings together. This storage connection cannot do that; saved bytes are preserved.',
              ),
            OutlinedButton(
              onPressed: controller.canRecoverSettings ? recoverSettings : null,
              child: const Text('Recover unreadable settings'),
            ),
          ],
          if (controller.runtimeMetrics case final metrics?)
            ModelRuntimeMetricsView(metrics: metrics),
          if (controller.busy) const LinearProgressIndicator(),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _dialogAction(() => Navigator.pop(context)),
        child: const Text('Close'),
      ),
      if (controller.testing)
        OutlinedButton(
          onPressed: controller.stopTest,
          child: const Text('Stop test'),
        ),
      OutlinedButton(
        onPressed: controller.busy || controller.settingsLoadFailed
            ? null
            : _draftAction(() => controller.test(config)),
        child: const Text('Test model'),
      ),
      OutlinedButton(
        onPressed: controller.busy || controller.settingsLoadFailed
            ? null
            : _draftAction(() => controller.test(config, jsonFormat: true)),
        child: const Text('Test JSON format'),
      ),
      FilledButton(
        onPressed: controller.busy || controller.settingsLoadFailed
            ? null
            : _draftAction(() => controller.save(config)),
        child: const Text('Save'),
      ),
    ],
  );
}
