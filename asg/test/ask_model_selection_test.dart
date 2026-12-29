// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/ask_conversation.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/ask_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'ask_controller_test.dart' show AskRecords, AskProvider, tick;

const preset = ModelConnectionPreset(
  name: 'Local coding',
  config: LocalModelConfig(model: 'selected-model', chatOutputTokens: 512),
);

class _DispatchRecords extends AskRecords implements ConditionalRecordStorage {
  final durable = <String, String>{};
  bool loseAck = false;
  Completer<void>? checkGate;
  int checks = 0;
  void Function()? afterSave;
  void Function()? afterCheck;

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (updates.isEmpty) {
      checks++;
      await checkGate?.future;
    }
    if (expected.entries.any((entry) => durable[entry.key] != entry.value)) {
      throw StateError('Private storage conflict');
    }
    authorize();
    if (updates.isEmpty) {
      afterCheck?.call();
      return;
    }
    durable.addAll(updates);
    if (loseAck) throw StateError('Private acknowledgment lost');
    values.addAll(updates);
    afterSave?.call();
  }
}

String _pending([ModelConnectionPreset? selection]) => AskStore.encode([
  AskConversation(
    id: 'ask-1',
    messages: [const ChatMessage(role: 'user', content: 'Private question')],
    connectionPreset: selection,
  ),
]);

AskController _open(AskRecords records, List<String> sent) => AskController(
  AskStore(records),
  createProvider: (config) {
    sent.add(config.model);
    return AskProvider()
      ..stream.add('Answer')
      ..stream.close();
  },
)..load();

