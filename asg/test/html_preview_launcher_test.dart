// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/html/html_preview_host_native.dart';
import 'package:asg/services/html/html_preview_native.dart';
import 'package:asg/services/html/html_reviewed_preview_native.dart';
import 'package:asg/services/generation_preview_launcher_native.dart';
import 'package:asg/models/generation_preview_launch_failure.dart';

import 'generation_directory_creation_test.dart'
    show OwnedDirectoryProcess, directoryOutcome;

final uri = Uri.parse('http://127.0.0.1:1234/first/');

class Host extends HtmlPreviewHostNative {
  Uri? current = uri;
  int stops = 0;
  bool failStop = false;
  @override
  Uri? get url => current;
  @override
  Future<void> stop() async {
    stops++;
    current = null;
    if (failStop) throw StateError('PRIVATE serverstop');
  }
}

// This override exercises only controlled fixtures, not platform acceptance.
class ControlledHtmlPreview extends HtmlPreviewNative {
  ControlledHtmlPreview({required super.host, required super.launcher});
  @override
  bool get supported => true;
}

class TrackingLauncher extends NativeGenerationPreviewLauncher {
  int cancellations = 0;
  @override
  Future<void> cancelPending() {
    cancellations++;
    return super.cancelPending();
  }
}

void main() {
  for (final pipe in ['stdout', 'stderr']) {
    test('owned HTML $pipe failures stay private', () async {
      final child = OwnedDirectoryProcess();
      final host = Host();
      final escaped = <Object>[];
      final done = Completer<void>();
      Object? failure;
      runZonedGuarded(() async {
        final launcher = NativeGenerationPreviewLauncher(
          startLauncher: (_) async => child,
        );
        final p = ControlledHtmlPreview(host: host, launcher: launcher);
        final work = directoryOutcome(p.open());
        await Future<void>.delayed(Duration.zero);
        (pipe == 'stdout' ? child.output : child.errors).addError(
          StateError('PRIVATE_PIPE'),
        );
        child.finish();
        failure = await work;
        await Future<void>.delayed(Duration.zero);
        await p.stop();
        done.complete();
      }, (e, s) => escaped.add(e));
      await done.future.timeout(const Duration(seconds: 1));
      expect(escaped, isEmpty);
      expect(failure, isA<GenerationPreviewLaunchFailure>());
      expect(failure.toString(), isNot(contains('PRIVATE')));
    });
  }
  test(
    'Stop cleans late acquired handle and permits fresh explicit open',
    () async {
      final held = Completer<Process>();
      final child = OwnedDirectoryProcess();
      var starts = 0;
      final host = Host();
      final launcher = NativeGenerationPreviewLauncher(
        startLauncher: (_) async {
          starts++;
          return starts == 1
              ? held.future
              : (OwnedDirectoryProcess()..finish());
        },
        timeout: const Duration(milliseconds: 100),
        cleanupTimeout: const Duration(milliseconds: 50),
      );
      final p = ControlledHtmlPreview(host: host, launcher: launcher);
      final opening = directoryOutcome(p.open());
      await Future<void>.delayed(Duration.zero);
      final stopping = directoryOutcome(p.stop());
      expect(host.current, isNull);
      held.complete(child);
      expect(await opening, isA<GenerationPreviewLaunchFailure>());
      expect(await stopping, isNull);
      expect(child.signals, [ProcessSignal.sigkill]);
      expect(launcher.busy, false);
      host.current = Uri.parse('http://127.0.0.1:1234/fresh/');
      await p.open();
      expect(starts, 2);
      await p.stop();
    },
  );
  test(
    'unknown exit keeps reservation while Stop still closes preview',
    () async {
      final child = OwnedDirectoryProcess(
        killFailure: StateError('PRIVATE_KILL'),
      );
      var starts = 0;
      final host = Host();
      final launcher = NativeGenerationPreviewLauncher(
        startLauncher: (_) async {
          starts++;
          return child;
        },
        timeout: const Duration(milliseconds: 20),
        cleanupTimeout: const Duration(milliseconds: 20),
      );
      final p = ControlledHtmlPreview(host: host, launcher: launcher);
      try {
        final opening = directoryOutcome(p.open());
        await Future<void>.delayed(Duration.zero);
        expect(
          await directoryOutcome(p.stop()),
          isA<GenerationPreviewLaunchFailure>(),
        );
        expect(host.stops, 1);
        expect(host.current, isNull);
        expect(await opening, isA<GenerationPreviewLaunchFailure>());
        expect(launcher.busy, true);
        host.current = uri;
        expect(
          await directoryOutcome(p.open()),
          isA<GenerationPreviewLaunchFailure>(),
        );
        expect(starts, 1);
        child.finish();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(launcher.busy, false);
      } finally {
        child.releaseFixture();
        await directoryOutcome(p.stop());
      }
    },
  );
  test(
    'reviewed Stop delegates to both owned launcher and preview host',
    () async {
      final host = Host(), launcher = TrackingLauncher();
      final preview = NativeHtmlReviewedPreview(host: host, launcher: launcher);
      await preview.stop();
      expect(host.stops, 1);
      expect(launcher.cancellations, 1);
    },
  );
  test('changed current URL refuses late acquisition success', () async {
    final host = Host(), delivery = Completer<Process>();
    var starts = 0;
    final launcher = NativeGenerationPreviewLauncher(
      startLauncher: (_) {
        starts++;
        return delivery.future;
      },
    );
    final preview = ControlledHtmlPreview(host: host, launcher: launcher);
    final opening = directoryOutcome(preview.open());
    await Future<void>.delayed(Duration.zero);
    host.current = uri.replace(path: '/changed/');
    delivery.complete(OwnedDirectoryProcess()..finish());
    expect(await opening, isA<GenerationPreviewLaunchFailure>());
    expect(starts, 1);
    expect(launcher.busy, false);
    await preview.stop();
  });
  test('server Stop failure cannot skip owned launcher cancellation', () async {
    final host = Host()..failStop = true, delivery = Completer<Process>();
    final launcher = NativeGenerationPreviewLauncher(
      startLauncher: (_) => delivery.future,
    );
    final preview = ControlledHtmlPreview(host: host, launcher: launcher);
    final opening = directoryOutcome(preview.open());
    await Future<void>.delayed(Duration.zero);
    final stopping = directoryOutcome(preview.stop());
    final child = OwnedDirectoryProcess();
    delivery.complete(child);
    expect(await opening, isA<GenerationPreviewLaunchFailure>());
    expect(await stopping, isA<StateError>());
    expect(child.signals, [ProcessSignal.sigkill]);
    expect(host.stops, 1);
    expect(launcher.busy, false);
  });
}
