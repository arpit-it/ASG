// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int writes = 0;
  bool fail = false;
  Completer<void>? gate;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    await gate?.future;
    if (fail) return false;
    values[key] = value;
    return true;
  }
}

const old = LocalModelConfig(model: 'old'),
    next = LocalModelConfig(model: 'new');

class Fixture {
  final records = Records();
  late final ModelSettingsStore store;
  late final ModelSettingsController controller;
  Future<void> seed() async {
    store = ModelSettingsStore(records);
    await store.save(old);
    await store.savePresets([
      const ModelConnectionPreset(name: 'One', config: old),
    ]);
    controller = ModelSettingsController(
      store,
      createProvider: (_) => throw StateError('unexpected provider'),
    );
    controller.selectPreset('One');
    records.writes = 0;
  }

  Future<void> save(String action) => switch (action) {
    'active' => controller.save(next),
    'preset' => controller.savePreset('Two', next),
    _ => controller.removePreset(),
  };
}

class SuppliedProvider implements ModelProvider {
  final output = StreamController<String>();
  int cancellations = 0;
  @override
  Stream<String> generate(String prompt) => output.stream;
  @override
  Future<void> cancel() async {
    cancellations++;
  }
}

void main() {
  for (final action in ['active', 'preset', 'remove']) {
    test(
      '$action notification retirement refuses before storage dispatch',
      () async {
        final f = Fixture();
        await f.seed();
        final before = Map.of(f.records.values);
        final errors = <FlutterErrorDetails>[], previous = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          f.controller.addListener(f.controller.dispose);
          await f.save(action);
          expect((errors.length, f.records.writes), (0, 0));
          expect(f.records.values, before);
          expect(f.controller.isDisposed, true);
          f.controller.dispose();
        } finally {
          FlutterError.onError = previous;
          if (!f.controller.isDisposed) f.controller.dispose();
        }
      },
    );
    for (final failure in [false, true]) {
      test(
        '$action already admitted ${failure ? 'failure' : 'success'} stays historical after closure',
        () async {
          final f = Fixture();
          await f.seed();
          final before = Map.of(f.records.values);
          f.records.gate = Completer<void>();
          f.records.fail = failure;
          final pending = f.save(action);
          try {
            expect(f.records.writes, 1);
            f.controller.dispose();
            final status = f.controller.status,
                presetStatus = f.controller.presetStatus;
            f.records.gate!.complete();
            await pending;
            expect(f.controller.status, status);
            expect(f.controller.presetStatus, presetStatus);
            expect(f.records.writes, 1);
            expect(f.records.values['unrelated'], before['unrelated']);
            if (failure) {
              expect(f.records.values, before);
            } else if (action == 'active') {
              expect(f.store.load().model, 'new');
            } else {
              expect(
                f.store.loadPresets().map((p) => p.name),
                action == 'remove' ? <String>[] : ['One', 'Two'],
              );
            }
            if (!failure) {
              final allowed = action == 'active'
                  ? ModelSettingsStore.activeKey
                  : ModelSettingsStore.presetsKey;
              expect(
                {
                  for (final e in f.records.values.entries)
                    if (before[e.key] != e.value) e.key,
                },
                {allowed},
              );
              expect(
                {
                  for (final e in f.records.values.entries)
                    if (e.key != allowed) e.key: e.value,
                },
                {
                  for (final e in before.entries)
                    if (e.key != allowed) e.key: e.value,
                },
              );
            }
            expect(f.controller.presets.map((p) => p.name), ['One']);
          } finally {
            if (!f.records.gate!.isCompleted) f.records.gate!.complete();
            await pending;
            if (!f.controller.isDisposed) f.controller.dispose();
          }
        },
      );
    }
  }
  test(
    'retirement still settles and cancels original active supplied transport',
    () async {
      final records = Records(), provider = SuppliedProvider();
      final c = ModelSettingsController(
        ModelSettingsStore(records),
        createProvider: (_) => provider,
      );
      final pending = c.test(old);
      expect(c.testing, true);
      c.dispose();
      await pending;
      expect(provider.cancellations, 1);
      expect(c.status, 'Connection test closed.');
      expect(records.writes, 0);
      provider.output.add('late private response');
      await provider.output.close();
      expect(c.status, 'Connection test closed.');
      c.dispose();
      expect(provider.cancellations, 1);
    },
  );
}
