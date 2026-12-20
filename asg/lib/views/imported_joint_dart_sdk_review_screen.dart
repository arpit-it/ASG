// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_joint_dart_sdk_review_controller.dart';
import '../models/imported_joint_dart_diagnostics.dart'
    show
        ImportedJointDartDiagnosticsObservation,
        ImportedJointDartDiagnosticsRequest,
        JointDiagnosticsFileDetails,
        JointDiagnosticsReviewDetails;
import '../models/imported_joint_dart_sdk_review.dart'
    show ImportedJointDartSdkReviewRequest;

class ImportedJointDartSdkReviewScreen extends StatefulWidget {
  const ImportedJointDartSdkReviewScreen({super.key, required this.controller});
  final ImportedJointDartSdkReviewController controller;
  @override
  State<ImportedJointDartSdkReviewScreen> createState() => _SdkReviewState();
}

class _SdkReviewState extends State<ImportedJointDartSdkReviewScreen> {
  final _sdk = TextEditingController();
  JointDiagnosticsFinalReview? _expandedReview;
  int _showGeneration = 0;
  ImportedJointDartSdkReviewController get c => widget.controller;
  @override
  void didUpdateWidget(covariant ImportedJointDartSdkReviewScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      _expandedReview = null;
      _sdk.clear();
    }
  }

  @override
  void dispose() {
    c.dispose();
    _sdk.dispose();
    super.dispose();
  }

  // The first dialog covers this route before its first frame is drawn.
  bool get _currentPage => mounted && ModalRoute.of(context)?.isCurrent == true;

  void _answer(BuildContext dialog, bool allowed) {
    // A dismissed dialog can remain mounted while another one opens.
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, allowed);
    }
  }

  Future<void> _review(
    ImportedJointDartSdkReviewController owner,
    ImportedJointDartSdkReviewRequest request,
  ) async {
    bool current() =>
        mounted && identical(owner, c) && owner.checkReviewAction(request);
    if (!_currentPage || !current()) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read SDK identity?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Allow one read-only check of both complete copies and the SDK '
              'version, runtime, analyzer snapshot and libraries within size limits. '
              'No project or SDK code runs. This does not authorize diagnostics.',
            ),
            const SizedBox(height: 16),
            SelectableText('Original copy: ${request.originalCopy}'),
            SelectableText('Proposed copy: ${request.proposedCopy}'),
            SelectableText('Selected file: ${request.comparison.selectedPath}'),
            const SizedBox(height: 16),
            SelectableText('SDK: ${request.sdkRoot}'),
            SelectableText('Python interpreter: ${request.python}'),
            const SizedBox(height: 16),
            SelectableText('Pair SHA-256: ${request.comparison.digest}'),
            SelectableText(
              'Receipt SHA-256: ${request.comparisonReceiptDigest}',
            ),
            SelectableText('Review SHA-256: ${request.digest}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Read SDK identity'),
          ),
        ],
      ),
    );
    if (!current() || yes != true) return;
    bool active() => _currentPage && identical(c, owner);
    if (active()) await owner.reviewSdk(request, stillCurrent: active);
  }

  Future<void> _checkSavedInputs(JointDiagnosticsFinalReview displayed) async {
    if (!_currentPage) return;
    final owner = c;
    bool current() =>
        mounted &&
        identical(c, owner) &&
        identical(displayed, _expandedReview) &&
        owner.checkFinalReviewAction(displayed);
    if (!current()) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Check saved inputs?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Compare this request with the nine saved inputs once. '
              'This will not reread the copies or SDK, change any files, '
              'or authorize staging or analysis.',
            ),
            const SizedBox(height: 16),
            SelectableText('File: ${displayed.preview.selectedPath}'),
            SelectableText('Request SHA-256: ${displayed.preview.digest}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Check once'),
          ),
        ],
      ),
    );
    // Cancellation can also be the first witness to a changed selection.
    if (!current() || yes != true || !_currentPage) return;
    final matched = await owner.verifyFinalReview(
      displayed,
      stillCurrent: () =>
          _currentPage &&
          identical(c, owner) &&
          identical(displayed, _expandedReview),
    );
    if (mounted &&
        identical(owner, c) &&
        identical(displayed, _expandedReview) &&
        matched != null &&
        owner.checkFinalReviewAction(matched)) {
      setState(() => _expandedReview = matched);
    }
  }

  void _checkExpandedReview(bool expanded) {
    // The tile rebuilds independently of the screen. A tap may be the first
    // time the controller observes a change to the saved inputs.
    if (expanded && mounted && c.diagnosticsReview == null) {
      setState(() {});
    }
  }

  List<Widget> _reviewedInputs(
    JointDiagnosticsReviewDetails sdk,
    JointDiagnosticsFileDetails file,
  ) {
    final expanded = _expandedReview;
    if (expanded != null && c.isFinalReviewCurrent(expanded)) {
      return [
        OutlinedButton(
          onPressed: () {
            if (_currentPage && identical(_expandedReview, expanded)) {
              setState(() => _expandedReview = null);
            }
          },
          child: const Text('Collapse review'),
        ),
        OutlinedButton(
          onPressed: () => _checkSavedInputs(expanded),
          child: const Text('Check saved inputs'),
        ),
        if (expanded.savedInputsMatched)
          const Text('Saved inputs matched this review at the last check.'),
        ..._sdkFields(expanded.details),
        _ComparedFileDetails(
          expanded.file,
          _checkExpandedReview,
          showAll: true,
        ),
      ];
    }
    final open = c.openFinalReview;
    final generation = _showGeneration;
    return [
      if (open != null)
        OutlinedButton(
          onPressed: () {
            if (!_currentPage || generation != _showGeneration) return;
            final review = open();
            if (review != null && mounted) {
              // Only a successful opening retires queued Show presses.
              setState(() {
                _showGeneration++;
                _expandedReview = review;
              });
            }
          },
          child: const Text('Show full review'),
        ),
      _RecheckedSdkDetails(sdk, _checkExpandedReview),
      _ComparedFileDetails(file, _checkExpandedReview),
    ];
  }

  List<Widget> _folderControls() {
    final owner = c;
    final folder = _sdk.text;
    final unchanged = owner.capturePreviewGeneration();
    bool current() => mounted && identical(owner, c) && !owner.isDisposed;
    return [
      TextField(
        controller: _sdk,
        onChanged: (_) {
          // An edit queued before the field was disabled still withdraws consent.
          if (current()) owner.sdkFolderEdited();
        },
        enabled: !owner.busy,
        decoration: const InputDecoration(labelText: 'SDK folder'),
      ),
      OutlinedButton(
        onPressed: owner.busy || owner.cleanupUncertain
            ? null
            : () async {
                if (current() &&
                    _currentPage &&
                    unchanged() &&
                    _sdk.text == folder) {
                  await owner.load(folder);
                }
              },
        child: const Text('Prepare SDK identity review'),
      ),
    ];
  }

  List<Widget> _reviewControls() {
    // Checking eligibility may withdraw a preparation during this rebuild.
    final owner = c;
    final canReview = owner.canReview;
    final request = owner.request;
    return [
      if (request case final r?) ...[
        SelectableText('SDK: ${r.sdkRoot}'),
        SelectableText('Review SHA-256: ${r.digest}'),
        SelectableText(
          'Joint/document provenance: ${r.responseBinding['joint_context_sha256']} / ${r.responseBinding['document_context_sha256']}',
        ),
      ],
      FilledButton(
        onPressed: canReview && request != null
            ? () => _review(owner, request)
            : null,
        child: const Text('Review SDK identity'),
      ),
    ];
  }

  VoidCallback? get _stopAction {
    final owner = c;
    final stop = owner.stopAction;
    if (stop == null) return null;
    return () async {
      if (_currentPage && identical(c, owner)) await stop();
    };
  }

  VoidCallback? _previewAction(
    FutureOr<void> Function(ImportedJointDartSdkReviewController) action,
  ) {
    final owner = c;
    if (owner.busy) return null;
    final current = owner.capturePreviewGeneration();
    return () async {
      if (_currentPage && identical(c, owner) && current()) {
        await action(owner);
      }
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Joint SDK identity review')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'A separate read-only observation of the saved joint copy pair. Historical records grant no consent. No SDK or project program runs, no analysis is performed, and nothing is saved or changed.',
          ),
          SelectableText('Pair request: ${c.compared.digest}'),
          ..._folderControls(),
          ..._reviewControls(),
          if (c.canStop)
            FilledButton(
              onPressed: _stopAction,
              child: Text(
                c.canStopPreparation ? 'Stop preparation' : 'Stop SDK read',
              ),
            ),
          if (c.preparationStopped)
            Text(c.busy ? 'Stopping preparation…' : 'Preparation stopped.'),
          if (c.busy) const LinearProgressIndicator(),
          if (c.error case final e?) SelectableText(e),
          if (c.cleanupUncertain)
            const Text(
              'Owned worker cleanup is unconfirmed. New work remains blocked.',
            ),
          if (c.result case final value?) ...[
            Text(
              c.resultCurrent ? 'Current dated SDK observation' : 'Historical SDK observation; current inputs or consent changed',
            ),
            SelectableText('Recorded: ${value.recordedAt.toIso8601String()}'),
            if (value.sdk case final sdk?) SelectableText(sdk.recordJson),
            if (value.reviewed && c.resultCurrent && !c.cleanupUncertain) ...[
              OutlinedButton(
                onPressed: _previewAction(
                  (owner) => owner.previewDiagnostics(value),
                ),
                child: const Text('Preview diagnostics request'),
              ),
              if (c.diagnosticsReview case (
                :final preview,
                :final details,
              )) ...[
                SelectableText('Selected file: ${preview.selectedPath}'),
                SelectableText(
                  'Proposed file size (UTF-8 bytes): ${preview.proposedByteLength}',
                ),
                SelectableText(
                  'Proposed file SHA-256: ${preview.proposedSha256}',
                ),
                SelectableText('Request SHA-256: ${preview.digest}'),
                OutlinedButton(
                  onPressed: _previewAction(
                    (owner) => owner.recheckDiagnostics(value, preview),
                  ),
                  child: const Text('Recheck this request'),
                ),
                if (c.workerBlocked)
                  const Text(
                    'Another source worker is active. Try again after it finishes.',
                  ),
                if (details case final checked?) ...[
                  const Text(
                    'The request matched the saved inputs at the last check.',
                  ),
                  if (c.fileReview case final file?)
                    ..._reviewedInputs(checked, file)
                  else ...[
                    _RecheckedSdkDetails(checked, _checkExpandedReview),
                    OutlinedButton(
                      onPressed: _previewAction(
                        (owner) => owner.reviewFileChanges(value, preview),
                      ),
                      child: const Text('Review file changes'),
                    ),
                  ],
                ],
                const Text(
                  'Preview only. No analysis ran and no files changed.',
                ),
                TextButton(
                  onPressed: _previewAction(
                    (owner) => owner.discardDiagnosticsRequest(value, preview),
                  ),
                  child: const Text('Discard request'),
                ),
              ],
            ],
            if (value.reason case final reason?)
              Text('SDK identity not confirmed: $reason'),
          ],
          if (c.lastObserved case final previous?)
            if (!identical(previous, c.result)) ...[
              const Text('Previous historical SDK identity'),
              SelectableText(previous.recordedAt.toIso8601String()),
              if (previous.sdk case final sdk?) SelectableText(sdk.recordJson),
            ],
          const Text(
            'SDK hashes identify bytes, not trusted tools. This observation authorizes no execution, mutation, model sharing or subsequent operation.',
          ),
        ],
      ),
    ),
  );
}

