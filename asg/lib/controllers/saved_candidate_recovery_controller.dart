// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import '../models/agent_session.dart';
import '../models/agent_session_binding.dart';
import '../models/approved_source_proposal.dart';
import '../models/candidate_reopen_context.dart';
import '../models/project.dart';
import '../services/application_store.dart';
import '../services/candidate_reopen_context_store.dart';
import '../services/candidate_verification_store.dart';
import '../services/candidate_request_lineage_store.dart';
import '../services/candidate_repair_lineage_store.dart';
import '../models/candidate_repair_lineage.dart';
import '../models/selected_repair_request.dart';
import '../models/session_proposal_reference.dart';
import '../models/candidate_request_lineage.dart';
import '../services/generation_host.dart';
import '../services/generation_host_factory.dart';
import '../services/record_storage.dart';
import '../services/source_generation_store.dart';
import 'base_controller.dart';
import 'source_candidate_controller.dart';
import 'source_generation_controller.dart';

/// Owns two fresh hosts. Opening inspects retained source only; existing candidate
/// controls keep acknowledgment, verification and promotion as separate actions.
class SavedCandidateRecoveryController extends BaseController {
  SavedCandidateRecoveryController({
    required this.project,
    required this.records,
    required this.selectedSession,
    required this.runNumber,
    GenerationHost Function()? createHost,
  }) : _createHost = createHost ?? createGenerationHost;
  bool _retired = false, _notifierDisposed = false;
  int _notificationDepth = 0, _childNotificationDepth = 0;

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

  final StudioProject project;
  final ConditionalRecordStorage records;
  final AgentSession selectedSession;
  final int runNumber;
  // An injected factory must return distinct, newly owned hosts.
  final GenerationHost Function() _createHost;
  final Set<GenerationHost> _openingHosts = Set.identity();
  bool _busy = false;
  String? _error;
  int _epoch = 0;
  CandidateReopenContext? _context;
  CandidateReopenBasis? _basis;
  ApprovedSourceProposal? _evidence;
  SourceGenerationController? _working;
  SourceCandidateController? _candidate;
  bool get busy => _busy;
  String? get error => _error;
  CandidateReopenContext? get context => _context;
  ApprovedSourceProposal? get evidence => _evidence;
  SourceCandidateController? get candidate => _candidate;
  bool get canLeave => !(_candidate?.busy ?? false);
  bool get actionsEnabled {
    if (_busy || isDisposed || _candidate == null || _candidate!.promoted) {
      return false;
    }
    try {
      _requireCurrent();
      return true;
    } catch (_) {
      return false;
    }
  }

  String? get actionError =>
      _candidate != null && !_candidate!.promoted && !actionsEnabled && !_busy
      ? 'Recovery actions are unavailable. Approval, session, source context or working build changed. Existing history is retained.'
      : null;

  CandidateReopenContextStore get _store =>
      CandidateReopenContextStore(records, project);
  void _requireCurrent() {
    final origin = _context;
    final basis = _basis;
    if (isDisposed ||
        origin == null ||
        basis == null ||
        records.getString(origin.storageKey) != jsonEncode(origin.toJson())) {
      throw StateError('Saved candidate context changed.');
    }
    final session = _candidate?.sessionBinding?.session ?? origin.session;
    final current = _store.loadLatest(
      session,
      session.dispatches.last.runNumber,
    );
    if (jsonEncode(current.basis.toJson()) != jsonEncode(basis.toJson())) {
      throw StateError('Prepared candidate evidence changed.');
    }
  }

