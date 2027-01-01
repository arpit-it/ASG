// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/foundation.dart';

import '../models/imported_joint_commit_copy_record.dart';
import '../models/imported_joint_commit_edit_request.dart';
import '../models/imported_joint_commit_edit_record.dart';
import '../models/imported_joint_commit_edit_observation.dart';
import '../models/imported_joint_commit_proposal_record.dart';
import '../models/project_inspection.dart';
import 'imported_joint_commit_copy_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';

enum JointEditJournalAction { decode, begin, settle, acknowledge }

/// Immutable codec work only; no storage, consent, worker tokens or native IO.
final class JointEditJournalJob {
  const JointEditJournalJob._(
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
  final JointEditJournalAction action;
  final String root;
  final String? raw, python;
  final ImportedJointCommitEditRequest? request;
  final ImportedJointCommitEditObservation? result;
  final DateTime? at;
  final bool unconfirmed;
  final ImportedJointCommitCopyRecord? original;
  final ImportedJointCommitProposalRecord? saved;
}

ImportedJointCommitEditRecord runJointEditJournalJob(JointEditJournalJob job) {
  final record = job.raw == null
      ? ImportedJointCommitEditRecord.empty(job.root)
      : ImportedJointCommitEditRecord.decode(job.raw!);
  if (record.root != job.root) {
    throw StateError('Saved proposed-copy root changed.');
  }
  switch (job.action) {
    case JointEditJournalAction.decode:
      return record;
    case JointEditJournalAction.begin:
      final request = job.request!;
      final rebuilt = ImportedJointCommitEditRequest.create(
        copyHistory: job.original!,
        saved: job.saved!,
        currentPlan: job.saved!.proposal.plan,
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
    case JointEditJournalAction.settle:
      return record.settle(
        job.request!,
        job.result,
        job.at!,
        unconfirmed: job.unconfirmed,
      );
    case JointEditJournalAction.acknowledge:
      return record.acknowledge(job.at!);
  }
}

Future<ImportedJointCommitEditRecord> _computeJournal(
  JointEditJournalJob job,
) => compute(runJointEditJournalJob, job);

final class ImportedJointCommitEditHistory {
  ImportedJointCommitEditHistory._(this.record, Map<String, String?> inputs)
    : inputs = Map.unmodifiable(inputs);
  final ImportedJointCommitEditRecord record;
  final Map<String, String?> inputs;
}

final class ImportedJointCommitEditSelection {
  ImportedJointCommitEditSelection._(
    this._owner,
    this.saved,
    this.python,
    this.history,
    this.copyHistory,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedJointCommitEditStore _owner;
  final ImportedJointCommitProposalRecord saved;
  final String python;
  final ImportedJointCommitEditRecord history;
  final ImportedJointCommitCopyRecord copyHistory;
  final Map<String, String?> inputs;
}

/// Async codec work with main-session lease/CAS fences. Never dispatches a host.
class ImportedJointCommitEditStore {
  ImportedJointCommitEditStore(
    this.records, {
    this.original,
    Future<ImportedJointCommitEditRecord> Function(JointEditJournalJob)?
    journalRunner,
  }) : _journal = journalRunner ?? _computeJournal;
  final JointOriginalCopyCapture? original;
  final RecordStorage records;
  final Future<ImportedJointCommitEditRecord> Function(JointEditJournalJob)
  _journal;
  static const prefix = 'studio.importedJointCommitEdit.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  static const _changed =
      'Joint proposed-copy inputs changed. Reload or reopen the app.';
  ImportedJointCommitCopyStore get _copies =>
      ImportedJointCommitCopyStore(records, original: original);
  bool get readBusy => _copies.readBusy;
  Object acquire() => _copies.acquire();
  void release(Object lease) => _copies.release(lease);
  void requireLease(Object lease) => _copies.requireLease(lease);
  void requireInputs(Map<String, String?> inputs) =>
      _copies.requireInputs(inputs);

  Future<void>? refreshHistory(String root) {
    final storage = records;
    return storage is JointEditHistoryStorage
        ? storage.refreshJointEditHistory(root)
        : null;
  }

  Future<ImportedJointCommitEditHistory> history(
    String root, {
    void Function()? alive,
  }) async {
    try {
      alive?.call();
      final target = key(root), raw = records.getString(key(root));
      final record = await _journal(
        JointEditJournalJob._(JointEditJournalAction.decode, root, raw),
      );
      alive?.call();
      requireInputs({target: raw});
      alive?.call();
      if (record.root != root) throw StateError(_changed);
      alive?.call();
      return ImportedJointCommitEditHistory._(record, {target: raw});
    } catch (_) {
      throw StateError(
        'Joint proposed-copy history could not be reopened. Existing records are retained.',
      );
    }
  }

  Future<ImportedJointCommitEditSelection> read(
    ProjectInspection inspection, {
    required Object lease,
    void Function()? alive,
    String? expectedCopyDigest,
  }) async {
    alive?.call();
    requireLease(lease);
    original?.requireCurrent();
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
    original?.requireCurrent();
    requireInputs(inputs);
    original?.requireCurrent();
    alive?.call();
    requireLease(lease);
    return ImportedJointCommitEditSelection._(
      this,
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
      alive();
      requireLease(lease);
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
    ImportedJointCommitEditRecord record,
    void Function() alive, {
    required Object lease,
    bool recoveryOnly = false,
  }) async {
    final frozen = Map<String, String?>.unmodifiable(inputs),
        target = key(record.root);
    void requireOwner() {
      if (!recoveryOnly) {
        final capture = original;
        if (capture == null) {
          throw StateError('Original joint proposal owner required.');
        }
        capture.requireCurrent();
      }
    }

    void check() {
      alive();
      requireOwner();
      requireLease(lease);
      requireInputs(frozen);
      alive();
      requireOwner();
      requireLease(lease);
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
    alive();
    requireOwner();
    requireLease(lease);
  }

  Future<ImportedJointCommitEditSelection> begin(
    ImportedJointCommitEditSelection selected,
    ImportedJointCommitEditRequest request,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    if (!identical(selected._owner, this)) throw StateError(_changed);
    original?.requireCurrent();
    requireInputs(selected.inputs);
    final pending = await _journal(
      JointEditJournalJob._(
        JointEditJournalAction.begin,
        request.root,
        selected.history.recordJson,
        request: request,
        at: at,
        original: selected.copyHistory,
        saved: selected.saved,
        python: selected.python,
      ),
    );
    if (pending.latest?.phase != ImportedJointCommitEditPhase.pending ||
        pending.latest?.request.digest != request.digest) {
      throw StateError(_changed);
    }
    await _write(selected.inputs, pending, alive, lease: lease);
    return ImportedJointCommitEditSelection._(
      this,
      selected.saved,
      selected.python,
      pending,
      selected.copyHistory,
      {...selected.inputs, key(request.root): pending.recordJson},
    );
  }

  Future<ImportedJointCommitEditRecord> complete(
    ImportedJointCommitEditSelection pending,
    ImportedJointCommitEditRequest request,
    ImportedJointCommitEditObservation result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    if (!identical(pending._owner, this)) throw StateError(_changed);
    original?.requireCurrent();
    requireInputs(pending.inputs);
    if (!identical(pending._owner, this)) throw StateError(_changed);
    final record = await _journal(
      JointEditJournalJob._(
        JointEditJournalAction.settle,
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
  Future<ImportedJointCommitEditRecord> recover(
    ImportedJointCommitEditSelection pending,
    ImportedJointCommitEditRequest request,
    ImportedJointCommitEditObservation? result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    if (!identical(pending._owner, this)) throw StateError(_changed);
    final record = await _journal(
      JointEditJournalJob._(
        JointEditJournalAction.settle,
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
      recoveryOnly: true,
    );
    return record;
  }

  Future<ImportedJointCommitEditRecord> acknowledge(
    ImportedJointCommitEditHistory selected,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    final record = await _journal(
      JointEditJournalJob._(
        JointEditJournalAction.acknowledge,
        selected.record.root,
        selected.record.recordJson,
        at: at,
      ),
    );
    await _write(
      selected.inputs,
      record,
      alive,
      lease: lease,
      recoveryOnly: true,
    );
    return record;
  }
}
