// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import '../models/html/html_source_proposal.dart';
import '../models/html/html_creation_draft.dart';
import '../models/html/html_source_draft.dart';
import '../services/html/html_source_draft_store.dart';
import '../models/html/html_reference_report.dart';
import '../services/html/html_reference_inspector.dart';
import '../models/model_request_provenance.dart';
import '../models/project.dart';
import '../services/html/html_project_store.dart';
import '../services/html/html_source_proposer.dart';
import '../services/html/html_starter_store.dart';
import '../services/model_settings_store.dart';
import '../services/record_storage.dart';
import 'base_controller.dart';

/// Explicit review-only requests. No source reads, writes or execution authority.
class HtmlSourceReviewController extends BaseController {
  HtmlSourceReviewController({
    required StudioProject this.project,
    required this.records,
    HtmlSourceProposer? proposer,
    Future<HtmlReferenceReport> Function(HtmlSourceProposal)? inspectReferences,
    this.requestDeadline = const Duration(seconds: 90),
  }) : assert(requestDeadline > Duration.zero),
       _proposer = proposer ?? HtmlSourceProposer(),
       _inspectReferences = inspectReferences ?? inspectHtmlReferences {
    _readDraftState();
  }

  /// Creation has typed transient intent, never a synthetic registered project.
  HtmlSourceReviewController.creation({
    required HtmlCreationDraft draft,
    required this.records,
    HtmlSourceProposer? proposer,
    Future<HtmlReferenceReport> Function(HtmlSourceProposal)? inspectReferences,
    this.requestDeadline = const Duration(seconds: 90),
  }) : assert(requestDeadline > Duration.zero),
       project = null,
       _creationDraft = draft,
       _proposer = proposer ?? HtmlSourceProposer(),
       _inspectReferences = inspectReferences ?? inspectHtmlReferences;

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

  final StudioProject? project;
  HtmlCreationDraft? _creationDraft;
  int _creationRevision = 0;
  String? _creationIdeaInput;
  String? _creationInputError;
  String get creationIdeaInput =>
      _creationIdeaInput ?? _creationDraft?.idea ?? '';

  /// Raw form input is validated here so invalid Unicode/size edits revoke
  /// previous authority rather than throwing from a widget callback.
  void changeCreationIdea(String value) {
    final draft = _creationDraft;
    if (isDisposed || draft == null) return;
    try {
      final next = HtmlCreationDraft(
        idea: value,
        experience: draft.experience,
        features: draft.features,
      );
      if (next.idea.isEmpty) {
        throw const FormatException('Enter an HTML creation idea.');
      }
      changeCreationDraft(next);
      _creationIdeaInput = value;
    } on FormatException catch (failure) {
      if (_busy) stop();
      _creationIdeaInput = value;
      _creationInputError = failure.message;
      _error = failure.message;
      _creationRevision++;
      _revoked = true;
      _discardPendingInspection();
      update();
    }
  }

  HtmlCreationDraft? get creationDraft => _creationDraft;
  bool get supportsSavedDrafts => project != null;
  HtmlSourceProposal? _lastCompletedSource;

  /// Retained for reading only; this getter never grants export authority.
  HtmlSourceProposal? get lastCompletedSource => _lastCompletedSource;

  void changeCreationDraft(HtmlCreationDraft draft) {
    if (isDisposed || supportsSavedDrafts) return;
    if (_creationDraft?.identity == draft.identity &&
        _creationInputError == null) {
      return;
    }
    if (_busy) stop();
    _creationDraft = draft;
    _creationIdeaInput = draft.idea;
    _creationInputError = null;
    _error = null;
    _creationRevision++;
    _discardPendingInspection();
    update();
  }

  final RecordStorage records;
  final HtmlSourceProposer _proposer;
  final Future<HtmlReferenceReport> Function(HtmlSourceProposal)
  _inspectReferences;
  final Duration requestDeadline;
  bool _busy = false, _revoked = false, _inspecting = false;
  bool _locallyEdited = false;
  bool _saving = false;
  // Edit-only retry handle. It never authorizes export or preview, and exists
  // only while the same editor/context survives a diagnostics failure.
  HtmlSourceProposal? _retryEditBase;
  bool _savedDraftAvailable = false;
  bool get savedDraftAvailable => _savedDraftAvailable;
  String? _savedDraftError;
  String? get savedDraftError => _savedDraftError;
  StudioProject get _registeredProject {
    final value = project;
    if (value == null) {
      throw StateError('Transient HTML ideas have no registered project.');
    }
    return value;
  }

