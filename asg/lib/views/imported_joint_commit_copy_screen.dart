// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_joint_commit_copy_controller.dart';
import '../controllers/imported_joint_commit_copy_recheck_controller.dart';
import '../services/imported_joint_commit_copy_recheck_store.dart';
import '../services/imported_joint_commit_copy_recheck_host_factory.dart';
import 'imported_joint_commit_copy_recheck_screen.dart';
import 'imported_joint_commit_edit_screen.dart';
import '../controllers/imported_joint_commit_edit_controller.dart';
import '../services/imported_joint_commit_edit_store.dart';
import '../services/imported_joint_commit_edit_host_factory.dart';
import '../models/imported_joint_commit_copy_record.dart';
import '../models/imported_joint_commit_copy_request.dart';

class ImportedJointCommitCopyScreen extends StatefulWidget {
  const ImportedJointCommitCopyScreen({super.key, required this.controller});
  final ImportedJointCommitCopyController controller;
  @override
  State<ImportedJointCommitCopyScreen> createState() => _CopyState();
}

class _CopyState extends State<ImportedJointCommitCopyScreen> {
  final destination = TextEditingController();
  int _entryRevision = 0;
  ImportedJointCommitCopyController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedJointCommitCopyScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      destination.clear();
      unawaited(c.load());
    }
  }

  @override
  void dispose() {
    destination.dispose();
    c.dispose();
    super.dispose();
  }

  Future<void> _prepare(ImportedJointCommitCopyRequest draft) async {
    final owner = c;
    bool current() {
      if (!mounted ||
          !identical(owner, c) ||
          !owner.canPrepare ||
          !identical(owner.draft, draft)) {
        return false;
      }
      if (destination.text == draft.destination) return true;
      owner.invalidateDraft();
      return false;
    }

    if (!current()) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Confirm separate original-only copy'),
        content: SingleChildScrollView(
          child: Text(
            'Create a fresh private output under ${draft.destination}. Copy only original committed bytes; do not apply the replacement or inject separately captured documents. This grants no repository changes, model sharing or execution.\nCommit: ${draft.commit}\nJoint context: ${draft.contextDigest}\nDocuments: ${draft.documentContextDigest}\nPlan: ${draft.planDigest}\nComparison: ${draft.historyDigest}\nRequest: ${draft.digest}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Prepare original-only copy'),
          ),
        ],
      ),
    );
    if (confirmed == true && current()) {
      await owner.prepare(draft);
    }
  }

  Future<void> _acknowledge() async {
    final owner = c, history = c.history;
    if (history == null) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Record manual recovery inspection'),
        content: const Text(
          'Inspect the reported run or destination and confirm the previous worker has stopped. This records inspection only; it does not verify files, promote a receipt, remove output, kill a saved process or restore copy consent.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('I inspected and confirmed it stopped'),
          ),
        ],
      ),
    );
    if (accepted == true &&
        mounted &&
        identical(owner, c) &&
        !owner.isDisposed) {
      await owner.acknowledge(history, inspectedAndStopped: true);
    }
  }

  // A pushed route covers this screen before the next widget rebuild.
  bool _showing(
    ImportedJointCommitCopyController owner,
    ImportedJointCommitCopyRecord history,
  ) =>
      mounted &&
      identical(owner, c) &&
      !owner.isDisposed &&
      identical(owner.history, history) &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback? _historyEntry(ImportedJointCommitCopyRecord history) {
    final owner = c;
    // History remains available during manual recovery, without a live capture.
    if (owner.isDisposed || owner.busy) return null;
    return () {
      if (!_showing(owner, history) || owner.busy) return;
      final controller = ImportedJointCommitEditController(
        root: owner.root,
        store: ImportedJointCommitEditStore(owner.store.records),
        host: createImportedJointCommitEditHost(),
        reader: createImportedJointCommitCopyRecheckHost(),
      );
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ImportedJointCommitEditScreen(controller: controller),
        ),
      );
    };
  }

  VoidCallback? _reviewEntry({required bool proposed}) {
    final owner = c, history = owner.history, revision = _entryRevision;
    bool blocked() =>
        owner.busy || owner.cleanupUncertain || owner.workerBlocked;
    if (owner.isDisposed ||
        history == null ||
        history.lastPrepared == null ||
        history.needsRecovery ||
        blocked() ||
        (proposed &&
            !ImportedJointCommitEditController.canOpenFromCopy(owner))) {
      return null;
    }

    bool current() => _showing(owner, history) && revision == _entryRevision;

    void unavailable() {
      if (!current()) return;
      // The journal and the shared worker can change without a notification.
      setState(() => _entryRevision++);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Copy review is unavailable. Wait for any active worker, then reload saved history.',
          ),
        ),
      );
    }

    return () {
      if (!current()) return;
      if (blocked()) {
        unavailable();
        return;
      }
      if (proposed) {
        final ImportedJointCommitEditController controller;
        try {
          controller = ImportedJointCommitEditController.fromOriginalCopy(
            owner,
          );
        } on StateError {
          unavailable();
          return;
        }
        if (!current()) {
          controller.dispose();
          return;
        }
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                ImportedJointCommitEditScreen(controller: controller),
          ),
        );
      } else {
        final controller = ImportedJointCommitCopyRecheckController(
          root: owner.root,
          host: createImportedJointCommitCopyRecheckHost(),
          expectedHistoryDigest: history.digest,
          store: ImportedJointCommitCopyRecheckStore(owner.store.records),
        );
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                ImportedJointCommitCopyRecheckScreen(controller: controller),
          ),
        );
      }
    };
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Joint original-only copy')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Prepare only the original committed baseline in a separate fresh private output. Separately captured repository documents and the proposed replacement remain provenance and are never injected. Original files, index and refs stay unchanged. No build, Git command, model sharing or execution is authorized.',
          ),
          if (c.historyOnly)
            const Text(
              'Historical copy records only. Reopening restores no original owner, destination consent or worker ownership.',
            ),
          if (c.busy) const LinearProgressIndicator(),
          if (c.error case final error?) SelectableText(error),
          if (!c.historyOnly) ...[
            TextField(
              controller: destination,
              enabled: !c.busy,
              onChanged: (_) => c.invalidateDraft(),
              decoration: const InputDecoration(
                labelText: 'Separate destination parent',
              ),
            ),
            OutlinedButton(
              onPressed: c.canPick
                  ? () async {
                      final owner = c;
                      final value = await owner.pickDestination();
                      if (mounted && identical(owner, c) && value != null) {
                        destination.text = value;
                        owner.invalidateDraft();
                      }
                    }
                  : null,
              child: const Text('Choose destination parent'),
            ),
            OutlinedButton(
              onPressed: c.canReview ? () => c.review(destination.text) : null,
              child: const Text('Review exact destination'),
            ),
            if (c.draft case final draft?) ...[
              SelectableText(
                'Destination: ${draft.destination}\nRequest SHA-256: ${draft.digest}\nDocument context SHA-256: ${draft.documentContextDigest}',
              ),
              FilledButton(
                onPressed: c.canPrepare ? () => _prepare(draft) : null,
                child: const Text('Confirm original-only copy'),
              ),
            ],
          ],
          TextButton(
            onPressed: c.canStop ? c.stop : null,
            child: const Text('Stop owned copy'),
          ),
          OutlinedButton(
            onPressed: !c.busy && !c.cleanupUncertain ? c.load : null,
            child: const Text('Reload saved history'),
          ),
          OutlinedButton(
            onPressed: _reviewEntry(proposed: false),
            child: const Text('Review read-only joint copy recheck'),
          ),
          if (c.history case final history?) ...[
            Text('Retained attempts: ${history.attempts.length}'),
            if (history.lastPrepared case final previous?)
              SelectableText(
                'Last confirmed output (historical): ${previous.observation!.copyPath}\nFingerprint: ${previous.observation!.fingerprint}',
              ),
            for (final attempt in history.attempts)
              SelectableText(
                '${attempt.phase.name} · ${attempt.request.attemptId}\nCommit: ${attempt.request.commit}\nComparison: ${attempt.request.historyDigest}\nDocuments: ${attempt.request.documentContextDigest}\nDestination: ${attempt.request.destination}\n${attempt.observation?.copyPath ?? attempt.observation?.runName ?? "No ready output confirmed"}',
              ),
            if (history.needsRecovery)
              OutlinedButton(
                onPressed: !c.busy && !c.cleanupUncertain ? _acknowledge : null,
                child: const Text('Review manual recovery acknowledgement'),
              ),

            OutlinedButton(
              onPressed: _reviewEntry(proposed: true),
              child: const Text('Review separate proposed copy'),
            ),
            OutlinedButton(
              onPressed: _historyEntry(history),
              child: const Text('Open joint proposed-copy history'),
            ),
          ],
          const Text(
            'Saved receipts describe historical observations, not current disk integrity. Existing outputs are retained. New edits, checks, copying from output and execution require separate supported review; this screen grants none.',
          ),
        ],
      ),
    ),
  );
}
