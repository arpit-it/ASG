// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_registration_controller.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/services/html/html_reviewed_source_check.dart';
import 'package:asg/services/html/html_project_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class RegistrationRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int admissions = 0;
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
    admissions++;
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('conflict');
    }
    authorize();
    values.addAll(updates);
    committed?.complete();
    await acknowledgment?.future;
  }
}

class SuppliedChecker implements HtmlReviewedSourceChecker {
  int calls = 0;
  Completer<void>? gate;
  void Function()? authority;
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
    return const HtmlReviewedSourceCheck(files: 2, bytes: 60);
  }
}

HtmlSourceProposal proposal() => HtmlSourceProposal.decode(
  jsonEncode({
    'summary': 'Reviewed',
    'files': {
      'index.html': '<!doctype html><h1>Saved</h1>',
      'styles.css': 'h1 {color: green;}',
    },
  }),
);
HtmlReviewedRegistrationController owner(
  RegistrationRecords records,
  SuppliedChecker checker, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedRegistrationController(
  proposal: proposal(),
  directory: '/fixture/site',
  locallyEdited: true,
  authorizeSource: authorize ?? () {},
  store: HtmlReviewedProjectStore(records),
  checker: checker,
  deadline: deadline,
)..editName('Reviewed site');
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final action in ['edit', 'review', 'busy', 'final']) {
    test(
      '$action notification retires safely without extra registration',
      () async {
        final records = RegistrationRecords(), checker = SuppliedChecker();
        final c = owner(records, checker);
        c.prepareReview();
        final request = c.review!, before = Map.of(records.values);
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          c.addListener(() {
            if (c.busy) sawBusy = true;
            if (action == 'final'
                ? sawBusy && !c.busy
                : action == 'busy'
                ? c.busy
                : true) {
              c.dispose();
            }
          });
          if (action == 'edit') {
            c.editName('Changed name');
          } else if (action == 'review') {
            c.prepareReview();
          } else {
            await c.confirm(request);
          }
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(c.review, null);
          if (action == 'final') {
            final project = c.registeredProject!;
            expect(records.admissions, 1);
            expect(checker.calls, 1);
            expect(
              HtmlReviewedProjectStore(records).resolve(project)!.encode(),
              request.encode(),
            );
            expect(
              records.values.keys.toSet().difference(before.keys.toSet()),
              {
                HtmlProjectStore.projectsKey,
                HtmlReviewedProjectStore.key(project.id),
              },
            );
            for (final entry in before.entries) {
              expect(records.values[entry.key], entry.value);
            }
          } else {
            expect(records.values, before);
            expect(records.admissions, 0);
            expect(checker.calls, 0);
            expect(c.registeredProject, null);
          }
          final settled = Map.of(records.values);
          await c.confirm(request);
          c.editName('Retired');
          c.prepareReview();
          expect(records.values, settled);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  test(
    'Stop notification retirement denies original late registration',
    () async {
      final records = RegistrationRecords(),
          checker = SuppliedChecker()..gate = Completer();
      final c = owner(records, checker);
      c.prepareReview();
      final request = c.review!, before = Map.of(records.values);
      final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        final pending = c.confirm(request);
        expect(checker.calls, 1);
        c.addListener(() {
          if (c.error?.startsWith('Registration stopped.') == true) c.dispose();
        });
        c.stop();
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        checker.gate!.complete();
        await pending;
        expect(records.values, before);
        expect(c.registeredProject, null);
        expect(records.admissions, 0);
      } finally {
        FlutterError.onError = old;
        c.dispose();
      }
    },
  );
  for (final afterCommit in [false, true]) {
    test(
      'original owner withdrawal ${afterCommit ? 'after committed bytes' : 'before transaction'} preserves correct durable history',
      () async {
        final records = RegistrationRecords(), checker = SuppliedChecker();
        final c = owner(records, checker);
        c.prepareReview();
        final request = c.review!, before = Map.of(records.values);
        if (afterCommit) {
          records.committed = Completer();
          records.acknowledgment = Completer();
        } else {
          records.entered = Completer();
          records.admission = Completer();
        }
        final pending = c.confirm(request);
        await (afterCommit ? records.committed! : records.entered!).future;
        final committed = Map.of(records.values);
        c.dispose();
        if (afterCommit) {
          records.acknowledgment!.complete();
        } else {
          records.admission!.complete();
        }
        await pending;
        expect(c.registeredProject, null);
        expect(records.values, afterCommit ? committed : before);
        expect(StudioStore(records).load().length, afterCommit ? 1 : 0);
      },
    );
  }
  test('original source prepost authorization and durable CAS deny stale registration', () async {
    var fresh = true;
    final records = RegistrationRecords(),
        checker = SuppliedChecker()..gate = Completer();
    final c = owner(
      records,
      checker,
      authorize: () {
        if (!fresh) throw StateError('revoked');
      },
    );
    c.prepareReview();
    final request = c.review!, before = Map.of(records.values);
    fresh = false;
    await c.confirm(request);
    expect(checker.calls, 0);
    expect(records.values, before);
    fresh = true;
    c.prepareReview();
    final pending = c.confirm(c.review!);
    fresh = false;
    checker.gate!.complete();
    await pending;
    expect(records.values, before);
    expect(records.admissions, 0);
    c.dispose();
    final other = owner(records, SuppliedChecker());
    other.prepareReview();
    records.entered = Completer();
    records.admission = Completer();
    final conflicting = other.confirm(other.review!);
    await records.entered!.future;
    records.values[HtmlProjectStore.projectsKey] = '[]';
    final changed = Map.of(records.values);
    records.admission!.complete();
    await conflicting;
    expect(records.values, changed);
    expect(other.registeredProject, null);
    other.dispose();
  });
  testWidgets(
    'original deadline holds registration until checker returns and refuses late save',
    (tester) async {
      final records = RegistrationRecords(),
          checker = SuppliedChecker()..gate = Completer();
      final c = owner(records, checker, deadline: const Duration(seconds: 1));
      c.prepareReview();
      final request = c.review!, before = Map.of(records.values);
      final pending = c.confirm(request);
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(checker.authority, throwsStateError);
      await c.confirm(request);
      expect(checker.calls, 1);
      checker.gate!.complete();
      await tester.pump();
      await pending;
      expect(records.values, before);
      expect(c.registeredProject, null);
      c.dispose();
    },
  );
}
