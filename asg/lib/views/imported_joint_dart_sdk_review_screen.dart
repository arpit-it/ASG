// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/imported_joint_dart_sdk_review_controller.dart';

class ImportedJointDartSdkReviewScreen extends StatefulWidget {
  const ImportedJointDartSdkReviewScreen({super.key, required this.controller});
  final ImportedJointDartSdkReviewController controller;
  @override
  State<ImportedJointDartSdkReviewScreen> createState() => _SdkReviewState();
}

class _SdkReviewState extends State<ImportedJointDartSdkReviewScreen> {
  final _sdk = TextEditingController();
  ImportedJointDartSdkReviewController get c => widget.controller;
  @override
  void didUpdateWidget(covariant ImportedJointDartSdkReviewScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      _sdk.clear();
    }
  }

  @override
  void dispose() {
    c.dispose();
    _sdk.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    final owner = c, request = c.request;
    if (request == null || !c.canReview) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read SDK identity?'),
        content: SingleChildScrollView(
          child: Text(
            'Read both isolated copies and bounded SDK files to identify their bytes. SDK programs will not run. No project verification or new operation is authorized.\nSDK: ${request.sdkRoot}\nPair: ${request.comparison.digest}\nReceipt: ${request.comparisonReceiptDigest}\nReview: ${request.digest}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Read SDK identity'),
          ),
        ],
      ),
    );
    if (!mounted ||
        !identical(owner, c) ||
        owner.isDisposed ||
        !identical(request, owner.request) ||
        !owner.canReview ||
        yes != true) {
      return;
    }
    await owner.reviewSdk(request);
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
          TextField(
            controller: _sdk,
            onChanged: (_) => c.sdkFolderEdited(),
            enabled: !c.busy,
            decoration: const InputDecoration(labelText: 'SDK folder'),
          ),
          OutlinedButton(
            onPressed: c.busy || c.cleanupUncertain
                ? null
                : () => c.load(_sdk.text),
            child: const Text('Prepare SDK identity review'),
          ),
          if (c.request case final r?) ...[
            SelectableText('SDK: ${r.sdkRoot}'),
            SelectableText('Review SHA-256: ${r.digest}'),
            SelectableText(
              'Joint/document provenance: ${r.responseBinding['joint_context_sha256']} / ${r.responseBinding['document_context_sha256']}',
            ),
          ],
          FilledButton(
            onPressed: c.canReview ? _review : null,
            child: const Text('Review SDK identity'),
          ),
          if (c.canStop)
            FilledButton(
              onPressed: c.stop,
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
                onPressed: c.busy ? null : () => c.previewDiagnostics(value),
                child: const Text('Preview diagnostics request'),
              ),
              if (c.diagnosticsReview case (
                :final preview,
                :final rechecked,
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
                  onPressed: c.busy
                      ? null
                      : () => c.recheckDiagnostics(value, preview),
                  child: const Text('Recheck this request'),
                ),
                if (rechecked)
                  const Text(
                    'The request matched the saved inputs at the last check.',
                  ),
                const Text(
                  'Preview only. No analysis ran and no files changed.',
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
