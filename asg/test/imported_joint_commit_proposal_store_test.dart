// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:async';

import 'package:asg/controllers/project_instruction_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_setup_store.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'project_instruction_controller_test.dart' show InstructionHost;
import 'imported_linked_commit_source_controller_test.dart'
    show readyHead, sourceController, SourceHost, readSource, sourceInspection;
import 'imported_linked_commit_source_wire_test.dart'
    show linkedSourceData, rehashManifest;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

import 'package:asg/services/imported_joint_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/saved_linked_source_document_plan_store.dart';
import 'package:asg/models/imported_joint_commit_proposal.dart';
import 'package:asg/models/imported_joint_commit_proposal_record.dart';
import 'package:asg/controllers/imported_linked_source_document_plan_controller.dart';
import 'package:asg/controllers/imported_linked_source_document_advisory_controller.dart';

import 'imported_linked_source_document_advisory_controller_test.dart'
    show closeJoint;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_joint_commit_proposal_test.dart' show comparisonRecord;

class TwoFileSourceHost extends SourceHost {
  @override
  Future<ImportedLinkedCommitSourceObservation> inspect(
    ImportedLinkedCommitSourceIntent request,
  ) async {
    calls++;
    final d = linkedSourceData(request), files = d['files'] as List;
    final copy = Map<String, dynamic>.from(files.single as Map<String, dynamic>)
      ..['path'] = 'lib/other.dart';
    files.add(copy);
    (d['manifest'] as List).add({
      'path': 'lib/other.dart',
      'mode': copy['mode'],
      'git_blob': copy['git_blob'],
    });
    rehashManifest(d);
    d['object_bytes'] = 200;
    d['object_acquisition']['expanded_bytes'] = 200;
    return ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(d),
      request: request,
    );
  }
}

class ReentrantComparisonRecords extends ProposalRecords {
  String? trigger;
  void Function()? withdraw;
  @override
  String? getString(String key) {
    final value = super.getString(key);
    if (key == trigger) {
      trigger = null;
      withdraw?.call();
    }
    return value;
  }
}

Future<
  (
    ProposalRecords,
    ImportedLinkedSourceDocumentAdvisoryController,
    ImportedLinkedSourceDocumentPlanController,
    ImportedJointCommitProposalStore,
  )
>
comparisonStoreFixture({
  ProposalRecords? records,
  bool twoFiles = false,
  bool withPublic = false,
}) async {
  final r = records ?? await indexRecords();
  if (records != null) r.values.addAll((await indexRecords()).values);
  await ModelSettingsStore(r).save(const LocalModelConfig());
  final head = await readyHead(r),
      source = sourceController(
        r,
        head,
        twoFiles ? TwoFileSourceHost() : SourceHost(),
      );
  if (twoFiles) source.setPaths(['lib/main.dart', 'lib/other.dart']);
  if (withPublic) {
    r.values[PublicGitRefSelectionStore.key(source.root)] = publicLocalRecord(
      root: source.root,
      commit: 'b' * 40,
    );
    final target = (await source.preparePublicTarget())!;
    await source.acceptPublicTarget(target, confirmed: true);
  }
  await readSource(source);
  final docs = ProjectInstructionController(
    root: source.root,
    setupStore: RuntimeSetupStore(r),
    host: InstructionHost(),
  );
  await docs.read(['AGENTS.md'], confirm: (_) async => true);
  final joint = ImportedLinkedSourceDocumentAdvisoryController(
    source: source,
    documents: docs,
    inspection: sourceInspection,
  );
  final plan = joint.preparePlan()!;
  await plan.load();
  await plan.saveDraft('Review greeting with captured instructions');
  await plan.decide(true);
  expect(plan.approved, true);
  final store = ImportedJointCommitProposalStore(
    r,
    planStore: plan.store as SavedLinkedSourceDocumentPlanStore,
    owner: plan,
  );
  return (r, joint, plan, store);
}

ImportedJointCommitProposalRecord selectedRecord(
  JointComparisonSelection selected,
) => ImportedJointCommitProposalRecord.create(
  proposal: ImportedJointCommitProposal.create(
    context: selected.context,
    planRaw: selected.planRaw,
    path: 'lib/main.dart',
    replacement: "String greeting() => 'Reviewed change';\n",
  ),
  recordedAt: DateTime.utc(2026, 12, 17),
);
void closeComparisonFixture(
  ImportedLinkedSourceDocumentAdvisoryController joint,
  ImportedLinkedSourceDocumentPlanController plan,
) {
  plan.dispose();
  closeJoint(joint);
}

