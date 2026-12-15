// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/models/app_definition.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/saved_html_starter.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/plan_task_import.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter_test/flutter_test.dart';

class InputRecords implements ConditionalRecordStorage {
  final values = <String, String>{}, durable = <String, String>{};
  Map<String, String?>? lastExpected;
  Map<String, String>? lastUpdates;
  Completer<void>? entered, gate;
  int attempts = 0, writes = 0;
  bool lostAck = false;
  String? Function(String key, String? value)? onRead;
  @override
  String? getString(String key) =>
      onRead?.call(key, values[key]) ?? values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Use CAS');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    attempts++;
    lastExpected = Map.of(expected);
    lastUpdates = Map.of(updates);
    entered?.complete();
    await gate?.future;
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('Durable input changed');
    }
    authorize();
    durable.addAll(updates);
    values.addAll(updates);
    writes++;
    if (lostAck) throw StateError('Acknowledgment lost');
  }

  void put(String key, String value) {
    values[key] = value;
    durable[key] = value;
  }

  void refresh() {
    values
      ..clear()
      ..addAll(durable);
  }
}

StudioProject project({bool html = false, String description = 'Original'}) =>
    StudioProject(
      id: 'project',
      name: 'Project',
      description: description,
      type: html ? 'HTML' : 'Flutter',
      platforms: ['Web'],
      location: html ? '/supplied/export' : '',
    );
RequirementsBoard board() => RequirementsBoard(
  revision: 3,
  requirements: [
    ProjectRequirement(
      id: 'R1',
      title: 'Preserve work',
      acceptance: 'Import current tasks',
    ),
  ],
  tasks: [
    DevelopmentTask(
      id: 'Existing',
      requirementId: 'R1',
      title: 'Existing work',
      status: TaskStatus.done,
    ),
  ],
);
const proposal =
    '```asg-tasks\n{"version":1,"tasks":[{"id":"T1","requirementId":"R1","title":"First","dependencies":["Existing"]},{"id":"T2","requirementId":"R1","title":"Second","dependencies":["T1"]}]}\n```';

List<ChatMessage> review(
  InputRecords records,
  StudioProject selected, {
  String suffix = '',
}) {
  final messages = [
    ChatMessage(
      role: 'assistant',
      content: '$proposal$suffix',
      planContext: PlanApprovalStore(records).contextFor(selected),
    ),
  ];
  records.put(
    'studio.chat.v1.project',
    jsonEncode(messages.map((m) => m.toJson()).toList()),
  );
  return messages;
}

List<ChatMessage> seed(InputRecords records, StudioProject selected) {
  records.put('studio.projects.v1', jsonEncode([selected.toJson()]));
  records.put(RequirementsStore.key(selected.id), jsonEncode(board().toJson()));
  if (selected.type == 'HTML') {
    records.put(
      HtmlStarterStore.key,
      jsonEncode([
        SavedHtmlStarter(
          directory: selected.location,
          input: HtmlSiteInput(
            title: 'Original starter',
            description: 'Supplied description',
          ),
        ).toJson(),
      ]),
    );
  }
  records.put('studio.planApproval.v1.project', 'RETAINED_APPROVAL_BYTES');
  records.put('studio.generation.v1.project', 'RETAINED_WORKING_BYTES');
  records.put('unrelated', 'retained');
  return review(records, selected);
}

class LegacyRecords implements RecordStorage {
  final values = <String, String>{};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    return true;
  }
}

