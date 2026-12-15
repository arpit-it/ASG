// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/generation_host.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/source_candidate_fixture.dart';

class StopRecords extends RecoveryRecords {
  final stopEntered = Completer<void>(), stopGate = Completer<void>();
  Completer<void>? startEntered, startGate;
  String mode = 'success';
  int intents = 0;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (startGate != null) {
      startEntered!.complete();
      await startGate!.future;
      startGate = null;
    }
    final stop = updates.keys.any(
      (key) => key.startsWith(CandidateVerificationStore.stopPrefix),
    );
    if (stop) {
      intents++;
      stopEntered.complete();
      await stopGate.future;
      if (mode == 'failure') throw StateError('supplied Stop storage failure');
    }
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (stop && mode == 'lostACK') {
      throw StateError('supplied Stop acknowledgment lost');
    }
  }
}

class InterruptedHost extends SuppliedHost {
  final entered = Completer<void>(),
      release = Completer<void>(),
      done = Completer<void>();
  @override
  Future<GeneratedProject> verify(
    GeneratedProject value,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    try {
      await progress(value.copy(pendingOperation: 'resolve'));
      entered.complete();
      await release.future;
      throw StateError('supplied interrupted outcome');
    } finally {
      done.complete();
    }
  }
}

class Fixture {
  final records = StopRecords(), host = InterruptedHost();
  late final SourceCandidateController controller;
  late final Map<String, String> before;
  int publications = 0;
  Future<void> initialize() async {
    final f = await seed();
    records.values.addAll(f.records.values);
    before = Map.of(records.values);
    controller = SourceCandidateController(
      project: project,
      candidate: f.basis.prepared,
      evidence: f.basis.evidence,
      records: records,
      host: host,
      publish: (_, _, _) async {
        publications++;
        throw StateError('no publication');
      },
    );
  }

  void retained() {
    bool journal(String key) =>
        key == 'studio.candidateChecks.v1.${project.id}' ||
        key == 'studio.sourceCandidate.v1.${project.id}' ||
        key == 'studio.agentExecution.v1.candidate-${project.id}-1' ||
        key.startsWith(CandidateVerificationStore.stopPrefix);
    expect(
      {
        for (final e in records.values.entries)
          if (!journal(e.key)) e.key: e.value,
      },
      {
        for (final e in before.entries)
          if (!journal(e.key)) e.key: e.value,
      },
    );
    expect(
      records.values['studio.generation.v1.${project.id}'],
      before['studio.generation.v1.${project.id}'],
    );
    expect(host.verifications, 1);
    expect(host.unexpected, 0);
    expect(publications, 0);
  }
}

void main() {
  for (final mode in ['success', 'failure', 'lostACK', 'dispose', 'journal']) {
    test(
      'original Stop $mode settles intent before verification becomes idle',
      () async {
        final f = Fixture();
        await f.initialize();
        f.records.mode = mode;
        var settled = false;
        final pending = f.controller
            .verify(approved: true)
            .whenComplete(() => settled = true);
        try {
          await f.host.entered.future.timeout(const Duration(seconds: 2));
          f.controller.cancel();
          expect(f.host.cancellations, 1);
          expect(f.controller.stopRequestSaving, true);
          await f.records.stopEntered.future.timeout(
            const Duration(seconds: 2),
          );
          f.controller.cancel();
          expect(f.host.cancellations, 2);
          expect(f.records.intents, 1);
          var notifications = 0;
          f.controller.addListener(() => notifications++);
          if (mode == 'dispose') f.controller.dispose();
          if (mode == 'journal') {
            final key = 'studio.candidateChecks.v1.${project.id}';
            f.records.values[key] = '${f.records.values[key]} ';
          }
          f.host.release.complete();
          await f.host.done.future.timeout(const Duration(seconds: 2));
          for (var n = 0; n < 5; n++) {
            await Future<void>.delayed(Duration.zero);
          }
          expect(settled, false);
          expect(f.controller.busy, true);
          await f.controller.verify(approved: true);
          expect(f.host.verifications, 1);
          final closeError = f.controller.error,
              closeStopError = f.controller.stopRequestSaveError;
          final afterClosure = notifications;
          f.records.stopGate.complete();
          await pending;
          expect(settled, true);
          expect(f.controller.busy, false);
          expect(f.controller.stopRequestSaving, false);
          expect(f.records.intents, 1);
          final store = CandidateVerificationStore(f.records, project.id),
              run = CandidateVerificationStore(
                f.records,
                project.id,
              ).load().runs.single;
          final intent = store.stopRequestFor(run);
          expect(
            intent != null,
            ['success', 'lostACK', 'dispose'].contains(mode),
          );
          if (intent != null) expect(intent.matches(project.id, run), true);
          expect(run.snapshot.steps, isEmpty);
          expect(run.snapshot.pendingOperation, 'resolve');
          expect(run.finished, false);
          expect(f.controller.canPromote, false);
          f.retained();
          if (mode == 'failure' || mode == 'lostACK' || mode == 'journal') {
            expect(
              f.controller.stopRequestSaveError,
              contains('could not be saved'),
            );
          }
          if (mode == 'dispose') {
            expect(f.controller.error, closeError);
            expect(f.controller.stopRequestSaveError, closeStopError);
            expect(notifications, afterClosure);
          }
        } finally {
          if (!f.host.release.isCompleted) f.host.release.complete();
          if (!f.records.stopGate.isCompleted) f.records.stopGate.complete();
          await pending;
          if (!f.controller.isDisposed) f.controller.dispose();
        }
      },
    );
  }
  test(
    'Stop before startup admission creates no dispatch or invented intent',
    () async {
      final f = Fixture();
      await f.initialize();
      f.records.startEntered = Completer();
      f.records.startGate = Completer();
      final release = f.records.startGate!;
      final pending = f.controller.verify(approved: true);
      try {
        await f.records.startEntered!.future.timeout(
          const Duration(seconds: 2),
        );
        f.controller.cancel();
        expect(f.host.cancellations, 1);
        release.complete();
        await pending;
        expect(f.host.verifications, 0);
        expect(f.records.intents, 0);
        expect(f.records.values, f.before);
        expect(f.controller.history, isEmpty);
        expect(f.publications, 0);
      } finally {
        if (!release.isCompleted) release.complete();
        await pending;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    },
  );
}
