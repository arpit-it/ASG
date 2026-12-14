// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_proposal.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/requirements_store.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_linked_commit_source_controller_test.dart' show closeSource;
import 'imported_linked_planning_state_test.dart'
    show readyPlanning, handoff, replaceHistory, NonAtomic;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_proposal_test.dart' show linkedApprovedPlan;

class PreviewFixture {
  PreviewFixture(this.records, this.context, this.c, this.plan, this.calls);
  final ProposalRecords records;
  final ImportedLinkedCommitContext context;
  final ImportedLinkedCommitProposalController c;
  final ImportedPlanController plan;
  final int Function() calls;
}

Future<PreviewFixture> readyPreview() async {
  final f = await readyPlanning(), context = await handoff(f.source);
  final plan = ImportedPlanController(
    '/project',
    ImportedPlanStore(f.records, capturedLinkedCommit: context),
    inspection: planningInspection(),
  );
  await plan.load();
  await plan.saveDraft('Review linked preview');
  await plan.decide(true);
  expect(plan.approved, true);
  expect(plan.canReviewLinkedProposal, true);
  expect(plan.canReviewCommittedProposal, false);
  final c = ImportedLinkedCommitProposalController(
    inspection: planningInspection(),
    context: context,
    store: ImportedLinkedCommitProposalStore(f.records),
  );
  await c.load();
  expect(c.error, null);
  f.records.updatesSeen.clear();
  addTearDown(() {
    c.dispose();
    if (!plan.isDisposed) {
      plan.dispose();
    }
    closeSource(f.source, f.head);
  });
  return PreviewFixture(f.records, context, c, plan, () => f.host.calls);
}

