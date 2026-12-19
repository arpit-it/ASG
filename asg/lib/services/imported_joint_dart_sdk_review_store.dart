// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/foundation.dart';

import '../models/imported_joint_dart_diagnostics.dart';
import '../models/imported_linked_dart_bootstrap_launch.dart';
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

// Only immutable data crosses the isolate boundary. The caller and its lease
// stay on the original isolate, and review receipts never confer permission.
typedef JointDiagnosticsIntentJob = ({
  ImportedJointDartSdkReviewRequest review,
  ImportedJointDartSdkReviewObservation receipt,
  String runId,
});

ImportedJointDartDiagnosticsRequest runJointDiagnosticsIntentJob(
  JointDiagnosticsIntentJob input,
) {
  final pair = input.review.comparison;
  return ImportedJointDartDiagnosticsRequest.create(
    copyHistory: pair.copyHistory,
    editHistory: pair.editHistory,
    compared: pair,
    observation: input.review.comparisonObservation,
    python: pair.python,
    sdkReviewRequest: input.review,
    sdkReviewObservation: input.receipt,
    runId: input.runId,
  );
}

Future<ImportedJointDartDiagnosticsRequest> _computeDiagnosticsIntent(
  JointDiagnosticsIntentJob job,
) => compute(runJointDiagnosticsIntentJob, job);

/// Supplied labels and fixed module contents, never trusted launch authority.
typedef JointDiagnosticsTransportInput = ({
  ImportedLinkedDartWorkspaceLaunch launch,
  Map<String, String> assets,
});

/// Untrusted labels for three distinct parents. These values and the supplied
/// modules describe only in-memory data. They do not establish ownership.
typedef JointDiagnosticsLaunchLabels = ({
  String transportRoot,
  int transportDevice,
  int transportInode,
  String workspaceRoot,
  int workspaceDevice,
  int workspaceInode,
  int stagingDevice,
  int stagingInode,
  String nonce,
  int budgetMilliseconds,
});

typedef JointDiagnosticsLaunchInput = ({
  JointDiagnosticsLaunchLabels labels,
  Map<String, String> assets,
});

typedef JointDiagnosticsPreparation = ({
  ImportedJointDartDiagnosticsRequest intent,
  ImportedLinkedDartTransportPayload? payload,
});

ImportedLinkedDartTransportPayload _captureJointPayload(
  ({
    ImportedJointDartDiagnosticsRequest request,
    ImportedLinkedDartWorkspaceLaunch? launch,
    JointDiagnosticsLaunchLabels? labels,
    Map<String, String> assets,
  })
  job,
) {
  // Derive both sets of bytes from the same intent and frozen modules.
  // A supplied launch must instead match as-is, with no fallback to new labels.
  final launch = switch ((job.launch, job.labels)) {
    (final bound?, null) => bound,
    (null, final labels?) =>
      ImportedLinkedDartWorkspaceLaunch.createJointSourceOnlyStaging(
        transportRoot: labels.transportRoot,
        transportDevice: labels.transportDevice,
        transportInode: labels.transportInode,
        workspaceRoot: labels.workspaceRoot,
        workspaceDevice: labels.workspaceDevice,
        workspaceInode: labels.workspaceInode,
        stagingDevice: labels.stagingDevice,
        stagingInode: labels.stagingInode,
        nonce: labels.nonce,
        budgetMilliseconds: labels.budgetMilliseconds,
        request: job.request,
        assets: job.assets,
      ),
    _ => throw const FormatException('Expected one joint launch description.'),
  };
  return ImportedLinkedDartTransportPayload.captureJoint(
    request: job.request,
    launch: launch,
    assets: job.assets,
  );
}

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

/// A different worker owns the lease before verification can start.
final class JointSdkWorkerBusy extends StateError {
  JointSdkWorkerBusy() : super('Another source worker is active.');
}

