// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import '../models/agent_execution_checkpoint.dart';
import '../models/candidate_promotion_failure.dart';
import '../models/generation_save_failure.dart';
import '../services/agent_execution_checkpoint_store.dart';
import '../services/candidate_verification_store.dart';
import '../models/app_definition.dart';
import '../models/generation_capabilities.dart';
import '../models/generation_toolchain.dart';
import '../models/generation_directory_failure.dart';
import '../models/generation_preview_launch_failure.dart';
import '../models/build_history_entry.dart';
import '../models/artifact_inspection.dart';
import '../models/build_plan.dart';
import '../models/plan_approval.dart';
import '../models/project.dart';
import '../models/source_generation.dart';
import '../services/generation_host.dart';
import '../services/generation_host_factory.dart';
import '../services/record_storage.dart';
import '../services/application_store.dart';
import '../services/plan_approval_store.dart';
import '../services/generation_input.dart';
import '../services/folder_picker.dart';
import '../models/agent_session.dart';
import '../models/agent_session_publication.dart';
import '../models/agent_session_binding.dart';
import '../services/agent_session_admission.dart';
import '../services/agent_session_store.dart';
import '../services/source_generation_store.dart';
import '../services/runtime_setup_store.dart';
import '../services/requirements_store.dart';
import 'base_controller.dart';
import 'source_review_controller.dart';

final class _RejectedReady implements Exception {
  const _RejectedReady();
}

class SourceGenerationController extends BaseController {
  SourceGenerationController({
    required this.project,
    required this.definition,
    required this.store,
    required GenerationHost host,
    this.selectedSession,
    this.createRollbackHost = createGenerationHost,
    // Preserve the public injection name while allowing promoted-host ownership.
    // ignore: prefer_initializing_formals
  }) : _host = host {
    try {
      _input = GenerationInput(project, definition);
      _result = store.load(project.id);
      _initialPython = RuntimeSetupStore(store.records).load().python;
    } catch (_) {
      _error = 'Build inputs, settings or history could not be read. Saved records have not been overwritten. Check saved project data and runtime settings. Reopen Build after resolving the problem.';
      _historyInvalid = true;
    }
  }
  final AgentSession? selectedSession;
  final StudioProject project;
  final AppDefinition definition;
  final SourceGenerationStore store;
  final GenerationHost Function() createRollbackHost;
  GenerationHost _host;
  GenerationHost get host => _host;
  GenerationCapabilities get capabilities => _host is GenerationCapabilitySource
      ? (_host as GenerationCapabilitySource).capabilities
      : const GenerationCapabilities.unknown();
  GenerationInput? _input;
  GenerationToolchain? _toolchain;
  GenerationToolchain? get toolchain => _toolchain;
  int _toolchainRevision = 0;

  void invalidateToolchain() {
    _toolchainRevision++;
    _toolchain = null;
    update();
  }

  Future<void> inspectToolchain(String sdk, String python) async {
    if (_busy || isDisposed) return;
    final revision = ++_toolchainRevision;
    _toolchain = null;
    _busy = true;
    update();
    try {
      if (isDisposed || revision != _toolchainRevision) return;
      final source = host;
      final report = source is GenerationToolchainSource
          ? await (source as GenerationToolchainSource)
                .inspectToolchain(sdk, python)
                .timeout(const Duration(seconds: 4))
          : const GenerationToolchain.unavailable();
      if (!isDisposed && revision == _toolchainRevision) _toolchain = report;
    } catch (_) {
      if (!isDisposed && revision == _toolchainRevision) {
        _toolchain = const GenerationToolchain.failed();
      }
    } finally {
      _busy = false;
      update();
    }
  }

  GeneratedSnapshotStatus get snapshotStatus =>
      _input?.compare(_result) ?? GeneratedSnapshotStatus.unknown;
  GeneratedProject? _result;
  GeneratedProject? get result => _result;
  List<BuildHistoryEntry> get buildHistory => store.history(project.id);

  final Map<String, ArtifactInspection> _inspections = {};
  String _historyKey(BuildHistoryEntry entry) => jsonEncode(entry.toJson());
  ArtifactInspection? artifactInspection(BuildHistoryEntry entry) =>
      _inspections[_historyKey(entry)];

