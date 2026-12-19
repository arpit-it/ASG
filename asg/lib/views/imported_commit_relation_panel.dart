// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/imported_commit_relation_controller.dart';
import '../controllers/imported_head_index_controller.dart';
import '../services/imported_commit_relation_host_factory.dart';
import '../services/imported_commit_relation_store.dart';
import '../services/record_storage.dart';

class ImportedCommitRelationPanel extends StatefulWidget {
  const ImportedCommitRelationPanel({
    super.key,
    required this.head,
    required this.records,
    this.controller,
  });
  final ImportedHeadIndexController head;
  final RecordStorage records;
  final ImportedCommitRelationController? controller;
  @override
  State<ImportedCommitRelationPanel> createState() =>
      _ImportedCommitRelationPanelState();
}

class _ImportedCommitRelationPanelState
    extends State<ImportedCommitRelationPanel> {
  late ImportedCommitRelationController controller;
  ImportedCommitRelationController _create() {
    final provided = widget.controller;
    if (provided != null &&
        (provided.isDisposed ||
            !identical(provided.head, widget.head) ||
            !identical(provided.store.records, widget.records))) {
      throw StateError('Matching relationship owner is required.');
    }
    return provided ??
        ImportedCommitRelationController(
          head: widget.head,
          store: ImportedCommitRelationStore(widget.records),
          host: createImportedCommitRelationHost(),
        );
  }

  @override
  void initState() {
    super.initState();
    controller = _create();
  }

  @override
  void didUpdateWidget(covariant ImportedCommitRelationPanel old) {
    super.didUpdateWidget(old);
    if (!identical(old.head, widget.head) ||
        !identical(old.records, widget.records) ||
        !identical(old.controller, widget.controller)) {
      final prior = controller;
      controller = _create();
      if (!identical(prior, controller)) prior.dispose();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  bool _currentPage(ImportedCommitRelationController owner) =>
      mounted &&
      identical(owner, controller) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback? _entry() {
    final owner = controller;
    return owner.canPrepare ? () => _review(owner) : null;
  }

  void _answer(BuildContext dialog, bool agreed) {
    // The dismissed dialog can remain mounted during its exit transition.
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, agreed);
    }
  }

  Future<void> _review(ImportedCommitRelationController owner) async {
    if (!_currentPage(owner)) return;
    final request = await owner.prepare();
    final selected = owner.selection;
    if (request == null ||
        selected == null ||
        !owner.confirming ||
        !identical(selected.request, request)) {
      return;
    }
    if (!mounted || !_currentPage(owner)) {
      await owner.inspect(request, confirmed: false);
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read local commit relationship?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This separate read freshly checks the declared local HEAD/reference and bounded verified commit objects. It does not read working source bodies or index contents, run Git, fetch objects, contact a remote, execute project code or grant source/commit permission.',
              ),
              SelectableText('Folder: ${request.root}'),
              if (!request.directDirectory) ...[
                SelectableText(
                  'Private metadata: ${request.head.linkedRoots!.metadataRoot}',
                ),
                SelectableText('Common metadata: ${request.head.commonRoot}'),
                SelectableText(
                  'Expected declaration digest: ${request.head.linkedAcquisition!.gitfileHash}',
                ),
                SelectableText(
                  'Expected backlink digest: ${request.head.linkedAcquisition!.backlinkHash}',
                ),
              ],
              SelectableText('Interpreter: ${request.python}'),
              SelectableText('Expected local HEAD: ${request.headOid}'),
              SelectableText(
                'Declared reference: ${request.declaredRef ?? 'detached'}',
              ),
              SelectableText('Historical public commit: ${request.publicOid}'),
              Text(
                'Public selection saved: ${selected.publicSelection.selection.selectedAt.toIso8601String()}',
              ),
              const Text(
                'At most 32 distinct commits, 70 objects including delta bases, 256 KiB expanded / 512 KiB encoded, four pack2/index2 pairs and delta depth 32. Missing, merge, unsupported or changed inputs remain unknown. Helper deadline 5 seconds; worker deadline 10 seconds. Descriptor checks are not an OS sandbox. Results are dated view-only evidence; reopening does not restore them or permission. Current remote, whole Git ahead/behind and authentication remain unknown.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Read commit relationship'),
          ),
        ],
      ),
    );
    await owner.inspect(
      request,
      confirmed: agreed == true && _currentPage(owner),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Local commit relationship to historical public selection'),
        const Text(
          'Single-parent object evidence only. Current remote state remains unknown.',
        ),
        if (!controller.supported)
          const Text('This host has no approved commit relationship reader.'),
        FilledButton(
          onPressed: _entry(),
          child: const Text('Review commit relationship'),
        ),
        if (controller.stopAction case final stop?)
          TextButton(
            onPressed: stop,
            child: const Text('Stop relationship read'),
          ),
        if (controller.busy) const LinearProgressIndicator(),
        if (controller.error case final error?) Text(error),
        if (controller.cleanupUncertain)
          const Text('Cleanup is unconfirmed; new reads remain blocked.'),
        if (controller.lastObserved case final previous?)
          if (!identical(previous, controller.observation)) ...[
            const Text('Previous successful relationship — historical'),
            Text('Read at ${previous.recordedAt.toIso8601String()}'),
            Text('Historical relationship: ${previous.relationship}'),
            SelectableText(
              'Historical local tip: ${controller.lastObservedRequest!.headOid}',
            ),
            SelectableText(
              'Historical public tip: ${controller.lastObservedRequest!.publicOid}',
            ),
            SelectableText(
              'Historical request digest: ${controller.lastObservedRequest!.digest}',
            ),
            Text(
              'Historical distances: ${previous.localDistance ?? 'unknown'} / ${previous.historicalDistance ?? 'unknown'}',
            ),
            SelectableText(
              'Historical shared commit: ${previous.commonOid ?? 'none'}',
            ),
          ],
        if (controller.observation case final value?) ...[
          Text(
            controller.observationCurrent
                ? 'Dated local object relationship'
                : 'Previous relationship — historical',
          ),
          Text('Read at ${value.recordedAt.toIso8601String()}'),
          Text('Relationship: ${value.relationship}'),
          SelectableText(
            'Read local tip: ${controller.resultRequest!.headOid}',
          ),
          SelectableText(
            'Read historical public tip: ${controller.resultRequest!.publicOid}',
          ),
          SelectableText(
            'Read request digest: ${controller.resultRequest!.digest}',
          ),
          if (value.reason != null) Text('Unknown: ${value.reason}'),
          if (value.commonOid != null)
            SelectableText('Shared commit: ${value.commonOid}'),
          if (value.localDistance != null)
            Text(
              'Local tip distance: ${value.localDistance}; historical public tip distance: ${value.historicalDistance}',
            ),
          const Text('No current remote or full Git status is established.'),
        ],
      ],
    ),
  );
}
