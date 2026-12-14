// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_preview_controller.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/html/html_reviewed_preview.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Standalone supplied passive service; no host, renderer, launcher or test imports.
class SuppliedPreview implements HtmlReviewedPreview {
  int starts = 0, stops = 0, opens = 0;
  Completer<Uri>? startup;
  Completer<void>? opening;
  void Function()? authority, onStop;
  String? stopFailure;
  @override
  bool get supported => true;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    starts++;
    authority = authorizeRead;
    authorizeRead();
    return startup == null
        ? Uri.parse('http://127.0.0.1:123/supplied/')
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
    if (stopFailure == 'sync') throw StateError('private sync failure');
    if (stopFailure == 'async') {
      return Future<void>.error(StateError('private async failure'));
    }
    return Future<void>.value();
  }
}

HtmlSourceProposal proposal() => HtmlSourceProposal.decode(
  jsonEncode({
    'summary': 'Reviewed',
    'files': {
      'index.html': '<!doctype html><h1>Passive</h1>',
      'styles.css': 'h1 {color: green;}',
    },
  }),
);
HtmlReviewedPreviewController owner(
  SuppliedPreview preview, {
  void Function()? authorize,
}) => HtmlReviewedPreviewController(
  proposal: proposal(),
  directory: '/fixture/site',
  preview: preview,
  authorizeSource: authorize ?? () {},
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'original deadline revokes late startup without releasing pending work',
    (tester) async {
      final preview = SuppliedPreview()..startup = Completer<Uri>();
      final c = HtmlReviewedPreviewController(
        proposal: proposal(),
        directory: '/fixture/site',
        preview: preview,
        authorizeSource: () {},
        deadline: const Duration(seconds: 1),
      );
      final pending = c.confirm();
      expect(preview.starts, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(c.locked, true);
      expect(preview.authority, throwsStateError);
      await c.confirm();
      expect(preview.starts, 1);
      preview.startup!.complete(Uri.parse('http://127.0.0.1:123/late/'));
      await tester.pump();
      await pending;
      expect(c.busy, false);
      expect(c.url, null);
      expect(preview.opens, 0);
      c.dispose();
    },
  );
  for (final action in ['confirm', 'stop', 'open']) {
    for (final finalNotification in [false, true]) {
      test(
        '$action ${finalNotification ? 'final' : 'busy'} notification retires safely',
        () async {
          final preview = SuppliedPreview();
          final c = owner(preview);
          if (action != 'confirm') await c.confirm();
          final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
          FlutterError.onError = errors.add;
          try {
            var sawBusy = false;
            c.addListener(() {
              final busy = c.busy || c.stopping || c.opening;
              if (busy) sawBusy = true;
              if (finalNotification ? sawBusy && !busy : busy) {
                c.dispose();
              }
            });
            if (action == 'confirm') {
              await c.confirm();
            } else if (action == 'stop') {
              await c.stop();
            } else {
              await c.open();
            }
            await Future<void>.delayed(Duration.zero);
            expect(errors, isEmpty);
            expect(c.isDisposed, true);
            expect(c.url, null);
            expect(
              preview.starts,
              action == 'confirm' && !finalNotification ? 0 : 1,
            );
            expect(
              preview.opens,
              action == 'open' && finalNotification ? 1 : 0,
            );
            expect(
              preview.stops,
              action == 'stop' || action == 'confirm' && !finalNotification
                  ? 2
                  : 1,
            );
            final stops = preview.stops,
                starts = preview.starts,
                opens = preview.opens;
            c.dispose();
            await c.confirm();
            await c.open();
            await c.stop();
            expect(preview.stops, stops);
            expect(preview.starts, starts);
            expect(preview.opens, opens);
          } finally {
            FlutterError.onError = old;
            c.dispose();
          }
        },
      );
    }
  }
  for (final failure in ['none', 'sync', 'async']) {
    test(
      'original dispose cleanup stays once under $failure failure and reentry',
      () async {
        final preview = SuppliedPreview();
        final c = owner(preview);
        await c.confirm();
        preview.stopFailure = failure;
        preview.onStop = () {
          c.dispose();
          unawaited(c.stop());
        };
        c.dispose();
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(preview.stops, 1);
        expect(c.url, null);
        expect(c.isDisposed, true);
        expect(preview.authority, throwsStateError);
      },
    );
  }
  test('original pending startup cleans late result without retired URL or browser dispatch', () async {
    final preview = SuppliedPreview()..startup = Completer();
    final c = owner(preview);
    final pending = c.confirm();
    expect(preview.starts, 1);
    c.dispose();
    expect(preview.stops, 1);
    preview.startup!.complete(Uri.parse('http://127.0.0.1:123/late/'));
    await pending;
    expect(preview.stops, 2);
    expect(c.url, null);
    await c.open();
    expect(preview.opens, 0);
  });
  test(
    'source authority remains checked before after and browser dispatch',
    () async {
      var fresh = false;
      final preview = SuppliedPreview();
      final c = owner(
        preview,
        authorize: () {
          if (!fresh) throw StateError('revoked');
        },
      );
      await c.confirm();
      expect(preview.starts, 0);
      fresh = true;
      preview.startup = Completer();
      final pending = c.confirm();
      expect(preview.starts, 1);
      fresh = false;
      preview.startup!.complete(Uri.parse('http://127.0.0.1:123/late/'));
      await pending;
      expect(c.url, null);
      fresh = true;
      preview.startup = null;
      await c.confirm();
      expect(c.url, isNotNull);
      fresh = false;
      await c.open();
      expect(preview.opens, 0);
      expect(c.url, null);
      c.dispose();
    },
  );
  test('held browser request remains owned until return and publishes nothing after retirement', () async {
    final preview = SuppliedPreview()..opening = Completer();
    final c = owner(preview);
    await c.confirm();
    final pending = c.open();
    expect(preview.opens, 1);
    c.dispose();
    await c.open();
    expect(preview.opens, 1);
    expect(c.url, null);
    preview.opening!.complete();
    await pending;
    expect(c.opening, false);
    expect(preview.stops, 1);
  });
}
