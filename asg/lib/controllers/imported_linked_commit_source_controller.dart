// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';
import 'dart:convert';

import 'imported_advisory_controller.dart';
import '../models/saved_linked_source_advisory_context.dart';
import '../services/saved_linked_source_advisory_store.dart';
import '../services/requirements_store.dart';
import '../services/inspected_folder_store.dart';
import '../services/model_provider.dart';

import '../models/public_git_ref_local_source_selection.dart';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/imported_commit_source_observation.dart';
import '../models/imported_linked_commit_context.dart';
import '../models/project_inspection.dart';
import '../models/imported_linked_commit_source_history.dart';
import '../models/imported_linked_commit_source_intent.dart';
import '../models/imported_linked_commit_source_observation.dart';
import '../models/project_source_observation.dart';
import '../services/imported_linked_commit_source_host.dart';
import '../services/imported_linked_commit_source_store.dart';
import 'base_controller.dart';
import 'imported_head_index_controller.dart';

class ImportedLinkedCommitSourceController extends BaseController {
  ImportedLinkedCommitSourceController({
    required this.root,
    required this.head,
    required this.store,
    required this.host,
    String Function()? readId,
  }) : _readId = readId ?? _nonce {
    head.addListener(_headChanged);
    _cleanupChanges = store.cleanupChanges.listen((_) => update());
    try {
      _history = store.history(root);
      _observation = _history?.latest.observation;
      _resultRequest = _history?.latest.request;
    } catch (_) {
      _error = 'Saved source history could not be read. Preserve it and reconcile storage before retrying.';
    }
  }
  late final StreamSubscription<void> _cleanupChanges;
  final String root;
  final ImportedHeadIndexController head;
  final ImportedLinkedCommitSourceStore store;
  final ImportedLinkedCommitSourceHost host;
  final String Function() _readId;
  PublicGitRefLocalSourceSelection? _publicTarget, _publicConfirmation;
  PublicGitRefLocalSourceSelection? get publicTarget => _publicTarget;
  PublicGitRefLocalSourceSelection? get preparedPublicTarget =>
      identical(_confirmation, _selected?.request)
      ? _selected?.publicTarget
      : null;
  String _commit = '';
  List<String> _paths = const [];
  String get commit => _commit;
  String? get commitError =>
      _commit.isEmpty || ImportedCommitReadRequest.validCommit(_commit)
      ? null
      : 'Enter the full commit ID using 40 lowercase hexadecimal characters '
            '(0–9 and a–f). An all-zero ID is invalid.';
  List<String> get paths => _paths;
  String? get pathError =>
      switch (ProjectSourceObservation.selectionIssue(_paths)) {
        SourcePathIssue.empty || null => null,
        SourcePathIssue.tooMany => 'Select at most four Dart files.',
        SourcePathIssue.duplicate =>
          'Remove duplicate paths. Capitalization does not distinguish files.',
        SourcePathIssue.invalid =>
          'Use relative Dart paths under lib/ or test/ with simple file names.',
      };
  void setCommit(String value) {
    if (isDisposed || value == _commit) return;
    _commit = value;
    _publicTarget = null;
    _invalidate();
  }

  void setPathText(String value) =>
      setPaths(value.split('\n').where((p) => p.isNotEmpty).toList());
  void setPaths(List<String> value) {
    if (isDisposed) return;
    final next = List<String>.of(value)..sort();
    if (jsonEncode(next) == jsonEncode(_paths)) return;
    _paths = List.unmodifiable(next);
    _invalidate();
  }

  bool _checkingTarget = false;
  bool get checkingTarget => _checkingTarget;

  // A manual edit retires public target consent even if the text is restored.
  void _invalidate() {
    _valid = false;
    _confirmation = null;
    _publicConfirmation = null;
    _planningConfirmation = null;
    _planningSelected = null;
    if (_busy) unawaited(cancel());
    update();
  }

  ImportedLinkedCommitSourceSnapshot? _selected;
  ImportedLinkedPlanningSelection? _planningSelected;
  ImportedLinkedCommitContext? _planningConfirmation;
  ImportedLinkedCommitSourceIntent? _confirmation, _resultRequest;
  ImportedLinkedCommitSourceObservation? _observation;
  ImportedLinkedCommitSourceHistory? _history;
  Map<String, String?>? _resultInputs;
  Object? _lease;
  int _generation = 0;
  bool _busy = false, _working = false, _stopped = false, _valid = false;
  String? _error;
  final _retirement = ValueNotifier<bool>(false);

