// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/runtime_recovery_controller.dart';
import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/managed_runtime_service.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_recovery.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'runtime_setup_save_confirmation_test.dart' show ConditionalRecords;
import 'runtime_setup_test.dart' show FakeRuntimeHost;

const _config = LocalModelConfig();
const _saved = RuntimeSetup(
  modelPath: '/models/Qwen3.8-27B-4bit',
  python: '/venv/python',
  backend: RuntimeBackend.mlx,
);

RuntimeHealth _ready({
  String model = LocalModelConfig.defaultModel,
  LoadedRuntimeDevice? device = LoadedRuntimeDevice.mlxMetal,
  String? path,
  bool busy = false,
}) => RuntimeHealth(
  ready: true,
  detail: '',
  model: model,
  modelPath: path ?? _saved.modelPath,
  loadedDevice: device,
  idle: !busy,
  requestActive: busy,
);

class _Host extends FakeRuntimeHost implements ManagedRuntimeService {
  final requests = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get stopRequests => requests.stream;
  bool recovered = false, fail = false;
  @override
  bool working = false;
  @override
  bool loading = false;
  @override
  bool serviceLoading = false;
  @override
  Object? serviceIdentity;
  int starts = 0;
  void Function()? onStart;
  final scanEntered = Completer<void>();
  Completer<void>? holdScan;
  int scans = 0;
  bool missingCheckpoint = false;

  @override
  Future<List<ModelCandidate>> scan(String path) async {
    scans++;
    if (!scanEntered.isCompleted) scanEntered.complete();
    await holdScan?.future;
    if (missingCheckpoint) return [];
    return super.scan(path);
  }

  Future<bool> Function()? onObserve;

  @override
  Future<bool> observePeer() async => await onObserve?.call() ?? false;

  @override
  Future<void> restoreOwnership() async => ownsProcess = recovered;
  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    starts++;
    onStart?.call();
    if (fail) throw StateError('PRIVATE_PATH');
    await super.start(setup, modelId);
  }

  @override
  Future<void> stop() async {
    await super.stop();
    requests.add(null);
  }
}

class _Recovery implements RuntimeRecovery {
  RuntimeSetup? launch = _saved;
  bool available = true, changed = false, fingerprint = true;
  bool invalidInterpreter = false;
  void Function()? onTrust;
  Future<void> Function()? onIdentity;
  Future<void> Function()? onRemember;
  FutureOr<void> Function()? onPortCheck;
  @override
  Future<bool> portAvailable() async {
    await onPortCheck?.call();
    return available;
  }

  @override
  Future<RuntimeLaunchIdentity?> identity(String model) async {
    await onIdentity?.call();
    final value = launch;
    return value == null ? null : (setup: value, hasFingerprint: fingerprint);
  }

  @override
  Future<RuntimeSetup?> trusted(String model) async {
    // Trust validates a snapshot while another instance may edit the record.
    final snapshot = changed || !fingerprint ? null : launch;
    onTrust?.call();
    if (invalidInterpreter) throw const FormatException('PRIVATE_PATH');
    return snapshot;
  }

  @override
  Future<void> remember(
    RuntimeSetup setup,
    String model,
    LoadedRuntimeDevice device,
  ) async {
    await onRemember?.call();
    launch = setup;
  }
}

class _ConnectionRecords extends ConditionalRecords {
  void Function()? afterCommit;

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    afterCommit?.call();
  }
}

class _Connection extends RuntimeConnection {
  RuntimeHealth report = const RuntimeHealth(ready: false, detail: 'offline');
  final entered = Completer<void>();
  Completer<void>? waiting;
  @override
  Future<RuntimeHealth> check(LocalModelConfig config) async {
    if (!entered.isCompleted) entered.complete();
    await waiting?.future;
    return report;
  }
}

