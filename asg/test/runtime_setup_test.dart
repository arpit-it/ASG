// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/models/model_catalog.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/models/runtime_capabilities.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_host.dart';
import 'package:asg/services/cpu_environment_preparation_host.dart';
import 'package:asg/services/cpu_runtime_launch_host.dart';
import 'package:asg/services/runtime_host_native.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/views/runtime_setup_screen.dart';
import 'package:asg/views/studio_app.dart';
import 'package:asg/views/dashboard.dart';
import 'package:asg/services/studio_store.dart';

import 'model_settings_controller_test.dart' show probeLimitCases;

// The filesystem-only scanner is portable; production managed setup stays macOS-only.
class ScanningRuntimeHost extends NativeRuntimeHost {
  @override
  bool get supported => true;
}

class FakeRuntimeHost implements RuntimeHost {
  FakeRuntimeHost({this.supported = true});
  @override
  final bool supported;
  @override
  bool ownsProcess = false;
  @override
  bool get loading => false;
  @override
  bool get working => false;
  int downloads = 0, stops = 0;
  @override
  Stream<String> get events => const Stream.empty();
  @override
  Future<String?> chooseDirectory() async => '/models';
  @override
  Future<String?> choosePython() async => '/python';
  @override
  Future<List<ModelCandidate>> scan(String path) async => [
    ModelCandidate(
      path: path,
      name: 'Qwen3.8-27B-4bit',
      supported: true,
      detail: 'Complete checkpoint',
    ),
  ];
  @override
  Future<void> prepare(
    String python, {
    RuntimeBackend backend = RuntimeBackend.auto,
  }) async {}
  @override
  Future<RuntimeCapabilities> discover(String python) async =>
      throw UnimplementedError();
  @override
  Future<String> download(RuntimeSetup setup) async {
    downloads++;
    return '/models/Qwen3.8-27B-4bit';
  }

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    ownsProcess = true;
  }

  @override
  Future<void> stop() async {
    if (!ownsProcess) throw StateError('Not owned');
    ownsProcess = false;
    stops++;
  }
}

class DownloadRuntimeHost extends FakeRuntimeHost {
  bool fail = true;
  Completer<void>? gate;
  final entered = Completer<void>();
  int scans = 0;
  @override
  Future<String> download(RuntimeSetup setup) async {
    downloads++;
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (fail) {
      throw FileSystemException(
        'PRIVATE_DOWNLOAD token=secret',
        '/private/model',
      );
    }
    return '/models/downloaded';
  }

  @override
  Future<List<ModelCandidate>> scan(String path) async {
    scans++;
    return super.scan(path);
  }
}

class ScanResultHost extends DownloadRuntimeHost {
  List<ModelCandidate>? result;

  @override
  Future<List<ModelCandidate>> scan(String path) async {
    return result ?? await super.scan(path);
  }
}

class _ManagedIdHost extends ScanResultHost {
  String? launched;

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    launched = modelId;
  }
}

class StartRuntimeHost extends FakeRuntimeHost {
  bool fail = true;
  Completer<void>? gate;
  final entered = Completer<void>();
  int launches = 0;
  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    launches++;
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (fail) {
      throw ProcessException('/private/python', [
        'token=PRIVATE_START',
      ], 'PRIVATE_START failed');
    }
    await super.start(setup, modelId);
  }
}

class ChangingCheckpointHost extends FakeRuntimeHost {
  String change = '';
  int launches = 0;

  @override
  Future<List<ModelCandidate>> scan(String path) async => [
    for (var i = 0; i < (change == 'duplicate' ? 2 : 1); i++)
      ModelCandidate(
        path: path,
        name: change == 'name' ? 'replacement' : 'original',
        quantized: change == 'quantization',
        weightBytes: change == 'size' ? 2048 : 1024,
        detail: 'Fixture',
        supported: true,
      ),
  ];

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    launches++;
    throw StateError('Fixture stops before loading weights');
  }
}

class ScanRuntimeHost extends FakeRuntimeHost {
  bool fail = false;
  Completer<void>? gate;
  @override
  Future<List<ModelCandidate>> scan(String path) async {
    await gate?.future;
    if (fail) {
      throw FileSystemException('PRIVATE_SCAN token=secret', '/private/model');
    }
    return super.scan(path);
  }
}

class StopRuntimeHost extends FakeRuntimeHost {
  bool fail = true;
  Completer<void>? gate;
  @override
  Future<void> stop() async {
    await gate?.future;
    if (fail) {
      throw ProcessException('/private/python', [
        'token=PRIVATE_STOP',
      ], 'PRIVATE_STOP failed');
    }
    await super.stop();
  }
}

class PrepareRuntimeHost extends FakeRuntimeHost {
  bool fail = true;
  Completer<void>? gate;
  int preparations = 0;
  RuntimeBackend? preparedBackend;
  @override
  Future<void> prepare(
    String python, {
    RuntimeBackend backend = RuntimeBackend.auto,
  }) async {
    preparations++;
    preparedBackend = backend;
    await gate?.future;
    if (fail) {
      throw ProcessException('/private/python', [
        'token=PRIVATE_PREPARE',
      ], 'PRIVATE_PREPARE failed');
    }
  }
}

class CpuPrepareRuntimeHost extends PrepareRuntimeHost
    implements CpuEnvironmentPreparationHost {
  String? cpuPython;
  bool? consent;
  @override
  Future<void> prepareCpuEnvironment(
    String python, {
    required bool experimentalCpu,
  }) async {
    cpuPython = python;
    consent = experimentalCpu;
    await prepare(python);
  }
}

class CpuLaunchRuntimeHost extends FakeRuntimeHost
    implements CpuRuntimeLaunchHost {
  CpuLaunchRuntimeHost({super.supported});
  int launches = 0;
  bool fail = false;
  Completer<void>? gate;
  RuntimeSetup? received;
  String? model;
  int? threads, ceiling;
  Duration? deadline;
  @override
  Future<void> startCpuRuntime(
    RuntimeSetup setup,
    String modelId, {
    required bool experimentalCpu,
    int threads = 2,
    int? maxWeightBytes,
    Duration loadTimeout = const Duration(seconds: 180),
  }) async {
    expect(experimentalCpu, isTrue);
    launches++;
    received = setup;
    model = modelId;
    this.threads = threads;
    ceiling = maxWeightBytes;
    deadline = loadTimeout;
    await gate?.future;
    if (fail) throw StateError('PRIVATE_CPU /private/python token=secret');
    ownsProcess = true;
  }
}

class DelayedCpuStopHost extends CpuLaunchRuntimeHost {
  final release = Completer<void>();

  @override
  Future<void> stop() async {
    await super.stop();
    await release.future;
  }
}

class OrderedPickerHost extends FakeRuntimeHost {
  final first = Completer<String?>();
  int requests = 0;
  Future<String?> pick() =>
      ++requests == 1 ? first.future : Future.value('/new');

  @override
  Future<String?> chooseDirectory() => pick();
  @override
  Future<String?> choosePython() => pick();
}

class PickerStopHost extends OrderedPickerHost {
  final stopping = Completer<void>();

  @override
  Future<void> stop() => stopping.future;
}

class PickerRuntimeHost extends FakeRuntimeHost {
  bool fail = true;
  bool cancel = false;
  @override
  Future<String?> chooseDirectory() async {
    if (fail) {
      throw StateError('PRIVATE_PICKER_SENTINEL token=secret /private/models');
    }
    return cancel ? null : '/models';
  }

  @override
  Future<String?> choosePython() async {
    if (fail) {
      throw StateError('PRIVATE_PICKER_SENTINEL token=secret /private/python');
    }
    return cancel ? null : '/python';
  }
}

class DelayedStartupHost extends FakeRuntimeHost {
  Completer<void>? scanGate, launchGate;
  final entered = Completer<void>();
  int launches = 0;
  @override
  Future<List<ModelCandidate>> scan(String path) async {
    if (scanGate != null) {
      entered.complete();
      await scanGate!.future;
    }
    return super.scan(path);
  }

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    launches++;
    if (launchGate != null) {
      entered.complete();
      await launchGate!.future;
    }
    await super.start(setup, modelId);
  }

  @override
  Future<void> stop() async {
    if (ownsProcess) await super.stop();
  }
}

class CancelledLaunchHost extends DelayedStartupHost {
  int stopRequests = 0;
  bool failStop = true;
  Completer<void>? stopGate;
  final stopping = Completer<void>();
  @override
  Future<void> stop() async {
    if (!ownsProcess) return;
    stopRequests++;
    if (!stopping.isCompleted) stopping.complete();
    await stopGate?.future;
    if (failStop) {
      throw ProcessException('/private/python', [
        'token=PRIVATE_CLEANUP',
      ], 'PRIVATE_CLEANUP failed');
    }
    await super.stop();
  }
}

RuntimeConnection connection({
  required bool Function() ready,
  String model = 'Qwen3.8-27B-4bit',
  String? path,
  String? Function()? phase,
}) => RuntimeConnection(
  client: MockClient(
    (_) async => http.Response(
      jsonEncode({
        'status': ready() ? 'ready' : 'loading',
        'model': model,
        'model_path': path,
        'phase': ?phase?.call(),
      }),
      200,
    ),
  ),
);
Future<RuntimeSetupController> controller(
  FakeRuntimeHost host, {
  RuntimeConnection? api,
  ProviderFactory? createProvider,
  Future<ModelHardware> Function()? inspectMemory,
}) async {
  final prefs = await SharedPreferences.getInstance();
  return RuntimeSetupController(
    store: RuntimeSetupStore.fromPreferences(prefs),
    modelStore: ModelSettingsStore.fromPreferences(prefs),
    host: host,
    inspectMemory:
        inspectMemory ?? () async => const ModelHardware(appleSilicon: false),
    createProvider: createProvider,
    connection: api ?? connection(ready: () => false),
  );
}

class PendingConnectionStore extends ModelSettingsStore {
  PendingConnectionStore(super.records);
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> save(LocalModelConfig config) async {
    entered.complete();
    await release.future;
    await super.save(config);
  }
}

class FailingConnectionStore extends ModelSettingsStore {
  FailingConnectionStore(super.records);
  bool fail = true;
  @override
  Future<void> save(LocalModelConfig config) async {
    if (fail) {
      throw StateError('PRIVATE_SAVE_SENTINEL token=secret /private/record');
    }
    await super.save(config);
  }
}

class FailingSetupStore extends RuntimeSetupStore {
  FailingSetupStore(super.records);
  bool fail = true;
  @override
  Future<void> save(RuntimeSetup setup) async {
    if (fail) {
      throw StateError('PRIVATE_SETUP_SENTINEL token=secret /private/setup');
    }
    await super.save(setup);
  }
}

class SetupProbe implements ModelProvider {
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
  test('ambiguous persisted runtime setup refuses adoption and preserves raw settings', () async {
    final valid = jsonEncode(const RuntimeSetup().toJson());
    for (final raw in [
      valid.replaceFirst('{', '{"python":"other",'),
      valid.replaceFirst('{', r'{"pyth\u006fn":"other",'),
      valid.replaceFirst('{', '{"modelPath":"/other",'),
      valid.replaceFirst('{', '{"backend":"torch",'),
      valid.replaceFirst('{', '{"revision":"other",'),
    ]) {
      SharedPreferences.setMockInitialValues({'studio.runtimeSetup.v1': raw});
      final prefs = await SharedPreferences.getInstance();
      expect(
        RuntimeSetupStore.fromPreferences(prefs).load,
        throwsFormatException,
      );
      final c = await controller(FakeRuntimeHost());
      c.initialize();
      expect(c.error, contains('could not be loaded'));
      await c.saveSetup(const RuntimeSetup(python: 'replacement'));
      expect(prefs.getString('studio.runtimeSetup.v1'), raw);
      c.dispose();
    }
    SharedPreferences.setMockInitialValues({
      'studio.runtimeSetup.v1': '{"python":"legacy","modelPath":"","repository":"","downloadParent":""}',
    });
    final legacy = RuntimeSetupStore.fromPreferences(
      await SharedPreferences.getInstance(),
    ).load();
    expect(legacy.python, 'legacy');
    expect(legacy.backend, RuntimeBackend.auto);
    expect(legacy.revision, 'main');
  });

