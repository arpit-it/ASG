// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/candidate_reopen_context.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class RecoveryRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  Completer<void>? entered, admission, committed, acknowledgment;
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
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('conflict');
    }
    authorize();
    values.addAll(updates);
    committed?.complete();
    await acknowledgment?.future;
  }
}

class SuppliedHost implements GenerationHost {
  int disposals = 0, cancellations = 0, verifications = 0, unexpected = 0;
  String? cleanupFailure;
  bool failCancel = false;
  void Function()? onDispose, onCancel;
  Completer<void>? verification;
  @override
  bool get supported => true;
  @override
  Future<GeneratedProject> verify(
    GeneratedProject value,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    await verification?.future;
    throw StateError('supplied unknown verification outcome');
  }

  @override
  void cancelVerification() {
    cancellations++;
    onCancel?.call();
    if (failCancel) throw StateError('private cancellation failure');
  }

  @override
  Future<void> dispose() {
    disposals++;
    onDispose?.call();
    if (cleanupFailure == 'sync') throw StateError('private disposal failure');
    if (cleanupFailure == 'async') {
      return Future<void>.error(StateError('private disposal failure'));
    }
    return Future<void>.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected generation/preview operation');
  }
}

const project = StudioProject(
  id: 'recovery',
  name: 'Recovery',
  description: 'Supplied fixture',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
String hash(String value) => sha256.convert(utf8.encode(value)).toString();
Future<({RecoveryRecords records, CandidateReopenBasis basis})> seed() async {
  final r = RecoveryRecords();
  await StudioStore(r).save([project]);
  const raw = [
    {'id': 'deps', 'operation': 'resolve', 'dependencies': <String>[]},
    {
      'id': 'unit',
      'operation': 'test',
      'dependencies': ['deps'],
    },
    {
      'id': 'lint',
      'operation': 'analyze',
      'dependencies': ['deps'],
    },
    {
      'id': 'release',
      'operation': 'build',
      'dependencies': ['unit', 'lint'],
    },
  ];
  final board = RequirementsBoard(
    requirements: [
      ProjectRequirement(
        id: 'R1',
        title: 'Starter',
        acceptance: 'Verify output',
      ),
    ],
    tasks: [
      for (final task in raw)
        DevelopmentTask(
          id: 'T${task['operation']}',
          requirementId: 'R1',
          title: '${task['operation']}',
          dependencies: [
            for (final dep in task['dependencies'] as List)
              for (final prior in raw)
                if (prior['id'] == dep) 'T${prior['operation']}',
          ],
        ),
    ],
  );
  final requirements = RequirementsStore(r);
  await requirements.save(project.id, requirements.load(project.id), board);
  final content =
      '```asg-build\n${jsonEncode({
        'version': 3,
        'adapter': 'flutter-starter',
        'tasks': [
          for (final task in raw) {...task, 'boardTaskId': 'T${task['operation']}'},
        ],
      })}\n```';
  final approvals = PlanApprovalStore(r),
      messages = [
        ChatMessage(
          role: 'assistant',
          content: content,
          planContext: PlanApprovalStore(r).contextFor(project),
        ),
      ];
  await ConversationStore(r).save(project.id, messages);
  await approvals.save(project, messages, true);
  final approval = approvals.load(project.id)!,
      tasks = BuildPlan.parse(
        approval.content,
        board: RequirementsStore(r).load(project.id),
      ).tasks;
  const before = 'void main() {}', after = 'void main() { /* reviewed */ }';
  final working = GeneratedProject(
    directory: '/working',
    sdk: '/sdk',
    python: 'python3',
    confined: true,
    approval: approval,
    tasks: tasks,
    sources: {
      ...GenerationInput(
        project,
        ApplicationStore(r).load(project).definition,
      ).fingerprints,
      'lib/main.dart': hash(before),
    },
    outputs: {'index.html': 'a' * 64, 'main.dart.js': 'b' * 64},
    steps: [
      for (final task in tasks)
        GenerationStep(
          operation: task.operation.name,
          exitCode: 0,
          output: 'supplied',
        ),
    ],
    phase: SourceGenerationPhase.ready,
  );
  await SourceGenerationStore(r).save(project.id, working);
  final proposal = SourceEditProposal.parse(
    {
      'summary': 'Reviewed',
      'changes': [
        {'path': 'lib/main.dart', 'before': before, 'after': after},
      ],
    },
    originals: {'lib/main.dart': before},
    responseModel: 'supplied-response',
  );
  const request = ModelRequestProvenance(
    model: 'supplied-request',
    outputTokens: 4096,
    responseModel: 'supplied-response',
  );
  final evidence = ApprovedSourceProposal(
    projectId: project.id,
    boardTaskId: 'Tanalyze',
    approval: approval,
    proposal: proposal,
    modelRequest: request,
  );
  final prepared = GeneratedProject(
    directory: '/candidate',
    sdk: working.sdk,
    python: working.python,
    confined: true,
    approval: approval,
    tasks: tasks,
    sourceRequest: request,
    sources: {...working.sources, 'lib/main.dart': hash(after)},
  );
  final basis = CandidateReopenBasis.capture(
    projectId: project.id,
    workingRecord: r.getString('studio.generation.v1.${project.id}')!,
    working: working,
    sourceBase: working,
    prepared: prepared,
    evidence: evidence,
  );
  return (records: r, basis: basis);
}

SourceCandidateController owner(
  RecoveryRecords r,
  CandidateReopenBasis basis,
  SuppliedHost host, {
  bool ready = false,
  CandidatePromotion? publish,
}) => SourceCandidateController(
  project: project,
  candidate: ready
      ? basis.prepared.copy(
          phase: SourceGenerationPhase.ready,
          steps: [
            for (final task in basis.prepared.tasks!)
              GenerationStep(
                operation: task.operation.name,
                exitCode: 0,
                output: 'supplied',
              ),
          ],
          outputs: {'index.html': 'a' * 64, 'main.dart.js': 'b' * 64},
        )
      : basis.prepared,
  evidence: basis.evidence,
  records: r,
  host: host,
  publish:
      publish ??
      (_, _, _) async => throw StateError('publication must not dispatch'),
);
void retainedOutputs(Map<String, String> before, Map<String, String> after) {
  bool journal(String key) =>
      key == 'studio.candidateChecks.v1.${project.id}' ||
      key == 'studio.sourceCandidate.v1.${project.id}' ||
      key == 'studio.agentExecution.v1.candidate-${project.id}-1' ||
      key.startsWith('studio.candidateStop.v1.candidate-${project.id}-1:');
  expect(
    {
      for (final e in after.entries)
        if (!journal(e.key)) e.key: e.value,
    },
    {
      for (final e in before.entries)
        if (!journal(e.key)) e.key: e.value,
    },
  );
  expect(
    after['studio.generation.v1.${project.id}'],
    before['studio.generation.v1.${project.id}'],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final finalNotification in [false, true]) {
    test(
      'verification ${finalNotification ? 'final' : 'busy'} notification drains original cleanup',
      () async {
        final f = await seed(), host = SuppliedHost();
        final c = owner(f.records, f.basis, host);
        final before = Map.of(f.records.values);
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          c.addListener(() {
            if (c.busy) sawBusy = true;
            if (finalNotification ? sawBusy && !c.busy : c.busy) {
              c.dispose();
            }
          });
          await c.verify(approved: true);
          await Future<void>.delayed(Duration.zero);
          expect(
            (errors.length, host.cancellations, host.disposals),
            (0, 1, 1),
          );
          expect(c.isDisposed, true);
          expect(host.verifications, finalNotification ? 1 : 0);
          if (finalNotification) {
            retainedOutputs(before, f.records.values);
          } else {
            expect(f.records.values, before);
          }
          final settled = Map.of(f.records.values);
          c.dispose();
          await c.verify(approved: true);
          await c.promote(approved: true);
          expect(f.records.values, settled);
          expect(host.disposals, 1);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  test(
    'Stop notification retirement keeps original runtime signal and disposal',
    () async {
      final f = await seed(), host = SuppliedHost()..verification = Completer();
      final c = owner(f.records, f.basis, host);
      final before = Map.of(f.records.values);
      final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        final pending = c.verify(approved: true);
        while (host.verifications == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        c.addListener(c.dispose);
        c.cancel();
        await Future<void>.delayed(Duration.zero);
        expect((errors.length, host.cancellations, host.disposals), (0, 2, 1));
        expect(c.isDisposed, true);
        host.verification!.complete();
        await pending;
        retainedOutputs(before, f.records.values);
        expect(host.unexpected, 0);
      } finally {
        FlutterError.onError = old;
        c.dispose();
      }
    },
  );
  for (final failure in ['none', 'sync', 'async']) {
    test(
      'original disposal survives $failure cleanup failure and reentry once',
      () async {
        final f = await seed(),
            host = SuppliedHost()
              ..cleanupFailure = failure
              ..failCancel = true;
        final c = owner(f.records, f.basis, host);
        final before = Map.of(f.records.values);
        host.onCancel = () {
          c.dispose();
          c.cancel();
        };
        host.onDispose = () {
          c.dispose();
          unawaited(c.verify(approved: true));
        };
        c.dispose();
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(host.cancellations, 1);
        expect(host.disposals, 1);
        expect(c.isDisposed, true);
        expect(host.verifications, 0);
        expect(f.records.values, before);
      },
    );
  }
  for (final committed in [false, true]) {
    test(
      'promoting host remains owned until original ${committed ? 'committed acknowledgment' : 'admission refusal'} settles',
      () async {
        final f = await seed(), host = SuppliedHost();
        final r = f.records,
            key = 'studio.generation.v1.${project.id}',
            before = Map.of(f.records.values);
        var publications = 0;
        if (committed) {
          r.committed = Completer();
          r.acknowledgment = Completer();
        } else {
          r.entered = Completer();
          r.admission = Completer();
        }
        final c = owner(
          r,
          f.basis,
          host,
          ready: true,
          publish: (value, owned, authorize) async {
            publications++;
            expect(owned, same(host));
            authorize();
            await r.commitRecords(
              expected: {key: before[key]},
              updates: {key: jsonEncode(value.toJson())},
              authorize: authorize,
            );
            return Uri.parse('http://127.0.0.1:123/supplied/');
          },
        );
        expect(c.canPromote, true);
        final pending = c.promote(approved: true);
        await (committed ? r.committed! : r.entered!).future;
        final stored = Map.of(r.values);
        c.dispose();
        expect(c.promoting, true);
        expect(host.cancellations, 1);
        expect(host.disposals, 0);
        if (committed) {
          r.acknowledgment!.complete();
        } else {
          r.admission!.complete();
        }
        expect(await pending, committed);
        expect(c.promoting, false);
        expect(c.promoted, committed);
        expect(host.disposals, committed ? 0 : 1);
        expect(r.values, committed ? stored : before);
        expect(publications, 1);
        c.dispose();
        expect(host.disposals, committed ? 0 : 1);
        if (committed) {
          await host.dispose(); // Supplied publisher's transferred owner only.
        }
      },
    );
  }
  test(
    'fully transferred host stays untouched by old controller retirement',
    () async {
      final f = await seed(), host = SuppliedHost();
      var publications = 0;
      final c = owner(
        f.records,
        f.basis,
        host,
        ready: true,
        publish: (value, owned, authorize) async {
          publications++;
          authorize();
          return Uri.parse('http://127.0.0.1:123/supplied/');
        },
      );
      final before = Map.of(f.records.values);
      expect(await c.promote(approved: true), true);
      c.dispose();
      c.dispose();
      expect(c.promoted, true);
      expect(host.cancellations, 0);
      expect(host.disposals, 0);
      expect(publications, 1);
      expect(f.records.values, before);
      await host.dispose();
    },
  );
  test('original approval and working source refusal prevents verification after context change', () async {
    final f = await seed(), host = SuppliedHost();
    final c = owner(f.records, f.basis, host);
    f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
    final before = Map.of(f.records.values);
    await c.verify(approved: true);
    expect(host.verifications, 0);
    expect(f.records.values, before);
    expect(c.canPromote, false);
    c.dispose();
  });
}
