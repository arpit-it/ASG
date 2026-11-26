// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/html_reviewed_operation_plan_controller.dart';
import '../models/html/html_reviewed_operation_plan.dart';

class HtmlReviewedOperationPlanScreen extends StatefulWidget {
  const HtmlReviewedOperationPlanScreen({super.key, required this.controller});
  final HtmlReviewedOperationPlanController controller;
  @override
  State<HtmlReviewedOperationPlanScreen> createState() => _PlanState();
}

class _PlanState extends State<HtmlReviewedOperationPlanScreen> {
  final text = TextEditingController(text: HtmlReviewedOperationPlan.contract);
  @override
  void initState() {
    super.initState();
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

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final plan = c.plan;
    final model = c.saved.proposal.responseModel;
    return Scaffold(
      appBar: AppBar(title: const Text('Review HTML operation plan')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Read-only planning review. No source files are read, no model is requested, and nothing is saved, approved or run. A valid graph is not execution permission or successful verification.',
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
              minLines: 5,
              maxLines: 12,
              maxLength: 65536,
              decoration: const InputDecoration(
                labelText: 'Reviewed operation graph',
              ),
              onChanged: (_) => c.invalidate(),
            ),
            FilledButton(
              onPressed: () => c.review(text.text),
              child: const Text('Review graph'),
            ),
            OutlinedButton(
              onPressed: c.recheck,
              child: const Text('Recheck review context'),
            ),
            if (plan != null) ...[
              Text('Review bound to board revision ${c.boardRevision}'),
              SelectableText(plan.preview),
              const Text(
                'No approval or execution is available from this review.',
              ),
            ],
            if (c.error != null) SelectableText(c.error!),
          ],
        ),
      ),
    );
  }
}
