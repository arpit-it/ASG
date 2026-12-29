// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';
import 'package:asg/views/model_settings.dart';
import 'package:asg/models/model_format_probe.dart';

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<({String expected, http.Response reply})> probeLimitCases() {
  const refusal = {'code': 'request_token_limit', 'error': 'PRIVATE_DETAIL'};
  final contextError = jsonEncode({...refusal, 'reason': 'context_budget'});
  return [
    (
      expected: 'input token limit',
      reply: http.Response(
        jsonEncode({...refusal, 'reason': 'input_ceiling'}),
        400,
      ),
    ),
    (
      expected: 'context limit',
      reply: http.Response(
        'event: error\ndata: $contextError\n\n',
        200,
        headers: {'content-type': 'text/event-stream'},
      ),
    ),
    (
      expected: 'truncated',
      reply: http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '{"asg_probe":"ok"}'},
              'finish_reason': 'length',
            },
          ],
        }),
        200,
      ),
    ),
  ];
}

class Probe implements ModelProvider {
  final output = StreamController<String>();
  bool cancelled = false;
  String? prompt;
  @override
  Stream<String> generate(String prompt) {
    this.prompt = prompt;
    return output.stream;
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}

class RecoveryRecords implements ModelSettingsRecoveryStorage {
  final values = <String, String>{};
  @override
  String? rawModelSettingsForRecovery() => values[ModelSettingsStore.activeKey];
  bool fail = false;
  void Function()? beforeCommit;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    beforeCommit?.call();
    authorize();
    if (fail || expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Commit refused');
    }
    values.addAll(updates);
  }
}

