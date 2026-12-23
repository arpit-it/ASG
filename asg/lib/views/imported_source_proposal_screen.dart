// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_source_proposal_controller.dart';
import '../models/imported_source_proposal.dart';
import '../models/imported_source_proposal_record.dart';
import 'source_diff_view.dart';

class ImportedSourceProposalScreen extends StatefulWidget {
  const ImportedSourceProposalScreen({
    super.key,
    required this.controller,
    this.onBaseline,
    this.onCommitComparison,
  });
  final ImportedSourceProposalController controller;
  final ValueChanged<ImportedSourceProposalRecord>? onBaseline;
  final ValueChanged<ImportedSourceProposalRecord>? onCommitComparison;
  @override
  State<ImportedSourceProposalScreen> createState() =>
      _ImportedSourceProposalScreenState();
}

class _ImportedSourceProposalScreenState
    extends State<ImportedSourceProposalScreen> {
  final _replacement = TextEditingController();
  late String _path, _lastReplacement;
  int _draftRevision = 0;
  final _drafts = <String, TextEditingValue>{};
  bool _showSaved = false;
  ImportedSourceProposalController get c => widget.controller;
  void _reset() {
    _drafts.clear();
    _showSaved = c.historyOnly;
    _path = c.context?.files.first.path ?? '';
    _lastReplacement = c.context?.files.first.text ?? '';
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
  void didUpdateWidget(covariant ImportedSourceProposalScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      _reset();
    }
  }

  @override
  void dispose() {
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

  bool _showing(ImportedSourceProposalController owner) =>
      mounted &&
      identical(owner, c) &&
      !owner.isDisposed &&
      _currentRoute(context);

  void _answer(BuildContext dialog, bool agreed) {
    if (_currentRoute(dialog)) Navigator.pop(dialog, agreed);
  }

  Future<void> _preview(ImportedSourceProposalController owner) async {
    if (!_showing(owner)) return;
    final revision = _draftRevision;
    await owner.preview(_path, _replacement.text);
    if (mounted && identical(owner, c) && revision != _draftRevision) {
      owner.invalidateDraft();
    }
  }

  Future<void> _save(
    ImportedSourceProposalController owner,
    ImportedSourceProposal proposal,
    int revision,
  ) async {
    bool current() =>
        _showing(owner) &&
        revision == _draftRevision &&
        identical(owner.proposal, proposal) &&
        proposal.source.path == _path &&
        proposal.replacement == _replacement.text;
    if (!current() || !owner.canSave) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save comparison locally?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('Target: ${proposal.source.path}'),
            SelectableText('Proposal SHA-256: ${proposal.digest}'),
            const Text(
              'This stores the captured source text, full reviewed plan and proposed replacement in app records, replacing the previous saved comparison for this folder. The complete saved record must fit 256 KiB; oversized records are refused without truncation. It does not change source files or grant current approval, model sharing or execution permission.',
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

  VoidCallback? _savedAction(
    ImportedSourceProposalRecord saved,
    ValueChanged<ImportedSourceProposalRecord>? Function() handler,
  ) {
    final owner = c;
    final open = handler();
    if (open == null || owner.busy) return null;
    return () {
      if (_showing(owner) &&
          !owner.busy &&
          identical(owner.saved, saved) &&
          identical(open, handler())) {
        open(saved);
      }
    };
  }

  List<Widget> _history(ImportedSourceProposalRecord saved) => [
    const Divider(),
    const Text('Last saved historical comparison — unverified'),
    const Text(
      'Original captured inputs only. Historical plan review is not current approval, disk verification or execution permission.',
    ),
    SelectableText('Saved: ${saved.recordedAt.toIso8601String()}'),
    SelectableText('Historical reviewed plan: ${saved.plan.text}'),
    SelectableText('Historical file: ${saved.proposal.source.path}'),
    SelectableText('Saved comparison SHA-256: ${saved.digest}'),
    SourceDiffView(diff: saved.proposal.diff),
    if (widget.onBaseline != null)
      OutlinedButton(
        onPressed: _savedAction(saved, () => widget.onBaseline),
        child: const Text('Recheck captured files'),
      ),
    if (widget.onCommitComparison != null)
      OutlinedButton(
        onPressed: _savedAction(saved, () => widget.onCommitComparison),
        child: const Text('Compare with a commit'),
      ),
  ];

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final owner = c, revision = _draftRevision;
      final proposal = owner.proposal, saved = owner.saved;
      if (c.historyOnly) {
        return Scaffold(
          appBar: AppBar(title: const Text('Saved source comparison')),
          body: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const Text(
                'Read saved historical app records only. No source files, models or commands are accessed. Historical review does not grant current approval.',
              ),
              SelectableText('Folder: ${c.root}'),
              OutlinedButton(
                onPressed: c.busy ? null : c.load,
                child: const Text('Reload saved comparison'),
              ),
              if (c.busy) const LinearProgressIndicator(),
              if (c.historyError != null) Text(c.historyError!),
              if (!c.busy && saved == null && c.historyError == null)
                const Text('No saved source comparison for this folder.'),
              if (saved != null) ..._history(saved),
            ],
          ),
        );
      }

      return Scaffold(
        appBar: AppBar(title: const Text('Read-only source proposal')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Author proposed replacement contents for one captured file. Drafts stay in this screen while switching files and are discarded when you leave. Preview is transient until you explicitly save it locally. No source files are read or changed, and no model or commands run. A reviewed plan is not write or execution permission.',
            ),
            SelectableText('Folder: ${c.root}'),
            SelectableText('Captured context SHA-256: ${c.context!.digest}'),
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
                  DropdownMenuItem(value: file.path, child: Text(file.path)),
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
                                  .singleWhere((f) => f.path == value)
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
                helperText: '16 KiB UTF-8 / 500 lines. Oversized input is refused, never truncated.',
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
                  onPressed: !c.busy && saved != null
                      ? () => setState(() => _showSaved = true)
                      : null,
                  child: const Text('Open saved comparison'),
                ),
                FilledButton(
                  onPressed: c.canPreview ? () => _preview(owner) : null,
                  child: const Text('Preview read-only diff'),
                ),
                OutlinedButton(
                  onPressed: c.busy ? null : c.load,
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
              SelectableText('File: ${proposal.source.path}'),
              SelectableText('Plan SHA-256: ${proposal.planDigest}'),
              SelectableText('Before SHA-256: ${proposal.source.digest}'),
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
