// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/views/model_chat.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const project = StudioProject(
  id: 'diagnostics',
  name: 'Demo',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);

class ProbeProvider implements StreamingModelProvider {
  final events = StreamController<GenerationEvent>();
  bool cancelled = false;
  @override
  Stream<GenerationEvent> generateEvents(String prompt) => events.stream;
  @override
  Stream<String> generate(String prompt) => events.stream.map((e) => e.text);
  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}

Future<ChatController> create(List<ProbeProvider> providers) async {
  final store = ConversationStore.fromPreferences(
    await SharedPreferences.getInstance(),
  );
  return ChatController(
    project,
    openStore: () async => store,
    createProvider: (_) => providers.removeAt(0),
  );
}

// Browser tasks can finish after stream closure or an admission refusal.
// Let cleanup complete before settling the animated progress indicator.
Future<void> _waitForIdle(
  WidgetTester tester,
  ChatController controller,
) async {
  for (var i = 0; controller.busy && i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
  expect(controller.busy, isFalse);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'diagnostics retain stop outcome, omit private text and reset on retry',
    () async {
      final first = ProbeProvider(), second = ProbeProvider();
      final controller = await create([first, second]);
      await controller.load();
      expect(controller.requestDiagnostic, contains('No chat request active'));
      final sending = controller.send('private-prompt-sentinel');
      expect(controller.requestDiagnostic, contains('Preparing'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.requestDiagnostic, contains('request active'));
      first.events.add(const GenerationEvent.text('private-response-sentinel'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.requestDiagnostic, isNot(contains('sentinel')));
      controller.cancelGeneration();
      expect(controller.requestDiagnostic, contains('Stop requested'));
      await first.events.close();
      await sending;
      expect(first.cancelled, isTrue);
      expect(controller.requestDiagnostic, contains('request stopped'));
      expect(controller.messages, hasLength(1));
      final retry = controller.send('retry');
      await Future<void>.delayed(Duration.zero);
      expect(controller.requestDiagnostic, contains('request active'));
      final statuses = <String>[];
      controller.addListener(() => statuses.add(controller.requestDiagnostic));
      second.events.add(const GenerationEvent.text('completed'));
      await second.events.close();
      await retry;
      expect(statuses.any((s) => s.contains('Saving local')), isTrue);
      expect(controller.requestDiagnostic, contains('No chat request active'));
      expect(controller.messages, hasLength(3));
      controller.dispose();
    },
  );
  for (final (size, scale, keyboard) in [
    (const Size(960, 740), 1.0, 0.0),
    (const Size(560, 440), 1.0, 0.0),
    (const Size(320, 700), 2.0, 0.0),
    (const Size(360, 480), 1.0, 368.0),
  ]) {
    testWidgets('Discuss keeps Stop visible during long replies at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      final provider = ProbeProvider();
      final controller = await create([provider]);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: ModelChat(project: project, controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'New question');
      await tester.ensureVisible(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump();
      final stop = find.text('Stop');
      expect(stop.hitTestable(), findsOneWidget);
      provider.events.add(GenerationEvent.text('Part of a long reply.\n' * 80));
      await tester.pump();
      await tester.pump();
      expect(controller.draftResponse.length, greaterThan(1000));
      expect(stop.hitTestable(), findsOneWidget);
      final position = tester.getCenter(stop);
      await tester.dragFrom(size.center(Offset.zero), const Offset(0, -100));
      await tester.pump();
      expect(tester.getCenter(stop), position);
      if (keyboard > 0) {
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pump();
        expect(tester.getCenter(stop).dy, lessThan(size.height - keyboard));
      }
      expect(stop.hitTestable(), findsOneWidget);
      await tester.tap(stop);
      await tester.pump();
      expect(provider.cancelled, isTrue);
      final button = find.ancestor(
        of: stop,
        matching: find.bySubtype<TextButton>(),
      );
      expect(tester.widget<TextButton>(button).onPressed, isNull);
      unawaited(provider.events.close());
      await _waitForIdle(tester, controller);
      await tester.pumpAndSettle();
      expect(stop, findsNothing);
      expect(controller.canSend, isTrue);
      expect(controller.messages.single.content, 'New question');
      expect(controller.draftResponse, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final stop in [true, false]) {
    testWidgets(
      'Discuss scrolls a wide table and reopens after ${stop ? 'Stop' : 'save'}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 710);
        tester.view.viewInsets = const FakeViewPadding(bottom: 184);
        addTearDown(tester.view.reset);
        final provider = ProbeProvider();
        var requests = 0;
        Future<ChatController> openChat() async {
          final controller = ChatController(
            project,
            openStore: () async => ConversationStore.fromPreferences(
              await SharedPreferences.getInstance(),
            ),
            createProvider: (_) {
              requests++;
              return provider;
            },
          );
          await tester.pumpWidget(
            MaterialApp(
              home: ModelChat(project: project, controller: controller),
            ),
          );
          await tester.pumpAndSettle();
          return controller;
        }

        Finder cell(String label) => find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              widget.textSpan?.toPlainText() == label,
        );
        Future<void> scrollTable() async {
          final first = cell('Mac');
          final last = cell('Passed');
          await tester.ensureVisible(first);
          await tester.pump();
          expect(first.hitTestable(), findsOneWidget);
          expect(tester.getSize(first).width, greaterThan(0));
          expect(last.hitTestable(), findsNothing);
          // Start on the padding to scroll instead of selecting cell text.
          await tester.dragFrom(
            tester.getCenter(first) +
                Offset(tester.getSize(first).width / 2 + 4, 0),
            const Offset(-1500, 0),
          );
          await tester.pump();
          expect(last.hitTestable(), findsOneWidget);
        }

        final controller = await openChat();
        const question = 'Show the build results';
        const headers =
            '| Target | Step | Runner | Tests | Branch | Stage | Job | Status |\n'
            '| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n';
        const row =
            '| Mac | Check | Metal | 42 | main | Build | Verify | **Passed** |';
        final send = find.byTooltip('Send');
        await tester.ensureVisible(find.byType(TextField));
        await tester.enterText(find.byType(TextField), question);
        await tester.ensureVisible(send);
        await tester.pumpAndSettle();
        await tester.tap(send);
        await tester.pump();
        provider.events.add(const GenerationEvent.text(headers));
        await tester.pump();
        provider.events.add(const GenerationEvent.text(row));
        await tester.pump();
        await tester.pump();
        final stopButton = find.text('Stop');
        final position = tester.getCenter(stopButton);
        await scrollTable();
        expect(stopButton.hitTestable(), findsOneWidget);
        expect(tester.getCenter(stopButton), position);
        if (stop) {
          await tester.tap(stopButton);
          await tester.pump();
          expect(provider.cancelled, isTrue);
        }
        unawaited(provider.events.close());
        await _waitForIdle(tester, controller);
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
        final reopened = await openChat();
        expect(reopened.messages.map((m) => m.content), [
          question,
          if (!stop) headers + row,
        ]);
        if (stop) {
          expect(cell('Passed'), findsNothing);
        } else {
          await scrollTable();
        }
        await tester.ensureVisible(send);
        await tester.pumpAndSettle();
        expect(send.hitTestable(), findsOneWidget);
        expect(reopened.canSend, isTrue);
        expect(requests, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (size, lateRefusal) in [
    (const Size(960, 740), false),
    (const Size(560, 440), true),
  ]) {
    testWidgets('Discuss reveals runtime refusal above long history at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final previous = LocalModelProvider.admission;
      addTearDown(() => LocalModelProvider.admission = previous);
      LocalModelProvider.admission = (
        permits: (_) async => lateRefusal,
        canDispatch: (_) => !lateRefusal,
      );
      final store = ConversationStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      final history = [
        for (var i = 0; i < 8; i++) ...[
          ChatMessage(role: 'user', content: 'Question $i'),
          ChatMessage(role: 'assistant', content: 'Answer $i'),
        ],
      ];
      await store.save(project.id, history);
      var requests = 0;
      final controller = ChatController(
        project,
        openStore: () async => store,
        createProvider: (config) => LocalModelProvider(
          config,
          client: MockClient((_) async {
            requests++;
            fail('Unexpected Discuss request');
          }),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ModelChat(project: project, controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.dragFrom(size.center(Offset.zero), const Offset(0, -1800));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('Send'));
      await tester.enterText(find.byType(TextField), 'New question');
      await tester.pumpAndSettle();
      expect(find.text('Question 0').hitTestable(), findsNothing);
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Send'));
      await _waitForIdle(tester, controller);
      await tester.pumpAndSettle();

      expect(requests, 0);
      expect(store.load(project.id).map((m) => m.content), [
        ...history.map((m) => m.content),
        'New question',
      ]);
      expect(controller.error, contains('Runtime setup'));
      final guidance = find.text(controller.error!);
      expect(guidance.hitTestable(), findsOneWidget);
      final bounds = tester.getRect(guidance);
      final viewport = tester.getRect(find.byType(ListView));
      expect(bounds.top, greaterThanOrEqualTo(viewport.top));
      expect(bounds.bottom, lessThanOrEqualTo(viewport.bottom));
      expect(
        bounds.top,
        greaterThanOrEqualTo(tester.getBottomLeft(find.byType(AppBar)).dy),
      );
      expect(bounds.bottom, lessThanOrEqualTo(size.height));
      expect(tester.takeException(), isNull);
    });
  }

  for (final lateRefusal in [false, true]) {
    test(
      'unready chat keeps the prompt until a new send, late=$lateRefusal',
      () async {
        final previous = LocalModelProvider.admission;
        addTearDown(() => LocalModelProvider.admission = previous);
        var ready = false;
        LocalModelProvider.admission = (
          permits: (_) async => ready || lateRefusal,
          canDispatch: (_) => ready || !lateRefusal,
        );
        final store = ConversationStore.fromPreferences(
          await SharedPreferences.getInstance(),
        );
        var requests = 0;
        ChatController openChat() => ChatController(
          project,
          openStore: () async => store,
          createProvider: (config) => LocalModelProvider(
            config,
            client: MockClient((_) async {
              requests++;
              return http.Response(
                '{"choices":[{"message":{"content":"Recovered"},"finish_reason":"stop"}]}',
                200,
              );
            }),
          ),
        );

        final chat = openChat();
        await chat.load();
        expect(await chat.send('private-message'), isTrue);
        expect(requests, 0);
        expect(store.load(project.id).single.content, 'private-message');
        expect(chat.draftResponse, isEmpty);
        expect(chat.hasUnsavedResponse, isFalse);
        expect(chat.requestDiagnostic, contains('No prompt was sent'));
        expect(chat.requestDiagnostic, isNot(contains('discarded')));
        expect(chat.error, contains('Runtime setup'));
        expect(chat.error, contains('follow-up'));
        expect(
          '${chat.error} ${chat.requestDiagnostic}',
          isNot(contains('private-')),
        );
        chat.dispose();

        ready = true;
        final reopened = openChat();
        addTearDown(reopened.dispose);
        await reopened.load();
        expect(reopened.messages.single.content, 'private-message');
        expect(requests, 0);
        expect(await reopened.send('follow-up'), isTrue);
        expect(requests, 1);
        expect(reopened.error, isNull);
        expect(store.load(project.id).map((m) => m.content), [
          'private-message',
          'follow-up',
          'Recovered',
        ]);
      },
    );
  }

  for (final status in [429, 503]) {
    test(
      'chat preserves the message and waits for a new send after HTTP $status',
      () async {
        final store = ConversationStore.fromPreferences(
          await SharedPreferences.getInstance(),
        );
        var requests = 0;
        final controller = ChatController(
          project,
          openStore: () async => store,
          createProvider: (config) => LocalModelProvider(
            config,
            client: MockClient((_) async {
              if (++requests == 1) {
                return http.Response('HTTP 429 busy private-body', status);
              }
              return http.Response(
                '{"choices":[{"message":{"content":"Recovered"},"finish_reason":"stop"}]}',
                200,
              );
            }),
          ),
        );
        addTearDown(controller.dispose);
        await controller.load();

        expect(await controller.send('private-message'), isTrue);
        expect(requests, 1);
        expect(controller.canSend, isTrue);
        expect(controller.draftResponse, isEmpty);
        expect(controller.hasUnsavedResponse, isFalse);
        expect(store.load(project.id).single.content, 'private-message');
        expect(controller.requestDiagnostic, isNot(contains('private-')));
        expect(controller.error, isNot(contains('private-')));
        if (status == 429) {
          expect(controller.error, contains('busy'));
          expect(controller.error, contains('message is saved'));
          expect(controller.error, contains('Wait'));
          expect(controller.error, isNot(contains('model ID')));
          expect(controller.error, isNot(contains('Retry answer')));
        } else {
          expect(controller.error, isNot(contains('busy')));
          expect(controller.error, contains('model ID'));
        }

        expect(await controller.send('follow-up'), isTrue);
        expect(requests, 2);
        expect(controller.error, isNull);
        expect(
          controller.requestDiagnostic,
          contains('No chat request active'),
        );
        expect(store.load(project.id).map((m) => m.content), [
          'private-message',
          'follow-up',
          'Recovered',
        ]);
      },
    );
  }

  test(
    'provider failures stay private, retain outcome and reset on retry',
    () async {
      for (final failure in [
        StateError('private-error-sentinel'),
        TimeoutException('private-timeout-sentinel'),
      ]) {
        SharedPreferences.setMockInitialValues({});
        final first = ProbeProvider(), second = ProbeProvider();
        final controller = await create([first, second]);
        await controller.load();
        final sending = controller.send('private-prompt-sentinel');
        await Future<void>.delayed(Duration.zero);
        first.events.add(
          const GenerationEvent.text('private-partial-sentinel'),
        );
        first.events.addError(failure);
        await first.events.close();
        await sending;
        expect(controller.error, isNot(contains('sentinel')));
        expect(controller.requestDiagnostic, isNot(contains('sentinel')));
        expect(
          controller.requestDiagnostic,
          contains(failure is TimeoutException ? 'timed out' : 'failed'),
        );
        expect(controller.messages, hasLength(1));
        expect(controller.draftResponse, isEmpty);
        expect(first.cancelled, isTrue);
        final retry = controller.send('retry');
        expect(controller.requestDiagnostic, contains('Preparing'));
        expect(controller.error, isNull);
        await Future<void>.delayed(Duration.zero);
        second.events.add(const GenerationEvent.text('complete'));
        await second.events.close();
        await retry;
        expect(
          controller.requestDiagnostic,
          contains('No chat request active'),
        );
        expect(controller.messages, hasLength(3));
        controller.dispose();
      }
    },
  );

  test(
    'provider creation failures are private and do not claim success',
    () async {
      final store = ConversationStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      final controller = ChatController(
        project,
        openStore: () async => store,
        createProvider: (_) => throw StateError('private-factory-sentinel'),
      );
      await controller.load();
      expect(await controller.send('hello'), isTrue);
      expect(controller.error, isNot(contains('sentinel')));
      expect(controller.requestDiagnostic, contains('failed'));
      expect(store.load(project.id), hasLength(1));
      controller.dispose();
    },
  );

  testWidgets('timeout outcome is visible without private exception content', (
    tester,
  ) async {
    final provider = ProbeProvider();
    final controller = await create([provider]);
    await tester.pumpWidget(
      MaterialApp(
        home: ModelChat(project: project, controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    final sending = controller.send('request');
    await tester.pump();
    provider.events.addError(TimeoutException('private-timeout-sentinel'));
    await provider.events.close();
    await _waitForIdle(tester, controller);
    await sending;
    await tester.pumpAndSettle();
    expect(find.textContaining('The model request timed out'), findsOneWidget);
    expect(find.textContaining('Chat request timed out'), findsOneWidget);
    expect(find.textContaining('sentinel'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('chat diagnostics and Stop scope fit narrow enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = await create([]);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: ModelChat(project: project, controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Chat request diagnostics'));
    await tester.tap(find.text('Chat request diagnostics'));
    await tester.pumpAndSettle();
    expect(find.textContaining('remaining model context'), findsOneWidget);
    expect(
      find.textContaining('Server-side inference may continue'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
