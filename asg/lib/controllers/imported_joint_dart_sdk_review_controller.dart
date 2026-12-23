// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../models/imported_joint_dart_diagnostics.dart'
    show
        ImportedJointDartDiagnosticsObservation,
        JointDiagnosticsFileDetails,
        JointDiagnosticsReviewDetails;
import '../models/imported_joint_dart_sdk_review.dart';
import '../models/imported_joint_commit_edit_comparison_request.dart';
import '../models/imported_joint_commit_edit_comparison_observation.dart';
import '../models/imported_linked_dart_bootstrap_launch.dart'
    show ImportedLinkedDartTransportPayload, ImportedLinkedDartWorkspaceLaunch;
import '../models/original_dart_staging_request.dart'
    show JointDartStagingRequest;
import '../services/imported_joint_dart_sdk_review_host.dart';
import '../services/imported_joint_dart_sdk_review_store.dart';
import 'base_controller.dart';

typedef _PreparedOriginal = ({
  JointDartStagingRequest request,
  ImportedLinkedDartTransportPayload? payload,
});

/// Both parts come from one verification and carry no access permission.
final class JointDiagnosticsOriginalPair {
  const JointDiagnosticsOriginalPair._(this.request, this.payload);

  final JointDartStagingRequest request;
  final ImportedLinkedDartTransportPayload payload;

  /// Validate supplied data against this request only. A matching response
  /// establishes neither a worker run nor the current state of the saved inputs.
  ImportedJointDartDiagnosticsObservation decodeResponse(Uint8List bytes) =>
      ImportedJointDartDiagnosticsObservation.fromBytes(
        bytes,
        request: request.request,
      );
}

typedef JointDiagnosticsPreview = ({
  String selectedPath,
  int proposedByteLength,
  String proposedSha256,
  String digest,
});

/// A display-only summary of one completed file review. Identical request
/// bytes can be reviewed again, so the digest alone cannot identify the view.
final class JointDiagnosticsFinalReview {
  JointDiagnosticsFinalReview._(
    this._owner,
    this._generation,
    this.preview,
    this.details,
    this.file,
    this.savedInputsMatched,
  );

  final Object _owner;
  final Object _snapshot = Object();
  final int _generation;
  final JointDiagnosticsPreview preview;
  final JointDiagnosticsReviewDetails details;
  final JointDiagnosticsFileDetails file;

  /// A display result only. It grants no file or SDK access.
  final bool savedInputsMatched;
}

class ImportedJointDartSdkReviewController extends BaseController {
  ImportedJointDartSdkReviewController({
    required this.compared,
    required this.observation,
    required this.store,
    required this.host,
    String Function()? comparisonId,
  }) : _comparisonId = comparisonId ?? _nonce;
  final ImportedJointCommitEditComparisonRequest compared;
  final ImportedJointCommitEditComparisonObservation observation;
  String get root => compared.root;
  final ImportedJointDartSdkReviewStore store;
  final ImportedJointDartSdkReviewHost host;
  final String Function() _comparisonId;
  ImportedJointDartSdkReviewSelection? _selected;
  ImportedJointDartSdkReviewRequest? _request;
  ImportedJointDartSdkReviewRequest? _resultRequest, _lastObservedRequest;
  ImportedJointDartSdkReviewObservation? _result, _lastObserved;
  Map<String, String?>? _resultInputs;
  Object? _lease;
  int _generation = 0, _notificationDepth = 0;
  int? _handoffGeneration;

  // A queued folder edit retires the result, but the same worker still owns
  // cleanup. Only starting another operation supersedes its Stop button.
  int _stopGeneration = 0;
  int _beginOperation() {
    _stopGeneration = ++_generation;
    _preparationStopped = false;
    _busy = true;
    return _generation;
  }

