// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../models/project_inspection.dart';

import 'imported_workfile_panel.dart';
import 'imported_index_read_history.dart';
import 'imported_linked_index_dialog.dart';
import 'imported_workspace_inventory_panel.dart';

import '../controllers/imported_index_controller.dart';
import '../models/imported_index_observation.dart';
import '../services/imported_index_host_factory.dart';
import '../services/imported_index_store.dart';
import '../services/record_storage.dart';

class ImportedIndexPanel extends StatefulWidget {
  const ImportedIndexPanel({
    super.key,
    required this.root,
    required this.records,
    this.controller,
    this.inspection,
  });
  final String root;
  final ProjectInspection? inspection;
  final RecordStorage records;
  final ImportedIndexController? controller;
  @override
  State<ImportedIndexPanel> createState() => _ImportedIndexPanelState();
}

class _ImportedIndexPanelState extends State<ImportedIndexPanel> {
  late ImportedIndexController controller;
  final workfileKey = GlobalKey<ImportedWorkfilePanelState>();
  ImportedIndexController _create() {
    final owner = widget.controller;
    if (owner != null &&
        (owner.isDisposed ||
            owner.root != widget.root ||
            !identical(owner.store.records, widget.records))) {
      throw StateError('Matching index owner is required.');
    }
    return owner ??
        ImportedIndexController(
          root: widget.root,
          store: ImportedIndexStore(widget.records),
          host: createImportedIndexHost(),
        );
  }

  @override
  void initState() {
    super.initState();
    controller = _create();
    controller.reloadHistory();
  }

