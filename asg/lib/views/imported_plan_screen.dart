// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../controllers/imported_plan_controller.dart';
import '../controllers/imported_linked_source_document_plan_controller.dart';
import '../models/saved_linked_source_document_context.dart';

class ImportedPlanScreen extends StatefulWidget {
  const ImportedPlanScreen({
    super.key,
    required this.controller,
    this.onCommittedProposal,
    this.onLinkedProposal,
    this.onJointProposal,
  });
  final ImportedPlanController controller;
  final VoidCallback? onCommittedProposal;
  final VoidCallback? onLinkedProposal;
  final VoidCallback? onJointProposal;
  @override
  State<ImportedPlanScreen> createState() => _ImportedPlanScreenState();
}

class _ImportedPlanScreenState extends State<ImportedPlanScreen> {
  final text = TextEditingController();
  ImportedPlanController get controller => widget.controller;
  bool edited = false;

  // Failed and empty reloads can leave the same plan object in place.
  int _actionRevision = 0;

  void _retireActions() => _actionRevision++;

  VoidCallback? _planAction(
    VoidCallback? action,
    bool Function() eligible, {
    VoidCallback? onUnavailable,
  }) {
    final owner = controller;
    final plan = owner.plan;
    final screen = widget;
    final revision = _actionRevision;
    if (action == null || !eligible()) return null;

    bool current() =>
        mounted &&
        revision == _actionRevision &&
        identical(widget, screen) &&
        identical(controller, owner) &&
        !owner.isDisposed &&
        identical(owner.plan, plan) &&
        ModalRoute.of(context)?.isCurrent == true;

    return () {
      if (!current()) return;
      final available = eligible();
      if (!current()) return;
      if (available) {
        action();
      } else {
        onUnavailable?.call();
      }
    };
  }

  Future<void> load() async {
    final owner = controller;
    final draft = text.text;
    final refreshEditor = !edited || draft == owner.plan?.text;
    await owner.load();
    if (mounted &&
        identical(owner, controller) &&
        owner.error == null &&
        refreshEditor &&
        text.text == draft) {
      edited = false;
      text.text = owner.plan?.text ?? '';
    }
  }

  @override
  void initState() {
    super.initState();
    controller.addListener(_retireActions);
    load();
  }

