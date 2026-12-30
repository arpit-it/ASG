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

class ConditionalRecords extends Records implements ConditionalRecordStorage {
  final entered = Completer<void>();
  Completer<void>? gate;

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('PRIVATE_CONFLICT');
    }
    authorize();
    final update = updates.entries.single;
    await super.setString(update.key, update.value);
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

class ManagedHost extends SuppliedHost {
  @override
  bool ownsProcess = false;

  @override
  Future<List<ModelCandidate>> scan(String path) async => [
    ModelCandidate(
      path: path,
      name: config.model,
      supported: true,
      detail: 'supported',
    ),
  ];

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    ownsProcess = true;
  }

  @override
  Future<void> stop() async {
    ownsProcess = false;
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
    return RuntimeHealth(
      ready: true,
      detail: 'supplied',
      model: config.model,
      modelPath: setup.modelPath,
    );
  }

  @override
  void close() {
    closes++;
    super.close();
  }
}

class PendingHealth extends SuppliedConnection {
  PendingHealth(this.managedHost);
  final ManagedHost? managedHost;
  final entered = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<RuntimeHealth> check(LocalModelConfig config) async {
    if (managedHost?.ownsProcess == false) {
      return const RuntimeHealth(ready: false, detail: 'stopped');
    }
    if (!entered.isCompleted) entered.complete();
    await resume.future;
    return super.check(config);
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

RuntimeSetupController connectionController(
  ConditionalRecords records,
  ManagedHost host, {
  RuntimeConnection? connection,
}) {
  final controller = RuntimeSetupController(
    store: RuntimeSetupStore(Records()),
    modelStore: ModelSettingsStore(records),
    host: host,
    connection: connection ?? SuppliedConnection(),
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  for (final managed in [false, true]) {
    final action = managed ? 'managed start' : 'connect';
    for (final change in ['model', 'URL', 'preferences']) {
      test('$action preserves newer $change during health check', () async {
        final records = ConditionalRecords();
        final store = ModelSettingsStore(records);
        const initial = LocalModelConfig(model: 'previous');
        await store.save(initial);
        final host = ManagedHost();
        final health = PendingHealth(managed ? host : null);
        final controller = connectionController(
          records,
          host,
          connection: health,
        );
        final prior = controller.connectionConfig;
        if (managed) await controller.inspect(setup.modelPath);
        final pending = managed
            ? controller.start(setup)
            : controller.connect(config);
        await health.entered.future.timeout(const Duration(seconds: 2));
        await store.save(
          LocalModelConfig(
            model: change == 'model' ? 'PRIVATE_MODEL' : initial.model,
            baseUrl: change == 'URL'
                ? 'http://127.0.0.1:8766/PRIVATE_PATH/v1'
                : initial.baseUrl,
            chatOutputTokens: 512,
            disablePrototypeEdits: true,
          ),
        );
        records.writes = 0;
        final latest = Map.of(records.values);
        health.resume.complete();
        await pending;

        if (change != 'preferences') {
          expect(records.writes, 0);
          expect(records.values, latest);
          expect(controller.connectionConfig, same(prior));
          expect(controller.health.ready, isFalse);
          expect(controller.status, 'Project chat connection unchanged.');
          expect(controller.error, contains('saved model connection changed'));
          expect(controller.error, isNot(contains('PRIVATE')));
          if (managed) {
            expect(host.ownsProcess, isTrue);
            expect(controller.error, contains('Stop'));
            await controller.stop();
            expect(host.ownsProcess, isFalse);
            await controller.start(setup);
          } else {
            await controller.connect(config);
          }
        }
        expect(controller.error, isNull);
        expect(controller.health.ready, isTrue);
        expect(records.writes, 1);
        final saved = store.load();
        expect(saved.model, config.model);
        expect(saved.baseUrl, config.baseUrl);
        expect(saved.chatOutputTokens, 512);
        expect(saved.disablePrototypeEdits, isTrue);
        expect(controller.connectionConfig.chatOutputTokens, 512);
        expect(controller.connectionConfig.disablePrototypeEdits, isTrue);
      });
    }

    test('$action retains newer durable settings behind stale cache', () async {
      final records = ConditionalRecords();
      final store = ModelSettingsStore(records);
      await store.save(config);
      final cached = Map.of(records.cache);
      await store.save(
        LocalModelConfig(
          model: config.model,
          baseUrl: 'http://127.0.0.1:8766/v1',
          chatOutputTokens: 512,
          disablePrototypeEdits: true,
        ),
      );
      records.cache.addAll(cached);
      records.writes = 0;
      final latest = Map.of(records.values);
      final host = ManagedHost();
      final controller = connectionController(records, host);
      final prior = controller.connectionConfig;
      if (managed) {
        await controller.inspect(setup.modelPath);
        await controller.start(setup);
      } else {
        await controller.connect(config);
      }
      expect(records.values, latest);
      expect(records.writes, 0);
      expect(controller.error, contains('could not be confirmed'));
      expect(controller.error, isNot(contains('PRIVATE')));
      expect(controller.connectionConfig, same(prior));
      expect(controller.health.ready, isFalse);
      if (managed) {
        expect(host.ownsProcess, isTrue);
        await controller.stop();
        expect(host.ownsProcess, isFalse);
      }
      records.cache.addAll(latest);
      await controller.connect(config);
      expect(controller.error, isNull);
      expect(records.writes, 1);
      expect(store.load().model, config.model);
      expect(store.load().baseUrl, config.baseUrl);
      expect(store.load().chatOutputTokens, 512);
      expect(store.load().disablePrototypeEdits, isTrue);
      expect(controller.connectionConfig.disablePrototypeEdits, isTrue);
      expect(records.values['unrelated'], 'preserved');
    });

    for (final event in ['Stop', 'dispose', if (managed) 'process exit']) {
      test('$action withdraws before commit on $event', () async {
        final records = ConditionalRecords()..gate = Completer<void>();
        final host = ManagedHost()..ownsProcess = !managed;
        final controller = connectionController(records, host);
        final prior = controller.connectionConfig;
        if (managed) await controller.inspect(setup.modelPath);
        final pending = managed
            ? controller.start(setup)
            : controller.connect(config);
        await records.entered.future.timeout(const Duration(seconds: 2));
        if (event == 'Stop') {
          await controller.stop();
        } else if (event == 'dispose') {
          controller.dispose();
        } else {
          host.ownsProcess = false;
        }
        final status = controller.status;
        records.gate!.complete();
        await pending;
        expect(records.writes, 0);
        expect(records.values, {'unrelated': 'preserved'});
        expect(controller.connectionConfig, same(prior));
        if (event == 'process exit') {
          expect(controller.status, 'Managed runtime exited.');
          expect(controller.error, contains('Runtime exited'));
        } else {
          expect(controller.status, status);
          expect(controller.error, isNull);
        }
        if (event == 'Stop') expect(status, 'Managed runtime stopped.');
      });
    }
  }

  test(
    'lost connection acknowledgement does not replay a stale save',
    () async {
      final records = ConditionalRecords()
        ..fail = true
        ..stale = true;
      final controller = connectionController(records, ManagedHost());
      final prior = controller.connectionConfig;
      await controller.connect(config);
      expect(records.writes, 1);
      expect(controller.error, contains('may already have been saved'));
      expect(controller.error, isNot(contains('PRIVATE')));
      expect(controller.connectionConfig, same(prior));
      records.fail = false;
      await controller.connect(const LocalModelConfig());
      expect(records.writes, 1);
      expect(controller.error, contains('could not be confirmed'));
      expect(controller.health.ready, isFalse);
      expect(controller.connectionConfig, same(prior));
    },
  );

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
