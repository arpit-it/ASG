// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/model_chat.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ask_controller_test.dart' show AskRecords, AskProvider, tick;
import 'chat_diagnostics_test.dart' show project;

class _PendingHistory extends AskRecords implements ProjectChatHistoryStorage {
  final started = Completer<void>();
  final finish = Completer<void>();

  @override
  Future<void> refreshProjectChatHistory(String key) {
    started.complete();
    return finish.future;
  }
}

class AtomicChatRecords extends AskRecords implements ConditionalRecordStorage {
  Future<void> Function()? beforeCommit;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    writes++;
    await gate?.future;
    await beforeCommit?.call();
    if (writes == failWrite ||
        expected.entries.any((entry) => values[entry.key] != entry.value)) {
      throw StateError('Conversation publication refused.');
    }
    authorize();
    values.addAll(updates);
  }
}

const preset = ModelConnectionPreset(
  name: 'Local coding',
  config: LocalModelConfig(model: 'selected', chatOutputTokens: 512),
);
const other = StudioProject(
  id: 'other',
  name: 'Other',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
Future<ChatController> open(
  AskRecords records, {
  StudioProject target = project,
  AskProvider Function(LocalModelConfig)? provider,
}) async {
  final c = ChatController(
    target,
    openStore: () async => ConversationStore(records),
    createProvider:
        provider ??
        (_) => AskProvider()
          ..stream.add('answer')
          ..stream.close(),
  );
  await c.load();
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'stale conversation refuses prompt before a provider is created',
    () async {
      final records = AtomicChatRecords();
      var providers = 0;
      final controller = await open(
        records,
        provider: (_) {
          providers++;
          return AskProvider()
            ..stream.add('answer')
            ..stream.close();
        },
      );
      addTearDown(controller.dispose);
      await ConversationStore(records).save(project.id, const [
        ChatMessage(role: 'user', content: 'Competing question'),
        ChatMessage(role: 'assistant', content: 'Competing answer'),
      ]);
      final competing = Map.of(records.values);
      expect(await controller.send('Stale question'), false);
      expect(providers, 0);
      expect(controller.messages, isEmpty);
      expect(controller.hasUnsavedResponse, false);
      expect(records.values, competing);
      expect(controller.error, contains('reopen'));
      await controller.load();
      expect(await controller.send('Fresh question'), true);
      expect(providers, 1);
      expect(
        ConversationStore(records).load(project.id).map((m) => m.content),
        ['Competing question', 'Competing answer', 'Fresh question', 'answer'],
      );
    },
  );

  test('competing conversation survives late answer and save retry', () async {
    final records = AtomicChatRecords();
    final provider = AskProvider();
    var providers = 0;
    final controller = await open(
      records,
      provider: (_) {
        providers++;
        return provider;
      },
    );
    addTearDown(controller.dispose);
    final pending = controller.send('Original question');
    await tick();
    expect(provider.prompts, hasLength(1));
    await ConversationStore(records).save(project.id, [
      ...ConversationStore(records).load(project.id),
      const ChatMessage(role: 'user', content: 'Other question'),
      const ChatMessage(role: 'assistant', content: 'Other answer'),
    ]);
    final competing = Map.of(records.values);
    provider.stream.add('Completed original answer');
    await provider.stream.close();
    expect(await pending, true);
    expect(controller.unsavedResponse?.content, 'Completed original answer');
    expect(controller.messages, hasLength(1));
    expect(records.values, competing);
    await controller.retrySavingResponse();
    expect(controller.unsavedResponse?.content, 'Completed original answer');
    expect(records.values, competing);
    expect(providers, 1);
    expect(controller.busy, false);
    expect(controller.error, contains('copy the response'));
    // Reopening in place cannot silently discard an unsaved completed answer.
    await controller.load();
    expect(controller.unsavedResponse?.content, 'Completed original answer');
    expect(records.values, competing);
  });

  test(
    'conditional prompt admission checks the actual commit boundary',
    () async {
      final records = AtomicChatRecords();
      var providers = 0;
      final controller = await open(
        records,
        provider: (_) {
          providers++;
          return AskProvider()
            ..stream.add('unused')
            ..stream.close();
        },
      );
      addTearDown(controller.dispose);
      final key = 'studio.chat.v1.${project.id}';
      final competing = jsonEncode([
        const ChatMessage(
          role: 'user',
          content: 'Commit boundary question',
        ).toJson(),
      ]);
      records.beforeCommit = () async {
        records.values[key] = competing;
      };
      expect(await controller.send('Pending old question'), false);
      expect(providers, 0);
      expect(records.values, {key: competing});
    },
  );

  for (final boundary in ['prompt', 'response']) {
    test('native $boundary conflict preserves cold reopened history', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final root = await Directory.systemTemp.createTemp('asg-chat-conflict-');
      final path = '${root.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(path);
      ChatController? controller;
      final provider = AskProvider();
      final providerEntered = Completer<void>();
      var providers = 0;
      try {
        final native = await StudioDatabase.migrate(db, preferences);
        final store = ConversationStore(native);
        controller = ChatController(
          project,
          openStore: () async => store,
          createProvider: (_) {
            providers++;
            providerEntered.complete();
            return provider;
          },
        );
        await controller.load();
        Future<bool>? pending;
        if (boundary == 'response') {
          pending = controller.send('Accepted original question');
          await providerEntered.future.timeout(const Duration(seconds: 5));
          expect(provider.prompts, hasLength(1));
        }
        final other = await StudioDatabase.migrate(db, preferences);
        await ConversationStore(other).save(project.id, const [
          ChatMessage(role: 'user', content: 'Newer durable question'),
          ChatMessage(role: 'assistant', content: 'Newer durable answer'),
        ]);
        final expected = {
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        };
        // Original adapter still has stale cached history; only durable CAS can refuse.
        expect(
          native.getString('studio.chat.v1.${project.id}'),
          isNot(other.getString('studio.chat.v1.${project.id}')),
        );
        if (boundary == 'prompt') {
          expect(await controller.send('Old cached question'), false);
          expect(providers, 0);
        } else {
          provider.stream.add('Completed old response');
          await provider.stream.close();
          expect(await pending!, true);
          expect(controller.unsavedResponse?.content, 'Completed old response');
          await controller.retrySavingResponse();
          expect(controller.unsavedResponse?.content, 'Completed old response');
          expect(providers, 1);
        }
        // The workspace reuses its original adapter when a chat is opened
        // again. Refresh it without rebasing an already open writer.
        final fresh = ChatController(
          project,
          openStore: () async => ConversationStore(native),
          createProvider: (_) {
            providers++;
            throw StateError('Unexpected replay');
          },
        );
        try {
          await fresh.load();
          expect(fresh.ready, isTrue);
          expect(fresh.messages.map((m) => m.content), [
            'Newer durable question',
            'Newer durable answer',
          ]);
          if (boundary == 'response') {
            await controller.load();
            await controller.retrySavingResponse();
            expect(
              controller.unsavedResponse?.content,
              'Completed old response',
            );
            expect(
              controller.messages.single.content,
              'Accepted original question',
            );
          } else {
            expect(await controller.send('Still stale'), isFalse);
          }
        } finally {
          fresh.dispose();
        }
        expect({
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        }, expected);
        controller.dispose();
        await db.close();
        db = await databaseFactoryIo.openDatabase(path);
        final reopened = await StudioDatabase.migrate(db, preferences);
        expect(
          ConversationStore(reopened).load(project.id).map((m) => m.content),
          ['Newer durable question', 'Newer durable answer'],
        );
        expect({
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        }, expected);
        expect(providers, boundary == 'prompt' ? 0 : 1);
      } finally {
        if (controller != null && !controller.isDisposed) controller.dispose();
        await db.close();
        await root.delete(recursive: true);
      }
    });
  }

  test('native reopen refreshes only the selected history and never reuses stale Plan consent', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final root = await Directory.systemTemp.createTemp('asg-chat-reload-');
    addTearDown(() => root.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    addTearDown(db.close);
    final native = await StudioDatabase.migrate(db, preferences);
    final store = ConversationStore(native);
    final context = PlanApprovalStore(native).contextFor(project);
    List<ChatMessage> plan(String text) => [
      const ChatMessage(role: 'user', content: 'Plan a weekly view'),
      ChatMessage(role: 'assistant', content: text, planContext: context),
    ];
    await store.save(project.id, plan('Old draft'));
    final approvalKey = 'studio.planApproval.v1.${project.id}';
    final approval = jsonEncode({
      'messageIndex': 1,
      'content': 'Old draft',
      'context': context,
      'approved': true,
      'recordedAt': '2026-12-30T00:00:00Z',
    });
    await native.setString(approvalKey, approval);
    final controller = ChatController(
      project,
      openStore: () async => store,
      createProvider: (_) => AskProvider()
        ..stream.add('Fresh answer')
        ..stream.close(),
    );
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.planApproved, isTrue);

    final peer = ConversationStore(
      await StudioDatabase.migrate(db, preferences),
    );
    // A peer can withdraw consent without replacing the Plan. An appended
    // Discuss turn must not pair current messages with the cached grant.
    final rows = StoreRef<String, String>('records');
    await peer.save(project.id, [
      ...plan('Old draft'),
      const ChatMessage(role: 'user', content: 'New discussion'),
    ]);
    final decision = rows.record(approvalKey);
    final revoked = approval.replaceFirst(
      '"approved":true',
      '"approved":false',
    );
    await decision.put(db, revoked);
    await controller.load();
    expect(controller.messages.last.content, 'New discussion');
    expect(controller.planApproved, isFalse);
    expect(controller.hasApproval, isFalse);
    expect(controller.approvalError, isNull);
    expect(await decision.get(db), revoked);

    await decision.put(db, approval);
    await controller.load();
    expect(controller.planApproved, isTrue);
    await decision.put(db, '{PRIVATE_DECISION');
    await controller.load();
    expect(controller.ready, isTrue);
    expect(controller.messages.last.content, 'New discussion');
    expect(controller.planApproved, isFalse);
    expect(controller.canApprovePlan, isFalse);
    expect(controller.approvalError, contains('could not be loaded'));
    expect(controller.approvalError, isNot(contains('PRIVATE_DECISION')));
    expect(await decision.get(db), '{PRIVATE_DECISION');

    await decision.put(db, approval);
    await peer.save(other.id, plan('Unrelated'));
    await peer.save(project.id, plan('New draft'));
    await controller.load();
    expect(controller.latestPlan?.content, 'New draft');
    expect(controller.planApproved, isFalse);
    expect(controller.outdatedApproval, isTrue);
    expect(native.getString(approvalKey), approval);
    expect(store.load(other.id), isEmpty);
    await expectLater(
      native.refreshProjectChatHistory(approvalKey),
      throwsArgumentError,
    );
    expect(await controller.send('Fresh question'), isTrue);
    expect(controller.messages.map((m) => m.content), [
      'Plan a weekly view',
      'New draft',
      'Fresh question',
      'Fresh answer',
    ]);

    final row = StoreRef<String, String>('records')
        .record('studio.chat.v1.${project.id}');
    await row.put(db, '{PRIVATE_CORRUPT');
    await controller.load();
    expect(controller.ready, isFalse);
    expect(controller.messages, isEmpty);
    expect(controller.error, isNot(contains('PRIVATE_CORRUPT')));
    expect(await controller.send('Blocked'), isFalse);
    expect(await row.get(db), '{PRIVATE_CORRUPT');
    await row.delete(db);
    await controller.load();
    expect(controller.ready, isTrue);
    expect(controller.error, isNull);
    expect(controller.messages, isEmpty);
    expect(controller.planApproved, isFalse);
    expect(await row.get(db), isNull);
  });

  for (final dispose in [true, false]) {
    test(
      'failed chat history refresh cannot publish cached data, dispose=$dispose',
      () async {
        final records = _PendingHistory();
        final store = ConversationStore(records);
        await store.save(project.id, const [
          ChatMessage(role: 'user', content: 'Old cached question'),
        ]);
        final controller = ChatController(
          project,
          openStore: () async => store,
        );
        final pending = controller.load();
        await records.started.future.timeout(const Duration(seconds: 2));
        expect(controller.busy, isTrue);
        expect(await controller.send('Blocked'), isFalse);
        if (dispose) controller.dispose();
        records.finish.completeError(StateError('PRIVATE_DETAILS'));
        await pending;
        expect(controller.messages, isEmpty);
        expect(controller.ready, isFalse);
        expect(
          controller.error,
          dispose ? isNull : contains('could not be loaded'),
        );
        expect(controller.error, isNot(contains('PRIVATE_DETAILS')));
        expect(records.writes, 1);
        if (!dispose) controller.dispose();
      },
    );
  }

  test('project snapshot survives deletion/reopen; other projects and global default remain separate', () async {
    final r = AskRecords();
    final settings = ModelSettingsStore(r);
    await settings.savePresets([preset]);
    final configs = <LocalModelConfig>[];
    AskProvider reply(LocalModelConfig c) {
      configs.add(c);
      return AskProvider()
        ..stream.add('answer')
        ..stream.close();
    }

    var c = await open(r, provider: reply);
    await c.choosePreset(c.presets.single);
    await settings.savePresets([]);
    await settings.save(const LocalModelConfig(model: 'global-new'));
    c.dispose();
    c = await open(r, provider: reply);
    expect(c.connectionPreset!.config.model, 'selected');
    await c.send('chosen');
    expect(c.messages.last.modelRequest!.model, 'selected');
    expect(c.messages.last.modelRequest!.outputTokens, 512);
    final second = await open(r, target: other, provider: reply);
    await second.send('global');
    expect(second.connectionPreset, isNull);
    await c.choosePreset(null);
    await c.send('global now');
    expect(configs.map((c) => c.model), [
      'selected',
      'global-new',
      'global-new',
    ]);
    expect(settings.load().model, 'global-new');
    c.dispose();
    second.dispose();
  });
  test('failed write retains selection; busy excludes sends and disposal suppresses publication', () async {
    final r = AskRecords();
    await ModelSettingsStore(r).savePresets([preset]);
    final c = await open(r);
    r.failWrite = r.writes + 1;
    await c.choosePreset(c.presets.single);
    expect(c.connectionPreset, isNull);
    expect(c.error, contains('could not be confirmed'));
    r.failWrite = null;
    r.gate = Completer<void>();
    final saving = c.choosePreset(c.presets.single);
    expect(c.busy, isTrue);
    expect(c.connectionPreset, isNull);
    expect(await c.send('blocked'), isFalse);
    await c.choosePreset(null);
    c.dispose();
    r.gate!.complete();
    await saving;
    expect(c.connectionPreset, isNull);
    expect(
      ConversationStore(r).loadConnection(project.id)!.config.model,
      'selected',
    );
  });
  test('streaming and unsaved answer refuse switch; save retry keeps request metadata', () async {
    final r = AskRecords();
    await ModelSettingsStore(r).savePresets([preset]);
    final provider = AskProvider();
    var calls = 0;
    final c = await open(
      r,
      provider: (_) {
        calls++;
        return provider;
      },
    );
    await c.choosePreset(c.presets.single);
    final pending = c.send('question');
    await tick();
    await c.choosePreset(null);
    expect(c.connectionPreset, isNotNull);
    r.failWrite = r.writes + 1;
    provider.stream.add('answer');
    await provider.stream.close();
    await pending;
    expect(c.hasUnsavedResponse, isTrue);
    await c.choosePreset(null);
    expect(c.connectionPreset, isNotNull);
    r.failWrite = null;
    await c.retrySavingResponse();
    expect(calls, 1);
    expect(c.messages.last.modelRequest!.model, 'selected');
    c.dispose();
  });
  test('corruption refuses requests and overwrites; stale screen refuses silent rerouting', () async {
    final r = AskRecords();
    final store = ConversationStore(r);
    final key = '${ConversationStore.selectionPrefix}${project.id}';
    for (final raw in [
      '{broken',
      '{}',
      '{"version":1.0,"preset":null}',
      '{"version":1,"preset":{}}',
      '{"version":1,"preset":null,"extra":1}',
      ' ' * 8193,
    ]) {
      r.values[key] = raw;
      final c = await open(r);
      expect(c.ready, isTrue);
      expect(c.connectionError, isNotNull);
      expect(await c.send('blocked'), isFalse);
      await c.choosePreset(null);
      expect(r.values[key], raw);
      c.dispose();
    }
    r.values.remove(key);
    final c = await open(r);
    await store.saveConnection(project.id, preset, expected: null);
    expect(await c.send('stale'), isFalse);
    expect(c.error, contains('reopen'));
    await expectLater(
      store.saveConnection(project.id, null, expected: null),
      throwsStateError,
    );
    c.dispose();
  });
  test(
    'actual HTTP selected endpoint and payload agree with saved provenance',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final payload = Completer<Map<String, dynamic>>();
      server.listen((request) async {
        payload.complete(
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
      final r = AskRecords();
      await ModelSettingsStore(r).savePresets([
        ModelConnectionPreset(
          name: 'Loopback',
          config: LocalModelConfig(
            baseUrl: 'http://127.0.0.1:${server.port}/v1',
            model: 'http-selected',
            chatOutputTokens: 512,
          ),
        ),
      ]);
      final c = ChatController(
        project,
        openStore: () async => ConversationStore(r),
      );
      try {
        await c.load();
        await c.choosePreset(c.presets.single);
        await c.send('question');
        final sent = await payload.future.timeout(const Duration(seconds: 5));
        expect(sent['model'], 'http-selected');
        expect(sent['max_tokens'], 512);
        expect(c.messages.last.modelRequest!.model, sent['model']);
      } finally {
        c.dispose();
        await server.close(force: true);
        HttpOverrides.global = previous;
      }
    },
  );
  test(
    'native reopen isolates corrupt connection and preserves raw data',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final dir = await Directory.systemTemp.createTemp('asg-chat-selection-');
      final path = '${dir.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(path);
      final key = '${ConversationStore.selectionPrefix}${project.id}';
      try {
        var records = await StudioDatabase.migrate(db, prefs);
        await ConversationStore(records)
            .saveConnection(project.id, preset, expected: null);
        await db.close();
        db = await databaseFactoryIo.openDatabase(path);
        records = await StudioDatabase.migrate(db, prefs);
        expect(
          ConversationStore(records).loadConnection(project.id)!.config.model,
          'selected',
        );
        await StoreRef<String, String>('records')
            .record(key)
            .put(db, '{broken');
        await db.close();
        db = await databaseFactoryIo.openDatabase(path);
        records = await StudioDatabase.migrate(db, prefs);
        expect(
          () => ConversationStore(records).loadConnection(project.id),
          throwsFormatException,
        );
        await expectLater(
          ConversationStore(records)
              .saveConnection(project.id, null, expected: null),
          throwsFormatException,
        );
        await ModelSettingsStore(records)
            .save(const LocalModelConfig(model: 'unrelated'));
        expect(ConversationStore(records).loadConnection(other.id), isNull);
        expect(
          await StoreRef<String, String>('records').record(key).get(db),
          '{broken',
        );
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );
  testWidgets('a failed project load has no selected destination', (
    tester,
  ) async {
    final c = ChatController(
      project,
      openStore: () async => throw StateError('Unavailable'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ModelChat(project: project, controller: c),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No connection loaded'), findsOneWidget);
    expect(find.text('Global model settings'), findsNothing);
    expect(find.byKey(const ValueKey('projectChatConnection')), findsNothing);
  });

  testWidgets(
    'an unreadable project connection does not imply global routing',
    (tester) async {
      final records = AskRecords();
      final key = '${ConversationStore.selectionPrefix}${project.id}';
      records.values[key] = '{broken';
      final chat = await open(records);
      await tester.pumpWidget(
        MaterialApp(
          home: ModelChat(project: project, controller: chat),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Project advisory-chat connection'));
      await tester.tap(find.text('Project advisory-chat connection'));
      await tester.pumpAndSettle();
      expect(chat.connectionError, isNotNull);
      expect(find.textContaining('could not be loaded'), findsWidgets);
      expect(find.textContaining('use current global settings'), findsNothing);
      expect(find.byKey(const ValueKey('projectChatConnection')), findsNothing);
      expect(find.textContaining('Chat server'), findsNothing);
      expect(records.values[key], '{broken');
      expect(records.writes, 0);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('320px 2x selector handles reselection and preset removal', (
    tester,
  ) async {
    final r = AskRecords();
    await ModelSettingsStore(r).savePresets([preset]);
    final c = await open(r);
    tester.view.physicalSize = const Size(320, 700);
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
        home: ModelChat(project: project, controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('projectChatConnectionSettings')),
    );
    await tester.tap(find.text('Project advisory-chat connection'));
    await tester.pumpAndSettle();
    final dropdown = find.byKey(const ValueKey('projectChatConnection'));
    Future<void> selectCoding() async {
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Local coding').last);
      await tester.pumpAndSettle();
      expect(c.connectionPreset, isNotNull);
    }

    await selectCoding();
    const replacement = ModelConnectionPreset(
      name: 'Local coding',
      config: LocalModelConfig(
        model: 'selected',
        chatOutputTokens: 512,
        baseUrl: 'http://127.0.0.1:9123/private-path',
      ),
    );
    await ModelSettingsStore(r).savePresets([replacement]);
    final saved = Map.of(r.values);
    final writes = r.writes;
    c.refreshPresets();
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Chat server http://127.0.0.1:8765'),
      findsOneWidget,
    );
    expect(find.textContaining('Choose the preset again'), findsOneWidget);
    expect(find.textContaining('9123'), findsNothing);
    expect(r.values, saved);
    expect(r.writes, writes);
    r.values[ModelSettingsStore.presetsKey] = '{broken';
    c.refreshPresets();
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Could not compare saved presets'),
      findsOneWidget,
    );
    expect(find.textContaining('missing from'), findsNothing);
    expect(r.writes, writes);
    r.values.addAll(saved);
    c.refreshPresets();
    await tester.pumpAndSettle();
    await selectCoding();
    expect(
      find.textContaining('Chat server http://127.0.0.1:9123'),
      findsOneWidget,
    );
    expect(find.textContaining('private-path'), findsNothing);
    expect(find.textContaining('Choose the preset again'), findsNothing);
    expect(
      ConversationStore(r).loadConnection(project.id)!.config.baseUrl,
      replacement.config.baseUrl,
    );
    await ModelSettingsStore(r).savePresets([]);
    c.refreshPresets();
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<Object>>(dropdown).value, -2);
    expect(
      find.textContaining('missing from the last loaded list'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Chat server http://127.0.0.1:9123'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Global model settings').last);
    await tester.pumpAndSettle();
    expect(c.connectionPreset, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
