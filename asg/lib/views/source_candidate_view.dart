// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../controllers/source_candidate_controller.dart';
import '../models/source_generation.dart';

class SourceCandidateView extends StatefulWidget {
  const SourceCandidateView({
    super.key,
    required this.controller,
    this.actionsEnabled = true,
    this.onStop,
  });
  final bool actionsEnabled;
  final VoidCallback? onStop;
  final SourceCandidateController controller;
  @override
  State<SourceCandidateView> createState() => _SourceCandidateViewState();
}

class _SourceCandidateViewState extends State<SourceCandidateView> {
  String _stepStatus(GenerationStep step) {
    if (step.cancelled) return 'cancelled';
    if (step.timedOut) return 'timed out';
    return step.succeeded ? 'passed' : 'failed';
  }

  bool consent = false;
  @override
  void didUpdateWidget(covariant SourceCandidateView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      consent = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final result = controller.result;
    final interrupted = controller.interruptedRun;
    final ready = result.phase == SourceGenerationPhase.ready;
    final status =
        controller.checkStatus == 'failed' &&
            result.steps.isNotEmpty &&
            !result.steps.last.succeeded
        ? _stepStatus(result.steps.last)
        : controller.checkStatus;
    final error = controller.error;
    final diagnosis = controller.failureDiagnosis;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text('Candidate checks: $status'),
        Text(result.sourceRequestDescription),
        if (controller.busy) const LinearProgressIndicator(),
        const Text(
          'Verify runs offline resolve, analysis, tests and web build in a macOS '
          'sandbox. Each command has a 3-minute deadline and 64 KiB output limit. '
          'Only this candidate and temporary files may be written; SDK and cached '
          'packages are read-only. Only loopback networking is permitted. '
          'The working source and preview stay active until explicit promotion.',
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('I approve confined candidate verification'),
          value: consent,
          onChanged:
              !widget.actionsEnabled ||
                  controller.busy ||
                  controller.promoted ||
                  controller.promotionUnconfirmed
              ? null
              : (value) => setState(() => consent = value ?? false),
        ),
        if (interrupted case final run?)
          TextButton(
            onPressed:
                controller.busy ||
                    controller.promotionUnconfirmed ||
                    !widget.actionsEnabled
                ? null
                : () async {
                    final recovery = controller.recoveryStatusFor(run);
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        scrollable: true,
                        title: const Text('Resolve interrupted verification'),
                        content: Text(
                          'Check that the previous ${run.snapshot.pendingOperation} '
                          'process has stopped and inspect any candidate changes.\n\n'
                          '${recovery?.explanation ?? 'Saved completion evidence is unavailable. The outcome remains unknown.'}\n\n'
                          'Confirm only after checking that a fresh verification can safely run again.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('Keep interrupted'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text(
                              'I checked the process and changes',
                            ),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true && mounted) {
                      setState(() => consent = false);
                      await controller.acknowledgeStopped(run);
                    }
                  },
            child: const Text('Resolve interrupted verification'),
          ),
        if (!controller.verificationSupported)
          const Text(SourceCandidateController.verificationUnavailable),
        FilledButton(
          onPressed:
              !widget.actionsEnabled ||
                  !controller.verificationSupported ||
                  interrupted != null ||
                  controller.busy ||
                  controller.promoted ||
                  controller.promotionUnconfirmed ||
                  !consent
              ? null
              : () => controller.verify(approved: consent),
          child: const Text('Verify candidate in sandbox'),
        ),
        if (controller.busy && !controller.promoting)
          TextButton(
            onPressed: widget.onStop ?? controller.cancel,
            child: const Text('Stop candidate verification'),
          ),
        for (final step in result.steps)
          ExpansionTile(
            title: Text('${step.operation}: ${_stepStatus(step)}'),
            children: [SelectableText(step.output)],
          ),
        if (result.error.isNotEmpty) SelectableText(result.error),
        if (!ready && error != null) SelectableText(error),
        if (diagnosis != null) ...[
          Text(
            'Candidate failure diagnosis',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          SelectableText(diagnosis.message),
          const Text(
            'Source repairs require separate consent in source review. '
            'This diagnosis starts no model request or command and changes no files.',
          ),
        ],
        if (controller.stopRequestSaving) const Text('Saving Stop request…'),
        if (controller.stopRequestSaveError case final error?)
          SelectableText(error),
        if (controller.stopRequestHistoryError case final error?)
          SelectableText(error),
        if (controller.acknowledgementHistoryError != null)
          SelectableText(controller.acknowledgementHistoryError!),
        if (controller.launchHistoryError != null)
          SelectableText(controller.launchHistoryError!),
        if (controller.receiptHistoryError != null)
          SelectableText(controller.receiptHistoryError!),
        if (controller.historyError != null)
          SelectableText(controller.historyError!),
        if (controller.history.isNotEmpty)
          ExpansionTile(
            title: const Text('Saved candidate check runs'),
            subtitle: const Text(
              'Candidate check history, including consented repair reruns. '
              'Unfinished runs may be interrupted. No saved run authorizes replay.',
            ),
            children: [
              for (final run in controller.history.reversed)
                ExpansionTile(
                  title: Text('Run ${run.number}: ${run.status}'),
                  subtitle: Text(
                    '${run.startedAt.toLocal()}\n${run.snapshot.directory}',
                  ),
                  children: [
                    if (run.dispatchId != null) ...[
                      SelectableText('Saved dispatch: ${run.dispatchId}'),
                      if (controller.savedExecutionFor(run) case final saved?)
                        SelectableText(
                          'Saved execution: ${saved.phase.name}\n'
                          'Task: ${saved.taskId} · revision ${saved.revision}',
                        )
                      else
                        const Text('Saved execution evidence is unavailable.'),
                      const Text(
                        'Viewing this record starts no command. '
                        'An unknown exit remains unknown.',
                      ),
                    ],
                    if (controller.acknowledgementFor(run)
                        case final acknowledgement?)
                      SelectableText(
                        'Operator recovery acknowledgement saved at ${acknowledgement.acknowledgedAt.toLocal()}. This action does not confirm command exit or cleanup.',
                      ),
                    if (controller.recoveryStatusFor(run) case final recovery?)
                      SelectableText('Recovery: ${recovery.explanation}'),
                    if (controller.stopRequestFor(run) != null)
                      const Text(
                        'Saved Stop request. This does not confirm command exit or cleanup.',
                      ),
                    if (controller.launchEvidenceSupported) ...[
                      Text(controller.launchEvidenceSummaryFor(run)),
                      for (final observation
                          in controller.launchObservationsFor(run))
                        Text(
                          'Historical process-creation report for ${observation.operation.name}. '
                          'Tool execution, current activity and cleanup are not confirmed by this report.',
                        ),
                    ],
                    for (final receipt in controller.receiptsFor(run))
                      ExpansionTile(
                        title: Text(
                          'Retained ${receipt.operation.name} result: exit ${receipt.result.exitCode}'
                          '${receipt.result.cancelled ? ' (cancelled)' : ''}'
                          '${receipt.result.timedOut ? ' (timeout)' : ''}'
                          '${receipt.result.outputLimitExceeded ? ' (output limit)' : ''}'
                          '${receipt.result.outputIncomplete ? ' (incomplete output)' : ''}',
                        ),
                        subtitle: const Text(
                          'Cleanup remains unknown in this retained record.',
                        ),
                        children: [SelectableText(receipt.result.output)],
                      ),
                    if (run.snapshot.pendingOperation.isNotEmpty)
                      Text(
                        '${run.snapshot.pendingOperation}: exit not saved in check history',
                      ),
                    for (final step in run.snapshot.steps)
                      ExpansionTile(
                        title: Text(
                          '${step.operation}: exit ${step.exitCode}'
                          '${step.cancelled ? ' (cancelled)' : ''}'
                          '${step.timedOut ? ' (timeout)' : ''}'
                          '${step.outputLimitExceeded ? ' (output limit)' : ''}'
                          '${step.outputIncomplete ? ' (incomplete output)' : ''}',
                        ),
                        children: [SelectableText(step.output)],
                      ),
                    if (run.snapshot.error.isNotEmpty)
                      SelectableText(run.snapshot.error),
                    if (run.snapshot.steps.isEmpty)
                      const Text(
                        'No command exit result was saved in the check history.',
                      ),
                  ],
                ),
            ],
          ),
        const Text(
          'Promotion validates a new preview, then atomically switches the saved '
          'working build. The previous folder is retained. Once the commit starts, '
          'promotion cannot be cancelled.',
        ),
        if (ready && error != null)
          Semantics(liveRegion: true, child: SelectableText(error)),
        FilledButton(
          onPressed: widget.actionsEnabled && controller.canPromote
              ? () => controller.promote(approved: true)
              : null,
          child: const Text('Promote verified candidate and refresh preview'),
        ),
        if (controller.promoted) ...[
          const Text(
            'Candidate promoted. Return to Build to open the refreshed preview.',
          ),
          SelectableText(controller.preview.toString()),
        ],
      ],
    );
  }
}
