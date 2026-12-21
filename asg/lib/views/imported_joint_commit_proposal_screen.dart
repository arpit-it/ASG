// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_joint_commit_proposal_controller.dart';
import '../models/imported_joint_commit_proposal.dart';
import 'source_diff_view.dart';
import 'imported_joint_commit_copy_screen.dart';
import '../controllers/imported_joint_commit_copy_controller.dart';
import '../services/imported_joint_commit_copy_store.dart';
import '../services/imported_joint_commit_proposal_store.dart';
import '../services/imported_joint_commit_copy_host_factory.dart';
import 'workspace_prompt.dart';

class ImportedJointCommitProposalScreen extends StatefulWidget {
  const ImportedJointCommitProposalScreen({
    super.key,
    required this.controller,
  });
  final ImportedJointCommitProposalController controller;
  @override
  State<ImportedJointCommitProposalScreen> createState() => _ComparisonState();
}

class _ComparisonState extends State<ImportedJointCommitProposalScreen> {
  final _prompt = WorkspacePrompt();
  final replacement = TextEditingController();
  String _observedText = '';
  String? _path;
  bool _edited = false;
  final _drafts = <String, TextEditingValue>{};
  ImportedJointCommitProposalController get c => widget.controller;
  void _replacementChanged() {
    if (replacement.text == _observedText) return;
    _observedText = replacement.text;
    _edited = true;
    c.invalidateDraft();
  }

  // Loading or restoring a path has its own draft lifecycle. Selection and
  // composing changes alone must leave the current comparison intact.
  void _displayDraft(TextEditingValue value) {
    _observedText = value.text;
    replacement.value = value;
  }

  Future<void> _load() async {
    final owner = c;
    await owner.load();
    if (!_currentOwner(owner) || owner.error != null || _edited) {
      return;
    }
    final files = owner.selection?.context.source.capturedFiles;
    if (files != null && files.isNotEmpty) {
      setState(() {
        _path = files.first.path;
        _displayDraft(TextEditingValue(text: files.first.text));
      });
    }
  }

