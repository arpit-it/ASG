// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/conversation_mode.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/views/model_chat.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'planning_conversation_test.dart'
    show project, ControlledRecords, PlanningProvider, tick, chat;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final mode in [
    ConversationMode.discuss,
    ConversationMode.plan,
    ConversationMode.review,
  ]) {
    test('${mode.label} save retry retains output without inference', () async {
      final records = ControlledRecords()..failWrite = 2;
      final provider = PlanningProvider();
      var calls = 0;
      final controller = ChatController(
        project,
        openStore: () async => ConversationStore(records),
        createProvider: (_) {
          calls++;
          return provider;
        },
      );
      addTearDown(controller.dispose);
      await controller.load();
      controller.selectMode(mode);
      final sending = controller.send('Request');
      await tick();
      provider.events.add(const GenerationEvent.text('Complete response'));
      await provider.events.close();
      expect(await sending, true);
      expect(controller.messages, hasLength(1));
      expect(
        controller.unsavedResponse!.content,
        mode.labelResponse('Complete response'),
      );
      expect(ConversationStore(records).load(project.id), hasLength(1));
      expect(await controller.send('Must not run'), false);
      controller.selectMode(
        mode == ConversationMode.plan
            ? ConversationMode.discuss
            : ConversationMode.plan,
      );
      expect(controller.mode, mode);
      await controller.load();
      expect(controller.hasUnsavedResponse, true);
      records.failWrite = 3;
      await controller.retrySavingResponse();
      expect(controller.hasUnsavedResponse, true);
      expect(controller.error, contains('could not be saved'));
      records.gate = Completer<void>();
      final retry = controller.retrySavingResponse();
      expect(controller.busy, true);
      expect(controller.phase, GenerationPhase.applying);
      controller.cancelGeneration();
      expect(controller.cancelled, false);
      await controller.retrySavingResponse();
      expect(records.writes, 4);
      records.gate!.complete();
      await retry;
      expect(controller.hasUnsavedResponse, false);
      expect(controller.error, isNull);
      expect(controller.messages, hasLength(2));
      expect(
        ConversationStore(records).load(project.id).last.content,
        mode.labelResponse('Complete response'),
      );
      await controller.retrySavingResponse();
      expect(records.writes, 4);
      expect(calls, 1);
      expect(records.values.keys, ['studio.chat.v1.planning']);
    });
  }

  test(
    'disposed retry never publishes pending save or starts another retry',
    () async {
      final records = ControlledRecords()..failWrite = 2;
      final provider = PlanningProvider();
      final controller = chat(records, provider);
      await controller.load();
      final sending = controller.send('Request');
      await tick();
      provider.events.add(const GenerationEvent.text('Keep this'));
      await provider.events.close();
      await sending;
      records.gate = Completer<void>();
      final retry = controller.retrySavingResponse();
      controller.dispose();
      records.gate!.complete();
      await retry;
      expect(controller.messages, hasLength(1));
      await controller.retrySavingResponse();
      expect(records.writes, 3);
      expect(ConversationStore(records).load(project.id), hasLength(2));
    },
  );

  for (final size in [const Size(960, 740), const Size(340, 430)]) {
    testWidgets('Discuss keeps save retry visible with long history at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final records = ControlledRecords();
      final store = ConversationStore(records);
      final history = [
        for (var i = 0; i < 8; i++) ...[
          ChatMessage(role: 'user', content: 'Question $i'),
          ChatMessage(role: 'assistant', content: 'Answer $i'),
        ],
      ];
      await store.save(project.id, history);
      records.failWrite = records.writes + 2;
      final provider = PlanningProvider();
      var calls = 0;
      final controller = ChatController(
        project,
        openStore: () async => store,
        createProvider: (_) {
          calls++;
          return provider;
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ModelChat(project: project, controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.dragFrom(size.center(Offset.zero), const Offset(0, -1600));
      await tester.pumpAndSettle();
      final send = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == 'Send',
      );
      await tester.ensureVisible(send);
      await tester.enterText(find.byType(TextField), 'New question');
      await tester.pumpAndSettle();
      expect(find.text('Question 0').hitTestable(), findsNothing);
      await tester.tap(send);
      await tester.pump();
      final reply = List.filled(80, 'Retain every line.').join('\n');
      provider.events.add(GenerationEvent.text(reply));
      await provider.events.close();
      await tester.pumpAndSettle();

      if (size.width < 400) {
        tester.view.viewInsets = const FakeViewPadding(bottom: 192);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
      }
      final retry = find.text('Retry saving response');
      void expectRecovery() {
        expect(controller.unsavedResponse?.content, reply);
        expect(store.load(project.id), hasLength(history.length + 1));
        expect(tester.widget<IconButton>(send).onPressed, isNull);
        expect(retry.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      expectRecovery();
      records.failWrite = records.writes + 1;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expectRecovery();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(retry, findsNothing);
      expect(controller.hasUnsavedResponse, isFalse);
      expect(tester.widget<IconButton>(send).onPressed, isNotNull);
      expect(store.load(project.id).map((m) => m.content), [
        ...history.map((m) => m.content),
        'New question',
        reply,
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('save retry retains Plan response and restores navigation', (
    tester,
  ) async {
    final records = ControlledRecords()..failWrite = 2;
    final provider = PlanningProvider();
    final controller = chat(records, provider);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    ModelChat(project: project, controller: controller),
              ),
            ),
            child: const Text('Open chat'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Plan'));
    await tester.enterText(find.byType(TextField), 'Make a plan');
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    provider.events.add(const GenerationEvent.text('Recovered plan'));
    await provider.events.close();
    await tester.pumpAndSettle();
    // Markdown can render the line break after the Plan label as a space.
    const rawPlan = '[Plan draft — not approved]\nRecovered plan';
    final visiblePlan = find.textContaining(
      RegExp(r'^\[Plan draft — not approved\]\s+Recovered plan$'),
    );
    expect(controller.unsavedResponse?.content, rawPlan);
    await tester.scrollUntilVisible(
      visiblePlan,
      100,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(visiblePlan, findsOneWidget);
    expect(find.text('Response not saved yet'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == 'Back',
            ),
          )
          .onPressed,
      isNull,
    );
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, false);
    expect(ConversationStore(records).load(project.id), hasLength(1));
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('Retry saving response').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Retry saving response'));
    await tester.pumpAndSettle();
    expect(find.text('Response not saved yet'), findsNothing);
    expect(visiblePlan, findsOneWidget);
    final saved = ConversationStore(records).load(project.id);
    expect(saved, hasLength(2));
    expect(saved.last.content, rawPlan);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Open chat'), findsOneWidget);
  });
}
