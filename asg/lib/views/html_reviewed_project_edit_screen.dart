// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/html_reviewed_project_edit_controller.dart';
import '../models/html/html_reference_report.dart';
import '../models/html/html_source_proposal.dart';
import 'html_source_editor.dart';

class HtmlReviewedProjectEditScreen extends StatefulWidget {
  const HtmlReviewedProjectEditScreen({
    super.key,
    required this.controller,
    required this.buildExport,
  });
  final HtmlReviewedProjectEditController controller;
  final Widget Function(HtmlSourceProposal, void Function()) buildExport;
  @override
  State<HtmlReviewedProjectEditScreen> createState() => _EditState();
}

class _EditState extends State<HtmlReviewedProjectEditScreen> {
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
    final proposal = c.candidate;
    final report = c.report;
    return Scaffold(
      appBar: AppBar(title: const Text('Edit a local source copy')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Edit a temporary copy of the saved snapshot without contacting a model. Opening does no analysis or writes. The original project, registration and exported files stay unchanged. Export requires separate confirmation and a new folder.',
          ),
          SelectableText(c.saved.directory),
          Text(
            c.saved.proposal.responseModel == null
                ? 'Original source model was not recorded. No new model request.'
                : 'Historical origin model: ${c.saved.proposal.responseModel}. This does not describe the edited bytes or verify a model.',
          ),
          const Text(
            'Stop ignores late results and waits for analysis to return. Browser parsing cannot be interrupted while synchronous.',
          ),
          if (c.busy) ...[
            const LinearProgressIndicator(),
            OutlinedButton(
              onPressed: c.stop,
              child: const Text('Stop edited-source analysis'),
            ),
          ],
          if (c.error != null) SelectableText(c.error!),
          if (c.editing)
            HtmlSourceEditor(
              key: ObjectKey(c.draft),
              proposal: c.draft,
              enabled: !c.busy,
              onSave: c.saveEdits,
              onCancel: () => Navigator.of(context).pop(),
            ),
          if (proposal != null) ...[
            const Text(
              'Locally edited source. No model identity is assigned to these edited bytes.',
            ),
            OutlinedButton(
              onPressed: c.beginEdit,
              child: const Text('Edit this copy again'),
            ),
            FilledButton(
              onPressed: () {
                void authorize() => c.authorizeCandidate(proposal);
                final export = widget.buildExport(proposal, authorize);
                Navigator.of(context)
                    .push<void>(MaterialPageRoute(builder: (_) => export));
              },
              child: const Text('Export edited copy…'),
            ),
            if (report != null) ...[
              Text(report.summary),
              if (report.findings == 0)
                const Text(
                  'No listed findings. This is not a safety, syntax, exported-file identity or browser verdict.',
                ),
              for (final message in report.messages) SelectableText(message),
              if (report.truncated)
                const Text('Only the first 100 findings are shown.'),
            ],
            const Text(HtmlReferenceReport.limitations),
            for (final file in proposal.files.entries) ...[
              Text(file.key),
              SelectableText(file.value),
            ],
          ],
        ],
      ),
    );
  }
}