/// A cached observation cannot stay current when its saved selection
/// could not be rebuilt or verified against the durable records.
final class JointSdkSelectionUnconfirmed extends StateError {
  JointSdkSelectionUnconfirmed()
    : super('Saved SDK review inputs could not be confirmed.');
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
    Future<ImportedJointDartDiagnosticsRequest> Function(
      JointDiagnosticsIntentJob,
    )?
    diagnosticsRunner,
  }) : _sdkRequest = sdkRequestRunner ?? _computeSdkRequest,
       _diagnostics = diagnosticsRunner ?? _computeDiagnosticsIntent,
       comparisonStore = ImportedJointCommitEditComparisonStore(
         records,
         selectionRunner: selectionRunner,
       );
  final ImportedJointCommitEditComparisonStore comparisonStore;
  final Future<ImportedJointDartSdkReviewRequest> Function(JointSdkRequestJob)
  _sdkRequest;
  final Future<ImportedJointDartDiagnosticsRequest> Function(
    JointDiagnosticsIntentJob,
  )
  _diagnostics;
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

  /// Recheck the SDK review's original selection on both sides of the codec.
  /// This prepares data only. The live owner must still reject withdrawal
  /// or replacement in [requireCurrent] at every asynchronous boundary.
  Future<ImportedJointDartDiagnosticsRequest> prepareDiagnosticsIntent({
    required ImportedJointDartSdkReviewSelection selected,
    required ImportedJointDartSdkReviewRequest review,
    required ImportedJointDartSdkReviewObservation receipt,
    required String runId,
    required void Function() requireCurrent,
  }) async => (await prepareDiagnosticsData(
    selected: selected,
    review: review,
    receipt: receipt,
    runId: runId,
    requireCurrent: requireCurrent,
  )).intent;

  /// The optional transport is captured in memory only, before the second
  /// saved-input check and without releasing the selection's original lease.
  Future<JointDiagnosticsPreparation> prepareDiagnosticsData({
    required ImportedJointDartSdkReviewSelection selected,
    required ImportedJointDartSdkReviewRequest review,
    required ImportedJointDartSdkReviewObservation receipt,
    required String runId,
    required void Function() requireCurrent,
    JointDiagnosticsTransportInput? transport,
    JointDiagnosticsLaunchInput? deriveLaunch,
  }) async {
    if (transport != null && deriveLaunch != null) {
      throw ArgumentError('Supply either a bound launch or parent labels.');
    }
    if (!receipt.reviewed || !receipt.request.matches(review)) {
      throw StateError('A matching SDK identity review is required.');
    }
    if (!identical(selected._owner, this) ||
        !selected.request.matches(review.comparison) ||
        selected.observation.recordJson !=
            review.comparisonObservation.recordJson) {
      throw JointSdkSelectionUnconfirmed();
    }
    requireCurrent();
    // Distinguish contention before acquisition from losing an owned lease.
    if (readBusy) throw JointSdkWorkerBusy();
    final lease = acquire();
    Future<void> verifySelection() async {
      try {
        await verify(selected, requireCurrent, lease: lease);
      } catch (_) {
        // Losing ownership or withdrawing the preview is independent of
        // whether this saved comparison is still valid.
        requireLease(lease);
        requireCurrent();
        throw JointSdkSelectionUnconfirmed();
      }
    }

    try {
      await verifySelection();
      requireCurrent();
      requireLease(lease);
      final intent = await _diagnostics((
        review: review,
        receipt: receipt,
        runId: runId,
      ));
      requireCurrent();
      requireLease(lease);
      if (intent.runId != runId ||
          !intent.sdkReviewRequest.matches(review) ||
          intent.sdkReviewObservation.recordJson != receipt.recordJson) {
        throw StateError(
          'The diagnostics preview does not match the SDK review.',
        );
      }
      ImportedLinkedDartTransportPayload? payload;
      final assets = transport?.assets ?? deriveLaunch?.assets;
      if (assets != null) {
        if (transport != null &&
            transport.launch.requestDigest != intent.digest) {
          throw const FormatException('The joint launch request changed.');
        }
        final files = ImportedLinkedDartBootstrapLaunch.snapshotAssets(assets);
        requireCurrent();
        requireLease(lease);
        payload = await compute(_captureJointPayload, (
          request: intent,
          launch: transport?.launch,
          labels: deriveLaunch?.labels,
          assets: files,
        ));
        requireCurrent();
        requireLease(lease);
      }
      await verifySelection();
      requireCurrent();
      requireLease(lease);
      return (intent: intent, payload: payload);
    } finally {
      release(lease);
    }
  }
}
