// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import '../models/agent_execution_checkpoint.dart';
import '../models/candidate_promotion_failure.dart';
import '../models/agent_recovery_decision.dart';
import '../models/agent_session_binding.dart';
import '../services/agent_session_admission.dart';
import '../models/candidate_operation_receipt.dart';
import '../models/candidate_launch_observation.dart';
import '../models/candidate_stop_request.dart';
import '../models/candidate_recovery_status.dart';
import '../models/candidate_recovery_acknowledgement.dart';
import '../services/agent_execution_checkpoint_store.dart';
import '../models/approved_source_proposal.dart';
import '../models/candidate_reopen_context.dart';
import '../models/build_plan.dart';
import '../models/candidate_failure.dart';
import '../models/candidate_verification_run.dart';
import '../services/candidate_verification_store.dart';
import '../services/requirements_store.dart';
import '../models/project.dart';
import '../models/source_generation.dart';
import '../services/application_store.dart';
import '../services/approved_source_proposer.dart';
import '../services/generation_host.dart';
import '../services/generation_input.dart';
import '../services/record_storage.dart';
import 'base_controller.dart';

typedef CandidatePromotion = Future<Uri> Function(
  GeneratedProject candidate,
  GenerationHost host,
  void Function() authorize,
);

/// Owns confined candidate checks, never writes the working generation record.
class SourceCandidateController extends BaseController {
  SourceCandidateController({
    required this.project,
    required GeneratedProject candidate,
    required this.evidence,
    required this.records,
    required this.host,
    required this.publish,
    this.requireWorking,
    this.reopenBasis,
    AgentSessionBinding? sessionBinding,
  }) : _result = candidate {
    _sessionBinding = sessionBinding;
    _refreshHistory();
  }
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

  AgentSessionBinding? _sessionBinding;
  AgentSessionBinding? get sessionBinding => _sessionBinding;
  final StudioProject project;
  final ApprovedSourceProposal evidence;
  final RecordStorage records;
  final GenerationHost host;
  final CandidatePromotion publish;
  final void Function()? requireWorking;
  final CandidateReopenBasis? reopenBasis;
  CandidateVerificationStore? _activeStore;
  Future<void> _stopWrite = Future<void>.value();
  bool _stopSaving = false;
  String? _stopSaveError, _stopHistoryError;
  Map<int, CandidateStopRequest> _stopRequests = const {};
  bool get stopRequestSaving => _stopSaving;
  String? get stopRequestSaveError => _stopSaveError;
  String? get stopRequestHistoryError => _stopHistoryError;
  CandidateStopRequest? stopRequestFor(CandidateVerificationRun run) {
    final request = _stopRequests[run.number];
    return request?.matches(project.id, run) == true ? request : null;
  }

  GeneratedProject? _unsavedObservation;
  Map<int, CandidateRecoveryAcknowledgement> _acknowledgements = const {};
  String? _acknowledgementHistoryError;
  String? get acknowledgementHistoryError => _acknowledgementHistoryError;
  CandidateRecoveryAcknowledgement? acknowledgementFor(
    CandidateVerificationRun run,
  ) {
    final value = _acknowledgements[run.number];
    return value?.matches(project.id, run) == true ? value : null;
  }

  List<CandidateVerificationRun> _history = const [];
  List<CandidateVerificationRun> get history => _history;
  CandidateVerificationRun? get interruptedRun {
    // Live verification also journals a pending command before every step.
    if (_activeStore != null) return null;
    final last = _history.lastOrNull;
    if (last == null ||
        last.finished ||
        last.snapshot.pendingOperation.isEmpty) {
      return null;
    }
    return last;
  }