void main() {
  group('Ask HTTP dispatch after runtime admission', () {
    late _DispatchRecords records;
    late AskController ask;
    late Future<void> Function() duringAdmission;
    late List<String> sent;
    late bool runtimeReady;

    setUp(() {
      records = _DispatchRecords();
      records.values[AskStore.key] = records.durable[AskStore.key] = _pending();
      sent = [];
      runtimeReady = true;
      final previous = LocalModelProvider.admission;
      addTearDown(() => LocalModelProvider.admission = previous);
      LocalModelProvider.admission = (
        permits: (_) async {
          await duringAdmission();
          return runtimeReady;
        },
        canDispatch: (_) => runtimeReady,
      );
      ask = AskController(
        AskStore(records),
        createProvider: (config) => LocalModelProvider(
          config,
          maxTokens: config.chatOutputTokens,
          client: MockClient((request) async {
            sent.add(jsonDecode(request.body)['model'] as String);
            return http.Response(
              'data: {"choices":[{"delta":{"content":"answer"}}]}\n\ndata: [DONE]\n\n',
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }),
        ),
      )..load();
      addTearDown(ask.dispose);
    });

    for (final staleCache in [false, true]) {
      test(
        'a changed conversation blocks retry, stale cache=$staleCache',
        () async {
          await ModelSettingsStore(records).savePresets([preset]);
          final peer = AskController(AskStore(records))..load();
          addTearDown(peer.dispose);
          duringAdmission = () async {
            records.loseAck = staleCache;
            await peer.choosePreset(peer.presets.single);
          };
          await ask.retryAnswer();
          expect(peer.connectionOutcomeUncertain, staleCache);
          expect(sent, isEmpty);
          expect(ask.error, contains('Reopen'));
          expect(ask.canRetryAnswer, isTrue);
          expect(records.durable[AskStore.key], _pending(preset));
        },
      );
    }

    test('a changed global ceiling blocks a first send without losing the question', () async {
      ask.select(null);
      duringAdmission = () =>
          ModelSettingsStore(records)
              .save(const LocalModelConfig(chatOutputTokens: 512));
      expect(await ask.send('New question'), isTrue);
      expect(sent, isEmpty);
      expect(ask.error, contains('Reopen'));
      expect(
        AskStore(records).load().last.messages.single.content,
        'New question',
      );
    });

    test('a retained preset stays independent of global edits', () async {
      records.values[AskStore.key] = records.durable[AskStore.key] = _pending(
        preset,
      );
      ask.load();
      duringAdmission = () =>
          ModelSettingsStore(records)
              .save(const LocalModelConfig(chatOutputTokens: 512));
      await ask.retryAnswer();
      expect(sent, [preset.config.model]);
      expect(ask.messages.last.content, 'answer');
    });

    test('the session changes after the last durable check', () async {
      duringAdmission = () async {
        records.afterCheck = () =>
            records.values[AskStore.key] = _pending(preset);
      };
      await ask.retryAnswer();
      expect(sent, isEmpty);
      expect(ask.error, contains('Reopen'));
      expect(ask.canRetryAnswer, isTrue);
    });

    test('runtime refusal saves the question for one explicit retry', () async {
      ask.select(null);
      duringAdmission = () async {};
      runtimeReady = false;
      expect(await ask.send('New question'), isTrue);
      expect(sent, isEmpty);
      expect(records.checks, 1);
      expect(ask.error, contains('Runtime setup'));
      expect(ask.error, contains('Retry answer'));
      expect(ask.error, isNot(contains('timed out')));
      expect(ask.canRetryAnswer, isTrue);
      expect(
        AskStore(records).load().last.messages.single.content,
        'New question',
      );

      runtimeReady = true;
      ask.load();
      expect(sent, isEmpty);
      expect(await ask.retryAnswer(), isTrue);
      expect(ask.error, isNull);
      expect(ask.canRetryAnswer, isFalse);
      expect(sent, [LocalModelConfig.defaultModel]);
      expect(AskStore(records).load().last.messages.map((m) => m.content), [
        'New question',
        'answer',
      ]);
    });

    test(
      'worker loss during the last durable check still blocks HTTP',
      () async {
        duringAdmission = () async {
          records.afterCheck = () => runtimeReady = false;
        };
        await ask.retryAnswer();
        expect(sent, isEmpty);
        expect(records.checks, 2);
        expect(ask.error, contains('Runtime setup'));
        expect(ask.error, contains('Retry answer'));
        expect(ask.canRetryAnswer, isTrue);
        expect(records.durable[AskStore.key], _pending());
      },
    );

    for (final stop in [true, false]) {
      testWidgets('withdrawal during the final check, stop=$stop', (
        tester,
      ) async {
        final held = Completer<void>();
        duringAdmission = () async {
          records.checkGate = held;
        };
        final result = ask.retryAnswer();
        await tester.pump();
        expect(records.checks, 2);
        if (stop) {
          ask.stop();
        } else {
          await tester.pump(const Duration(minutes: 3));
        }
        await result;
        expect(ask.busy, isFalse);
        expect(ask.canRetryAnswer, isTrue);
        held.complete();
        await tester.pump();
        expect(sent, isEmpty);
        expect(records.durable[AskStore.key], _pending());
      });
    }
  });

  test('lost selection acknowledgment blocks retry until the saved choice is reviewed', () async {
    final records = _DispatchRecords();
    records.values[AskStore.key] = records.durable[AskStore.key] = _pending();
    await ModelSettingsStore(records).savePresets([preset]);
    final sent = <String>[];
    final c = _open(records, sent);
    addTearDown(c.dispose);
    records.loseAck = true;
    await c.choosePreset(c.presets.single);
    records.loseAck = false;
    final saved = Map.of(records.durable);
    expect(saved[AskStore.key], _pending(preset));
    expect(c.connectionPreset, isNull);
    expect(c.error, contains('confirmed'));
    expect(c.connectionOutcomeUncertain, true);
    expect(c.canSend, false);
    expect(c.canRetryAnswer, false);
    expect(await c.retryAnswer(), isFalse);
    expect(await c.send('Another question'), isFalse);
    expect(records.checks, 0);
    expect(sent, isEmpty);
    expect(c.error, contains('Reopen'));
    expect(c.error, isNot(contains('Private')));
    expect(records.durable, saved);
    expect(c.unsavedReply, isNull);
    final stale = records.values[AskStore.key]!;
    records.values[AskStore.key] = '{broken';
    c.load();
    expect(c.ready, false);
    expect(c.connectionOutcomeUncertain, true);
    expect(c.canSend, false);
    // Reloading a stale session cannot bypass the durable dispatch check.
    records.values[AskStore.key] = stale;
    c.load();
    expect(c.connectionOutcomeUncertain, false);
    expect(c.canRetryAnswer, true);
    await c.retryAnswer();
    expect(records.checks, 1);
    expect(sent, isEmpty);
    expect(c.error, contains('Reopen'));
    expect(records.durable, saved);
    records.values.addAll(records.durable);
    c.load();
    expect(c.connectionPreset?.name, preset.name);
    await c.retryAnswer();
    expect(sent, ['selected-model']);
    expect(c.messages.last.content, 'Answer');
  });

  test(
    'failed connection changes stay scoped through navigation and reselection',
    () async {
      final records = AskRecords();
      await ModelSettingsStore(records).savePresets([preset]);
      final original = records.values[AskStore.key] = AskStore.encode([
        ...AskStore.decode(_pending()),
        AskConversation(
          id: 'ask-2',
          messages: [
            const ChatMessage(role: 'user', content: 'Second question'),
          ],
          connectionPreset: preset,
        ),
      ]);
      final sent = <String>[];
      final c = _open(records, sent);
      addTearDown(c.dispose);

      Future<void> failChange(ModelConnectionPreset? choice) async {
        records.failWrite = records.writes + 1;
        await c.choosePreset(choice);
        expect(c.error, contains('confirmed'));
        expect(c.canChangeConversation, true);
        expect(c.connectionOutcomeUncertain, true);
        expect(c.canSend, false);
        expect(c.canRetryAnswer, false);
        final writes = records.writes;
        expect(await c.send('Must not be recorded'), false);
        expect(await c.retryAnswer(), false);
        expect(records.writes, writes);
        expect(records.values[AskStore.key], original);
        expect(sent, isEmpty);
      }

      await failChange(null);
      c.select('ask-1');
      expect(c.connectionOutcomeUncertain, false);
      expect(c.canSend, true);
      expect(c.canRetryAnswer, true);
      expect(c.error, isNull);
      await failChange(c.presets.single);
      await failChange(c.presets.single);

      c.select(null);
      expect(c.error, isNull);
      expect(c.connectionOutcomeUncertain, false);
      expect(c.canSend, true);
      await c.choosePreset(c.presets.single);
      c.select('ask-2');
      expect(c.connectionOutcomeUncertain, true);
      expect(c.canSend, false);
      expect(c.connectionPreset?.name, preset.name);
      expect(c.error, contains('Reopen'));
      expect(c.messages.single.content, 'Second question');
      expect(c.canRetryAnswer, false);

      records.failWrite = null;
      await c.choosePreset(null);
      expect(c.connectionOutcomeUncertain, false);
      expect(c.canSend, true);
      expect(c.error, isNull);
      expect(c.canRetryAnswer, true);
      expect(await c.retryAnswer(), true);
      expect(sent, [LocalModelConfig.defaultModel]);
      c.select('ask-1');
      expect(c.connectionOutcomeUncertain, true);
      expect(c.canSend, false);
      expect(c.canRetryAnswer, false);
      expect(c.error, contains('Reopen'));
      await c.choosePreset(c.presets.single);
      expect(c.connectionOutcomeUncertain, false);
      expect(c.canSend, true);
      expect(c.canRetryAnswer, true);
      expect(await c.retryAnswer(), true);
      expect(sent, [LocalModelConfig.defaultModel, 'selected-model']);
      expect(c.messages.first.content, 'Private question');
    },
  );

  for (final replacement in [_pending(), '{broken', null]) {
    test(
      'retry refuses replaced, unreadable or missing Ask record: ${replacement?.length}',
      () async {
        final records = AskRecords();
        records.values[AskStore.key] = _pending(preset);
        final sent = <String>[];
        final c = _open(records, sent);
        addTearDown(c.dispose);
        if (replacement == null) {
          records.values.remove(AskStore.key);
        } else {
          records.values[AskStore.key] = replacement;
        }
        await c.retryAnswer();
        expect(sent, isEmpty);
        expect(records.writes, 0);
        expect(records.values[AskStore.key], replacement);
        expect(c.error, contains('Reopen'));
      },
    );
  }

  test(
    'new question rechecks durable selection after save and before dispatch',
    () async {
      final records = _DispatchRecords();
      final sent = <String>[];
      final c = _open(records, sent);
      addTearDown(c.dispose);
      records.afterSave = () =>
          records.durable[AskStore.key] = _pending(preset);
      expect(await c.send('Private question'), isTrue);
      expect(sent, isEmpty);
      expect(records.durable[AskStore.key], _pending(preset));
      expect(c.error, contains('Reopen'));
      expect(c.messages.single.role, 'user');
    },
  );

  test('stale global connection blocks dispatch but saved selection stays independent', () async {
    final records = _DispatchRecords();
    records.values[AskStore.key] = records.durable[AskStore.key] = _pending();
    records.durable[ModelSettingsStore.activeKey] = '{unreadable';
    final sent = <String>[];
    final c = _open(records, sent);
    addTearDown(c.dispose);
    await c.retryAnswer();
    expect(sent, isEmpty);
    expect(c.error, contains('Reopen'));
    await c.send('Another question');
    expect(sent, isEmpty);
    records.values[AskStore.key] = records.durable[AskStore.key] = _pending(
      preset,
    );
    c.load();
    expect(c.presets, isEmpty);
    await c.retryAnswer();
    expect(sent, ['selected-model']);
  });

  test(
    'global settings changed during the final admission do not redirect retry',
    () async {
      final records = _DispatchRecords();
      records.values[AskStore.key] = records.durable[AskStore.key] = _pending();
      final sent = <String>[];
      final c = _open(records, sent);
      addTearDown(c.dispose);
      records.afterCheck = () {
        records.values[ModelSettingsStore.activeKey] =
            records.durable[ModelSettingsStore.activeKey] = '{changed';
      };
      await c.retryAnswer();
      expect(sent, isEmpty);
      expect(c.error, contains('Reopen'));
    },
  );

  test('unreadable global settings block retry until repaired', () async {
    final records = AskRecords();
    records.values[AskStore.key] = _pending();
    records.values[ModelSettingsStore.activeKey] = '{Private settings';
    final sent = <String>[];
    final c = _open(records, sent);
    addTearDown(c.dispose);
    await c.retryAnswer();
    expect(sent, isEmpty);
    expect(c.error, contains('Reopen'));
    expect(c.error, isNot(contains('Private')));
    expect(records.writes, 0);
    await ModelSettingsStore(records).save(preset.config);
    await c.retryAnswer();
    expect(sent, ['selected-model']);
  });

  test(
    'changed selection in the provider factory cancels before sending',
    () async {
      final records = AskRecords();
      records.values[AskStore.key] = _pending();
      final provider = AskProvider();
      addTearDown(() {
        unawaited(provider.stream.close());
      });
      final c = AskController(
        AskStore(records),
        createProvider: (_) {
          records.values[AskStore.key] = _pending(preset);
          return provider;
        },
      )..load();
      addTearDown(c.dispose);
      await c.retryAnswer();
      expect(provider.cancelled, isTrue);
      expect(provider.prompts, isEmpty);
      expect(c.error, contains('Reopen'));
      expect(records.writes, 0);
    },
  );

  for (final dispose in [false, true]) {
    test(
      'withdrawal while checking saved selection cancels retry dispose=$dispose',
      () async {
        final records = _DispatchRecords();
        records.values[AskStore.key] = records.durable[AskStore.key] = _pending(
          preset,
        );
        final sent = <String>[];
        final c = _open(records, sent);
        addTearDown(() {
          if (!c.isDisposed) c.dispose();
        });
        final gate = records.checkGate = Completer<void>();
        final pending = c.retryAnswer();
        await tick();
        expect(records.checks, 1);
        if (dispose) {
          c.dispose();
        } else {
          c.stop();
        }
        await pending.timeout(const Duration(seconds: 1));
        expect(c.busy, isFalse);
        gate.complete();
        await tick();
        expect(sent, isEmpty);
        expect(records.durable[AskStore.key], _pending(preset));
        if (!dispose) expect(c.error, contains('Ask stopped'));
      },
    );
  }

  test(
    'chat snapshot survives preset deletion, global changes and reopen',
    () async {
      final records = AskRecords();
      final settings = ModelSettingsStore(records);
      await settings.savePresets([preset]);
      final configs = <LocalModelConfig>[];
      AskProvider answer(LocalModelConfig config) {
        configs.add(config);
        return AskProvider()
          ..stream.add('answer')
          ..stream.close();
      }

      var controller = AskController(AskStore(records), createProvider: answer)
        ..load();
      await controller.choosePreset(controller.presets.single);
      expect(records.getString(AskStore.key), isNull);
      await controller.send('selected question');
      await settings.savePresets([]);
      await settings.save(const LocalModelConfig(model: 'global-new'));
      controller.dispose();
      controller = AskController(AskStore(records), createProvider: answer)
        ..load();
      expect(controller.connectionPreset!.name, preset.name);
      expect(controller.presets, isEmpty);
      await controller.send('selected again');
      controller.select(null);
      expect(controller.connectionPreset, isNull);
      await controller.send('global question');
      expect(configs.map((c) => c.model), [
        'selected-model',
        'selected-model',
        'global-new',
      ]);
      controller.select('ask-1');
      expect(controller.messages.last.modelRequest!.model, 'selected-model');
      await controller.choosePreset(null);
      await controller.send('global now');
      expect(configs.last.model, 'global-new');
      expect(controller.history.length, 2);
      controller.dispose();
    },
  );

  test('failed selection write retains messages and old selection; busy excludes sends', () async {
    final records = AskRecords();
    await ModelSettingsStore(records).savePresets([preset]);
    final controller = AskController(
      AskStore(records),
      createProvider: (_) => AskProvider()
        ..stream.add('answer')
        ..stream.close(),
    )..load();
    await controller.send('question');
    final saved = records.getString(AskStore.key);
    records.gate = Completer<void>();
    records.failWrite = records.writes + 1;
    final selecting = controller.choosePreset(controller.presets.single);
    expect(controller.busy, isTrue);
    expect(await controller.send('overlap'), isFalse);
    controller.select(null);
    expect(controller.selectedId, 'ask-1');
    records.gate!.complete();
    await selecting;
    expect(controller.connectionPreset, isNull);
    expect(records.getString(AskStore.key), saved);
    expect(controller.error, contains('Previous selection'));
    records.gate = null;
    records.failWrite = null;
    await controller.choosePreset(controller.presets.single);
    expect(controller.connectionPreset!.name, preset.name);
    controller.dispose();
  });

  test('switch blocked during request and completed-answer recovery; retry keeps identity', () async {
    final records = AskRecords();
    await ModelSettingsStore(records).savePresets([preset]);
    final provider = AskProvider();
    final controller = AskController(
      AskStore(records),
      createProvider: (_) => provider,
    )..load();
    await controller.choosePreset(controller.presets.single);
    records.failWrite = records.writes + 2;
    final sending = controller.send('question');
    await tick();
    await controller.choosePreset(null);
    expect(controller.connectionPreset!.name, preset.name);
    provider.stream.add('answer');
    await provider.stream.close();
    await sending;
    expect(controller.unsavedAnswer, 'answer');
    await controller.choosePreset(null);
    expect(controller.connectionPreset!.name, preset.name);
    records.failWrite = null;
    await controller.retrySaving();
    expect(controller.messages.last.modelRequest!.model, 'selected-model');
    expect(provider.prompts.length, 1);
    controller.dispose();
    await controller.choosePreset(null);
    expect(controller.connectionPreset!.name, preset.name);
  });

  test('corrupt selection fails closed and corrupt presets retain selected snapshot', () async {
    final records = AskRecords();
    await ModelSettingsStore(records).savePresets([preset]);
    final controller = AskController(
      AskStore(records),
      createProvider: (_) => AskProvider()
        ..stream.add('answer')
        ..stream.close(),
    )..load();
    await controller.choosePreset(controller.presets.single);
    await controller.send('question');
    records.values[ModelSettingsStore.presetsKey] = '{broken';
    controller.refreshPresets();
    expect(controller.presetError, isNotNull);
    expect(controller.connectionPreset!.config.model, 'selected-model');
    final data =
        jsonDecode(records.getString(AskStore.key)!) as Map<String, dynamic>;
    (data['conversations'] as List).single['connectionPreset'] = null;
    final corrupt = jsonEncode(data);
    records.values[AskStore.key] = corrupt;
    final reopened = AskController(AskStore(records))..load();
    expect(reopened.ready, isFalse);
    expect(await reopened.send('overwrite'), isFalse);
    expect(records.getString(AskStore.key), corrupt);
    controller.dispose();
    reopened.dispose();
  });

  test(
    'actual HTTP request uses selected endpoint model and ceiling',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final observed = Completer<Map<String, dynamic>>();
      server.listen((request) async {
        observed.complete(
          jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>,
        );
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        request.response.write(
          'data: {"choices":[{"delta":{"content":"answer"}}]}\n\ndata: [DONE]\n\n',
        );
        await request.response.close();
      });
      final records = AskRecords();
      await ModelSettingsStore(records).savePresets([
        ModelConnectionPreset(
          name: 'HTTP',
          config: LocalModelConfig(
            baseUrl: 'http://127.0.0.1:${server.port}/v1',
            model: 'http-selected',
            chatOutputTokens: 1024,
          ),
        ),
      ]);
      final controller = AskController(AskStore(records))..load();
      try {
        await controller.choosePreset(controller.presets.single);
        await controller.send('question');
        final body = await observed.future.timeout(const Duration(seconds: 5));
        expect(body['model'], 'http-selected');
        expect(body['max_tokens'], 1024);
        expect(controller.messages.last.modelRequest!.model, body['model']);
        expect(
          controller.messages.last.modelRequest!.outputTokens,
          body['max_tokens'],
        );
      } finally {
        controller.dispose();
        await server.close(force: true);
        HttpOverrides.global = previous;
      }
    },
  );

  testWidgets('narrow enlarged Ask selection is scrollable and interactive', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final records = AskRecords();
    await ModelSettingsStore(records).savePresets([preset]);
    final controller = AskController(AskStore(records));
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: AskScreen(controller: controller),
        ),
      ),
    );
    final dropdown = find.byType(DropdownButton<Object>);
    await tester.scrollUntilVisible(
      dropdown,
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(preset.name).last);
    await tester.pumpAndSettle();
    expect(controller.connectionPreset!.name, preset.name);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await ModelSettingsStore(records).savePresets([]);
    controller.refreshPresets();
    await tester.pumpAndSettle();
    await tester.tap(find.text(preset.name).last);
    await tester.pumpAndSettle();
    expect(controller.presets, isEmpty);
    expect(controller.connectionPreset!.name, preset.name);
    expect(tester.widget<DropdownButton<Object>>(dropdown).value, -2);
    expect(
      find.textContaining('Requested model: selected-model'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
