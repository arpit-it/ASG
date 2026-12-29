// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/conversation_mode.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/prototype_review_evidence.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/views/model_chat.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dashboard_build_status_test.dart' as build;
import 'planning_conversation_test.dart'
    show
        project,
        ControlledRecords,
        PlanningProvider,
        tick,
        chat,
        checkpointStream;
import 'initial_request_live_readiness_test.dart' show readyLiveMetadataClient;
import 'live_model_config.dart';
import 'streaming_model_test.dart' show frame;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('evidence distinguishes fallback, saved, stale and corrupt records without writes', () async {
    final records = ControlledRecords();
    final evidence = PrototypeReviewEvidence(records);
    Map<String, dynamic> read() =>
        jsonDecode(evidence.load(project)) as Map<String, dynamic>;
    expect(read()['applicationStatus'], 'unsaved starter fallback');
    expect(read()['savedBuildState'], 'none');
    expect(records.writes, 0);
    await ApplicationStore(records)
        .save(project.id, const ApplicationSnapshot(build.definition, [], 7));
    await SourceGenerationStore(records)
        .save(project.id, build.outcome(project, SourceGenerationPhase.ready));
    final before = Map.of(records.values);
    expect(read()['applicationStatus'], 'saved prototype');
    expect(read()['revision'], 7);
    expect(read()['definition'], build.definition.toJson());
    expect(read()['savedBuildState'], 'passed');
    expect(read()['savedBuildInputMatch'], 'current');
    final changed = StudioProject(
      id: project.id,
      name: project.name,
      description: 'New requirements',
      type: project.type,
      platforms: project.platforms,
      location: project.location,
    );
    expect(
      jsonDecode(evidence.load(changed))['savedBuildInputMatch'],
      'outdated',
    );
    expect(records.values, before);
    expect(records.writes, 2);
    records.values['studio.application.v1.${project.id}'] = 'broken';
    expect(read()['applicationStatus'], startsWith('unreadable'));
    expect(read().containsKey('definition'), false);
    expect(read()['savedBuildState'], 'passed');
    expect(read()['savedBuildInputMatch'], 'unknown');
    records.values['studio.generation.v1.${project.id}'] = '{}';
    expect(read()['savedBuildState'], 'unavailable');
    expect(records.writes, 2);
  });

  test(
    'large definitions are omitted explicitly and never partially presented',
    () async {
      final records = ControlledRecords();
      final definition = AppDefinition(
        title: 'Large',
        theme: 'green',
        elements: [
          for (var i = 0; i < 5; i++)
            AppElement(id: 'text$i', kind: ElementKind.text, label: 'x' * 4000),
        ],
      );
      await ApplicationStore(records)
          .save(project.id, ApplicationSnapshot(definition, [], 2));
      final evidence = PrototypeReviewEvidence(records).load(project);
      final data = jsonDecode(evidence) as Map<String, dynamic>;
      expect(data['applicationStatus'], 'saved prototype');
      expect(
        data['definitionStatus'],
        contains('exceeds review context limit'),
      );
      expect(data.containsKey('definition'), false);
      expect(evidence.length, lessThan(1500));
      expect(records.writes, 1);
    },
  );

  test('review reads fresh evidence on every request and persists labeled reports only', () async {
    final records = ControlledRecords();
    var provider = PlanningProvider();
    final controller = ChatController(
      project,
      openStore: () async => ConversationStore(records),
      createProvider: (_) => provider,
    );
    addTearDown(controller.dispose);
    await controller.load();
    controller.selectMode(ConversationMode.review);
    var sending = controller.send('Does this implement weekly filtering?');
    await tick();
    expect(provider.prompt, contains('Requirement coverage'));
    expect(provider.prompt, contains('unsaved starter fallback'));
    expect(provider.prompt, contains('Track weekly tasks'));
    expect(provider.prompt, contains('no file or command tools'));
    controller.selectMode(ConversationMode.plan);
    expect(controller.mode, ConversationMode.review);
    provider.events.add(
      const GenerationEvent.text('Gaps: no weekly filter evidence.'),
    );
    await provider.events.close();
    await sending;
    expect(controller.error, isNull);
    expect(controller.messages.first.content, startsWith('[Review request]'));
    expect(
      controller.messages.last.content,
      ConversationMode.review.labelResponse('Gaps: no weekly filter evidence.'),
    );
    expect(records.values.keys, ['studio.chat.v1.planning']);
    await ApplicationStore(records)
        .save(project.id, const ApplicationSnapshot(build.definition, [], 8));
    final application = records.values['studio.application.v1.planning'];
    provider = PlanningProvider();
    sending = controller.send('Review again');
    await tick();
    expect(provider.prompt, contains('"revision":8'));
    expect(provider.prompt, contains('"title":"App"'));
    provider.events.add(const GenerationEvent.text('Updated advisory report'));
    await provider.events.close();
    await sending;
    expect(records.values['studio.application.v1.planning'], application);
    final reopened = chat(records, PlanningProvider());
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.mode, ConversationMode.discuss);
    expect(reopened.messages.last.content, controller.messages.last.content);
  });

  testWidgets(
    'Review selector and advisory report work with keyboard and enlarged text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final provider = PlanningProvider();
      final controller = chat(ControlledRecords(), provider);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: ModelChat(project: project, controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Review'));
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('No source inspection or new checks'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'Review requirements');
      await tester.ensureVisible(find.byTooltip('Send'));
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      provider.events.add(
        const GenerationEvent.text('Requirement coverage: incomplete'),
      );
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(find.textContaining('[Advisory prototype review'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  const unverifiedModel = 'Prototype review response model was not verified.';

  Stream<List<int>> suppliedReview(String? model) async* {
    for (final text in ['A counter ', 'does not track weekly tasks.']) {
      yield utf8.encode(
        frame('message', {
          'model': ?model,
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

  Future<void> exerciseReview({
    bool live = false,
    String? suppliedModel = liveModelId,
  }) async {
    final root = await Directory.systemTemp.createTemp('asg-review-reopen-');
    addTearDown(() => root.delete(recursive: true));
    final path = '${root.path}/studio.db';
    final preferences = await SharedPreferences.getInstance();
    const question =
        'Briefly review whether the supplied counter prototype satisfies weekly task tracking. Use one short line per section.';
    final mismatch =
        !live && suppliedModel != null && suppliedModel != liveModelId;
    final expected = <String, String>{};
    var requests = 0;
    String? responseModel;
    late String advisory;
    for (final reopen in [false, true]) {
      final db = await databaseFactoryIo.openDatabase(path);
      try {
        final records = await StudioDatabase.migrate(db, preferences);
        if (!reopen) {
          await selectLiveModel(
            records,
            createMetadataClient: live ? null : readyLiveMetadataClient,
          );
          await StudioStore(records).save([project]);
          await ApplicationStore(records).save(
            project.id,
            const ApplicationSnapshot(build.definition, [], 3),
          );
          for (final key in [
            'studio.localModel.v1',
            'studio.projects.v1',
            'studio.application.v1.planning',
          ]) {
            expected[key] = records.getString(key)!;
          }
        }
        final saved = StudioStore(records).load().single;
        expect(saved.id, project.id);
        final controller = ChatController(
          saved,
          openStore: () async => ConversationStore(records),
          createProvider: (config) {
            requests++;
            if (reopen || requests != 1) {
              throw StateError('Unexpected Review replay');
            }
            expect(config.model, liveModelId);
            return LocalModelProvider.chat(
              config,
              client: live
                  ? null
                  : checkpointStream(suppliedReview(suppliedModel)),
            );
          },
        );
        try {
          await controller.load();
          expect(controller.error, isNull);
          expect(controller.mode, ConversationMode.discuss);
          if (!reopen) {
            controller.selectMode(ConversationMode.review);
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
            responseModel =
                controller.messages.last.modelRequest?.responseModel;
            if (mismatch) {
              // The transport rejects the wrong model before exposing its text.
              expect(controller.error, contains('model ID'));
              expect(drafts, isEmpty);
              expect(responseModel, isNull);
            } else {
              expect(controller.error, isNull);
              expect(drafts.length, greaterThan(1));
              if (!live) expect(responseModel, suppliedModel);
              advisory = ConversationMode.review.labelResponse(
                drafts.last.trim(),
              );
              expect(advisory.toLowerCase(), contains('counter'));
              expect(advisory.toLowerCase(), contains('task'));
            }
            const chatKey = 'studio.chat.v1.planning';
            expected[chatKey] = records.getString(chatKey)!;
          }
          expect(requests, 1);
          expect(controller.messages, hasLength(mismatch ? 1 : 2));
          expect(controller.messages.first.role, 'user');
          expect(
            controller.messages.first.content,
            '[Review request]\n$question',
          );
          if (!mismatch) {
            final report = controller.messages.last;
            expect(report.role, 'assistant');
            expect(report.content == advisory, isTrue);
            expect(report.content, startsWith('[Advisory prototype review'));
            expect(report.planContext, isNull);
            expect(report.modelRequest?.checkpointChat, isTrue);
            expect(report.modelRequest?.model, liveModelId);
            expect(report.modelRequest?.responseModel, responseModel);
          }
          expect(controller.hasUnsavedResponse, isFalse);
          expect(controller.latestPlan, isNull);
          expect(controller.planApproved, isFalse);
          // Review may only add the conversation. Reopening must change nothing.
          final rows = await StoreRef<String, String>('records').find(db);
          expect(rows.map((row) => row.key), unorderedEquals(expected.keys));
          for (final row in rows) {
            expect(row.value == expected[row.key], isTrue, reason: row.key);
          }
        } finally {
          controller.dispose();
        }
      } finally {
        await db.close();
      }
    }
    if (responseModel != liveModelId) throw StateError(unverifiedModel);
  }

  test('prototype review accepts a reopened report with the exact model', () {
    return exerciseReview();
  });

  for (final model in [null, 'other-model']) {
    test(
      model == null
          ? 'prototype review refuses valid text without a response model'
          : 'prototype review refuses a different response model after reopen',
      () async {
        await expectLater(
          exerciseReview(suppliedModel: model),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              unverifiedModel,
            ),
          ),
        );
      },
    );
  }

  test(
    'real Qwen review streams an advisory report from supplied prototype',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      await exerciseReview(live: true);
    },
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
