// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/html_preview_controller.dart';
import 'package:asg/controllers/html_export_controller.dart';
import 'package:asg/services/html/html_source_export.dart';
import 'package:asg/controllers/html_reviewed_preview_controller.dart';
import 'package:asg/services/html/html_preview.dart';
import 'package:asg/services/html/html_reviewed_preview.dart';

import 'html_reviewed_preview_test.dart' as f;

class Fixed extends Fake implements HtmlPreview {
  String mode = 'normal';
  int calls = 0;
  void Function()? callback;
  @override
  bool get supported => true;
  @override
  Future<void> stop() {
    calls++;
    final action = callback;
    callback = null;
    action?.call();
    if (mode == 'sync') throw StateError('PRIVATE_STOP');
    if (mode == 'async') return Future<void>.error(StateError('PRIVATE_STOP'));
    return Future.value();
  }
}

class Reviewed extends Fake implements HtmlReviewedPreview {
  String mode = 'normal';
  int calls = 0;
  void Function()? callback;
  @override
  bool get supported => true;
  @override
  Future<void> stop() {
    calls++;
    final action = callback;
    callback = null;
    action?.call();
    if (mode == 'sync') throw StateError('PRIVATE_STOP');
    if (mode == 'async') return Future<void>.error(StateError('PRIVATE_STOP'));
    return Future.value();
  }
}

class Export extends Fake implements HtmlSourceExport {
  @override
  bool get supported => true;
}

void main() {
  for (final kind in ['fixed', 'reviewed']) {
    for (final mode in ['sync', 'async', 'reentry']) {
      test('$kind disposal isolates cleanup $mode', () async {
        final fixed = Fixed(), reviewed = Reviewed();
        final c = kind == 'fixed'
            ? HtmlPreviewController(fixed)
            : HtmlReviewedPreviewController(
                proposal: f.source(),
                directory: '/export',
                authorizeSource: () {},
                preview: reviewed,
              );
        bool? closedAtCleanup;
        var notifications = 0;
        c.addListener(() => notifications++);
        void callback() {
          closedAtCleanup = c.isDisposed;
          c.update();
          if (mode == 'reentry') c.dispose();
        }

        if (kind == 'fixed') {
          fixed.mode = mode;
          fixed.callback = callback;
        } else {
          reviewed.mode = mode;
          reviewed.callback = callback;
        }
        expect(c.dispose, returnsNormally);
        expect(c.isDisposed, isTrue);
        expect(closedAtCleanup, isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(c.dispose, returnsNormally);
        c.update();
        expect(kind == 'fixed' ? fixed.calls : reviewed.calls, 1);
        expect(notifications, 0);
      });
    }
  }
  test(
    'export parent revokes before preview cleanup can reenter disposal',
    () async {
      final preview = Fixed();
      final c = HtmlExportController(
        exporter: Export(),
        previewService: preview,
      );
      bool? closedAtCleanup;
      preview.callback = () {
        closedAtCleanup = c.isDisposed;
        c.dispose();
      };
      expect(c.dispose, returnsNormally);
      expect(closedAtCleanup, isTrue);
      expect(c.isDisposed, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(c.dispose, returnsNormally);
      expect(preview.calls, 1);
    },
  );
}