List<Widget> _gitFields(JointDiagnosticsFileDetails file) => [
  SelectableText('Original Git blob: ${file.beforeGitBlob}'),
  SelectableText('Original file mode: ${file.beforeMode}'),
  const SizedBox(height: 12),
  SelectableText('Proposed Git blob: ${file.afterGitBlob}'),
  SelectableText('Proposed file mode: ${file.afterMode}'),
  const SizedBox(height: 12),
  SelectableText('Python interpreter: ${file.python}'),
  const SizedBox(height: 8),
  const Text(
    'The proposed ID is calculated from the edited bytes. No Git object was written.',
  ),
];

List<Widget> _sdkFields(JointDiagnosticsReviewDetails details) => [
  SelectableText('SDK folder: ${details.sdkRoot}'),
  SelectableText('Observed: ${details.recordedAt.toIso8601String()}'),
  const SizedBox(height: 12),
  SelectableText('SDK identity SHA-256: ${details.sdkDigest}'),
  SelectableText('SDK request SHA-256: ${details.sdkReviewRequestDigest}'),
  SelectableText('SDK receipt SHA-256: ${details.sdkReviewReceiptDigest}'),
  SelectableText('Comparison SHA-256: ${details.comparisonDigest}'),
  const SizedBox(height: 12),
  const Text('No staging or diagnostics are authorized.'),
];

