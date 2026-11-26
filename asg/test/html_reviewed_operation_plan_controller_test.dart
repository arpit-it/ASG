// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/models/html/html_approved_preview_attempt.dart';
import 'package:asg/services/html/html_approved_preview_attempt_store.dart';

import 'html_approved_preview_observation_test.dart' as o;

import 'package:asg/controllers/html_reviewed_operation_plan_controller.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;
import 'html_reviewed_preview_test.dart' as p;

import 'package:asg/services/html/html_reviewed_plan_consent_store.dart';
import 'package:asg/services/html/html_reviewed_preview.dart';

class Store extends RequirementsStore {
  Store(super.records);
  RequirementsBoard value = RequirementsBoard();
  void Function()? onLoad;
  @override
  RequirementsBoard load(String id) {
    final action = onLoad;
    onLoad = null;
    action?.call();
    return value;
  }
}

HtmlReviewedOperationPlanController owner(
  Store store, {
  void Function()? authorize,
}) => HtmlReviewedOperationPlanController(
  saved: f.saved(),
  projectName: 'Reviewed',
  requirements: store,
  authorizeSource: authorize ?? () {},
);
HtmlReviewedOperationPlanController consentOwner(
  HtmlReviewedPlanConsentStore store, {
  Duration deadline = const Duration(seconds: 10),
  RequirementsStore? requirements,
  HtmlReviewedPreview Function(String)? previewFactory,
}) => HtmlReviewedOperationPlanController(
  saved: store.saved,
  projectName: store.project.name,
  requirements: requirements ?? RequirementsStore(store.records),
  authorizeSource: () {},
  consentStore: store,
  previewFactory: previewFactory,
  decisionDeadline: deadline,
);
void blockDecisionDeadline() {
  final elapsed = Stopwatch()..start();
  while (elapsed.elapsedMilliseconds < 600) {}
}