  String? _historyError;
  String? get historyError => _historyError;
  void _refreshHistory() {
    ++_launchEpoch;
    _launchHistory = const {};
    _launchHistoryError = null;
    _launchLoading = false;
    _stopRequests = const {};
    _stopHistoryError = null;
    _acknowledgements = const {};
    _acknowledgementHistoryError = null;
    try {
      final store = CandidateVerificationStore(records, project.id);
      _history = store.load().runs;
      final requests = <int, CandidateStopRequest>{};
      final acknowledgements = <int, CandidateRecoveryAcknowledgement>{};
      for (final run in _history) {
        try {
          final acknowledgement = store.acknowledgementFor(run);
          if (acknowledgement != null) {
            acknowledgements[run.number] = acknowledgement;
          }
        } catch (_) {
          _acknowledgementHistoryError = 'Saved recovery acknowledgement is unreadable. Retained records have not been replaced.';
        }
        try {
          final request = store.stopRequestFor(run);
          if (request != null) requests[run.number] = request;
        } catch (_) {
          _stopHistoryError = 'Saved Stop request evidence is unreadable. Retained records have not been replaced.';
        }
      }
      _stopRequests = Map.unmodifiable(requests);
      _acknowledgements = Map.unmodifiable(acknowledgements);
      _historyError = null;
      unawaited(_refreshReceipts(_history));
      unawaited(_refreshLaunchObservations(_history));
    } catch (_) {
      _historyError =
          'Saved candidate check history is unreadable. '
          'Verification is blocked; retained records have not been replaced.';
    }
  }

  Map<int, List<CandidateLaunchObservation>> _launchHistory = const {};
  String? _launchHistoryError;
  String? get launchHistoryError => _launchHistoryError;
  int _launchEpoch = 0;
  bool _launchLoading = false;
  bool get launchEvidenceSupported => host is CandidateLaunchObservationHost;

  List<CandidateLaunchObservation> launchObservationsFor(
    CandidateVerificationRun run,
  ) {
    if (!_history.any(
      (current) => CandidateRecoveryStatus.sameRun(current, run),
    )) {
      return const [];
    }
    return _launchHistory[run.number] ?? const [];
  }

  String launchEvidenceSummaryFor(CandidateVerificationRun run) {
    if (_launchLoading) return 'Reading historical process-creation evidence…';
    if (_launchHistoryError != null ||
        _historyError != null ||
        !_history.any(
          (current) => CandidateRecoveryStatus.sameRun(current, run),
        )) {
      return 'Historical process-creation evidence is unavailable.';
    }
    if (launchObservationsFor(run).isEmpty) {
      return 'No process-creation observation is saved. This does not prove the command never started.';
    }
    return 'Historical helper reports only; these do not authorize recovery or replay.';
  }

  Future<void> _refreshLaunchObservations(
    List<CandidateVerificationRun> runs,
  ) async {
    final reader = host;
    if (reader is! CandidateLaunchObservationHost) return;
    final epoch = _launchEpoch;
    _launchLoading = true;
    void checkCurrent() {
      if (isDisposed || epoch != _launchEpoch) {
        throw StateError('Historical launch review changed.');
      }
    }

    final found = <int, List<CandidateLaunchObservation>>{};
    try {
      for (final run in runs.where((run) => run.dispatchId != null)) {
        checkCurrent();
        final observations = await (reader as CandidateLaunchObservationHost)
            .readCandidateLaunchObservations(run, checkCurrent: checkCurrent);
        checkCurrent();
        final hashes = CandidateRecoveryStatus.fingerprints(run);
        if (observations.length > RecoveryOperation.values.length ||
            observations.map((item) => item.operation).toSet().length !=
                observations.length ||
            observations.any(
              (item) =>
                  item.context.dispatchId != run.dispatchId ||
                  item.context.sourceFingerprint != hashes['source'] ||
                  item.context.approvalFingerprint != hashes['approval'] ||
                  item.context.executionFingerprint != hashes['execution'],
            )) {
          throw const FormatException('Mismatched saved launch evidence.');
        }
        found[run.number] = List.unmodifiable(observations);
      }
      checkCurrent();
      _launchHistory = Map.unmodifiable(found);
      _launchLoading = false;
      update();
    } catch (_) {
      if (!isDisposed && epoch == _launchEpoch) {
        _launchLoading = false;
        _launchHistoryError = 'Historical process-creation evidence is unavailable. Completion evidence and the check journal are unchanged.';
        update();
      }
    }
  }