  HtmlSourceDraftStore get _drafts =>
      HtmlSourceDraftStore(records, _registeredProject.id);

  void _readDraftState() {
    try {
      _savedDraftAvailable = _drafts.load() != null;
      _savedDraftError = null;
    } catch (_) {
      _savedDraftAvailable = false;
      _savedDraftError = 'Saved HTML draft is unreadable. It has been preserved; saving cannot replace it.';
    }
  }

  Future<void> saveDraft() async {
    if (isDisposed || _busy || !supportsSavedDrafts) return;
    final displayed = proposal;
    if (displayed == null) return;
    _deadlineClock = null;
    _busy = true;
    _saving = true;
    _error = null;
    _status = 'Saving reviewed source draft…';
    void authorize() {
      _requireCurrent();
      if (!identical(displayed, _proposal)) throw StateError('Review changed.');
    }

    final timer = _startDeadline(() {
      if (isDisposed || !_saving || _revoked) return;
      stop();
      _status = 'Draft save deadline reached. Waiting for the write request to return. An already-committed write may remain; inspect the saved draft before retrying.';
      update();
    });
    try {
      update();
      authorize();
      await _drafts.save(
        HtmlSourceDraft(
          projectId: _registeredProject.id,
          contextDigest: HtmlSourceDraftStore.digest(_snapshot!),
          proposal: displayed,
          provenance: _provenance!,
          locallyEdited: _locallyEdited,
        ),
        context: _snapshot!,
        authorize: authorize,
      );
      authorize();
      _status = 'Source draft saved locally. Restoring requires matching project context and fresh diagnostics.';
    } catch (_) {
      if (!isDisposed && !_revoked) {
        _error = 'Draft save failed or context changed. Current source is retained; inspect the saved draft before retrying.';
        _status = 'Draft save did not publish success.';
      }
    } finally {
      timer.cancel();
      _status = _status.replaceFirst(
        'Waiting for the write request to return.',
        'The write request has returned.',
      );
      _saving = false;
      _busy = false;
      if (!isDisposed && supportsSavedDrafts) _readDraftState();
      update();
    }
  }

  Future<void> restoreDraft() async {
    if (isDisposed || _busy || !supportsSavedDrafts) return;
    HtmlSourceDraft draft;
    Map<String, String?> context;
    try {
      draft = _drafts.load()!;
      context = _capture();
      if (draft.contextDigest != HtmlSourceDraftStore.digest(context)) {
        throw StateError('Saved draft context changed.');
      }
    } catch (_) {
      _readDraftState();
      _error = 'Cannot restore this draft: it is missing, unreadable or its saved project context changed. Current source and saved bytes are preserved.';
      update();
      return;
    }
    // Retain source until replacement succeeds, without reviving old authority.
    final previous = proposal;
    final previousReferences = references;
    final previousProvenance = provenance;
    final previousEdited = _locallyEdited;
    _deadlineClock = null;
    _busy = true;
    _inspecting = true;
    _revoked = false;
    _retryEditBase = null;
    _discardPendingInspection();
    _snapshot = context;
    _proposal = null;
    _references = null;
    _provenance = null;
    _error = null;
    _cleanup = null;
    _status = 'Inspecting saved HTML source draft…';
    final timer = _startDeadline(() {
      if (isDisposed || !_busy || _revoked) return;
      stop();
      _status = 'HTML diagnostics deadline reached. Waiting for analysis to settle. No files changed.';
      update();
    });
    try {
      update();
      _requireCurrent();
      final report = await _inspectReferences(draft.proposal);
      _requireCurrent();
      _proposal = draft.proposal;
      _references = report;
      _provenance = draft.provenance;
      _locallyEdited = draft.locallyEdited;
      _status = 'Saved source draft restored for review. No approval, files or preview changed.';
    } catch (_) {
      if (!isDisposed && !_revoked) {
        _error = 'Draft diagnostics failed or project context changed. Saved bytes are retained; retry restoration.';
        try {
          _requireCurrent();
          if (previous != null) {
            _proposal = HtmlSourceProposal.decode(
              jsonEncode({
                'summary': previous.summary,
                'files': previous.files,
              }),
              responseModel: previous.responseModel,
            );
            _references = previousReferences;
            _provenance = previousProvenance;
            _locallyEdited = previousEdited;
          }
        } catch (_) {
          // Retained source from a changed context cannot regain authority.
        }
        _status = _proposal == null ? 'No restored proposal available.' : 'Restoration failed. Current reviewed source is retained; saved draft unchanged.';
      }
    } finally {
      timer.cancel();
      await _cleanup;
      _inspecting = false;
      _busy = false;
      _status = _status.replaceFirst(
        'Waiting for analysis to settle.',
        'The analysis request has returned; result ignored.',
      );
      update();
    }
  }

