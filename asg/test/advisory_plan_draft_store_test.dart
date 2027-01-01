// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_linked_commit_context.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_advisory_record.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/advisory_plan_draft_store.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/requirements_store.dart';

import 'imported_linked_commit_proposal_test.dart'
    show contextWithText, linkedApprovedPlan;
import 'imported_linked_commit_context_test.dart' show planningInspection;

class DraftRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
  Future<void> Function()? beforeWrite;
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
    if (updates.isNotEmpty) await beforeWrite?.call();
    authorize();
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Changed');
    }
    values.addAll(updates);
  }
}

({
  DraftRecords records,
  AdvisoryPlanDraftStore store,
  ImportedAdvisoryRecord answer,
})
draftFixture({
  ImportedLinkedCommitContext? captured,
  String answer = 'Explain greeting',
  String sourceText = 'void main() {}\n',
}) {
  final records = DraftRecords(),
      context = captured ?? contextWithText(sourceText);
  final root = context.root;
  records.values[InspectedFolderStore.key] = jsonEncode([root]);
  records.values[ImportedLinkedCommitSourceStore.runtimeKey] = jsonEncode(
    RuntimeSetup(python: context.sourceRecord.request.roots.python).toJson(),
  );
  records.values[ImportedLinkedCommitSourceStore.key(
    root,
  )] = ImportedLinkedCommitSourceHistory(
    latest: context.sourceRecord,
    lastObserved: context.sourceRecord,
  ).recordJson;
  records.values[ImportedPlanStore.key(root)] = jsonEncode(
    linkedApprovedPlan(context, text: 'Previous approved plan').toJson(),
  );
  final value = ImportedAdvisoryRecord.decode(
    jsonEncode({
      'version': 1,
      'root': root,
      'question': 'Explain',
      'contextDigest': 'a' * 64,
      'requestDigest': 'b' * 64,
      'endpoint': 'http://127.0.0.1:8765/v1/',
      'model': 'Qwen3.8-27B-4bit',
      'outputTokens': 1024,
      'responseModel': 'Qwen3.8-27B-4bit',
      'answer': answer,
      'recordedAt': '2026-12-17T00:00:00.000Z',
    }),
  );
  records.values[ImportedAdvisoryStore.key(root)] = value.encode();
  return (
    records: records,
    store: AdvisoryPlanDraftStore(records),
    answer: value,
  );
}

void main() {
  test(
    'reviewed advice becomes exact unapproved source-bound draft only',
    () async {
      final f = draftFixture();
      final before = Map.of(f.records.values);
      final selected = await f.store.prepare(
        planningInspection(),
        f.answer,
        () {},
      );
      final result = await f.store.save(selected, () {});
      expect(result.approved, false);
      expect(result.text, selected.text);
      expect(result.context, selected.source.recordJson);
      expect(result.text, contains(selected.answerDigest));
      expect(f.records.values, {
        ...before,
        ImportedPlanStore.key('/project'): jsonEncode(result.toJson()),
      });
    },
  );
  for (final key in [
    ImportedAdvisoryStore.key('/project'),
    ImportedLinkedCommitSourceStore.key('/project'),
    ImportedLinkedCommitSourceStore.runtimeKey,
    InspectedFolderStore.key,
    RequirementsStore.key(InspectedFolderStore.workspaceId('/project')),
    ImportedPlanStore.key('/project'),
  ]) {
    test('changed frozen input refuses atomic save $key', () async {
      final f = draftFixture();
      final selected = await f.store.prepare(
        planningInspection(),
        f.answer,
        () {},
      );
      f.records.values[key] = 'changed';
      final before = Map.of(f.records.values);
      await expectLater(f.store.save(selected, () {}), throwsStateError);
      expect(f.records.values, before);
    });
  }
  test('typed draft cannot approve or substitute reviewed text', () async {
    final f = draftFixture();
    final selected = await f.store.prepare(
      planningInspection(),
      f.answer,
      () {},
    );
    final plans = ImportedPlanStore(
      f.records,
      capturedLinkedCommit: selected.source,
    );
    final before = Map.of(f.records.values);
    await expectLater(
      plans.save(
        selected.inspection,
        selected.previous,
        selected.text,
        approved: true,
        advisoryDraft: selected,
      ),
      throwsStateError,
    );
    await expectLater(
      plans.save(
        selected.inspection,
        selected.previous,
        'Other',
        approved: false,
        advisoryDraft: selected,
      ),
      throwsStateError,
    );
    expect(f.records.values, before);
  });
  test(
    'oversized answer plus provenance refuses before replacing prior plan',
    () async {
      final f = draftFixture(answer: 'x' * 12000);
      final before = Map.of(f.records.values);
      await expectLater(
        f.store.prepare(planningInspection(), f.answer, () {}),
        throwsFormatException,
      );
      expect(f.records.values, before);
    },
  );
  for (final key in [
    ImportedAdvisoryStore.key('/project'),
    ImportedLinkedCommitSourceStore.key('/project'),
    ImportedLinkedCommitSourceStore.runtimeKey,
    InspectedFolderStore.key,
    RequirementsStore.key(InspectedFolderStore.workspaceId('/project')),
    ImportedPlanStore.key('/project'),
  ]) {
    test('late atomic read-set change refuses $key', () async {
      final f = draftFixture();
      final selected = await f.store.prepare(
        planningInspection(),
        f.answer,
        () {},
      );
      final before = Map.of(f.records.values);
      f.records.beforeWrite = () async {
        f.records.values[key] = 'concurrent replacement';
      };
      await expectLater(f.store.save(selected, () {}), throwsStateError);
      expect(f.records.values, {...before, key: 'concurrent replacement'});
    });
  }
  test(
    'deleted saved answer refuses and preserves previous approved plan',
    () async {
      final f = draftFixture();
      final selected = await f.store.prepare(
        planningInspection(),
        f.answer,
        () {},
      );
      f.records.values.remove(ImportedAdvisoryStore.key('/project'));
      final before = Map.of(f.records.values);
      await expectLater(f.store.save(selected, () {}), throwsStateError);
      expect(f.records.values, before);
    },
  );
  test('different selected original source cannot use this handoff', () async {
    final f = draftFixture();
    final selected = await f.store.prepare(
      planningInspection(),
      f.answer,
      () {},
    );
    final before = Map.of(f.records.values);
    await expectLater(
      ImportedPlanStore(
        f.records,
        capturedLinkedCommit: contextWithText('void main() { /* other */ }'),
      ).save(
        selected.inspection,
        selected.previous,
        selected.text,
        approved: false,
        advisoryDraft: selected,
      ),
      throwsStateError,
    );
    expect(f.records.values, before);
  });
}