void main() {
  late _Host host;
  late _Recovery recovery;
  late _Connection connection;
  late ModelSettingsStore settings;
  late RuntimeRecoveryController controller;
  late DateTime runtimeTime;
  bool advertised = true;
  late Future<bool> Function() inventory;

  setUp(() async {
    runtimeTime = DateTime.utc(2026);
    host = _Host();
    recovery = _Recovery();
    connection = _Connection();
    advertised = true;
    inventory = () async => advertised;
    settings = ModelSettingsStore(_ConnectionRecords());
    await settings.save(_config);
    controller = RuntimeRecoveryController(
      host: host,
      settings: settings,
      connection: connection,
      recovery: recovery,
      inventory: (_) => inventory(),
      now: () => runtimeTime,
      timeout: Duration.zero,
    );
    addTearDown(() async {
      RuntimeRecoveryController.instance = null;
      if (!controller.isDisposed) controller.dispose();
      await host.requests.close();
    });
  });

  test('ready without a launch record explains automatic startup', () async {
    recovery.launch = null;
    connection.report = _ready();
    expect(await controller.permits(_config), isTrue);
    expect(controller.ready, isTrue);
    expect(controller.message, contains('Automatic startup is off'));
    expect(controller.message, contains('Runtime setup'));
    expect(host.starts, 0);
    expect(host.stops, 0);

    recovery.launch = _saved;
    await controller.check();
    expect(controller.ready, isTrue);
    expect(controller.message, isNot(contains('Automatic startup is off')));
  });

  test(
    'reconnect-only identity retains the path and warns before a disconnect',
    () async {
      recovery.fingerprint = false;
      connection.report = _ready();
      expect(await controller.permits(_config), isTrue);
      expect(controller.message, contains('Automatic startup is off'));
      expect(controller.message, contains('absolute Python'));

      connection.report = _ready(path: '/other');
      expect(await controller.permits(_config), isFalse);
      expect(controller.message, contains('Different model'));

      connection.report = const RuntimeHealth(ready: false, detail: 'offline');
      await controller.check();
      expect(controller.message, contains('absolute Python'));
      expect(host.scans, 0);
      expect(host.starts, 0);

      recovery.fingerprint = true;
      connection.report = _ready();
      expect(await controller.permits(_config), isTrue);
      expect(controller.message, isNot(contains('Automatic startup is off')));
    },
  );

  for (final detached in [true, false]) {
    final source = detached ? 'detached worker' : 'parent-bound worker';
    test(
      'stale Stop cannot end the replacement after a $source exit',
      () async {
        RuntimeRecoveryController.instance = controller;
        final setup = RuntimeSetupController(
          store: RuntimeSetupStore(settings.records),
          modelStore: settings,
          host: host,
          connection: connection,
        );
        addTearDown(setup.dispose);
        host.ownsProcess = true;
        host.serviceIdentity = detached ? Object() : null;
        final oldStop = setup.stop;
        host.serviceIdentity = Object();
        await oldStop();
        expect(host.stops, 0);
        expect(host.ownsProcess, isTrue);
        await setup.stop();
        expect(host.stops, 1);
        expect(host.ownsProcess, isFalse);
      },
    );
  }

  test(
    'worker exit during health checking retires the pending result',
    () async {
      host.ownsProcess = true;
      host.serviceIdentity = Object();
      connection.report = _ready();
      expect(await controller.permits(_config), isTrue);

      final held = connection.waiting = Completer<void>();
      final poll = controller.check();
      final admission = controller.permits(_config);
      host.ownsProcess = false;
      host.serviceIdentity = null;
      held.complete();
      await poll;

      expect(await admission, isFalse);
      expect(controller.phase, RecoveryPhase.checking);
      expect(host.starts, 0);
      expect(host.stops, 0);

      // A fresh poll can still verify an external service without owning it.
      advertised = false;
      expect(await controller.permits(_config), isFalse);
      advertised = true;
      expect(await controller.permits(_config), isTrue);
      expect(host.ownsProcess, isFalse);
    },
  );

  for (final manual in [false, true]) {
    final action = manual ? 'Connect' : 'automatic recovery';
    test('$action refuses inventory from a replacement worker', () async {
      host.ownsProcess = true;
      host.serviceIdentity = Object();
      connection.report = _ready();
      final entered = Completer<void>();
      final held = Completer<bool>();
      inventory = () {
        entered.complete();
        return held.future;
      };

      final admission = manual
          ? controller.canConnect(_config, connection.report)
          : controller.permits(_config);
      await entered.future;
      host.serviceIdentity = Object();
      held.complete(true);
      expect(await admission, isFalse);
      expect(controller.ready, isFalse);
      expect(host.starts, 0);
      expect(host.stops, 0);

      inventory = () async => true;
      expect(await controller.permits(_config), isTrue);
    });

    for (final removed in [true, false]) {
      test(
        '$action refuses inventory after a checkpoint change removed=$removed',
        () async {
          host.ownsProcess = true;
          host.serviceIdentity = Object();
          connection.report = _ready();
          final entered = Completer<void>();
          final held = Completer<bool>();
          inventory = () {
            entered.complete();
            return held.future;
          };

          final admission = manual
              ? controller.canConnect(_config, connection.report)
              : controller.permits(_config);
          await entered.future;
          recovery.launch = removed
              ? null
              : const RuntimeSetup(
                  python: '/venv/python',
                  modelPath: '/other/Qwen3.8-27B-4bit',
                  backend: RuntimeBackend.mlx,
                );
          held.complete(true);
          expect(await admission, isFalse);
          expect(controller.ready, isFalse);
          expect(host.starts, 0);
          expect(host.stops, 0);

          inventory = () async => true;
          connection.report = _ready(path: recovery.launch?.modelPath);
          expect(await controller.permits(_config), isTrue);
        },
      );
    }
  }

  const alias = LocalModelConfig(baseUrl: 'http://localhost:8765/v1');
  test(
    'localhost requires verified readiness and cannot bypass Stop',
    () async {
      await settings.save(alias);
      connection.report = _ready(device: LoadedRuntimeDevice.torchMps);
      expect(await controller.permits(alias), isFalse);
      connection.report = _ready();
      expect(await controller.permits(alias), isTrue);
      host.ownsProcess = true;
      controller.initialize();
      await host.stop();
      expect(await controller.permits(alias), isFalse);
    },
  );

  for (final replacement in const {
    'host': alias,
    'path': LocalModelConfig(baseUrl: 'http://localhost:8765/other'),
    'model': LocalModelConfig(model: 'different'),
  }.entries) {
    test(
      'a saved ${replacement.key} change retires an in-flight ready poll',
      () async {
        host.ownsProcess = true;
        connection.report = _ready();
        await controller.check();
        expect(controller.ready, isTrue);

        // A request joins a check already waiting on the previous connection.
        final held = connection.waiting = Completer<void>();
        final poll = controller.check();
        await settings.save(replacement.value);
        final admission = controller.permits(replacement.value);
        held.complete();
        await poll;
        expect(await admission, isFalse);
        expect(controller.ready, isFalse);
        expect(settings.load().baseUrl, replacement.value.baseUrl);
        expect(settings.load().model, replacement.value.model);
        expect(host.ownsProcess, isTrue);
        expect(host.stops, 0);
        expect(host.starts, 0);
        advertised = false;
        expect(await controller.permits(replacement.value), isFalse);
        advertised = true;
        expect(
          await controller.permits(replacement.value),
          replacement.value == alias,
        );
      },
    );
  }

  test(
    'changing the host clears Ready while the replacement is checked',
    () async {
      host.ownsProcess = true;
      connection.report = _ready();
      expect(await controller.permits(_config), isTrue);
      await settings.save(alias);
      final held = connection.waiting = Completer<void>();
      final admission = controller.permits(alias);
      expect(controller.ready, isFalse);
      held.complete();
      expect(await admission, isTrue);
      expect(controller.ready, isTrue);
    },
  );

  test('a pending poll cannot dispatch a request to a changed host', () async {
    host.ownsProcess = true;
    connection.report = _ready();
    await controller.check();
    expect(controller.ready, isTrue);

    var sent = 0;
    final previous = LocalModelProvider.admission;
    final checking = Completer<void>();
    LocalModelProvider.admission = (
      permits: (config) {
        if (!checking.isCompleted) checking.complete();
        return controller.permits(config);
      },
      canDispatch: controller.canDispatch,
    );
    addTearDown(() => LocalModelProvider.admission = previous);

    Future<String> request() async {
      final provider = LocalModelProvider(
        alias,
        client: MockClient((request) async {
          sent++;
          expect(request.url, alias.endpoint.resolve('chat/completions'));
          return http.Response(
            'data: {"model":"${alias.model}","choices":[{"delta":{"content":"OK"}}]}\n\n'
            'data: [DONE]\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      try {
        return await provider.generate('check').join();
      } finally {
        await provider.cancel();
      }
    }

    final held = connection.waiting = Completer<void>();
    final poll = controller.check();
    await settings.save(alias);
    final rejected = expectLater(
      request(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('not ready'),
        ),
      ),
    );
    await checking.future;
    held.complete();
    await poll;
    await rejected;
    expect(sent, 0);
    expect(await request(), 'OK');
    expect(sent, 1);
    expect(host.starts, 0);
    expect(host.stops, 0);
  });

  group('HTTP dispatch after thinking', () {
    late List<Uri> sent;

    setUp(() async {
      sent = [];
      host.ownsProcess = true;
      host.serviceIdentity = Object();
      connection.report = _ready();
      controller.initialize();
      await controller.check();
      final previous = LocalModelProvider.admission;
      LocalModelProvider.admission = (
        permits: controller.permits,
        canDispatch: controller.canDispatch,
      );
      addTearDown(() => LocalModelProvider.admission = previous);
    });

    LocalModelProvider request(LocalModelConfig config) {
      final provider = LocalModelProvider(
        config,
        client: MockClient.streaming((request, body) async {
          sent.add(request.url);
          final reply =
              '{"model":"${config.model}","choices":[{"message":{"content":"OK"}}]}';
          return http.StreamedResponse(Stream.value(utf8.encode(reply)), 200);
        }),
      );
      addTearDown(provider.cancel);
      return provider;
    }

    Future<void> expectRefusal(void Function() change) async {
      final provider = request(_config);
      final phases = <GenerationPhase>[];
      final result = provider.generateEvents('check').forEach((event) {
        phases.add(event.phase);
        if (phases.length != 1) return;
        expect(controller.ready, isTrue);
        expect(sent, isEmpty);
        change();
      });
      await expectLater(
        result,
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('not ready'),
          ),
        ),
      );
      expect(phases, [GenerationPhase.thinking]);
      expect(sent, isEmpty);
      expect(provider.completedResponseModel, isNull);
      expect(provider.completedMetrics, isNull);
      expect(host.starts, 0);
    }

    test('a saved host change requires a fresh request', () async {
      late Future<void> save;
      await expectRefusal(() => save = settings.save(alias));
      await save;
      expect(controller.ready, isFalse);
      expect(await request(alias).generate('retry').join(), 'OK');
      expect(sent, [alias.endpoint.resolve('chat/completions')]);
    });

    test('a saved model change withdraws readiness', () async {
      const other = LocalModelConfig(model: 'different');
      late Future<void> save;
      await expectRefusal(() => save = settings.save(other));
      await save;
      expect(controller.ready, isFalse);
      expect(settings.load().model, other.model);
    });

    test(
      'a replacement worker requires fresh verification before dispatch',
      () async {
        await expectRefusal(() => host.serviceIdentity = Object());
        expect(controller.ready, isFalse);
        expect(host.stops, 0);
        expect(await request(_config).generate('retry').join(), 'OK');
        expect(sent, [_config.endpoint.resolve('chat/completions')]);
      },
    );

    test('Stop withdraws admission and suppresses retry', () async {
      await expectRefusal(() => host.requests.add(null));
      expect(controller.phase, RecoveryPhase.stopped);
      expect(await controller.permits(_config), isFalse);
    });

    test('controller disposal withdraws admission', () async {
      await expectRefusal(controller.dispose);
    });

    test('unmanaged connections stay independent of managed Stop', () async {
      const other = LocalModelConfig(baseUrl: 'http://localhost:9000/v1');
      host.requests.add(null);
      expect(await request(other).generate('check').join(), 'OK');
      expect(sent, [other.endpoint.resolve('chat/completions')]);
      expect(controller.phase, RecoveryPhase.stopped);
    });
  });

  test('a new endpoint cannot inherit readiness during notification', () async {
    connection.report = _ready();
    late Future<void> save;
    void changeEndpoint() {
      if (!controller.ready) return;
      controller.removeListener(changeEndpoint);
      save = settings.save(alias);
    }

    controller.addListener(changeEndpoint);
    expect(await controller.permits(alias), isFalse);
    await save;
    expect(controller.ready, isFalse);
    expect(
      await controller.permits(
        const LocalModelConfig(baseUrl: 'http://localhost:8765/v1/'),
      ),
      isTrue,
    );
  });

  test('paused parent-bound process offers status and Stop only', () async {
    controller.initialize();
    host.requests.add(null);
    controller.manualLaunch(true);
    host.ownsProcess = true;
    controller.manualLaunch(false);
    expect(controller.phase, RecoveryPhase.paused);
    expect(controller.message, contains('Refresh status'));
    expect(controller.message, contains('Stop runtime'));
    expect(controller.message, isNot(contains('Connect & save')));
    expect(await controller.permits(_config), isFalse);
    await host.stop();
    expect(controller.phase, RecoveryPhase.stopped);
    expect(host.starts, 0);
  });

  test('parent-bound process flag does not suppress health polling', () async {
    RuntimeRecoveryController.instance = controller;
    host.ownsProcess = true;
    host.loading = true;
    connection.report = _ready();
    final setup = RuntimeSetupController(
      store: RuntimeSetupStore(settings.records),
      modelStore: settings,
      host: host,
      connection: connection,
    );
    addTearDown(setup.dispose);
    await setup.refresh();
    expect(setup.health.ready, isTrue);
    await controller.check();
    expect(controller.ready, isTrue);
  });

  test('setup and catalog ignore health from a retired worker', () async {
    RuntimeRecoveryController.instance = controller;
    final store = RuntimeSetupStore(settings.records);
    await store.save(_saved);
    host.ownsProcess = true;
    host.serviceIdentity = Object();
    connection.report = _ready();
    final held = connection.waiting = Completer<void>();
    final setup = RuntimeSetupController(
      store: store,
      modelStore: settings,
      host: host,
      connection: connection,
    );
    addTearDown(setup.dispose);
    setup.initialize();
    final observation = setup.inspectRunningCatalogModel();
    host.serviceIdentity = Object();
    held.complete();
    final retired = await observation;
    expect(setup.health.ready, isFalse);
    expect(retired, isNull);
    await setup.refresh();
    expect(setup.health.ready, isTrue);
    expect((await setup.inspectRunningCatalogModel())?.model, _config.model);
    expect(host.starts, 0);
    expect(host.stops, 0);
  });

  for (final launch in [false, true]) {
    final action = launch ? 'Start' : 'Connect';
    for (final stage in ['health', 'transaction', 'acknowledgement']) {
      test('$action refuses a worker replacement during $stage', () async {
        RuntimeRecoveryController.instance = controller;
        final records = settings.records as _ConnectionRecords;
        await settings.save(const LocalModelConfig(model: 'previous'));
        final previous = records.values[ModelSettingsStore.activeKey];
        final setup = RuntimeSetupController(
          store: RuntimeSetupStore(records),
          modelStore: settings,
          host: host,
          connection: connection,
        );
        addTearDown(setup.dispose);
        if (launch) await setup.inspect(_saved.modelPath);
        host.ownsProcess = !launch;
        host.serviceIdentity = Object();
        connection.report = _ready();
        final gate = Completer<void>();
        if (stage == 'health') {
          connection.waiting = gate;
        } else if (stage == 'transaction') {
          records.gate = gate;
        } else {
          records.afterCommit = () => host.serviceIdentity = Object();
        }
        final pending = launch ? setup.start(_saved) : setup.connect(_config);
        final entered = stage == 'health'
            ? connection.entered
            : records.entered;
        await entered.future.timeout(const Duration(seconds: 2));
        if (stage != 'acknowledgement') {
          host.serviceIdentity = Object();
          gate.complete();
        }
        await pending;
        if (stage == 'acknowledgement') {
          // A committed record stands, but stale health cannot certify it.
          records.afterCommit = null;
          expect(settings.load().model, _config.model);
        } else {
          expect(records.values[ModelSettingsStore.activeKey], previous);
          expect(settings.load().model, 'previous');
        }
        expect(setup.error, contains('Runtime changed'));
        expect(setup.health.ready, isFalse);
        expect(host.stops, 0);
        expect(host.starts, launch ? 1 : 0);

        await setup.connect(_config);
        expect(setup.error, isNull);
        expect(settings.load().model, _config.model);
        expect(controller.ready, isTrue);
      });
    }
  }

  group('Managed Start', () {
    late RuntimeSetupController setup;

    setUp(() async {
      RuntimeRecoveryController.instance = controller;
      await settings.save(const LocalModelConfig(model: 'previous'));
      setup = RuntimeSetupController(
        store: RuntimeSetupStore(settings.records),
        modelStore: settings,
        host: host,
        connection: connection,
      );
      addTearDown(setup.dispose);
      await setup.inspect(_saved.modelPath);
      host.onStart = () => host.serviceIdentity = Object();
      connection.report = _ready();
    });

    for (final action in ['Connect', 'Stop', 'worker exit']) {
      test('timed-out restart after Stop handles $action', () async {
        host.ownsProcess = true;
        host.serviceLoading = true;
        controller.initialize();
        await controller.check();
        await host.stop();
        host.serviceLoading = false;
        expect(controller.phase, RecoveryPhase.stopped);

        final held = connection.waiting = Completer<void>();
        final pending = setup.start(_saved);
        await connection.entered.future.timeout(const Duration(seconds: 2));
        runtimeTime = runtimeTime.add(const Duration(minutes: 3));
        held.complete();
        await pending;

        expect(setup.error, contains('timed out'));
        expect(host.ownsProcess, isTrue);
        expect(settings.load().model, 'previous');
        expect(controller.phase, RecoveryPhase.paused);
        expect(controller.message, contains('Connect & save'));
        expect(controller.message, contains('Stop runtime'));
        expect(controller.message, isNot(contains('Stopped.')));
        await controller.retry();
        expect(await controller.permits(_config), isFalse);
        expect(settings.load().model, 'previous');
        expect(host.stops, 1);

        if (action == 'Connect') {
          await setup.connect(_config);
          expect(controller.canDispatch(_config), isTrue);
          expect(settings.load().model, _config.model);
        } else if (action == 'worker exit') {
          host.ownsProcess = false;
          host.serviceIdentity = null;
          await controller.check();
          expect(controller.phase, RecoveryPhase.stopped);
          expect(await controller.permits(_config), isFalse);
          expect(host.stops, 1);
        } else {
          await setup.stop();
          expect(host.ownsProcess, isFalse);
          expect(controller.message, startsWith('Stopped.'));
          expect(await controller.permits(_config), isFalse);
          expect(host.stops, 2);
        }
        expect(host.starts, 1);
      });
    }

    for (final event in ['retired worker', 'peer Stop', 'unexpected exit']) {
      testWidgets('manual loading wait ends on $event', (tester) async {
        host.serviceLoading = true;
        final pending = setup.start(_saved);
        await tester.pump();
        final oldStop = setup.stop;
        controller.initialize();
        try {
          const poll = Duration(seconds: 1);
          await tester.pump(poll);
          expect(setup.busy, isTrue);
          expect(connection.entered.isCompleted, isFalse);

          // The monitor retires identity before it finishes checking for a
          // peer Stop. Until then the service still owns the loading slot.
          if (event == 'retired worker') {
            host.serviceIdentity = Object();
          } else {
            host.serviceIdentity = null;
            host.serviceLoading = false;
            host.ownsProcess = false;
            if (event == 'peer Stop') host.requests.add(null);
          }
          await tester.pump(poll);
          expect(setup.busy, isFalse);
          await pending;
          await oldStop();
          expect(host.starts, 1);
          expect(host.stops, 0);
          expect(settings.load().model, 'previous');
          expect(setup.health.ready, isFalse);
          if (event == 'retired worker') {
            expect(host.ownsProcess, isTrue);
            expect(connection.entered.isCompleted, isFalse);
            expect(setup.error, contains('Runtime changed'));
            // Recovery must still honor a notice confirmed after Start ends.
            host.ownsProcess = false;
            host.serviceIdentity = null;
            host.serviceLoading = false;
            host.requests.add(null);
            await controller.retry();
            expect(controller.phase, RecoveryPhase.stopped);
            expect(host.starts, 1);
            expect(host.stops, 0);
          } else if (event == 'peer Stop') {
            expect(controller.phase, RecoveryPhase.stopped);
            expect(setup.status, 'Managed runtime stopped.');
            expect(setup.error, isNull);
          } else {
            expect(setup.status, 'Managed runtime exited.');
            expect(setup.error, contains('Runtime exited'));
          }
        } finally {
          controller.dispose();
        }
      });
    }

    for (final stage in ['health', 'inventory']) {
      for (final expires in [false, true]) {
        final timing = expires ? 'at' : 'just before';
        test('$stage returns $timing the startup deadline', () async {
          final records = settings.records as _ConnectionRecords;
          final previous = records.values[ModelSettingsStore.activeKey];
          final release = Completer<void>();
          final entered = Completer<void>();
          if (stage == 'health') {
            connection.waiting = release;
          } else {
            inventory = () async {
              if (!entered.isCompleted) entered.complete();
              await release.future;
              return true;
            };
          }
          final pending = setup.start(_saved);
          await (stage == 'health' ? connection.entered : entered).future
              .timeout(const Duration(seconds: 2));
          runtimeTime = runtimeTime.add(const Duration(minutes: 3));
          if (!expires) {
            runtimeTime = runtimeTime.subtract(const Duration(microseconds: 1));
          }
          release.complete();
          await pending;

          expect(setup.busy, isFalse);
          expect(host.starts, 1);
          expect(host.stops, 0);
          expect(host.ownsProcess, isTrue);
          if (!expires) {
            expect(settings.load().model, _config.model);
            expect(setup.health.ready, isTrue);
            expect(setup.error, isNull);
            return;
          }
          expect(records.entered.isCompleted, isFalse);
          expect(records.values[ModelSettingsStore.activeKey], previous);
          expect(setup.health.ready, isFalse);
          expect(setup.status, 'Project chat connection unchanged.');
          expect(setup.error, contains('timed out'));
          expect(setup.error, contains('Stop'));
          expect(setup.error, isNot(contains('Bad state')));
          await setup.stop();
          expect(host.stops, 1);
          expect(setup.error, isNull);
        });
      }
    }

    test('a busy startup times out without leaving a waiting status', () async {
      connection.report = _ready(busy: true);
      setup.addListener(() {
        if (setup.status.startsWith('The runtime is busy.')) {
          runtimeTime = runtimeTime.add(const Duration(minutes: 3));
        }
      });
      await setup.start(_saved);
      expect(setup.status, 'Project chat connection unchanged.');
      expect(setup.error, contains('timed out'));
      expect(setup.error, contains('idle'));
      expect(settings.load().model, 'previous');
      expect(host.stops, 0);
    });

    test(
      'an on-time verification can finish saving after the deadline',
      () async {
        final records = settings.records as _ConnectionRecords;
        final gate = records.gate = Completer<void>();
        final pending = setup.start(_saved);
        await records.entered.future.timeout(const Duration(seconds: 2));
        runtimeTime = runtimeTime.add(const Duration(minutes: 3));
        gate.complete();
        await pending;
        expect(setup.health.ready, isTrue);
        expect(setup.error, isNull);
        expect(settings.load().model, _config.model);
      },
    );

    for (final (exits, listed) in [
      (true, false),
      (true, true),
      (false, false),
    ]) {
      test(
        'Start preserves the connection after inventory (exits=$exits, listed=$listed)',
        () async {
          final entered = Completer<void>();
          final release = Completer<bool>();
          inventory = () {
            if (!entered.isCompleted) entered.complete();
            return release.future;
          };
          final pending = setup.start(_saved);
          await entered.future.timeout(const Duration(seconds: 2));
          if (exits) {
            host.ownsProcess = false;
            host.serviceIdentity = null;
          }
          release.complete(listed);
          await pending;

          final records = settings.records as _ConnectionRecords;
          expect(records.entered.isCompleted, isFalse);
          expect(settings.load().model, 'previous');
          if (exits) {
            expect(setup.status, 'Managed runtime exited.');
            expect(setup.error, contains('Runtime exited'));
          } else {
            expect(setup.status, 'Project chat connection unchanged.');
            expect(setup.error, contains('Cannot verify model'));
          }
          expect(setup.health.ready, isFalse);
          expect(setup.busy, isFalse);
          expect(host.stops, 0);
        },
      );
    }

    for (final event in ['exit', 'replacement', 'Stop', 'unchanged']) {
      for (final fails in [false, true]) {
        final outcome = fails ? 'fails' : 'succeeds';
        test('worker $event while the launch record save $outcome', () async {
          final entered = Completer<void>();
          final release = Completer<void>();
          recovery.onRemember = () async {
            entered.complete();
            await release.future;
            if (fails) throw StateError('PRIVATE_LAUNCH_RECORD');
          };
          final pending = setup.start(_saved);
          await entered.future.timeout(const Duration(seconds: 2));
          final interim = (status: setup.status, ready: setup.health.ready);
          expect(settings.load().model, _config.model);
          if (event == 'exit') {
            host.ownsProcess = false;
            host.serviceIdentity = null;
          } else if (event == 'replacement') {
            host.serviceIdentity = Object();
          } else if (event == 'Stop') {
            await setup.stop();
          }
          release.complete();
          await pending;

          expect(settings.load().model, _config.model);
          expect(setup.busy, isFalse);
          expect(host.stops, event == 'Stop' ? 1 : 0);
          expect(setup.error, isNot(contains('PRIVATE_LAUNCH_RECORD')));
          if (event == 'unchanged') {
            expect(setup.status, startsWith('Runtime ready.'));
            expect(setup.health.ready, isTrue);
            expect(
              setup.error,
              fails ? contains('automatic startup was not saved') : isNull,
            );
          } else {
            expect(setup.health.ready, isFalse);
            expect(setup.status, isNot(startsWith('Runtime ready.')));
            if (event == 'exit') {
              expect(setup.status, 'Managed runtime exited.');
              expect(setup.error, contains('Runtime exited'));
            } else if (event == 'replacement') {
              expect(setup.error, contains('Runtime changed'));
            } else {
              expect(setup.status, 'Managed runtime stopped.');
              expect(setup.error, isNull);
            }
          }
          expect(interim.ready, isFalse);
          expect(interim.status, isNot(startsWith('Runtime ready.')));
        });
      }
    }
  });

  for (final event in ['peer Stop', 'worker replacement', 'missing model']) {
    test('Connect draft edit after $event during pre-save inventory', () async {
      RuntimeRecoveryController.instance = controller;
      host.ownsProcess = true;
      host.serviceIdentity = Object();
      connection.report = _ready();
      controller.initialize();
      await controller.check();
      final records = settings.records as _ConnectionRecords;
      final setup = RuntimeSetupController(
        store: RuntimeSetupStore(records),
        modelStore: settings,
        host: host,
        connection: connection,
      );
      addTearDown(setup.dispose);
      await settings.save(const LocalModelConfig(model: 'previous'));
      final before = records.writes;
      final entered = Completer<void>();
      final release = Completer<bool>();
      inventory = () {
        entered.complete();
        return release.future;
      };

      final pending = setup.connect(_config);
      await entered.future.timeout(const Duration(seconds: 2));
      if (event == 'peer Stop') host.requests.add(null);
      if (event == 'worker replacement') host.serviceIdentity = Object();
      release.complete(event != 'missing model');
      await pending;
      final refusal = setup.error;
      setup.connectionDraftChanged();

      expect(records.writes, before);
      expect(settings.load().model, 'previous');
      expect(setup.health.ready, isFalse);
      expect(host.starts, 0);
      expect(host.stops, 0);
      if (event == 'missing model') {
        expect(refusal, contains('inventory'));
        expect(setup.error, isNull);
      } else {
        expect(setup.error, contains('Runtime changed'));
        expect(setup.error, refusal);
        expect(setup.status, 'Connection not verified.');
      }
    });
  }

  for (final event in [
    'peer Stop',
    'local Stop',
    'new selection',
    'inventory loss',
    'worker change',
    'dispose',
  ]) {
    test('Connect waits for saved verification through $event', () async {
      RuntimeRecoveryController.instance = controller;
      host.ownsProcess = true;
      connection.report = _ready();
      controller.initialize();
      await controller.check();
      expect(controller.ready, isTrue);

      final setup = RuntimeSetupController(
        store: RuntimeSetupStore(settings.records),
        modelStore: settings,
        host: host,
        connection: connection,
      );
      addTearDown(() {
        if (!setup.isDisposed) setup.dispose();
      });
      await settings.save(const LocalModelConfig(model: 'previous'));
      final entered = Completer<void>();
      final release = Completer<bool>();
      var inventories = 0;
      inventory = () async {
        // The first check authorizes the save. Hold the recovery poll.
        if (++inventories != 2) return true;
        entered.complete();
        return release.future;
      };
      final pending = setup.connect(_config);
      await entered.future.timeout(const Duration(seconds: 2));
      expect(settings.load().model, _config.model);
      await setup.refresh();
      final interimStatus = setup.status;
      final interimHealth = setup.health;
      if (event == 'peer Stop') host.requests.add(null);
      if (event == 'local Stop') {
        connection.report = const RuntimeHealth(
          ready: false,
          detail: 'offline',
        );
        await setup.stop();
        connection.report = _ready();
      }
      if (event == 'new selection') {
        await settings.save(const LocalModelConfig(model: 'newer'));
      }
      if (event == 'worker change') host.serviceIdentity = Object();
      if (event == 'dispose') setup.dispose();
      release.complete(event != 'inventory loss');
      await pending;

      expect(setup.status, isNot(startsWith('Connected.')));
      expect(setup.health.ready, isFalse);
      expect(interimStatus, isNot(startsWith('Connected.')));
      expect(interimHealth.ready, isFalse);
      expect(
        settings.load().model,
        event == 'new selection' ? 'newer' : _config.model,
      );
      expect(host.starts, 0);
      if (event == 'dispose') {
        expect(setup.status, interimStatus);
        expect(setup.health, same(interimHealth));
        return;
      }
      expect(setup.connectionConfig.model, _config.model);
      if (event == 'local Stop') {
        expect(setup.status, 'Managed runtime stopped.');
        expect(setup.health.detail, 'offline');
      } else {
        expect(setup.status, contains('runtime status'));
      }
      expect(controller.canDispatch(_config), isFalse);
      if (event == 'peer Stop' || event == 'local Stop') {
        await controller.retry();
        expect(controller.phase, RecoveryPhase.stopped);
      }

      await setup.connect(_config);
      expect(setup.error, isNull);
      expect(setup.status, startsWith('Connected.'));
      expect(setup.health.ready, isTrue);
      expect(controller.canDispatch(_config), isTrue);
      expect(host.starts, 0);
    });
  }

  for (final when in ['before', 'during']) {
    test('managed Stop $when unrelated Connect prevents restart', () async {
      RuntimeRecoveryController.instance = controller;
      const other = LocalModelConfig(baseUrl: 'http://localhost:9000/v1');
      final external = _Connection()..report = _ready();
      final setup = RuntimeSetupController(
        store: RuntimeSetupStore(settings.records),
        modelStore: settings,
        host: host,
        connection: external,
      );
      addTearDown(setup.dispose);
      host.ownsProcess = true;
      connection.report = _ready();
      controller.initialize();
      await controller.check();
      expect(controller.ready, isTrue);

      if (when == 'during') {
        final gate = external.waiting = Completer<void>();
        final connecting = setup.connect(other);
        await external.entered.future;
        await host.stop();
        gate.complete();
        await connecting;
      } else {
        await setup.stop();
        await setup.connect(other);
      }
      expect(setup.error, isNull);
      expect(settings.load().baseUrl, other.baseUrl);
      expect(await controller.permits(other), isTrue);

      // Restoring settings alone must not restart the stopped worker.
      await settings.save(_config);
      connection.report = const RuntimeHealth(ready: false, detail: 'offline');
      await controller.check();
      expect(host.starts, 0);
      await controller.retry();
      expect(controller.phase, RecoveryPhase.stopped);
      expect(await controller.permits(_config), isFalse);
      expect(host.starts, 0);

      // An explicit verified reconnect to the managed endpoint can resume.
      connection.report = _ready();
      await setup.connect(_config);
      expect(setup.error, isNull);
      expect(await controller.permits(_config), isTrue);
      expect(host.starts, 0);
    });
  }

  test(
    'Connect validates the new endpoint before replacing a working connection',
    () async {
      RuntimeRecoveryController.instance = controller;
      final setup = RuntimeSetupController(
        store: RuntimeSetupStore(settings.records),
        modelStore: settings,
        host: host,
        connection: connection,
      );
      addTearDown(setup.dispose);
      await settings.save(const LocalModelConfig(model: 'previous'));
      connection.report = _ready(device: LoadedRuntimeDevice.torchMps);
      await setup.connect(_config);
      expect(setup.error, contains('Connection unchanged'));
      expect(settings.load().model, 'previous');
      connection.report = _ready();
      advertised = false;
      await setup.connect(_config);
      expect(settings.load().model, 'previous');
      advertised = true;
      for (final address in [
        'http://[::1]:8765/v1',
        'http://localhost:8765/other',
      ]) {
        await setup.connect(LocalModelConfig(baseUrl: address));
        expect(setup.error, contains('Connection unchanged'));
        expect(settings.load().model, 'previous');
      }
      await setup.connect(_config);
      expect(setup.error, isNull);
      expect(controller.ready, isTrue);
      expect(settings.load().model, _config.model);
    },
  );

  for (final stage in ['before scan', 'during trust check']) {
    test('setup contention $stage preserves one automatic startup', () async {
      var interrupted = false;
      void occupyHost() {
        if (interrupted) return;
        interrupted = true;
        host.working = true;
      }

      if (stage == 'before scan') {
        controller.addListener(() {
          if (controller.launching) occupyHost();
        });
      } else {
        recovery.onTrust = occupyHost;
      }

      await controller.check();
      expect(host.working, isTrue);
      final scans = stage == 'before scan' ? 0 : 1;
      expect(host.scans, scans);
      expect(host.starts, 0);
      expect(controller.phase, RecoveryPhase.checking);
      expect(controller.message, contains('Waiting for runtime setup'));
      expect(await controller.permits(_config), isFalse);
      expect(host.scans, scans);
      expect(host.starts, 0);

      host.working = false;
      await Future.wait([controller.check(), controller.check()]);
      expect(host.scans, scans + 1);
      expect(host.starts, 1);
      connection.report = _ready();
      expect(await controller.permits(_config), isTrue);
      expect(host.starts, 1);
      expect(host.stops, 0);
    });
  }

  test('Stop suppresses the startup deferred by setup contention', () async {
    recovery.onTrust = () => host.working = true;
    controller.initialize();
    await controller.check();
    expect(controller.phase, RecoveryPhase.checking);
    host.requests.add(null);
    host.working = false;
    recovery.onTrust = null;
    await controller.check();
    expect(controller.phase, RecoveryPhase.stopped);
    expect(host.scans, 1);
    expect(host.starts, 0);
  });

  test('setup contention does not erase a trust refusal', () async {
    recovery.changed = true;
    recovery.onTrust = () => host.working = true;
    await controller.check();
    expect(controller.message, contains('Saved runtime changed'));
    host.working = false;
    recovery.changed = false;
    recovery.onTrust = null;
    await controller.check();
    expect(controller.message, contains('Saved runtime changed'));
    expect(host.scans, 1);
    expect(host.starts, 0);
  });

  for (final change in <String, void Function()>{
    'record removed': () => recovery.launch = null,
    'fingerprint revoked': () => recovery.fingerprint = false,
    'interpreter': () => recovery.launch = RuntimeSetup(
      modelPath: _saved.modelPath,
      python: '/other/python',
      backend: _saved.backend,
    ),
    'checkpoint': () => recovery.launch = RuntimeSetup(
      modelPath: '/other/${_config.model}',
      python: _saved.python,
      backend: _saved.backend,
    ),
    'backend': () => recovery.launch = RuntimeSetup(
      modelPath: _saved.modelPath,
      python: _saved.python,
      backend: RuntimeBackend.torch,
    ),
  }.entries) {
    test(
      'launch verification refuses a stale snapshot: ${change.key}',
      () async {
        recovery.onTrust = change.value;
        await controller.check();
        expect(host.starts, 0);
        expect(controller.phase, RecoveryPhase.error);
        expect(controller.message, contains('Saved runtime changed'));

        recovery.onTrust = null;
        recovery.launch = _saved;
        recovery.fingerprint = true;
        await controller.check();
        expect(host.starts, 0);
        await controller.retry();
        expect(host.starts, 1);
        connection.report = _ready();
        expect(await controller.permits(_config), isTrue);
        expect(host.starts, 1);
      },
    );
  }

  for (final fail in [false, true]) {
    test(
      'superseded launch verification preserves one attempt fail=$fail',
      () async {
        recovery.onTrust = () {
          recovery.onIdentity = () async {
            await settings.save(alias);
            if (fail) throw StateError('PRIVATE_PATH');
          };
        };
        await controller.check();
        expect(host.starts, 0);
        expect(controller.phase, RecoveryPhase.checking);
        expect(controller.message, isNot(contains('PRIVATE_PATH')));

        recovery.onTrust = null;
        recovery.onIdentity = null;
        await Future.wait([controller.check(), controller.check()]);
        expect(host.scans, 2);
        expect(host.starts, 1);
        connection.report = _ready();
        expect(await controller.permits(alias), isTrue);
        expect(host.starts, 1);
      },
    );
  }

  test('a superseded scan leaves one startup for the new connection', () async {
    final held = host.holdScan = Completer<void>();
    final poll = controller.check();
    await host.scanEntered.future;
    await settings.save(alias);
    held.complete();
    await poll;
    expect(host.starts, 0);
    expect(controller.ready, isFalse);

    await Future.wait([controller.check(), controller.check()]);
    expect(host.starts, 1);
    expect(host.scans, 2);
    connection.report = _ready();
    expect(await controller.permits(alias), isTrue);
    expect(host.starts, 1);
    expect(host.stops, 0);
  });

  for (final replaced in [true, false]) {
    test(
      'failed scan preserves one attempt per connection replaced=$replaced',
      () async {
        final held = host.holdScan = Completer<void>();
        final poll = controller.check();
        await host.scanEntered.future;
        if (replaced) await settings.save(alias);
        host.holdScan = null;
        held.completeError(StateError('PRIVATE_PATH'));
        await poll;
        expect(controller.message, isNot(contains('PRIVATE_PATH')));
        expect(
          controller.phase,
          replaced ? RecoveryPhase.checking : RecoveryPhase.error,
        );
        expect(host.starts, 0);
        await Future.wait([controller.check(), controller.check()]);
        expect(host.scans, replaced ? 2 : 1);
        expect(host.starts, replaced ? 1 : 0);
      },
    );
  }

  test(
    'checkpoint scan format error retains guidance until a repaired retry',
    () async {
      final held = host.holdScan = Completer<void>();
      var trustChecks = 0;
      recovery.onTrust = () => trustChecks++;
      final poll = controller.check();
      await host.scanEntered.future;
      host.holdScan = null;
      held.completeError(const FormatException('PRIVATE_PATH/config.json'));
      await poll;

      final refusal = controller.message;
      expect(controller.phase, RecoveryPhase.error);
      expect(refusal, contains('Scan and select'));
      expect(refusal, isNot(contains('PRIVATE_PATH')));
      const edited = LocalModelConfig(chatOutputTokens: 512);
      await settings.save(edited);
      expect(await controller.permits(edited), isFalse);
      await controller.check();
      expect(controller.message, refusal);
      expect(host.scans, 1);
      expect(trustChecks, 0);
      expect(host.starts, 0);

      await controller.retry();
      expect(host.scans, 2);
      expect(trustChecks, 1);
      expect(host.starts, 1);
      expect(controller.canDispatch(edited), isFalse);
      connection.report = _ready();
      expect(await controller.permits(edited), isTrue);
      expect(host.starts, 1);
      expect(host.stops, 0);
    },
  );

  for (final stop in [false, true]) {
    test(
      'obsolete checkpoint scan format error stays retired stop=$stop',
      () async {
        final held = host.holdScan = Completer<void>();
        controller.initialize();
        final poll = controller.check();
        await host.scanEntered.future;
        if (stop) {
          host.requests.add(null);
        } else {
          await settings.save(alias);
        }
        host.holdScan = null;
        held.completeError(const FormatException('PRIVATE_PATH'));
        await poll;
        expect(
          controller.phase,
          stop ? RecoveryPhase.stopped : RecoveryPhase.checking,
        );
        expect(controller.message, isNot(contains('PRIVATE_PATH')));
        expect(host.starts, 0);
        await controller.check();
        expect(host.starts, stop ? 0 : 1);
        expect(host.scans, stop ? 1 : 2);
      },
    );
  }

  test(
    'offline polls retain checkpoint guidance until explicit retry',
    () async {
      host.missingCheckpoint = true;
      await controller.check();
      final refusal = controller.message;
      expect(refusal, contains('Scan and select'));
      host.missingCheckpoint = false;
      expect(await controller.permits(_config), isFalse);
      await controller.check();
      expect(controller.message, refusal);
      expect(host.scans, 1);
      expect(host.starts, 0);
      await controller.retry();
      expect(host.starts, 1);
      expect(controller.message, isNot(refusal));
    },
  );

  for (final edit in const {
    'chat limit': LocalModelConfig(chatOutputTokens: 512),
    'prototype preference': LocalModelConfig(disablePrototypeEdits: true),
  }.entries) {
    for (final duringPoll in [false, true]) {
      test(
        'offline refusal survives ${edit.key} save duringPoll=$duringPoll',
        () async {
          host.missingCheckpoint = !duringPoll;
          recovery.changed = duringPoll;
          await controller.check();
          final refusal = controller.message;
          expect(
            refusal,
            contains(duringPoll ? 'Saved runtime changed' : 'Scan and select'),
          );

          if (duringPoll) {
            recovery.onIdentity = () => settings.save(edit.value);
            await controller.check();
            recovery.onIdentity = null;
          } else {
            await settings.save(edit.value);
          }
          expect(await controller.permits(edit.value), isFalse);
          expect(controller.phase, RecoveryPhase.error);
          expect(controller.message, refusal);
          expect(host.scans, 1);
          expect(host.starts, 0);
          expect(host.stops, 0);

          host.missingCheckpoint = false;
          recovery.changed = false;
          await controller.retry();
          expect(host.starts, 1);
          connection.report = _ready();
          expect(await controller.permits(edit.value), isTrue);
          expect(controller.message, isNot(refusal));
        },
      );
    }
  }

  test(
    'another launch path clears old guidance without a second scan',
    () async {
      host.missingCheckpoint = true;
      await controller.check();
      expect(controller.message, contains('Scan and select'));
      recovery.launch = const RuntimeSetup(
        modelPath: '/other/Qwen3.8-27B-4bit',
        python: '/venv/python',
        backend: RuntimeBackend.mlx,
      );
      await controller.check();
      expect(controller.message, isNot(contains('Scan and select')));
      expect(host.scans, 1);
      expect(host.starts, 0);
    },
  );

  for (final change in ['worker', 'endpoint', 'model']) {
    test('offline polls retire runtime refusal when $change changes', () async {
      recovery.changed = true;
      await controller.check();
      final refusal = controller.message;
      expect(refusal, contains('Saved runtime changed'));
      await controller.check();
      expect(controller.message, refusal);
      if (change == 'worker') {
        host.serviceIdentity = Object();
      } else {
        await settings.save(
          change == 'endpoint' ? alias : const LocalModelConfig(model: 'other'),
        );
      }
      await controller.check();
      expect(controller.message, isNot(refusal));
      expect(host.scans, 1);
      expect(host.starts, 0);
    });
  }

  test(
    'interpreter refusal stays private and clears on healthy reconnect',
    () async {
      recovery.invalidInterpreter = true;
      await controller.check();
      await controller.check();
      expect(controller.message, contains('Saved runtime changed'));
      expect(controller.message, isNot(contains('PRIVATE_PATH')));
      connection.report = _ready();
      expect(await controller.permits(_config), isTrue);
      expect(controller.message, startsWith('Ready'));
      expect(host.starts, 0);
    },
  );

  for (final peer in ['ready', 'wrong checkpoint', 'no inventory', 'offline']) {
    test(
      'contended startup rechecks the peer before reporting failure: $peer',
      () async {
        final phases = <RecoveryPhase>[];
        controller.addListener(() => phases.add(controller.phase));
        host.fail = true;
        host.onStart = () => recovery.available = false;

        await controller.check();
        expect(controller.phase, RecoveryPhase.checking);
        expect(controller.canDispatch(_config), isFalse);
        expect(phases, isNot(contains(RecoveryPhase.error)));
        expect(host.ownsProcess, isFalse);

        if (peer != 'offline') {
          connection.report = peer == 'wrong checkpoint'
              ? _ready(path: '/elsewhere/Qwen3.8-27B-4bit')
              : _ready();
        }
        advertised = peer != 'no inventory';
        expect(await controller.permits(_config), peer == 'ready');
        expect(
          controller.phase,
          peer == 'ready' ? RecoveryPhase.ready : RecoveryPhase.error,
        );
        expect(controller.message, isNot(contains('PRIVATE_PATH')));
        expect(host.starts, 1);
        expect(host.scans, 1);
        expect(host.ownsProcess, isFalse);
        expect(host.stops, 0);
      },
    );
  }

  test(
    'Stop while rechecking a contended startup keeps dispatch disabled',
    () async {
      host.fail = true;
      host.onStart = () {
        recovery.available = false;
        recovery.onPortCheck = () => host.requests.add(null);
      };
      controller.initialize();
      await controller.check();
      expect(controller.phase, RecoveryPhase.stopped);
      connection.report = _ready();
      await controller.retry();
      expect(await controller.permits(_config), isFalse);
      expect(host.starts, 1);
      expect(host.stops, 0);
    },
  );

  for (final change in ['endpoint', 'model', 'launch', 'preferences']) {
    test('pending Retry checks for changes to $change', () async {
      host.fail = true;
      await controller.check();
      expect(host.starts, 1);
      expect(controller.phase, RecoveryPhase.error);

      host.fail = false;
      final held = connection.waiting = Completer<void>();
      final poll = controller.check();
      await Future<void>.delayed(Duration.zero);
      final retry = controller.retry();
      switch (change) {
        case 'endpoint':
          await settings.save(alias);
        case 'model':
          await settings.save(const LocalModelConfig(model: 'other'));
        case 'launch':
          controller.manualLaunch(true);
          controller.manualLaunch(false);
        case 'preferences':
          await settings.save(const LocalModelConfig(chatOutputTokens: 512));
      }
      held.complete();
      await Future.wait([poll, retry]);

      // A preference alone does not invalidate the same connection's Retry.
      if (change != 'preferences') {
        await controller.check();
        expect(host.starts, 1);
        expect(host.scans, 1);
        if (change == 'model') await settings.save(_config);
        await controller.retry();
      }
      expect(host.starts, 2);
      expect(host.scans, 2);
      expect(host.stops, 0);
    });
  }

  test(
    'pending Retry cannot refund a launch with unreadable settings',
    () async {
      host.fail = true;
      await controller.check();
      final held = connection.waiting = Completer<void>();
      final poll = controller.check();
      final retry = controller.retry();
      final cache = (settings.records as ConditionalRecords).cache;
      final before = cache[ModelSettingsStore.activeKey]!;
      cache[ModelSettingsStore.activeKey] = '{PRIVATE_SETTINGS';
      held.complete();
      await Future.wait([poll, retry]);
      expect(controller.phase, RecoveryPhase.error);
      expect(controller.message, isNot(contains('PRIVATE_SETTINGS')));
      cache[ModelSettingsStore.activeKey] = before;
      await controller.check();
      expect(host.starts, 1);
      expect(host.scans, 1);
    },
  );

  test('pending Retry cannot launch after the observed worker exits', () async {
    host.serviceIdentity = Object();
    host.ownsProcess = true;
    await controller.check();
    expect(controller.phase, RecoveryPhase.error);
    final held = connection.waiting = Completer<void>();
    final poll = controller.check();
    final retry = controller.retry();
    host.ownsProcess = false;
    host.serviceIdentity = null;
    held.complete();
    await Future.wait([poll, retry]);
    expect(host.starts, 0);
    expect(host.scans, 0);

    await controller.retry();
    expect(host.starts, 1);
    expect(host.stops, 0);
  });

  test('a changed connection does not retry a failed start or scan', () async {
    host.fail = true;
    await controller.check();
    expect(host.starts, 1);
    await settings.save(alias);
    await controller.check();
    expect(host.starts, 1);
    expect(host.scans, 1);

    recovery.changed = true;
    await controller.retry();
    expect(host.scans, 2);
    await settings.save(_config);
    await controller.check();
    expect(host.scans, 2);
    expect(host.starts, 1);
    expect(host.stops, 0);
  });

  group('warm managed connection', () {
    late DateTime now;
    const offline = RuntimeHealth(ready: false, detail: 'PRIVATE_FAILURE');

    setUp(() {
      controller.dispose();
      now = DateTime.utc(2026);
      host.recovered = true;
      host.serviceIdentity = Object();
      connection = _Connection()..report = _ready();
      controller = RuntimeRecoveryController(
        host: host,
        settings: settings,
        connection: connection,
        recovery: recovery,
        inventory: (_) => inventory(),
        now: () => now,
      );
    });

    for (final replacement in [false, true]) {
      test(
        'reverified readiness at deadline, replacement $replacement',
        () async {
          final launch = Object();
          host.serviceIdentity = ManagedRuntimeObservation(launch);
          host.serviceLoading = true;
          await controller.check();
          final current = controller.captureConnectionGuard(_config);
          expect(current(), isTrue);

          now = now.add(controller.timeout);
          host.serviceIdentity = ManagedRuntimeObservation(
            replacement ? Object() : launch,
          );
          host.serviceLoading = false;
          expect(current(), isFalse);
          expect(await controller.permits(_config), replacement);
          if (!replacement) {
            expect(controller.message, contains('timed out'));
            expect(controller.canDispatch(_config), isFalse);
          }
          expect(host.starts, 0);
        },
      );
    }

    test('reclaiming a launch cannot admit stale health', () async {
      final launch = Object();
      host.serviceIdentity = ManagedRuntimeObservation(launch);
      final held = connection.waiting = Completer<void>();
      final admitted = controller.permits(_config);
      await connection.entered.future.timeout(const Duration(seconds: 2));
      host.serviceIdentity = ManagedRuntimeObservation(launch);
      held.complete();
      expect(await admitted, isFalse);
      expect(controller.canDispatch(_config), isFalse);
      expect(await controller.permits(_config), isTrue);
    });

    for (final stage in ['health', 'inventory']) {
      for (final late in [false, true]) {
        final timing = late ? 'at' : 'just before';
        test(
          'chat edit during startup $stage rechecks $timing the deadline',
          () async {
            host.serviceLoading = true;
            await controller.check();
            expect(controller.phase, RecoveryPhase.loading);
            host.serviceLoading = false;

            final started = now;
            now = started.add(const Duration(minutes: 1));
            const edited = LocalModelConfig(chatOutputTokens: 512);
            if (stage == 'health') {
              final held = connection.waiting = Completer<void>();
              final first = controller.permits(_config);
              await connection.entered.future.timeout(
                const Duration(seconds: 2),
              );
              await settings.save(edited);
              held.complete();
              expect(await first, isFalse);
            } else {
              inventory = () async {
                await settings.save(edited);
                return true;
              };
              expect(await controller.permits(_config), isFalse);
            }
            expect(controller.canDispatch(edited), isFalse);
            final record = settings.loadForUpdate().record;
            const tick = Duration(microseconds: 1);
            now = started.add(controller.timeout - tick);
            inventory = () async {
              if (late) now = now.add(tick);
              return true;
            };
            expect(await controller.permits(edited), !late);
            if (late) {
              expect(controller.message, contains('timed out'));
              expect(controller.canDispatch(edited), isFalse);
              if (stage == 'health') {
                await controller.check();
              } else {
                await controller.retry();
              }
            }
            expect(controller.canDispatch(edited), isTrue);
            expect(settings.loadForUpdate().record, record);
            expect(host.starts, 0);
            expect(host.stops, 0);
          },
        );
      }
    }

    for (final change in ['Stop', 'replacement']) {
      test('$change during verification takes priority over timeout', () async {
        host.serviceLoading = true;
        controller.initialize();
        await controller.check();
        expect(controller.phase, RecoveryPhase.loading);
        host.serviceLoading = false;
        final entered = Completer<void>();
        final held = Completer<void>();
        inventory = () async {
          if (!entered.isCompleted) entered.complete();
          await held.future;
          return true;
        };
        final pending = controller.permits(_config);
        await entered.future.timeout(const Duration(seconds: 2));
        now = now.add(controller.timeout);
        if (change == 'Stop') {
          await host.stop();
        } else {
          host.serviceIdentity = Object();
        }
        held.complete();
        expect(await pending, isFalse);
        if (change == 'Stop') {
          expect(controller.phase, RecoveryPhase.stopped);
          await controller.retry();
          expect(await controller.permits(_config), isFalse);
        } else {
          expect(controller.phase, RecoveryPhase.checking);
          expect(await controller.permits(_config), isTrue);
        }
        expect(host.starts, 0);
      });
    }

    for (final stage in ['health', 'inventory', 'launch confirmation']) {
      for (final late in [false, true]) {
        final timing = late ? 'at' : 'just before';
        test('restored $stage returns $timing the deadline', () async {
          host.serviceLoading = true;
          await controller.check();
          expect(controller.phase, RecoveryPhase.loading);
          host.serviceLoading = false;
          final before = settings.loadForUpdate().record;
          const tick = Duration(microseconds: 1);
          now = now.add(controller.timeout - tick);
          final held = Completer<void>();
          final entered = Completer<void>();
          if (stage == 'health') {
            connection.waiting = held;
          } else if (stage == 'inventory') {
            inventory = () async {
              if (!entered.isCompleted) entered.complete();
              await held.future;
              return true;
            };
          } else {
            var reads = 0;
            recovery.onIdentity = () async {
              if (++reads == 2) {
                entered.complete();
                await held.future;
              }
            };
          }

          final dispatch = controller.permits(_config);
          await (stage == 'health' ? connection.entered : entered).future
              .timeout(const Duration(seconds: 2));
          if (late) now = now.add(tick);
          held.complete();
          expect(await dispatch, !late);
          if (late) {
            expect(controller.message, contains('timed out'));
            expect(controller.canDispatch(_config), isFalse);
            // A fresh automatic poll or a user retry can verify the same worker.
            if (stage == 'inventory') {
              await controller.retry();
            } else {
              await controller.check();
            }
          }
          expect(controller.canDispatch(_config), isTrue);
          expect(settings.loadForUpdate().record, before);
          expect(host.starts, 0);
          expect(host.stops, 0);
        });
      }
    }

    for (final (prior, reopen) in [
      ('ready', false),
      ('busy', false),
      ('failed inventory', false),
      ('busy', true),
      ('failed inventory', true),
    ]) {
      final state = reopen ? '$prior on reopen' : prior;
      test('health failure after $state keeps Retry available', () async {
        if (!reopen) {
          await controller.check();
          expect(controller.canDispatch(_config), isTrue);
        }
        if (prior == 'busy') {
          connection.report = _ready(busy: true);
          await controller.check();
          expect(controller.phase, RecoveryPhase.busy);
          expect(controller.canDispatch(_config), isFalse);
        } else if (prior == 'failed inventory') {
          advertised = false;
          await controller.check();
          expect(controller.message, contains('inventory'));
          expect(controller.canDispatch(_config), isFalse);
        }

        void expectRetryable() {
          expect(controller.phase, RecoveryPhase.error);
          expect(controller.loading, isFalse);
          expect(controller.message, contains('health check failed'));
          expect(controller.message, contains('retry'));
          expect(controller.message, isNot(contains('PRIVATE_FAILURE')));
          expect(controller.canDispatch(_config), isFalse);
          expect(host.ownsProcess, isTrue);
        }

        connection.report = offline;
        await controller.check();
        expectRetryable();
        now = now.add(controller.timeout);
        expect(await controller.permits(_config), isFalse);
        expectRetryable();
        await controller.retry();
        expectRetryable();

        // Recheck idle state, inventory and the saved launch after a loss.
        connection.report = _ready(busy: true);
        expect(await controller.permits(_config), isFalse);
        expect(controller.phase, RecoveryPhase.busy);
        connection.report = _ready();
        advertised = false;
        expect(await controller.permits(_config), isFalse);
        expect(controller.message, contains('inventory'));
        advertised = true;
        inventory = () async {
          recovery.launch = null;
          return true;
        };
        expect(await controller.permits(_config), isFalse);
        expect(controller.phase, RecoveryPhase.checking);
        recovery.launch = _saved;
        inventory = () async => true;
        await controller.check();
        expect(controller.canDispatch(_config), isTrue);
        expect(host.scans, 0);
        expect(host.starts, 0);
        expect(host.stops, 0);
      });
    }

    for (final stage in ['health loss', 'inventory']) {
      test(
        'chat preferences during $stage keep Retry but retire dispatch',
        () async {
          await controller.check();
          expect(controller.canDispatch(_config), isTrue);
          const edited = LocalModelConfig(chatOutputTokens: 512);
          if (stage == 'health loss') {
            connection.report = offline;
            final held = connection.waiting = Completer<void>();
            final poll = controller.check();
            await settings.save(edited);
            held.complete();
            await poll;
          } else {
            inventory = () async {
              await settings.save(edited);
              return true;
            };
            await controller.check();
          }
          expect(controller.phase, RecoveryPhase.checking);
          expect(controller.canDispatch(edited), isFalse);
          expect(controller.canDispatch(_config), isFalse);

          connection.report = offline;
          expect(await controller.permits(edited), isFalse);
          expect(controller.phase, RecoveryPhase.error);
          expect(controller.message, contains('health check failed'));
          await controller.retry();
          expect(controller.phase, RecoveryPhase.error);
          connection.report = _ready();
          inventory = () async => false;
          expect(await controller.permits(edited), isFalse);
          inventory = () async => true;
          expect(await controller.permits(edited), isTrue);
          expect(settings.load().chatOutputTokens, 512);
          expect(host.starts, 0);
          expect(host.stops, 0);
          expect(host.scans, 0);
        },
      );
    }

    for (final change in ['endpoint', 'model', 'worker']) {
      test(
        'changing $change during health loss retires the warm observation',
        () async {
          await controller.check();
          connection.report = offline;
          final held = connection.waiting = Completer<void>();
          final poll = controller.check();
          if (change == 'worker') {
            host.serviceIdentity = Object();
          } else {
            await settings.save(
              change == 'endpoint'
                  ? alias
                  : const LocalModelConfig(model: 'other'),
            );
          }
          held.complete();
          await poll;
          expect(controller.phase, RecoveryPhase.checking);
          await settings.save(_config);
          await controller.check();
          expect(controller.phase, RecoveryPhase.loading);
          expect(controller.canDispatch(_config), isFalse);
          now = now.add(controller.timeout);
          await controller.check();
          expect(controller.message, contains('startup timed out'));
          expect(host.starts, 0);
          expect(host.stops, 0);
        },
      );
    }

    for (final state in [
      'a replacement worker',
      'reported loading',
      'a first mismatch',
    ]) {
      test('$state keeps the full startup deadline', () async {
        if (state == 'a first mismatch') {
          connection.report = _ready(path: '/other');
          await controller.check();
          expect(controller.message, contains('Different model'));
        } else {
          await controller.check();
          expect(controller.canDispatch(_config), isTrue);
        }
        if (state == 'a replacement worker') {
          host.ownsProcess = false;
          host.serviceIdentity = Object();
        } else if (state == 'reported loading') {
          host.serviceLoading = true;
        }
        connection.report = offline;
        await controller.check();
        expect(controller.phase, RecoveryPhase.loading);
        expect(controller.canDispatch(_config), isFalse);
        now = now.add(controller.timeout);
        await controller.check();
        expect(controller.message, contains('startup timed out'));
        expect(host.starts, 0);
        expect(host.stops, 0);
      });
    }
  });

  for (final restored in [true, false]) {
    final source = restored ? 'reconnected' : 'automatically started';
    test('$source replacement gets its own readiness deadline', () async {
      controller.dispose();
      var now = DateTime.utc(2026);
      const limit = Duration(minutes: 3);
      controller = RuntimeRecoveryController(
        host: host,
        settings: settings,
        connection: connection,
        recovery: recovery,
        inventory: (_) => inventory(),
        now: () => now,
        timeout: limit,
      );
      host.recovered = true;
      host.serviceIdentity = Object();
      host.serviceLoading = true;
      controller.initialize();
      await controller.check();
      expect(controller.phase, RecoveryPhase.loading);

      now = now.add(limit);
      await controller.check();
      expect(controller.message, contains('timed out'));
      await controller.check();
      expect(controller.phase, RecoveryPhase.error);
      expect(host.starts, 0);

      host.ownsProcess = false;
      host.recovered = restored;
      host.serviceLoading = restored;
      host.serviceIdentity = restored ? Object() : null;
      await controller.check();
      expect(controller.phase, RecoveryPhase.loading);
      expect(host.starts, restored ? 0 : 1);
      expect(controller.canDispatch(_config), isFalse);

      // Grace applies once per worker. Polling must not postpone its deadline.
      now = now.add(limit - const Duration(seconds: 1));
      await controller.check();
      expect(controller.phase, RecoveryPhase.loading);
      now = now.add(const Duration(seconds: 1));
      await controller.check();
      expect(controller.message, contains('timed out'));
      await controller.retry();
      expect(controller.phase, RecoveryPhase.loading);
      expect(host.starts, restored ? 0 : 1);

      await host.stop();
      await controller.retry();
      expect(controller.phase, RecoveryPhase.stopped);
      expect(host.starts, restored ? 0 : 1);
    });
  }

  test('overlapping checks launch once, timeout, retry and recover after later exit', () async {
    await Future.wait([controller.check(), controller.check()]);
    expect(host.starts, 1);
    expect(controller.phase, RecoveryPhase.error);
    expect(controller.message, contains('timed out'));
    connection.report = _ready();
    await controller.retry();
    expect(await controller.permits(_config), isTrue);
    expect(host.starts, 1);
    host.ownsProcess = false;
    connection.report = const RuntimeHealth(ready: false, detail: 'lost');
    await controller.check();
    await controller.check();
    expect(host.starts, 2);
  });

  test(
    'failed launch cannot attach guidance to a replacement worker',
    () async {
      host.fail = true;
      host.onStart = () => host.serviceIdentity = Object();
      await controller.check();
      expect(controller.message, isNot(contains('Python')));
      expect(controller.canDispatch(_config), isFalse);
      await controller.check();
      expect(host.starts, 1);
      expect(host.stops, 0);
    },
  );

  test(
    'failed launch is bounded and hides private details until explicit retry',
    () async {
      host.fail = true;
      await controller.check();
      expect(controller.phase, RecoveryPhase.error);
      expect(controller.message, isNot(contains('PRIVATE_PATH')));
      final guidance = controller.message;
      expect(guidance, contains('Python'));
      await controller.check();
      expect(controller.message, guidance);
      await settings.save(const LocalModelConfig(chatOutputTokens: 512));
      expect(
        await controller.permits(const LocalModelConfig(chatOutputTokens: 512)),
        isFalse,
      );
      expect(controller.message, guidance);
      await controller.check();
      expect(host.starts, 1);
      host.fail = false;
      await controller.retry();
      expect(host.starts, 2);
    },
  );

  test(
    'authenticated loading service can be stopped before first connection save',
    () async {
      (settings.records as ConditionalRecords).cache.clear();
      host.recovered = true;
      host.serviceLoading = true;
      controller.initialize();
      await controller.check();
      expect(host.ownsProcess, isTrue);
      await host.stop();
      host.recovered = false;
      host.serviceLoading = false;
      await controller.retry();
      expect(controller.phase, RecoveryPhase.stopped);
      expect(host.starts, 0);
      connection.report = _ready();
      await controller.connected(_config);
      expect(controller.ready, isTrue);
      expect(host.ownsProcess, isFalse);
    },
  );

  test(
    'initial port collision with a verified peer waits for reconnect',
    () async {
      recovery.available = false;
      host.onObserve = () async => true;
      await controller.check();
      expect(controller.phase, RecoveryPhase.checking);
      expect(host.ownsProcess, isFalse);
      expect(controller.canDispatch(_config), isFalse);
      connection.report = _ready();
      host.recovered = true;
      await controller.check();
      expect(controller.ready, isTrue);
      expect(host.starts, 0);
      expect(host.scans, 0);
    },
  );

  test(
    'initial port collision with an unknown listener keeps the attempt',
    () async {
      recovery.available = false;
      await controller.check();
      expect(controller.message, contains('occupied'));
      expect(host.scans, 0);
      expect(host.starts, 0);
      expect(host.stops, 0);
      recovery.available = true;
      await controller.check();
      expect(host.starts, 1);
    },
  );

  for (final stage in [
    'ready health',
    'health timeout',
    'identity',
    'busy identity',
    'port probe',
  ]) {
    for (final change in const {
      'chat limit': LocalModelConfig(chatOutputTokens: 512),
      'endpoint': LocalModelConfig(baseUrl: 'http://127.0.0.1:9001/v1'),
      'model': LocalModelConfig(model: 'other'),
    }.entries) {
      test(
        'only the same peer can preserve Stop when ${change.key} changes during $stage',
        () async {
          var observed = false;
          host.onObserve = () async => observed = true;
          if (stage == 'port probe') {
            recovery.available = false;
            recovery.onPortCheck = () => settings.save(change.value);
            await controller.check();
          } else if (stage == 'identity' || stage == 'busy identity') {
            recovery.onIdentity = () async {
              host.working = stage == 'busy identity';
              await settings.save(change.value);
            };
            await controller.check();
          } else {
            if (stage == 'ready health') connection.report = _ready();
            final held = connection.waiting = Completer<void>();
            final poll = controller.check();
            await connection.entered.future;
            await settings.save(change.value);
            held.complete();
            await poll;
          }

          expect(observed, change.key == 'chat limit');
          expect(controller.message, contains('connection changed'));
          expect(controller.canDispatch(_config), isFalse);
          expect(
            controller.canDispatch(change.value),
            change.key == 'endpoint',
          );
          expect(host.ownsProcess, isFalse);
          expect(host.scans, 0);
          expect(host.starts, 0);
        },
      );
    }
  }

  test(
    'first peer observation discards a stale port error after settings change',
    () async {
      recovery.available = false;
      host.onObserve = () async {
        await settings.save(alias);
        return false;
      };
      await controller.check();
      expect(controller.message, contains('connection changed'));
      expect(host.starts, 0);
      expect(host.scans, 0);
    },
  );

  for (final busy in [false, true]) {
    test(
      'first peer observation cannot publish after disposal, busy=$busy',
      () async {
        recovery.available = false;
        host.working = busy;
        late String previous;
        host.onObserve = () async {
          previous = controller.message;
          controller.dispose();
          return busy;
        };
        await controller.check();
        expect(controller.isDisposed, isTrue);
        expect(controller.message, previous);
        expect(host.starts, 0);
      },
    );
  }

  for (final stage in ['health', 'identity']) {
    test(
      'setup busy during $stage preserves peer Stop before port check',
      () async {
        recovery.available = false;
        final held = connection.waiting = Completer<void>();
        host.onObserve = () async {
          host.requests.add(null);
          return true;
        };
        controller.initialize();
        await connection.entered.future.timeout(const Duration(seconds: 2));
        if (stage == 'health') {
          host.working = true;
        } else {
          recovery.onIdentity = () async {
            host.working = true;
          };
        }
        held.complete();
        await controller.check();
        host.working = false;
        host.onObserve = null;
        recovery.onIdentity = null;
        recovery.available = true;
        await controller.check();
        await controller.retry();
        expect(controller.phase, RecoveryPhase.stopped);
        expect(controller.canDispatch(_config), isFalse);
        expect(host.scans, 0);
        expect(host.starts, 0);
        expect(host.stops, 0);
      },
    );
  }

  for (final busy in [false, true]) {
    test(
      'failed or busy health revokes dispatch before observation, busy=$busy',
      () async {
        connection.report = _ready();
        await controller.check();
        expect(controller.canDispatch(_config), isTrue);

        host.working = true;
        connection.report = busy
            ? _ready(busy: true)
            : const RuntimeHealth(ready: false, detail: 'offline');
        final observing = Completer<void>();
        final release = Completer<void>();
        host.onObserve = () async {
          observing.complete();
          await release.future;
          return false;
        };
        final poll = controller.check();
        try {
          await observing.future.timeout(const Duration(seconds: 2));
          expect(controller.canDispatch(_config), isFalse);
        } finally {
          release.complete();
          await poll;
        }
        expect(controller.canDispatch(_config), isFalse);
        expect(host.starts, 0);
      },
    );
  }

  test('a peer Stop after a failed launch survives Retry', () async {
    host.fail = true;
    controller.initialize();
    await controller.check();
    expect(controller.phase, RecoveryPhase.error);
    expect(host.starts, 1);
    host.fail = false;
    recovery.onIdentity = () async {
      host.onObserve = () async {
        host.requests.add(null);
        return true;
      };
    };
    await controller.check();
    recovery.onIdentity = null;
    host.onObserve = null;
    await controller.retry();
    expect(controller.phase, RecoveryPhase.stopped);
    expect(controller.canDispatch(_config), isFalse);
    expect(host.starts, 1);
  });

  test('setup busy without a peer defers one automatic startup', () async {
    host.working = true;
    await controller.check();
    expect(controller.message, contains('Waiting for runtime setup'));
    expect(controller.canDispatch(_config), isFalse);
    expect(host.scans, 0);
    expect(host.starts, 0);

    host.working = false;
    await controller.check();
    expect(host.scans, 1);
    expect(host.starts, 1);
  });

  test('setup release during observation waits for peer reconnect', () async {
    host.working = true;
    host.onObserve = () async {
      host.working = false;
      return true;
    };
    await controller.check();
    expect(controller.message, contains('Checking the local service'));
    expect(controller.canDispatch(_config), isFalse);
    expect(host.ownsProcess, isFalse);
    host.recovered = true;
    connection.report = _ready();
    expect(await controller.permits(_config), isTrue);
    expect(host.scans, 0);
    expect(host.starts, 0);
  });

  test(
    'first peer observation retains Stop evidence during setup contention',
    () async {
      recovery.available = false;
      recovery.onPortCheck = () {
        host.working = true;
      };
      var observed = false;
      host.onObserve = () async => observed = true;
      await controller.check();
      expect(observed, isTrue);
      expect(controller.message, contains('Waiting for runtime setup'));
      expect(host.starts, 0);
      expect(host.scans, 0);
      expect(controller.canDispatch(_config), isFalse);
    },
  );

  test('a Stop during the first peer observation survives Retry', () async {
    recovery.available = false;
    host.onObserve = () async {
      host.requests.add(null);
      return true;
    };
    controller.initialize();
    await controller.check();
    recovery.available = true;
    await controller.retry();
    expect(controller.phase, RecoveryPhase.stopped);
    expect(host.starts, 0);
    expect(host.scans, 0);
  });

  test('untrusted form, changed interpreter and occupied port never start a worker', () async {
    recovery.launch = null;
    await controller.check();
    recovery.launch = _saved;
    recovery.available = false;
    await controller.check();
    expect(controller.message, contains('occupied'));
    recovery.available = true;
    recovery.changed = true;
    await controller.check();
    expect(host.starts, 0);
    expect(host.stops, 0);
  });

  test(
    'managed checks refuse model, path, backend, phase or inventory mismatches',
    () async {
      for (final value in [
        _ready(model: 'other'),
        _ready(path: '/other'),
        _ready(device: LoadedRuntimeDevice.torchMps),
        _ready(device: null),
        _ready(busy: true),
      ]) {
        connection.report = value;
        expect(await controller.permits(_config), isFalse);
      }
      expect(controller.phase, RecoveryPhase.busy);
      connection.report = _ready();
      advertised = false;
      expect(await controller.permits(_config), isFalse);
      advertised = true;
      expect(await controller.permits(_config), isTrue);
      expect(
        await controller.permits(const LocalModelConfig(model: 'other')),
        isFalse,
      );
      expect(
        await controller.permits(const LocalModelConfig(baseUrl: 'bad')),
        isFalse,
      );
      expect(host.starts, 0);
      expect(host.stops, 0);
      expect(host.ownsProcess, isFalse);
    },
  );

  test('manual startup retires an outstanding automatic launch', () async {
    connection.waiting = Completer<void>();
    final check = controller.check();
    await Future<void>.delayed(Duration.zero);
    controller.manualLaunch(true);
    connection.waiting!.complete();
    await check;
    expect(host.starts, 0);
    expect(await controller.permits(_config), isFalse);
  });

  test('disposed controller never starts or publishes a late result', () async {
    connection.waiting = Completer<void>();
    final check = controller.check();
    await Future<void>.delayed(Duration.zero);
    controller.dispose();
    connection.waiting!.complete();
    await check;
    expect(host.starts, 0);
    expect(controller.ready, isFalse);
  });

  test('setup reopens the exact checkpoint and keeps Stop suppression through polling', () async {
    RuntimeRecoveryController.instance = controller;
    final store = RuntimeSetupStore(settings.records);
    await store.save(_saved);
    final setup = RuntimeSetupController(
      store: store,
      modelStore: settings,
      host: host,
      connection: _Connection(),
    );
    addTearDown(setup.dispose);
    setup.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(setup.selected?.path, _saved.modelPath);
    expect(host.starts, 0);
    host.ownsProcess = true;
    controller.initialize();
    await controller.check();
    await setup.stop();
    await controller.check();
    expect(controller.phase, RecoveryPhase.stopped);
    expect(host.starts, 0);
  });
}
