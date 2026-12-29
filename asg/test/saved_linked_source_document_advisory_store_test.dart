// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/project_instruction_controller.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/saved_linked_source_document_context.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/saved_linked_source_advisory_store.dart';
import 'package:asg/services/saved_linked_source_document_advisory_store.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/models/public_git_ref_local_source_selection.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

import 'saved_linked_source_document_context_test.dart'
    show jointDocuments, jointLiteral;
import 'saved_linked_source_advisory_context_test.dart'
    show linkedAdvisoryContext, linkedAdvisoryInspection;
import 'saved_linked_source_advisory_store_test.dart'
    show
        linkedAdvisoryRecords,
        linkedAdvisoryHistory,
        LateSourceAdvisoryRecords,
        PlainSourceAdvisoryRecords;
import 'project_instruction_controller_test.dart' show InstructionHost;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_advisory_test.dart' show AdvisoryProvider;

Future<(ProjectInstructionController, InstructionHost)> jointDocumentOwner(
  RecordStorage records,
) async {
  final host = InstructionHost()..onRead = (_) async => jointDocuments();
  final owner = ProjectInstructionController(
    root: linkedAdvisoryInspection().root,
    setupStore: RuntimeSetupStore(records),
    host: host,
  );
  await owner.read(['AGENTS.md'], confirm: (_) async => true);
  return (owner, host);
}

Future<
  (
    ProposalRecords,
    ProjectInstructionController,
    InstructionHost,
    SavedLinkedSourceDocumentAdvisoryStore,
  )
>
jointStoreFixture({ProposalRecords? seed, bool withPublic = false}) async {
  final r = seed ?? await linkedAdvisoryRecords();
  await RuntimeSetupStore(r)
      .save(const RuntimeSetup(python: '/trusted/python'));
  final (owner, host) = await jointDocumentOwner(r);
  final capture = owner.captureAdvisory(linkedAdvisoryInspection());
  final context = SavedLinkedSourceDocumentContext(
    source: linkedAdvisoryContext(),
    documents: capture.context,
    inspection: linkedAdvisoryInspection(),
    requirements: RequirementsBoard(),
  );
  PublicGitRefLocalSourceSelection? target;
  if (withPublic) {
    final raw = publicLocalRecord(
      root: context.root,
      commit: context.source.commit,
    );
    r.values[PublicGitRefSelectionStore.key(context.root)] = raw;
    target = PublicGitRefLocalSourceSelection.capture(
      raw,
      workspaceId: InspectedFolderStore.workspaceId(context.root),
    );
  }
  final source = SavedLinkedSourceAdvisoryStore(
    r,
    context: context.source,
    historyRaw: linkedAdvisoryHistory(),
    publicTarget: target,
  );
  final store = SavedLinkedSourceDocumentAdvisoryStore(
    source: source,
    documents: capture,
    context: context,
    inspection: linkedAdvisoryInspection(),
  );
  addTearDown(owner.dispose);
  return (r, owner, host, store);
}

ImportedAdvisoryController jointQuestion(
  SavedLinkedSourceDocumentAdvisoryStore store,
  AdvisoryProvider provider,
) => ImportedAdvisoryController(
  inspection: linkedAdvisoryInspection(),
  context: store.context,
  store: store,
  createProvider: (_) => provider,
)..load();

class JointAuthorizeRecords extends ProposalRecords {
  void Function()? withdraw;
  int guarded = 0;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) => super.commitRecords(
    expected: expected,
    updates: updates,
    authorize: () {
      final action = withdraw;
      if (action != null) {
        withdraw = null;
        guarded++;
        action();
      }
      authorize?.call();
    },
  );
}

class ReentrantJointDocumentRecords extends ProposalRecords {
  int runtimeReads = 0, withdrawAt = 3;
  bool armed = false;
  void Function()? withdraw;
  @override
  String? getString(String key) {
    final value = super.getString(key);
    if (armed &&
        key == 'studio.runtimeSetup.v1' &&
        ++runtimeReads == withdrawAt) {
      armed = false;
      withdraw!();
    }
    return value;
  }
}

