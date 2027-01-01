// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/public_git_ref.dart';
import '../models/public_git_ref_local_source_selection.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';

final class _FolderSnapshot implements RecordStorage {
  _FolderSnapshot(this.raw);
  final String? raw;
  @override
  String? getString(String key) => key == InspectedFolderStore.key ? raw : null;
  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('Read-only folder snapshot.');
}

final class PublicGitRefSaveSnapshot {
  PublicGitRefSaveSnapshot._(
    this.owner,
    this.prior,
    this.folders,
    this.previous,
  );
  final PublicGitRefSelectionStore owner;
  final String? prior, folders;
  final PublicGitRefSelection? previous;
  bool _retired = false;
}

class PublicGitRefSelectionStore {
  PublicGitRefSelectionStore(
    this.records,
    this.root, {
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;
  final RecordStorage records;
  final String root;
  final DateTime Function() _now;
  static const prefix = 'studio.publicGitRef.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  bool get canRefresh => records is PublicBranchHistoryStorage;

  Future<void> refresh() async {
    final storage = records;
    if (storage is PublicBranchHistoryStorage) {
      await storage.refreshPublicBranch(root);
    }
  }

  PublicGitRefSelection? load() => _decode(records.getString(key(root)));
  PublicGitRefSelection? _decode(String? raw) {
    if (raw == null) return null;
    final v = PublicGitRefSelection.decode(raw);
    if (v.workspaceId != InspectedFolderStore.workspaceId(root)) {
      throw const FormatException('Public branch workspace mismatch.');
    }
    return v;
  }

  PublicGitRefLocalSourceSelection captureLocalSource() {
    final snapshot = capture();
    final raw = snapshot.prior;
    if (raw == null) {
      throw StateError(
        'Save a public branch selection before local source review.',
      );
    }
    return PublicGitRefLocalSourceSelection.capture(
      raw,
      workspaceId: InspectedFolderStore.workspaceId(root),
    );
  }

  void requireLocalSource(PublicGitRefLocalSourceSelection selected) {
    if (selected.workspaceId != InspectedFolderStore.workspaceId(root) ||
        !InspectedFolderStore(records).load().contains(root) ||
        records.getString(key(root)) != selected.recordJson) {
      throw StateError(
        'Saved public commit selection changed. Review it again.',
      );
    }
  }

  PublicGitRefSaveSnapshot capture() {
    final prior = records.getString(key(root)),
        folders = records.getString(InspectedFolderStore.key);
    final previous = _decode(prior);
    if (!InspectedFolderStore(_FolderSnapshot(folders)).load().contains(root)) {
      throw StateError(
        'Save this workspace reference before reviewing a public branch.',
      );
    }
    return PublicGitRefSaveSnapshot._(this, prior, folders, previous);
  }

  void verify(PublicGitRefSaveSnapshot snapshot) {
    if (snapshot._retired || !identical(snapshot.owner, this)) {
      throw StateError('Public branch review is no longer active.');
    }
    // Even a subsequent successful refresh must not undo an observed conflict.
    try {
      if (records.getString(key(root)) != snapshot.prior ||
          records.getString(InspectedFolderStore.key) != snapshot.folders ||
          !InspectedFolderStore(_FolderSnapshot(snapshot.folders))
              .load()
              .contains(root)) {
        throw StateError(
          'Saved workspace changed. Reopen public branch review.',
        );
      }
    } catch (_) {
      snapshot._retired = true;
      rethrow;
    }
  }

  Future<PublicGitRefSelection> save(
    PublicGitRefObservation observation,
    PublicGitRefSaveSnapshot snapshot, {
    required void Function() authorize,
    bool Function()? stillCurrent,
  }) async {
    final storage = records;
    if (storage is! ConditionalRecordStorage ||
        !identical(snapshot.owner, this)) {
      throw StateError('Atomic public branch storage is unavailable.');
    }
    void check() {
      authorize();
      verify(snapshot);
      // Page consent gates the write, not acknowledgement of an existing commit.
      if (stillCurrent?.call() == false) {
        throw StateError('Public branch review is no longer active.');
      }
      // Page callbacks can change the workspace or selection after the first read.
      if (stillCurrent != null) verify(snapshot);
      // Workspace reads can retire the controller or withdraw consent.
      authorize();
    }

    check();
    final result = PublicGitRefSelection(
      workspaceId: InspectedFolderStore.workspaceId(root),
      observation: observation,
      selectedAt: _now(),
    );
    final encoded = result.encode();
    try {
      await storage.commitRecords(
        expected: {
          key(root): snapshot.prior,
          InspectedFolderStore.key: snapshot.folders,
        },
        updates: {key(root): encoded},
        authorize: check,
      );
    } on RecordConflict {
      snapshot._retired = true;
      rethrow;
    }
    // Restoring the prior bytes after commit cannot renew this review.
    snapshot._retired = true;
    authorize();
    if (records.getString(key(root)) != encoded ||
        records.getString(InspectedFolderStore.key) != snapshot.folders ||
        !InspectedFolderStore(_FolderSnapshot(snapshot.folders))
            .load()
            .contains(root)) {
      throw StateError(
        'Saved selection changed before completion. Reopen review.',
      );
    }
    return result;
  }
}
