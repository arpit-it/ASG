// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_export_controller.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/html/html_source_export.dart';
import 'package:asg/services/html/html_reviewed_source_check.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class SuppliedExporter implements HtmlReviewedSourceExport {
  int calls = 0;
  void Function()? authority;
  Completer<String>? pending;
  @override
  bool get supported => true;
  @override
  Future<String> exportReviewed({
    required HtmlReviewedExportRequest request,
    required HtmlReviewedExportRequest? confirmedRequest,
    required void Function() authorizeWrite,
  }) async {
    calls++;
    authority = authorizeWrite;
    authorizeWrite();
    return pending == null
        ? '${request.parent}/${request.folderName}'
        : pending!.future;
  }
}

class SuppliedPicker extends FolderPicker {
  int calls = 0;
  @override
  Future<String?> pick() async {
    calls++;
    return '/fixture';
  }
}

class SuppliedChecker implements HtmlReviewedSourceChecker {
  int calls = 0;
  void Function()? authority;
  Completer<HtmlReviewedSourceCheck>? pending;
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
    return pending == null
        ? const HtmlReviewedSourceCheck(files: 2, bytes: 60)
        : pending!.future;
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
HtmlReviewedExportController owner(
  SuppliedExporter exporter,
  SuppliedPicker picker,
  SuppliedChecker checker, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedExportController(
  proposal: proposal(),
  authorizeSource: authorize ?? () {},
  exporter: exporter,
  picker: picker,
  sourceChecker: checker,
  deadline: deadline,
)..editFolder('site');
Future<HtmlReviewedExportRequest> review(HtmlReviewedExportController c) async {
  await c.pickParent();
  c.prepareReview();
  return c.review!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final action in [
    'review',
    'pickerBusy',
    'pickerFinal',
    'exportBusy',
    'exportFinal',
    'checkBusy',
    'checkFinal',
  ]) {
    test(
      '$action notification retires safely with historical output retained',
      () async {
        final exporter = SuppliedExporter(),
            picker = SuppliedPicker(),
            checker = SuppliedChecker();
        final c = owner(exporter, picker, checker);
        final request = await review(c);
        if (action.startsWith('check')) await c.confirm(request);
        final priorDestination = c.destination,
            priorExports = exporter.calls,
            priorPicks = picker.calls;
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          c.addListener(() {
            final busy = c.busy || c.picking || c.checking;
            if (busy) sawBusy = true;
            final finalEvent = action.endsWith('Final');
            if (action == 'review' || (finalEvent ? sawBusy && !busy : busy)) {
              c.dispose();
            }
          });
          if (action == 'review') {
            c.prepareReview();
          } else if (action.startsWith('picker')) {
            await c.pickParent();
          } else if (action.startsWith('check')) {
            await c.checkExport();
          } else {
            await c.confirm(request);
          }
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(c.review, null);
          expect(c.sourceCheck, null);
          expect(
            exporter.calls,
            priorExports + (action == 'exportFinal' ? 1 : 0),
          );
          expect(checker.calls, action == 'checkFinal' ? 1 : 0);
          expect(picker.calls, priorPicks + (action == 'pickerFinal' ? 1 : 0));
          expect(
            c.destination,
            action == 'exportFinal' ? '/fixture/site' : priorDestination,
          );
          final destination = c.destination;
          await c.confirm(request);
          await c.checkExport();
          await c.pickParent();
          expect(c.destination, destination);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  for (final checking in [false, true]) {
    test(
      '${checking ? 'checkStop' : 'exportStop'} notification retires and rejects original late completion',
      () async {
        final exporter = SuppliedExporter(), checker = SuppliedChecker();
        final c = owner(exporter, SuppliedPicker(), checker);
        final request = await review(c);
        if (checking) {
          await c.confirm(request);
          checker.pending = Completer();
        } else {
          exporter.pending = Completer();
        }
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          final pending = checking ? c.checkExport() : c.confirm(request);
          c.addListener(() {
            if (checking
                ? c.checkStopped
                : c.error?.startsWith('Export stopped.') == true) {
              c.dispose();
            }
          });
          if (checking) {
            c.stopCheck();
          } else {
            c.stop();
          }
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(
            checking ? checker.authority : exporter.authority,
            throwsStateError,
          );
          if (checking) {
            checker.pending!.complete(
              const HtmlReviewedSourceCheck(files: 2, bytes: 60),
            );
          } else {
            exporter.pending!.complete('/fixture/site');
          }
          await pending;
          expect(c.sourceCheck, null);
          expect(c.destination, checking ? '/fixture/site' : null);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  test('original source prepost and getter authorization retain historical destination only', () async {
    var fresh = true;
    final exporter = SuppliedExporter(), checker = SuppliedChecker();
    final c = owner(
      exporter,
      SuppliedPicker(),
      checker,
      authorize: () {
        if (!fresh) throw StateError('revoked');
      },
    );
    final first = await review(c);
    c.editFolder('changed');
    await c.confirm(first);
    expect(exporter.calls, 0);
    c.prepareReview();
    final current = c.review!;
    fresh = false;
    await c.confirm(current);
    expect(exporter.calls, 0);
    fresh = true;
    c.prepareReview();
    await c.confirm(c.review!);
    await c.checkExport();
    expect(c.sourceCheck, isNotNull);
    final destination = c.destination;
    fresh = false;
    expect(c.sourceCheck, null);
    expect(c.destination, destination);
    fresh = true;
    expect(c.sourceCheck, isNotNull);
    c.prepareReview();
    exporter.pending = Completer();
    final pending = c.confirm(c.review!);
    fresh = false;
    exporter.pending!.complete('/fixture/changed');
    await pending;
    expect(c.destination, null);
    c.dispose();
  });
  test('export and source-check Stop scopes stay separate', () async {
    final exporter = SuppliedExporter()..pending = Completer();
    final checker = SuppliedChecker();
    final c = owner(exporter, SuppliedPicker(), checker);
    final request = await review(c);
    final pending = c.confirm(request);
    c.stopCheck();
    exporter.authority!();
    exporter.pending!.complete('/fixture/site');
    await pending;
    expect(c.destination, '/fixture/site');
    checker.pending = Completer();
    final read = c.checkExport();
    c.stop();
    checker.authority!();
    checker.pending!.complete(
      const HtmlReviewedSourceCheck(files: 2, bytes: 60),
    );
    await read;
    expect(c.sourceCheck, isNotNull);
    c.dispose();
  });
  testWidgets(
    'original export deadline holds pending work and rejects late promotion',
    (tester) async {
      final exporter = SuppliedExporter()..pending = Completer();
      final c = owner(
        exporter,
        SuppliedPicker(),
        SuppliedChecker(),
        deadline: const Duration(seconds: 1),
      );
      final request = await review(c);
      final pending = c.confirm(request);
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(exporter.authority, throwsStateError);
      await c.confirm(request);
      expect(exporter.calls, 1);
      exporter.pending!.complete('/fixture/site');
      await tester.pump();
      await pending;
      expect(c.destination, null);
      expect(c.review, null);
      c.dispose();
    },
  );
}
