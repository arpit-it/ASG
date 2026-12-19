// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import 'imported_workspace_inventory_read_history.dart';

import '../controllers/imported_index_controller.dart';
import '../controllers/imported_workspace_inventory_controller.dart';
import '../models/imported_workspace_inventory_observation.dart';
import '../services/imported_workspace_inventory_host_factory.dart';
import '../services/imported_workspace_inventory_store.dart';
import '../services/record_storage.dart';

class ImportedWorkspaceInventoryPanel extends StatefulWidget {
  const ImportedWorkspaceInventoryPanel({
    super.key,
    required this.root,
    required this.records,
    required this.index,
    this.controller,
    this.onFileSelected,
  });
  final String root;
  final String Function(String path)? onFileSelected;
  final RecordStorage records;
  final ImportedIndexController index;
  final ImportedWorkspaceInventoryController? controller;
  @override
  State<ImportedWorkspaceInventoryPanel> createState() =>
      _ImportedWorkspaceInventoryPanelState();
}

class _ImportedWorkspaceInventoryPanelState
    extends State<ImportedWorkspaceInventoryPanel> {
  late ImportedWorkspaceInventoryController controller;
  String? selectionMessage;
  final paths = TextEditingController();
  final fileFilter = TextEditingController();
  int _inputRevision = 0;
  String _previousText = '';

  // Changing the selection and restoring its text still retires the review.
  // Cursor and filter changes do not change the directory scopes.
  void _pathsChanged() {
    if (_previousText == paths.text) return;
    _previousText = paths.text;
    _inputRevision++;
  }

  ImportedWorkspaceInventoryController _create() =>
      widget.controller ??
      ImportedWorkspaceInventoryController(
        root: widget.root,
        store: ImportedWorkspaceInventoryStore(widget.records),
        host: createImportedWorkspaceInventoryHost(),
        index: widget.index,
      );
  @override
  void initState() {
    super.initState();
    paths.addListener(_pathsChanged);
    controller = _create();
    controller.reloadHistory();
  }

  @override
  void didUpdateWidget(covariant ImportedWorkspaceInventoryPanel old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.index, widget.index) ||
        !identical(old.controller, widget.controller)) {
      _inputRevision++;
      final previous = controller;
      controller = _create();
      controller.reloadHistory();
      if (!identical(previous, controller)) {
        previous.dispose();
        paths.clear();
        fileFilter.clear();
        selectionMessage = null;
      }
    }
  }

  @override
  void dispose() {
    controller.dispose();
    paths.dispose();
    fileFilter.dispose();
    super.dispose();
  }

  bool _matchesPanel(ImportedWorkspaceInventoryController owner) =>
      identical(owner, controller) &&
      !owner.isDisposed &&
      owner.root == widget.root &&
      identical(owner.index, widget.index) &&
      identical(owner.store.records, widget.records);

  bool _currentPage(ImportedWorkspaceInventoryController owner) =>
      mounted &&
      _matchesPanel(owner) &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback? _entry() {
    final owner = controller;
    return _matchesPanel(owner) && owner.canPrepare
        ? () => _request(owner)
        : null;
  }

  void _answer(BuildContext dialog, bool approved) {
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, approved);
    }
  }

  Future<void> _request(ImportedWorkspaceInventoryController owner) async {
    if (!_currentPage(owner)) return;
    final revision = _inputRevision;
    final request = await owner.prepare(
      paths.text
          .split('\n')
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList(),
    );
    if (request == null || !owner.confirming) return;
    if (!mounted || !_currentPage(owner) || revision != _inputRevision) {
      await owner.inspect(request, confirmed: false);
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          request.directDirectory
              ? 'Read scoped workspace names?'
              : 'Read linked workspace names?',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Read regular-file names within these exact directories and bounded index bytes. Working-file contents are not read. No Git, ignore rules, filters, project commands or model requests run. Repository files are not changed. This app records local attempt metadata: request, original index and input fingerprints, times, scope count, returned status and aggregate name counts. Up to 32 recent settled attempts, 32 uncompleted attempts and one previous returned summary are retained; older settled metadata is omitted. Fingerprints may correlate reads; storage is bounded per folder, not confidential or globally bounded. Counts do not establish Git untracked or deleted files.',
              ),
              SelectableText('Folder: ${request.root}'),
              if (request.roots case final roots?) ...[
                SelectableText(
                  'Declared private metadata: ${roots.metadataRoot}',
                ),
                const Text(
                  'Read the two literal link markers and private index only at these declared roots, then enumerate names in the reviewed scopes. Common metadata and object stores are not followed. This is not repository authentication.',
                ),
                SelectableText(
                  'Expected marker SHA-256: ${request.acquisition!.gitfileHash}',
                ),
                SelectableText(
                  'Expected backlink SHA-256: ${request.acquisition!.backlinkHash}',
                ),
                const Text(
                  'The linked profile also caps each root marker catalog at 64 entries and holds at most 128 descriptors including root ancestry and a reserved directory scan. These limits may refuse a larger folder.',
                ),
              ],
              SelectableText('Existing interpreter: ${request.python}'),
              for (final scope in request.scopes) SelectableText(scope),
              SelectableText('Expected index SHA-256: ${request.indexHash}'),
              const Text(
                'Up to 256 catalog entries, 128 files, 64 directories and depth 8. Only selected scopes are traversed; generated folders are not automatically excluded. Index absence does not mean Git untracked. This grants no write or commit permission.',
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
            child: const Text('Read names'),
          ),
        ],
      ),
    );
    await owner.inspect(
      request,
      confirmed:
          agreed == true && _currentPage(owner) && revision == _inputRevision,
    );
  }

  List<Widget> _result(
    ImportedWorkspaceInventoryObservation value, {
    required bool current,
  }) {
    final owner = controller;
    final select = widget.onFileSelected;
    final query = fileFilter.text.trim().toLowerCase();
    final visibleFiles = value.files
        .where((file) => file.path.toLowerCase().contains(query))
        .toList();
    return [
      const Divider(),
      Text(
        current
            ? 'Completed scoped name read'
            : 'Previous scoped name read — historical',
      ),
      Text('Read at ${value.recordedAt.toIso8601String()}'),
      if (!value.directDirectory)
        const Text(
          'Explicit linked-root name read. Common objects and repository authentication remain unknown.',
        ),
      if (value.observed) ...[
        const Text(
          'Literal index declarations only. Git untracked, ignored and filtered status and repository authentication remain unknown. No write or commit authority.',
        ),
        for (final scope in value.scopes)
          SelectableText('Reviewed scope: $scope'),
        Text(
          'Showing ${visibleFiles.length} of ${value.files.length} observed file names',
        ),
        if (visibleFiles.isEmpty && query.isNotEmpty)
          const Text(
            'No observed file names match this filter. Clear it to show all names.',
          ),
        if (select != null)
          const Text(
            'Add a name to the file review form only. This does not read files or grant consent. Historical names are revalidated when reviewed.',
          ),
        if (selectionMessage case final message?) Text(message),
        for (final file in visibleFiles)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                '${file.path} — ${file.indexed ? 'indexed declaration' : 'not declared by this index'}',
              ),
              if (select != null &&
                  file.indexed &&
                  (file.path.startsWith('lib/') ||
                      file.path.startsWith('test/')) &&
                  file.path.endsWith('.dart'))
                TextButton(
                  onPressed: () {
                    if (!_currentPage(owner) ||
                        !identical(widget.onFileSelected, select) ||
                        (!identical(owner.observation, value) &&
                            !identical(owner.lastObserved, value))) {
                      return;
                    }
                    final message = select(file.path);
                    if (mounted) setState(() => selectionMessage = message);
                  },
                  child: Text('Add ${file.path} to file review'),
                ),
            ],
          ),
        Text(
          '${value.indexPathsNotSeen.length} in-scope index declarations not seen',
        ),
        for (final path in value.indexPathsNotSeen)
          SelectableText('Not seen: $path'),
        ExpansionTile(
          title: const Text('Name-read identity'),
          children: [
            SelectableText('Index SHA-256: ${value.indexHash}'),
            SelectableText('Read request SHA-256: ${value.requestDigest}'),
          ],
        ),
      ] else
        const Text(
          'No workspace names were accepted. Inputs were unsupported, changed, stopped or outside the read bounds.',
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Scoped workspace names',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text(
              'First complete an index read. Enter 1–4 nonoverlapping literal directories, one per line. Use . alone only to explicitly review the whole root. Git untracked, ignored and filtered status remains unknown.',
            ),
            if (!controller.supported)
              const Text(
                'Workspace name reading is unavailable on this platform.',
              ),
            TextField(
              controller: paths,
              enabled: !controller.busy && !controller.confirming,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Directory scopes',
                hintText: 'e.g. lib',
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!controller.busy)
                  OutlinedButton(
                    onPressed: _entry(),
                    child: const Text('Review scoped name read'),
                  ),
                if (controller.canStop)
                  OutlinedButton(
                    onPressed: controller.stopAction,
                    child: const Text('Stop name read'),
                  ),
              ],
            ),
            if (controller.busy) const LinearProgressIndicator(),
            if (controller.stopping) const Text('Finishing name-read cleanup…'),
            if (controller.workerBlocked)
              const Text(
                'Another source worker owns cleanup. Wait for confirmed cleanup.',
              ),
            if (controller.cleanupUncertain)
              const Text(
                'Worker cleanup is unconfirmed. Shared ownership remains held.',
              ),
            if (controller.error != null) SelectableText(controller.error!),
            if (controller.observation?.observed == true ||
                controller.lastObserved?.observed == true)
              TextField(
                controller: fileFilter,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Filter observed file names',
                  helperText: 'Filters the saved name lists below; does not read files again.',
                  helperMaxLines: 3,
                  suffixIcon: fileFilter.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear file filter',
                          icon: const Icon(Icons.clear),
                          onPressed: () => setState(fileFilter.clear),
                        ),
                ),
              ),
            ImportedWorkspaceInventoryReadHistory(
              journal: controller.history,
              error: controller.historyError,
              uncertainWrite: controller.journalUncertain,
              reload: controller.reloadHistory,
            ),
            if (controller.observation case final value?)
              ..._result(value, current: controller.observationCurrent),
            if (controller.lastObserved case final previous?)
              if (!identical(previous, controller.observation))
                ..._result(previous, current: false),
          ],
        ),
      ),
    ),
  );
}
