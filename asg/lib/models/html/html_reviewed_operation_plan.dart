// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../requirements_board.dart';
import '../structured_proposal_json.dart';
import 'html_operation_plan.dart';

/// Review data only. This distinct contract has no approval or dispatcher.
class HtmlReviewedOperationPlan {
  HtmlReviewedOperationPlan._(this.tasks);
  static const adapter = 'asg-reviewed-html-passive-v1';
  static const contract =
      '```asg-reviewed-html-plan\n'
      '{"version":1,"adapter":"asg-reviewed-html-passive-v1","tasks":['
      '{"id":"check","operation":"checkSources","dependencies":[]},'
      '{"id":"preview","operation":"passivePreview","dependencies":["check"]}]}\n```';
  final List<HtmlReviewedPlanTask> tasks;
  String get preview => tasks
      .map(
        (t) =>
            '${t.id}: ${t.operation == 'checkSources' ? 'Would check exact saved file identity' : 'Would serve a script-disabled passive preview'}; depends on: ${t.dependencies.isEmpty ? 'none' : t.dependencies.join(', ')}; board task: ${t.boardTaskId ?? 'unmapped'}',
      )
      .join('\n');
  static HtmlReviewedOperationPlan parse(
    String content, {
    required RequirementsBoard board,
  }) {
    const invalid = FormatException('Invalid reviewed HTML operation plan.');
    if (content.length > 65536 ||
        utf8.encode(content).length > 65536 ||
        content.contains('```asg-html-plan') ||
        content.contains('```asg-build')) {
      throw invalid;
    }
    final markers = RegExp(
      r'^```asg-reviewed-html-plan[^\r\n]*',
      multiLine: true,
    ).allMatches(content);
    final blocks = RegExp(
      r'^```asg-reviewed-html-plan\r?\n([\s\S]*?)^```[ \t]*\r?$',
      multiLine: true,
    ).allMatches(content).toList();
    if (markers.length != 1 || blocks.length != 1) throw invalid;
    final raw = blocks.single.group(1)!;
    rejectDuplicateJsonMembers(raw);
    final value = jsonDecode(raw);
    if (value is! Map ||
        value.length != 3 ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['adapter'] != adapter ||
        value['tasks'] is! List) {
      throw invalid;
    }
    final entries = value['tasks'] as List;
    if (entries.length != 2 ||
        entries[0] is! Map ||
        entries[1] is! Map ||
        entries[0]['operation'] != 'checkSources' ||
        entries[1]['operation'] != 'passivePreview') {
      throw invalid;
    }
    // Reuse only the pure strict graph/board validator. The translated graph
    // never leaves this method and cannot become fixed-starter consent.
    final validation = {
      'version': 1,
      'adapter': HtmlOperationPlan.adapter,
      'tasks': [
        for (var i = 0; i < entries.length; i++)
          {...entries[i] as Map, 'operation': i == 0 ? 'checkSources' : 'run'},
      ],
    };
    final checked = HtmlOperationPlan.parse(
      '```asg-html-plan\n${jsonEncode(validation)}\n```',
      board: board,
    );
    return HtmlReviewedOperationPlan._(
      List.unmodifiable([
        for (var i = 0; i < checked.tasks.length; i++)
          HtmlReviewedPlanTask._(
            checked.tasks[i].id,
            i == 0 ? 'checkSources' : 'passivePreview',
            checked.tasks[i].dependencies,
            checked.tasks[i].boardTaskId,
          ),
      ]),
    );
  }
}

class HtmlReviewedPlanTask {
  HtmlReviewedPlanTask._(
    this.id,
    this.operation,
    List<String> dependencies,
    this.boardTaskId,
  ) : dependencies = List.unmodifiable(dependencies);
  final String id, operation;
  final List<String> dependencies;
  final String? boardTaskId;
}