  /// Final lifecycle signal only; it grants no source or planning authority.
  ValueListenable<bool> get retirement => _retirement;
  bool _retired = false, _applicationPending = false;
  bool _cancelPending = false, _disposePending = false, _cleanupFailed = false;
  int _notificationDepth = 0;
  bool _notifierDisposed = false;
  Future<void>? _cancelFuture, _disposeFuture;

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

  void _releaseIfSafe() {
    final lease = _lease;
    if (lease == null ||
        _applicationPending ||
        _cancelPending ||
        _disposePending ||
        _cleanupFailed ||
        !host.cleanupConfirmed) {
      return;
    }
    try {
      store.requireLease(lease);
      store.release(lease);
      _lease = null;
    } catch (_) {
      _cleanupFailed = true;
    }
  }

  bool get supported => host.supported;
  bool get busy => _busy;
  bool get confirming =>
      _confirmation != null ||
      _publicConfirmation != null ||
      _planningConfirmation != null;
  bool get stopping => _working && _stopped;
  bool get cleanupUncertain => _cleanupFailed || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  String? get error => _error;
  ImportedLinkedCommitSourceObservation? get observation => _observation;
  ImportedLinkedCommitSourceObservation? get lastObserved =>
      _history?.lastObserved?.observation;
  ImportedLinkedCommitSourceIntent? get resultRequest => _resultRequest;
  bool get canPrepare =>
      !isDisposed &&
      !_busy &&
      !confirming &&
      supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      head.observationCurrent &&
      head.observation?.observed == true &&
      head.resultRequest?.directDirectory == false &&
      ImportedCommitReadRequest.validCommit(_commit) &&
      ProjectSourceObservation.validSelection(_paths);
  bool get canStop => !isDisposed && _busy && !_stopped;
  bool get canPreparePlanning =>
      !isDisposed &&
      !_busy &&
      !confirming &&
      !cleanupUncertain &&
      !store.readBusy &&
      observationCurrent &&
      _observation?.observed == true &&
      _history?.latest.observation.observed == true;
  bool get _headMatches {
    final selected = _selected;
    if (selected == null ||
        !head.observationCurrent ||
        head.observation?.observed != true ||
        head.resultRequest?.digest != selected.request.headRequestDigest ||
        _commit != selected.request.commit ||
        jsonEncode(_paths) != jsonEncode(selected.request.selectedPaths)) {
      return false;
    }
    return sha256
            .convert(utf8.encode(head.observation!.recordJson))
            .toString() ==
        selected.request.headObservationDigest;
  }

