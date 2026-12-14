// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/html_export_controller.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/html_source_check.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/html/html_source_export.dart';
import 'package:asg/services/html/html_source_check.dart';
import 'package:asg/services/html/html_preview.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class SuppliedExporter implements HtmlSourceExport {
  int calls = 0;
  void Function()? authority;
  Completer<String>? pending;
  @override
  bool get supported => true;
  @override
  Future<String> export({
    required HtmlExportRequest request,
    required HtmlExportRequest? confirmedRequest,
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

class SuppliedPreview implements HtmlPreview {
  int stops = 0, starts = 0, opens = 0;
  String? failure;
  void Function()? onStop;
  @override
  bool get supported => true;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSiteInput input,
    void Function()? authorizeRead,
  }) async {
    starts++;
    return Uri.parse('http://127.0.0.1:123/supplied/');
  }

  @override
  Future<void> open() async {
    opens++;
  }

  @override
  Future<void> stop() {
    stops++;
    onStop?.call();
    if (failure == 'sync') throw StateError('private');
    if (failure == 'async') {
      return Future<void>.error(StateError('private'));
    }
    return Future<void>.value();
  }
}

class SuppliedChecker implements HtmlSourceChecker {
  int calls = 0;
  void Function()? authority;
  Completer<HtmlSourceCheck>? pending;
  @override
  bool get supported => true;
  @override
  Future<HtmlSourceCheck> check({
    required String directory,
    required HtmlSiteInput input,
    required void Function() authorizeRead,
  }) async {
    calls++;
    authority = authorizeRead;
    authorizeRead();
    return pending == null
        ? const HtmlSourceCheck(files: 5, bytes: 123)
        : pending!.future;
  }
}

HtmlExportController owner(
  SuppliedExporter exporter,
  SuppliedPicker picker,
  SuppliedPreview preview, {
  SuppliedChecker? checker,
}) => HtmlExportController(
  exporter: exporter,
  folderPicker: picker,
  previewService: preview,
  sourceChecker: checker ?? SuppliedChecker(),
  initialInput: HtmlSiteInput(title: 'Site', description: 'Standalone'),
)..edit(folder: 'site');
Future<HtmlExportRequest> review(HtmlExportController c) async {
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
  ]) {
    test('$action notification retires without new export authority', () async {
      final exporter = SuppliedExporter(),
          picker = SuppliedPicker(),
          preview = SuppliedPreview();
      final c = owner(exporter, picker, preview);
      final request = await review(c);
      final pickerBefore = picker.calls;
      final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        var sawBusy = false;
        c.addListener(() {
          final busy = c.busy || c.picking;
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
        } else {
          await c.confirm(request);
        }
        await Future<void>.delayed(Duration.zero);
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(c.review, null);
        expect(c.preview.isDisposed, true);
        expect(preview.stops, 1);
        expect(exporter.calls, action == 'exportFinal' ? 1 : 0);
        expect(
          c.exportedDirectory,
          action == 'exportFinal' ? '/fixture/site' : null,
        );
        expect(picker.calls, pickerBefore + (action == 'pickerFinal' ? 1 : 0));
        final previous = c.exportedDirectory;
        await c.confirm(request);
        await c.pickParent();
        await c.startPreview();
        expect(c.exportedDirectory, previous);
        expect(preview.starts, 0);
      } finally {
        FlutterError.onError = old;
        c.dispose();
      }
    });
  }
  test('Stop notification retirement refuses late export publication without rollback', () async {
    final exporter = SuppliedExporter()..pending = Completer();
    final picker = SuppliedPicker(), preview = SuppliedPreview();
    final c = owner(exporter, picker, preview);
    final request = await review(c);
    final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      final pending = c.confirm(request);
      expect(exporter.calls, 1);
      c.addListener(() {
        if (c.stopped) c.dispose();
      });
      c.stop();
      expect(errors, isEmpty);
      expect(c.isDisposed, true);
      expect(exporter.authority, throwsStateError);
      exporter.pending!.complete('/fixture/site');
      await pending;
      expect(c.exportedDirectory, null);
      expect(preview.stops, 1);
    } finally {
      FlutterError.onError = old;
      c.dispose();
    }
  });
  for (final failure in ['none', 'sync', 'async']) {
    test(
      'original child disposal cleanup remains once under $failure errors and reentry',
      () async {
        final exporter = SuppliedExporter(), preview = SuppliedPreview();
        final c = owner(exporter, SuppliedPicker(), preview);
        preview.failure = failure;
        preview.onStop = () {
          c.dispose();
          c.stop();
        };
        c.dispose();
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(preview.stops, 1);
        expect(c.preview.isDisposed, true);
        expect(c.review, null);
        expect(exporter.calls, 0);
      },
    );
  }
  test('original single-use destination consent and source-check revocation remain guarded', () async {
    final exporter = SuppliedExporter(),
        checker = SuppliedChecker(),
        preview = SuppliedPreview();
    final c = owner(exporter, SuppliedPicker(), preview, checker: checker);
    final first = await review(c);
    c.edit(folder: 'changed');
    await c.confirm(first);
    expect(exporter.calls, 0);
    c.prepareReview();
    final current = c.review!;
    await c.confirm(current);
    await c.confirm(current);
    expect(exporter.calls, 1);
    expect(c.exportedDirectory, '/fixture/changed');
    checker.pending = Completer();
    final pending = c.checkExport();
    await Future<void>.delayed(Duration.zero);
    expect(checker.calls, 1);
    c.edit(title: 'Changed inputs');
    expect(checker.authority, throwsStateError);
    checker.pending!.complete(const HtmlSourceCheck(files: 5, bytes: 123));
    await pending;
    expect(c.sourceCheck, null);
    c.dispose();
  });
  testWidgets(
    'original export deadline retains pending work and rejects late success',
    (tester) async {
      final exporter = SuppliedExporter()..pending = Completer();
      final c = owner(exporter, SuppliedPicker(), SuppliedPreview());
      final request = await review(c);
      final pending = c.confirm(request);
      await tester.pump(const Duration(seconds: 10));
      expect(c.busy, true);
      expect(c.stopped, true);
      expect(exporter.authority, throwsStateError);
      await c.confirm(request);
      expect(exporter.calls, 1);
      exporter.pending!.complete('/fixture/site');
      await tester.pump();
      await pending;
      expect(c.exportedDirectory, null);
      expect(c.review, null);
      c.dispose();
    },
  );
}
