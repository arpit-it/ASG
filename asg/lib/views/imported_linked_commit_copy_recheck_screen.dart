// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_linked_commit_copy_recheck_controller.dart';
import '../models/imported_linked_commit_copy_recheck_request.dart';

class ImportedLinkedCommitCopyRecheckScreen extends StatefulWidget {
  const ImportedLinkedCommitCopyRecheckScreen({
    super.key,
    required this.controller,
  });
  final ImportedLinkedCommitCopyRecheckController controller;
  @override
  State<ImportedLinkedCommitCopyRecheckScreen> createState() =>
      _ImportedLinkedCommitCopyRecheckScreenState();
}

class _ImportedLinkedCommitCopyRecheckScreenState
    extends State<ImportedLinkedCommitCopyRecheckScreen> {
  ImportedLinkedCommitCopyRecheckController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedLinkedCommitCopyRecheckScreen old) {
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

  List<Widget> identity(ImportedLinkedCommitCopyRecheckRequest request) => [
    SelectableText('Protected source folder: ${request.root}'),
    SelectableText('Protected private metadata: ${request.metadataRoot}'),
    SelectableText('Protected common storage: ${request.commonRoot}'),
    SelectableText('Saved copy: ${request.copyPath}'),
    SelectableText('Original commit: ${request.commit}'),
    SelectableText('Commit tree: ${request.tree}'),
    SelectableText(
      'Expected whole-copy fingerprint: ${request.expectedFingerprint}',
    ),
    SelectableText('Saved copy history SHA-256: ${request.historyDigest}'),
    SelectableText('Saved copy request SHA-256: ${request.copyRequestDigest}'),
    SelectableText('Saved copy receipt SHA-256: ${request.copyReceiptDigest}'),
    SelectableText('Current trusted Python: ${request.python}'),
    SelectableText('Recheck: ${request.recheckId}'),
  ];
  VoidCallback? get _recheckAction {
    final owner = c, request = owner.request;
    if (request == null || !owner.canRecheck) return null;
    return () {
      if (!mounted ||
          !identical(owner, c) ||
          owner.isDisposed ||
          !identical(request, owner.request) ||
          ModalRoute.of(context)?.isCurrent != true ||
          !owner.canRecheck) {
        return;
      }
      unawaited(
        owner.recheck(
          request,
          stillCurrent: () =>
              mounted &&
              identical(owner, c) &&
              ModalRoute.of(context)?.isCurrent == true,
        ),
      );
    };
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Recheck saved original copy')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Read all saved copy contents once, including binary and nonselected files, executable bits and every directory name. Permission includes protected-folder and trusted-runtime directory identity metadata for containment checks. Limits: 32 KiB per file, 256 KiB total materialized bytes, 2,048 files, 128 directories including the root, depth 16 and 128 combined descriptors. All three incomplete-copy markers must be absent. Files and history remain unchanged.',
          ),
          const Text(
            'A matching result is a dated content observation. It does not prove origin or physical lineage, revive approval, or grant editing or execution permission.',
          ),
          if (!c.host.supported)
            const Text(
              'Native copy rechecks are unavailable on this platform. Saved copy history remains readable.',
            ),
          if (c.busy) const LinearProgressIndicator(),
          if (c.error != null) SelectableText(c.error!),
          if (c.workerBlocked)
            const Text(
              'Another source worker owns cleanup. New reads wait for confirmed cleanup.',
            ),
          if (c.cleanupUncertain)
            const Text(
              'Worker cleanup is unconfirmed; shared ownership is retained.',
            ),
          if (c.history?.lastPrepared case final saved?) ...[
            const Text('Saved original copy — historical'),
            SelectableText('Saved path: ${saved.observation!.copyPath}'),
            SelectableText(
              'Saved fingerprint: ${saved.observation!.fingerprint}',
            ),
          ],
          if (c.request case final request?) ...identity(request),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: c.busy ? null : c.load,
                child: const Text('Reload copy review'),
              ),
              FilledButton(
                onPressed: _recheckAction,
                child: const Text('Read all copy contents once'),
              ),
              if (c.stopAction case final stop?)
                FilledButton(
                  onPressed: stop,
                  child: Text(c.loading ? 'Stop reload' : 'Stop recheck'),
                ),
            ],
          ),
          if (c.stale && c.request != null)
            const Text('Reviewed inputs changed. Reload before rechecking.'),
          if (!identical(c.result, c.lastObserved) &&
              c.lastObserved != null) ...[
            const Divider(),
            const Text('Previous completed content observation — historical'),
            SelectableText(
              'Previous observed copy: ${c.lastObserved!.copyPath}',
            ),
            SelectableText(
              'Previous fingerprint: ${c.lastObserved!.observedFingerprint}',
            ),
            SelectableText(
              'Previous observation: ${c.lastObserved!.status.name} at ${c.lastObserved!.recordedAt.toIso8601String()}',
            ),
          ],
          if (c.result case final result?) ...[
            const Divider(),
            Text(
              c.resultCurrent
                  ? 'Dated recheck observation'
                  : 'Previous observation — historical',
            ),
            Text('Copy observation: ${result.status.name}'),
            SelectableText(
              'Observed at: ${result.recordedAt.toIso8601String()}',
            ),
            SelectableText('Observed copy: ${result.copyPath}'),
            if (result.observedFingerprint != null)
              SelectableText(
                'Observed whole-copy fingerprint: ${result.observedFingerprint} (${result.files} files, ${result.directories} directories, ${result.bytes} bytes)',
              ),
            if (result.reason != null)
              Text('Observation unavailable: ${result.reason}'),
            const Text(
              'Contents can change after reading. Recheck at each later operation; this observation grants no mutation or execution authority.',
            ),
          ],
        ],
      ),
    ),
  );
}
