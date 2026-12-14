// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/html_preview_controller.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/services/html/html_preview.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class SuppliedPreview implements HtmlPreview {
  int starts = 0, stops = 0, opens = 0;
  Completer<Uri>? startup;
  Completer<void>? opening, cleanup;
  String? stopFailure;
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
    return startup == null
        ? Uri.parse('http://127.0.0.1:123/fixture/')
        : startup!.future;
  }

  @override
  Future<void> open() async {
    opens++;
    await opening?.future;
  }

  @override
  Future<void> stop() {
    stops++;
    onStop?.call();
    if (stopFailure == 'sync') throw StateError('private sync cleanup');
    if (stopFailure == 'async') {
      return Future<void>.error(StateError('private async cleanup'));
    }
    return cleanup?.future ?? Future<void>.value();
  }
}

HtmlExportRequest request() => HtmlExportRequest(
  input: HtmlSiteInput(title: 'Site', description: 'Standalone'),
  parent: '/fixture',
  folderName: 'site',
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'pending original open cannot publish or relaunch after retirement',
    () async {
      final service = SuppliedPreview()..opening = Completer<void>();
      final c = HtmlPreviewController(service);
      await c.start('/fixture/site', request());
      final pending = c.open();
      expect(service.opens, 1);
      c.dispose();
      expect(c.url, null);
      expect(service.stops, 1);
      await c.open();
      expect(service.opens, 1);
      service.opening!.complete();
      await pending;
      expect(c.opening, false);
      expect(c.notice, null);
      expect(c.url, null);
    },
  );
  test(
    'failed Stop remains blocked until original cleanup retry succeeds',
    () async {
      final service = SuppliedPreview();
      final c = HtmlPreviewController(service);
      await c.start('/fixture/site', request());
      service.stopFailure = 'async';
      await c.stop();
      expect(c.cleanupFailed, true);
      expect(c.url, null);
      await c.start('/fixture/site', request());
      expect(service.starts, 1);
      service.stopFailure = null;
      await c.stop();
      expect(c.cleanupFailed, false);
      await c.start('/fixture/site', request());
      expect(service.starts, 2);
      c.dispose();
    },
  );
  for (final action in ['start', 'stop', 'open']) {
    for (final finalNotification in [false, true]) {
      test(
        '$action ${finalNotification ? 'final' : 'busy'} notification retirement preserves cleanup',
        () async {
          final service = SuppliedPreview();
          final actual = HtmlPreviewController(service);
          if (action != 'start') await actual.start('/fixture/site', request());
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
            if (action == 'start') {
              await actual.start('/fixture/site', request());
            } else if (action == 'stop') {
              await actual.stop();
            } else {
              await actual.open();
            }
            await Future<void>.delayed(Duration.zero);
            expect(errors, isEmpty);
            expect(actual.isDisposed, true);
            expect(actual.url, null);
            expect(
              service.starts,
              action == 'start' && !finalNotification ? 0 : 1,
            );
            expect(
              service.opens,
              action == 'open' && finalNotification ? 1 : 0,
            );
            expect(service.stops, action == 'stop' ? 2 : 1);
            final stops = service.stops,
                starts = service.starts,
                opens = service.opens;
            actual.dispose();
            await actual.start('/fixture/site', request());
            await actual.stop();
            await actual.open();
            expect(service.stops, stops);
            expect(service.starts, starts);
            expect(service.opens, opens);
          } finally {
            FlutterError.onError = old;
            actual.dispose();
          }
        },
      );
    }
  }
  for (final failure in ['none', 'sync', 'async']) {
    test(
      'dispose cleanup remains once under $failure failure and reentrant Stop',
      () async {
        final service = SuppliedPreview();
        final actual = HtmlPreviewController(service);
        await actual.start('/fixture/site', request());
        service.stopFailure = failure;
        service.onStop = () {
          actual.dispose();
          unawaited(actual.stop());
        };
        actual.dispose();
        actual.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(service.stops, 1);
        expect(actual.url, null);
        expect(actual.isDisposed, true);
        expect(service.opens, 0);
      },
    );
  }
  test('late original startup cleans again without publishing or launching after retirement', () async {
    final service = SuppliedPreview()..startup = Completer();
    final c = HtmlPreviewController(service);
    final pending = c.start('/fixture/site', request());
    expect(service.starts, 1);
    c.dispose();
    expect(service.stops, 1);
    service.startup!.complete(Uri.parse('http://127.0.0.1:123/late/'));
    await pending;
    expect(service.stops, 2);
    expect(c.url, null);
    await c.open();
    expect(service.opens, 0);
  });
}
