// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import 'imported_advisory_screen.dart';
import 'imported_linked_source_document_advisory_screen.dart';

import '../controllers/imported_head_index_controller.dart';
import '../controllers/imported_plan_controller.dart';
import '../models/project_inspection.dart';
import '../services/imported_plan_store.dart';
import 'imported_plan_screen.dart';
import 'imported_linked_commit_proposal_screen.dart';
import 'imported_linked_commit_copy_screen.dart';
import '../controllers/imported_linked_commit_copy_controller.dart';
import '../services/imported_linked_commit_copy_store.dart';
import '../services/imported_linked_commit_copy_host_factory.dart';
import '../controllers/imported_linked_commit_proposal_controller.dart';
import '../services/imported_linked_commit_proposal_store.dart';
import '../controllers/imported_linked_commit_source_controller.dart';
import '../models/imported_linked_commit_source_observation.dart';
import '../services/imported_linked_commit_source_host_factory.dart';
import '../services/imported_linked_commit_source_store.dart';
import '../services/record_storage.dart';
import 'git_review_route.dart';
import 'workspace_prompt.dart';

class ImportedLinkedCommitSourcePanel extends StatefulWidget {
  const ImportedLinkedCommitSourcePanel({
    super.key,
    required this.root,
    required this.records,
    required this.head,
    this.controller,
    this.inspection,
  });
  final String root;
  final ProjectInspection? inspection;
  final RecordStorage records;
  final ImportedHeadIndexController head;
  final ImportedLinkedCommitSourceController? controller;
  @override
  State<ImportedLinkedCommitSourcePanel> createState() => _LinkedSourceState();
}

class _LinkedSourceState extends State<ImportedLinkedCommitSourcePanel> {
  late ImportedLinkedCommitSourceController controller;
  final _prompt = WorkspacePrompt();
  Object _panel = Object();
  final _commit = TextEditingController(), _paths = TextEditingController();
  ImportedLinkedCommitSourceController _create() =>
      widget.controller ??
      ImportedLinkedCommitSourceController(
        root: widget.root,
        head: widget.head,
        store: ImportedLinkedCommitSourceStore(widget.records),
        host: createImportedLinkedCommitSourceHost(),
      );
  void _sync() {
    _commit.text = controller.commit;
    _paths.text = controller.paths.join('\n');
  }

  @override
  void initState() {
    super.initState();
    controller = _create();
    _sync();
  }