  Map<int, List<CandidateOperationReceipt>> _receiptHistory = const {};
  String? _receiptHistoryError;
  String? get receiptHistoryError => _receiptHistoryError;
  int _receiptEpoch = 0;
  bool _receiptsLoading = false, _receiptsReadable = false;

  CandidateRecoveryStatus? recoveryStatusFor(CandidateVerificationRun run) {
    if (!_history.any(
      (current) => CandidateRecoveryStatus.sameRun(current, run),
    )) {
      return null;
    }
    return CandidateRecoveryStatus.inspect(
      projectId: project.id,
      run: run,
      execution: savedExecutionFor(run),
      receipts: receiptsFor(run),
      stop: stopRequestFor(run),
      stopEvidenceUnavailable: _stopHistoryError != null,
      evidence: _historyError != null
          ? CandidateRecoveryEvidence.unavailable
          : _receiptsLoading
          ? CandidateRecoveryEvidence.loading
          : _receiptsReadable && _receiptHistoryError == null
          ? CandidateRecoveryEvidence.readable
          : CandidateRecoveryEvidence.unavailable,
    );
  }

  List<CandidateOperationReceipt> receiptsFor(CandidateVerificationRun run) =>
      _receiptHistory[run.number] ?? const [];

  Future<void> _refreshReceipts(List<CandidateVerificationRun> runs) async {
    final reader = host;
    final epoch = ++_receiptEpoch;
    _receiptHistory = const {};
    _receiptHistoryError = null;
    _receiptsReadable = false;
    _receiptsLoading = reader is CandidateReceiptHost;
    if (reader is! CandidateReceiptHost) return;
    final receiptReader = reader as CandidateReceiptHost;
    final found = <int, List<CandidateOperationReceipt>>{};
    try {
      for (final run in runs.where(
        (item) => item.snapshot.pendingOperation.isNotEmpty,
      )) {
        if (isDisposed || epoch != _receiptEpoch) return;
        final receipts = await receiptReader.readCandidateReceipts(run);
        if (isDisposed || epoch != _receiptEpoch) return;
        if (receipts.any(
          (receipt) => receipt.context.dispatchId != run.dispatchId,
        )) {
          throw const FormatException('Mismatched saved completion evidence.');
        }
        found[run.number] = List.unmodifiable(receipts);
      }
      if (!isDisposed && epoch == _receiptEpoch) {
        _receiptHistory = Map.unmodifiable(found);
        _receiptsLoading = false;
        _receiptsReadable = true;
        update();
      }
    } catch (_) {
      if (!isDisposed && epoch == _receiptEpoch) {
        _receiptsLoading = false;
        _receiptHistoryError = 'Saved native completion evidence is unavailable. The check journal is unchanged.';
        update();
      }
    }
  }

  /// Reads evidence only. Viewing a saved run never reconciles or replays it.
  AgentExecutionCheckpoint? savedExecutionFor(CandidateVerificationRun run) {
    final dispatchId = run.dispatchId;
    final storage = records;
    if (dispatchId == null || storage is! ConditionalRecordStorage) return null;
    try {
      final parts = dispatchId.split(':');
      final dispatched = AgentExecutionCheckpoint.fromJson({
        'version': 1,
        'taskId': parts.first,
        'revision': int.tryParse(parts.last),
        'phase': AgentExecutionPhase.executing.name,
      });
      final checkpoint = AgentExecutionCheckpointStore(storage)
          .load(dispatched.taskId);
      if (checkpoint == null) return null;
      final elapsed = checkpoint.revision - dispatched.revision;
      // Version one's direct/recovered paths have short identifiable prefixes.
      // A later revision alone cannot bind a snapshot to this dispatch: for
      // example cancellation at +5 can follow either this or a newer dispatch.
      // These bounds describe possible attribution, not authenticated history.
      final matches = switch (checkpoint.phase) {
        AgentExecutionPhase.created || AgentExecutionPhase.planning => false,
        AgentExecutionPhase.executing ||
        AgentExecutionPhase.recovering => checkpoint.dispatchId == dispatchId,
        AgentExecutionPhase.verifying => elapsed == 1 || elapsed == 2,
        AgentExecutionPhase.reviewing => elapsed == 2 || elapsed == 3,
        AgentExecutionPhase.completed => elapsed == 3 || elapsed == 4,
        AgentExecutionPhase.awaitingApproval ||
        AgentExecutionPhase.cancelled => elapsed >= 2 && elapsed <= 4,
      };
      return matches ? checkpoint : null;
    } catch (_) {
      return null;
    }
  }

