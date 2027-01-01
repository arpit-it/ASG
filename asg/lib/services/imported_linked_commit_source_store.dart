// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import '../models/public_git_ref_local_source_selection.dart';
import 'public_git_ref_selection_store.dart';

import '../models/imported_head_index_observation.dart';
import '../models/imported_linked_commit_context.dart';
import '../models/project_inspection.dart';
import 'requirements_store.dart';
import '../models/imported_linked_commit_source_history.dart';
import '../models/imported_linked_commit_source_intent.dart';
import '../models/imported_linked_commit_source_observation.dart';
import 'imported_commit_copy_store.dart';
import 'inspected_folder_store.dart';
import 'record_storage.dart';
import 'runtime_setup_store.dart';

final class ImportedLinkedCommitSourceSnapshot {
  ImportedLinkedCommitSourceSnapshot._(
    this.request,
    Map<String, String?> inputs,
    this.publicTarget,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitSourceIntent request;
  final PublicGitRefLocalSourceSelection? publicTarget;
  final Map<String, String?> inputs;
}

final class ImportedLinkedPlanningSelection {
  ImportedLinkedPlanningSelection._(
    this.context,
    this.inspection,
    Map<String, String?> inputs,
  ) : inputs = Map.unmodifiable(inputs);
  final ImportedLinkedCommitContext context;
  final ProjectInspection inspection;
  final Map<String, String?> inputs;
}

/// Transactional app fences; shares ownership with all imported source workers.
// Ordinary peer reads may race. Only pending cleanup excludes new work.
final class _SourceCleanup {
  final pending = <Object>{};
  final changes = StreamController<void>.broadcast();
}

class ImportedLinkedCommitSourceStore {
  ImportedLinkedCommitSourceStore(this.records);
  final RecordStorage records;
  static const prefix = 'studio.linkedCommitSource.v1.';
  static String key(String root) =>
      '$prefix${InspectedFolderStore.workspaceId(root)}';
  static const runtimeKey = 'studio.runtimeSetup.v1';
  ImportedCommitCopyStore get _source => ImportedCommitCopyStore(records);
  static final _cleanups = Expando<_SourceCleanup>();
  _SourceCleanup get _cleanup {
    final storage = records;
    final scope = storage is SourceReadScope
        ? storage.sourceReadScope
        : storage;
    return _cleanups[scope] ??= _SourceCleanup();
  }

  Stream<void> get cleanupChanges => _cleanup.changes.stream;
  bool get readBusy => _source.readBusy || _cleanup.pending.isNotEmpty;

  Object acquire() {
    if (_cleanup.pending.isNotEmpty) {
      throw StateError('A linked source worker is still stopping.');
    }
    return _source.acquire();
  }

  void beginCleanup(Object token) {
    try {
      _source.requireLease(token);
    } on StateError {
      // A retired operation cannot register cleanup for a replacement lease.
      return;
    }
    final cleanup = _cleanup;
    if (cleanup.pending.add(token) && cleanup.pending.length == 1) {
      cleanup.changes.add(null);
    }
  }

  void release(Object token) {
    final cleanup = _cleanup;
    if (cleanup.pending.contains(token)) {
      _source.requireLease(token);
      cleanup.pending.remove(token);
      if (cleanup.pending.isEmpty) cleanup.changes.add(null);
    }
    _source.release(token);
  }

  void requireLease(Object token) => _source.requireLease(token);
  void requireInputs(Map<String, String?> inputs) =>
      _source.requireInputs(inputs);

  /// Read saved history only. Never recapture source from the repository.
  Future<void>? refresh(String root, {bool includePlan = false}) {
    final storage = records;
    return storage is LinkedCommitSourceHistoryStorage
        ? storage.refreshLinkedCommitSource(root, includePlan: includePlan)
        : null;
  }

  ImportedLinkedCommitSourceHistory? history(String root) {
    final raw = records.getString(key(root));
    if (raw == null) return null;
    final value = ImportedLinkedCommitSourceHistory.decode(raw);
    if (value.latest.request.roots.root != root) {
      throw const FormatException('Foreign linked source history.');
    }
    return value;
  }

  Future<void> refreshPublicTarget(String root) =>
      PublicGitRefSelectionStore(records, root).refresh();

  PublicGitRefLocalSourceSelection capturePublicTarget(String root) =>
      PublicGitRefSelectionStore(records, root).captureLocalSource();
  void requirePublicTarget(
    String root,
    PublicGitRefLocalSourceSelection target,
  ) => PublicGitRefSelectionStore(records, root).requireLocalSource(target);