  @override
  void didUpdateWidget(covariant ImportedLinkedCommitSourcePanel old) {
    super.didUpdateWidget(old);
    final replaced =
        old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.head, widget.head) ||
        !identical(old.controller, widget.controller);
    // A supplied controller can outlive a change of records or inspection.
    if (replaced || !identical(old.inspection, widget.inspection)) {
      _prompt.retire();
      _panel = Object();
    }
    if (replaced) {
      final previous = controller;
      controller = _create();
      _sync();
      if (!identical(previous, controller)) previous.dispose();
    }
  }

  @override
  void dispose() {
    _prompt.retire();
    controller.dispose();
    _commit.dispose();
    _paths.dispose();
    super.dispose();
  }

  bool _currentPage(Object panel) =>
      mounted &&
      identical(panel, _panel) &&
      !controller.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback _entry(VoidCallback action) {
    final panel = _panel;
    return () {
      if (_currentPage(panel)) action();
    };
  }

  VoidCallback _observationEntry(VoidCallback action) {
    // A new read can replace the displayed evidence on the same panel.
    final displayed = controller.observation;
    return _entry(() {
      if (identical(displayed, controller.observation)) action();
    });
  }

  void _answer(BuildContext dialog, bool approved) {
    // The dismissed dialog can still be mounted while a new one is visible.
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, approved);
    }
  }

  // Watch only while storage is pending. The confirmation itself legitimately
  // covers this page and starts a separate check after it closes.
  Future<T> _whileTargetVisible<T>(
    Object panel,
    Future<T> Function(bool Function()) action,
  ) async {
    final route = ModalRoute.of(context);
    var pending = true, withdrawn = false;
    bool current() =>
        !withdrawn && _currentPage(panel) && gitReviewRouteIsCurrent(route);
    void check(Duration _) {
      if (!pending) return;
      if (!current()) {
        withdrawn = true;
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback(check);
    }

    WidgetsBinding.instance.addPostFrameCallback(check);
    try {
      return await action(current);
    } finally {
      pending = false;
    }
  }

  Future<void> _publicTarget() async {
    final panel = _panel, owner = controller;
    if (!gitReviewRouteIsCurrent(ModalRoute.of(context))) return;
    final target = await _whileTargetVisible(
      panel,
      (current) => owner.preparePublicTarget(stillCurrent: current),
    );
    if (target == null) return;
    if (!mounted ||
        !_currentPage(panel) ||
        !owner.reviewingPublicTarget(target)) {
      await owner.acceptPublicTarget(target, confirmed: false);
      return;
    }
    final value = target.selection.observation;
    final accepted = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Use this historical public commit?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Use this saved public identifier only as draft data for a separate local immutable-object review. This does not check the network, fetch objects, read source, reuse local HEAD/index consent or authenticate this repository.',
              ),
              SelectableText(
                'Historical public repository: ${value.request.owner}/${value.request.repository}',
              ),
              SelectableText('Historical branch: ${value.request.branch}'),
              SelectableText('Historical commit: ${target.commit}'),
              Text('Public observation: ${value.observedAt.toLocal()}'),
              SelectableText('Saved selection SHA-256: ${target.digest}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Use draft commit target'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true || !_currentPage(panel)) {
      await owner.acceptPublicTarget(target, confirmed: false);
      return;
    }
    await _whileTargetVisible(
      panel,
      (current) => owner.acceptPublicTarget(
        target,
        confirmed: current(),
        stillCurrent: current,
      ),
    );
    if (_currentPage(panel) && identical(owner.publicTarget, target)) {
      // The canonical path list is sorted. Keep the user's editing order and cursor.
      _commit.text = owner.commit;
    }
  }

  Future<void> _request() async {
    final panel = _panel, owner = controller;
    final request = await owner.prepare();
    if (request == null) return;
    if (!mounted || !_currentPage(panel) || !owner.confirming) {
      await owner.inspect(request, confirmed: false);
      return;
    }
    final publicTarget = owner.preparedPublicTarget;
    final approved = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Read selected committed source?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Read the explicit commit below from the reviewed common object store. The commit may differ from HEAD. Read the complete bounded tree metadata and only the selected source blobs. Working file bodies and HEAD/reference text are not read by this source step. No project, Git, filter or model commands run.',
              ),
              SelectableText('Source folder: ${request.roots.root}'),
              SelectableText('Private metadata: ${request.roots.metadataRoot}'),
              SelectableText('Common metadata: ${request.commonRoot}'),
              SelectableText('Interpreter: ${request.roots.python}'),
              SelectableText('Explicit commit: ${request.commit}'),
              if (publicTarget != null) ...[
                const Text(
                  'Historical public selection is only a target identifier. This local read does not fetch, authenticate or verify current remote state.',
                ),
                SelectableText(
                  'Historical public repository: ${publicTarget.selection.observation.request.owner}/${publicTarget.selection.observation.request.repository}',
                ),
                SelectableText(
                  'Historical branch: ${publicTarget.selection.observation.request.branch}',
                ),
                SelectableText(
                  'Saved selection SHA-256: ${publicTarget.digest}',
                ),
              ],
              for (final path in request.selectedPaths) SelectableText(path),
              const Text(
                'At most four Dart files, 32 KiB each and 64 KiB together; tree metadata is bounded to 2,048 files, 128 directories and depth 16. Object acquisition is limited to 70 objects, 256 KiB expanded and 512 KiB packed encoded bytes. Unsupported layouts and changed proof refuse.',
              ),
              const Text(
                'Source folders are unchanged. The result is saved in app history. This does not authenticate the repository, certify current Git state, approve planning, run source or grant commit permission. Each read needs a fresh confirmation.',
              ),
              SelectableText('Request SHA-256: ${request.digest}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Read committed source'),
          ),
        ],
      ),
    );
    await owner.inspect(
      request,
      confirmed: approved == true && _currentPage(panel),
      stillCurrent: () => _currentPage(panel),
    );
  }

  void _jointAdvisory() {
    final owner = controller,
        inspection = widget.inspection,
        records = widget.records;
    if (inspection == null || !owner.canCreateAdvisory) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportedLinkedSourceDocumentAdvisoryScreen(
          source: owner,
          inspection: inspection,
          records: records,
        ),
      ),
    );
  }

  void _advisory() {
    final panel = _panel, owner = controller, inspection = widget.inspection;
    if (inspection == null || !owner.canCreateAdvisory) return;
    final advisory = owner.createAdvisory(inspection);
    if (advisory == null) return;
    if (!_currentPage(panel) || !identical(owner, controller)) {
      advisory.dispose();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportedAdvisoryScreen(controller: advisory),
      ),
    );
  }

  Future<void> _planning() async {
    final panel = _panel, owner = controller;
    final inspection = widget.inspection;
    final records = widget.records;
    if (inspection == null || !owner.canPreparePlanning) return;
    bool current() => mounted && identical(panel, _panel) && !owner.isDisposed;
    final captured = await owner.preparePlanning(inspection);
    if (captured == null) return;
    if (!mounted || !_currentPage(panel) || !owner.confirming) {
      await owner.reviewPlanning(captured, confirmed: false);
      return;
    }
    final approved = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Review linked-source planning?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Review a local plan against this historical immutable source and saved ASG requirements. The plan may include a saved advisory draft. Opening the plan performs no source read or model request. Saving stores the captured text and provenance in ASG app records only.',
              ),
              SelectableText('Explicit commit: ${captured.commit}'),
              SelectableText('Commit tree: ${captured.tree}'),
              SelectableText(
                'Manifest SHA-256: ${captured.manifestDigest} (${captured.manifestFiles} files)',
              ),
              SelectableText(
                'Source record SHA-256: ${captured.sourceRecordDigest}',
              ),
              SelectableText('Source folder: ${captured.root}'),
              SelectableText(
                'Private metadata: ${captured.sourceRecord.request.roots.metadataRoot}',
              ),
              SelectableText(
                'Common metadata: ${captured.sourceRecord.request.commonRoot}',
              ),
              SelectableText(
                'Source request SHA-256: ${captured.sourceRecord.request.digest}',
              ),
              Text(
                'Dated HEAD context: ${captured.sourceRecord.request.headObservation.recordedAt.toLocal()}',
              ),
              for (final file in captured.files) ...[
                SelectableText(
                  '${file.source.path} · ${file.source.byteLength} bytes',
                ),
                SelectableText('SHA-256: ${file.source.digest}'),
              ],
              Text(
                'Captured workspace: ${inspection.packageName} · Dart ${inspection.dartSdk}',
              ),
              Text('Included runners: ${inspection.runners.join(', ')}'),
              const Text(
                'Workspace package, SDK and runners are captured inspection metadata, not verified for this commit. Saved requirements are planning inputs; changed inputs require a fresh review. Current working files, conflicts and Git state remain unknown.',
              ),
              const Text(
                'This review does not approve a plan, share source with a model, create a change proposal, run tools, edit source or authorize a commit.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Open local plan'),
          ),
        ],
      ),
    );
    final value = await owner.reviewPlanning(
      captured,
      confirmed: approved == true && _currentPage(panel),
      stillCurrent: () => _currentPage(panel),
    );
    if (!mounted ||
        !_currentPage(panel) ||
        value == null ||
        !owner.observationCurrent) {
      return;
    }
    final plan = ImportedPlanController(
      value.root,
      ImportedPlanStore(records, capturedLinkedCommit: value),
      inspection: inspection,
    );
    if (!_currentPage(panel)) {
      plan.dispose();
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (planContext) => ImportedPlanScreen(
          controller: plan,
          onLinkedProposal: () {
            if (!current() ||
                !planContext.mounted ||
                plan.isDisposed ||
                !owner.observationCurrent ||
                !plan.canReviewLinkedProposal) {
              return;
            }
            final comparison = ImportedLinkedCommitProposalController(
              inspection: inspection,
              context: value,
              store: ImportedLinkedCommitProposalStore(records),
            );
            Navigator.of(planContext).push<void>(
              MaterialPageRoute(
                builder: (comparisonContext) =>
                    ImportedLinkedCommitProposalScreen(
                      controller: comparison,
                      onPrepareCopy: (saved) {
                        if (!comparisonContext.mounted ||
                            comparison.isDisposed ||
                            comparison.busy ||
                            comparison.saved?.digest != saved.digest) {
                          return;
                        }
                        final copy = ImportedLinkedCommitCopyController(
                          root: value.root,
                          inspection: inspection,
                          expectedHistoryDigest: saved.digest,
                          store: ImportedLinkedCommitCopyStore(records),
                          host: createImportedLinkedCommitCopyHost(),
                        );
                        Navigator.of(comparisonContext).push<void>(
                          MaterialPageRoute(
                            builder: (_) => ImportedLinkedCommitCopyScreen(
                              controller: copy,
                            ),
                          ),
                        );
                      },
                    ),
              ),
            );
          },
        ),
      ),
    );
  }

  List<Widget> _result(
    ImportedLinkedCommitSourceObservation value, {
    required bool current,
  }) => [
    const Divider(),
    if (value.observed)
      Text(
        current
            ? 'Completed committed-source read'
            : 'Previous committed-source read — historical',
      )
    else ...[
      Text(
        current
            ? 'Source read refused'
            : 'Previous source refusal — historical',
      ),
      Text(switch (value.reason) {
        'missing_selection' =>
          'Every selected path must exist in the chosen commit. '
              'Check the spelling or remove missing paths, then review again. '
              'ASG cannot use files found only in the working folder.',
        'object_unavailable' =>
          'A Git object needed for this commit is missing locally. '
              'Choose a commit available in this checkout and review the source read again.',
        'unsupported_layout' =>
          'ASG cannot read this repository layout. '
              'Review the linked checkout and its Git object storage before trying again.',
        _ => 'Reason: ${value.reason}.',
      }),
    ],
    if (value.source case final source?) ...[
      SelectableText('Commit: ${source.commit}'),
      Text(
        '${value.manifest.length} manifest files · ${value.directoryCount} supplied directories',
      ),
      for (final file in source.files)
        ExpansionTile(
          title: Text(file.source.path),
          children: [
            SelectableText('Blob: ${file.gitBlob}'),
            Text('${file.source.byteLength} bytes · mode ${file.mode}'),
            SelectableText(file.source.text),
          ],
        ),
      const Text(
        'Immutable byte identities only. Current Git state, repository authentication and unread pack integrity remain unverified.',
      ),
    ],
  ];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Linked committed source',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const Text(
            'Complete a linked HEAD read first, then choose an explicit commit and selected Dart paths. Saved evidence is historical after reopening.',
          ),
          TextField(
            controller: _commit,
            enabled: !controller.busy && !controller.confirming,
            onChanged: controller.setCommit,
            decoration: InputDecoration(
              errorText: controller.commitError,
              errorMaxLines: 4,
              labelText: 'Explicit full commit ID',
            ),
          ),
          TextField(
            controller: _paths,
            enabled: !controller.busy && !controller.confirming,
            onChanged: controller.setPathText,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              errorText: controller.pathError,
              errorMaxLines: 3,
              labelText: 'Selected lib/ or test/ Dart paths, one per line',
            ),
          ),
          if (!controller.supported)
            const Text(
              'Committed-source reading is unavailable on this platform.',
            ),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: controller.canReviewPublicTarget
                    ? _entry(_publicTarget)
                    : null,
                child: const Text('Review saved public commit target'),
              ),
              OutlinedButton(
                onPressed: controller.canPrepare ? _entry(_request) : null,
                child: const Text('Review committed-source read'),
              ),
              if (widget.inspection != null)
                OutlinedButton(
                  onPressed: controller.canCreateAdvisory
                      ? _observationEntry(_advisory)
                      : null,
                  child: const Text('Ask about committed source'),
                ),
              if (widget.inspection != null)
                OutlinedButton(
                  onPressed: controller.canCreateAdvisory
                      ? _observationEntry(_jointAdvisory)
                      : null,
                  child: const Text('Ask with repository documents'),
                ),
              if (widget.inspection != null &&
                  controller.observationCurrent &&
                  controller.observation?.observed == true)
                OutlinedButton(
                  onPressed: controller.canPreparePlanning
                      ? _observationEntry(_planning)
                      : null,
                  child: const Text('Review linked-source planning'),
                ),
              if (controller.stopAction case final stop?)
                OutlinedButton(
                  onPressed: stop,
                  child: Text(
                    controller.checkingTarget
                        ? 'Stop target review'
                        : 'Stop source read',
                  ),
                ),
            ],
          ),
          if (controller.busy) const LinearProgressIndicator(),
          if (controller.stopping)
            const Text('Stopping; waiting for owned cleanup.'),
          if (controller.workerBlocked)
            const Text('Another source worker owns cleanup.'),
          if (controller.error case final error?) Text(error),
          if (controller.observation case final value?)
            ..._result(value, current: controller.observationCurrent),
          if (controller.lastObserved case final previous?)
            if (!identical(previous, controller.observation) &&
                controller.observation?.observed != true)
              ..._result(previous, current: false),
        ],
      ),
    ),
  );
}
