// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'candidate_repair_lineage_view.dart';

import 'package:flutter/material.dart';

import '../models/agent_session_run_status.dart';

import '../controllers/agent_session_controller.dart';
import 'agent_task_history_view.dart';
import 'candidate_request_lineage_view.dart';
import 'saved_candidate_recovery_screen.dart';
import 'published_task_evidence_screen.dart';

class AgentSessionScreen extends StatefulWidget {
  const AgentSessionScreen({
    super.key,
    required this.controller,
    required this.projectName,
  });
  final AgentSessionController controller;
  final String projectName;
  @override
  State<AgentSessionScreen> createState() => _AgentSessionScreenState();
}

class _AgentSessionScreenState extends State<AgentSessionScreen> {
  final _sessionId = TextEditingController();
  final _sessionFilter = TextEditingController();
  bool _consent = false;
  bool _attentionOnly = false;
  AgentSessionController get controller => widget.controller;
  @override
  void initState() {
    super.initState();
    controller.load();
  }

  @override
  void didUpdateWidget(covariant AgentSessionScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, controller)) return;
    oldWidget.controller.dispose();
    _sessionId.clear();
    _sessionFilter.clear();
    _consent = false;
    _attentionOnly = false;
    controller.load();
  }

  @override
  void dispose() {
    _sessionId.dispose();
    _sessionFilter.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final selected = controller.selected;
      final query = _sessionFilter.text.trim().toLowerCase();
      final visibleSessions = controller.sessions
          .where(
            (session) =>
                session.sessionId.toLowerCase().contains(query) ||
                session.tasks.items.any(
                  (task) =>
                      task.id.toLowerCase().contains(query) ||
                      task.requirementId.toLowerCase().contains(query),
                ),
          )
          .toList();
      return PopScope(
        canPop: !controller.busy,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Saved work sessions'),
            actions: [
              IconButton(
                tooltip: 'Reload sessions',
                onPressed: controller.busy
                    ? null
                    : () {
                        setState(() => _consent = false);
                        controller.load();
                      },
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                widget.projectName,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const Text(
                'Save an approved task selection and review its recorded history. This screen does not start or resume commands.',
              ),
              if (controller.busy)
                const LinearProgressIndicator(semanticsLabel: 'Saving session'),
              if (controller.error case final error?)
                Semantics(liveRegion: true, child: Text(error)),
              if (controller.historyError case final error?)
                Semantics(liveRegion: true, child: Text(error)),
              if (controller.approvalError case final error?) Text(error),
              if (controller.sessionLimitReached)
                const Text(
                  'This project has reached the saved-session limit of 128. Existing sessions remain available.',
                ),
              if (controller.tasks.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  'Approved tasks',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Text(
                  'Prerequisites are selected together. Removing a prerequisite also removes its dependent tasks.',
                ),
                for (final task in controller.tasks)
                  CheckboxListTile(
                    title: Text('${task.title} (${task.id})'),
                    value: controller.selectedTaskIds.contains(task.id),
                    onChanged: controller.busy
                        ? null
                        : (value) {
                            setState(() => _consent = false);
                            controller.toggleTask(task.id, value == true);
                          },
                  ),
                CheckboxListTile(
                  title: const Text(
                    'Save this selection for the approved Plan',
                  ),
                  value: _consent,
                  onChanged: controller.busy
                      ? null
                      : (value) => setState(() => _consent = value == true),
                ),
                FilledButton(
                  onPressed: controller.canCreate && _consent
                      ? () async {
                          if (await controller.create(approved: _consent) &&
                              mounted) {
                            setState(() => _consent = false);
                          }
                        }
                      : null,
                  child: const Text('Create saved session'),
                ),
              ],
              const SizedBox(height: 24),
              Text(
                'Session history',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (controller.sessions.isEmpty &&
                  controller.historyError == null)
                const Text('No saved sessions in this list yet.'),
              if (controller.sessions.isNotEmpty) ...[
                TextField(
                  controller: _sessionFilter,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Find saved sessions',
                    helperText: 'Search session, saved task or requirement IDs. Filters this list only.',
                    helperMaxLines: 3,
                    suffixIcon: _sessionFilter.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear session search',
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(_sessionFilter.clear),
                          ),
                  ),
                ),
                Text(
                  'Saved sessions: ${visibleSessions.length} of ${controller.sessions.length} shown',
                ),
                if (visibleSessions.isEmpty)
                  const Text(
                    'No saved sessions match this search. Clear it to show all sessions.',
                  ),
              ],
              for (final session in visibleSessions)
                OutlinedButton(
                  onPressed: controller.busy
                      ? null
                      : () => controller.open(session.sessionId),
                  child: Text(
                    'Open ${session.sessionId}${session.cancellationRequested ? ' — cancellation requested' : ''}',
                  ),
                ),
              for (final id in controller.unavailableIds)
                Text(
                  'Session $id is unavailable. Its saved data has not been replaced.',
                ),
              const SizedBox(height: 16),
              TextField(
                controller: _sessionId,
                enabled: !controller.busy,
                decoration: const InputDecoration(
                  labelText: 'Session ID',
                  helperText: 'Open older sessions that are not in the list.',
                  helperMaxLines: 3,
                ),
              ),
              OutlinedButton(
                onPressed: controller.busy
                    ? null
                    : () => controller.open(_sessionId.text),
                child: const Text('Open by ID'),
              ),
              if (selected != null) ...[
                const Divider(height: 32),
                Text(
                  'Selected session',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                SelectableText('ID: ${selected.sessionId}'),
                Text(
                  selected.cancellationRequested
                      ? 'Cancellation requested'
                      : 'Saved for review',
                ),
                Text(
                  '${selected.tasks.items.length} selected tasks; ${selected.dispatches.length} recorded run references.',
                ),
                const Text(
                  'Saved references do not prove task completion or command exit. Reopening starts no work.',
                ),
                for (final task in selected.tasks.items)
                  Text('${task.id} (${task.requirementId})'),
                if (selected.dispatches.isEmpty)
                  const Text('No recorded runs for this session.'),
                if (controller.recoverySummary case final summary?)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'Saved recovery summary: ${summary.unresolved} unresolved runs; '
                      '${summary.unavailable} runs with unavailable evidence. '
                      '${selected.cancellationRequested ? 'Cancellation is requested; this does not prove processes stopped. ' : ''}'
                      'Review saved run evidence before any fresh attempt.',
                      key: const ValueKey('session-recovery-summary'),
                    ),
                  ),
                if (selected.dispatches.isNotEmpty) ...[
                  SwitchListTile(
                    title: const Text('Show only runs needing attention'),
                    subtitle: const Text(
                      'Unresolved runs and unavailable evidence. This does not start or resume work.',
                    ),
                    value: _attentionOnly,
                    onChanged: (value) =>
                        setState(() => _attentionOnly = value),
                  ),
                  Text(
                    'Showing ${_attentionOnly ? controller.runsNeedingAttention.length : controller.runStatuses.length} of ${controller.runStatuses.length} saved runs.',
                  ),
                  if (_attentionOnly && controller.runsNeedingAttention.isEmpty)
                    const Text(
                      'No saved runs need attention. This does not verify task completion or process cleanup.',
                    ),
                ],
                for (final status
                    in _attentionOnly
                        ? controller.runsNeedingAttention
                        : controller.runStatuses)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Run ${status.reference.runNumber} — ${status.reference.boardTaskId}',
                        ),
                        subtitle: status.available
                            ? Text(
                                'Recorded candidate: ${status.sourcePhase!.name}; checkpoint: ${status.executionPhase!.name}. '
                                '${status.pendingOperation?.isNotEmpty == true
                                    ? 'Unresolved operation: ${status.pendingOperation}. Its outcome is unknown.'
                                    : status.lifecycleUnresolved
                                    ? 'No pending operation is recorded, but this run remains unresolved. This does not prove that processes stopped.'
                                    : 'No pending operation is recorded. The saved run is finished; this does not prove task completion or process cleanup.'}',
                              )
                            : const Text(
                                'Run evidence is unavailable or does not match this session. Saved data is retained.',
                              ),
                      ),
                      if (status.publication case final publication?)
                        Text(
                          'Published candidate for ${publication.reference.boardTaskId}. '
                          'Publication is recorded separately from task completion and acceptance criteria.',
                        ),
                      if (status.decision case final decision?)
                        Text(
                          'Recorded authored-check decision for ${status.reference.boardTaskId} at run ${status.reference.runNumber}. '
                          'Mode: completedAgainstAuthoredChecks; confirmed ${decision.confirmedAt.toIso8601String()}. '
                          'Historical authored checks only; this does not establish current applicability or general task completion.',
                        ),
                      if (status.decisionState ==
                          AgentSessionDecisionState.absent)
                        const Text(
                          'No authored-check decision is recorded for this run.',
                        ),
                      if (status.decisionState ==
                          AgentSessionDecisionState.unavailable)
                        const Text(
                          'Authored-check decision evidence is unavailable. Saved data is retained.',
                        ),
                      if (status.publication != null)
                        OutlinedButton(
                          key: ValueKey(
                            'review-published-task-${status.reference.runNumber}',
                          ),
                          onPressed:
                              controller.canReviewPublishedTask(
                                status.reference.runNumber,
                              )
                              ? () async {
                                  final reviewedSessionId = selected.sessionId;
                                  final reviewOwner = controller;
                                  final review = reviewOwner
                                      .createPublishedTaskEvidence(
                                        status.reference.runNumber,
                                      );
                                  if (review != null) {
                                    await Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) =>
                                            PublishedTaskEvidenceScreen(
                                              controller: review,
                                            ),
                                      ),
                                    );
                                    if (!mounted ||
                                        !identical(
                                          widget.controller,
                                          reviewOwner,
                                        )) {
                                      return;
                                    }
                                    reviewOwner.refreshSelectedHistory(
                                      reviewedSessionId,
                                    );
                                  }
                                }
                              : null,
                          child: const Text('Review published task evidence'),
                        ),
                      if (status.publicationUnavailable)
                        const Text(
                          'Publication evidence is unavailable. Saved run observations remain visible.',
                        ),
                      if (status.available) ...[
                        CandidateRequestLineageView(
                          review: status.initialLineage,
                        ),
                        CandidateRepairLineageView(
                          review: status.repairLineage,
                        ),
                        AgentTaskHistoryView(history: status.taskHistory),
                      ],
                      OutlinedButton(
                        key: ValueKey(
                          'open-saved-candidate-${status.reference.runNumber}',
                        ),
                        onPressed:
                            controller.canOpenCandidate(
                              status.reference.runNumber,
                            )
                            ? () {
                                final recovery = controller
                                    .createCandidateRecovery(
                                      status.reference.runNumber,
                                    );
                                if (recovery != null) {
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) =>
                                          SavedCandidateRecoveryScreen(
                                            controller: recovery,
                                          ),
                                    ),
                                  );
                                }
                              }
                            : null,
                        child: const Text('Open saved candidate'),
                      ),
                    ],
                  ),
                if (selected.dispatches.isNotEmpty)
                  const Text(
                    'These are saved observations, not live process status or proof that a selected task completed.',
                  ),
                if (controller.canRemember)
                  OutlinedButton(
                    onPressed: controller.rememberSelected,
                    child: const Text('Add session to list'),
                  ),
                FilledButton(
                  onPressed: controller.busy || selected.cancellationRequested
                      ? null
                      : () {
                          final value = controller.selectForSourceReview();
                          if (value != null) Navigator.of(context).pop(value);
                        },
                  child: const Text('Use session for source review'),
                ),
                const Text(
                  'Requesting cancellation records your intent. It does not confirm that any running process has stopped.',
                ),
                FilledButton.tonal(
                  onPressed: controller.busy || selected.cancellationRequested
                      ? null
                      : controller.requestCancellation,
                  child: const Text('Request session cancellation'),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
