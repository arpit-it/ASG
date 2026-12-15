// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/runtime_host.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int writes = 0;
  bool fail = false, stale = false;
  final cache = <String, String>{};
  @override
  String? getString(String key) => cache[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    if (!fail || !stale) cache[key] = value;
    if (fail) throw StateError('PRIVATE_ACK');
    return true;
  }
}

class SuppliedHost implements RuntimeHost {
  int scans = 0, unexpected = 0;
  @override
  bool get supported => true;
  @override
  bool get working => false;
  @override
  bool get ownsProcess => false;
  @override
  bool get loading => false;
  @override
  Stream<String> get events => const Stream.empty();
  @override
  Future<List<ModelCandidate>> scan(String path) async {
    scans++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected runtime effect');
  }
}

class SuppliedConnection extends RuntimeConnection {
  SuppliedConnection()
    : super(
        client: MockClient((_) => throw StateError('No HTTP request allowed')),
      );
  int checks = 0, closes = 0;
  @override
  Future<RuntimeHealth> check(LocalModelConfig config) async {
    checks++;
    return RuntimeHealth(ready: true, detail: 'supplied', model: config.model);
  }

  @override
  void close() {
    closes++;
    super.close();
  }
}

const setup = RuntimeSetup(
  python: '/supplied/python',
  modelPath: '/supplied/model',
);
const config = LocalModelConfig(model: 'supplied-model');

class Fixture {
  final records = Records(),
      host = SuppliedHost(),
      connection = SuppliedConnection();
  late final RuntimeSetupController controller;
  Future<void> seed() async {
    await RuntimeSetupStore(records).save(const RuntimeSetup());
    await ModelSettingsStore(records).save(const LocalModelConfig());
    records.writes = 0;
    controller = RuntimeSetupController(
      store: RuntimeSetupStore(records),
      modelStore: ModelSettingsStore(records),
      host: host,
      connection: connection,
      createProvider: (_) => throw StateError('No provider allowed'),
    );
  }

  Future<void> action(String kind) => switch (kind) {
    'save' => controller.saveSetup(setup),
    _ => controller.connect(config),
  };
}

void main() {
  for (final kind in ['save', 'connect']) {
    for (final stale in [false, true]) {
      test('$kind unconfirmed save stale=$stale', () async {
        final f = Fixture();
        await f.seed();
        final before = Map.of(f.records.values);
        f.records.fail = true;
        f.records.stale = stale;
        try {
          await f.action(kind);
          expect(f.controller.error, contains('could not be confirmed'));
          expect(f.controller.error, contains('may already have been saved'));
          expect(f.controller.error, contains('before closing'));
          expect(f.controller.error, isNot(contains('PRIVATE')));
          expect(f.records.writes, 1);
          expect(f.host.scans, 0);
          expect(f.host.unexpected, 0);
          expect(f.connection.checks, kind == 'connect' ? 1 : 0);
          expect(f.controller.setup.modelPath, const RuntimeSetup().modelPath);
          expect(
            f.controller.connectionConfig.model,
            const LocalModelConfig().model,
          );
          final key = kind == 'save'
              ? 'studio.runtimeSetup.v1'
              : 'studio.localModel.v1';
          expect(f.records.values[key], isNot(before[key]));
          expect(f.records.values.keys.toSet(), before.keys.toSet());
          expect(
            f.records.cache[key],
            stale ? before[key] : f.records.values[key],
          );
          expect(f.records.values, {...before, key: f.records.values[key]!});
          final fresh = Records()
            ..values.addAll(f.records.values)
            ..cache.addAll(f.records.values);
          if (kind == 'save') {
            expect(RuntimeSetupStore(fresh).load().modelPath, setup.modelPath);
          } else {
            expect(ModelSettingsStore(fresh).load().model, config.model);
          }
          expect(f.records.values['unrelated'], 'preserved');
          if (kind == 'connect') expect(f.controller.error, contains('Stop'));
        } finally {
          f.controller.dispose();
        }
      });
    }
  }
}
