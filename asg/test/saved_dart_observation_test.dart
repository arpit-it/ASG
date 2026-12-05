// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'imported_dart_diagnostics_test.dart' show supportDiagnosticsFixture;

import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/services/imported_commit_edit_store.dart';

import 'package:asg/models/imported_commit_edit_comparison.dart';
import 'package:asg/models/imported_dart_diagnostics.dart';
import 'package:asg/models/saved_dart_observation.dart';
import 'package:asg/services/imported_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_dart_diagnostics_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_copy_controller_test.dart' show CopyRecords;
import 'imported_commit_edit_comparison_controller_test.dart'
    show comparisonRecords, comparisonResult;
import 'imported_dart_diagnostics_controller_test.dart'
    show diagnosticSdk, diagnosticResult;

Future<
  ({
    CopyRecords records,
    SavedDartObservation record,
    ImportedCommitEditComparisonObservation comparison,
  })
>
savedObservationFixture({
  String status = 'clean',
  String run = 'e',
  bool support = false,
}) async {
  final records = await comparisonRecords();
  if (support) {
    final f = supportDiagnosticsFixture();
    records.values[ImportedCommitCopyStore.key(f.compared.root)] =
        f.copies.recordJson;
    records.values[ImportedCommitEditStore.key(f.compared.root)] =
        f.edits.recordJson;
  }
  final compared = ImportedCommitEditComparisonStore(records)
      .read('/project', 'd' * 32)
      .request;
  final comparison = comparisonResult(compared);
  final store = ImportedDartDiagnosticsStore(records);
  final selected = store.select(compared, comparison);
  final request = store.request(
    selected: selected,
    observation: comparison,
    sdk: diagnosticSdk(),
    runId: run * 32,
    includeCapturedSupport: support,
  );
  final data =
      jsonDecode(diagnosticResult(request).recordJson) as Map<String, dynamic>;
  data['status'] = status;
  if (status == 'issues' || status == 'incomplete') {
    data['diagnostics'] = [
      {
        'severity': 'ERROR',
        'type': 'COMPILE_TIME_ERROR',
        'code': status == 'incomplete'
            ? 'uri_does_not_exist'
            : 'invalid_assignment',
        'message': 'SUPPLIED saved diagnostic',
        'offset': 0,
        'length': 1,
        'line': 1,
        'column': 1,
      },
    ];
  } else if (status == 'unavailable' || status == 'stopped') {
    data['reason'] = status;
    data['protocol_version'] = null;
  }
  final observation = ImportedDartDiagnosticsObservation.fromJson(
    jsonEncode(data),
    request: request,
  );
  final record = SavedDartObservation.capture(
    request: request,
    observation: observation,
  );
  return (records: records, record: record, comparison: comparison);
}

void main() {
  test('saved v2 history restores exact support metadata without support bodies or authority', () async {
    final f = await savedObservationFixture(support: true),
        restored = SavedDartObservation.decode(f.record.recordJson);
    expect(
      restored.request.supportManifest!.recordJson,
      f.record.request.supportManifest!.recordJson,
    );
    expect(restored.request.selectedPath, 'lib/src/main.dart');
    expect(restored.request.authorizesProjectExecution, false);
    expect(restored.recordJson, isNot(contains('const answer = 42;')));
  });

  for (final status in ['clean', 'issues', 'incomplete']) {
    test(
      'saved $status preserves exact bound evidence without authority',
      () async {
        final f = await savedObservationFixture(status: status);
        final decoded = SavedDartObservation.decode(f.record.recordJson);
        expect(decoded.recordJson, f.record.recordJson);
        expect(decoded.root, '/project');
        expect(decoded.request.digest, decoded.observation.requestDigest);
        expect(decoded.observation.status.name, status);
        expect(decoded.request.verifiesProject, isFalse);
        expect(decoded.request.authorizesProjectExecution, isFalse);
        expect(decoded.request.authorizesMutation, isFalse);
      },
    );
  }
  for (final status in ['unavailable', 'stopped']) {
    test(
      'incomplete outcome $status cannot become saved successful evidence',
      () async {
        await expectLater(
          savedObservationFixture(status: status),
          throwsFormatException,
        );
      },
    );
  }
  test(
    'strict saved schema refuses ambiguous altered and oversized records',
    () async {
      final f = await savedObservationFixture();
      final value = jsonDecode(f.record.recordJson) as Map<String, dynamic>;
      for (final raw in [
        jsonEncode({...value, 'version': true}),
        jsonEncode({...value, 'version': 1.0}),
        jsonEncode({...value, 'unexpected': true}),
        f.record.recordJson.replaceFirst('{', '{"version":1,'),
        ' ${f.record.recordJson}',
        jsonEncode({...value, 'observation': 'private-invalid-receipt'}),
        jsonEncode({...value, 'request': ' ${value['request']}'}),
        jsonEncode({...value, 'observation': ' ${value['observation']}'}),
        jsonEncode({
          ...value,
          'request': (value['request'] as String).replaceFirst(
            '{',
            '{"version":1,',
          ),
        }),
        jsonEncode({
          ...value,
          'observation': 'é' * (SavedDartObservation.byteLimit ~/ 2 + 1),
        }),
        'x' * (SavedDartObservation.byteLimit + 1),
      ]) {
        expect(() => SavedDartObservation.decode(raw), throwsFormatException);
      }
      final other = await savedObservationFixture(run: 'c');
      expect(
        () => SavedDartObservation.capture(
          request: other.record.request,
          observation: f.record.observation,
        ),
        throwsFormatException,
      );
    },
  );
}