  for (final fails in [false, true]) {
    test(
      'catalog observation cannot survive managed Stop fails=$fails',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final store = RuntimeSetupStore.fromPreferences(prefs);
        final models = ModelSettingsStore.fromPreferences(prefs);
        await store.save(const RuntimeSetup(modelPath: '/models/current'));
        await models.save(const LocalModelConfig(model: 'current'));
        final started = Completer<void>();
        final pending = Completer<http.Response>();
        http.Response ready() => http.Response(
          jsonEncode({
            'status': 'ready',
            'phase': 'idle',
            'model': 'current',
            'model_path': '/models/current',
            'backend': 'mlx',
            'device': 'metal',
          }),
          200,
        );
        final host = CancelledLaunchHost()
          ..ownsProcess = true
          ..failStop = fails
          ..stopGate = Completer<void>();
        var delay = false;
        final c = RuntimeSetupController(
          store: store,
          modelStore: models,
          host: host,
          connection: RuntimeConnection(
            client: MockClient((_) async {
              if (delay) {
                delay = false;
                started.complete();
                return pending.future;
              }
              return ready();
            }),
          ),
        );
        addTearDown(c.dispose);
        c.initialize();
        await Future<void>.delayed(Duration.zero);
        delay = true;
        final observation = c.inspectRunningCatalogModel();
        await started.future.timeout(const Duration(seconds: 1));
        final stopping = c.stop();
        await host.stopping.future.timeout(const Duration(seconds: 1));
        expect(await c.inspectRunningCatalogModel(), isNull);
        host.stopGate!.complete();
        await stopping;
        expect(c.error != null, fails);
        pending.complete(ready());
        expect(await observation, isNull);
        expect((await c.inspectRunningCatalogModel())?.model, 'current');
      },
    );
  }
  test('resident observation requires fresh idle local MLX and exact persisted identity', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = RuntimeSetupStore.fromPreferences(prefs);
    final modelStore = ModelSettingsStore.fromPreferences(prefs);
    final revision = 'a' * 40;
    await store.save(
      RuntimeSetup(
        modelPath: '/models/current',
        repository: 'mlx-community/Qwen3.8-27B-4bit',
        revision: revision,
      ),
    );
    await modelStore.save(const LocalModelConfig(model: 'current'));
    final data = <String, Object?>{
      'status': 'ready',
      'phase': 'idle',
      'model': 'current',
      'model_path': '/models/current',
      'backend': 'mlx',
      'device': 'metal',
    };
    final c = RuntimeSetupController(
      store: store,
      modelStore: modelStore,
      host: FakeRuntimeHost(),
      connection: RuntimeConnection(
        client: MockClient((_) async => http.Response(jsonEncode(data), 200)),
      ),
    );
    c.initialize();
    final observed = await c.inspectRunningCatalogModel();
    expect(observed?.model, 'current');
    await c.saveSetup(
      RuntimeSetup(
        modelPath: '/models/current',
        repository: 'mlx-community/another-model',
        revision: 'b' * 40,
      ),
    );
    expect((await c.inspectRunningCatalogModel())?.model, 'current');
    for (final mismatch in [
      <String, Object?>{'phase': 'writing'},
      {'phase': null},
      {'model': 'other'},
      {'model_path': '/other'},
      {'backend': 'torch'},
      {'status': 'loading'},
    ]) {
      final original = Map<String, Object?>.of(data);
      data.addAll(mismatch);
      expect(await c.inspectRunningCatalogModel(), isNull);
      data
        ..clear()
        ..addAll(original);
    }
    c.dispose();
    expect(await c.inspectRunningCatalogModel(), isNull);
  });

  test('Download failure is private, terminal and retryable', () async {
    SharedPreferences.setMockInitialValues({});
    final host = DownloadRuntimeHost()..gate = Completer<void>();
    final c = await controller(host);
    await c.inspect('/models/existing');
    final selected = c.selected;
    const setup = RuntimeSetup(
      repository: 'owner/model',
      downloadParent: '/models',
    );
    final pending = c.download(setup);
    await host.entered.future;
    await c.download(setup);
    expect(host.downloads, 1);
    host.gate!.complete();
    await pending;
    expect(c.busy, isFalse);
    expect(c.status, 'Model download failed.');
    expect(c.error, contains('Could not download model files'));
    expect(c.error, contains('retry'));
    for (final secret in [
      'PRIVATE_DOWNLOAD',
      '/private/model',
      'token=secret',
    ]) {
      expect('${c.error} ${c.status} ${c.logs}', isNot(contains(secret)));
    }
    expect(c.selected, same(selected));
    expect(c.setup.repository, setup.repository);
    expect(host.scans, 1);
    host.fail = false;
    host.gate = null;
    await c.download(setup);
    expect(c.error, isNull);
    expect(c.selected?.path, '/models/downloaded');
    expect(c.status, contains('Download complete'));
    expect(host.downloads, 2);
    c.dispose();
  });
  for (final fail in [true, false]) {
    test('Disposed download completion is ignored (failure: $fail)', () async {
      SharedPreferences.setMockInitialValues({});
      final host = DownloadRuntimeHost()
        ..fail = fail
        ..gate = Completer<void>();
      final c = await controller(host);
      final pending = c.download(const RuntimeSetup(repository: 'owner/model'));
      await host.entered.future;
      final status = c.status;
      var notifications = 0;
      c.addListener(() => notifications++);
      c.dispose();
      host.gate!.complete();
      await pending;
      expect(c.error, isNull);
      expect(c.status, status);
      expect(host.scans, 0);
      expect(notifications, 0);
    });
  }

  test('Torch refuses quantized weights before saving or starting', () async {
    SharedPreferences.setMockInitialValues({});
    final host = ScanResultHost()
      ..result = const [
        ModelCandidate(
          path: '/models',
          name: 'quantized',
          supported: true,
          detail: 'Fixture',
          quantized: true,
        ),
      ];
    final c = await controller(
      host,
      api: connection(
        ready: () => host.ownsProcess,
        model: 'quantized',
        path: '/models',
      ),
    );
    addTearDown(c.dispose);
    await c.saveSetup(const RuntimeSetup(python: '/previous'));
    final saved = c.setup;
    final prefs = await SharedPreferences.getInstance();
    final before = {for (final key in prefs.getKeys()) key: prefs.get(key)};
    await c.inspect('/models');
    final selected = c.selected!;
    await c.start(const RuntimeSetup(backend: RuntimeBackend.torch));
    expect(host.ownsProcess, isFalse);
    expect(c.error, contains('unquantized'));
    expect(c.error, contains('MLX'));
    expect(c.selected, same(selected));
    expect(c.setup, same(saved));
    expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, before);

    await c.start(const RuntimeSetup(backend: RuntimeBackend.mlx));
    expect(c.error, isNull);
    expect(c.health.ready, isTrue);
    expect(host.ownsProcess, isTrue);
    expect(c.store.load().backend, RuntimeBackend.mlx);
    expect(c.modelStore.load().model, 'quantized');
  });

  test('Start launch failure is private, terminal and retryable', () async {
    SharedPreferences.setMockInitialValues({});
    final host = StartRuntimeHost();
    final c = await controller(
      host,
      api: connection(ready: () => host.ownsProcess, path: '/models'),
    );
    addTearDown(c.dispose);
    await c.inspect('/models');
    final selected = c.selected;
    final originalConnection = c.modelStore.load();
    await c.start(const RuntimeSetup(python: '/python'));
    final diagnostics = '${c.error} ${c.status} ${c.logs.join(' ')}';
    expect(diagnostics, isNot(contains('PRIVATE_START')));
    expect(diagnostics, isNot(contains('/private/')));
    expect(c.error, contains('retry'));
    expect(c.error, contains('Python'));
    expect(c.status, contains('failed'));
    expect(c.busy, isFalse);
    expect(c.selected, same(selected));
    expect(c.setup.modelPath, '/models');
    expect(
      [
        c.modelStore.load().baseUrl,
        c.modelStore.load().model,
        c.modelStore.load().chatOutputTokens,
      ],
      [
        originalConnection.baseUrl,
        originalConnection.model,
        originalConnection.chatOutputTokens,
      ],
    );
    expect(host.ownsProcess, isFalse);
    host.fail = false;
    await c.start(const RuntimeSetup(python: '/python'));
    expect(c.error, isNull);
    expect(c.health.ready, isTrue);
    expect(c.status, contains('Runtime ready'));
    expect(c.modelStore.load().model, 'Qwen3.8-27B-4bit');
    expect(host.launches, 2);
  });

  test(
    'Start excludes duplicate launch and ignores disposed failure',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = StartRuntimeHost()..gate = Completer<void>();
      final c = await controller(host);
      await c.inspect('/models');
      final pending = c.start(const RuntimeSetup());
      await host.entered.future;
      expect(c.busy, isTrue);
      await c.start(const RuntimeSetup());
      expect(host.launches, 1);
      final status = c.status;
      final savedConnection = [
        c.modelStore.load().baseUrl,
        c.modelStore.load().model,
        c.modelStore.load().chatOutputTokens,
      ];
      c.dispose();
      host.gate!.complete();
      await pending;
      expect(c.error, isNull);
      expect(c.status, status);
      expect([
        c.modelStore.load().baseUrl,
        c.modelStore.load().model,
        c.modelStore.load().chatOutputTokens,
      ], savedConnection);
      expect(host.ownsProcess, isFalse);
    },
  );

  for (final duringScan in [false, true]) {
    test(
      'managed start preserves owned process duringScan=$duringScan',
      () async {
        SharedPreferences.setMockInitialValues({});
        final host = ChangingCheckpointHost();
        final c = await controller(host);
        addTearDown(c.dispose);
        await c.inspect('/models');
        final setup = c.setup;
        host.ownsProcess = !duringScan;
        final pending = c.start(const RuntimeSetup());
        host.ownsProcess = true;
        await pending;
        expect(host.launches, 0);
        expect(host.stops, 0);
        expect(host.ownsProcess, isTrue);
        expect(c.setup, same(setup));
        expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
        expect(c.error, contains('already running'));
      },
    );
  }

  test(
    'managed model ID from an injected host must be valid before selection',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = _ManagedIdHost();
      final c = await controller(host);
      addTearDown(c.dispose);
      ModelCandidate candidate(String id) => ModelCandidate(
        path: '/same',
        name: id,
        supported: true,
        weightBytes: 1024,
        detail: 'Fixture',
      );
      final valid = candidate(' 模型 🚀 ');
      for (final invalid in [
        ' ',
        '\tPRIVATE',
        'model\n',
        '\ud800',
        'a' * 4097,
      ]) {
        final supplied = candidate(invalid);
        host.result = [supplied];
        await c.inspect('/models');
        c.select(supplied);
        expect(c.selected, isNull);
        final rejected = c.candidates.single;
        expect(rejected.supported, isFalse);
        expect(rejected.weightBytes, isNull);
        expect(rejected.detail, contains('model ID'));
        expect(rejected.detail, isNot(contains('PRIVATE')));
        await c.start(const RuntimeSetup(python: '/unused'));
        expect(host.launched, isNull);
        expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      }
      host.result = [candidate('bad\tid'), valid];
      await c.inspect('/models');
      expect(c.candidates.single.detail, contains('Multiple'));
      expect(c.selected, isNull);
      host.result = [valid];
      await c.inspect('/models');
      expect(c.selected, same(valid));
      await c.start(const RuntimeSetup(python: '/unused'));
      expect(host.launched, valid.name);
    },
  );

  for (final editFolder in [true, false]) {
    test(
      'selection notification preserves newer intent editFolder=$editFolder',
      () async {
        final host = _ManagedIdHost();
        final c = await controller(host);
        addTearDown(c.dispose);
        const first = ModelCandidate(
          path: '/first',
          name: 'First',
          supported: true,
          detail: 'Fixture',
        );
        const second = ModelCandidate(
          path: '/second',
          name: 'Second',
          supported: true,
          detail: 'Fixture',
        );
        host.result = [first, second];
        await c.inspect('/models');
        final observed = <ModelCandidate?>[];
        c.addListener(() {
          observed.add(c.selected);
          if (observed.length != 1) return;
          if (editFolder) {
            c.modelFolderChanged();
          } else {
            c.select(first);
          }
        });
        c.select(second);
        expect(c.selected, editFolder ? isNull : same(first));
        expect(c.candidates, editFolder ? isEmpty : [first, second]);
        expect(observed, [second, editFolder ? null : first]);
        expect(host.launched, isNull);
      },
    );
  }

  test(
    'rejected checkpoint requires fresh scan and keeps alternatives',
    () async {
      final host = ScanResultHost();
      final c = await controller(host);
      addTearDown(c.dispose);
      const stale = ModelCandidate(
        path: '/old',
        name: 'Old',
        supported: true,
        detail: 'Fixture',
      );
      const other = ModelCandidate(
        path: '/other',
        name: 'Other',
        supported: true,
        detail: 'Fixture',
      );
      host.result = [stale, other];
      await c.inspect('/models');
      host.result = [];
      await c.start(const RuntimeSetup());
      expect(c.selected, isNull);
      expect(c.candidates, [other]);
      c.select(stale);
      expect(c.selected, isNull);
      c.select(other);
      expect(c.selected, same(other));
      expect(c.error, isNull);
      expect(c.status, isNot(contains('selection cleared')));
    },
  );

  for (final download in [false, true]) {
    test(
      'duplicate checkpoint path is unavailable download=$download',
      () async {
        final host = ScanResultHost()..fail = false;
        final c = await controller(host);
        addTearDown(c.dispose);
        const first = ModelCandidate(
          path: '/same',
          name: 'A',
          supported: true,
          detail: 'Fixture',
        );
        const conflicting = ModelCandidate(
          path: '/same',
          name: 'B',
          supported: false,
          detail: 'Incomplete',
        );
        const other = ModelCandidate(
          path: '/other',
          name: 'Other',
          supported: true,
          detail: 'Fixture',
        );
        host.result = [first, first];
        await c.inspect('/models');
        expect(c.selected, isNull);
        expect(c.candidates.single.supported, isFalse);
        expect(c.candidates.single.detail, contains('Multiple'));
        host.result = [first, other, conflicting, first];
        if (download) {
          await c.download(const RuntimeSetup(repository: 'owner/model'));
        } else {
          await c.inspect('/models');
        }
        expect(c.candidates, hasLength(2));
        expect(c.selected, same(other));
        c.select(first);
        expect(c.selected, same(other));
        host.result = [first];
        await c.inspect('/models');
        expect(c.selected, same(first));
      },
    );
  }

  test('ambiguous checkpoint rescan cannot launch or write setup', () async {
    SharedPreferences.setMockInitialValues({});
    final host = ChangingCheckpointHost();
    final c = await controller(host);
    addTearDown(c.dispose);
    await c.inspect('/models');
    host.change = 'duplicate';
    await c.start(const RuntimeSetup());
    expect(host.launches, 0);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    expect(c.error, contains('Scan'));
    expect(c.selected, isNull);
    expect(c.candidates, isEmpty);
  });

  for (final change in ['name', 'quantization', 'size']) {
    test('checkpoint metadata change blocks launch: $change', () async {
      SharedPreferences.setMockInitialValues({});
      final host = ChangingCheckpointHost();
      final c = await controller(host);
      addTearDown(c.dispose);
      await c.inspect('/models');
      final setup = c.setup;
      host.change = change;
      await c.start(const RuntimeSetup());
      expect(c.error, contains('Scan'));
      host.change = '';
      await c.start(const RuntimeSetup());
      expect(c.selected, isNull);
      host.change = change;
      expect(host.launches, 0);
      expect(c.setup, same(setup));
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      expect(c.error, contains('Scan'));
      await c.inspect('/models');
      await c.start(const RuntimeSetup());
      expect(host.launches, 1);
    });
  }

  for (final action in ['inspect', 'download', 'start']) {
    test('scan failure is private and retryable during $action', () async {
      SharedPreferences.setMockInitialValues({});
      final host = ScanRuntimeHost();
      final c = await controller(host);
      addTearDown(c.dispose);
      await c.inspect('/models');
      final selected = c.selected;
      host.fail = true;
      if (action == 'inspect') {
        await c.inspect('/other');
      } else if (action == 'download') {
        await c.download(const RuntimeSetup(repository: 'owner/model'));
      } else {
        await c.start(const RuntimeSetup());
      }
      expect(c.error, isNot(contains('PRIVATE_SCAN')));
      expect(c.error, isNot(contains('/private/')));
      expect(c.error, contains('retry'));
      expect(c.status, contains('failed'));
      expect(c.busy, isFalse);
      expect(c.selected, same(selected));
      expect(host.ownsProcess, isFalse);
      host.fail = false;
      await c.inspect('/recovered');
      expect(c.error, isNull);
      expect(c.selected?.path, '/recovered');
      expect(c.status, contains('found'));
    });
  }
  for (final download in [false, true]) {
    for (final empty in [false, true]) {
      test('checkpoint guidance download=$download empty=$empty', () async {
        final host = ScanResultHost()..fail = false;
        final c = await controller(host);
        addTearDown(c.dispose);
        await c.inspect('/previous');
        expect(c.selected, isNotNull);
        host.result = [
          if (!empty)
            const ModelCandidate(
              path: '/other',
              name: 'Other',
              supported: false,
              detail: 'Incomplete',
            ),
        ];
        if (download) {
          await c.download(const RuntimeSetup(repository: 'owner/model'));
        } else {
          await c.inspect('/other');
        }
        expect(c.selected, isNull);
        expect(c.candidates, hasLength(empty ? 0 : 1));
        expect(
          c.status,
          contains(empty ? 'No model folders' : 'No supported checkpoint'),
        );
        expect(c.status.contains('Download complete'), download);
        if (empty) {
          final previous = c.status;
          c.modelFolderChanged();
          if (download) {
            expect(c.status, previous);
          } else {
            expect(c.status, contains('Scan the new folder'));
          }
          expect(c.selected, isNull);
        }
        host.result = null;
        await c.inspect('/retry');
        expect(c.selected?.path, '/retry');
        expect(c.error, isNull);
      });
    }
  }

  test('disposed scan failure cannot publish diagnostics', () async {
    SharedPreferences.setMockInitialValues({});
    final host = ScanRuntimeHost()..fail = true;
    host.gate = Completer<void>();
    final c = await controller(host);
    final pending = c.inspect('/models');
    final status = c.status;
    c.dispose();
    host.gate!.complete();
    await pending;
    expect(c.error, isNull);
    expect(c.status, status);
  });

  test(
    'Stop failures are private and successful retry clears diagnostics',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = StopRuntimeHost()..ownsProcess = true;
      final c = await controller(host);
      addTearDown(c.dispose);
      await c.stop();
      expect(c.error, isNot(contains('PRIVATE_STOP')));
      expect(c.error, isNot(contains('/private/')));
      expect(c.error, contains('retry'));
      expect(c.status, contains('failed'));
      expect(host.ownsProcess, isTrue);
      host.fail = false;
      await c.stop();
      expect(c.error, isNull);
      expect(c.status, 'Managed runtime stopped.');
      expect(host.ownsProcess, isFalse);
    },
  );
  for (final fail in [false, true]) {
    test('disposed Stop ignores delayed completion: $fail', () async {
      SharedPreferences.setMockInitialValues({});
      final host = StopRuntimeHost()..ownsProcess = true;
      host.fail = fail;
      host.gate = Completer<void>();
      final c = await controller(host);
      final pending = c.stop();
      final status = c.status;
      c.dispose();
      host.gate!.complete();
      await pending;
      expect(c.status, status);
      expect(c.error, isNull);
    });
  }

  test(
    'Prepare forwards unsaved backend without changing saved setup',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = PrepareRuntimeHost()..fail = false;
      final c = await controller(host);
      addTearDown(c.dispose);
      final saved = c.setup;
      for (final backend in RuntimeBackend.values) {
        await c.prepare('/python', backend: backend);
        expect(host.preparedBackend, backend);
        expect(c.status, contains(backend.label));
        expect(c.status, contains('unverified'));
        expect(c.setup, same(saved));
        expect(host.ownsProcess, isFalse);
        expect(host.downloads, 0);
      }
    },
  );

  for (final fail in [false, true]) {
    test('folder change ignores pending scan fail=$fail', () async {
      final host = ScanRuntimeHost()
        ..gate = Completer<void>()
        ..fail = fail;
      final c = await controller(host);
      addTearDown(c.dispose);
      final pending = c.inspect('/old');
      c.modelFolderChanged();
      host.gate!.complete();
      await pending;
      expect(c.selected, isNull);
      expect(c.candidates, isEmpty);
      expect(c.error, isNull);
      expect(c.status, contains('folder changed'));
      host.fail = false;
      await c.inspect('/new');
      expect(c.selected?.path, '/new');
    });
  }

  for (final pick in [false, true]) {
    testWidgets('model folder change retires selection pick=$pick', (t) async {
      SharedPreferences.setMockInitialValues({});
      final host = OrderedPickerHost();
      final c = await controller(host);
      await t.pumpWidget(MaterialApp(home: RuntimeSetupScreen(controller: c)));
      await t.pumpAndSettle();
      final button = find.byTooltip('Choose folder');
      await t.scrollUntilVisible(
        button,
        300,
        maxScrolls: 40,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      final field = find.ancestor(of: button, matching: find.byType(TextField));
      await t.enterText(field, '/old');
      await c.inspect('/old');
      await t.pumpAndSettle();
      final input = t.widget<TextField>(field).controller!;
      input.selection = const TextSelection.collapsed(offset: 1);
      await t.pump();
      expect(c.selected?.path, '/old');
      if (pick) {
        await t.tap(button);
        await t.pump();
        host.first.complete('/new');
      } else {
        await t.enterText(field, '/new');
      }
      await t.pumpAndSettle();
      expect(input.text, '/new');
      expect(c.selected, isNull);
      expect(c.candidates, isEmpty);
      await c.inspect(input.text);
      expect(c.selected?.path, '/new');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final remote in [false, true]) {
    for (final fail in [false, true]) {
      testWidgets('source switch retires picker remote=$remote fail=$fail', (
        t,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final host = OrderedPickerHost();
        final c = await controller(host);
        await t.pumpWidget(
          MaterialApp(home: RuntimeSetupScreen(controller: c)),
        );
        await t.pumpAndSettle();
        Future<void> choose(bool repository) async {
          final option = find.text(repository ? 'Repository' : 'Local files');
          await t.ensureVisible(option);
          await t.pumpAndSettle();
          await t.tap(option);
          await t.pumpAndSettle();
        }

        if (remote) await choose(true);
        final button = find.byTooltip('Choose folder');
        Future<void> browse() async {
          await t.ensureVisible(button);
          await t.pumpAndSettle();
          await t.tap(button);
          await t.pumpAndSettle();
        }

        final field = find.ancestor(
          of: button,
          matching: find.byType(TextField),
        );
        String path() => t.widget<TextField>(field).controller!.text;
        final original = path();
        await browse();
        expect(host.requests, 1);
        await choose(!remote);
        await choose(remote);
        if (fail) {
          host.first.completeError(StateError('obsolete'));
        } else {
          host.first.complete('/stale');
        }
        await t.pumpAndSettle();
        expect(path(), original);
        expect(c.error, isNull);
        await browse();
        expect(path(), '/new');
        await t.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  for (final picker in ['Choose folder', 'Choose Python executable']) {
    for (final fail in [false, true]) {
      testWidgets('restored path ignores old $picker fail=$fail', (t) async {
        SharedPreferences.setMockInitialValues({});
        final host = OrderedPickerHost();
        final c = await controller(host);
        await t.pumpWidget(
          MaterialApp(home: RuntimeSetupScreen(controller: c)),
        );
        await t.pumpAndSettle();
        final button = find.byTooltip(picker);
        await t.scrollUntilVisible(
          button,
          300,
          maxScrolls: 40,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        final field = find.ancestor(
          of: button,
          matching: find.byType(TextField),
        );
        final input = t.widget<TextField>(field).controller!;
        final original = input.text;
        await t.tap(button);
        await t.pump();
        await t.enterText(field, '/manual');
        await t.enterText(field, original);
        if (fail) {
          host.first.completeError(StateError('obsolete'));
        } else {
          host.first.complete('/stale');
        }
        await t.pumpAndSettle();
        expect(input.text, original);
        expect(c.error, isNull);
        await t.tap(button);
        await t.pumpAndSettle();
        expect(input.text, '/new');
        await t.pumpWidget(const SizedBox.shrink());
      });
    }
    for (final edited in [false, true]) {
      testWidgets('pending $picker respects manual edits=$edited', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final host = OrderedPickerHost();
        final c = await controller(host);
        await tester.pumpWidget(
          MaterialApp(home: RuntimeSetupScreen(controller: c)),
        );
        await tester.pumpAndSettle();
        final button = find.byTooltip(picker);
        await tester.scrollUntilVisible(
          button,
          300,
          maxScrolls: 40,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final field = find.ancestor(
          of: button,
          matching: find.byType(TextField),
        );
        await tester.tap(button);
        await tester.pump();
        expect(host.requests, 1);
        if (edited) await tester.enterText(field, '/manual');
        host.first.complete('/picked');
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(field).controller!.text,
          edited ? '/manual' : '/picked',
        );
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      });
    }
  }
  testWidgets('Prepare uses current unsaved backend selection', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final host = PrepareRuntimeHost()..fail = false;
    final c = await controller(host);
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    final dropdown = find.byType(DropdownButtonFormField<RuntimeBackend>);
    await tester.scrollUntilVisible(
      dropdown,
      400,
      maxScrolls: 40,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(RuntimeBackend.torch.label).last);
    await tester.pumpAndSettle();
    final prepare = find.text('Prepare runtime helper');
    await tester.scrollUntilVisible(
      prepare,
      350,
      maxScrolls: 40,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(prepare);
    await tester.tap(prepare);
    await tester.pumpAndSettle();
    expect(host.preparedBackend, RuntimeBackend.torch);
    expect(c.setup.backend, RuntimeBackend.auto);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('Native preparation forwards backend through extracted helper with spaced paths', () async {
    final dir = await Directory.systemTemp.createTemp('asg prepare helper ');
    addTearDown(() => dir.delete(recursive: true));
    final host = NativeRuntimeHost(
      supportDirectory: () async => dir,
      loadAsset: (name) async {
        expect(name, 'qwen_backends.py');
        return "import json, pathlib, sys\npathlib.Path(__file__).with_name('args.json').write_text(json.dumps(sys.argv[1:]))\n";
      },
    );
    for (final backend in RuntimeBackend.values) {
      await host.prepare('/usr/bin/python3', backend: backend);
      expect(jsonDecode(await File('${dir.path}/args.json').readAsString()), [
        '--prepare',
        backend.argument,
        '--helper-target',
        '${dir.path}/.runtime-deps',
      ]);
      expect(host.ownsProcess, isFalse);
    }
  }, skip: !Platform.isMacOS);

  test(
    'CPU preparation rejects missing consent and Python before host work',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = CpuPrepareRuntimeHost()..fail = false;
      final c = await controller(host);
      addTearDown(c.dispose);
      for (final input in [('/python', false), ('  ', true)]) {
        await c.prepareCpuEnvironment(input.$1, experimentalCpu: input.$2);
        expect(c.error, contains('consent'));
        expect(host.preparations, 0);
        expect(c.busy, isFalse);
      }
    },
  );

  test('CPU preparation refuses a host without the optional API', () async {
    SharedPreferences.setMockInitialValues({});
    final host = PrepareRuntimeHost()..fail = false;
    final c = await controller(host);
    addTearDown(c.dispose);
    await c.prepareCpuEnvironment('/python', experimentalCpu: true);
    expect(c.error, contains('unavailable'));
    expect(host.preparations, 0);
  });

  test(
    'CPU preparation errors are private and retry leaves settings intact',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = CpuPrepareRuntimeHost();
      final c = await controller(host);
      addTearDown(c.dispose);
      final setup = c.setup;
      final config = c.connectionConfig;
      await c.prepareCpuEnvironment('/private/python', experimentalCpu: true);
      expect(c.error, isNot(contains('PRIVATE_PREPARE')));
      expect(c.error, isNot(contains('/private/')));
      expect(c.error, contains('retry'));
      expect(c.status, contains('failed'));
      expect(c.busy, isFalse);
      host.fail = false;
      await c.prepareCpuEnvironment(
        ' /python with spaces ',
        experimentalCpu: true,
      );
      expect(host.cpuPython, '/python with spaces');
      expect(host.consent, isTrue);
      expect(c.error, isNull);
      expect(c.status, contains('inference remain unverified'));
      expect(c.setup, same(setup));
      expect(c.connectionConfig, same(config));
      expect(host.downloads, 0);
      expect(host.ownsProcess, isFalse);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    },
  );

  for (final fail in [false, true]) {
    test(
      'CPU preparation excludes overlap and ignores disposed completion $fail',
      () async {
        SharedPreferences.setMockInitialValues({});
        final host = CpuPrepareRuntimeHost()..fail = fail;
        host.gate = Completer<void>();
        final c = await controller(host);
        final pending = c.prepareCpuEnvironment(
          '/python',
          experimentalCpu: true,
        );
        expect(c.busy, isTrue);
        expect(c.status, contains('Checking installed'));
        await c.prepareCpuEnvironment('/other', experimentalCpu: true);
        await c.prepare('/other');
        expect(host.preparations, 1);
        c.dispose();
        host.gate!.complete();
        await pending;
        expect(c.status, contains('Checking installed'));
        expect(c.error, isNull);
      },
    );
  }

  const cpuValues = RuntimeSetup(
    python: ' /python with spaces ',
    modelPath: ' /models/checkpoint ',
  );

  test('CPU launch preserves absolute interpreter and checkpoint paths ending in space', () async {
    SharedPreferences.setMockInitialValues({});
    final host = CpuLaunchRuntimeHost();
    final c = await controller(host);
    addTearDown(c.dispose);
    const path = '/chosen/python ';
    await c.startCpuRuntime(
      const RuntimeSetup(python: path, modelPath: '/models/checkpoint '),
      'model',
      experimentalCpu: true,
    );
    expect(host.received!.python, path);
    expect(host.received!.modelPath, '/models/checkpoint ');
  });

  for (final close in [false, true]) {
    test(
      'CPU dispatch honours synchronous cancellation close=$close',
      () async {
        SharedPreferences.setMockInitialValues({});
        final host = CpuLaunchRuntimeHost();
        final c = await controller(host);
        addTearDown(c.dispose);
        var cancelled = false;
        Future<void>? stopping;
        c.addListener(() {
          if (cancelled || !c.status.startsWith('Starting experimental CPU')) {
            return;
          }
          cancelled = true;
          if (close) {
            c.dispose();
          } else {
            stopping = c.stop();
          }
        });
        await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
        await stopping;
        expect(cancelled, isTrue);
        expect(host.launches, 0);
        expect(host.ownsProcess, isFalse);
      },
    );
  }
  test(
    'CPU launch stays blocked until Stop finishes after ownership clears',
    () async {
      final host = DelayedCpuStopHost()..ownsProcess = true;
      final c = await controller(host, api: connection(ready: () => false));
      final other = await controller(host);
      addTearDown(c.dispose);
      addTearDown(other.dispose);
      final stopping = c.stop();
      expect(host.ownsProcess, isFalse);
      await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
      await other.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
      expect(host.launches, 0);
      host.release.complete();
      await stopping;
      await other.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
      expect(host.launches, 1);
      await other.stop();
      await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
      expect(host.launches, 2);
      await c.stop();
    },
  );

  test(
    'CPU launch validates consent, inputs and bounds before side effects',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = CpuLaunchRuntimeHost();
      final c = await controller(host);
      addTearDown(c.dispose);
      await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: false);
      expect(c.error, contains('consent'));
      for (final values in [
        const RuntimeSetup(python: ' ', modelPath: '/m'),
        const RuntimeSetup(python: '/p'),
      ]) {
        await c.startCpuRuntime(values, 'model', experimentalCpu: true);
        expect(c.error, isNotNull);
      }
      await c.startCpuRuntime(cpuValues, ' ', experimentalCpu: true);
      expect(c.error, isNotNull);
      for (final threads in [0, 33]) {
        await c.startCpuRuntime(
          cpuValues,
          'model',
          experimentalCpu: true,
          threads: threads,
        );
        expect(c.error, isNotNull);
      }
      for (final bytes in [0, 9007199254740992]) {
        await c.startCpuRuntime(
          cpuValues,
          'model',
          experimentalCpu: true,
          maxWeightBytes: bytes,
        );
        expect(c.error, isNotNull);
      }
      for (final timeout in [Duration.zero, const Duration(hours: 2)]) {
        await c.startCpuRuntime(
          cpuValues,
          'model',
          experimentalCpu: true,
          loadTimeout: timeout,
        );
        expect(c.error, isNotNull);
      }
      expect(host.launches, 0);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    },
  );
  test(
    'CPU model ID is checked before trimming and can be corrected',
    () async {
      SharedPreferences.setMockInitialValues({});
      final host = CpuLaunchRuntimeHost();
      final c = await controller(host);
      addTearDown(c.dispose);
      final limit = '🚀' * 2048;
      for (final invalid in [
        'PRIVATE\tmodel',
        'PRIVATE\n',
        '\u007fmodel',
        '\ud800',
        'model\udfff',
        '$limit ',
      ]) {
        await c.startCpuRuntime(cpuValues, invalid, experimentalCpu: true);
        expect(host.launches, 0);
        expect(c.error, contains('model ID'));
        expect(c.error, isNot(contains('PRIVATE')));
      }
      await c.startCpuRuntime(cpuValues, limit, experimentalCpu: true);
      expect(c.error, isNull);
      expect(host.launches, 1);
      expect(host.model, limit);
      await c.stop();
    },
  );

  test(
    'CPU launch rejects absent optional API, unsupported and existing runtimes',
    () async {
      SharedPreferences.setMockInitialValues({});
      for (final host in [
        FakeRuntimeHost(),
        CpuLaunchRuntimeHost(supported: false),
        CpuLaunchRuntimeHost()..ownsProcess = true,
      ]) {
        final c = await controller(host);
        await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
        expect(c.error, isNotNull);
        if (host is CpuLaunchRuntimeHost) expect(host.launches, 0);
        c.dispose();
      }
      final host = CpuLaunchRuntimeHost();
      final c = await controller(host, api: connection(ready: () => true));
      await c.refresh();
      await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
      expect(host.launches, 0);
      expect(c.error, contains('already running'));
      c.dispose();
    },
  );
  test('CPU launch failure is private; retry forwards limits without settings writes', () async {
    SharedPreferences.setMockInitialValues({});
    final host = CpuLaunchRuntimeHost()..fail = true;
    final c = await controller(host);
    addTearDown(c.dispose);
    final saved = c.setup, config = c.connectionConfig;
    await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
    expect(c.error, contains('retry'));
    expect(c.error, isNot(contains('PRIVATE_CPU')));
    expect(c.error, isNot(contains('/private/')));
    host.fail = false;
    await c.startCpuRuntime(
      cpuValues,
      ' model ',
      experimentalCpu: true,
      threads: 3,
      maxWeightBytes: 1234,
      loadTimeout: const Duration(seconds: 12),
    );
    expect(host.received!.python, '/python with spaces');
    expect(host.received!.modelPath, '/models/checkpoint');
    expect(host.model, 'model');
    expect(host.threads, 3);
    expect(host.ceiling, 1234);
    expect(host.deadline, const Duration(seconds: 12));
    expect(c.error, isNull);
    expect(c.status, contains('Verify health separately'));
    expect(c.setup, same(saved));
    expect(c.connectionConfig, same(config));
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    await c.stop();
    expect(host.ownsProcess, isFalse);
  });
  for (final dispose in [false, true]) {
    test(
      'CPU launch excludes overlap and cleans late acquired process, dispose=$dispose',
      () async {
        SharedPreferences.setMockInitialValues({});
        final host = CpuLaunchRuntimeHost()..gate = Completer<void>();
        final c = await controller(host);
        final pending = c.startCpuRuntime(
          cpuValues,
          'model',
          experimentalCpu: true,
        );
        expect(c.busy, isTrue);
        await c.startCpuRuntime(cpuValues, 'other', experimentalCpu: true);
        await c.prepare('/python');
        expect(host.launches, 1);
        if (dispose) {
          c.dispose();
        } else {
          await c.stop();
        }
        final status = c.status;
        host.gate!.complete();
        await pending;
        expect(host.ownsProcess, isFalse);
        expect(host.stops, 1);
        if (dispose) {
          expect(c.status, status);
        } else {
          c.dispose();
        }
      },
    );
  }

  test('Prepare failures are private, terminal and retryable', () async {
    SharedPreferences.setMockInitialValues({});
    final host = PrepareRuntimeHost();
    final c = await controller(host);
    addTearDown(c.dispose);
    await c.prepare('/private/python');
    expect(c.error, isNot(contains('PRIVATE_PREPARE')));
    expect(c.error, isNot(contains('/private/')));
    expect(c.error, contains('Python'));
    expect(c.error, contains('retry'));
    expect(c.status, contains('failed'));
    expect(c.status, isNot(contains('Checking')));
    expect(c.busy, isFalse);
    expect(host.downloads, 0);
    expect(host.ownsProcess, isFalse);
    host.fail = false;
    await c.prepare('/python');
    expect(c.error, isNull);
    expect(c.status, contains('helper ready'));
    expect(host.preparations, 2);
  });

  test('Prepare excludes duplicates and ignores disposed completion', () async {
    SharedPreferences.setMockInitialValues({});
    final host = PrepareRuntimeHost()..fail = false;
    host.gate = Completer<void>();
    final c = await controller(host);
    final pending = c.prepare('/python');
    expect(c.busy, isTrue);
    await c.prepare('/other');
    expect(host.preparations, 1);
    c.dispose();
    host.gate!.complete();
    await pending;
    expect(c.status, isNot(contains('helper ready')));
  });

  for (final python in [false, true]) {
    for (final fails in [false, true]) {
      test(
        'new setup action supersedes picker python=$python fails=$fails',
        () async {
          SharedPreferences.setMockInitialValues({});
          final host = OrderedPickerHost();
          final c = await controller(host);
          addTearDown(c.dispose);
          Future<String?> pick() =>
              python ? c.choosePython() : c.chooseDirectory();
          final earlier = pick();
          final discovery = c.discover('/python');
          expect(await pick(), isNull);
          expect(host.requests, 1);
          await discovery;
          final error = c.error;
          expect(error, contains('Could not inspect runtime capabilities'));
          if (fails) {
            host.first.completeError(StateError('PRIVATE'));
          } else {
            host.first.complete('/old');
          }
          expect(await earlier, isNull);
          expect(c.error, error);
          expect(await pick(), '/new');
          expect(c.error, isNull);
        },
      );
      test('Stop supersedes picker python=$python fails=$fails', () async {
        SharedPreferences.setMockInitialValues({});
        final host = PickerStopHost();
        final c = await controller(host);
        addTearDown(c.dispose);
        Future<String?> pick() =>
            python ? c.choosePython() : c.chooseDirectory();
        final earlier = pick();
        final stopping = c.stop();
        expect(await pick(), isNull);
        expect(host.requests, 1);
        host.stopping.completeError(StateError('PRIVATE'));
        await stopping;
        final error = c.error;
        expect(error, contains('Could not stop'));
        if (fails) {
          host.first.completeError(StateError('PRIVATE'));
        } else {
          host.first.complete('/old');
        }
        expect(await earlier, isNull);
        expect(c.error, error);
        expect(await pick(), '/new');
      });
      test('superseded picker python=$python fails=$fails', () async {
        SharedPreferences.setMockInitialValues({});
        final host = OrderedPickerHost();
        final c = await controller(host);
        addTearDown(c.dispose);
        Future<String?> pick() =>
            python ? c.choosePython() : c.chooseDirectory();
        final earlier = pick();
        expect(await pick(), '/new');
        if (fails) {
          host.first.completeError(StateError('PRIVATE'));
        } else {
          host.first.complete('/old');
        }
        expect(await earlier, isNull);
        expect(c.error, isNull);
      });
    }
    test(
      'picker cancellation preserves discovery errors python=$python',
      () async {
        SharedPreferences.setMockInitialValues({});
        final host = PickerRuntimeHost()
          ..fail = false
          ..cancel = true;
        final c = await controller(host);
        addTearDown(c.dispose);
        Future<String?> pick() =>
            python ? c.choosePython() : c.chooseDirectory();
        await c.discover('/python');
        final error = c.error;
        expect(error, contains('Could not inspect runtime capabilities'));
        expect(await pick(), isNull);
        expect(c.error, error);
        host.cancel = false;
        expect(await pick(), python ? '/python' : '/models');
        expect(c.error, isNull);
      },
    );
    test(
      '${python ? 'Python' : 'model folder'} picker errors are private and retryable',
      () async {
        SharedPreferences.setMockInitialValues({});
        final host = PickerRuntimeHost();
        final c = await controller(host);
        addTearDown(c.dispose);
        Future<String?> pick() =>
            python ? c.choosePython() : c.chooseDirectory();
        expect(await pick(), isNull);
        expect(c.error, isNot(contains('PRIVATE_PICKER_SENTINEL')));
        expect(c.error, isNot(contains('token=secret')));
        expect(c.error, isNot(contains('/private/')));
        expect(c.error, contains('Try again'));
        expect(c.error, contains(python ? 'Python' : 'model folder'));
        host.fail = false;
        expect(await pick(), python ? '/python' : '/models');
        expect(c.error, isNull);
        host.cancel = true;
        expect(await pick(), isNull);
        expect(c.error, isNull);
        expect(host.downloads, 0);
        expect(host.ownsProcess, isFalse);
        expect(c.setup.modelPath, isEmpty);
      },
    );
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final managed in [false, true]) {
    test(
      'setup save failure stays private and prevents effects: $managed',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final durable = RuntimeSetupStore.fromPreferences(prefs);
        const previous = RuntimeSetup(python: '/previous');
        await durable.save(previous);
        final before = prefs.getString('studio.runtimeSetup.v1');
        final failing = FailingSetupStore(durable.records);
        final host = FakeRuntimeHost();
        final c = RuntimeSetupController(
          store: failing,
          modelStore: ModelSettingsStore.fromPreferences(prefs),
          host: host,
          connection: connection(
            ready: () => host.ownsProcess,
            path: '/models',
          ),
        );
        addTearDown(c.dispose);
        c.initialize();
        await c.refresh();
        await c.inspect('/models');
        const values = RuntimeSetup(
          python: '/python',
          repository: 'owner/model',
        );
        if (managed) {
          await c.start(values);
        } else {
          await c.download(values);
        }
        expect(c.error, contains('Runtime setup save could not be confirmed'));
        expect(c.error, contains('retry'));
        for (final private in [
          'PRIVATE_SETUP_SENTINEL',
          'token=secret',
          '/private/setup',
        ]) {
          expect(c.error, isNot(contains(private)));
        }
        expect(prefs.getString('studio.runtimeSetup.v1'), before);
        expect(c.setup.python, previous.python);
        expect(host.downloads, 0);
        expect(host.ownsProcess, isFalse);
        expect(c.busy, isFalse);
        expect(c.health.ready, isFalse);
        failing.fail = false;
        if (managed) {
          await c.start(values);
          expect(host.ownsProcess, isTrue);
          expect(c.health.ready, isTrue);
          await c.stop();
        } else {
          await c.download(values);
          expect(host.downloads, 1);
        }
        expect(c.error, isNull);
        expect(durable.load().python, values.python);
        expect(c.setup.python, values.python);
      },
    );
  }
  for (final oldReady in [false, true]) {
    test(
      'old connection refresh cannot replace newly connected health: $oldReady',
      () async {
        final response = Completer<http.Response>();
        final entered = Completer<void>();
        var requests = 0;
        final c = await controller(
          FakeRuntimeHost(),
          api: RuntimeConnection(
            client: MockClient((request) {
              requests++;
              if (requests == 1) {
                expect(request.url.port, 8765);
                entered.complete();
                return response.future;
              }
              expect(request.url.port, 9876);
              return Future.value(
                http.Response(
                  jsonEncode({
                    'status': 'ready',
                    'model': 'selected',
                    'phase': requests == 2 ? 'idle' : 'writing',
                  }),
                  200,
                ),
              );
            }),
          ),
        );
        addTearDown(c.dispose);
        final pending = c.refresh();
        await entered.future;
        await c.connect(
          const LocalModelConfig(
            baseUrl: 'http://127.0.0.1:9876/v1',
            model: 'selected',
          ),
        );
        expect(c.error, isNull);
        expect(c.health.ready, isTrue);
        final verifiedHealth = c.health;
        response.complete(
          http.Response(
            jsonEncode({
              'status': oldReady ? 'ready' : 'error',
              'model': 'old-model',
              'phase': 'idle',
            }),
            200,
          ),
        );
        await pending;
        expect(c.health, same(verifiedHealth));
        expect(c.health.model, 'selected');
        expect(c.health.idle, isTrue);
        expect(c.connectionConfig.baseUrl, 'http://127.0.0.1:9876/v1');
        // Dropping an obsolete result must still release the polling guard.
        await c.refresh();
        expect(requests, 3);
        expect(c.health.model, 'selected');
        expect(c.health.detail, contains('streaming'));
      },
    );
  }

  for (final oldReady in [true, false]) {
    test(
      'Stop refresh supersedes pending pre-stop health: $oldReady',
      () async {
        final oldResponse = Completer<http.Response>();
        final stoppedResponse = Completer<http.Response>();
        var requests = 0;
        final host = FakeRuntimeHost()..ownsProcess = true;
        final c = await controller(
          host,
          api: RuntimeConnection(
            client: MockClient((_) {
              requests++;
              if (requests == 1) return oldResponse.future;
              return stoppedResponse.future;
            }),
          ),
        );
        addTearDown(c.dispose);
        final pending = c.refresh();
        await Future<void>.delayed(Duration.zero);
        final stopping = c.stop();
        await Future<void>.delayed(Duration.zero);
        expect(host.ownsProcess, isFalse);
        expect(
          requests,
          2,
          reason: 'Stop must check current health immediately',
        );
        oldResponse.complete(
          http.Response(
            jsonEncode({
              'status': oldReady ? 'ready' : 'error',
              'model': 'obsolete',
            }),
            200,
          ),
        );
        await pending;
        expect(c.health.model, isNot('obsolete'));
        await c.refresh();
        expect(
          requests,
          2,
          reason: 'Obsolete completion must retain newer poll guard',
        );
        stoppedResponse.complete(
          http.Response(
            jsonEncode({'status': 'error', 'model': 'stopped'}),
            200,
          ),
        );
        await stopping;
        expect(c.health.ready, isFalse);
        expect(c.health.model, 'stopped');
        await c.refresh();
        expect(requests, 3);
      },
    );
  }

  for (final refreshAgain in [false, true]) {
    test(
      'Stop on another screen retires old health refreshAgain=$refreshAgain',
      () async {
        final host = FakeRuntimeHost()..ownsProcess = true;
        final stopper = await controller(host);
        final old = Completer<http.Response>();
        final latest = Completer<http.Response>();
        var requests = 0;
        final observer = await controller(
          host,
          api: RuntimeConnection(
            client: MockClient(
              (_) => ++requests == 1 ? old.future : latest.future,
            ),
          ),
        );
        addTearDown(stopper.dispose);
        addTearDown(observer.dispose);
        final pending = observer.refresh();
        await Future<void>.delayed(Duration.zero);
        expect(requests, 1);
        await stopper.stop();
        expect(host.ownsProcess, isFalse);
        final next = refreshAgain ? observer.refresh() : null;
        await Future<void>.delayed(Duration.zero);
        old.complete(
          http.Response('{"status":"ready","model":"obsolete"}', 200),
        );
        await pending;
        expect(observer.health.model, isNot('obsolete'));
        expect(requests, refreshAgain ? 2 : 1);
        final retry = observer.refresh();
        latest.complete(
          http.Response('{"status":"error","model":"stopped"}', 200),
        );
        if (next != null) await next;
        await retry;
        expect(requests, 2);
        expect(observer.health.ready, isFalse);
        expect(observer.health.model, 'stopped');
      },
    );
  }

  test('failed Stop leaves current pending health check valid', () async {
    final response = Completer<http.Response>();
    var requests = 0;
    final c = await controller(
      FakeRuntimeHost(),
      api: RuntimeConnection(
        client: MockClient((_) {
          requests++;
          return response.future;
        }),
      ),
    );
    addTearDown(c.dispose);
    final pending = c.refresh();
    await Future<void>.delayed(Duration.zero);
    await c.stop();
    expect(c.error, contains('retry'));
    await c.refresh();
    expect(requests, 1);
    response.complete(
      http.Response(jsonEncode({'status': 'ready', 'model': 'external'}), 200),
    );
    await pending;
    expect(c.health.ready, isTrue);
    expect(c.health.model, 'external');
    await c.refresh();
    expect(requests, 2);
  });

  test('pending refresh publishes when connection remains current', () async {
    final response = Completer<http.Response>();
    final entered = Completer<void>();
    final c = await controller(
      FakeRuntimeHost(),
      api: RuntimeConnection(
        client: MockClient((_) {
          entered.complete();
          return response.future;
        }),
      ),
    );
    addTearDown(c.dispose);
    final pending = c.refresh();
    await entered.future;
    response.complete(
      http.Response(
        jsonEncode({
          'status': 'ready',
          'model': 'current-model',
          'phase': 'thinking',
        }),
        200,
      ),
    );
    await pending;
    expect(c.health.ready, isTrue);
    expect(c.health.model, 'current-model');
    expect(c.health.detail, contains('processing'));
  });

  test(
    'Stop prevents a dispatched save from publishing connected status',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final ordinary = ModelSettingsStore.fromPreferences(prefs);
      final delayed = PendingConnectionStore(ordinary.records);
      final c = RuntimeSetupController(
        store: RuntimeSetupStore.fromPreferences(prefs),
        modelStore: delayed,
        host: FakeRuntimeHost()..ownsProcess = true,
        connection: connection(ready: () => true, model: 'Desired'),
      );
      addTearDown(c.dispose);
      final initial = c.connectionConfig;
      final pending = c.connect(const LocalModelConfig(model: 'Desired'));
      await delayed.entered.future.timeout(const Duration(seconds: 1));
      await c.stop();
      delayed.release.complete();
      await pending;
      expect(ordinary.load().model, 'Desired');
      expect(c.connectionConfig, same(initial));
      expect(c.status, 'Managed runtime stopped.');
    },
  );

  test('Connect does not publish a dispatched save after disposal', () async {
    final prefs = await SharedPreferences.getInstance();
    final ordinary = ModelSettingsStore.fromPreferences(prefs);
    final delayed = PendingConnectionStore(ordinary.records);
    final c = RuntimeSetupController(
      store: RuntimeSetupStore.fromPreferences(prefs),
      modelStore: delayed,
      host: FakeRuntimeHost(),
      connection: connection(ready: () => true),
    );
    final status = c.status;
    final initialConnection = c.connectionConfig;
    final pending = c.connect(
      const LocalModelConfig(model: 'Qwen3.8-27B-4bit'),
    );
    await delayed.entered.future;
    c.dispose();
    delayed.release.complete();
    await pending;
    // A dispatched durable write is allowed to finish; closed UI stays unchanged.
    expect(ordinary.load().model, 'Qwen3.8-27B-4bit');
    expect(c.connectionConfig, same(initialConnection));
    expect(c.status, status);
    expect(c.health.ready, isFalse);
  });

  for (final closed in [true, false]) {
    test('late Connect health respects setup disposal: $closed', () async {
      final prefs = await SharedPreferences.getInstance();
      final store = ModelSettingsStore.fromPreferences(prefs);
      await store.save(
        const LocalModelConfig(model: 'previous', chatOutputTokens: 512),
      );
      final response = Completer<http.Response>();
      final entered = Completer<void>();
      final c = await controller(
        FakeRuntimeHost(),
        api: RuntimeConnection(
          client: MockClient((_) {
            entered.complete();
            return response.future;
          }),
        ),
      );
      const selected = LocalModelConfig(model: 'selected');
      final pending = c.connect(selected);
      await entered.future;
      final status = c.status;
      final initialConnection = c.connectionConfig;
      if (closed) c.dispose();
      // Preserve settings changed during health verification for live requests.
      await store.save(
        const LocalModelConfig(model: 'previous', chatOutputTokens: 1024),
      );
      response.complete(
        http.Response(
          jsonEncode({'status': 'ready', 'model': 'selected'}),
          200,
        ),
      );
      await pending;
      expect(store.load().model, closed ? 'previous' : 'selected');
      expect(store.load().chatOutputTokens, 1024);
      if (closed) {
        expect(c.connectionConfig, same(initialConnection));
        expect(c.status, status);
        expect(c.health.ready, isFalse);
      } else {
        expect(c.connectionConfig.model, 'selected');
        expect(c.health.ready, isTrue);
        c.dispose();
      }
    });
  }

  for (final key in ['studio.runtimeSetup.v1', 'studio.localModel.v1']) {
    test(
      'saved settings load diagnostics omit private content for $key',
      () async {
        const damaged = 'PRIVATE_SETTINGS_SENTINEL /private/model token=secret';
        SharedPreferences.setMockInitialValues({key: damaged});
        final prefs = await SharedPreferences.getInstance();
        final c = await controller(FakeRuntimeHost());
        addTearDown(c.dispose);
        c.initialize();
        await c.refresh();
        expect(c.error, contains('Saved runtime settings could not be loaded'));
        expect(c.error, contains('Restore valid settings'));
        expect(c.error, isNot(contains('PRIVATE_SETTINGS_SENTINEL')));
        expect(c.error, isNot(contains('token=secret')));
        expect(prefs.getString(key), damaged);
      },
    );
  }

  testWidgets('damaged settings show private recovery guidance in setup', (
    tester,
  ) async {
    const damaged = 'PRIVATE_SETTINGS_SENTINEL token=secret';
    SharedPreferences.setMockInitialValues({'studio.runtimeSetup.v1': damaged});
    final c = await controller(FakeRuntimeHost());
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: c)),
    );
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(find.textContaining('Restore valid settings'), findsOneWidget);
    expect(find.textContaining('PRIVATE_SETTINGS_SENTINEL'), findsNothing);
    expect(find.textContaining('token=secret'), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getString(
        'studio.runtimeSetup.v1',
      ),
      damaged,
    );
    await tester.pumpWidget(const SizedBox());
  });

  for (final failure in probeLimitCases()) {
    test(
      'setup fixed probe handles ${failure.expected} without stopping its worker',
      () async {
        final host = FakeRuntimeHost()..ownsProcess = true;
        final limits = <int>[];
        final c = await controller(
          host,
          createProvider: (config) => LocalModelProvider(
            config,
            client: MockClient((request) async {
              limits.add(jsonDecode(request.body)['max_tokens'] as int);
              return failure.reply;
            }),
          ),
        );
        addTearDown(c.dispose);
        await c.test(const LocalModelConfig(chatOutputTokens: 2048));
        expect(c.status, contains(failure.expected));
        expect(c.status, isNot(contains('PRIVATE_DETAIL')));
        expect(c.status, isNot(contains('model ID')));
        expect(c.testing, isFalse);
        expect(c.busy, isFalse);
        expect(limits, [256]);
        expect(host.stops, 0);
        expect(host.ownsProcess, isTrue);
      },
    );
  }

  test('setup HTTP 429 reports a busy worker without stopping it', () async {
    final host = FakeRuntimeHost()..ownsProcess = true;
    var requests = 0;
    final c = await controller(
      host,
      api: RuntimeConnection(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'status': 'ready',
              'phase': 'writing',
              'model': LocalModelConfig.defaultModel,
            }),
            200,
          ),
        ),
      ),
      createProvider: (config) => LocalModelProvider(
        config,
        client: MockClient((_) async {
          requests++;
          return http.Response('PRIVATE_BODY', 429);
        }),
      ),
    );
    addTearDown(c.dispose);
    await c.refresh();
    expect(c.health.ready, isTrue);
    expect(c.health.idle, isFalse);
    await c.test(c.connectionConfig);
    expect(c.status, contains('busy'));
    expect(c.status, contains('retry'));
    expect(c.status, isNot(contains('model ID')));
    expect(c.status, isNot(contains('PRIVATE_BODY')));
    expect(c.testing, isFalse);
    expect(c.busy, isFalse);
    expect(requests, 1);
    expect(host.stops, 0);
  });

  test('setup Stop belongs to the displayed connection test', () async {
    final probes = [SetupProbe(), SetupProbe()];
    var next = 0;
    final c = await controller(
      FakeRuntimeHost(),
      createProvider: (_) => probes[next++],
    );
    addTearDown(c.dispose);
    final first = c.test(const LocalModelConfig());
    final stopFirst = c.stopTest;
    stopFirst();
    await first;
    final second = c.test(const LocalModelConfig());
    expect(c.testing, isTrue);
    stopFirst();
    expect(c.testing, isTrue);
    c.stopTest();
    await second;
    expect(c.testing, isFalse);
  });

  test('setup probe omits private output and bounds responses', () async {
    for (final outcome in ['success', 'error', 'large', 'stop', 'dispose']) {
      final probe = SetupProbe();
      final c = await controller(
        FakeRuntimeHost(),
        createProvider: (_) => probe,
      );
      final pending = c.test(const LocalModelConfig());
      expect(c.testing, isTrue);
      if (outcome == 'error') {
        probe.output.addError(StateError('PRIVATE_PROMPT'));
      } else if (outcome == 'stop') {
        c.stopTest();
        probe.output.add('PRIVATE_PROMPT');
      } else if (outcome == 'dispose') {
        c.dispose();
      } else {
        probe.output.add(
          outcome == 'large' ? 'PRIVATE_PROMPT' * 400 : 'PRIVATE_PROMPT',
        );
        await probe.output.close();
      }
      await pending;
      expect(c.status, isNot(contains('PRIVATE_PROMPT')));
      if (outcome != 'dispose') {
        expect(
          c.status,
          contains(
            outcome == 'success'
                ? 'completed'
                : outcome == 'large'
                ? 'text limit'
                : outcome == 'stop'
                ? 'stopped'
                : 'failed',
          ),
        );
        c.dispose();
      }
      expect(c.busy, isFalse);
      expect(probe.cancellations, 1);
      if (!probe.output.isClosed) await probe.output.close();
    }
  });
  testWidgets('setup probe exposes stop and enforces deadline', (tester) async {
    final probe = SetupProbe();
    final c = await controller(
      FakeRuntimeHost(supported: false),
      createProvider: (_) => probe,
    );
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: c)),
    );
    final pending = c.test(const LocalModelConfig());
    await tester.pump();
    expect(find.text('Stop test'), findsOneWidget);
    expect(find.text(RuntimeSetupController.requestLimits), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    expect(c.status, contains('timed out'));
    await pending;
    expect(c.busy, isFalse);
    await tester.pumpWidget(const SizedBox());
    unawaited(probe.output.close());
  });
  test(
    'parses HF IDs/URLs and HTTPS Git, rejects credentials and shell input',
    () {
      expect(ModelRepository.parse('Qwen/Qwen3.8-27B-4bit').huggingFace, true);
      expect(
        ModelRepository.parse(
          'https://huggingface.co/Qwen/Qwen3.8-27B-4bit.git',
        ).location,
        'Qwen/Qwen3.8-27B-4bit',
      );
      expect(
        ModelRepository.parse('https://github.com/team/model.git').name,
        'model',
      );
      for (final input in [
        'file:///tmp/model',
        'https://user:secret@host/team/model',
        'owner/model;echo bad',
        'https://host/a/..',
        'git@github.com:a/b',
      ]) {
        expect(
          () => ModelRepository.parse(input),
          throwsFormatException,
          reason: input,
        );
      }
    },
  );
  test('using downloaded files never invokes network download', () async {
    final host = FakeRuntimeHost();
    final c = await controller(host);
    await c.inspect('/models');
    expect(c.selected?.supported, true);
    expect(host.downloads, 0);
    c.dispose();
  });
  for (final phase in ['scan', 'save', 'transfer', 'rescan']) {
    test('closing setup blocks new model work at $phase', () async {
      final host = DownloadRuntimeHost()..fail = false;
      final c = await controller(host);
      addTearDown(c.dispose);
      var notifications = 0;
      c.addListener(() {
        notifications++;
        final close = switch (phase) {
          'transfer' => c.status.startsWith('Downloading model artifacts'),
          'rescan' => host.downloads == 1,
          _ => notifications == 2, // Capability invalidation after busy.
        };
        if (close) c.dispose();
      });
      if (phase == 'scan') {
        await c.inspect('/models');
      } else {
        await c.download(const RuntimeSetup(repository: 'owner/model'));
      }
      expect(c.isDisposed, isTrue);
      expect(host.downloads, phase == 'rescan' ? 1 : 0);
      expect(host.scans, 0);
      if (phase == 'save') {
        expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      }
    });
  }

  test('download is explicit and validated before selection', () async {
    final host = FakeRuntimeHost();
    final c = await controller(host);
    expect(host.downloads, 0);
    await c.download(
      const RuntimeSetup(
        repository: 'Qwen/Qwen3.8-27B-4bit',
        downloadParent: '/models',
      ),
    );
    expect(host.downloads, 1);
    expect(c.selected?.path, '/models/Qwen3.8-27B-4bit');
    c.dispose();
  });
  test(
    'startup saves chat settings only after matching runtime is ready',
    () async {
      final host = FakeRuntimeHost();
      final c = await controller(
        host,
        api: connection(ready: () => host.ownsProcess, path: '/models'),
      );
      await c.inspect('/models');
      await c.start(const RuntimeSetup(python: '/python'));
      expect(c.error, isNull);
      expect(c.health.ready, true);
      expect(
        ModelSettingsStore.fromPreferences(
          await SharedPreferences.getInstance(),
        ).load().model,
        'Qwen3.8-27B-4bit',
      );
      await c.stop();
      expect(host.stops, 1);
      c.dispose();
    },
  );
  for (final cpu in [false, true]) {
    for (final shared in [false, true]) {
      test(
        'retained Stop ignores replacement runtime cpu=$cpu shared=$shared',
        () async {
          final host = CpuLaunchRuntimeHost()..ownsProcess = true;
          final c = await controller(
            host,
            api: connection(ready: () => host.ownsProcess, path: '/models'),
          );
          final other = await controller(host);
          addTearDown(c.dispose);
          addTearDown(other.dispose);
          final retained = shared ? other.stop : c.stop;
          await c.stop();
          expect(host.stops, 1);

          const setup = RuntimeSetup(python: '/python');
          if (cpu) {
            await c.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
          } else {
            await c.inspect('/models');
            await c.start(setup);
          }
          expect(c.error, isNull);
          expect(host.ownsProcess, isTrue);
          final current = c.stop;
          final status = c.status;
          await retained();
          expect(host.stops, 1);
          expect(host.ownsProcess, isTrue);
          expect(c.status, status);

          // A competing launch refused while owned must leave Stop usable.
          await other.inspect('/models');
          await other.start(setup);
          expect(other.error, contains('already running'));
          await other.startCpuRuntime(
            cpuValues,
            'model',
            experimentalCpu: true,
          );
          expect(other.error, contains('already running'));
          await current();
          expect(host.stops, 2);
          expect(host.ownsProcess, isFalse);
        },
      );
    }
  }

  for (final corrupt in [true, false]) {
    test(
      'pending CPU Stop survives another setup launch corrupt=$corrupt',
      () async {
        final host = CpuLaunchRuntimeHost()..gate = Completer<void>();
        final c = await controller(host);
        final other = await controller(
          host,
          api: connection(ready: () => host.ownsProcess, path: '/models'),
        );
        addTearDown(c.dispose);
        addTearDown(other.dispose);
        await other.inspect('/models');
        final pending = c.startCpuRuntime(
          cpuValues,
          'model',
          experimentalCpu: true,
        );
        final current = c.stop;
        if (corrupt) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('studio.localModel.v1', '{');
        }
        await other.start(const RuntimeSetup(python: '/python'));
        await current();
        host.gate!.complete();
        await pending;
        expect(host.ownsProcess, isFalse);
        expect(host.stops, 1);
        expect(
          other.error,
          contains(corrupt ? 'Restore valid settings' : 'already starting'),
        );
        await other.startCpuRuntime(cpuValues, 'model', experimentalCpu: true);
        expect(host.ownsProcess, isTrue);
        await other.stop();
      },
    );
  }

  test('retained Stop ignores replacement startup revalidation', () async {
    final host = DelayedStartupHost()..ownsProcess = true;
    final c = await controller(
      host,
      api: connection(ready: () => host.ownsProcess, path: '/models'),
    );
    addTearDown(c.dispose);
    final retained = c.stop;
    await c.stop();
    await c.inspect('/models');
    host.scanGate = Completer<void>();
    final pending = c.start(const RuntimeSetup(python: '/python'));
    await host.entered.future;
    await retained();
    host.scanGate!.complete();
    await pending;
    expect(host.launches, 1);
    expect(host.ownsProcess, isTrue);
    expect(c.health.ready, isTrue);
    await c.stop();
    expect(host.stops, 2);
  });

  test('Stop during startup revalidation prevents a later launch', () async {
    final host = DelayedStartupHost();
    final c = await controller(host);
    await c.inspect('/models');
    host.scanGate = Completer<void>();
    final pending = c.start(const RuntimeSetup(python: '/python'));
    await host.entered.future;
    await c.stop();
    host.scanGate!.complete();
    await pending;
    expect(host.launches, 0);
    expect(c.status, 'Managed runtime stopped.');
    expect(c.error, isNull);
    expect(c.busy, isFalse);
    c.dispose();
  });

  for (final dispose in [false, true]) {
    test(
      'late cancelled launch cleanup failure respects privacy and disposal: $dispose',
      () async {
        SharedPreferences.setMockInitialValues({});
        final host = CancelledLaunchHost()..launchGate = Completer<void>();
        final c = await controller(host);
        await c.inspect('/models');
        final selected = c.selected;
        final prefs = await SharedPreferences.getInstance();
        final before = prefs.getString('studio.localModel.v1');
        final pending = c.start(const RuntimeSetup(python: '/python'));
        await host.entered.future;
        await c.stop();
        expect(c.status, 'Managed runtime stopped.');
        host.stopGate = Completer<void>();
        host.launchGate!.complete();
        await host.stopping.future;
        final status = c.status;
        if (dispose) c.dispose();
        host.stopGate!.complete();
        await pending;
        expect(c.busy, isFalse);
        expect(host.ownsProcess, isTrue);
        expect(c.selected, same(selected));
        expect(prefs.getString('studio.localModel.v1'), before);
        final diagnostics = '${c.error} ${c.status} ${c.logs.join(' ')}';
        expect(diagnostics, isNot(contains('PRIVATE_CLEANUP')));
        expect(diagnostics, isNot(contains('/private/')));
        if (dispose) {
          expect(c.status, status);
          expect(c.error, isNull);
        } else {
          expect(c.status, 'Managed runtime stop failed.');
          expect(c.error, contains('retry Stop'));
          host.failStop = false;
          await c.stop();
          expect(c.error, isNull);
          expect(c.status, 'Managed runtime stopped.');
          expect(host.ownsProcess, isFalse);
          expect(host.stops, 1);
          c.dispose();
        }
      },
    );
  }

  test('late cancelled launch is still cleaned up after disposal', () async {
    SharedPreferences.setMockInitialValues({});
    final host = CancelledLaunchHost()
      ..launchGate = Completer<void>()
      ..failStop = false;
    final c = await controller(host);
    await c.inspect('/models');
    final pending = c.start(const RuntimeSetup(python: '/python'));
    await host.entered.future;
    await c.stop();
    final status = c.status;
    c.dispose();
    host.launchGate!.complete();
    await pending;
    expect(host.ownsProcess, isFalse);
    expect(host.stops, 1);
    expect(c.status, status);
    expect(c.error, isNull);
  });

  test('Stop cleans up a managed launch that completes late', () async {
    final host = DelayedStartupHost()..launchGate = Completer<void>();
    final c = await controller(host);
    await c.inspect('/models');
    final pending = c.start(const RuntimeSetup(python: '/python'));
    await host.entered.future;
    await c.stop();
    host.launchGate!.complete();
    await pending;
    expect(host.launches, 1);
    expect(host.stops, 1);
    expect(host.ownsProcess, isFalse);
    expect(c.status, 'Managed runtime stopped.');
    expect(c.error, isNull);
    c.dispose();
  });

  test(
    'late ready health cannot publish or save after Stop or disposal',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final settings = ModelSettingsStore.fromPreferences(prefs);
      for (final dispose in [false, true]) {
        await settings.save(
          const LocalModelConfig(model: 'previous', chatOutputTokens: 512),
        );
        final before = prefs.getString('studio.localModel.v1');
        final host = FakeRuntimeHost();
        final entered = Completer<void>();
        final release = Completer<void>();
        var calls = 0;
        final c = await controller(
          host,
          api: RuntimeConnection(
            client: MockClient((_) async {
              if (calls++ == 0) {
                entered.complete();
                await release.future;
                return http.Response(
                  jsonEncode({
                    'status': 'ready',
                    'model': 'Qwen3.8-27B-4bit',
                    'model_path': '/models',
                  }),
                  200,
                );
              }
              return http.Response(jsonEncode({'status': 'loading'}), 200);
            }),
          ),
        );
        await c.inspect('/models');
        final pending = c.start(const RuntimeSetup(python: '/python'));
        await entered.future;
        if (dispose) {
          c.dispose();
        } else {
          await c.stop();
        }
        final status = c.status;
        release.complete();
        await pending;
        expect(prefs.getString('studio.localModel.v1'), before);
        expect(c.status, status);
        expect(c.health.ready, isFalse);
        expect(c.error, isNull);
        expect(c.busy, isFalse);
        if (!dispose) c.dispose();
      }
    },
  );

  test(
    'runtime exit during health reports failure instead of loading',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final settings = ModelSettingsStore.fromPreferences(prefs);
      await settings.save(const LocalModelConfig(model: 'previous'));
      final before = prefs.getString('studio.localModel.v1');
      for (final status in ['loading', 'ready']) {
        final host = FakeRuntimeHost();
        final entered = Completer<void>();
        final release = Completer<void>();
        final c = await controller(
          host,
          api: RuntimeConnection(
            client: MockClient((_) async {
              entered.complete();
              await release.future;
              return http.Response(
                jsonEncode({
                  'status': status,
                  'model': 'Qwen3.8-27B-4bit',
                  'model_path': '/models',
                }),
                200,
              );
            }),
          ),
        );
        await c.inspect('/models');
        final pending = c.start(const RuntimeSetup(python: '/python'));
        await entered.future;
        host.ownsProcess = false;
        release.complete();
        await pending;
        expect(c.error, contains('Runtime exited before becoming ready'));
        expect(c.status, 'Managed runtime exited.', reason: status);
        expect(c.health.ready, isFalse);
        expect(c.busy, isFalse);
        expect(prefs.getString('studio.localModel.v1'), before);
        c.dispose();
      }
    },
  );

  test('reconnect preserves latest durable ceiling and prototype restriction after health verification', () async {
    final prefs = await SharedPreferences.getInstance();
    final settings = ModelSettingsStore.fromPreferences(prefs);
    await settings.save(const LocalModelConfig(chatOutputTokens: 512));
    final entered = Completer<void>();
    final release = Completer<void>();
    final c = await controller(
      FakeRuntimeHost(),
      api: RuntimeConnection(
        client: MockClient((_) async {
          entered.complete();
          await release.future;
          return http.Response(
            jsonEncode({'status': 'ready', 'model': 'new'}),
            200,
          );
        }),
      ),
    );
    final pending = c.connect(const LocalModelConfig(model: 'new'));
    await entered.future;
    await settings.save(
      const LocalModelConfig(
        chatOutputTokens: 1024,
        disablePrototypeEdits: true,
      ),
    );
    release.complete();
    await pending;
    expect(c.error, isNull);
    expect(settings.load().model, 'new');
    expect(settings.load().chatOutputTokens, 1024);
    expect(c.connectionConfig.chatOutputTokens, 1024);
    expect(settings.load().disablePrototypeEdits, isTrue);
    expect(c.connectionConfig.disablePrototypeEdits, isTrue);
    c.dispose();
  });

  for (final managed in [false, true]) {
    test(
      'connection save failure stays private and recoverable: $managed',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final durable = ModelSettingsStore.fromPreferences(prefs);
        await durable.save(
          const LocalModelConfig(model: 'previous', chatOutputTokens: 512),
        );
        final before = prefs.getString('studio.localModel.v1');
        final failing = FailingConnectionStore(durable.records);
        final host = FakeRuntimeHost();
        final c = RuntimeSetupController(
          store: RuntimeSetupStore.fromPreferences(prefs),
          modelStore: failing,
          host: host,
          connection: connection(
            ready: () => !managed || host.ownsProcess,
            path: '/models',
          ),
        );
        addTearDown(c.dispose);
        if (managed) {
          await c.inspect('/models');
          await c.start(const RuntimeSetup(python: '/python'));
        } else {
          await c.connect(const LocalModelConfig());
        }
        expect(
          c.error,
          contains('Connection settings save could not be confirmed'),
        );
        expect(c.error, contains('retry'));
        for (final private in [
          'PRIVATE_SAVE_SENTINEL',
          'token=secret',
          '/private/record',
        ]) {
          expect(c.error, isNot(contains(private)));
        }
        expect(c.status, isNot(contains('Project chat now uses')));
        expect(c.status, isNot(startsWith('Connected.')));
        expect(c.health.ready, isFalse);
        expect(c.busy, isFalse);
        expect(prefs.getString('studio.localModel.v1'), before);
        expect(
          c.connectionConfig.chatOutputTokens,
          LocalModelConfig.defaultChatOutputTokens,
        );
        if (managed) {
          expect(host.ownsProcess, isTrue);
          await c.stop();
          expect(host.ownsProcess, isFalse);
          expect(host.stops, 1);
        }
        await durable.save(
          const LocalModelConfig(model: 'previous', chatOutputTokens: 1024),
        );
        failing.fail = false;
        if (managed) {
          await c.start(const RuntimeSetup(python: '/python'));
        } else {
          await c.connect(const LocalModelConfig());
        }
        expect(c.error, isNull);
        expect(c.health.ready, isTrue);
        expect(durable.load().model, 'Qwen3.8-27B-4bit');
        expect(durable.load().chatOutputTokens, 1024);
        expect(c.connectionConfig.chatOutputTokens, 1024);
        if (managed) await c.stop();
      },
    );
  }

  test('managed startup retains saved chat ceiling', () async {
    final prefs = await SharedPreferences.getInstance();
    final settings = ModelSettingsStore.fromPreferences(prefs);
    await settings.save(
      const LocalModelConfig(model: 'old', chatOutputTokens: 512),
    );
    final host = FakeRuntimeHost();
    final c = await controller(
      host,
      api: connection(ready: () => host.ownsProcess, path: '/models'),
    );
    await c.inspect('/models');
    await c.start(const RuntimeSetup(python: '/python'));
    expect(c.error, isNull);
    expect(settings.load().model, 'Qwen3.8-27B-4bit');
    expect(settings.load().chatOutputTokens, 512);
    expect(c.connectionConfig.chatOutputTokens, 512);
    await c.stop();
    c.dispose();
  });

  test(
    'corrupt settings block reconnect and startup without writes or launch',
    () async {
      final prefs = await SharedPreferences.getInstance();
      for (final raw in [
        'private-sentinel',
        '{"baseUrl":"http://127.0.0.1:8765/v1","model":"local","chatOutputTokens":0}',
      ]) {
        await prefs.setString('studio.localModel.v1', raw);
        final host = FakeRuntimeHost();
        final c = await controller(host, api: connection(ready: () => true));
        await c.connect(const LocalModelConfig());
        expect(c.error, contains('Restore valid settings'));
        expect(c.error, isNot(contains('private-sentinel')));
        await c.inspect('/models');
        await c.start(const RuntimeSetup(python: '/python'));
        expect(c.error, contains('Restore valid settings'));
        expect(host.ownsProcess, isFalse);
        expect(prefs.getString('studio.localModel.v1'), raw);
        c.dispose();
      }
    },
  );

  test(
    'malformed connect URL omits private parser source without effects',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final settings = ModelSettingsStore.fromPreferences(prefs);
      await settings.save(const LocalModelConfig(model: 'previous'));
      final before = prefs.getString('studio.localModel.v1');
      var requests = 0;
      final c = await controller(
        FakeRuntimeHost(),
        api: RuntimeConnection(
          client: MockClient((_) async {
            requests++;
            return http.Response('{}', 200);
          }),
        ),
      );
      await c.connect(
        const LocalModelConfig(
          baseUrl: 'http://[PRIVATE_CONNECT_SENTINEL token=secret/v1',
        ),
      );
      expect(c.error, contains('Invalid connection settings'));
      expect(c.error, isNot(contains('PRIVATE_CONNECT_SENTINEL')));
      expect(c.error, isNot(contains('token=secret')));
      expect(requests, 0);
      expect(prefs.getString('studio.localModel.v1'), before);
      expect(c.connectionConfig.model, 'Qwen3.8-27B-4bit');
      expect(c.busy, isFalse);
      c.dispose();
    },
  );

  testWidgets('malformed connect shows safe actionable guidance', (
    tester,
  ) async {
    final c = await controller(FakeRuntimeHost());
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: c)),
    );
    await tester.pump();
    await c.connect(
      const LocalModelConfig(
        baseUrl: 'http://[PRIVATE_CONNECT_SENTINEL token=secret/v1',
      ),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(find.textContaining('Invalid connection settings'), findsOneWidget);
    expect(find.textContaining('PRIVATE_CONNECT_SENTINEL'), findsNothing);
    expect(find.textContaining('token=secret'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'Start waits for managed Stop before accepting a fresh launch',
    () async {
      final host = CancelledLaunchHost()
        ..ownsProcess = true
        ..failStop = false
        ..stopGate = Completer<void>();
      final c = await controller(
        host,
        api: connection(ready: () => host.launches > 0, path: '/models'),
      );
      addTearDown(c.dispose);
      await c.inspect('/models');
      final prefs = await SharedPreferences.getInstance();
      final before = prefs.getString('studio.runtimeSetup.v1');
      final stopping = c.stop();
      await host.stopping.future.timeout(const Duration(seconds: 1));
      const setup = RuntimeSetup(python: '/python');
      await c.start(setup).timeout(const Duration(seconds: 2));
      expect(host.launches, 0);
      expect(prefs.getString('studio.runtimeSetup.v1'), before);
      host.stopGate!.complete();
      await stopping;
      await c.start(setup).timeout(const Duration(seconds: 2));
      expect(host.launches, 1);
    },
  );

  for (final fails in [true, false]) {
    test(
      'repeated Stop sends one request and permits retry fails=$fails',
      () async {
        final host = CancelledLaunchHost()
          ..ownsProcess = true
          ..failStop = fails
          ..stopGate = Completer<void>();
        final c = await controller(host, api: connection(ready: () => false));
        addTearDown(c.dispose);
        final other = await controller(host);
        final independent = await controller(
          FakeRuntimeHost()..ownsProcess = true,
        );
        addTearDown(other.dispose);
        addTearDown(independent.dispose);
        final first = c.stop();
        await host.stopping.future.timeout(const Duration(seconds: 1));
        final second = c.stop();
        final third = other.stop();
        await independent.stop();
        expect(independent.host.ownsProcess, isFalse);
        host.stopGate!.complete();
        await Future.wait([first, second, third]);
        expect(host.stopRequests, 1);
        expect(host.ownsProcess, fails);
        if (fails) {
          expect(c.error, contains('retry Stop'));
          host.failStop = false;
          await c.stop();
          expect(host.stopRequests, 2);
          expect(host.ownsProcess, isFalse);
        }
        expect(c.error, isNull);
      },
    );
  }

  for (final shared in [false, true]) {
    test(
      'Stop retires a pending Connect check before saving shared=$shared',
      () async {
        final started = Completer<void>();
        final delayed = Completer<http.Response>();
        http.Response ready() =>
            http.Response('{"status":"ready","model":"Desired"}', 200);
        final host = FakeRuntimeHost()..ownsProcess = true;
        final c = await controller(
          host,
          api: RuntimeConnection(
            client: MockClient((_) async {
              if (!started.isCompleted) {
                started.complete();
                return delayed.future;
              }
              return ready();
            }),
          ),
        );
        addTearDown(c.dispose);
        final stopper = shared ? await controller(host) : c;
        if (shared) addTearDown(stopper.dispose);
        final store = ModelSettingsStore.fromPreferences(
          await SharedPreferences.getInstance(),
        );
        final original = store.load().model;
        const config = LocalModelConfig(model: 'Desired');
        final pending = c.connect(config);
        await started.future.timeout(const Duration(seconds: 1));
        await stopper.stop();
        delayed.complete(ready());
        await pending;
        expect(store.load().model, original);
        expect(stopper.status, 'Managed runtime stopped.');
        await c.connect(config);
        expect(store.load().model, 'Desired');
      },
    );
  }

  for (final active in ['thinking', 'writing']) {
    test('busy runtime refuses Connect during $active until idle', () async {
      var phase = active;
      const desired = LocalModelConfig(model: 'Desired');
      final host = FakeRuntimeHost();
      final c = await controller(
        host,
        api: connection(
          ready: () => true,
          model: desired.model,
          phase: () => phase,
        ),
      );
      addTearDown(c.dispose);
      await c.modelStore.save(const LocalModelConfig(model: 'Original'));
      final before = c.modelStore.loadForUpdate().record;
      final previous = c.connectionConfig;
      await c.inspect('/models');
      final selected = c.selected;
      await c.refresh();
      await c.connect(desired);
      expect(c.modelStore.loadForUpdate().record, before);
      expect(c.connectionConfig, same(previous));
      expect(c.selected, same(selected));
      expect(c.error, contains('busy'));
      expect(c.error, contains('retry'));
      expect(c.health.ready, isTrue);
      expect(c.busy, isFalse);

      await c.start(const RuntimeSetup(python: '/python'));
      expect(c.error, contains('already running'));
      expect(host.ownsProcess, isFalse);
      expect(host.stops, 0);

      phase = 'idle';
      await c.connect(desired);
      expect(c.error, isNull);
      expect(c.modelStore.load().model, desired.model);
      expect(c.connectionConfig.model, desired.model);
      expect(host.stops, 0);
    });
  }

  for (final next in ['idle', 'stop', 'dispose']) {
    testWidgets('busy managed startup waits without saving before $next', (
      tester,
    ) async {
      String? phase = 'thinking';
      final host = FakeRuntimeHost();
      final c = await controller(
        host,
        api: connection(
          ready: () => host.ownsProcess,
          path: '/models',
          phase: () => phase,
        ),
      );
      addTearDown(c.dispose);
      await c.modelStore.save(const LocalModelConfig(model: 'Original'));
      final before = c.modelStore.loadForUpdate().record;
      final previous = c.connectionConfig;
      await c.inspect('/models');
      final pending = c.start(const RuntimeSetup(python: '/python'));
      await tester.pump();
      expect(c.modelStore.loadForUpdate().record, before);
      expect(c.busy, isTrue);
      expect(c.status, contains('busy'));
      expect(host.ownsProcess, isTrue);

      phase = 'writing';
      await tester.pump(const Duration(seconds: 1));
      expect(c.modelStore.loadForUpdate().record, before);
      expect(c.connectionConfig, same(previous));
      expect(host.stops, 0);

      for (final unavailable in [null, 'private-sentinel']) {
        phase = unavailable;
        await tester.pump(const Duration(seconds: 1));
        expect(c.modelStore.loadForUpdate().record, before);
        expect(c.busy, isTrue);
        expect(c.status, isNot(contains('private-sentinel')));
      }
      if (next == 'stop') await c.stop();
      if (next == 'dispose') c.dispose();
      phase = 'idle';
      await tester.pump(const Duration(seconds: 1));
      await pending;
      expect(c.error, isNull);
      if (next == 'idle') {
        expect(c.modelStore.load().model, c.selected!.name);
        expect(c.connectionConfig.model, c.selected!.name);
        expect(c.health.idle, isTrue);
      } else {
        expect(c.modelStore.loadForUpdate().record, before);
        expect(c.connectionConfig, same(previous));
      }
      expect(host.stops, next == 'stop' ? 1 : 0);
    });
  }

  test('explicit errors prevent Connect from saving until retry', () async {
    const config = LocalModelConfig(model: 'Desired');
    var retry = false;
    final c = await controller(
      FakeRuntimeHost(),
      api: RuntimeConnection(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'status': 'ready',
              'model': config.model,
              'error': retry ? null : 'private-sentinel',
            }),
            200,
          ),
        ),
      ),
    );
    addTearDown(c.dispose);
    await c.modelStore.save(const LocalModelConfig(model: 'Original'));
    final saved = c.modelStore.loadForUpdate().record;
    final previous = c.connectionConfig;

    await c.connect(config);
    expect(c.modelStore.loadForUpdate().record, saved);
    expect(c.connectionConfig, same(previous));
    expect(c.error, contains('No ready runtime'));
    expect(c.error, isNot(contains('private-sentinel')));
    expect(c.health.ready, isFalse);

    retry = true;
    await c.connect(config);
    expect(c.error, isNull);
    expect(c.health.ready, isTrue);
    expect(c.modelStore.load().model, config.model);
    expect(c.connectionConfig.model, config.model);
  });

  test('connection mismatch cannot overwrite saved model settings', () async {
    final host = FakeRuntimeHost();
    final c = await controller(
      host,
      api: connection(ready: () => true, model: 'Other'),
    );
    await c.connect(const LocalModelConfig(model: 'Desired'));
    expect(c.error, contains('No ready runtime'));
    expect(
      ModelSettingsStore.fromPreferences(await SharedPreferences.getInstance())
          .load()
          .model,
      'Qwen3.8-27B-4bit',
    );
    await c.stop();
    expect(host.stops, 0);
    c.dispose();
  });
  test(
    'local model validation detects missing shards and unsupported models',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-model-test-');
      addTearDown(() => root.delete(recursive: true));
      await File('${root.path}/config.json').writeAsString(
        jsonEncode({
          'architectures': ['Qwen3_5ForConditionalGeneration'],
        }),
      );
      final host = NativeRuntimeHost();
      expect((await host.scan(root.path)).single.supported, false);
      await File('${root.path}/model.safetensors')
          .writeAsBytes(List.filled(1024, 0));
      await File('${root.path}/tokenizer.json').writeAsString('{}');
      await File('${root.path}/tokenizer_config.json').writeAsString('{}');
      expect((await host.scan(root.path)).single.supported, true);
      await File('${root.path}/config.json').writeAsString(
        jsonEncode({
          'architectures': ['OtherModel'],
        }),
      );
      expect((await host.scan(root.path)).single.supported, false);
    },
    skip: !Platform.isMacOS,
  );
  for (final metadata in ['config', 'index', 'missing shard']) {
    test('checkpoint $metadata diagnostics omit private metadata', () async {
      final root = await Directory.systemTemp.createTemp(
        'asg-private-metadata-',
      );
      addTearDown(() => root.delete(recursive: true));
      const sentinel = 'PRIVATE_METADATA_SENTINEL_token=secret';
      final config = File('${root.path}/config.json');
      final index = File('${root.path}/model.safetensors.index.json');
      final validConfig = jsonEncode({
        'architectures': ['Qwen3_5ForConditionalGeneration'],
      });
      await config.writeAsString(metadata == 'config' ? sentinel : validConfig);
      if (metadata != 'config') {
        await index.writeAsString(
          metadata == 'index'
              ? sentinel
              : jsonEncode({
                  'weight_map': {'weight': '$sentinel.safetensors'},
                }),
        );
      }
      final before = await config.readAsString();
      final indexBefore = await index.exists()
          ? await index.readAsString()
          : null;
      final candidate = (await ScanningRuntimeHost().scan(root.path)).single;
      expect(candidate.supported, isFalse);
      expect(candidate.path, await root.resolveSymbolicLinks());
      expect(candidate.detail, isNot(contains(sentinel)));
      expect(
        candidate.detail,
        contains(metadata == 'missing shard' ? 'complete' : 'config.json'),
      );
      expect(await config.readAsString(), before);
      if (indexBefore != null) expect(await index.readAsString(), indexBefore);
    });
  }
  testWidgets('compact home keeps runtime setup above the headline', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      StudioApp(store: StudioStore.fromPreferences(prefs)),
    );
    final runtimeSetup = find.byTooltip('Set up runtime');
    final headline = find.text('What would you like to create?');
    expect(
      tester.getRect(runtimeSetup).bottom,
      lessThan(tester.getRect(headline).top),
    );
    await tester.tap(runtimeSetup);
    await tester.pumpAndSettle();
    expect(find.byType(RuntimeSetupScreen), findsOneWidget);
  });
  testWidgets('landing page has top-right runtime FAB', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      StudioApp(store: StudioStore.fromPreferences(prefs)),
    );
    expect(find.byTooltip('Set up runtime'), findsOneWidget);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.floatingActionButtonLocation, isA<RuntimeFabLocation>());
  });
  testWidgets('ready health compares reported identity to the saved model', (
    tester,
  ) async {
    const savedModel = 'saved-model';
    String? reportedModel = 'private-model-sentinel';
    final c = await controller(
      FakeRuntimeHost(),
      api: RuntimeConnection(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'status': 'ready',
              'phase': 'idle',
              'model': ?reportedModel,
            }),
            200,
          ),
        ),
      ),
    );
    await c.modelStore.save(const LocalModelConfig(model: savedModel));
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: c)),
    );
    await tester.pumpAndSettle();

    final mismatch = find.text(
      'Reported model ID differs from the saved connection.',
    );
    final missing = find.text('Runtime did not report a model ID.');
    final match = find.text('Reported model ID matches the saved connection.');
    final ready = find.text('Runtime reports ready');
    expect(ready, findsOneWidget);
    expect(mismatch, findsOneWidget);
    expect(find.textContaining('private-model-sentinel'), findsNothing);

    final refresh = find.text('Refresh status');
    for (final (value, expected) in <(String?, Finder)>[
      (null, missing),
      ('  ', missing),
      (' $savedModel ', mismatch),
      (savedModel, match),
    ]) {
      reportedModel = value;
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(ready, findsOneWidget);
      for (final message in [mismatch, missing, match]) {
        expect(
          message,
          identical(message, expected) ? findsOneWidget : findsNothing,
        );
      }
    }
    expect(c.connectionConfig.model, savedModel);
    expect(c.modelStore.load().model, savedModel);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'health panel omits server identity and does not label loading offline',
    (tester) async {
      final c = await controller(
        FakeRuntimeHost(),
        api: RuntimeConnection(
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'status': 'loading',
                'phase': 'private-phase-sentinel',
                'backend': 'private-backend-sentinel',
                'model': 'private-model-sentinel',
              }),
              200,
            ),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(home: RuntimeSetupScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Runtime not ready'), findsOneWidget);
      expect(find.textContaining('model loading'), findsOneWidget);
      expect(find.textContaining('saved connection.'), findsNothing);
      expect(find.text('Runtime did not report a model ID.'), findsNothing);
      expect(find.text('Runtime offline'), findsNothing);
      expect(find.textContaining('sentinel'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('runtime setup remains usable on a narrow viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = await controller(FakeRuntimeHost());
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Set up runtime'), findsOneWidget);
    expect(find.text('Find local models'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'unsupported hosts offer connection rather than fake local setup',
    (tester) async {
      final c = await controller(FakeRuntimeHost(supported: false));
      await tester.pumpWidget(
        MaterialApp(home: RuntimeSetupScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Model setup on your Mac'), findsOneWidget);
      expect(find.text('Start selected model'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