  bool _retired = false, _notifierDisposePending = false;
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
      if (_notificationDepth == 0 && _notifierDisposePending) {
        _notifierDisposePending = false;
        super.dispose();
      }
    }
  }

  bool _busy = false,
      _checking = false,
      _preparationStopped = false,
      _stopped = false,
      _ready = false,
      _resultValid = false,
      _cleanupBlocked = false,
      _inFlight = false;
  bool _cancelPending = false, _disposePending = false;
  Future<void>? _cancelFuture, _disposeFuture;
  Future<void>? get cleanupFuture => _disposeFuture ?? _cancelFuture;
  String? _error;
  ImportedJointDartSdkReviewRequest? get request => _request;
  ImportedJointDartSdkReviewRequest? get resultRequest => _resultRequest;
  ImportedJointDartSdkReviewObservation? get result => _result;
  ImportedJointDartSdkReviewObservation? get lastObserved => _lastObserved;
  ImportedJointDartSdkReviewRequest? get lastObservedRequest =>
      _lastObservedRequest;
  String? get error => _error;
  bool get busy => _busy || _inFlight || _cancelPending || _disposePending;
  bool get cleanupUncertain => _cleanupBlocked || !host.cleanupConfirmed;
  bool get workerBlocked => store.readBusy && _lease == null;
  bool get canStopPreparation =>
      !isDisposed &&
      (_busy || _handoffGeneration == _generation) &&
      !_checking &&
      !_preparationStopped;
  bool get canStop =>
      canStopPreparation ||
      (!isDisposed && _busy && _checking && _lease != null && !_stopped);
  bool get preparationStopped => _preparationStopped;
  bool get canReview =>
      !isDisposed &&
      !busy &&
      _ready &&
      host.supported &&
      !cleanupUncertain &&
      !store.readBusy &&
      !stale &&
      !isDisposed &&
      !busy &&
      _ready &&
      !cleanupUncertain;
  bool get stale {
    final selected = _selected, generation = _generation;
    if (isDisposed || selected == null) return true;
    bool current() =>
        !isDisposed &&
        generation == _generation &&
        identical(_selected, selected);
    try {
      store.requireInputs(selected.inputs);
      return !current();
    } catch (_) {
      // A rebuild can be the only witness to a change while consent is open.
      // Withdraw this preparation silently, leaving any newer one untouched.
      if (current()) {
        _generation++;
        _clearPreparation();
        if (!cleanupUncertain) {
          _error = 'Saved inputs changed. Prepare the SDK review again.';
        }
      }
      return true;
    }
  }

  // Keep the ID only for the lifetime of the visible preview. Neither the
  // replacement text nor the full request is needed to check it again.
  ({
    JointDiagnosticsPreview preview,
    String runId,
    JointDiagnosticsReviewDetails? details,
    JointDiagnosticsFileDetails? file,
  })?
  _diagnosticsPreview;

  ({JointDiagnosticsPreview preview, JointDiagnosticsReviewDetails? details})?
  get diagnosticsReview {
    final generation = _generation;
    final saved = _diagnosticsPreview;
    if (saved == null ||
        cleanupUncertain ||
        !resultCurrent ||
        generation != _generation) {
      return null;
    }
    return (preview: saved.preview, details: saved.details);
  }

  JointDiagnosticsPreview? get diagnosticsPreview => diagnosticsReview?.preview;

  bool get resultCurrent {
    final selected = _selected,
        result = _result,
        resultRequest = _resultRequest,
        inputs = _resultInputs;
    if (isDisposed ||
        !_resultValid ||
        _result == null ||
        _stopped ||
        _resultRequest?.digest != request?.digest ||
        inputs == null) {
      return false;
    }
    final generation = _generation;
    bool sameReview() =>
        !isDisposed &&
        !_stopped &&
        _resultValid &&
        generation == _generation &&
        identical(_selected, selected) &&
        identical(_result, result) &&
        identical(_resultRequest, resultRequest) &&
        identical(_resultInputs, inputs);
    try {
      store.requireInputs(inputs);
      return sameReview();
    } catch (_) {
      // A rebuild can be the only witness to a conflict. Retire just this
      // observation without notifying listeners during build or erasing history.
      if (sameReview()) {
        _resultValid = false;
        _diagnosticsPreview = null;
      }
      return false;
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
    if (isDisposed || generation != _generation) {
      throw StateError('SDK review closed.');
    }
    if (_lease != null) store.requireLease(_lease!);
  }

  void _success(int generation) {
    _alive(generation);
    if (_stopped) throw StateError('SDK review stopped.');
  }

  void _clearPreparation() {
    _diagnosticsPreview = null;
    _ready = false;
    _selected = null;
    _request = null;
    _resultValid = false;
  }

  void sdkFolderEdited() {
    if (isDisposed) return;
    // A queued edit can arrive before the disabled field rebuilds. Ignore
    // late results but let the original operation settle its own lease.
    _generation++;
    _preparationStopped = false;
    _clearPreparation();
    if (!cleanupUncertain) _error = null;
    update();
  }

  Future<void> load(String sdkRoot) async {
    if (isDisposed || busy || cleanupUncertain) return;
    final generation = _beginOperation();
    _clearPreparation();
    _stopped = false;
    _error = null;
    update();
    try {
      _success(generation);
      _lease = store.acquire();
      final selected = await store.select(
        compared,
        observation,
        lease: _lease!,
        alive: () => _success(generation),
      );
      await store.verify(selected, () => _success(generation), lease: _lease!);
      _success(generation);
      final prepared = await store.sdkReviewRequest(
        selected,
        sdkRoot: sdkRoot,
        reviewId: _comparisonId(),
        lease: _lease!,
        alive: () => _success(generation),
      );
      _success(generation);
      // A second session can change the durable pair while the SDK request
      // is being built. Confirm it again before offering the read for consent.
      await store.verify(selected, () => _success(generation), lease: _lease!);
      _success(generation);
      _selected = selected;
      _request = prepared;
      _ready = true;
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _error = 'Saved joint SDK review inputs cannot be read. Resolve pending recovery and check the current trusted Python configuration, then reopen history.';
      }
    } finally {
      _releaseIfSafe();
      _busy = false;
      update();
    }
  }

  /// A tap or dialog return may be the first witness to changed inputs.
  /// Refresh a withdrawn preparation here, keeping [canReview] silent in build.
  bool checkReviewAction(ImportedJointDartSdkReviewRequest expected) {
    if (isDisposed || !identical(expected, _request)) return false;
    if (!canReview) {
      if (_request == null) update();
      return false;
    }
    return identical(expected, _request);
  }

  Future<void> reviewSdk(
    ImportedJointDartSdkReviewRequest expected, {
    bool Function()? stillCurrent,
  }) async {
    if (isDisposed || busy) return;
    if (!canReview || !identical(expected, request)) {
      _error =
          'Selected copy review changed. Reload before reviewing SDK identity.';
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
    final generation = _beginOperation();
    _checking = true;
    _inFlight = true;
    _ready = false;
    _resultValid = false;
    _stopped = false;
    _error = null;
    update();
    try {
      _success(generation);
      final selected = _selected!;
      await store.verify(selected, () => _success(generation), lease: _lease!);
      _success(generation);
      // Saved-input verification can outlive the page that confirmed the read.
      if (stillCurrent?.call() == false) return;
      final value = await host.reviewSdk(expected);
      _observeCleanup(value);
      _success(generation);
      if (value.requestDigest != expected.digest || cleanupUncertain) {
        throw StateError('SDK identity review unconfirmed.');
      }
      await store.verify(selected, () => _success(generation), lease: _lease!);
      _success(generation);
      if (value.status != ImportedJointDartSdkReviewStatus.refused) {
        _lastObserved = value;
        _lastObservedRequest = expected;
      }
      _result = value;
      _resultValid = true;
      _resultRequest = expected;
      _resultInputs = selected.inputs;
      if (value.status == ImportedJointDartSdkReviewStatus.refused) {
        _error = 'No current SDK identity observation was confirmed. Reopen history after checking pending recovery.';
      }
    } catch (_) {
      _observeCleanup(host.lastObservation);
      if (!isDisposed && (generation == _generation || cleanupUncertain)) {
        _error = !cleanupUncertain
            ? 'SDK identity review stopped, changed inputs or could not be confirmed. Any previous result is historical; saved copy history and outputs are unchanged.'
            : 'SDK review cleanup is unconfirmed. Shared ownership is retained; reconcile the worker before reopening.';
      }
    } finally {
      if (_cancelPending) {
        await _cancelFuture;
      } else if (!host.cleanupConfirmed) {
        await _cancelOwned();
      }
      _observeCleanup(host.lastObservation);
      _inFlight = false;
      _releaseIfSafe();
      _busy = false;
      _checking = false;
      update();
    }
  }

  /// A recheck can replace the review without changing its receipt or digest.
  /// Keep displayed controls with that generation. The actions themselves
  /// still check saved inputs and worker availability at tap time.
  bool Function() capturePreviewGeneration() {
    final generation = _generation;
    return () => !isDisposed && _generation == generation;
  }

  /// Rebuilds a summary from saved records. A preview never carries the
  /// selected source, SDK read permission or authority to run an analyzer.
  Future<void> previewDiagnostics(
    ImportedJointDartSdkReviewObservation expected,
  ) => _preparePreview(expected);

  /// Forget only the displayed request, retaining the dated SDK observation.
  void discardDiagnosticsRequest(
    ImportedJointDartSdkReviewObservation expected,
    JointDiagnosticsPreview displayed,
  ) {
    if (isDisposed ||
        busy ||
        !identical(expected, _result) ||
        _diagnosticsPreview?.preview != displayed) {
      return;
    }
    // A completion listener can withdraw a handoff before it returns.
    _generation++;
    _diagnosticsPreview = null;
    update();
  }

  /// Recheck only the request the person saw, without authorizing diagnostics.
  Future<void> recheckDiagnostics(
    ImportedJointDartSdkReviewObservation expected,
    JointDiagnosticsPreview displayed,
  ) => _preparePreview(expected, recheck: displayed);

  /// Rebuilds the exact rechecked request for data-only preparation. The
  /// returned bytes grant no ownership, read, staging or execution permission.
  Future<JointDartStagingRequest?> prepareOriginalRequest(
    ImportedJointDartSdkReviewObservation expected,
    JointDiagnosticsPreview displayed, {
    bool Function()? stillCurrent,
  }) async => (await _preparePreview(
    expected,
    recheck: displayed,
    forOriginal: true,
    stillCurrent: stillCurrent,
  ))?.request;

  JointDiagnosticsFileDetails? get fileReview =>
      diagnosticsReview == null ? null : _diagnosticsPreview?.file;

  final Object _reviewOwner = Object();
  int? _matchedGeneration;
  Object? _settledSnapshot;

  /// Silent during build. The snapshot contains no request or permission.
  JointDiagnosticsFinalReview? get finalReview {
    final review = _reviewSnapshot;
    return workerBlocked ? null : review;
  }

  /// Keep the action bound to this review even while another worker owns the
  /// lease. Its release does not notify us, so check availability on each tap.
  JointDiagnosticsFinalReview? Function()? get openFinalReview {
    final review = _reviewSnapshot;
    if (review == null) return null;
    return () => checkFinalReviewAction(review) ? review : null;
  }

  JointDiagnosticsFinalReview? get _reviewSnapshot {
    final checked = diagnosticsReview;
    final details = checked?.details, file = _diagnosticsPreview?.file;
    if (checked == null || details == null || file == null || busy) {
      return null;
    }
    return JointDiagnosticsFinalReview._(
      _reviewOwner,
      _generation,
      checked.preview,
      details,
      file,
      _matchedGeneration == _generation,
    );
  }

  bool _ownsReview(JointDiagnosticsFinalReview expected) =>
      !isDisposed &&
      identical(expected._owner, _reviewOwner) &&
      expected._generation == _generation &&
      // A worker can interrupt publication without replacing the file.
      expected.savedInputsMatched == (_matchedGeneration == _generation);

  /// Check a displayed summary without notifying listeners during a build.
  bool isFinalReviewCurrent(JointDiagnosticsFinalReview expected) =>
      _ownsReview(expected) && finalReview != null;

  /// A tap or dialog return may first reveal a conflict. Refresh only the
  /// matching review, leaving a newer one alone even if its digest is equal.
  bool checkFinalReviewAction(JointDiagnosticsFinalReview expected) {
    if (isFinalReviewCurrent(expected)) return true;
    if (_ownsReview(expected)) {
      if (!_resultValid) {
        _error = 'Saved inputs changed. Prepare the SDK review again.';
      }
      update();
    }
    return false;
  }

  /// Check the expanded review once after confirmation. Take the receipt from
  /// this owner, and never accept an earlier review of identical request bytes.
  Future<JointDiagnosticsFinalReview?> verifyFinalReview(
    JointDiagnosticsFinalReview confirmed, {
    bool Function()? stillCurrent,
  }) async {
    final receipt = _result;
    if (receipt == null || !checkFinalReviewAction(confirmed)) return null;
    return _rebuildFile(
      receipt,
      confirmed.preview,
      confirmed: confirmed,
      stillCurrent: stillCurrent,
    );
  }

  Future<void> reviewFileChanges(
    ImportedJointDartSdkReviewObservation expected,
    JointDiagnosticsPreview displayed,
  ) => _rebuildFile(expected, displayed);

  /// Publish only the file identities after the handoff survives the
  /// completion notification. The full request stays out of display state.
  Future<JointDiagnosticsFinalReview?> _rebuildFile(
    ImportedJointDartSdkReviewObservation expected,
    JointDiagnosticsPreview displayed, {
    JointDiagnosticsFinalReview? confirmed,
    bool Function()? stillCurrent,
  }) async {
    if (isDisposed ||
        busy ||
        !identical(expected, _result) ||
        _diagnosticsPreview?.preview != displayed ||
        _diagnosticsPreview?.details == null) {
      return null;
    }
    // A tap may be the first witness to a saved-input conflict. Unlike a
    // getter used during build, the action must refresh the obsolete screen.
    final checked = diagnosticsReview;
    if (checked == null) {
      if (!isDisposed && identical(expected, _result) && !_resultValid) {
        _error = 'Saved inputs changed. Prepare the SDK review again.';
        update();
      }
      return null;
    }
    if (confirmed != null && !_ownsReview(confirmed)) return null;

    final preparing = prepareOriginalRequest(
      expected,
      displayed,
      stillCurrent: stillCurrent,
    );
    final generation = _generation;
    final packet = await preparing;
    if (generation != _generation ||
        busy ||
        !identical(expected, _result) ||
        diagnosticsReview != checked) {
      return null;
    }
    if (workerBlocked) {
      update();
      return null;
    }
    final saved = _diagnosticsPreview;
    if (packet == null || saved == null || stillCurrent?.call() == false) {
      return null;
    }
    final file = packet.request.fileDetails;
    if (confirmed != null &&
        (confirmed.details != saved.details ||
            confirmed.file != file ||
            confirmed.preview != saved.preview)) {
      return null;
    }
    _diagnosticsPreview = (
      preview: saved.preview,
      runId: saved.runId,
      details: saved.details,
      file: file,
    );
    if (confirmed == null) {
      update();
      return null;
    }
    _matchedGeneration = generation;
    _notifyHandoff(generation);
    final matched = finalReview;
    if (generation != _generation || matched == null) {
      if (_matchedGeneration == generation) _matchedGeneration = null;
      return null;
    }
    // A listener can inspect the result and still withdraw it during update.
    _settledSnapshot = matched._snapshot;
    return matched;
  }

  /// Consume the exact snapshot returned by [verifyFinalReview]. Snapshots
  /// taken by listeners are display-only. This rebuilds data without granting
  /// file access, staging, or execution.
  Future<JointDartStagingRequest?> takeVerifiedOriginalRequest(
    JointDiagnosticsFinalReview verified,
  ) async => (await _takeVerified(verified))?.request;

  /// Alternative consumption of the same one-use review. Supplied launch
  /// labels bind exact in-memory bytes only, without any native handoff.
  Future<ImportedLinkedDartTransportPayload?> takeVerifiedOriginalPayload(
    JointDiagnosticsFinalReview verified, {
    required ImportedLinkedDartWorkspaceLaunch launch,
    required Map<String, String> assets,
  }) async => (await _takeVerified(
    verified,
    transport: (launch: launch, assets: assets),
  ))?.payload;

  /// Consume one verified review without first obtaining a separate request
  /// to construct its launch. Supplied parent labels confer no ownership.
  Future<JointDiagnosticsOriginalPair?> takeVerifiedOriginalPair(
    JointDiagnosticsFinalReview verified, {
    required JointDiagnosticsLaunchLabels labels,
    required Map<String, String> assets,
  }) async {
    final prepared = await _takeVerified(
      verified,
      deriveLaunch: (labels: labels, assets: assets),
    );
    if (prepared == null) return null;
    final payload = prepared.payload;
    if (payload == null ||
        payload.launch.requestDigest != prepared.request.digest) {
      return null;
    }
    return JointDiagnosticsOriginalPair._(prepared.request, payload);
  }

  Future<_PreparedOriginal?> _takeVerified(
    JointDiagnosticsFinalReview verified, {
    JointDiagnosticsTransportInput? transport,
    JointDiagnosticsLaunchInput? deriveLaunch,
  }) {
    final receipt = _result;
    if (receipt == null ||
        !verified.savedInputsMatched ||
        !identical(verified._snapshot, _settledSnapshot) ||
        !isFinalReviewCurrent(verified)) {
      return Future.value(null);
    }
    return _preparePreview(
      receipt,
      recheck: verified.preview,
      forOriginal: true,
      verified: verified,
      transport: transport,
      deriveLaunch: deriveLaunch,
    );
  }

  void _notifyHandoff(int generation) {
    _handoffGeneration = generation;
    try {
      update();
    } finally {
      if (_handoffGeneration == generation) _handoffGeneration = null;
    }
  }

  Future<_PreparedOriginal?> _preparePreview(
    ImportedJointDartSdkReviewObservation expected, {
    JointDiagnosticsPreview? recheck,
    bool forOriginal = false,
    bool Function()? stillCurrent,
    JointDiagnosticsFinalReview? verified,
    JointDiagnosticsTransportInput? transport,
    JointDiagnosticsLaunchInput? deriveLaunch,
  }) async {
    if ((transport != null || deriveLaunch != null) && verified == null) {
      return null;
    }
    final review = _request;
    final selected = _selected;
    final previousGeneration = _generation;
    final previous = _diagnosticsPreview;
    final saved = recheck == null ? null : previous;
    if (recheck != null && saved?.preview != recheck) return null;
    if (forOriginal && (saved?.details == null || workerBlocked)) return null;
    if (isDisposed ||
        busy ||
        review == null ||
        selected == null ||
        !expected.reviewed ||
        !identical(expected, _result) ||
        !identical(review, _resultRequest) ||
        cleanupUncertain ||
        !_resultValid ||
        _stopped ||
        previousGeneration != _generation) {
      return null;
    }
    if (verified != null &&
        (!_ownsReview(verified) ||
            saved?.details != verified.details ||
            saved?.file != verified.file)) {
      return null;
    }
    // Consume this generation before any notification or asynchronous work.
    _settledSnapshot = null;
    final generation = _beginOperation();
    void requireCurrent() {
      _success(generation);
      if (!identical(review, _request) ||
          !identical(selected, _selected) ||
          !identical(expected, _result) ||
          cleanupUncertain) {
        throw StateError('The SDK observation changed.');
      }
      // A local change can invalidate the review before the durable check.
      // Stop and newer reviews still take precedence over a stale read.
      final current = resultCurrent;
      _success(generation);
      if (!current) throw JointSdkSelectionUnconfirmed();
    }

    _PreparedOriginal? prepared;
    _error = null;
    _diagnosticsPreview = null;
    update();
    try {
      requireCurrent();
      // A busy listener may cover the review before any record checks start.
      if (stillCurrent?.call() == false) {
        _diagnosticsPreview = previous;
        return null;
      }
      // Once verification starts, discard an interrupted preview rather
      // than restoring inputs that have only been partially checked.
      void requireActiveReview() {
        requireCurrent();
        if (stillCurrent?.call() == false) throw const _ReviewWithdrawn();
      }

      final preparedData = await store.prepareDiagnosticsData(
        selected: selected,
        review: review,
        receipt: expected,
        runId: saved?.runId ?? _nonce(),
        requireCurrent: requireActiveReview,
        transport: transport,
        deriveLaunch: deriveLaunch,
      );
      requireActiveReview();
      final data = preparedData.intent;
      final preview = (
        selectedPath: data.selectedPath,
        proposedByteLength: data.comparison.afterByteLength,
        proposedSha256: data.comparison.afterHash,
        digest: data.digest,
      );
      final details = recheck == null ? null : data.reviewDetails;
      if ((recheck != null && preview != recheck) ||
          (forOriginal && details != saved?.details) ||
          (verified != null && data.fileDetails != verified.file)) {
        throw JointSdkSelectionUnconfirmed();
      }
      _diagnosticsPreview = (
        preview: preview,
        runId: data.runId,
        details: details,
        file: null,
      );
      if (forOriginal) {
        prepared = (
          request: JointDartStagingRequest(data),
          payload: preparedData.payload,
        );
      }
    } on _ReviewWithdrawn {
      return null;
    } on JointSdkWorkerBusy {
      // No saved records were checked under a lease. Only the same live
      // observation may keep its earlier request for an explicit retry.
      if (generation == _generation && resultCurrent) {
        _diagnosticsPreview = previous;
        if (previous == null) {
          _error =
              'Another source worker is active. Try again after it finishes.';
        }
      }
    } on JointSdkSelectionUnconfirmed {
      if (!isDisposed && generation == _generation) {
        _resultValid = false;
        _error = 'Could not prepare the diagnostics preview. The saved inputs could not be confirmed. Reopen history and review the SDK again.';
      }
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _error = 'Could not prepare the diagnostics preview. Check the current SDK review and saved copies, then try again.';
      }
    } finally {
      _busy = false;
      // A completion listener may still stop this exact request or start a
      // replacement. Never keep the handoff cancellable after notification.
      if (prepared == null) {
        update();
      } else {
        _notifyHandoff(generation);
      }
    }
    // Completion listeners may withdraw or replace the review before return.
    if (prepared == null ||
        generation != _generation ||
        diagnosticsReview?.details != saved?.details ||
        workerBlocked) {
      return null;
    }
    return prepared;
  }

  /// Cancel only the operation displayed when this action was captured.
  Future<void> Function()? get stopAction {
    if (!canStop) return null;
    final generation = _stopGeneration;
    return () async {
      if (generation == _stopGeneration) await stop();
    };
  }

  Future<void> stop() async {
    if (!canStop) return;
    if (canStopPreparation) {
      // Withdraw unpublished data without cancelling an idle SDK host.
      // Any active record check still owns its lease until settlement.
      _diagnosticsPreview = null;
      _preparationStopped = true;
      _generation++;
      update();
      return;
    }
    _stopped = true;
    await _cancelOwned(notify: true);
  }

  Future<void> _cancelOwned({bool notify = false}) {
    if (_cancelPending) {
      if (notify) update();
      return _cancelFuture!;
    }
    _cancelPending = true;
    // Register the original cleanup future before callbacks or notifications.
    final future = Future<void>.microtask(_settleCancellation);
    _cancelFuture = future;
    if (notify) update();
    return future;
  }

  Future<void> _settleCancellation() async {
    try {
      await host.cancel();
    } catch (_) {
      _cleanupBlocked = true;
    } finally {
      _observeCleanup(host.lastObservation);
      if (!isDisposed && cleanupUncertain) {
        _error = 'SDK review cleanup is unconfirmed. New work remains blocked.';
      }
      _cancelPending = false;
      _releaseIfSafe();
      update();
    }
  }

  void _observeCleanup(ImportedJointDartSdkReviewObservation? value) {
    if (value?.cleanupUncertain == true) _cleanupBlocked = true;
  }

  void _releaseIfSafe() {
    final lease = _lease;
    if (_inFlight ||
        _cancelPending ||
        _disposePending ||
        cleanupUncertain ||
        lease == null) {
      return;
    }
    try {
      store.requireLease(lease);
      store.release(lease);
      _lease = null;
    } catch (_) {
      _cleanupBlocked = true;
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _diagnosticsPreview = null;
    _generation++;
    _stopped = true;
    _disposePending = true;
    // Retire immediately. Only notifier teardown waits for notification unwind.
    if (_notificationDepth == 0) {
      super.dispose();
    } else {
      _notifierDisposePending = true;
    }
    _disposeFuture = _settleDisposal();
  }

  Future<void> _settleDisposal() async {
    try {
      await host.dispose();
    } catch (_) {
      _cleanupBlocked = true;
    } finally {
      _observeCleanup(host.lastObservation);
      _disposePending = false;
      // The original app/codec frame still owns settlement and its lease.
      if (!_busy) _releaseIfSafe();
    }
  }
}

class _ReviewWithdrawn implements Exception {
  const _ReviewWithdrawn();
}
