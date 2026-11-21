// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';
import 'dart:convert';

import 'package:crypto/crypto.dart';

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
    try {
      _history = store.history(root);
      _observation = _history?.latest.observation;
      _resultRequest = _history?.latest.request;
    } catch (_) {
      _error = 'Saved source history could not be read. Preserve it and reconcile storage before retrying.';
    }
  }
  final String root;
  final ImportedHeadIndexController head;
  final ImportedLinkedCommitSourceStore store;
  final ImportedLinkedCommitSourceHost host;
  final String Function() _readId;
  String _commit = '';
  List<String> _paths = const [];
  String get commit => _commit;
  List<String> get paths => _paths;
  void setCommit(String value) {
    if (isDisposed || value == _commit) return;
    _commit = value;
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

  void _invalidate() {
    _valid = false;
    _confirmation = null;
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
  bool get supported => host.supported;
  bool get busy => _busy;
  bool get confirming => _confirmation != null || _planningConfirmation != null;
  bool get stopping => _working && _stopped;
  bool get cleanupUncertain => !host.cleanupConfirmed;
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
    if (_selected != null && !_headMatches) {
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
  Future<ImportedLinkedCommitSourceIntent?> prepare() async {
    if (!canPrepare) return null;
    final generation = ++_generation;
    _selected = null;
    _busy = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      if (!head.observationCurrent ||
          head.observation?.observed != true ||
          head.resultRequest == null) {
        throw StateError('A current linked HEAD observation is required.');
      }
      final selected = store.read(
        root: root,
        headRequest: head.resultRequest!,
        headObservation: head.observation!,
        commit: _commit,
        paths: _paths,
        readId: _readId(),
      );
      _selected = selected;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
      _confirmation = selected.request;
      return _confirmation;
    } catch (_) {
      if (!isDisposed) _error = 'Source inputs cannot be reviewed. Check linked HEAD evidence, saved history, selected paths and Runtime setup.';
      return null;
    } finally {
      _busy = false;
      update();
    }
  }

  Future<void> inspect(
    ImportedLinkedCommitSourceIntent expected, {
    required bool confirmed,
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
    _working = true;
    _stopped = false;
    _valid = false;
    _error = null;
    update();
    try {
      _alive(generation);
      final selected = _selected!;
      await store.verify(selected, () => _alive(generation));
      _alive(generation);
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
      _history = store.history(root);
      _observation = value;
      _resultRequest = expected;
      _resultInputs = inputs;
      _valid = true;
    } catch (_) {
      if (!isDisposed) {
        _error = host.cleanupConfirmed
            ? 'Source read stopped, inputs changed or the result could not be saved. Previous evidence is historical.'
            : 'Worker cleanup is unconfirmed. Shared ownership remains held until reconciled.';
      }
    } finally {
      if (!host.cleanupConfirmed) {
        try {
          await host.cancel();
        } catch (_) {
          /* Keep uncertain ownership. */
        }
      }
      if (host.cleanupConfirmed && _lease != null) {
        store.release(_lease!);
        _lease = null;
      }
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
      if (_lease != null && host.cleanupConfirmed) {
        store.release(_lease!);
        _lease = null;
      }
      _busy = false;
      update();
    }
  }

  /// Consumes exactly the reviewed object and rechecks live/durable inputs before
  /// returning historical data. It does not approve or save a plan.
  Future<ImportedLinkedCommitContext?> reviewPlanning(
    ImportedLinkedCommitContext expected, {
    required bool confirmed,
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
    _busy = true;
    _stopped = false;
    _error = null;
    update();
    try {
      _alive(generation);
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
      if (_lease != null && host.cleanupConfirmed) {
        store.release(_lease!);
        _lease = null;
      }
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

  Future<void> cancel() async {
    if (!canStop) return;
    _stopped = true;
    _valid = false;
    update();
    try {
      if (_working) await host.cancel();
    } catch (_) {
      if (!isDisposed) {
        _error = 'Worker cleanup is unconfirmed. New work remains blocked.';
        update();
      }
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    head.removeListener(_headChanged);
    _generation++;
    _stopped = true;
    _confirmation = null;
    _planningConfirmation = null;
    _planningSelected = null;
    unawaited(
      host.dispose().then<void>(
        (_) {
          if (host.cleanupConfirmed && _lease != null) {
            store.release(_lease!);
            _lease = null;
          }
        },
        onError: (Object _, StackTrace _) {
          /* Keep uncertain ownership. */
        },
      ),
    );
    super.dispose();
  }
}