void main() {
  test('same-cache planning change at admission refuses without durable board writes', () async {
    final records = InputRecords(), selected = project();
    final messages = seed(records, selected);
    final before = Map.of(records.durable);
    records.entered = Completer<void>();
    records.gate = Completer<void>();
    final pending = PlanTaskImport(records).add(selected, messages);
    final refused = expectLater(pending, throwsStateError);
    try {
      await records.entered!.future.timeout(const Duration(seconds: 2));
      records.values['studio.chat.v1.project'] = 'Changed local input';
      records.gate!.complete();
      await refused;
      expect(records.durable, before);
      expect(records.writes, 0);
    } finally {
      if (records.gate?.isCompleted == false) records.gate!.complete();
      await pending.catchError((Object _) {});
    }
  });
  test(
    'repeated raw input changes are rejected even when decoded board is equal',
    () async {
      final records = InputRecords(), selected = project();
      final messages = seed(records, selected),
          before = Map.of(records.durable);
      var reads = 0;
      records.onRead = (key, value) {
        if (key == RequirementsStore.key(selected.id) && ++reads == 2) {
          records.values[key] = ' $value';
          return ' $value';
        }
        return value;
      };
      await expectLater(
        PlanTaskImport(records).add(selected, messages),
        throwsStateError,
      );
      expect(records.attempts, 0);
      expect(records.durable, before);
    },
  );
  test(
    'committed task import lost acknowledgment is not replayed or compensated',
    () async {
      final records = InputRecords(), selected = project();
      final messages = seed(records, selected);
      records.lostAck = true;
      await expectLater(
        PlanTaskImport(records).add(selected, messages),
        throwsStateError,
      );
      final committed = Map.of(records.durable);
      expect(RequirementsStore(records).load(selected.id).revision, 4);
      expect(records.writes, 1);
      await expectLater(
        PlanTaskImport(records).add(selected, messages),
        throwsStateError,
      );
      expect(records.attempts, 1);
      expect(records.durable, committed);
    },
  );

  test('import retains original requirements writer lock and ordinary revision semantics', () async {
    final records = InputRecords(), selected = project();
    final messages = seed(records, selected);
    records.entered = Completer<void>();
    records.gate = Completer<void>();
    final pending = PlanTaskImport(records).add(selected, messages);
    try {
      await records.entered!.future.timeout(const Duration(seconds: 2));
      await expectLater(
        RequirementsStore(records).save(selected.id, board(), board()),
        throwsStateError,
      );
      expect(records.attempts, 1);
      records.gate!.complete();
      await pending;
      expect(records.lastExpected!.keys.toSet(), {
        'studio.projects.v1',
        'studio.chat.v1.project',
        RequirementsStore.key(selected.id),
        'studio.application.v1.project',
      });
      expect(records.lastExpected!['studio.application.v1.project'], isNull);
      records.entered = records.gate = null;
      final current = RequirementsStore(records).load(selected.id);
      final saved = await RequirementsStore(records)
          .save(selected.id, current, current);
      expect(saved.revision, 5);
      expect(records.lastExpected!.keys, [RequirementsStore.key(selected.id)]);
    } finally {
      if (records.gate?.isCompleted == false) records.gate!.complete();
      await pending;
    }
  });
  test('additional expectations are frozen before caller authorization and ordinary save still uses one CAS', () async {
    final records = InputRecords(), selected = project();
    seed(records, selected);
    records.put('marker', 'old');
    final inputs = <String, String?>{'marker': 'old'};
    final saved = await RequirementsStore(records).save(
      selected.id,
      board(),
      board(),
      additionalExpectedInputs: inputs,
      authorize: () {
        inputs['marker'] = 'new';
      },
    );
    expect(saved.revision, 4);
    expect(records.attempts, 1);
    expect(records.lastExpected!['marker'], 'old');
    expect(records.values['marker'], 'old');
  });
  test(
    'legacy injected storage keeps successful immediate-prewrite compatibility',
    () async {
      final source = InputRecords(), selected = project();
      final messages = seed(source, selected);
      final records = LegacyRecords()..values.addAll(source.values);
      await PlanTaskImport(records).add(selected, messages);
      expect(records.writes, 1);
      expect(
        RequirementsStore(records).load(selected.id).tasks.map((t) => t.id),
        ['Existing', 'T1', 'T2'],
      );
    },
  );

  for (final input in ['chat', 'prototype', 'catalog', 'html starter']) {
    test(
      'durable-only $input change during board admission refuses stale task import',
      () async {
        final records = InputRecords();
        var selected = project(html: input == 'html starter');
        final messages = seed(records, selected);
        final previousBoard =
            records.values[RequirementsStore.key(selected.id)];
        records.entered = Completer<void>();
        records.gate = Completer<void>();
        final pending = PlanTaskImport(records).add(selected, messages);
        final refused = expectLater(pending, throwsA(isA<StateError>()));
        try {
          await records.entered!.future.timeout(const Duration(seconds: 2));
          if (input == 'chat') {
            final changed = ChatMessage(
              role: 'assistant',
              content: '$proposal\nReviewed replacement',
              planContext: messages.single.planContext,
            );
            records.durable['studio.chat.v1.project'] = jsonEncode([
              changed.toJson(),
            ]);
          } else if (input == 'prototype') {
            records.durable['studio.application.v1.project'] = jsonEncode({
              'definition': const AppDefinition(
                title: 'Changed prototype',
                theme: 'green',
                elements: [
                  AppElement(
                    id: 'heading',
                    kind: ElementKind.heading,
                    label: 'Changed',
                  ),
                ],
              ).toJson(),
              'revision': 2,
              'messages': [],
            });
          } else if (input == 'catalog') {
            records.durable['studio.projects.v1'] = jsonEncode([
              project(description: 'Changed').toJson(),
            ]);
          } else {
            records.durable[HtmlStarterStore.key] = jsonEncode([
              SavedHtmlStarter(
                directory: selected.location,
                input: HtmlSiteInput(
                  title: 'Changed starter',
                  description: 'Supplied description',
                ),
              ).toJson(),
            ]);
          }
          final changed = Map.of(records.durable);
          records.gate!.complete();
          await refused;
          expect(records.durable, changed);
          expect(
            records.values[RequirementsStore.key(selected.id)],
            previousBoard,
          );
          expect(records.writes, 0);
          // Explicit fresh review binds the new inputs; no model request occurs.
          records.refresh();
          records.entered = records.gate = null;
          if (input == 'catalog') selected = project(description: 'Changed');
          final fresh = review(records, selected);
          final before = Map.of(records.durable);
          await PlanTaskImport(records).add(selected, fresh);
          final saved = RequirementsStore(records).load(selected.id);
          expect(saved.revision, 4);
          expect(saved.tasks.map((t) => t.id), ['Existing', 'T1', 'T2']);
          expect(saved.tasks.first.status, TaskStatus.done);
          expect(
            saved.tasks.skip(1).every((t) => t.status == TaskStatus.queued),
            true,
          );
          expect(records.durable, {
            ...before,
            RequirementsStore.key(selected.id): jsonEncode(saved.toJson()),
          });
          expect(records.writes, 1);
        } finally {
          if (records.gate?.isCompleted == false) records.gate!.complete();
          await pending.catchError((Object _) {});
        }
      },
    );
  }
}
