// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/manual_check_observation.dart';
import 'package:asg/models/named_check_observation.dart';
import 'package:asg/models/named_flutter_test_result.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/named_check_observation_store.dart';
import 'package:asg/services/manual_check_observation_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class CheckRecords implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected observation write');
}

void exercise({
  required String name,
  required String key,
  required List<Map<String, Object>> Function(String) decode,
  required List<Map<String, Object>> Function(CheckRecords) load,
  required Map<String, Object> observation,
}) {
  final rawObservation = jsonEncode(observation);
  final valid = '{"version":1,"observations":[$rawObservation]}';
  final variants = <String, String>{
    'outer literal':
        '{"version":1,"observations":[],"observations":[$rawObservation]}',
    'outer escaped':
        '{"version":1,"observations":[],"observati\\u006fns":[$rawObservation]}',
    'version literal':
        '{"version":0,"version":1,"observations":[$rawObservation]}',
    'version escaped':
        '{"version":0,"versi\\u006fn":1,"observations":[$rawObservation]}',
    'nested identity literal': valid.replaceFirst(
      '"runSha256":',
      '"runSha256":"${'b' * 64}","runSha256":',
    ),
    'nested identity escaped': valid.replaceFirst(
      '"runSha256":',
      '"runSha256":"${'b' * 64}","runSh\\u0061256":',
    ),
    if (name == 'manual')
      'nested decision': valid.replaceFirst(
        '"passed":false',
        '"passed":true,"passed":false',
      ),
    if (name == 'named')
      'nested result': valid.replaceFirst(
        '"exitCode":1',
        '"exitCode":0,"exitCode":1',
      ),
  };
  for (final entry in variants.entries) {
    test('$name ${entry.key} rejects decode/load and retains exact storage', () {
      final records = CheckRecords()..values[key] = entry.value;
      final before = Map.of(records.values);
      expect(() => decode(entry.value), throwsFormatException);
      expect(
        () => load(records),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'private guidance',
            'Saved ${name == 'named' ? 'named' : 'manual'} observations are unreadable; records have not been replaced.',
          ),
        ),
      );
      expect(records.values, before);
    });
  }
  test('$name valid separate objects and missing records remain readable', () {
    final records = CheckRecords();
    expect(load(records), isEmpty);
    final observations = [
      observation,
      {...observation, 'checkId': 'C2'},
    ];
    records.values[key] = jsonEncode({
      'version': 1,
      'observations': observations,
    });
    final before = Map.of(records.values);
    expect(load(records), observations);
    expect(decode(records.values[key]!), observations);
    expect(records.values, before);
  });
  test('$name malformed private input has fixed load guidance', () {
    final records = CheckRecords()..values[key] = '{"PRIVATE_TOKEN":';
    final before = Map.of(records.values);
    expect(
      () => load(records),
      throwsA(
        isA<FormatException>().having(
          (e) => '$e',
          'privacy',
          isNot(contains('PRIVATE_TOKEN')),
        ),
      ),
    );
    expect(records.values, before);
  });
}

void main() {
  final at = DateTime.utc(2026, 12, 16);
  final manual = ManualCheckObservation(
    requirementId: 'R1',
    checkId: 'C1',
    requirementSha256: 'a' * 64,
    runSha256: 'c' * 64,
    passed: false,
    observedAt: at,
  );
  const target = FlutterTestTarget(
    file: 'test/supplied_test.dart',
    name: 'opens {"x":1,"x":2}',
  );
  final result = NamedFlutterTestResult.fromCommand({
    'exitCode': 1,
    'timedOut': false,
    'cancelled': false,
    'outputLimitExceeded': false,
    'output': 'PRIVATE_OUTPUT',
    'targetedTest': {
      'file': target.file,
      'name': target.name,
      'status': 'notPassed',
      'reason': 'commandFailed',
    },
  }, target);
  final named = NamedCheckObservation(
    requirementId: 'R1',
    checkId: 'C1',
    requirementSha256: 'a' * 64,
    runSha256: 'c' * 64,
    result: result,
    observedAt: at,
  );
  exercise(
    name: 'manual',
    key: ManualCheckObservationStore.key('p'),
    observation: manual.toJson(),
    decode: (raw) =>
        ManualCheckObservationStore.decode(raw).map((v) => v.toJson()).toList(),
    load: (r) =>
        ManualCheckObservationStore(r)
            .load('p')
            .map((v) => v.toJson())
            .toList(),
  );
  exercise(
    name: 'named',
    key: NamedCheckObservationStore.key('p'),
    observation: named.toJson(),
    decode: (raw) =>
        NamedCheckObservationStore.decode(raw).map((v) => v.toJson()).toList(),
    load: (r) =>
        NamedCheckObservationStore(r).load('p').map((v) => v.toJson()).toList(),
  );
}
