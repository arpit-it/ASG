// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:shared_preferences/shared_preferences.dart';

/// Synchronous session snapshot; writes complete only after durable commit.
abstract interface class RecordStorage {
  String? getString(String key);
  Future<bool> setString(String key, String value);
}

/// Snapshots of one open database share this stable object for in-process
/// linked source cleanup coordination. Each snapshot retains its own release authority.
abstract interface class SourceReadScope implements RecordStorage {
  Object get sourceReadScope;
}

/// Legacy adapter for migration validation and existing injected repositories.
/// Production bootstrap uses StudioDatabase instead.
class PreferenceRecords implements RecordStorage {
  PreferenceRecords(this.preferences);
  final SharedPreferences preferences;
  @override
  String? getString(String key) => preferences.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      preferences.setString(key, value);
}

/// Reload only the journals used by read-only joint copy review.
abstract interface class JointReviewStorage implements RecordStorage {
  Future<void> refreshJointReview(String root, {required bool includeEdit});
}

/// The durable input changed before a conditional write could be admitted.
/// Restoring earlier bytes must not turn a rejected review into a retry.
final class RecordConflict extends StateError {
  RecordConflict()
    : super('Saved project changed before promotion. Reopen review.');
}

abstract interface class PublicBranchHistoryStorage implements RecordStorage {
  Future<void> refreshPublicBranch(String root);
}

/// Atomic conditional publication, including a durable previous-working pointer.
abstract interface class ConditionalRecordStorage implements RecordStorage {
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  });
}

/// Refresh one saved diagnostics observation without replacing the session's
/// other snapshots or granting permission to execute a request.
abstract interface class DiagnosticHistoryStorage implements RecordStorage {
  Future<void> refreshDiagnosticHistory(String key);
}

/// Refresh just the saved standalone conversations on explicit Ask open.
abstract interface class AskHistoryStorage implements RecordStorage {
  Future<void> refreshAskHistory();
}

/// Read a saved joint proposal without replacing its reviewed inputs.
abstract interface class JointProposalHistoryStorage implements RecordStorage {
  Future<void> refreshJointProposal(String root);
}

/// Re-read one project's chat and Plan decision without granting new consent.
abstract interface class ProjectChatHistoryStorage implements RecordStorage {
  Future<void> refreshProjectChatHistory(String key);
}

/// Reload a joint copy journal without renewing the reviewed proposal.
abstract interface class JointCopyHistoryStorage implements RecordStorage {
  Future<void> refreshJointCopyHistory(String root);
}

/// Reload the proposed-copy journal without changing the approved inputs.
abstract interface class JointEditHistoryStorage implements RecordStorage {
  Future<void> refreshJointEditHistory(String root);
}

/// Re-read one advisory answer without refreshing its inputs or authorizing work.
abstract interface class AdvisoryHistoryStorage implements RecordStorage {
  Future<void> refreshAdvisoryHistory(String key);
}

/// Refresh a single imported plan without granting approval or replacing inputs.
abstract interface class ImportedPlanHistoryStorage implements RecordStorage {
  Future<void> refreshImportedPlan(String key);
}

/// Reload the saved original and, for linked Plan review, its Plan together.
abstract interface class LinkedCommitSourceHistoryStorage
    implements RecordStorage {
  Future<void> refreshLinkedCommitSource(
    String root, {
    required bool includePlan,
  });
}

/// A session may observe that a saved original changed and was later restored.
/// Its earlier reviews must stay retired even if all bytes match again.
abstract interface class LinkedOriginalReviewStorage implements RecordStorage {
  LinkedOriginalReview watchLinkedOriginal(String root);
}

/// An in-memory check in addition to the existing durable input checks.
/// Adapters without a shared refreshable cache retain their byte checks.
final class LinkedOriginalReview {
  const LinkedOriginalReview(this._current);
  final bool Function() _current;

  static LinkedOriginalReview? capture(RecordStorage records, String root) =>
      records is LinkedOriginalReviewStorage
      ? records.watchLinkedOriginal(root)
      : null;

  bool get current => _current();
  void requireCurrent() {
    if (!current) throw StateError('Linked original changed. Reload review.');
  }
}

/// Re-read only the saved linked comparison for this workspace.
abstract interface class LinkedComparisonStorage implements RecordStorage {
  Future<void> refreshLinkedComparison(String key);
}

/// Refresh linked copy history, including its plan and comparison only for active review.
abstract interface class LinkedCopyStorage implements RecordStorage {
  Future<void> refreshLinkedCopy(String root, {required bool includeReview});
}

/// Refresh only the original repository comparison history.
abstract interface class OriginalComparisonStorage implements RecordStorage {
  Future<void> refreshOriginalComparison(String key);
}

/// Re-read original copy attempts and, for review, the proposal and plan.
abstract interface class OriginalCopyStorage implements RecordStorage {
  Future<void> refreshOriginalCopy(String root, {required bool includeReview});
}

/// Refresh the edited copy journal, including its baseline only for active review.
abstract interface class OriginalEditStorage implements RecordStorage {
  Future<void> refreshOriginalEdit(String root, {required bool includeReview});
}

/// Refresh the linked edit journal and only the requested review inputs.
abstract interface class LinkedEditStorage implements RecordStorage {
  Future<void> refreshLinkedEdit(String root, {required bool includeReview});
}

/// Reload only the journals needed for read-only copy reviews.
abstract interface class CopyReviewStorage implements RecordStorage {
  Future<void> refreshEditComparison(String root, {required bool linked});
}

/// Narrow recovery access to the active model record, including unreadable bytes.
/// Ordinary repositories must keep using validated reads.
abstract interface class ModelSettingsRecoveryStorage
    implements ConditionalRecordStorage {
  String? rawModelSettingsForRecovery();
}