  Future<void> inspectArtifacts(BuildHistoryEntry entry) async {
    if (_busy ||
        _historyInvalid ||
        isDisposed ||
        !buildHistory.any(
          (saved) => _historyKey(saved) == _historyKey(entry),
        )) {
      return;
    }
    _busy = true;
    update();
    try {
      if (isDisposed) return;
      final inspector = host;
      final outcome = inspector is ArtifactInspector
          ? await (inspector as ArtifactInspector).inspectArtifacts(
              entry.project,
            )
          : ArtifactInspection.unavailable;
      if (!isDisposed) _inspections[_historyKey(entry)] = outcome;
    } catch (_) {
      if (!isDisposed) {
        _inspections[_historyKey(entry)] = ArtifactInspection.unavailable;
      }
    } finally {
      _busy = false;
      update();
    }
  }

  bool canRollback(BuildHistoryEntry entry) =>
      available &&
      !_busy &&
      !isDisposed &&
      entry.project.phase == SourceGenerationPhase.ready &&
      entry.project.sources.isNotEmpty &&
      entry.project.outputs.isNotEmpty &&
      jsonEncode(entry.project.toJson()) != jsonEncode(_result?.toJson());

  /// Switches the working pointer only; never restores or overwrites files.
  Future<bool> rollback(
    BuildHistoryEntry entry, {
    required GeneratedProject expectedWorking,
    required bool confirmed,
  }) async {
    if (!confirmed || !canRollback(entry)) return false;
    _busy = true;
    _error = null;
    update();
    GenerationHost? replacement;
    var committed = false, retained = false;
    try {
      final records = store.records;
      if (records is! ConditionalRecordStorage) {
        throw UnsupportedError('Atomic storage is required for rollback.');
      }
      final key = '${store.prefix}${project.id}';
      final old = records.getString(key);
      void check() {
        if (isDisposed) throw StateError('Build session closed.');
        if (jsonEncode(_result?.toJson()) !=
            jsonEncode(expectedWorking.toJson())) {
          throw StateError('Working build changed. Select the version again.');
        }
      }

      check();
      if (old == null ||
          jsonEncode(store.load(project.id)?.toJson()) !=
              jsonEncode(expectedWorking.toJson())) {
        throw StateError('Saved working build changed. Reopen Build.');
      }
      final value = store.encodeRollback(project.id, entry);
      replacement = createRollbackHost();
      if (identical(replacement, _host)) {
        replacement = null;
        throw StateError('Rollback requires a separate preview host.');
      }
      // Native preview validates source/output fingerprints before serving.
      // The existing host remains alive until the durable switch succeeds.
      final uri = await replacement.startPreview(entry.project);
      check();
      final updates = <String, String>{
        key: value,
        'studio.generationPrevious.v1.${project.id}': old,
      };
      if (!await _commitWorkingPublication(
        records: records,
        expected: {key: old},
        updates: updates,
        authorize: check,
      )) {
        _publicationUnconfirmed = true;
        retained = true;
        if (isDisposed) {
          unawaited(
            Future<void>.sync(replacement.dispose).catchError((Object _) {}),
          );
        } else {
          _uncertainRollbackHosts.add(replacement);
          _error = 'Rollback could not be confirmed. Reopen Build and inspect the saved working version before another action.';
        }
        return false;
      }
      final previousHost = _host;
      _host = replacement;
      _result = entry.project;
      _preview = uri;
      committed = true;
      if (isDisposed) {
        unawaited(
          Future<void>.sync(replacement.dispose).catchError((Object _) {}),
        );
      }
      unawaited(
        Future<void>.sync(previousHost.dispose).catchError((Object _) {}),
      );
      return true;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Rollback did not complete; current work is preserved. Check the selected build artifacts and saved project storage. Reopen Build if the working version changed. Retry the selected rollback after resolving the problem.';
      }
      return false;
    } finally {
      try {
        if (!committed && !retained && replacement != null) {
          await Future<void>.sync(replacement.dispose)
              .catchError((Object _) {});
        }
      } finally {
        _busy = false;
        update();
      }
    }
  }

  /// Confirms only this caller's frozen output set. A stale cache after
  /// authorization is uncertainty, never proof that publication was refused.
  Future<bool> _commitWorkingPublication({
    required ConditionalRecordStorage records,
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    final before = <String, String?>{
      for (final key in updates.keys) key: records.getString(key),
    };
    final published = <String, String?>{...expected, ...updates};
    bool matches(Map<String, String?> snapshot) => snapshot.entries.every(
      (entry) => records.getString(entry.key) == entry.value,
    );
    var publicationAuthorized = false;
    try {
      await records.commitRecords(
        expected: expected,
        updates: updates,
        authorize: () {
          authorize();
          publicationAuthorized = true;
        },
      );
      return true;
    } catch (error, stack) {
      var observedPublished = false, observedBefore = false;
      try {
        observedPublished = matches(published) && matches(published);
        observedBefore = matches(before) && matches(before);
      } catch (_) {
        // Unreadable or mixed observations cannot establish either outcome.
      }
      if (publicationAuthorized && observedPublished) return true;
      if (!publicationAuthorized && observedBefore) {
        Error.throwWithStackTrace(error, stack);
      }
      return false;
    }
  }

  String _initialPython = 'python3';
  String get initialPython => _result?.python ?? _initialPython;
  String? _error;
  String? get error => _error;
  bool _busy = false, _historyInvalid = false, _publicationUnconfirmed = false;
  final _uncertainRollbackHosts = Set<GenerationHost>.identity();
  bool _progressSaveUnconfirmed = false;
  bool get progressSaveUnconfirmed => _progressSaveUnconfirmed;
  bool get busy => _busy;
  bool _verifying = false;
  bool get verifying => _verifying;
  bool _stopRequested = false;
  bool get stopRequested => _stopRequested;
  void stopVerification() {
    if (!_verifying || _stopRequested || isDisposed) return;
    _stopRequested = true;
    try {
      host.cancelVerification();
    } catch (_) {
      if (!isDisposed) {
        _error = 'Stop was requested, but local cancellation could not be signalled. Check runtime activity.';
      }
    }
    update();
  }

  bool get available =>
      host.supported &&
      !_historyInvalid &&
      !_publicationUnconfirmed &&
      !_progressSaveUnconfirmed &&
      project.type == 'Flutter';
  Uri? _preview;
  Uri? get preview => _preview;

  SourceReviewController? createSourceReview({
    FolderPicker? folderPicker,
    GenerationHost Function()? createCandidateHost,
  }) {
    final saved = _result;
    if (_busy || !available || saved == null || isDisposed) return null;
    return SourceReviewController(
      project: project,
      generated: saved,
      selectedSession: selectedSession,
      records: store.records,
      publishCandidate: (value, candidateHost, authorize) => promoteCandidate(
        value,
        candidateHost,
        authorize,
        expectedWorking: saved,
      ),
      folderPicker: folderPicker,
      createCandidateHost: createCandidateHost,
    );
  }

  Future<Uri> promoteCandidate(
    GeneratedProject candidate,
    GenerationHost candidateHost,
    void Function() authorize, {
    required GeneratedProject expectedWorking,
  }) async {
    if (_busy || isDisposed || _publicationUnconfirmed) {
      throw StateError('Build session unavailable.');
    }
    final records = store.records;
    if (records is! ConditionalRecordStorage) {
      throw UnsupportedError(
        'Atomic conditional storage is required for promotion.',
      );
    }
    final current = _result;
    if (current == null ||
        identical(candidateHost, _host) ||
        jsonEncode(current.toJson()) != jsonEncode(expectedWorking.toJson()) ||
        candidate.directory == current.directory ||
        !candidate.confined ||
        candidate.phase != SourceGenerationPhase.ready) {
      throw StateError('A separately verified candidate is required.');
    }
    GeneratedProject.fromJson(candidate.toJson());
    _busy = true;
    update();
    var committed = false, unconfirmed = false;
    try {
      void check() {
        if (isDisposed) throw StateError('Build session closed.');
        authorize();
        _recheckPlan(candidate.approval!);
      }

      check();
      final generationKey = 'studio.generation.v1.${project.id}';
      final old = records.getString(generationKey);
      if (old == null ||
          jsonEncode(store.load(project.id)!.toJson()) !=
              jsonEncode(current.toJson())) {
        throw StateError('Working build changed. Reopen review.');
      }
      final expected = <String, String?>{
        for (final key in [
          generationKey,
          'studio.projects.v1',
          'studio.application.v1.${project.id}',
          'studio.requirements.v1.${project.id}',
          'studio.planApproval.v1.${project.id}',
          'studio.chat.v1.${project.id}',
        ])
          key: records.getString(key),
      };
      final executionUpdates = <String, String>{};
      final journalStore = CandidateVerificationStore(records, project.id);
      final journal = journalStore.load();
      if (journal.runs.isNotEmpty) {
        final run = journal.runs.last;
        if (run.dispatchId != null &&
            run.finished &&
            jsonEncode(run.snapshot.toJson()) ==
                jsonEncode(candidate.toJson())) {
          final dispatchParts = run.dispatchId!.split(':');
          final dispatched = AgentExecutionCheckpoint.fromJson({
            'version': 1,
            'taskId': dispatchParts.first,
            'revision': int.tryParse(dispatchParts.last),
            'phase': AgentExecutionPhase.executing.name,
          });
          final executionKey = 'studio.agentExecution.v1.${dispatched.taskId}';
          final executionRaw = records.getString(executionKey);
          if (executionRaw == null) {
            throw StateError('Candidate execution checkpoint is missing.');
          }
          final execution = AgentExecutionCheckpointStore.decode(
            executionRaw,
            dispatched.taskId,
          );
          // Verification may follow this dispatch directly or after recovery.
          // A later retry has a different dispatch, even if its phase matches.
          final direct = dispatched.advance(AgentExecutionPhase.verifying);
          final recovered = dispatched
              .advance(AgentExecutionPhase.recovering)
              .advance(AgentExecutionPhase.verifying);
          if (execution.taskId != dispatched.taskId ||
              execution.phase != AgentExecutionPhase.verifying ||
              (execution.revision != direct.revision &&
                  execution.revision != recovered.revision)) {
            throw StateError('Candidate execution is not ready for review.');
          }
          expected[journalStore.key] = records.getString(journalStore.key);
          expected[executionKey] = executionRaw;
          executionUpdates[executionKey] = jsonEncode(
            execution
                .advance(AgentExecutionPhase.reviewing)
                .advance(AgentExecutionPhase.completed)
                .toJson(),
          );
        }
      }
      final selected = selectedSession;
      AgentSession? publicationSession;
      if (selected != null) {
        final savedSession = AgentSessionStore(
          records,
          project,
        ).load(selected.sessionId);
        if (savedSession == null ||
            savedSession.cancellationRequested ||
            savedSession.projectId != selected.projectId ||
            !savedSession.approval.matches(selected.approval) ||
            jsonEncode(savedSession.tasks.toJson()) !=
                jsonEncode(selected.tasks.toJson()) ||
            savedSession.dispatches.length <= selected.dispatches.length ||
            jsonEncode(
                  savedSession.dispatches
                      .take(selected.dispatches.length)
                      .map((ref) => ref.toJson())
                      .toList(),
                ) !=
                jsonEncode(
                  selected.dispatches.map((ref) => ref.toJson()).toList(),
                ) ||
            journal.runs.isEmpty) {
          throw StateError(
            'Selected session no longer matches this candidate.',
          );
        }
        final run = journal.runs.last;
        final reference = savedSession.dispatches.last;
        if (!run.finished ||
            reference.dispatchId != run.dispatchId ||
            reference.runNumber != run.number ||
            jsonEncode(run.snapshot.toJson()) !=
                jsonEncode(candidate.toJson())) {
          throw StateError(
            'Selected session has no matching verified candidate.',
          );
        }
        final admission = AgentSessionRunAdmission(
          records,
          project,
          AgentSessionBinding.select(
            session: savedSession,
            projectId: project.id,
            boardTaskId: reference.boardTaskId,
          ),
        );
        expected[savedSession.storageKey] = admission.requireCurrent();
        publicationSession = savedSession;
      }
      // Separate host: validating/starting the new preview cannot stop the old one.
      final uri = await candidateHost.startPreview(candidate);
      check();
      final publishedWorking = store.encodeUpdate(project.id, candidate);
      final publicationUpdates = <String, String>{};
      if (publicationSession != null) {
        final run = journal.runs.last;
        final executionKey =
            'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
        final before = expected[executionKey];
        final after = executionUpdates[executionKey];
        if (before == null || after == null) {
          throw StateError(
            'Bound publication requires a matching execution transition.',
          );
        }
        final publication = AgentSessionPublication.capture(
          session: publicationSession,
          run: run,
          originalWorkingRecord: old,
          publishedWorkingRecord: publishedWorking,
          executionBefore: AgentExecutionCheckpointStore.decode(
            before,
            run.dispatchId!.split(':').first,
          ),
        );
        if (jsonEncode(publication.executionAfter.toJson()) != after) {
          throw StateError('Publication execution identity changed.');
        }
        expected[publication.storageKey] = null;
        publicationUpdates[publication.storageKey] = jsonEncode(
          publication.toJson(),
        );
      }
      // Freeze timestamped build history/publication bytes once. A delivery
      // failure must never rerun encoding or repeat the transaction.
      final updates = <String, String>{
        ...executionUpdates,
        ...publicationUpdates,
        generationKey: publishedWorking,
        'studio.generationPrevious.v1.${project.id}': old,
      };
      if (!await _commitWorkingPublication(
        records: records,
        expected: expected,
        updates: updates,
        authorize: check,
      )) {
        unconfirmed = true;
        _publicationUnconfirmed = true;
        _error = CandidatePromotionUnconfirmed.message;
        throw const CandidatePromotionUnconfirmed();
      }
      // The atomic commit is the publication point. No cancellable work follows.
      final previousHost = _host;
      _host = candidateHost;
      _result = candidate;
      _preview = uri;
      committed = true;
      if (isDisposed) {
        unawaited(
          Future<void>.sync(candidateHost.dispose).catchError((Object _) {}),
        );
      }
      unawaited(
        Future<void>.sync(previousHost.dispose).catchError((Object _) {}),
      );
      return uri;
    } finally {
      try {
        if (!committed && !unconfirmed) await candidateHost.stopPreview();
      } finally {
        _busy = false;
        update();
      }
    }
  }

  String get planStatus {
    try {
      final approval = _requirePlan();
      final plan = BuildPlan.parse(
        approval.content,
        board: RequirementsStore(store.records).load(project.id),
      );
      return 'Current saved plan approved. Build runs the fixed Flutter starter pipeline only.\nValidated tasks: ${plan.preview}\n\n${approval.content}';
    } catch (_) {
      return 'Build is locked. Check saved project data, requirements and Plan approval. Open Plan, review a current structured starter Plan and approve it. Reopen Build after resolving unreadable saved records; existing output is preserved.';
    }
  }

  PlanApproval _requirePlan() {
    final approval = PlanApprovalStore(store.records)
        .requireCurrentApproval(project);
    final saved = ApplicationStore(store.records).load(project);
    final savedInput = GenerationInput(project, saved.definition);
    if (savedInput.applicationJson != _input?.applicationJson) {
      throw StateError(
        'The saved prototype changed. Reopen Build with the current prototype '
        'and review a fresh Plan before generating.',
      );
    }
    return approval;
  }

  void _recheckPlan(PlanApproval started) {
    final current = _requirePlan();
    BuildPlan.parse(
      current.content,
      board: RequirementsStore(store.records).load(project.id),
    );
    if (!current.matches(started)) {
      throw StateError(
        'Plan approval changed during preparation. Review it before restarting Build.',
      );
    }
  }

  static const _stoppedMessage =
      'Verification stopped by user. Existing files and completed results are retained.';
  static const _approvalMessage =
      'The current Plan approval could not be confirmed during verification. Check saved project data and review the current Plan before restarting Build.';

  Future<bool> _verify(
    GeneratedProject project,
    PlanApproval approval, {
    bool resume = false,
  }) async {
    _verifying = true;
    var observed = _result ?? project;
    GenerationWrite? checkpoint, failedAfter;
    try {
      final verified = await host.verify(project, (value) async {
        if (isDisposed) throw StateError('Generation screen closed.');
        observed = value;
        // Validation and runner failures report the operation before rethrowing.
        // Bind the eventual safe error message to this attempt's last write.
        if (value.failedOperation.isNotEmpty) failedAfter = checkpoint;
        _recheckPlan(approval);
        if (_stopRequested) throw StateError(_stoppedMessage);
        if (value.failedOperation.isNotEmpty) return;
        if (value.phase == SourceGenerationPhase.ready) {
          await _save(value, finalApproval: approval);
          return;
        }
        checkpoint = await _save(value);
        if (value.phase == SourceGenerationPhase.failed) return;
        // A durable write is an async boundary. Recheck before further work.
        if (_stopRequested) throw StateError(_stoppedMessage);
        _recheckPlan(approval);
      }, resume: resume);
      if (observed.failedOperation.isNotEmpty) {
        throw StateError('Verification operation failed.');
      }
      return !isDisposed &&
          !_stopRequested &&
          verified.phase == SourceGenerationPhase.ready;
    } catch (error) {
      await _failure(observed, error, failedAfter: failedAfter);
      return false;
    }
  }

  Future<String?> chooseDirectory(FolderPicker picker) async {
    if (_busy || !available || !picker.supported || isDisposed) return null;
    _busy = true;
    _error = null;
    update();
    try {
      if (isDisposed) return null;
      final selected = await picker.pick();
      return isDisposed ? null : selected;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Build destination could not be selected. Check folder access and the system folder picker. Retry selecting a destination; saved output is preserved.';
      }
      return null;
    } finally {
      _busy = false;
      update();
    }
  }

  String? _readyRefusal(PlanApproval approval) {
    if (_stopRequested) return _stoppedMessage;
    try {
      _recheckPlan(approval);
      return null;
    } catch (_) {
      return _approvalMessage;
    }
  }

  Future<GenerationWrite> _save(
    GeneratedProject value, {
    PlanApproval? finalApproval,
    GenerationWrite? failedAfter,
  }) async {
    if (isDisposed && failedAfter == null) {
      throw StateError('Generation screen closed.');
    }
    late final GenerationWrite write;
    try {
      write = failedAfter == null
          ? await store.save(project.id, value)
          : await store.saveReportedFailure(failedAfter, value);
      if (finalApproval != null) {
        // Resolve Stop or withdrawal during the durable write before
        // notifying listeners. Finish the correction even if the screen closed.
        final reason = _readyRefusal(finalApproval);
        if (reason != null) {
          final failed = await store.rejectReady(write, reason);
          if (!isDisposed) {
            _result = failed;
            _error = reason;
          }
          throw const _RejectedReady();
        }
        _verifying = false;
      }
    } on GenerationSaveUnconfirmed {
      if (!isDisposed) {
        _progressSaveUnconfirmed = true;
        _result = finalApproval == null
            ? value
            : value.copy(
                phase: SourceGenerationPhase.failed,
                error: GenerationSaveUnconfirmed.guidance,
              );
        _error = GenerationSaveUnconfirmed.guidance;
        update();
      }
      rethrow;
    }
    if (!isDisposed) {
      _result = value;
      update();
    }
    return write;
  }

  Future<void> _failure(
    GeneratedProject? active,
    Object error, {
    GenerationWrite? failedAfter,
  }) async {
    if ((isDisposed && failedAfter == null) || error is _RejectedReady) return;
    if (_progressSaveUnconfirmed) return;
    final guidance = error is GenerationDirectoryFailure
        ? error.guidance
        : _stopRequested
        ? _stoppedMessage
        : error is MissingFlutterLauncher
        ? 'The selected SDK is missing bin/flutter. Choose an installed Flutter SDK and retry. Existing files were preserved.'
        : error is VerificationPythonUnavailable
        ? 'Could not start the selected Python executable. Restore it at the saved path or choose an installed Python executable for a new build. Existing files were preserved.'
        : error is FlutterSdkCacheMissing
        ? '${FlutterSdkCacheMissing.guidance} Existing files were preserved.'
        : 'Generation stopped; existing files were preserved. Check project data, current Plan approval, folder access and toolchain availability. Reopen Build after correcting saved data; retry with a current approved structured starter Plan.';
    if (!isDisposed) _error = guidance;
    if (active == null) return;
    try {
      await _save(
        active.copy(phase: SourceGenerationPhase.failed, error: guidance),
        failedAfter: failedAfter,
      );
    } catch (_) {
      if (isDisposed) return;
      if (_progressSaveUnconfirmed) {
        _error = GenerationSaveUnconfirmed.guidance;
      } else {
        _error =
            '$_error The failed outcome could not be saved; previous durable history remains intact.';
      }
    }
  }

  Future<bool> generate({
    required String parent,
    required String name,
    required String sdk,
    required String python,
    required bool approved,
  }) async {
    if (!approved || _busy || !available || isDisposed) return false;
    _busy = true;
    _error = null;
    update();
    GeneratedProject? active;
    _stopRequested = false;
    try {
      if (isDisposed) return false;
      final approval = _requirePlan();
      final plan = BuildPlan.parse(
        approval.content,
        board: RequirementsStore(store.records).load(project.id),
      );
      await host.stopPreview();
      _recheckPlan(approval);
      if (isDisposed) return false;
      _preview = null;
      active = (await host.generate(
        project: project,
        definition: definition,
        parent: parent,
        name: name,
        sdk: sdk,
        python: python,
        authorizeWrite: () {
          if (isDisposed) throw StateError('Generation screen closed.');
          _recheckPlan(approval);
        },
      )).copy(approval: approval, tasks: plan.tasks);
      if (isDisposed) return false;
      await _save(active);
      if (isDisposed) return false;
      _recheckPlan(approval);
      return await _verify(active, approval);
    } catch (error) {
      await _failure(active, error);
      return false;
    } finally {
      _verifying = false;
      _busy = false;
      update();
    }
  }

  Future<bool> verifyAgain({
    required bool approved,
    String? sdk,
    String? python,
    bool resume = false,
  }) async {
    final current = _result?.copy(
      sdk: sdk == null || sdk.trim().isEmpty ? null : sdk.trim(),
      python: python == null || python.trim().isEmpty ? null : python.trim(),
    );
    if (!approved || _busy || !available || current == null || isDisposed) {
      return false;
    }
    _busy = true;
    _error = null;
    update();
    _stopRequested = false;
    try {
      if (isDisposed) return false;
      if (current.confined) {
        throw StateError(
          'Model-written working output is preserved. Reopen source review '
          'and prepare a separate candidate for further verification.',
        );
      }
      if (resume &&
          (current.resumeRefusal != null ||
              current.sdk != _result?.sdk ||
              current.python != _result?.python)) {
        throw StateError(
          'Resume refused. ${current.resumeRefusal ?? 'Use the saved toolchain unchanged.'}',
        );
      }
      final approval = _requirePlan();
      final plan = BuildPlan.parse(
        approval.content,
        board: RequirementsStore(store.records).load(project.id),
      );
      if (!plan.matchesTasks(current.tasks) ||
          current.approval == null ||
          !current.approval!.matches(approval) ||
          _input?.compare(current) != GeneratedSnapshotStatus.current) {
        throw StateError(
          'This saved build does not match the current approved plan and inputs. Generate a new folder after reviewing the current Plan. Legacy builds remain available for preview.',
        );
      }
      await host.stopPreview();
      _recheckPlan(approval);
      if (isDisposed) return false;
      _preview = null;
      return await _verify(current, approval, resume: resume);
    } catch (_) {
      if (!isDisposed) {
        _error = 'Build did not start; existing output is preserved. Check saved project data, the current prototype and approved structured starter Plan. For changed inputs, Generate a new folder. Resume requires unchanged saved toolchains and a safe checkpoint; model-written output requires a separate source review candidate. Reopen Build after resolving the problem.';
      }
      return false;
    } finally {
      _verifying = false;
      _busy = false;
      update();
    }
  }

  bool _previewStarting = false;
  bool _previewStopping = false;
  bool _previewStopUnconfirmed = false;
  bool get previewStopUnconfirmed => _previewStopUnconfirmed;
  int _previewIntent = 0;
  Future<void>? _previewStop;
  bool get previewStarting => _previewStarting;
  bool get previewStopping => _previewStopping;
  bool get canStopPreview =>
      !isDisposed &&
      available &&
      !_previewStopping &&
      (_previewStarting ||
          (!_busy && (_preview != null || _previewStopUnconfirmed)));

  Future<void> startPreview() async {
    final current = _result;
    if (_busy || !available || current == null || isDisposed) return;
    if (_previewStopUnconfirmed) return;
    final intent = ++_previewIntent;
    var closingLatePreview = false;
    _previewStarting = true;
    _busy = true;
    _error = null;
    update();
    try {
      if (isDisposed || intent != _previewIntent) return;
      final uri = await host.startPreview(current);
      if (isDisposed || intent != _previewIntent) {
        // Also close legacy hosts that bind after an earlier Stop completed.
        closingLatePreview = true;
        await host.stopPreview();
        return;
      }
      _preview = uri;
    } catch (_) {
      if (!isDisposed) {
        if (intent == _previewIntent) {
          _error = 'Compiled preview could not start. Check the saved build artifacts and local preview host. Retry starting preview; saved output is preserved.';
        } else if (closingLatePreview) {
          _previewStopUnconfirmed = true;
          _error ??= 'Compiled preview stop was not confirmed. Retry stopping preview; the local server may still be running. Saved output is preserved.';
        }
      }
    } finally {
      _previewStarting = false;
      _busy = _previewStopping;
      update();
    }
  }

  Future<void> openPreview() async {
    final uri = _preview;
    if (uri == null || _busy || isDisposed) return;
    final intent = _previewIntent;
    _busy = true;
    _error = null;
    update();
    try {
      if (isDisposed || intent != _previewIntent || uri != _preview) return;
      await host.openPreview(uri);
    } catch (error) {
      if (!isDisposed) {
        _error = error is GenerationPreviewLaunchFailure ? error.guidance : 'The browser could not open compiled preview. Check the default browser and local preview host. Retry opening preview; saved output is preserved.';
      }
    } finally {
      _busy = false;
      update();
    }
  }

  Future<void> stopPreview() {
    final stopping = _previewStop;
    if (stopping != null) return stopping;
    if (!canStopPreview) return Future<void>.value();
    ++_previewIntent;
    _previewStopping = true;
    _busy = true;
    _error = null;
    final completed = Completer<void>();
    _previewStop = completed.future;
    update();
    unawaited(_stopPreview(completed));
    return completed.future;
  }

  Future<void> _stopPreview(Completer<void> completed) async {
    try {
      await host.stopPreview();
      if (!isDisposed) {
        _preview = null;
        _previewStopUnconfirmed = false;
      }
    } catch (_) {
      if (!isDisposed) {
        _previewStopUnconfirmed = true;
        _error = 'Compiled preview stop was not confirmed. Retry stopping preview; the local server may still be running. Saved output is preserved.';
      }
    } finally {
      _previewStopping = false;
      _busy = _previewStarting;
      _previewStop = null;
      update();
      completed.complete();
    }
  }

  bool _retired = false;
  int _notificationDepth = 0;
  bool _notifierDisposed = false;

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
    if (_retired && _notificationDepth == 0 && !_notifierDisposed) {
      _notifierDisposed = true;
      super.dispose();
    }
  }

  // Superclass teardown runs in _disposeNotifier after active notifications unwind.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    try {
      final owned = Set<GenerationHost>.identity()
        ..add(host)
        ..addAll(_uncertainRollbackHosts);
      _uncertainRollbackHosts.clear();
      for (final ownedHost in owned) {
        unawaited(
          Future<void>.sync(ownedHost.dispose).catchError((Object _) {}),
        );
      }
    } finally {
      _disposeNotifier();
    }
  }
}
