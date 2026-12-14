// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/services/html/html_reviewed_plan_preview.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Only inspected in-memory store/data helpers, never mixed native test mains.
import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;
import 'html_reviewed_operation_plan_controller_test.dart' as c;
import 'html_reviewed_plan_preview_test.dart' as h;
import 'html_approved_preview_retained_owner_test.dart' as r;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final action in ['edit', 'review', 'decisionBusy', 'decisionFinal']) {
    test(
      '$action notification retirement preserves decision boundaries',
      () async {
        final records = f.Records();
        // Use one exact supplied storage identity throughout this controller.
        final consent = await g.fixture(records);
        final owner = c.consentOwner(consent);
        owner.review(HtmlReviewedOperationPlan.contract);
        final before = Map.of(records.values);
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          owner.addListener(() {
            if (owner.busy) sawBusy = true;
            if (action == 'decisionBusy'
                ? owner.busy
                : action == 'decisionFinal'
                ? sawBusy && !owner.busy
                : true) {
              owner.dispose();
            }
          });
          if (action == 'edit') {
            owner.invalidate();
          } else if (action == 'review') {
            owner.review(HtmlReviewedOperationPlan.contract);
          } else {
            await owner.saveDecision(approved: true);
          }
          expect(errors, isEmpty);
          expect(owner.isDisposed, true);
          expect(owner.plan, null);
          expect(owner.prepareApprovedPreview(), null);
          if (action == 'decisionFinal') {
            expect(consent.read()!.approved, true);
            expect(records.values, {
              ...before,
              consent.key: consent.read()!.encode(),
            });
          } else {
            expect(records.values, before);
          }
          final settled = Map.of(records.values);
          owner.review(HtmlReviewedOperationPlan.contract);
          owner.invalidate();
          await owner.saveDecision(approved: true);
          expect(records.values, settled);
        } finally {
          FlutterError.onError = old;
          owner.dispose();
        }
      },
    );
  }
  for (final finalNotification in [false, true]) {
    test(
      'retained cleanup ${finalNotification ? 'final' : 'busy'} retirement preserves original owner until settlement',
      () async {
        final records = f.Records();
        final store = await g.fixture(records);
        final actualPinned = await r.approve(store);
        final preview = r.Preview();
        h.complete(preview);
        final retained = r.host(store, actualPinned, preview);
        await r.start(retained, store);
        preview.stopGate = Completer<void>();
        final owner = c.consentOwner(
          store,
          deadline: const Duration(milliseconds: 10),
        );
        final before = Map.of(records.values),
            errors = <FlutterErrorDetails>[],
            old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          owner.addListener(() {
            if (owner.cleaningPreview) sawBusy = true;
            if (finalNotification
                ? sawBusy && !owner.cleaningPreview
                : owner.cleaningPreview) {
              owner.dispose();
            }
          });
          final pending = owner.cleanupRetainedPreview();
          await Future<void>.delayed(Duration.zero);
          expect(HtmlReviewedPlanPreview.retainedFor(store), same(retained));
          expect(preview.stops, 1);
          expect(preview.opens, 0);
          preview.stopGate!.complete();
          await pending;
          expect(errors, isEmpty);
          expect(owner.isDisposed, true);
          expect(HtmlReviewedPlanPreview.retainedFor(store), null);
          expect(records.values, before);
          expect(preview.starts, 1);
          expect(preview.stops, 1);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(errors, isEmpty);
        } finally {
          FlutterError.onError = old;
          owner.dispose();
          if (!preview.stopGate!.isCompleted) preview.stopGate!.complete();
          await retained.stop();
        }
      },
    );
  }
}
