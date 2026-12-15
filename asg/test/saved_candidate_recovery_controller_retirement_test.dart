// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/models/agent_session.dart';
import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/candidate_reopen_context.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_session_admission.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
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
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('conflict');
    }
    authorize();
    values.addAll(updates);
  }
}

class SuppliedHost implements GenerationHost, CandidateSourceInspectionHost {
  int disposals = 0, cancellations = 0, unexpected = 0;
  bool available = true, failDispose = false;
  void Function()? onDispose, onSupport;
  Completer<void>? inspection;
  final inspected = <String>[];
  @override
  bool get supported {
    onSupport?.call();
    return available;
  }

  @override
  Future<void> checkSources(GeneratedProject value) async {
    inspected.add(value.directory);
    await inspection?.future;
  }

  @override
  void cancelVerification() {
    cancellations++;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    onDispose?.call();
    if (failDispose) throw StateError('private cleanup failure');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected generation/verification/preview operation');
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
Future<({RecoveryRecords records, AgentSession session})> seed() async {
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
  final session = await AgentSessionStore(
    r,
    project,
  ).create('reopen', board.tasks.map((t) => t.id).toList());
  final journal = CandidateVerificationStore(r, project.id);
  await journal.start(
    prepared.copy(phase: SourceGenerationPhase.verifying),
    () {},
    reopenBasis: basis,
    sessionAdmission: AgentSessionRunAdmission(
      r,
      project,
      AgentSessionBinding.select(
        session: session,
        projectId: project.id,
        boardTaskId: 'Tanalyze',
      ),
    ),
  );
  return (records: r, session: journal.admittedSession!);
}

SavedCandidateRecoveryController owner(
  RecoveryRecords r,
  AgentSession session,
  GenerationHost Function() factory,
) => SavedCandidateRecoveryController(
  project: project,
  records: r,
  selectedSession: session,
  runNumber: 1,
  createHost: factory,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final boundary in ['factory', 'supported']) {
    test(
      'original $boundary reentry refuses late ownership without new work',
      () async {
        final f = await seed(), a = SuppliedHost(), b = SuppliedHost();
        var factories = 0;
        late SavedCandidateRecoveryController c;
        c = owner(f.records, f.session, () {
          factories++;
          if (boundary == 'factory' && factories == 1) c.dispose();
          return factories == 1 ? a : b;
        });
        if (boundary == 'supported') {
          a.onSupport = () {
            c.dispose();
          };
        }
        final before = Map.of(f.records.values);
        await c.open();
        await Future<void>.delayed(Duration.zero);
        expect(c.isDisposed, true);
        expect(c.candidate, null);
        expect(factories, boundary == 'factory' ? 1 : 2);
        expect(a.disposals, 1);
        expect(b.disposals, boundary == 'factory' ? 0 : 1);
        expect(a.inspected, isEmpty);
        expect(b.inspected, isEmpty);
        expect(a.unexpected + b.unexpected, 0);
        expect(f.records.values, before);
        c.dispose();
      },
    );
  }
  test('original source-context change between inspections refuses candidate adoption', () async {
    final f = await seed(),
        a = SuppliedHost()..inspection = Completer<void>(),
        b = SuppliedHost();
    var factories = 0;
    final c = owner(f.records, f.session, () => factories++ == 0 ? a : b);
    final working = f.records.values['studio.generation.v1.${project.id}'];
    final pending = c.open();
    while (a.inspected.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
    final changed = Map.of(f.records.values);
    a.inspection!.complete();
    await pending;
    expect(c.candidate, null);
    expect(c.actionsEnabled, false);
    expect(b.inspected, isEmpty);
    expect(a.disposals, 1);
    expect(b.disposals, 1);
    expect(f.records.values, changed);
    expect(f.records.values['studio.generation.v1.${project.id}'], working);
    c.dispose();
  });
  test('initial busy notification retirement creates no hosts', () async {
    final f = await seed();
    var factories = 0;
    final c = owner(f.records, f.session, () {
      factories++;
      return SuppliedHost();
    });
    final before = Map.of(f.records.values);
    final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      c.addListener(c.dispose);
      await c.open();
      expect(errors, isEmpty);
      expect(c.isDisposed, true);
      expect(factories, 0);
      expect(c.actionsEnabled, false);
      expect(f.records.values, before);
    } finally {
      FlutterError.onError = old;
      c.dispose();
    }
  });
  test('final adoption notification retirement drains both original hosts exactly once', () async {
    final f = await seed(), a = SuppliedHost(), b = SuppliedHost();
    var factories = 0;
    final c = owner(f.records, f.session, () => factories++ == 0 ? a : b);
    final before = Map.of(f.records.values);
    final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      c.addListener(() {
        if (c.candidate != null) c.dispose();
      });
      await c.open();
      await Future<void>.delayed(Duration.zero);
      expect((errors.length, a.disposals, b.disposals), (0, 1, 1));
      expect(c.isDisposed, true);
      expect(a.disposals, 1);
      expect(b.disposals, 1);
      expect(c.candidate!.isDisposed, true);
      expect(c.actionsEnabled, false);
      expect(f.records.values, before);
      c.dispose();
      expect(a.disposals, 1);
      expect(b.disposals, 1);
    } finally {
      FlutterError.onError = old;
      c.dispose();
    }
  });
  test('forwarded child notification retirement detaches and disposes original children', () async {
    final f = await seed(), a = SuppliedHost(), b = SuppliedHost();
    var factories = 0;
    final c = owner(f.records, f.session, () => factories++ == 0 ? a : b);
    await c.open();
    expect(c.error, null);
    final child = c.candidate!, before = Map.of(f.records.values);
    final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      c.addListener(c.dispose);
      child.update();
      await Future<void>.delayed(Duration.zero);
      expect((errors.length, a.disposals, b.disposals), (0, 1, 1));
      expect(c.isDisposed, true);
      expect(child.isDisposed, true);
      // Directly assert the original parent's listener was detached.
      // ignore: invalid_use_of_protected_member
      expect(child.hasListeners, false);
      expect(a.disposals, 1);
      expect(b.disposals, 1);
      expect(c.actionsEnabled, false);
      expect(f.records.values, before);
    } finally {
      FlutterError.onError = old;
      c.dispose();
    }
  });
  for (final held in [0, 1]) {
    test(
      'pending original inspection $held retirement refuses adoption and drains exact owners',
      () async {
        final f = await seed(), a = SuppliedHost(), b = SuppliedHost();
        final gate = Completer<void>();
        (held == 0 ? a : b).inspection = gate;
        var factories = 0;
        final c = owner(f.records, f.session, () => factories++ == 0 ? a : b);
        final before = Map.of(f.records.values);
        final pending = c.open();
        while ((held == 0 ? a : b).inspected.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(a.disposals, 1);
        expect(b.disposals, 1);
        gate.complete();
        await pending;
        expect(c.candidate, null);
        expect(c.actionsEnabled, false);
        expect(f.records.values, before);
        expect(a.unexpected + b.unexpected, 0);
        c.dispose();
        expect(a.disposals, 1);
        expect(b.disposals, 1);
      },
    );
  }
  test(
    'owned cleanup failure and reentry cannot skip the other original host',
    () async {
      final f = await seed(),
          a = SuppliedHost()..failDispose = true,
          b = SuppliedHost()..failDispose = true;
      var factories = 0;
      final c = owner(f.records, f.session, () => factories++ == 0 ? a : b);
      await c.open();
      final before = Map.of(f.records.values);
      a.onDispose = () {
        c.dispose();
        unawaited(c.open());
      };
      b.onDispose = () {
        c.dispose();
      };
      c.dispose();
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(a.disposals, 1);
      expect(b.disposals, 1);
      expect(c.isDisposed, true);
      expect(c.actionsEnabled, false);
      expect(factories, 2);
      expect(f.records.values, before);
    },
  );
  test('unsupported supplied host refuses inspection without changing durable outputs', () async {
    final f = await seed(),
        a = SuppliedHost()..available = false,
        b = SuppliedHost();
    var factories = 0;
    final c = owner(f.records, f.session, () => factories++ == 0 ? a : b);
    final before = Map.of(f.records.values);
    await c.open();
    expect(c.candidate, null);
    expect(c.actionsEnabled, false);
    expect(a.inspected, isEmpty);
    expect(b.inspected, isEmpty);
    expect(a.disposals, 1);
    expect(b.disposals, 1);
    expect(f.records.values, before);
    c.dispose();
  });
}
