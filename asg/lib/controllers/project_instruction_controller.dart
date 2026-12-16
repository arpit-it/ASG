// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:path/path.dart' as path;
import 'package:flutter/foundation.dart';

import '../models/project_instruction_observation.dart';
import '../models/project_inspection.dart';
import '../models/imported_document_context.dart';
import '../services/inspected_folder_store.dart';
import '../services/requirements_store.dart';
import '../services/project_instruction_host.dart';
import '../services/project_instruction_host_factory.dart';
import '../services/runtime_setup_store.dart';
import '../services/record_storage.dart';
import '../services/saved_linked_source_document_advisory_store.dart'
    show ProjectInstructionAdvisoryCapture;
import 'base_controller.dart';

typedef ConfirmInstructionRead = Future<bool> Function(
  ProjectInstructionReadRequest request,
);

/// Exact view-owned capture identity; never a durable document record or permission.
final class _OwnedInstructionAdvisoryCapture
    implements ProjectInstructionAdvisoryCapture {
  _OwnedInstructionAdvisoryCapture(
    this._owner,
    this.context,
    this._request,
    this._findings,
    this.runtimeRaw,
  );
  final ProjectInstructionController _owner;
  @override
  final ImportedDocumentContext context;
  final ProjectInstructionReadRequest _request;
  final ProjectInstructionObservation _findings;
  @override
  final String? runtimeRaw;
  @override
  bool ownsDocumentReview(Object owner) => identical(_owner, owner);
  @override
  void requireCurrent(ProjectInspection inspection, RecordStorage records) {
    if (!_owner._matchesAdvisoryCapture(this, inspection, records)) {
      throw StateError(
        'Captured repository documents changed or were withdrawn.',
      );
    }
  }
}

/// Manual read/review only. Never sends document text to a model or storage.
class ProjectInstructionController extends BaseController {
  ProjectInstructionController({
    required this.root,
    required this._setupStore,
    ProjectInstructionHost? host,
  }) : _host = host ?? createProjectInstructionHost();
  final _retirement = ValueNotifier<bool>(false);

