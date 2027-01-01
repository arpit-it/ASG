// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_linked_dart_diagnostics_controller.dart';
import '../models/imported_linked_dart_diagnostics.dart';
import 'imported_advisory_screen.dart';
import 'saved_diagnostic_source.dart';

class ImportedLinkedDartDiagnosticsScreen extends StatefulWidget {
  const ImportedLinkedDartDiagnosticsScreen({
    super.key,
    required this.controller,
  });
  final ImportedLinkedDartDiagnosticsController controller;
  @override
  State<ImportedLinkedDartDiagnosticsScreen> createState() =>
      _ImportedLinkedDartDiagnosticsScreenState();
}

class _ImportedLinkedDartDiagnosticsScreenState
    extends State<ImportedLinkedDartDiagnosticsScreen> {
  final _sdk = TextEditingController();
  ImportedLinkedDartDiagnosticsController get c => widget.controller;
  String _lastFolder = '';

  @override
  void initState() {
    super.initState();
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedLinkedDartDiagnosticsScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      _sdk.clear();
      _lastFolder = '';
      unawaited(c.load());
    }
  }

  @override
  void dispose() {
    c.dispose();
    _sdk.dispose();
    super.dispose();
  }

  List<Widget> _scope(ImportedLinkedDartSdkReviewRequest r) => [
    SelectableText('SDK folder: ${r.sdkRoot}'),
    SelectableText('Original source: ${r.root}'),
    SelectableText('Protected metadata: ${r.comparison.metadataRoot}'),
    SelectableText('Protected common storage: ${r.comparison.commonRoot}'),
    SelectableText('Original copy: ${r.comparison.originalCopy}'),
    SelectableText('Proposed copy: ${r.comparison.proposedCopy}'),
    SelectableText('Selected file: ${r.comparison.selectedPath}'),
    SelectableText('Trusted Python: ${r.python}'),
    SelectableText('Comparison SHA-256: ${r.comparison.digest}'),
    SelectableText('Comparison receipt SHA-256: ${r.comparisonReceiptDigest}'),
    SelectableText('SDK review SHA-256: ${r.digest}'),
  ];

  bool _currentPage(ImportedLinkedDartDiagnosticsController owner) =>
      mounted &&
      identical(c, owner) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  // Two reviews of the same folder have distinct SDK observations.
  ValueChanged<bool?> _supportAction() {
    final owner = c, review = owner.sdkReview;
    return (value) {
      if (_currentPage(owner) && identical(owner.sdkReview, review)) {
        owner.setIncludeCapturedSupport(value ?? false);
      }
    };
  }

  // Actual edits must invalidate review even before the next frame.
  void _folderChanged(
    ImportedLinkedDartDiagnosticsController owner,
    String value,
  ) {
    if (!mounted ||
        !identical(owner, c) ||
        value != _sdk.text ||
        value == _lastFolder) {
      return;
    }
    _lastFolder = value;
    owner.clearReview();
  }

  VoidCallback _entry(
    Future<void> Function(ImportedLinkedDartDiagnosticsController) action,
  ) {
    final owner = c, review = owner.sdkReview;
    return () async {
      if (_currentPage(owner) && identical(owner.sdkReview, review)) {
        await action(owner);
      }
    };
  }

  // A dismissed dialog can remain mounted during its exit animation.
  void _answer(BuildContext dialog, bool approved) {
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, approved);
    }
  }

  Future<void> _saveObservation(
    ImportedLinkedDartDiagnosticsController owner,
  ) async {
    final selected = await owner.prepareObservationSave();
    if (selected == null) return;
    if (!mounted || !_currentPage(owner)) {
      owner.cancelObservationSave(selected);
      return;
    }
    final record = selected.record;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          selected.previous == null
              ? 'Save historical observation?'
              : 'Replace saved observation?',
        ),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Save the exact replacement source text below, SDK identity, diagnostic findings and the linked copy/edit/comparison provenance locally. One historical observation is retained for this workspace. This does not rerun diagnostics, change source files, verify the project or grant execution permission.',
            ),
            if (selected.previous case final previous?)
              Text(
                'This replaces the previously saved observation from ${previous.observation.recordedAt.toIso8601String()}.',
              ),
            Text('Observed result: ${record.observation.status.name}'),
            DiagnosticScopeNotice(observation: record.observation),
            ..._supportScope(record.request),
            SelectableText('Observed SDK: ${record.request.sdk.root}'),
            SelectableText(
              'Observation request SHA-256: ${record.request.digest}',
            ),
            const Text('Replacement source text saved locally:'),
            SelectableText(record.request.replacement),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: Text(
              selected.previous == null
                  ? 'Save observation locally'
                  : 'Replace observation locally',
            ),
          ),
        ],
      ),
    );
    if (agreed != true || !_currentPage(owner)) {
      owner.cancelObservationSave(selected);
      return;
    }
    await owner.saveObservation(selected, consent: true);
  }

  Future<void> _reviewSdk(ImportedLinkedDartDiagnosticsController owner) async {
    final folder = _sdk.text;
    final request = await owner.prepareSdkReview(folder);
    if (request == null || !identical(owner.preparedSdkRequest, request)) {
      return;
    }
    if (!mounted || !_currentPage(owner) || _sdk.text != folder) {
      owner.clearReview();
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read SDK identity and both saved copies?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._scope(request),
            const Text(
              'Allow one read of SDK runtime, analyzer snapshot, version and library bytes, BOTH complete copy trees, directory catalogs, protected-root metadata and trusted Python metadata. Original working-file bodies are not read. SDK programs are not executed.',
            ),
            const Text(
              'Each copy is limited to 2048 files, 32 KiB per file, 256 KiB total, 128 directories and 16 levels. SDK bounds: 2048 library files, 32 MiB per file, 128 MiB libraries, 4096 catalog entries and 16 library levels. Shared helper limits: 128 descriptors, 16 MiB metadata and 1 GiB managed reads across repeated checks, with a 90-second deadline. These counters do not measure other processes or memory-mapped reads. Requests over 64 KiB or complete receipts over 32 KiB refuse.',
            ),
            const Text(
              'Hashes identify observed bytes; they do not authenticate the SDK or grant analyzer execution, project verification, source edits or model sharing. No files or journals are changed.',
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
            child: const Text('Allow one SDK review read'),
          ),
        ],
      ),
    );
    if (!identical(owner.preparedSdkRequest, request)) return;
    if (agreed != true || !_currentPage(owner) || _sdk.text != folder) {
      owner.clearReview();
      return;
    }
    await owner.reviewSdk(request);
  }

  Future<void> _diagnose(ImportedLinkedDartDiagnosticsController owner) async {
    final request = owner.diagnosticRequest;
    if (!owner.canDiagnose || request == null) return;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Run isolated selected-file diagnostics?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._scope(request.sdkReviewRequest),
            SelectableText('Diagnostic request SHA-256: ${request.digest}'),
            SelectableText(
              'Reviewed SDK receipt SHA-256: ${request.sdkReviewReceiptDigest}',
            ),
            const Text(
              'Exact selected replacement (empty text remains an empty file):',
            ),
            SelectableText(request.replacement),
            ..._supportScope(request),
            const Text(
              'Allow one fixed isolated-file analysis of these exact saved bytes using the reviewed SDK. Both copies and SDK identity must be rechecked. Project configuration, hooks, dependency downloads and model requests are excluded. Missing imports mean incomplete evidence; a clean file does not verify the project. At most 16 KiB selected bytes and 100 findings; overflow refuses without partial results.',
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
            child: const Text('Allow one isolated analysis'),
          ),
        ],
      ),
    );
    if (agreed != true ||
        !_currentPage(owner) ||
        !identical(owner.diagnosticRequest, request)) {
      return;
    }
    await owner.diagnose(request);
  }

  List<Widget> _review(
    ImportedLinkedDartSdkReviewObservation value, {
    required bool current,
  }) => [
    const Divider(),
    Text(
      '${current ? 'Current SDK read' : 'Historical SDK read'}: ${value.status.name}',
    ),
    SelectableText('Observed at: ${value.recordedAt.toIso8601String()}'),
    SelectableText('SDK read request SHA-256: ${value.requestDigest}'),
    if (value.reason != null) Text('Read refusal: ${value.reason}'),
    if (value.sdk case final sdk?) ...[
      SelectableText('Observed SDK: ${sdk.root}'),
      Text('Observed Dart version: ${sdk.version}'),
      SelectableText('Runtime SHA-256: ${sdk.runtimeHash}'),
      SelectableText('Analyzer SHA-256: ${sdk.analyzerHash}'),
      SelectableText('Library manifest SHA-256: ${sdk.libraryHash}'),
      const Text(
        'Observed hashes are identity labels, not SDK trust or execution permission.',
      ),
    ],
  ];

  List<Widget> _supportScope(ImportedLinkedDartDiagnosticsRequest request) => [
    if (request.supportManifest case final support?) ...[
      const Text('Explicit captured Dart context (data only):'),
      SelectableText('Context selected file: ${support.selectedPath}'),
      SelectableText(
        'Context SHA-256: ${support.digest}; ${support.aggregateBytes} total bytes',
      ),
      for (final file in support.files)
        SelectableText(
          '${file.path} — ${file.byteLength} bytes — SHA-256 ${file.digest}',
        ),
      const Text(
        'Only these frozen peers are included: at most 3 files, 32 KiB each and 64 KiB including the selected replacement. Findings describe the selected file; support files and the project are not verified.',
      ),
    ],
  ];

  List<Widget> _result(
    ImportedLinkedDartDiagnosticsObservation value, {
    required bool current,
  }) => [
    const Divider(),
    Text(
      '${current ? 'Current isolated-file result' : 'Historical isolated-file result'}: ${value.status.name}',
    ),
    SelectableText('Observed at: ${value.recordedAt.toIso8601String()}'),
    DiagnosticScopeNotice(observation: value),
    SelectableText('Diagnostic request SHA-256: ${value.requestDigest}'),
    ..._supportScope(value.request),
    SelectableText('Diagnostic SDK: ${value.request.sdk.root}'),
    Text('Diagnostic Dart version: ${value.request.sdk.version}'),
    SelectableText(
      'Diagnostic runtime SHA-256: ${value.request.sdk.runtimeHash}',
    ),
    SelectableText(
      'Diagnostic analyzer SHA-256: ${value.request.sdk.analyzerHash}',
    ),
    SelectableText(
      'Diagnostic libraries SHA-256: ${value.request.sdk.libraryHash}',
    ),
    if (value.reason != null) Text('Diagnostic reason: ${value.reason}'),
    const Text(
      'This result does not verify the project or authorize another operation.',
    ),
    for (final d in value.diagnostics)
      SelectableText(
        '${d.severity} ${d.code} at ${d.line}:${d.column}: ${d.message}',
      ),
  ];

  @override
  Widget build(BuildContext context) =>
      AnimatedBuilder(animation: c, builder: (context, _) => _screen(c));

  Widget _screen(ImportedLinkedDartDiagnosticsController owner) => Scaffold(
    appBar: AppBar(title: const Text('Linked copy SDK review')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'Review an installed SDK against the current linked copy comparison. Opening this screen or preparing a review performs no SDK read.',
        ),
        SelectableText('Selected file: ${c.compared.selectedPath}'),
        if (!c.host.supported)
          const Text('Native SDK review is unavailable on this platform.'),
        if (!c.host.analysisSupported)
          const Text(
            'Isolated analysis is unavailable pending native confinement and SDK trust verification.',
          ),
        if (c.busy) const LinearProgressIndicator(),
        if (c.savedHistoryError != null) SelectableText(c.savedHistoryError!),
        if (c.saveError != null) SelectableText(c.saveError!),
        if (c.error != null) SelectableText(c.error!),
        if (c.workerBlocked)
          const Text(
            'Another source worker owns cleanup. Wait for confirmed cleanup.',
          ),
        if (c.cleanupUncertain)
          const Text(
            'Cleanup is unconfirmed; shared ownership remains held. New work is blocked until recovery succeeds.',
          ),
        TextField(
          controller: _sdk,
          enabled: c.canPrepareSdkReview,
          decoration: const InputDecoration(
            labelText: 'Installed Dart SDK folder',
            hintText: '/path/to/dart-sdk',
          ),
          onChanged: (value) => _folderChanged(owner, value),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (c.capturedSupportManifest != null)
              CheckboxListTile(
                value: c.includeCapturedSupport,
                onChanged: c.canIncludeCapturedSupport
                    ? _supportAction()
                    : null,
                title: const Text('Include captured Dart support files'),
                subtitle: const Text(
                  'Changing scope requires a new review. Default analysis includes only the selected replacement.',
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            OutlinedButton(
              onPressed: c.canPrepareSdkReview ? _entry(_reviewSdk) : null,
              child: const Text('Review SDK read scope'),
            ),
            FilledButton(
              onPressed: c.canDiagnose ? _entry(_diagnose) : null,
              child: const Text('Review isolated analysis scope'),
            ),
            OutlinedButton(
              onPressed: c.canPrepareSave ? _entry(_saveObservation) : null,
              child: const Text('Review observation save'),
            ),
            OutlinedButton(
              onPressed: c.busy
                  ? null
                  : _entry((owner) => owner.reloadSavedObservation()),
              child: const Text('Reload saved history'),
            ),
            if (c.withdrawSaveAction case final withdraw?)
              OutlinedButton(
                onPressed: withdraw,
                child: const Text('Withdraw save confirmation'),
              ),

            OutlinedButton(
              onPressed: c.busy || c.cleanupUncertain
                  ? null
                  : _entry((owner) => owner.load()),
              child: const Text('Reload current comparison'),
            ),
            if (c.stopAction case final stop?)
              FilledButton(
                onPressed: stop,
                child: const Text('Stop current work'),
              ),
            if (c.hasRetainedCleanup)
              OutlinedButton(
                onPressed: c.retainedRecoveryAction,
                child: const Text('Recover previous diagnostics cleanup'),
              ),
            if (c.canRecover)
              OutlinedButton(
                onPressed: c.recoveryAction,
                child: const Text('Recover owned cleanup'),
              ),
          ],
        ),
        if (c.sdkReview case final value?)
          ..._review(value, current: c.sdkReviewCurrent),
        if (c.lastSdkReview case final value?)
          if (!identical(value, c.sdkReview)) ..._review(value, current: false),
        if (c.result case final value?)
          ..._result(value, current: c.resultCurrent),
        if (c.lastObserved case final value?)
          if (!identical(value, c.result)) ..._result(value, current: false),
        if (c.savedObservation case final saved?) ...[
          const Divider(),
          const Text('Saved historical observation'),
          if (c.savedComparisonDiffers)
            const Text(
              'These saved findings come from a different comparison. Check the saved file and version before asking about them.',
            ),
          SavedDiagnosticSource(saved: saved),
          const Text(
            'Retained after separate save confirmation. Historical provenance does not restore review consent, SDK trust or execution authority.',
          ),
          ..._result(saved.observation, current: false),
          OutlinedButton(
            onPressed: c.busy || c.cleanupUncertain
                ? null
                : _entry((owner) async {
                    if (!identical(saved, owner.savedObservation)) return;
                    try {
                      final advisory = owner.advisoryForSavedObservation();
                      if (advisory == null) throw StateError('Unavailable');
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              ImportedAdvisoryScreen(controller: advisory),
                        ),
                      );
                    } catch (_) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Saved observation changed or exceeds the advisory limit. Reload history before trying again.',
                          ),
                        ),
                      );
                    }
                  }),
            child: const Text('Ask about saved observation'),
          ),
        ],
        if (c.stale)
          const Text(
            'Saved inputs changed or are unavailable. Reopen history and compare the copies again.',
          ),
        const Text(
          'Original source, both copies, journals and last working outputs are preserved. Reviews and results are not saved as approval.',
        ),
      ],
    ),
  );
}
