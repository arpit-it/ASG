// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/html_reviewed_project_reference_controller.dart';
import '../models/html/html_reference_report.dart';

class HtmlReviewedProjectReferenceScreen extends StatefulWidget {
  const HtmlReviewedProjectReferenceScreen({
    super.key,
    required this.controller,
  });
  final HtmlReviewedProjectReferenceController controller;
  @override
  State<HtmlReviewedProjectReferenceScreen> createState() => _ReferenceState();
}

class _ReferenceState extends State<HtmlReviewedProjectReferenceScreen> {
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final report = c.report;
    return Scaffold(
      appBar: AppBar(title: const Text('Saved-source reference diagnostics')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Analyze the saved HTML/CSS snapshot only. Opening this screen does not analyze it. This action does not read exported files or URLs, contact a model, change records or start a preview. Use the separate file identity check to compare exported bytes.',
          ),
          SelectableText(c.saved.directory),
          if (c.saved.locallyEdited)
            const Text('Locally edited source; no new model observation.'),
          if (c.saved.proposal.responseModel != null)
            Text(
              'Reported source model: ${c.saved.proposal.responseModel}. Not a new verification.',
            ),
          FilledButton(
            onPressed: c.busy ? null : c.analyze,
            child: const Text('Analyze saved references'),
          ),
          const Text(
            'Stop ignores a late result and waits for analysis to finish. In a browser, analysis cannot be interrupted while it is running.',
          ),
          if (c.busy) ...[
            const LinearProgressIndicator(),
            OutlinedButton(
              onPressed: c.stop,
              child: const Text('Stop reference analysis'),
            ),
          ],
          if (c.error != null) SelectableText(c.error!),
          if (report != null) ...[
            if (c.retained)
              const Text(
                'Previous report retained; a new result has not been published.',
              ),
            Text(report.summary),
            if (report.findings == 0)
              const Text(
                'No listed reference findings in this saved snapshot. This is not a safety or syntax verdict, an exported-file check or browser acceptance.',
              ),
            for (final message in report.messages) SelectableText(message),
            if (report.truncated)
              const Text('Only the first 100 findings are shown.'),
          ],
          const Text(HtmlReferenceReport.limitations),
          SelectableText(c.saved.proposal.summary),
          for (final file in c.saved.proposal.files.entries) ...[
            Text(file.key),
            SelectableText(file.value),
          ],
        ],
      ),
    );
  }
}
