// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/models/ask_conversation.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/views/ask_screen.dart';
import 'package:asg/views/studio_app.dart';
import 'package:asg/views/studio_home.dart';

import 'ask_controller_test.dart'
    show AskRecords, AskProvider, PendingAskRecords;

void main() {
  testWidgets(
    'Ask waits for saved history without offering generation controls',
    (tester) async {
      final records = PendingAskRecords();
      final controller = AskController(AskStore(records));
      await tester.pumpWidget(
        MaterialApp(home: AskScreen(controller: controller)),
      );
      await tester.pump();
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).enabled, isFalse);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('Stop'), findsNothing);
      expect(find.text('Retry loading Ask history'), findsNothing);
      expect(find.text('Retry answer'), findsNothing);
      records.read.completeError(StateError('PRIVATE_FAILURE'));
      await tester.pumpAndSettle();
      final retry = find.text('Retry loading Ask history');
      await tester.ensureVisible(retry);
      expect(find.textContaining('PRIVATE_FAILURE'), findsNothing);
      expect(tester.widget<TextField>(field).enabled, isFalse);
      records.read = Completer<void>();
      await tester.tap(retry);
      await tester.pump();
      expect(retry, findsNothing);
      expect(records.reads, 2);
      records.read.complete();
      await tester.pumpAndSettle();
      expect(controller.ready, isTrue);
      expect(tester.widget<TextField>(field).enabled, isTrue);
      expect(records.writes, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final enter in [
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
  ]) {
    for (final modifier in [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.metaLeft,
    ]) {
      testWidgets(
        'Ask sends only a deliberate ${modifier.keyLabel} + ${enter.keyLabel}',
        (tester) async {
          final records = AskRecords();
          final provider = AskProvider();
          final controller = AskController(
            AskStore(records),
            createProvider: (_) => provider,
          );
          await tester.pumpWidget(
            MaterialApp(home: AskScreen(controller: controller)),
          );
          final field = find.byType(TextField);
          await tester.showKeyboard(field);
          final editor = tester.widget<EditableText>(find.byType(EditableText));
          const composing = TextEditingValue(
            text: 'Keep this dr',
            selection: TextSelection.collapsed(offset: 12),
            composing: TextRange(start: 10, end: 12),
          );
          // Composition can start between a rebuild and the key event.
          tester.testTextInput.updateEditingValue(composing);
          await tester.sendKeyDownEvent(modifier);
          final handled = await tester.sendKeyDownEvent(enter);
          await tester.sendKeyUpEvent(enter);
          await tester.sendKeyUpEvent(modifier);
          await tester.pump();
          expect(provider.prompts, isEmpty);
          expect(records.writes, 0);
          expect(handled, isFalse);
          expect(editor.controller.value, composing);
          expect(editor.focusNode.hasPrimaryFocus, isTrue);
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'Keep this draft',
              selection: TextSelection.collapsed(offset: 15),
              composing: TextRange.collapsed(15),
            ),
          );
          await tester.pump();
          expect(controller.busy, isFalse);

          // Adding a modifier while holding Return must not send the draft.
          await tester.sendKeyDownEvent(enter);
          expect(controller.busy, isFalse);
          await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyRepeatEvent(enter);
          await tester.sendKeyUpEvent(enter);
          await tester.sendKeyUpEvent(modifier);
          await tester.pump();
          expect(controller.busy, isFalse);
          for (final extra in [
            LogicalKeyboardKey.shiftLeft,
            LogicalKeyboardKey.altLeft,
            modifier == LogicalKeyboardKey.metaLeft
                ? LogicalKeyboardKey.controlLeft
                : LogicalKeyboardKey.metaLeft,
          ]) {
            await tester.sendKeyDownEvent(modifier);
            await tester.sendKeyDownEvent(extra);
            await tester.sendKeyEvent(enter);
            await tester.sendKeyUpEvent(extra);
            await tester.sendKeyUpEvent(modifier);
            await tester.pump();
            expect(controller.busy, isFalse);
          }
          expect(records.writes, 0);
          expect(provider.prompts, isEmpty);
          await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyEvent(enter);
          await tester.sendKeyUpEvent(modifier);
          await tester.pump();
          await tester.pump();
          expect(provider.prompts.single, contains('Keep this draft'));
          expect(records.writes, 1);
          expect(controller.messages.single.content, 'Keep this draft');
          provider.stream.add('Saved.');
          await provider.stream.close();
          await tester.pumpAndSettle();
          expect(controller.messages.last.content, 'Saved.');
          tester.testTextInput.enterText('Next question');
          await tester.pump();
          expect(
            tester.widget<TextField>(field).controller!.text,
            'Next question',
          );
          expect(provider.prompts, hasLength(1));
        },
      );
    }
  }

  for (final mode in [
    'command',
    'control',
    'button',
    'stop',
    'moved',
    'covered',
    'failed save',
    'disposed',
  ]) {
    testWidgets('Ask keyboard follow-up after reply: $mode', (tester) async {
      final records = AskRecords();
      final provider = AskProvider();
      final controller = AskController(
        AskStore(records),
        createProvider: (_) => provider,
      );
      final other = FocusNode();
      addTearDown(other.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              Focus(focusNode: other, child: const SizedBox.shrink()),
              Expanded(child: AskScreen(controller: controller)),
            ],
          ),
        ),
      );
      final field = find.byType(TextField);
      final editor = tester.widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      await tester.enterText(field, 'What is a Row?');
      if (mode == 'button') {
        tester.testTextInput.updateEditingValue(
          editor.controller.value.copyWith(
            composing: const TextRange(start: 10, end: 13),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Ask model'));
      } else {
        final modifier = mode == 'control'
            ? LogicalKeyboardKey.controlLeft
            : LogicalKeyboardKey.metaLeft;
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(modifier);
      }
      await tester.pump();
      await tester.pump();
      expect(controller.busy, isTrue);
      expect(tester.widget<TextField>(field).enabled, isFalse);
      provider.stream.add('A horizontal layout.');
      await tester.pump();
      if (mode == 'stop') {
        await tester.tap(find.text('Stop'));
        await tester.pumpAndSettle();
        addTearDown(provider.stream.close);
        expect(controller.canRetryAnswer, isTrue);
        expect(editor.focusNode.hasFocus, isFalse);
        expect(provider.prompts, hasLength(1));
        return;
      }
      final write = records.gate = Completer<void>();
      if (mode == 'failed save') records.failWrite = 2;
      await provider.stream.close();
      await tester.pump();
      expect(controller.saving, isTrue);
      if (mode == 'moved') {
        other.requestFocus();
        await tester.pump();
        expect(other.hasPrimaryFocus, isTrue);
      }
      if (mode == 'covered') {
        Navigator.of(tester.element(field)).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
        await tester.pump();
      }
      if (mode == 'disposed') await tester.pumpWidget(const SizedBox.shrink());
      write.complete();
      await tester.pumpAndSettle();
      if (mode == 'command' || mode == 'control') {
        expect(editor.focusNode.hasPrimaryFocus, isTrue);
        // Enter through the active keyboard connection, without tapping the field.
        tester.testTextInput.enterText('And a Column?');
        await tester.pump();
        expect(editor.controller.text, 'And a Column?');
      } else if (mode == 'button') {
        expect(editor.focusNode.hasFocus, isFalse);
      } else if (mode == 'moved') {
        expect(other.hasPrimaryFocus, isTrue);
      } else if (mode == 'covered') {
        expect(find.text('Other page'), findsOneWidget);
        expect(editor.focusNode.hasFocus, isFalse);
      } else if (mode == 'failed save') {
        expect(find.text('Retry saving'), findsOneWidget);
        expect(editor.focusNode.hasFocus, isFalse);
      }
      expect(provider.prompts, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  const retained = ModelConnectionPreset(
    name: 'Coding',
    config: LocalModelConfig(
      model: 'retained-model',
      baseUrl: 'http://localhost:8765/private-path/v1',
      chatOutputTokens: 512,
    ),
  );
  final history = AskStore.encode([
    AskConversation(
      id: 'ask-1',
      messages: [const ChatMessage(role: 'user', content: 'Existing question')],
      connectionPreset: retained,
    ),
  ]);

  for (final global in [false, true]) {
    testWidgets(
      'Ask qualifies a failed selection after switching away and back (global=$global)',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = AskRecords();
        await ModelSettingsStore(records).savePresets([retained]);
        records.values[AskStore.key] = global
            ? AskStore.encode([
                AskConversation(
                  id: 'ask-1',
                  messages: [
                    const ChatMessage(
                      role: 'user',
                      content: 'Existing question',
                    ),
                  ],
                ),
              ])
            : history;
        final before = records.values[AskStore.key];
        final controller = AskController(AskStore(records));
        await tester.pumpWidget(
          MaterialApp(home: AskScreen(controller: controller)),
        );
        records.failWrite = records.writes + 1;
        await controller.choosePreset(
          global ? controller.presets.single : null,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Previous selection'), findsOneWidget);
        controller.select(null);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Uses current global settings'),
          findsOneWidget,
        );
        controller.select('ask-1');
        await tester.pumpAndSettle();
        expect(find.textContaining('Last loaded:'), findsOneWidget);
        expect(
          find.textContaining('Sending is paused for this conversation.'),
          findsOneWidget,
        );
        expect(find.textContaining('Chat server'), findsNothing);
        expect(
          find.textContaining('Uses current global settings'),
          findsNothing,
        );
        expect(find.text('Retry answer'), findsNothing);
        expect(tester.widget<TextField>(find.byType(TextField)).enabled, false);
        final send = find.byWidgetPredicate((widget) => widget is FilledButton);
        expect(tester.widget<FilledButton>(send).onPressed, isNull);
        expect(records.values[AskStore.key], before);
        records.failWrite = null;
        await tester.tap(find.byType(DropdownButton<Object>));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(global ? retained.name : 'Global model settings').last,
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Sending is paused for this conversation.'),
          findsNothing,
        );
        expect(find.text('Retry answer'), findsOneWidget);
        expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
        expect(tester.widget<TextField>(find.byType(TextField)).enabled, true);
        expect(
          AskStore(records).load().single.connectionPreset?.name,
          global ? retained.name : null,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'narrow Ask retains its connection until the changed preset is selected again',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const replacement = ModelConnectionPreset(
        name: 'Coding',
        config: LocalModelConfig(
          model: 'replacement-model',
          baseUrl: 'http://localhost:9000/other-path/v1',
        ),
      );
      final records = AskRecords();
      records.values[AskStore.key] = history;
      await ModelSettingsStore(records).savePresets([replacement]);
      final savedPresets = records.values[ModelSettingsStore.presetsKey]!;
      final initialWrites = records.writes;
      final controller = AskController(AskStore(records));
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: AskScreen(controller: controller),
          ),
        ),
      );
      final refresh = find.text('Refresh saved connection presets');
      final scrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(refresh, 180, scrollable: scrollable);
      await Scrollable.ensureVisible(tester.element(refresh), alignment: 0.9);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Requested model: retained-model'),
        findsOneWidget,
      );
      expect(find.textContaining('http://localhost:8765'), findsOneWidget);
      expect(find.textContaining('private-path'), findsNothing);
      expect(find.textContaining('replacement-model'), findsNothing);
      expect(find.textContaining('Choose the preset again'), findsOneWidget);
      expect(tester.takeException(), isNull);

      records.values[ModelSettingsStore.presetsKey] = '{broken';
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(controller.presetError, isNotNull);
      expect(
        find.textContaining('Could not compare saved presets'),
        findsOneWidget,
      );
      expect(find.textContaining('missing from'), findsNothing);
      expect(find.textContaining('http://localhost:8765'), findsOneWidget);
      expect(records.values[AskStore.key], history);
      expect(records.writes, initialWrites);

      records.values[ModelSettingsStore.presetsKey] = savedPresets;
      await Scrollable.ensureVisible(tester.element(refresh), alignment: 0.9);
      await tester.pumpAndSettle();
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.textContaining('Choose the preset again'), findsOneWidget);
      expect(records.writes, initialWrites);
      expect(records.values[AskStore.key], history);

      final dropdown = find.byType(DropdownButton<Object>);
      await tester.scrollUntilVisible(dropdown, -180, scrollable: scrollable);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text(replacement.name).last);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Requested model: replacement-model'),
        findsOneWidget,
      );
      expect(find.textContaining('http://localhost:9000'), findsOneWidget);
      expect(find.textContaining('other-path'), findsNothing);
      expect(find.textContaining('Choose the preset again'), findsNothing);
      expect(records.writes, initialWrites + 1);
      final saved = AskStore(records).load().single;
      expect(
        saved.connectionPreset!.config.baseUrl,
        replacement.config.baseUrl,
      );
      expect(saved.messages.single.content, 'Existing question');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unreadable Ask history makes no current connection claim until reloaded',
    (tester) async {
      final records = AskRecords();
      final controller = AskController(AskStore(records));
      records.values[AskStore.key] = '{broken';
      await tester.pumpWidget(
        MaterialApp(home: AskScreen(controller: controller)),
      );
      expect(find.text('Retry loading Ask history'), findsOneWidget);
      expect(find.textContaining('Uses current global settings'), findsNothing);
      expect(find.byType(DropdownButton<Object>), findsNothing);

      records.values[AskStore.key] = history;
      await tester.tap(find.text('Retry loading Ask history'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Requested model: retained-model'),
        findsOneWidget,
      );
      expect(
        find.textContaining('missing from the last loaded list'),
        findsOneWidget,
      );

      records.values[AskStore.key] = '{broken again';
      controller.load();
      await tester.pumpAndSettle();
      expect(find.text('Retry loading Ask history'), findsOneWidget);
      expect(find.textContaining('Selected: Coding'), findsNothing);
      expect(
        find.textContaining('Requested model: retained-model'),
        findsNothing,
      );
      expect(find.textContaining('Uses current global settings'), findsNothing);
      expect(records.writes, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Ask cards show requested versus unknown identity at narrow enlarged width',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: const Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    AskMessage(role: 'assistant', text: 'Legacy answer'),
                    AskMessage(
                      role: 'Unsaved suggestion',
                      text: 'Completed answer',
                      modelRequest: ModelRequestProvenance(
                        model: 'requested-model',
                        outputTokens: 512,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        find.textContaining('Requested model unavailable'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Requested model: requested-model'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Server-loaded weights and revision are unverified.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('landing Ask opens without creating a project', (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final records = AskRecords();
    await tester.pumpWidget(StudioApp(store: StudioStore(records)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ask engineering questions'));
    await tester.pumpAndSettle();
    expect(
      find.text('Engineering questions · no project required'),
      findsOneWidget,
    );
    expect(StudioStore(records).load(), isEmpty);
    expect(records.writes, 0);
  });
  testWidgets(
    'selected narrow workspace reaches Ask and scrolls all toolbar actions',
    (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = AskRecords();
      final store = StudioStore(records);
      const project = StudioProject(
        id: 'p',
        name: 'Demo',
        description: 'test',
        type: 'Flutter',
        platforms: ['Web'],
        location: '',
      );
      await store.save([project]);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: StudioHome(store: store, projects: const [project]),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byTooltip('Ask engineering questions').hitTestable(),
        findsOneWidget,
      );
      final toolbar = find.byKey(const ValueKey('studio-toolbar-actions'));
      await tester.drag(toolbar, const Offset(-350, 0));
      await tester.pumpAndSettle();
      expect(find.byTooltip('New project').hitTestable(), findsOneWidget);
      // Focus traversal calls showOnScreen for offscreen toolbar controls.
      await tester.ensureVisible(find.byTooltip('Ask engineering questions'));
      await tester.pumpAndSettle();
      expect(
        find.byTooltip('Ask engineering questions').hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Ask engineering questions'));
      await tester.pumpAndSettle();
      expect(
        find.text('Engineering questions · no project required'),
        findsOneWidget,
      );
      expect(store.load().single.id, project.id);
      expect(AskStore(records).load(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Ask disables Stop during local question and answer saves', (
    tester,
  ) async {
    final records = AskRecords();
    final provider = AskProvider();
    final controller = AskController(
      AskStore(records),
      createProvider: (_) => provider,
    );
    await tester.pumpWidget(
      MaterialApp(home: AskScreen(controller: controller)),
    );
    final stop = find.widgetWithText(OutlinedButton, 'Stop');
    final questionSave = records.gate = Completer<void>();
    final request = controller.send('Explain streams');
    await tester.pump();
    expect(tester.widget<OutlinedButton>(stop).onPressed, isNull);
    questionSave.complete();
    await tester.pump();
    expect(tester.widget<OutlinedButton>(stop).onPressed, isNotNull);
    final answerSave = records.gate = Completer<void>();
    provider.stream.add('A stream delivers events.');
    await provider.stream.close();
    await tester.pump();
    expect(tester.widget<OutlinedButton>(stop).onPressed, isNull);
    answerSave.complete();
    expect(await request, isTrue);
    await tester.pumpAndSettle();
    expect(stop, findsNothing);
    expect(AskStore(records).load().single.messages, hasLength(2));
  });

  testWidgets(
    'narrow Ask scrolls through a long saved Markdown reply above the composer',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      addTearDown(tester.view.reset);
      const marker = 'Final result';
      final lines = List.generate(718, (i) => '${i + 1}: READY');
      final reply = [...lines, '', '**$marker**'].join('\n');
      expect(reply.length, greaterThan(4096));
      final records = AskRecords();
      records.values[AskStore.key] = AskStore.encode([
        AskConversation(
          id: 'ask-1',
          messages: [
            const ChatMessage(role: 'user', content: 'Show all results'),
            ChatMessage(
              role: 'assistant',
              content: reply,
              modelRequest: const ModelRequestProvenance(
                model: LocalModelConfig.defaultModel,
                responseModel: LocalModelConfig.defaultModel,
                outputTokens: 0,
                checkpointChat: true,
              ),
            ),
          ],
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: AskScreen(
            controller: AskController(
              AskStore(records),
              createProvider: (_) => fail('Reopening must not replay Ask'),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      await tester.enterText(field, 'Next question');
      await tester.pumpAndSettle();
      final composer = tester.getRect(field);
      final send = find.text('Ask model').hitTestable();
      final sendPosition = tester.getCenter(send);
      expect(composer.bottom, lessThanOrEqualTo(440));
      final end = find.byWidgetPredicate(
        (w) => w is SelectableText && w.textSpan?.toPlainText() == marker,
      );
      expect(end.hitTestable(), findsNothing);
      await tester.scrollUntilVisible(
        end,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(end.hitTestable(), findsOneWidget);
      // Markdown may fold soft line breaks, but no result may disappear.
      final replyText = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is AskMessage && w.role == 'assistant',
        ),
        matching: find.byType(SelectableText),
      );
      final rendered = tester
          .widgetList<SelectableText>(replyText)
          .map((text) => text.data ?? text.textSpan!.toPlainText())
          .join(' ')
          .replaceAll(RegExp(r'\s+'), ' ');
      expect(rendered, [...lines, marker].join(' '));
      final span = tester.widget<SelectableText>(end).textSpan!;
      expect(
        span
            .getSpanForPosition(const TextPosition(offset: 1))
            ?.style
            ?.fontWeight,
        FontWeight.bold,
      );
      expect(tester.getBottomLeft(end).dy, lessThan(composer.top));
      expect(tester.getRect(field), composer);
      expect(tester.widget<TextField>(field).controller!.text, 'Next question');
      expect(tester.getCenter(send), sendPosition);
      expect(records.writes, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final (mode, readingEarlier, failSave) in [
    ('saved', false, false),
    ('reading earlier', true, false),
    ('save failed', false, true),
    ('save failed while reading earlier', true, true),
  ]) {
    testWidgets('Ask transcript after a delayed write, $mode', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = AskRecords();
      final provider = AskProvider()
        ..completedResponseModel = LocalModelConfig.defaultModel;
      final controller = AskController(
        AskStore(records),
        createProvider: (_) => provider,
      );
      await tester.pumpWidget(
        MaterialApp(home: AskScreen(controller: controller)),
      );
      final field = find.byType(TextField);
      await tester.enterText(field, 'Explain streams');
      await tester.tap(find.text('Ask model'));
      await tester.pump();
      await tester.pump();
      final answer = 'A line of Markdown.\n\n' * 16 + '**Last line**';
      provider.stream.add(answer);
      await tester.pump();
      await tester.pump();
      final position = tester
          .widget<ListView>(find.byType(ListView))
          .controller!
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      if (readingEarlier) {
        position.jumpTo(position.pixels - 500);
        await tester.pump();
      }
      final offset = position.pixels;
      final composer = tester.getBottomLeft(field);
      if (failSave) records.failWrite = 2;
      final write = records.gate = Completer<void>();
      await provider.stream.close();
      await tester.pump();
      await tester.pump();
      expect(controller.saving, isTrue);
      write.complete();
      await tester.pumpAndSettle();

      expect(controller.busy, isFalse);
      if (failSave) {
        final retry = find.text('Retry saving').hitTestable();
        final discard = find.text('Discard unsaved answer').hitTestable();
        final route = ModalRoute.of(tester.element(field))!;
        expect(controller.unsavedAnswer, answer);
        expect(retry, findsOneWidget);
        expect(discard, findsOneWidget);
        expect(find.text(controller.error!).hitTestable(), findsOneWidget);
        expect(find.text('Ask model'), findsNothing);
        expect(tester.widget<TextField>(field).enabled, isFalse);
        expect(route.popDisposition, RoutePopDisposition.doNotPop);
        if (readingEarlier) {
          expect(position.pixels, closeTo(offset, 1));
          records.failWrite = 3;
          final retryWrite = records.gate = Completer<void>();
          await tester.tap(retry);
          await tester.pump();
          expect(controller.saving, isTrue);
          expect(retry, findsNothing);
          expect(position.pixels, closeTo(offset, 1));
          retryWrite.complete();
          await tester.pumpAndSettle();
          expect(controller.unsavedAnswer, answer);
          expect(AskStore(records).load().single.messages, hasLength(1));
          expect(retry, findsOneWidget);
          expect(position.pixels, closeTo(offset, 1));
          await tester.tap(retry);
          await tester.pumpAndSettle();
          expect(records.writes, 4);
          expect(controller.unsavedAnswer, isNull);
          expect(controller.canSend, isTrue);
          expect(tester.widget<TextField>(field).enabled, isTrue);
          expect(find.text('Ask model').hitTestable(), findsOneWidget);
          expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
          final messages = AskStore(records).load().single.messages;
          expect(messages, hasLength(2));
          expect(messages.last.content, answer);
          expect(
            messages.last.modelRequest?.responseModel,
            LocalModelConfig.defaultModel,
          );
        }
      } else {
        expect(controller.messages.last.content, answer);
      }
      expect(provider.prompts, hasLength(1));
      expect(tester.getBottomLeft(field).dy, closeTo(composer.dy, 1));
      if (readingEarlier) {
        expect(position.pixels, closeTo(offset, 1));
      } else {
        expect(position.extentAfter, lessThan(1));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Ask Stop remains reachable without scrolling through a long stream',
    (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = AskRecords();
      final provider = AskProvider();
      addTearDown(provider.stream.close);
      final controller = AskController(
        AskStore(records),
        createProvider: (_) => provider,
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.5),
              viewInsets: const EdgeInsets.only(bottom: 160),
            ),
            child: child!,
          ),
          home: AskScreen(controller: controller),
        ),
      );
      final newChat = find.byTooltip('New Ask conversation');
      final newPosition = tester.getCenter(newChat);
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.byType(TextField),
        200,
        scrollable: list,
      );
      const question = 'Explain stream cancellation';
      await tester.enterText(find.byType(TextField), question);
      await tester.scrollUntilVisible(
        find.text('Ask model'),
        100,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask model'));
      await tester.pump();
      expect(controller.busy, isTrue);
      provider.stream.add('A long streaming suggestion.\n\n' * 80);
      await tester.pump();
      expect(controller.draft, isNotEmpty);
      expect(find.text('Ask model').hitTestable(), findsNothing);
      final stop = find.text('Stop').hitTestable();
      expect(stop, findsOneWidget);
      final stopPosition = tester.getCenter(stop);
      expect(tester.getCenter(newChat), newPosition);
      await tester.tap(stop);
      await tester.pumpAndSettle();
      expect(provider.cancelled, isTrue);
      expect(provider.prompts, hasLength(1));
      expect(controller.canRetryAnswer, isTrue);
      expect(controller.draft, isEmpty);
      expect(controller.unsavedAnswer, isNull);
      final saved = AskStore(records).load().single.messages.single;
      expect(saved.role, 'user');
      expect(saved.content, question);
      expect(find.text('Stop'), findsNothing);
      expect(tester.getCenter(newChat), newPosition);
      expect(tester.getRect(newChat).contains(stopPosition), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow scaled keyboard send, streamed code, save recovery and new context',
    (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = AskRecords()..failWrite = 2;
      final provider = AskProvider();
      final controller = AskController(
        AskStore(records),
        createProvider: (_) => provider,
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.5),
              viewInsets: const EdgeInsets.only(bottom: 160),
            ),
            child: child!,
          ),
          home: AskScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byType(TextField),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(find.byType(TextField), 'Explain this code');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(controller.busy, isTrue);
      provider.stream.add('Explanation\n```dart\nfinal x = 1;\n```');
      await tester.pump();
      expect(controller.draft, contains('final x'));
      await provider.stream.close();
      await tester.pumpAndSettle();
      expect(controller.unsavedAnswer, isNotNull);
      final retry = find.text('Retry saving').hitTestable();
      expect(retry, findsOneWidget);
      expect(tester.getBottomLeft(retry).dy, lessThanOrEqualTo(440));
      records.failWrite = null;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(controller.unsavedAnswer, isNull);
      expect(provider.prompts.length, 1);
      expect(controller.messages.last.content, contains('final x'));
      await tester.tap(find.byTooltip('New Ask conversation'));
      await tester.pumpAndSettle();
      expect(controller.messages, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Ask recovery actions only affect the displayed unsaved reply', (
    tester,
  ) async {
    final records = AskRecords();
    final replies = [AskProvider(), AskProvider()];
    var requests = 0;
    final controller = AskController(
      AskStore(records),
      createProvider: (_) => replies[requests++],
    );
    await tester.pumpWidget(
      MaterialApp(home: AskScreen(controller: controller)),
    );

    Future<void> failReply(int i) async {
      records.failWrite = records.writes + 2;
      await tester.enterText(find.byType(TextField), 'Question $i');
      await tester.tap(find.text('Ask model'));
      await tester.pump();
      replies[i].stream.add('Reply $i');
      await replies[i].stream.close();
      await tester.pumpAndSettle();
      expect(controller.unsavedAnswer, 'Reply $i');
    }

    await failReply(0);
    final save = find.widgetWithText(FilledButton, 'Retry saving');
    final discard = find.widgetWithText(TextButton, 'Discard unsaved answer');
    final oldSave = tester.widget<FilledButton>(save).onPressed!;
    final oldDiscard = tester.widget<TextButton>(discard).onPressed!;
    await tester.tap(save);
    await tester.pumpAndSettle();
    await failReply(1);
    final failure = controller.error;
    oldDiscard();
    await tester.pumpAndSettle();
    expect(controller.unsavedAnswer, 'Reply 1');
    oldSave();
    await tester.pumpAndSettle();
    expect(controller.error, failure);
    expect(controller.unsavedAnswer, 'Reply 1');
    expect(records.writes, 5);
    await tester.tap(discard);
    await tester.pumpAndSettle();
    expect(controller.unsavedAnswer, isNull);
    expect(controller.canRetryAnswer, isTrue);
    expect(AskStore(records).load().single.messages.map((m) => m.content), [
      'Question 0',
      'Reply 0',
      'Question 1',
    ]);
    expect(requests, 2);
    expect(records.writes, 5);
  });

  testWidgets(
    'Ask reopens a long unanswered thread with retry in reach and no replay',
    (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 160);
      addTearDown(tester.view.reset);
      const question = 'How do I cancel the subscription?';
      final records = AskRecords();
      records.values[AskStore.key] = AskStore.encode([
        AskConversation(
          id: 'ask-1',
          messages: [
            const ChatMessage(role: 'user', content: 'How do streams work?'),
            ChatMessage(
              role: 'assistant',
              content: 'Each event contains a value.\n' * 70,
            ),
            const ChatMessage(role: 'user', content: question),
          ],
        ),
      ]);
      final provider = AskProvider();
      final controller = AskController(
        AskStore(records),
        createProvider: (_) => provider,
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: AskScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.error, isNull);
      expect(provider.prompts, isEmpty);
      expect(records.writes, 0);
      final retry = find.text('Retry answer');
      final notice = find.text('Last question has no saved answer.');
      expect(retry.hitTestable(), findsOneWidget);
      expect(notice.hitTestable(), findsOneWidget);
      final field = find.byType(TextField);
      final composer = tester.getRect(field);
      expect(composer.bottom, lessThanOrEqualTo(440));
      expect(find.text('Ask model').hitTestable(), findsOneWidget);

      await tester.tap(retry);
      await tester.pump();
      expect(provider.prompts.single, contains(question));
      // The progress indicator prevents pumpAndSettle while streaming.
      final thinking = find.text('Thinking…').hitTestable();
      for (var i = 0; i < 5 && thinking.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(thinking, findsOneWidget);
      expect(records.writes, 0);
      expect(retry, findsNothing);
      expect(notice, findsNothing);
      provider.stream.add('Call cancel on the subscription.');
      await provider.stream.close();
      await tester.pumpAndSettle();
      expect(provider.prompts, hasLength(1));
      expect(records.writes, 1);
      final saved = AskStore(records).load().single.messages;
      expect(saved, hasLength(4));
      expect(saved.last.content, 'Call cancel on the subscription.');
      final list = tester.widget<ListView>(find.byType(ListView));
      expect(list.controller!.position.extentAfter, lessThan(1));
      expect(retry, findsNothing);
      expect(notice, findsNothing);
      expect(tester.getRect(field), composer);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(960, 740),
    const Size(360, 520),
    const Size(320, 600),
  ]) {
    testWidgets(
      'Ask shows runtime refusal and explicit retry on a long thread at $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final previous = LocalModelProvider.admission;
        addTearDown(() => LocalModelProvider.admission = previous);
        var checks = 0;
        LocalModelProvider.admission = (
          permits: (_) async {
            checks++;
            return false;
          },
          canDispatch: (_) => false,
        );
        final records = AskRecords();
        records.values[AskStore.key] = AskStore.encode([
          AskConversation(
            id: 'ask-2',
            messages: [
              const ChatMessage(
                role: 'user',
                content: 'Other pending question',
              ),
            ],
          ),
          AskConversation(
            id: 'ask-1',
            messages: [
              const ChatMessage(role: 'user', content: 'How do streams work?'),
              ChatMessage(
                role: 'assistant',
                content: 'Each event contains a value.\n' * 70,
              ),
            ],
          ),
        ]);
        var sends = 0;
        final controller = AskController(
          AskStore(records),
          createProvider: (config) => LocalModelProvider(
            config,
            client: MockClient((_) async {
              sends++;
              return http.Response('Unexpected probe', 500);
            }),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(size.width == 320 ? 1.5 : 1),
              ),
              child: child!,
            ),
            home: AskScreen(controller: controller),
          ),
        );
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.byType(TextField),
          240,
          scrollable: list,
        );
        const question = 'How do I cancel the subscription?';
        await tester.enterText(find.byType(TextField), question);
        await tester.scrollUntilVisible(
          find.text('Ask model'),
          100,
          scrollable: list,
        );
        await tester.pumpAndSettle();

        for (final action in ['Ask model', 'Retry answer']) {
          await tester.tap(find.text(action));
          await tester.pump();
          // On web the refusal can finish on a browser task. Drain it
          // before pumpAndSettle advances the simulated request deadline.
          for (var i = 0; i < 10 && controller.busy; i++) {
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump();
          }
          expect(controller.busy, isFalse);
          await tester.pumpAndSettle();
          expect(controller.error, contains('Runtime setup'));
          expect(checks, action == 'Ask model' ? 1 : 2);
          expect(sends, 0);
          final messages = AskStore(records).load().last.messages;
          expect(messages, hasLength(3));
          expect(messages.last.content, question);
          expect(
            find.textContaining('Runtime setup').hitTestable(),
            findsOneWidget,
          );
          expect(find.text('Retry answer').hitTestable(), findsOneWidget);
        }
        if (size.width == 320) {
          tester.view.viewInsets = const FakeViewPadding(bottom: 480);
          addTearDown(tester.view.resetViewInsets);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(find.text('Retry answer'));
          await tester.pumpAndSettle();
          expect(find.text('Retry answer').hitTestable(), findsOneWidget);
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
        }
        final stale = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Retry answer'))
            .onPressed!;
        controller.select('ask-2');
        await tester.pumpAndSettle();
        stale();
        await tester.pumpAndSettle();
        expect(checks, 2);
        expect(controller.error, isNull);
        expect(find.textContaining('Runtime setup'), findsNothing);
        expect(find.text('Last question has no saved answer.'), findsOneWidget);
        expect(find.text('Retry answer').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('New Ask conversation'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Runtime setup'), findsNothing);
        expect(find.text('Last question has no saved answer.'), findsNothing);
        expect(find.text('Retry answer'), findsNothing);
        expect(checks, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
