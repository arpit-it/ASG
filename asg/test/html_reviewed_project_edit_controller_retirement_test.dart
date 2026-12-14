// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_project_edit_controller.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/saved_reviewed_html.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

SavedReviewedHtml saved() => SavedReviewedHtml(
  projectId: 'editor-fixture',
  directory: '/fixture/site',
  locallyEdited: false,
  proposal: HtmlSourceProposal.decode(
    jsonEncode({
      'summary': 'Recorded',
      'files': {
        'index.html': '<!doctype html><h1>Original</h1>',
        'styles.css': 'h1 {color: green;}',
      },
    }),
    responseModel: 'recorded-model',
  ),
);
const edited = {
  'index.html': '<!doctype html><h1>Edited</h1>',
  'styles.css': 'h1 {color: blue;}',
};

class Inspector {
  int calls = 0;
  bool fail = false;
  Completer<HtmlReferenceReport>? pending;
  final value = HtmlReferenceReport(
    elements: 3,
    references: 0,
    findings: 0,
    messages: [],
  );
  Future<HtmlReferenceReport> inspect(HtmlSourceProposal source) async {
    calls++;
    if (fail) throw StateError('private');
    return pending == null ? value : pending!.future;
  }
}

HtmlReviewedProjectEditController owner(
  Inspector inspector, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedProjectEditController(
  saved: saved(),
  authorizeSource: authorize ?? () {},
  inspect: inspector.inspect,
  deadline: deadline,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final action in ['beginEdit', 'saveBusy', 'saveFinal']) {
    test(
      '$action notification retirement revokes candidate and preserves original saved bytes',
      () async {
        final inspector = Inspector();
        final c = owner(inspector);
        HtmlSourceProposal? previous;
        if (action == 'beginEdit') {
          await c.saveEdits(edited);
          previous = c.candidate;
        }
        final before = c.saved.encode(), calls = inspector.calls;
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          c.addListener(() {
            if (c.busy) sawBusy = true;
            if (action == 'saveFinal'
                ? sawBusy && !c.busy
                : action == 'saveBusy'
                ? c.busy
                : true) {
              c.dispose();
            }
          });
          if (action == 'beginEdit') {
            c.beginEdit();
          } else {
            await c.saveEdits(edited);
          }
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(c.candidate, null);
          expect(c.report, null);
          expect(c.saved.encode(), before);
          expect(inspector.calls, calls + (action == 'saveFinal' ? 1 : 0));
          expect(
            c.draft.files,
            action == 'beginEdit' ? previous!.files : c.saved.proposal.files,
          );
          await c.saveEdits(edited);
          c.beginEdit();
          expect(inspector.calls, calls + (action == 'saveFinal' ? 1 : 0));
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  test('Stop notification retirement rejects original late diagnostics and retains editor buffers', () async {
    final inspector = Inspector()..pending = Completer();
    final c = owner(inspector);
    final before = c.saved.encode(), draft = c.draft;
    final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      final pending = c.saveEdits(edited);
      expect(inspector.calls, 1);
      c.addListener(() {
        if (c.error?.startsWith('Edited-source diagnostics stopped.') == true) {
          c.dispose();
        }
      });
      c.stop();
      expect(errors, isEmpty);
      expect(c.isDisposed, true);
      expect(c.busy, true);
      inspector.pending!.complete(inspector.value);
      await pending;
      expect(c.candidate, null);
      expect(c.report, null);
      expect(c.draft, same(draft));
      expect(c.saved.encode(), before);
    } finally {
      FlutterError.onError = old;
      c.dispose();
    }
  });
  test('original source authorization before after and getter remains authoritative', () async {
    var fresh = false;
    final inspector = Inspector();
    final c = owner(
      inspector,
      authorize: () {
        if (!fresh) throw StateError('revoked');
      },
    );
    final before = c.saved.encode();
    await c.saveEdits(edited);
    expect(inspector.calls, 0);
    fresh = true;
    await c.saveEdits(edited);
    final candidate = c.candidate!;
    expect(candidate.responseModel, null);
    expect(c.report, same(inspector.value));
    fresh = false;
    expect(c.candidate, null);
    expect(c.report, null);
    expect(() => c.authorizeCandidate(candidate), throwsStateError);
    fresh = true;
    c.beginEdit();
    inspector.pending = Completer();
    final pending = c.saveEdits(edited);
    fresh = false;
    inspector.pending!.complete(inspector.value);
    await pending;
    expect(c.candidate, null);
    expect(c.saved.encode(), before);
    c.dispose();
  });
  test(
    'ordinary failure and Stop preserve draft and wait for original analysis',
    () async {
      final inspector = Inspector();
      final c = owner(inspector);
      await c.saveEdits(edited);
      final prior = c.candidate!;
      c.beginEdit();
      expect(c.draft, same(prior));
      inspector.fail = true;
      await c.saveEdits(edited);
      expect(c.draft, same(prior));
      expect(c.editing, true);
      expect(c.candidate, null);
      inspector.fail = false;
      inspector.pending = Completer();
      final pending = c.saveEdits(edited);
      final calls = inspector.calls;
      c.stop();
      await c.saveEdits(edited);
      expect(inspector.calls, calls);
      expect(c.busy, true);
      inspector.pending!.complete(inspector.value);
      await pending;
      expect(c.draft, same(prior));
      expect(c.candidate, null);
      expect(c.error, contains('Analysis has returned'));
      c.dispose();
    },
  );
  testWidgets('original deadline holds analysis and refuses late candidate', (
    tester,
  ) async {
    final inspector = Inspector()..pending = Completer();
    final c = owner(inspector, deadline: const Duration(seconds: 1));
    final before = c.saved.encode();
    final pending = c.saveEdits(edited);
    await tester.pump(const Duration(seconds: 1));
    expect(c.busy, true);
    expect(c.error, contains('deadline'));
    await c.saveEdits(edited);
    expect(inspector.calls, 1);
    inspector.pending!.complete(inspector.value);
    await tester.pump();
    await pending;
    expect(c.candidate, null);
    expect(c.saved.encode(), before);
    c.dispose();
  });
}
