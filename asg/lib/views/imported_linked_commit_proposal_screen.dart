// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_linked_commit_proposal_controller.dart';
import '../models/imported_linked_commit_proposal.dart';
import '../models/imported_linked_commit_proposal_record.dart';
import 'source_diff_view.dart';
import 'workspace_prompt.dart';

class ImportedLinkedCommitProposalScreen extends StatefulWidget {
  const ImportedLinkedCommitProposalScreen({
    super.key,
    required this.controller,
    this.onPrepareCopy,
  });
  final ImportedLinkedCommitProposalController controller;
  final ValueChanged<ImportedLinkedCommitProposalRecord>? onPrepareCopy;
  @override
  State<ImportedLinkedCommitProposalScreen> createState() =>
      _ImportedLinkedCommitProposalScreenState();
}

class _ImportedLinkedCommitProposalScreenState
    extends State<ImportedLinkedCommitProposalScreen> {
  final _prompt = WorkspacePrompt();
  final _replacement = TextEditingController();
  late String _path, _lastReplacement;
  int _draftRevision = 0;

  final _drafts = <String, TextEditingValue>{};
  bool _showSaved = false;
  ImportedLinkedCommitProposalController get c => widget.controller;
  void _reset() {
    _drafts.clear();
    _showSaved = c.historyOnly;
    _path = c.context?.files.first.source.path ?? '';
    _lastReplacement = c.context?.files.first.source.text ?? '';
    _replacement.text = _lastReplacement;
    unawaited(c.load());
  }

  @override
  void initState() {
    super.initState();
    _replacement.addListener(_replacementChanged);
    _reset();
  }

  @override
  void didUpdateWidget(covariant ImportedLinkedCommitProposalScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      _prompt.retire();
      old.controller.dispose();
      _reset();
    }
  }

  @override
  void dispose() {
    _prompt.retire();
    _replacement.removeListener(_replacementChanged);
    _replacement.dispose();
    c.dispose();
    super.dispose();
  }

  void _replacementChanged() {
    // Include programmatic edits and reversals, but ignore cursor movement.
    if (_replacement.text == _lastReplacement) return;
    _lastReplacement = _replacement.text;
    _draftRevision++;
    c.invalidateDraft();
  }

  bool _currentRoute(BuildContext target) =>
      target.mounted && ModalRoute.of(target)?.isCurrent == true;

  bool _showing(ImportedLinkedCommitProposalController owner) =>
      mounted &&
      identical(owner, c) &&
      !owner.isDisposed &&
      _currentRoute(context);

  void _answer(BuildContext dialog, bool agreed) {
    if (_currentRoute(dialog)) Navigator.pop(dialog, agreed);
  }

  Future<void> _preview(ImportedLinkedCommitProposalController owner) async {
    if (!_showing(owner)) return;
    final revision = _draftRevision;
    await owner.preview(_path, _replacement.text);
    if (mounted && identical(owner, c) && revision != _draftRevision) {
      owner.invalidateDraft();
    }
  }

  Future<void> _save(
    ImportedLinkedCommitProposalController owner,
    ImportedLinkedCommitProposal proposal,
    int revision,
  ) async {
    bool current() =>
        _showing(owner) &&
        revision == _draftRevision &&
        identical(owner.proposal, proposal) &&
        proposal.source.source.path == _path &&
        proposal.replacement == _replacement.text;
    if (!current() || !owner.canSave) return;
    final confirmed = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Save linked comparison locally?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('Folder: ${owner.root}'),
            SelectableText('Commit: ${owner.context!.commit}'),
            SelectableText('Commit tree: ${owner.context!.tree}'),
            SelectableText('Context SHA-256: ${proposal.contextDigest}'),
            SelectableText('Plan SHA-256: ${proposal.planDigest}'),
            SelectableText('Target: ${proposal.source.source.path}'),
            SelectableText('Before SHA-256: ${proposal.source.source.digest}'),
            SelectableText('After SHA-256: ${proposal.afterHash}'),
            const Text(
              'This stores the captured source text, full reviewed plan and proposed replacement in app records, replacing the previous saved comparison for this folder. The complete saved record must fit 256 KiB; oversized records are refused without truncation. Other source and comparison records are preserved. No copy, tool, model or current approval is granted. It does not change source files or grant current approval, model sharing or execution permission.',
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
    if (confirmed != true || !current()) return;
    await owner.save(proposal);
    if (current() && owner.saved?.proposal.matches(proposal) == true) {
      setState(() => _showSaved = true);
    }
  }

  VoidCallback? _currentAction(VoidCallback action) {
    final owner = c;
    final revision = owner.operationRevision;
    if (owner.busy || owner.isDisposed) return null;
    return () {
      if (_showing(owner) &&
          !owner.busy &&
          revision == owner.operationRevision) {
        action();
      }
    };
  }

  VoidCallback? _prepareCopyAction(ImportedLinkedCommitProposalRecord saved) {
    final owner = c;
    final prepare = widget.onPrepareCopy;
    if (!owner.canReviewSavedCopy || prepare == null) return null;
    return _currentAction(() {
      if (identical(owner.saved, saved) &&
          identical(widget.onPrepareCopy, prepare) &&
          owner.canReviewSavedCopy) {
        prepare(saved);
      }
    });
  }

  List<Widget> _history(ImportedLinkedCommitProposalRecord saved) => [
    const Divider(),
    const Text('Last saved linked historical comparison — unverified'),
    const Text(
      'Original captured inputs only. Historical plan review is not current approval, disk verification or execution permission.',
    ),
    SelectableText('Saved: ${saved.recordedAt.toIso8601String()}'),
    SelectableText('Historical reviewed plan: ${saved.plan.text}'),
    SelectableText('Commit: ${saved.context.commit}'),
    SelectableText('Commit tree: ${saved.context.tree}'),
    SelectableText(
      'Manifest SHA-256: ${saved.context.manifestDigest} (${saved.context.manifestFiles} files)',
    ),
    SelectableText('Context SHA-256: ${saved.context.digest}'),
    SelectableText(
      'Source record SHA-256: ${saved.context.sourceRecordDigest}',
    ),
    SelectableText(
      'Private metadata: ${saved.context.sourceRecord.request.roots.metadataRoot}',
    ),
    SelectableText(
      'Common metadata: ${saved.context.sourceRecord.request.commonRoot}',
    ),
    SelectableText('Plan SHA-256: ${saved.proposal.planDigest}'),
    SelectableText('Historical file: ${saved.proposal.source.source.path}'),
    SelectableText('Saved comparison SHA-256: ${saved.digest}'),
    if (widget.onPrepareCopy != null)
      OutlinedButton(
        onPressed: _prepareCopyAction(saved),
        child: const Text('Review linked original-baseline copy'),
      ),
    SourceDiffView(diff: saved.proposal.diff),
  ];

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final owner = c, revision = _draftRevision;
      final proposal = owner.proposal, saved = owner.saved;
      if (c.historyOnly) {
        return Scaffold(
          appBar: AppBar(title: const Text('Saved linked-source comparison')),
          body: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const Text(
                'Read saved historical app records only. No source files, models or commands are accessed. Historical review does not grant current approval.',
              ),
              SelectableText('Folder: ${c.root}'),
              OutlinedButton(
                onPressed: _currentAction(owner.load),
                child: const Text('Reload saved comparison'),
              ),
              if (c.busy) const LinearProgressIndicator(),
              if (c.stopAction case final stop?)
                TextButton(
                  onPressed: stop,
                  child: const Text('Stop comparison'),
                ),
              if (c.historyError != null) Text(c.historyError!),
              if (!c.busy && saved == null && c.historyError == null)
                const Text('No saved linked comparison for this folder.'),
              if (saved != null) ..._history(saved),
            ],
          ),
        );
      }

      return Scaffold(
        appBar: AppBar(title: const Text('Manual linked-source comparison')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Manually author replacement contents for one selected historical linked commit file. Preview is transient until you explicitly save it locally. No source files are read or changed, and no model or commands run. A reviewed plan is not write or execution permission.',
            ),
            SelectableText('Folder: ${c.root}'),
            SelectableText('Commit: ${c.context!.commit}'),
            SelectableText('Commit tree: ${c.context!.tree}'),
            SelectableText(
              'Manifest SHA-256: ${c.context!.manifestDigest} (${c.context!.manifestFiles} files)',
            ),
            SelectableText('Captured context SHA-256: ${c.context!.digest}'),
            SelectableText(
              'Source record SHA-256: ${c.context!.sourceRecordDigest}',
            ),
            SelectableText(
              'Private metadata: ${c.context!.sourceRecord.request.roots.metadataRoot}',
            ),
            SelectableText(
              'Common metadata: ${c.context!.sourceRecord.request.commonRoot}',
            ),
            const Text(
              'Local comparison only. No copy, execution, model sharing, source mutation or commit permission. Saved history is limited to 256 KiB without truncation.',
            ),
            if (c.plan != null)
              SelectableText('Reviewed plan: ${c.plan!.text}'),
            DropdownButtonFormField<String>(
              key: ObjectKey(c),
              initialValue: _path,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Captured source file',
              ),
              items: [
                for (final file in c.context!.files)
                  DropdownMenuItem(
                    value: file.source.path,
                    child: Text(file.source.path),
                  ),
              ],
              onChanged: c.busy
                  ? null
                  : (value) {
                      if (value == null ||
                          value == _path ||
                          !_showing(owner) ||
                          owner.busy) {
                        return;
                      }
                      setState(() {
                        _drafts[_path] = _replacement.value;
                        _path = value;
                        final replacement =
                            _drafts[value] ??
                            TextEditingValue(
                              text: c.context!.files
                                  .singleWhere((f) => f.source.path == value)
                                  .source
                                  .text,
                            );
                        _lastReplacement = replacement.text;
                        _replacement.value = replacement;
                        _draftRevision++;
                      });
                      owner.invalidateDraft();
                    },
            ),
            TextField(
              controller: _replacement,
              enabled: !c.busy,
              minLines: 6,
              maxLines: 14,
              decoration: const InputDecoration(
                labelText: 'Proposed contents (transient)',
                helperMaxLines: 3,
                helperText: 'Each side: 16 KiB UTF-8 / 500 lines. Oversized input is refused, never truncated.',
              ),
              onChanged: (value) {
                if (mounted &&
                    identical(owner, c) &&
                    revision == _draftRevision &&
                    identical(owner.proposal, proposal) &&
                    value != _replacement.text) {
                  _draftRevision++;
                  owner.invalidateDraft();
                }
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: owner.canSave && proposal != null
                      ? () => _save(owner, proposal, revision)
                      : null,
                  child: const Text('Save comparison locally'),
                ),
                OutlinedButton(
                  onPressed: saved != null
                      ? _currentAction(() => setState(() => _showSaved = true))
                      : null,
                  child: const Text('Open saved comparison'),
                ),
                FilledButton(
                  onPressed: c.canPreview
                      ? _currentAction(() => _preview(owner))
                      : null,
                  child: const Text('Preview read-only diff'),
                ),
                if (c.stopAction case final stop?)
                  OutlinedButton(
                    onPressed: stop,
                    child: const Text('Stop comparison'),
                  ),
                OutlinedButton(
                  onPressed: _currentAction(owner.load),
                  child: const Text('Reload plan and saved comparison'),
                ),
              ],
            ),
            if (c.busy) const LinearProgressIndicator(),
            if (c.historyError != null) Text(c.historyError!),
            if (_showSaved && saved != null) ..._history(saved),
            if (c.error != null)
              Text(
                c.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (proposal != null) ...[
              const Divider(),
              Text(
                c.stale
                    ? 'Previous comparison — stale'
                    : 'Captured comparison — unverified',
              ),
              const Text(
                'Historical captured bytes and app inputs only. This is not current-disk verification, an apply patch or execution approval.',
              ),
              SelectableText('File: ${proposal.source.source.path}'),
              SelectableText('Plan SHA-256: ${proposal.planDigest}'),
              SelectableText(
                'Before: ${proposal.source.source.byteLength} bytes; mode ${proposal.source.mode}; blob ${proposal.source.gitBlob}',
              ),
              SelectableText('After: ${proposal.afterByteLength} bytes'),
              SelectableText(
                'Before SHA-256: ${proposal.source.source.digest}',
              ),
              SelectableText('After SHA-256: ${proposal.afterHash}'),
              SelectableText('Proposal SHA-256: ${proposal.digest}'),
              SourceDiffView(diff: proposal.diff),
            ],
          ],
        ),
      );
    },
  );
}
