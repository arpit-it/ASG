// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/source_candidate_view.dart';
import 'package:flutter/material.dart';

import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/candidate_repair_lineage_store.dart';
import 'package:asg/models/selected_repair_request.dart';
import 'package:asg/models/candidate_request_lineage.dart';

import 'candidate_repair_lineage_store_test.dart'
    show repairPreparationFixture, repairBasis;

import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/services/agent_session_admission.dart';
import 'package:asg/services/candidate_request_lineage_store.dart';

import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/generation_host_native.dart';

import 'package:asg/controllers/agent_session_controller.dart';
import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/candidate_reopen_context_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/generation_host.dart';
import 'package:flutter_test/flutter_test.dart';

import 'candidate_request_lineage_test.dart' show lineageFixture;
import 'candidate_reopen_context_test.dart' show ReopenFixture, reopenFixture;
import 'candidate_reopen_context_store_test.dart' show startReopen;
import 'planning_conversation_test.dart' show project, tick;
import 'source_candidate_native_acceptance_test.dart' show IntentCheckHost;

class AfterOpeningNotificationRecovery
    extends SavedCandidateRecoveryController {
  AfterOpeningNotificationRecovery({
    required super.project,
    required super.records,
    required super.selectedSession,
    required super.runNumber,
    super.createHost,
  });
  bool closeAfterUpdate = false;
  @override
  void update() {
    super.update();
    if (closeAfterUpdate && !isDisposed) {
      closeAfterUpdate = false;
      dispose();
    }
  }
}

class ReopenInspectionHost extends IntentCheckHost
    implements CandidateSourceInspectionHost {
  void Function()? onSupported;
  int supportReads = 0, callbackAt = 1;
  @override
  bool get supported {
    supportReads++;
    if (supportReads == callbackAt) {
      final callback = onSupported;
      onSupported = null;
      callback?.call();
    }
    return super.supported;
  }

  final checked = <String>[];
  Completer<void>? sourceGate;
  bool failSource = false;
  int disposals = 0;
  @override
  Future<void> checkSources(GeneratedProject project) async {
    checked.add(project.directory);
    await sourceGate?.future;
    if (failSource) throw StateError('private prompt token /private/source');
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await super.dispose();
  }
}

Future<({ReopenFixture fixture, CandidateVerificationStore journal})>
admittedReopen({bool pending = false}) async {
  final f = await reopenFixture();
  final journal = CandidateVerificationStore(f.records, project.id);
  final run = await startReopen(f, journal);
  if (pending) {
    await journal.checkpoint(
      run.snapshot.copy(pendingOperation: 'resolve'),
      () {},
    );
  }
  return (fixture: f, journal: journal);
}

class ReentrantRecoveryCleanupHost extends ReopenInspectionHost {
  void Function()? onCleanup;
  @override
  Future<void> dispose() {
    final callback = onCleanup;
    onCleanup = null;
    callback?.call();
    return super.dispose();
  }
}

