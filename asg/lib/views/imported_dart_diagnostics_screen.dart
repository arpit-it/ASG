// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_dart_diagnostics_controller.dart';
import '../models/imported_dart_diagnostics.dart';

class ImportedDartDiagnosticsScreen extends StatefulWidget {
  const ImportedDartDiagnosticsScreen({super.key, required this.controller});
  final ImportedDartDiagnosticsController controller;
  @override
  State<ImportedDartDiagnosticsScreen> createState() =>
      _ImportedDartDiagnosticsScreenState();
}

class _ImportedDartDiagnosticsScreenState
    extends State<ImportedDartDiagnosticsScreen> {
  final _sdk = TextEditingController();
  int _displayedReviewRevision = 0;
  ImportedDartDiagnosticsController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    unawaited(c.load());
  }

  @override
  void didUpdateWidget(covariant ImportedDartDiagnosticsScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, c)) {
      old.controller.dispose();
      _sdk.clear();
      unawaited(c.load());
    }
  }

  @override
  void dispose() {
    c.dispose();
    _sdk.dispose();
    super.dispose();
  }

  bool _currentPage(ImportedDartDiagnosticsController owner) =>
      mounted &&
      identical(owner, c) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  void _answer(BuildContext dialog, bool approved) {
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, approved);
    }
  }

  Future<void> _consent(
    ImportedDartDiagnosticsController owner,
    ImportedDartDiagnosticsRequest request,
  ) async {
    if (!_currentPage(owner) ||
        !identical(owner.request, request) ||
        !owner.canDiagnose) {
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Run isolated file diagnostics?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Analyze only ${request.selectedPath} using a private verified copy of Dart ${request.sdk.version}.',
              ),
              SelectableText('Reviewed SDK: ${request.sdk.root}'),
              if (request.supportManifest == null)
                const Text(
                  'Only the saved replacement is staged with fixed package settings. Project configuration, hooks and commands are ignored. No dependency downloads or model requests. Both saved copies are rechecked and preserved.',
                )
              else ...[
                const Text(
                  'Stage the selected replacement and the exact captured support files below at their original relative paths, with fixed package settings. Both saved copies, peer bytes and the SDK are rechecked. No project configuration, hooks, commands, dependency downloads or model requests.',
                ),
                ..._supportScope(request),
              ],
              const Text(
                'Missing imports produce incomplete evidence. A clean result does not verify, build, test or authorize execution of the project.',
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
            child: const Text('Run isolated diagnostics'),
          ),
        ],
      ),
    );
    if (agreed != true ||
        !_currentPage(owner) ||
        !identical(owner.request, request)) {
      return;
    }
    await owner.diagnose(request);
  }

  List<Widget> _supportScope(ImportedDartDiagnosticsRequest request) => [
    if (request.supportManifest case final manifest?) ...[
      const Text('Captured support scope'),
      SelectableText('Selected file: ${manifest.selectedPath}'),
      SelectableText('Support manifest SHA-256: ${manifest.digest}'),
      Text(
        '${manifest.files.length} captured support files; ${manifest.aggregateBytes} total staged bytes.',
      ),
      for (final file in manifest.files)
        SelectableText(
          '${file.path}: ${file.byteLength} bytes; SHA-256 ${file.digest}',
        ),
      const Text(
        'Only selected-file findings are reported. Errors in support files may be absent even when the selected result is clean. Support files and the project remain unverified.',
      ),
    ],
  ];

  VoidCallback? _saveAction(ImportedDartDiagnosticsController owner) {
    if (!owner.canPrepareSave) return null;
    final result = owner.lastObserved;
    final previous = owner.savedObservation;
    return () async {
      if (_currentPage(owner) &&
          identical(result, owner.lastObserved) &&
          identical(previous, owner.savedObservation)) {
        await _saveObservation(owner);
      }
    };
  }

  Future<void> _saveObservation(ImportedDartDiagnosticsController owner) async {
    final selected = owner.prepareObservationSave();
    if (selected == null) return;
    if (!_currentPage(owner)) {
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
              'Save the exact replacement source text below, SDK identity and diagnostic findings locally. One historical observation is retained for this workspace. This does not rerun diagnostics, change source files, verify the project or grant execution permission.',
            ),
            if (selected.previous case final previous?)
              Text(
                'This replaces the previously saved observation from ${previous.observation.recordedAt.toIso8601String()}.',
              ),
            Text('Observed result: ${record.observation.status.name}'),
            if (record.request.supportManifest != null)
              const Text(
                'The captured support scope and byte identities are also stored locally; support file bodies are not included in this observation record.',
              ),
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

  List<Widget> _result(
    ImportedDartDiagnosticsObservation value, {
    required bool current,
    ImportedDartDiagnosticsRequest? request,
  }) => [
    const Divider(),
    Text(
      '${current ? 'Completed isolated diagnostics' : 'Historical isolated diagnostics'}: ${value.status.name}',
    ),
    SelectableText('Observed at: ${value.recordedAt.toIso8601String()}'),
    SelectableText('Diagnostics request SHA-256: ${value.requestDigest}'),
    if (request != null && request.digest == value.requestDigest) ...[
      SelectableText('Observed SDK: ${request.sdk.root}'),
      Text('Observed Dart version: ${request.sdk.version}'),
      SelectableText('Observed runtime SHA-256: ${request.sdk.runtimeHash}'),
      SelectableText('Observed analyzer SHA-256: ${request.sdk.analyzerHash}'),
      SelectableText('Observed libraries SHA-256: ${request.sdk.libraryHash}'),
      ..._supportScope(request),
    ],
    if (value.reason != null) Text('Unavailable reason: ${value.reason}'),
    if (value.status == ImportedDartDiagnosticsStatus.clean)
      const Text(
        'No findings in the isolated file. The project remains unverified.',
      ),
    if (value.status == ImportedDartDiagnosticsStatus.incomplete)
      const Text(
        'Imports are unresolved in isolation. This is incomplete evidence, not a project failure.',
      ),
    for (final d in value.diagnostics)
      SelectableText(
        '${d.severity} ${d.code} at ${d.line}:${d.column}: ${d.message}',
      ),
  ];

  List<Widget> _controls() {
    final owner = c;
    final revision = owner.reviewInputRevision;
    // An edit and tap can arrive before the next frame replaces the button.
    _displayedReviewRevision = revision;
    final request = owner.request;
    return [
      TextField(
        controller: _sdk,
        enabled: owner.canReview,
        decoration: const InputDecoration(
          labelText: 'Installed Dart SDK folder',
          hintText: '/path/to/dart-sdk',
        ),
        onChanged: (_) => owner.clearReview(),
      ),
      if (owner.canIncludeCapturedSupport || owner.includeCapturedSupport)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Include captured Dart support files'),
          subtitle: const Text(
            'Opt in to at most 3 other captured files, 32 KiB each and 64 KiB total. Only the selected file is diagnosed; no dependencies are fetched.',
          ),
          value: owner.includeCapturedSupport,
          onChanged: owner.busy
              ? null
              : (value) => owner.setIncludeCapturedSupport(value ?? false),
        ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton(
            onPressed: owner.canReview
                ? () async {
                    if (_currentPage(owner) &&
                        _displayedReviewRevision == revision) {
                      await owner.reviewSdk(_sdk.text);
                    }
                  }
                : null,
            child: const Text('Review SDK identity'),
          ),
          FilledButton(
            onPressed: owner.canDiagnose && request != null
                ? () => _consent(owner, request)
                : null,
            child: const Text('Review diagnostics consent'),
          ),
          OutlinedButton(
            onPressed: _saveAction(owner),
            child: const Text('Review observation save'),
          ),
          OutlinedButton(
            onPressed: owner.busy ? null : owner.reloadSavedObservation,
            child: const Text('Reload saved history'),
          ),
          if (owner.withdrawSaveAction case final withdraw?)
            OutlinedButton(
              onPressed: withdraw,
              child: const Text('Withdraw save confirmation'),
            ),
          if (owner.stopAction case final stop?)
            FilledButton(
              onPressed: stop,
              child: const Text('Stop diagnostics'),
            ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Isolated Dart diagnostics')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Review an installed Dart SDK, then explicitly consent to analyze the saved replacement as one isolated file. No project commands, configuration or hooks run.',
          ),
          const Text(
            'Analysis is bounded to one 16 KiB replacement, 100 findings and a short deadline. SDK review is limited to 2048 library files and 128 MiB. Results are dated evidence, never project verification or approval.',
          ),
          SelectableText('Selected replacement: ${c.comparison.selectedPath}'),
          SelectableText('Original copy: ${c.comparison.originalCopy}'),
          SelectableText('Proposed copy: ${c.comparison.proposedCopy}'),
          SelectableText('Comparison request SHA-256: ${c.comparison.digest}'),
          if (!c.supported)
            const Text(
              'Native diagnostics are unavailable on this platform. Saved histories remain readable.',
            ),
          if (c.busy) const LinearProgressIndicator(),
          if (c.error != null) SelectableText(c.error!),
          if (c.savedHistoryError != null) SelectableText(c.savedHistoryError!),
          if (c.saveError != null) SelectableText(c.saveError!),
          if (c.workerBlocked)
            const Text(
              'Another source worker owns cleanup. Wait for confirmed cleanup.',
            ),
          if (c.cleanupUncertain)
            const Text(
              'Worker cleanup is unconfirmed. Ownership remains held; new work is blocked.',
            ),
          ..._controls(),
          if (c.request case final request?) ...[
            SelectableText('Reviewed SDK: ${request.sdk.root}'),
            Text('Dart version: ${request.sdk.version}'),
            SelectableText('Runtime SHA-256: ${request.sdk.runtimeHash}'),
            SelectableText('Analyzer SHA-256: ${request.sdk.analyzerHash}'),
            SelectableText(
              'Library manifest SHA-256: ${request.sdk.libraryHash}',
            ),
            Text(
              'SDK libraries: ${request.sdk.libraryFiles} files, ${request.sdk.libraryBytes} bytes',
            ),
            SelectableText('Reviewed request SHA-256: ${request.digest}'),
            const Text('Exact saved replacement:'),
            SelectableText(request.replacement),
          ],
          if (c.result case final result?)
            if (c.resultCurrent ||
                c.savedObservation?.observation.recordJson != result.recordJson)
              ..._result(
                result,
                current: c.resultCurrent,
                request: c.resultRequest,
              ),
          if (c.lastObserved case final previous?)
            if (!identical(previous, c.result) &&
                c.savedObservation?.observation.recordJson !=
                    previous.recordJson)
              ..._result(
                previous,
                current: false,
                request: c.lastObservedRequest,
              ),
          if (c.savedObservation case final saved?) ...[
            const Divider(),
            const Text('Saved historical observation'),
            const Text(
              'Retained locally after separate save confirmation. This history does not restore review consent or execution authority.',
            ),
            ..._result(
              saved.observation,
              current: false,
              request: saved.request,
            ),
          ],
          if (c.stale)
            const Text(
              'Saved inputs changed. Reopen and compare the copies again.',
            ),
          const Text(
            'Original source, both copies, saved journals and last working outputs are preserved.',
          ),
        ],
      ),
    ),
  );
}