  ImportedLinkedCommitSourceSnapshot read({
    required String root,
    required ImportedHeadIndexRequest headRequest,
    required ImportedHeadIndexObservation headObservation,
    required String commit,
    required List<String> paths,
    required String readId,
    PublicGitRefLocalSourceSelection? publicTarget,
  }) {
    final inputs = {
      runtimeKey: records.getString(runtimeKey),
      InspectedFolderStore.key: records.getString(InspectedFolderStore.key),
      key(root): records.getString(key(root)),
    };
    if (publicTarget != null) {
      requirePublicTarget(root, publicTarget);
      if (publicTarget.commit != commit) {
        throw StateError('Public commit target changed.');
      }
      inputs[PublicGitRefSelectionStore.key(root)] = publicTarget.recordJson;
    }
    history(root); // Corrupt prior evidence must not be overwritten silently.
    if (headRequest.root != root ||
        !InspectedFolderStore(records).load().contains(root) ||
        RuntimeSetupStore(records).load().python != headRequest.python) {
      throw StateError('Current folder or interpreter changed.');
    }
    final request = ImportedLinkedCommitSourceIntent(
      headRequest: headRequest,
      headObservation: headObservation,
      commit: commit,
      paths: paths,
      readId: readId,
    );
    requireInputs(inputs);
    return ImportedLinkedCommitSourceSnapshot._(request, inputs, publicTarget);
  }

  Future<void> verify(
    ImportedLinkedCommitSourceSnapshot selected,
    void Function() alive,
  ) async {
    final r = selected.request;
    final rebuilt = read(
      root: r.roots.root,
      headRequest: r.headRequest,
      headObservation: r.headObservation,
      commit: r.commit,
      paths: r.selectedPaths,
      readId: r.readId,
      publicTarget: selected.publicTarget,
    );
    if (rebuilt.request.digest != r.digest) {
      throw StateError('Source inputs changed.');
    }
    await _source.verify(selected.inputs, alive);
  }

  ImportedLinkedPlanningSelection readPlanning({
    required ImportedLinkedCommitSourceRecord source,
    required ProjectInspection inspection,
    required Map<String, String?> expectedInputs,
  }) {
    requireInputs(expectedInputs);
    final root = source.request.roots.root;
    if (!expectedInputs.keys.toSet().containsAll({
          runtimeKey,
          InspectedFolderStore.key,
          key(root),
        }) ||
        !InspectedFolderStore(records).load().contains(root) ||
        RuntimeSetupStore(records).load().python !=
            source.request.roots.python) {
      throw StateError(
        'Current source folder, runtime or input snapshot changed.',
      );
    }
    final latest = history(root)?.latest;
    if (latest == null ||
        !latest.observation.observed ||
        jsonEncode(latest.data) != jsonEncode(source.data)) {
      throw StateError('The latest observed source changed.');
    }
    final target = RequirementsStore.key(
      InspectedFolderStore.workspaceId(root),
    );
    final inputs = {...expectedInputs, target: records.getString(target)};
    final snapshot = ProjectInspection(
      root: inspection.root,
      packageName: inspection.packageName,
      dartSdk: inspection.dartSdk,
      runners: inspection.runners,
    );
    final context = ImportedLinkedCommitContext.capture(
      sourceRecord: latest,
      inspection: snapshot,
      requirements: RequirementsStore(records)
          .load(InspectedFolderStore.workspaceId(root)),
    );
    requireInputs(inputs);
    return ImportedLinkedPlanningSelection._(context, snapshot, inputs);
  }

  Future<void> verifyPlanning(
    ImportedLinkedPlanningSelection selected,
    void Function() alive,
  ) async {
    final rebuilt = readPlanning(
      source: selected.context.sourceRecord,
      inspection: selected.inspection,
      expectedInputs: selected.inputs,
    );
    if (rebuilt.context.recordJson != selected.context.recordJson) {
      throw StateError('Planning inputs changed.');
    }
    await _source.verify(selected.inputs, alive);
  }

  Future<Map<String, String?>> save(
    ImportedLinkedCommitSourceSnapshot selected,
    ImportedLinkedCommitSourceObservation observation,
    void Function() alive,
  ) async {
    final record = ImportedLinkedCommitSourceRecord.capture(
      selected.request,
      observation,
    );
    final old = history(selected.request.roots.root);
    final value = ImportedLinkedCommitSourceHistory(
      latest: record,
      lastObserved: observation.observed ? record : old?.lastObserved,
    );
    final raw = ImportedLinkedCommitSourceHistory.decode(value.recordJson)
        .recordJson;
    void check() {
      alive();
      requireInputs(selected.inputs);
    }

    check();
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw StateError('Transactional app storage is required.');
    }
    final target = key(selected.request.roots.root);
    await storage.commitRecords(
      expected: selected.inputs,
      updates: {target: raw},
      authorize: check,
    );
    alive();
    final inputs = Map<String, String?>.unmodifiable({
      ...selected.inputs,
      target: raw,
    });
    requireInputs(inputs);
    return inputs;
  }
}
