// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import '../models/public_git_ref.dart';
import '../services/public_git_ref_client.dart';
import '../services/public_git_ref_selection_store.dart';
import 'base_controller.dart';

class PublicGitRefController extends BaseController {
  PublicGitRefController({
    required this.root,
    required this.client,
    required this.store,
  }) {
    if (store.root != root) {
      throw ArgumentError('Public ref workspace mismatch.');
    }
    try {
      _historical = store.load();
    } catch (_) {
      _error = 'Saved public branch selection is unreadable. Previous data has been retained.';
    }
  }
  final String root;
  final PublicGitRefClient client;
  final PublicGitRefSelectionStore store;
  bool _retired = false, _notifierDisposed = false;
  int _notifications = 0, _generation = 0;
  @override
  bool get isDisposed => _retired || super.isDisposed;
  @override
  void update() {
    if (isDisposed) return;
    _notifications++;
    try {
      super.update();
    } finally {
      _notifications--;
      _retire();
    }
  }

  void _retire() {
    if (_retired && _notifications == 0 && !_notifierDisposed) {
      _notifierDisposed = true;
      super.dispose();
    }
  }

  PublicGitRefSelection? _historical;
  PublicGitRefObservation? _observation;
  PublicGitRefRequest? _confirmation;
  PublicGitRefSaveSnapshot? _prepared, _saveReview;
  String? _error;
  bool _busy = false,
      _saving = false,
      _canSave = false,
      _cleanupUncertain = false;
  Future<void>? _stopping;
  bool get supported => client.supported;
  bool get busy => _busy || _saving;
  bool get confirming => _confirmation != null;
  bool get cleanupUncertain => _cleanupUncertain;
  bool get stopping => _stopping != null;
  bool get canSave =>
      _canSave && !busy && !confirming && !_cleanupUncertain && !isDisposed;
  PublicGitRefSelection? get historical => _historical;
  PublicGitRefObservation? get observation => _observation;
  String? get error => _error;
  void inputsChanged() {
    if (isDisposed) return;
    _generation++;
    _confirmation = null;
    _prepared = null;
    _canSave = false;
    if (_busy) unawaited(cancel());
    update();
  }

  PublicGitRefRequest? prepare({
    required String owner,
    required String repository,
    required String branch,
  }) {
    if (isDisposed || busy || confirming || _cleanupUncertain) return null;
    if (!supported) {
      _error = 'Public branch review is unavailable on this platform.';
      update();
      return null;
    }
    try {
      final request = PublicGitRefRequest(
        owner: owner,
        repository: repository,
        branch: branch,
      );
      _prepared = store.capture();
      _confirmation = request;
      _error = null;
      update();
      return _confirmation;
    } catch (_) {
      _error = 'Review supported public identifiers and save this workspace reference before continuing. Previous data is unchanged.';
      update();
      return null;
    }
  }

  Future<void> inspect(
    PublicGitRefRequest request, {
    required bool confirmed,
  }) async {
    if (isDisposed || busy || !identical(request, _confirmation)) return;
    final snapshot = _prepared;
    _confirmation = null;
    _prepared = null;
    if (!confirmed || snapshot == null) {
      update();
      return;
    }
    final generation = ++_generation;
    _busy = true;
    _canSave = false;
    _error = null;
    _stopping = null;
    update();
    try {
      if (isDisposed || generation != _generation) return;
      store.verify(snapshot);
      final value = await client.inspect(request);
      if (isDisposed || generation != _generation) return;
      store.verify(snapshot);
      if (value.request.digest != request.digest) throw const FormatException();
      _observation = value;
      _saveReview = snapshot;
      _canSave = true;
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _error = 'Public branch review failed or is unavailable. Any previous reading and saved selection remain unchanged.';
        _settle();
      }
    } finally {
      final stopping = _stopping;
      if (stopping != null) await stopping;
      _busy = false;
      _stopping = null;
      update();
    }
  }

  void _settle() {
    _stopping ??= Future<void>.sync(client.cancel).catchError((Object _) {
      _cleanupUncertain = true;
      if (!isDisposed) {
        _error = 'Transport cleanup could not be confirmed. Reconcile before another public branch request.';
        update();
      }
    });
  }

  Future<void> cancel() async {
    if (isDisposed || (!_busy && !_saving) || _stopping != null) return;
    _generation++;
    _canSave = false;
    if (_saving) {
      _error = 'Save consent withdrawn. Reopen to confirm any commit that already completed.';
      update();
      return;
    }
    _error = 'Public branch review stopped. Previous data is retained.';
    _settle();
    update();
    await _stopping;
  }

  Future<void> save() async {
    final value = _observation, snapshot = _saveReview;
    if (!canSave || value == null || snapshot == null) return;
    final generation = _generation;
    _saving = true;
    _error = null;
    update();
    void authorize() {
      if (isDisposed ||
          generation != _generation ||
          !identical(value, _observation) ||
          !identical(snapshot, _saveReview)) {
        throw StateError('Public branch consent changed.');
      }
    }

    try {
      authorize();
      final result = await store.save(value, snapshot, authorize: authorize);
      if (!isDisposed) {
        _historical = result;
        _canSave = false;
      }
    } catch (_) {
      if (!isDisposed) _error = 'Selection save could not be confirmed. The reviewed reading is retained; retry saving explicitly or reopen if saved data changed.';
    } finally {
      _saving = false;
      update();
    }
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _generation++;
    _confirmation = null;
    try {
      _retire();
    } finally {
      unawaited(Future<void>.sync(client.dispose).catchError((Object _) {}));
    }
  }
}