  bool get locallyEdited => _locallyEdited;
  bool get busy => _busy;
  String? _error;
  String? get error => _error;
  String _status = 'Request untrusted source for review. No files will change.';
  String get status => _status;
  HtmlSourceProposal? _proposal;
  ModelRequestProvenance? _provenance;
  HtmlReferenceReport? _references;
  HtmlReferenceReport? get references => proposal == null ? null : _references;
  Map<String, String?>? _snapshot;
  Future<void>? _cleanup;
  Completer<void>? _connectionCheck;

  Map<String, String?> _capture() {
    final draft = _creationDraft;
    if (draft != null) {
      return {
        'creationIntent': draft.identity,
        'creationRevision': '$_creationRevision',
        ModelSettingsStore.activeKey: records.getString(
          ModelSettingsStore.activeKey,
        ),
      };
    }
    // Registered reviews always require their original stored source identity.
    final registeredProject = _registeredProject;
    HtmlProjectStore(records).resolve(registeredProject);
    return {
      for (final key in [
        HtmlProjectStore.projectsKey,
        HtmlStarterStore.key,
        'studio.requirements.v1.${registeredProject.id}',
        'studio.chat.v1.${registeredProject.id}',
        'studio.planApproval.v1.${registeredProject.id}',
      ])
        key: records.getString(key),
    };
  }

  Stopwatch? _deadlineClock;
  void Function()? _expireDeadline;

  Timer _startDeadline(void Function() expire) {
    _deadlineClock = Stopwatch()..start();
    _expireDeadline = expire;
    return Timer(requestDeadline, expire);
  }

  // Browser parsing can block timer delivery. Check elapsed time at authority
  // boundaries as well, so an overdue result never becomes a current review.
  void _requireWithinDeadline() {
    if (_busy &&
        !_revoked &&
        (_deadlineClock?.elapsed ?? Duration.zero) >= requestDeadline) {
      _expireDeadline?.call();
      throw StateError('Review deadline reached.');
    }
  }

  void _requireCurrent() {
    if (isDisposed || _revoked) throw StateError('Review revoked.');
    _requireWithinDeadline();
    final now = _capture();
    _requireWithinDeadline();
    if (isDisposed || _revoked) throw StateError('Review revoked.');
    if (_snapshot == null ||
        now.entries.any((entry) => _snapshot![entry.key] != entry.value)) {
      if (_creationDraft != null) {
        // Once observed, changed creation inputs cannot revive old consent.
        if (_busy) stop();
        _revoked = true;
      }
      throw StateError('Review inputs changed.');
    }
  }

  HtmlSourceProposal? get proposal {
    if (_proposal == null || _busy) return null;
    try {
      _requireCurrent();
      return _proposal;
    } catch (_) {
      return null;
    }
  }

  /// Export authority belongs only to this exact current, temporary proposal.
  void authorizeProposal(HtmlSourceProposal displayed) {
    _requireCurrent();
    if (_busy || !identical(displayed, _proposal)) {
      throw StateError('Source proposal changed.');
    }
  }

