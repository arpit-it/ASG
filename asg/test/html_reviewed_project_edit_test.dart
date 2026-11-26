// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/html_reviewed_project_edit_controller.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as registration;
import 'html_reviewed_project_reference_test.dart' show Inspector, report;

HtmlReviewedProjectEditController owner(
  Inspector i, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedProjectEditController(
  saved: registration.saved(model: 'origin'),
  authorizeSource: authorize ?? () {},
  inspect: i.inspect,
  deadline: deadline,
);
void main() {
  test('explicit edits clear model identity, preserve original and revoke earlier exports', () async {
    final i = Inspector();
    final c = owner(i);
    addTearDown(c.dispose);
    final before = c.saved.encode();
    expect(c.editing, true);
    expect(c.candidate, isNull);
    expect(i.calls, 0);
    await c.saveEdits({...c.draft.files, 'index.html': '<main>Edited</main>'});
    final first = c.candidate!;
    expect(first.responseModel, isNull);
    expect(c.saved.proposal.responseModel, 'origin');
    expect(c.saved.encode(), before);
    expect(c.report, i.value);
    c.authorizeCandidate(first);
    c.beginEdit();
    expect(c.draft, same(first));
    expect(() => c.authorizeCandidate(first), throwsStateError);
    await c.saveEdits({...first.files, 'styles.css': 'main {color:navy}'});
    expect(c.candidate, isNot(same(first)));
    expect(c.saved.encode(), before);
  });
  test(
    'invalid edits do not dispatch diagnostics and failed inspection can retry',
    () async {
      final i = Inspector();
      final c = owner(i);
      addTearDown(c.dispose);
      final base = c.draft;
      await c.saveEdits({'index.html': '', 'styles.css': ''});
      expect(i.calls, 0);
      expect(c.error, isNotNull);
      expect(c.draft, same(base));
      i.fail = true;
      await c.saveEdits(base.files);
      expect(c.candidate, isNull);
      expect(c.editing, true);
      expect(c.draft, same(base));
      i.fail = false;
      await c.saveEdits(base.files);
      expect(c.candidate, isNotNull);
      expect(i.calls, 2);
    },
  );
  for (final action in ['stop', 'dispose', 'stale']) {
    test(
      '$action rejects late analysis and excludes overlap until settlement',
      () async {
        final i = Inspector()..pending = Completer<HtmlReferenceReport>();
        var fresh = true;
        final c = owner(
          i,
          authorize: () {
            if (!fresh) throw StateError('stale');
          },
        );
        final pending = c.saveEdits(c.draft.files);
        expect(c.busy, true);
        await c.saveEdits(c.draft.files);
        expect(i.calls, 1);
        if (action == 'stop') c.stop();
        if (action == 'dispose') c.dispose();
        if (action == 'stale') fresh = false;
        expect(c.busy, true);
        i.pending!.complete(report('late'));
        await pending;
        expect(c.busy, false);
        expect(c.candidate, isNull);
        if (!c.isDisposed) c.dispose();
      },
    );
  }
  test(
    'elapsed guard rejects synchronous result before delayed timer',
    () async {
      final c = HtmlReviewedProjectEditController(
        saved: registration.saved(),
        authorizeSource: () {},
        deadline: const Duration(milliseconds: 5),
        inspect: (_) {
          final watch = Stopwatch()..start();
          while (watch.elapsedMilliseconds < 30) {}
          return Future.value(report('late'));
        },
      );
      addTearDown(c.dispose);
      await c.saveEdits(c.draft.files);
      expect(c.candidate, isNull);
      expect(c.error, contains('deadline reached'));
      expect(c.editing, true);
    },
  );
  test('timer deadline holds busy until pending analysis settles', () async {
    final i = Inspector()..pending = Completer<HtmlReferenceReport>();
    final c = owner(i, deadline: const Duration(milliseconds: 1));
    addTearDown(c.dispose);
    final pending = c.saveEdits(c.draft.files);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.busy, true);
    expect(c.error, contains('deadline reached'));
    i.pending!.complete(report('late'));
    await pending;
    expect(c.candidate, isNull);
  });
  for (final action in ['stop', 'dispose', 'edit']) {
    test('reentrant authority $action respects pending ownership', () async {
      final i = Inspector();
      late HtmlReviewedProjectEditController c;
      var calls = 0;
      c = owner(
        i,
        authorize: () {
          if (++calls == 3) {
            if (action == 'stop') c.stop();
            if (action == 'dispose') c.dispose();
            if (action == 'edit') c.beginEdit();
          }
        },
      );
      await c.saveEdits(c.draft.files);
      if (action == 'edit') {
        expect(c.candidate, isNotNull);
        c.beginEdit();
        expect(c.candidate, isNull);
      } else {
        expect(c.candidate, isNull);
      }
      if (!c.isDisposed) c.dispose();
    });
  }
  test('ready authority callback can revoke by starting another edit without recursion', () async {
    final i = Inspector();
    late HtmlReviewedProjectEditController c;
    var revoke = false;
    c = owner(
      i,
      authorize: () {
        if (revoke) c.beginEdit();
      },
    );
    addTearDown(c.dispose);
    await c.saveEdits(c.draft.files);
    final value = c.candidate!;
    revoke = true;
    expect(() => c.authorizeCandidate(value), throwsStateError);
    expect(c.editing, true);
    expect(c.candidate, isNull);
  });
  test('malformed advisory report never authorizes export', () async {
    final i = Inspector()
      ..value = HtmlReferenceReport(
        elements: -1,
        references: 0,
        findings: 0,
        messages: [],
      );
    final c = owner(i);
    addTearDown(c.dispose);
    await c.saveEdits(c.draft.files);
    expect(c.candidate, isNull);
    expect(c.error, isNotNull);
  });
  test('default analyzer processes temporary source without reading declared directory', () async {
    final c = HtmlReviewedProjectEditController(
      saved: registration.saved(),
      authorizeSource: () {},
    );
    addTearDown(c.dispose);
    await c.saveEdits({
      'index.html': '<main><img src="missing.png"></main>',
      'styles.css': 'main{color:navy}',
    });
    expect(c.candidate, isNotNull);
    expect(c.report!.findings, greaterThan(0));
  });
}