  GeneratedProject _result;
  GeneratedProject get result => _result;
  String get checkStatus {
    // A persisted verifying phase does not establish a live command.
    if (_result.phase == SourceGenerationPhase.verifying &&
        _activeStore == null) {
      return 'interrupted or still active';
    }
    if (_result.phase == SourceGenerationPhase.failed &&
        _result.pendingOperation.isNotEmpty) {
      return 'interrupted';
    }
    return _result.phase.name;
  }

  bool _busy = false,
      _cancelled = false,
      _promoting = false,
      _transferred = false;
  bool get busy => _busy;
  bool get promoting => _promoting;
  bool get promoted => _transferred;
  bool _promotionUnconfirmed = false;
  bool get promotionUnconfirmed => _promotionUnconfirmed;
  String? _error;
  String? get error => _error;
  CandidateFailure? get failureDiagnosis =>
      CandidateFailure.inspect(_result, active: _busy || _transferred);
  Uri? _preview;
  Uri? get preview => _preview;

  void _authorize() {
    if (isDisposed || _cancelled || _promotionUnconfirmed) {
      throw StateError('Candidate operation stopped.');
    }
    if (!_result.confined) {
      throw StateError('Unconfined candidate refused.');
    }
    final binding = _sessionBinding;
    if (binding != null) {
      if (binding.boardTaskId != evidence.boardTaskId) {
        throw StateError(
          'Selected session task does not match the reviewed proposal.',
        );
      }
      AgentSessionRunAdmission(records, project, binding).requireCurrent();
    }
    final basis = reopenBasis;
    if (basis != null) {
      final raw = records.getString('studio.generation.v1.${project.id}');
      if (basis.projectId != project.id ||
          raw == null ||
          !basis.matchesWorkingRecord(raw) ||
          !basis.matchesCandidate(_result)) {
        throw StateError(
          'Prepared candidate or original working identity changed.',
        );
      }
    }
    requireWorking?.call();
    ApprovedSourceProposer(records).requireCurrent(project, evidence);
    if (_result.approval == null ||
        !_result.approval!.matches(evidence.approval) ||
        !BuildPlan.parse(
          evidence.approval.content,
          board: RequirementsStore(records).load(project.id),
        ).matchesTasks(_result.tasks)) {
      throw StateError(
        'Candidate does not match the reviewed approval/task graph.',
      );
    }
    if (GenerationInput(
          project,
          ApplicationStore(records).load(project).definition,
        ).compare(_result) !=
        GeneratedSnapshotStatus.current) {
      throw StateError('Candidate inputs no longer match the current project.');
    }
  }

  bool get _awaitingPromotion =>
      !isDisposed &&
      !_busy &&
      !_transferred &&
      !_promotionUnconfirmed &&
      _result.phase == SourceGenerationPhase.ready;

  bool get canPromote => _awaitingPromotion && _promotionAuthorized();

  bool _promotionAuthorized() {
    try {
      _authorize();
      return true;
    } catch (_) {
      return false;
    }
  }

  static const _verificationFailure =
      'Candidate verification stopped; working output retained. Check local toolchain and file access, current Plan approval and saved exits before retrying.';

  // A validation or runner exception may include host paths or private input.
  // Keep real command output and the unresolved dispatch evidence unchanged.
  static GeneratedProject _safeObservation(GeneratedProject reported) =>
      reported.failedOperation.isEmpty
      ? reported
      : reported.copy(error: _verificationFailure);

