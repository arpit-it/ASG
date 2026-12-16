// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/advisory_plan_draft_controller.dart';

class AdvisoryPlanDraftScreen extends StatefulWidget {
  const AdvisoryPlanDraftScreen({super.key, required this.controller});
  final AdvisoryPlanDraftController controller;
  @override
  State<AdvisoryPlanDraftScreen> createState() =>
      _AdvisoryPlanDraftScreenState();
}

class _AdvisoryPlanDraftScreenState extends State<AdvisoryPlanDraftScreen> {
  AdvisoryPlanDraftController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    unawaited(c.prepare());
  }

  @override
  void didUpdateWidget(AdvisoryPlanDraftScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      unawaited(c.prepare());
    }
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (_, _) => Scaffold(
      appBar: AppBar(title: const Text('Review advisory plan draft')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Review this historical advice against the separately selected latest saved original source. Saving replaces the local plan with an unapproved draft. No source writes, model request, checks or execution are authorized.',
          ),
          if (c.selection case final selected?) ...[
            SelectableText('Folder: ${selected.inspection.root}'),
            SelectableText('Original commit: ${selected.source.commit}'),
            for (final file in selected.source.capturedFiles)
              SelectableText('Original ${file.path} · SHA-256: ${file.digest}'),
            SelectableText('Original tree: ${selected.source.tree}'),
            SelectableText('Answer SHA-256: ${selected.answerDigest}'),
            if (selected.previous != null)
              const Text(
                'This replaces the existing local plan and withdraws its approval.',
              ),
            SelectableText(selected.text),
            FilledButton(
              onPressed: c.busy ? null : () => unawaited(c.save(consent: true)),
              child: const Text('Save unapproved draft'),
            ),
            TextButton(
              onPressed: c.busy
                  ? null
                  : () {
                      unawaited(c.save(consent: false));
                      Navigator.pop(context);
                    },
              child: const Text('Cancel'),
            ),
          ],
          if (c.busy)
            TextButton(
              onPressed: c.withdraw,
              child: const Text('Withdraw draft confirmation'),
            ),
          if (c.error case final error?) SelectableText(error),
          if (c.saved != null)
            const Text(
              'Draft saved without approval. Review it in source planning before approving.',
            ),
        ],
      ),
    ),
  );
}