void main() {
  test(
    'document withdrawal during durable-input reads refuses the joint fence',
    () async {
      final seed = await linkedAdvisoryRecords();
      final records = ReentrantJointDocumentRecords()
        ..values.addAll(seed.values);
      final (_, owner, _, store) = await jointStoreFixture(seed: records);
      final selected = store.prepare(
        linkedAdvisoryInspection(),
        store.context,
        'Question',
        null,
      );
      records.withdraw = owner.invalidateSelection;
      records.withdrawAt = 4;
      records.armed = true;
      expect(() => store.requireInputs(selected.inputs), throwsStateError);
      expect(owner.stale, true);
    },
  );
  test(
    'document withdrawal at the final capture settings read refuses ownership',
    () async {
      final seed = await linkedAdvisoryRecords();
      final records = ReentrantJointDocumentRecords()
        ..values.addAll(seed.values);
      final (_, owner, _, store) = await jointStoreFixture(seed: records);
      records.withdraw = owner.invalidateSelection;
      records.armed = true;
      expect(
        () =>
            store.documents.requireCurrent(linkedAdvisoryInspection(), records),
        throwsStateError,
      );
      expect(owner.stale, true);
    },
  );
  test('joint question binds exact evidence and stores answer only after explicit sharing', () async {
    final (r, owner, host, store) = await jointStoreFixture();
    final p = AdvisoryProvider(), c = jointQuestion(store, p);
    var notifications = 0;
    owner.addListener(() => notifications++);
    final before = host.reads;
    expect(p.calls, 0);
    await c.ask('Explain both', confirm: (_) async => true);
    expect(c.error, isNull);
    expect(c.saved, isNotNull);
    expect(p.prompt, contains(jointLiteral));
    expect(host.reads, before);
    expect(notifications, 0);
    expect(store.documents.context.digest, isNotEmpty);
    expect(
      r.values[ImportedAdvisoryStore.key(store.context.root)],
      c.saved!.encode(),
    );
    expect(r.updatesSeen.where((m) => m.isNotEmpty).last.keys, [
      ImportedAdvisoryStore.key(store.context.root),
    ]);
    c.dispose();
  });
  test('stale documents, equivalent reread identity, interpreter and disposal refuse before provider', () async {
    for (final mode in ['selection', 'reread', 'runtime', 'disposed']) {
      final (r, owner, _, store) = await jointStoreFixture();
      final p = AdvisoryProvider(), c = jointQuestion(store, p);
      if (mode == 'selection') owner.invalidateSelection();
      if (mode == 'reread') {
        await owner.read(['AGENTS.md'], confirm: (_) async => true);
      }
      if (mode == 'runtime') r.values['studio.runtimeSetup.v1'] = '{}';
      if (mode == 'disposed') owner.dispose();
      await c.ask('Question', confirm: (_) async => true);
      expect(p.calls, 0);
      expect(c.saved, isNull);
      c.dispose();
    }
  });
  test('changed source, model and prior answer during confirmation refuse dispatch', () async {
    for (final key in [
      ImportedLinkedCommitSourceStore.key(linkedAdvisoryInspection().root),
      'studio.localModel.v1',
      ImportedAdvisoryStore.key(linkedAdvisoryInspection().root),
      RequirementsStore.key(
        InspectedFolderStore.workspaceId(linkedAdvisoryInspection().root),
      ),
    ]) {
      final (r, _, _, store) = await jointStoreFixture();
      final p = AdvisoryProvider(), c = jointQuestion(store, p);
      await c.ask(
        'Question',
        confirm: (_) async {
          r.values[key] = 'changed';
          return true;
        },
      );
      expect(p.calls, 0);
      c.dispose();
    }
  });
  test('document withdrawal during stream preserves prior answer without accepting completed text', () async {
    final (r, owner, _, store) = await jointStoreFixture();
    final p = AdvisoryProvider(), c = jointQuestion(store, p);
    await c.ask('First', confirm: (_) async => true);
    final old = c.saved,
        raw = r.values[ImportedAdvisoryStore.key(store.context.root)];
    p.source = Stream.fromIterable(['Second answer']);
    var sawDraft = false;
    c.addListener(() {
      if (c.draft == 'Second answer') {
        sawDraft = true;
        owner.invalidateSelection();
      }
    });
    await c.ask('Second', confirm: (_) async => true);
    expect(p.calls, 2);
    expect(sawDraft, true);
    expect(c.unsaved, isNull);
    expect(c.saved, same(old));
    expect(r.values[ImportedAdvisoryStore.key(store.context.root)], raw);
    expect(c.error, isNotNull);
    c.dispose();
  });
  test('failed save retains unsaved answer and retry requires original document owner', () async {
    final (r, owner, _, store) = await jointStoreFixture();
    r.failWrites = true;
    final p = AdvisoryProvider(), c = jointQuestion(store, p);
    await c.ask('Question', confirm: (_) async => true);
    expect(c.unsaved, isNotNull);
    owner.invalidateSelection();
    r.failWrites = false;
    await c.retrySaving();
    expect(c.unsaved, isNotNull);
    expect(r.values[ImportedAdvisoryStore.key(store.context.root)], isNull);
    c.dispose();
  });
  test('late document withdrawal after atomic save refuses stale acknowledgement without rollback claim', () async {
    final seed = await linkedAdvisoryRecords(),
        late = LateSourceAdvisoryRecords()..values.addAll(seed.values);
    final (r, owner, _, store) = await jointStoreFixture(seed: late);
    final p = AdvisoryProvider(), c = jointQuestion(store, p);
    await c.ask('Prior', confirm: (_) async => true);
    final old = c.saved,
        raw = r.values[ImportedAdvisoryStore.key(store.context.root)];
    late.hold = true;
    final pending = c.ask('Later', confirm: (_) async => true);
    await late.entered.future;
    owner.invalidateSelection();
    late.resume.complete();
    await pending;
    expect(c.saved, same(old));
    expect(c.unsaved, isNotNull);
    expect(c.error, isNotNull);
    expect(r.values[ImportedAdvisoryStore.key(store.context.root)], isNot(raw));
    c.dispose();
  });
  test('plain storage refuses constructing joint authority and performs zero writes', () async {
    final seed = await linkedAdvisoryRecords();
    await RuntimeSetupStore(seed)
        .save(const RuntimeSetup(python: '/trusted/python'));
    final plain = PlainSourceAdvisoryRecords(seed), p = AdvisoryProvider();
    final (owner, _) = await jointDocumentOwner(plain);
    final capture = owner.captureAdvisory(linkedAdvisoryInspection());
    final context = SavedLinkedSourceDocumentContext(
      source: linkedAdvisoryContext(),
      documents: capture.context,
      inspection: linkedAdvisoryInspection(),
      requirements: RequirementsBoard(),
    );
    final before = Map.of(seed.values);
    expect(
      () => SavedLinkedSourceDocumentAdvisoryStore(
        source: SavedLinkedSourceAdvisoryStore(
          plain,
          context: context.source,
          historyRaw: linkedAdvisoryHistory(),
        ),
        documents: capture,
        context: context,
        inspection: linkedAdvisoryInspection(),
      ),
      throwsStateError,
    );
    expect(plain.writes, 0);
    expect(p.calls, 0);
    expect(seed.values, before);
    owner.dispose();
  });
  test(
    'joint answer keeps its context identity across real database cold reopen',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'asg-joint-advisory-db-',
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final path = '${folder.path}/records.db';
      var database = await databaseFactoryIo.openDatabase(path);
      ProjectInstructionController? owner;
      ImportedAdvisoryController? active;
      try {
        final seed = await linkedAdvisoryRecords();
        await RuntimeSetupStore(seed)
            .save(const RuntimeSetup(python: '/trusted/python'));
        var records = await StudioDatabase.migrate(database, prefs);
        for (final entry in seed.values.entries) {
          await records.setString(entry.key, entry.value);
        }
        final pair = await jointDocumentOwner(records);
        owner = pair.$1;
        final capture = owner.captureAdvisory(linkedAdvisoryInspection());
        final context = SavedLinkedSourceDocumentContext(
          source: linkedAdvisoryContext(),
          documents: capture.context,
          inspection: linkedAdvisoryInspection(),
          requirements: RequirementsBoard(),
        );
        final store = SavedLinkedSourceDocumentAdvisoryStore(
          source: SavedLinkedSourceAdvisoryStore(
            records,
            context: context.source,
            historyRaw: linkedAdvisoryHistory(),
          ),
          documents: capture,
          context: context,
          inspection: linkedAdvisoryInspection(),
        );
        active = ImportedAdvisoryController(
          inspection: linkedAdvisoryInspection(),
          context: store.context,
          store: store,
          createProvider: (_) => AdvisoryProvider(),
        );
        await active.load();
        await active.ask(
          'Explain both captured inputs',
          confirm: (_) async => true,
        );
        expect(active.error, isNull);
        expect(active.cleanupUncertain, false);
        final saved = active.saved!.encode();
        active.dispose();
        owner.dispose();
        await database.close();
        database = await databaseFactoryIo.openDatabase(path);
        records = await StudioDatabase.migrate(database, prefs);
        final reopened = ImportedAdvisoryStore(records).load(context.root)!;
        expect(reopened.encode(), saved);
        expect(reopened.contextDigest, context.digest);
        expect(reopened.encode(), isNot(contains(jointLiteral)));
        expect(
          records.getString(ImportedLinkedCommitSourceStore.key(context.root)),
          linkedAdvisoryHistory(),
        );
        final cold = ProjectInstructionController(
          root: context.root,
          setupStore: RuntimeSetupStore(records),
          host: InstructionHost(),
        );
        expect(cold.canPreparePlan, false);
        expect(
          () => cold.captureAdvisory(linkedAdvisoryInspection()),
          throwsStateError,
        );
        cold.dispose();
      } finally {
        active?.dispose();
        owner?.dispose();
        await database.close();
        await folder.delete(recursive: true);
      }
    },
  );
  test(
    'joint optional public selection is bound at consent and unsaved retry',
    () async {
      final (r, _, _, store) = await jointStoreFixture(withPublic: true);
      final p = AdvisoryProvider(), c = jointQuestion(store, p);
      await c.ask('First public-associated answer', confirm: (_) async => true);
      expect(c.error, isNull);
      expect(p.calls, 1);
      final prior = c.saved,
          publicKey = PublicGitRefSelectionStore.key(store.context.root),
          raw = r.values[publicKey]!;
      await c.ask(
        'Changed target',
        confirm: (_) async {
          r.values[publicKey] = '$raw ';
          return true;
        },
      );
      expect(p.calls, 1);
      expect(c.saved, same(prior));
      expect(c.error, isNotNull);
      c.dispose();
      final (r2, _, _, store2) = await jointStoreFixture(withPublic: true);
      final p2 = AdvisoryProvider(), c2 = jointQuestion(store2, p2);
      r2.failWrites = true;
      await c2.ask('Unconfirmed save', confirm: (_) async => true);
      expect(c2.unsaved, isNotNull);
      final calls = p2.calls,
          key = PublicGitRefSelectionStore.key(store2.context.root);
      r2.values[key] = '${r2.values[key]} ';
      r2.failWrites = false;
      await c2.retrySaving();
      expect(c2.unsaved, isNotNull);
      expect(c2.saved, isNull);
      expect(p2.calls, calls);
      expect(r2.values[ImportedAdvisoryStore.key(store2.context.root)], isNull);
      c2.dispose();
    },
  );
  test(
    'original document owner is checked inside conditional authorization',
    () async {
      final seed = await linkedAdvisoryRecords(),
          r = JointAuthorizeRecords()..values.addAll(seed.values);
      final (_, owner, _, store) = await jointStoreFixture(seed: r);
      final p = AdvisoryProvider(), c = jointQuestion(store, p);
      final before = Map.of(r.values);
      r.withdraw = owner.invalidateSelection;
      await c.ask('No withdrawn transaction', confirm: (_) async => true);
      expect(r.guarded, 1);
      expect(p.calls, 0);
      expect(c.error, isNotNull);
      expect(c.saved, isNull);
      expect(r.values, before);
      c.dispose();
    },
  );
}
