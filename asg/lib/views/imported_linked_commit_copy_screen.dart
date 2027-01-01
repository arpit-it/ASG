// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import '../controllers/imported_linked_commit_edit_controller.dart';
import '../services/imported_linked_commit_edit_store.dart';
import '../services/imported_linked_commit_edit_host_factory.dart';
import 'imported_linked_commit_edit_route.dart';

import 'package:flutter/material.dart';

import '../controllers/imported_linked_commit_copy_recheck_controller.dart';
import '../services/imported_linked_commit_copy_recheck_store.dart';
import '../services/imported_linked_commit_copy_recheck_host_factory.dart';
import 'imported_linked_commit_copy_recheck_screen.dart';

import '../controllers/imported_linked_commit_copy_controller.dart';
import '../models/imported_linked_commit_copy_record.dart';
import '../models/imported_linked_commit_copy_request.dart';
import 'workspace_prompt.dart';

class ImportedLinkedCommitCopyScreen extends StatefulWidget {
  const ImportedLinkedCommitCopyScreen({super.key, required this.controller});
  final ImportedLinkedCommitCopyController controller;
  @override
  State<ImportedLinkedCommitCopyScreen> createState() =>
      _ImportedLinkedCommitCopyScreenState();
}

class _ImportedLinkedCommitCopyScreenState
    extends State<ImportedLinkedCommitCopyScreen> {
  final _prompt = WorkspacePrompt();
  final _destination = TextEditingController();
  String _lastDestination = '';
  int _fieldRevision = 0;
  int _actionRevision = 0;

  // A failed reload can leave both history and the current draft unchanged.
  void _retireActions() => _actionRevision++;

  void _destinationChanged() {
    if (_destination.text == _lastDestination) return;
    _lastDestination = _destination.text;
    _fieldRevision++;
    c.invalidateDraft();
  }

  ImportedLinkedCommitCopyController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    c.addListener(_retireActions);
    _destination.addListener(_destinationChanged);
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedLinkedCommitCopyScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      _prompt.retire();
      old.controller.removeListener(_retireActions);
      old.controller.dispose();
      c.addListener(_retireActions);
      _lastDestination = '';
      _destination.clear();
      unawaited(c.load());
    }
  }

  @override
  void dispose() {
    _prompt.retire();
    c.removeListener(_retireActions);
    _destination.dispose();
    c.dispose();
    super.dispose();
  }

  List<Widget> _identity(ImportedLinkedCommitCopyRequest request) => [
    SelectableText('Source folder: ${request.root}'),
    SelectableText('Private metadata: ${request.metadataRoot}'),
    SelectableText('Common metadata: ${request.commonRoot}'),
    SelectableText('Source read SHA-256: ${request.sourceRequestDigest}'),
    SelectableText('Source record SHA-256: ${request.sourceRecordDigest}'),
    SelectableText('Original commit: ${request.commit}'),
    SelectableText('Commit tree: ${request.tree}'),
    SelectableText(
      'Manifest SHA-256: ${request.manifestDigest} (${request.manifestFiles} files)',
    ),
    SelectableText('Context SHA-256: ${request.contextDigest}'),
    SelectableText('Plan SHA-256: ${request.planDigest}'),
    SelectableText('Proposal SHA-256: ${request.proposalDigest}'),
    SelectableText('Saved proposal SHA-256: ${request.historyDigest}'),
    SelectableText('Destination parent: ${request.destination}'),
    SelectableText('Trusted Python: ${request.python}'),
    SelectableText('Attempt: ${request.attemptId}'),
  ];

  bool _showing(ImportedLinkedCommitCopyController owner) =>
      mounted &&
      identical(owner, c) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  bool _dialogCurrent(BuildContext dialog) =>
      dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true;

  void _answer(BuildContext dialog, bool confirmed) {
    if (_dialogCurrent(dialog)) Navigator.pop(dialog, confirmed);
  }

  Future<void> _prepare(
    ImportedLinkedCommitCopyController owner,
    ImportedLinkedCommitCopyRequest request,
  ) async {
    bool current() => _showing(owner) && identical(owner.draft, request);
    if (!current() || !owner.canPrepare) return;
    final confirmed = await _prompt.show<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Create original commit copy?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._identity(request),
            const Text(
              'Create a fresh private run in this existing parent folder containing all original committed files, including nonselected and binary files. The proposed replacement is NOT applied. Limits: 32 KiB per blob, 70 acquired objects, 256 KiB expanded objects and 256 KiB materialized files, 2048 files, 128 directories, depth 16 and 128 owned descriptors; unsupported input is refused without truncation. Source files, index, refs and existing outputs are preserved. Only bundled command-free object readers and a bounded writer run. No repository-authored commands, builds, model sharing or execution are authorized. App history retains the full saved comparison, source text, plan, replacement and copy provenance for each attempt, up to 16 attempts / 512 KiB. Space for the receipt is reserved before copying; oversized history is refused without deleting older attempts. Uncertain runs are retained for inspection.',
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
            child: const Text('Create copy'),
          ),
        ],
      ),
    );
    if (confirmed == true && current()) {
      await owner.prepare(request, stillCurrent: current);
    }
  }

  Future<void> _acknowledge(
    ImportedLinkedCommitCopyController owner,
    ImportedLinkedCommitCopyRecord record,
  ) async {
    bool current() =>
        _showing(owner) &&
        identical(owner.history, record) &&
        owner.canAcknowledge;
    if (!current()) return;
    var checked = false;
    var revision = 0;
    final confirmed = await _prompt.show<bool>(
      context,
      (context) => StatefulBuilder(
        builder: (context, setLocal) {
          final displayed = revision;
          bool active() => displayed == revision && _dialogCurrent(context);
          return AlertDialog(
            title: const Text('Confirm recovery inspection'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'An earlier copy may have created files even if its result was lost. Inspect this destination and establish that the previous worker has stopped. A newly opened app cannot prove old process ownership. Do not terminate a process using only a saved PID. This acknowledgement never replays a copy or promotes an uncertain receipt.',
                ),
                if (record.latest != null) ..._identity(record.latest!.request),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: checked,
                  onChanged: (value) {
                    if (!active()) return;
                    setLocal(() {
                      checked = value ?? false;
                      revision++;
                    });
                  },
                  title: const Text(
                    'I inspected the destination and confirmed the previous copy worker has stopped.',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => _answer(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: checked
                    ? () {
                        if (active() && checked) _answer(context, true);
                      }
                    : null,
                child: const Text('Acknowledge inspection'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed == true && checked && current()) {
      await owner.acknowledge(record, inspectedAndStopped: true);
    }
  }

  VoidCallback? _historyAction(
    ImportedLinkedCommitCopyRecord history,
    void Function(
      ImportedLinkedCommitCopyController,
      ImportedLinkedCommitCopyRecord,
    )
    open,
  ) {
    final owner = c;
    final revision = _actionRevision;
    if (!owner.canReviewReceipt(history)) return null;
    return () {
      if (!_showing(owner) ||
          revision != _actionRevision ||
          !owner.canReviewReceipt(history)) {
        return;
      }
      open(owner, history);
    };
  }

  void _openEdit(
    ImportedLinkedCommitCopyController owner,
    ImportedLinkedCommitCopyRecord history,
  ) {
    openLinkedCommitEdit(
      context,
      ImportedLinkedCommitEditController(
        root: owner.root,
        inspection: owner.inspection,
        expectedCopyDigest: history.digest,
        store: ImportedLinkedCommitEditStore(owner.store.records),
        host: createImportedLinkedCommitEditHost(),
        reader: createImportedLinkedCommitCopyRecheckHost(),
      ),
    );
  }

  void _openRecheck(
    ImportedLinkedCommitCopyController owner,
    ImportedLinkedCommitCopyRecord history,
  ) {
    final controller = ImportedLinkedCommitCopyRecheckController(
      root: owner.root,
      expectedHistoryDigest: history.digest,
      store: ImportedLinkedCommitCopyRecheckStore(owner.store.records),
      host: createImportedLinkedCommitCopyRecheckHost(),
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ImportedLinkedCommitCopyRecheckScreen(controller: controller),
      ),
    );
  }

  List<Widget> _history(ImportedLinkedCommitCopyRecord history) => [
    Text(
      'Retained copy attempts: ${history.attempts.length} / ${ImportedLinkedCommitCopyRecord.attemptLimit}',
    ),
    if (history.attempts.isEmpty)
      const Text('No saved baseline-copy attempts for this folder.'),
    if (history.lastPrepared case final saved?) ...[
      const Divider(),
      const Text('Last durably confirmed original copy — historical'),
      const Text(
        'A saved path and fingerprint do not verify current disk contents or grant execution permission. Recheck before any later operation.',
      ),
      SelectableText('Copy path: ${saved.observation!.copyPath}'),
      SelectableText(
        'Whole-copy fingerprint: ${saved.observation!.fingerprint}',
      ),
      SelectableText('Original commit: ${saved.request.commit}'),
      OutlinedButton(
        onPressed: _historyAction(history, _openRecheck),
        child: const Text('Review this saved copy for a read-only recheck'),
      ),
      OutlinedButton(
        onPressed: _historyAction(history, _openEdit),
        child: Text(
          c.historyOnly
              ? 'Open linked proposed-copy history'
              : 'Review a separate linked proposed copy',
        ),
      ),
    ],
    for (final attempt in history.attempts.reversed)
      ExpansionTile(
        key: ValueKey(attempt.request.attemptId),
        title: Text(
          'Copy attempt: ${attempt.phase.name}${attempt.acknowledgedAt == null ? '' : ' · inspection acknowledged'}',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ..._identity(attempt.request),
                SelectableText(
                  'Started: ${attempt.startedAt.toIso8601String()}',
                ),
                if (attempt.finishedAt != null)
                  SelectableText(
                    'Recorded finish: ${attempt.finishedAt!.toIso8601String()}',
                  ),
                if (attempt.acknowledgedAt != null)
                  SelectableText(
                    'Inspection acknowledged: ${attempt.acknowledgedAt!.toIso8601String()}',
                  ),
                if (attempt.observation case final result?) ...[
                  Text(
                    'Receipt status: ${result.status.name}; ${result.reason ?? 'original copy observed'}',
                  ),
                  if (result.runName != null)
                    SelectableText(
                      'Reported run for inspection: ${result.reportedRun(attempt.request)}',
                    ),
                  if (result.fingerprint != null)
                    SelectableText(
                      'Observed fingerprint: ${result.fingerprint}',
                    ),
                  if (attempt.phase != ImportedLinkedCommitCopyPhase.prepared)
                    const Text(
                      'Recovery evidence only. This receipt was not promoted to confirmed success.',
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
  ];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final owner = c;
      final history = owner.history,
          draft = owner.draft,
          proposal = owner.currentProposal;
      // Destination edits can leave the draft unchanged, including null.
      final revision = _fieldRevision;
      final action = _actionRevision;
      bool currentDraft() => _showing(owner) && identical(owner.draft, draft);
      bool currentField() => currentDraft() && revision == _fieldRevision;
      bool canStart() => action == _actionRevision && currentField();

      Future<void> reload() async {
        if (canStart() && identical(owner.history, history)) {
          await owner.load();
        }
      }

      Future<void> pick() async {
        if (!canStart() || !owner.canPick) return;
        // The picker itself notifies while running. Its result still belongs
        // to the same visible field unless that field or its owner changed.
        final value = await owner.pickDestination();
        if (value != null && currentField()) {
          _destination.text = value;
        }
      }

      Future<void> review() async {
        if (canStart() && owner.canReview) {
          await owner.review(_destination.text);
        }
      }

      return Scaffold(
        appBar: AppBar(
          title: Text(
            c.historyOnly
                ? 'Saved linked baseline-copy history'
                : 'Prepare linked original-baseline copy',
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Prepare the original committed baseline in a fresh private output. This does not apply the proposed edit or grant build, repository-command, model-sharing or execution permission. Working files and conflicts remain unknown.',
            ),
            SelectableText('Source folder: ${c.root}'),
            if (!c.host.supported)
              const Text(
                'Preparing baseline copies is unavailable on this platform. Saved history remains readable.',
              ),
            if (c.busy) const LinearProgressIndicator(),
            if (c.error != null) SelectableText(c.error!),
            if (c.workerBlocked)
              const Text(
                'Another source worker owns cleanup. Wait for confirmed cleanup or reconcile that worker before preparing a copy.',
              ),
            if (c.cleanupUncertain)
              const Text(
                'Worker cleanup is unconfirmed. Shared ownership is retained; reconcile the worker before reopening.',
              ),
            if (!c.historyOnly) ...[
              if (proposal != null) ...[
                SelectableText(
                  'Current saved original commit: ${proposal.context.commit}',
                ),
                SelectableText('Current reviewed plan: ${proposal.plan.text}'),
              ],
              TextField(
                controller: _destination,
                enabled: !c.busy && c.host.supported,
                decoration: const InputDecoration(
                  labelText: 'Existing destination folder',
                  helperText: 'Paste its full path. A fresh private run is created here.',
                  helperMaxLines: 3,
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: owner.canPick ? pick : null,
                    child: const Text('Choose folder'),
                  ),
                  if (owner.stopAction case final stop? when owner.reviewing)
                    FilledButton(
                      onPressed: stop,
                      child: const Text('Stop review'),
                    )
                  else
                    FilledButton(
                      onPressed: owner.canReview ? review : null,
                      child: const Text('Review original copy'),
                    ),
                  FilledButton(
                    onPressed: owner.canPrepare && draft != null
                        ? () => _prepare(owner, draft)
                        : null,
                    child: const Text('Prepare original copy'),
                  ),
                ],
              ),
              if (draft != null) ...[
                const Divider(),
                Text(
                  c.stale
                      ? 'Previous copy review — stale'
                      : 'Reviewed original-copy intent',
                ),
                ..._identity(draft),
              ],
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: owner.busy ? null : reload,
                  child: const Text('Reload copy inputs and history'),
                ),
                if (owner.stopAction case final stop? when !owner.reviewing)
                  FilledButton(
                    onPressed: stop,
                    child: Text(owner.reloading ? 'Stop reload' : 'Stop copy'),
                  ),
                if (owner.canAcknowledge && history != null)
                  OutlinedButton(
                    onPressed: () => _acknowledge(owner, history),
                    child: const Text('Confirm recovery inspection'),
                  ),
              ],
            ),
            if (history?.needsRecovery ?? false)
              const Text(
                'An unresolved attempt blocks new copies. Inspect its destination and confirm the old worker stopped before acknowledging recovery.',
              ),
            if (history != null &&
                history.attempts.length >=
                    ImportedLinkedCommitCopyRecord.attemptLimit)
              const Text(
                'Copy history limit reached. Retained attempts and outputs have not been removed.',
              ),
            if (c.reported case final receipt?)
              if (draft != null &&
                  receipt.requestDigest == draft.digest &&
                  history?.latest?.phase !=
                      ImportedLinkedCommitCopyPhase.prepared) ...[
                const Text(
                  'Receipt awaiting durable confirmation — recovery evidence only.',
                ),
                if (receipt.runName != null)
                  SelectableText('Reported run: ${receipt.reportedRun(draft)}'),
              ],
            if (history != null) ..._history(history),
          ],
        ),
      );
    },
  );
}