  /// Final lifecycle signal only; it grants no read or planning authority.
  ValueListenable<bool> get retirement => _retirement;
  bool _retired = false, _notifierDisposed = false;
  int _notificationDepth = 0;
  @override
  bool get isDisposed => _retired || super.isDisposed;
  @override
  void update() {
    if (isDisposed) return;
    _notificationDepth++;
    try {
      super.update();
    } finally {
      _notificationDepth--;
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (!_retired || _notificationDepth != 0 || _notifierDisposed) return;
    _notifierDisposed = true;
    super.dispose();
  }

  final String root;
  final RuntimeSetupStore _setupStore;
  final ProjectInstructionHost _host;
  bool _busy = false,
      _confirming = false,
      _stale = false,
      _stopped = false,
      _cleanupUncertain = false;
  String? _error;
  ProjectInstructionObservation? _findings;
  ProjectInstructionReadRequest? _capturedRequest;
  bool get supported => _host.supported;
  bool get busy => _busy;
  bool get confirming => _confirming;
  bool get stale => _stale;
  bool get cleanupUncertain => _cleanupUncertain;
  bool get canStop => _busy && !_stopped;
  String? get error => _error;
  ProjectInstructionObservation? get findings => _findings;

  bool get canPreparePlan =>
      !isDisposed &&
      !_busy &&
      !_stale &&
      !_cleanupUncertain &&
      _findings != null &&
      _capturedRequest != null;

  bool ownsRecords(RecordStorage records) =>
      identical(_setupStore.records, records);

  /// Pure capture/matching: safe to use inside a conditional transaction guard.
  ProjectInstructionAdvisoryCapture captureAdvisory(
    ProjectInspection inspection,
  ) {
    if (!canPreparePlan ||
        confirming ||
        error != null ||
        inspection.root != root ||
        !InspectedFolderStore(_setupStore.records).load().contains(root) ||
        _setupStore.load().python != _capturedRequest!.python) {
      throw StateError('Review matching repository documents again.');
    }
    final request = _capturedRequest!, findings = _findings!;
    final context = ImportedDocumentContext.capture(
      inspection: inspection,
      requirements: RequirementsStore(_setupStore.records)
          .load(InspectedFolderStore.workspaceId(root)),
      request: request,
      observation: findings,
    );
    final runtimeRaw = _setupStore.records.getString('studio.runtimeSetup.v1');
    if (!canPreparePlan ||
        confirming ||
        error != null ||
        !identical(request, _capturedRequest) ||
        !identical(findings, _findings)) {
      throw StateError('Repository document capture changed during review.');
    }
    return _OwnedInstructionAdvisoryCapture(
      this,
      context,
      request,
      findings,
      runtimeRaw,
    );
  }

  bool _matchesAdvisoryCapture(
    _OwnedInstructionAdvisoryCapture capture,
    ProjectInspection inspection,
    RecordStorage records,
  ) {
    try {
      if (!identical(capture._owner, this) ||
          !ownsRecords(records) ||
          !identical(capture._request, _capturedRequest) ||
          !identical(capture._findings, _findings) ||
          capture.runtimeRaw != records.getString('studio.runtimeSetup.v1')) {
        return false;
      }
      final current = captureAdvisory(inspection);
      return canPreparePlan &&
          !confirming &&
          error == null &&
          identical(capture._request, _capturedRequest) &&
          identical(capture._findings, _findings) &&
          capture.runtimeRaw == current.runtimeRaw &&
          capture.context.matches(current.context);
    } catch (_) {
      return false;
    }
  }

  /// Captures current app requirements; does not read files or save a plan.
  ImportedDocumentContext? preparePlan(ProjectInspection inspection) {
    if (!canPreparePlan) return null;
    try {
      if (inspection.root != root ||
          !InspectedFolderStore(_setupStore.records).load().contains(root)) {
        throw const FormatException();
      }
      final findings = _findings!;
      final context = ImportedDocumentContext.capture(
        inspection: inspection,
        requirements: RequirementsStore(_setupStore.records)
            .load(InspectedFolderStore.workspaceId(root)),
        request: _capturedRequest!,
        observation: findings,
      );
      _error = null;
      update();
      return canPreparePlan && identical(_findings, findings) ? context : null;
    } catch (_) {
      _error = 'Planning context could not be prepared. Save the folder reference and review current documents and requirements.';
      update();
      return null;
    }
  }

  bool acceptsPreparedPlan(
    ImportedDocumentContext expected,
    ProjectInspection inspection,
  ) {
    final current = preparePlan(inspection);
    if (current == null) return false;
    if (!expected.matches(current)) {
      _error = 'Captured planning inputs changed. Review documents and requirements again.';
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
    ConfirmInstructionRead? confirm,
  }) async {
    if (isDisposed || _busy || _cleanupUncertain) return;
    if (!supported) {
      _error = 'Document reads are unavailable on this host.';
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
      final request = ProjectInstructionReadRequest(
        root: root,
        python: python,
        selectedPaths: selectedPaths,
      );
      if (confirm == null) {
        _error = 'Confirm the selected document read before continuing.';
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
        _error = 'Document read cancelled.';
        return;
      }
      final result = await _host.inspect(request);
      if (isDisposed || _stopped) return;
      if (result.selectedPaths.join('|') != request.selectedPaths.join('|')) {
        throw const FormatException();
      }
      if (result.status != ProjectInstructionStatus.observed) {
        final guidance = _refusalGuidance(result);
        if (guidance == null) throw const FormatException();
        _error = guidance;
        return;
      }
      _findings = result;
      _capturedRequest = request;
      _stale = false;
    } catch (_) {
      if (!isDisposed && !_stopped) _error = 'Documents could not be read. Check selected files and the configured absolute Python path.';
    } finally {
      try {
        await _host.cancel();
      } catch (_) {
        _cleanupUncertain = true;
        _stale = _findings != null;
        _error = 'Document helper cleanup could not be confirmed. Reopen after reconciliation.';
      }
      _confirming = false;
      _busy = false;
      update();
    }
  }

  String? _refusalGuidance(ProjectInstructionObservation value) => switch ((
    value.status,
    value.reason,
  )) {
    (ProjectInstructionStatus.invalid, 'document_missing') => 'Selected documents were not found. Check the selected files, then read again.',
    (
      ProjectInstructionStatus.invalid,
      'document_too_large' || 'documents_too_large',
    ) =>
      'The selected documents exceed the supported limits: 32 KiB per document and 64 KiB total. Reduce them outside this app, then read again.',
    (ProjectInstructionStatus.invalid, 'document_encoding') => 'Selected documents must be UTF-8 text without NUL bytes. Repair the files outside this app, then read again.',
    (
      ProjectInstructionStatus.changed,
      'document_changed' || 'directory_changed' || 'missing_document_appeared',
    ) =>
      'Selected documents changed while reading. Check the files and read again.',
    (
      ProjectInstructionStatus.unsupported,
      'unsafe_document' ||
          'directory_indirection' ||
          'root_path_subset' ||
          'posix_nofollow_unavailable',
    ) =>
      'The selected document or folder layout is unsupported. Use regular contained files on a supported host; do not bypass the read checks.',
    (
      ProjectInstructionStatus.unavailable,
      'invalid_root' || 'document_unavailable',
    ) =>
      'Selected documents could not be accessed. Check the folder, read access and configured Python path, then retry.',
    _ => null,
  };

  Future<void> cancel() async {
    if (isDisposed || !canStop) return;
    _stopped = true;
    _stale = _findings != null;
    _error = 'Document read stopped. Close any open confirmation to finish.';
    update();
    try {
      await _host.cancel();
    } catch (_) {
      _cleanupUncertain = true;
      _error = 'Document helper cleanup could not be confirmed.';
      update();
    }
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    var delivered = false;
    try {
      try {
        _retirement.value = true;
        delivered = true;
      } finally {
        // A throwing Flutter error reporter can abort ChangeNotifier dispatch
        // before its internal depth unwinds. Quarantine this one-way signal
        // rather than disposing or ever notifying it again in that case.
        if (delivered) _retirement.dispose();
      }
    } finally {
      try {
        _disposeNotifier();
      } finally {
        unawaited(_host.dispose().catchError((Object _) {}));
      }
    }
  }
}
