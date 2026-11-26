// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/controllers/html_reviewed_operation_plan_controller.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;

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
void main() {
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
}
