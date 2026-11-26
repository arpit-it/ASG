// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/html_reviewed_preview_controller.dart';
import 'package:asg/controllers/html_reviewed_operation_plan_controller.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/services/html/html_reviewed_plan_consent_store.dart';
import 'package:asg/services/html/html_approved_preview_observation_store.dart';
import 'package:asg/services/html/html_reviewed_plan_preview.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/html_reviewed_operation_plan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;
import 'html_reviewed_plan_preview_test.dart' as h;
import 'html_reviewed_preview_test.dart' as p;
import 'html_reviewed_operation_plan_controller_test.dart' as c;
import 'html_reviewed_operation_plan_screen_test.dart' as v;

class ReentrantChecker extends h.Checker {
  void Function()? onSupported;
  @override
  bool get supported {
    final callback = onSupported;
    onSupported = null;
    callback?.call();
    return super.supported;
  }
}

class Preview extends p.Preview {
  Completer<void>? stopGate;
  void Function()? onStop;
  @override
  Future<void> stop() async {
    stops++;
    onStop?.call();
    await stopGate?.future;
    if (failStop) throw StateError('cleanup failed');
  }
}

Future<String> approve(HtmlReviewedPlanConsentStore s) async => (await s.save(
  HtmlReviewedOperationPlan.contract,
  approved: true,
  authorize: () {},
)).encode();
HtmlReviewedPlanPreview host(
  HtmlReviewedPlanConsentStore s,
  String pinned,
  p.Preview preview, {
  h.Checker? checker,
}) => HtmlReviewedPlanPreview(
  store: s,
  pinned: pinned,
  runner: HtmlReviewedRunner(checker: checker ?? h.Checker(), preview: preview),
);
Future<Uri> start(
  HtmlReviewedPlanPreview owner,
  HtmlReviewedPlanConsentStore s,
) => owner.start(
  directory: s.saved.directory,
  proposal: s.saved.proposal,
  authorizeRead: () {},
);
HtmlReviewedPreviewController child(
  HtmlReviewedPlanPreview owner,
  HtmlReviewedPlanConsentStore s,
) => HtmlReviewedPreviewController(
  proposal: s.saved.proposal,
  directory: s.saved.directory,
  authorizeSource: () {},
  preview: owner,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'disposed failed cleanup retains owner and prevents replacement dispatch',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = Preview();
      h.complete(preview);
      final old = host(s, pinned, preview);
      final screen = child(old, s);
      await screen.confirm();
      preview.failStop = true;
      screen.dispose();
      await Future<void>.delayed(Duration.zero);
      final next = Preview();
      h.complete(next);
      final checker = h.Checker();
      final replacement = host(s, pinned, next, checker: checker);
      await expectLater(start(replacement, s), throwsStateError);
      expect(checker.calls, 0);
      expect(next.starts, 0);
      expect(HtmlReviewedPlanPreview.retainedFor(s), same(old));
      expect(old.cleanupFailed, true);
      preview.failStop = false;
      await old.stop();
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
      await start(replacement, s);
      await replacement.stop();
    },
  );
  test(
    'running owner is exclusive even when another review can be prepared',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final first = Preview();
      h.complete(first);
      final old = host(s, pinned, first);
      await start(old, s);
      final review = c.consentOwner(s);
      review.review(HtmlReviewedOperationPlan.contract);
      expect(review.prepareApprovedPreview(), isNotNull);
      final next = Preview();
      h.complete(next);
      await expectLater(start(host(s, pinned, next), s), throwsStateError);
      expect(next.starts, 0);
      review.dispose();
      await old.stop();
    },
  );
  test(
    'disposed pending identity remains owned until source request settles',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final checker = h.Checker()..gate = Completer();
      final preview = Preview();
      final old = host(s, pinned, preview, checker: checker);
      final screen = child(old, s);
      final pending = screen.confirm();
      screen.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(HtmlReviewedPlanPreview.retainedFor(s), same(old));
      final next = Preview();
      h.complete(next);
      final replacement = host(s, pinned, next);
      await expectLater(start(replacement, s), throwsStateError);
      expect(next.starts, 0);
      checker.gate!.complete();
      await pending;
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
      await start(replacement, s);
      await replacement.stop();
    },
  );
  test(
    'Stop before pending host startup settles blocks a new owner until return',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = Preview();
      final old = host(s, pinned, preview);
      final pending = expectLater(start(old, s), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      expect(preview.starts, 1);
      await old.stop();
      final next = Preview();
      h.complete(next);
      final replacement = host(s, pinned, next);
      await expectLater(start(replacement, s), throwsStateError);
      preview.pending.complete(Uri.parse('http://127.0.0.1:123/old/'));
      await pending;
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
      await start(replacement, s);
      await replacement.stop();
    },
  );
  test(
    'pending browser request retains owner after host Stop until it settles',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = Preview();
      h.complete(preview);
      preview.pendingOpen = Completer();
      final old = host(s, pinned, preview);
      await start(old, s);
      final opening = expectLater(old.open(), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      await old.stop();
      final next = Preview();
      h.complete(next);
      final replacement = host(s, pinned, next);
      await expectLater(start(replacement, s), throwsStateError);
      expect(HtmlReviewedPlanPreview.retainedFor(s), same(old));
      preview.pendingOpen!.complete();
      await opening;
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
      await start(replacement, s);
      await replacement.stop();
    },
  );
  test(
    'cleanup request is reserved before reentrant stop or start callback',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = Preview();
      h.complete(preview);
      final old = host(s, pinned, preview);
      await start(old, s);
      Future<void>? nested, refused;
      preview.onStop = () {
        nested = old.stop();
        refused = expectLater(start(old, s), throwsStateError);
      };
      final stopping = old.stop();
      await stopping;
      await refused;
      expect(identical(stopping, nested), true);
      expect(preview.stops, 1);
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
    },
  );
  test('stale owner cleanup cannot clear or stop a replacement', () async {
    final records = f.Records();
    final s = await g.fixture(records);
    final pinned = await approve(s);
    final first = Preview();
    h.complete(first);
    final old = host(s, pinned, first);
    await start(old, s);
    await old.stop();
    final next = Preview();
    h.complete(next);
    final replacement = host(s, pinned, next);
    await start(replacement, s);
    await old.stop();
    expect(HtmlReviewedPlanPreview.retainedFor(s), same(replacement));
    expect(next.stops, 0);
    await expectLater(start(old, s), throwsStateError);
    await replacement.stop();
  });
  test(
    'replacement owner cleanup cannot reach a different storage session',
    () async {
      final a = await g.fixture(f.Records());
      final b = await g.fixture(f.Records());
      final pa = await approve(a);
      final pb = await approve(b);
      final first = Preview();
      h.complete(first);
      final old = host(a, pa, first);
      await start(old, a);
      final next = Preview();
      h.complete(next);
      final other = host(b, pb, next);
      await start(other, b);
      expect(HtmlReviewedPlanPreview.retainedFor(a), same(old));
      expect(HtmlReviewedPlanPreview.retainedFor(b), same(other));
      await old.stop();
      expect(next.stops, 0);
      await other.stop();
    },
  );
  test('revoked consent still permits explicit retained cleanup without record writes', () async {
    final records = f.Records();
    final s = await g.fixture(records);
    final pinned = await approve(s);
    final preview = Preview();
    h.complete(preview);
    final old = host(s, pinned, preview);
    await start(old, s);
    preview.failStop = true;
    await expectLater(old.stop(), throwsStateError);
    await s.save(
      HtmlReviewedOperationPlan.contract,
      approved: false,
      authorize: () {},
    );
    final before = Map.of(records.values);
    final review = c.consentOwner(s);
    expect(review.retainedPreviewStatus, contains('cleanup failed'));
    expect(review.prepareApprovedPreview(), isNull);
    await review.cleanupRetainedPreview();
    expect(review.previewCleanupNotice, contains('cleanup failed'));
    preview.failStop = false;
    await review.cleanupRetainedPreview();
    expect(review.retainedPreviewStatus, isNull);
    expect(review.previewCleanupNotice, contains('cleanup completed'));
    expect(records.values, before);
    review.dispose();
    final next = Preview();
    h.complete(next);
    await expectLater(start(host(s, pinned, next), s), throwsStateError);
    expect(next.starts, 0);
  });
  test('cleanup deadline and disposal retain pending owner and exclude duplicate requests', () async {
    final records = f.Records();
    final s = await g.fixture(records);
    final pinned = await approve(s);
    final preview = Preview();
    h.complete(preview);
    final old = host(s, pinned, preview);
    await start(old, s);
    preview.stopGate = Completer();
    final review = HtmlReviewedOperationPlanController(
      saved: s.saved,
      projectName: s.project.name,
      requirements: RequirementsStore(records),
      authorizeSource: () {},
      consentStore: s,
      decisionDeadline: const Duration(milliseconds: 10),
    );
    final stopping = review.cleanupRetainedPreview();
    await review.cleanupRetainedPreview();
    expect(preview.stops, 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(review.cleaningPreview, true);
    expect(review.previewCleanupNotice, contains('deadline'));
    expect(HtmlReviewedPlanPreview.retainedFor(s), same(old));
    review.dispose();
    preview.stopGate!.complete();
    await stopping;
    expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
  });
  for (final narrow in [false, true]) {
    testWidgets(
      'reopened recovery UI is metadata only and explicitly cleans revoked owner narrow=$narrow',
      (tester) async {
        tester.view.physicalSize = Size(narrow ? 320 : 1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = f.Records();
        final s = await g.fixture(records);
        final pinned = await approve(s);
        final preview = Preview();
        h.complete(preview);
        final old = host(s, pinned, preview);
        await start(old, s);
        preview.failStop = true;
        await expectLater(old.stop(), throwsStateError);
        await s.save(
          HtmlReviewedOperationPlan.contract,
          approved: false,
          authorize: () {},
        );
        final before = Map.of(records.values);
        final stops = preview.stops;
        final review = c.consentOwner(s);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
              child: child!,
            ),
            home: HtmlReviewedOperationPlanScreen(controller: review),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('earlier approved preview cleanup failed'),
          findsOneWidget,
        );
        expect(preview.stops, stops);
        expect(records.values, before);
        expect(tester.takeException(), isNull);
        preview.failStop = false;
        await v.tapConsent(tester, 'Retry retained preview cleanup');
        expect(review.retainedPreviewStatus, isNull);
        expect(
          find.textContaining('Retained preview cleanup completed'),
          findsOneWidget,
        );
        expect(records.values, before);
        expect(preview.starts, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  test(
    'reentrant support callback cannot acquire the same owner twice',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = Preview();
      h.complete(preview);
      final checker = ReentrantChecker();
      final old = host(s, pinned, preview, checker: checker);
      Future<Uri>? nested;
      checker.onSupported = () {
        nested = start(old, s);
      };
      await expectLater(start(old, s), throwsStateError);
      await nested;
      expect(preview.starts, 1);
      expect(HtmlReviewedPlanPreview.retainedFor(s), same(old));
      await old.stop();
    },
  );
  test(
    'cleanup remains owned after a notification disposes its controller',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = Preview();
      h.complete(preview);
      final old = host(s, pinned, preview);
      await start(old, s);
      final review = c.consentOwner(s);
      review.addListener(() {
        if (review.cleaningPreview) review.dispose();
      });
      await review.cleanupRetainedPreview();
      expect(preview.stops, 1);
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
    },
  );
  test(
    'pending observation write retains the owner across replacement screens',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = Preview();
      h.complete(preview);
      final old = HtmlReviewedPlanPreview(
        store: s,
        pinned: pinned,
        observations: HtmlApprovedPreviewObservationStore(s),
        runner: HtmlReviewedRunner(checker: h.Checker(), preview: preview),
      );
      records.gate = Completer();
      final pending = expectLater(start(old, s), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      expect(HtmlApprovedPreviewObservationStore(s).isSaving, true);
      final review = c.consentOwner(s);
      await review.cleanupRetainedPreview();
      expect(review.previewCleanupNotice, contains('still settling'));
      final next = Preview();
      h.complete(next);
      final replacement = host(s, pinned, next);
      await expectLater(start(replacement, s), throwsStateError);
      expect(next.starts, 0);
      records.gate!.complete();
      await pending;
      records.gate = null;
      expect(HtmlReviewedPlanPreview.retainedFor(s), isNull);
      review.dispose();
      await start(replacement, s);
      await replacement.stop();
    },
  );
}
