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
import 'workspace_prompt.dart';

class ImportedJointCommitCopyScreen extends StatefulWidget {
  const ImportedJointCommitCopyScreen({super.key, required this.controller});
  final ImportedJointCommitCopyController controller;
  @override
  State<ImportedJointCommitCopyScreen> createState() => _CopyState();
}

class _CopyState extends State<ImportedJointCommitCopyScreen> {
  final _prompt = WorkspacePrompt();
  final destination = TextEditingController();
  String _lastDestination = '';
  int _destinationRevision = 0;
  int _entryRevision = 0;
  ImportedJointCommitCopyController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    destination.addListener(_destinationChanged);
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedJointCommitCopyScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      _prompt.retire();
      old.controller.dispose();
      _lastDestination = '';
      destination.clear();
      unawaited(c.load());
    }
  }

  @override
  void dispose() {
    _prompt.retire();
    destination.removeListener(_destinationChanged);
    destination.dispose();
    c.dispose();
    super.dispose();
  }

  void _destinationChanged() {
    // Controller and picker writes bypass onChanged. Ignore selection changes.
    if (destination.text == _lastDestination) return;
    _lastDestination = destination.text;
    _destinationRevision++;
    c.invalidateDraft();
  }

  void _answer(BuildContext dialog, bool allowed) {
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, allowed);
    }
  }

  Future<void> _prepare(
    ImportedJointCommitCopyController owner,
    ImportedJointCommitCopyRequest draft,
  ) async {
    bool current() {
      if (!mounted ||
          !identical(owner, c) ||
          ModalRoute.of(context)?.isCurrent != true ||
          !identical(owner.draft, draft) ||
          !owner.canPrepare) {
        return false;
      }
      if (destination.text == draft.destination) return true;
      owner.invalidateDraft();
      return false;
    }

    if (!current()) return;
    final confirmed = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Confirm separate original-only copy'),
        content: SingleChildScrollView(
          child: Text(
            'Create a fresh private output under ${draft.destination}. Copy only original committed bytes; do not apply the replacement or inject separately captured documents. This grants no repository changes, model sharing or execution.\nCommit: ${draft.commit}\nJoint context: ${draft.contextDigest}\nDocuments: ${draft.documentContextDigest}\nPlan: ${draft.planDigest}\nComparison: ${draft.historyDigest}\nRequest: ${draft.digest}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Prepare original-only copy'),
          ),
        ],
      ),
    );
    if (confirmed == true && current()) {
      await owner.prepare(
        draft,
        stillCurrent: () =>
            mounted &&
            identical(owner, c) &&
            ModalRoute.of(context)?.isCurrent == true &&
            identical(owner.draft, draft) &&
            destination.text == draft.destination,
      );
    }
  }

  Future<void> _acknowledge(
    ImportedJointCommitCopyController owner,
    ImportedJointCommitCopyRecord history,
  ) async {
    bool current() => _showing(owner, history) && owner.canAcknowledge;
    if (!current()) return;
    final accepted = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Record manual recovery inspection'),
        content: const Text(
          'Inspect the reported run or destination and confirm the previous worker has stopped. This records inspection only; it does not verify files, promote a receipt, remove output, kill a saved process or restore copy consent.',
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('I inspected and confirmed it stopped'),
          ),
        ],
      ),
    );
    if (accepted == true && current()) {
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
  Widget build(BuildContext context) =>
      AnimatedBuilder(animation: c, builder: (context, _) => _body(c));

  Widget _body(ImportedJointCommitCopyController owner) {
    final history = owner.history, draft = owner.draft;
    final revision = _destinationRevision;
    bool currentField() =>
        mounted &&
        identical(owner, c) &&
        !owner.isDisposed &&
        identical(owner.history, history);

    Future<void> reload() async {
      if (currentField() &&
          identical(owner.draft, draft) &&
          ModalRoute.of(context)?.isCurrent == true &&
          !owner.cleanupUncertain) {
        await owner.load();
      }
    }

    Future<void> pick() async {
      bool current() =>
          currentField() &&
          identical(owner.draft, draft) &&
          revision == _destinationRevision &&
          ModalRoute.of(context)?.isCurrent == true;
      if (!current()) return;
      final value = await owner.pickDestination();
      if (!current() || value == null) return;
      if (value == destination.text) {
        _destinationRevision++;
        owner.invalidateDraft();
      } else {
        destination.text = value;
      }
    }

    Future<void> review() async {
      // A tap can follow typing before the next frame. Review the visible text.
      if (currentField() && ModalRoute.of(context)?.isCurrent == true) {
        await owner.review(destination.text);
      }
    }

    return Scaffold(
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
              onChanged: (value) {
                // A queued change can precede the field becoming disabled.
                if (currentField() && value != destination.text) {
                  _destinationRevision++;
                  owner.invalidateDraft();
                }
              },
              decoration: const InputDecoration(
                labelText: 'Separate destination parent',
              ),
            ),
            OutlinedButton(
              onPressed: owner.canPick ? pick : null,
              child: const Text('Choose destination parent'),
            ),
            OutlinedButton(
              onPressed: owner.canReview ? review : null,
              child: const Text('Review exact destination'),
            ),
            if (draft != null) ...[
              SelectableText(
                'Destination: ${draft.destination}\nRequest SHA-256: ${draft.digest}\nDocument context SHA-256: ${draft.documentContextDigest}',
              ),
              FilledButton(
                onPressed: owner.canPrepare
                    ? () => _prepare(owner, draft)
                    : null,
                child: const Text('Confirm original-only copy'),
              ),
            ],
          ],
          TextButton(
            onPressed: c.canStop ? c.stop : null,
            child: const Text('Stop owned copy'),
          ),
          OutlinedButton(
            onPressed: !owner.busy && !owner.cleanupUncertain ? reload : null,
            child: const Text('Reload saved history'),
          ),
          OutlinedButton(
            onPressed: _reviewEntry(proposed: false),
            child: const Text('Review read-only joint copy recheck'),
          ),
          if (history != null) ...[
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
                onPressed: owner.canAcknowledge
                    ? () => _acknowledge(owner, history)
                    : null,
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
    );
  }
}
