// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../models/html/html_source_proposal.dart';
import '../models/project_runner.dart';
import '../services/html/html_reviewed_preview.dart';
import '../services/html/html_reviewed_runner.dart';
import '../services/project_runner_registry.dart';
import 'base_controller.dart';

class HtmlReviewedPreviewController extends BaseController {
  HtmlReviewedPreviewController({
    required this.proposal,
    required this.directory,
    required this.authorizeSource,
    HtmlReviewedPreview? preview,
    this.deadline = const Duration(seconds: 10),
  }) : assert(deadline > Duration.zero),
       preview = preview ?? ProjectRunnerRegistry().reviewedHtmlRunner();
  bool _retired = false, _notifierDisposed = false;
  int _notificationDepth = 0;

  @override
  bool get isDisposed => _retired || super.isDisposed;

  @override
  void update() {
    if (isDisposed) return;
    _notificationDepth++;
    try {
      super.update();
    } finally {
      _notificationDepth--;
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (!_retired || _notificationDepth != 0 || _notifierDisposed) return;
    _notifierDisposed = true;
    super.dispose();
  }

  final HtmlSourceProposal proposal;
  final String directory;
  final void Function() authorizeSource;
  final HtmlReviewedPreview preview;
  final Duration deadline;
  bool busy = false, stopping = false, opening = false;
  bool _cleanupFailed = false;
  bool get cleanupFailed => _cleanupFailed;
  Uri? url;
  String? error;
  int _generation = 0;

  bool get supported => preview.supported;
  ProjectRunnerDescriptor? get runnerDescriptor => preview is HtmlReviewedRunner
      ? (preview as HtmlReviewedRunner).descriptor
      : null;
  String get runnerLimitations => HtmlReviewedRunner.limitations;
  bool get locked =>
      busy || stopping || opening || cleanupFailed || url != null;

  Future<void> confirm() async {
    if (isDisposed || locked || !supported) return;
    final generation = ++_generation;
    final elapsed = Stopwatch()..start();
    busy = true;
    error = null;
    update();
    void expire() {
      if (isDisposed || generation != _generation || !busy) return;
      unawaited(stop());
      if (isDisposed) return;
      error = 'Preview deadline reached. Waiting for startup to return; no result will be published.';
      update();
    }

    void requireCurrent() {
      if (isDisposed || generation != _generation) {
        throw StateError('Passive preview revoked.');
      }
      if (elapsed.elapsed >= deadline) {
        expire();
        throw StateError('Preview deadline reached.');
      }
    }

    void authorize() {
      requireCurrent();
      authorizeSource();
      // Authority callbacks can synchronously Stop or dispose this owner.
      requireCurrent();
    }

    final timer = Timer(deadline, expire);
    try {
      authorize();
      final result = await preview.start(
        directory: directory,
        proposal: proposal,
        authorizeRead: authorize,
      );
      authorize();
      url = result;
    } catch (_) {
      _generation++;
      url = null;
      if (!isDisposed) error ??= 'Preview failed, stopped or source review changed. Nothing was applied. Retry after startup returns.';
      try {
        await preview.stop();
      } catch (_) {
        if (!isDisposed) {
          _cleanupFailed = true;
          error = 'Preview cleanup failed. Source authority is revoked. Retry cleanup before starting another preview.';
        }
      }
    } finally {
      timer.cancel();
      // The deadline bounds startup, not the lifetime of a running preview.
      // Its retained source authority must remain usable until explicit Stop.
      elapsed.stop();
      busy = false;
      error = error?.replaceFirst(
        'Waiting for startup to return;',
        'Startup has returned;',
      );
      update();
    }
  }

  Future<void> open() async {
    if (isDisposed ||
        busy ||
        stopping ||
        opening ||
        cleanupFailed ||
        url == null) {
      return;
    }
    final generation = _generation;
    final previewUrl = url;
    final elapsed = Stopwatch()..start();
    opening = true;
    error = null;
    update();
    void expire() {
      if (isDisposed || generation != _generation || !opening) return;
      // Already-dispatched browser requests cannot be recalled.
      unawaited(stop());
      if (isDisposed) return;
      error = 'Browser launch deadline reached. Waiting for the launch request to return. An already-launched browser cannot be recalled.';
      update();
    }

    void requireOpening() {
      if (isDisposed ||
          generation != _generation ||
          url != previewUrl ||
          stopping ||
          cleanupFailed) {
        throw StateError('Browser opening revoked.');
      }
      if (elapsed.elapsed >= deadline) {
        expire();
        throw StateError('Browser launch deadline reached.');
      }
    }

    final timer = Timer(deadline, expire);
    try {
      // Notification and authority callbacks can synchronously Stop or dispose.
      // Recheck both boundaries before granting the service a browser dispatch.
      requireOpening();
      authorizeSource();
      requireOpening();
      await preview.open();
      requireOpening();
    } catch (_) {
      if (!isDisposed) error ??= 'Browser launch failed or source review changed. Stop the preview and retry. An already-launched browser cannot be recalled.';
      await stop();
    } finally {
      timer.cancel();
      elapsed.stop();
      error = error?.replaceFirst(
        'Waiting for the launch request to return.',
        'The launch request has returned.',
      );
      opening = false;
      update();
    }
  }

  Future<void> stop() async {
    if (isDisposed || stopping) return;
    _generation++;
    url = null;
    stopping = true;
    if (busy) error = 'Preview stopped. Waiting for startup to return; no result will be published.';
    update();
    try {
      await preview.stop();
      if (!isDisposed && _cleanupFailed) {
        _cleanupFailed = false;
        error = 'Preview cleanup completed. Exported files were retained. An already-dispatched browser launch may finish.';
      }
    } catch (_) {
      if (!isDisposed) {
        _cleanupFailed = true;
        error = 'Preview cleanup failed. Source authority is revoked. Retry cleanup before starting another preview.';
      }
    } finally {
      stopping = false;
      update();
    }
  }

  // Withdraw authority immediately; defer only active notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
    url = null;
    try {
      _disposeNotifier();
    } finally {
      // Original owned cleanup still runs once, including synchronous failure.
      unawaited(Future<void>.sync(preview.stop).catchError((Object _) {}));
    }
  }
}