  @override
  void didUpdateWidget(covariant ImportedPlanScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      oldWidget.controller.removeListener(_retireActions);
      oldWidget.controller.dispose();
      controller.addListener(_retireActions);
      edited = false;
      text.clear();
      load();
    }
  }

  @override
  void dispose() {
    controller.removeListener(_retireActions);
    text.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => PopScope(
      canPop: !controller.busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Imported project plan')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Write a plan against saved requirements and the workspace’s captured metadata. Reload refreshes saved planning data only. Reinspect the folder explicitly to refresh disk metadata. Approval records review consent only; source editing and execution are unavailable and no project files are changed.',
            ),
            SelectableText('Folder: ${controller.root}'),
            if (controller.capturedCommit != null) ...[
              const Text(
                'This plan uses selected immutable commit source. Saving stores that source and provenance locally in ASG application records. Approval is review consent only. Current working files and conflicts remain unknown; workspace package, SDK and runners are not verified for this commit.',
              ),
              SelectableText('Commit: ${controller.capturedCommit!.commit}'),
              SelectableText('Commit tree: ${controller.capturedCommit!.tree}'),
              SelectableText(
                'Manifest SHA-256: ${controller.capturedCommit!.manifestDigest} (${controller.capturedCommit!.manifestFiles} files)',
              ),
            ],
            if (controller.capturedLinkedCommit case final linked?) ...[
              const Text(
                'Historical linked commit source',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const Text(
                'This local plan uses the reviewed immutable source and captured ASG requirements. Saving stores its text and provenance in app records. Package, SDK and runners are historical workspace metadata, not a verified toolchain for this commit. Working files, conflicts and Git state remain unknown. Plan approval grants no model sharing, tool execution, source editing or commit authority.',
              ),
              SelectableText('Explicit commit: ${linked.commit}'),
              SelectableText('Commit tree: ${linked.tree}'),
              SelectableText(
                'Manifest SHA-256: ${linked.manifestDigest} (${linked.manifestFiles} files)',
              ),
              SelectableText(
                'Source record SHA-256: ${linked.sourceRecordDigest}',
              ),
              SelectableText(
                'Source request SHA-256: ${linked.sourceRecord.request.digest}',
              ),
              SelectableText(
                'Private metadata: ${linked.sourceRecord.request.roots.metadataRoot}',
              ),
              SelectableText(
                'Common metadata: ${linked.sourceRecord.request.commonRoot}',
              ),
              Text(
                'Dated HEAD context: ${linked.sourceRecord.request.headObservation.recordedAt.toLocal()}',
              ),
              ExpansionTile(
                title: const Text('Review linked captured source text'),
                children: [
                  for (final file in linked.files)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SelectableText(
                            '${file.source.path} · ${file.source.byteLength} bytes',
                          ),
                          SelectableText('SHA-256: ${file.source.digest}'),
                          SelectableText(
                            file.source.text.isEmpty
                                ? '[Empty source file]'
                                : file.source.text,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            if (controller.capturedContext
                case final SavedLinkedSourceDocumentContext joint) ...[
              const Text(
                'This plan combines historical committed source with separately captured repository documents. Documents are not verified as committed files. Approval is review consent only; no sharing, source changes or execution is authorized. Reopening saved history does not restore document read consent.',
              ),
              SelectableText('Historical commit: ${joint.source.commit}'),
              SelectableText('Joint context SHA-256: ${joint.digest}'),
              ExpansionTile(
                title: const Text('Review historical committed source'),
                children: [
                  for (final file in joint.source.capturedFiles)
                    ListTile(
                      title: SelectableText(file.path),
                      subtitle: SelectableText('${file.digest}\n${file.text}'),
                    ),
                ],
              ),
              ExpansionTile(
                title: const Text(
                  'Review separately captured repository documents',
                ),
                children: [
                  for (final file in joint.documents.capturedFiles)
                    ListTile(
                      title: SelectableText(file.path),
                      subtitle: SelectableText('${file.digest}\n${file.text}'),
                    ),
                ],
              ),
            ],
            if (controller.capturedContext != null &&
                controller.capturedContext
                    is! SavedLinkedSourceDocumentContext &&
                controller.capturedLinkedCommit == null) ...[
              Text(
                controller.capturedContext!.includesSource
                    ? 'This draft uses historical captured source. Saving stores its text and provenance locally in ASG application records. No model sharing, repository writes or execution is authorized. Changed requirements invalidate this capture; return to review and prepare a new context.'
                    : 'This draft uses historical captured documents. Saving stores their text and provenance locally in ASG application records. No model sharing, repository writes or execution is authorized. Changed requirements invalidate this capture; return to review and prepare a new context.',
              ),
              SelectableText(
                'Captured context SHA-256: ${controller.capturedContext!.digest}',
              ),
              ExpansionTile(
                title: Text(
                  controller.capturedContext!.includesSource
                      ? 'Review captured source text'
                      : 'Review captured document text',
                ),
                children: [
                  for (final document
                      in controller.capturedContext!.capturedFiles)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SelectableText(
                            '${document.path} · ${document.byteLength} bytes',
                          ),
                          SelectableText('SHA-256: ${document.digest}'),
                          SelectableText(
                            document.text.isEmpty
                                ? (controller.capturedContext!.includesSource
                                      ? '[Empty source file]'
                                      : '[Empty document]')
                                : document.text,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            if (controller.busy) const LinearProgressIndicator(),
            if (controller.error != null) SelectableText(controller.error!),
            TextField(
              controller: text,
              onChanged: (_) => edited = true,
              enabled: !controller.busy,
              maxLength: 12000,
              minLines: 5,
              maxLines: 12,
              decoration: const InputDecoration(labelText: 'Plan draft'),
            ),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: _planAction(
                      () => controller.saveDraft(text.text),
                      () => !controller.busy,
                    ),
                    child: const Text('Save draft'),
                  ),
                ),
                Expanded(
                  child: TextButton(
                    onPressed: _planAction(load, () => !controller.busy),
                    child: const Text('Reload plan'),
                  ),
                ),
              ],
            ),
            if (widget.onJointProposal != null &&
                controller is ImportedLinkedSourceDocumentPlanController)
              OutlinedButton(
                onPressed: _planAction(
                  widget.onJointProposal,
                  () =>
                      (controller as ImportedLinkedSourceDocumentPlanController)
                          .canReviewJointComparison,
                ),
                child: const Text('Review joint source comparison'),
              ),
            if (widget.onLinkedProposal != null &&
                controller.capturedLinkedCommit != null)
              OutlinedButton(
                onPressed: _planAction(
                  widget.onLinkedProposal,
                  () => controller.canReviewLinkedProposal,
                ),
                child: const Text('Review linked-source comparison'),
              ),
            if (widget.onCommittedProposal != null &&
                controller.capturedLinkedCommit == null)
              OutlinedButton(
                onPressed: _planAction(
                  widget.onCommittedProposal,
                  () => controller.canReviewCommittedProposal,
                ),
                child: const Text('Review committed-source change'),
              ),
            if (controller.plan case final plan?) ...[
              if (controller.approved)
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: text,
                  builder: (_, editor, _) => Text(
                    editor.text == plan.text
                        ? 'Approved for captured planning context'
                        : 'Only the saved plan is approved. Your edits are unsaved.',
                  ),
                )
              else
                Text(
                  controller.current
                      ? 'Saved draft · not approved'
                      : 'Outdated or unavailable context · approval inactive',
                ),
              if (!controller.busy &&
                  controller.error == null &&
                  controller.capturedLinkedCommit != null &&
                  !controller.current)
                const Text(
                  'Review the draft against the newly read source. If the plan changed elsewhere, choose Reload plan first. Choose Save draft to link your draft to this source, then approve it separately.',
                ),
              SelectableText('Saved plan: ${plan.text}'),
              Text('Recorded: ${plan.recordedAt.toLocal()}'),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: _planAction(
                      () => controller.decide(true),
                      () =>
                          !controller.busy &&
                          controller.current &&
                          controller.plan?.approved == false,
                      onUnavailable: controller.reportStaleDecision,
                    ),
                    child: const Text('Approve saved plan'),
                  ),
                  TextButton(
                    onPressed: _planAction(
                      () => controller.decide(false),
                      () =>
                          !controller.busy &&
                          controller.current &&
                          controller.plan?.approved == true,
                      onUnavailable: controller.reportStaleDecision,
                    ),
                    child: const Text('Withdraw approval'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
