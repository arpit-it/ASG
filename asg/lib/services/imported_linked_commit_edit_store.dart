// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/foundation.dart';

import '../models/imported_linked_commit_copy_record.dart';
import '../models/imported_linked_commit_edit_request.dart';
import '../models/imported_linked_commit_edit_record.dart';
import '../models/imported_linked_commit_edit_observation.dart';
import '../models/imported_linked_commit_proposal_record.dart';
import '../models/project_inspection.dart';
import 'imported_linked_commit_copy_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';

enum LinkedEditJournalAction { decode, begin, settle, acknowledge }

/// Immutable codec work only; no storage, consent, worker tokens or native IO.
final class LinkedEditJournalJob {
  const LinkedEditJournalJob._(
    this.action,
    this.root,
    this.raw, {
    this.request,
    this.result,
    this.at,
    this.unconfirmed = false,
    this.original,
    this.saved,
    this.python,
  });
  final LinkedEditJournalAction action;
  final String root;
  final String? raw, python;
  final ImportedLinkedCommitEditRequest? request;
  final ImportedLinkedCommitEditObservation? result;
  final DateTime? at;
  final bool unconfirmed;
  final ImportedLinkedCommitCopyRecord? original;
  final ImportedLinkedCommitProposalRecord? saved;
}

ImportedLinkedCommitEditRecord runLinkedEditJournalJob(
  LinkedEditJournalJob job,
) {
  final record = job.raw == null
      ? ImportedLinkedCommitEditRecord.empty(job.root)
      : ImportedLinkedCommitEditRecord.decode(job.raw!);
  if (record.root != job.root) {
    throw StateError('Saved proposed-copy root changed.');
  }
  switch (job.action) {
    case LinkedEditJournalAction.decode:
      return record;
    case LinkedEditJournalAction.begin:
      final request = job.request!;
      final rebuilt = ImportedLinkedCommitEditRequest.create(
        copyHistory: job.original!,
        saved: job.saved!,
        currentPlan: job.saved!.plan,
        reviewed: request.reviewed,
        observation: request.observation,
        python: job.python!,
        destination: request.destination,
        attemptId: request.attemptId,
      );
      if (!rebuilt.matches(request)) {
        throw StateError('Reviewed proposed copy changed.');
      }
      return record.begin(rebuilt, job.at!);
    case LinkedEditJournalAction.settle:
      return record.settle(
        job.request!,
        job.result,
        job.at!,
        unconfirmed: job.unconfirmed,
      );
    case LinkedEditJournalAction.acknowledge:
      return record.acknowledge(job.at!);
  }
}

Future<ImportedLinkedCommitEditRecord> _computeJournal(
  LinkedEditJournalJob job,
) => compute(runLinkedEditJournalJob, job);

final class ImportedLinkedCommitEditHistory {
  ImportedLinkedCommitEditHistory._(this.record, Map<String, String?> inputs)
    : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitEditRecord record;
  final Map<String, String?> inputs;
}

final class ImportedLinkedCommitEditSelection {
  ImportedLinkedCommitEditSelection._(
    this.saved,
    this.python,
    this.history,
    this.copyHistory,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitProposalRecord saved;
  final String python;
  final ImportedLinkedCommitEditRecord history;
  final ImportedLinkedCommitCopyRecord copyHistory;
  final Map<String, String?> inputs;
}

/// Async codec work with main-session lease/CAS fences. Never dispatches a host.
class ImportedLinkedCommitEditStore {
  ImportedLinkedCommitEditStore(
    this.records, {
    Future<ImportedLinkedCommitEditRecord> Function(LinkedEditJournalJob)?
    journalRunner,
  }) : _journal = journalRunner ?? _computeJournal;
  final RecordStorage records;
  final Future<ImportedLinkedCommitEditRecord> Function(LinkedEditJournalJob)
  _journal;
  static const prefix = 'studio.importedLinkedCommitEdit.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  static const _changed =
      'Linked proposed-copy inputs changed. Reload or reopen the app.';
  ImportedLinkedCommitCopyStore get _copies =>
      ImportedLinkedCommitCopyStore(records);
  bool get readBusy => _copies.readBusy;
  Object acquire() => _copies.acquire();
  void release(Object lease) => _copies.release(lease);
  void requireLease(Object lease) => _copies.requireLease(lease);
  void requireInputs(Map<String, String?> inputs) =>
      _copies.requireInputs(inputs);

  Future<void>? refresh(String root, {required bool includeReview}) {
    final storage = records;
    return storage is LinkedEditStorage
        ? storage.refreshLinkedEdit(root, includeReview: includeReview)
        : null;
  }

