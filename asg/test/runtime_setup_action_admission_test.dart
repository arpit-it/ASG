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
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int writes = 0;
  Completer<void>? gate;
  bool fail = false;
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

class SuppliedHost implements RuntimeHost {
  int scans = 0, unexpected = 0;
  Completer<void>? scanGate;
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
    await scanGate?.future;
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
  String? failure;
  void Function()? onClose;
  Completer<RuntimeHealth>? gate;
  @override
  Future<RuntimeHealth> check(LocalModelConfig config) async {
    checks++;
    return gate == null
        ? RuntimeHealth(ready: true, detail: 'supplied', model: config.model)
        : await gate!.future;
  }

  @override
  void close() {
    closes++;
    onClose?.call();
    if (failure == 'sync') throw StateError('supplied close failure');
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
    'inspect' => controller.inspect('/supplied'),
    _ => controller.connect(config),
  };
}

void main() {
  for (final kind in ['save', 'inspect', 'connect']) {
    test('$kind busy retirement admits no new external action', () async {
      final f = Fixture();
      await f.seed();
      final before = Map.of(f.records.values);
      final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        f.controller.addListener(f.controller.dispose);
        await f.action(kind);
        expect(
          (errors.length, f.records.writes, f.host.scans, f.connection.checks),
          (0, 0, 0, 0),
        );
        expect(f.records.values, before);
        expect(f.connection.closes, 1);
        expect(f.host.unexpected, 0);
        f.controller.dispose();
        expect(f.connection.closes, 1);
      } finally {
        FlutterError.onError = old;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    });
  }
  for (final failure in [false, true]) {
    test(
      'already admitted save ${failure ? 'failure' : 'success'} stays historical after closure',
      () async {
        final f = Fixture();
        await f.seed();
        final before = Map.of(f.records.values);
        f.records.gate = Completer();
        f.records.fail = failure;
        final pending = f.controller.saveSetup(setup);
        try {
          expect(f.records.writes, 1);
          f.controller.dispose();
          final status = f.controller.status, error = f.controller.error;
          f.records.gate!.complete();
          await pending;
          expect(f.controller.status, status);
          expect(f.controller.error, error);
          expect(f.controller.setup.modelPath, isEmpty);
          if (failure) {
            expect(f.records.values, before);
          } else {
            expect(
              RuntimeSetupStore(f.records).load().modelPath,
              setup.modelPath,
            );
            expect(
              {...f.records.values}..remove('studio.runtimeSetup.v1'),
              {...before}..remove('studio.runtimeSetup.v1'),
            );
          }
          expect(f.connection.closes, 1);
          expect(f.host.unexpected, 0);
        } finally {
          if (!f.records.gate!.isCompleted) f.records.gate!.complete();
          await pending;
          if (!f.controller.isDisposed) f.controller.dispose();
        }
      },
    );
  }
  test(
    'already admitted health response after closure starts no model write',
    () async {
      final f = Fixture();
      await f.seed();
      final before = Map.of(f.records.values);
      f.connection.gate = Completer();
      final pending = f.controller.connect(config);
      try {
        expect(f.connection.checks, 1);
        f.controller.dispose();
        final status = f.controller.status;
        f.connection.gate!.complete(
          const RuntimeHealth(
            ready: true,
            detail: 'supplied',
            model: 'supplied-model',
          ),
        );
        await pending;
        expect(f.controller.status, status);
        expect(f.records.writes, 0);
        expect(f.records.values, before);
        expect(f.host.unexpected, 0);
      } finally {
        if (!f.connection.gate!.isCompleted) {
          f.connection.gate!.complete(
            const RuntimeHealth(ready: false, detail: 'settled'),
          );
        }
        await pending;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    },
  );
  for (final failure in ['sync', 'reentry']) {
    test(
      'retirement cleanup isolates $failure while refusing new effects',
      () async {
        final f = Fixture();
        await f.seed();
        f.connection.failure = failure;
        f.connection.onClose = () {
          if (failure == 'reentry') f.controller.dispose();
        };
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          f.controller.addListener(f.controller.dispose);
          await f.controller.inspect('/supplied');
          await Future<void>.delayed(Duration.zero);
          expect(errors, isEmpty);
          expect(f.connection.closes, 1);
          expect(f.host.scans, 0);
          expect(f.host.unexpected, 0);
        } finally {
          FlutterError.onError = old;
          if (!f.controller.isDisposed) f.controller.dispose();
        }
      },
    );
  }
}
