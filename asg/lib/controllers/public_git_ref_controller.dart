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
      _saveWithdrawn = false,
      _canSave = false,
      _cleanupUncertain = false;
  Future<void>? _stopping;
  bool _localRead = false;
  bool _localStopped = false;
  bool get supportsReload => store.canRefresh;
  bool get canReload =>
      supportsReload &&
      !isDisposed &&
      !busy &&
      !confirming &&
      !cleanupUncertain;

  // The displayed bookmark supplies only identifiers. It never grants a
  // lookup, a Save, or permission to use a newer bookmark after a reload.
  PublicGitRefRequest? Function()? get savedBranchAction {
    final request = _historical?.observation.request;
    final generation = _generation;
    bool available() =>
        !isDisposed && supported && !busy && !confirming && !cleanupUncertain;
    if (request == null || !request.supportsBranchLookup || !available()) {
      return null;
    }
    return () =>
        available() &&
            generation == _generation &&
            identical(request, _historical?.observation.request)
        ? request
        : null;
  }

  Future<void> Function()? get reloadAction {
    if (!canReload) return null;
    final previous = _generation;
    return () async {
      if (previous != _generation || !canReload) return;
      final generation = ++_generation;
      _busy = _localRead = true;
      _canSave = false;
      _error = null;
      update();
      try {
        if (isDisposed || generation != _generation) return;
        await store.refresh();
        if (isDisposed || generation != _generation) return;
        final saved = store.capture().previous;
        if (!isDisposed && generation == _generation) _historical = saved;
      } catch (_) {
        if (!isDisposed && generation == _generation) {
          _error = 'Could not reload the saved branch. Check the workspace and try again. Previous history is retained.';
        }
      } finally {
        _busy = _localRead = _localStopped = false;
        update();
      }
    };
  }

  bool get supported => client.supported;
  bool get busy => _busy || _saving;
  bool get confirming => _confirmation != null;
  bool get cleanupUncertain => _cleanupUncertain;
  bool get stopping => _localStopped || _saveWithdrawn || _stopping != null;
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
    if (busy) unawaited(cancel());
    update();
  }

  PublicGitRefRequest? prepare({
    required String owner,
    required String repository,
    required String branch,
  }) {
    if (isDisposed || busy || confirming || _cleanupUncertain) return null;
    final generation = _generation;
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
      if (!request.supportsBranchLookup) throw const FormatException();
      final snapshot = store.capture();
      if (isDisposed || generation != _generation || busy || confirming) {
        return null;
      }
      if (supportsReload &&
          snapshot.previous?.encode() != _historical?.encode()) {
        _canSave = false;
        _error = 'The saved branch changed. Reload saved history before reviewing again.';
        update();
        return null;
      }
      _prepared = snapshot;
      _confirmation = request;
      _error = null;
      update();
      return identical(_confirmation, request) ? request : null;
    } catch (_) {
      _error = 'Review supported public identifiers and save this workspace reference before continuing. Previous data is unchanged.';
      update();
      return null;
    }
  }

  Future<void> inspect(
    PublicGitRefRequest request, {
    required bool confirmed,
    bool Function()? stillCurrent,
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
    _localRead = store.canRefresh;
    update();
    bool current() => !isDisposed && generation == _generation;
    bool admitted() {
      if (!current()) return false;
      store.verify(snapshot);
      if (!current()) return false;
      if (stillCurrent != null) {
        if (!stillCurrent() || !current()) return false;
        // Page callbacks can also change the workspace or saved selection.
        store.verify(snapshot);
      }
      return current();
    }

    try {
      if (!current()) return;
      if (_localRead) await store.refresh();
      if (!admitted()) return;
      _localRead = false;
      final value = await client.inspect(request);
      if (!current()) return;
      if (value.request.digest != request.digest) throw const FormatException();
      if (store.canRefresh) {
        _localRead = true;
        await store.refresh();
      }
      if (!admitted()) return;
      _observation = value;
      _saveReview = snapshot;
      _canSave = true;
    } catch (error) {
      if (!isDisposed && generation == _generation) {
        if (_localRead) {
          _error = 'Could not verify the workspace or saved branch. Reload saved history before reviewing again.';
        } else {
          _error = error is PublicBranchReadFailure ? error.message : 'Public branch review failed or is unavailable. Any previous reading and saved selection remain unchanged.';
          _settle();
        }
        update();
      }
    } finally {
      final stopping = _stopping;
      if (stopping != null) await stopping;
      _busy = _localRead = _localStopped = false;
      _stopping = null;
      update();
    }
  }

  void _settle() {
    if (_stopping != null) return;
    // A client can request Stop synchronously from inside cancel().
    final cleanup = Completer<void>();
    _stopping = cleanup.future;
    cleanup.complete(
      Future<void>.sync(client.cancel).catchError((Object _) {
        _cleanupUncertain = true;
        if (!isDisposed) {
          _error = 'Transport cleanup could not be confirmed. Reconcile before another public branch request.';
          update();
        }
      }),
    );
  }

  Future<void> Function()? get stopAction {
    if (isDisposed || !busy || stopping) return null;
    final generation = _generation;
    return () async {
      if (generation == _generation) await cancel();
    };
  }

  Future<void> cancel() async {
    if (isDisposed || !busy || stopping) return;
    _generation++;
    _canSave = false;
    if (_localRead) {
      _localStopped = true;
      _error = 'Local branch check stopped. Previous history is retained.';
      update();
      return;
    }
    if (_saving) {
      // Keep Stop disabled until the pending transaction settles.
      _saveWithdrawn = true;
      _error = 'Save consent withdrawn. Reopen to confirm any commit that already completed.';
      update();
      return;
    }
    _error = 'Public branch review stopped. Previous data is retained.';
    _settle();
    update();
    await _stopping;
  }

  /// Bind a queued button press to this reading, even if a refresh returns
  /// the same commit or the same observation instance.
  Future<void> Function() get save => saveAction();

  Future<void> Function() saveAction({bool Function()? stillCurrent}) {
    final value = _observation, snapshot = _saveReview;
    final generation = _generation;
    if (!canSave || value == null || snapshot == null) return () async {};
    return () => _save(value, snapshot, generation, stillCurrent);
  }

  Future<void> _save(
    PublicGitRefObservation value,
    PublicGitRefSaveSnapshot snapshot,
    int generation,
    bool Function()? stillCurrent,
  ) async {
    bool current() =>
        !isDisposed &&
        generation == _generation &&
        identical(value, _observation) &&
        identical(snapshot, _saveReview);
    if (!canSave || !current() || stillCurrent?.call() == false) return;
    // Recheck before advancing the generation so a stale save cannot renew itself.
    if (!canSave || !current()) return;
    // A write consumes its own consent and retires the inspection controls.
    generation = ++_generation;
    _saving = true;
    _error = null;
    update();
    void authorize() {
      if (!current()) {
        throw StateError('Public branch consent changed.');
      }
    }

    try {
      authorize();
      final result = await store.save(
        value,
        snapshot,
        authorize: authorize,
        stillCurrent: stillCurrent,
      );
      if (current()) {
        _historical = result;
        _canSave = false;
      }
    } catch (_) {
      if (!current()) return;
      // A failed write can be retried only while its original workspace and
      // prior selection are still current. Restoring old bytes grants no retry.
      try {
        if (store.canRefresh) {
          await store.refresh();
          if (!current()) return;
        }
        store.verify(snapshot);
      } catch (_) {
        if (current()) {
          _canSave = false;
          _error = store.canRefresh
              ? 'The saved branch or workspace could not be confirmed. Reload saved history and review again.'
              : 'The workspace or saved selection changed. Reopen the branch review to confirm the saved history.';
        }
        return;
      }
      if (current()) {
        _error = 'Selection save could not be confirmed. The reviewed reading is retained. Retry saving explicitly or reopen if saved data changed.';
      }
    } finally {
      _saving = false;
      _saveWithdrawn = false;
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