void changeInput(ProposalRecords r, String mode) {
  if (mode == 'source') {
    replaceHistory(r);
  }
  if (mode == 'runtime') {
    r.values[ImportedLinkedCommitSourceStore.runtimeKey] = '{}';
  }
  if (mode == 'folder') {
    r.values[InspectedFolderStore.key] = '[]';
  }
  if (mode == 'requirements') {
    r.values[RequirementsStore.key(
      InspectedFolderStore.workspaceId('/project'),
    )] = jsonEncode(
      RequirementsBoard(revision: 1).toJson(),
    );
  }
  if (mode.startsWith('plan')) {
    final p = jsonDecode(
      r.values[ImportedPlanStore.key('/project')]!,
    ) as Map<String, dynamic>;
    if (mode == 'plan-text') {
      p['text'] = 'Changed plan';
    }
    if (mode == 'plan-time') {
      p['recordedAt'] = DateTime.utc(2027).toIso8601String();
    }
    if (mode == 'plan-decision') {
      p['approved'] = false;
    }
    r.values[ImportedPlanStore.key('/project')] = jsonEncode(p);
  }
  if (mode == 'history') {
    r.values[ImportedLinkedCommitProposalStore.key('/project')] =
        'corrupt competing history';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('preview and save use separate atomic app history without host work or legacy grants', () async {
    final f = await readyPreview(),
        before = Map.of(f.records.values),
        values = Map.of(f.records.values);
    await f.c.preview('lib/main.dart', '// replacement\r\n');
    expect(f.c.canSave, true);
    expect(f.records.values, values);
    expect(f.records.updatesSeen, everyElement(isEmpty));
    expect(f.plan.canReviewCommittedProposal, false);
    await f.c.save(f.c.proposal!);
    expect(f.c.error, null);
    expect(f.c.saved!.context.recordJson, f.context.recordJson);
    expect(f.c.canSave, false);
    expect(f.c.store.readBusy, false);
    expect(f.calls(), 1);
    for (final e in before.entries) {
      expect(f.records.values[e.key], e.value);
    }
    final history = ImportedLinkedCommitProposalController.history(
      root: '/project',
      store: f.c.store,
    );
    await history.load();
    expect(history.saved!.encode(), f.c.saved!.encode());
    expect(history.historyOnly, true);
    expect(history.canPreview, false);
    expect(history.canSave, false);
    expect(history.saved!.proposal.authorizesMutation, false);
    history.dispose();
  });
  test('invalid edits retain previous preview and require a fresh exact one-use save review', () async {
    final f = await readyPreview();
    await f.c.preview('lib/main.dart', '// one\n');
    final first = f.c.proposal!;
    await f.c.preview('lib/main.dart', f.context.files.single.source.text);
    expect(f.c.proposal, same(first));
    expect(f.c.stale, true);
    expect(f.c.canSave, false);
    expect(f.c.canPreview, true);
    await f.c.preview('lib/main.dart', '// two\n');
    final current = f.c.proposal!;
    final equal = ImportedLinkedCommitProposal.create(
      context: f.context,
      plan: f.c.plan!,
      path: 'lib/main.dart',
      replacement: '// two\n',
    );
    await f.c.save(equal);
    expect(f.c.saved, null);
    await f.c.save(current);
    expect(f.c.saved!.proposal.recordJson, current.recordJson);
    final raw = f.records.getString(
      ImportedLinkedCommitProposalStore.key('/project'),
    );
    await f.c.save(current);
    expect(
      f.records.getString(ImportedLinkedCommitProposalStore.key('/project')),
      raw,
    );
    expect(f.calls(), 1);
  });
  test('changed durable plan source runtime folder requirements or history invalidate pending save', () async {
    for (final mode in [
      'source',
      'runtime',
      'folder',
      'requirements',
      'plan-text',
      'plan-time',
      'plan-decision',
      'history',
    ]) {
      final f = await readyPreview();
      await f.c.preview('lib/main.dart', '// changed\n');
      changeInput(f.records, mode);
      final before = Map.of(f.records.values);
      expect(f.c.canSave, false, reason: mode);
      await f.c.save(f.c.proposal!);
      expect(f.records.values, before, reason: mode);
      expect(f.c.store.readBusy, false);
      expect(f.calls(), 1);
    }
  });
  test('Stop and disposal fence pending load preview and save transactions and retain outputs', () async {
    for (final phase in ['load', 'preview', 'save']) {
      for (final action in ['stop', 'dispose']) {
        final f = await readyPreview();
        await f.c.preview('lib/main.dart', '// prior\n');
        await f.c.save(f.c.proposal!);
        final saved = f.c.saved!;
        if (phase == 'save') {
          await f.c.preview('lib/main.dart', '// new\n');
        }
        final raw = f.records.getString(
          ImportedLinkedCommitProposalStore.key('/project'),
        );
        f.records.updatesSeen.clear();
        if (phase == 'save') {
          f.records.writeGate = Completer();
        } else {
          f.records.gate = Completer();
        }
        final pending = phase == 'load'
            ? f.c.load()
            : phase == 'preview'
            ? f.c.preview('lib/main.dart', '// new\n')
            : f.c.save(f.c.proposal!);
        await waitUntil(() => f.c.busy && f.c.store.readBusy);
        expect(f.c.canStop, true);
        if (action == 'stop') {
          f.c.stop();
        } else {
          f.c.dispose();
        }
        (phase == 'save' ? f.records.writeGate : f.records.gate)!.complete();
        await pending;
        expect(
          f.records.getString(
            ImportedLinkedCommitProposalStore.key('/project'),
          ),
          raw,
          reason: '$phase $action',
        );
        expect(f.c.saved!.encode(), saved.encode());
        expect(f.c.canSave, false);
        expect(f.c.store.readBusy, false);
        expect(f.calls(), 1);
      }
    }
  });
  test(
    'atomic save fences all changed inputs while the durable transaction waits',
    () async {
      for (final mode in [
        'source',
        'runtime',
        'folder',
        'requirements',
        'plan-text',
        'plan-time',
        'plan-decision',
        'history',
      ]) {
        final f = await readyPreview();
        await f.c.preview('lib/main.dart', '// prior\n');
        await f.c.save(f.c.proposal!);
        await f.c.preview('lib/main.dart', '// new\n');
        f.records.updatesSeen.clear();
        f.records.writeGate = Completer();
        final pending = f.c.save(f.c.proposal!);
        await waitUntil(() => f.records.updatesSeen.any((v) => v.isNotEmpty));
        changeInput(f.records, mode);
        final before = Map.of(f.records.values);
        f.records.writeGate!.complete();
        await pending;
        expect(f.records.values, before, reason: mode);
        expect(f.c.store.readBusy, false);
        expect(f.calls(), 1);
      }
    },
  );
  test('shared source ownership and failed writes require new review while preserving prior history', () async {
    final f = await readyPreview();
    await f.c.preview('lib/main.dart', '// prior\n');
    await f.c.save(f.c.proposal!);
    final old = f.records.getString(
      ImportedLinkedCommitProposalStore.key('/project'),
    );
    await f.c.preview('lib/main.dart', '// new\n');
    final lease = f.c.store.acquire();
    expect(f.c.canSave, false);
    expect(f.plan.canReviewLinkedProposal, false);
    await f.c.save(f.c.proposal!);
    expect(
      f.records.getString(ImportedLinkedCommitProposalStore.key('/project')),
      old,
    );
    f.c.store.release(lease);
    f.records.failWrites = true;
    await f.c.save(f.c.proposal!);
    expect(
      f.records.getString(ImportedLinkedCommitProposalStore.key('/project')),
      old,
    );
    expect(f.c.canSave, false);
    expect(f.c.canPreview, true);
    f.records.failWrites = false;
    await f.c.preview('lib/main.dart', '// new\n');
    expect(f.c.canSave, true);
    await f.c.save(f.c.proposal!);
    expect(f.c.error, null);
    expect(f.c.store.readBusy, false);
    final wrapper = NonAtomic(f.records),
        unsupported = ImportedLinkedCommitProposalController(
          inspection: planningInspection(),
          context: f.context,
          store: ImportedLinkedCommitProposalStore(wrapper),
        );
    await unsupported.load();
    expect(unsupported.canSave, false);
    expect(unsupported.canPreview, false);
    expect(wrapper.writes, 0);
    unsupported.dispose();
  });
  test('whole-history budget refusal preserves authored preview plan and previous history', () async {
    final f = await readyPreview();
    await f.c.preview('lib/main.dart', '// old\n');
    await f.c.save(f.c.proposal!);
    final old = f.records.getString(
      ImportedLinkedCommitProposalStore.key('/project'),
    );
    final board = RequirementsBoard(
      revision: 1,
      requirements: [
        for (var i = 0; i < 34; i++)
          ProjectRequirement(id: 'R$i', title: 'Owned', acceptance: '"' * 1900),
      ],
    );
    f.records.values[RequirementsStore.key(
      InspectedFolderStore.workspaceId('/project'),
    )] = jsonEncode(
      board.toJson(),
    );
    final context = ImportedLinkedCommitContext.capture(
          sourceRecord: f.context.sourceRecord,
          inspection: planningInspection(),
          requirements: board,
        ),
        p = linkedApprovedPlan(
          ImportedLinkedCommitContext.capture(
            sourceRecord: f.context.sourceRecord,
            inspection: planningInspection(),
            requirements: board,
          ),
        );
    f.records.values[ImportedPlanStore.key('/project')] = jsonEncode(
      p.toJson(),
    );
    final c = ImportedLinkedCommitProposalController(
      inspection: planningInspection(),
      context: context,
      store: f.c.store,
    );
    await c.load();
    expect(c.canPreview, true);
    await c.preview('lib/main.dart', '// authored\n');
    final value = c.proposal!;
    await c.save(value);
    expect(c.error, isNotNull);
    expect(c.proposal, same(value));
    expect(
      f.records.getString(ImportedLinkedCommitProposalStore.key('/project')),
      old,
    );
    expect(
      f.records.getString(ImportedPlanStore.key('/project')),
      jsonEncode(p.toJson()),
    );
    expect(c.store.readBusy, false);
    c.dispose();
  });
  test('corrupt history is never overwritten and historical reopen does not need current runtime', () async {
    final f = await readyPreview();
    await f.c.preview('lib/main.dart', '// saved\n');
    await f.c.save(f.c.proposal!);
    f.records.values[ImportedLinkedCommitSourceStore.runtimeKey] = '{}';
    final h = ImportedLinkedCommitProposalController.history(
      root: '/project',
      store: f.c.store,
    );
    await h.load();
    expect(h.historyError, null);
    expect(h.saved, isNotNull);
    expect(h.canPreview, false);
    h.dispose();
    f.records.values[ImportedLinkedCommitProposalStore.key('/project')] =
        'corrupt';
    final bad = ImportedLinkedCommitProposalController.history(
      root: '/project',
      store: f.c.store,
    );
    await bad.load();
    expect(bad.historyError, isNotNull);
    expect(
      f.records.getString(ImportedLinkedCommitProposalStore.key('/project')),
      'corrupt',
    );
    bad.dispose();
  });
  for (final operation in ['load', 'preview', 'save']) {
    for (final atEnd in [false, true]) {
      test(
        'linked proposal $operation listener retirement is safe final=$atEnd',
        () async {
          final f = await readyPreview(), c = f.c;
          await c.preview('lib/main.dart', '// retained prior draft\n');
          await c.save(c.proposal!);
          if (operation == 'save') {
            await c.preview('lib/main.dart', '// reviewed next draft\n');
          }
          final priorDraft = c.proposal!,
              priorSaved = c.saved!.encode(),
              before = Map.of(f.records.values),
              calls = f.calls();
          final errors = <Object>[], oldHandler = FlutterError.onError;
          FlutterError.onError = (details) => errors.add(details.exception);
          addTearDown(() => FlutterError.onError = oldHandler);
          c.addListener(() {
            if (atEnd ? !c.busy : c.busy) {
              c.dispose();
            }
          });
          if (operation == 'load') {
            await c.load();
          } else if (operation == 'preview') {
            await c.preview('lib/main.dart', '// completed next draft\n');
          } else {
            await c.save(c.proposal!);
          }
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(c.store.readBusy, false);
          expect(c.canPreview, false);
          expect(c.canSave, false);
          expect(f.calls(), calls);
          final key = ImportedLinkedCommitProposalStore.key('/project');
          if (operation == 'save' && atEnd) {
            expect(c.saved!.proposal.matches(priorDraft), true);
            expect(f.records.values, {...before, key: c.saved!.encode()});
          } else {
            expect(c.saved!.encode(), priorSaved);
            expect(f.records.values, before);
          }
          expect(
            c.proposal!.replacement,
            operation == 'preview' && atEnd
                ? '// completed next draft\n'
                : priorDraft.replacement,
          );
          final settled = Map.of(f.records.values);
          await c.load();
          await c.preview('lib/main.dart', '// retired action');
          await c.save(priorDraft);
          expect(f.records.values, settled);
          expect(f.calls(), calls);
        },
      );
    }
  }
}
