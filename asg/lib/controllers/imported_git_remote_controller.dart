// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../models/git_remote_observation.dart';
import '../services/git_remote_host.dart';
import '../services/runtime_setup_store.dart';
import 'base_controller.dart';

class ImportedGitRemoteController extends BaseController {
  ImportedGitRemoteController({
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
  final GitRemoteHost host;
  final RuntimeSetupStore setupStore;
  final DateTime Function() _now;
  GitRemoteReadRequest? _confirmation;
  GitRemoteObservation? _observation;
  DateTime? _readAt;
  String? _error;
  GitRemoteReadRequest? _active;
  bool _stopRequested = false, _stale = false;
  bool _cleanupUncertain = false;
  Future<void>? _stopping;

  bool get supported => host.supported;
  bool get busy => _active != null;
  bool get confirming => _confirmation != null;
  bool get stale => _stale;
  bool get cleanupUncertain => _cleanupUncertain;
  bool get stopping => _stopping != null;
  GitRemoteObservation? get observation => _observation;
  DateTime? get readAt => _readAt;
  String? get error => _error;

  int _preparation = 0;

  /// Reads only application setup; the returned snapshot needs explicit consent.
  GitRemoteReadRequest? prepare({String? metadataRoot, String? commonRoot}) {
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
      _confirmation = metadataRoot == null && commonRoot == null
          ? GitRemoteReadRequest(root: root, python: python)
          : GitRemoteReadRequest.linked(
              root: root,
              python: python,
              metadataRoot: metadataRoot ?? '',
              commonRoot: commonRoot ?? '',
            );
      update();
      return _confirmation;
    } catch (_) {
      if (isDisposed || preparation != _preparation) return null;
      _error = metadataRoot != null || commonRoot != null
          ? 'Review valid absolute working, private and common folders with an existing interpreter outside those folders. Nothing was read or saved.'
          : 'Choose an existing absolute Python interpreter in Runtime setup before reading metadata. Saved settings have not been changed.';
      update();
      return null;
    }
  }

  static bool _absolute(String value) =>
      value.startsWith('/') &&
      value.length <= 4096 &&
      !value.codeUnits.any((c) => c < 32 || c == 127);

  Future<void> inspect(
    GitRemoteReadRequest request, {
    required bool confirmed,
    bool Function()? stillCurrent,
  }) async {
    if (isDisposed || busy || !identical(request, _confirmation)) return;
    _confirmation = null;
    if (!confirmed) {
      update();
      return;
    }
    _active = request;
    _stopRequested = false;
    _stopping = null;
    _error = null;
    _stale = _observation != null;
    update();
    try {
      if (setupStore.load().python.trim() != request.python) {
        throw const FormatException();
      }
      // Listeners may synchronously stop or dispose during the busy notification.
      if (isDisposed || _stopRequested) return;
      if (stillCurrent != null) {
        if (!stillCurrent() || isDisposed || _stopRequested) return;
        if (setupStore.load().python.trim() != request.python) {
          throw const FormatException();
        }
        if (isDisposed || _stopRequested) return;
      }
      final result = await host.inspect(request);
      if (isDisposed || _stopRequested) return;
      if (setupStore.load().python.trim() != request.python) {
        throw const FormatException();
      }
      if (result.requestDigest != (request.linked ? request.digest : null)) {
        throw const FormatException();
      }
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
      _active = null;
      _stopping = null;
      update();
    }
  }

  // The same folder can be inspected again before the old button repaints.
  Future<void> Function()? get stopAction {
    final request = _active;
    if (request == null || isDisposed || stopping || _stopRequested) {
      return null;
    }
    return () async {
      if (identical(request, _active) && !stopping) await cancel();
    };
  }

  Future<void> cancel() async {
    if (isDisposed || !busy || stopping || _stopRequested) return;
    _stopRequested = true;
    _stale = _observation != null;
    _error = 'Inspection cancelled. Any previous reading is retained.';
    _settleCleanup();
    update();
    await _stopping;
  }

  void _settleCleanup() {
    if (_stopping != null) return;
    // A client can request Stop synchronously from inside cancel().
    final cleanup = Completer<void>();
    _stopping = cleanup.future;
    cleanup.complete(
      Future<void>.sync(host.cancel).catchError((Object _) {
        _cleanupUncertain = true;
        if (!isDisposed) {
          _error = 'Helper cleanup could not be confirmed. Reconcile the local helper before another inspection.';
          update();
        }
      }),
    );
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
