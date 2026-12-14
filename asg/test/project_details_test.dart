// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/project_details_controller.dart';
import 'package:asg/controllers/studio_session_controller.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/project_details_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_session_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/views/project_details_dialog.dart';
import 'package:asg/views/studio_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const original = StudioProject(
  id: 'details',
  name: 'Original',
  description: 'A simple welcome page',
  type: 'Flutter',
  platforms: ['Web', 'macOS'],
  location: '/existing/project',
);
const appKey = 'studio.application.v1.details';
const projectKey = 'studio.projects.v1';

class Records implements RecordStorage {
  final values = <String, String>{};
  final writes = <String>[];
  String? failKey, delayKey;
  Completer<void>? gate;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes.add(key);
    if (key == delayKey) await gate!.future;
    if (key == failKey) return false;
    values[key] = value;
    return true;
  }
}

class ConcurrentDetailsRecords extends Records
    implements ConditionalRecordStorage {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool held = true;

  Future<void> holdProjectWrite() async {
    if (!held) return;
    entered.complete();
    await release.future;
  }

  @override
  Future<bool> setString(String key, String value) async {
    if (key == projectKey) await holdProjectWrite();
    return super.setString(key, value);
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await holdProjectWrite();
    authorize();
    if (expected.entries.any((entry) => values[entry.key] != entry.value)) {
      throw StateError('Concurrent registry changed.');
    }
    values.addAll(updates);
  }
}

class ConcurrentInitialApplicationRecords extends Records
    implements ConditionalRecordStorage {
  final entered = Completer<void>();
  final release = Completer<void>();
  int applicationWrites = 0;
  Future<void> beforeApplicationWrite() async {
    if (++applicationWrites == 1) {
      entered.complete();
      await release.future;
    }
  }

  @override
  Future<bool> setString(String key, String value) async {
    if (key == appKey) await beforeApplicationWrite();
    return super.setString(key, value);
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (updates.containsKey(appKey)) await beforeApplicationWrite();
    authorize();
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Concurrent application changed.');
    }
    values.addAll(updates);
  }
}

