// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

/// Publication delivery failed and retained records do not identify its outcome.
/// This grants no retry, rollback, cleanup or execution authority.
final class CandidatePromotionUnconfirmed implements Exception {
  const CandidatePromotionUnconfirmed();
  static const message =
      'Promotion could not be confirmed. Reopen Build and inspect saved working output before another action. Saved records have not been rolled back.';
  @override
  String toString() => message;
}
