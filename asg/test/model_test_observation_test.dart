// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/model_test_observation.dart';
import 'package:asg/models/model_runtime_metrics.dart';
import 'package:asg/models/model_profile_notes.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/views/model_test_observation_view.dart';
import 'package:asg/views/model_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'model_connection_presets_test.dart' show PresetRecords;
import 'model_runtime_metrics_test.dart' show completionProvider;
import 'model_settings_controller_test.dart' show Probe;

const config = LocalModelConfig(model: 'requested', chatOutputTokens: 512);
final observedAt = DateTime.utc(2026, 11, 2, 10);
ModelTestObservation observation({bool json = false}) => ModelTestObservation(
  jsonFormat: json,
  observedAt: observedAt,
  firstTextMilliseconds: 50,
  completedMilliseconds: 100,
);

class _IdentityProbe extends Probe implements ModelResponseIdentityProvider {
  @override
  String? completedResponseModel;
}

class _MetricsProbe extends _IdentityProbe implements ModelMetricsProvider {
  _MetricsProbe(this.completedMetrics);
  @override
  final ModelRuntimeMetrics completedMetrics;
}

class _InterruptedProbe extends _IdentityProbe implements ModelMetricsProvider {
  _InterruptedProbe(this.metrics, this.interrupt);
  final bool metrics;
  final void Function() interrupt;

  @override
  String? get completedResponseModel {
    if (!metrics) interrupt();
    return config.model;
  }

  @override
  ModelRuntimeMetrics? get completedMetrics {
    if (metrics) interrupt();
    return null;
  }
}

