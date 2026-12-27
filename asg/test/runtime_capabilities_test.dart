// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/models/model_catalog.dart' show ModelHardware;
import 'package:asg/models/runtime_capabilities.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/views/runtime_setup_screen.dart';
import 'package:asg/views/runtime_capability_panel.dart';

import 'package:asg/services/cpu_environment_preparation_host.dart';

import 'runtime_setup_test.dart' as fixture;

Map<String, dynamic> report({bool missing = false}) => {
  'schema_version': 1,
  'host': {'system': 'Darwin', 'machine': 'arm64'},
  'backends': [
    for (final kind in ['mlx', 'torch'])
      {
        'backend': kind,
        'device': kind == 'mlx' ? 'metal' : 'mps',
        'host_supported': true,
        'missing_dependencies': missing && kind == 'mlx'
            ? ['mlx_lm']
            : <String>[],
        'device_ready': null,
        'model_compatible': null,
        'readiness': missing && kind == 'mlx' ? 'unavailable' : 'unverified',
      },
  ],
};

class DiscoveryHost extends fixture.FakeRuntimeHost {
  int calls = 0;
  bool fail = false;
  String? python;
  Completer<void>? gate;
  @override
  Future<RuntimeCapabilities> discover(String python) async {
    calls++;
    this.python = python;
    await gate?.future;
    if (fail) throw StateError('PRIVATE /secret token=private');
    return RuntimeCapabilities.fromJson(report(missing: true));
  }
}

class CpuDiscoveryHost extends DiscoveryHost
    implements CpuEnvironmentPreparationHost {
  @override
  Future<void> prepareCpuEnvironment(
    String python, {
    required bool experimentalCpu,
  }) async {}
}

