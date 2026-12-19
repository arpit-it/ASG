// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_joint_commit_edit_comparison_controller.dart';
import '../controllers/imported_joint_dart_sdk_review_controller.dart';
import '../services/imported_joint_dart_sdk_review_store.dart';
import '../services/imported_joint_dart_sdk_review_host_factory.dart';
import 'imported_joint_dart_sdk_review_screen.dart';
import '../models/imported_joint_commit_edit_comparison_request.dart';
import '../models/imported_joint_commit_edit_comparison_observation.dart';

class ImportedJointCommitEditComparisonScreen extends StatefulWidget {
  const ImportedJointCommitEditComparisonScreen({
    super.key,
    required this.controller,
  });
  final ImportedJointCommitEditComparisonController controller;
  @override
  State<ImportedJointCommitEditComparisonScreen> createState() =>
      _ImportedJointCommitEditComparisonScreenState();
}

class _ImportedJointCommitEditComparisonScreenState
    extends State<ImportedJointCommitEditComparisonScreen> {
  ImportedJointCommitEditComparisonController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedJointCommitEditComparisonScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      unawaited(c.load());
    }
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  List<Widget> _identity(ImportedJointCommitEditComparisonRequest r) => [
    SelectableText('Original source folder: ${r.root}'),
    SelectableText(
      'Historical document context SHA-256: ${r.responseBinding['document_context_sha256']}',
    ),
    SelectableText(
      'Historical joint plan SHA-256: ${r.responseBinding['joint_plan_sha256']}',
    ),
    SelectableText(
      'Historical fresh-read request SHA-256: ${r.responseBinding['fresh_read_request_sha256']}',
    ),
    SelectableText('Saved original copy: ${r.originalCopy}'),
    SelectableText('Saved proposed copy: ${r.proposedCopy}'),
    SelectableText('Original commit: ${r.commit}'),
    SelectableText('Protected metadata: ${r.metadataRoot}'),
    SelectableText('Protected common storage: ${r.commonRoot}'),
    SelectableText('Selected prepared attempt: ${r.editAttemptId}'),
    SelectableText(
      'Expected original fingerprint: ${r.expectedOriginalFingerprint}',
    ),
    SelectableText(
      'Expected proposed fingerprint: ${r.expectedProposedFingerprint}',
    ),
    SelectableText('Original-copy history SHA-256: ${r.copyHistoryDigest}'),
    SelectableText('Proposed-copy history SHA-256: ${r.editHistoryDigest}'),
    SelectableText('Selected replacement: ${r.selectedPath}'),
    SelectableText('Current trusted Python: ${r.python}'),
    SelectableText('Comparison: ${r.comparisonId}'),
  ];
  List<Widget> _observation(
    ImportedJointCommitEditComparisonObservation r, {
    required bool current,
  }) => [
    const Divider(),
    Text(
      '${current ? 'Completed read' : 'Previous read — historical'}: ${r.status.name}',
    ),
    SelectableText('Observed at: ${r.recordedAt.toIso8601String()}'),
    SelectableText('Read request SHA-256: ${r.requestDigest}'),
    if (r.originalFingerprint != null) ...[
      SelectableText('Observed original fingerprint: ${r.originalFingerprint}'),
      SelectableText('Observed proposed fingerprint: ${r.proposedFingerprint}'),
      Text(
        'Original: ${r.originalFiles} files, ${r.originalDirectories} directories, ${r.originalBytes} bytes. Proposed: ${r.proposedFiles} files, ${r.proposedDirectories} directories, ${r.proposedBytes} bytes.',
      ),
      Text(
        'Selected bytes and executable mode ${r.selectedMatches == true ? 'match the saved replacement' : 'differ from the saved replacement'}.',
      ),
    ],
    if (r.comparison case final value?) ...[
      Text(
        'File changes: ${value.added} added, ${value.modified} modified, ${value.removed} removed, ${value.executableChanged} executable-mode changes.',
      ),
      const Text(
        'File counts omit empty-directory changes. Complete fingerprints include directory names.',
      ),
      for (final change in value.changes)
        SelectableText(
          '${change.kind.name}: ${change.path}${change.executableChanged ? ' (mode changed)' : ''}',
        ),
    ],
    if (r.status == ImportedJointCommitEditComparisonStatus.refused)
      const Text(
        'No complete current observation was confirmed. Inspect missing, changed or incomplete outputs and resolve recovery before retrying.',
      ),
  ];
  // Bind actions at render time. A reload can replace the pair with identical
  // bytes, and a second activation can arrive before the dialog's first frame.
  VoidCallback? _compareEntry() {
    final owner = c, request = owner.request;
    if (request == null || !owner.canCompare) return null;
    return () => _compare(owner, request);
  }

  VoidCallback? _sdkEntry() {
    final owner = c, request = owner.resultRequest, result = owner.result;
    if (request == null || result == null || !owner.canOpenSdk) return null;
    return () => _openSdk(owner, request, result);
  }

  bool _current(
    ImportedJointCommitEditComparisonController owner,
    ImportedJointCommitEditComparisonRequest request, {
    ImportedJointCommitEditComparisonObservation? observation,
  }) =>
      mounted &&
      identical(owner, c) &&
      ModalRoute.of(context)?.isCurrent == true &&
      owner.checkSelectionAction(request, observation: observation);

  void _answer(BuildContext dialog, bool allowed) {
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, allowed);
    }
  }

  Future<void> _compare(
    ImportedJointCommitEditComparisonController owner,
    ImportedJointCommitEditComparisonRequest request,
  ) async {
    if (!_current(owner, request)) return;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read both complete saved copies?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._identity(request),
            const Text(
              'Allow one read of BOTH complete copy trees: selected and nonselected files, binary and empty files, directory catalogs, executable bits, protected-root metadata and current Python metadata. Original working-file bodies are not read.',
            ),
            const Text(
              'Limits per copy: 2048 files, 32 KiB per file, 256 KiB total, 128 directories, 16 levels and 512-byte relative paths. One shared 128-descriptor budget; up to three complete bounded passes per tree. Over 100 changed rows, 16384 changed-path characters or a 32 KiB receipt refuses without partial facts.',
            ),
            const Text(
              'This dated read grants no source verification, editing, execution, model sharing or further permission. It does not write files or journals.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Allow one comparison read'),
          ),
        ],
      ),
    );
    if (_current(owner, request) && allowed == true) {
      await owner.compare(request);
    }
  }

  Future<void> _openSdk(
    ImportedJointCommitEditComparisonController owner,
    ImportedJointCommitEditComparisonRequest request,
    ImportedJointCommitEditComparisonObservation result,
  ) async {
    if (!_current(owner, request, observation: result)) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Open separate SDK review?'),
        content: const Text(
          'Open a new review of this exact matching pair. SDK reading will require a separate confirmation. No consent is inherited from this comparison.',
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Open SDK review'),
          ),
        ],
      ),
    );
    if (!_current(owner, request, observation: result) || yes != true) {
      return;
    }
    final verified = await owner.verifySdkHandoff(request, result);
    if (!verified ||
        !mounted ||
        !identical(owner, c) ||
        ModalRoute.of(context)?.isCurrent != true ||
        !owner.canOpenSdk ||
        !identical(request, owner.resultRequest) ||
        !identical(result, owner.result)) {
      return;
    }
    final next = ImportedJointDartSdkReviewController(
      compared: request,
      observation: result,
      store: ImportedJointDartSdkReviewStore(owner.store.records),
      host: createImportedJointDartSdkReviewHost(),
    );
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportedJointDartSdkReviewScreen(controller: next),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Compare saved proposed copy')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Read both complete saved copies without changing files or history. Compare all bounded file bytes, executable bits and directory names, including nonselected and binary files. All four incomplete-output markers must be absent on both runs.',
          ),
          const Text(
            'Reads are bounded to 2048 files, 32 KiB per file and 256 KiB per copy, 128 directories and 16 levels, with one shared 128-descriptor limit and a helper deadline. Complete file changes are limited to 100 rows; overflow refuses without partial facts. No Git, repository commands, builds, tests or model requests run.',
          ),
          const Text(
            'Matching is a dated content observation. It does not verify the original working tree, prove physical lineage, revive plan approval or grant editing or execution permission. Reload creates a fresh read identity; completed observations are not saved as new approval.',
          ),
          if (!c.host.supported)
            const Text(
              'Native copy comparison is unavailable on this platform. Saved histories remain readable.',
            ),
          if (c.busy) const LinearProgressIndicator(),
          if (c.error != null) SelectableText(c.error!),
          if (c.workerBlocked)
            const Text(
              'Another source worker owns cleanup. Wait for confirmed cleanup before reading.',
            ),
          if (c.cleanupUncertain)
            const Text(
              'Worker cleanup is unconfirmed; shared ownership is retained.',
            ),
          if (c.request case final request? when !c.stale)
            ..._identity(request),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: c.busy || c.cleanupUncertain ? null : c.load,
                child: const Text('Reload comparison review'),
              ),
              FilledButton(
                onPressed: _compareEntry(),
                child: const Text('Compare current copies'),
              ),
              if (c.stopAction case final stop?)
                FilledButton(
                  onPressed: stop,
                  child: Text(
                    c.verifyingHandoff
                        ? 'Stop verification'
                        : 'Stop comparison',
                  ),
                ),
            ],
          ),
          if (c.stale)
            const Text(
              'Current input selection is unavailable or changed. Reopen history after resolving recovery.',
            ),
          if (c.result case final result?)
            ..._observation(result, current: c.resultCurrent),
          if (c.lastObserved case final previous?)
            if (!identical(previous, c.result))
              ..._observation(previous, current: false),
          OutlinedButton(
            onPressed: _sdkEntry(),
            child: const Text('Open separate SDK identity review'),
          ),
          const Text(
            'Original copies, proposed outputs, saved journals and last working output are preserved. This read does not authorize another operation.',
          ),
        ],
      ),
    ),
  );
}