void main() {
  late Records records;
  late StudioStore projects;
  late ProjectDetailsController controller;
  setUp(() async {
    records = Records();
    projects = StudioStore(records);
    await projects.save([original]);
    records.writes.clear();
    controller = ProjectDetailsController(
      original,
      ProjectDetailsStore(projects),
    );
  });
  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  test(
    'native first snapshot CAS preserves an application hidden by stale cache',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-first-snapshot-');
      final dbPath = '${root.path}/records.db';
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      var db = await databaseFactoryIo.openDatabase(dbPath);
      try {
        final first = await StudioDatabase.migrate(db, preferences);
        final untouched = StudioProject.fromJson({
          ...original.toJson(),
          'id': 'untouched',
          'name': 'Untouched',
        });
        await StudioStore(first).save([original, untouched]);
        final stale = ApplicationStore(first);
        await stale.saveInitial(untouched.id, stale.load(untouched));
        expect(first.getString('studio.application.v1.untouched'), isNotNull);
        expect(stale.load(untouched).definition.title, 'Untouched');
        final starter = stale.load(original);
        final second = await StudioDatabase.migrate(db, preferences);
        const actual = ApplicationSnapshot(
          AppDefinition(
            title: 'Actual app',
            theme: 'green',
            elements: [
              AppElement(
                id: 'welcome',
                kind: ElementKind.heading,
                label: 'Actual app',
              ),
            ],
          ),
          [ChatMessage(role: 'user', content: 'Keep my native history')],
          9,
        );
        await ApplicationStore(second).save(original.id, actual);
        expect(first.getString(appKey), isNull);
        final expected = {
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        };
        await expectLater(
          stale.saveInitial(original.id, starter),
          throwsStateError,
        );
        expect({
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        }, expected);
        await db.close();
        db = await databaseFactoryIo.openDatabase(dbPath);
        final reopened = await StudioDatabase.migrate(db, preferences);
        final restored = ApplicationStore(reopened).load(original);
        expect(restored.definition.toJson(), actual.definition.toJson());
        expect(restored.messages.single.content, 'Keep my native history');
        expect(restored.revision, 9);
        expect({
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        }, expected);
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'first starter freeze preserves a concurrent working application',
    () async {
      final data = ConcurrentInitialApplicationRecords();
      data.values[projectKey] = jsonEncode([original.toJson()]);
      final store = StudioStore(data);
      final owner = ProjectDetailsController(
        original,
        ProjectDetailsStore(store),
      );
      addTearDown(owner.dispose);
      final saving = owner.save('Renamed', 'New requirements');
      await data.entered.future;
      const actual = ApplicationSnapshot(
        AppDefinition(
          title: 'Actual app',
          theme: 'green',
          elements: [
            AppElement(
              id: 'notes',
              kind: ElementKind.notes,
              label: 'Notes',
              value: 'Keep this',
            ),
          ],
        ),
        [ChatMessage(role: 'user', content: 'Keep my conversation')],
        9,
      );
      await ApplicationStore(data).save(original.id, actual);
      final competing = Map.of(data.values);
      data.release.complete();
      final result = await saving;
      expect(data.values, competing);
      expect(result, isFalse);
      expect(owner.project, same(original));
      expect(owner.error, contains('could not be saved'));
      expect(owner.busy, isFalse);
      expect(await owner.save('Renamed', 'New requirements'), isTrue);
      expect(data.values[appKey], competing[appKey]);
      expect(data.applicationWrites, 2);
      final restored = ApplicationStore(data).load(store.load().single);
      expect(restored.definition.toJson(), actual.definition.toJson());
      expect(restored.messages.single.content, 'Keep my conversation');
      expect(restored.revision, 9);
      expect(owner.project.name, 'Renamed');
    },
  );

  for (final change in ['insertion', 'details']) {
    test(
      'details save preserves concurrent registry $change and retries after reopen',
      () async {
        final data = ConcurrentDetailsRecords();
        data.values[projectKey] = jsonEncode([original.toJson()]);
        final store = StudioStore(data);
        final applications = ApplicationStore(data);
        await applications.save(original.id, applications.load(original));
        final frozenApp = data.values[appKey];
        final owner = ProjectDetailsController(
          original,
          ProjectDetailsStore(store),
        );
        addTearDown(owner.dispose);
        final saving = owner.save('User rename', 'User requirements');
        await data.entered.future;
        const other = StudioProject(
          id: 'other',
          name: 'Other',
          description: 'Concurrent project',
          type: 'Flutter',
          platforms: ['Web'],
          location: '/other',
        );
        final changed = StudioProject.fromJson({
          ...original.toJson(),
          'name': 'Other owner rename',
        });
        final competing = change == 'insertion' ? [original, other] : [changed];
        data.values[projectKey] = jsonEncode(
          competing.map((p) => p.toJson()).toList(),
        );
        final before = Map.of(data.values);
        data.release.complete();
        expect(await saving, isFalse);
        expect(data.values, before);
        expect(owner.project, same(original));
        expect(owner.error, contains('could not be saved'));
        expect(owner.busy, isFalse);
        data.held = false;
        final reopened = ProjectDetailsController(
          store.load().singleWhere((p) => p.id == original.id),
          ProjectDetailsStore(store),
        );
        addTearDown(reopened.dispose);
        expect(await reopened.save('User rename', 'User requirements'), isTrue);
        expect(store.load().map((p) => p.id), competing.map((p) => p.id));
        expect(store.load().first.name, 'User rename');
        expect(store.load().first.description, 'User requirements');
        if (change == 'insertion') {
          expect(store.load().last.toJson(), other.toJson());
        }
        expect(data.values[appKey], frozenApp);
        expect(reopened.error, isNull);
      },
    );
  }

  test(
    'save preserves starter before metadata, other fields and export identity',
    () async {
      final applications = ApplicationStore(records);
      final before = applications.load(original);
      final input = GenerationInput(original, before.definition);
      final saved = GeneratedProject(
        directory: '/snapshot',
        sdk: '/sdk',
        python: 'python3',
        sources: input.fingerprints,
      );
      expect(await controller.save(' Renamed ', ' A task planner '), isTrue);
      final reopened = projects.load().single;
      expect(reopened.name, 'Renamed');
      expect(reopened.description, 'A task planner');
      expect(reopened.id, original.id);
      expect(reopened.type, original.type);
      expect(reopened.platforms, original.platforms);
      expect(reopened.location, original.location);
      expect(records.writes, [appKey, projectKey]);
      final restored = applications.load(reopened);
      expect(restored.definition.toJson(), before.definition.toJson());
      expect(restored.messages, isEmpty);
      expect(restored.revision, before.revision);
      expect(
        GenerationInput(reopened, restored.definition).compare(saved),
        GeneratedSnapshotStatus.outdated,
      );
      expect(input.compare(saved), GeneratedSnapshotStatus.current);
    },
  );

  test('existing application, interaction state, revision and chat stay byte-identical', () async {
    final app = ApplicationStore(records);
    const definition = AppDefinition(
      title: 'Actual app',
      theme: 'green',
      elements: [
        AppElement(
          id: 'counter',
          kind: ElementKind.counter,
          label: 'Count',
          value: '7',
        ),
        AppElement(
          id: 'notes',
          kind: ElementKind.notes,
          label: 'Notes',
          value: 'Keep this',
        ),
      ],
    );
    await app.save(
      original.id,
      const ApplicationSnapshot(definition, [
        ChatMessage(role: 'user', content: 'Keep my conversation'),
      ], 9),
    );
    final raw = records.values[appKey];
    records.writes.clear();
    expect(await controller.save('Renamed', 'Different requirements'), isTrue);
    expect(records.writes, [projectKey]);
    expect(records.values[appKey], raw);
    expect(app.load(projects.load().single).revision, 9);
  });

  test('invalid name and blank requirements never write', () async {
    for (final name in ['', '  ', 'a/b', r'a\b', 'a\nb']) {
      expect(await controller.save(name, 'Requirements'), isFalse);
      expect(controller.error, isNotNull);
    }
    expect(await controller.save('Valid', '   '), isFalse);
    expect(controller.error, contains('Describe'));
    expect(records.writes, isEmpty);
  });

  test('failed starter preservation prevents metadata update', () async {
    final raw = records.values[projectKey];
    records.failKey = appKey;
    expect(await controller.save('Changed', 'Requirements'), isFalse);
    expect(records.values[projectKey], raw);
    expect(records.writes, [appKey]);
    expect(controller.project, same(original));
    expect(controller.busy, isFalse);
  });

  test(
    'failed metadata write retains original and retries without replacing app',
    () async {
      final raw = records.values[projectKey];
      records.failKey = projectKey;
      expect(await controller.save('Changed', 'Requirements'), isFalse);
      expect(records.values[projectKey], raw);
      expect(controller.project, same(original));
      expect(controller.error, contains('could not be saved'));
      final frozen = records.values[appKey];
      records.failKey = null;
      expect(await controller.save('Changed', 'Requirements'), isTrue);
      expect(controller.error, isNull);
      expect(records.values[appKey], frozen);
    },
  );

  test(
    'missing duplicate stale and corrupt records fail without overwriting',
    () async {
      final changed = StudioProject(
        id: original.id,
        name: 'Other writer',
        description: original.description,
        type: original.type,
        platforms: original.platforms,
        location: original.location,
      );
      for (final all in [
        <StudioProject>[],
        [original, original],
        [changed],
      ]) {
        await projects.save(all);
        records.writes.clear();
        final raw = records.values[projectKey];
        expect(await controller.save('Changed', 'Requirements'), isFalse);
        expect(records.values[projectKey], raw);
        expect(records.writes, isEmpty);
      }
      await projects.save([original]);
      records.values[appKey] = 'corrupt';
      records.writes.clear();
      expect(await controller.save('Changed', 'Requirements'), isFalse);
      expect(records.values[appKey], 'corrupt');
      expect(records.writes, isEmpty);
    },
  );

  test(
    'rereads metadata after starter write and preserves unrelated projects',
    () async {
      records.delayKey = appKey;
      records.gate = Completer<void>();
      final save = controller.save('Changed', 'Requirements');
      const other = StudioProject(
        id: 'other',
        name: 'Other',
        description: 'Other',
        type: 'Flutter',
        platforms: ['Web'],
        location: '',
      );
      await projects.save([original, other]);
      records.gate!.complete();
      expect(await save, isTrue);
      expect(projects.load().last.toJson(), other.toJson());
    },
  );

  test('changed original during starter save cannot be overwritten', () async {
    records.delayKey = appKey;
    records.gate = Completer<void>();
    final saving = controller.save('Changed', 'Requirements');
    final replacement = StudioProject(
      id: original.id,
      name: 'Other writer',
      description: original.description,
      type: original.type,
      platforms: original.platforms,
      location: original.location,
    );
    await projects.save([replacement]);
    records.gate!.complete();
    expect(await saving, isFalse);
    expect(projects.load().single.name, 'Other writer');
    expect(controller.error, contains('Reopen'));
  });

  test(
    'busy and disposed workflows cannot start more writes or publish late',
    () async {
      records.delayKey = appKey;
      records.gate = Completer<void>();
      final saving = controller.save('Changed', 'Requirements');
      expect(controller.busy, isTrue);
      expect(await controller.save('Other', 'Requirements'), isFalse);
      controller.dispose();
      records.gate!.complete();
      expect(await saving, isFalse);
      expect(controller.project, same(original));
      expect(records.writes, [appKey]);
      expect(await controller.save('Other', 'Requirements'), isFalse);
    },
  );

  test(
    'dispose during metadata commit keeps durable result but never publishes',
    () async {
      await ApplicationStore(records)
          .save(original.id, ApplicationStore(records).load(original));
      records.delayKey = projectKey;
      records.gate = Completer<void>();
      final saving = controller.save('Changed', 'Requirements');
      await Future<void>.delayed(Duration.zero);
      controller.dispose();
      records.gate!.complete();
      expect(await saving, isFalse);
      expect(controller.project, same(original));
      expect(projects.load().single.name, 'Changed');
    },
  );

  test(
    'session refresh publishes saved metadata without changing selection',
    () async {
      records.values['studio.lastProject.v1'] = original.id;
      final session = StudioSessionController(StudioSessionStore(projects), [
        original,
      ]);
      expect(await controller.save('Changed', 'Requirements'), isTrue);
      records.writes.clear();
      session.refreshCurrent();
      expect(session.current!.name, 'Changed');
      expect(records.values['studio.lastProject.v1'], original.id);
      expect(records.writes, isEmpty);
      session.dispose();
    },
  );

  testWidgets(
    'editor retains input after failure and disables close while saving',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                barrierDismissible: false,
                builder: (_) => ProjectDetailsDialog(controller: controller),
              ),
              child: const Text('Edit'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Original'),
        'Changed',
      );
      records.failKey = projectKey;
      records.delayKey = appKey;
      records.gate = Completer<void>();
      await tester.tap(find.text('Save details'));
      await tester.pump();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
            .onPressed,
        isNull,
      );
      expect(
        tester.widget<PopScope>(find.byType(PopScope).last).canPop,
        isFalse,
      );
      records.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Changed'), findsOneWidget);
      expect(find.textContaining('could not be saved'), findsOneWidget);
      records.failKey = null;
      await tester.tap(find.text('Save details'));
      await tester.pumpAndSettle();
      expect(find.text('Project details'), findsNothing);
      expect(projects.load().single.name, 'Changed');
    },
  );

  testWidgets(
    'home updates header while retaining live prototype across editor and reopen',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StudioHome(store: projects, projects: [original]),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit project details'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Original'),
        'Renamed',
      );
      await tester.enterText(
        find.widgetWithText(TextField, original.description),
        'A task planner',
      );
      await tester.tap(find.text('Save details'));
      await tester.pumpAndSettle();
      expect(find.text('Renamed'), findsOneWidget);
      expect(
        ApplicationStore(records).load(projects.load().single).definition.title,
        'Original',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          home: StudioHome(store: projects, projects: projects.load()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Renamed'), findsOneWidget);
      expect(find.byTooltip('Edit project details'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'details editor is unavailable while preview changes are saving',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const definition = AppDefinition(
        title: 'Counter app',
        theme: 'green',
        elements: [
          AppElement(
            id: 'count',
            kind: ElementKind.counter,
            label: 'Count',
            value: '0',
          ),
        ],
      );
      await ApplicationStore(records)
          .save(original.id, const ApplicationSnapshot(definition, [], 1));
      records.delayKey = appKey;
      records.gate = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: StudioHome(store: projects, projects: [original]),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Increase Count'));
      await tester.pump();
      final edit = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == 'Edit project details',
      );
      expect(tester.widget<IconButton>(edit).onPressed, isNull);
      records.gate!.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(edit).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
