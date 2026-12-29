// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/controllers/studio_session_controller.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/application_editor.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/studio_session_store.dart';
import 'package:asg/views/live_application_view.dart';
import 'package:asg/views/studio_app.dart';
import 'package:asg/views/project_workspace.dart';

import 'initial_request_live_readiness_test.dart' show readyLiveMetadataClient;
import 'live_model_config.dart';
import 'streaming_model_test.dart' show frame, sseClient;

const project = StudioProject(
  id: 'live-test',
  name: 'Demo',
  description: 'A task planner',
  type: 'Flutter',
  platforms: ['macOS'],
  location: '',
);
const changed = AppDefinition(
  title: 'Updated Demo',
  theme: 'green',
  elements: [
    AppElement(id: 'count', kind: ElementKind.counter, label: 'My count'),
  ],
);

class ReplyProvider implements ModelProvider {
  ReplyProvider(this.reply);
  final String reply;
  @override
  Stream<String> generate(String prompt) => Stream.value(reply);
  @override
  Future<void> cancel() async {}
}

class FailingApplicationStore extends ApplicationStore {
  FailingApplicationStore(super.preferences) : super.fromPreferences();
  @override
  Future<void> save(String id, ApplicationSnapshot state) async =>
      throw StateError('Disk unavailable');
}

ApplicationEditor editor(String reply) => ApplicationEditor(
  allowBuiltInEdits: false,
  createProvider: (_) => ReplyProvider(reply),
);

class ConditionalApplicationRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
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
    authorize();
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Application changed.');
    }
    values.addAll(updates);
  }
}

class HeldApplicationReply implements ModelProvider {
  final started = Completer<void>();
  final response = StreamController<String>();
  @override
  Stream<String> generate(String prompt) {
    started.complete();
    return response.stream;
  }

  @override
  Future<void> cancel() async {}
}

