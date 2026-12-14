// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_project_reference_controller.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/saved_reviewed_html.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Standalone saved text and pure report fixtures; no test-file/native imports.
SavedReviewedHtml saved() => SavedReviewedHtml(
  projectId: 'reference-fixture',
  directory: '/fixture/site',
  locallyEdited: true,
  proposal: HtmlSourceProposal.decode(
    jsonEncode({
      'summary': 'Reviewed',
      'files': {
        'index.html': '<!doctype html><h1>Saved</h1>',
        'styles.css': 'h1 { color: green; }',
      },
    }),
    responseModel: 'recorded-model',
  ),
);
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
  final value = report('Recorded finding');
  Future<HtmlReferenceReport> inspect(HtmlSourceProposal source) async {
    calls++;
    if (fail) throw StateError('private failure');
    return pending == null ? value : pending!.future;
  }
}

HtmlReviewedProjectReferenceController owner(
  Inspector inspector, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedProjectReferenceController(
  saved: saved(),
  authorizeSource: authorize ?? () {},
  inspect: inspector.inspect,
  deadline: deadline,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final finalNotification in [false, true]) {
    test(
      'analysis ${finalNotification ? 'final' : 'busy'} notification retires safely',
      () async {
        final inspector = Inspector();
        final actual = owner(inspector), before = saved().encode();
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          actual.addListener(() {
            if (actual.busy) sawBusy = true;
            if (finalNotification ? sawBusy && !actual.busy : actual.busy) {
              actual.dispose();
            }
          });
          await actual.analyze();
          expect(errors, isEmpty);
          expect(actual.isDisposed, true);
          expect(actual.report, null);
          expect(inspector.calls, finalNotification ? 1 : 0);
          expect(actual.saved.encode(), before);
          await actual.analyze();
          actual.stop();
          expect(inspector.calls, finalNotification ? 1 : 0);
        } finally {
          FlutterError.onError = old;
          actual.dispose();
        }
      },
    );
  }
  test('Stop notification retirement revokes report and waits for original analysis', () async {
    final inspector = Inspector();
    final actual = owner(inspector);
    await actual.analyze();
    inspector.pending = Completer();
    final before = actual.saved.encode();
    final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      final pending = actual.analyze();
      actual.addListener(() {
        if (actual.error?.startsWith('Saved-source analysis stopped.') ==
            true) {
          actual.dispose();
        }
      });
      actual.stop();
      expect(errors, isEmpty);
      expect(actual.isDisposed, true);
      expect(actual.report, null);
      expect(actual.busy, true);
      inspector.pending!.complete(report('Late'));
      await pending;
      expect(actual.busy, false);
      expect(actual.report, null);
      expect(actual.saved.encode(), before);
    } finally {
      FlutterError.onError = old;
      actual.dispose();
    }
  });
  test('original source authorization before/after analysis and getter remain authoritative', () async {
    final inspector = Inspector();
    var fresh = true;
    final c = owner(
      inspector,
      authorize: () {
        if (!fresh) throw StateError('revoked');
      },
    );
    await c.analyze();
    final prior = c.report;
    expect(prior, same(inspector.value));
    fresh = false;
    expect(c.report, null);
    await c.analyze();
    expect(inspector.calls, 1);
    fresh = true;
    expect(c.report, same(prior));
    inspector.pending = Completer();
    final pending = c.analyze();
    fresh = false;
    inspector.pending!.complete(report('Late'));
    await pending;
    expect(c.report, null);
    fresh = true;
    expect(c.report, same(prior));
    expect(c.retained, true);
    c.dispose();
  });
  test('failed retry preserves prior report and ordinary Stop excludes overlap until settlement', () async {
    final inspector = Inspector();
    final actual = owner(inspector);
    await actual.analyze();
    final prior = actual.report;
    inspector.fail = true;
    await actual.analyze();
    expect(actual.report, same(prior));
    expect(actual.retained, true);
    inspector.fail = false;
    inspector.pending = Completer();
    final pending = actual.analyze();
    final calls = inspector.calls;
    actual.stop();
    await actual.analyze();
    expect(inspector.calls, calls);
    expect(actual.busy, true);
    inspector.pending!.complete(report('Late'));
    await pending;
    expect(actual.report, same(prior));
    expect(actual.retained, true);
    expect(actual.error, contains('Analysis has returned'));
    actual.dispose();
  });
  testWidgets(
    'deadline revokes publication while original analysis remains pending',
    (tester) async {
      final inspector = Inspector();
      final c = owner(inspector, deadline: const Duration(seconds: 1));
      await c.analyze();
      final prior = c.report;
      inspector.pending = Completer();
      final pending = c.analyze();
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(c.error, contains('deadline'));
      final calls = inspector.calls;
      await c.analyze();
      expect(inspector.calls, calls);
      inspector.pending!.complete(report('Late'));
      await tester.pump();
      await pending;
      expect(c.report, same(prior));
      expect(c.retained, true);
      expect(c.busy, false);
      c.dispose();
    },
  );
}
