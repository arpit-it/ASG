// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../models/imported_linked_commit_copy_record.dart';
import '../models/imported_linked_commit_copy_request.dart';
import '../models/imported_linked_commit_copy_observation.dart';
import '../models/imported_linked_commit_proposal_record.dart';
import '../models/project_inspection.dart';
import 'imported_linked_commit_proposal_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';

final class ImportedLinkedCommitCopyHistory {
  ImportedLinkedCommitCopyHistory._(this.record, Map<String, String?> inputs)
    : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitCopyRecord record;
  final Map<String, String?> inputs;
}

final class ImportedLinkedCommitCopySelection {
  ImportedLinkedCommitCopySelection._(
    this.saved,
    this.python,
    this.history,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitProposalRecord saved;
  final String python;
  final ImportedLinkedCommitCopyRecord history;
  final Map<String, String?> inputs;
}

/// Durable app admission/history only, never performs a native copy or reads disk.
class ImportedLinkedCommitCopyStore {
  ImportedLinkedCommitCopyStore(this.records);
  final RecordStorage records;
  static const prefix = 'studio.importedLinkedCommitCopy.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  static const _runtime = 'studio.runtimeSetup.v1';
  static const _changed =
      'Saved immutable-copy inputs changed. Reload or reopen the app.';
  ImportedLinkedCommitProposalStore get _proposals =>
      ImportedLinkedCommitProposalStore(records);
  bool get readBusy => _proposals.readBusy;
  Object acquire() => _proposals.acquire();
  void release(Object token) => _proposals.release(token);
  void requireLease(Object token) => _proposals.requireLease(token);

  Future<void>? refresh(String root, {required bool includeReview}) {
    final storage = records;
    return storage is LinkedCopyStorage
        ? storage.refreshLinkedCopy(root, includeReview: includeReview)
        : null;
  }

  ImportedLinkedCommitCopyHistory history(String root) {
    try {
      final target = key(root), raw = records.getString(key(root));
      final value = raw == null
          ? ImportedLinkedCommitCopyRecord.empty(root)
          : ImportedLinkedCommitCopyRecord.decode(raw);
      if (value.root != root) throw StateError(_changed);
      return ImportedLinkedCommitCopyHistory._(value, {target: raw});
    } catch (_) {
      throw StateError(
        'Linked original-baseline copy history could not be reopened. Existing records are retained.',
      );
    }
  }

  ImportedLinkedCommitCopySelection read(ProjectInspection inspection) {
    try {
      final proposal = ImportedLinkedCommitProposalStore(records);
      final saved = proposal.history(inspection.root).record;
      if (saved == null) throw StateError(_changed);
      final selected = proposal.read(inspection, saved.context);
      final runtime = records.getString(_runtime);
      final python = RuntimeSetupStore(records).load().python;
      final savedHistory = history(inspection.root);
      if (jsonEncode(selected.plan.toJson()) !=
              jsonEncode(saved.plan.toJson()) ||
          python.isEmpty ||
          python != saved.context.sourceRecord.request.roots.python) {
        throw StateError(_changed);
      }
      final inputs = {
        ...selected.inputs,
        _runtime: runtime,
        ...savedHistory.inputs,
      };
      requireInputs(inputs);
      return ImportedLinkedCommitCopySelection._(
        saved,
        python,
        savedHistory.record,
        inputs,
      );
    } catch (_) {
      throw StateError(
        'A current approved linked comparison and trusted Python configuration are required. Reload after reviewing saved inputs.',
      );
    }
  }

  void requireInputs(Map<String, String?> inputs) {
    if (inputs.entries.any((e) => records.getString(e.key) != e.value)) {
      throw StateError(_changed);
    }
  }

  Future<void> verify(
    Map<String, String?> inputs,
    void Function() alive, {
    required Object lease,
  }) async {
    final frozen = Map<String, String?>.unmodifiable(inputs);
    void check() {
      alive();
      requireLease(lease);
      requireInputs(frozen);
    }

    check();
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    await storage.commitRecords(
      expected: frozen,
      updates: const {},
      authorize: check,
    );
    check();
  }

  Future<void> _write(
    Map<String, String?> inputs,
    ImportedLinkedCommitCopyRecord record,
    void Function() alive, {
    required Object lease,
  }) async {
    final frozen = Map<String, String?>.unmodifiable(inputs),
        target = key(record.root);
    void check() {
      alive();
      requireLease(lease);
      requireInputs(frozen);
    }

    check();
    final checked = ImportedLinkedCommitCopyRecord.decode(record.recordJson),
        storage = records;
    if (storage is! ConditionalRecordStorage || !frozen.containsKey(target)) {
      throw StateError(_changed);
    }
    await storage.commitRecords(
      expected: frozen,
      updates: {target: checked.recordJson},
      authorize: check,
    );
    alive();
    requireLease(lease);
    requireInputs({...frozen, target: checked.recordJson});
  }

  Future<ImportedLinkedCommitCopySelection> begin(
    ImportedLinkedCommitCopySelection selected,
    ImportedLinkedCommitCopyRequest request,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    if (request.root != selected.saved.root ||
        request.python != selected.python ||
        request.historyDigest != selected.saved.digest ||
        request.contextDigest != selected.saved.context.digest ||
        request.planDigest != selected.saved.proposal.planDigest ||
        request.proposalDigest != selected.saved.proposal.digest) {
      throw StateError(_changed);
    }
    final rebuilt = ImportedLinkedCommitCopyRequest.create(
      saved: selected.saved,
      destination: request.destination,
      attemptId: request.attemptId,
    );
    if (!rebuilt.matches(request)) throw StateError(_changed);
    final pending = selected.history.begin(request, at);
    await _write(selected.inputs, pending, alive, lease: lease);
    return ImportedLinkedCommitCopySelection._(
      selected.saved,
      selected.python,
      pending,
      {...selected.inputs, key(request.root): pending.recordJson},
    );
  }

  Future<ImportedLinkedCommitCopyRecord> complete(
    ImportedLinkedCommitCopySelection selected,
    ImportedLinkedCommitCopyRequest request,
    ImportedLinkedCommitCopyObservation result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    final value = selected.history.settle(request, result, at);
    await _write(selected.inputs, value, alive, lease: lease);
    return value;
  }

  /// Recovery can outlive plan changes; compare only the exact pending journal.
  /// It never promotes a prepared receipt or revives approval.
  Future<ImportedLinkedCommitCopyRecord> recover(
    ImportedLinkedCommitCopySelection pending,
    ImportedLinkedCommitCopyRequest request,
    ImportedLinkedCommitCopyObservation? result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    final value = pending.history.settle(
      request,
      result,
      at,
      unconfirmed: true,
    );
    await _write(
      {key(request.root): pending.inputs[key(request.root)]},
      value,
      alive,
      lease: lease,
    );
    return value;
  }

  Future<ImportedLinkedCommitCopyRecord> acknowledge(
    ImportedLinkedCommitCopyHistory selected,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    final value = selected.record.acknowledge(at);
    await _write(selected.inputs, value, alive, lease: lease);
    return value;
  }
}
