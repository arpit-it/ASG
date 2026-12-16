// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_linked_source_document_advisory_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/controllers/project_instruction_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/models/runtime_setup.dart';

import 'imported_linked_commit_source_controller_test.dart'
    show
        readyHead,
        sourceController,
        SourceHost,
        readSource,
        sourceInspection,
        closeSource;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'project_instruction_controller_test.dart' show InstructionHost;
import 'imported_advisory_test.dart' show AdvisoryProvider;

Future<
  (
    ProposalRecords,
    ImportedLinkedCommitSourceController,
    ProjectInstructionController,
    InstructionHost,
    ImportedLinkedSourceDocumentAdvisoryController,
  )
>
jointControllerFixture({
  bool readDocuments = true,
  ProviderFactory? createProvider,
}) async {
  final r = await indexRecords();
  await ModelSettingsStore(r).save(const LocalModelConfig());
  final h = await readyHead(r), source = sourceController(r, h, SourceHost());
  await readSource(source);
  final host = InstructionHost(),
      docs = ProjectInstructionController(
        root: source.root,
        setupStore: RuntimeSetupStore(r),
        host: host,
      );
  if (readDocuments) await docs.read(['AGENTS.md'], confirm: (_) async => true);
  final c = ImportedLinkedSourceDocumentAdvisoryController(
    source: source,
    documents: docs,
    inspection: sourceInspection,
    createProvider: createProvider,
  );
  return (r, source, docs, host, c);
}

void closeJoint(ImportedLinkedSourceDocumentAdvisoryController c) {
  c.dispose();
  closeSource(c.source, c.source.head);
}

void main() {
  test(
    'joint plan factory needs original documents and dispatches no provider',
    () async {
      var providers = 0;
      final (_, _, docs, host, c) = await jointControllerFixture(
        readDocuments: false,
        createProvider: (_) {
          providers++;
          return AdvisoryProvider();
        },
      );
      expect(c.preparePlan(), isNull);
      await docs.read(['AGENTS.md'], confirm: (_) async => true);
      final reads = host.reads, plan = c.preparePlan()!;
      await plan.load();
      await plan.saveDraft('Joint approved plan');
      await plan.decide(true);
      expect(plan.approved, true);
      expect(providers, 0);
      expect(host.reads, reads);
      expect(plan.canReviewCommittedProposal, false);
      expect(plan.canReviewLinkedProposal, false);
      plan.dispose();
      closeJoint(c);
    },
  );
  test('joint factory needs separate document capture and dispatches nothing itself', () async {
    final (_, source, docs, host, c) = await jointControllerFixture(
      readDocuments: false,
    );
    final p = AdvisoryProvider();
    expect(c.canPrepare, false);
    expect(c.prepareAdvisory(createProvider: (_) => p), isNull);
    expect(host.reads, 0);
    await docs.read(['AGENTS.md'], confirm: (_) async => true);
    expect(c.canPrepare, true);
    final advisory = c.prepareAdvisory(createProvider: (_) => p)!;
    expect(p.calls, 0);
    advisory.load();
    await advisory.ask('Both contexts', confirm: (_) async => true);
    expect(p.calls, 1);
    expect(advisory.error, isNull);
    expect(host.reads, 1);
    expect(source.canCreateAdvisory, true);
    advisory.dispose();
    closeJoint(c);
  });
  test('capture checks are side-effect-free and exact capture replacement invalidates', () async {
    final (r, _, docs, _, c) = await jointControllerFixture();
    final capture = docs.captureAdvisory(sourceInspection);
    var notifications = 0;
    docs.addListener(() => notifications++);
    capture.requireCurrent(sourceInspection, r);
    capture.requireCurrent(sourceInspection, r);
    expect(notifications, 0);
    await docs.read(['AGENTS.md'], confirm: (_) async => true);
    expect(() => capture.requireCurrent(sourceInspection, r), throwsStateError);
    closeJoint(c);
  });
  test(
    'runtime change and reentrant withdrawal refuse joint dispatch',
    () async {
      final (r, _, docs, _, c) = await jointControllerFixture();
      final p = AdvisoryProvider(),
          advisory = c.prepareAdvisory(createProvider: (_) => p)!;
      advisory.load();
      await RuntimeSetupStore(r)
          .save(const RuntimeSetup(python: '/changed/python'));
      await advisory.ask('No stale documents', confirm: (_) async => true);
      expect(p.calls, 0);
      expect(advisory.error, isNotNull);
      advisory.dispose();
      docs.invalidateSelection();
      expect(c.canPrepare, false);
      closeJoint(c);
    },
  );
  test(
    'foreign namespace and disposed document owner refuse construction',
    () async {
      final (_, source, docs, _, c) = await jointControllerFixture();
      final other = await indexRecords(),
          foreign = ProjectInstructionController(
            root: source.root,
            setupStore: RuntimeSetupStore(other),
            host: InstructionHost(),
          );
      expect(
        () => ImportedLinkedSourceDocumentAdvisoryController(
          source: source,
          documents: foreign,
          inspection: sourceInspection,
        ),
        throwsStateError,
      );
      foreign.dispose();
      docs.dispose();
      expect(
        () => ImportedLinkedSourceDocumentAdvisoryController(
          source: source,
          documents: docs,
          inspection: sourceInspection,
        ),
        throwsStateError,
      );
      closeJoint(c);
    },
  );
}
