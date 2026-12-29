// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/views/saved_candidate_recovery_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/saved_candidate_recovery_fixture.dart' as f;

class AckRecords extends f.RecoveryRecords {
  final entered = Completer<void>(), release = Completer<void>();
  bool hold = true, fail = false;
  int attempts = 0;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (updates.keys.any(
      (key) => key.startsWith(CandidateVerificationStore.recoveryPrefix),
    )) {
      attempts++;
      entered.complete();
      if (hold) await release.future;
      if (fail) throw StateError('supplied acknowledgment failure');
    }
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
  }
}

class Fixture {
  final records = AckRecords(),
      working = f.SuppliedHost(),
      candidate = f.SuppliedHost();
  late final SavedCandidateRecoveryController parent;
  late final Map<String, String> before;
  Future<void> open() async {
    final seeded = await f.seed(pendingOperation: 'resolve');
    records.values.addAll(seeded.records.values);
    var count = 0;
    parent = f.owner(
      records,
      seeded.session,
      () => count++ == 0 ? working : candidate,
    );
    await parent.open();
    expect(parent.error, isNull);
    expect(parent.candidate, isNotNull);
    expect(parent.actionsEnabled, true);
    before = Map.of(records.values);
  }

  void noExecution() {
    expect(working.unexpected, 0);
    expect(candidate.unexpected, 0);
  }
}

void main() {
  testWidgets('an interrupted run needs resolution and fresh consent', (
    tester,
  ) async {
    final f = Fixture();
    await f.open();
    f.records.hold = false;
    await tester.pumpWidget(
      MaterialApp(home: SavedCandidateRecoveryScreen(controller: f.parent)),
    );
    await tester.pumpAndSettle();
    final consent = find.byType(CheckboxListTile);
    final verify = find.widgetWithText(
      FilledButton,
      'Verify candidate in sandbox',
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(consent);
    expect(tester.widget<CheckboxListTile>(consent).value, isTrue);
    expect(tester.widget<FilledButton>(verify).onPressed, isNull);
    expect(
      find.text('Candidate checks: interrupted or still active'),
      findsOneWidget,
    );
    final resolve = find.text('Resolve interrupted verification');
    await tap(resolve);
    await tap(find.text('Keep interrupted'));
    expect(f.records.values, f.before);
    expect(tester.widget<FilledButton>(verify).onPressed, isNull);
    await tap(resolve);
    await tap(find.text('I checked the process and changes'));
    expect(find.text('Candidate checks: verifying'), findsNothing);
    expect(find.text('Candidate checks: interrupted'), findsOneWidget);
    expect(resolve, findsNothing);
    expect(tester.widget<CheckboxListTile>(consent).value, isFalse);
    expect(tester.widget<FilledButton>(verify).onPressed, isNull);
    await tap(consent);
    expect(tester.widget<FilledButton>(verify).onPressed, isNotNull);
    expect(f.records.attempts, 1);
    f.noExecution();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final failure in [false, true]) {
    testWidgets(
      'actual recovery PopScope blocks pending ${failure ? 'failed' : 'successful'} acknowledgment',
      (tester) async {
        final f = Fixture();
        await f.open();
        f.records.fail = failure;
        await tester.pumpWidget(
          MaterialApp(home: SavedCandidateRecoveryScreen(controller: f.parent)),
        );
        await tester.pump();
        expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, true);
        final observed = <bool>[];
        f.parent.addListener(() => observed.add(f.parent.canLeave));
        final child = f.parent.candidate!, run = child.history.single;
        final pending = child.acknowledgeStopped(run);
        try {
          await tester.pump();
          expect(f.records.entered.isCompleted, true);
          expect(child.busy, true);
          expect(child.result.phase, SourceGenerationPhase.verifying);
          expect(child.checkStatus, 'interrupted or still active');
          expect(f.parent.canLeave, false);
          expect(observed, contains(false));
          expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, false);
          f.records.release.complete();
          await pending;
          await tester.pump();
          expect(child.busy, false);
          expect(f.parent.canLeave, true);
          expect(observed.last, true);
          expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, true);
          if (failure) {
            expect(f.records.values, f.before);
            expect(child.result.phase, SourceGenerationPhase.verifying);
            expect(child.checkStatus, 'interrupted or still active');
            expect(child.error, contains('could not be confirmed'));
          } else {
            expect(
              child.result.toJson(),
              child.history.single.snapshot.toJson(),
            );
            expect(child.result.pendingOperation, 'resolve');
            expect(child.result.steps, isEmpty);
            expect(child.canPromote, isFalse);
            final allowed = {
              'studio.candidateChecks.v1.recovery',
              'studio.agentExecution.v1.${run.dispatchId!.split(':').first}',
              '${CandidateVerificationStore.recoveryPrefix}${run.dispatchId}',
            };
            expect({
              for (final e in f.records.values.entries)
                if (f.before[e.key] != e.value) e.key,
            }, allowed);
            expect(
              {
                for (final e in f.records.values.entries)
                  if (!allowed.contains(e.key)) e.key: e.value,
              },
              {
                for (final e in f.before.entries)
                  if (!allowed.contains(e.key)) e.key: e.value,
              },
            );
            expect(child.acknowledgementFor(child.history.single), isNotNull);
          }
          expect(
            f.records.values['studio.generation.v1.recovery'],
            f.before['studio.generation.v1.recovery'],
          );
          f.noExecution();
          expect(tester.takeException(), isNull);
        } finally {
          if (!f.records.release.isCompleted) f.records.release.complete();
          await pending;
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  }
  for (final action in ['Stop', 'dispose']) {
    test(
      'busy listener $action withdraws before acknowledgment storage',
      () async {
        final f = Fixture();
        await f.open();
        f.records.hold = false;
        final child = f.parent.candidate!, run = child.history.single;
        var acted = false;
        child.addListener(() {
          if (!acted && child.busy) {
            acted = true;
            if (action == 'Stop') {
              child.cancel();
            } else {
              f.parent.dispose();
            }
          }
        });
        try {
          await child.acknowledgeStopped(run);
          expect(acted, true);
          expect(f.records.attempts, 0);
          expect(f.records.values, f.before);
          f.noExecution();
        } finally {
          if (!f.parent.isDisposed) f.parent.dispose();
        }
      },
    );
  }
}
