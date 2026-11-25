// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/project_runner.dart';
import 'html/html_starter_runner.dart';
import 'html/html_reviewed_runner.dart';

/// Only registered runners are discoverable; language names do not grant support.
/// The legacy Flutter workflow is separate until explicitly registered.
class ProjectRunnerRegistry {
  ProjectRunnerRegistry({
    HtmlStarterRunner? html,
    HtmlReviewedRunner? reviewedHtml,
  }) : _html = html ?? HtmlStarterRunner(),
       _reviewedHtml = reviewedHtml ?? HtmlReviewedRunner();
  final HtmlStarterRunner _html;
  final HtmlReviewedRunner _reviewedHtml;

  /// Explicit selection never replaces fixed-starter discovery or grants consent.
  ProjectRunnerDescriptor discoverReviewedHtml() => _reviewedHtml.descriptor;
  HtmlReviewedRunner reviewedHtmlRunner() => _reviewedHtml;

  ProjectRunnerDescriptor? discover(String outputStack) =>
      outputStack == 'HTML' ? _html.descriptor : null;

  HtmlStarterRunner? htmlRunner(String outputStack) =>
      outputStack == 'HTML' ? _html : null;
}
