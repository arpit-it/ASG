// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/views/model_chat.dart';
import 'package:asg/views/project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'initial_request_live_readiness_test.dart' show readyLiveMetadataClient;
import 'live_model_config.dart';
import 'streaming_model_test.dart' show frame;

http.Client checkpointStream(Stream<List<int>> body) =>
    MockClient.streaming((request, requestBody) async {
      final payload = jsonDecode(await utf8.decoder.bind(requestBody).join());
      expect(payload['stream'], isTrue);
      expect(payload, isNot(contains('max_tokens')));
      expect(payload, isNot(contains('max_completion_tokens')));
      expect(request.headers['x-asg-chat-context'], 'checkpoint');
      return http.StreamedResponse(
        body,
        200,
        headers: {
          'content-type': 'text/event-stream',
          'x-asg-chat-context': 'checkpoint',
        },
      );
    });

const project = StudioProject(
  id: 'planning',
  name: 'Planner',
  description: 'Track weekly tasks',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);

class PlanningProvider implements StreamingModelProvider {
  final events = StreamController<GenerationEvent>();
  String? prompt;
  bool cancelled = false;
  @override
  Stream<GenerationEvent> generateEvents(String value) {
    prompt = value;
    return events.stream;
  }

  @override
  Stream<String> generate(String value) =>
      generateEvents(value).map((e) => e.text);
  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}

class ControlledRecords implements RecordStorage {
  final values = <String, String>{};
  int writes = 0;
  int? failWrite;
  Completer<void>? gate;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    await gate?.future;
    if (writes == failWrite) return false;
    values[key] = value;
    return true;
  }
}

Future<void> tick() => Future<void>.delayed(Duration.zero);
ChatController chat(RecordStorage records, PlanningProvider provider) =>
    ChatController(
      project,
      openStore: () async => ConversationStore(records),
      createProvider: (_) => provider,
    );

enum _PlanStep { draft, reopen, approved, revoked }

Stream<List<int>> _starterReply() async* {
  for (final text in [
    'Acceptance criteria: verify the starter.\n',
    BuildPlan.starterContract,
  ]) {
    yield utf8.encode(
      frame('message', {
        'model': liveModelId,
        'choices': [
          {
            'delta': {'content': text},
          },
        ],
      }),
    );
  }
  yield utf8.encode('data: [DONE]\n\n');
}

