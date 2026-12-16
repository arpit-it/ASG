// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'record_storage.dart';
import 'studio_database.dart';

import '../models/app_definition.dart';
import '../models/structured_proposal_json.dart';
import '../models/chat_message.dart';
import '../models/project.dart';

class ApplicationSnapshot {
  const ApplicationSnapshot(this.definition, this.messages, this.revision);
  final AppDefinition definition;
  final List<ChatMessage> messages;
  final int revision;
}

class ApplicationStore {
  ApplicationStore(this.records);
  ApplicationStore.fromPreferences(SharedPreferences preferences)
    : this(PreferenceRecords(preferences));
  final RecordStorage records;
  static Future<ApplicationStore> open() async =>
      ApplicationStore(await StudioDatabase.open());
  ApplicationSnapshot load(StudioProject project) {
    final raw = records.getString('studio.application.v1.${project.id}');
    if (raw == null) return ApplicationSnapshot(starter(project), const [], 1);
    final value = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    final data = value as Map<String, dynamic>;
    return ApplicationSnapshot(
      AppDefinition.fromJson(data['definition'] as Map<String, dynamic>),
      (data['messages'] as List)
          .map((m) => ChatMessage.fromJson(Map<String, dynamic>.from(m as Map)))
          .toList(),
      data['revision'] as int,
    );
  }

  /// Bind decoded state to the exact record observed before loading it.
  ({ApplicationSnapshot state, String? record}) loadForUpdate(
    StudioProject project,
  ) {
    final key = 'studio.application.v1.${project.id}';
    final record = records.getString(key);
    final state = load(project);
    if (records.getString(key) != record) {
      throw StateError('Application changed while loading.');
    }
    return (state: state, record: record);
  }

  /// Refuse stale workspace writes without replacing another owner's output.
  Future<String> saveExpected(
    String id,
    ApplicationSnapshot state, {
    required String? expectedRecord,
    void Function()? authorize,
  }) async {
    final encoded = _encode(state);
    final storage = records;
    if (storage is ConditionalRecordStorage) {
      final key = 'studio.application.v1.$id';
      await storage.commitRecords(
        expected: {key: expectedRecord},
        updates: {key: encoded},
        authorize: authorize ?? () {},
      );
    } else {
      authorize?.call();
      await save(id, state);
    }
    return encoded;
  }

  String _encode(ApplicationSnapshot state) => jsonEncode({
    'definition': state.definition.toJson(),
    'messages': state.messages.map((m) => m.toJson()).toList(),
    'revision': state.revision,
  });

  /// Preserve a first starter only while no durable application exists.
  Future<void> saveInitial(String id, ApplicationSnapshot state) async {
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      await save(id, state);
      return;
    }
    final key = 'studio.application.v1.$id';
    await storage.commitRecords(
      expected: {key: null},
      updates: {key: _encode(state)},
      authorize: () {},
    );
  }

  Future<void> save(String id, ApplicationSnapshot state) async {
    if (!await records.setString('studio.application.v1.$id', _encode(state))) {
      throw StateError('Application update could not be saved.');
    }
  }

  AppDefinition starter(StudioProject project) {
    final idea = project.description.toLowerCase();
    return AppDefinition(
      title: project.name,
      theme: 'indigo',
      elements: [
        AppElement(
          id: 'welcome',
          kind: ElementKind.heading,
          label: project.name,
        ),
        if (RegExp(r'task|planner|todo|inventory|record|item|habit')
            .hasMatch(idea))
          const AppElement(
            id: 'tasks',
            kind: ElementKind.taskList,
            label: 'My items',
          )
        else
          AppElement(
            id: 'intro',
            kind: ElementKind.text,
            label: project.description.split('\n').first.isEmpty
                ? 'Welcome to your application.'
                : project.description.split('\n').first,
          ),
      ],
    );
  }
}
