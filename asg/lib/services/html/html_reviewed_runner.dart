// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../../models/project_runner.dart';
import '../../models/html/html_runner_result.dart';
import '../../models/html/html_reviewed_runner_result.dart';
import '../../models/html/html_source_proposal.dart';
import 'html_reviewed_preview.dart';
import 'html_reviewed_source_check.dart';

/// Registered passive runner. Controllers retain confirmation and lifecycle.
class HtmlReviewedRunner implements HtmlReviewedPreview {
  HtmlReviewedRunner({
    HtmlReviewedSourceChecker? checker,
    HtmlReviewedPreview? preview,
  }) : checker = checker ?? createHtmlReviewedSourceChecker(),
       _preview = preview ?? createHtmlReviewedPreview();
  final HtmlReviewedSourceChecker checker;
  final HtmlReviewedPreview _preview;
  static const runnerId = 'asg-reviewed-html-passive';
  static const runnerVersion = '1.0.0';
  static const limitations =
      'Reviewed source only. Exact file identity is not syntax or safety validation. '
      'Preview disables scripts, forms and connections; navigation may leave its policy. '
      'This runner does not verify interactions, register projects or promote source. '
      'A browser is needed; installation and version are not verified here.';

  ProjectRunnerDescriptor get descriptor {
    RunnerCapability host(bool available, String reason) => RunnerCapability(
      available
          ? RunnerAvailability.available
          : RunnerAvailability.unavailableHost,
      available ? reason : 'Requires the macOS reviewed-source host.',
    );
    return ProjectRunnerDescriptor(
      id: runnerId,
      version: runnerVersion,
      adapterId: 'asg-reviewed-html-passive-v1',
      outputStack: 'HTML',
      operations: {
        RunnerOperation.checkSources: host(
          checker.supported,
          'Read-only exact reviewed file identity; no syntax or safety verdict.',
        ),
        RunnerOperation.resolveDependencies: const RunnerCapability(
          RunnerAvailability.notApplicable,
          'No dependency resolution is provided for reviewed source.',
        ),
        RunnerOperation.compile: const RunnerCapability(
          RunnerAvailability.notApplicable,
          'Passive HTML has no compile step; JavaScript is not validated or executed.',
        ),
        RunnerOperation.test: const RunnerCapability(
          RunnerAvailability.notImplemented,
          'No project tests or interaction runner is delivered.',
        ),
        RunnerOperation.run: host(
          _preview.supported,
          'Serve an exact reviewed snapshot with scripts disabled after separate confirmation.',
        ),
        RunnerOperation.open: host(
          _preview.supported,
          'Request a browser for the active passive preview; opening is not verified.',
        ),
        RunnerOperation.stop: const RunnerCapability(
          RunnerAvailability.available,
          'Stop the owned preview; retain exported files.',
        ),
      },
    );
  }

  Future<HtmlReviewedRunnerResult> execute(
    RunnerOperation operation, {
    String? directory,
    HtmlSourceProposal? proposal,
    void Function()? authorizeRead,
  }) async {
    final capability = descriptor.capability(operation);
    if (!capability.canDispatch) {
      return HtmlReviewedRunnerResult(
        operation: operation,
        status: RunnerResultStatus.unsupported,
        detail: capability.reason,
      );
    }
    int? files, bytes;
    Uri? url;
    switch (operation) {
      case RunnerOperation.checkSources:
      case RunnerOperation.run:
        if (directory == null || proposal == null || authorizeRead == null) {
          throw ArgumentError(
            'Reviewed operations require exact source, target and authority.',
          );
        }
        authorizeRead();
        if (operation == RunnerOperation.checkSources) {
          final checked = await checker.check(
            directory: directory,
            proposal: proposal,
            authorizeRead: authorizeRead,
          );
          authorizeRead();
          files = checked.files;
          bytes = checked.bytes;
        } else {
          url = await _preview.start(
            directory: directory,
            proposal: proposal,
            authorizeRead: authorizeRead,
          );
          try {
            authorizeRead();
          } catch (_) {
            await _preview.stop();
            rethrow;
          }
        }
      case RunnerOperation.open:
        await _preview.open();
      case RunnerOperation.stop:
        await _preview.stop();
      case RunnerOperation.resolveDependencies:
      case RunnerOperation.compile:
      case RunnerOperation.test:
        throw StateError('Unsupported operation reached dispatch.');
    }
    return HtmlReviewedRunnerResult(
      operation: operation,
      status: RunnerResultStatus.completed,
      detail: capability.reason,
      files: files,
      bytes: bytes,
      previewUrl: url,
    );
  }

  @override
  bool get supported => descriptor.capability(RunnerOperation.run).canDispatch;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    final result = await execute(
      RunnerOperation.run,
      directory: directory,
      proposal: proposal,
      authorizeRead: authorizeRead,
    );
    if (result.status == RunnerResultStatus.unsupported) {
      throw UnsupportedError(result.detail);
    }
    return result.previewUrl!;
  }

  @override
  Future<void> open() async {
    final result = await execute(RunnerOperation.open);
    if (result.status == RunnerResultStatus.unsupported) {
      throw UnsupportedError(result.detail);
    }
  }

  @override
  Future<void> stop() async {
    await execute(RunnerOperation.stop);
  }
}