class CpuLaunchDiscoveryHost extends fixture.CpuLaunchRuntimeHost {
  @override
  Future<RuntimeCapabilities> discover(String python) async =>
      RuntimeCapabilities.fromJson(report());
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'CPU preparation clears prior capability and memory observations',
    () async {
      final c = await fixture.controller(CpuDiscoveryHost());
      addTearDown(c.dispose);
      await c.discover('/python');
      expect(c.capabilities, isNotNull);
      expect(c.memory, isNotNull);
      await c.prepareCpuEnvironment('/python', experimentalCpu: false);
      expect(c.capabilities, isNotNull);
      await c.prepareCpuEnvironment('/python', experimentalCpu: true);
      expect(c.capabilities, isNull);
      expect(c.memory, isNull);
      expect(c.health.ready, isFalse);
    },
  );
  test(
    'CPU launch clears stale observations only after valid consent',
    () async {
      final host = CpuLaunchDiscoveryHost();
      final c = await fixture.controller(host);
      addTearDown(c.dispose);
      await c.discover('/python');
      expect(c.capabilities, isNotNull);
      expect(c.memory, isNotNull);
      const values = RuntimeSetup(python: '/python', modelPath: '/model');
      await c.startCpuRuntime(values, 'model', experimentalCpu: false);
      expect(c.capabilities, isNotNull);
      await c.startCpuRuntime(values, 'model', experimentalCpu: true);
      expect(c.capabilities, isNull);
      expect(c.memory, isNull);
      expect(c.health.ready, isFalse);
      await c.stop();
    },
  );
  test('host support cannot contradict the reported platform', () {
    for (final system in ['Linux', 'Windows']) {
      for (final backendIndex in [0, 1]) {
        final value = report();
        value['host']['system'] = system;
        for (final entry in value['backends']) {
          entry['host_supported'] = false;
          entry['readiness'] = 'unavailable';
        }
        value['backends'][backendIndex]['host_supported'] = true;
        value['backends'][backendIndex]['readiness'] = 'unverified';
        value['backends'][backendIndex]['device_ready'] = true;
        expect(
          () => RuntimeCapabilities.fromJson(value),
          throwsFormatException,
        );
      }
    }
    for (final machine in ['arm64', 'aarch64', 'ARM64', 'AARCH64']) {
      final apple = report();
      apple['host']['machine'] = machine;
      final parsedApple = RuntimeCapabilities.fromJson(apple);
      expect(parsedApple.backends.first.hostSupported, isTrue);
      expect(parsedApple.host, 'macOS / ARM64');
    }
    final intel = report();
    intel['host']['machine'] = 'x86_64';
    expect(() => RuntimeCapabilities.fromJson(intel), throwsFormatException);
    intel['backends'][0]['host_supported'] = false;
    intel['backends'][0]['readiness'] = 'unavailable';
    final supportedIntel = RuntimeCapabilities.fromJson(intel);
    expect(supportedIntel.backends.first.hostSupported, isFalse);
    expect(supportedIntel.backends.last.hostSupported, isTrue);
    expect(
      RuntimeCapabilities.fromJson(report()).backends.first.hostSupported,
      isTrue,
    );
  });
  test('discovery sanitizes host and rejects untrusted identity/readiness', () {
    final value = report();
    value['host'] = {'system': 'PRIVATE /secret', 'machine': 'token=private'};
    expect(
      RuntimeCapabilities.fromJson(value).host,
      'Unknown host / unknown architecture',
    );
    for (final mutation in <void Function(Map<String, dynamic>)>[
      (v) => v['schema_version'] = 2,
      (v) => v['schema_version'] = 1.0,
      (v) => v['backends'][0]['missing_dependencies'] = ['PRIVATE'],
      (v) => v['backends'][0]['device'] = 'cuda',
      (v) => v['backends'][0]['device_ready'] = 'PRIVATE',
      (v) => v['backends'][0]['model_compatible'] = true,
      (v) => v['backends'][0]['readiness'] = 'ready',
      (v) => v['backends'][0]['host_supported'] = 'true',
      (v) => v['backends'][1] = v['backends'][0],
      (v) => v['backends'] = [],
    ]) {
      final v = report();
      mutation(v);
      expect(() => RuntimeCapabilities.fromJson(v), throwsFormatException);
    }
  });
  test('known MLX restrictions replace the positive format message', () {
    final caps = RuntimeCapabilities.fromJson(report());
    final mlx = caps.backends.firstWhere(
      (b) => b.backend == RuntimeBackend.mlx,
    );
    final torch = caps.backends.firstWhere(
      (b) => b.backend == RuntimeBackend.torch,
    );
    for (final issue in MlxCheckpointIssue.values) {
      final candidate = ModelCandidate(
        path: '/PRIVATE/model',
        name: 'PRIVATE',
        supported: true,
        detail: 'PRIVATE',
        quantized: false,
        mlxIssue: issue,
      );
      expect(mlx.modelCompatibility(candidate), contains(issue.guidance));
      expect(
        torch.modelCompatibility(candidate),
        contains('remain unverified'),
      );
      final quantized = ModelCandidate(
        path: '/PRIVATE/model',
        name: 'PRIVATE',
        supported: true,
        detail: 'PRIVATE',
        quantized: true,
        mlxIssue: issue,
      );
      expect(mlx.modelCompatibility(quantized), contains(issue.guidance));
      expect(torch.modelCompatibility(quantized), contains('unquantized'));
      expect(
        torch.modelCompatibility(quantized),
        isNot(contains('choose MLX')),
      );
    }
  });
  test(
    'dependencies, auto preference and metadata remain distinct from readiness',
    () {
      final caps = RuntimeCapabilities.fromJson(report(missing: true));
      expect(caps.host, 'macOS / ARM64');
      expect(caps.preferred.backend, RuntimeBackend.torch);
      expect(caps.backends.first.availability, contains('mlx_lm'));
      expect(caps.backends.last.availability, contains('unverified'));
      expect(caps.backends.last.modelCompatibility(null), contains('unknown'));
      const quantized = ModelCandidate(
        path: '/model',
        name: 'model',
        supported: true,
        detail: '',
        quantized: true,
      );
      expect(
        caps.backends.last.modelCompatibility(quantized),
        contains('Incompatible'),
      );
      expect(
        caps.backends.first.modelCompatibility(quantized),
        contains('remain unverified'),
      );
      final linux = report();
      linux['host']['system'] = 'Linux';
      for (final entry in linux['backends']) {
        entry['host_supported'] = false;
        entry['readiness'] = 'unavailable';
      }
      expect(
        RuntimeCapabilities.fromJson(linux).backends.first.availability,
        contains('Unavailable on this host'),
      );
      expect(() => caps.backends.clear(), throwsUnsupportedError);
      expect(
        () => caps.backends.first.missingDependencies.clear(),
        throwsUnsupportedError,
      );
    },
  );
  test(
    'device observations remain distinct from model and memory readiness',
    () {
      for (final ready in [true, false, null]) {
        final value = report();
        value['backends'][0]['device_ready'] = ready;
        value['backends'][0]['readiness'] = ready == false
            ? 'unavailable'
            : 'unverified';
        final backend = RuntimeCapabilities.fromJson(value).backends.first;
        expect(backend.deviceReady, ready);
        expect(
          backend.availability,
          contains(
            ready == true
                ? 'Device available'
                : ready == false
                ? 'Device unavailable'
                : 'unverified',
          ),
        );
        if (ready == true) {
          expect(
            backend.availability,
            contains('memory adequacy remain unverified'),
          );
        }
      }
      final inconsistent = report(missing: true);
      inconsistent['backends'][0]['device_ready'] = true;
      expect(
        () => RuntimeCapabilities.fromJson(inconsistent),
        throwsFormatException,
      );
      final unsupported = report();
      unsupported['backends'][0]['host_supported'] = false;
      unsupported['backends'][0]['readiness'] = 'unavailable';
      unsupported['backends'][0]['device_ready'] = false;
      expect(
        () => RuntimeCapabilities.fromJson(unsupported),
        throwsFormatException,
      );
    },
  );
  testWidgets('device availability is readable at 320px with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final ready in [true, false, null]) {
      final value = report();
      for (final entry in value['backends']) {
        entry['device_ready'] = ready;
        entry['readiness'] = ready == false ? 'unavailable' : 'unverified';
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: SingleChildScrollView(
                child: RuntimeCapabilityPanel(
                  report: RuntimeCapabilities.fromJson(value),
                  selected: null,
                  backend: RuntimeBackend.auto,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          ready == true
              ? 'Device available'
              : ready == false
              ? 'Device unavailable'
              : 'Device availability remains unverified',
        ),
        findsNWidgets(2),
      );
      expect(
        find.textContaining('No measured memory adequacy check'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }
  });
  test('obsolete scan rows preserve current capability evidence', () async {
    final c = await fixture.controller(DiscoveryHost());
    addTearDown(c.dispose);
    await c.inspect('/old');
    final previous = c.candidates.single;
    await c.inspect('/current');
    final current = c.candidates.single;
    await c.discover('/python');
    final report = c.capabilities;
    expect(report, isNotNull);
    c.select(previous);
    expect(c.selected, same(current));
    expect(c.capabilities, same(report));
    c.select(current);
    expect(c.capabilities, isNull);
  });

  test('discovery preserves saved setup, chat and running runtime', () async {
    final host = DiscoveryHost()..ownsProcess = true;
    final c = await fixture.controller(host);
    addTearDown(c.dispose);
    c.initialize();
    const saved = RuntimeSetup(
      python: '/previous',
      backend: RuntimeBackend.mlx,
    );
    await c.saveSetup(saved);
    final savedStatus = c.status;
    c.invalidateCapabilities();
    expect(c.status, savedStatus);
    final prefs = await SharedPreferences.getInstance();
    final keys = jsonEncode(prefs.getKeys().toList()..sort());
    final raw = prefs.getString('studio.runtimeSetup.v1');
    await c.discover(' /python with spaces ');
    expect(host.python, '/python with spaces');
    expect(c.capabilities, isNotNull);
    expect(
      c.status,
      'Host, dependency and device inspection complete. Model loading and memory adequacy remain unverified.',
    );
    expect(c.setup, same(saved));
    expect(prefs.getString('studio.runtimeSetup.v1'), raw);
    expect(jsonEncode(prefs.getKeys().toList()..sort()), keys);
    expect(host.ownsProcess, true);
    expect(host.stops, 0);
    expect(host.downloads, 0);
    c.invalidateCapabilities();
    expect(c.capabilities, isNull);
    expect(c.status, contains('Inspection discarded'));
    await c.discover('/python');
    await c.inspect('/models');
    expect(c.capabilities, isNull);
    await c.discover('/python');
    c.select(c.candidates.single);
    expect(c.capabilities, isNull);
  });
  test('failure is private and retry clears stale result', () async {
    final host = DiscoveryHost();
    final c = await fixture.controller(host);
    addTearDown(c.dispose);
    await c.discover('/python');
    expect(c.capabilities, isNotNull);
    host.fail = true;
    await c.discover('/python');
    expect(c.capabilities, isNull);
    expect(c.error, contains('retry'));
    expect(c.error, isNot(contains('PRIVATE')));
    expect(c.error, isNot(contains('/secret')));
    host.fail = false;
    await c.discover('/python');
    expect(c.error, isNull);
    expect(c.capabilities, isNotNull);
  });
  test('busy, invalidation and disposal reject late discovery', () async {
    for (final dispose in [false, true]) {
      final host = DiscoveryHost()..gate = Completer<void>();
      final c = await fixture.controller(host);
      final pending = c.discover('/python');
      await c.discover('/other');
      expect(host.calls, 1);
      expect(c.busy, true);
      expect(c.status, contains('device availability without loading weights'));
      if (dispose) {
        c.dispose();
      } else {
        c.invalidateCapabilities();
        expect(c.status, contains('Inspection discarded'));
      }
      host.gate!.complete();
      await pending;
      expect(c.capabilities, isNull);
      if (!dispose) c.dispose();
    }
  });
  for (final closing in [false, true]) {
    testWidgets(
      'queued capability inspection preserves reports while ${closing ? 'closing' : 'covered'}',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 3000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final host = DiscoveryHost();
        var memoryChecks = 0;
        final controller = await fixture.controller(
          host,
          inspectMemory: () async => ModelHardware(
            appleSilicon: true,
            detail: 'Snapshot ${++memoryChecks}',
          ),
        );
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => RuntimeSetupScreen(controller: controller),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final inspect = find.widgetWithText(
          OutlinedButton,
          'Inspect capabilities',
        );
        await tester.tap(inspect);
        await tester.pumpAndSettle();
        final capabilities = controller.capabilities!;
        final memory = controller.memory!;
        expect((host.calls, memoryChecks), (1, 1));
        final queued = tester.widget<OutlinedButton>(inspect).onPressed!;
        if (closing) {
          navigator.pop();
        } else {
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(builder: (_) => const Scaffold()),
            ),
          );
          await tester.pumpAndSettle();
        }
        expect(controller.isDisposed, isFalse);
        queued();
        final retained =
            identical(controller.capabilities, capabilities) &&
            identical(controller.memory, memory);
        await tester.pump();
        expect((retained, host.calls, memoryChecks), (true, 1, 1));
        expect(controller.capabilities, same(capabilities));
        expect(controller.memory, same(memory));
        if (!closing) {
          navigator.pop();
          await tester.pumpAndSettle();
          await tester.tap(inspect);
          await tester.pumpAndSettle();
          expect((host.calls, memoryChecks), (2, 2));
          expect(controller.capabilities, isNot(same(capabilities)));
          expect(controller.memory?.detail, 'Snapshot 2');
        }
        await tester.pumpWidget(const SizedBox());
        queued();
        expect(controller.isDisposed, isTrue);
        expect((host.calls, memoryChecks), closing ? (1, 1) : (2, 2));
      },
    );
  }
  testWidgets(
    '320px enlarged setup discovery invalidates on backend and Python edit',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = await fixture.controller(DiscoveryHost());
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: RuntimeSetupScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      final inspect = find.text('Inspect capabilities');
      await tester.scrollUntilVisible(
        inspect,
        350,
        maxScrolls: 40,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(inspect);
      await tester.pumpAndSettle();
      await tester.tap(inspect);
      await tester.pumpAndSettle();
      expect(c.capabilities, isNotNull);
      expect(find.text('Detected host: macOS / ARM64'), findsOneWidget);
      expect(
        find.textContaining('Missing dependencies: mlx_lm'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      final dropdown = find.byType(DropdownButtonFormField<RuntimeBackend>);
      await tester.scrollUntilVisible(
        dropdown,
        -300,
        maxScrolls: 40,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text(RuntimeBackend.mlx.label).last);
      await tester.pumpAndSettle();
      expect(c.capabilities, isNull);
      await tester.scrollUntilVisible(
        inspect,
        350,
        maxScrolls: 40,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(inspect);
      await tester.pumpAndSettle();
      await tester.tap(inspect);
      await tester.pumpAndSettle();
      final python = find.widgetWithText(TextField, 'Python executable');
      await tester.scrollUntilVisible(
        python,
        -300,
        maxScrolls: 40,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(python);
      await tester.pumpAndSettle();
      final input = tester.widget<TextField>(python).controller!;
      input.selection = const TextSelection.collapsed(offset: 0);
      await tester.pump();
      expect(c.capabilities, isNotNull);
      await tester.enterText(python, '/changed python');
      await tester.pumpAndSettle();
      expect(c.capabilities, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
