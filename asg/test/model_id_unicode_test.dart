// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Records implements RecordStorage {
  final values = <String, String>{};

  @override
  String? getString(String key) => values[key];

  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

void main() {
  Future<void> expectBlockedSettings(String raw) async {
    const key = ModelSettingsStore.activeKey;
    final records = _Records()..values[key] = raw;
    var providers = 0;
    final controller = AskController(
      AskStore(records),
      createProvider: (_) {
        providers++;
        throw StateError('Invalid settings reached provider');
      },
    )..load();
    addTearDown(controller.dispose);
    expect(controller.canSend, isTrue);
    final accepted = await controller.send('Question');
    expect(providers, 0);
    expect(accepted, isFalse);
    expect(ModelSettingsStore(records).load, throwsFormatException);
    expect(records.values, {key: raw});
    expect(controller.error, isNot(contains('private')));
  }

  test(
    'paired Unicode and percent-encoded paths retain their destination',
    () async {
      final settings = ModelSettingsStore(_Records());
      for (final path in ['\u{1f680}', '%F0%9F%9A%80']) {
        final config = LocalModelConfig(baseUrl: 'http://localhost/$path/v1');
        await settings.save(config);
        await settings.savePresets([
          ModelConnectionPreset(name: 'Local', config: config),
        ]);
        for (final saved in [
          settings.load(),
          settings.loadPresets().single.config,
        ]) {
          expect(saved.baseUrl, config.baseUrl);
          expect(
            saved.endpoint.resolve('chat/completions').toString(),
            'http://localhost/%F0%9F%9A%80/v1/chat/completions',
          );
        }
      }
    },
  );

  const request = ModelRequestProvenance(model: 'working', outputTokens: 512);
  for (final escape in [r'\ud800', r'\udfff']) {
    final id = jsonDecode('"before${escape}after"') as String;
    test('a lone $escape cannot overwrite working settings', () async {
      final records = _Records();
      final settings = ModelSettingsStore(records);
      await settings.save(const LocalModelConfig(model: 'working'));
      final original = records.getString(ModelSettingsStore.activeKey);
      final config = LocalModelConfig(model: id);
      await expectLater(settings.save(config), throwsFormatException);
      expect(records.getString(ModelSettingsStore.activeKey), original);
      expect(
        () => ModelRequestProvenance.fromConfig(config),
        throwsFormatException,
      );
    });

    test('Ask blocks saved $escape before recording or sending a question', () async {
      await expectBlockedSettings(
        '{"baseUrl":"http://127.0.0.1:8765/v1","model":"before${escape}after"}',
      );
    });

    test('Ask blocks a saved path with $escape and preserves the raw record', () async {
      await expectBlockedSettings(
        '{"baseUrl":"http://localhost/private/before${escape}after/v1","model":"working"}',
      );
    });

    final malformedPath = LocalModelConfig(
      baseUrl: 'http://localhost/private/$id/v1',
    );
    test('a path with $escape cannot become a different request URL', () {
      expect(
        () => malformedPath.endpoint.resolve('chat/completions').toString(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.toString(),
            'message',
            isNot(contains('private')),
          ),
        ),
      );
    });

    test('a path with $escape cannot replace active settings', () async {
      final records = _Records();
      final settings = ModelSettingsStore(records);
      await settings.save(const LocalModelConfig());
      final original = Map.of(records.values);
      await expectLater(settings.save(malformedPath), throwsFormatException);
      expect(records.values, original);
    });

    test(
      'a path with $escape blocks preset save and load without data loss',
      () async {
        final records = _Records();
        final settings = ModelSettingsStore(records);
        const working = LocalModelConfig();
        await settings.savePresets([
          const ModelConnectionPreset(name: 'Local', config: working),
        ]);
        const key = ModelSettingsStore.presetsKey;
        final original = records.values[key]!;
        await expectLater(
          settings.savePresets([
            ModelConnectionPreset(name: 'Local', config: malformedPath),
          ]),
          throwsFormatException,
        );
        expect(records.values[key], original);
        final raw = original.replaceFirst(
          working.baseUrl,
          'http://localhost/private/before${escape}after/v1',
        );
        records.values[key] = raw;
        expect(settings.loadPresets, throwsFormatException);
        expect(records.values[key], raw);
      },
    );

    for (final response in [false, true]) {
      final field = response ? 'responseModel' : 'model';
      test('invalid saved $field with $escape fails on read and write', () {
        final raw = jsonEncode({
          ...request.toJson(),
          'version': response ? 2 : 1,
          field: id,
        });
        expect(
          () => ModelRequestProvenance.fromJson(jsonDecode(raw)),
          throwsFormatException,
        );
        final invalid = ModelRequestProvenance(
          model: response ? request.model : id,
          responseModel: response ? id : null,
          outputTokens: request.outputTokens,
        );
        expect(invalid.toJson, throwsFormatException);
      });
    }

    test('optional response metadata with $escape is ignored', () {
      expect(request.withResponseModel(id).toJson(), request.toJson());
      final known = request.withResponseModel('known');
      expect(known.withResponseModel(id).responseModel, 'known');
    });
  }

  test(
    'valid pairs and whitespace round-trip exactly at the active ID limit',
    () async {
      final id = " ${'x' * 4092}\u{1f680} ";
      expect(id.length, 4096);
      final settings = ModelSettingsStore(_Records());
      await settings.save(LocalModelConfig(model: id));
      final saved = ModelRequestProvenance.fromConfig(settings.load())
          .withResponseModel(id);
      final restored = ModelRequestProvenance.fromJson(
        jsonDecode(jsonEncode(saved.toJson())),
      );
      expect(restored.model, id);
      expect(restored.responseModel, id);
      await expectLater(
        settings.save(LocalModelConfig(model: '${id}x')),
        throwsFormatException,
      );
      expect(request.withResponseModel('${id}x').responseModel, isNull);
    },
  );
}