Stream<List<int>> _prototypeReply(String model) async* {
  for (final text in [
    '{"summary":"Changed the title ',
    'and theme.","edits":[{"op":"setTitle","value":"Updated Demo"},'
        '{"op":"setTheme","value":"green"}]}',
  ]) {
    yield utf8.encode(
      frame('message', {
        'model': model,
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

Future<void> _exercisePrototype({
  required bool live,
  bool mismatch = false,
}) async {
  const instruction =
      'Change only the application title to Updated Demo and theme to green. Keep the existing elements.';
  final root = await Directory.systemTemp.createTemp('asg-prototype-reopen-');
  addTearDown(() => root.delete(recursive: true));
  final preferences = await SharedPreferences.getInstance();
  final expected = <String, String>{};
  final appKey = 'studio.application.v1.${project.id}';
  var requests = 0;
  for (final reopen in [false, true]) {
    final db = await databaseFactoryIo.openDatabase('${root.path}/studio.db');
    try {
      final records = await StudioDatabase.migrate(db, preferences);
      final store = ApplicationStore(records);
      final starter = store.starter(project);
      if (!reopen) {
        await selectLiveModel(
          records,
          createMetadataClient: live ? null : readyLiveMetadataClient,
        );
        await StudioStore(records).save([project]);
        await store.saveInitial(
          project.id,
          ApplicationSnapshot(starter, const [], 1),
        );
        for (final key in [
          'studio.localModel.v1',
          'studio.projects.v1',
          appKey,
        ]) {
          expected[key] = records.getString(key)!;
        }
      }
      final saved = StudioStore(records).load().single;
      expect(saved.id, project.id);
      late LiveResponseModelProvider provider;
      final controller = AppWorkspaceController(
        saved,
        openStore: () async => store,
        editor: ApplicationEditor(
          allowBuiltInEdits: false,
          createProvider: (config) {
            requests++;
            if (reopen || requests != 1) {
              throw StateError('Unexpected prototype replay');
            }
            expect(config.model, liveModelId);
            return provider = LiveResponseModelProvider(
              config,
              client: live
                  ? null
                  : sseClient(
                      _prototypeReply(mismatch ? 'other-model' : liveModelId),
                    ),
              maxTokens: ApplicationEditor.outputTokens,
            );
          },
        ),
      );
      try {
        await controller.load();
        expect(controller.error, isNull);
        if (!reopen) {
          expect(controller.revision, 1);
          final phases = <String>{};
          final drafts = <String>{};
          controller.addListener(() {
            phases.add(controller.phase.name);
            if (controller.draftResponse.isNotEmpty) {
              drafts.add(controller.draftResponse);
            }
          });
          final applied = await controller.apply(instruction);
          if (mismatch) {
            expect(applied, isFalse);
            expect(
              controller.error,
              contains('last working version is unchanged'),
            );
            expect(drafts, isEmpty);
          } else {
            expect(applied, isTrue, reason: controller.error);
            expect(provider.responseModelBeforeCleanup, liveModelId);
            expect(phases, containsAll(['thinking', 'writing', 'applying']));
            expect(
              drafts.length,
              greaterThanOrEqualTo(2),
              reason: 'Human-readable output must arrive in multiple chunks',
            );
            expected[appKey] = records.getString(appKey)!;
          }
        }
        expect(requests, 1);
        expect(controller.busy, isFalse);
        expect(controller.pendingInstruction, isNull);
        expect(controller.revision, mismatch ? 1 : 2);
        expect(controller.definition!.toJson(), {
          ...starter.toJson(),
          if (!mismatch) 'title': 'Updated Demo',
          if (!mismatch) 'theme': 'green',
        });
        expect(controller.messages, hasLength(mismatch ? 0 : 2));
        if (!mismatch) {
          expect(controller.messages.first.role, 'user');
          expect(controller.messages.first.content, instruction);
          final reply = controller.messages.last;
          expect(reply.role, 'assistant');
          expect(reply.content.trim(), isNotEmpty);
          expect(reply.modelRequest?.model, liveModelId);
          expect(reply.modelRequest?.responseModel, liveModelId);
          expect(
            reply.modelRequest?.outputTokens,
            ApplicationEditor.outputTokens,
          );
        }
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
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'held model result preserves another workspace saved application',
    () async {
      final records = ConditionalApplicationRecords();
      final store = ApplicationStore(records);
      await store.save(
        project.id,
        ApplicationSnapshot(store.starter(project), const [], 1),
      );
      final provider = HeldApplicationReply();
      final owner = AppWorkspaceController(
        project,
        openStore: () async => store,
        editor: ApplicationEditor(
          allowBuiltInEdits: false,
          createProvider: (_) => provider,
        ),
      );
      addTearDown(owner.dispose);
      await owner.load();
      final applying = owner.apply('Update the title');
      await provider.started.future;
      final competing = ApplicationSnapshot(
        AppDefinition(
          title: 'Other workspace',
          theme: 'indigo',
          elements: changed.elements,
        ),
        const [ChatMessage(role: 'user', content: 'Keep newer conversation')],
        9,
      );
      await ApplicationStore(records).save(project.id, competing);
      final expected = Map.of(records.values);
      provider.response.add(
        jsonEncode({'summary': 'Updated title', 'app': changed.toJson()}),
      );
      await provider.response.close();
      final result = await applying;
      expect(records.values, expected);
      expect(result, isFalse);
      expect(owner.revision, 1);
      expect(owner.messages, isEmpty);
      expect(owner.definition!.title, 'Demo');
      expect(owner.error, isNotNull);
    },
  );

  test(
    'chat update persists revision before publishing the new preview',
    () async {
      final store = ApplicationStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      final c = AppWorkspaceController(
        project,
        openStore: () async => store,
        editor: editor(
          jsonEncode({'summary': 'Added a counter', 'app': changed.toJson()}),
        ),
      );
      await c.load();
      expect(await c.apply('Add a counter'), true);
      expect(c.definition!.title, 'Updated Demo');
      expect(c.revision, 2);
      expect(c.messages.last.content, 'Added a counter');
      expect(store.load(project).definition.theme, 'green');
      c.dispose();
    },
  );
  test(
    'malformed response leaves the working preview and history unchanged',
    () async {
      final store = ApplicationStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      final c = AppWorkspaceController(
        project,
        openStore: () async => store,
        editor: editor('not JSON'),
      );
      await c.load();
      final previous = c.definition;
      expect(await c.apply('Change it'), false);
      expect(c.definition, same(previous));
      expect(c.revision, 1);
      expect(c.messages, isEmpty);
      expect(c.error, contains('last working version'));
      c.dispose();
    },
  );
  test('failed persistence does not publish a model update', () async {
    final store = FailingApplicationStore(
      await SharedPreferences.getInstance(),
    );
    final c = AppWorkspaceController(
      project,
      openStore: () async => store,
      editor: editor(
        jsonEncode({'summary': 'Changed', 'app': changed.toJson()}),
      ),
    );
    await c.load();
    expect(await c.apply('Change it'), false);
    expect(c.definition!.title, 'Demo');
    expect(c.revision, 1);
    expect(c.messages, isEmpty);
    expect(store.load(project).messages, isEmpty);
    c.dispose();
  });
  test('invalid action targets cannot enter executable application state', () {
    expect(
      () => AppDefinition.fromJson({
        'title': 'App',
        'theme': 'indigo',
        'elements': [
          {
            'id': 'bad',
            'type': 'button',
            'label': 'Bad',
            'action': 'increment',
            'target': 'missing',
          },
        ],
      }),
      throwsFormatException,
    );
  });
  test(
    'startup restores selected project rather than returning to dashboard',
    () async {
      final store = StudioStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      const second = StudioProject(
        id: 'second',
        name: 'Second',
        description: '',
        type: 'Flutter',
        platforms: ['Web'],
        location: '',
      );
      final session = StudioSessionStore(store);
      await session.select(project.id);
      final c = StudioSessionController(session, [project, second]);
      expect(c.current!.id, project.id);
      c.dispose();
    },
  );
  testWidgets('current app opens with chat left and live preview right', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = StudioStore.fromPreferences(
      await SharedPreferences.getInstance(),
    );
    await tester.pumpWidget(
      StudioApp(store: store, initialProjects: const [project]),
    );
    await tester.pumpAndSettle();
    expect(find.text('Apply instruction'), findsOneWidget);
    expect(find.byType(LiveApplicationView), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Chat')).dx,
      lessThan(tester.getTopLeft(find.text('Application preview')).dx),
    );
    expect(find.text('Live · v1'), findsOneWidget);
  });
  testWidgets(
    'preview controls execute real actions and preserve state on a visual update',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: LiveApplicationView(definition: changed)),
        ),
      );
      await tester.tap(find.byTooltip('Increase My count'));
      await tester.pump();
      expect(find.text('1'), findsOneWidget);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveApplicationView(
              definition: AppDefinition(
                title: 'Another title',
                theme: 'pink',
                elements: changed.elements,
              ),
            ),
          ),
        ),
      );
      expect(find.text('1'), findsOneWidget);
    },
  );
  testWidgets('applying a chat instruction refreshes the visible application', (
    tester,
  ) async {
    final store = ApplicationStore.fromPreferences(
      await SharedPreferences.getInstance(),
    );
    final c = AppWorkspaceController(
      project,
      openStore: () async => store,
      editor: editor(
        jsonEncode({'summary': 'Added a counter', 'app': changed.toJson()}),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ProjectWorkspace(project: project, controller: c),
      ),
    );
    await tester.pumpAndSettle();
    final instruction = "${'Context ' * 260}Add a counter";
    await tester.enterText(
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText?.startsWith('For example:') == true,
      ),
      instruction,
    );
    await tester.tap(find.text('Apply instruction'));
    await tester.pumpAndSettle();
    expect(c.messages.where((m) => m.role == 'user').last.content, instruction);
    expect(find.text('Live · v2'), findsOneWidget);
    expect(find.text('My count'), findsOneWidget);
    expect(find.text('Added a counter', findRichText: true), findsOneWidget);
  });
  testWidgets('phone workspace switches between chat and preview', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = StudioStore.fromPreferences(
      await SharedPreferences.getInstance(),
    );
    await tester.pumpWidget(
      StudioApp(store: store, initialProjects: const [project]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(find.text('Application preview'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  test(
    'compact model operations are validated and do not mutate the original',
    () {
      final result = ApplicationEditor().applyEdits(changed, [
        {'op': 'setTitle', 'value': 'New title'},
        {'op': 'setTheme', 'value': 'pink'},
      ]);
      expect(result.title, 'New title');
      expect(result.theme, 'pink');
      expect(changed.title, 'Updated Demo');
      expect(
        () => ApplicationEditor().applyEdits(changed, [
          {'op': 'execute', 'value': 'shell'},
        ]),
        throwsFormatException,
      );
    },
  );
  testWidgets(
    'supported chat instructions update the app without an inference request',
    (tester) async {
      final store = ApplicationStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      final c = AppWorkspaceController(project, openStore: () async => store);
      await tester.pumpWidget(
        MaterialApp(
          home: ProjectWorkspace(project: project, controller: c),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.hintText?.startsWith('For example:') == true,
        ),
        'add a counter and change the theme to green',
      );
      await tester.tap(find.text('Apply instruction'));
      await tester.pumpAndSettle();
      expect(find.text('Live · v2'), findsOneWidget);
      expect(find.text('Counter'), findsOneWidget);
      expect(store.load(project).definition.theme, 'green');
    },
  );
  test('prototype edit survives native database close and reopen', () {
    return _exercisePrototype(live: false);
  });
  test(
    'mismatched prototype response preserves the saved starter after reopen',
    () {
      return _exercisePrototype(live: false, mismatch: true);
    },
  );
  test(
    'real local Qwen instruction updates a saved application revision',
    () async {
      // This opt-in test runs alone; widget-test HTTP mocking must be disabled.
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);
      await _exercisePrototype(live: true);
    },
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
