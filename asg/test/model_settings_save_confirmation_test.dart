// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/model_provider.dart';
import 'package:asg/models/model_profile_notes.dart';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/model_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const oldConfig = LocalModelConfig(model: 'old-model');
const newConfig = LocalModelConfig(model: 'new-model');
const oldPreset = ModelConnectionPreset(name: 'Saved', config: oldConfig);

class Records implements ConditionalRecordStorage {
  Records(this.durable, this.updateCache) : cache = Map.of(durable);
  final Map<String, String> durable, cache;
  final bool updateCache;
  bool loseAck = false, failBefore = false, loseGlobalAck = false;
  int writes = 0;
  @override
  String? getString(String key) => cache[key];
  @override
  Future<bool> setString(String key, String value) async {
    durable[key] = value;
    writes++;
    if (!loseGlobalAck || updateCache) cache[key] = value;
    if (loseGlobalAck) {
      loseGlobalAck = false;
      throw StateError('PRIVATE_GLOBAL_ACK');
    }
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('PRIVATE_CONFLICT');
    }
    authorize();
    if (failBefore) {
      failBefore = false;
      throw StateError('PRIVATE_BEFORE');
    }
    durable.addAll(updates);
    writes++;
    if (!loseAck || updateCache) cache.addAll(updates);
    if (loseAck) {
      loseAck = false;
      throw StateError('PRIVATE_ACK');
    }
  }
}

Future<Records> seed(bool updated) async {
  final r = Records({
    'unrelated': 'UNCHANGED',
    'working': 'UNCHANGED',
  }, updated);
  await ModelSettingsStore(r).save(oldConfig);
  await ModelSettingsStore(r).savePresets([oldPreset]);
  r.writes = 0;
  return r;
}

ModelSettingsController pureOwner(Records records) => ModelSettingsController(
  ModelSettingsStore(records),
  createProvider: (_) => throw StateError('No provider may be created'),
  inspectInventory: (_) => throw StateError('No inventory may be requested'),
);

