// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../project_runner.dart';
import 'html_runner_result.dart';

/// Point-in-time operation result, never execution or project approval.
class HtmlReviewedRunnerResult {
  const HtmlReviewedRunnerResult({
    required this.operation,
    required this.status,
    required this.detail,
    this.files,
    this.bytes,
    this.previewUrl,
  });
  final RunnerOperation operation;
  final RunnerResultStatus status;
  final String detail;
  final int? files, bytes;
  final Uri? previewUrl;
}
