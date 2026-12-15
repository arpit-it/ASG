// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:path/path.dart' as path;

import '../models/project_source_observation.dart';
import '../models/imported_source_context.dart';
import '../models/project_inspection.dart';
import '../services/inspected_folder_store.dart';
import '../services/requirements_store.dart';
import '../services/project_source_host.dart';
import '../services/project_source_host_factory.dart';
import '../services/runtime_setup_store.dart';
import 'base_controller.dart';

typedef ConfirmSourceRead = Future<bool> Function(
  ProjectSourceReadRequest request,
);

/// Manual read/review only. Never sends source file text to a model or storage.
class ProjectSourceController extends BaseController {
  ProjectSourceController({
    required this.root,
    required this._setupStore,
    ProjectSourceHost? host,
  }) : _host = host ?? createProjectSourceHost();
  final String root;
  final RuntimeSetupStore _setupStore;
  final ProjectSourceHost _host;
  bool _busy = false,
      _confirming = false,
      _stale = false,
      _stopped = false,
      _cleanupUncertain = false;
  String? _error;
  ProjectSourceObservation? _findings;
  ProjectSourceReadRequest? _capturedRequest;
  bool get supported => _host.supported;
  bool get busy => _busy;
  bool get confirming => _confirming;
  bool get stale => _stale;
  bool get cleanupUncertain => _cleanupUncertain;
  bool get canStop => _busy && !_stopped;
  String? get error => _error;
  ProjectSourceObservation? get findings => _findings;

  bool get canPrepareAdvisory =>
      !isDisposed &&
      !_busy &&
      !_stale &&
      !_cleanupUncertain &&
      _findings != null &&
      _capturedRequest != null;

  /// Captures current app requirements; does not read files or send context.
  ImportedSourceContext? prepareAdvisory(ProjectInspection inspection) {
    if (!canPrepareAdvisory) return null;
    try {
      if (inspection.root != root ||
          !InspectedFolderStore(_setupStore.records).load().contains(root)) {
        throw const FormatException();
      }
      final findings = _findings!;
      final context = ImportedSourceContext.capture(
        inspection: inspection,
        requirements: RequirementsStore(_setupStore.records)
            .load(InspectedFolderStore.workspaceId(root)),
        request: _capturedRequest!,
        observation: findings,
      );
      _error = null;
      update();
      return canPrepareAdvisory && identical(_findings, findings)
          ? context
          : null;
    } catch (_) {
      _error = 'Captured source context could not be prepared. Save the folder reference and review current source files and requirements.';
      update();
      return null;
    }
  }

  bool get canPreparePlan => canPrepareAdvisory;
  ImportedSourceContext? preparePlan(ProjectInspection inspection) =>
      prepareAdvisory(inspection);

  bool acceptsPreparedPlan(
    ImportedSourceContext expected,
    ProjectInspection inspection,
  ) {
    final current = preparePlan(inspection);
    if (current == null) return false;
    if (!expected.matches(current)) {
      _error = 'Captured planning inputs changed. Review source and requirements again.';
      update();
      return false;
    }
    return canPreparePlan;
  }

  void invalidateSelection() {
    if (isDisposed || _busy) return;
    _stale = _findings != null;
    update();
  }

  bool _absolute(String value) =>
      path.isAbsolute(value) &&
      path.normalize(value) == value &&
      utf8.encode(value).length <= 4096 &&
      !value.contains(RegExp(r'[\x00-\x1f\x7f]'));

  Future<void> read(
    List<String> selectedPaths, {
    ConfirmSourceRead? confirm,
  }) async {
    if (isDisposed || _busy || _cleanupUncertain) return;
    if (!supported) {
      _error = 'Source file reads are unavailable on this host.';
      update();
      return;
    }
    _busy = true;
    _stopped = false;
    _error = null;
    _stale = _findings != null;
    update();
    try {
      if (isDisposed || _stopped) return;
      final python = _setupStore.load().python;
      if (!_absolute(root) ||
          root == path.separator ||
          !_absolute(python) ||
          path.equals(root.toLowerCase(), python.toLowerCase()) ||
          path.isWithin(root.toLowerCase(), python.toLowerCase())) {
        throw const FormatException();
      }
      final request = ProjectSourceReadRequest(
        root: root,
        python: python,
        selectedPaths: selectedPaths,
      );
      if (confirm == null) {
        _error = 'Confirm the selected source file read before continuing.';
        return;
      }
      _confirming = true;
      update();
      if (isDisposed || _stopped) return;
      final approved = await confirm(request);
      _confirming = false;
      update();
      if (isDisposed || _stopped) return;
      if (!approved) {
        _error = 'Source file read cancelled.';
        return;
      }
      if (_setupStore.load().python != request.python) {
        throw const FormatException();
      }
      final result = await _host.inspect(request);
      if (isDisposed || _stopped) return;
      if (result.selectedPaths.join('|') != request.selectedPaths.join('|')) {
        throw const FormatException();
      }
      if (result.status != ProjectSourceStatus.observed) {
        final guidance = _refusalGuidance(result);
        if (guidance == null) throw const FormatException();
        _error = guidance;
        return;
      }
      _findings = result;
      _capturedRequest = request;
      _stale = false;
    } catch (_) {
      if (!isDisposed && !_stopped) _error = 'Source files could not be read. Check selected files and the configured absolute Python path.';
    } finally {
      try {
        await _host.cancel();
      } catch (_) {
        _cleanupUncertain = true;
        _stale = _findings != null;
        _error = 'Source file helper cleanup could not be confirmed. Reopen after reconciliation.';
      }
      _confirming = false;
      _busy = false;
      update();
    }
  }

  String? _refusalGuidance(ProjectSourceObservation value) => switch ((
    value.status,
    value.reason,
  )) {
    (ProjectSourceStatus.invalid, 'source_missing') => 'Selected source files were not found. Check the selected files, then read again.',
    (ProjectSourceStatus.invalid, 'source_too_large' || 'sources_too_large') => 'The selected source files exceed the supported limits: 32 KiB per file and 64 KiB total. Reduce them outside this app, then read again.',
    (ProjectSourceStatus.invalid, 'source_encoding') => 'Selected source files must be UTF-8 text without NUL bytes. Repair the files outside this app, then read again.',
    (
      ProjectSourceStatus.changed,
      'source_changed' || 'directory_changed' || 'missing_source_appeared',
    ) =>
      'Selected source files changed while reading. Check the files and read again.',
    (
      ProjectSourceStatus.unsupported,
      'unsafe_source' ||
          'directory_indirection' ||
          'root_path_subset' ||
          'posix_nofollow_unavailable' ||
          'duplicate_source_identity',
    ) =>
      'The selected source files or folder layout are unsupported. Use contained, distinct regular files on a supported host; do not bypass the read checks.',
    (ProjectSourceStatus.unavailable, 'invalid_root' || 'source_unavailable') => 'Selected source files could not be accessed. Check the folder, read access and configured Python path, then retry.',
    _ => null,
  };

  Future<void> cancel() async {
    if (isDisposed || !canStop) return;
    _stopped = true;
    _stale = _findings != null;
    _error = 'Source file read stopped. Close any open confirmation to finish.';
    update();
    try {
      await _host.cancel();
    } catch (_) {
      _cleanupUncertain = true;
      _error = 'Source file helper cleanup could not be confirmed.';
      update();
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    super.dispose();
    unawaited(_host.dispose().catchError((Object _) {}));
  }
}