class Probe implements ModelProvider {
  final output = StreamController<String>();
  int calls = 0, cancels = 0;
  @override
  Stream<String> generate(String prompt) {
    calls++;
    return output.stream;
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

void main() {
  for (final updated in [false, true]) {
    testWidgets(
      'active preset lost ACK ${updated ? 'updated' : 'stale'} cache shows unconfirmed save',
      (tester) async {
        final r = await seed(updated), before = <String, String>{};
        before.addAll(r.durable);
        await tester.pumpWidget(
          MaterialApp(
            home: ModelSettings(
              store: ModelSettingsStore(r),
              inspectInventory: (_) => throw StateError('No inventory'),
            ),
          ),
        );
        final ModelSettingsController controller =
            (tester.state(find.byType(ModelSettings)) as dynamic).controller;
        controller.selectPreset('Saved');
        final modelField = find.widgetWithText(
          TextField,
          'Exact server model ID',
        );
        final urlField = find.widgetWithText(TextField, 'Local API base URL');
        await tester.enterText(modelField, newConfig.model);
        await tester.enterText(urlField, newConfig.baseUrl);
        r.loseAck = true;
        await controller.savePreset('Saved', newConfig, replace: true);
        await tester.pumpAndSettle();
        final raw = r.durable[ModelSettingsStore.presetsKey]!;
        expect(r.durable, {...before, ModelSettingsStore.presetsKey: raw});
        expect(r.writes, 1);
        expect(controller.presets.single.config.model, 'old-model');
        expect(controller.selectedPreset, 'Saved');
        expect(
          tester.widget<TextField>(modelField).controller!.text,
          newConfig.model,
        );
        expect(
          tester.widget<TextField>(urlField).controller!.text,
          newConfig.baseUrl,
        );
        expect(
          ModelSettingsStore.decodePresets(raw).single.config.model,
          'new-model',
        );
        expect(controller.presetStatus, isNot(contains('PRIVATE')));
        final truthful =
            controller.presetStatus.contains('could not be confirmed') &&
            controller.presetStatus.contains('may already') &&
            controller.presetStatus.contains('before closing');
        await tester.pumpAndSettle();
        expect(find.text(controller.presetStatus), findsOneWidget);
        await controller.savePreset('Saved', newConfig, replace: true);
        expect(r.writes, 1);
        await tester.pumpWidget(const SizedBox());
        final freshRecords = Records(Map.of(r.durable), true);
        final fresh = pureOwner(freshRecords);
        expect(fresh.presets.single.config.model, 'new-model');
        expect(freshRecords.writes, 0);
        expect(fresh.selectedPreset, isNull);
        fresh.dispose();
        expect(truthful, isTrue);
      },
    );
    test(
      'global legacy setString lost ACK ${updated ? 'updated' : 'stale'} cache is unconfirmed',
      () async {
        final r = await seed(updated);
        final controller = pureOwner(r), before = Map.of(r.durable);
        r.loseGlobalAck = true;
        await controller.save(newConfig);
        expect(r.durable, {
          ...before,
          ModelSettingsStore.activeKey:
              r.durable[ModelSettingsStore.activeKey]!,
        });
        expect(r.writes, 1);
        expect(
          ModelSettingsStore(Records(Map.of(r.durable), true)).load().model,
          'new-model',
        );
        expect(controller.status, isNot(contains('PRIVATE')));
        final truthful =
            controller.status.contains('could not be confirmed') &&
            controller.status.contains('may already') &&
            controller.status.contains('before closing');
        controller.dispose();
        expect(truthful, isTrue);
      },
    );
  }
  test(
    'precommit preset failure retains draft and explicit retry confirms',
    () async {
      final r = await seed(true);
      final controller = pureOwner(r), before = Map.of(r.durable);
      controller.selectPreset('Saved');
      r.failBefore = true;
      await controller.savePreset('Saved', newConfig, replace: true);
      expect(r.durable, before);
      expect(r.writes, 0);
      expect(controller.presets.single.config.model, 'old-model');
      await controller.savePreset('Saved', newConfig, replace: true);
      expect(r.writes, 1);
      expect(controller.presets.single.config.model, 'new-model');
      expect(controller.presetStatus, contains('preset saved'));
      controller.dispose();
    },
  );
  test(
    'pending test observation retained after committed lost ACK without replay',
    () async {
      final r = await seed(true);
      const notes = ModelProfileNotes(revision: 'supplied-revision');
      await ModelSettingsStore(r).savePresets([
        const ModelConnectionPreset(
          name: 'Saved',
          config: oldConfig,
          profileNotes: notes,
        ),
      ]);
      r.writes = 0;
      final before = Map.of(r.durable), probe = Probe();
      var elapsed = Duration.zero, factories = 0;
      final c = ModelSettingsController(
        ModelSettingsStore(r),
        createProvider: (_) {
          factories++;
          return probe;
        },
        elapsed: () => elapsed,
      );
      try {
        c.selectPreset('Saved');
        final pending = c.test(oldConfig);
        elapsed = const Duration(milliseconds: 10);
        probe.output.add('supplied response');
        await Future<void>.delayed(Duration.zero);
        elapsed = const Duration(milliseconds: 20);
        await probe.output.close();
        await pending;
        expect(c.canSaveTestObservation(oldConfig), isTrue);
        r.loseAck = true;
        await c.saveTestObservation(oldConfig);
        final raw = r.durable[ModelSettingsStore.presetsKey]!;
        final stored = ModelSettingsStore.decodePresets(raw).single;
        expect(r.durable, {...before, ModelSettingsStore.presetsKey: raw});
        expect(r.writes, 1);
        expect(stored.testObservation, isNotNull);
        expect(stored.profileNotes!.revision, notes.revision);
        expect(c.presets.single.testObservation, isNull);
        expect(c.canSaveTestObservation(oldConfig), isTrue);
        expect(c.selectedPreset, 'Saved');
        expect(factories, 1);
        expect(probe.calls, 1);
        final truthful =
            c.presetStatus.contains('could not be confirmed') &&
            c.presetStatus.contains('may already') &&
            c.presetStatus.contains('before closing');
        await c.saveTestObservation(oldConfig);
        expect(r.writes, 1);
        expect(factories, 1);
        expect(probe.calls, 1);
        final fresh = pureOwner(Records(Map.of(r.durable), true));
        expect(
          fresh.presets.single.testObservation!.toJson(),
          stored.testObservation!.toJson(),
        );
        fresh.dispose();
        expect(truthful, isTrue);
      } finally {
        c.dispose();
        if (!probe.output.isClosed) await probe.output.close();
      }
    },
  );
}
