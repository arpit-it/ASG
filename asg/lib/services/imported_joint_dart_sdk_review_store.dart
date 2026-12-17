// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/foundation.dart';

import '../models/imported_joint_dart_sdk_review.dart';
import '../models/imported_joint_commit_edit_comparison_request.dart';
import '../models/imported_joint_commit_edit_comparison_observation.dart';
import 'imported_joint_commit_edit_comparison_store.dart';
import 'record_storage.dart';

/// Pure immutable codec inputs; no storage, owner, read consent or lease.
final class JointSdkRequestJob {
  const JointSdkRequestJob({
    required this.compared,
    required this.observation,
    required this.sdkRoot,
    required this.reviewId,
  });
  final ImportedJointCommitEditComparisonRequest compared;
  final ImportedJointCommitEditComparisonObservation observation;
  final String sdkRoot, reviewId;
}

ImportedJointDartSdkReviewRequest runJointSdkRequestJob(
  JointSdkRequestJob job,
) => ImportedJointDartSdkReviewRequest.create(
  copyHistory: job.compared.copyHistory,
  editHistory: job.compared.editHistory,
  compared: job.compared,
  observation: job.observation,
  python: job.compared.python,
  sdkRoot: job.sdkRoot,
  reviewId: job.reviewId,
);

Future<ImportedJointDartSdkReviewRequest> _computeSdkRequest(
  JointSdkRequestJob job,
) => compute(runJointSdkRequestJob, job);

/// One current, immutable nine-input selection. It carries no worker consent.
final class ImportedJointDartSdkReviewSelection {
  ImportedJointDartSdkReviewSelection._(
    this._owner,
    this.compared,
    this.observation,
  );
  final ImportedJointDartSdkReviewStore _owner;
  final ImportedJointCommitEditComparisonSelection compared;
  final ImportedJointCommitEditComparisonObservation observation;
  ImportedJointCommitEditComparisonRequest get request => compared.request;
  Map<String, String?> get inputs => compared.inputs;
}

/// Read-only coordination of current joint journals, runtime and folder scope.
/// SDK reviews and diagnostic results are never persisted by this store.
class ImportedJointDartSdkReviewStore {
  ImportedJointDartSdkReviewStore(
    RecordStorage records, {
    Future<ImportedJointCommitEditComparisonRequest> Function(
      JointComparisonSelectionJob,
    )?
    selectionRunner,
    Future<ImportedJointDartSdkReviewRequest> Function(JointSdkRequestJob)?
    sdkRequestRunner,
  }) : _sdkRequest = sdkRequestRunner ?? _computeSdkRequest,
       comparisonStore = ImportedJointCommitEditComparisonStore(
         records,
         selectionRunner: selectionRunner,
       );
  final ImportedJointCommitEditComparisonStore comparisonStore;
  final Future<ImportedJointDartSdkReviewRequest> Function(JointSdkRequestJob)
  _sdkRequest;
  RecordStorage get records => comparisonStore.records;
  bool get readBusy => comparisonStore.readBusy;
  Object acquire() => comparisonStore.acquire();
  void release(Object lease) => comparisonStore.release(lease);
  void requireLease(Object lease) => comparisonStore.requireLease(lease);
  void requireInputs(Map<String, String?> inputs) =>
      comparisonStore.requireInputs(inputs);

  Future<ImportedJointDartSdkReviewSelection> select(
    ImportedJointCommitEditComparisonRequest compared,
    ImportedJointCommitEditComparisonObservation observation, {
    required Object lease,
    required void Function() alive,
  }) async {
    final selected = await comparisonStore.read(
      compared.root,
      lease: lease,
      selectedAttemptId: compared.editAttemptId,
      comparisonId: compared.comparisonId,
      expectedEditHistoryDigest: compared.editHistoryDigest,
      alive: alive,
    );
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    if (!selected.request.matches(compared)) {
      throw StateError('Linked comparison changed. Recompare current copies.');
    }
    final checked = ImportedJointCommitEditComparisonObservation.fromJson(
      observation.recordJson,
      request: selected.request,
    );
    if (checked.status != ImportedJointCommitEditComparisonStatus.matching) {
      throw StateError('A matching joint comparison is required.');
    }
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    alive();
    requireLease(lease);
    return ImportedJointDartSdkReviewSelection._(this, selected, checked);
  }

  Future<void> verify(
    ImportedJointDartSdkReviewSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    if (!identical(selected._owner, this)) {
      throw StateError('Foreign SDK review selection.');
    }
    await comparisonStore.verify(selected.compared, alive, lease: lease);
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    final checked = ImportedJointCommitEditComparisonObservation.fromJson(
      selected.observation.recordJson,
      request: selected.request,
    );
    if (checked.status != ImportedJointCommitEditComparisonStatus.matching) {
      throw StateError('Joint comparison is not matching.');
    }
    alive();
    requireLease(lease);
  }

  Future<ImportedJointDartSdkReviewRequest> sdkReviewRequest(
    ImportedJointDartSdkReviewSelection selected, {
    required String sdkRoot,
    required String reviewId,
    required Object lease,
    required void Function() alive,
  }) async {
    if (!identical(selected._owner, this)) {
      throw StateError('Foreign SDK review selection.');
    }
    requireLease(lease);
    requireInputs(selected.inputs);
    final c = selected.request;
    alive();
    requireLease(lease);
    final result = await _sdkRequest(
      JointSdkRequestJob(
        compared: c,
        observation: selected.observation,
        sdkRoot: sdkRoot,
        reviewId: reviewId,
      ),
    );
    alive();
    requireLease(lease);
    requireInputs(selected.inputs);
    alive();
    requireLease(lease);
    if (!result.comparison.matches(c) ||
        result.comparisonObservation.recordJson !=
            selected.observation.recordJson ||
        result.sdkRoot != sdkRoot ||
        result.reviewId != reviewId) {
      throw StateError('SDK request codec inputs changed. Reopen the review.');
    }
    return result;
  }
}