  Future<ImportedLinkedCommitEditHistory> history(
    String root, {
    void Function()? alive,
  }) async {
    try {
      alive?.call();
      final target = key(root), raw = records.getString(key(root));
      final record = await _journal(
        LinkedEditJournalJob._(LinkedEditJournalAction.decode, root, raw),
      );
      alive?.call();
      requireInputs({target: raw});
      if (record.root != root) throw StateError(_changed);
      return ImportedLinkedCommitEditHistory._(record, {target: raw});
    } catch (_) {
      throw StateError(
        'Linked proposed-copy history could not be reopened. Existing records are retained.',
      );
    }
  }

  Future<ImportedLinkedCommitEditSelection> read(
    ProjectInspection inspection, {
    required Object lease,
    void Function()? alive,
    String? expectedCopyDigest,
  }) async {
    alive?.call();
    requireLease(lease);
    final current = _copies.read(inspection);
    final journal = await history(inspection.root, alive: alive);
    alive?.call();
    requireLease(lease);
    if (current.history.needsRecovery ||
        current.history.lastPrepared == null ||
        current.history.lastPrepared!.request.saved.encode() !=
            current.saved.encode() ||
        (expectedCopyDigest != null &&
            current.history.digest != expectedCopyDigest)) {
      throw StateError(_changed);
    }
    final inputs = {...current.inputs, ...journal.inputs};
    requireInputs(inputs);
    return ImportedLinkedCommitEditSelection._(
      current.saved,
      current.python,
      journal.record,
      current.history,
      inputs,
    );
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
    ImportedLinkedCommitEditRecord record,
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
    final storage = records;
    if (storage is! ConditionalRecordStorage || !frozen.containsKey(target)) {
      throw StateError(_changed);
    }
    await storage.commitRecords(
      expected: frozen,
      updates: {target: record.recordJson},
      authorize: check,
    );
    alive();
    requireLease(lease);
    requireInputs({...frozen, target: record.recordJson});
  }

  Future<ImportedLinkedCommitEditSelection> begin(
    ImportedLinkedCommitEditSelection selected,
    ImportedLinkedCommitEditRequest request,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    final pending = await _journal(
      LinkedEditJournalJob._(
        LinkedEditJournalAction.begin,
        request.root,
        selected.history.recordJson,
        request: request,
        at: at,
        original: selected.copyHistory,
        saved: selected.saved,
        python: selected.python,
      ),
    );
    if (pending.latest?.phase != ImportedLinkedCommitEditPhase.pending ||
        pending.latest?.request.digest != request.digest) {
      throw StateError(_changed);
    }
    await _write(selected.inputs, pending, alive, lease: lease);
    return ImportedLinkedCommitEditSelection._(
      selected.saved,
      selected.python,
      pending,
      selected.copyHistory,
      {...selected.inputs, key(request.root): pending.recordJson},
    );
  }

  Future<ImportedLinkedCommitEditRecord> complete(
    ImportedLinkedCommitEditSelection pending,
    ImportedLinkedCommitEditRequest request,
    ImportedLinkedCommitEditObservation result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    requireInputs(pending.inputs);
    final record = await _journal(
      LinkedEditJournalJob._(
        LinkedEditJournalAction.settle,
        request.root,
        pending.history.recordJson,
        request: request,
        result: result,
        at: at,
      ),
    );
    await _write(pending.inputs, record, alive, lease: lease);
    return record;
  }

  /// Journal-only late settlement. It never promotes a receipt after changed inputs.
  Future<ImportedLinkedCommitEditRecord> recover(
    ImportedLinkedCommitEditSelection pending,
    ImportedLinkedCommitEditRequest request,
    ImportedLinkedCommitEditObservation? result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    final record = await _journal(
      LinkedEditJournalJob._(
        LinkedEditJournalAction.settle,
        request.root,
        pending.history.recordJson,
        request: request,
        result: result,
        at: at,
        unconfirmed: true,
      ),
    );
    await _write(
      {key(request.root): pending.inputs[key(request.root)]},
      record,
      alive,
      lease: lease,
    );
    return record;
  }

  Future<ImportedLinkedCommitEditRecord> acknowledge(
    ImportedLinkedCommitEditHistory selected,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    final record = await _journal(
      LinkedEditJournalJob._(
        LinkedEditJournalAction.acknowledge,
        selected.record.root,
        selected.record.recordJson,
        at: at,
      ),
    );
    await _write(selected.inputs, record, alive, lease: lease);
    return record;
  }
}
