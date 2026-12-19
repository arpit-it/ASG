// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import 'imported_head_index_read_history.dart';
import 'imported_commit_relation_panel.dart';

import '../models/project_inspection.dart';

import 'imported_linked_commit_source_panel.dart';
import '../controllers/imported_workfile_controller.dart';
import '../controllers/imported_head_index_controller.dart';
import '../models/imported_head_index_observation.dart';
import '../models/imported_reference_acquisition.dart';
import '../services/imported_head_index_host_factory.dart';
import '../services/imported_head_index_store.dart';
import '../services/record_storage.dart';

class ImportedHeadIndexPanel extends StatefulWidget {
  const ImportedHeadIndexPanel({
    super.key,
    required this.root,
    required this.records,
    required this.workfile,
    this.controller,
    this.inspection,
  });
  final String root;
  final ProjectInspection? inspection;
  final RecordStorage records;
  final ImportedWorkfileController workfile;
  final ImportedHeadIndexController? controller;
  @override
  State<ImportedHeadIndexPanel> createState() => _ImportedHeadIndexPanelState();
}

class _ImportedHeadIndexPanelState extends State<ImportedHeadIndexPanel> {
  late ImportedHeadIndexController controller;
  final _commonRoot = TextEditingController();
  ImportedHeadIndexController _create() {
    final provided = widget.controller;
    if (provided != null &&
        (provided.isDisposed ||
            provided.root != widget.root ||
            !identical(provided.workfile, widget.workfile) ||
            !identical(provided.store.records, widget.records))) {
      throw StateError('Matching declared-object owner is required.');
    }
    return provided ??
        ImportedHeadIndexController(
          root: widget.root,
          store: ImportedHeadIndexStore(widget.records),
          host: createImportedHeadIndexHost(),
          workfile: widget.workfile,
        );
  }

  @override
  void initState() {
    super.initState();
    controller = _create();
    controller.reloadHistory();
    _commonRoot.text = controller.commonRoot;
  }

