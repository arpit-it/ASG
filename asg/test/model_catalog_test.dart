// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/models/model_catalog.dart';
import 'package:asg/services/model_catalog_service.dart';
import 'package:asg/controllers/model_catalog_controller.dart';
import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/views/model_catalog_screen.dart';
import 'package:asg/views/runtime_setup_screen.dart';

import 'runtime_setup_test.dart' show FakeRuntimeHost;

final entry = codingModelCatalog.first;
final now = DateTime.utc(2026, 10, 28);
final revision = 'a' * 40;
const host = ModelHardware(
  appleSilicon: true,
  memoryBytes: 36 * gib,
  availableBytes: 24 * gib,
  detail: 'Apple Silicon',
);
Map<String, Object?> api({String? repo, String? sha}) => {
  'id': repo ?? entry.repository,
  'sha': sha ?? revision,
  'cardData': {'license': 'apache-2.0'},
  'siblings': [
    {'rfilename': 'config.json', 'size': 100},
    {'rfilename': 'tokenizer.json', 'size': 200},
    {'rfilename': 'model.safetensors', 'size': 5 * gib},
    {'rfilename': 'tokenizer_config.json', 'size': 80},
  ],
};
Map<String, Object?> config({
  String architecture = 'Qwen3_5ForConditionalGeneration',
  int bits = 4,
}) => {
  'architectures': [architecture],
  'quantization': {'bits': bits, 'group_size': 64},
};
http.Response response(Object? value, [int status = 200]) =>
    http.Response(jsonEncode(value), status);
ModelCatalogMetadata metadata({
  String? pinnedRevision,
  int bytes = 5 * gib,
  String architecture = 'Qwen3_5ForConditionalGeneration',
  int bits = 4,
  bool mlxFormat = true,
  int? declaredContextTokens,
}) => ModelCatalogMetadata(
  revision: pinnedRevision ?? revision,
  license: 'apache-2.0',
  architecture: architecture,
  bits: bits,
  mlxFormat: mlxFormat,
  weightBytes: bytes,
  downloadBytes: bytes + 300,
  checkedAt: now,
  declaredContextTokens: declaredContextTokens,
);
ModelCatalogService service({
  Map<String, Object?>? modelApi,
  Map<String, Object?>? modelConfig,
}) => ModelCatalogService(
  client: MockClient(
    (r) async => response(
      r.url.path.startsWith('/api/')
          ? modelApi ?? api()
          : modelConfig ?? config(),
    ),
  ),
  now: () => now,
);

class WidgetCatalogService extends ModelCatalogService {
  String? pinnedRevision;
  @override
  Future<ModelCatalogMetadata> check(ModelCatalogEntry entry) async => metadata(
    pinnedRevision: pinnedRevision,
    bytes:
        entry.repository == ModelCatalogController.preferredRepositories.first
        ? 16 * gib
        : 22 * gib,
    declaredContextTokens: 32768,
  );
  @override
  void close() {}
}

Future<void> reveal(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

class PreferredCatalogService extends ModelCatalogService {
  PreferredCatalogService(this.values);
  final Map<String, ModelCatalogMetadata?> values;
  int calls = 0;
  @override
  Future<ModelCatalogMetadata> check(ModelCatalogEntry entry) async {
    calls++;
    final value = values[entry.repository];
    if (value == null) throw const ModelCatalogFailure('Offline');
    return value;
  }
}

class PendingPreferredService extends ModelCatalogService {
  final gate = Completer<ModelCatalogMetadata>();
  int calls = 0;
  @override
  Future<ModelCatalogMetadata> check(ModelCatalogEntry entry) {
    calls++;
    return gate.future;
  }
}

class ClosingUpdateCatalog extends ModelCatalogController {
  ClosingUpdateCatalog({required super.service, required super.probe});
  void Function()? afterNotification;
  @override
  void update() {
    super.update();
    final action = afterNotification;
    afterNotification = null;
    action?.call();
  }
}

class HeldClosingCatalogClient extends http.BaseClient {
  final entered = Completer<void>();
  final response = Completer<http.StreamedResponse>();
  int closes = 0;
  void Function()? onClose;
  bool throwOnClose = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    entered.complete();
    return response.future;
  }

  @override
  void close() {
    closes++;
    final action = onClose;
    onClose = null;
    action?.call();
    if (throwOnClose) throw StateError('PRIVATE_CLIENT_CLOSE');
  }
}

