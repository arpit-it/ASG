// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/project.dart';
import '../models/html/saved_html_starter.dart';
import '../models/html/saved_reviewed_html.dart';
import '../models/project_runner.dart';
import '../services/html/html_reviewed_project_store.dart';
import '../services/html/html_reviewed_runner.dart';
import '../services/project_runner_registry.dart';
import '../services/html/html_project_store.dart';
import 'base_controller.dart';

class HtmlProjectController extends BaseController {
  HtmlProjectController(this.store, this.project) {
    reload();
  }
  final HtmlProjectStore store;
  final StudioProject project;
  SavedHtmlStarter? starter;
  String? error;
  SavedReviewedHtml? reviewed;
  ProjectRunnerDescriptor get reviewedDescriptor =>
      ProjectRunnerRegistry().discoverReviewedHtml();
  String get reviewedLimitations => HtmlReviewedRunner.limitations;
  void authorizeReviewed(SavedReviewedHtml displayed) {
    if (isDisposed ||
        !identical(displayed, reviewed) ||
        HtmlReviewedProjectStore(store.records).resolve(project)?.encode() !=
            displayed.encode()) {
      throw StateError('Reviewed registration changed.');
    }
  }

  /// Authoring metadata grants no source-read or execution authority.
  bool prepareReviewedRequirements(SavedReviewedHtml displayed) {
    if (isDisposed) return false;
    try {
      authorizeReviewed(displayed);
      if (isDisposed) return false;
      if (!identical(displayed, reviewed)) {
        throw StateError(
          'Reviewed registration changed during authoring entry.',
        );
      }
      error = null;
      return true;
    } catch (_) {
      if (isDisposed) return false;
      error = 'Reviewed registration changed. Reload it before opening requirements and tasks. Nothing was changed.';
      update();
      return false;
    }
  }

  void reload() {
    if (isDisposed) return;
    try {
      reviewed = HtmlReviewedProjectStore(store.records).resolve(project);
      starter = reviewed == null ? store.resolve(project) : null;
      error = null;
    } catch (_) {
      starter = null;
      reviewed = null;
      error = 'HTML project metadata is missing or changed. No Flutter fallback will run. Restore local project and starter records, then retry.';
    }
    update();
  }
}
