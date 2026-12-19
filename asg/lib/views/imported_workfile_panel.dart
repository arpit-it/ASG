// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../models/project_inspection.dart';

import 'imported_head_index_panel.dart';
import 'imported_workfile_read_history.dart';

import '../controllers/imported_index_controller.dart';
import '../controllers/imported_workfile_controller.dart';
import '../models/imported_workfile_comparison.dart';
import '../services/imported_workfile_host_factory.dart';
import '../services/imported_workfile_store.dart';
import '../services/record_storage.dart';

class ImportedWorkfilePanel extends StatefulWidget {
  const ImportedWorkfilePanel({
    super.key,
    required this.root,
    required this.records,
    required this.index,
    this.controller,
    this.inspection,
  });
  final String root;
  final ProjectInspection? inspection;
  final RecordStorage records;
  final ImportedIndexController index;
  final ImportedWorkfileController? controller;
  @override
  State<ImportedWorkfilePanel> createState() => ImportedWorkfilePanelState();
}

class ImportedWorkfilePanelState extends State<ImportedWorkfilePanel> {
  late ImportedWorkfileController controller;
  final paths = TextEditingController();
  int _inputRevision = 0;
  String _previousText = '';

  // Changing the selection and restoring its text still retires the review.
  // Moving the cursor alone leaves the selected files unchanged.
  void _pathsChanged() {
    if (_previousText == paths.text) return;
    _previousText = paths.text;
    _inputRevision++;
  }

  /// Adds a name to the review form only; this never prepares or reads files.
  String addObservedPath(String path) {
    if (!mounted || controller.busy || controller.confirming) {
      return 'Finish or cancel the current file review before adding a path.';
    }
    final entered = paths.text
        .split('\n')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (entered.contains(path)) {
      return 'This path is already in the file review form.';
    }
    if (entered.length >= 4) {
      return 'The file review form already has four paths. Edit it before adding another.';
    }
    final existing = paths.text;
    paths.text = existing.isEmpty
        ? path
        : '$existing${existing.endsWith('\n') ? '' : '\n'}$path';
    return 'Added $path to Indexed Dart paths. Review selected-file read separately; no files were read.';
  }

  ImportedWorkfileController _create() =>
      widget.controller ??
      ImportedWorkfileController(
        root: widget.root,
        store: ImportedWorkfileStore(widget.records),
        host: createImportedWorkfileHost(),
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
  void didUpdateWidget(covariant ImportedWorkfilePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.root != widget.root ||
        !identical(oldWidget.records, widget.records) ||
        !identical(oldWidget.index, widget.index) ||
        !identical(oldWidget.controller, widget.controller)) {
      _inputRevision++;
      final previous = controller;
      controller = _create();
      controller.reloadHistory();
      if (!identical(previous, controller)) {
        previous.dispose();
        paths.clear();
      }
    }
  }

  @override
  void dispose() {
    controller.dispose();
    paths.dispose();
    super.dispose();
  }

  bool _matchesPanel(ImportedWorkfileController owner) =>
      identical(owner, controller) &&
      !owner.isDisposed &&
      owner.root == widget.root &&
      identical(owner.index, widget.index) &&
      identical(owner.store.records, widget.records);

  bool _currentPage(ImportedWorkfileController owner) =>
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