void main() {
  for (final (file, size, guidance) in [
    ('config.json', 1024 * 1024 + 1, '1 MiB setup limit'),
    (
      'model.safetensors.index.json',
      2 * 1024 * 1024 + 1,
      '2 MiB catalog limit',
    ),
    ('model.safetensors', 511, 'too small'),
    ('metadata', 2 * 1024 * 1024 + 1, 'exceeds the supported size'),
  ]) {
    test(
      'catalog explains size refusal for $file and clears on retry',
      () async {
        var retry = false;
        final catalog = ModelCatalogController(
          probe: () async => host,
          service: ModelCatalogService(
            client: MockClient((request) async {
              if (!request.url.path.startsWith('/api/')) {
                return response(config());
              }
              final doc = api();
              if (!retry) {
                if (file == 'metadata') return http.Response('x' * size, 200);
                final files = doc['siblings'] as List;
                files.removeWhere((f) => f['rfilename'] == file);
                files.add({'rfilename': file, 'size': size});
              }
              return response(doc);
            }),
          ),
        );
        addTearDown(catalog.dispose);
        await catalog.initialize();
        await catalog.check(entry);
        expect(catalog.error(entry), contains(guidance));
        expect(catalog.error(entry), contains('Choose'));
        expect(catalog.preferredCheckReasons.single, contains(guidance));
        expect(catalog.choose(entry), isNull);

        retry = true;
        await catalog.check(entry);
        expect(catalog.error(entry), isNull);
        expect(catalog.preferredCheckReasons, isEmpty);
        expect(catalog.choose(entry), isNotNull);
      },
    );
  }

  test(
    'public search explains size refusal without exposing server details',
    () async {
      var attempt = 0;
      final catalog = ModelCatalogController(
        service: ModelCatalogService(
          client: MockClient(
            (_) async => switch (attempt++) {
              0 => http.Response('x' * (2 * 1024 * 1024 + 1), 200),
              1 => throw const ModelCatalogFailure(
                'Model metadata exceeds the supported size. PRIVATE',
              ),
              _ => response([
                {'id': 'mlx-community/Example-Coder-4bit'},
              ]),
            },
          ),
        ),
      )..showPreferredOnly(false);
      addTearDown(catalog.dispose);
      await catalog.discover();
      expect(catalog.searchError, contains('narrower'));
      await catalog.discover();
      expect(catalog.searchError, contains('Retry'));
      expect(catalog.searchError, isNot(contains('PRIVATE')));
      await catalog.discover();
      expect(catalog.searchError, isNull);
    },
  );

  test('listed index over budget stops reads until corrected', () async {
    const limit = 2 * 1024 * 1024;
    final doc = api();
    final index = {
      'rfilename': 'model.safetensors.index.json',
      'size': limit + 1,
    };
    (doc['siblings'] as List).add(index);
    var reads = 0;
    final source = ModelCatalogService(
      client: MockClient((request) async {
        if (request.url.path.startsWith('/api/')) return response(doc);
        reads++;
        if (request.url.path.endsWith('/model.safetensors.index.json')) {
          return response({
            'weight_map': {'layer': 'model.safetensors'},
          });
        }
        return response(config());
      }),
    );
    addTearDown(source.close);
    await expectLater(source.check(entry), throwsA(isA<ModelCatalogFailure>()));
    expect(reads, 0);
    index['size'] = limit;
    expect((await source.check(entry)).runtimeCompatible, isTrue);
    expect(reads, 2);
  });

  for (final listed in [true, false]) {
    test('native config byte limit listed=$listed', () async {
      const limit = 1024 * 1024;
      final doc = api();
      final file = (doc['siblings'] as List).first as Map;
      var extra = 1;
      var reads = 0;
      final source = ModelCatalogService(
        client: MockClient((request) async {
          if (request.url.path.startsWith('/api/')) return response(doc);
          reads++;
          return http.Response(
            jsonEncode(config()).padRight(limit + (listed ? 0 : extra)),
            200,
          );
        }),
      );
      addTearDown(source.close);
      file['size'] = listed ? limit + 1 : limit;
      await expectLater(
        source.check(entry),
        throwsA(isA<ModelCatalogFailure>()),
      );
      expect(reads, listed ? 0 : 1);
      extra = 0;
      file['size'] = limit;
      expect((await source.check(entry)).runtimeCompatible, isTrue);
    });
  }

  for (final initialize in [true, false]) {
    test(
      'catalog refuses probe after status update closes initialize=$initialize',
      () async {
        var probes = 0, requests = 0;
        final controller = ClosingUpdateCatalog(
          service: ModelCatalogService(
            client: MockClient((_) async {
              requests++;
              return http.Response('{}', 500);
            }),
          ),
          probe: () async {
            probes++;
            return const ModelHardware(appleSilicon: false);
          },
        );
        // Dispose only after notification has returned, never inside notifyListeners.
        controller.afterNotification = controller.dispose;
        if (initialize) {
          await controller.initialize();
        } else {
          await controller.refreshPreferred();
        }
        expect(controller.isDisposed, isTrue);
        expect(probes, 0);
        expect(requests, 0);
        expect(controller.busy, isFalse);
      },
    );
  }

  for (final mode in ['throw', 'reenter-dispose', 'reenter-probe']) {
    test('catalog closes before external client cleanup $mode', () async {
      final client = HeldClosingCatalogClient();
      var probes = 0;
      final controller = ModelCatalogController(
        service: ModelCatalogService(client: client),
        probe: () async {
          probes++;
          return const ModelHardware(appleSilicon: false);
        },
      );
      final checking = controller.check(entry);
      await client.entered.future;
      bool? closedInCallback;
      client.throwOnClose = mode == 'throw';
      client.onClose = () {
        closedInCallback = controller.isDisposed;
        if (mode == 'reenter-dispose') controller.dispose();
        if (mode == 'reenter-probe') unawaited(controller.initialize());
      };
      Object? escaped;
      try {
        controller.dispose();
      } catch (error) {
        escaped = error;
      }
      final closed = controller.isDisposed;
      client.throwOnClose = false;
      if (!controller.isDisposed) controller.dispose();
      client.response.complete(
        http.StreamedResponse(const Stream.empty(), 503),
      );
      await checking;
      expect(escaped, isNull);
      expect(closed, isTrue);
      expect(closedInCallback, isTrue);
      expect(probes, 0);
      expect(client.closes, 1);
      expect(controller.busy, isFalse);
      expect(controller.error(entry), isNull);
      expect(controller.metadata(entry), isNull);
    });
  }
  test(
    'source context binds to pinned config and text context takes precedence',
    () async {
      for (final (extra, expected) in <(Map<String, Object?>, int?)>[
        ({}, null),
        ({'max_position_embeddings': 32768}, 32768),
        ({'max_position_embeddings': 1}, 1),
        ({'max_position_embeddings': 2147483647}, 2147483647),
        ({'max_position_embeddings': 32768, 'text_config': {}}, null),
        (
          {
            'max_position_embeddings': 32768,
            'text_config': {'max_position_embeddings': 8192},
          },
          8192,
        ),
        (
          {
            'max_position_embeddings': 'PRIVATE',
            'text_config': {'max_position_embeddings': 8192},
          },
          8192,
        ),
        (
          {
            'vision_config': {'max_position_embeddings': 100},
          },
          null,
        ),
        (
          {
            'max_position_embeddings': 8192,
            'rope_scaling': {'factor': 4},
          },
          8192,
        ),
      ]) {
        final requests = <Uri>[];
        final s = ModelCatalogService(
          client: MockClient((r) async {
            requests.add(r.url);
            expect(r.method, 'GET');
            return response(
              r.url.path.startsWith('/api/') ? api() : {...config(), ...extra},
            );
          }),
        );
        addTearDown(s.close);
        final m = await s.check(entry);
        expect(m.declaredContextTokens, expected);
        expect(
          requests.last.path,
          '/${entry.repository}/resolve/$revision/config.json',
        );
        expect(m.revision, revision);
        expect(ModelAssessment.assess(host, m).canChoose, true);
        expect(
          ModelAssessment.assess(host, m).estimatedBytes,
          ModelAssessment.assess(host, metadata()).estimatedBytes,
        );
      }
    },
  );

  test('malformed source text context fails privately and refresh removes stale declaration', () async {
    for (final invalid in [
      null,
      true,
      0,
      -1,
      1.5,
      'PRIVATE',
      2147483648,
      [],
      {},
    ]) {
      for (final nested in [false, true]) {
        var failContext = false;
        final s = service(
          modelConfig: {
            ...config(),
            if (nested)
              'text_config': {'max_position_embeddings': invalid}
            else
              'max_position_embeddings': invalid,
          },
        );
        addTearDown(s.close);
        try {
          await s.check(entry);
        } catch (e) {
          failContext = true;
          expect('$e', isNot(contains('PRIVATE')));
        }
        expect(failContext, true, reason: '$invalid nested=$nested');
      }
    }
    for (final invalid in [null, [], true, 'PRIVATE']) {
      final s = service(modelConfig: {...config(), 'text_config': invalid});
      addTearDown(s.close);
      await expectLater(s.check(entry), throwsA(isA<ModelCatalogFailure>()));
    }
    var invalid = false;
    final c = ModelCatalogController(
      probe: () async => host,
      service: ModelCatalogService(
        client: MockClient(
          (r) async => response(
            r.url.path.startsWith('/api/')
                ? api()
                : {...config(), 'max_position_embeddings': invalid ? 0 : 8192},
          ),
        ),
      ),
    );
    addTearDown(c.dispose);
    await c.initialize();
    await c.check(entry);
    expect(c.choose(entry)!.metadata.declaredContextTokens, 8192);
    invalid = true;
    await c.check(entry);
    expect(c.metadata(entry), null);
    expect(c.choose(entry), null);
    invalid = false;
    await c.check(entry);
    expect(c.metadata(entry)!.declaredContextTokens, 8192);
  });

  test('opening observes current model without public metadata checks and refresh clears stale identity', () async {
    var fail = false;
    final service = PreferredCatalogService({});
    final c = ModelCatalogController(
      service: service,
      probe: () async => const ModelHardware(
        appleSilicon: true,
        memoryBytes: 36 * gib,
        availableBytes: 0,
      ),
      inspectRunning: () async {
        if (fail) throw StateError('PRIVATE');
        return const RunningCatalogModel('Qwen3.8-27B-4bit');
      },
    );
    addTearDown(c.dispose);
    await c.initialize();
    expect(c.runningEntry?.name, 'Qwen3.8 27B · 4-bit');
    expect(c.preferredRunningEntry, c.runningEntry);
    expect(c.metadata(c.runningEntry!), isNull);
    expect(c.entries, isEmpty);
    fail = true;
    await c.initialize();
    expect(c.runningEntry, isNull);
    expect(c.preferredRunningEntry, isNull);
    expect(c.hardware.memoryBytes, 36 * gib);
  });
  test('disposed initial runtime observation cannot publish and duplicate initialization is excluded', () async {
    final gate = Completer<RunningCatalogModel?>();
    var calls = 0;
    final c = ModelCatalogController(
      probe: () async => host,
      inspectRunning: () {
        calls++;
        return gate.future;
      },
    );
    final pending = c.initialize();
    await Future<void>.delayed(Duration.zero);
    await c.initialize();
    expect(calls, 1);
    c.dispose();
    gate.complete(const RunningCatalogModel('Qwen3.8-27B-4bit'));
    await pending;
    expect(c.runningEntry, isNull);
  });
  testWidgets(
    'preferred current model is visible on open at narrow enlarged width and refresh can show older active model',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var model = 'Qwen3.8-27B-4bit';
      final c = ModelCatalogController(
        service: PreferredCatalogService({}),
        probe: () async => host,
        inspectRunning: () async => RunningCatalogModel(model),
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ModelCatalogScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Preferred model · Currently in use'));
      expect(
        find.text('Currently in use: Qwen3.8 27B · 4-bit'),
        findsOneWidget,
      );
      model = 'Qwen3.5-27B-4bit';
      await reveal(tester, find.text('Refresh current model'));
      await tester.tap(find.text('Refresh current model'));
      await tester.pumpAndSettle();
      expect(c.runningEntry?.name, 'Qwen3.5 27B · 4-bit');
      expect(c.preferredRunningEntry, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  for (final popping in [false, true]) {
    testWidgets(
      'Refresh current model ignores a ${popping ? 'closing' : 'covered'} catalog',
      (tester) async {
        final service = PreferredCatalogService({});
        var probes = 0, observations = 0;
        final c = ModelCatalogController(
          service: service,
          probe: () async {
            probes++;
            return host;
          },
          inspectRunning: () async => ++observations == 1
              ? const RunningCatalogModel('Qwen3.8-27B-4bit')
              : const RunningCatalogModel('Qwen3.5-27B-4bit'),
        );
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => ModelCatalogScreen(controller: c),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final known = c.runningEntry!;
        expect(known.name, 'Qwen3.8 27B · 4-bit');
        expect((probes, observations), (1, 1));
        final label = find.text('Refresh current model');
        final button = find.ancestor(
          of: label,
          matching: find.bySubtype<TextButton>(),
        );
        final stale = tester.widget<TextButton>(button).onPressed!;
        if (popping) {
          navigator.pop();
        } else {
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(builder: (_) => const Scaffold()),
            ),
          );
          await tester.pumpAndSettle();
        }
        expect(c.isDisposed, isFalse);
        stale();
        final retained = identical(c.runningEntry, known);
        await tester.pump();
        expect((retained, probes, observations), (true, 1, 1));
        expect(c.runningEntry, same(known));
        if (!popping) {
          navigator.pop();
          await tester.pumpAndSettle();
          await tester.tap(label);
          await tester.pumpAndSettle();
          expect((probes, observations), (2, 2));
          expect(c.runningEntry?.name, 'Qwen3.5 27B · 4-bit');
        }
        expect(service.calls, 0);
        await tester.pumpAndSettle();
      },
    );
  }

  test(
    'current runtime remains visible without giving any model memory credit',
    () async {
      final repos = ModelCatalogController.preferredRepositories;
      RunningCatalogModel? resident = const RunningCatalogModel(
        'Qwen3.5-27B-4bit',
      );
      final service = PreferredCatalogService({
        for (final repo in repos) repo: metadata(bytes: 16 * gib),
      });
      final c = ModelCatalogController(
        service: service,
        probe: () async => const ModelHardware(
          appleSilicon: true,
          memoryBytes: 36 * gib,
          availableBytes: 2 * gib,
        ),
        inspectRunning: () async => resident,
      );
      addTearDown(c.dispose);
      await c.initialize();
      await c.refreshPreferred();
      expect(c.entries, isEmpty);
      expect(c.runningEntry?.repository, repos[1]);
      expect(c.assessment(c.runningEntry!).fit, ModelFit.memoryPressure);
      expect(
        c
            .assessment(
              codingModelCatalog.firstWhere((e) => e.repository == repos[0]),
            )
            .fit,
        ModelFit.memoryPressure,
      );
      resident = const RunningCatalogModel('private-sentinel');
      await c.refreshPreferred();
      expect(c.entries, isEmpty);
      expect(c.runningEntry, isNull);
      resident = null;
      await c.refreshPreferred();
      expect(c.entries, isEmpty);
    },
  );

  test('resident cannot override incompatible metadata, total budget or failed recheck', () async {
    final repo = ModelCatalogController.preferredRepositories.first;
    for (final value in [
      metadata(bytes: 30 * gib),
      metadata(architecture: 'Other'),
      null,
    ]) {
      final c = ModelCatalogController(
        service: PreferredCatalogService({repo: value}),
        probe: () async => host,
        inspectRunning: () async =>
            const RunningCatalogModel('Qwen3.8-27B-4bit'),
      );
      await c.initialize();
      await c.refreshPreferred();
      expect(c.entries, isEmpty);
      c.dispose();
    }
  });

  test(
    'newer compatible candidate is checked with ordinary pinned metadata gates',
    () async {
      final newer = codingModelCatalog.firstWhere(
        (e) => e.repository.contains('3.8'),
      );
      final s = service(modelApi: api(repo: newer.repository));
      addTearDown(s.close);
      final checked = await s.check(newer);
      expect(checked.runtimeCompatible, isTrue);
      expect(checked.revision, revision);
      final c = ModelCatalogController(
        service: PreferredCatalogService({newer.repository: checked}),
        probe: () async => host,
      );
      addTearDown(c.dispose);
      await c.initialize();
      await c.refreshPreferred();
      expect(c.entries.single.repository, newer.repository);
    },
  );

  test('failed observation clears previous resident snapshot and later retry recovers', () async {
    var fail = false;
    final repo = ModelCatalogController.preferredRepositories.first;
    final c = ModelCatalogController(
      service: PreferredCatalogService({repo: metadata(bytes: 16 * gib)}),
      probe: () async => const ModelHardware(
        appleSilicon: true,
        memoryBytes: 36 * gib,
        availableBytes: 2 * gib,
      ),
      inspectRunning: () async {
        if (fail) throw StateError('private-sentinel');
        return const RunningCatalogModel('Qwen3.8-27B-4bit');
      },
    );
    addTearDown(c.dispose);
    await c.initialize();
    await c.refreshPreferred();
    expect(c.entries, isEmpty);
    expect(c.runningEntry, isNotNull);
    fail = true;
    await c.refreshPreferred();
    expect(c.entries, isEmpty);
    expect(c.hardware.detail, isNot(contains('sentinel')));
    expect(c.runningEntry, isNull);
    fail = false;
    await c.refreshPreferred();
    expect(c.entries, isEmpty);
    expect(c.runningEntry, isNotNull);
  });

  testWidgets('current runtime remains visible when no new load fits', (
    tester,
  ) async {
    final c = ModelCatalogController(
      service: PreferredCatalogService({}),
      probe: () async => const ModelHardware(
        appleSilicon: true,
        memoryBytes: 36 * gib,
        availableBytes: 0,
      ),
      inspectRunning: () async => const RunningCatalogModel('Qwen3.8-27B-4bit'),
    );
    await c.initialize();
    await c.refreshPreferred();
    await tester.pumpWidget(
      MaterialApp(home: ModelCatalogScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    expect(c.entries, isEmpty);
    expect(find.text('Currently in use: Qwen3.8 27B · 4-bit'), findsOneWidget);
    expect(
      find.textContaining(
        'does not verify the loaded revision or memory adequacy',
      ),
      findsOneWidget,
    );
  });

  test(
    'preferred batch excludes duplicate actions and stops after disposal',
    () async {
      final s = PendingPreferredService();
      final c = ModelCatalogController(service: s, probe: () async => host);
      await c.initialize();
      var notifications = 0;
      c.addListener(() => notifications++);
      final pending = c.refreshPreferred();
      await c.refreshPreferred();
      await c.check(entry);
      await c.discover();
      expect(s.calls, 1);
      expect(c.choose(entry), null);
      c.dispose();
      final count = notifications;
      s.gate.complete(metadata());
      await pending;
      expect(s.calls, 1);
      expect(c.entries, isEmpty);
      expect(notifications, count);
    },
  );

  testWidgets(
    'preferred checks explain memory and source failures then show a fallback',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repos = ModelCatalogController.preferredRepositories;
      final service = PreferredCatalogService({
        repos.first: metadata(bytes: 17 * gib),
        repos.last: null,
      });
      final c = ModelCatalogController(
        service: service,
        probe: () async => host,
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ModelCatalogScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      final check = find.text('Check preferred models');
      await reveal(tester, check);
      expect(service.calls, 0);
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(c.entries, isEmpty);
      final pressure = find.textContaining(
        'Qwen3.8 27B · 4-bit — Estimated total-memory fit',
      );
      final failure = find.textContaining(
        'Qwen3.5 27B · 4-bit — Source check failed',
      );
      await reveal(tester, pressure);
      expect(pressure, findsOneWidget);
      await reveal(tester, failure);
      expect(failure, findsOneWidget);
      expect(find.textContaining('Offline'), findsNothing);
      expect(find.text('Use in download form'), findsNothing);
      expect(service.calls, 2);

      service.values[repos.first] = metadata(bits: 8);
      service.values[repos.last] = metadata();
      await tester.scrollUntilVisible(
        check,
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(c.entries.single.repository, repos.last);
      final unsupported = find.textContaining(
        'Qwen3.8 27B · 4-bit — Unsupported',
      );
      await reveal(tester, unsupported);
      expect(unsupported, findsOneWidget);
      expect(pressure, findsNothing);
      expect(failure, findsNothing);
      await reveal(tester, find.byKey(ValueKey('choose-${repos.last}')));
      expect(find.byKey(ValueKey('choose-${repos.first}')), findsNothing);
      expect(service.calls, 4);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'preferred search distinguishes a hidden match from a failed check',
    (tester) async {
      final repos = ModelCatalogController.preferredRepositories;
      final service = PreferredCatalogService({
        for (final repo in repos) repo: metadata(),
      });
      final c = ModelCatalogController(
        service: service,
        probe: () async => host,
      );
      await tester.pumpWidget(
        MaterialApp(home: ModelCatalogScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await c.refreshPreferred();
      await tester.pumpAndSettle();
      await reveal(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), '3.5 27B');
      await tester.pumpAndSettle();
      expect(c.entries, isEmpty);
      expect(find.textContaining('Clear the search'), findsOneWidget);
      expect(find.textContaining('No preferred model'), findsNothing);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(c.entries.single.repository, repos.first);
      expect(find.textContaining('Clear the search'), findsNothing);
      expect(service.calls, 2);
    },
  );

  test(
    'preferred feedback separates unconfirmed layout from architecture',
    () async {
      final repos = ModelCatalogController.preferredRepositories;
      final service = PreferredCatalogService({
        repos.first: metadata(mlxFormat: false),
        repos.last: metadata(architecture: 'Other'),
      });
      final c = ModelCatalogController(
        service: service,
        probe: () async => host,
      );
      addTearDown(c.dispose);
      await c.initialize();
      expect(c.preferredCheckReasons, isEmpty);
      await c.refreshPreferred();
      expect(c.entries, isEmpty);
      expect(
        c.preferredCheckReasons.first,
        contains('MLX layout could not be confirmed'),
      );
      expect(
        c.preferredCheckReasons.last,
        contains('Unsupported architecture'),
      );
      c.showPreferredOnly(false);
      expect(c.preferredCheckReasons, isEmpty);
      expect(service.calls, 2);
    },
  );

  test(
    'editing during the busy notification prevents public dispatch',
    () async {
      final terms = <String>[];
      final c =
          ModelCatalogController(
              service: ModelCatalogService(
                client: MockClient((request) async {
                  terms.add(request.url.queryParameters['search']!);
                  return response([]);
                }),
              ),
            )
            ..showPreferredOnly(false)
            ..search('Coder');
      addTearDown(c.dispose);
      var edited = false;
      c.addListener(() {
        if (edited || !c.busy) return;
        edited = true;
        c.search('Private Draft');
      });
      await c.discover();
      expect(terms, isEmpty);
      expect(c.busy, isFalse);
      expect(c.searchError, isNull);
      c.search('  Qwen  ');
      await c.discover();
      expect(terms, ['qwen']);
      expect(c.searchError, contains('No matching'));
      c.search('Coder');
      expect(c.searchError, isNull);
    },
  );

  for (final changeMode in [false, true]) {
    for (final outcome in ['failure', 'empty', 'match']) {
      test(
        'retire public search $outcome after ${changeMode ? "switching mode" : "editing"}',
        () async {
          final gate = Completer<http.Response>();
          var calls = 0;
          final c =
              ModelCatalogController(
                  service: ModelCatalogService(
                    client: MockClient((request) async {
                      if (++calls == 1) return gate.future;
                      return response([
                        {'id': 'mlx-community/Coder-Fresh-4bit'},
                      ]);
                    }),
                  ),
                )
                ..showPreferredOnly(false)
                ..search('Coder');
          addTearDown(c.dispose);
          final pending = c.discover();
          await Future<void>.delayed(Duration.zero);
          expect(calls, 1);
          if (changeMode) {
            c.showPreferredOnly(true);
            c.showPreferredOnly(false);
          } else {
            c.search('Qwen');
            c.search('Coder');
          }
          expect(c.busy, isTrue);
          await c.discover();
          expect(calls, 1);
          gate.complete(switch (outcome) {
            'failure' => response({'private': 'error'}, 503),
            'empty' => response([]),
            _ => response([
              {'id': 'mlx-community/Coder-Stale-4bit'},
            ]),
          });
          await pending;
          expect(c.searchError, isNull);
          expect(c.entries.any((e) => e.name.contains('Stale')), isFalse);
          expect(c.busy, isFalse);
          await c.discover();
          expect(calls, 2);
          expect(c.entries.any((e) => e.name.contains('Fresh')), isTrue);
        },
      );
    }
  }

  for (final (preferred, change) in [
    (true, 'covered'),
    (false, 'covered'),
    (true, 'mode changed'),
    (false, 'mode changed'),
    (false, 'filtered out'),
    (false, 'filter restored'),
    (true, 'mode restored'),
  ]) {
    final label = preferred ? 'Check preferred models' : 'Check source';
    testWidgets('$label ignores a stale button when $change', (tester) async {
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repos = ModelCatalogController.preferredRepositories;
      final service = PreferredCatalogService({
        for (final repo in repos) repo: metadata(),
      });
      var probes = 0;
      final c = ModelCatalogController(
        service: service,
        probe: () async {
          probes++;
          return host;
        },
      );
      await tester.pumpWidget(
        MaterialApp(home: ModelCatalogScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(service.calls, 0);
      final selected = codingModelCatalog.firstWhere(
        (e) => e.repository == repos.first,
      );
      await c.check(selected);
      await tester.pumpAndSettle();
      expect(c.entries.single, same(selected));
      final known = c.metadata(selected)!;
      final action = find.widgetWithText(OutlinedButton, label);
      final stale = tester.widget<OutlinedButton>(action).onPressed!;
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      switch (change) {
        case 'covered':
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(builder: (_) => const Scaffold()),
            ),
          );
          await tester.pumpAndSettle();
        case 'mode changed':
          c.showPreferredOnly(false);
          expect(c.entries, contains(selected));
        case 'filtered out':
          c.search('no matches anywhere');
          expect(c.entries, isEmpty);
        case 'filter restored':
          c.search('no matches anywhere');
          c.search('');
        case 'mode restored':
          c.showPreferredOnly(false);
          c.showPreferredOnly(true);
      }
      service.values[repos.first] = metadata(pinnedRevision: 'b' * 40);
      stale();
      expect(c.metadata(selected), same(known));
      await tester.pumpAndSettle();
      expect(service.calls, 1);
      expect(probes, 1);
      expect(c.metadata(selected), same(known));

      if (change == 'covered') navigator.pop();
      c.showPreferredOnly(true);
      c.search('');
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(service.calls, preferred ? 3 : 2);
      expect(c.metadata(selected)?.revision, 'b' * 40);
    });
  }

  testWidgets('only an explicit current search submits the visible text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final terms = <String>[];
    final c = ModelCatalogController(
      probe: () async => host,
      service: ModelCatalogService(
        client: MockClient((request) async {
          terms.add(request.url.queryParameters['search']!);
          return response([]);
        }),
      ),
    )..showPreferredOnly(false);
    await tester.pumpWidget(
      MaterialApp(home: ModelCatalogScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    final action = find.ancestor(
      of: find.text('Search Hugging Face · MLX 4-bit'),
      matching: find.byWidgetPredicate((w) => w is OutlinedButton),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, 'Coder');
    await tester.pumpAndSettle();
    final stale = tester.widget<OutlinedButton>(action).onPressed!;
    await tester.enterText(field, 'Qwen');
    await tester.pumpAndSettle();
    stale();
    await tester.pumpAndSettle();
    expect(terms, isEmpty);
    final current = tester.widget<OutlinedButton>(action).onPressed!;
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    current();
    await tester.pumpAndSettle();
    expect(terms, isEmpty);
    navigator.pop();
    await tester.pumpAndSettle();
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(terms, ['qwen']);
    expect(c.searchError, isNotNull);
    c.showPreferredOnly(true);
    await tester.pumpAndSettle();
    expect(c.searchError, isNull);
    c.showPreferredOnly(false);
    await tester.pumpAndSettle();
    await reveal(tester, field);
    expect(tester.widget<TextField>(field).controller?.text, 'Qwen');
    expect(terms, ['qwen']);
  });

  test(
    'invalid public terms give local guidance and never leave the device',
    () async {
      var calls = 0;
      final c =
          ModelCatalogController(
              service: ModelCatalogService(
                client: MockClient((request) async {
                  calls++;
                  return response([], 503);
                }),
              ),
            )
            ..showPreferredOnly(false)
            ..search('private/path');
      addTearDown(c.dispose);
      await c.discover();
      expect(calls, 0);
      expect(c.searchError, contains('2–80'));
      expect(c.searchError, isNot(contains('private')));
      c.search('');
      expect(c.searchError, isNull);
      await c.discover();
      expect(calls, 1);
      expect(c.searchError, contains('Retry'));
      c.showPreferredOnly(true);
      expect(c.searchError, isNull);
      await c.discover();
      expect(calls, 1);
    },
  );

  test('preferred selects one model, falls back under pressure and removes stale failures', () async {
    final repositories = ModelCatalogController.preferredRepositories;
    final s = PreferredCatalogService({
      repositories[0]: metadata(bytes: 16 * gib),
      repositories[1]: metadata(),
    });
    final c = ModelCatalogController(service: s, probe: () async => host);
    addTearDown(c.dispose);
    await c.initialize();
    expect(c.entries, isEmpty);
    await c.refreshPreferred();
    expect(c.entries.single.repository, repositories[0]);
    c.search('3.5 27B');
    expect(c.entries, isEmpty);
    c.search('');
    s.values[repositories[0]] = metadata(bytes: 22 * gib);
    await c.refreshPreferred();
    expect(c.entries.single.repository, repositories[1]);
    s.values[repositories[1]] = null;
    await c.refreshPreferred();
    expect(c.entries, isEmpty);
    expect(c.error(entry), isNotNull);
  });
  test(
    'preferred excludes unsupported, oversized and unknown device results',
    () async {
      for (final hardware in [
        const ModelHardware(
          appleSilicon: false,
          memoryBytes: 64 * gib,
          availableBytes: 60 * gib,
        ),
        const ModelHardware(appleSilicon: true),
        const ModelHardware(
          appleSilicon: true,
          memoryBytes: 8 * gib,
          availableBytes: 6 * gib,
        ),
        const ModelHardware(appleSilicon: true, memoryBytes: 36 * gib),
      ]) {
        final s = PreferredCatalogService({
          for (final r in ModelCatalogController.preferredRepositories)
            r: metadata(),
        });
        final c = ModelCatalogController(
          service: s,
          probe: () async => hardware,
        );
        await c.initialize();
        await c.refreshPreferred();
        expect(c.entries, isEmpty);
        c.dispose();
      }
      final s = PreferredCatalogService({
        for (final r in ModelCatalogController.preferredRepositories)
          r: metadata(architecture: 'Qwen2ForCausalLM'),
      });
      final c = ModelCatalogController(service: s, probe: () async => host);
      addTearDown(c.dispose);
      await c.initialize();
      await c.refreshPreferred();
      expect(c.entries, isEmpty);
    },
  );

  test(
    'memory estimates include all weights, cache/runtime and OS allowance',
    () {
      final fit = ModelAssessment.assess(host, metadata());
      expect(fit.fit, ModelFit.estimatedFit);
      expect(fit.estimatedBytes, (5 * gib * 1.25).ceil() + 4 * gib);
      expect(
        ModelAssessment.assess(host, metadata(bytes: 30 * gib)).fit,
        ModelFit.exceedsMemory,
      );
      expect(
        ModelAssessment.assess(
          const ModelHardware(appleSilicon: true, memoryBytes: 8 * gib),
          metadata(),
        ).canChoose,
        false,
      );
      expect(
        ModelAssessment.assess(
          const ModelHardware(
            appleSilicon: true,
            memoryBytes: 36 * gib,
            availableBytes: 0,
          ),
          metadata(),
        ).fit,
        ModelFit.memoryPressure,
      );
    },
  );
  test('unknown hardware and unsupported architecture cannot be chosen', () {
    for (final h in [
      const ModelHardware(appleSilicon: false),
      const ModelHardware(appleSilicon: true),
    ]) {
      expect(ModelAssessment.assess(h, metadata()).canChoose, false);
    }
    expect(ModelAssessment.assess(host, null).canChoose, false);
    expect(
      ModelAssessment.assess(
        host,
        metadata(architecture: 'Qwen2ForCausalLM'),
      ).canChoose,
      false,
    );
    expect(ModelAssessment.assess(host, metadata(bits: 8)).canChoose, false);
  });
  test(
    'metadata requests contain no credentials and never fetch weights',
    () async {
      final seen = <http.Request>[];
      final s = ModelCatalogService(
        client: MockClient((r) async {
          seen.add(r);
          return response(r.url.path.startsWith('/api/') ? api() : config());
        }),
        now: () => now,
      );
      addTearDown(s.close);
      final m = await s.check(entry);
      expect(m.downloadBytes, 5 * gib + 380);
      expect(m.checkedAt, now);
      expect(m.revision, revision);
      expect(seen.length, 2);
      expect(
        seen.every(
          (r) =>
              r.method == 'GET' &&
              r.url.host == 'huggingface.co' &&
              !r.headers.keys.any((k) => k.toLowerCase() == 'authorization'),
        ),
        true,
      );
      expect(seen.last.url.path, contains('/resolve/$revision/config.json'));
      expect(seen.any((r) => r.url.path.endsWith('.safetensors')), false);
    },
  );
  test('pinned transfer estimate counts only downloadable artifacts', () async {
    final doc = api();
    final files = doc['siblings'] as List;
    files.add({'rfilename': 'LICENSE.bin', 'size': gib});
    files.add({'rfilename': '.cache/info.json', 'size': 73});
    final catalog = ModelCatalogController(
      service: service(modelApi: doc),
      probe: () async => host,
    );
    addTearDown(catalog.dispose);
    await catalog.initialize();
    await catalog.check(entry);
    expect(catalog.choose(entry)?.metadata.downloadBytes, 5 * gib + 380);

    const included = [
      'LICENSE',
      'LICENSE-MIT',
      'README.md',
      'nested/options.json',
      'notes.txt',
      'tokenizer.model',
      'templates/chat.jinja',
    ];
    for (final name in included) {
      files.add({'rfilename': name, 'size': 17});
    }
    for (final name in [
      'LICENSE.py',
      'LICENSE-extra.pt',
      'LICENSE/weights.pth',
      '.CaChe/info.txt',
      '.AsG-download.json',
      'templates/chat[1].jinja',
      'nested/*.json',
      'LICENSE?',
      '/notes.txt',
      'nested//options.json',
      'nested/./options.json',
      r'nested\options.json',
    ]) {
      files.add({'rfilename': name, 'size': 103});
    }
    doc['sha'] = 'b' * 40;
    await catalog.check(entry);
    final choice = catalog.choose(entry)!.metadata;
    expect(choice.revision, doc['sha']);
    expect(choice.downloadBytes, 5 * gib + 380 + 17 * included.length);
    expect(choice.weightBytes, 5 * gib);
  });
  for (final (original, alias) in [
    ('config.json', 'CONFIG.json'),
    ('model.safetensors', 'MODEL.safetensors'),
    ('PRIVATE/É.safetensors', 'private/É.safetensors'),
    ('PRIVATE/É.safetensors', 'PRIVATE/é.safetensors'),
    ('config.json', 'CONFIG.json/options.json'),
    ('tokenizer.json', 'tokenizer.json/deep/options.json'),
    ('parts/weights.safetensors', 'Parts/WEIGHTS.safetensors/chunk.json'),
    ('parts/weights.safetensors', 'parts/weights.safetensors/deep/chunk.json'),
  ]) {
    for (final aliasFirst in [false, true]) {
      test('catalog path conflict $alias first=$aliasFirst', () async {
        final doc = api();
        final files = doc['siblings'] as List;
        if (!files.any((file) => file['rfilename'] == original)) {
          files.add({'rfilename': original, 'size': 512});
        }
        files.add({'rfilename': 'model.safetensors.index.json', 'size': 120});
        final paths = <String>[];
        final catalog = ModelCatalogController(
          service: ModelCatalogService(
            client: MockClient((request) async {
              final path = request.url.path;
              paths.add(path);
              if (path.startsWith('/api/')) {
                return http.Response.bytes(utf8.encode(jsonEncode(doc)), 200);
              }
              if (path.endsWith('index.json')) {
                return response({
                  'weight_map': {'layer': 'model.safetensors'},
                });
              }
              return response(config());
            }),
          ),
          probe: () async => host,
        );
        addTearDown(catalog.dispose);
        await catalog.initialize();
        await catalog.check(entry);
        final previous = catalog.choiceAction(entry);
        expect(previous()?.metadata.revision, revision);

        final conflict = {'rfilename': alias, 'size': 512};
        files.insert(aliasFirst ? 0 : files.length, conflict);
        doc['sha'] = 'b' * 40;
        paths.clear();
        await catalog.check(entry);
        expect(paths, ['/api/models/${entry.repository}']);
        expect(
          catalog.error(entry),
          'Model files have conflicting names. Choose a different revision.',
        );
        expect(catalog.metadata(entry), isNull);
        expect(previous(), isNull);

        files.remove(conflict);
        files.add({'rfilename': 'CONFIG.JSON', 'size': 100});
        files.add({'rfilename': 'other/é.safetensors', 'size': 512});
        files.add({'rfilename': 'parts/other.safetensors', 'size': 512});
        files.add({'rfilename': 'config.json.old/options.json', 'size': 12});
        files.add({'rfilename': 'config.json/ignored.bin', 'size': 12});
        doc['sha'] = 'c' * 40;
        await catalog.check(entry);
        expect(catalog.error(entry), isNull);
        expect(catalog.choose(entry)?.metadata.revision, doc['sha']);
        expect(previous(), isNull);
      });
    }
  }
  for (final indexed in [true, false]) {
    test(
      'unsupported weight paths stop catalog checks (indexed: $indexed)',
      () async {
        final doc = api();
        final files = doc['siblings'] as List;
        final weight = {'rfilename': 'weights/part.safetensors', 'size': gib};
        files.add(weight);
        if (indexed) {
          files.add({'rfilename': 'model.safetensors.index.json', 'size': 120});
        }
        final paths = <String>[];
        final service = ModelCatalogService(
          client: MockClient((r) async {
            paths.add(r.url.path);
            if (r.url.path.startsWith('/api/')) return response(doc);
            if (r.url.path.endsWith('index.json')) {
              return response({
                'weight_map': {'tensor': weight['rfilename']},
              });
            }
            return response(config());
          }),
        );
        final catalog = ModelCatalogController(
          service: service,
          probe: () async => host,
        );
        addTearDown(catalog.dispose);
        await catalog.initialize();
        final listing = '/api/models/${entry.repository}';
        for (final name in [
          'weights/../part.safetensors',
          '/part.safetensors',
          'weights//part.safetensors',
          'weights/./part.safetensors',
          r'weights\part.safetensors',
          'weights/pa\x00rt.safetensors',
          'part*.safetensors',
          'part?.safetensors',
          'part[1].safetensors',
          '.Cache/part.safetensors',
          '.ASG-download.json/part.safetensors',
        ]) {
          paths.clear();
          weight['rfilename'] = name;
          await catalog.check(entry);
          expect(paths, [listing], reason: name);
          expect(
            catalog.error(entry),
            'Unsupported model weight path. Choose a complete checkpoint.',
          );
          expect(catalog.choose(entry), isNull);
        }

        paths.clear();
        weight['rfilename'] = 'weights/part.safetensors';
        await catalog.check(entry);
        final pinned = '/${entry.repository}/resolve/$revision';
        expect(paths, [
          listing,
          if (indexed) '$pinned/model.safetensors.index.json',
          '$pinned/config.json',
        ]);
        expect(catalog.choose(entry)?.metadata.revision, revision);
      },
    );
  }
  for (final (label, value) in [
    ('private path', 'PRIVATE/module.py'),
    ('empty name', ''),
    ('false', false),
  ]) {
    test(
      'custom model_file retires a choice until a valid retry ($label)',
      () async {
        final doc = api();
        final settings = config();
        final catalog = ModelCatalogController(
          service: service(modelApi: doc, modelConfig: settings),
          probe: () async => host,
        );
        addTearDown(catalog.dispose);
        await catalog.initialize();
        await catalog.check(entry);
        final previous = catalog.choiceAction(entry);
        expect(previous()?.metadata.revision, revision);

        doc['sha'] = 'b' * 40;
        settings['model_file'] = value;
        await catalog.check(entry);
        expect(catalog.metadata(entry), isNull);
        expect(catalog.choose(entry), isNull);
        expect(previous(), isNull);
        expect(
          catalog.error(entry),
          'Managed MLX cannot run custom model code. Choose a checkpoint without a custom model file.',
        );

        final repaired = 'c' * 40;
        doc['sha'] = repaired;
        settings['model_file'] = null;
        await catalog.check(entry);
        expect(catalog.error(entry), isNull);
        expect(catalog.choiceAction(entry)()?.metadata.revision, repaired);
        expect(previous(), isNull);
      },
    );
  }

  test('incomplete tokenizer retires a choice until a pinned retry', () async {
    final doc = api();
    final files = doc['siblings'] as List;
    final tokenizer = files.firstWhere(
      (file) => file['rfilename'] == 'tokenizer_config.json',
    ) as Map;
    final paths = <String>[];
    final catalog = ModelCatalogController(
      service: ModelCatalogService(
        client: MockClient((request) async {
          paths.add(request.url.path);
          return response(
            request.url.path.startsWith('/api/') ? doc : config(),
          );
        }),
      ),
      probe: () async => host,
    );
    addTearDown(catalog.dispose);
    await catalog.initialize();
    await catalog.check(entry);
    expect(catalog.choose(entry)?.metadata.revision, revision);

    paths.clear();
    tokenizer['rfilename'] = 'nested/tokenizer_config.json';
    await catalog.check(entry);
    final listing = '/api/models/${entry.repository}';
    expect(catalog.choose(entry), isNull);
    expect(catalog.metadata(entry), isNull);
    expect(paths, [listing]);
    expect(
      catalog.error(entry),
      'Required tokenizer files are missing. Choose a complete checkpoint.',
    );

    paths.clear();
    final repaired = 'b' * 40;
    doc['sha'] = repaired;
    tokenizer['rfilename'] = 'tokenizer_config.json';
    await catalog.check(entry);
    expect(paths, [
      listing,
      '/${entry.repository}/resolve/$repaired/config.json',
    ]);
    expect(catalog.error(entry), isNull);
    expect(catalog.choose(entry)?.metadata.revision, repaired);
  });
  const blankName =
      'Weight index contains a blank tensor name. Choose a complete checkpoint.';
  for (final (label, name, shard, guidance) in [
    ('empty name', '', 'model.safetensors', blankName),
    ('whitespace name', ' \t ', 'model.safetensors', blankName),
    for (final separator in [
      '\u001c',
      '\u001d',
      '\u001e',
      '\u001f',
      '\u0085',
      '\ufeff',
      '\u3000\u001c\u0085\ufeff',
    ])
      (
        'separator-only ${separator.codeUnits}',
        separator,
        'model.safetensors',
        blankName,
      ),
    (
      'missing shard',
      'key',
      'private.safetensors',
      'Weight index references missing or invalid shards.',
    ),
  ]) {
    test(
      'invalid weight index retires the old choice until corrected: $label',
      () async {
        final doc = api();
        (doc['siblings'] as List).add({
          'rfilename': 'model.safetensors.index.json',
          'size': 120,
        });
        final paths = <String>[];
        final pinned = '/${entry.repository}/resolve/$revision';
        final indexReads = [
          '/api/models/${entry.repository}',
          '$pinned/model.safetensors.index.json',
        ];
        var invalid = false;
        final service = ModelCatalogService(
          client: MockClient((r) async {
            paths.add(r.url.path);
            if (r.url.path.startsWith('/api/')) return response(doc);
            if (r.url.path.endsWith('index.json')) {
              final index = {
                'weight_map': {
                  'private.tensor': 'model.safetensors',
                  if (invalid)
                    name: shard
                  else ...{
                    ' private.tensor ': 'model.safetensors',
                    'private\ufeff.tensor': 'model.safetensors',
                  },
                },
              };
              return http.Response.bytes(utf8.encode(jsonEncode(index)), 200);
            }
            return response(config());
          }),
        );
        final catalog = ModelCatalogController(
          service: service,
          probe: () async => host,
        );
        addTearDown(catalog.dispose);
        await catalog.initialize();
        await catalog.check(entry);
        expect(catalog.choose(entry), isNotNull);

        invalid = true;
        paths.clear();
        await catalog.check(entry);
        expect(catalog.metadata(entry), isNull);
        expect(catalog.choose(entry), isNull);
        expect(paths, indexReads);
        expect(catalog.error(entry), guidance);

        invalid = false;
        paths.clear();
        await catalog.check(entry);
        expect(catalog.error(entry), isNull);
        expect(catalog.choose(entry), isNotNull);
        expect(paths, [...indexReads, '$pinned/config.json']);
      },
    );
  }
  test(
    'missing indexed shard is rejected; complete index is pinned and accepted',
    () async {
      for (final shard in ['missing.safetensors', 'model.safetensors']) {
        final doc = api();
        (doc['siblings'] as List).add({
          'rfilename': 'model.safetensors.index.json',
          'size': 20,
        });
        final s = ModelCatalogService(
          client: MockClient(
            (r) async => response(
              r.url.path.startsWith('/api/')
                  ? doc
                  : r.url.path.endsWith('index.json')
                  ? {
                      'weight_map': {'weight': shard},
                    }
                  : config(),
            ),
          ),
        );
        addTearDown(s.close);
        if (shard.startsWith('missing')) {
          await expectLater(
            s.check(entry),
            throwsA(isA<ModelCatalogFailure>()),
          );
        } else {
          expect((await s.check(entry)).runtimeCompatible, true);
        }
      }
    },
  );
  for (final bad in [
    'docs',
    'missing-tokenizer',
    'size',
    'repo',
    'revision',
    'license',
    'duplicate',
    'ignored-size',
    'ignored-traversal',
    'traversal',
    'no-index',
  ]) {
    test('reject malformed/incomplete repository: $bad', () async {
      final doc = api();
      final files = doc['siblings'] as List;
      switch (bad) {
        case 'docs':
          files.clear();
          files.add({'rfilename': 'README.md', 'size': 1});
        case 'missing-tokenizer':
          files.removeAt(1);
        case 'size':
          files[2]['size'] = -1;
        case 'repo':
          doc['id'] = 'PRIVATE_WRONG';
        case 'revision':
          doc['sha'] = 'not-a-revision';
        case 'license':
          doc['cardData'] = {'license': '/PRIVATE/path'};
        case 'duplicate':
          files.add(files[2]);
        case 'ignored-size':
          files.add({'rfilename': 'LICENSE.bin', 'size': -1});
        case 'ignored-traversal':
          files.add({'rfilename': 'LICENSE/../weights.pt', 'size': 1});
        case 'traversal':
          files[2]['rfilename'] = '../model.safetensors';
        case 'no-index':
          files[2]['rfilename'] = 'shard.safetensors';
      }
      final s = service(modelApi: doc);
      addTearDown(s.close);
      await expectLater(s.check(entry), throwsA(isA<ModelCatalogFailure>()));
    });
  }
  test(
    'unknown registered-source impersonation is rejected before IO',
    () async {
      var calls = 0;
      final s = ModelCatalogService(
        client: MockClient((r) async {
          calls++;
          return response(api());
        }),
      );
      addTearDown(s.close);
      await expectLater(
        s.check(
          const ModelCatalogEntry(
            repository: 'other/PRIVATE',
            name: 'x',
            description: 'x',
            github: '',
          ),
        ),
        throwsA(isA<ModelCatalogFailure>()),
      );
      expect(calls, 0);
    },
  );
  test(
    'oversized and non-JSON metadata fail without raw error leakage',
    () async {
      for (final body in ['x' * (2 * 1024 * 1024 + 1), 'PRIVATE_NOT_JSON']) {
        final s = ModelCatalogService(
          client: MockClient((r) async => http.Response(body, 200)),
        );
        addTearDown(s.close);
        try {
          await s.check(entry);
          fail('Expected rejection');
        } catch (e) {
          expect('$e', isNot(contains('PRIVATE')));
        }
      }
    },
  );
  test(
    'search is explicit, bounded, public and only adds MLX 4-bit candidates',
    () async {
      var calls = 0;
      final s = ModelCatalogService(
        client: MockClient((r) async {
          calls++;
          if (r.url.path == '/api/models') {
            expect(r.url.queryParameters['limit'], '40');
            expect(r.url.queryParameters['author'], 'mlx-community');
            return response([
              {'id': 'mlx-community/Example-Coder-4bit'},
              {'id': 'mlx-community/Example-Coder-8bit'},
            ]);
          }
          return response(
            r.url.path.startsWith('/api/')
                ? api(repo: 'mlx-community/Example-Coder-4bit')
                : config(),
          );
        }),
      );
      addTearDown(s.close);
      expect(calls, 0);
      final found = await s.search('Coder');
      expect(found.length, 1);
      expect((await s.check(found.single)).runtimeCompatible, true);
      await expectLater(
        s.search('https://private/secret'),
        throwsA(isA<ModelCatalogFailure>()),
      );
    },
  );
  test('check retry binds fresh revision and license; failed refresh removes selectable stale metadata', () async {
    var version = 0;
    final s = ModelCatalogService(
      client: MockClient((r) async {
        if (version == 2) throw Exception('PRIVATE_TOKEN');
        final doc = api(sha: version == 0 ? revision : 'b' * 40);
        doc['cardData'] = {'license': version == 0 ? 'apache-2.0' : 'mit'};
        return response(r.url.path.startsWith('/api/') ? doc : config());
      }),
    );
    final c = ModelCatalogController(service: s, probe: () async => host);
    addTearDown(c.dispose);
    await c.initialize();
    await c.check(entry);
    expect(c.choose(entry)?.metadata.revision, revision);
    version = 1;
    await c.check(entry);
    expect(c.choose(entry)?.metadata.revision, 'b' * 40);
    expect(c.metadata(entry)?.license, 'mit');
    version = 2;
    await c.check(entry);
    expect(c.choose(entry), null);
    expect(c.error(entry), isNot(contains('PRIVATE')));
    version = 0;
    await c.check(entry);
    expect(c.choose(entry), isNotNull);
  });
  test(
    'catalog explains incomplete artifacts and restores selection on retry',
    () async {
      var attempt = 0;
      final service = ModelCatalogService(
        client: MockClient((request) async {
          if (attempt == 2) {
            throw const ModelCatalogFailure('PRIVATE_SENTINEL');
          }
          final doc = api();
          if (attempt == 1) {
            (doc['siblings'] as List)[2]['size'] = 0;
          }
          return response(
            request.url.path.startsWith('/api/') ? doc : config(),
          );
        }),
      );
      final catalog = ModelCatalogController(
        service: service,
        probe: () async => host,
      );
      addTearDown(catalog.dispose);
      await catalog.initialize();
      await catalog.check(entry);
      expect(catalog.choose(entry), isNotNull);

      attempt = 1;
      await catalog.check(entry);
      expect(catalog.error(entry), contains('Choose a complete checkpoint.'));
      expect(catalog.metadata(entry), isNull);
      expect(catalog.choose(entry), isNull);

      attempt = 2;
      await catalog.check(entry);
      expect(catalog.error(entry), contains('Retry when online.'));
      expect(catalog.error(entry), isNot(contains('PRIVATE_SENTINEL')));
      expect(catalog.choose(entry), isNull);

      attempt = 3;
      await catalog.check(entry);
      expect(catalog.error(entry), isNull);
      expect(catalog.choose(entry), isNotNull);
    },
  );
  test('busy exclusion and disposal prevent late result updates', () async {
    final gate = Completer<http.Response>();
    var calls = 0;
    final s = ModelCatalogService(
      client: MockClient((r) {
        calls++;
        return gate.future;
      }),
    );
    final c = ModelCatalogController(service: s, probe: () async => host);
    await c.initialize();
    var notifications = 0;
    c.addListener(() => notifications++);
    final pending = c.check(entry);
    await c.check(codingModelCatalog[1]);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    expect(c.choose(entry), null);
    c.dispose();
    final count = notifications;
    gate.complete(response(api()));
    await pending;
    expect(notifications, count);
    expect(c.metadata(entry), null);
  });
  test('discovery failure retries without losing existing candidates; unsupported filter is explicit', () async {
    var failSearch = true;
    final s = ModelCatalogService(
      client: MockClient((r) async {
        if (r.url.path == '/api/models') {
          if (failSearch) return response({}, 503);
          return response([
            {'id': 'mlx-community/Extra-Coder-4bit'},
          ]);
        }
        return response(
          r.url.path.startsWith('/api/')
              ? api()
              : config(architecture: 'Qwen2ForCausalLM'),
        );
      }),
    );
    final c = ModelCatalogController(service: s, probe: () async => host);
    addTearDown(c.dispose);
    await c.initialize();
    c.showPreferredOnly(false);
    c.search('Coder');
    await c.discover();
    expect(c.searchError, isNotNull);
    expect(c.entries, isNotEmpty);
    failSearch = false;
    await c.discover();
    expect(c.searchError, null);
    expect(
      c.entries.any((e) => e.repository == 'mlx-community/Extra-Coder-4bit'),
      true,
    );
    c.search('3.5 27B');
    await c.check(entry);
    expect(c.entries, isEmpty);
    c.showCompatibleOnly(false);
    expect(c.entries, contains(entry));
    expect(c.choose(entry), null);
  });
  test(
    'hardware probe errors remain unknown and cannot enable selection',
    () async {
      final c = ModelCatalogController(
        service: service(),
        probe: () async => throw StateError('PRIVATE_HOST'),
      );
      addTearDown(c.dispose);
      await c.initialize();
      await c.check(entry);
      expect(c.hardware.memoryBytes, null);
      expect(c.choose(entry), null);
      expect(c.hardware.detail, isNot(contains('PRIVATE')));
    },
  );
  test('conflicting quantization declarations prevent MLX selection', () async {
    for (final alternate in <Object>[
      {'bits': 8},
      {'bits': 4, 'group_size': 32},
      {'bits': 4, 'quant_method': 'awq'},
      {'bits': 4, 'mode': 'mxfp4'},
      {'bits': '4'},
      {'group_size': 64.5},
      'unrecognized',
    ]) {
      final source = service(
        modelConfig: {...config(), 'quantization_config': alternate},
      );
      addTearDown(source.close);
      final checked = await source.check(entry);
      expect(checked.mlxFormat, isFalse, reason: alternate.toString());
      expect(ModelAssessment.assess(host, checked).canChoose, isFalse);
    }
  });

  for (final key in ['quantization', 'quantization_config']) {
    test('conflicting text_config.$key blocks MLX selection', () async {
      for (final alternate in <Object>[
        {'bits': 8, 'quant_method': 'gptq'},
        {'bits': 8},
        {'group_size': 32},
        {'mode': 'mxfp4'},
        {'quant_method': 'awq'},
        {'bits': '4'},
        {'group_size': 64.5},
        'unrecognized',
      ]) {
        final source = service(
          modelConfig: {
            ...config(),
            'quantization_config': {'bits': 4},
            'text_config': {
              'quantization': key == 'quantization'
                  ? alternate
                  : {'group_size': 64},
              'quantization_config': key == 'quantization_config'
                  ? alternate
                  : {'quant_method': 'mlx'},
            },
          },
        );
        addTearDown(source.close);
        final checked = await source.check(entry);
        expect(
          ModelAssessment.assess(host, checked).canChoose,
          isFalse,
          reason: alternate.toString(),
        );
        expect(checked.mlxFormat, isFalse);
      }
    });
  }

  test('text_config mirrors can confirm but cannot establish MLX', () async {
    for (final hasPrimary in [true, false]) {
      final source = service(
        modelConfig: {
          ...config(),
          if (!hasPrimary) 'quantization': null,
          'quantization_config': {'bits': 4},
          'text_config': {
            'max_position_embeddings': 8192,
            'quantization': {'bits': 4, 'group_size': 64},
            'quantization_config': {'quant_method': 'mlx'},
          },
        },
      );
      addTearDown(source.close);
      final checked = await source.check(entry);
      expect(checked.declaredContextTokens, 8192);
      expect(checked.mlxFormat, hasPrimary);
      expect(ModelAssessment.assess(host, checked).canChoose, hasPrimary);
    }
  });

  test('consistent MLX declarations retain an eligible choice', () async {
    for (final alternate in [
      null,
      {'bits': 4, 'group_size': 64, 'mode': 'affine'},
      {'quant_method': 'mlx'},
    ]) {
      final source = service(
        modelConfig: {
          ...config(),
          'quantization_config': alternate,
          'text_config': {
            'quantization': alternate,
            'quantization_config': alternate,
          },
        },
      );
      addTearDown(source.close);
      final checked = await source.check(entry);
      expect(checked.runtimeCompatible, isTrue);
      expect(ModelAssessment.assess(host, checked).canChoose, isTrue);
    }
  });

  test(
    'AWQ/GPTQ and unknown quantization layout never enable MLX selection',
    () async {
      for (final layout in [
        {
          'quantization_config': {
            'bits': 4,
            'group_size': 64,
            'quant_method': 'awq',
          },
        },
        {
          'quantization': {'bits': 4, 'group_size': 0},
        },
        {
          'quantization': {'bits': 4, 'group_size': 64.5},
        },
        {
          'quantization': {'bits': 4, 'group_size': 64, 'quant_method': 'gptq'},
        },
      ]) {
        final cfg = <String, Object?>{
          'architectures': ['Qwen3_5ForConditionalGeneration'],
          ...layout,
        };
        final s = service(modelConfig: cfg);
        addTearDown(s.close);
        final m = await s.check(entry);
        expect(m.mlxFormat, false);
        expect(ModelAssessment.assess(host, m).canChoose, false);
      }
    },
  );
  for (final shard in ['part.safetensors', 'nested/model.safetensors']) {
    test('MLX needs a top-level weight even with indexed $shard', () async {
      final doc = api();
      final files = doc['siblings'] as List;
      files[2]['rfilename'] = shard;
      files.add({'rfilename': 'model.safetensors.index.json', 'size': 120});
      files.add({'rfilename': 'model.safetensors.tmp', 'size': 512});
      final visible = {'rfilename': 'model-01.safetensors', 'size': 512};
      files.add(visible);
      final catalog = ModelCatalogController(
        service: ModelCatalogService(
          client: MockClient((request) async {
            final path = request.url.path;
            if (path.startsWith('/api/')) return response(doc);
            if (path.endsWith('index.json')) {
              return response({
                'weight_map': {'tensor': shard},
              });
            }
            return response(config());
          }),
        ),
        probe: () async => host,
      );
      addTearDown(catalog.dispose);
      await catalog.initialize();
      await catalog.check(entry);
      final previous = catalog.choiceAction(entry);
      expect(previous()?.metadata.revision, revision);

      files.remove(visible);
      doc['sha'] = 'b' * 40;
      await catalog.check(entry);
      expect(catalog.metadata(entry), isNull);
      expect(catalog.choose(entry), isNull);
      expect(previous(), isNull);
      expect(catalog.error(entry), ModelCatalogFailure.unsupportedWeightPath);

      files.add(visible);
      doc['sha'] = 'c' * 40;
      await catalog.check(entry);
      expect(catalog.error(entry), isNull);
      expect(catalog.choose(entry)?.metadata.revision, doc['sha']);
      expect(previous(), isNull);
    });
  }
  for (final indexed in [false, true]) {
    test('extra top-level MLX weight size (indexed: $indexed)', () async {
      final doc = api();
      final files = doc['siblings'] as List;
      final extra = {'rfilename': 'model-old.safetensors', 'size': 511};
      files.add(extra);
      files.add({'rfilename': 'other.safetensors', 'size': 1});
      files.add({'rfilename': 'models/model-backup.safetensors', 'size': 1});
      if (indexed) {
        files[2]['rfilename'] = 'model-01.safetensors';
        files.add({'rfilename': 'model.safetensors.index.json', 'size': 20});
      }
      final paths = <String>[];
      final source = ModelCatalogService(
        client: MockClient((request) async {
          final path = request.url.path;
          paths.add(path);
          if (path.startsWith('/api/')) return response(doc);
          if (path.endsWith('index.json')) {
            return response({
              'weight_map': {'a': 'model-01.safetensors'},
            });
          }
          return response(config());
        }),
      );
      addTearDown(source.close);
      await expectLater(
        source.check(entry),
        throwsA(
          isA<ModelCatalogFailure>().having(
            (error) => error.message,
            'message',
            ModelCatalogFailure.undersizedWeights,
          ),
        ),
      );
      expect(paths, ['/api/models/${entry.repository}']);

      paths.clear();
      extra['size'] = 512;
      final checked = await source.check(entry);
      expect(checked.runtimeCompatible, isTrue);
      expect(checked.weightBytes, 5 * gib + 514);
      final prefix = '/${entry.repository}/resolve/$revision';
      expect(paths, [
        '/api/models/${entry.repository}',
        if (indexed) '$prefix/model.safetensors.index.json',
        '$prefix/config.json',
      ]);
    });

    test('required weight size boundary (indexed: $indexed)', () async {
      final doc = api();
      final files = doc['siblings'] as List;
      final name = indexed ? 'part.safetensors' : 'model.safetensors';
      files[2]['rfilename'] = name;
      files[2]['size'] = 511;
      files.add({'rfilename': 'model-other.safetensors', 'size': gib});
      if (indexed) {
        files.add({'rfilename': 'model.safetensors.index.json', 'size': 20});
      }
      final s = ModelCatalogService(
        client: MockClient(
          (r) async => response(
            r.url.path.startsWith('/api/')
                ? doc
                : r.url.path.endsWith('index.json')
                ? {
                    'weight_map': {'weight': name},
                  }
                : config(),
          ),
        ),
      );
      addTearDown(s.close);
      await expectLater(
        s.check(entry),
        throwsA(
          isA<ModelCatalogFailure>().having(
            (failure) => failure.message,
            'message',
            ModelCatalogFailure.undersizedWeights,
          ),
        ),
      );
      files[2]['size'] = 512;
      expect((await s.check(entry)).runtimeCompatible, isTrue);
    });
    test(
      'zero-byte required weights cannot hide behind unrelated weights (indexed: $indexed)',
      () async {
        final doc = api();
        final files = doc['siblings'] as List;
        files[2]['size'] = 0;
        files.add({'rfilename': 'unrelated.safetensors', 'size': gib});
        if (indexed) {
          files.add({'rfilename': 'model.safetensors.index.json', 'size': 20});
        }
        final s = ModelCatalogService(
          client: MockClient(
            (r) async => response(
              r.url.path.startsWith('/api/')
                  ? doc
                  : r.url.path.endsWith('index.json')
                  ? {
                      'weight_map': {'weight': 'model.safetensors'},
                    }
                  : config(),
            ),
          ),
        );
        addTearDown(s.close);
        await expectLater(s.check(entry), throwsA(isA<ModelCatalogFailure>()));
      },
    );
  }
  for (final name in [
    'config.json',
    'tokenizer.json',
    'tokenizer_config.json',
    'model.safetensors.index.json',
  ]) {
    test('zero-byte required metadata is rejected: $name', () async {
      final doc = api();
      final files = doc['siblings'] as List;
      if (!files.any((file) => file['rfilename'] == name)) {
        files.add({'rfilename': name, 'size': 0});
      } else {
        (files.firstWhere((f) => f['rfilename'] == name) as Map)['size'] = 0;
      }
      final s = service(modelApi: doc);
      addTearDown(s.close);
      await expectLater(s.check(entry), throwsA(isA<ModelCatalogFailure>()));
    });
  }
  testWidgets('catalog is readable at narrow width and doubled text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = ModelCatalogController(
      service: WidgetCatalogService(),
      probe: () async => host,
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ModelCatalogScreen(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Preferred models only'));
    await tester.tap(find.text('Preferred models only'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a coding model'), findsOneWidget);
    expect(tester.takeException(), null);
    await reveal(tester, find.byType(TextField));
    await tester.enterText(find.byType(TextField), '3.5 27B');
    await tester.pump();
    await reveal(tester, find.byKey(ValueKey('check-${entry.repository}')));
    await tester.tap(find.byKey(ValueKey('check-${entry.repository}')));
    await tester.pumpAndSettle();
    expect(
      c.metadata(entry),
      isNotNull,
      reason: 'busy=${c.busy}; error=${c.error(entry)}',
    );
    final contextText = find.textContaining(
      'Source-declared text context: 32768 tokens',
    );
    await reveal(tester, contextText);
    expect(contextText, findsOneWidget);
    expect(
      find.textContaining(
        'usable capacity and loaded revision remain unverified',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), null);
    await tester.pumpWidget(const SizedBox());
  });
  for (final closing in [true, false]) {
    testWidgets('queued catalog browse ignores closing=$closing setup route', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final runtimeHost = FakeRuntimeHost();
      final store = RuntimeSetupStore.fromPreferences(preferences);
      final runtime = RuntimeSetupController(
        store: store,
        modelStore: ModelSettingsStore.fromPreferences(preferences),
        host: runtimeHost,
        connection: RuntimeConnection(
          client: MockClient((r) async => http.Response('{}', 503)),
        ),
      );

      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => RuntimeSetupScreen(
              controller: runtime,
              createCatalog: () => ModelCatalogController(
                service: WidgetCatalogService(),
                probe: () async => host,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.widgetWithText(
        OutlinedButton,
        'Browse coding models for this computer',
      );
      final queued = tester.widget<OutlinedButton>(button).onPressed!;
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
      queued();
      await tester.pumpAndSettle();
      expect(find.byType(ModelCatalogScreen), findsNothing);
      if (!closing) {
        navigator.pop();
        await tester.pumpAndSettle();
        tester.widget<OutlinedButton>(button).onPressed!();
        await tester.pumpAndSettle();
        expect(find.byType(ModelCatalogScreen), findsOneWidget);
      }
    });
  }
  testWidgets(
    'picker selection fills pinned form without download, runtime switch or persistence',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final runtimeHost = FakeRuntimeHost();
      final store = RuntimeSetupStore.fromPreferences(preferences);
      final runtime = RuntimeSetupController(
        store: store,
        modelStore: ModelSettingsStore.fromPreferences(preferences),
        host: runtimeHost,
        connection: RuntimeConnection(
          client: MockClient((r) async => http.Response('{}', 503)),
        ),
      );
      final catalog = WidgetCatalogService();
      final c = ModelCatalogController(
        service: catalog,
        probe: () async => host,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimeSetupScreen(controller: runtime, createCatalog: () => c),
        ),
      );
      await tester.pump();
      final browse = find.text('Browse coding models for this computer');
      await tester.ensureVisible(browse);
      await tester.tap(browse);
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Check preferred models'));
      await tester.tap(find.text('Check preferred models'));
      await tester.pumpAndSettle();
      final preferred = c.entries.single;
      expect(
        preferred.repository,
        ModelCatalogController.preferredRepositories.first,
      );
      expect(
        c.metadata(preferred),
        isNotNull,
        reason: 'busy=${c.busy}; error=${c.error(preferred)}',
      );
      final choose = find.byKey(ValueKey('choose-${preferred.repository}'));
      await reveal(tester, choose);
      final stale = tester.widget<FilledButton>(choose).onPressed!;
      final refreshed = 'b' * 40;
      catalog.pinnedRevision = refreshed;
      await c.check(preferred);
      expect(c.metadata(preferred)?.revision, refreshed);
      stale();
      await tester.pumpAndSettle();
      expect(choose, findsOneWidget);
      await reveal(tester, choose);
      final known = c.metadata(preferred)!;
      for (final (filter, restore) in [
        (true, false),
        (false, false),
        (true, true),
        (false, true),
      ]) {
        final previous = tester.widget<FilledButton>(choose).onPressed!;
        if (filter) {
          c.search('no matches anywhere');
          expect(c.entries, isEmpty);
          if (restore) c.search('');
        } else {
          c.showPreferredOnly(false);
          expect(c.entries, contains(preferred));
          if (restore) c.showPreferredOnly(true);
        }
        expect(c.metadata(preferred), same(known));
        previous();
        await tester.pumpAndSettle();
        expect(
          find.byType(ModelCatalogScreen),
          findsOneWidget,
          reason: 'filter=$filter, restore=$restore',
        );
        c.search('');
        c.showPreferredOnly(true);
        await tester.pumpAndSettle();
        await reveal(tester, choose);
      }
      final current = tester.widget<FilledButton>(choose).onPressed!;
      await tester.tap(choose);
      // A queued second press must not dismiss Runtime Setup.
      current();
      await tester.pumpAndSettle();
      for (final label in ['Model repository', 'Revision / branch']) {
        final input = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        );
        await reveal(tester, input);
        expect(
          tester.widget<TextField>(input).controller?.text,
          label == 'Model repository' ? preferred.repository : refreshed,
        );
      }
      expect(runtimeHost.downloads, 0);
      expect(runtimeHost.ownsProcess, false);
      expect(store.load().repository, '');
      await tester.pumpWidget(const SizedBox());
    },
  );
}
