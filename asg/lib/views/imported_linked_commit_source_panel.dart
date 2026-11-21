// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/imported_head_index_controller.dart';
import '../controllers/imported_linked_commit_source_controller.dart';
import '../models/imported_linked_commit_source_observation.dart';
import '../services/imported_linked_commit_source_host_factory.dart';
import '../services/imported_linked_commit_source_store.dart';
import '../services/record_storage.dart';

class ImportedLinkedCommitSourcePanel extends StatefulWidget {
  const ImportedLinkedCommitSourcePanel({
    super.key,
    required this.root,
    required this.records,
    required this.head,
    this.controller,
  });
  final String root;
  final RecordStorage records;
  final ImportedHeadIndexController head;
  final ImportedLinkedCommitSourceController? controller;
  @override
  State<ImportedLinkedCommitSourcePanel> createState() => _LinkedSourceState();
}

class _LinkedSourceState extends State<ImportedLinkedCommitSourcePanel> {
  late ImportedLinkedCommitSourceController controller;
  final _commit = TextEditingController(), _paths = TextEditingController();
  ImportedLinkedCommitSourceController _create() =>
      widget.controller ??
      ImportedLinkedCommitSourceController(
        root: widget.root,
        head: widget.head,
        store: ImportedLinkedCommitSourceStore(widget.records),
        host: createImportedLinkedCommitSourceHost(),
      );
  void _sync() {
    _commit.text = controller.commit;
    _paths.text = controller.paths.join('\n');
  }

  @override
  void initState() {
    super.initState();
    controller = _create();
    _sync();
  }

  @override
  void didUpdateWidget(covariant ImportedLinkedCommitSourcePanel old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.head, widget.head) ||
        !identical(old.controller, widget.controller)) {
      final previous = controller;
      controller = _create();
      _sync();
      if (!identical(previous, controller)) previous.dispose();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    _commit.dispose();
    _paths.dispose();
    super.dispose();
  }

  Future<void> _request() async {
    final owner = controller, request = await controller.prepare();
    if (!mounted || !identical(owner, controller) || request == null) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read selected committed source?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Read the explicit commit below from the reviewed common object store. The commit may differ from HEAD. Read the complete bounded tree metadata and only the selected source blobs. Working file bodies and HEAD/reference text are not read by this source step. No project, Git, filter or model commands run.',
              ),
              SelectableText('Source folder: ${request.roots.root}'),
              SelectableText('Private metadata: ${request.roots.metadataRoot}'),
              SelectableText('Common metadata: ${request.commonRoot}'),
              SelectableText('Interpreter: ${request.roots.python}'),
              SelectableText('Explicit commit: ${request.commit}'),
              for (final path in request.selectedPaths) SelectableText(path),
              const Text(
                'At most four Dart files, 32 KiB each and 64 KiB together; tree metadata is bounded to 2,048 files, 128 directories and depth 16. Object acquisition is limited to 70 objects, 256 KiB expanded and 512 KiB packed encoded bytes. Unsupported layouts and changed proof refuse.',
              ),
              const Text(
                'Source folders are unchanged. The result is saved in app history. This does not authenticate the repository, certify current Git state, approve planning, run source or grant commit permission. Each read needs a fresh confirmation.',
              ),
              SelectableText('Request SHA-256: ${request.digest}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Read committed source'),
          ),
        ],
      ),
    );
    if (!mounted || !identical(owner, controller)) return;
    await owner.inspect(request, confirmed: approved == true);
  }

  List<Widget> _result(
    ImportedLinkedCommitSourceObservation value, {
    required bool current,
  }) => [
    const Divider(),
    Text(
      current
          ? 'Completed committed-source read'
          : 'Previous committed-source read — historical',
    ),
    if (!value.observed)
      Text(
        'Source read refused: ${value.reason}. Prior successful evidence is retained.',
      ),
    if (value.source case final source?) ...[
      SelectableText('Commit: ${source.commit}'),
      Text(
        '${value.manifest.length} manifest files · ${value.directoryCount} supplied directories',
      ),
      for (final file in source.files)
        ExpansionTile(
          title: Text(file.source.path),
          children: [
            SelectableText('Blob: ${file.gitBlob}'),
            Text('${file.source.byteLength} bytes · mode ${file.mode}'),
            SelectableText(file.source.text),
          ],
        ),
      const Text(
        'Immutable byte identities only. Current Git state, repository authentication and unread pack integrity remain unverified.',
      ),
    ],
  ];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Linked committed source',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const Text(
            'Complete a linked HEAD read first, then choose an explicit commit and selected Dart paths. Saved evidence is historical after reopening.',
          ),
          TextField(
            controller: _commit,
            enabled: !controller.busy && !controller.confirming,
            onChanged: controller.setCommit,
            decoration: const InputDecoration(
              labelText: 'Explicit full commit ID',
            ),
          ),
          TextField(
            controller: _paths,
            enabled: !controller.busy && !controller.confirming,
            onChanged: controller.setPathText,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'Selected lib/ or test/ Dart paths, one per line',
            ),
          ),
          if (!controller.supported)
            const Text(
              'Committed-source reading is unavailable on this platform.',
            ),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: controller.canPrepare ? _request : null,
                child: const Text('Review committed-source read'),
              ),
              if (controller.canStop)
                OutlinedButton(
                  onPressed: controller.cancel,
                  child: const Text('Stop source read'),
                ),
            ],
          ),
          if (controller.busy) const LinearProgressIndicator(),
          if (controller.stopping)
            const Text('Stopping; waiting for owned cleanup.'),
          if (controller.workerBlocked)
            const Text('Another source worker owns cleanup.'),
          if (controller.error case final error?) Text(error),
          if (controller.observation case final value?)
            ..._result(value, current: controller.observationCurrent),
          if (controller.lastObserved case final previous?)
            if (!identical(previous, controller.observation) &&
                controller.observation?.observed != true)
              ..._result(previous, current: false),
        ],
      ),
    ),
  );
}
