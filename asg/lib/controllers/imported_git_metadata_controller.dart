// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../models/git_head_observation.dart';
import '../services/git_metadata_host.dart';
import '../services/runtime_setup_store.dart';
import 'base_controller.dart';

class ImportedGitMetadataController extends BaseController {
  ImportedGitMetadataController({
    required this.root,
    required this.host,
    required this.setupStore,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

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

  final String root;
  final GitMetadataHost host;
  final RuntimeSetupStore setupStore;
  final DateTime Function() _now;
  GitMetadataReadRequest? _confirmation;
  GitHeadObservation? _observation;
  DateTime? _readAt;
  String? _error;
  bool _busy = false, _stopRequested = false, _stale = false;
  bool _cleanupUncertain = false;
  Future<void>? _stopping;

  bool get supported => host.supported;
  bool get busy => _busy;
  bool get confirming => _confirmation != null;
  bool get stale => _stale;
  bool get cleanupUncertain => _cleanupUncertain;
  bool get stopping => _stopping != null;
  GitHeadObservation? get observation => _observation;
  DateTime? get readAt => _readAt;
  String? get error => _error;

  int _preparation = 0;

  Future<void> Function()? get stopAction {
    if (isDisposed || !busy || stopping) return null;
    final preparation = _preparation;
    return () async {
      if (preparation == _preparation) await cancel();
    };
  }

  /// Reads only application setup; the returned snapshot needs explicit consent.
  GitMetadataReadRequest? prepare() {
    if (isDisposed || busy || confirming || _cleanupUncertain) return null;
    // Loading setup can synchronously start a newer confirmation or retire us.
    final preparation = ++_preparation;
    if (!supported) {
      _error = 'Local metadata inspection is unavailable on this platform.';
      update();
      return null;
    }
    try {
      final python = setupStore.load().python.trim();
      if (isDisposed || preparation != _preparation) return null;
      if (!_absolute(root) || !_absolute(python)) {
        throw const FormatException();
      }
      _error = null;
      _confirmation = GitMetadataReadRequest(root: root, python: python);
      update();
      return _confirmation;
    } catch (_) {
      if (isDisposed || preparation != _preparation) return null;
      _error = 'Choose an existing absolute Python interpreter in Runtime setup before reading metadata. Saved settings have not been changed.';
      update();
      return null;
    }
  }

  static bool _absolute(String value) =>
      value.startsWith('/') &&
      value.length <= 4096 &&
      !value.codeUnits.any((c) => c < 32 || c == 127);

  Future<void> inspect(
    GitMetadataReadRequest request, {
    required bool confirmed,
  }) async {
    if (isDisposed || busy || !identical(request, _confirmation)) return;
    _confirmation = null;
    if (!confirmed) {
      update();
      return;
    }
    _busy = true;
    _stopRequested = false;
    _stopping = null;
    _error = null;
    _stale = _observation != null;
    update();
    try {
      // Listeners may synchronously stop or dispose during the busy notification.
      if (isDisposed || _stopRequested) return;
      final result = await host.inspect(request);
      if (isDisposed || _stopRequested) return;
      final readAt = _now();
      if (isDisposed || _stopRequested) return;
      _observation = result;
      _readAt = readAt;
      _stale = false;
    } catch (_) {
      if (!isDisposed && !_stopRequested) {
        _error = 'Metadata could not be read. Check the configured environment and folder, then retry. Any previous reading is retained.';
        _stale = _observation != null;
        _settleCleanup();
        update();
      }
    } finally {
      final stopping = _stopping;
      if (stopping != null) await stopping;
      _busy = false;
      _stopping = null;
      update();
    }
  }

  Future<void> cancel() async {
    if (isDisposed || !busy || _stopRequested) return;
    _stopRequested = true;
    _stale = _observation != null;
    _error = 'Inspection cancelled. Any previous reading is retained.';
    _settleCleanup();
    update();
    await _stopping;
  }

  void _settleCleanup() {
    _stopping ??= Future<void>.sync(host.cancel).catchError((Object _) {
      _cleanupUncertain = true;
      if (!isDisposed) {
        _error = 'Helper cleanup could not be confirmed. Reconcile the local helper before another inspection.';
        update();
      }
    });
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _confirmation = null;
    _stopRequested = true;
    try {
      _disposeNotifier();
    } finally {
      unawaited(Future<void>.sync(host.dispose).catchError((Object _) {}));
    }
  }
}
