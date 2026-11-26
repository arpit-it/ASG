// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../structured_proposal_json.dart';
import '../requirements_board.dart';
import 'html_reviewed_operation_plan.dart';

/// A saved decision, not an execution grant. A store must revalidate the exact
/// current project, source, complete board and parsed graph before using it.
class HtmlReviewedPlanConsent {
  HtmlReviewedPlanConsent({
    required this.projectId,
    required this.context,
    required this.content,
    required this.approved,
    required this.at,
  }) {
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$').hasMatch(projectId) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(context) ||
        content.trim().isEmpty ||
        content.length > 65536 ||
        utf8.encode(content).length > 65536 ||
        content.contains('\u0000') ||
        !at.isUtc ||
        at.year < 2020 ||
        at.year > 9999) {
      throw const FormatException('Invalid reviewed-plan decision.');
    }
    _validateGraphShape(content);
  }
  // Validate syntax without fabricating a historical board or task status.
  // Mapping membership/prerequisites are checked against the complete current
  // board by the store before any decision can authorize an operation.
  static void _validateGraphShape(String content) {
    const invalid = FormatException('Invalid saved reviewed-plan graph.');
    final block = RegExp(
      r'^```asg-reviewed-html-plan\r?\n([\s\S]*?)^```[ \t]*\r?$',
      multiLine: true,
    ).firstMatch(content);
    if (block == null) throw invalid;
    final raw = block.group(1)!;
    rejectDuplicateJsonMembers(raw);
    final value = jsonDecode(raw);
    if (value is! Map || value['tasks'] is! List) throw invalid;
    final tasks = value['tasks'] as List;
    if (tasks.length != 2) throw invalid;
    var mapped = 0;
    for (final task in tasks) {
      if (task is! Map) throw invalid;
      if (task.containsKey('boardTaskId')) {
        final id = task['boardTaskId'];
        if (id is! String ||
            !RegExp(r'^[A-Za-z][A-Za-z0-9_-]{0,39}$').hasMatch(id)) {
          throw invalid;
        }
        mapped++;
        task.remove('boardTaskId');
      }
    }
    if (mapped != 0 && mapped != 2) throw invalid;
    final normalized = content.replaceRange(
      block.start,
      block.end,
      '```asg-reviewed-html-plan\n${jsonEncode(value)}\n```',
    );
    HtmlReviewedOperationPlan.parse(normalized, board: RequirementsBoard());
  }

  static const prefix = 'studio.reviewedHtmlPlan.v1.';
  final String projectId, context, content;
  final bool approved;
  final DateTime at;

  Map<String, Object> toJson() => {
    'version': 1,
    'adapter': HtmlReviewedOperationPlan.adapter,
    'projectId': projectId,
    'context': context,
    'content': content,
    'approved': approved,
    'at': at.toIso8601String(),
  };
  String encode() => jsonEncode(toJson());

  factory HtmlReviewedPlanConsent.decode(String raw) {
    if (raw.length > 150000 || utf8.encode(raw).length > 150000) {
      throw const FormatException('Reviewed-plan decision too large.');
    }
    rejectDuplicateJsonMembers(raw);
    final v = jsonDecode(raw);
    if (v is! Map ||
        v.length != 7 ||
        v['version'] is! int ||
        v['version'] != 1 ||
        v['adapter'] != HtmlReviewedOperationPlan.adapter ||
        v['projectId'] is! String ||
        v['context'] is! String ||
        v['content'] is! String ||
        v['approved'] is! bool ||
        v['at'] is! String) {
      throw const FormatException('Invalid reviewed-plan decision.');
    }
    final at = DateTime.parse(v['at'] as String);
    if (at.toIso8601String() != v['at']) {
      throw const FormatException('Noncanonical reviewed-plan decision time.');
    }
    return HtmlReviewedPlanConsent(
      projectId: v['projectId'] as String,
      context: v['context'] as String,
      content: v['content'] as String,
      approved: v['approved'] as bool,
      at: at,
    );
  }
}