  bool get stale => _proposal != null && proposal == null;
  ModelRequestProvenance? get provenance =>
      proposal == null ? null : _provenance;

  HtmlSourceProposal? _pendingInspection;
  ModelRequestProvenance? _pendingInspectionProvenance;

  bool get canRetryDiagnostics {
    if (_busy || _pendingInspection == null) return false;
    try {
      _requireCurrent();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _discardPendingInspection() {
    _pendingInspection = null;
    _pendingInspectionProvenance = null;
  }

  Future<void> retryDiagnostics() async {
    if (!canRetryDiagnostics) return;
    final pending = _pendingInspection!;
    final pendingProvenance = _pendingInspectionProvenance!;
    final previous = proposal;
    final previousReferences = references;
    final previousProvenance = provenance;
    final previousEdited = _locallyEdited;
    _deadlineClock = null;
    _busy = true;
    _inspecting = true;
    _proposal = null;
    _references = null;
    _provenance = null;
    _retryEditBase = null;
    _error = null;
    _status = 'Retrying HTML diagnostics without another model request…';
    final timer = _startDeadline(() {
      if (isDisposed || !_busy || _revoked) return;
      stop();
      _status = 'HTML diagnostics deadline reached. Waiting for analysis to settle. No files changed.';
      update();
    });
    try {
      update();
      _requireCurrent();
      final report = await _inspectReferences(pending);
      _requireCurrent();
      _proposal = pending;
      _lastCompletedSource = pending;
      _references = report;
      _provenance = pendingProvenance;
      _locallyEdited = false;
      _discardPendingInspection();
      _status = 'Untrusted proposal ready for review. No files changed.';
    } catch (_) {
      if (!isDisposed && !_revoked) {
        _error = 'HTML diagnostics failed or project context changed. No new model request was made.';
        try {
          _requireCurrent();
          if (previous != null) {
            _proposal = HtmlSourceProposal.decode(
              jsonEncode({
                'summary': previous.summary,
                'files': previous.files,
              }),
              responseModel: previous.responseModel,
            );
            _references = previousReferences;
            _provenance = previousProvenance;
            _locallyEdited = previousEdited;
          }
        } catch (_) {
          _discardPendingInspection();
        }
        _status = 'Diagnostics did not publish a new review. No files changed.';
      }
    } finally {
      timer.cancel();
      await _cleanup;
      _inspecting = false;
      _busy = false;
      _status = _status.replaceFirst(
        'Waiting for analysis to settle.',
        'The analysis request has returned; result ignored.',
      );
      if (!isDisposed) update();
    }
  }

  Future<void> request(
    String instruction, {
    HtmlSourceProposal? refinement,
  }) async {
    if (isDisposed || _busy) return;
    if (_creationInputError != null) {
      _error = _creationInputError;
      update();
      return;
    }
    if (_creationDraft?.idea.isEmpty == true ||
        (instruction.trim().isEmpty && _creationDraft == null) ||
        instruction.length > 8000) {
      _error = _creationDraft?.idea.isEmpty == true
          ? 'Enter an HTML creation idea before requesting source.'
          : 'Enter 1–8000 instruction characters.';
      update();
      return;
    }
    if (_creationDraft != null &&
        '${_creationDraft!.instruction}\nAdditional instructions: $instruction'
                .length >
            8000) {
      _error = 'Idea and instructions together exceed 8000 characters.';
      update();
      return;
    }
    if (refinement != null) {
      try {
        authorizeProposal(refinement);
        HtmlSourceProposer.refinementContext(refinement);
      } catch (_) {
        _error = 'Cannot refine this review: source is stale or exceeds the 24000-byte JSON context limit. Current source is retained; shorten it with local edits or request replacement source.';
        update();
        return;
      }
    }
    // A failed replacement must not discard unsaved reviewed source. Capture
    // only currently authorized source; recovery creates a new review identity.
    final previous = proposal;
    final previousReferences = references;
    final previousProvenance = provenance;
    final previousEdited = _locallyEdited;
    _deadlineClock = null;
    _busy = true;
    _revoked = false;
    _cleanup = null;
    _discardPendingInspection();
    _retryEditBase = null;
    _proposal = null;
    _references = null;
    _provenance = null;
    _locallyEdited = false;
    _error = null;
    Timer? deadline;
    final withdrawal = _connectionCheck = Completer<void>();
    try {
      _snapshot = _capture();
      // Only creation binds ongoing consent to model settings. Registered
      // reviews check the connection at dispatch without changing draft identity.
      const key = ModelSettingsStore.activeKey;
      final storage = records;
      final raw = _creationDraft == null
          ? storage.getString(key)
          : _snapshot![key];
      final config = ModelSettingsStore(storage).load();
      if (storage.getString(key) != raw) throw StateError('Settings changed.');
      config.endpoint;
      final provenance = ModelRequestProvenance(
        model: config.model,
        outputTokens: ModelRequestProvenance.sourceOutputTokens,
      )..validate();
      _status = 'Requesting HTML source for review…';
      update();
      // Progress listeners can revoke authority before inference dispatch.
      _requireCurrent();
      deadline = _startDeadline(() {
        if (!_busy || isDisposed || _revoked) return;
        stop();
        _status = _connectionCheck != null
            ? 'Review deadline reached before sending a model request.'
            : _inspecting
            ? 'HTML diagnostics deadline reached. Waiting for analysis to settle. No files changed.'
            : 'Review deadline reached. Wait for transport cleanup before retrying.';
        update();
      });
      if (storage is ConditionalRecordStorage) {
        // The cache can outlive a change in another session. Compare without
        // writing so Stop and the deadline can leave a stalled read behind.
        await Future.any([
          storage.commitRecords(
            expected: {key: raw},
            updates: const {},
            authorize: () {},
          ),
          withdrawal.future,
        ]);
      }
      _requireCurrent();
      if (storage.getString(key) != raw) throw StateError('Settings changed.');
      if (withdrawal.isCompleted) return;
      _requireWithinDeadline();
      _connectionCheck = null;
      final value = await _proposer.propose(
        config: config,
        instruction: _creationDraft == null
            ? instruction
            : '${_creationDraft!.instruction}\nAdditional instructions: $instruction',
        refinement: refinement,
        onProgress: (receivedChunks) {
          _requireCurrent();
          _status =
              'Response chunks received: $receivedChunks. Waiting for complete source validation…';
          update();
          _requireCurrent();
        },
      );
      _requireCurrent();
      _pendingInspection = value;
      _pendingInspectionProvenance = provenance.withResponseModel(
        value.responseModel,
      );
      _inspecting = true;
      _status = 'Inspecting HTML references…';
      update();
      _requireCurrent();
      final references = await _inspectReferences(value);
      _requireCurrent();
      _references = references;
      _proposal = value;
      _lastCompletedSource = value;
      _provenance = provenance.withResponseModel(value.responseModel);
      _discardPendingInspection();
      _status = 'Untrusted proposal ready for review. No files changed.';
    } catch (_) {
      if (!isDisposed && !_revoked) {
        _error = _connectionCheck != null
            ? 'No request sent. Reopen ASG and check local model settings before retrying.'
            : _creationDraft != null
            ? 'HTML idea review failed. Check the current idea and local model settings, then retry. No files changed.'
            : 'Review request failed or saved project context changed. Check local model settings and project records, then retry. No files changed.';
        try {
          _requireCurrent();
          // An unconfirmed connection must not renew creation consent.
          // The last completed source remains available for reading.
          if (previous != null &&
              (_creationDraft == null || _connectionCheck == null)) {
            _proposal = HtmlSourceProposal.decode(
              jsonEncode({
                'summary': previous.summary,
                'files': previous.files,
              }),
              responseModel: previous.responseModel,
            );
            _references = previousReferences;
            _provenance = previousProvenance;
            _locallyEdited = previousEdited;
          }
        } catch (_) {
          _discardPendingInspection();
          // Stale context cannot regain source authority after failure.
        }
        _status = _proposal == null ? 'No current proposal available.' : 'Replacement failed. Previous reviewed source is retained; no files changed.';
      }
    } finally {
      deadline?.cancel();
      _connectionCheck = null;
      // A separately dispatched Stop cleanup may outlive the request itself.
      await _cleanup;
      if (_inspecting) {
        _inspecting = false;
        _status = _status.replaceFirst(
          'Waiting for analysis to settle.',
          'The analysis request has returned; result ignored.',
        );
      }
      _busy = false;
      update();
    }
  }

  /// Valid edits replace review identity before asynchronous inspection. Existing
  /// exports/previews retain only the old object and immediately lose authority.
  Future<void> revise(
    HtmlSourceProposal displayed,
    Map<String, String> files,
  ) async {
    if (isDisposed || _busy) return;
    HtmlSourceProposal candidate;
    try {
      _requireCurrent();
      if (!identical(displayed, _retryEditBase)) {
        authorizeProposal(displayed);
      }
      candidate = HtmlSourceProposal.decode(
        jsonEncode({'summary': displayed.summary, 'files': files}),
      );
    } catch (_) {
      _error = 'Edits are invalid or this review is stale. Keep nonempty HTML/CSS, optional nonempty JavaScript/SVG and the existing file/size limits.';
      update();
      return;
    }
    _deadlineClock = null;
    _busy = true;
    _inspecting = true;
    _proposal = null;
    _references = null;
    _error = null;
    _cleanup = null;
    _discardPendingInspection();
    _retryEditBase = null;
    _status = 'Inspecting edited HTML references…';
    final timer = _startDeadline(() {
      if (isDisposed || !_busy || _revoked) return;
      stop();
      _status = 'HTML diagnostics deadline reached. Waiting for analysis to settle. No files changed.';
      update();
    });
    try {
      update();
      _requireCurrent();
      final references = await _inspectReferences(candidate);
      _requireCurrent();
      _proposal = candidate;
      _lastCompletedSource = candidate;
      _references = references;
      _locallyEdited = true;
      _status = 'Locally edited proposal ready for review. No files changed.';
    } catch (_) {
      if (!isDisposed && !_revoked) {
        try {
          _requireCurrent();
          _retryEditBase = displayed;
        } catch (_) {
          // Changed inputs cannot regain edit, export or preview authority.
        }
        _error = _retryEditBase == null
            ? 'Edited-source inspection failed or project context changed. Request a new proposal. No files changed.'
            : 'Edited-source inspection failed. Your editor is retained; correct or retry Save edits for review. No files changed.';
        _status = 'No current proposal available.';
      }
    } finally {
      timer.cancel();
      await _cleanup;
      _inspecting = false;
      _busy = false;
      _status = _status.replaceFirst(
        'Waiting for analysis to settle.',
        'The analysis request has returned; result ignored.',
      );
      update();
    }
  }

  void stop() {
    if (isDisposed || _revoked) return;
    if (!_busy) {
      _discardPendingInspection();
      update();
      return;
    }
    _revoked = true;
    _discardPendingInspection();
    _retryEditBase = null;
    _proposal = null;
    final check = _connectionCheck;
    if (check != null) {
      check.complete();
      _status = 'Review stopped before sending a model request.';
      update();
      return;
    }
    if (_saving) {
      _status = 'Draft save stopped. An already-committed write may remain; inspect the saved draft after the write returns.';
      update();
      return;
    }
    _status = _inspecting
        ? 'HTML diagnostics stopped. Waiting for analysis to settle. No files changed.'
        : 'Review stopped. Waiting for transport cleanup; server-side inference may continue.';
    // Assign before notifying: reentrant listeners cannot redispatch cleanup.
    _cleanup = _proposer.cancel().catchError((Object _) {
      if (!isDisposed) {
        _error = 'Transport cleanup failed. Result ignored; inspect local runtime activity before retrying. Server-side inference may continue.';
        update();
      }
    });
    update();
  }

  // Withdraw review authority now; defer only active notifier teardown.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _revoked = true;
    _discardPendingInspection();
    _retryEditBase = null;
    final check = _connectionCheck;
    if (check == null) {
      unawaited(_proposer.cancel().catchError((Object _) {}));
    } else if (!check.isCompleted) {
      check.complete();
    }
    _disposeNotifier();
  }
}