class _ComparedFileDetails extends StatelessWidget {
  const _ComparedFileDetails(
    this.file,
    this.onExpansionChanged, {
    this.showAll = false,
  });

  final bool showAll;

  final JointDiagnosticsFileDetails file;
  final ValueChanged<bool> onExpansionChanged;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            'Compared file: ${file.selectedPath}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          SelectableText('Original copy: ${file.originalCopy}'),
          SelectableText('Original size: ${file.beforeByteLength} UTF-8 bytes'),
          SelectableText('Original SHA-256: ${file.beforeSha256}'),
          const Divider(height: 24),
          SelectableText('Proposed copy: ${file.proposedCopy}'),
          SelectableText('Proposed size: ${file.afterByteLength} UTF-8 bytes'),
          SelectableText('Proposed SHA-256: ${file.afterSha256}'),
          const Divider(height: 24),
          SelectableText('Compared: ${file.comparedAt.toIso8601String()}'),
          SelectableText(
            'Comparison receipt SHA-256: ${file.comparisonReceiptDigest}',
          ),
          SelectableText('Reviewed request SHA-256: ${file.requestDigest}'),
          const Divider(height: 24),
          Text(
            'Diagnostics scope',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          const Text(
            'Only the proposed file is included. Missing imports can make results incomplete.',
          ),
          const Text(
            'The proposed file is limited to '
            '${ImportedJointDartDiagnosticsRequest.sourceByteLimit} UTF-8 bytes.',
          ),
          const Text(
            'The result is limited to '
            '${ImportedJointDartDiagnosticsObservation.findingLimit} findings and '
            '${ImportedJointDartDiagnosticsObservation.responseLimit} UTF-8 bytes, '
            'including messages and metadata. '
            'If either limit is exceeded, no findings are accepted.',
          ),
          const SizedBox(height: 8),
          SelectableText('Compared commit: ${file.commit}'),
          SelectableText('Profile: ${file.diagnosticsProfile}'),
          const SizedBox(height: 12),
          const Text(
            'This review did not modify either copy or authorize staging or analysis.',
          ),
          if (showAll)
            ..._gitFields(file)
          else
            ExpansionTile(
              key: ValueKey(file.requestDigest),
              onExpansionChanged: onExpansionChanged,
              tilePadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              title: const Text('Git file details and interpreter'),
              children: _gitFields(file),
            ),
        ],
      ),
    ),
  );
}

class _RecheckedSdkDetails extends StatelessWidget {
  const _RecheckedSdkDetails(this.details, this.onExpansionChanged);
  final JointDiagnosticsReviewDetails details;
  final ValueChanged<bool> onExpansionChanged;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    key: ValueKey(details.requestDigest),
    onExpansionChanged: onExpansionChanged,
    title: const Text('SDK details for this request'),
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    children: _sdkFields(details),
  );
}