void main() {
  testWidgets(
    'saved acknowledgement and uncertainty retain fresh consent boundary',
    (tester) async {
      final f = await admittedReopen(pending: true);
      final records = LostAcknowledgementRecords(f.fixture.records);
      final run = f.journal.load().runs.last;
      final owner = f.journal.admittedSession!;
      final host = IntentCheckHost();
      var promotions = 0;
      final c = SourceCandidateController(
        project: project,
        candidate: run.snapshot,
        evidence: f.fixture.basis.evidence,
        records: records,
        host: host,
        publish: (_, _, _) async {
          promotions++;
          throw StateError('Unexpected promotion');
        },
        sessionBinding: AgentSessionBinding.select(
          session: owner,
          projectId: project.id,
          boardTaskId: 'Tanalyze',
        ),
      );
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: AnimatedBuilder(
                  animation: c,
                  builder: (_, _) => SourceCandidateView(controller: c),
                ),
              ),
            ),
          ),
        );
        final checkbox = find.byType(CheckboxListTile);
        await tester.ensureVisible(checkbox);
        await tester.tap(checkbox);
        await tester.pump();
        expect(tester.widget<CheckboxListTile>(checkbox).value, true);
        final resolve = find.text('Resolve interrupted verification');
        await tester.ensureVisible(resolve);
        await tester.tap(resolve);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('I checked the process and changes'));
        await tester.pumpAndSettle();
        final savedHistory = find.text('Saved candidate check runs');
        await tester.ensureVisible(savedHistory);
        await tester.tap(savedHistory);
        await tester.pumpAndSettle();
        final latestRun = find.text(
          'Run ${c.history.last.number}: ${c.history.last.status}',
        );
        await tester.ensureVisible(latestRun);
        await tester.tap(latestRun);
        await tester.pumpAndSettle();
        expect(c.history.last.finished, true);
        expect(c.acknowledgementFor(c.history.last), isNotNull);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is SelectableText &&
                (w.data ?? '').contains(
                  'Operator recovery acknowledgement saved',
                ),
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is SelectableText &&
                (w.data ?? '').contains(
                  'Recovery acknowledgement could not be confirmed',
                ),
          ),
          findsOneWidget,
        );
        expect(find.text('Resolve interrupted verification'), findsNothing);
        expect(tester.widget<CheckboxListTile>(checkbox).value, false);
        final verify = find.widgetWithText(
          FilledButton,
          'Verify candidate in sandbox',
        );
        expect(tester.widget<FilledButton>(verify).onPressed, isNull);
        expect(host.verifications, 0);
        expect(host.operations, isEmpty);
        expect(promotions, 0);
        expect(records.commits, 1);
        expect(find.textContaining('PRIVATE_ACK_DELIVERY'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
  test('recovery cleanup revokes parent before host reentry', () async {
    final admitted = await admittedReopen();
    final hosts = <ReentrantRecoveryCleanupHost>[];
    final controller = SavedCandidateRecoveryController(
      project: project,
      records: admitted.fixture.records,
      selectedSession: admitted.journal.admittedSession!,
      runNumber: 1,
      createHost: () {
        final host = ReentrantRecoveryCleanupHost();
        hosts.add(host);
        return host;
      },
    );
    await controller.open();
    expect(controller.error, isNull);
    final before = Map.of(admitted.fixture.records.values);
    bool? revokedAtCleanup;
    hosts.first.onCleanup = () {
      revokedAtCleanup = controller.isDisposed;
      controller.dispose();
    };
    expect(controller.dispose, returnsNormally);
    await tick();
    expect(revokedAtCleanup, isTrue);
    controller.dispose();
    expect(hosts.map((host) => host.disposals), [1, 1]);
    expect(admitted.fixture.records.values, before);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('native repair pointer survives cold reopen, Stop acknowledgement and fresh-consent retry', () async {
    final f = await repairPreparationFixture();
    final basis = repairBasis(f);
    final root = await Directory.systemTemp.createTemp(
      'asg-repair-linked-retry-',
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    SavedCandidateRecoveryController? c;
    try {
      final records = await StudioDatabase.migrate(db, prefs);
      for (final e in f.records.values.entries) {
        await records.setString(e.key, e.value);
      }
      final journal = CandidateVerificationStore(records, project.id);
      final run = await journal.start(
        basis.prepared.copy(
          phase: SourceGenerationPhase.verifying,
          steps: [],
          checkpointVersion: 1,
        ),
        () {},
        reopenBasis: basis,
        repairRequestReference: f.evidence.repairRequestReference,
        sessionAdmission: AgentSessionRunAdmission(
          records,
          project,
          AgentSessionBinding.select(
            session: f.session,
            projectId: project.id,
            boardTaskId: 'Tanalyze',
          ),
        ),
      );
      await journal.checkpoint(
        run.snapshot.copy(pendingOperation: 'resolve'),
        () {},
      );
      await journal.requestStop(DateTime.now().toUtc());
      final repairKey = 'studio.repairAttempts.v1.${project.id}';
      final originKey = '${SelectedRepairRequest.prefix}${project.id}.1';
      final repairs = records.getString(repairKey);
      final origin = records.getString(originKey);
      final working = records.getString('studio.generation.v1.${project.id}');
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      final selected = AgentSessionStore(
        reopened,
        project,
      ).load(f.session.sessionId)!;
      final hosts = <ReopenInspectionHost>[];
      c = SavedCandidateRecoveryController(
        project: project,
        records: reopened,
        selectedSession: selected,
        runNumber: run.number,
        createHost: () {
          final host = ReopenInspectionHost();
          hosts.add(host);
          return host;
        },
      );
      await c.open();
      expect(c.error, isNull);
      expect(c.evidence!.initialRequestOrigin, isNull);
      expect(
        c.evidence!.repairRequestReference!.encode(),
        f.evidence.repairRequestReference!.encode(),
      );
      final candidate = c.candidate!;
      await candidate.verify(approved: false);
      expect(hosts.last.verifications, 0);
      await candidate.acknowledgeStopped(candidate.history.last);
      expect(candidate.error, isNull);
      final admissionRaw = reopened.getString(selected.storageKey);
      await candidate.verify(approved: true);
      expect(candidate.error, isNull);
      expect(candidate.history.length, 3);
      final next = CandidateRepairLineageStore(
        reopened,
        project.id,
      ).load(candidate.history.last)!;
      expect(next.lineage.runNumber, 3);
      expect(
        next.lineage.repairRequestReference.encode(),
        f.evidence.repairRequestReference!.encode(),
      );
      expect(next.lineage.admissionSessionRecord, admissionRaw);
      expect(
        next.lineage.admissionSession.revision,
        next.origin.requestSession.revision + 1,
      );
      expect(reopened.getString(repairKey), repairs);
      expect(reopened.getString(originKey), origin);
      expect(reopened.getString('studio.generation.v1.${project.id}'), working);
      expect(hosts.last.verifications, 1);
    } finally {
      c?.dispose();
      await db.close();
      await root.delete(recursive: true);
    }
  });
  for (final kind in ['origin', 'attempt', 'companion', 'conflict']) {
    test('repair proof changed during inspection refuses late adoption: $kind', () async {
      final f = await repairPreparationFixture();
      final basis = repairBasis(f);
      final journal = CandidateVerificationStore(f.records, project.id);
      final run = await journal.start(
        basis.prepared.copy(
          phase: SourceGenerationPhase.verifying,
          steps: [],
          checkpointVersion: 1,
        ),
        () {},
        reopenBasis: basis,
        repairRequestReference: f.evidence.repairRequestReference,
        sessionAdmission: AgentSessionRunAdmission(
          f.records,
          project,
          AgentSessionBinding.select(
            session: f.session,
            projectId: project.id,
            boardTaskId: 'Tanalyze',
          ),
        ),
      );
      final gate = Completer<void>();
      final hosts = <ReopenInspectionHost>[];
      final c = SavedCandidateRecoveryController(
        project: project,
        records: f.records,
        selectedSession: journal.admittedSession!,
        runNumber: run.number,
        createHost: () {
          final host = ReopenInspectionHost();
          if (hosts.isEmpty) host.sourceGate = gate;
          hosts.add(host);
          return host;
        },
      );
      final pending = c.open();
      await tick();
      if (kind == 'origin') {
        final key = '${SelectedRepairRequest.prefix}${project.id}.1';
        final origin = SelectedRepairRequest.decode(f.records.getString(key)!);
        f.records.values[key] = SelectedRepairRequest.fromJson({
          ...origin.toJson(),
          'workingSha256': 'f' * 64,
        }).encode();
      } else if (kind == 'attempt') {
        final key = 'studio.repairAttempts.v1.${project.id}';
        f.records.values[key] = f.records
            .getString(key)!
            .replaceAll('supplied-repair-model', 'changed-retained-model');
      } else if (kind == 'companion') {
        final key =
            'studio.candidateRepairLineage.v1.${project.id}.${run.number}';
        f.records.values[key] = '${f.records.getString(key)} ';
      } else {
        f
                .records
                .values['${CandidateRequestLineage.prefix}${project.id}.${run.number}'] =
            'conflicting origin';
      }
      final saved = Map<String, String>.of(f.records.values);
      gate.complete();
      await pending;
      expect(c.error, isNotNull);
      expect(c.candidate, isNull);
      expect(hosts.every((h) => h.verifications == 0), isTrue);
      expect(f.records.values, saved);
      c.dispose();
    });
  }
  for (final kind in ['corrupt', 'conflict']) {
    test('unavailable optional repair proof preserves bare recovery: $kind', () async {
      final f = await repairPreparationFixture();
      final basis = repairBasis(f);
      final journal = CandidateVerificationStore(f.records, project.id);
      final run = await journal.start(
        basis.prepared.copy(
          phase: SourceGenerationPhase.verifying,
          steps: [],
          checkpointVersion: 1,
        ),
        () {},
        reopenBasis: basis,
        repairRequestReference: f.evidence.repairRequestReference,
        sessionAdmission: AgentSessionRunAdmission(
          f.records,
          project,
          AgentSessionBinding.select(
            session: f.session,
            projectId: project.id,
            boardTaskId: 'Tanalyze',
          ),
        ),
      );
      if (kind == 'corrupt') {
        f
                .records
                .values['studio.candidateRepairLineage.v1.${project.id}.${run.number}'] =
            'private bad proof';
      } else {
        f
                .records
                .values['${CandidateRequestLineage.prefix}${project.id}.${run.number}'] =
            'conflicting initial proof';
      }
      final saved = Map<String, String>.of(f.records.values);
      final c = SavedCandidateRecoveryController(
        project: project,
        records: f.records,
        selectedSession: journal.admittedSession!,
        runNumber: run.number,
        createHost: () => ReopenInspectionHost(),
      );
      await c.open();
      expect(c.error, isNull);
      expect(c.candidate, isNotNull);
      expect(c.evidence!.repairRequestReference, isNull);
      expect(c.evidence!.initialRequestOrigin, isNull);
      expect(f.records.values, saved);
      c.dispose();
    });
  }
  test('exact initial origin survives Stop acknowledgement, reopen and explicit retry without another proposal', () async {
    final f = await lineageFixture(formatted: true);
    final journal = CandidateVerificationStore(f.records, project.id);
    final run = await journal.start(
      f.basis.prepared.copy(phase: SourceGenerationPhase.verifying, steps: []),
      () {},
      reopenBasis: f.basis,
      initialRequestOrigin: f.origin,
      sessionAdmission: AgentSessionRunAdmission(
        f.records,
        project,
        AgentSessionBinding.select(
          session: f.origin.requestSession,
          projectId: project.id,
          boardTaskId: f.request.boardTaskId,
        ),
      ),
    );
    await journal.checkpoint(
      run.snapshot.copy(pendingOperation: 'resolve'),
      () {},
    );
    await journal.requestStop(DateTime.now().toUtc());
    final requestKey =
        'studio.sessionProposalRequests.v1.${project.id}.${f.request.sessionId}';
    final originalRequests = f.records.getString(requestKey);
    final working = f.records.getString('studio.generation.v1.${project.id}');
    final hosts = <ReopenInspectionHost>[];
    final c = SavedCandidateRecoveryController(
      project: project,
      records: f.records,
      selectedSession: journal.admittedSession!,
      runNumber: 1,
      createHost: () {
        final h = ReopenInspectionHost();
        hosts.add(h);
        return h;
      },
    );
    await c.open();
    expect(c.error, isNull);
    expect(
      c.evidence!.initialRequestOrigin!.requestSessionRecord,
      f.origin.requestSessionRecord,
    );
    final candidate = c.candidate!;
    await candidate.verify(approved: false);
    expect(hosts.last.verifications, 0);
    await candidate.acknowledgeStopped(candidate.history.single);
    expect(candidate.error, isNull);
    await candidate.verify(approved: true);
    expect(candidate.error, isNull);
    expect(candidate.history, hasLength(2));
    final second = CandidateRequestLineageStore(
      f.records,
      project.id,
    ).load(candidate.history.last)!;
    expect(
      second.lineage.origin.reference.encode(),
      f.origin.reference.encode(),
    );
    expect(
      second.lineage.origin.requestSessionRecord,
      f.origin.requestSessionRecord,
    );
    expect(second.lineage.admissionSession.dispatches, hasLength(1));
    expect(second.lineage.origin.requestSession.dispatches, isEmpty);
    expect(f.records.getString(requestKey), originalRequests);
    expect(f.records.getString('studio.generation.v1.${project.id}'), working);
    expect(hosts.last.verifications, 1);
    c.dispose();
  });

  test(
    'actual native source inspection opens without SDK execution and refuses changed files',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'asg-reopen-inspection-',
      );
      final root = Directory(await temporary.resolveSymbolicLinks());
      SavedCandidateRecoveryController? recovery;
      try {
        final f = await reopenFixture(
          workingDirectory: '${root.path}/working',
          candidateDirectory: '${root.path}/candidate',
        );
        final input = GenerationInput(
          project,
          ApplicationStore(f.records).load(project).definition,
        );
        for (final snapshot in [f.basis.working, f.basis.prepared]) {
          final texts = <String, String>{
            'assets/app.json': input.applicationJson,
            'asg_project.json': input.metadataJson,
            'lib/main.dart': snapshot.directory == f.basis.working.directory
                ? f.basis.evidence.proposal.changes.single.before
                : f.basis.evidence.proposal.changes.single.after,
          };
          for (final entry in texts.entries) {
            final file = File('${snapshot.directory}/${entry.key}');
            await file.parent.create(recursive: true);
            await file.writeAsString(entry.value);
          }
        }
        final journal = CandidateVerificationStore(f.records, project.id);
        await startReopen(f, journal);
        var commands = 0, assets = 0;
        NativeGenerationHost createHost() => NativeGenerationHost(
          runOperation: (_, _) async {
            commands++;
            throw StateError('No command authorized by opening');
          },
          loadAsset: (_) async {
            assets++;
            throw StateError('No preparation authorized by opening');
          },
        );
        final before = Map.of(f.records.values);
        recovery = SavedCandidateRecoveryController(
          project: project,
          records: f.records,
          selectedSession: journal.admittedSession!,
          runNumber: 1,
          createHost: createHost,
        );
        await recovery.open();
        expect(recovery.error, isNull);
        expect(recovery.candidate, isNotNull);
        expect(commands, 0);
        expect(assets, 0);
        expect(f.records.values, before);
        recovery.dispose();
        await tick();
        final file = File('${f.basis.prepared.directory}/lib/main.dart');
        await file.writeAsString('changed after admission');
        recovery = SavedCandidateRecoveryController(
          project: project,
          records: f.records,
          selectedSession: journal.admittedSession!,
          runNumber: 1,
          createHost: createHost,
        );
        await recovery.open();
        expect(recovery.candidate, isNull);
        expect(recovery.error, isNotNull);
        expect(await file.readAsString(), 'changed after admission');
        expect(commands, 0);
        expect(assets, 0);
        expect(f.records.values, before);
      } finally {
        recovery?.dispose();
        await tick();
        await root.delete(recursive: true);
      }
    },
    skip: !Platform.isMacOS
        ? 'Native macOS host acceptance remains deferred under #400 on unavailable hosts.'
        : false,
  );

  test(
    'opening inspects distinct owned hosts without new work or record mutation',
    () async {
      final a = await admittedReopen();
      final f = a.fixture;
      final hosts = <ReopenInspectionHost>[];
      final c = SavedCandidateRecoveryController(
        project: project,
        records: f.records,
        selectedSession: a.journal.admittedSession!,
        runNumber: 1,
        createHost: () {
          final h = ReopenInspectionHost();
          hosts.add(h);
          return h;
        },
      );
      final before = Map.of(f.records.values);
      await c.open();
      expect(c.error, isNull);
      expect(c.candidate, isNotNull);
      expect(c.actionsEnabled, isTrue);
      expect(hosts.map((h) => h.checked.single), ['/working', '/candidate']);
      expect(
        hosts.every(
          (h) => h.verifications == 0 && h.generations == 0 && !h.server,
        ),
        isTrue,
      );
      expect(f.records.values, before);
      c.dispose();
      await tick();
      expect(hosts.map((h) => h.disposals), [1, 1]);
    },
  );

  test('host without read-only source inspection keeps history and grants no actions', () async {
    final a = await admittedReopen();
    final before = Map.of(a.fixture.records.values);
    final hosts = <IntentCheckHost>[];
    final c = SavedCandidateRecoveryController(
      project: project,
      records: a.fixture.records,
      selectedSession: a.journal.admittedSession!,
      runNumber: 1,
      createHost: () {
        final host = IntentCheckHost();
        hosts.add(host);
        return host;
      },
    );
    await c.open();
    expect(c.error, contains('unavailable on this host'));
    expect(c.candidate, isNull);
    expect(c.actionsEnabled, isFalse);
    expect(hosts, hasLength(2));
    expect(
      hosts.every(
        (h) => h.verifications == 0 && h.generations == 0 && !h.server,
      ),
      isTrue,
    );
    expect(a.fixture.records.values, before);
    c.dispose();
  });

  for (final change in [
    'source failure',
    'cancellation',
    'approval',
    'context',
    'working output',
  ]) {
    test('source inspection refuses next read after $change', () async {
      final a = await admittedReopen();
      final f = a.fixture;
      final gate = Completer<void>();
      final hosts = <ReopenInspectionHost>[];
      final c = SavedCandidateRecoveryController(
        project: project,
        records: f.records,
        selectedSession: a.journal.admittedSession!,
        runNumber: 1,
        createHost: () {
          final h = ReopenInspectionHost();
          if (hosts.isEmpty) {
            h.sourceGate = gate;
            h.failSource = change == 'source failure';
          }
          hosts.add(h);
          return h;
        },
      );
      final opening = c.open();
      await tick();
      switch (change) {
        case 'cancellation':
          await AgentSessionStore(
            f.records,
            project,
          ).requestCancellation(a.journal.admittedSession!);
        case 'approval':
          await PlanApprovalStore(
            f.records,
          ).save(project, ConversationStore(f.records).load(project.id), false);
        case 'context':
          f.records.values[CandidateReopenContextStore.keyFor(project.id, 1)] =
              '{private changed context';
        case 'working output':
          await SourceGenerationStore(f.records).save(
            project.id,
            GeneratedProject.fromJson({
              ...f.basis.working.toJson(),
              'directory': '/new-working',
            }),
          );
      }
      final before = Map.of(f.records.values);
      gate.complete();
      await opening;
      expect(hosts.first.checked, ['/working']);
      expect(hosts.last.checked, isEmpty);
      expect(c.candidate, isNull);
      expect(c.actionsEnabled, isFalse);
      expect(c.busy, isFalse);
      expect(c.error, isNotNull);
      expect(c.error, isNot(contains('private prompt')));
      expect(c.error, isNot(contains('private changed context')));
      expect(
        hosts.every(
          (h) => h.disposals == 1 && h.verifications == 0 && h.generations == 0,
        ),
        isTrue,
      );
      expect(f.records.values, before);
      c.dispose();
    });
  }

  test(
    'recovery rechecks captured context before the first inspection',
    () async {
      final a = await admittedReopen(pending: true);
      final records = a.fixture.records;
      final session = AgentSessionStore(
        records,
        project,
      ).load(a.fixture.session.sessionId)!;
      final cancelled = jsonEncode(session.requestCancellation().toJson());
      final expected = Map.of(records.values)..[session.storageKey] = cancelled;
      final hosts = <ReopenInspectionHost>[];
      final c = SavedCandidateRecoveryController(
        project: project,
        records: records,
        selectedSession: session,
        runNumber: a.journal.load().runs.last.number,
        createHost: () {
          final host = ReopenInspectionHost();
          if (hosts.isEmpty) {
            host.onSupported = () {
              records.values[session.storageKey] = cancelled;
            };
          }
          hosts.add(host);
          return host;
        },
      );
      try {
        await c.open();
        expect(hosts, hasLength(2));
        expect(hosts.expand((h) => h.checked), isEmpty);
        expect(hosts.every((h) => h.disposals == 1), isTrue);
        expect(c.candidate, isNull);
        expect(c.error, isNotNull);
        expect(c.busy, isFalse);
        expect(records.values, expected);
      } finally {
        c.dispose();
      }
    },
  );

  for (final closeAt in [
    'none',
    'notification',
    'first host',
    'second host',
    'supported',
    'adoption',
  ]) {
    test('recovery opening admission closes at $closeAt', () async {
      final a = await admittedReopen(pending: true);
      final records = a.fixture.records;
      final session = AgentSessionStore(
        records,
        project,
      ).load(a.fixture.session.sessionId)!;
      final before = Map.of(records.values);
      final hosts = <ReopenInspectionHost>[];
      late AfterOpeningNotificationRecovery c;
      c = AfterOpeningNotificationRecovery(
        project: project,
        records: records,
        selectedSession: session,
        runNumber: a.journal.load().runs.last.number,
        createHost: () {
          final host = ReopenInspectionHost();
          hosts.add(host);
          if ((closeAt == 'supported' || closeAt == 'adoption') &&
              hosts.length == 1) {
            host.callbackAt = closeAt == 'adoption' ? 2 : 1;
            host.onSupported = c.dispose;
          }
          if ((closeAt == 'first host' && hosts.length == 1) ||
              (closeAt == 'second host' && hosts.length == 2)) {
            c.dispose();
          }
          return host;
        },
      )..closeAfterUpdate = closeAt == 'notification';
      try {
        await c.open();
        expect(records.values, before);
        if (closeAt == 'none') {
          expect(hosts, hasLength(2));
          expect(hosts.expand((h) => h.checked), hasLength(2));
          expect(c.candidate, isNotNull);
        } else {
          expect(c.isDisposed, isTrue);
          expect(
            hosts,
            hasLength(
              closeAt == 'notification'
                  ? 0
                  : closeAt == 'first host'
                  ? 1
                  : 2,
            ),
          );
          expect(
            hosts.expand((h) => h.checked),
            hasLength(closeAt == 'adoption' ? 2 : 0),
          );
          expect(hosts.every((h) => h.disposals == 1), isTrue);
          expect(c.candidate, isNull);
          expect(c.error, isNull);
        }
      } finally {
        c.dispose();
      }
    });
  }

  test('disposal during source inspection suppresses late controller publication and updates', () async {
    final a = await admittedReopen();
    final gate = Completer<void>();
    final hosts = <ReopenInspectionHost>[];
    final c = SavedCandidateRecoveryController(
      project: project,
      records: a.fixture.records,
      selectedSession: a.journal.admittedSession!,
      runNumber: 1,
      createHost: () {
        final h = ReopenInspectionHost();
        if (hosts.isEmpty) h.sourceGate = gate;
        hosts.add(h);
        return h;
      },
    );
    var notifications = 0;
    c.addListener(() {
      notifications++;
    });
    final before = Map.of(a.fixture.records.values);
    final opening = c.open();
    await tick();
    c.dispose();
    final count = notifications;
    await tick();
    expect(hosts.every((h) => h.disposals == 1), isTrue);
    gate.complete();
    await opening;
    expect(c.candidate, isNull);
    expect(notifications, count);
    expect(
      hosts.every((h) => h.disposals == 1 && h.verifications == 0),
      isTrue,
    );
    expect(hosts.last.checked, isEmpty);
    expect(a.fixture.records.values, before);
  });

  test('cancellation or context change after open blocks effects without unbound fallback', () async {
    for (final contextChange in [false, true]) {
      final a = await admittedReopen();
      final hosts = <ReopenInspectionHost>[];
      final c = SavedCandidateRecoveryController(
        project: project,
        records: a.fixture.records,
        selectedSession: a.journal.admittedSession!,
        runNumber: 1,
        createHost: () {
          final h = ReopenInspectionHost();
          hosts.add(h);
          return h;
        },
      );
      await c.open();
      expect(c.actionsEnabled, isTrue);
      if (contextChange) {
        a.fixture.records.values[c.context!.storageKey] = '{retained damaged';
      } else {
        await AgentSessionStore(
          a.fixture.records,
          project,
        ).requestCancellation(a.journal.admittedSession!);
      }
      final before = Map.of(a.fixture.records.values);
      expect(c.actionsEnabled, isFalse);
      await c.candidate!.verify(approved: true);
      expect(hosts.last.verifications, 0);
      expect(a.fixture.records.values, before);
      c.dispose();
    }
  });

  test('explicit acknowledgment and new-consent retry retain original context and allow guarded promotion', () async {
    final a = await admittedReopen(pending: true);
    final f = a.fixture;
    final hosts = <ReopenInspectionHost>[];
    final c = SavedCandidateRecoveryController(
      project: project,
      records: f.records,
      selectedSession: a.journal.admittedSession!,
      runNumber: 1,
      createHost: () {
        final h = ReopenInspectionHost();
        hosts.add(h);
        return h;
      },
    );
    await c.open();
    expect(c.error, isNull);
    final original = f.records.getString(c.context!.storageKey);
    final working = f.records.getString('studio.generation.v1.${project.id}');
    final candidate = c.candidate!;
    final before = Map.of(f.records.values);
    await candidate.verify(approved: false);
    expect(f.records.values, before);
    await candidate.acknowledgeStopped(candidate.history.single);
    expect(candidate.error, isNull);
    expect(c.actionsEnabled, isTrue);
    await candidate.verify(approved: true);
    expect(candidate.error, isNull);
    expect(candidate.history.length, 2);
    expect(hosts.last.verifications, 1);
    expect(f.records.getString(c.context!.storageKey), original);
    expect(f.records.getString('studio.generation.v1.${project.id}'), working);
    final latest = CandidateReopenContextStore(
      f.records,
      project,
    ).loadLatest(candidate.sessionBinding!.session, 2);
    expect(latest.runNumber, 2);
    expect(c.actionsEnabled, isTrue);
    final publicationKey = 'studio.agentSessionPublication.v1.${project.id}.2';
    expect(f.records.getString(publicationKey), isNull);
    expect(await candidate.promote(approved: true), isTrue);
    expect(f.records.getString(publicationKey), isNotNull);
    expect(
      f.records.getString('studio.generationPrevious.v1.${project.id}'),
      working,
    );
    expect(
      f.records.getString('studio.generation.v1.${project.id}'),
      isNot(working),
    );
    c.dispose();
  });

  test('promotion cancellation race preserves original working output and session CAS', () async {
    final a = await admittedReopen();
    final f = a.fixture;
    final hosts = <ReopenInspectionHost>[];
    final c = SavedCandidateRecoveryController(
      project: project,
      records: f.records,
      selectedSession: a.journal.admittedSession!,
      runNumber: 1,
      createHost: () {
        final h = ReopenInspectionHost();
        hosts.add(h);
        return h;
      },
    );
    await c.open();
    // The fixture's original admitted run has no unknown pending operation.
    await c.candidate!.verify(approved: true);
    expect(c.candidate!.error, isNull);
    final working = f.records.getString('studio.generation.v1.${project.id}');
    f.records.beforeCommit = () async {
      f.records.beforeCommit = null;
      await AgentSessionStore(
        f.records,
        project,
      ).requestCancellation(c.candidate!.sessionBinding!.session);
    };
    expect(await c.candidate!.promote(approved: true), isFalse);
    expect(f.records.getString('studio.generation.v1.${project.id}'), working);
    expect(
      f.records.getString('studio.generationPrevious.v1.${project.id}'),
      isNull,
    );
    expect(hosts.last.server, isFalse);
    expect(
      f.records.getString('studio.agentSessionPublication.v1.${project.id}.2'),
      isNull,
    );
    c.dispose();
  });

  test('saved session entry does not create hosts and missing context stays unavailable', () async {
    final a = await admittedReopen();
    var hosts = 0;
    final sessions = AgentSessionController(
      AgentSessionStore(a.fixture.records, project),
      createRecoveryHost: () {
        hosts++;
        return ReopenInspectionHost();
      },
    );
    sessions.load();
    sessions.open(a.journal.admittedSession!.sessionId);
    final before = Map.of(a.fixture.records.values);
    expect(sessions.canOpenCandidate(1), isTrue);
    final recovery = sessions.createCandidateRecovery(1)!;
    expect(hosts, 0);
    expect(a.fixture.records.values, before);
    a.fixture.records.values.remove(
      '${CandidateReopenContextStore.prefix}${project.id}.1',
    );
    expect(sessions.canOpenCandidate(1), isFalse);
    expect(sessions.createCandidateRecovery(1), isNull);
    recovery.dispose();
    sessions.dispose();
  });
}

// Controlled memory save-response loss; no native durability or process claim.
class LostAcknowledgementRecords implements ConditionalRecordStorage {
  LostAcknowledgementRecords(this.source);
  final ConditionalRecordStorage source;
  int commits = 0;
  @override
  String? getString(String key) => source.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      source.setString(key, value);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    await source.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    throw StateError('PRIVATE_ACK_DELIVERY');
  }
}
