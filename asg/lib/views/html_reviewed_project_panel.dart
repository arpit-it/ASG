// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/html_project_controller.dart';
import '../controllers/html_reviewed_preview_controller.dart';
import '../services/html/html_reviewed_check_store.dart';
import '../models/html/saved_reviewed_html.dart';
import 'html_reviewed_preview_screen.dart';
import 'runner_capabilities.dart';
import '../controllers/html_reviewed_project_check_controller.dart';
import 'html_reviewed_project_check_screen.dart';
import '../controllers/html_reviewed_project_reference_controller.dart';
import 'html_reviewed_project_reference_screen.dart';
import '../controllers/html_reviewed_project_edit_controller.dart';
import '../controllers/html_reviewed_export_controller.dart';
import '../controllers/html_reviewed_registration_controller.dart';
import '../services/html/html_source_export_factory.dart';
import '../services/html/html_reviewed_project_store.dart';
import 'html_reviewed_project_edit_screen.dart';
import 'html_reviewed_export_screen.dart';
import '../controllers/html_reviewed_operation_plan_controller.dart';
import '../services/requirements_store.dart';
import '../services/html/html_reviewed_plan_consent_store.dart';
import 'html_reviewed_operation_plan_screen.dart';

class HtmlReviewedProjectPanel extends StatelessWidget {
  const HtmlReviewedProjectPanel({
    super.key,
    required this.controller,
    required this.saved,
    required this.onRequirements,
  });
  final HtmlProjectController controller;
  final SavedReviewedHtml saved;
  final VoidCallback onRequirements;
  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      Text(
        controller.project.name,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const Text('Registered reviewed HTML source'),
      const Text(
        'Record requirements and track manual tasks for this project. Authoring and task status do not approve a Plan, verify source or start a check or preview.',
      ),
      OutlinedButton(
        onPressed: onRequirements,
        child: const Text('Requirements and tasks'),
      ),
      if (controller.error != null) SelectableText(controller.error!),
      OutlinedButton(
        onPressed: () {
          final review = HtmlReviewedOperationPlanController(
            saved: saved,
            projectName: controller.project.name,
            requirements: RequirementsStore(controller.store.records),
            consentStore: HtmlReviewedPlanConsentStore(
              controller.store.records,
              project: controller.project,
              saved: saved,
            ),
            authorizeSource: () => controller.authorizeReviewed(saved),
          );
          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  HtmlReviewedOperationPlanScreen(controller: review),
            ),
          );
        },
        child: const Text('Review operation plan'),
      ),

      SelectableText(saved.directory),
      const Text(
        'Saved source remains untrusted. Opening this workspace reads only local registration metadata. A passive preview requires fresh exact-file identity and separate confirmation. This registration does not approve scripts, fixed-starter Plans, project tests or source promotion.',
      ),
      if (saved.locallyEdited)
        const Text('Locally edited source; no new model observation.'),
      if (saved.proposal.responseModel != null)
        Text(
          'Reported source model: ${saved.proposal.responseModel}. Not a new verification.',
        ),
      RunnerCapabilities(
        descriptor: controller.reviewedDescriptor,
        description: controller.reviewedLimitations,
      ),
      OutlinedButton(
        onPressed: () {
          final check = HtmlReviewedProjectCheckController(
            saved: saved,
            historyStore: HtmlReviewedCheckStore(controller.store.records),
            authorizeSource: () => controller.authorizeReviewed(saved),
          );
          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => HtmlReviewedProjectCheckScreen(controller: check),
            ),
          );
        },
        child: const Text('Review file identity check'),
      ),
      OutlinedButton(
        onPressed: () {
          final references = HtmlReviewedProjectReferenceController(
            saved: saved,
            authorizeSource: () => controller.authorizeReviewed(saved),
          );
          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  HtmlReviewedProjectReferenceScreen(controller: references),
            ),
          );
        },
        child: const Text('Inspect saved-source references'),
      ),
      OutlinedButton(
        onPressed: () {
          final editor = HtmlReviewedProjectEditController(
            saved: saved,
            authorizeSource: () => controller.authorizeReviewed(saved),
          );
          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => HtmlReviewedProjectEditScreen(
                controller: editor,
                buildExport: (proposal, authorize) => HtmlReviewedExportScreen(
                  controller: HtmlReviewedExportController(
                    proposal: proposal,
                    authorizeSource: authorize,
                    exporter: createHtmlReviewedSourceExport(),
                  ),
                  createRegistration: (directory) =>
                      HtmlReviewedRegistrationController(
                        proposal: proposal,
                        directory: directory,
                        locallyEdited: true,
                        authorizeSource: authorize,
                        store: HtmlReviewedProjectStore(
                          controller.store.records,
                        ),
                      ),
                ),
              ),
            ),
          );
        },
        child: const Text('Edit a local source copy…'),
      ),
      OutlinedButton(
        onPressed: controller.reload,
        child: const Text('Reload HTML registration'),
      ),
      OutlinedButton(
        onPressed: () {
          final preview = HtmlReviewedPreviewController(
            proposal: saved.proposal,
            directory: saved.directory,
            authorizeSource: () => controller.authorizeReviewed(saved),
          );
          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => HtmlReviewedPreviewScreen(controller: preview),
            ),
          );
        },
        child: const Text('Review script-disabled preview'),
      ),
      SelectableText(saved.proposal.summary),
      for (final file in saved.proposal.files.entries) ...[
        Text(file.key),
        SelectableText(file.value),
      ],
    ],
  );
}