  @override
  void didUpdateWidget(covariant ImportedIndexPanel old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.controller, widget.controller)) {
      final previous = controller;
      controller = _create();
      controller.reloadHistory();
      if (!identical(previous, controller)) previous.dispose();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  bool _currentPage(ImportedIndexController owner) =>
      mounted &&
      identical(owner, controller) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback? _entry({bool linked = false}) {
    final owner = controller;
    return owner.canPrepare ? () => _request(owner, linked: linked) : null;
  }

  void _answer(BuildContext dialog, bool approved) {
    // A closing dialog may still be mounted above the next request.
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, approved);
    }
  }

  Future<void> _request(
    ImportedIndexController owner, {
    required bool linked,
  }) async {
    if (!_currentPage(owner) || !owner.canPrepare) return;
    String? metadataRoot;
    if (linked) {
      metadataRoot = await showImportedLinkedIndexRoot(context);
      if (metadataRoot == null || !_currentPage(owner)) return;
    }
    final request = await owner.prepare(metadataRoot: metadataRoot);
    if (request == null || !owner.confirming) return;
    if (!mounted || !_currentPage(owner)) {
      await owner.inspect(request, confirmed: false);
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          request.directDirectory
              ? 'Read local index declarations?'
              : 'Read linked-worktree index declarations?',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Read the local index file using the packaged read-only helper. Git, project commands and model requests are not run. Repository files are not changed. This app records local attempt metadata: request and input fingerprints, times, status and a bounded result summary. It keeps up to 32 recent settled attempts, 32 uncompleted attempts and one previous returned summary. Older settled metadata is omitted. Fingerprints can correlate reads; this is not confidential or globally bounded history.',
              ),
              SelectableText('Folder: ${request.root}'),
              SelectableText('Existing interpreter: ${request.python}'),
              if (request.linkedIntent case final intent?) ...[
                SelectableText(
                  'Private metadata folder: ${intent.metadataRoot}',
                ),
                const Text(
                  'Read only the worktree .git declaration, the private gitdir backlink and private index. Both folder identities and declarations must match. Common folders, objects, HEAD and config remain unread. File comparison and workspace inventory stay unavailable for this profile.',
                ),
              ],
              const Text(
                'Only a bounded supported format is decoded. Locks, changed metadata and unsupported layouts refuse the read. Index declarations do not verify working files, HEAD membership or permission to commit.',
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
            child: const Text('Read index'),
          ),
        ],
      ),
    );
    await owner.inspect(
      request,
      confirmed: agreed == true && _currentPage(owner),
    );
  }

  String _description(ImportedIndexObservation value) => switch (value.status) {
    ImportedIndexStatus.observed => 'Supported index declarations were observed. They do not establish repository or working-tree state.',
    ImportedIndexStatus.unsupported when value.reason == 'unmerged' => 'Validated index declarations contain unmerged stages. No declarations were accepted. Reconcile the index outside this app, then read it again. This does not establish current Git conflicts or mergeability.',
    ImportedIndexStatus.unsupported => 'This index format or metadata layout is outside the supported subset. No declarations were accepted.',
    ImportedIndexStatus.invalid => 'Index bytes were missing, corrupt or outside the read bounds. No declarations were accepted.',
    ImportedIndexStatus.changed =>
      'Index metadata or its lock changed. No declarations were accepted.',
    ImportedIndexStatus.unavailable =>
      'The index could not be read. No declarations were accepted.',
    ImportedIndexStatus.stopped =>
      'The index read stopped. No declarations were accepted.',
  };
  List<Widget> _observation(
    ImportedIndexObservation value, {
    required bool current,
  }) => [
    const Divider(),
    Text(current ? 'Completed index read' : 'Previous index read — historical'),
    Text(_description(value)),
    Text('Read at ${value.recordedAt.toIso8601String()}'),
    if (value.observed) ...[
      Text('${value.entries.length} declared regular-file entries'),
      if (value.optionalCaches.isNotEmpty)
        const Text(
          'Optional cache bytes were included in the fingerprint but were not interpreted.',
        ),
      ExpansionTile(
        title: const Text('Index read details'),
        children: [
          SelectableText('Index SHA-256: ${value.indexHash}'),
          Text('Index bytes: ${value.indexByteLength}'),
          if (value.linkedAcquisition case final proof?) ...[
            const Text(
              'Explicit linked-worktree index only. Common objects and repository authentication remain unknown.',
            ),
            SelectableText('Worktree marker SHA-256: ${proof.gitfileHash}'),
            Text('Worktree marker bytes: ${proof.gitfileByteLength}'),
            SelectableText('Private backlink SHA-256: ${proof.backlinkHash}'),
            Text('Private backlink bytes: ${proof.backlinkByteLength}'),
          ],
          SelectableText('Read request SHA-256: ${value.requestDigest}'),
          for (final entry in value.entries.take(50))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(entry.path),
                  SelectableText(
                    'Declared mode: ${entry.mode} · Object ID: ${entry.oid}',
                  ),
                ],
              ),
            ),
          if (value.entries.length > 50)
            Text('Showing 50 of ${value.entries.length} declarations.'),
        ],
      ),
    ],
  ];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Local index declarations',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Text(
                'Read-only index declarations. Working files and HEAD membership are not verified. No commit permission is granted.',
              ),
              if (!controller.supported)
                const Text(
                  'Local index inspection is unavailable on this platform.',
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: _entry(),
                    child: const Text('Review index read'),
                  ),
                  if (!controller.busy)
                    OutlinedButton(
                      onPressed: _entry(linked: true),
                      child: const Text('Review linked index'),
                    ),
                  if (controller.stopAction case final stop?)
                    OutlinedButton(
                      onPressed: stop,
                      child: const Text('Stop index read'),
                    ),
                ],
              ),
              if (controller.busy) const LinearProgressIndicator(),
              if (controller.stopping) const Text('Finishing read cleanup…'),
              if (controller.workerBlocked)
                const Text(
                  'Another source worker owns cleanup. Wait for confirmed cleanup.',
                ),
              if (controller.cleanupUncertain)
                const Text(
                  'Worker cleanup is unconfirmed. Shared ownership remains held.',
                ),
              if (controller.error != null) SelectableText(controller.error!),
              if (controller.observation case final value?)
                ..._observation(value, current: controller.observationCurrent),
              if (controller.lastObserved case final previous?)
                if (!identical(previous, controller.observation))
                  ..._observation(previous, current: false),
              if (controller.observation?.directDirectory == false)
                const Text(
                  'Selected files and scoped workspace names each require their own separate explicit consent.',
                ),
              ImportedIndexReadHistory(
                journal: controller.history,
                error: controller.historyError,
                uncertainWrite: controller.journalUncertain,
                reload: controller.reloadHistory,
              ),
              ExpansionTile(
                dense: true,
                title: const Text('Scoped workspace names'),
                children: [
                  ImportedWorkspaceInventoryPanel(
                    root: widget.root,
                    records: widget.records,
                    index: controller,
                    onFileSelected: (path) =>
                        workfileKey.currentState?.addObservedPath(path) ??
                        'File review is not available yet.',
                  ),
                ],
              ),
              ImportedWorkfilePanel(
                key: workfileKey,
                inspection: widget.inspection,
                root: widget.root,
                records: widget.records,
                index: controller,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