  Future<void> _progress(GeneratedProject reported) async {
    final value = _safeObservation(reported);
    // Exit observations must survive a late Stop/withdrawal. Pending dispatch
    // checkpoints still require current authority before they can unblock work.
    final observation =
        value.steps.length > _result.steps.length ||
        value.phase == SourceGenerationPhase.failed;
    if (!observation) _authorize();
    if (observation && !isDisposed) _unsavedObservation = value;
    await _activeStore!.checkpoint(value, observation ? () {} : _authorize);
    _unsavedObservation = null;
    if (!isDisposed) {
      _result = value;
      _refreshHistory();
      update();
    }
    _authorize();
  }

  static const verificationUnavailable =
      'Confined candidate verification is unavailable on this host. '
      'Saved working output and check history are retained.';

  bool get verificationSupported {
    try {
      final source = host;
      return source.supported &&
          (source is! CandidateVerificationSupport ||
              (source as CandidateVerificationSupport)
                  .confinedVerificationSupported);
    } catch (_) {
      return false;
    }
  }

  Future<void> verify({required bool approved}) async {
    if (!approved ||
        _busy ||
        _transferred ||
        _promotionUnconfirmed ||
        isDisposed) {
      return;
    }
    if (interruptedRun != null) {
      // A retained action may outlive the journal it displayed. Refresh the
      // evidence without admitting another command or replacing the result.
      _refreshHistory();
      _error ??= interruptedRun == null
          ? 'Review the updated check history before verifying again.'
          : 'Resolve interrupted verification before starting another check.';
      update();
      return;
    }
    if (!verificationSupported) {
      if (_error != verificationUnavailable) {
        _error = verificationUnavailable;
        update();
      }
      return;
    }
    _busy = true;
    _cancelled = false;
    _stopSaveError = null;
    _stopWrite = Future<void>.value();
    _unsavedObservation = null;
    _error = null;
    update();
    var started = false;
    try {
      if (!verificationSupported) {
        _error = verificationUnavailable;
        return;
      }
      _authorize();
      final store = CandidateVerificationStore(records, project.id);
      _activeStore = store;
      final initial = _result.copy(
        phase: SourceGenerationPhase.verifying,
        checkpointVersion: 1,
        steps: [],
        outputs: {},
        pendingOperation: '',
        failedOperation: '',
      );
      final binding = _sessionBinding;
      final run = await store.start(
        initial,
        _authorize,
        reopenBasis: reopenBasis,
        initialRequestOrigin: evidence.initialRequestOrigin,
        repairRequestReference: evidence.repairRequestReference,
        sessionAdmission: binding == null
            ? null
            : AgentSessionRunAdmission(records, project, binding),
      );
      if (binding != null) {
        _sessionBinding = binding.admitted(
          store.admittedSession!,
          run.dispatchId!,
        );
      }
      started = true;
      _result = initial;
      if (host case final CandidateReceiptHost receiptHost) {
        await receiptHost.prepareCandidateReceipts(run, _authorize);
      }
      _authorize();
      _result = initial;
      _refreshHistory();
      _authorize();
      final verified = _safeObservation(await host.verify(_result, _progress));
      _authorize();
      await store.checkpoint(
        verified,
        _authorize,
        finished: verified.pendingOperation.isEmpty,
      );
      _authorize();
      _result = verified;
    } catch (_) {
      if (!isDisposed) {
        _error = _cancelled
            ? 'Candidate verification stopped after cancellation; working output retained. Check saved exits and runtime activity before retrying. Stopping the local request does not confirm server-side inference stopped.'
            : _verificationFailure;
        _result = (_unsavedObservation ?? _result).copy(
          phase: SourceGenerationPhase.failed,
          error: _error!,
        );
        // Retain real completed evidence, but do not invent a command outcome.
        try {
          // Recording an observed stop grants no command or promotion authority.
          // CAS still prevents a superseded session from overwriting history.
          if (started) {
            await _activeStore?.checkpoint(
              _result,
              () {},
              finished: _result.pendingOperation.isEmpty,
            );
          }
        } catch (_) {
          if (!isDisposed) {
            _error = '$_error Candidate checkpoint could not be saved.';
          }
        }
      }
    } finally {
      while (true) {
        final saving = _stopWrite;
        await saving;
        if (identical(saving, _stopWrite)) break;
      }
      _activeStore = null;
      if (!isDisposed) _refreshHistory();
      _busy = false;
      update();
    }
  }

