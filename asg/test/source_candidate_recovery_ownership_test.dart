// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/source_candidate_fixture.dart';

class GatedRecords extends RecoveryRecords {
  int commits = 0;
  bool failBefore = false, loseAck = false;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    if (failBefore) throw StateError('supplied admission failure');
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (loseAck) throw StateError('supplied acknowledgment lost');
  }
}

class Fixture {
  final records = GatedRecords(), host = SuppliedHost();
  late final SourceCandidateController controller;
  late final CandidateVerificationRun run;
  late final Map<String, String> before;
  int publications = 0;
  Future<void> seedInterrupted() async {
    final f = await seed();
    records.values.addAll(f.records.values);
    final store = CandidateVerificationStore(records, project.id);
    final initial = f.basis.prepared.copy(
      phase: SourceGenerationPhase.verifying,
      checkpointVersion: 1,
    );
    await store.start(initial, () {});
    await store.checkpoint(initial.copy(pendingOperation: 'resolve'), () {});
    run = store.load().runs.single;
    before = Map.of(records.values);
    records.commits = 0;
    final working = before['studio.generation.v1.${project.id}'];
    controller = SourceCandidateController(
      project: project,
      candidate: run.snapshot,
      evidence: f.basis.evidence,
      records: records,
      host: host,
      requireWorking: () {
        if (records.getString('studio.generation.v1.${project.id}') !=
            working) {
          throw StateError('working changed');
        }
      },
      publish: (_, _, _) async {
        publications++;
        throw StateError('no recovery publication');
      },
    );
  }

  void noReplay() {
    expect(host.verifications, 0);
    expect(host.unexpected, 0);
    expect(publications, 0);
  }

  Set<String> get allowed => {
    'studio.candidateChecks.v1.${project.id}',
    'studio.agentExecution.v1.${run.dispatchId!.split(':').first}',
    '${CandidateVerificationStore.recoveryPrefix}${run.dispatchId}',
  };
  void historicalOnly() {
    final changed = {
      for (final e in records.values.entries)
        if (before[e.key] != e.value) e.key,
    };
    expect(changed, allowed);
    expect(
      {
        for (final e in records.values.entries)
          if (!allowed.contains(e.key)) e.key: e.value,
      },
      {
        for (final e in before.entries)
          if (!allowed.contains(e.key)) e.key: e.value,
      },
    );
    final store = CandidateVerificationStore(records, project.id),
        stopped = CandidateVerificationStore(
          records,
          project.id,
        ).load().runs.single;
    expect(stopped.finished, true);
    expect(stopped.snapshot.pendingOperation, 'resolve');
    expect(stopped.snapshot.steps, isEmpty);
    expect(
      store.acknowledgementFor(stopped)!.matches(project.id, stopped),
      true,
    );
  }
}

void main() {
  test(
    'cold interrupted history construction starts no writes or verification',
    () async {
      final f = Fixture();
      await f.seedInterrupted();
      expect(f.controller.history.single.toJson(), f.run.toJson());
      expect(f.records.commits, 0);
      expect(f.records.values, f.before);
      f.noReplay();
      f.controller.dispose();
    },
  );
  for (final withdrawal in ['Stop', 'dispose', 'working', 'journal']) {
    test('held preadmission $withdrawal refuses historical mutation', () async {
      final f = Fixture();
      await f.seedInterrupted();
      f.records.entered = Completer();
      f.records.admission = Completer();
      final pending = f.controller.acknowledgeStopped(f.run);
      try {
        await f.records.entered!.future.timeout(const Duration(seconds: 2));
        await f.controller.acknowledgeStopped(f.run);
        expect(f.records.commits, 1);
        if (withdrawal == 'Stop') f.controller.cancel();
        if (withdrawal == 'dispose') f.controller.dispose();
        if (withdrawal == 'working') {
          f.records.values['studio.generation.v1.${project.id}'] = 'changed';
        }
        if (withdrawal == 'journal') {
          f.records.values['studio.candidateChecks.v1.${project.id}'] =
              '${f.records.values['studio.candidateChecks.v1.${project.id}']} ';
        }
        final expected = Map.of(f.records.values);
        f.records.admission!.complete();
        await pending;
        expect(f.records.values, expected);
        expect(f.records.commits, 1);
        expect(f.controller.canPromote, false);
        f.noReplay();
      } finally {
        if (!f.records.admission!.isCompleted) f.records.admission!.complete();
        await pending;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    });
  }
  test('committed historical acknowledgment survives owner disposal without current promotion', () async {
    final f = Fixture();
    await f.seedInterrupted();
    f.records.committed = Completer();
    f.records.acknowledgment = Completer();
    final pending = f.controller.acknowledgeStopped(f.run);
    try {
      await f.records.committed!.future.timeout(const Duration(seconds: 2));
      f.historicalOnly();
      final committed = Map.of(f.records.values);
      f.controller.dispose();
      f.records.acknowledgment!.complete();
      await pending;
      expect(f.records.values, committed);
      expect(f.controller.isDisposed, true);
      expect(f.controller.canPromote, false);
      expect(f.controller.history.single.finished, false);
      f.noReplay();
      final stopped = CandidateVerificationStore(
        f.records,
        project.id,
      ).load().runs.single;
      final coldHost = SuppliedHost();
      final cold = SourceCandidateController(
        project: project,
        candidate: stopped.snapshot,
        evidence: f.controller.evidence,
        records: f.records,
        host: coldHost,
        publish: (_, _, _) async => throw StateError('no publication'),
      );
      expect(cold.acknowledgementFor(cold.history.single), isNotNull);
      expect(f.records.commits, 1);
      expect(f.records.values, committed);
      expect(coldHost.verifications, 0);
      expect(coldHost.unexpected, 0);
      cold.dispose();
    } finally {
      if (!f.records.acknowledgment!.isCompleted) {
        f.records.acknowledgment!.complete();
      }
      await pending;
      if (!f.controller.isDisposed) f.controller.dispose();
    }
  });
  for (final lost in [false, true]) {
    test(
      '${lost ? 'lost committed ACK refuses stale replay' : 'admission error makes no automatic retry'} preserves evidence',
      () async {
        final f = Fixture();
        await f.seedInterrupted();
        f.records.loseAck = lost;
        f.records.failBefore = !lost;
        await f.controller.acknowledgeStopped(f.run);
        expect(f.controller.error, contains('could not be confirmed'));
        if (lost) {
          f.historicalOnly();
        } else {
          expect(f.records.values, f.before);
        }
        final saved = Map.of(f.records.values), count = f.records.commits;
        if (lost) {
          await f.controller.acknowledgeStopped(f.run);
          expect(f.records.commits, count);
          expect(f.records.values, saved);
        }
        f.noReplay();
        f.controller.dispose();
      },
    );
  }
}