  Future<void> _request(ImportedWorkfileController owner) async {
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
              ? 'Compare selected working files?'
              : 'Compare linked working files?',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Read only the selected regular files and the expected index using the packaged helper. No Git, filters, project commands or model requests run. Repository files are not changed.',
              ),
              const Text(
                'This app records local comparison metadata: request, original index and input fingerprints, times, selected count, returned status and aggregate byte count. Up to 32 recent settled attempts, 32 uncompleted attempts and one previous returned summary are retained. Older settled metadata is omitted. Fingerprints may correlate comparisons; this is not confidential or globally bounded history. Repository files remain unchanged.',
              ),
              SelectableText('Folder: ${request.root}'),
              if (request.roots case final roots?) ...[
                SelectableText(
                  'Declared private metadata: ${roots.metadataRoot}',
                ),
                const Text(
                  'Read the two literal link markers and private index only at these declared roots, plus the selected files. Common metadata and object stores are not followed. This is not repository authentication.',
                ),
                SelectableText(
                  'Expected marker SHA-256: ${request.acquisition!.gitfileHash}',
                ),
                SelectableText(
                  'Expected backlink SHA-256: ${request.acquisition!.backlinkHash}',
                ),
              ],
              SelectableText('Existing interpreter: ${request.python}'),
              for (final file in request.files) SelectableText(file.path),
              SelectableText('Expected index SHA-256: ${request.indexHash}'),
              const Text(
                'Up to 32 KiB per file and 64 KiB total. Raw bytes and executable bits are compared separately. This does not verify filtered Git status, HEAD membership or the whole repository, and grants no commit permission.',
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
            child: const Text('Compare files'),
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
    ImportedWorkfileObservation value, {
    required bool current,
  }) => [
    const Divider(),
    Text(
      current
          ? 'Completed selected-file comparison'
          : 'Previous selected-file comparison — historical',
    ),
    Text('Read at ${value.recordedAt.toIso8601String()}'),
    if (!value.directDirectory)
      const Text(
        'Explicit linked-root comparison. Repository authentication and common objects remain unknown.',
      ),
    if (value.observed) ...[
      const Text(
        'Literal comparisons only. Filters, HEAD membership and whole-repository state remain unknown.',
      ),
      for (final file in value.files)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(file.path),
              Text(
                'Raw bytes: ${file.rawBlobMatches ? 'match index declaration' : 'differ from index declaration'}',
              ),
              Text(
                'Executable bit: ${file.executableMatches ? 'matches index declaration' : 'differs from index declaration'}',
              ),
              Text('Working-file bytes: ${file.byteLength}'),
              ExpansionTile(
                title: const Text('Selected-file fingerprints'),
                children: [
                  SelectableText('Working-file SHA-256: ${file.hash}'),
                  SelectableText('Raw blob label: ${file.rawBlob}'),
                ],
              ),
            ],
          ),
        ),
      ExpansionTile(
        title: const Text('Comparison identity'),
        children: [
          SelectableText('Index SHA-256: ${value.indexHash}'),
          SelectableText('Read request SHA-256: ${value.requestDigest}'),
        ],
      ),
    ] else
      const Text(
        'No selected-file comparisons were accepted. Inputs were unsupported, changed, missing, stopped or outside the read bounds.',
      ),
  ];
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
              'Selected working-file comparison',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text(
              'First complete an index read. Select 1–4 declared lib/ or test/ Dart paths, one per line. This read does not grant permission to change or commit files.',
            ),
            if (!controller.supported)
              const Text(
                'Selected-file comparison is unavailable on this platform.',
              ),
            TextField(
              controller: paths,
              enabled: !controller.busy && !controller.confirming,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Indexed Dart paths',
                hintText: 'e.g. lib/main.dart',
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!controller.busy)
                  OutlinedButton(
                    onPressed: _entry(),
                    child: const Text('Review selected-file read'),
                  ),
                if (controller.stopAction case final stop?)
                  OutlinedButton(
                    onPressed: stop,
                    child: const Text('Stop file comparison'),
                  ),
              ],
            ),
            if (controller.busy) const LinearProgressIndicator(),
            if (controller.stopping)
              const Text('Finishing comparison cleanup…'),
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
              ..._result(value, current: controller.observationCurrent),
            if (controller.lastObserved case final previous?)
              if (!identical(previous, controller.observation))
                ..._result(previous, current: false),
            ImportedWorkfileReadHistory(
              journal: controller.history,
              error: controller.historyError,
              uncertainWrite: controller.journalUncertain,
              reload: controller.reloadHistory,
            ),
            ExpansionTile(
              maintainState: true,
              title: const Text('Declared-object read'),
              children: [
                ImportedHeadIndexPanel(
                  inspection: widget.inspection,
                  root: widget.root,
                  records: widget.records,
                  workfile: controller,
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
