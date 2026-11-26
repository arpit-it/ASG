// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/models/html/html_approved_preview_attempt.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/services/html/html_approved_preview_attempt_store.dart';
import 'package:asg/services/html/html_approved_preview_observation_store.dart';
import 'package:asg/services/html/html_reviewed_plan_preview.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/views/html_reviewed_operation_plan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_approved_preview_observation_test.dart' as o;
import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;
import 'html_reviewed_plan_preview_test.dart' as h;
import 'html_reviewed_preview_test.dart' as p;
import 'html_reviewed_operation_plan_controller_test.dart' as c;
import 'html_approved_preview_retained_owner_test.dart' as t;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final failCheck in [false, true]) {
    test(
      'attempt reserved before identity and records ${failCheck ? 'failure' : 'observed startup'}',
      () async {
        final r = f.Records();
        final s = await g.fixture(r);
        final pin = await o.approve(s);
        final attempts = HtmlApprovedPreviewAttemptStore(s);
        final checker = h.Checker()..invalid = failCheck;
        final preview = p.Preview();
        h.complete(preview);
        checker.onCheck = () =>
            expect(attempts.read()!.status, HtmlPreviewAttemptStatus.reserved);
        final host = HtmlReviewedPlanPreview(
          store: s,
          pinned: pin,
          attempts: attempts,
          observations: HtmlApprovedPreviewObservationStore(s),
          runner: HtmlReviewedRunner(checker: checker, preview: preview),
        );
        if (failCheck) {
          await expectLater(o.start(host, s), throwsStateError);
          expect(preview.starts, 0);
        } else {
          await o.start(host, s);
          expect(preview.starts, 1);
          await host.stop();
        }
        expect(
          attempts.read()!.status,
          failCheck
              ? HtmlPreviewAttemptStatus.failed
              : HtmlPreviewAttemptStatus.startupObserved,
        );
        expect(attempts.read()!.finished, isNotNull);
      },
    );
  }
  test(
    'failed reservation dispatches nothing and retains corrupt attempt bytes',
    () async {
      final r = f.Records();
      final s = await g.fixture(r);
      final pin = await o.approve(s);
      final attempts = HtmlApprovedPreviewAttemptStore(s);
      r.values[attempts.key] = 'broken';
      final checker = h.Checker();
      final preview = p.Preview();
      final host = HtmlReviewedPlanPreview(
        store: s,
        pinned: pin,
        attempts: attempts,
        runner: HtmlReviewedRunner(checker: checker, preview: preview),
      );
      await expectLater(o.start(host, s), throwsFormatException);
      expect(checker.calls, 0);
      expect(preview.starts, 0);
      expect(r.values[attempts.key], 'broken');
    },
  );
  for (final afterCommit in [false, true]) {
    test(
      'Stop during reservation retains owner and prevents dispatch afterCommit=$afterCommit',
      () async {
        final r = f.Records();
        final s = await g.fixture(r);
        final pin = await o.approve(s);
        final attempts = HtmlApprovedPreviewAttemptStore(s);
        final checker = h.Checker();
        final preview = p.Preview();
        final host = HtmlReviewedPlanPreview(
          store: s,
          pinned: pin,
          attempts: attempts,
          runner: HtmlReviewedRunner(checker: checker, preview: preview),
        );
        r.gate = Completer<void>();
        if (afterCommit) {
          r.afterCommit = () => unawaited(host.stop());
        }
        final pending = expectLater(o.start(host, s), throwsStateError);
        expect(HtmlReviewedPlanPreview.retainedFor(s), same(host));
        if (!afterCommit) {
          await host.stop();
        }
        expect(HtmlReviewedPlanPreview.retainedFor(s), same(host));
        r.gate!.complete();
        await pending;
        expect(checker.calls, 0);
        expect(preview.starts, 0);
        expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
        expect(
          attempts.read()?.status,
          afterCommit ? HtmlPreviewAttemptStatus.reserved : null,
        );
      },
    );
  }
  test('revocation during pending identity records interruption without changing last success', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final history = HtmlApprovedPreviewObservationStore(s);
    await history.save(
      pin,
      files: s.saved.proposal.files.length,
      bytes: o.bytes(s),
      authorize: () {},
    );
    final success = history.read()!.encode();
    final attempts = HtmlApprovedPreviewAttemptStore(s);
    final checker = h.Checker()..gate = Completer<void>();
    final preview = p.Preview();
    final host = HtmlReviewedPlanPreview(
      store: s,
      pinned: pin,
      attempts: attempts,
      observations: history,
      runner: HtmlReviewedRunner(checker: checker, preview: preview),
    );
    final pending = expectLater(o.start(host, s), throwsStateError);
    await Future<void>.delayed(Duration.zero);
    await s.save(
      HtmlReviewedOperationPlan.contract,
      approved: false,
      authorize: () {},
    );
    await host.stop();
    checker.gate!.complete();
    await pending;
    expect(attempts.read()!.status, HtmlPreviewAttemptStatus.interrupted);
    expect(history.read()!.encode(), success);
    expect(preview.starts, 0);
  });
  test(
    'startup failure records its phase and cleanup failure retains the owner',
    () async {
      final r = f.Records();
      final s = await g.fixture(r);
      final pin = await o.approve(s);
      final attempts = HtmlApprovedPreviewAttemptStore(s);
      final preview = p.Preview()..failStop = true;
      final host = HtmlReviewedPlanPreview(
        store: s,
        pinned: pin,
        attempts: attempts,
        runner: HtmlReviewedRunner(checker: h.Checker(), preview: preview),
      );
      final pending = expectLater(o.start(host, s), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      expect(preview.starts, 1);
      preview.pending.completeError(StateError('fixture startup failure'));
      await pending;
      expect(attempts.read()!.status, HtmlPreviewAttemptStatus.failed);
      expect(attempts.read()!.phase, HtmlPreviewAttemptPhase.preview);
      expect(HtmlReviewedPlanPreview.retainedFor(s), same(host));
      preview.failStop = false;
      await host.stop();
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
    },
  );
  test('pending terminal write remains owned through Stop; durable startup stays historical', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final attempts = HtmlApprovedPreviewAttemptStore(s);
    final observation = HtmlApprovedPreviewObservationStore(s);
    final preview = p.Preview();
    h.complete(preview);
    final host = HtmlReviewedPlanPreview(
      store: s,
      pinned: pin,
      attempts: attempts,
      observations: observation,
      runner: HtmlReviewedRunner(checker: h.Checker(), preview: preview),
    );
    r.afterCommit = () {
      if (r.values.containsKey(observation.key)) {
        r.gate = Completer<void>();
        r.afterCommit = null;
      }
    };
    final pending = expectLater(o.start(host, s), throwsStateError);
    for (var i = 0; i < 20 && !attempts.isSaving; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    // Reservation also uses the writer flag; wait for successful-start history.
    for (var i = 0; i < 20 && r.gate == null; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(r.gate, isNotNull);
    expect(attempts.isSaving, true);
    await host.stop();
    expect(HtmlReviewedPlanPreview.retainedFor(s), same(host));
    r.gate!.complete();
    await pending;
    expect(attempts.read()!.status, HtmlPreviewAttemptStatus.startupObserved);
    expect(observation.read(), isNotNull);
    expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
  });
  test(
    'after-commit reservation error never reaches source or preview dispatch',
    () async {
      final r = f.Records();
      final s = await g.fixture(r);
      final pin = await o.approve(s);
      final attempts = HtmlApprovedPreviewAttemptStore(s);
      final checker = h.Checker();
      final preview = p.Preview();
      r.afterCommit = () => throw StateError('fixture uncertain commit');
      final host = HtmlReviewedPlanPreview(
        store: s,
        pinned: pin,
        attempts: attempts,
        runner: HtmlReviewedRunner(checker: checker, preview: preview),
      );
      await expectLater(o.start(host, s), throwsStateError);
      expect(checker.calls, 0);
      expect(preview.starts, 0);
      expect(attempts.read()!.status, HtmlPreviewAttemptStatus.reserved);
    },
  );
  test(
    'disposed controller cannot dispatch after pending reservation settles',
    () async {
      final r = f.Records();
      final s = await g.fixture(r);
      final pin = await o.approve(s);
      final attempts = HtmlApprovedPreviewAttemptStore(s);
      final checker = h.Checker();
      final preview = p.Preview();
      final host = HtmlReviewedPlanPreview(
        store: s,
        pinned: pin,
        attempts: attempts,
        runner: HtmlReviewedRunner(checker: checker, preview: preview),
      );
      r.gate = Completer<void>();
      final screen = t.child(host, s);
      final pending = screen.confirm();
      screen.dispose();
      expect(HtmlReviewedPlanPreview.retainedFor(s), same(host));
      r.gate!.complete();
      await pending;
      expect(checker.calls, 0);
      expect(preview.starts, 0);
      expect(screen.url, isNull);
      expect(attempts.read(), isNull);
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
    },
  );
  test('terminal commit error keeps truthful committed bytes and stops owned preview', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final attempts = HtmlApprovedPreviewAttemptStore(s);
    final preview = p.Preview();
    h.complete(preview);
    final host = HtmlReviewedPlanPreview(
      store: s,
      pinned: pin,
      attempts: attempts,
      runner: HtmlReviewedRunner(checker: h.Checker(), preview: preview),
    );
    r.afterCommit = () {
      if (attempts.read()?.status == HtmlPreviewAttemptStatus.startupObserved) {
        throw StateError('fixture postcommit error');
      }
    };
    await expectLater(o.start(host, s), throwsStateError);
    expect(preview.stops, greaterThan(0));
    expect(attempts.read()!.status, HtmlPreviewAttemptStatus.startupObserved);
    expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
  });
  for (final narrow in [false, true]) {
    testWidgets(
      'unknown reserved history is metadata only after reopen narrow=$narrow',
      (tester) async {
        tester.view.physicalSize = Size(narrow ? 320 : 1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final r = f.Records();
        final s = await g.fixture(r);
        final pin = await o.approve(s);
        await HtmlApprovedPreviewAttemptStore(s).reserve(pin, () {});
        final before = Map.of(r.values);
        final owner = c.consentOwner(s);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
              child: child!,
            ),
            home: HtmlReviewedOperationPlanScreen(controller: owner),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('outcome unknown; no completion was recorded'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        expect(r.values, before);
        owner.review(HtmlReviewedOperationPlan.contract);
        final session = owner.prepareApprovedPreview();
        expect(
          (session!.preview as HtmlReviewedPlanPreview).attempts,
          isNotNull,
        );
        expect(r.values, before);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
