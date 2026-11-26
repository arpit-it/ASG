// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/html_reviewed_operation_plan_controller.dart';
import '../controllers/html_reviewed_preview_controller.dart';
import 'html_reviewed_preview_screen.dart';

class HtmlReviewedOperationPlanScreen extends StatefulWidget {
  const HtmlReviewedOperationPlanScreen({super.key, required this.controller});
  final HtmlReviewedOperationPlanController controller;
  @override
  State<HtmlReviewedOperationPlanScreen> createState() => _PlanState();
}

class _PlanState extends State<HtmlReviewedOperationPlanScreen> {
  late final TextEditingController text;
  @override
  void initState() {
    super.initState();
    text = TextEditingController(text: widget.controller.initialContent);
    widget.controller.addListener(refresh);
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(refresh);
    widget.controller.dispose();
    text.dispose();
    super.dispose();
  }

  Future<void> openApprovedPreview() async {
    final c = widget.controller;
    final session = c.prepareApprovedPreview();
    if (session == null) return;
    final preview = HtmlReviewedPreviewController(
      proposal: c.saved.proposal,
      directory: c.saved.directory,
      authorizeSource: session.authorize,
      preview: session.preview,
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => HtmlReviewedPreviewScreen(controller: preview),
      ),
    );
    if (mounted) c.recheck();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final plan = c.plan;
    final decision = c.decision;
    final model = c.saved.proposal.responseModel;
    final observation = c.observationStatus;
    final attempt = c.attemptStatus;
    final retained = c.retainedPreviewStatus;
    return Scaffold(
      appBar: AppBar(title: const Text('Review HTML operation plan')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              c.consentEnabled
                  ? 'Opening and reviewing read metadata only. Approve or revoke saves a decision for the exact graph, source and requirements. Only a separate preview confirmation can check files and start a script-disabled preview. Approval is not fresh file verification.'
                  : 'Read-only planning review. No source files are read, no model is requested, and nothing is saved, approved or run. A valid graph is not execution permission or successful verification.',
            ),
            Text(c.projectName),
            SelectableText(c.saved.directory),
            Text(
              model == null
                  ? 'Source model: unknown. No new inference.'
                  : 'Reported source model: $model. Historical origin only; no new inference.',
            ),
            if (c.saved.locallyEdited)
              const Text('Locally edited saved source.'),
            const Text(
              'Editable local example: fresh identity check followed by a script-disabled passive preview. Project tests, scripts, dependency installs and source promotion are unavailable. Board task status is manual progress, not evidence.',
            ),
            TextField(
              controller: text,
              enabled: !c.busy,
              minLines: 5,
              maxLines: 12,
              maxLength: 65536,
              decoration: const InputDecoration(
                labelText: 'Reviewed operation graph',
              ),
              onChanged: (_) => c.invalidate(),
            ),
            FilledButton(
              onPressed: c.busy ? null : () => c.review(text.text),
              child: const Text('Review graph'),
            ),
            OutlinedButton(
              onPressed: c.busy ? null : c.recheck,
              child: const Text('Recheck review context'),
            ),
            if (plan != null) ...[
              Text('Review bound to board revision ${c.boardRevision}'),
              SelectableText(plan.preview),
              if (!c.consentEnabled)
                const Text(
                  'No approval or execution is available from this review.',
                )
              else ...[
                const Text(
                  'Approval requires every operation to map to a current board task when tasks exist. Manual Done does not bypass prerequisites. Scripts, project tests and source promotion remain unavailable.',
                ),
                FilledButton(
                  onPressed: c.busy
                      ? null
                      : () => c.saveDecision(approved: true),
                  child: const Text('Approve this passive plan'),
                ),
                OutlinedButton(
                  onPressed: c.busy || decision?.approved != true
                      ? null
                      : () => c.saveDecision(approved: false),
                  child: const Text('Revoke saved plan approval'),
                ),
                OutlinedButton(
                  onPressed: c.busy || decision?.approved != true
                      ? null
                      : openApprovedPreview,
                  child: const Text('Review approved passive preview'),
                ),
              ],
            ],
            if (retained != null) ...[
              SelectableText(retained),
              OutlinedButton(
                onPressed: c.cleaningPreview ? null : c.cleanupRetainedPreview,
                child: Text(
                  c.retainedPreviewCleanupFailed
                      ? 'Retry retained preview cleanup'
                      : 'Stop retained approved preview',
                ),
              ),
            ],
            if (c.cleaningPreview) ...[
              const LinearProgressIndicator(),
              const Text('Waiting for retained preview cleanup to settle…'),
            ],
            if (c.previewCleanupNotice != null)
              SelectableText(c.previewCleanupNotice!),
            if (attempt != null) SelectableText(attempt),
            if (observation != null) SelectableText(observation),
            if (c.decisionStatus != null) SelectableText(c.decisionStatus!),
            if (c.busy) ...[
              const LinearProgressIndicator(),
              const Text('Waiting for the decision write to settle…'),
              OutlinedButton(
                onPressed: c.stopDecision,
                child: const Text('Stop decision save'),
              ),
            ],
            if (c.notice != null) SelectableText(c.notice!),
            if (c.error != null) SelectableText(c.error!),
          ],
        ),
      ),
    );
  }
}