  bool get observationCurrent {
    if (isDisposed ||
        !_valid ||
        !_headMatches ||
        _stopped ||
        _resultInputs == null) {
      return false;
    }
    try {
      store.requireInputs(_resultInputs!);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _headChanged() {
    if (isDisposed) return;
    if (_checkingTarget ||
        _publicConfirmation != null ||
        (_selected != null && !_headMatches)) {
      _invalidate();
    } else {
      update();
    }
  }

  static String _nonce() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _alive(int generation) {
    if (isDisposed ||
        generation != _generation ||
        _stopped ||
        (_selected != null && !_headMatches)) {
      throw StateError('Source read stopped or inputs changed.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  /// App-record inspection only. The returned object is single-use consent data.
  bool get canReviewPublicTarget =>
      !isDisposed && !_busy && !confirming && _publicPrerequisites;
  bool get _publicPrerequisites =>
      supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      head.observationCurrent &&
      head.observation?.observed == true &&
      head.resultRequest?.directDirectory == false;

  bool reviewingPublicTarget(PublicGitRefLocalSourceSelection target) =>
      !isDisposed && identical(_publicConfirmation, target);

  Future<PublicGitRefLocalSourceSelection?> preparePublicTarget({
    bool Function()? stillCurrent,
  }) async {
    if (!canReviewPublicTarget) return null;
    return _checkPublicTarget(stillCurrent: stillCurrent);
  }

  Future<void> acceptPublicTarget(
    PublicGitRefLocalSourceSelection expected, {
    required bool confirmed,
    bool Function()? stillCurrent,
  }) async {
    if (_busy || !reviewingPublicTarget(expected)) {
      return;
    }
    _publicConfirmation = null;
    if (!confirmed) {
      update();
      return;
    }
    await _checkPublicTarget(expected: expected, stillCurrent: stillCurrent);
  }

  // Refresh on each side of the dialog. A peer change must never silently
  // substitute a different target for the one the user just reviewed.
  Future<PublicGitRefLocalSourceSelection?> _checkPublicTarget({
    PublicGitRefLocalSourceSelection? expected,
    bool Function()? stillCurrent,
  }) async {
    final generation = ++_generation;
    _busy = _checkingTarget = true;
    _stopped = false;
    _error = null;
    update();
    bool current() => !isDisposed && !_stopped && _generation == generation;
    PublicGitRefLocalSourceSelection? selected;
    var applied = false;
    try {
      if (!current()) return null;
      await store.refreshPublicTarget(root);
      if (!current() || stillCurrent?.call() == false) return null;
      // The page callback can synchronously retire this review.
      if (!current()) return null;
      if (!_publicPrerequisites) {
        throw StateError('Local source review prerequisites changed.');
      }
      if (expected == null) {
        selected = store.capturePublicTarget(root);
        if (_publicPrerequisites && current()) _publicConfirmation = selected;
      } else {
        store.requirePublicTarget(root, expected);
        if (!_publicPrerequisites || !current()) return null;
        _publicTarget = expected;
        _commit = expected.commit;
        applied = true;
      }
    } catch (_) {
      if (current()) {
        _error = expected == null
            ? 'Saved public commit cannot be reviewed. Check the saved selection and workspace. No local files were read.'
            : 'Saved public commit or local review inputs changed. Review again. Existing draft and readings are retained.';
      }
    } finally {
      _busy = _checkingTarget = false;
      if (applied) {
        _invalidate();
      } else {
        update();
      }
    }
    return identical(selected, _publicConfirmation) ? selected : null;
  }

  bool get canCreateAdvisory =>
      !isDisposed &&
      !busy &&
      !confirming &&
      !cleanupUncertain &&
      error == null &&
      observationCurrent &&
      observation?.observed == true;
  ImportedAdvisoryController? createAdvisory(
    ProjectInspection inspection, {
    ProviderFactory? createProvider,
  }) {
    final selected = captureAdvisoryStore(inspection);
    if (selected == null) return null;
    return ImportedAdvisoryController(
      inspection: inspection,
      context: selected.context,
      store: selected,
      createProvider: createProvider,
    );
  }

  SavedLinkedSourceAdvisoryStore? captureAdvisoryStore(
    ProjectInspection inspection,
  ) {
    if (isDisposed ||
        busy ||
        confirming ||
        cleanupUncertain ||
        error != null ||
        !observationCurrent ||
        observation?.observed != true ||
        inspection.root != root) {
      return null;
    }
    try {
      store.requireInputs(_resultInputs!);
      final raw = store.records.getString(
        ImportedLinkedCommitSourceStore.key(root),
      );
      if (raw == null) throw StateError('Source history unavailable.');
      final latest = ImportedLinkedCommitSourceHistory.decode(raw).latest;
      if (latest.request.digest != _resultRequest?.digest ||
          latest.observation.recordJson != _observation?.recordJson) {
        throw StateError('Source history changed.');
      }
      final context = SavedLinkedSourceAdvisoryContext(
        sourceRecord: latest,
        inspection: inspection,
        requirements: RequirementsStore(store.records)
            .load(InspectedFolderStore.workspaceId(root)),
      );
      final selected = SavedLinkedSourceAdvisoryStore(
        store.records,
        context: context,
        historyRaw: raw,
        publicTarget: _selected?.publicTarget,
      );
      store.requireInputs(_resultInputs!);
      if (isDisposed ||
          busy ||
          confirming ||
          cleanupUncertain ||
          !observationCurrent) {
        return null;
      }
      return selected;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Committed-source advisory context exceeds its limit or saved inputs changed. Select a smaller capture or review current source again.';
        update();
      }
      return null;
    }
  }

  Future<ImportedLinkedCommitSourceIntent?> prepare() async {
    if (!canPrepare) return null;
    final headRequest = head.resultRequest;
    final headObservation = head.observation;
    final target = _publicTarget;
    final generation = ++_generation;
    _selected = null;
    _busy = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      // A peer may have replaced the saved original. Refresh only for a
      // new review, never to update the inputs of an existing confirmation.
      final pending = store.refresh(root);
      if (pending != null) {
        await pending;
        _alive(generation);
      }
      if (target != null) {
        // Refresh the record, never the user's selection. Another branch may
        // name the same commit and still need its own review.
        try {
          await store.refreshPublicTarget(root);
          _alive(generation);
          store.requirePublicTarget(root, target);
        } catch (_) {
          _alive(generation);
          _error =
              'The saved public branch changed or is unavailable. '
              'Choose “Review saved public commit target” before reviewing the source again. '
              'Your draft and previous readings are retained.';
          return null;
        }
        _alive(generation);
      }
      if (!head.observationCurrent ||
          headObservation == null ||
          !headObservation.observed ||
          headRequest == null ||
          !identical(head.resultRequest, headRequest) ||
          !identical(head.observation, headObservation)) {
        throw StateError('A current linked HEAD observation is required.');
      }
      final selected = store.read(
        root: root,
        headRequest: headRequest,
        headObservation: headObservation,
        commit: _commit,
        paths: _paths,
        readId: _readId(),
        publicTarget: target,
      );
      _selected = selected;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      _confirmation = selected.request;
      return _confirmation;
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _error = _stopped ? 'Source review stopped. No files were read.' : 'Source inputs cannot be reviewed. Check linked HEAD evidence, saved history, selected paths and Runtime setup.';
      }
      return null;
    } finally {
      _busy = false;
      update();
    }
  }

  Future<void> inspect(
    ImportedLinkedCommitSourceIntent expected, {
    required bool confirmed,
    bool Function()? stillCurrent,
  }) async {
    if (isDisposed || _busy || !identical(expected, _confirmation)) return;
    _confirmation = null;
    if (!confirmed) {
      update();
      return;
    }
    if (!supported || cleanupUncertain) {
      _error = 'Source reading is unavailable or cleanup is unconfirmed.';
      update();
      return;
    }
    try {
      _lease = store.acquire();
    } catch (_) {
      _error =
          'Another source worker owns cleanup. Wait for confirmed cleanup.';
      update();
      return;
    }
    final generation = ++_generation;
    _busy = true;
    _applicationPending = true;
    _working = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      // A busy listener can cover the review before verification starts.
      if (stillCurrent?.call() == false) return;
      final selected = _selected!;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      if (stillCurrent?.call() == false) return;
      final supplied = await host.inspect(expected);
      _alive(generation);
      if (!host.cleanupConfirmed || supplied.reason == 'cleanup_uncertain') {
        throw StateError('Owned cleanup could not be confirmed.');
      }
      final value = ImportedLinkedCommitSourceObservation.fromJson(
        supplied.recordJson,
        request: expected,
      );
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      final inputs = await store.save(
        selected,
        value,
        () => _alive(generation),
      );
      _alive(generation);
      store.requireInputs(inputs);
      _history = store.history(root);
      _observation = value;
      _resultRequest = expected;
      _resultInputs = inputs;
      _valid = true;
    } catch (_) {
      if (!isDisposed) {
        _error = !cleanupUncertain
            ? 'Source read stopped, inputs changed or the result could not be saved. Previous evidence is historical.'
            : 'Worker cleanup is unconfirmed. Shared ownership remains held until reconciled.';
      }
    } finally {
      if (!host.cleanupConfirmed) {
        try {
          await _cancelOwned();
        } catch (_) {
          /* Keep uncertain ownership. */
        }
      }
      await _cancelFuture;
      await _disposeFuture;
      _applicationPending = false;
      _releaseIfSafe();
      _busy = false;
      _working = false;
      update();
    }
  }

  /// Captures app records only; no host/model read or plan save is dispatched.
  Future<ImportedLinkedCommitContext?> preparePlanning(
    ProjectInspection inspection,
  ) async {
    if (!canPreparePlanning) return null;
    final generation = ++_generation;
    _busy = true;
    _stopped = false;
    _error = null;
    _planningSelected = null;
    _planningConfirmation = null;
    _applicationPending = true;
    update();
    try {
      _alive(generation);
      if (!observationCurrent || _observation?.observed != true) {
        throw StateError('Current observed source required.');
      }
      _lease = store.acquire();
      final selected = store.readPlanning(
        source: _history!.latest,
        inspection: inspection,
        expectedInputs: _resultInputs!,
      );
      await store.verifyPlanning(selected, () => _alive(generation));
      _alive(generation);
      _planningSelected = selected;
      _planningConfirmation = selected.context;
      return _planningConfirmation;
    } catch (_) {
      if (!isDisposed) _error = 'Current linked source, planning metadata or saved requirements could not be reviewed.';
      return null;
    } finally {
      await _disposeFuture;
      _applicationPending = false;
      _releaseIfSafe();
      _busy = false;
      update();
    }
  }

  /// Consumes exactly the reviewed object and rechecks live/durable inputs before
  /// returning historical data. It does not approve or save a plan.
  Future<ImportedLinkedCommitContext?> reviewPlanning(
    ImportedLinkedCommitContext expected, {
    required bool confirmed,
    bool Function()? stillCurrent,
  }) async {
    if (isDisposed || _busy || !identical(expected, _planningConfirmation)) {
      return null;
    }
    final selected = _planningSelected;
    _planningConfirmation = null;
    _planningSelected = null;
    if (!confirmed) {
      update();
      return null;
    }
    if (selected == null || !canPreparePlanning) {
      update();
      return null;
    }
    final generation = ++_generation;
    ImportedLinkedCommitContext? captured;
    _applicationPending = true;
    _busy = true;
    _stopped = false;
    _error = null;
    update();
    try {
      _alive(generation);
      // A busy listener may have covered the review since confirmation.
      if (stillCurrent?.call() == false) return null;
      _lease = store.acquire();
      await store.verifyPlanning(selected, () => _alive(generation));
      _alive(generation);
      if (!observationCurrent ||
          _observation?.observed != true ||
          _resultRequest?.digest != expected.sourceRecord.request.digest ||
          _observation?.recordJson !=
              expected.sourceRecord.observation.recordJson) {
        throw StateError('Source changed before planning handoff.');
      }
      captured = selected.context;
    } catch (_) {
      if (!isDisposed) _error = 'Planning review stopped or its source/requirements changed. Review again before opening a plan.';
    } finally {
      await _disposeFuture;
      _applicationPending = false;
      _releaseIfSafe();
      _busy = false;
      update();
    }
    // Notification may synchronously dispose or replace the source owner/inputs.
    if (captured != null) {
      try {
        _alive(generation);
        store.requireInputs(selected.inputs);
        if (!canPreparePlanning) return null;
        return captured;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<void> _cancelOwned() {
    final existing = _cancelFuture;
    if (existing != null) return existing;
    _cancelPending = true;
    if (_lease case final token?) store.beginCleanup(token);
    final pending = Future<void>.microtask(() async {
      try {
        await host.cancel();
      } catch (_) {
        _cleanupFailed = true;
        if (!isDisposed) {
          _error = 'Worker cleanup is unconfirmed. New work remains blocked.';
        }
      } finally {
        _cancelPending = false;
        _cancelFuture = null;
        _releaseIfSafe();
        update();
      }
    });
    _cancelFuture = pending;
    return pending;
  }

  /// Keep Stop with its displayed operation across reads and planning reviews.
  Future<void> Function()? get stopAction {
    if (!canStop) return null;
    final generation = _generation;
    return () async {
      if (generation == _generation) await cancel();
    };
  }

  Future<void> cancel() {
    final existing = _cancelFuture;
    if (existing != null) {
      if (canStop) {
        _stopped = true;
        _valid = false;
        update();
      }
      return existing;
    }
    if (!canStop) return Future<void>.value();
    _stopped = true;
    _valid = false;
    // Register cleanup before notifying listeners that can synchronously retire
    // this controller or reenter Stop.
    final pending = _working ? _cancelOwned() : Future<void>.value();
    update();
    return pending;
  }

  // _disposeNotifier calls super.dispose exactly once after own notification unwinds.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    unawaited(_cleanupChanges.cancel());
    if (_lease case final token?) store.beginCleanup(token);
    var delivered = false;
    try {
      try {
        _retirement.value = true;
        delivered = true;
      } finally {
        // An aborted dispatch leaves this one-way signal quarantined. Never
        // dispose a notifier whose internal dispatch may not have unwound.
        if (delivered) _retirement.dispose();
      }
    } finally {
      head.removeListener(_headChanged);
      _generation++;
      _stopped = true;
      _confirmation = null;
      _publicConfirmation = null;
      _planningConfirmation = null;
      _planningSelected = null;
      _disposePending = true;
      final pending = Future<void>.sync(() async {
        try {
          await host.dispose();
        } catch (_) {
          _cleanupFailed = true;
        } finally {
          _disposePending = false;
          _releaseIfSafe();
        }
      });
      _disposeFuture = pending;
      unawaited(pending);
      _disposeNotifier();
    }
  }
}
