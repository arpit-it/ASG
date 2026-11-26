// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/html_reviewed_project_check_controller.dart';
import 'package:asg/models/html/html_runner_result.dart';
import 'package:asg/models/html/html_reviewed_runner_result.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/saved_reviewed_html.dart';
import 'package:asg/models/project_runner.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/services/html/html_reviewed_source_check.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_runner_test.dart' as r;

class Checker implements HtmlReviewedSourceChecker {
  @override
  bool supported = true;
  int calls = 0;
  bool fail = false;
  Completer<HtmlReviewedSourceCheck>? pending;
  @override
  Future<HtmlReviewedSourceCheck> check({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    calls++;
    authorizeRead();
    if (fail) throw StateError('read failed');
    return pending == null
        ? HtmlReviewedSourceCheck(
            files: proposal.files.length,
            bytes: proposal.files.values.fold(
              0,
              (n, v) => n + utf8.encode(v).length,
            ),
          )
        : pending!.future;
  }
}

HtmlReviewedSourceCheck counts(SavedReviewedHtml s) => HtmlReviewedSourceCheck(
  files: s.proposal.files.length,
  bytes: s.proposal.files.values.fold(0, (n, v) => n + utf8.encode(v).length),
);
HtmlReviewedProjectCheckController owner(
  Checker checker,
  r.Preview preview, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedProjectCheckController(
  saved: f.saved(),
  authorizeSource: authorize ?? () {},
  runner: HtmlReviewedRunner(checker: checker, preview: preview),
  deadline: deadline,
);

class BadRunner extends HtmlReviewedRunner {
  BadRunner(this.result) : super(checker: Checker(), preview: r.Preview());
  final HtmlReviewedRunnerResult result;
  @override
  Future<HtmlReviewedRunnerResult> execute(
    RunnerOperation operation, {
    String? directory,
    HtmlSourceProposal? proposal,
    void Function()? authorizeRead,
  }) async => result;
}

void main() {
  test('review and stale confirmation read nothing; fresh confirm checks only file identity and result authority', () async {
    final checker = Checker();
    final preview = r.Preview();
    var fresh = true;
    final c = owner(
      checker,
      preview,
      authorize: () {
        if (!fresh) throw StateError('stale');
      },
    );
    c.prepareReview();
    final old = c.review!;
    c.prepareReview();
    await c.confirm(old);
    expect(checker.calls, 0);
    await c.confirm(c.review!);
    expect(checker.calls, 1);
    expect(c.result!.files, 2);
    expect(c.result!.bytes, counts(c.saved).bytes);
    expect(c.error, isNull);
    expect(preview.starts + preview.opens + preview.stops, 0);
    fresh = false;
    expect(c.result, isNull);
    c.prepareReview();
    expect(c.review, isNull);
    expect(checker.calls, 1);
    c.dispose();
  });
  test(
    'read failure permits explicit retry; unavailable host never dispatches',
    () async {
      final check = Checker()..fail = true;
      final preview = r.Preview();
      final c = owner(check, preview);
      c.prepareReview();
      await c.confirm(c.review!);
      expect(c.result, isNull);
      expect(c.error, isNotNull);
      check.fail = false;
      c.prepareReview();
      await c.confirm(c.review!);
      expect(c.result, isNotNull);
      check.supported = false;
      c.prepareReview();
      expect(c.review, isNull);
      expect(c.result, isNull);
      expect(check.calls, 2);
      expect(preview.starts + preview.opens + preview.stops, 0);
      c.dispose();
    },
  );
  for (final action in ['stop', 'dispose', 'source-change']) {
    test(
      '$action during pending read excludes overlap and late result',
      () async {
        final checker = Checker()..pending = Completer();
        final preview = r.Preview();
        var fresh = true;
        final c = owner(
          checker,
          preview,
          authorize: () {
            if (!fresh) throw StateError('changed');
          },
        );
        c.prepareReview();
        final token = c.review!;
        final pending = c.confirm(token);
        await c.confirm(token);
        c.prepareReview();
        expect(checker.calls, 1);
        expect(c.busy, true);
        if (action == 'stop') c.stop();
        if (action == 'dispose') c.dispose();
        if (action == 'source-change') fresh = false;
        checker.pending!.complete(counts(c.saved));
        await pending;
        expect(c.result, isNull);
        expect(c.busy, false);
        expect(preview.starts + preview.opens + preview.stops, 0);
        if (!c.isDisposed) c.dispose();
      },
    );
  }
  testWidgets(
    'deadline blocks overlap until read settles and fresh retry succeeds',
    (tester) async {
      final checker = Checker()..pending = Completer();
      final preview = r.Preview();
      final c = owner(checker, preview, deadline: const Duration(seconds: 1));
      c.prepareReview();
      final token = c.review!;
      final pending = c.confirm(token);
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(c.error, contains('deadline'));
      c.prepareReview();
      await c.confirm(token);
      expect(checker.calls, 1);
      checker.pending!.complete(counts(c.saved));
      await pending;
      expect(c.result, isNull);
      expect(c.error, contains('read has returned'));
      checker.pending = null;
      c.prepareReview();
      await c.confirm(c.review!);
      expect(c.result, isNotNull);
      expect(preview.starts + preview.opens + preview.stops, 0);
      c.dispose();
    },
  );
  for (final action in ['stop', 'dispose']) {
    test('reentrant authority $action prevents dispatch', () async {
      final check = Checker();
      final preview = r.Preview();
      late HtmlReviewedProjectCheckController c;
      c = owner(
        check,
        preview,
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
      c.prepareReview();
      await c.confirm(c.review!);
      expect(check.calls, 0);
      expect(c.result, isNull);
      expect(preview.starts + preview.opens + preview.stops, 0);
      if (!c.isDisposed) c.dispose();
    });
  }
  for (final bad in [
    const HtmlReviewedRunnerResult(
      operation: RunnerOperation.run,
      status: RunnerResultStatus.completed,
      detail: 'foreign',
    ),
    const HtmlReviewedRunnerResult(
      operation: RunnerOperation.checkSources,
      status: RunnerResultStatus.unsupported,
      detail: 'unavailable',
    ),
    const HtmlReviewedRunnerResult(
      operation: RunnerOperation.checkSources,
      status: RunnerResultStatus.completed,
      detail: 'missing counts',
    ),
    const HtmlReviewedRunnerResult(
      operation: RunnerOperation.checkSources,
      status: RunnerResultStatus.completed,
      detail: 'wrong counts',
      files: 2,
      bytes: 0,
    ),
    HtmlReviewedRunnerResult(
      operation: RunnerOperation.checkSources,
      status: RunnerResultStatus.completed,
      detail: 'unexpected preview',
      files: 2,
      bytes: counts(f.saved()).bytes,
      previewUrl: Uri.parse('http://127.0.0.1/'),
    ),
  ]) {
    test(
      'invalid runner result ${bad.detail} never becomes identity evidence',
      () async {
        final c = HtmlReviewedProjectCheckController(
          saved: f.saved(),
          authorizeSource: () {},
          runner: BadRunner(bad),
        );
        c.prepareReview();
        await c.confirm(c.review!);
        expect(c.result, isNull);
        expect(c.error, isNotNull);
        c.dispose();
      },
    );
  }
  test('actual native identity reads exact files and refuses owner edits without changing source', () async {
    final temp = await Directory.systemTemp.createTemp(
      'asg-reviewed-project-check-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final dir = await temp.resolveSymbolicLinks();
    final source = f.source();
    for (final entry in source.files.entries) {
      await File('$dir/${entry.key}').writeAsString(entry.value);
    }
    final saved = SavedReviewedHtml(
      projectId: 'native-check',
      directory: dir,
      proposal: source,
      locallyEdited: true,
    );
    final c = HtmlReviewedProjectCheckController(
      saved: saved,
      authorizeSource: () {},
    );
    c.prepareReview();
    await c.confirm(c.review!);
    expect(c.error, isNull);
    expect(c.result!.bytes, counts(saved).bytes);
    await File('$dir/index.html').writeAsString('Owner edit');
    c.prepareReview();
    await c.confirm(c.review!);
    expect(c.result, isNull);
    expect(c.error, isNotNull);
    expect(await File('$dir/index.html').readAsString(), 'Owner edit');
    c.dispose();
  }, skip: !Platform.isMacOS);
}
