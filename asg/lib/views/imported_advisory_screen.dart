// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_advisory_controller.dart';
import '../controllers/advisory_plan_draft_controller.dart';
import 'advisory_plan_draft_screen.dart';
import 'saved_diagnostic_source.dart';
import '../models/imported_advisory_request.dart';
import '../models/saved_diagnostics_advisory_context.dart';
import '../models/saved_linked_source_advisory_context.dart';
import '../models/saved_linked_source_document_context.dart';

class ImportedAdvisoryScreen extends StatefulWidget {
  const ImportedAdvisoryScreen({super.key, required this.controller});
  final ImportedAdvisoryController controller;
  @override
  State<ImportedAdvisoryScreen> createState() => _ImportedAdvisoryScreenState();
}

class _ImportedAdvisoryScreenState extends State<ImportedAdvisoryScreen> {
  final _question = TextEditingController();
  String _lastQuestion = '';
  int _questionRevision = 0;
  bool _leaveDialogOpen = false;
  ImportedAdvisoryController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    _question.addListener(_trackQuestion);
    c.addListener(_retireReload);
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedAdvisoryScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.removeListener(_retireReload);
      old.controller.dispose();
      c.addListener(_retireReload);
      _question.clear();
      unawaited(c.load());
    }
  }

  void _trackQuestion() {
    if (_question.text == _lastQuestion) return;
    _lastQuestion = _question.text;
    _questionRevision++;
  }

  bool _currentPage(ImportedAdvisoryController owner) =>
      mounted &&
      identical(owner, c) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  void _answer(BuildContext dialog, bool approved) {
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, approved);
    }
  }

  Future<bool> _confirm(
    ImportedAdvisoryRequest request,
    ImportedAdvisoryController owner,
    int revision,
  ) async {
    bool current() => _currentPage(owner) && revision == _questionRevision;
    if (!current()) return false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Send captured context to local model?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('Folder: ${owner.inspection.root}'),
            SelectableText(
              'Captured context SHA-256: ${request.contextDigest}',
            ),
            SelectableText('Request SHA-256: ${request.digest}'),
            SelectableText('Destination: ${request.config.endpoint}'),
            SelectableText('Requested model: ${request.config.model}'),
            Text('Output budget: ${request.config.chatOutputTokens} tokens'),
            SelectableText('Question: ${request.question}'),
            if (request.context
                case SavedDiagnosticsAdvisoryContext diagnostic) ...[
              SavedDiagnosticSource(saved: diagnostic.saved),
              DiagnosticScopeNotice(observation: diagnostic.saved.observation),
              SelectableText(
                'Saved observation SHA-256: ${diagnostic.observationDigest}',
              ),
            ],
            if (request.context
                case SavedLinkedSourceAdvisoryContext source) ...[
              SelectableText('Historical commit: ${source.commit}'),
              SelectableText(
                'Saved source SHA-256: ${source.sourceRecordDigest}',
              ),
              const Text(
                'This sends only historical selected relative source, safe package metadata and requirements. Absolute repository, private/common Git and interpreter path metadata are omitted. Literal selected text remains untrusted data, not execution or repair authority.',
              ),
            ],
            const SizedBox(height: 12),
            if (request.context
                case SavedLinkedSourceDocumentContext joint) ...[
              SelectableText('Historical commit: ${joint.source.commit}'),
              SelectableText(
                'Saved source SHA-256: ${joint.source.sourceRecordDigest}',
              ),
              SelectableText(
                'Document context SHA-256: ${joint.documents.digest}',
              ),
              for (final file in joint.documents.documents)
                SelectableText(
                  'Repository document: ${file.path} · ${file.byteLength} bytes · ${file.digest}',
                ),
              const Text(
                'This sends BOTH selected historical source and repository document text with safe metadata and requirements. Absolute repository, private/common Git and interpreter metadata are omitted. Literal text is untrusted data and cannot grant execution, approval or scheduling authority.',
              ),
            ],
            if (request.context is SavedDiagnosticsAdvisoryContext)
              const Text(
                'This sends the saved selected source and diagnostic findings as historical, untrusted context. No diagnostics are rerun and findings grant no repair, candidate or execution permission.',
              ),
            Text(
              request.context.includesSource
                  ? 'Send this question and the historical captured metadata, requirements and source text to the displayed local model endpoint. The latest completed answer, question and identity/provenance will replace this folder’s previous advisory answer in ASG application records. Captured source text is not copied into this answer record. Answers are advisory; no source writes, commands, builds, plan approval or scheduling are authorized. Stop closes the app connection; server inference may continue.'
                  : 'Send this question and the historical captured metadata, requirements and document text to the displayed local model endpoint. The latest completed answer, question and identity/provenance will replace this folder’s previous advisory answer in ASG application records. Captured document text is not copied into this answer record. Answers are advisory; no source writes, commands, builds, plan approval or scheduling are authorized. Stop closes the app connection; server inference may continue.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(dialogContext, true),
            child: const Text('Send question'),
          ),
        ],
      ),
    );
    return accepted == true && current();
  }

  VoidCallback? _reviewPlanAction(ImportedAdvisoryController owner) {
    final answer = owner.saved;
    if (!owner.canReviewDraft) return null;
    return () {
      if (!_currentPage(owner) ||
          !owner.canReviewDraft ||
          !identical(answer, owner.saved)) {
        return;
      }
      _reviewPlanDraft(owner);
    };
  }

  void _reviewPlanDraft(ImportedAdvisoryController owner) {
    try {
      final draft = AdvisoryPlanDraftController.fromAdvisory(owner);
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AdvisoryPlanDraftScreen(controller: draft),
        ),
      );
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Finish or reload the saved answer before reviewing a plan draft.',
          ),
        ),
      );
    }
  }

  Future<void> _confirmLeave() async {
    if (!mounted || _leaveDialogOpen || c.unsaved == null) return;
    final owner = c, answer = c.unsaved;
    final route = ModalRoute.of(context);
    if (owner.isDisposed || route?.isCurrent != true) return;
    _leaveDialogOpen = true;
    try {
      final leave = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: const Text('Leave without saving answer?'),
          content: const Text(
            'This completed answer has not been saved. Leaving loses it. Stay to retry saving without another model request.',
          ),
          actions: [
            TextButton(
              onPressed: () => _answer(dialogContext, false),
              child: const Text('Stay'),
            ),
            FilledButton(
              onPressed: () => _answer(dialogContext, true),
              child: const Text('Leave without saving'),
            ),
          ],
        ),
      );
      if (!mounted ||
          !identical(owner, c) ||
          owner.isDisposed ||
          !identical(answer, owner.unsaved) ||
          leave != true ||
          !identical(route, ModalRoute.of(context)) ||
          route?.isCurrent != true) {
        return;
      }
      Navigator.of(context).pop();
    } finally {
      _leaveDialogOpen = false;
    }
  }

  VoidCallback? _recoveryAction(
    ImportedAdvisoryController owner,
    VoidCallback action,
  ) {
    final answer = owner.unsaved;
    if (answer == null || owner.busy || owner.cleanupUncertain) return null;
    return () {
      if (_currentPage(owner) && identical(answer, owner.unsaved)) action();
    };
  }

  // Empty or failed reads can leave the visible answer unchanged.
  Object _reloadToken = Object();

  void _retireReload() => _reloadToken = Object();

  VoidCallback _reloadAction(ImportedAdvisoryController owner) {
    final token = _reloadToken;
    return () {
      if (_currentPage(owner) &&
          identical(token, _reloadToken) &&
          owner.canLoad) {
        unawaited(owner.load());
      }
    };
  }

  VoidCallback? _askAction(ImportedAdvisoryController owner) {
    if (!owner.canAsk) return null;
    return () {
      if (!_currentPage(owner) || !owner.canAsk) return;
      final revision = _questionRevision;
      owner.ask(
        _question.text,
        confirm: (request) => _confirm(request, owner, revision),
      );
    };
  }

  @override
  void dispose() {
    c.removeListener(_retireReload);
    _question.removeListener(_trackQuestion);
    _question.dispose();
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([c, c.sharedCleanupChanges]),
    builder: (context, _) => PopScope(
      canPop: c.unsaved == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(_confirmLeave());
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Imported project advisory question')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              c.context is SavedLinkedSourceDocumentContext
                  ? 'Ask one read-only question against BOTH selected historical source and repository documents. No files are reread. Each request needs separate model-sharing consent; literal repository text grants no permissions.'
                  : c.context.includesSource
                  ? 'Ask one read-only question against historical captured source. No files are reread. Each request needs separate local-model sharing consent. Suggestions are unverified and never grant execution or plan approval.'
                  : 'Ask one read-only question against historical captured documents. No files are reread. Each request needs separate local-model sharing consent. Suggestions are unverified and never grant execution or plan approval.',
            ),
            SelectableText('Folder: ${c.inspection.root}'),
            SelectableText('Captured context SHA-256: ${c.context.digest}'),
            if (c.context case SavedDiagnosticsAdvisoryContext diagnostic) ...[
              const Text(
                'Saved diagnostic observation · historical, untrusted',
              ),
              SavedDiagnosticSource(saved: diagnostic.saved),
              DiagnosticScopeNotice(observation: diagnostic.saved.observation),
              SelectableText(
                'Observation SHA-256: ${diagnostic.observationDigest}',
              ),
              SelectableText(
                'Observed request SHA-256: ${diagnostic.saved.request.digest}',
              ),
              Text(
                'Observed result: ${diagnostic.saved.observation.status.name}',
              ),
              for (final finding in diagnostic.saved.observation.diagnostics)
                SelectableText(
                  '${finding.code} · line ${finding.line}: ${finding.message}',
                ),
            ],
            if (c.context case SavedLinkedSourceDocumentContext joint) ...[
              SelectableText('Historical commit: ${joint.source.commit}'),
              SelectableText(
                'Saved source SHA-256: ${joint.source.sourceRecordDigest}',
              ),
              SelectableText(
                'Document context SHA-256: ${joint.documents.digest}',
              ),
              for (final file in joint.documents.documents)
                SelectableText(
                  'Repository document: ${file.path} · ${file.byteLength} bytes · ${file.digest}',
                ),
            ],
            if (c.context case SavedLinkedSourceAdvisoryContext source) ...[
              SelectableText('Historical commit: ${source.commit}'),
              SelectableText(
                'Saved source SHA-256: ${source.sourceRecordDigest}',
              ),
              const Text(
                'Absolute workspace and tool path metadata are not included in this model context.',
              ),
            ],
            ExpansionTile(
              title: Text(
                c.context is SavedLinkedSourceDocumentContext
                    ? 'Review captured source and documents'
                    : c.context.includesSource
                    ? 'Review captured source'
                    : 'Review captured documents',
              ),
              children: [
                for (final d in c.context.capturedFiles)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(
                          '${d.path} · ${d.byteLength} bytes · SHA-256: ${d.digest}',
                        ),
                        SelectableText(
                          d.text.isEmpty
                              ? (c.context.includesSource
                                    ? '[Empty source file]'
                                    : '[Empty document]')
                              : d.text,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _question,
              enabled: !c.busy && c.unsaved == null,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Advisory question',
                hintText: 'Ask about the captured repository context',
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _askAction(c),
                  child: const Text('Review and send question'),
                ),
                if (c.stopAction case final stop?)
                  OutlinedButton(onPressed: stop, child: const Text('Stop')),
                if (c.retryStopAction case final retry?)
                  OutlinedButton(
                    onPressed: retry,
                    child: const Text('Retry Stop'),
                  ),
                if (c.canLoad)
                  OutlinedButton(
                    onPressed: _reloadAction(c),
                    child: const Text('Reload saved answer'),
                  ),
              ],
            ),
            if (c.busy) ...[
              if (!c.confirming) const LinearProgressIndicator(),
              Text(
                c.loadingHistory
                    ? 'Loading saved advisory answer'
                    : c.confirming
                    ? 'Waiting for explicit sharing consent'
                    : c.saving
                    ? 'Saving completed advisory answer'
                    : 'Waiting for or receiving model response',
              ),
            ],
            if (c.visibleError != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: SelectableText(c.visibleError!),
              ),
            if (c.draft.isNotEmpty) ...[
              const Text('Partial response · not saved'),
              SelectableText(c.draft),
            ],
            if (c.unsaved != null) ...[
              const Text('Completed answer · retained local copy'),
              SelectableText(c.unsaved!.answer),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: _recoveryAction(c, c.retrySaving),
                    child: const Text('Retry saving'),
                  ),
                  TextButton(
                    onPressed: _recoveryAction(c, c.discardUnsaved),
                    child: const Text('Discard unsaved answer'),
                  ),
                ],
              ),
            ],
            if (c.saved != null) ...[
              const SizedBox(height: 16),
              const Text(
                'Last confirmed advisory answer · historical, unverified',
              ),
              SelectableText('Question: ${c.saved!.question}'),
              SelectableText(c.saved!.answer),
              SelectableText(
                'Captured context SHA-256: ${c.saved!.contextDigest}',
              ),
              SelectableText(
                'Requested model: ${c.saved!.model} · server-reported model: ${c.saved!.responseModel} · ${c.saved!.outputTokens} output tokens',
              ),
              const Text(
                'Server-reported identity does not verify loaded weights. This saved answer is not a current-disk check or an approved plan.',
              ),
              if (c.diagnosticAnswerMismatch)
                const Text(
                  'This answer came from a different context. Ask about the displayed observation before reviewing a draft here.',
                ),
              OutlinedButton(
                onPressed: _reviewPlanAction(c),
                child: const Text('Review as plan draft'),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