void main() {
  late ModelSettingsStore store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = ModelSettingsStore.fromPreferences(
      await SharedPreferences.getInstance(),
    );
  });

  test(
    'legacy storage cannot replace unreadable settings without atomic backup',
    () async {
      SharedPreferences.setMockInitialValues({
        ModelSettingsStore.activeKey: 'broken',
      });
      final prefs = await SharedPreferences.getInstance();
      final c = ModelSettingsController(
        ModelSettingsStore.fromPreferences(prefs),
      );
      c.initial;
      expect(c.canRecoverSettings, isFalse);
      expect(c.prepareSettingsRecovery(), isNull);
      expect(await c.recoverSettings('broken'), isFalse);
      expect(prefs.getString(ModelSettingsStore.activeKey), 'broken');
      c.dispose();
    },
  );
  test('explicit recovery retains raw bytes with defaults in one conditional commit', () async {
    final records = RecoveryRecords()
      ..values[ModelSettingsStore.activeKey] = 'broken';
    final store = ModelSettingsStore(records);
    final c = ModelSettingsController(store);
    c.initial;
    final raw = c.prepareSettingsRecovery();
    expect(raw, 'broken');
    expect(await c.recoverSettings(raw!), isTrue);
    expect(store.load().disablePrototypeEdits, isTrue);
    expect(store.load().model, LocalModelConfig.defaultModel);
    expect(
      records.values.entries
          .where((e) => e.key.startsWith(ModelSettingsStore.recoveryPrefix))
          .map((e) => jsonDecode(e.value)['raw'])
          .single,
      'broken',
    );
    expect(c.settingsLoadFailed, isFalse);
    c.dispose();
  });
  for (final failure in ['write', 'changed', 'disposed']) {
    test('recovery $failure refuses without replacing current bytes', () async {
      final records = RecoveryRecords()
        ..values[ModelSettingsStore.activeKey] = 'broken';
      final c = ModelSettingsController(ModelSettingsStore(records));
      c.initial;
      final raw = c.prepareSettingsRecovery()!;
      if (failure == 'write') records.fail = true;
      if (failure == 'changed') {
        records.beforeCommit = () =>
            records.values[ModelSettingsStore.activeKey] = 'newer';
      }
      if (failure == 'disposed') records.beforeCommit = c.dispose;
      expect(await c.recoverSettings(raw), isFalse);
      expect(
        records.values[ModelSettingsStore.activeKey],
        failure == 'changed' ? 'newer' : 'broken',
      );
      expect(
        records.values.keys.where(
          (k) => k.startsWith(ModelSettingsStore.recoveryPrefix),
        ),
        isEmpty,
      );
      if (!c.isDisposed) c.dispose();
    });
  }

  for (final confirm in [true, false]) {
    testWidgets(
      'retired recovery dialog cannot answer a new request (confirm=$confirm)',
      (tester) async {
        final records = RecoveryRecords()
          ..values[ModelSettingsStore.activeKey] = 'broken';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ModelSettings(store: ModelSettingsStore(records)),
            ),
          ),
        );
        final open = tester
            .widget<OutlinedButton>(
              find.widgetWithText(
                OutlinedButton,
                'Recover unreadable settings',
              ),
            )
            .onPressed!;
        open();
        await tester.pumpAndSettle();
        final cancel = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
            .onPressed!;
        final approve = tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Keep backup and recover'),
            )
            .onPressed!;
        cancel();
        // Reopen before the first route has finished its exit animation.
        open();
        await tester.pump();
        (confirm ? approve : cancel)();
        await tester.pumpAndSettle();
        expect(records.values, {ModelSettingsStore.activeKey: 'broken'});
        expect(find.text('Recover unreadable settings?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets('unreadable settings recovery requires explicit confirmation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final records = RecoveryRecords()
      ..values[ModelSettingsStore.activeKey] = 'broken';
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(body: ModelSettings(store: ModelSettingsStore(records))),
      ),
    );
    final recovery = find.text('Recover unreadable settings');
    await tester.ensureVisible(recovery);
    await tester.tap(recovery);
    await tester.pumpAndSettle();
    expect(find.text('Recover unreadable settings?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(records.values[ModelSettingsStore.activeKey], 'broken');
    expect(records.values.length, 1);
    await tester.ensureVisible(recovery);
    await tester.tap(recovery);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep backup and recover'));
    await tester.pumpAndSettle();
    expect(ModelSettingsStore(records).load().disablePrototypeEdits, isTrue);
    expect(
      records.values.values.where((v) => v.contains('broken')),
      isNotEmpty,
    );
    expect(find.text('Recover unreadable settings'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  for (final flag in <Object?>[null, 'false', 0]) {
    test('invalid active edit flag $flag needs confirmed recovery', () async {
      final raw = jsonEncode({
        'baseUrl': 'http://127.0.0.1:8765/v1',
        'model': 'private-model',
        'disablePrototypeEdits': flag,
      });
      final records = RecoveryRecords()
        ..values[ModelSettingsStore.activeKey] = raw;
      final saved = ModelSettingsStore(records);
      expect(saved.load, throwsFormatException);
      final controller = ModelSettingsController(saved);
      addTearDown(controller.dispose);
      controller.initial;
      expect(controller.settingsLoadFailed, isTrue);
      expect(controller.status, isNot(contains('private-model')));
      await controller.save(const LocalModelConfig(model: 'replacement'));
      final confirmed = controller.prepareSettingsRecovery();
      expect(confirmed, raw);
      expect(records.values, {ModelSettingsStore.activeKey: raw});

      expect(await controller.recoverSettings(confirmed!), isTrue);
      expect(saved.load().disablePrototypeEdits, isTrue);
      final backup = records.values.entries.singleWhere(
        (entry) => entry.key.startsWith(ModelSettingsStore.recoveryPrefix),
      );
      expect(jsonDecode(backup.value)['raw'], raw);
    });
  }

  test('active edit flag accepts explicit booleans and legacy absence', () {
    for (final flag in [true, false, null]) {
      final raw = jsonEncode({
        'baseUrl': 'http://127.0.0.1:8765/v1',
        'model': 'active',
        'disablePrototypeEdits': ?flag,
      });
      final records = RecoveryRecords()
        ..values[ModelSettingsStore.activeKey] = raw;
      final snapshot = ModelSettingsStore(records).loadForUpdate();
      expect(snapshot.config.disablePrototypeEdits, flag ?? false);
      expect(snapshot.record, raw);
    }
  });

  test(
    'ambiguous active settings fail closed and retain raw records',
    () async {
      const valid = '{"baseUrl":"http://127.0.0.1:8765/v1","model":"first"}';
      for (final raw in [
        valid.replaceFirst('"model":', '"model":"hidden","model":'),
        valid.replaceFirst('"model":', r'"\u006dodel":"hidden","model":'),
        valid.replaceFirst(
          '"baseUrl":',
          '"baseUrl":"http://localhost:9999/v1","baseUrl":',
        ),
        valid.replaceFirst(
          '"model":',
          '"chatOutputTokens":512,"chatOutputTokens":1024,"model":',
        ),
      ]) {
        SharedPreferences.setMockInitialValues({'studio.localModel.v1': raw});
        final prefs = await SharedPreferences.getInstance();
        final saved = ModelSettingsStore.fromPreferences(prefs);
        expect(saved.load, throwsFormatException);
        final controller = ModelSettingsController(saved);
        controller.initial;
        expect(controller.settingsLoadFailed, isTrue);
        await controller.save(const LocalModelConfig(model: 'replacement'));
        expect(prefs.getString('studio.localModel.v1'), raw);
        controller.dispose();
      }
      SharedPreferences.setMockInitialValues({'studio.localModel.v1': valid});
      final legacy = ModelSettingsStore.fromPreferences(
        await SharedPreferences.getInstance(),
      ).load();
      expect(legacy.model, 'first');
      expect(legacy.chatOutputTokens, LocalModelConfig.defaultChatOutputTokens);
      expect(legacy.disablePrototypeEdits, isFalse);
    },
  );
  for (final fault in [
    'start',
    'first',
    'end',
    'date',
    'negative',
    'reversed',
  ]) {
    test(
      'invalid probe timing fails safely and permits retry: $fault',
      () async {
        var provider = Probe();
        var retry = false;
        var reads = 0;
        final c = ModelSettingsController(
          store,
          createProvider: (_) => provider,
          elapsed: () {
            if (retry) return Duration.zero;
            final stage = ['start', 'first', 'end'][reads++];
            if (fault == stage) throw StateError('private clock detail');
            if (fault == 'negative' && stage == 'first') {
              return const Duration(milliseconds: -1);
            }
            if (fault == 'reversed' && stage == 'end') return Duration.zero;
            return Duration(milliseconds: reads);
          },
          now: () {
            if (!retry && fault == 'date') {
              throw StateError('private clock detail');
            }
            return DateTime.utc(2026);
          },
        );
        addTearDown(c.dispose);
        const config = LocalModelConfig(model: 'timed');
        final pending = c.test(config);
        if (fault != 'start') {
          provider.output.add('private response');
          await provider.output.close();
        }
        await pending.timeout(const Duration(seconds: 2));
        expect(c.busy, isFalse);
        expect(c.status, contains('failed'));
        expect(c.status, isNot(contains('private')));
        expect(c.status, isNot(contains('Client-observed')));
        expect(c.runtimeMetrics, isNull);
        if (fault != 'start') expect(provider.cancelled, isTrue);
        retry = true;
        provider = Probe();
        final again = c.test(config);
        provider.output.add('ok');
        await provider.output.close();
        await again;
        expect(c.status, contains('Client-observed'));
      },
    );
  }

  test(
    'completed tests measure first nonblank text and total elapsed per request',
    () async {
      var now = const Duration(seconds: 4);
      var provider = Probe();
      final c = ModelSettingsController(
        store,
        createProvider: (_) => provider,
        elapsed: () => now,
      );
      addTearDown(c.dispose);
      for (final json in [false, true]) {
        final pending = c.test(
          const LocalModelConfig(model: 'timed'),
          jsonFormat: json,
        );
        expect(c.status, isNot(contains('Client-observed first text:')));
        now += const Duration(milliseconds: 50);
        provider.output.add('  \n');
        await Future<void>.delayed(Duration.zero);
        now += const Duration(milliseconds: 75);
        provider.output.add(json ? '{"asg_probe":"ok"}' : 'private-answer');
        await Future<void>.delayed(Duration.zero);
        expect(c.status, isNot(contains('Client-observed first text:')));
        now += const Duration(milliseconds: 125);
        await provider.output.close();
        await pending;
        expect(
          c.status,
          contains('first text: 125 ms; completed response: 250 ms'),
        );
        expect(c.status, contains('Requested model ID: timed'));
        expect(c.status, isNot(contains('private-answer')));
        expect(store.loadPresets(), isEmpty);
        expect(store.load().model, const LocalModelConfig().model);
        provider = Probe();
      }
    },
  );

  test('draft changes clear observations without writes and cannot unlock active tests', () async {
    var provider = Probe();
    final seen = <LocalModelConfig>[];
    final c = ModelSettingsController(
      store,
      createProvider: (config) {
        seen.add(config);
        return provider;
      },
    );
    await c.savePreset('Preset', const LocalModelConfig(model: 'preset'));
    for (final json in [false, true]) {
      final pending = c.test(
        const LocalModelConfig(model: 'old'),
        jsonFormat: json,
      );
      final activeStatus = c.status;
      c.connectionDraftChanged();
      expect(c.busy, isTrue);
      expect(c.testing, isTrue);
      expect(c.status, activeStatus);
      provider.output.add(json ? '{"asg_probe":"ok"}' : 'private');
      await provider.output.close();
      await pending;
      final completed = c.status;
      expect(completed, contains('Client-observed first text:'));
      await c.savePreset(json ? 'JSON' : 'Text', const LocalModelConfig());
      expect(c.status, completed);
      c.inventoryStatus = 'Old inventory';
      if (json) {
        c.selectPreset('Preset');
      } else {
        c.connectionDraftChanged();
      }
      expect(c.status, ModelSettingsController.draftChangedGuidance);
      expect(c.inventoryStatus, isNull);
      expect(c.status, isNot(contains('old')));
      expect(store.load().model, const LocalModelConfig().model);
      expect(seen.length, json ? 2 : 1);
      provider = Probe();
    }
    final retry = c.test(const LocalModelConfig(model: 'new'));
    provider.output.addError(StateError('private'));
    unawaited(provider.output.close());
    await retry;
    expect(seen.last.model, 'new');
    expect(c.status, contains('failed'));
    c.connectionDraftChanged();
    expect(c.status, ModelSettingsController.draftChangedGuidance);
    c.dispose();
    final closed = c.status;
    c.connectionDraftChanged();
    expect(c.status, closed);
  });

  testWidgets(
    'connection edits clear status but preset names and notes do not',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ModelSettings(store: store)),
        ),
      );
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      final url = fields[0].controller!;
      final model = fields[1].controller!;
      url.text = 'http://private@localhost';
      await tester.pump();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Test model'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Invalid connection settings'),
        findsOneWidget,
      );
      model.text = 'new-model';
      await tester.pump();
      expect(
        find.text(ModelSettingsController.draftChangedGuidance),
        findsOneWidget,
      );
      expect(find.textContaining('Invalid connection settings'), findsNothing);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Test JSON format'));
      await tester.pumpAndSettle();
      fields[2].controller!.text = 'name';
      model.selection = const TextSelection.collapsed(offset: 1);
      final tile = find.widgetWithText(
        ExpansionTile,
        'Unverified model profile notes',
      );
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      tester
              .widget<TextField>(find.byKey(const ValueKey('License note')))
              .controller!
              .text =
          'license';
      await tester.pump();
      expect(
        find.textContaining('Invalid connection settings'),
        findsOneWidget,
      );
      final tokens = find.byType(DropdownButtonFormField<int>);
      await tester.ensureVisible(tokens);
      await tester.tap(tokens);
      await tester.pumpAndSettle();
      await tester.tap(find.text('512').last);
      await tester.pumpAndSettle();
      expect(
        find.text(ModelSettingsController.draftChangedGuidance),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Test model'));
      await tester.pumpAndSettle();
      url.text = 'http://localhost:9876/v1';
      await tester.pump();
      expect(
        find.text(ModelSettingsController.draftChangedGuidance),
        findsOneWidget,
      );
      expect(store.load().model, const LocalModelConfig().model);
      expect(tester.takeException(), isNull);
    },
  );

  test('JSON format observation requires one exact duplicate-free object', () {
    for (final text in [
      '{"asg_probe":"ok"}',
      ' \n { "asg_probe" : "ok" } \t',
      r'{"asg_\u0070robe":"ok"}',
    ]) {
      expect(ModelFormatProbe.accepts(text), isTrue, reason: text);
    }
    for (final text in [
      '',
      'ok',
      '```json\n{"asg_probe":"ok"}\n```',
      '[]',
      'null',
      '1',
      '"ok"',
      '{"asg_probe":true}',
      '{"asg_probe":"wrong"}',
      '{"asg_probe":"ok","extra":1}',
      '{"asg_probe":"wrong","asg_probe":"ok"}',
      r'{"asg_probe":"wrong","asg_\u0070robe":"ok"}',
      '{"asg_probe":"ok"} trailing',
      '{"asg_probe":',
    ]) {
      expect(ModelFormatProbe.accepts(text), isFalse, reason: text);
    }
  });
  test(
    'JSON probe is completed, bounded, private and leaves settings unchanged',
    () async {
      for (final kind in [
        'valid',
        'wrong',
        'empty',
        'error',
        'large',
        'stop',
      ]) {
        final p = Probe();
        final c = ModelSettingsController(store, createProvider: (_) => p);
        final pending = c.test(
          const LocalModelConfig(model: 'chosen'),
          jsonFormat: true,
        );
        expect(p.prompt, ModelFormatProbe.prompt);
        await c.test(const LocalModelConfig(model: 'other'));
        expect(c.busy, isTrue);
        p.output.add('{"asg_probe":');
        await Future<void>.delayed(Duration.zero);
        expect(c.status, contains('Waiting for a completed'));
        if (kind == 'stop') {
          c.stopTest();
        } else if (kind == 'error') {
          p.output.addError(StateError('private-marker'));
        } else {
          p.output.add(
            kind == 'valid'
                ? '"ok"}'
                : kind == 'large'
                ? 'private-marker' * 500
                : kind == 'empty'
                ? ''
                : '"private-marker"}',
          );
        }
        unawaited(p.output.close());
        await pending;
        expect(c.busy, isFalse);
        expect(p.cancelled, isTrue);
        expect(c.status, isNot(contains('private-marker')));
        if (kind == 'valid') {
          expect(c.status, contains('expected JSON object in one completed'));
          expect(c.status, contains('Requested model ID: chosen'));
          expect(c.status, contains('unverified'));
        } else {
          expect(c.status, isNot(contains('Client-observed first text:')));
          expect(
            c.status,
            isNot(contains('expected JSON object in one completed')),
          );
        }
        expect(store.load().model, const LocalModelConfig().model);
        expect(store.loadPresets(), isEmpty);
        c.dispose();
      }
    },
  );
  testWidgets(
    'JSON probe deadline and disposal never publish partial success',
    (tester) async {
      for (final dispose in [false, true]) {
        final p = Probe();
        final c = ModelSettingsController(store, createProvider: (_) => p);
        final pending = c.test(const LocalModelConfig(), jsonFormat: true);
        p.output.add('{"asg_probe":"ok"}');
        await tester.pump();
        expect(c.busy, isTrue);
        if (dispose) {
          c.dispose();
        } else {
          await tester.pump(ModelSettingsController.probeTimeout);
        }
        await pending;
        expect(
          c.status,
          isNot(contains('expected JSON object in one completed')),
        );
        expect(p.cancelled, isTrue);
        expect(c.status, isNot(contains('Client-observed first text:')));
        unawaited(p.output.close());
        if (!dispose) c.dispose();
      }
    },
  );
  test(
    'invalid saves explain settings and preserve saved configuration',
    () async {
      final c = ModelSettingsController(store);
      const original = LocalModelConfig(model: 'existing-model');
      await c.save(original);
      for (final invalid in [
        const LocalModelConfig(baseUrl: 'http://private@example.com'),
        const LocalModelConfig(model: ''),
      ]) {
        await c.save(invalid);
        expect(c.status, contains('Invalid connection settings'));
        expect(c.status, isNot(contains('private@')));
        expect(store.load().model, original.model);
        expect(store.load().baseUrl, original.baseUrl);
      }
      c.dispose();
    },
  );
  testWidgets('connection limits fit narrow enlarged dialog', (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(body: ModelSettings(store: store)),
      ),
    );
    expect(find.text(ModelSettingsController.requestLimits), findsOneWidget);
    expect(find.text('Test JSON format'), findsOneWidget);
    expect(find.text('Test JSON format').hitTestable(), findsOneWidget);
    expect(find.text(ModelFormatProbe.guidance), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  for (final (error, guidance) in [
    (ModelRequestLimitFailure(inputCeiling: true), 'input token limit'),
    (ModelRequestLimitFailure(), 'context limit'),
    (ModelOutputLimitFailure(), 'truncated'),
    (TimeoutException('PRIVATE_DETAIL'), 'timed out'),
    (StateError('request_token_limit PRIVATE_DETAIL'), 'model ID'),
  ]) {
    test(
      'synchronous probe refusal uses safe guidance for $guidance',
      () async {
        final c = ModelSettingsController(
          store,
          createProvider: (_) => throw error,
        );
        addTearDown(c.dispose);
        const draft = LocalModelConfig();
        await c.test(draft);
        expect(c.status, contains(guidance));
        expect(c.status, isNot(contains('PRIVATE_DETAIL')));
        expect(c.testing, isFalse);
        expect(c.busy, isFalse);
        expect(c.canSaveTestObservation(draft), isFalse);
      },
    );
  }

  for (final json in [false, true]) {
    for (final lateLoss in [false, true]) {
      test(
        'runtime refusal keeps saved probe until explicit retry json=$json late=$lateLoss',
        () async {
          final previous = LocalModelProvider.admission;
          addTearDown(() => LocalModelProvider.admission = previous);
          var ready = true;
          LocalModelProvider.admission = (
            permits: (_) async => ready || lateLoss,
            canDispatch: (_) => ready || !lateLoss,
          );
          const draft = LocalModelConfig(model: 'private-model');
          final records = RecoveryRecords();
          var requests = 0;
          final c = ModelSettingsController(
            ModelSettingsStore(records),
            createProvider: (config) => LocalModelProvider(
              config,
              client: MockClient((_) async {
                requests++;
                return http.Response(
                  jsonEncode({
                    'model': config.model,
                    'choices': [
                      {
                        'message': {
                          'content': json ? '{"asg_probe":"ok"}' : 'ok',
                        },
                        'finish_reason': 'stop',
                      },
                    ],
                  }),
                  200,
                );
              }),
            ),
          );
          addTearDown(c.dispose);
          await c.savePreset('Selected', draft);
          c.selectPreset('Selected');
          await c.test(draft, jsonFormat: json);
          await c.saveTestObservation(draft);
          expect(c.presets.single.testObservation?.jsonFormat, json);
          final saved = Map.of(records.values);

          ready = false;
          await c.test(draft, jsonFormat: json);
          expect(requests, 1);
          expect(c.status, contains('Runtime setup'));
          expect(c.status, contains('No test prompt was sent'));
          expect(c.status, contains('retry'));
          expect(c.status, contains('not ready'));
          expect(c.status, isNot(contains('streaming API')));
          expect(c.status, isNot(contains('private-model')));
          expect(c.busy, isFalse);
          expect(c.canSaveTestObservation(draft), isFalse);
          await c.saveTestObservation(draft);
          expect(records.values, saved);

          ready = true;
          await c.test(draft, jsonFormat: json);
          expect(requests, 2);
          expect(c.canSaveTestObservation(draft), isTrue);
          expect(records.values, saved);
        },
      );
    }

    for (final failure in [
      (expected: 'busy', reply: http.Response('PRIVATE_BODY', 429)),
      ...probeLimitCases(),
    ]) {
      final busy = failure.reply.statusCode == 429;
      test(
        busy
            ? 'HTTP 429 preserves saved observations and permits retry json=$json'
            : 'fixed probe handles ${failure.expected} and permits retry json=$json',
        () async {
          const draft = LocalModelConfig(
            model: 'selected',
            chatOutputTokens: 2048,
          );
          final records = RecoveryRecords();
          final settings = ModelSettingsStore(records);
          await settings.save(draft);
          final limits = <int>[];
          final c = ModelSettingsController(
            settings,
            createProvider: (config) => LocalModelProvider(
              config,
              client: MockClient((request) async {
                limits.add(jsonDecode(request.body)['max_tokens'] as int);
                if (limits.length == 2) return failure.reply;
                return http.Response(
                  jsonEncode({
                    'model': config.model,
                    'choices': [
                      {
                        'message': {
                          'content': json ? '{"asg_probe":"ok"}' : 'ok',
                        },
                        'finish_reason': 'stop',
                      },
                    ],
                    'metrics': {
                      'finish_reason': 'stop',
                      'prompt_tokens': 17,
                      'completion_tokens': 2,
                    },
                  }),
                  200,
                );
              }),
            ),
          );
          addTearDown(c.dispose);
          await c.savePreset('Selected', draft);
          c.selectPreset('Selected');
          await c.test(draft, jsonFormat: json);
          await c.saveTestObservation(draft);
          expect(
            settings.loadPresets().single.testObservation?.jsonFormat,
            json,
          );
          expect(c.runtimeMetrics?.promptTokens, 17);
          final saved = Map.of(records.values);

          await c.test(draft, jsonFormat: json);
          expect(c.status, contains(failure.expected));
          if (busy) {
            expect(c.status, contains('limiting requests'));
            expect(c.status, contains('Wait'));
            expect(c.status, contains('retry'));
          } else if (failure.expected != 'input token limit') {
            expect(c.status, contains('256 output tokens'));
          }
          for (final misleading in [
            'model ID',
            'streaming API',
            '2048',
            'asg_probe',
            'PRIVATE_BODY',
            'PRIVATE_DETAIL',
          ]) {
            expect(c.status, isNot(contains(misleading)));
          }
          expect(limits, [256, 256]);
          expect(c.testing, isFalse);
          expect(c.busy, isFalse);
          expect(c.runtimeMetrics, isNull);
          expect(c.canSaveTestObservation(draft), isFalse);
          await c.saveTestObservation(draft);
          expect(records.values, saved);

          await c.test(draft, jsonFormat: json);
          expect(limits, [256, 256, 256]);
          expect(c.canSaveTestObservation(draft), isTrue);
          expect(c.status, isNot(contains(failure.expected)));
          expect(records.values, saved);
        },
      );
    }
  }

  for (final source in ['HTTP 503', 'provider error']) {
    test('$source cannot forge busy guidance with error text', () async {
      const detail =
          'HTTP 429: The local model is busy. request_token_limit input_ceiling PRIVATE_DETAIL';
      final forged = Probe();
      final c = ModelSettingsController(
        store,
        createProvider: (config) => source == 'provider error'
            ? forged
            : LocalModelProvider(
                config,
                client: MockClient((_) async => http.Response(detail, 503)),
              ),
      );
      addTearDown(c.dispose);
      final pending = c.test(const LocalModelConfig());
      if (source == 'provider error') {
        forged.output.addError(StateError(detail));
      }
      unawaited(forged.output.close());
      await pending;
      expect(c.status, contains('streaming API'));
      expect(c.status, isNot(contains('busy')));
      expect(c.status, isNot(contains('PRIVATE_DETAIL')));
    });
  }

  test('diagnostics omit response and errors; empty response fails', () async {
    for (final kind in ['success', 'empty', 'error', 'timeout', 'large']) {
      final p = Probe();
      final c = ModelSettingsController(store, createProvider: (_) => p);
      final pending = c.test(const LocalModelConfig());
      if (kind == 'error') {
        p.output.addError(StateError('fixture-secret'));
      } else if (kind == 'timeout') {
        p.output.addError(TimeoutException('fixture-secret'));
      } else {
        p.output.add(
          kind == 'empty'
              ? '  '
              : kind == 'large'
              ? 'x' * 4097
              : 'fixture-secret',
        );
      }
      unawaited(p.output.close());
      await pending;
      expect(c.status, isNot(contains('fixture-secret')));
      expect(
        c.status,
        contains(switch (kind) {
          'success' => 'completed',
          'empty' => 'no text',
          'timeout' => 'timed out',
          'large' => 'text limit',
          _ => 'failed',
        }),
      );
      expect(c.busy, isFalse);
      expect(p.cancelled, isTrue);
      c.dispose();
    }
  });
  testWidgets('total deadline releases stalled request', (tester) async {
    final p = Probe();
    final c = ModelSettingsController(store, createProvider: (_) => p);
    final pending = c.test(const LocalModelConfig());
    await tester.pump(ModelSettingsController.probeTimeout);
    await pending;
    expect(c.status, contains('timed out'));
    p.output.add('late secret');
    await tester.pump();
    expect(c.status, contains('timed out'));
    unawaited(p.output.close());
    c.dispose();
  });
  test('stop releases request, permits retry and ignores old output', () async {
    final probes = [Probe(), Probe()];
    var next = 0;
    final c = ModelSettingsController(
      store,
      createProvider: (_) => probes[next++],
    );
    final first = c.test(const LocalModelConfig());
    final stopFirst = c.stopTest;
    stopFirst();
    await first;
    expect(c.status, contains('server-side inference may continue'));
    final second = c.test(const LocalModelConfig());
    stopFirst();
    expect(c.testing, isTrue);
    expect(probes.last.cancelled, isFalse);
    probes.first.output.add('late secret');
    await probes.first.output.close();
    expect(c.testing, isTrue);
    probes.last.output.add('OK');
    unawaited(probes.last.output.close());
    await second;
    expect(c.status, contains('completed'));
    c.dispose();
  });
  test(
    'invalid settings refuse before provider creation; disposal completes',
    () async {
      final p = Probe();
      var calls = 0;
      final c = ModelSettingsController(
        store,
        createProvider: (_) {
          calls++;
          return p;
        },
      );
      await c.test(
        const LocalModelConfig(baseUrl: 'http://secret@example.com'),
      );
      expect(calls, 0);
      expect(c.status, isNot(contains('secret@')));
      final active = c.test(const LocalModelConfig());
      c.dispose();
      await active;
      expect(p.cancelled, isTrue);
      unawaited(p.output.close());
    },
  );
}