  Future<void> acknowledgeStopped(CandidateVerificationRun expected) async {
    if (_busy || isDisposed) return;
    _busy = true;
    _cancelled = false;
    update();
    try {
      _authorize();
      final binding = _sessionBinding;
      // History spans the project. Reconcile only the displayed snapshot and
      // only after the journal confirms the operator's acknowledgement.
      final matchesResult =
          _result.phase == SourceGenerationPhase.verifying &&
          jsonEncode(_result.toJson()) ==
              jsonEncode(expected.snapshot.toJson());
      await CandidateVerificationStore(records, project.id).acknowledgeStopped(
        expected,
        _authorize,
        sessionAdmission: binding == null
            ? null
            : AgentSessionRunAdmission(records, project, binding),
      );
      if (!isDisposed) {
        if (matchesResult) {
          _result = _result.copy(phase: SourceGenerationPhase.failed);
        }
        _error = null;
      }
    } catch (_) {
      if (!isDisposed) {
        _error = 'Recovery acknowledgement could not be confirmed. Review saved history before another action.';
      }
    } finally {
      _busy = false;
      if (!isDisposed) _refreshHistory();
      update();
    }
  }

  void cancel() {
    if (!_busy || _promoting || isDisposed) return;
    final first = !_cancelled;
    _cancelled = true;
    final store = _activeStore;
    if (first && store != null) {
      _stopSaving = true;
      _stopWrite = _saveStopRequest(store, DateTime.now().toUtc());
    }
    // Signalling the owned runtime must not wait for storage to succeed.
    try {
      host.cancelVerification();
    } catch (_) {
      if (!isDisposed) {
        _error = 'Stop was requested, but local cancellation could not be signalled. Check runtime activity.';
      }
    }
    update();
  }

  Future<void> _saveStopRequest(
    CandidateVerificationStore store,
    DateTime requestedAt,
  ) async {
    try {
      await store.requestStop(requestedAt);
    } catch (_) {
      if (!isDisposed) {
        _stopSaveError = 'The Stop request could not be saved. Check runtime activity and retained command evidence before retrying.';
      }
    } finally {
      _stopSaving = false;
      if (!isDisposed) {
        _refreshHistory();
        update();
      }
    }
  }

  Future<bool> promote({required bool approved}) async {
    if (!approved || !_awaitingPromotion) return false;
    // A different window can withdraw approval after the button was enabled.
    // Refresh the action without implying that publication started.
    if (!_promotionAuthorized()) {
      const refusal =
          'Promotion refused. Your working output is unchanged. '
          'Check the current Plan approval and reopen source review.';
      if (!isDisposed && _error != refusal) {
        _error = refusal;
        update();
      }
      return false;
    }
    if (isDisposed) return false;
    _busy = true;
    _promoting = true;
    _error = null;
    update();
    try {
      _authorize();
      _preview = await publish(_result, host, _authorize);
      _transferred = true;
      return true;
    } on CandidatePromotionUnconfirmed {
      _promotionUnconfirmed = true;
      if (!isDisposed) _error = CandidatePromotionUnconfirmed.message;
      return false;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Promotion refused; working output retained. Check local preview and storage access and the current Plan approval, then retry promotion.';
      }
      return false;
    } finally {
      _promoting = false;
      if (isDisposed && !_transferred) {
        try {
          await host.dispose();
        } catch (_) {
          // The closed review cannot report cleanup failures. Do not let an
          // external host error escape or prevent releasing controller state.
        }
      }
      _busy = false;
      update();
    }
  }

  // Revoke authority now; defer only this owner's active notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    try {
      _disposeNotifier();
    } finally {
      if (!_transferred) {
        try {
          host.cancelVerification();
        } catch (_) {
          // A failed cancellation request cannot skip independent disposal.
        }
        // Publication owns the host until its original durable commit resolves.
        if (!_promoting) {
          unawaited(Future<void>.sync(host.dispose).catchError((Object _) {}));
        }
      }
    }
  }
}
