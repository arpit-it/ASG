// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/models/html/html_operation_plan.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:flutter_test/flutter_test.dart';

String fence(Object value) =>
    '```asg-reviewed-html-plan\n${jsonEncode(value)}\n```';
Map<String, dynamic> graph() =>
    jsonDecode(HtmlReviewedOperationPlan.contract.split('\n')[1])
        as Map<String, dynamic>;
RequirementsBoard board() => RequirementsBoard(
  requirements: [
    ProjectRequirement(id: 'R1', title: 'Site', acceptance: 'Readable'),
  ],
  tasks: [
    DevelopmentTask(id: 'T1', requirementId: 'R1', title: 'Check'),
    DevelopmentTask(
      id: 'T2',
      requirementId: 'R1',
      title: 'Preview',
      dependencies: ['T1'],
    ),
  ],
);
void main() {
  test('distinct immutable reviewed graph never parses as fixed consent', () {
    final p = HtmlReviewedOperationPlan.parse(
      HtmlReviewedOperationPlan.contract,
      board: RequirementsBoard(),
    );
    expect(p.tasks.map((t) => t.operation), ['checkSources', 'passivePreview']);
    expect(p.preview, contains('Would serve a script-disabled'));
    expect(p.preview, contains('unmapped'));
    expect(() => p.tasks.clear(), throwsUnsupportedError);
    expect(() => p.tasks.last.dependencies.clear(), throwsUnsupportedError);
    expect(
      () => HtmlOperationPlan.parse(
        HtmlReviewedOperationPlan.contract,
        board: RequirementsBoard(),
      ),
      throwsFormatException,
    );
    expect(
      () => HtmlReviewedOperationPlan.parse(
        HtmlOperationPlan.contract,
        board: RequirementsBoard(),
      ),
      throwsFormatException,
    );
  });
  test('malformed unknown mixed duplicate and oversized graphs refuse', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (v) => v['version'] = 1.0,
      (v) => v['adapter'] = 'asg-static-html-v1',
      (v) => v['command'] = 'shell',
      (v) => (v['tasks'] as List).removeLast(),
      (v) => v['tasks'][1]['operation'] = 'run',
      (v) => v['tasks'][0]['operation'] = 'compile',
      (v) => v['tasks'][0]['command'] = 'shell',
      (v) => v['tasks'][1]['dependencies'] = [],
      (v) => v['tasks'][0]['dependencies'] = ['preview'],
      (v) => v['tasks'][1]['id'] = 'check',
      (v) => v['tasks'][0]['id'] = '../bad',
      (v) => v['tasks'][0]['boardTaskId'] = 'T1',
    ];
    for (final mutate in mutations) {
      final v = graph();
      mutate(v);
      expect(
        () => HtmlReviewedOperationPlan.parse(fence(v), board: board()),
        throwsFormatException,
        reason: jsonEncode(v),
      );
    }
    for (final value in [
      '${HtmlReviewedOperationPlan.contract}\n${HtmlReviewedOperationPlan.contract}',
      '${HtmlReviewedOperationPlan.contract}\n${HtmlOperationPlan.contract}',
      '${HtmlReviewedOperationPlan.contract}\n```asg-build\n{}\n```',
      HtmlReviewedOperationPlan.contract.replaceFirst(
        '"version":1',
        '"version":1,"version":1',
      ),
      HtmlReviewedOperationPlan.contract.replaceFirst(
        'asg-reviewed-html-plan\n',
        'asg-reviewed-html-plan extra\n',
      ),
      '${'x' * 65537}${HtmlReviewedOperationPlan.contract}',
    ]) {
      expect(
        () => HtmlReviewedOperationPlan.parse(value, board: board()),
        throwsFormatException,
      );
    }
  });
  test('complete board mapping covers prerequisites and ignores manual Done as proof', () {
    final v = graph();
    v['tasks'][0]['boardTaskId'] = 'T1';
    v['tasks'][1]['boardTaskId'] = 'T2';
    expect(
      HtmlReviewedOperationPlan.parse(
        fence(v),
        board: board(),
      ).tasks.last.boardTaskId,
      'T2',
    );
    v['tasks'][0]['boardTaskId'] = 'T2';
    v['tasks'][1]['boardTaskId'] = 'T1';
    final done = RequirementsBoard(
      requirements: board().requirements,
      tasks: [
        board().tasks.first.withStatus(TaskStatus.done),
        board().tasks.last.withStatus(TaskStatus.done),
      ],
    );
    expect(
      () => HtmlReviewedOperationPlan.parse(fence(v), board: done),
      throwsFormatException,
    );
  });
  test(
    'one board task can cover both ordered operations without invented split',
    () {
      final v = graph();
      for (final task in v['tasks']) {
        task['boardTaskId'] = 'T1';
      }
      expect(
        HtmlReviewedOperationPlan.parse(
          fence(v),
          board: board(),
        ).tasks.map((t) => t.boardTaskId),
        ['T1', 'T1'],
      );
    },
  );
}
