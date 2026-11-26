// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/html_reviewed_project_check_controller.dart';

class HtmlReviewedProjectCheckScreen extends StatefulWidget {
  const HtmlReviewedProjectCheckScreen({super.key, required this.controller});
  final HtmlReviewedProjectCheckController controller;
  @override
  State<HtmlReviewedProjectCheckScreen> createState() => _CheckState();
}

class _CheckState extends State<HtmlReviewedProjectCheckScreen> {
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
    final review = c.review;
    final result = c.result;
    final historical = c.historical;
    return Scaffold(
      appBar: AppBar(title: const Text('Check reviewed file identity')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Compare exported files with this saved untrusted snapshot. Review alone reads no files. Confirmation performs a read-only identity check; it does not validate syntax or safety, run scripts, export source or start a preview.',
          ),
          SelectableText(c.saved.directory),
          if (c.saved.locallyEdited)
            const Text('Locally edited source; no new model observation.'),
          if (c.saved.proposal.responseModel != null)
            Text(
              'Reported source model: ${c.saved.proposal.responseModel}. Not a new verification.',
            ),
          if (!c.supported)
            const Text(
              'File identity checks require the macOS reviewed-source host.',
            ),
          OutlinedButton(
            onPressed: c.busy || !c.supported ? null : c.prepareReview,
            child: const Text('Review identity check'),
          ),
          if (review != null) ...[
            const Text(
              'Confirm reading this exact directory and comparing these saved files. Source remains untrusted.',
            ),
            SelectableText(c.saved.proposal.summary),
            for (final file in c.saved.proposal.files.entries) ...[
              Text(file.key),
              SelectableText(file.value),
            ],
            FilledButton(
              onPressed: c.busy ? null : () => c.confirm(review),
              child: const Text('Confirm read-only identity check'),
            ),
          ],
          if (c.busy) ...[
            const LinearProgressIndicator(),
            OutlinedButton(
              onPressed: c.stop,
              child: const Text('Stop identity check'),
            ),
          ],
          if (result != null)
            SelectableText('At the last confirmed check: ${result.summary}'),
          if (historical != null) ...[
            const Text('Saved historical identity observation'),
            SelectableText(
              '${historical.at.toIso8601String()}: ${historical.files} files, ${historical.bytes} bytes matched at that time.',
            ),
            const Text(
              'Files were not rechecked on opening. This is not current identity, syntax, safety or execution approval.',
            ),
          ],
          if (c.historyError != null) SelectableText(c.historyError!),
          if (c.error != null) SelectableText(c.error!),
        ],
      ),
    );
  }
}