void main() {
  test('actual original joint plan save binds fixed read set and updates only new comparison', () async {
    final (r, joint, plan, store) = await comparisonStoreFixture();
    final before = Map.of(r.values),
        selected = store.read(),
        lease = store.acquire();
    try {
      await store.verify(selected, () {}, lease: lease);
      final record = selectedRecord(selected);
      await store.save(record, selected, () {}, lease: lease);
      expect(store.history(plan.root).record!.encode(), record.encode());
      final changed = {
        for (final key in {...before.keys, ...r.values.keys})
          if (before[key] != r.values[key]) key,
      };
      expect(changed, {ImportedJointCommitProposalStore.key(plan.root)});
      expect(
        selected.inputs[ImportedPlanStore.key(plan.root)],
        selected.planRaw,
      );
    } finally {
      store.release(lease);
      closeComparisonFixture(joint, plan);
    }
  });
  test(
    'source document and plan withdrawal inside authorization prevent writes',
    () async {
      for (final what in ['source', 'documents', 'plan']) {
        final (r, joint, plan, store) = await comparisonStoreFixture();
        final selected = store.read(),
            record = selectedRecord(selected),
            lease = store.acquire(),
            before = Map.of(r.values);
        try {
          await expectLater(
            store.save(record, selected, () {
              if (what == 'documents') joint.documents.invalidateSelection();
              if (what == 'source') {
                r.values[ImportedLinkedCommitSourceStore.key(plan.root)] =
                    'changed';
              }
              if (what == 'plan') {
                r.values[ImportedPlanStore.key(plan.root)] = 'changed';
              }
            }, lease: lease),
            throwsStateError,
          );
          expect(
            r.values[ImportedJointCommitProposalStore.key(plan.root)],
            before[ImportedJointCommitProposalStore.key(plan.root)],
          );
        } finally {
          store.release(lease);
          closeComparisonFixture(joint, plan);
        }
      }
    },
  );
  test(
    'competing history raw and corrupt record cannot be replaced silently',
    () async {
      final (r, joint, plan, store) = await comparisonStoreFixture();
      final selected = store.read(),
          lease = store.acquire(),
          key = ImportedJointCommitProposalStore.key(plan.root);
      r.values[key] = 'corrupt';
      try {
        expect(() => store.history(plan.root), throwsFormatException);
        await expectLater(
          store.save(selectedRecord(selected), selected, () {}, lease: lease),
          throwsStateError,
        );
        expect(r.values[key], 'corrupt');
      } finally {
        store.release(lease);
        closeComparisonFixture(joint, plan);
      }
    },
  );
  test('real cold database preserves historical new record but restores no plan capability', () async {
    final dir = await Directory.systemTemp.createTemp(
      'asg-joint-comparison-db-',
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final path = '${dir.path}/records.db';
    var database = await databaseFactoryIo.openDatabase(path);
    try {
      var records = await StudioDatabase.migrate(database, prefs);
      final saved = comparisonRecord(),
          key = ImportedJointCommitProposalStore.key(saved.root);
      await records.setString(key, saved.encode());
      await database.close();
      database = await databaseFactoryIo.openDatabase(path);
      records = await StudioDatabase.migrate(database, prefs);
      final store = ImportedJointCommitProposalStore(records);
      expect(store.history(saved.root).record!.encode(), saved.encode());
      expect(() => store.read(), throwsStateError);
      expect(records.getString(ImportedPlanStore.key(saved.root)), isNull);
    } finally {
      await database.close();
      await dir.delete(recursive: true);
    }
  });
  test(
    'last reentrant input getter cannot retain direct store capability',
    () async {
      for (final what in ['documents', 'plan']) {
        final records = ReentrantComparisonRecords();
        final (r, joint, plan, store) = await comparisonStoreFixture(
          records: records,
        );
        final selected = store.read(),
            record = selectedRecord(selected),
            lease = store.acquire();
        try {
          records.trigger = selected.inputs.keys.last;
          records.withdraw = what == 'documents'
              ? joint.documents.invalidateSelection
              : plan.dispose;
          expect(() => store.requireSelection(selected), throwsStateError);
          await expectLater(
            store.save(record, selected, () {}, lease: lease),
            throwsStateError,
          );
          expect(
            r.values[ImportedJointCommitProposalStore.key(plan.root)],
            isNull,
          );
        } finally {
          store.release(lease);
          closeComparisonFixture(joint, plan);
        }
      }
    },
  );
  test(
    'reentrant planning save withdraws direct comparison ownership',
    () async {
      final records = ReentrantComparisonRecords();
      final (_, joint, plan, store) = await comparisonStoreFixture(
        records: records,
      );
      final selected = store.read();
      final lease = store.acquire();
      Future<void>? saving;
      records.gate = Completer<void>();
      records.trigger = selected.inputs.keys.first;
      records.withdraw = () {
        saving = plan.saveDraft('Changed during review');
      };
      try {
        expect(() => plan.requireJointComparisonOwnership(), throwsStateError);
        expect(plan.busy, isTrue);
        expect(() => store.requireSelection(selected), throwsStateError);
      } finally {
        plan.dispose();
        records.gate!.complete();
        await saving;
        store.release(lease);
        closeComparisonFixture(joint, plan);
      }
    },
  );
  test(
    'joint comparison keeps optional exact public target through verification',
    () async {
      final (r, joint, plan, store) = await comparisonStoreFixture(
        withPublic: true,
      );
      final selected = store.read(),
          lease = store.acquire(),
          publicKey = PublicGitRefSelectionStore.key(plan.root);
      try {
        expect(selected.inputs[publicKey], r.values[publicKey]);
        await store.verify(selected, () {}, lease: lease);
        final record = selectedRecord(selected);
        r.values[publicKey] = '${r.values[publicKey]} ';
        await expectLater(
          store.save(record, selected, () {}, lease: lease),
          throwsStateError,
        );
        expect(
          r.values[ImportedJointCommitProposalStore.key(plan.root)],
          isNull,
        );
      } finally {
        store.release(lease);
        closeComparisonFixture(joint, plan);
      }
    },
  );
}
