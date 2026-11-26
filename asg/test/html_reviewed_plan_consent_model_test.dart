// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/models/html/html_reviewed_plan_consent.dart';
import 'package:flutter_test/flutter_test.dart';

HtmlReviewedPlanConsent decision({bool approved = true}) =>
    HtmlReviewedPlanConsent(
      projectId: 'reviewed-1',
      context: 'a' * 64,
      content: HtmlReviewedOperationPlan.contract,
      approved: approved,
      at: DateTime.utc(2026, 11, 26, 8),
    );

void main() {
  test('distinct decision wire retains exact graph context time and explicit revocation', () {
    for (final approved in [true, false]) {
      final value = decision(approved: approved);
      final saved = HtmlReviewedPlanConsent.decode(value.encode());
      expect(saved.projectId, value.projectId);
      expect(saved.content, value.content);
      expect(saved.context, value.context);
      expect(saved.at, value.at);
      expect(saved.approved, approved);
      expect(saved.encode(), value.encode());
    }
    expect(HtmlReviewedPlanConsent.prefix, isNot('studio.planApproval.v1.'));
  });
  test('unknown missing malformed duplicate adapter and noncanonical fields refuse', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (v) => v['version'] = 1.0,
      (v) => v['version'] = 2,
      (v) => v['adapter'] = 'asg-static-html-v1',
      (v) => v['extra'] = true,
      (v) => v.remove('approved'),
      (v) => v['approved'] = 1,
      (v) => v['projectId'] = '../other',
      (v) => v['projectId'] = 'x' * 97,
      (v) => v['context'] = 'A' * 64,
      (v) => v['context'] = 'a' * 63,
      (v) => v['content'] = '',
      (v) => v['content'] = ' \n ',
      (v) => v['content'] = 'bad\u0000graph',
      (v) => v['at'] = '2026-11-26T08:00:00+00:00',
      (v) => v['at'] = '2026-11-26T08:00:00.000',
      (v) => v['at'] = '2019-11-26T08:00:00.000Z',
    ];
    for (final mutate in mutations) {
      final v = jsonDecode(decision().encode()) as Map<String, dynamic>;
      mutate(v);
      expect(
        () => HtmlReviewedPlanConsent.decode(jsonEncode(v)),
        throwsFormatException,
      );
    }
    final duplicated = decision().encode().replaceFirst(
      '"version":1',
      '"version":1,"version":1',
    );
    expect(
      () => HtmlReviewedPlanConsent.decode(duplicated),
      throwsFormatException,
    );
  });
  test('byte and wire bounds refuse oversized buffers without truncation', () {
    for (final text in ['x' * 65537, '界' * 22000]) {
      final v = decision().toJson()..['content'] = text;
      expect(
        () => HtmlReviewedPlanConsent.decode(jsonEncode(v)),
        throwsFormatException,
      );
    }
    expect(
      () => HtmlReviewedPlanConsent.decode(' ' * 150001),
      throwsFormatException,
    );
  });
  test(
    'constructor requires canonical UTC time and bounded explicit context',
    () {
      expect(
        () => HtmlReviewedPlanConsent(
          projectId: 'reviewed-1',
          context: 'a' * 64,
          content: HtmlReviewedOperationPlan.contract,
          approved: true,
          at: DateTime(2026, 11, 26),
        ),
        throwsFormatException,
      );
    },
  );
  test('saved decision rejects malformed unknown mixed and partial graph content', () {
    for (final content in [
      'not a graph',
      HtmlReviewedOperationPlan.contract.replaceFirst('passivePreview', 'run'),
      '${HtmlReviewedOperationPlan.contract}\n${HtmlReviewedOperationPlan.contract}',
      HtmlReviewedOperationPlan.contract.replaceFirst(
        '"dependencies":[]',
        '"dependencies":[],"command":"shell"',
      ),
      HtmlReviewedOperationPlan.contract.replaceFirst(
        '"dependencies":[]',
        '"dependencies":[],"boardTaskId":"T1"',
      ),
      HtmlReviewedOperationPlan.contract.replaceFirst(
        '"version":1',
        '"version":1,"version":1',
      ),
    ]) {
      final wire = decision().toJson()..['content'] = content;
      expect(
        () => HtmlReviewedPlanConsent.decode(jsonEncode(wire)),
        throwsFormatException,
      );
    }
    final graph = jsonDecode(HtmlReviewedOperationPlan.contract.split('\n')[1]);
    graph['tasks'][0]['boardTaskId'] = 'T1';
    graph['tasks'][1]['boardTaskId'] = 'T2';
    final content = '```asg-reviewed-html-plan\n${jsonEncode(graph)}\n```';
    final wire = decision().toJson()..['content'] = content;
    expect(HtmlReviewedPlanConsent.decode(jsonEncode(wire)).content, content);
  });
}
