// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/html_reviewed_registration_controller.dart';

class HtmlReviewedRegistrationScreen extends StatefulWidget {
  const HtmlReviewedRegistrationScreen({super.key, required this.controller});
  final HtmlReviewedRegistrationController controller;
  @override
  State<HtmlReviewedRegistrationScreen> createState() => _RegistrationState();
}

class _RegistrationState extends State<HtmlReviewedRegistrationScreen> {
  final name = TextEditingController();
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
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final review = c.review;
    final limitError = c.modelIdLimitError;
    final model = c.proposal.responseModel;
    final canEdit =
        !c.busy && c.registeredProject == null && limitError == null;
    return Scaffold(
      appBar: AppBar(title: const Text('Register reviewed HTML')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (limitError != null) ...[
            Text(
              limitError,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const Text('You can still review and export the source.'),
          ],
          const Text(
            'Remember this exact untrusted source and export location in Projects. Confirmation reads exported bytes and saves a separate local registration. Existing projects and fixed-starter records are never replaced. Registration does not run scripts, approve Plans, verify safety or start a preview.',
          ),
          SelectableText(c.directory),
          if (c.locallyEdited)
            const Text(
              'Locally edited source. This is not a new model observation.',
            ),
          if (model != null && limitError != null)
            ExpansionTile(
              title: const Text('Reported source model ID'),
              children: [SelectableText(model)],
            )
          else if (model != null)
            Text('Reported source model: $model. Not a new verification.'),
          TextField(
            controller: name,
            enabled: canEdit,
            maxLength: 120,
            decoration: const InputDecoration(labelText: 'Project name'),
            onChanged: c.editName,
          ),
          FilledButton(
            onPressed: !canEdit || !c.supported
                ? null
                : () {
                    FocusScope.of(context).unfocus();
                    c.prepareReview();
                  },
            child: const Text('Review project registration'),
          ),
          if (!c.supported)
            const Text(
              'Reviewed HTML registration requires macOS file identity checks.',
            ),
          if (review != null) ...[
            Text('Project: ${c.reviewedName}'),
            SelectableText(review.directory),
            SelectableText(review.proposal.summary),
            for (final file in review.proposal.files.entries) ...[
              Text(file.key),
              SelectableText(file.value),
            ],
            const Text(
              'Confirm this exact source, location and project name. Preview and script execution are not approved.',
            ),
            FilledButton(
              onPressed: c.busy ? null : () => c.confirm(review),
              child: const Text('Confirm reviewed project registration'),
            ),
          ],
          if (c.busy) ...[
            const LinearProgressIndicator(),
            OutlinedButton(
              onPressed: c.stop,
              child: const Text('Stop registration'),
            ),
          ],
          if (limitError == null && c.error != null) SelectableText(c.error!),
          if (c.registeredProject != null)
            Text(
              'Registered untrusted HTML project: ${c.registeredProject!.name}. Open it from Projects for a separately confirmed passive preview.',
            ),
        ],
      ),
    );
  }
}
