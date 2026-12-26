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

class LegacyRecords implements RecordStorage {
  LegacyRecords(this.durable, this.updateCache) : cache = Map.of(durable);
  final Map<String, String> durable, cache;
  final bool updateCache;
  bool loseGlobalAck = false;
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
}

class Records extends LegacyRecords implements ModelSettingsRecoveryStorage {
  Records(super.durable, super.updateCache);
  bool loseAck = false, failBefore = false;
  Completer<void>? gate;
  void Function()? afterCommit;

  @override
  String? rawModelSettingsForRecovery() => cache[ModelSettingsStore.activeKey];

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (gate != null) await gate!.future;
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
    afterCommit?.call();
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

ModelSettingsController pureOwner(RecordStorage records) =>
    ModelSettingsController(
      ModelSettingsStore(records),
      createProvider: (_) => throw StateError('No provider may be created'),
      inspectInventory: (_) =>
          throw StateError('No inventory may be requested'),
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
  const active = ModelSettingsStore.activeKey;
  const restricted = LocalModelConfig(
    model: 'newer',
    disablePrototypeEdits: true,
  );

  for (final empty in [true, false]) {
    test(
      'an older settings dialog cannot replace a newer connection, empty=$empty',
      () async {
        final records = empty
            ? Records({'other': 'keep'}, true)
            : await seed(true);
        final older = pureOwner(records), newer = pureOwner(records);
        addTearDown(older.dispose);
        addTearDown(newer.dispose);
        final initial = older.initial;
        expect(newer.initial.model, initial.model);
        await newer.save(restricted);
        final saved = Map.of(records.durable);
        await older.save(newConfig);
        expect(records.durable, saved);
        expect(records.writes, 1);
        expect(older.status, contains('could not be confirmed'));
        expect(older.status, isNot(contains('PRIVATE')));
        expect(ModelSettingsStore(records).load().disablePrototypeEdits, true);
        expect(older.initial.model, initial.model);
      },
    );
  }

  testWidgets(
    'a legacy settings dialog keeps its draft after another owner saves',
    (tester) async {
      final records = LegacyRecords((await seed(true)).durable, true);
      final store = ModelSettingsStore(records);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ModelSettings(store: store)),
        ),
      );
      final model = find.widgetWithText(TextField, 'Exact server model ID');
      await tester.enterText(model, 'my-draft-model');
      await store.save(restricted);
      final saved = Map.of(records.durable);
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(records.durable, saved);
      expect(records.writes, 1);
      expect(
        tester.widget<TextField>(model).controller!.text,
        'my-draft-model',
      );
      expect(find.textContaining('could not be confirmed'), findsOneWidget);
      expect(store.load().disablePrototypeEdits, true);
    },
  );

  test(
    'changed durable bytes behind the same decoded cache refuse a stale save',
    () async {
      final records = await seed(false);
      final c = pureOwner(records);
      addTearDown(c.dispose);
      expect(c.initial.model, oldConfig.model);
      records.durable[active] = ' ${records.durable[active]}';
      final saved = Map.of(records.durable);
      await c.save(newConfig);
      expect(records.durable, saved);
      expect(records.writes, 0);
      expect(c.status, contains('Reopen'));
      expect(c.status, isNot(contains('PRIVATE')));
    },
  );

  test('only confirmed writes advance the baseline, including after explicit recovery', () async {
    final records = Records({
      active: 'PRIVATE_UNREADABLE',
      'other': 'keep',
    }, true);
    final c = pureOwner(records);
    addTearDown(c.dispose);
    c.initial;
    expect(await c.recoverSettings(c.prepareSettingsRecovery()!), true);
    expect(c.initial.disablePrototypeEdits, true);
    final backup = Map.of(records.durable)..remove(active);
    records.failBefore = true;
    await c.save(oldConfig);
    expect(records.writes, 1);
    expect(c.status, contains('could not be confirmed'));
    expect(c.initial.disablePrototypeEdits, true);
    await c.save(oldConfig);
    expect(c.initial.model, oldConfig.model);
    await c.save(newConfig);
    expect(c.status, contains('Settings saved'));
    expect(c.initial.model, newConfig.model);
    expect(records.writes, 3);
    expect(Map.of(records.durable)..remove(active), backup);
  });

  test('a later update before acknowledgment is never adopted as this dialog’s own save', () async {
    final records = await seed(true);
    final c = pureOwner(records);
    addTearDown(c.dispose);
    expect(c.initial.model, oldConfig.model);
    final other = LegacyRecords({}, true);
    await ModelSettingsStore(other).save(restricted);
    records.afterCommit = () {
      records.cache.addAll(other.cache);
      records.durable.addAll(other.cache);
    };
    await c.save(newConfig);
    records.afterCommit = null;
    expect(c.status, contains('Settings saved'));
    final saved = Map.of(records.durable);
    await c.save(oldConfig);
    expect(records.durable, saved);
    expect(records.writes, 1);
    expect(c.status, contains('Reopen'));
  });

  test(
    'closing before conditional admission revokes a pending global save',
    () async {
      final records = await seed(true);
      final c = pureOwner(records);
      final before = Map.of(records.durable);
      final gate = records.gate = Completer<void>();
      final pending = c.save(newConfig);
      c.dispose();
      final status = c.status;
      gate.complete();
      await pending;
      expect(records.writes, 0);
      expect(records.durable, before);
      expect(c.status, status);
    },
  );

  for (final action in [
    'add',
    'replace',
    'remove',
    'notes',
    'save test',
    'remove test',
  ]) {
    test(
      'closing before conditional admission revokes preset $action',
      () async {
        final records = await seed(true);
        final store = ModelSettingsStore(records);
        final probe = Probe();
        final c = ModelSettingsController(store, createProvider: (_) => probe);
        c.selectPreset('Saved');
        if (action == 'save test' || action == 'remove test') {
          final testRequest = c.test(oldConfig);
          probe.output.add('supplied response');
          await probe.output.close();
          await testRequest;
          expect(c.canSaveTestObservation(oldConfig), isTrue);
          if (action == 'remove test') {
            await c.saveTestObservation(oldConfig);
            expect(c.canRemoveTestObservation, isTrue);
          }
        }
        final before = Map.of(records.durable);
        final writes = records.writes;
        final gate = records.gate = Completer<void>();
        final pending = switch (action) {
          'add' => c.savePreset('Another', newConfig),
          'replace' => c.savePreset('Saved', newConfig, replace: true),
          'remove' => c.removePreset(),
          'notes' => c.saveProfileNotes(
            oldConfig,
            const ModelProfileNotes(revision: 'new'),
          ),
          'save test' => c.saveTestObservation(oldConfig),
          _ => c.removeTestObservation(),
        };
        expect(c.busy, isTrue);
        c.dispose();
        final status = c.presetStatus;
        gate.complete();
        await pending;
        expect(records.writes, writes);
        expect(records.durable, before);
        expect(records.cache, before);
        expect(c.presetStatus, status);
      },
    );
  }

  test('closing after admission keeps the committed preset removal', () async {
    final records = await seed(true);
    final c = pureOwner(records);
    c.selectPreset('Saved');
    final status = c.presetStatus;
    records.afterCommit = c.dispose;
    await c.removePreset();
    expect(records.writes, 1);
    expect(ModelSettingsStore(records).loadPresets(), isEmpty);
    expect(c.presets.single.name, 'Saved');
    expect(c.presetStatus, status);
  });

  for (final updated in [false, true]) {
    test(
      'a transactional lost acknowledgment cannot replay the global save, updated=$updated',
      () async {
        final records = await seed(updated);
        final c = pureOwner(records);
        addTearDown(c.dispose);
        expect(c.initial.model, oldConfig.model);
        records.loseAck = true;
        await c.save(newConfig);
        final saved = Map.of(records.durable);
        expect(
          ModelSettingsStore(Records(saved, true)).load().model,
          newConfig.model,
        );
        expect(c.status, contains('may already'));
        expect(c.status, isNot(contains('PRIVATE')));
        expect(c.initial.model, oldConfig.model);
        await c.save(newConfig);
        await c.save(restricted);
        expect(records.durable, saved);
        expect(records.writes, 1);
        expect(c.status, contains('Reopen'));
      },
    );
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
        final r = LegacyRecords((await seed(updated)).durable, updated);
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
