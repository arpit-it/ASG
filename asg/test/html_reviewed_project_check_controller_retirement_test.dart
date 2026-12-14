// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_project_check_controller.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/saved_reviewed_html.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/services/html/html_reviewed_preview.dart';
import 'package:asg/services/html/html_reviewed_source_check.dart';
import 'package:asg/services/html/html_reviewed_check_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

SavedReviewedHtml saved() => SavedReviewedHtml(
  projectId: 'project-check',
  directory: '/fixture/site',
  locallyEdited: true,
  proposal: HtmlSourceProposal.decode(
    jsonEncode({
      'summary': 'Saved',
      'files': {
        'index.html': '<!doctype html><h1>Saved</h1>',
        'styles.css': 'h1 {color: green;}',
      },
    }),
  ),
);

class NoPreview implements HtmlReviewedPreview {
  @override
  bool get supported => false;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) => throw StateError('preview must never dispatch');
  @override
  Future<void> open() => throw StateError('browser must never dispatch');
  @override
  Future<void> stop() =>
      throw StateError('preview cleanup must never dispatch');
}

class SuppliedChecker implements HtmlReviewedSourceChecker {
  int calls = 0;
  bool fail = false;
  void Function()? authority;
  Completer<void>? gate;
  @override
  bool get supported => true;
  @override
  Future<HtmlReviewedSourceCheck> check({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    calls++;
    authority = authorizeRead;
    authorizeRead();
    await gate?.future;
    authorizeRead();
    if (fail) throw StateError('private checker failure');
    return HtmlReviewedSourceCheck(
      files: proposal.files.length,
      bytes: proposal.files.values.fold(0, (n, s) => n + utf8.encode(s).length),
    );
  }
}

class ObservationRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int commits = 0;
  Completer<void>? entered, admission, committed, acknowledgment;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('private conflict');
    }
    authorize();
    values.addAll(updates);
    commits++;
    committed?.complete();
    await acknowledgment?.future;
  }
}

