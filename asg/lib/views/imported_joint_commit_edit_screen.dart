// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_joint_commit_edit_controller.dart';
import '../controllers/imported_joint_commit_edit_comparison_controller.dart';
import '../services/imported_joint_commit_edit_store.dart'
    show ImportedJointCommitEditSelection;
import '../services/imported_joint_commit_edit_comparison_store.dart';
import '../services/imported_joint_commit_edit_comparison_host_factory.dart';
import 'imported_joint_commit_edit_comparison_screen.dart';
import '../models/imported_joint_commit_edit_record.dart';
import '../models/imported_joint_commit_edit_request.dart';
import 'source_diff_view.dart';

class ImportedJointCommitEditScreen extends StatefulWidget {
  const ImportedJointCommitEditScreen({super.key, required this.controller});
  final ImportedJointCommitEditController controller;
  @override
  State<ImportedJointCommitEditScreen> createState() =>
      _ImportedJointCommitEditScreenState();
}

class _ImportedJointCommitEditScreenState
    extends State<ImportedJointCommitEditScreen> {
  final _destination = TextEditingController();
  String _lastDestination = '';
  int _comparisonRevision = 0;
  ImportedJointCommitEditController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    _destination.addListener(_destinationChanged);
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedJointCommitEditScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      _lastDestination = '';
      _destination.clear();
      unawaited(c.load());
    }
  }

  @override
  void dispose() {
    _destination.removeListener(_destinationChanged);
    _destination.dispose();
    c.dispose();
    super.dispose();
  }

  void _destinationChanged() {
    // Include controller writes and picker results, but ignore cursor moves.
    if (_lastDestination == _destination.text) return;
    _lastDestination = _destination.text;
    c.invalidateDraft();
  }

  bool _current(ImportedJointCommitEditController owner, int revision) =>
      mounted &&
      identical(owner, c) &&
      !owner.isDisposed &&
      owner.destinationRevision == revision;

  bool _currentRoute(BuildContext target) =>
      target.mounted && ModalRoute.of(target)?.isCurrent == true;

  void _answer(BuildContext dialog, bool allowed) {
    // A dismissed read can still be mounted over a new creation prompt.
    if (_currentRoute(dialog)) Navigator.pop(dialog, allowed);
  }

  Future<void> _pick(
    ImportedJointCommitEditController owner,
    int revision,
  ) async {
    bool current() => _current(owner, revision) && _currentRoute(context);
    if (!current()) return;
    final value = await owner.pickDestination();
    if (current() && value != null) _destination.text = value;
  }

  Future<void> _review(
    ImportedJointCommitEditController owner,
    ImportedJointCommitEditSelection reviewed,
    int revision,
  ) async {
    bool current() =>
        _current(owner, revision) &&
        _currentRoute(context) &&
        identical(owner.readReview, reviewed) &&
        owner.canReview;
    if (!current()) return;
    final original = owner.originalCopyPath, destination = _destination.text;
    final authorized = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read the complete original copy?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('Source folder: ${owner.root}'),
            SelectableText('Original copy: $original'),
            SelectableText('Trusted Python: ${reviewed.python}'),
            SelectableText(
              'Protected metadata folder: ${reviewed.copyHistory.lastPrepared?.request.metadataRoot}',
            ),
            SelectableText(
              'Protected common folder: ${reviewed.copyHistory.lastPrepared?.request.commonRoot}',
            ),
            SelectableText('Destination parent: $destination'),
            const Text(
              'Read every bounded original-copy file, including nonselected and binary data, directory catalogs and metadata needed to check the protected folders and trusted Python. This read does not create or change files. Limits: 32 KiB per file, 256 KiB total, 2048 files, 128 directories, 16 root-inclusive levels and 128 held descriptors. No repository commands, model sharing or execution. A separate confirmation will be required to create the proposed copy.',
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
            child: const Text('Read original copy'),
          ),
        ],
      ),
    );
    if (authorized == true && current() && _destination.text == destination) {
      await owner.review(
        destination,
        readAuthorized: true,
        expectedReview: reviewed,
      );
    }
  }

  List<Widget> _identity(ImportedJointCommitEditRequest request) => [
    SelectableText('Source folder: ${request.root}'),
    SelectableText('Original copy: ${request.sourceCopy}'),
    SelectableText(
      'Original copy fingerprint: ${request.expectedSourceFingerprint}',
    ),
    SelectableText('Copy history SHA-256: ${request.copyHistoryDigest}'),
    SelectableText('Selected file: ${request.selectedPath} (${request.mode})'),
    SelectableText('Before SHA-256: ${request.beforeHash}'),
    SelectableText('Replacement SHA-256: ${request.afterHash}'),
    SelectableText('Original commit: ${request.commit}'),
    SelectableText('Commit tree: ${request.tree}'),
    SelectableText(
      'Manifest SHA-256: ${request.copyHistory.lastPrepared!.request.manifestDigest} (${request.manifestFiles} files)',
    ),
    SelectableText('Context SHA-256: ${request.saved.proposal.context.digest}'),
    SelectableText(
      'Separately captured document context SHA-256: ${request.saved.proposal.context.documentContextDigest}',
    ),
    SelectableText('Plan SHA-256: ${request.saved.proposal.planDigest}'),
    SelectableText('Proposal SHA-256: ${request.saved.proposal.digest}'),
    SelectableText('Saved proposal SHA-256: ${request.historyDigest}'),
    SelectableText('Destination parent: ${request.destination}'),
    SelectableText('Trusted Python: ${request.python}'),
    SelectableText('Attempt: ${request.attemptId}'),
  ];
  Future<void> _prepare(
    ImportedJointCommitEditController owner,
    ImportedJointCommitEditRequest request,
    int revision,
  ) async {
    bool current() =>
        _current(owner, revision) &&
        _currentRoute(context) &&
        identical(owner.draft, request) &&
        _destination.text == request.destination &&
        owner.canPrepare;
    if (!current()) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Create isolated proposed copy?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._identity(request),
            const Text(
              'Create a fresh private output containing all bounded committed-copy files, including nonselected and binary data, with exactly this one reviewed replacement. The original repository, original copy and earlier outputs are preserved. File executable mode, BOM presence and supported legal header are preserved. Limits: 2048 files, 32 KiB per file, 256 KiB total, 128 directories, 16 root-inclusive levels and 128 held descriptors; unsupported input is refused without truncation. Only bundled command-free readers and the bounded writer run; repository object files, index, refs and commands are not read. No repository-authored commands, builds, tests, model sharing or execution are authorized. App history retains the reviewed replacement, paths and provenance up to 16 attempts / 1 MiB; uncertain outputs remain for inspection.',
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
            child: const Text('Create proposed copy'),
          ),
        ],
      ),
    );
    if (confirmed == true && current()) {
      await owner.prepare(request);
    }
  }

  Future<void> _acknowledge(
    ImportedJointCommitEditController owner,
    ImportedJointCommitEditRecord record,
  ) async {
    bool current() =>
        mounted &&
        identical(owner, c) &&
        !owner.isDisposed &&
        _currentRoute(context) &&
        identical(owner.history, record) &&
        owner.canAcknowledge;
    if (!current()) return;
    var checked = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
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
                  if (_currentRoute(context)) {
                    setLocal(() => checked = value ?? false);
                  }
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
                      if (checked) _answer(context, true);
                    }
                  : null,
              child: const Text('Acknowledge inspection'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && checked && current()) {
      await owner.acknowledge(record, inspectedAndStopped: true);
    }
  }

  VoidCallback? _comparisonEntry(ImportedJointCommitEditRecord history) {
    final owner = c, revision = _comparisonRevision;
    final selected = history.lastPrepared;
    bool current() =>
        mounted &&
        identical(owner, c) &&
        !owner.isDisposed &&
        identical(owner.history, history) &&
        revision == _comparisonRevision &&
        !owner.busy &&
        !owner.cleanupUncertain;

    if (selected == null || history.needsRecovery || !current()) return null;
    return () {
      // A second activation can arrive before the pushed page builds.
      if (!current() || !_currentRoute(context)) return;
      if (owner.workerBlocked) {
        // Foreign leases can change without notifying this screen. Retire this
        // tap and let a fresh one check again after the worker finishes.
        setState(() => _comparisonRevision++);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Wait for the active worker to finish, then retry the comparison.',
            ),
          ),
        );
        return;
      }
      final controller = ImportedJointCommitEditComparisonController(
        root: owner.root,
        selectedAttemptId: selected.request.attemptId,
        expectedEditHistoryDigest: history.digest,
        store: ImportedJointCommitEditComparisonStore(owner.store.records),
        host: createImportedJointCommitEditComparisonHost(),
      );
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              ImportedJointCommitEditComparisonScreen(controller: controller),
        ),
      );
    };
  }

  List<Widget> _history(ImportedJointCommitEditRecord history) => [
    Text(
      'Retained copy attempts: ${history.attempts.length} / ${ImportedJointCommitEditRecord.attemptLimit}',
    ),
    if (history.attempts.isEmpty)
      const Text('No saved proposed-copy attempts for this folder.'),
    if (history.lastPrepared case final saved?) ...[
      OutlinedButton(
        onPressed: _comparisonEntry(history),
        child: const Text('Review joint original and proposed copies'),
      ),
      const Divider(),
      const Text('Last durably confirmed proposed copy — historical'),
      const Text(
        'A saved path and fingerprint do not verify current disk contents or grant execution permission. Recheck before any later operation.',
      ),
      SelectableText('Copy path: ${saved.observation!.copyPath}'),
      SelectableText(
        'Whole-copy fingerprint: ${saved.observation!.fingerprint}',
      ),
      SelectableText('Original commit: ${saved.request.commit}'),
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
                  if (attempt.phase != ImportedJointCommitEditPhase.prepared)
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
      final owner = c,
          revision = c.destinationRevision,
          reviewed = c.readReview;
      final history = c.history, draft = c.draft, proposal = c.currentProposal;
      return Scaffold(
        appBar: AppBar(
          title: Text(
            c.historyOnly
                ? 'Saved linked proposed-copy history'
                : 'Prepare linked isolated proposed copy',
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Review the current approved replacement against a fresh full read of the saved original copy. Creation writes only a separately isolated proposed copy after confirmation; it grants no build, repository-command, model-sharing or execution permission. Original working files and conflicts remain unknown.',
            ),
            SelectableText('Source folder: ${c.root}'),
            if (!c.host.supported)
              const Text(
                'Preparing proposed copies is unavailable on this platform. Saved history remains readable.',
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
                  'Current saved proposal commit: ${proposal.proposal.context.commit}',
                ),
                SelectableText(
                  'Current reviewed plan: ${proposal.proposal.plan.text}',
                ),
                SourceDiffView(diff: proposal.proposal.diff),
              ],
              TextField(
                controller: _destination,
                enabled: !c.busy && c.host.supported,
                onChanged: (value) {
                  // A queued edit can arrive after the field changed again.
                  // The listener already handled the currently displayed text.
                  if (_current(owner, revision) &&
                      identical(owner.readReview, reviewed) &&
                      value != _destination.text) {
                    owner.invalidateDraft();
                  }
                },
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
                    onPressed: c.canPick ? () => _pick(owner, revision) : null,
                    child: const Text('Choose folder'),
                  ),
                  FilledButton(
                    onPressed: c.canReview && reviewed != null
                        ? () => _review(owner, reviewed, revision)
                        : null,
                    child: const Text('Review proposed copy'),
                  ),
                  FilledButton(
                    onPressed: c.canPrepare && draft != null
                        ? () => _prepare(owner, draft, revision)
                        : null,
                    child: const Text('Prepare proposed copy'),
                  ),
                ],
              ),
              if (draft != null) ...[
                const Divider(),
                Text(
                  c.stale
                      ? 'Previous proposed-copy review — stale'
                      : 'Reviewed proposed-copy intent',
                ),
                ..._identity(draft),
              ],
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: c.busy ? null : c.load,
                  child: const Text('Reload proposal inputs and history'),
                ),
                if (c.stopAction case final stop?)
                  FilledButton(
                    onPressed: stop,
                    child: Text(c.reviewing ? 'Stop review' : 'Stop copy'),
                  ),
                if (history != null && owner.canAcknowledge)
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
                    ImportedJointCommitEditRecord.attemptLimit)
              const Text(
                'Copy history limit reached. Retained attempts and outputs have not been removed.',
              ),
            if (c.reported case final receipt?)
              if (draft != null &&
                  receipt.requestDigest == draft.digest &&
                  history?.latest?.phase !=
                      ImportedJointCommitEditPhase.prepared) ...[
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
