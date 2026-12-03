// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'agent_recovery_decision.dart';
import 'candidate_operation_receipt.dart';

/// Historical publisher observation, never current ownership or recovery consent.
///
/// The observed direct-child command root may already have exited. Its creation
/// does not establish execution of tool code, liveness, result,
/// descendant cleanup, or publisher authentication. Absence remains ambiguous.
final class CandidateLaunchObservation {
  const CandidateLaunchObservation({
    required this.context,
    required this.operation,
  });

  static const metadataByteLimit = CandidateReceiptContext.metadataByteLimit;
  static const _invalid = FormatException('Invalid saved launch observation.');

  final CandidateReceiptContext context;
  final RecoveryOperation operation;

  Map<String, Object> toJson() => {
    'version': 1,
    'context': context.toJson(),
    'operation': operation.name,
    'observation': 'commandRootCreated',
  };

  /// Call before launch: the full envelope must fit its bounded metadata reader.
  /// This check grants no effects and is separate from historical decoding.
  void requirePublishable() {
    context.requirePublishable();
    if (utf8.encode(jsonEncode(toJson())).length > metadataByteLimit) {
      throw const FormatException('Launch observation exceeds supported size.');
    }
  }

  factory CandidateLaunchObservation.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value.length != 4 ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['observation'] != 'commandRootCreated') {
      throw _invalid;
    }
    RecoveryOperation? operation;
    for (final candidate in RecoveryOperation.values) {
      if (candidate.name == value['operation']) operation = candidate;
    }
    if (operation == null) throw _invalid;
    try {
      return CandidateLaunchObservation(
        context: CandidateReceiptContext.fromJson(value['context']),
        operation: operation,
      );
    } on FormatException {
      throw _invalid;
    }
  }
}