HtmlReviewedProjectCheckController owner(
  ObservationRecords r,
  SuppliedChecker checker, {
  bool history = true,
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) {
  var tick = 0;
  return HtmlReviewedProjectCheckController(
    saved: saved(),
    authorizeSource: authorize ?? () {},
    runner: HtmlReviewedRunner(checker: checker, preview: NoPreview()),
    historyStore: history ? HtmlReviewedCheckStore(r) : null,
    now: () => DateTime.utc(2026, 12, 15, 0, 0, tick++),
    deadline: deadline,
  );
}

Future<void> check(HtmlReviewedProjectCheckController c) async {
  c.prepareReview();
  await c.confirm(c.review!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'review notification retires without source or history admission',
    () async {
      final r = ObservationRecords(), checker = SuppliedChecker();
      final c = owner(r, checker);
      final before = Map.of(r.values);
      final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        c.addListener(c.dispose);
        c.prepareReview();
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(c.review, null);
        expect(checker.calls, 0);
        expect(r.values, before);
      } finally {
        FlutterError.onError = old;
        c.dispose();
      }
    },
  );
  for (final history in [false, true]) {
    for (final finalNotification in [false, true]) {
      test(
        '${history ? 'observation-save' : 'check'} ${finalNotification ? 'final' : 'busy'} notification retires safely',
        () async {
          final r = ObservationRecords(), checker = SuppliedChecker();
          final c = owner(r, checker, history: history);
          c.prepareReview();
          final request = c.review!, before = Map.of(r.values);
          final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
          FlutterError.onError = errors.add;
          try {
            var sawBusy = false;
            c.addListener(() {
              if (c.busy) sawBusy = true;
              if (finalNotification ? sawBusy && !c.busy : c.busy) {
                c.dispose();
              }
            });
            await c.confirm(request);
            expect(errors, isEmpty);
            expect(c.isDisposed, true);
            expect(c.review, null);
            expect(c.result, null);
            expect(c.historical, null);
            expect(checker.calls, finalNotification ? 1 : 0);
            expect(r.commits, finalNotification && history ? 1 : 0);
            if (finalNotification && history) {
              final key = HtmlReviewedCheckStore.key(saved());
              expect({...r.values}..remove(key), before);
              expect(HtmlReviewedCheckStore(r).load(saved()), isNotNull);
            } else {
              expect(r.values, before);
            }
            final settled = Map.of(r.values);
            c.prepareReview();
            await c.confirm(request);
            expect(r.values, settled);
          } finally {
            FlutterError.onError = old;
            c.dispose();
          }
        },
      );
    }
  }
  for (final saving in [false, true]) {
    test(
      'Stop notification during ${saving ? 'observation admission' : 'original check'} retires without late promotion',
      () async {
        final r = ObservationRecords(), checker = SuppliedChecker();
        final c = owner(r, checker);
        c.prepareReview();
        final request = c.review!, before = Map.of(r.values);
        if (saving) {
          r.entered = Completer();
          r.admission = Completer();
        } else {
          checker.gate = Completer();
        }
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          final pending = c.confirm(request);
          if (saving) await r.entered!.future;
          c.addListener(() {
            if (c.error?.startsWith('Identity check stopped.') == true) {
              c.dispose();
            }
          });
          c.stop();
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(c.busy, true);
          if (saving) {
            r.admission!.complete();
          } else {
            checker.gate!.complete();
          }
          await pending;
          expect(c.result, null);
          expect(r.values, before);
          expect(r.commits, 0);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  for (final committed in [false, true]) {
    test(
      'original observation withdrawal ${committed ? 'after committed ACK' : 'before admission'} preserves historical bytes',
      () async {
        final r = ObservationRecords(), checker = SuppliedChecker();
        final c = owner(r, checker);
        await check(c);
        final before = Map.of(r.values), commits = r.commits;
        c.prepareReview();
        if (committed) {
          r.committed = Completer();
          r.acknowledgment = Completer();
        } else {
          r.entered = Completer();
          r.admission = Completer();
        }
        final pending = c.confirm(c.review!);
        await (committed ? r.committed! : r.entered!).future;
        final stored = Map.of(r.values);
        if (committed) expect(stored, isNot(before));
        c.dispose();
        if (committed) {
          r.acknowledgment!.complete();
        } else {
          r.admission!.complete();
        }
        await pending;
        expect(c.result, null);
        expect(c.historical, null);
        expect(r.values, committed ? stored : before);
        expect(r.commits, commits + (committed ? 1 : 0));
      },
    );
  }
  test('original source current prepost getters and exact one-use review remain authoritative', () async {
    var fresh = true;
    final r = ObservationRecords(), checker = SuppliedChecker();
    final c = owner(
      r,
      checker,
      authorize: () {
        if (!fresh) throw StateError('revoked');
      },
    );
    c.prepareReview();
    final request = c.review!;
    await c.confirm(Object());
    expect(checker.calls, 0);
    await c.confirm(request);
    await c.confirm(request);
    expect(checker.calls, 1);
    final before = Map.of(r.values);
    fresh = false;
    expect(c.result, null);
    expect(c.historical, null);
    c.prepareReview();
    expect(c.review, null);
    expect(r.values, before);
    fresh = true;
    c.prepareReview();
    checker.gate = Completer();
    final pending = c.confirm(c.review!);
    fresh = false;
    checker.gate!.complete();
    await pending;
    expect(r.values, before);
    expect(c.result, null);
    c.dispose();
  });
  testWidgets(
    'original deadline keeps read pending and preserves prior observation',
    (tester) async {
      final r = ObservationRecords(), checker = SuppliedChecker();
      final c = owner(r, checker, deadline: const Duration(seconds: 1));
      await check(c);
      final before = Map.of(r.values);
      c.prepareReview();
      checker.gate = Completer();
      final pending = c.confirm(c.review!);
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(checker.authority, throwsStateError);
      checker.gate!.complete();
      await tester.pump();
      await pending;
      expect(r.values, before);
      expect(c.result, null);
      expect(c.historical, isNotNull);
      c.dispose();
    },
  );
}