void main() {
  late PresetRecords records;
  late ModelSettingsStore store;
  late ModelSettingsController controller;
  late _IdentityProbe probe;
  late Duration elapsed;
  setUp(() async {
    records = PresetRecords();
    store = ModelSettingsStore(records);
    probe = _IdentityProbe();
    elapsed = Duration.zero;
    controller = ModelSettingsController(
      store,
      createProvider: (_) => probe,
      elapsed: () => elapsed,
      now: () => observedAt,
    );
    await controller.savePreset('Selected', config);
    controller.selectPreset('Selected');
  });
  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });
  Future<void> complete({
    bool json = false,
    LocalModelConfig draft = config,
  }) async {
    final pending = controller.test(draft, jsonFormat: json);
    elapsed += const Duration(milliseconds: 50);
    probe.output.add(json ? '{"asg_probe":"ok"}' : 'private answer');
    await Future<void>.delayed(Duration.zero);
    elapsed += const Duration(milliseconds: 50);
    await probe.output.close();
    await pending;
  }

  test('an exact 256-unit ID still saves its completed observation', () async {
    final id = "${'m' * 254}\u{1f680}";
    final draft = LocalModelConfig(model: id);
    await controller.savePreset('Limit', draft);
    controller.selectPreset('Limit');
    probe.completedResponseModel = id;
    await complete(draft: draft);
    expect(controller.canSaveTestObservation(draft), isTrue);
    await controller.saveTestObservation(draft);
    final saved = store.loadPresets().singleWhere((p) => p.name == 'Limit');
    expect(saved.testObservation?.responseModel, id);
  });

  for (final json in [false, true]) {
    test(
      'completed probe distinguishes returned and absent ID json=$json',
      () async {
        final before = Map.of(records.values);
        final writes = records.writes;
        for (final reported in [config.model, null]) {
          probe = _IdentityProbe()..completedResponseModel = reported;
          await complete(json: json);
          final result = controller.status;
          expect(
            'Requested model ID: requested.'.allMatches(result),
            hasLength(1),
          );
          expect(
            result.contains('Server-reported model ID: requested.'),
            reported != null,
          );
          expect(
            result.contains('Response model ID unavailable.'),
            reported == null,
          );
          expect(result, isNot(contains('private answer')));
          expect(result, isNot(contains('asg_probe')));
          expect(records.values, before);
          expect(records.writes, writes);
        }
      },
    );
    for (final length in [257, 4096]) {
      final id = 'm' * length;
      final active = LocalModelConfig(model: id, chatOutputTokens: 512);
      for (final matches in [true, false]) {
        test(
          'active-only ID length=$length matches=$matches json=$json',
          () async {
            await complete();
            await controller.saveTestObservation(config);
            await store.save(active);
            final previous = Map.of(records.values);
            final writes = records.writes;

            probe = _IdentityProbe()
              ..completedResponseModel = matches ? id : '${id.substring(1)}x';
            await complete(json: json, draft: store.load());
            expect(controller.busy, isFalse);
            expect(controller.canSaveTestObservation(active), isFalse);
            expect(controller.canSaveTestObservation(config), isFalse);
            await controller.saveTestObservation(active);
            expect(records.values, previous);
            expect(records.writes, writes);
            if (matches) {
              expect(
                controller.status,
                contains(
                  json
                      ? 'expected JSON object in one completed response'
                      : 'completed the connection test',
                ),
              );
              expect(controller.status, contains('Requested model ID: $id.'));
              expect(controller.status, contains('256'));
              expect(controller.status, contains('temporary'));
              expect(controller.status, contains('completed response: 100 ms'));
              expect(controller.status, isNot(contains('private answer')));
            } else {
              expect(controller.status, contains('different model ID'));
            }

            probe = _IdentityProbe()..completedResponseModel = config.model;
            await complete(json: json);
            expect(controller.canSaveTestObservation(config), isTrue);
            await controller.saveTestObservation(config);
            expect(
              store.loadPresets().single.testObservation?.responseModel,
              config.model,
            );
          },
        );
      }
    }

    test(
      'unsavable observation time preserves history and permits retry json=$json',
      () async {
        await complete();
        await controller.saveTestObservation(config);
        final writes = records.writes;
        final previous = Map.of(records.values);
        controller.dispose();
        var time = DateTime.utc(1969);
        controller = ModelSettingsController(
          store,
          createProvider: (_) => probe,
          elapsed: () => elapsed,
          now: () => time,
        );
        controller.selectPreset('Selected');
        probe = _IdentityProbe();
        await complete(json: json);
        expect(controller.busy, isFalse);
        expect(controller.canSaveTestObservation(config), isFalse);
        expect(controller.status, contains('failed'));
        expect(controller.status, isNot(contains('private answer')));
        await controller.saveTestObservation(config);
        expect(records.writes, writes);
        expect(records.values, previous);
        time = DateTime.utc(1970);
        probe = _IdentityProbe();
        await complete(json: json);
        expect(controller.canSaveTestObservation(config), isTrue);
        await controller.saveTestObservation(config);
        expect(store.loadPresets().single.testObservation!.observedAt, time);
      },
    );
  }

  for (final json in [false, true]) {
    test(
      'late probe completion times out and permits retry json=$json',
      () async {
        final saved = records.values[ModelSettingsStore.presetsKey];
        final pending = controller.test(config, jsonFormat: json);
        probe.output.add(json ? '{"asg_probe":"ok"}' : 'private answer');
        await Future<void>.delayed(Duration.zero);
        elapsed +=
            ModelSettingsController.probeTimeout +
            const Duration(microseconds: 1);
        await probe.output.close();
        await pending;
        expect(controller.status, contains('timed out'));
        expect(controller.runtimeMetrics, isNull);
        expect(controller.canSaveTestObservation(config), isFalse);
        expect(records.values[ModelSettingsStore.presetsKey], saved);
        probe = _IdentityProbe();
        await complete(json: json);
        expect(controller.canSaveTestObservation(config), isTrue);
      },
    );
  }

  for (final metrics in [false, true]) {
    for (final stop in [true, false]) {
      test('metadata interruption metrics=$metrics stop=$stop', () async {
        final saved = records.values[ModelSettingsStore.presetsKey];
        probe = _InterruptedProbe(metrics, () {
          if (stop) {
            controller.stopTest();
          } else {
            throw StateError('private diagnostic');
          }
        });
        await complete();
        expect(controller.status, contains(stop ? 'stopped' : 'failed'));
        expect(controller.status, isNot(contains('private diagnostic')));
        expect(controller.busy, isFalse);
        expect(controller.canSaveTestObservation(config), isFalse);
        expect(records.values[ModelSettingsStore.presetsKey], saved);
        probe = _IdentityProbe();
        await complete();
        expect(controller.canSaveTestObservation(config), isTrue);
      });
    }
  }

  for (final invalidCount in [true, false]) {
    test(
      'provider metrics permit explicit save invalidCount=$invalidCount',
      () async {
        final before = records.values[ModelSettingsStore.presetsKey];
        probe = _MetricsProbe(
          ModelRuntimeMetrics(
            promptTokens: 12,
            completionTokens: invalidCount ? 257 : 2,
            tokensPerSecond: double.nan,
            peakMemoryGb: 4.5,
          ),
        )..completedResponseModel = config.model;
        await complete();
        expect(records.values[ModelSettingsStore.presetsKey], before);
        expect(controller.canSaveTestObservation(config), isTrue);
        await controller.saveTestObservation(config);
        final saved = store.loadPresets().single.testObservation;
        expect(saved?.responseModel, config.model);
        for (final metrics in [
          controller.runtimeMetrics,
          saved!.runtimeMetrics,
        ]) {
          if (invalidCount) {
            expect(metrics, isNull);
          } else {
            expect(metrics?.promptTokens, 12);
            expect(metrics?.completionTokens, 2);
            expect(metrics?.peakMemoryGb, 4.5);
            expect(metrics?.tokensPerSecond, isNull);
          }
        }
      },
    );
  }

  for (final streaming in [false, true]) {
    for (final (json, explicitError, limit, expected) in [
      (false, false, null, 'failed'),
      (true, false, null, 'failed'),
      (true, true, null, 'failed'),
      (false, false, 'input_ceiling', 'input token limit'),
      (true, false, 'context_budget', 'context limit'),
    ]) {
      test(
        'preserves saved evidence until retry streaming=$streaming json=$json error=$explicitError limit=$limit',
        () async {
          await complete(json: !json);
          await controller.saveTestObservation(config);
          final saved = Map.of(records.values);
          final writes = records.writes;
          controller.dispose();
          var retry = false;
          final reason = streaming ? 'tool_calls' : 'content_filter';
          controller = ModelSettingsController(
            store,
            createProvider: (draft) => completionProvider(
              draft,
              streaming: streaming,
              finish: {
                'finish_reason': retry || explicitError || limit != null
                    ? 'stop'
                    : reason,
              },
              explicitError: explicitError && !retry,
              metadata: {
                if (!retry && limit != null) ...{
                  'code': 'request_token_limit',
                  'reason': limit,
                },
              },
              text: json ? '{"asg_probe":"ok"}' : 'private response',
            ),
          )..selectPreset('Selected');

          await controller.test(config, jsonFormat: json);
          expect(controller.status, contains(expected));
          expect(controller.status, isNot(contains(reason)));
          expect(controller.status, isNot(contains('private')));
          expect(controller.runtimeMetrics, isNull);
          expect(controller.canSaveTestObservation(config), isFalse);
          await controller.saveTestObservation(config);
          expect(records.values, saved);
          expect(records.writes, writes);

          retry = true;
          await controller.test(config, jsonFormat: json);
          expect(controller.canSaveTestObservation(config), isTrue);
          expect(controller.runtimeMetrics?.promptTokens, 17);
          expect(records.values, saved);
          await controller.saveTestObservation(config);
          final updated = store.loadPresets().single.testObservation;
          expect(updated?.jsonFormat, json);
          expect(updated?.responseModel, config.model);
          expect(updated?.runtimeMetrics?.promptTokens, 17);
          expect(records.writes, writes + 1);
        },
      );
    }
  }

  test('mismatched response preserves a saved observation', () async {
    await store.savePresets([
      ModelConnectionPreset(
        name: 'Selected',
        config: config,
        testObservation: observation(),
      ),
    ]);
    final saved = records.values[ModelSettingsStore.presetsKey];
    probe.completedResponseModel = 'different-model';

    await complete(json: true);

    expect(controller.status, contains('different model ID'));
    expect(controller.canSaveTestObservation(config), isFalse);
    expect(records.values[ModelSettingsStore.presetsKey], saved);
  });

  test('test-time notes survive edits, failed save retry and reopen', () async {
    const notes = ModelProfileNotes(
      revision: 'before-test',
      license: 'MPL-2.0',
      architecture: 'Qwen',
      quantization: '4-bit',
      backend: 'MLX',
      contextTokens: 8192,
    );
    await controller.saveProfileNotes(config, notes);
    await complete();
    await controller.saveProfileNotes(
      config,
      const ModelProfileNotes(revision: 'after-test'),
    );
    records.fail = true;
    await controller.saveTestObservation(config);
    expect(store.loadPresets().single.testObservation, isNull);
    records.fail = false;
    await controller.saveTestObservation(config);
    final saved = ModelSettingsStore(records).loadPresets().single;
    expect(saved.profileNotes!.revision, 'after-test');
    expect(saved.testObservation!.profileNotes!.toJson(), notes.toJson());
    await controller.saveProfileNotes(config, null);
    final cleared = store.loadPresets().single;
    expect(cleared.profileNotes, isNull);
    expect(cleared.testObservation!.profileNotes!.toJson(), notes.toJson());
  });
  test('a retained save cannot follow a test to a new preset', () async {
    await complete();
    final retained = controller.saveTestObservation;
    await controller.savePreset('Copy', config);
    final writes = records.writes;
    await retained(config);
    expect(records.writes, writes);
    expect(store.loadPresets().last.testObservation, isNull);

    await controller.saveTestObservation(config);
    expect(store.loadPresets().last.testObservation, isNotNull);
    expect(store.loadPresets().first.testObservation, isNull);
  });

  test('a confirmed copy receives its own explicit observation', () async {
    await store.save(const LocalModelConfig(model: 'active'));
    await controller.saveProfileNotes(
      config,
      const ModelProfileNotes(revision: 'original'),
    );
    final original = store.loadPresets().single.toJson();
    records.held = Completer<void>();
    final seen = <(bool, int, String?)>[];
    void observe() => seen.add((
      controller.busy,
      controller.presets.length,
      controller.selectedPreset,
    ));
    controller.addListener(observe);
    final saving = controller.savePreset(
      ' Copy ',
      config,
      profileNotes: const ModelProfileNotes(revision: 'copy'),
    );
    expect(controller.selectedPreset, 'Selected');
    records.held!.complete();
    await saving;
    controller.removeListener(observe);
    expect(seen, [(true, 1, 'Selected'), (false, 2, 'Copy')]);

    await complete();
    expect(store.loadPresets().last.testObservation, isNull);
    expect(controller.canSaveTestObservation(config), isTrue);
    await controller.saveTestObservation(config);
    final saved = store.loadPresets();
    expect(saved.first.toJson(), original);
    expect(saved.last.testObservation?.profileNotes?.revision, 'copy');
    expect(store.load().model, 'active');
  });

  test('unselected or unmatched draft cannot inherit preset notes', () async {
    await controller.saveProfileNotes(
      config,
      const ModelProfileNotes(revision: 'unrelated'),
    );
    controller.selectedPreset = null;
    await complete();
    controller.selectedPreset = 'Selected';
    await controller.saveTestObservation(config);
    expect(store.loadPresets().single.testObservation!.profileNotes, isNull);
    probe = _IdentityProbe();
    const other = LocalModelConfig(model: 'different');
    final pending = controller.test(other);
    probe.output.add('done');
    await probe.output.close();
    await pending;
    await controller.savePreset('Different', other);
    expect(controller.selectedPreset, 'Different');
    expect(store.loadPresets().last.testObservation, isNull);
    expect(controller.canSaveTestObservation(other), isTrue);
    await controller.saveTestObservation(other);
    expect(store.loadPresets().last.testObservation!.profileNotes, isNull);
  });
  test('legacy and damaged snapshots never infer current notes', () async {
    final legacy = observation().toJson();
    expect(ModelTestObservation.fromJson(legacy).profileNotes, isNull);
    for (final bad in [
      null,
      {},
      {'revision': 'incomplete'},
      {...const ModelProfileNotes().toJson(), 'contextTokens': 8192.5},
      // Some encoders write whole doubles as valid integer JSON tokens.
      if (jsonEncode(8192.0) != jsonEncode(8192))
        {...const ModelProfileNotes().toJson(), 'contextTokens': 8192.0},
      {...const ModelProfileNotes().toJson(), 'revision': 'bad\nvalue'},
      {...const ModelProfileNotes().toJson(), 'revision': 'bad\uDC00'},
      {...const ModelProfileNotes().toJson(), 'verified': true},
    ]) {
      final raw = jsonEncode({
        'version': 1,
        'presets': [
          {
            ...const ModelConnectionPreset(
              name: 'Selected',
              config: config,
            ).toJson(),
            'testObservation': {...legacy, 'profileNotes': bad},
          },
        ],
      });
      records.values[ModelSettingsStore.presetsKey] = raw;
      final broken = ModelSettingsController(store);
      expect(broken.presetsLoadFailed, isTrue);
      await broken.savePreset('Selected', config, replace: true);
      expect(records.values[ModelSettingsStore.presetsKey], raw);
      broken.dispose();
    }
  });

  for (final json in [false, true]) {
    test(
      'explicit ${json ? 'JSON' : 'text'} save retains metadata only',
      () async {
        final original = records.values[ModelSettingsStore.presetsKey];
        await complete(json: json);
        expect(records.values[ModelSettingsStore.presetsKey], original);
        expect(controller.canSaveTestObservation(config), isTrue);
        await controller.saveTestObservation(config);
        final reopened = ModelSettingsStore(records).loadPresets().single;
        expect(
          reopened.testObservation!.toJson(),
          observation(json: json).toJson(),
        );
        expect(reopened.config.model, 'requested');
        expect(store.load().model, const LocalModelConfig().model);
        final raw = records.values[ModelSettingsStore.presetsKey]!;
        for (final private in ['private answer', 'asg_probe', 'prompt']) {
          expect(raw, isNot(contains(private)));
        }
      },
    );
  }
  test(
    'remove only history preserves notes, other presets and active settings',
    () async {
      const notes = ModelProfileNotes(revision: 'pinned', contextTokens: 4096);
      await controller.savePreset(
        'Selected',
        config,
        replace: true,
        profileNotes: notes,
      );
      await controller.savePreset(
        'Other',
        const LocalModelConfig(model: 'other'),
      );
      controller.selectPreset('Selected');
      await complete();
      await controller.saveTestObservation(config);
      final active = (
        store.load().baseUrl,
        store.load().model,
        store.load().chatOutputTokens,
      );
      final other = controller.presets.last.toJson();
      expect(controller.canRemoveTestObservation, isTrue);
      await controller.removeTestObservation();
      final reopened = ModelSettingsController(ModelSettingsStore(records));
      addTearDown(reopened.dispose);
      final selected = reopened.presets.first;
      expect(selected.testObservation, isNull);
      expect(
        (
          selected.config.baseUrl,
          selected.config.model,
          selected.config.chatOutputTokens,
        ),
        (config.baseUrl, config.model, config.chatOutputTokens),
      );
      expect(selected.profileNotes!.toJson(), notes.toJson());
      expect(reopened.presets.last.toJson(), other);
      expect((
        store.load().baseUrl,
        store.load().model,
        store.load().chatOutputTokens,
      ), active);
      expect(controller.selectedPreset, 'Selected');
      expect(controller.canRemoveTestObservation, isFalse);
      expect(controller.canSaveTestObservation(config), isFalse);
      await controller.saveTestObservation(config);
      expect(store.loadPresets().first.testObservation, isNull);
      expect(probe.cancelled, isTrue);
    },
  );
  test(
    'remove failure retains history and pending result for save-only retry',
    () async {
      await complete();
      await controller.saveTestObservation(config);
      final original = records.values[ModelSettingsStore.presetsKey];
      records.fail = true;
      await controller.removeTestObservation();
      expect(records.values[ModelSettingsStore.presetsKey], original);
      expect(controller.presets.single.testObservation, isNotNull);
      expect(controller.canRemoveTestObservation, isTrue);
      expect(controller.canSaveTestObservation(config), isTrue);
      records.fail = false;
      await controller.removeTestObservation();
      expect(store.loadPresets().single.testObservation, isNull);
      expect(controller.canSaveTestObservation(config), isFalse);
    },
  );
  test(
    'remove refuses stale or corrupt storage without overwriting it',
    () async {
      await complete();
      await controller.saveTestObservation(config);
      await store.savePresets([
        const ModelConnectionPreset(name: 'External', config: config),
      ]);
      final external = records.values[ModelSettingsStore.presetsKey];
      await controller.removeTestObservation();
      expect(records.values[ModelSettingsStore.presetsKey], external);
      expect(controller.presets.single.testObservation, isNotNull);
      records.values[ModelSettingsStore.presetsKey] = '{broken';
      await controller.removeTestObservation();
      expect(records.values[ModelSettingsStore.presetsKey], '{broken');
      final reopened = ModelSettingsController(store);
      addTearDown(reopened.dispose);
      expect(reopened.canRemoveTestObservation, isFalse);
    },
  );
  test(
    'remove gates busy writes, tests, missing selection and disposal',
    () async {
      await complete();
      await controller.saveTestObservation(config);
      records.held = Completer<void>();
      final pending = controller.removeTestObservation();
      expect(controller.busy, isTrue);
      expect(controller.canRemoveTestObservation, isFalse);
      await controller.removeTestObservation();
      expect(controller.selectPreset('Selected'), isNull);
      expect(controller.presets.single.testObservation, isNotNull);
      controller.dispose();
      records.held!.complete();
      await pending;
      expect(controller.presets.single.testObservation, isNotNull);
      expect(store.loadPresets().single.testObservation, isNull);
      expect(controller.canRemoveTestObservation, isFalse);
    },
  );
  test(
    'active inference and selection without history refuse removal',
    () async {
      expect(controller.canRemoveTestObservation, isFalse);
      await controller.removeTestObservation();
      await complete();
      await controller.saveTestObservation(config);
      controller.selectedPreset = null;
      expect(controller.canRemoveTestObservation, isFalse);
      controller.selectedPreset = 'Selected';
      probe = _IdentityProbe();
      final pending = controller.test(config);
      final original = records.values[ModelSettingsStore.presetsKey];
      await controller.removeTestObservation();
      expect(records.values[ModelSettingsStore.presetsKey], original);
      controller.stopTest();
      await pending;
      await controller.removeTestObservation();
      expect(store.loadPresets().single.testObservation, isNull);
    },
  );
  for (final json in [false, true]) {
    testWidgets('retained Save cannot attach a later test json=$json', (
      tester,
    ) async {
      var requests = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ModelSettings(
              store: store,
              createProvider: (_) {
                requests++;
                probe = _IdentityProbe();
                return probe;
              },
            ),
          ),
        ),
      );
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged!('Selected');
      await tester.pumpAndSettle();

      VoidCallback button(String label) => tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
          .onPressed!;
      const saveLabel = 'Save test observation to selected preset';
      Future<void> runTest(bool jsonFormat) async {
        button(jsonFormat ? 'Test JSON format' : 'Test model')();
        probe.output.add(jsonFormat ? '{"asg_probe":"ok"}' : 'ok');
        await probe.output.close();
        await tester.pumpAndSettle();
      }

      await runTest(false);
      final stale = button(saveLabel);
      await runTest(json);
      final current = button(saveLabel);
      expect(requests, 2);
      final writes = records.writes;
      stale();
      await tester.pumpAndSettle();
      expect(records.writes, writes);
      expect(store.loadPresets().single.testObservation, isNull);

      records.fail = true;
      current();
      await tester.pumpAndSettle();
      expect(records.writes, writes + 1);
      expect(store.loadPresets().single.testObservation, isNull);
      records.fail = false;
      current();
      await tester.pumpAndSettle();
      expect(store.loadPresets().single.testObservation?.jsonFormat, json);
      expect(requests, 2);
    });
  }
  test('failed save retains pending observation for save-only retry', () async {
    await complete();
    final original = records.values[ModelSettingsStore.presetsKey];
    records.fail = true;
    await controller.saveTestObservation(config);
    expect(controller.presetStatus, contains('could not be confirmed'));
    expect(controller.presets.single.testObservation, isNull);
    expect(records.values[ModelSettingsStore.presetsKey], original);
    expect(controller.canSaveTestObservation(config), isTrue);
    records.fail = false;
    await controller.saveTestObservation(config);
    expect(store.loadPresets().single.testObservation, isNotNull);
  });
  test(
    'exact draft/preset matching, edits and restores gate attachment',
    () async {
      await complete();
      for (final different in [
        const LocalModelConfig(model: 'different', chatOutputTokens: 512),
        const LocalModelConfig(
          baseUrl: 'http://localhost:9999',
          model: 'requested',
          chatOutputTokens: 512,
        ),
        const LocalModelConfig(model: 'requested', chatOutputTokens: 1024),
      ]) {
        expect(controller.canSaveTestObservation(different), isFalse);
        await controller.saveTestObservation(different);
      }
      expect(store.loadPresets().single.testObservation, isNull);
      controller.connectionDraftChanged();
      expect(controller.canSaveTestObservation(config), isFalse);
      probe = _IdentityProbe();
      await complete();
      controller.selectPreset('Selected');
      expect(controller.canSaveTestObservation(config), isFalse);
      await controller.savePreset('Other', const LocalModelConfig());
      controller.selectPreset('Other');
      probe = _IdentityProbe();
      await complete();
      expect(controller.canSaveTestObservation(config), isFalse);
    },
  );
  test(
    'failed, empty, malformed JSON and stopped tests cannot save old success',
    () async {
      await complete();
      for (final failure in ['empty', 'json', 'error', 'stop']) {
        probe = _IdentityProbe();
        final pending = controller.test(config, jsonFormat: failure == 'json');
        expect(controller.canSaveTestObservation(config), isFalse);
        if (failure == 'stop') {
          controller.stopTest();
        } else if (failure == 'error') {
          probe.output.addError(StateError('private diagnostics'));
        } else {
          probe.output.add(failure == 'json' ? '{"wrong":true}' : '  ');
        }
        await probe.output.close();
        await pending;
        expect(controller.canSaveTestObservation(config), isFalse);
        await controller.saveTestObservation(config);
      }
      expect(store.loadPresets().single.testObservation, isNull);
    },
  );
  test(
    'busy save blocks changes and publishes only after durable write',
    () async {
      await complete();
      records.held = Completer<void>();
      final pending = controller.saveTestObservation(config);
      expect(controller.busy, isTrue);
      expect(controller.presets.single.testObservation, isNull);
      expect(controller.canSaveTestObservation(config), isFalse);
      controller.connectionDraftChanged();
      expect(controller.selectPreset('Selected'), isNull);
      await controller.removePreset();
      records.held!.complete();
      await pending;
      expect(controller.presets.single.testObservation, isNotNull);
    },
  );
  test(
    'concurrent preset updates and corruption preserved without overwrite',
    () async {
      await complete();
      await store.savePresets([
        const ModelConnectionPreset(name: 'External', config: config),
      ]);
      final external = records.values[ModelSettingsStore.presetsKey];
      await controller.saveTestObservation(config);
      expect(records.values[ModelSettingsStore.presetsKey], external);
      records.values[ModelSettingsStore.presetsKey] = '{broken';
      await controller.saveTestObservation(config);
      expect(records.values[ModelSettingsStore.presetsKey], '{broken');
      expect(controller.presets.single.testObservation, isNull);
      final reopened = ModelSettingsController(store);
      expect(reopened.presetsLoadFailed, isTrue);
      expect(reopened.canSaveTestObservation(config), isFalse);
      reopened.dispose();
    },
  );
  test(
    'replacement clears historical observation and removal deletes it',
    () async {
      await complete();
      await controller.saveTestObservation(config);
      await controller.savePreset('Selected', config, replace: true);
      expect(store.loadPresets().single.testObservation, isNull);
      await controller.saveTestObservation(config);
      expect(store.loadPresets().single.testObservation, isNotNull);
      await controller.removePreset();
      expect(store.loadPresets(), isEmpty);
    },
  );
  test('disposal suppresses activation after pending write', () async {
    await complete();
    records.held = Completer<void>();
    final pending = controller.saveTestObservation(config);
    controller.dispose();
    records.held!.complete();
    await pending;
    expect(controller.presets.single.testObservation, isNull);
    expect(controller.canSaveTestObservation(config), isFalse);
  });
  test(
    'strict additive schema preserves legacy and rejects malformed metadata',
    () {
      final legacy = const ModelConnectionPreset(
        name: 'Legacy',
        config: config,
      ).toJson();
      expect(ModelConnectionPreset.fromJson(legacy).testObservation, isNull);
      for (final bad in [
        null,
        {...observation().toJson(), 'kind': 'verified'},
        {...observation().toJson(), 'outputTokens': 512},
        {...observation().toJson(), 'completedMilliseconds': 49},
        {...observation().toJson(), 'firstTextMilliseconds': -1},
        {...observation().toJson(), 'completedMilliseconds': 30001},
        {...observation().toJson(), 'observedAt': '2026-11-02'},
        {
          ...observation().toJson(),
          'observedAt': '2026-11-02T10:00:00.000+00:00',
        },
        {...observation().toJson(), 'response': 'private'},
        {...observation().toJson(), 'firstTextMilliseconds': 50.5},
        // Some encoders write whole doubles as valid integer JSON tokens.
        if (jsonEncode(50.0) != jsonEncode(50))
          {...observation().toJson(), 'firstTextMilliseconds': 50.0},
      ]) {
        expect(
          () => ModelSettingsStore.decodePresets(
            jsonEncode({
              'version': 1,
              'presets': [
                {...legacy, 'testObservation': bad},
              ],
            }),
          ),
          throwsFormatException,
        );
      }
    },
  );
  testWidgets('historical selected-preset view is honest at 320px 2x', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await complete(json: true);
      await controller.saveTestObservation(config);
    });
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(body: ModelSettings(store: store)),
      ),
    );
    final dropdown = find.byType(DropdownButton<String>);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Selected').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(ModelTestObservationView));
    await tester.pumpAndSettle();
    expect(find.text('Saved historical test · Selected'), findsOneWidget);
    expect(
      find.textContaining('Requested model ID: requested'),
      findsOneWidget,
    );
    expect(find.textContaining('expected JSON sentinel'), findsOneWidget);
    expect(find.text(ModelTestObservation.guidance), findsOneWidget);
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(
        OutlinedButton,
        'Save test observation to selected preset',
      ),
    );
    expect(button.onPressed, isNull);
    final remove = find.widgetWithText(
      OutlinedButton,
      'Remove saved test observation only',
    );
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text('Saved historical test · Selected'), findsNothing);
    expect(store.loadPresets().single.testObservation, isNull);
    expect(store.loadPresets().single.config.model, 'requested');
    expect(tester.widget<OutlinedButton>(remove).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });
}