  Future<void> open() async {
    if (_busy || isDisposed || _candidate != null) return;
    final epoch = ++_epoch;
    _busy = true;
    _error = null;
    update();
    GenerationHost? workingHost, candidateHost;
    SourceGenerationController? working;
    SourceCandidateController? candidate;
    var adopted = false;
    var unsupported = false;
    try {
      if (isDisposed || epoch != _epoch) return;
      final context = _store.loadLatest(selectedSession, runNumber);
      final basis = context.basis;
      final run = CandidateVerificationStore(
        records,
        project.id,
      ).load().runs.last;
      final lineageKey =
          '${CandidateRequestLineage.prefix}${project.id}.$runNumber';
      final repairLineageKey =
          '${CandidateRepairLineage.prefix}${project.id}.$runNumber';
      String? lineageRaw, repairLineageRaw;
      var lineageReadable = false;
      SessionProposalOrigin? initialOrigin;
      SelectedRepairRequestReference? repairReference;
      try {
        lineageRaw = records.getString(lineageKey);
        repairLineageRaw = records.getString(repairLineageKey);
        if (lineageRaw != null && repairLineageRaw != null) {
          throw StateError('Conflicting candidate request origins.');
        }
        if (lineageRaw != null) {
          initialOrigin = CandidateRequestLineageStore(
            records,
            project.id,
          ).load(run)?.lineage.origin;
        }
        if (repairLineageRaw != null) {
          repairReference = CandidateRepairLineageStore(
            records,
            project.id,
          ).load(run)?.lineage.repairRequestReference;
        }
        lineageReadable = true;
      } catch (_) {
        initialOrigin = null;
        repairReference = null;
        // Optional absent/unreadable/conflicting proof grants no inferred origin.
      }
      workingHost = _createHost();
      _openingHosts.add(workingHost);
      if (isDisposed || epoch != _epoch) return;
      candidateHost = _createHost();
      _openingHosts.add(candidateHost);
      if (isDisposed || epoch != _epoch) return;
      if (identical(workingHost, candidateHost) ||
          !workingHost.supported ||
          !candidateHost.supported ||
          workingHost is! CandidateSourceInspectionHost ||
          candidateHost is! CandidateSourceInspectionHost) {
        unsupported = true;
        throw UnsupportedError(
          'Read-only candidate source inspection is unavailable on this host.',
        );
      }
      if (isDisposed || epoch != _epoch) return;
      _store.requireUnchanged(context);
      if (isDisposed || epoch != _epoch) return;
      await (workingHost as CandidateSourceInspectionHost).checkSources(
        basis.working,
      );
      if (isDisposed || epoch != _epoch) return;
      // This reloads the selected session, approval and saved input identities;
      // a completed first read cannot authorize a second read after revocation.
      _store.requireUnchanged(context);
      await (candidateHost as CandidateSourceInspectionHost).checkSources(
        run.snapshot,
      );
      if (isDisposed || epoch != _epoch) return;
      _store.requireUnchanged(context);
      if (lineageReadable &&
          (records.getString(lineageKey) != lineageRaw ||
              records.getString(repairLineageKey) != repairLineageRaw)) {
        throw StateError('Request lineage changed during reopening.');
      }
      if (initialOrigin != null) {
        CandidateRequestLineageStore(records, project.id).load(run);
      }
      if (repairReference != null) {
        final retained = CandidateRepairLineageStore(
          records,
          project.id,
        ).load(run);
        if (retained?.lineage.repairRequestReference.encode() !=
            repairReference.encode()) {
          throw StateError('Repair request lineage changed during reopening.');
        }
      }
      final before = AgentSession.fromJson({
        ...context.session.toJson(),
        'revision': context.session.revision - 1,
        'dispatches': context.session.dispatches
            .take(context.session.dispatches.length - 1)
            .map((ref) => ref.toJson())
            .toList(),
      });
      // Local children own their hosts before any constructor/getter callback.
      // Parent closure must not dispose the same host again during cleanup.
      _openingHosts.remove(workingHost);
      try {
        working = SourceGenerationController(
          project: project,
          definition: ApplicationStore(records).load(project).definition,
          store: SourceGenerationStore(records),
          host: workingHost,
          selectedSession: before,
        );
      } catch (_) {
        await _disposeHost(workingHost);
        rethrow;
      }
      if (isDisposed || epoch != _epoch) return;
      if (!working.available || working.error != null) {
        throw StateError('Working build is unavailable.');
      }
      if (isDisposed || epoch != _epoch) return;
      final binding = AgentSessionBinding.select(
        session: before,
        projectId: project.id,
        boardTaskId: basis.evidence.boardTaskId,
      ).admitted(context.session, context.dispatchId);
      final evidence = ApprovedSourceProposal(
        projectId: basis.evidence.projectId,
        boardTaskId: basis.evidence.boardTaskId,
        approval: basis.evidence.approval,
        proposal: basis.evidence.proposal,
        modelRequest: basis.evidence.modelRequest,
        initialRequestOrigin: initialOrigin,
        repairRequestReference: repairReference,
      );
      final publisher = working;
      _openingHosts.remove(candidateHost);
      try {
        candidate = SourceCandidateController(
          project: project,
          candidate: run.snapshot,
          evidence: evidence,
          records: records,
          host: candidateHost,
          reopenBasis: basis,
          sessionBinding: binding,
          requireWorking: _requireCurrent,
          publish: (value, host, authorize) => publisher.promoteCandidate(
            value,
            host,
            authorize,
            expectedWorking: basis.working,
          ),
        );
      } catch (_) {
        await _disposeHost(candidateHost);
        rethrow;
      }
      if (isDisposed || epoch != _epoch) return;
      _context = context;
      _basis = basis;
      _evidence = evidence;
      _working = working;
      _candidate = candidate;
      working.addListener(_changed);
      candidate.addListener(_changed);
      _openingHosts.remove(workingHost);
      _openingHosts.remove(candidateHost);
      adopted = true;
    } catch (_) {
      if (!isDisposed && epoch == _epoch) {
        _error = unsupported
            ? 'Saved candidate recovery is unavailable on this host. Read-only native source inspection is required; saved history is retained.'
            : 'Saved candidate could not be opened. Check the current session, Plan, source and working build. Missing legacy context is not recreated; existing records are retained.';
      }
    } finally {
      if (!adopted) {
        if (candidate != null) {
          _openingHosts.remove(candidateHost);
          candidate.dispose();
        } else {
          await _disposeOpeningHost(candidateHost);
        }
        if (working != null) {
          _openingHosts.remove(workingHost);
          working.dispose();
        } else if (!identical(workingHost, candidateHost)) {
          await _disposeOpeningHost(workingHost);
        }
        if (!isDisposed) {
          _working = null;
          _candidate = null;
          _context = null;
          _basis = null;
          _evidence = null;
        }
      }
      if (!isDisposed && epoch == _epoch) {
        _busy = false;
        update();
      }
    }
  }

