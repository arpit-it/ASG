// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/project_source_controller.dart';
import '../controllers/imported_advisory_history_controller.dart';
import '../services/imported_advisory_store.dart';
import 'imported_advisory_history_screen.dart';
import 'imported_joint_commit_proposal_screen.dart';
import '../controllers/imported_joint_commit_proposal_controller.dart';
import '../services/imported_joint_commit_proposal_store.dart';
import '../models/project_source_observation.dart';
import '../models/imported_source_context.dart';
import '../models/project_inspection.dart';
import '../services/record_storage.dart';
import '../services/runtime_setup_store.dart';

class ProjectSourcePanel extends StatefulWidget {
  const ProjectSourcePanel({
    super.key,
    required this.root,
    required this.records,
    this.controller,
    this.inspection,
    this.onAdvisory,
    this.onPlan,
    this.onProposal,
  });
  final String root;
  final RecordStorage records;
  final ProjectSourceController? controller;
  final ProjectInspection? inspection;
  final ValueChanged<ImportedSourceContext>? onAdvisory;
  final ValueChanged<ImportedSourceContext>? onPlan;
  final ValueChanged<ImportedSourceContext>? onProposal;
  @override
  State<ProjectSourcePanel> createState() => _ProjectSourcePanelState();
}

class _ProjectSourcePanelState extends State<ProjectSourcePanel> {
  late ProjectSourceController _controller;
  final _paths = TextEditingController(text: 'lib/main.dart');
  ProjectSourceController _create() =>
      widget.controller?.root == widget.root &&
          widget.controller?.isDisposed == false
      ? widget.controller!
      : ProjectSourceController(
          root: widget.root,
          setupStore: RuntimeSetupStore(widget.records),
        );
  @override
  void initState() {
    super.initState();
    _controller = _create();
    _controller.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant ProjectSourcePanel old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.controller, widget.controller)) {
      _controller.removeListener(_changed);
      _controller.dispose();
      _controller = _create();
      _controller.addListener(_changed);
      _paths.text = 'lib/main.dart';
    }
  }

  Future<bool> _confirm(
    ProjectSourceReadRequest request,
    ProjectSourceController owner,
  ) async {
    if (!mounted || !identical(owner, _controller) || owner.isDisposed) {
      return false;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Confirm source read'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('Folder: ${request.root}'),
            SelectableText(
              'Selected files: ${request.selectedPaths.join(', ')}',
            ),
            SelectableText('Existing Python: ${request.python}'),
            const SizedBox(height: 12),
            const Text(
              'Run the packaged read-only helper for these files only. Up to 4 Dart files, 32 KiB per file and 64 KiB total. No project commands, source writes, text storage or model sharing. Source text grants no permissions.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Read selected source'),
          ),
        ],
      ),
    );
    return mounted &&
        identical(owner, _controller) &&
        !owner.isDisposed &&
        approved == true;
  }

  void _jointHistory() {
    final root = widget.root, records = widget.records;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportedJointCommitProposalScreen(
          controller: ImportedJointCommitProposalController.history(
            root: root,
            store: ImportedJointCommitProposalStore(records),
          ),
        ),
      ),
    );
  }

  Future<void> _plan() async {
    final owner = _controller;
    final inspection = widget.inspection;
    if (inspection == null || widget.onPlan == null) return;
    final prepared = owner.preparePlan(inspection);
    if (prepared == null || !mounted || !identical(owner, _controller)) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Plan with captured source'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('Folder: ${inspection.root}'),
            SelectableText(
              'Selected files: ${prepared.files.map((d) => d.path).join(', ')}',
            ),
            SelectableText('Context SHA-256: ${prepared.digest}'),
            const SizedBox(height: 12),
            const Text(
              'Open a manual plan using the captured source, metadata and current requirements. Saving a draft stores the captured source text and provenance in ASG application storage. No repository files are changed and nothing is sent to a model. Approval records review consent only; execution is unavailable. Captures are historical, not current disk verification.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Open manual plan'),
          ),
        ],
      ),
    );
    if (!mounted ||
        !identical(owner, _controller) ||
        owner.isDisposed ||
        approved != true) {
      return;
    }
    final currentInspection = widget.inspection;
    if (currentInspection == null ||
        !owner.acceptsPreparedPlan(prepared, currentInspection)) {
      return;
    }
    if (!mounted || !identical(owner, _controller) || owner.isDisposed) return;
    widget.onPlan?.call(prepared);
  }

  void _proposal() {
    final owner = _controller, inspection = widget.inspection;
    if (inspection == null || widget.onProposal == null) return;
    final captured = owner.preparePlan(inspection);
    if (captured == null ||
        !mounted ||
        !identical(owner, _controller) ||
        owner.isDisposed) {
      return;
    }
    widget.onProposal?.call(captured);
  }

  void _history() {
    final controller = ImportedAdvisoryHistoryController(
      root: widget.root,
      inspection: widget.inspection,
      store: ImportedAdvisoryStore(widget.records),
    );
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ImportedAdvisoryHistoryScreen(controller: controller),
      ),
    );
  }

  void _advisory() {
    final owner = _controller, inspection = widget.inspection;
    if (inspection == null || widget.onAdvisory == null) return;
    final prepared = owner.prepareAdvisory(inspection);
    if (prepared == null ||
        !mounted ||
        !identical(owner, _controller) ||
        owner.isDisposed) {
      return;
    }
    widget.onAdvisory?.call(prepared);
  }

  Future<void> _read() async {
    final owner = _controller;
    // Preserve literal nonempty lines; validation must reject ambiguous whitespace.
    final selected = _paths.text
        .split('\n')
        .where((line) => line.isNotEmpty)
        .toList();
    await owner.read(selected, confirm: (request) => _confirm(request, owner));
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    _controller.dispose();
    _paths.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final findings = c.findings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Selected source review',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text(
              'Enter 1–4 literal relative .dart paths under lib/ or test/, one per line. No directory scanning. This view does not save captures. Questions require separate sharing consent.',
            ),
            if (!c.supported)
              const Text(
                'Source reads are unavailable on this host. The initial contained reader requires macOS.',
              ),
            TextField(
              controller: _paths,
              enabled: !c.busy,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'Selected source paths',
              ),
              onChanged: (_) => c.invalidateSelection(),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: c.supported && !c.busy && !c.cleanupUncertain
                      ? _read
                      : null,
                  child: const Text('Review selected source'),
                ),
                if (widget.inspection != null && widget.onProposal != null)
                  OutlinedButton(
                    onPressed: c.canPreparePlan ? _proposal : null,
                    child: const Text('Review source proposal'),
                  ),
                if (widget.inspection != null && widget.onPlan != null)
                  OutlinedButton(
                    onPressed: c.canPreparePlan ? _plan : null,
                    child: const Text('Plan with captured source'),
                  ),
                OutlinedButton(
                  onPressed: _history,
                  child: const Text('View saved advisory answer'),
                ),
                OutlinedButton(
                  onPressed: _jointHistory,
                  child: const Text('View saved joint comparison'),
                ),
                if (widget.inspection != null && widget.onAdvisory != null)
                  OutlinedButton(
                    onPressed: c.canPrepareAdvisory ? _advisory : null,
                    child: const Text('Ask about captured source'),
                  ),
                if (c.busy)
                  OutlinedButton(
                    onPressed: c.canStop ? c.cancel : null,
                    child: const Text('Stop source read'),
                  ),
              ],
            ),
            if (c.busy && !c.confirming) const LinearProgressIndicator(),
            if (c.error != null)
              Text(
                c.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (findings != null) ...[
              Text(
                c.stale
                    ? 'Previous source capture — stale'
                    : 'Captured source files',
              ),
              const Text(
                'Point-in-time bytes, not verified source or current disk state. Read again to refresh.',
              ),
              for (final file in findings.files) ...[
                const Divider(),
                SelectableText(file.path),
                SelectableText(
                  '${file.byteLength} bytes · SHA-256 ${file.digest}',
                ),
                SelectableText(
                  file.text.isEmpty ? '[Empty source file]' : file.text,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
