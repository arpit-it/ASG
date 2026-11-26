// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/html/html_reviewed_plan_preview.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/services/html/html_reviewed_source_check.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;
import 'html_reviewed_preview_test.dart' as p;

class Checker implements HtmlReviewedSourceChecker {
  @override
  bool supported = true;
  bool invalid = false;
  int calls = 0;
  Completer<void>? gate;
  void Function()? onCheck;
  @override
  Future<HtmlReviewedSourceCheck> check({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    calls++;
    await gate?.future;
    authorizeRead();
    onCheck?.call();
    return HtmlReviewedSourceCheck(
      files: proposal.files.length,
      bytes: invalid
          ? 0
          : proposal.files.values.fold<int>(
              0,
              (n, s) => n + utf8.encode(s).length,
            ),
    );
  }
}

void complete(p.Preview preview) {
  preview.pending = Completer()
    ..complete(Uri.parse('http://127.0.0.1:123/approved/'));
}

void main() {
  test('missing consent refuses before identity or preview dispatch', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final checker = Checker();
    final preview = p.Preview();
    final host = HtmlReviewedPlanPreview(
      store: store,
      pinned: 'not approved',
      runner: HtmlReviewedRunner(checker: checker, preview: preview),
    );
    await expectLater(
      host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      ),
      throwsStateError,
    );
    expect(checker.calls, 0);
    expect(preview.starts, 0);
  });
  test('exact approved graph runs fresh identity before passive preview and retains records', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final decision = await store.save(
      HtmlReviewedOperationPlan.contract,
      approved: true,
      authorize: () {},
    );
    final before = Map.of(records.values);
    final checker = Checker();
    final preview = p.Preview();
    complete(preview);
    final host = HtmlReviewedPlanPreview(
      store: store,
      pinned: decision.encode(),
      runner: HtmlReviewedRunner(checker: checker, preview: preview),
    );
    final pending = host.start(
      directory: store.saved.directory,
      proposal: store.saved.proposal,
      authorizeRead: () {},
    );
    expect(checker.calls, 1);
    expect(preview.starts, 0);
    expect(await pending, Uri.parse('http://127.0.0.1:123/approved/'));
    expect(preview.starts, 1);
    await host.open();
    expect(preview.opens, 1);
    expect(records.values, before);
    await host.stop();
    expect(preview.authority!, throwsStateError);
  });
  for (final unsupported in [false, true]) {
    test(
      '${unsupported ? 'unsupported' : 'invalid'} identity never reaches preview',
      () async {
        final records = f.Records();
        final store = await g.fixture(records);
        final decision = await store.save(
          HtmlReviewedOperationPlan.contract,
          approved: true,
          authorize: () {},
        );
        final checker = Checker()
          ..invalid = !unsupported
          ..supported = !unsupported;
        final preview = p.Preview();
        final host = HtmlReviewedPlanPreview(
          store: store,
          pinned: decision.encode(),
          runner: HtmlReviewedRunner(checker: checker, preview: preview),
        );
        await expectLater(
          host.start(
            directory: store.saved.directory,
            proposal: store.saved.proposal,
            authorizeRead: () {},
          ),
          unsupported ? throwsUnsupportedError : throwsStateError,
        );
        expect(preview.starts, 0);
      },
    );
  }
  test('revocation during identity check prevents preview and preserves decision bytes', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final decision = await store.save(
      HtmlReviewedOperationPlan.contract,
      approved: true,
      authorize: () {},
    );
    final checker = Checker()
      ..onCheck = () {
        records.values[store.key] = jsonEncode({
          ...decision.toJson(),
          'approved': false,
        });
      };
    final preview = p.Preview();
    final host = HtmlReviewedPlanPreview(
      store: store,
      pinned: decision.encode(),
      runner: HtmlReviewedRunner(checker: checker, preview: preview),
    );
    await expectLater(
      host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      ),
      throwsStateError,
    );
    expect(preview.starts, 0);
    expect(store.read()!.approved, false);
  });
  test('Stop retains pending check ownership until settlement then permits fresh retry', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final decision = await store.save(
      HtmlReviewedOperationPlan.contract,
      approved: true,
      authorize: () {},
    );
    final checker = Checker()..gate = Completer<void>();
    final preview = p.Preview();
    complete(preview);
    final host = HtmlReviewedPlanPreview(
      store: store,
      pinned: decision.encode(),
      runner: HtmlReviewedRunner(checker: checker, preview: preview),
    );
    final pending = host.start(
      directory: store.saved.directory,
      proposal: store.saved.proposal,
      authorizeRead: () {},
    );
    await host.stop();
    await expectLater(
      host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      ),
      throwsStateError,
    );
    checker.gate!.complete();
    await expectLater(pending, throwsStateError);
    expect(preview.starts, 0);
    checker.gate = null;
    await host.start(
      directory: store.saved.directory,
      proposal: store.saved.proposal,
      authorizeRead: () {},
    );
    expect(preview.starts, 1);
    await host.stop();
  });
  test(
    'late preview result and retained read authority refuse a revoked decision',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      final decision = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      final checker = Checker();
      final preview = p.Preview();
      final host = HtmlReviewedPlanPreview(
        store: store,
        pinned: decision.encode(),
        runner: HtmlReviewedRunner(checker: checker, preview: preview),
      );
      final pending = host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(preview.starts, 1);
      records.values[store.key] = jsonEncode({
        ...decision.toJson(),
        'approved': false,
      });
      expect(preview.authority!, throwsStateError);
      preview.pending.complete(Uri.parse('http://127.0.0.1:123/late/'));
      await expectLater(pending, throwsStateError);
      expect(preview.stops, greaterThan(0));
    },
  );
  test(
    'changed full board refuses browser open and stops owned preview',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      final decision = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      final preview = p.Preview();
      complete(preview);
      final host = HtmlReviewedPlanPreview(
        store: store,
        pinned: decision.encode(),
        runner: HtmlReviewedRunner(checker: Checker(), preview: preview),
      );
      await host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      );
      records.values[RequirementsStore.key(store.saved.projectId)] = jsonEncode(
        RequirementsBoard(revision: 1).toJson(),
      );
      await expectLater(host.open(), throwsStateError);
      expect(preview.opens, 0);
      expect(preview.stops, greaterThan(0));
    },
  );
  test('reentrant source callback Stop refuses identity dispatch', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final decision = await store.save(
      HtmlReviewedOperationPlan.contract,
      approved: true,
      authorize: () {},
    );
    final checker = Checker();
    final preview = p.Preview();
    final host = HtmlReviewedPlanPreview(
      store: store,
      pinned: decision.encode(),
      runner: HtmlReviewedRunner(checker: checker, preview: preview),
    );
    await expectLater(
      host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {
          unawaited(host.stop());
        },
      ),
      throwsStateError,
    );
    expect(checker.calls, 0);
    expect(preview.starts, 0);
  });
  test('cleanup failure blocks replacement until explicit successful cleanup retry', () async {
    final records = f.Records();
    final store = await g.fixture(records);
    final decision = await store.save(
      HtmlReviewedOperationPlan.contract,
      approved: true,
      authorize: () {},
    );
    final preview = p.Preview();
    complete(preview);
    final host = HtmlReviewedPlanPreview(
      store: store,
      pinned: decision.encode(),
      runner: HtmlReviewedRunner(checker: Checker(), preview: preview),
    );
    await host.start(
      directory: store.saved.directory,
      proposal: store.saved.proposal,
      authorizeRead: () {},
    );
    preview.failStop = true;
    await expectLater(host.stop(), throwsStateError);
    await expectLater(
      host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      ),
      throwsStateError,
    );
    preview.failStop = false;
    await host.stop();
    complete(preview);
    await host.start(
      directory: store.saved.directory,
      proposal: store.saved.proposal,
      authorizeRead: () {},
    );
    expect(preview.starts, 2);
    await host.stop();
  });
  test(
    'pending browser request remains owned after Stop until it settles',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      final decision = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      final preview = p.Preview()..pendingOpen = Completer<void>();
      complete(preview);
      final host = HtmlReviewedPlanPreview(
        store: store,
        pinned: decision.encode(),
        runner: HtmlReviewedRunner(checker: Checker(), preview: preview),
      );
      await host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      );
      final opening = host.open();
      expect(preview.opens, 1);
      await host.stop();
      await expectLater(
        host.start(
          directory: store.saved.directory,
          proposal: store.saved.proposal,
          authorizeRead: () {},
        ),
        throwsStateError,
      );
      preview.pendingOpen!.complete();
      await expectLater(opening, throwsStateError);
      complete(preview);
      await host.start(
        directory: store.saved.directory,
        proposal: store.saved.proposal,
        authorizeRead: () {},
      );
      expect(preview.starts, 2);
      await host.stop();
    },
  );
  test(
    'source callback changing the full board cannot reach identity dispatch',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      final decision = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      final checker = Checker();
      final preview = p.Preview();
      final host = HtmlReviewedPlanPreview(
        store: store,
        pinned: decision.encode(),
        runner: HtmlReviewedRunner(checker: checker, preview: preview),
      );
      await expectLater(
        host.start(
          directory: store.saved.directory,
          proposal: store.saved.proposal,
          authorizeRead: () {
            records.values[RequirementsStore.key(store.saved.projectId)] =
                jsonEncode(RequirementsBoard(revision: 1).toJson());
          },
        ),
        throwsStateError,
      );
      expect(checker.calls, 0);
      expect(preview.starts, 0);
    },
  );
  test(
    'a different target or source provenance refuses before dispatch',
    () async {
      final records = f.Records();
      final store = await g.fixture(records);
      final decision = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      final checker = Checker();
      final preview = p.Preview();
      final host = HtmlReviewedPlanPreview(
        store: store,
        pinned: decision.encode(),
        runner: HtmlReviewedRunner(checker: checker, preview: preview),
      );
      await expectLater(
        host.start(
          directory: '/other',
          proposal: store.saved.proposal,
          authorizeRead: () {},
        ),
        throwsStateError,
      );
      await expectLater(
        host.start(
          directory: store.saved.directory,
          proposal: f.source(model: 'different'),
          authorizeRead: () {},
        ),
        throwsStateError,
      );
      expect(checker.calls, 0);
      expect(preview.starts, 0);
    },
  );
}