  Future<void> _disposeOpeningHost(GenerationHost? host) async {
    if (host != null && _openingHosts.remove(host)) {
      await _disposeHost(host);
    }
  }

  static Future<void> _disposeHost(GenerationHost? host) async {
    try {
      await host?.dispose();
    } catch (_) {
      /* Cleanup failure grants no authority. */
    }
  }

  void _changed() {
    _childNotificationDepth++;
    try {
      update();
    } finally {
      _childNotificationDepth--;
    }
  }

  // Revoke ownership immediately; defer only active notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _epoch++;
    final opening = _openingHosts.toList();
    _openingHosts.clear();
    final candidate = _candidate;
    final working = _working;
    candidate?.removeListener(_changed);
    working?.removeListener(_changed);
    for (final host in opening) {
      unawaited(_disposeHost(host));
    }
    void disposeChildren() {
      // Each original child retains its own host cleanup. One failure must not
      // prevent the other original owner from receiving disposal.
      try {
        candidate?.dispose();
      } catch (_) {
        /* Cleanup failure grants no authority. */
      }
      try {
        working?.dispose();
      } catch (_) {
        /* Cleanup failure grants no authority. */
      }
    }

    if (_childNotificationDepth != 0) {
      // _changed is itself inside a child's notifyListeners. Let that stack
      // unwind before disposing the same notifier; listeners are already gone.
      scheduleMicrotask(disposeChildren);
    } else {
      disposeChildren();
    }
    _disposeNotifier();
  }
}