Future<void> _verifyPlanReopen({required bool live}) async {
  final root = await Directory.systemTemp.createTemp('asg-plan-reopen-');
  addTearDown(() => root.delete(recursive: true));
  final preferences = await SharedPreferences.getInstance();
  final path = '${root.path}/plan.db';
  const question =
      'Explicitly plan only generating and verifying the fixed Flutter web MVC starter from the saved prototype. Include the exact asg-build contract supplied in your instructions. Do not plan custom source edits or a weekly view. Keep prose concise.';
  var requests = 0;
  late String draft;
  late String storedChat;
  for (final step in _PlanStep.values) {
    final db = await databaseFactoryIo.openDatabase(path);
    try {
      final records = await StudioDatabase.migrate(db, preferences);
      if (step == _PlanStep.draft) {
        await selectLiveModel(
          records,
          createMetadataClient: live ? null : readyLiveMetadataClient,
        );
        await StudioStore(records).save([project]);
      }
      final saved = StudioStore(records).load().single;
      final controller = ChatController(
        saved,
        openStore: () async => ConversationStore(records),
        createProvider: (config) {
          requests++;
          if (step != _PlanStep.draft || requests != 1) {
            throw StateError('Unexpected Plan replay');
          }
          return LocalModelProvider.chat(
            config,
            client: live ? null : checkpointStream(_starterReply()),
          );
        },
      );
      try {
        await controller.load();
        expect(controller.mode, ConversationMode.discuss);
        if (step == _PlanStep.draft) {
          controller.selectMode(ConversationMode.plan);
          final drafts = <String>{};
          controller.addListener(() {
            if (controller.draftResponse.isNotEmpty) {
              drafts.add(controller.draftResponse);
            }
          });
          expect(
            await controller.send(question),
            isTrue,
            reason: controller.error,
          );
          expect(controller.error, isNull);
          expect(
            controller.messages.last.modelRequest?.responseModel,
            liveModelId,
          );
          expect(drafts.length, greaterThan(1));
          draft = controller.messages.last.content;
          expect(draft, startsWith('[Plan draft — not approved]'));
          expect(draft.toLowerCase(), contains('acceptance'));
          expect(BuildPlan.parse(draft).tasks, hasLength(4));
          storedChat = records.getString('studio.chat.v1.planning')!;
        }
        expect(controller.messages, hasLength(2));
        expect(controller.messages.first.content, '[Plan request]\n$question');
        final reply = controller.messages.last;
        expect(reply.content == draft, isTrue);
        expect(reply.modelRequest?.checkpointChat, isTrue);
        expect(reply.modelRequest?.model, liveModelId);
        expect(reply.modelRequest?.responseModel, liveModelId);
        expect(controller.latestPlan?.content == draft, isTrue);
        expect(controller.planApproved, step == _PlanStep.approved);
        expect(controller.approvalError, isNull);
        final keys = (await StoreRef<String, String>('records').find(db))
            .map((row) => row.key);
        expect(
          keys,
          unorderedEquals([
            'studio.localModel.v1',
            'studio.projects.v1',
            'studio.chat.v1.planning',
            if (step == _PlanStep.approved || step == _PlanStep.revoked)
              'studio.planApproval.v1.planning',
          ]),
        );
        // Consent is limited to this draft in a disposable database. No
        // operation consent or generation host is provided by this test.
        if (step == _PlanStep.reopen || step == _PlanStep.approved) {
          final approve = step == _PlanStep.reopen;
          await controller.setPlanApproval(approve);
          expect(controller.error, isNull);
          expect(controller.planApproved, approve);
        }
        expect(
          records.getString('studio.chat.v1.planning') == storedChat,
          isTrue,
        );
        expect(requests, 1);
      } finally {
        controller.dispose();
      }
    } finally {
      await db.close();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Plan provenance and consent survive native reopen without replay', () {
    return _verifyPlanReopen(live: false);
  });
  test(
    'real local Qwen planning streams and saves a valid starter task contract',
    () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        await _verifyPlanReopen(live: true);
      } finally {
        HttpOverrides.global = previousOverrides;
      }
    },
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'Plan streams labeled drafts, preserves history and cannot enable tools',
    () async {
      final records = ControlledRecords();
      final store = ConversationStore(records);
      await store.save(project.id, [
        const ChatMessage(role: 'user', content: 'Legacy question'),
      ]);
      await ApplicationStore(records).save(
        project.id,
        ApplicationSnapshot(ApplicationStore(records).starter(project), [], 3),
      );
      final applicationBefore =
          records.values['studio.application.v1.planning'];
      final provider = PlanningProvider();
      final controller = chat(records, provider);
      await controller.load();
      controller.selectMode(ConversationMode.build);
      expect(controller.mode, ConversationMode.discuss);
      controller.selectMode(ConversationMode.plan);
      final sending = controller.send('Plan a weekly view');
      await tick();
      expect(provider.prompt, contains('Acceptance criteria'));
      expect(provider.prompt, contains('Feasibility and dependencies'));
      expect(provider.prompt, contains('Track weekly tasks'));
      expect(provider.prompt, contains('Legacy question'));
      expect(provider.prompt, contains('no file or command tools'));
      controller.selectMode(ConversationMode.discuss);
      expect(controller.mode, ConversationMode.plan);
      expect(await controller.send('Duplicate'), false);
      provider.events.add(
        const GenerationEvent.text('Requirements\nWeekly view.'),
      );
      await tick();
      expect(controller.draftResponse, contains('Weekly view'));
      expect(store.load(project.id), hasLength(2));
      await provider.events.close();
      expect(await sending, true);
      expect(
        store.load(project.id).last.content,
        startsWith('[Plan draft — not approved]'),
      );
      expect(controller.busy, false);
      expect(provider.cancelled, true);
      expect(
        records.values['studio.application.v1.planning'],
        applicationBefore,
      );
      expect(
        records.values.keys,
        unorderedEquals([
          'studio.chat.v1.planning',
          'studio.application.v1.planning',
        ]),
      );
      final reopened = chat(records, PlanningProvider());
      await reopened.load();
      expect(reopened.mode, ConversationMode.discuss);
      expect(reopened.messages.last.content, controller.messages.last.content);
      reopened.dispose();
      controller.dispose();
    },
  );

  test('Discuss prompt stays distinct after switching from Plan', () async {
    final provider = PlanningProvider();
    final controller = chat(ControlledRecords(), provider);
    await controller.load();
    controller.selectMode(ConversationMode.plan);
    controller.selectMode(ConversationMode.discuss);
    final sending = controller.send('Clarify tasks');
    await tick();
    expect(provider.prompt, startsWith('Discuss requirements'));
    provider.events.add(const GenerationEvent.text('What tasks?'));
    await provider.events.close();
    await sending;
    expect(controller.messages.last.content, 'What tasks?');
    controller.dispose();
  });

  test('cancel before initial save completes never starts inference', () async {
    final records = ControlledRecords()..gate = Completer<void>();
    final provider = PlanningProvider();
    final controller = chat(records, provider);
    await controller.load();
    controller.selectMode(ConversationMode.plan);
    final sending = controller.send('Plan');
    controller.cancelGeneration();
    records.gate!.complete();
    expect(await sending, true);
    expect(provider.prompt, isNull);
    expect(controller.messages.single.role, 'user');
    expect(controller.busy, false);
    controller.dispose();
  });

  test('cancel and dispose never persist streamed partial plans', () async {
    for (final dispose in [false, true]) {
      final records = ControlledRecords();
      final provider = PlanningProvider();
      final controller = chat(records, provider);
      await controller.load();
      controller.selectMode(ConversationMode.plan);
      final sending = controller.send('Plan');
      await tick();
      provider.events.add(const GenerationEvent.text('Partial'));
      await tick();
      if (dispose) {
        controller.dispose();
      } else {
        controller.cancelGeneration();
      }
      await provider.events.close();
      await sending;
      expect(ConversationStore(records).load(project.id).single.role, 'user');
      expect(controller.busy, false);
      if (!dispose) controller.dispose();
    }
  });

  test(
    'failed writes retain input or saved request without publishing a draft',
    () async {
      for (final failure in [1, 2]) {
        final records = ControlledRecords()..failWrite = failure;
        final provider = PlanningProvider();
        final controller = chat(records, provider);
        await controller.load();
        controller.selectMode(ConversationMode.plan);
        final sending = controller.send('Plan');
        await tick();
        if (failure == 2) {
          provider.events.add(const GenerationEvent.text('Draft'));
          await provider.events.close();
        }
        expect(await sending, failure == 2);
        expect(controller.messages, hasLength(failure - 1));
        expect(controller.error, contains('could not be saved'));
        expect(controller.busy, false);
        controller.dispose();
      }
    },
  );

  test('empty/error model results leave only the saved request', () async {
    for (final fail in [false, true]) {
      final records = ControlledRecords();
      final provider = PlanningProvider();
      final controller = chat(records, provider);
      await controller.load();
      controller.selectMode(ConversationMode.plan);
      final sending = controller.send('Plan');
      await tick();
      if (fail) provider.events.addError(StateError('Offline'));
      await provider.events.close();
      await sending;
      expect(controller.error, contains('model request failed'));
      expect(controller.error, isNot(contains('Offline')));
      expect(controller.messages.single.role, 'user');
      expect(controller.busy, false);
      controller.dispose();
    }
  });

  test('planning history survives real native database close/reopen', () async {
    final temp = await Directory.systemTemp.createTemp('asg-plan-');
    try {
      final path = '${temp.path}/plan.db';
      var db = await databaseFactoryIo.openDatabase(path);
      final prefs = await SharedPreferences.getInstance();
      var records = await StudioDatabase.migrate(db, prefs);
      final provider = PlanningProvider();
      final controller = chat(records, provider);
      await controller.load();
      controller.selectMode(ConversationMode.plan);
      final sending = controller.send('Plan a weekly view');
      await tick();
      provider.events.add(
        const GenerationEvent.text('Requirements\nWeekly view'),
      );
      await provider.events.close();
      await sending;
      controller.dispose();
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      records = await StudioDatabase.migrate(db, prefs);
      expect(
        ConversationStore(records).load(project.id).last.content,
        '[Plan draft — not approved]\nRequirements\nWeekly view',
      );
      await db.close();
    } finally {
      await temp.delete(recursive: true);
    }
  });

  testWidgets(
    'selector, streamed draft and mode locking work on a narrow screen',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final provider = PlanningProvider();
      final controller = chat(ControlledRecords(), provider);
      await tester.pumpWidget(
        MaterialApp(
          home: ModelChat(project: project, controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Plan'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('requires separate operation consent'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'Plan a weekly view');
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(
        tester
            .widget<SegmentedButton<ConversationMode>>(
              find.byType(SegmentedButton<ConversationMode>),
            )
            .onSelectionChanged,
        isNull,
      );
      provider.events.add(
        const GenerationEvent.text('Requirements: weekly view'),
      );
      await tester.pump();
      expect(find.text('Requirements: weekly view'), findsOneWidget);
      await provider.events.close();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.textContaining('[Plan draft — not approved]'),
        180,
        scrollable: find
            .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(
        find.textContaining('[Plan draft — not approved]'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('workspace opens and returns from Discuss, plan and review', (
    tester,
  ) async {
    final records = ControlledRecords();
    final controller = AppWorkspaceController(
      project,
      openStore: () async => ApplicationStore(records),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ProjectWorkspace(project: project, controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Discuss, plan and review'));
    await tester.pumpAndSettle();
    expect(find.byType(ModelChat), findsOneWidget);
    await tester.tap(find.text('Plan'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ProjectWorkspace), findsOneWidget);
    expect(controller.revision, 1);
    expect(records.writes, 0);
    expect(tester.takeException(), isNull);
  });
  for (final finalSave in [false, true]) {
    testWidgets(
      'Back waits for ${finalSave ? 'final response' : 'initial request'} commit and reopen retains it',
      (tester) async {
        final records = ControlledRecords();
        final provider = PlanningProvider();
        ChatController? active;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) {
                      active = chat(records, provider);
                      return ModelChat(project: project, controller: active);
                    },
                  ),
                ),
                child: const Text('Open conversation'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open conversation'));
        await tester.pumpAndSettle();
        active!.selectMode(ConversationMode.plan);
        if (!finalSave) records.gate = Completer<void>();
        final sending = active!.send('Keep this plan');
        await tester.pump();
        if (finalSave) {
          records.gate = Completer<void>();
          provider.events.add(
            const GenerationEvent.text('Requirements: preserved'),
          );
          unawaited(provider.events.close());
          await tester.pump();
          expect(active!.phase, GenerationPhase.applying);
          expect(find.text('Saving response…'), findsWidgets);
          active!.cancelGeneration();
          expect(active!.cancelled, false);
        }
        final back = tester.widget<IconButton>(
          find.byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == 'Back',
          ),
        );
        expect(back.onPressed, isNull);
        await Navigator.of(tester.element(find.byType(ModelChat))).maybePop();
        await tester.pump();
        expect(find.byType(ModelChat), findsOneWidget);
        records.gate!.complete();
        await tester.pump();
        if (!finalSave) {
          provider.events.add(
            const GenerationEvent.text('Requirements: preserved'),
          );
          unawaited(provider.events.close());
        }
        await tester.pumpAndSettle();
        expect(await sending, true);
        expect(active!.messages, hasLength(2));
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Open conversation'), findsOneWidget);
        await tester.tap(find.text('Open conversation'));
        await tester.pumpAndSettle();
        expect(active!.messages, hasLength(2));
        expect(
          active!.messages.last.content,
          contains('Requirements: preserved'),
        );
        expect(active!.mode, ConversationMode.discuss);
        expect(records.writes, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Plan scrolls on a small screen with enlarged text and keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = chat(ControlledRecords(), PlanningProvider());
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(1.5),
              viewInsets: const EdgeInsets.only(bottom: 250),
            ),
            child: child!,
          ),
          home: ModelChat(project: project, controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Plan'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'A short plan');
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'A short plan',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
