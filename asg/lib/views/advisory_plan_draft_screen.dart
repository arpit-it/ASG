// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/advisory_plan_draft_controller.dart';
import 'saved_diagnostic_source.dart';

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

  // A failed write retains the selection, but consumes the previous consent.
  Object _decisionToken = Object();

  VoidCallback? _decision(
    AdvisoryPlanDraftController owner, {
    required bool consent,
  }) {
    final token = _decisionToken;
    final selected = owner.selection;
    if (selected == null || owner.busy) return null;
    bool current() =>
        mounted &&
        identical(owner, c) &&
        !owner.isDisposed &&
        ModalRoute.of(context)?.isCurrent == true;
    return () {
      if (!identical(token, _decisionToken) ||
          !current() ||
          owner.busy ||
          !identical(selected, owner.selection)) {
        return;
      }
      _decisionToken = Object();
      unawaited(owner.save(consent: consent));
      if (!consent && current() && owner.selection == null) {
        Navigator.pop(context);
      }
    };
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
            if (c.diagnostic case final diagnostic?) ...[
              const Text('Historical diagnostic used for this answer'),
              SavedDiagnosticSource(saved: diagnostic.saved),
              Text(
                'Observed result: ${diagnostic.saved.observation.status.name}',
              ),
              DiagnosticScopeNotice(observation: diagnostic.saved.observation),
              SelectableText(
                'Saved observation SHA-256: ${diagnostic.observationDigest}',
              ),
            ],
            SelectableText('Answer SHA-256: ${selected.answerDigest}'),
            if (selected.previous != null)
              const Text(
                'This replaces the existing local plan and withdraws its approval.',
              ),
            SelectableText(selected.text),
            FilledButton(
              onPressed: _decision(c, consent: true),
              child: const Text('Save unapproved draft'),
            ),
            TextButton(
              onPressed: _decision(c, consent: false),
              child: const Text('Cancel'),
            ),
          ],
          if (c.busy)
            TextButton(
              onPressed: c.withdrawAction,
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
