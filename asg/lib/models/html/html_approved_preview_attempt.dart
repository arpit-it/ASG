// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../structured_proposal_json.dart';

enum HtmlPreviewAttemptStatus { reserved, startupObserved, failed, interrupted }

enum HtmlPreviewAttemptPhase { identity, preview, observation }

/// Historical startup metadata. Reserved means outcome unknown, never running.
class HtmlApprovedPreviewAttempt {
  HtmlApprovedPreviewAttempt({
    required this.projectId,
    required this.decision,
    required this.id,
    required this.started,
    required this.finished,
    required this.status,
    required this.phase,
  }) {
    bool validTime(DateTime t) => t.isUtc && t.year >= 2020 && t.year <= 9999;
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$').hasMatch(projectId) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(decision) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
        !validTime(started) ||
        (finished != null &&
            (!validTime(finished!) || finished!.isBefore(started))) ||
        ((status == HtmlPreviewAttemptStatus.reserved) != (finished == null)) ||
        (status == HtmlPreviewAttemptStatus.reserved &&
            phase != HtmlPreviewAttemptPhase.identity) ||
        (status == HtmlPreviewAttemptStatus.startupObserved &&
            phase != HtmlPreviewAttemptPhase.observation)) {
      throw const FormatException('Invalid approved preview attempt.');
    }
  }
  static const prefix = 'studio.approvedHtmlAttempt.v1.';
  final String projectId, decision, id;
  final DateTime started;
  final DateTime? finished;
  final HtmlPreviewAttemptStatus status;
  final HtmlPreviewAttemptPhase phase;
  String encode() => jsonEncode({
    'version': 1,
    'projectId': projectId,
    'decision': decision,
    'id': id,
    'started': started.toIso8601String(),
    'finished': finished?.toIso8601String(),
    'status': status.name,
    'phase': phase.name,
  });
  factory HtmlApprovedPreviewAttempt.decode(String raw) {
    const invalid = FormatException('Invalid approved preview attempt.');
    if (raw.length > 2048 || utf8.encode(raw).length > 2048) throw invalid;
    rejectDuplicateJsonMembers(raw);
    final v = jsonDecode(raw);
    if (v is! Map ||
        v.length != 8 ||
        v['version'] is! int ||
        v['version'] != 1 ||
        v['projectId'] is! String ||
        v['decision'] is! String ||
        v['id'] is! String ||
        v['started'] is! String ||
        (v['finished'] != null && v['finished'] is! String) ||
        !v.containsKey('finished') ||
        v['status'] is! String ||
        v['phase'] is! String) {
      throw invalid;
    }
    final started = DateTime.parse(v['started'] as String);
    final finished = v['finished'] == null
        ? null
        : DateTime.parse(v['finished'] as String);
    if (started.toIso8601String() != v['started'] ||
        finished?.toIso8601String() != v['finished']) {
      throw invalid;
    }
    final statuses = HtmlPreviewAttemptStatus.values.where(
      (x) => x.name == v['status'],
    );
    final phases = HtmlPreviewAttemptPhase.values.where(
      (x) => x.name == v['phase'],
    );
    if (statuses.length != 1 || phases.length != 1) throw invalid;
    return HtmlApprovedPreviewAttempt(
      projectId: v['projectId'] as String,
      decision: v['decision'] as String,
      id: v['id'] as String,
      started: started,
      finished: finished,
      status: statuses.single,
      phase: phases.single,
    );
  }
}
