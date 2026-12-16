// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/plan_approval.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    throw StateError('Unexpected write');
  }
}

void main() {
  final approval = PlanApproval(
    messageIndex: 2,
    content: 'Plan {"approved":false,"approved":true}',
    context: 'Original {"revision":1,"revision":2}',
    approved: true,
    recordedAt: DateTime.utc(2026, 12, 16),
  );
  final clean = jsonEncode(approval.toJson());
  for (final member in [
    'messageIndex',
    'content',
    'context',
    'approved',
    'recordedAt',
    r'appro\u0076ed',
  ]) {
    test(
      'duplicate $member refuses approval adoption and preserves records',
      () {
        final records = Records();
        records.values['studio.planApproval.v1.project'] = clean.replaceFirst(
          '{',
          '{"$member":"conflicting",',
        );
        final before = Map.of(records.values);
        expect(
          () => PlanApprovalStore(records).load('project'),
          throwsFormatException,
        );
        expect(records.values, before);
        expect(records.writes, 0);
      },
    );
  }
  test('valid approval and missing record retain compatibility', () {
    final records = Records();
    records.values['studio.planApproval.v1.project'] = clean;
    final before = Map.of(records.values);
    final store = PlanApprovalStore(records);
    expect(store.load('project')?.toJson(), approval.toJson());
    expect(store.load('missing'), isNull);
    expect(records.values, before);
    expect(records.writes, 0);
  });
}
