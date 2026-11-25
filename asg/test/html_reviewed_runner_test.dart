// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_preview_controller.dart';
import 'package:asg/models/html/html_runner_result.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/project_runner.dart';
import 'package:asg/services/html/html_reviewed_preview.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/services/html/html_reviewed_source_check.dart';
import 'package:asg/services/project_runner_registry.dart';
import 'package:asg/views/html_reviewed_preview_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class Checker implements HtmlReviewedSourceChecker {
  @override
  bool supported = true;
  int calls = 0;
  Completer<HtmlReviewedSourceCheck>? pending;
  @override
  Future<HtmlReviewedSourceCheck> check({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    calls++;
    authorizeRead();
    return pending == null
        ? const HtmlReviewedSourceCheck(files: 2, bytes: 42)
        : pending!.future;
  }
}

class Preview implements HtmlReviewedPreview {
  @override
  bool supported = true;
  int starts = 0, opens = 0, stops = 0;
  bool failStop = false;
  Completer<Uri>? pending;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    starts++;
    authorizeRead();
    return pending == null
        ? Uri.parse('http://127.0.0.1:123/token/')
        : pending!.future;
  }

  @override
  Future<void> open() async {
    opens++;
  }

  @override
  Future<void> stop() async {
    stops++;
    if (failStop) throw StateError('cleanup');
  }
}

HtmlSourceProposal source() => HtmlSourceProposal.decode(
  jsonEncode({
    'summary': 'Reviewed',
    'files': {
      'index.html': '<!doctype html><h1>Reviewed</h1>',
      'styles.css': 'h1 { color: green; }',
    },
  }),
);

void main() {
  test('explicit discovery retains fixed starter and never dispatches', () {
    final checker = Checker();
    final preview = Preview();
    final runner = HtmlReviewedRunner(checker: checker, preview: preview);
    final registry = ProjectRunnerRegistry(reviewedHtml: runner);
    final descriptor = registry.discoverReviewedHtml();
    expect(descriptor.id, 'asg-reviewed-html-passive');
    expect(descriptor.version, '1.0.0');
    expect(descriptor.adapterId, 'asg-reviewed-html-passive-v1');
    expect(descriptor.operations.keys.toSet(), RunnerOperation.values.toSet());
    expect(() => descriptor.operations.clear(), throwsUnsupportedError);
    expect(registry.discover('HTML')!.id, 'asg-fixed-html');
    expect(registry.discover('Python'), isNull);
    expect(registry.reviewedHtmlRunner(), same(runner));
    expect(checker.calls + preview.starts + preview.opens + preview.stops, 0);
  });
  test(
    'unsupported and unavailable operations refuse before authority or effects',
    () async {
      final checker = Checker()..supported = false;
      final preview = Preview()..supported = false;
      final runner = HtmlReviewedRunner(checker: checker, preview: preview);
      for (final operation in RunnerOperation.values.where(
        (o) => o != RunnerOperation.stop,
      )) {
        final result = await runner.execute(
          operation,
          authorizeRead: () => fail('no authority dispatch'),
        );
        expect(result.status, RunnerResultStatus.unsupported);
        expect(result.operation, operation);
        expect(result.files, isNull);
        expect(result.previewUrl, isNull);
      }
      expect(checker.calls + preview.starts + preview.opens, 0);
      await runner.stop();
      expect(preview.stops, 1);
    },
  );
  test('required source authority precedes dispatch and typed identity reflects actual checker', () async {
    final checker = Checker();
    final preview = Preview();
    final runner = HtmlReviewedRunner(checker: checker, preview: preview);
    for (final operation in [
      RunnerOperation.checkSources,
      RunnerOperation.run,
    ]) {
      await expectLater(runner.execute(operation), throwsArgumentError);
      await expectLater(
        runner.execute(
          operation,
          directory: '/export',
          proposal: source(),
          authorizeRead: () => throw StateError('stale'),
        ),
        throwsStateError,
      );
    }
    expect(checker.calls + preview.starts, 0);
    final result = await runner.execute(
      RunnerOperation.checkSources,
      directory: '/export',
      proposal: source(),
      authorizeRead: () {},
    );
    expect(result.status, RunnerResultStatus.completed);
    expect(result.files, 2);
    expect(result.bytes, 42);
    expect(result.previewUrl, isNull);
  });
  test('late identity revocation refuses result and late preview revocation owns cleanup', () async {
    final checker = Checker()..pending = Completer();
    final preview = Preview()..pending = Completer();
    final runner = HtmlReviewedRunner(checker: checker, preview: preview);
    var fresh = true;
    void authorize() {
      if (!fresh) throw StateError('stale');
    }

    final check = runner.execute(
      RunnerOperation.checkSources,
      directory: '/export',
      proposal: source(),
      authorizeRead: authorize,
    );
    final checkFailure = expectLater(check, throwsStateError);
    fresh = false;
    checker.pending!.complete(
      const HtmlReviewedSourceCheck(files: 2, bytes: 42),
    );
    await checkFailure;
    fresh = true;
    final start = runner.start(
      directory: '/export',
      proposal: source(),
      authorizeRead: authorize,
    );
    final startFailure = expectLater(start, throwsStateError);
    fresh = false;
    preview.pending!.complete(Uri.parse('http://127.0.0.1:123/token/'));
    await startFailure;
    expect(preview.stops, 1);
  });
  test('revoked late preview propagates failed cleanup and permits explicit Stop retry', () async {
    final preview = Preview()
      ..pending = Completer()
      ..failStop = true;
    final runner = HtmlReviewedRunner(checker: Checker(), preview: preview);
    var fresh = true;
    final start = runner.start(
      directory: '/export',
      proposal: source(),
      authorizeRead: () {
        if (!fresh) throw StateError('stale');
      },
    );
    final failure = expectLater(start, throwsStateError);
    fresh = false;
    preview.pending!.complete(Uri.parse('http://127.0.0.1:123/token/'));
    await failure;
    expect(preview.stops, 1);
    preview.failStop = false;
    await runner.stop();
    expect(preview.stops, 2);
  });
  testWidgets(
    'reviewed preview shows separate capabilities without startup or starter claim',
    (tester) async {
      final preview = Preview();
      final runner = HtmlReviewedRunner(checker: Checker(), preview: preview);
      final c = HtmlReviewedPreviewController(
        proposal: source(),
        directory: '/export',
        authorizeSource: () {},
        preview: runner,
      );
      await tester.pumpWidget(
        MaterialApp(home: HtmlReviewedPreviewScreen(controller: c)),
      );
      expect(find.text('asg-reviewed-html-passive v1.0.0'), findsOneWidget);
      await tester.tap(find.text('Runner capabilities'));
      await tester.pumpAndSettle();
      expect(find.text(HtmlReviewedRunner.limitations), findsOneWidget);
      expect(find.textContaining('Fixed starter only'), findsNothing);
      expect(preview.starts, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      expect(c.isDisposed, true);
      await tester.pump();
      expect(preview.stops, 1);
    },
  );
}
