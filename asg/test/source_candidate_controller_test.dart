// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/generation_host.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/source_candidate_fixture.dart';

class UnsupportedHost extends SuppliedHost {
  @override
  bool get supported => false;
}

const _privateDiagnostic = 'PRIVATE_RUNNER_DETAIL /private/fixture';

class _FailedVerificationHost extends SuppliedHost {
  _FailedVerificationHost({
    this.pending = false,
    this.returns = false,
    this.exit,
  });

  final bool pending, returns;
  final GenerationStep? exit;
  void Function()? afterReport;

  @override
  Future<GeneratedProject> verify(
    GeneratedProject value,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    const resolved = GenerationStep(
      operation: 'resolve',
      exitCode: 0,
      output: 'resolved',
    );
    final prefix = value.copy(steps: [resolved]);
    await progress(prefix);
    if (pending) await progress(prefix.copy(pendingOperation: 'test'));
    final failed = prefix.copy(
      phase: SourceGenerationPhase.failed,
      failedOperation: exit == null ? 'test' : '',
      pendingOperation: pending ? 'test' : '',
      steps: [resolved, ?exit],
      error: exit == null ? _privateDiagnostic : 'Inspect the test output.',
    );
    // A host can return a failed result without a final progress callback.
    if (!returns || pending) await progress(failed);
    afterReport?.call();
    if (exit == null && !returns) throw StateError(_privateDiagnostic);
    return failed;
  }
}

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
  for (final mode in ['throw', 'return', 'pending', 'stop', 'close']) {
    test(
      'candidate runner diagnostic stays private from first report through $mode',
      () async {
        final f = await seed();
        final pending = mode == 'pending' || mode == 'stop';
        final host = _FailedVerificationHost(
          pending: pending,
          returns: mode == 'return' || mode == 'pending',
        );
        final c = owner(f.records, f.basis, host);
        addTearDown(c.dispose);
        final before = Map.of(f.records.values);
        final published = <String>[];
        c.addListener(() => published.add(c.result.error));
        late Map<String, String> first;
        host.afterReport = () {
          first = Map.of(f.records.values);
          if (mode == 'close') c.dispose();
          if (mode == 'stop') c.cancel();
        };
        await c.verify(approved: true);
        final store = CandidateVerificationStore(f.records, project.id);
        final run = store.load().runs.single;
        expect(host.verifications, 1);
        expect(published.join(), isNot(contains(_privateDiagnostic)));
        for (final records in [first, f.records.values]) {
          for (final key in [store.key, store.candidateKey]) {
            expect(records[key]!, isNot(contains(_privateDiagnostic)));
          }
        }
        expect(run.snapshot.error, contains('working output retained'));
        expect(run.snapshot.failedOperation, 'test');
        expect(run.snapshot.pendingOperation, pending ? 'test' : '');
        expect(run.snapshot.steps.single.output, 'resolved');
        expect(run.finished, !pending && mode != 'close');
        if (mode == 'stop') expect(store.stopRequestFor(run), isNotNull);
        expect(c.canPromote, isFalse);
        retainedOutputs(before, f.records.values);
      },
    );
  }

  for (final timedOut in [false, true]) {
    test(
      'candidate preserves command evidence and guidance timeout=$timedOut',
      () async {
        final f = await seed();
        final exit = GenerationStep(
          operation: 'test',
          exitCode: timedOut ? 0 : 65,
          timedOut: timedOut,
          output: 'test diagnostic',
        );
        final c = owner(
          f.records,
          f.basis,
          _FailedVerificationHost(exit: exit),
        );
        addTearDown(c.dispose);
        await c.verify(approved: true);
        final saved = c.history.single.snapshot;
        expect(saved.steps.last.toJson(), exit.toJson());
        expect(saved.error, 'Inspect the test output.');
        expect(c.result.toJson(), saved.toJson());
        expect(c.canPromote, isFalse);
      },
    );
  }

  for (final change in ['withdrawn', 'unreadable']) {
    test('stale promotion reports $change Plan without publishing', () async {
      final f = await seed(), host = SuppliedHost();
      var publications = 0;
      final c = owner(
        f.records,
        f.basis,
        host,
        ready: true,
        publish: (_, _, _) async {
          publications++;
          return Uri.parse('http://127.0.0.1:123/supplied/');
        },
      );
      addTearDown(c.dispose);
      expect(c.canPromote, isTrue);
      final ready = c.result;
      final key = 'studio.planApproval.v1.${project.id}';
      expect(f.records.values[key], isNotNull);
      if (change == 'withdrawn') {
        f.records.values.remove(key);
      } else {
        f.records.values[key] = _privateDiagnostic;
      }
      final before = Map.of(f.records.values);
      var updates = 0;
      c.addListener(() {
        updates++;
        expect(c.busy, isFalse);
        expect(c.promoting, isFalse);
      });
      expect(await c.promote(approved: false), isFalse);
      expect(updates, 0);
      expect(c.error, isNull);
      expect(await c.promote(approved: true), isFalse);
      expect(updates, 1);
      expect(c.canPromote, isFalse);
      expect(c.error, contains('Plan'));
      expect(c.error, contains('working output'));
      expect(c.error, isNot(contains(_privateDiagnostic)));
      expect(c.promoted, isFalse);
      expect(c.result, same(ready));
      expect(await c.promote(approved: true), isFalse);
      expect(updates, 1);
      expect(publications, 0);
      expect(f.records.values, before);
      expect(host.verifications, 0);
      expect(host.disposals, 0);
    });
  }

  test('an obsolete promotion tap cannot publish after disposal', () async {
    final f = await seed(), host = SuppliedHost();
    final c = owner(f.records, f.basis, host, ready: true);
    expect(c.canPromote, isTrue);
    c.dispose();
    expect(await c.promote(approved: true), isFalse);
    expect(c.error, isNull);
    expect(host.disposals, 1);
  });

  test(
    'declined verification and promotion do not dispatch or write',
    () async {
      final f = await seed(), host = SuppliedHost();
      final c = owner(f.records, f.basis, host, ready: true);
      final before = Map.of(f.records.values);
      await c.verify(approved: false);
      expect(await c.promote(approved: false), false);
      expect(host.verifications, 0);
      expect(host.unexpected, 0);
      expect(f.records.values, before);
      c.dispose();
    },
  );
  test(
    'unsupported supplied host retains records and exposes refusal',
    () async {
      final f = await seed(), host = UnsupportedHost();
      final c = owner(f.records, f.basis, host);
      final before = Map.of(f.records.values);
      await c.verify(approved: true);
      expect(c.error, SourceCandidateController.verificationUnavailable);
      expect(host.verifications, 0);
      expect(f.records.values, before);
      c.dispose();
    },
  );
  test(
    'supplied verification failure retains working and unrelated records',
    () async {
      final f = await seed(), host = SuppliedHost();
      final c = owner(f.records, f.basis, host);
      final before = Map.of(f.records.values);
      await c.verify(approved: true);
      expect(host.verifications, 1);
      expect(host.unexpected, 0);
      expect(c.busy, false);
      expect(c.error, isNotNull);
      expect(c.history, isNotEmpty);
      retainedOutputs(before, f.records.values);
      c.dispose();
    },
  );
  test('pending original verification Stop prevents second dispatch', () async {
    final f = await seed(),
        host = SuppliedHost()..verification = Completer<void>();
    final c = owner(f.records, f.basis, host);
    final before = Map.of(f.records.values);
    final pending = c.verify(approved: true);
    while (host.verifications == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    c.cancel();
    await c.verify(approved: true);
    expect(host.verifications, 1);
    expect(host.cancellations, 1);
    host.verification!.complete();
    await pending;
    expect(c.busy, false);
    expect(c.error, contains('stopped'));
    retainedOutputs(before, f.records.values);
    c.dispose();
  });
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
  test(
    'original approval refusal prevents verification after context change',
    () async {
      final f = await seed(), host = SuppliedHost();
      final c = owner(f.records, f.basis, host);
      f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
      final before = Map.of(f.records.values);
      await c.verify(approved: true);
      expect(host.verifications, 0);
      expect(f.records.values, before);
      expect(c.canPromote, false);
      c.dispose();
    },
  );
  test(
    'withdrawn original working context refuses dispatch without writes',
    () async {
      final f = await seed(), host = SuppliedHost();
      var current = true;
      final c = SourceCandidateController(
        project: project,
        candidate: f.basis.prepared,
        evidence: f.basis.evidence,
        records: f.records,
        host: host,
        requireWorking: () {
          if (!current) throw StateError('working context withdrawn');
        },
        publish: (_, _, _) async => throw StateError('unexpected publication'),
      );
      current = false;
      final before = Map.of(f.records.values);
      await c.verify(approved: true);
      expect(host.verifications, 0);
      expect(host.unexpected, 0);
      expect(f.records.values, before);
      expect(c.canPromote, false);
      c.dispose();
    },
  );
}