  @override
  void didUpdateWidget(covariant ImportedHeadIndexPanel old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.workfile, widget.workfile) ||
        !identical(old.controller, widget.controller)) {
      final previous = controller;
      controller = _create();
      controller.reloadHistory();
      _commonRoot.text = controller.commonRoot;
      if (!identical(previous, controller)) previous.dispose();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    _commonRoot.dispose();
    super.dispose();
  }

  bool _currentPage(ImportedHeadIndexController owner) =>
      mounted &&
      identical(controller, owner) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback? _entry() {
    final owner = controller;
    return owner.canPrepare ? () => _request(owner) : null;
  }

  void _answer(BuildContext dialog, bool agreed) {
    // A dismissed dialog stays mounted during its exit animation.
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, agreed);
    }
  }

  Future<void> _request(ImportedHeadIndexController owner) async {
    if (!_currentPage(owner)) return;
    final request = await owner.prepare();
    if (request == null || !owner.confirming) return;
    if (!mounted || !_currentPage(owner)) {
      await owner.inspect(request, confirmed: false);
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read declared HEAD object facts?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Read the declared HEAD/reference, an optional bounded packed-reference table, bounded loose files or indexed pack2 commit/tree/blob objects, expected index and selected files using the packaged read-only helper. No Git, project, filter or model commands run. Repository files are not changed. This app records local attempt metadata: request, original working-file and input/root fingerprints, times, selected count, returned status and object/file counts and object bytes. Up to 32 recent settled attempts, 32 uncompleted attempts and one previous returned summary are kept; older settled metadata is omitted. Fingerprints may correlate reads; history is not confidential or globally bounded. It does not establish repository authentication, HEAD membership, whole-pack integrity or Git status.',
              ),
              SelectableText('Folder: ${request.root}'),
              if (!request.directDirectory) ...[
                SelectableText(
                  'Private metadata: ${request.linkedRoots!.metadataRoot}',
                ),
                SelectableText(
                  'Explicit common metadata: ${request.commonRoot}',
                ),
                SelectableText(
                  'Expected .git declaration SHA-256: ${request.linkedAcquisition!.gitfileHash}',
                ),
                SelectableText(
                  'Expected backlink SHA-256: ${request.linkedAcquisition!.backlinkHash}',
                ),
                const Text(
                  'This separate linked read compares the literal common-link declaration with the common folder you supplied. It reads private HEAD/index, common references/objects, and only the selected working files. It does not discover or follow another metadata folder automatically. Exact name catalogs are limited to 64 entries / 4,096 name bytes, and acquisition retains at most 128 descriptors including ancestor checks.',
                ),
              ],
              SelectableText('Existing interpreter: ${request.python}'),
              for (final file in request.files) SelectableText(file.path),
              SelectableText('Expected index SHA-256: ${request.indexHash}'),
              const Text(
                'This read accepts the known packed-reference format (256 KiB, 2,048 entries), direct reference parents, loose objects and up to four pack2/index2 pairs. Selected and base objects are limited to 70, delta depth 32, 512 KiB encoded and 256 KiB expanded bytes. Reference deltas, large offsets, unknown formats, replacement or alternate stores and changed layouts refuse. Unread pack contents are not verified. Literal matches do not authenticate the repository, establish filtered or untracked status, create an atomic snapshot, or grant commit permission.',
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
            child: const Text('Read declared objects'),
          ),
        ],
      ),
    );
    await owner.inspect(
      request,
      confirmed: agreed == true && _currentPage(owner),
    );
  }

  List<Widget> _result(
    ImportedHeadIndexObservation value, {
    required bool current,
  }) => [
    const Divider(),
    Text(
      current
          ? 'Completed declared-object read'
          : 'Previous declared-object read — historical',
    ),
    Text('Read at ${value.recordedAt.toIso8601String()}'),
    if (value.observed) ...[
      Text(
        value.objectAcquisition == null
            ? 'Historical direct loose-object declarations. Repository authentication and whole-repository state remain unverified.'
            : 'Bounded declared-object identities. Unread pack integrity, repository authentication, filtered, untracked and whole-repository state remain unverified.',
      ),
      if (value.linkedAcquisition case final proof?) ...[
        const Text(
          'Explicit linked private/common metadata read; declarations do not authenticate the repository.',
        ),
        SelectableText('Common-link SHA-256: ${proof.commondirHash}'),
        Text('Common-link bytes: ${proof.commondirByteLength}'),
      ],
      if (value.objectAcquisition case final acquisition?) ...[
        Text(
          'Objects: ${acquisition.looseObjectCount} loose, ${acquisition.packedObjectCount} packed including bases',
        ),
        Text(
          'Packed encoded bytes: ${acquisition.encodedBytes}; expanded work bytes: ${acquisition.expandedBytes}; delta depth: ${acquisition.maxDeltaDepth}',
        ),
        for (final index in acquisition.indexes) ...[
          SelectableText('Inspected index SHA-256: ${index.indexHash}'),
          SelectableText(
            'Declared pack checksum: ${index.declaredPackChecksum} (unread contents unverified)',
          ),
          Text(
            'Index bytes: ${index.indexByteLength}; declared objects: ${index.objectCount}; pack file bytes: ${index.packFileBytes}',
          ),
        ],
      ],
      if (value.referenceAcquisition case final reference?)
        Text(switch (reference.source) {
          ImportedReferenceSource.head => 'Reference source: HEAD file',
          ImportedReferenceSource.looseRef =>
            'Reference source: loose declaration',
          ImportedReferenceSource.packedRef =>
            'Reference source: packed declaration',
        }),
      for (final file in value.files)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(file.path),
              if (file.treeOid == null)
                const Text(
                  'No regular-file declaration at this path in the observed tree.',
                ),
              Text(
                'Index declaration: ${file.indexMatchesTree ? 'matches observed tree' : 'differs from observed tree'}',
              ),
              Text(
                'Working bytes: ${file.workingBytesMatchTree ? 'match observed tree' : 'differ from observed tree'}',
              ),
              Text(
                'Executable bit: ${file.workingExecutableMatchesTree ? 'matches observed tree' : 'differs from observed tree'}',
              ),
              if (file.treeOid != null)
                ExpansionTile(
                  title: const Text('Declared file identity'),
                  children: [
                    SelectableText('Tree blob label: ${file.treeOid}'),
                    Text('Declared mode: ${file.treeMode}'),
                  ],
                ),
            ],
          ),
        ),
      ExpansionTile(
        title: const Text('Declared-object fingerprints'),
        children: [
          SelectableText('Declared HEAD ID: ${value.headOid}'),
          if (value.declaredRef != null)
            SelectableText('Declared reference: ${value.declaredRef}'),
          if (value.referenceAcquisition case final reference?)
            if (reference.hasPackedRefs) ...[
              SelectableText(
                'Packed references SHA-256: ${reference.packedRefsHash}',
              ),
              Text(
                '${reference.packedRefsByteLength} packed-reference bytes · ${reference.packedRefsEntryCount} ${reference.packedRefsEntryCount == 1 ? 'declaration' : 'declarations'}',
              ),
            ],
          SelectableText('Declared tree ID: ${value.treeOid}'),
          SelectableText('Index SHA-256: ${value.indexHash}'),
          SelectableText('Read request SHA-256: ${value.requestDigest}'),
          Text(
            '${value.objectCount} bounded objects · ${value.objectBytes} expanded bytes',
          ),
        ],
      ),
    ] else
      const Text(
        'No declared-object joins were accepted. Inputs, metadata, object bytes or layout changed, were unavailable, stopped or exceeded the read bounds.',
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
              'Declared HEAD object facts',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text(
              'First complete a selected-file comparison. This separate bounded read compares loose or indexed packed-object tree declarations with the reviewed index and working-file fingerprints. It does not verify whole-repository state or grant commit permission.',
            ),
            if (!controller.supported)
              const Text(
                'Declared-object reading is unavailable on this platform.',
              ),
            if (controller.requiresCommonRoot) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _commonRoot,
                enabled: !controller.busy && !controller.confirming,
                onChanged: controller.setCommonRoot,
                decoration: const InputDecoration(
                  labelText: 'Explicit common metadata folder',
                  helperText: 'Review separately. The private folder must be a child of its worktrees folder.',
                ),
              ),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _entry(),
                  child: const Text('Review declared-object read'),
                ),
                if (controller.stopAction case final stop?)
                  OutlinedButton(
                    onPressed: stop,
                    child: const Text('Stop declared-object read'),
                  ),
              ],
            ),
            if (controller.busy) const LinearProgressIndicator(),
            if (controller.stopping)
              const Text('Finishing declared-object cleanup…'),
            if (controller.workerBlocked)
              const Text(
                'Another source worker owns cleanup. Wait for confirmed cleanup.',
              ),
            if (controller.cleanupUncertain)
              const Text(
                'Worker cleanup is unconfirmed. Shared ownership remains held.',
              ),
            if (controller.error != null) SelectableText(controller.error!),
            ImportedHeadIndexReadHistory(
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
            ImportedCommitRelationPanel(
              head: controller,
              records: widget.records,
            ),
            if (controller.requiresCommonRoot)
              ExpansionTile(
                title: const Text('Read committed source from linked metadata'),
                children: [
                  ImportedLinkedCommitSourcePanel(
                    inspection: widget.inspection,
                    root: widget.root,
                    records: widget.records,
                    head: controller,
                  ),
                ],
              ),
          ],
        ),
      ),
    ),
  );
}