  @override
  void initState() {
    super.initState();
    replacement.addListener(_replacementChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant ImportedJointCommitProposalScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      _prompt.retire();
      old.controller.dispose();
      _path = null;
      _drafts.clear();
      _edited = false;
      _displayDraft(TextEditingValue.empty);
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _prompt.retire();
    replacement.removeListener(_replacementChanged);
    replacement.dispose();
    c.dispose();
    super.dispose();
  }

  bool _currentOwner(ImportedJointCommitProposalController owner) =>
      mounted && identical(owner, c) && !owner.isDisposed;

  bool _currentPage(ImportedJointCommitProposalController owner) =>
      _currentOwner(owner) && ModalRoute.of(context)?.isCurrent == true;

  VoidCallback _forReview(VoidCallback action) {
    final owner = c, selection = owner.selection;
    final proposal = owner.proposal, saved = owner.saved;
    return () {
      if (_currentPage(owner) &&
          !owner.busy &&
          identical(owner.selection, selection) &&
          identical(owner.proposal, proposal) &&
          identical(owner.saved, saved)) {
        action();
      }
    };
  }

  Widget _fileSelector(JointComparisonSelection selection) {
    final owner = c;
    return DropdownButton<String>(
      // An open menu dispatches to the latest callback on its dropdown state.
      key: ObjectKey(selection),
      value: _path,
      items: [
        for (final file in selection.context.source.capturedFiles)
          DropdownMenuItem(value: file.path, child: Text(file.path)),
      ],
      onChanged: owner.busy
          ? null
          : (path) {
              // A queued switch on this selection still retires a pending preview.
              if (path == null ||
                  !_currentOwner(owner) ||
                  !identical(owner.selection, selection)) {
                return;
              }
              final file = selection.context.source.capturedFiles.singleWhere(
                (f) => f.path == path,
              );
              setState(() {
                if (_path != null) {
                  _drafts[_path!] = replacement.value;
                }
                _path = path;
                _displayDraft(
                  _drafts[path] ?? TextEditingValue(text: file.text),
                );
                _edited = true;
              });
              owner.invalidateDraft();
            },
    );
  }

  void _answer(BuildContext dialog, bool agreed) {
    // A dismissed dialog stays mounted while its exit transition runs.
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, agreed);
    }
  }

  Future<void> _save() async {
    final owner = c, proposal = c.proposal;
    if (proposal == null || !owner.canSave) return;
    final agreed = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Save joint comparison locally?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._identities(proposal),
            const Text(
              'Save this historical changed-text comparison in ASG application storage only. Captured repository documents remain untrusted data. No source files, copies, Git branches, model requests, edits, builds or execution are authorized.',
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
            child: const Text('Save comparison'),
          ),
        ],
      ),
    );
    if (agreed != true || !_currentPage(owner)) return;
    await owner.save(proposal);
  }

  List<Widget> _identities(ImportedJointCommitProposal p) => [
    SelectableText('Commit: ${p.context.commit}'),
    SelectableText('Joint context SHA-256: ${p.context.digest}'),
    SelectableText('Exact plan record SHA-256: ${p.planDigest}'),
    SelectableText(
      'Declared historical source record SHA-256: ${p.context.sourceRecordDigest}',
    ),
    SelectableText(
      'Reconstructed document context SHA-256: ${p.context.documentContextDigest}',
    ),
    for (final d in p.context.documentFiles)
      SelectableText('Repository document: ${d.path} · ${d.digest}'),
    SelectableText('Target: ${p.source.path}'),
    SelectableText('Before SHA-256: ${p.source.digest}'),
    SelectableText('After SHA-256: ${p.afterHash}'),
  ];
  void _openCopy({bool historyOnly = false}) {
    final capture = historyOnly ? null : c.captureOriginalCopy();
    if (!historyOnly && capture == null) return;
    final controller = ImportedJointCommitCopyController(
      root: c.root,
      parent: historyOnly ? null : c,
      inspection: capture?.plans.selection.inspection,
      store: ImportedJointCommitCopyStore(c.store.records, original: capture),
      host: createImportedJointCommitCopyHost(),
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportedJointCommitCopyScreen(controller: controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        c.historyOnly
            ? 'Saved joint comparison history'
            : 'Review joint source comparison',
      ),
    ),
    body: ListenableBuilder(
      listenable: c,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Historical manual text comparison only. Source/document identities do not authenticate the repository or grant copy, edit, model, export or execution permission.',
          ),
          if (c.busy) const LinearProgressIndicator(),
          if (c.error case final error?) SelectableText(error),
          if (!c.historyOnly) ...[
            if (c.selection case final selection?) _fileSelector(selection),
            TextField(
              controller: replacement,
              maxLines: 10,
              enabled: !c.busy,
              decoration: const InputDecoration(
                labelText: 'Manual replacement text',
              ),
            ),
            FilledButton(
              onPressed: c.canPreview && _path != null
                  ? _forReview(() => c.preview(_path!, replacement.text))
                  : null,
              child: const Text('Preview joint comparison'),
            ),
            if (c.proposal case final proposal?) ...[
              ..._identities(proposal),
              if (c.stale)
                const Text(
                  'Draft preview is stale; review current inputs and preview again.',
                ),
              SourceDiffView(diff: proposal.diff),
            ],
            OutlinedButton(
              onPressed: c.canSave ? _forReview(_save) : null,
              child: const Text('Review comparison save'),
            ),
            if (c.stopAction case final stop?)
              TextButton(onPressed: stop, child: const Text('Stop comparison')),
          ],
          TextButton(
            onPressed: c.busy ? null : _forReview(_load),
            child: const Text('Reload comparison history'),
          ),
          if (c.saved case final saved?) ...[
            const Divider(),
            const Text('Previously saved joint comparison — historical only'),
            Text('Saved at ${saved.recordedAt.toIso8601String()}'),
            ..._identities(saved.proposal),
            SourceDiffView(diff: saved.proposal.diff),
            const Text(
              'Reopening history never restores plan consent, a live review owner, or copy/edit/run authority.',
            ),
          ],
          if (!c.historyOnly)
            OutlinedButton(
              onPressed: c.canReviewOriginalCopy ? _forReview(_openCopy) : null,
              child: const Text('Review separate original-only copy'),
            ),
          OutlinedButton(
            onPressed: c.busy
                ? null
                : _forReview(() => _openCopy(historyOnly: true)),
            child: const Text('Open joint original-copy history'),
          ),
        ],
      ),
    ),
  );
}