void main() {
  test('retained attempt summary stays historical and corrupt history preserves bytes', () async {
    final records = f.Records();
    final consent = await g.fixture(records);
    final pin = await o.approve(consent);
    final first = HtmlApprovedPreviewAttemptStore(consent);
    await first.reserve(pin, () {});
    final second = HtmlApprovedPreviewAttemptStore(consent);
    final handle = await second.reserve(pin, () {});
    await second.finish(
      handle,
      status: HtmlPreviewAttemptStatus.failed,
      phase: HtmlPreviewAttemptPhase.identity,
    );
    final controller = consentOwner(consent);
    final before = Map.of(records.values);
    expect(controller.attemptStatus, contains('Retained attempts: 2'));
    expect(controller.attemptStatus, contains('outcome unknown'));
    expect(controller.attemptStatus, contains('No resume authority'));
    expect(records.values, before);
    records.values[second.journalKey] = 'corrupt';
    final corrupt = Map.of(records.values);
    expect(controller.attemptStatus, contains('unavailable or changed'));
    expect(records.values, corrupt);
    controller.dispose();
  });
  test('opening has no effects; explicit review binds complete metadata without writes', () {
    final records = f.Records();
    final store = Store(records);
    var reads = 0;
    final c = owner(store, authorize: () => reads++);
    expect(reads, 0);
    expect(c.plan, isNull);
    c.review(HtmlReviewedOperationPlan.contract);
    expect(c.plan, isNotNull);
    expect(c.boardRevision, 0);
    expect(records.values, isEmpty);
    expect(records.commits, 0);
    c.dispose();
  });
  test('same-revision board content change invalidates a displayed review', () {
    final store = Store(f.Records());
    final c = owner(store);
    c.review(HtmlReviewedOperationPlan.contract);
    expect(c.plan, isNotNull);
    store.value = RequirementsBoard(
      requirements: [
        ProjectRequirement(id: 'R1', title: 'Changed', acceptance: 'New'),
      ],
    );
    expect(c.plan, isNull);
    expect(c.error, contains('changed'));
    c.review(HtmlReviewedOperationPlan.contract);
    expect(c.plan, isNotNull);
    c.dispose();
  });
  test('stale registration and input edits revoke review without granting authority', () {
    var fresh = true;
    final c = owner(
      Store(f.Records()),
      authorize: () {
        if (!fresh) throw StateError('stale');
      },
    );
    c.review(HtmlReviewedOperationPlan.contract);
    expect(c.plan, isNotNull);
    fresh = false;
    c.recheck();
    expect(c.plan, isNull);
    expect(c.error, isNotNull);
    fresh = true;
    c.review(HtmlReviewedOperationPlan.contract);
    c.invalidate();
    expect(c.plan, isNull);
    expect(c.boardRevision, isNull);
    c.dispose();
  });
  for (final action in ['dispose', 'invalidate']) {
    test('metadata load reentrant $action refuses stale publication', () {
      final store = Store(f.Records());
      late HtmlReviewedOperationPlanController c;
      c = owner(store);
      store.onLoad = () {
        if (action == 'dispose') {
          c.dispose();
        } else {
          c.invalidate();
        }
      };
      c.review(HtmlReviewedOperationPlan.contract);
      expect(c.plan, isNull);
      if (!c.isDisposed) c.dispose();
    });
  }
  test('malformed and oversized complete board refuse without modifying stored bytes', () {
    final records = f.Records()
      ..values[RequirementsStore.key(f.saved().projectId)] = 'broken';
    final c = HtmlReviewedOperationPlanController(
      saved: f.saved(),
      projectName: 'Reviewed',
      requirements: RequirementsStore(records),
      authorizeSource: () {},
    );
    c.review(HtmlReviewedOperationPlan.contract);
    expect(c.plan, isNull);
    expect(records.values.values, ['broken']);
    c.dispose();
    final store = Store(f.Records())
      ..value = RequirementsBoard(
        requirements: List.generate(
          20,
          (i) => ProjectRequirement(
            id: 'R$i',
            title: 'Requirement$i',
            acceptance: 'x' * 1000,
          ),
        ),
      );
    final large = owner(store);
    large.review(HtmlReviewedOperationPlan.contract);
    expect(large.plan, isNull);
    expect(large.error, isNotNull);
    large.dispose();
  });
  test(
    'changing board revision during parsing context never silently rebinds',
    () {
      final store = Store(f.Records());
      var calls = 0;
      final c = owner(
        store,
        authorize: () {
          calls++;
          if (calls == 3) store.value = RequirementsBoard(revision: 1);
        },
      );
      c.review(HtmlReviewedOperationPlan.contract);
      expect(c.plan, isNull);
      expect(c.error, isNotNull);
      c.dispose();
    },
  );
  test(
    'display revalidation rejects board mutation inside final source callback',
    () {
      final store = Store(f.Records());
      var mutate = false;
      var calls = 0;
      final c = owner(
        store,
        authorize: () {
          if (mutate && ++calls == 2) {
            store.value = RequirementsBoard(revision: 1);
          }
        },
      );
      c.review(HtmlReviewedOperationPlan.contract);
      expect(c.plan, isNotNull);
      mutate = true;
      expect(c.plan, isNull);
      expect(c.error, isNotNull);
      c.dispose();
    },
  );
  test('disposed review ignores later input and cannot publish', () {
    final c = owner(Store(f.Records()));
    c.dispose();
    c.review(HtmlReviewedOperationPlan.contract);
    c.invalidate();
    c.recheck();
    expect(c.plan, isNull);
  });
  test('opening and review write nothing; explicit approval alone never dispatches preview', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final preview = p.Preview();
    final c = consentOwner(store, previewFactory: (_) => preview);
    final before = Map.of(records.values);
    expect(c.decision, isNull);
    c.review(HtmlReviewedOperationPlan.contract);
    expect(records.values, before);
    await c.saveDecision(approved: true);
    expect(c.decision!.approved, true);
    expect(c.notice, contains('No source check or preview'));
    final session = c.prepareApprovedPreview()!;
    session.authorize();
    expect(preview.starts, 0);
    c.invalidate();
    expect(c.decision, isNull);
    expect(c.decisionStatus, contains('current draft'));
    expect(session.authorize, throwsStateError);
    c.dispose();
  });
  test('reopen restores exact graph but requires fresh review before preview or revocation', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final content = '\n${HtmlReviewedOperationPlan.contract}\n';
    final c = consentOwner(store);
    c.review(content);
    await c.saveDecision(approved: true);
    c.dispose();
    final reopened = consentOwner(store, previewFactory: (_) => p.Preview());
    expect(reopened.initialContent, content);
    expect(reopened.decision!.approved, true);
    expect(reopened.prepareApprovedPreview(), isNull);
    reopened.review(content);
    await reopened.saveDecision(approved: false);
    expect(reopened.decision!.approved, false);
    expect(reopened.prepareApprovedPreview(), isNull);
    reopened.dispose();
  });
  test('Stop retains pending decision write ownership and allows retry only after settlement', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final c = consentOwner(store);
    c.review(HtmlReviewedOperationPlan.contract);
    records.gate = Completer<void>();
    final pending = c.saveDecision(approved: true);
    final commits = records.commits;
    expect(c.busy, true);
    await c.saveDecision(approved: true);
    expect(records.commits, commits);
    c.stopDecision();
    expect(c.busy, true);
    expect(c.prepareApprovedPreview(), isNull);
    records.gate!.complete();
    await pending;
    expect(c.busy, false);
    expect(store.read(), isNull);
    expect(c.error, contains('Storage has returned'));
    c.review(HtmlReviewedOperationPlan.contract);
    await c.saveDecision(approved: true);
    expect(c.decision!.approved, true);
    c.dispose();
  });
  for (final afterCommit in [false, true]) {
    test(
      'decision disposal ${afterCommit ? 'after' : 'before'} commit preserves only actually saved recovery',
      () async {
        final records = f.Records();
        final store = await g.fixture(records);
        final c = consentOwner(store);
        c.review(HtmlReviewedOperationPlan.contract);
        if (afterCommit) {
          records.afterCommit = c.dispose;
        } else {
          records.beforeCommit = c.dispose;
        }
        await c.saveDecision(approved: true);
        expect(c.isDisposed, true);
        expect(c.notice, isNull);
        expect(store.read() != null, afterCommit);
        expect(c.busy, false);
      },
    );
    test(
      'elapsed decision refuses late ${afterCommit ? 'publication' : 'commit'} while retaining committed bytes',
      () async {
        final records = f.Records();
        final store = await g.fixture(records);
        final c = consentOwner(
          store,
          deadline: const Duration(milliseconds: 250),
        );
        c.review(HtmlReviewedOperationPlan.contract);
        if (afterCommit) {
          records.afterCommit = blockDecisionDeadline;
        } else {
          records.beforeCommit = blockDecisionDeadline;
        }
        await c.saveDecision(approved: true);
        expect(c.notice, isNull);
        expect(c.error, contains('deadline'));
        expect(store.read() != null, afterCommit);
        expect(c.plan, isNull);
        expect(c.busy, false);
        c.dispose();
      },
    );
  }
  test(
    'corrupt decision is visible and cannot be silently replaced by approval',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      records.values[store.key] = 'broken';
      final c = consentOwner(store);
      expect(c.decision, isNull);
      expect(c.decisionStatus, contains('unavailable'));
      c.review(HtmlReviewedOperationPlan.contract);
      await c.saveDecision(approved: true);
      expect(c.notice, isNull);
      expect(c.error, isNotNull);
      expect(records.values[store.key], 'broken');
      c.dispose();
    },
  );
  test('another controller cannot save or preview over an unsettled decision write', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final first = consentOwner(store);
    final second = consentOwner(store, previewFactory: (_) => p.Preview());
    first.review(HtmlReviewedOperationPlan.contract);
    second.review(HtmlReviewedOperationPlan.contract);
    records.gate = Completer<void>();
    final pending = first.saveDecision(approved: true);
    final commits = records.commits;
    await second.saveDecision(approved: true);
    expect(records.commits, commits);
    expect(second.decision, isNull);
    expect(second.decisionStatus, contains('pending'));
    expect(second.prepareApprovedPreview(), isNull);
    first.stopDecision();
    records.gate!.complete();
    await pending;
    second.review(HtmlReviewedOperationPlan.contract);
    await second.saveDecision(approved: true);
    expect(second.decision!.approved, true);
    first.dispose();
    second.dispose();
  });
  test(
    'displayed fake board cannot approve a different durable board',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      final fake = Store(records)..value = RequirementsBoard(revision: 1);
      final c = consentOwner(store, requirements: fake);
      c.review(HtmlReviewedOperationPlan.contract);
      expect(c.plan, isNull);
      await c.saveDecision(approved: true);
      expect(store.read(), isNull);
      c.dispose();
    },
  );
  test(
    'preview factory reentrant invalidation prevents handoff without dispatch',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      final preview = p.Preview();
      late HtmlReviewedOperationPlanController c;
      c = consentOwner(
        store,
        previewFactory: (_) {
          c.invalidate();
          return preview;
        },
      );
      c.review(HtmlReviewedOperationPlan.contract);
      await c.saveDecision(approved: true);
      expect(c.prepareApprovedPreview(), isNull);
      expect(preview.starts, 0);
      c.dispose();
    },
  );
  testWidgets(
    'decision deadline retains pending storage ownership until completion',
    (tester) async {
      final records = f.Records();
      final store = await g.fixture(records);
      final c = consentOwner(store, deadline: const Duration(seconds: 1));
      c.review(HtmlReviewedOperationPlan.contract);
      records.gate = Completer<void>();
      final pending = c.saveDecision(approved: true);
      await tester.pump(const Duration(seconds: 2));
      expect(c.busy, true);
      expect(c.error, contains('deadline'));
      expect(c.plan, isNull);
      records.gate!.complete();
      await tester.pump();
      await pending;
      expect(c.busy, false);
      expect(store.read(), isNull);
      c.dispose();
    },
  );
}
