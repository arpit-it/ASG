// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:shared_preferences/shared_preferences.dart';

/// Synchronous session snapshot; writes complete only after durable commit.
abstract interface class RecordStorage {
  String? getString(String key);
  Future<bool> setString(String key, String value);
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

/// Narrow recovery access to the active model record, including unreadable bytes.
/// Ordinary repositories must keep using validated reads.
abstract interface class ModelSettingsRecoveryStorage
    implements ConditionalRecordStorage {
  String? rawModelSettingsForRecovery();
}
