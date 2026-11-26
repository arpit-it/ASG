// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_project_reference_controller.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/saved_reviewed_html.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as registration;

HtmlReferenceReport report(String message) => HtmlReferenceReport(
  elements: 3,
  references: 1,
  findings: 1,
  messages: [message],
);

class Inspector {
  int calls = 0;
  bool fail = false;
  Completer<HtmlReferenceReport>? pending;
  HtmlReferenceReport value = report('Recorded finding');
  Future<HtmlReferenceReport> inspect(HtmlSourceProposal proposal) async {
    calls++;
    if (fail) throw StateError('analysis failed');
    return pending == null ? value : pending!.future;
  }
}

HtmlReviewedProjectReferenceController owner(
  Inspector inspector, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedProjectReferenceController(
  saved: registration.saved(edited: true, model: 'recorded-model'),
  authorizeSource: authorize ?? () {},
  inspect: inspector.inspect,
  deadline: deadline,
);
void main() {
  test('explicit analysis only, immutable saved source and provenance, stale authority hides prior report', () async {
    final inspect = Inspector();
    var fresh = true;
    final c = owner(
      inspect,
      authorize: () {
        if (!fresh) throw StateError('changed');
      },
    );
    final before = c.saved.encode();
    expect(inspect.calls, 0);
    expect(c.report, isNull);
    await c.analyze();
    expect(inspect.calls, 1);
    expect(c.report, inspect.value);
    expect(c.retained, false);
    expect(c.saved.encode(), before);
    expect(c.saved.proposal.responseModel, 'recorded-model');
    expect(c.saved.locallyEdited, true);
    fresh = false;
    expect(c.report, isNull);
    await c.analyze();
    expect(inspect.calls, 1);
    expect(c.error, isNotNull);
    expect(c.saved.encode(), before);
    c.dispose();
  });
  test('failed retry retains identified prior report and successful retry replaces it', () async {
    final inspect = Inspector();
    final c = owner(inspect);
    await c.analyze();
    final previous = c.report;
    inspect.fail = true;
    await c.analyze();
    expect(c.report, same(previous));
    expect(c.retained, true);
    expect(c.error, isNotNull);
    inspect.fail = false;
    inspect.value = report('New finding');
    await c.analyze();
    expect(c.report, inspect.value);
    expect(c.retained, false);
    expect(c.error, isNull);
    c.dispose();
  });
  for (final action in ['stop', 'dispose', 'source-change']) {
    test(
      '$action during pending analysis refuses late report and excludes overlap',
      () async {
        final inspect = Inspector();
        var fresh = true;
        final c = owner(
          inspect,
          authorize: () {
            if (!fresh) throw StateError('changed');
          },
        );
        var notifications = 0;
        c.addListener(() => notifications++);
        await c.analyze();
        final previous = c.report;
        inspect.pending = Completer();
        final pending = c.analyze();
        await c.analyze();
        expect(inspect.calls, 2);
        expect(c.busy, true);
        if (action == 'stop') c.stop();
        if (action == 'dispose') c.dispose();
        if (action == 'source-change') fresh = false;
        final beforeSettlement = notifications;
        inspect.pending!.complete(report('Late finding'));
        await pending;
        expect(c.busy, false);
        if (action == 'dispose') expect(notifications, beforeSettlement);
        if (action == 'stop') {
          expect(c.report, same(previous));
          expect(c.retained, true);
          expect(c.error, contains('Analysis has returned'));
        } else {
          expect(c.report, isNull);
        }
        if (!c.isDisposed) c.dispose();
      },
    );
  }
  testWidgets(
    'deadline retains previous report and ownership until analysis settles',
    (tester) async {
      final inspect = Inspector();
      final c = owner(inspect, deadline: const Duration(seconds: 1));
      await c.analyze();
      final previous = c.report;
      inspect.pending = Completer();
      final pending = c.analyze();
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(c.error, contains('deadline'));
      await c.analyze();
      expect(inspect.calls, 2);
      inspect.pending!.complete(report('Too late'));
      await pending;
      expect(c.report, same(previous));
      expect(c.retained, true);
      expect(c.error, contains('Analysis has returned'));
      inspect.pending = null;
      await c.analyze();
      expect(c.retained, false);
      c.dispose();
    },
  );
  test('synchronous analysis crossing deadline refuses a result before the delayed timer runs', () async {
    final c = HtmlReviewedProjectReferenceController(
      saved: registration.saved(),
      authorizeSource: () {},
      deadline: const Duration(milliseconds: 5),
      inspect: (_) async {
        final elapsed = Stopwatch()..start();
        while (elapsed.elapsed < const Duration(milliseconds: 30)) {}
        return report('Overdue synchronous result');
      },
    );
    addTearDown(c.dispose);
    await c.analyze();
    expect(c.report, isNull);
    expect(c.error, contains('deadline'));
    expect(c.busy, false);
  });
  for (final action in ['stop', 'dispose']) {
    test('reentrant authority $action prevents analyzer dispatch', () async {
      final inspect = Inspector();
      late HtmlReviewedProjectReferenceController c;
      c = owner(
        inspect,
        authorize: () {
          if (c.busy) {
            if (action == 'stop') {
              c.stop();
            } else {
              c.dispose();
            }
          }
        },
      );
      await c.analyze();
      expect(inspect.calls, 0);
      expect(c.report, isNull);
      if (!c.isDisposed) c.dispose();
    });
  }
  test('reentrant busy notification revokes before dispatch', () async {
    final inspect = Inspector();
    final c = owner(inspect);
    var revoked = false;
    c.addListener(() {
      if (c.busy && !revoked) {
        revoked = true;
        c.stop();
      }
    });
    await c.analyze();
    expect(inspect.calls, 0);
    expect(c.report, isNull);
    c.dispose();
  });
  for (final bad in [
    HtmlReferenceReport(elements: -1, references: 0, findings: 0, messages: []),
    HtmlReferenceReport(elements: 1, references: -1, findings: 0, messages: []),
    HtmlReferenceReport(elements: 1, references: 0, findings: -1, messages: []),
    HtmlReferenceReport(
      elements: 1,
      references: 0,
      findings: 0,
      messages: ['unaccounted'],
    ),
    HtmlReferenceReport(
      elements: 1,
      references: 1,
      findings: 101,
      messages: List.filled(101, 'excessive'),
    ),
  ]) {
    test(
      'invalid advisory counts/message bounds retain previous report ${bad.elements}/${bad.references}/${bad.findings}/${bad.messages.length}',
      () async {
        final inspect = Inspector();
        final c = owner(inspect);
        await c.analyze();
        final previous = c.report;
        inspect.value = bad;
        await c.analyze();
        expect(c.report, same(previous));
        expect(c.retained, true);
        expect(c.error, isNotNull);
        c.dispose();
      },
    );
  }
  test('actual bounded analyzer reports declared references without an exported directory or execution', () async {
    final proposal = HtmlSourceProposal.decode(
      jsonEncode({
        'summary': 'Recorded untrusted source',
        'files': {
          'index.html': '<!doctype html><a href="#missing">Crème</a><img src="https://example.invalid/image.png">',
          'styles.css': 'h1 { background: url(missing.png); }',
          'app.js': 'throw new Error("must not run");',
        },
      }),
    );
    final saved = SavedReviewedHtml(
      projectId: 'reference-fixture',
      directory: '/not-an-exported-directory/asg-reference-fixture',
      proposal: proposal,
      locallyEdited: true,
    );
    final c = HtmlReviewedProjectReferenceController(
      saved: saved,
      authorizeSource: () {},
    );
    await c.analyze();
    expect(c.error, isNull);
    expect(c.report!.findings, greaterThanOrEqualTo(3));
    expect(c.report!.messages.join('\n'), contains('missing'));
    expect(c.report!.messages.join('\n'), contains('External'));
    expect(c.saved.proposal.files, proposal.files);
    c.dispose();
  });
}
