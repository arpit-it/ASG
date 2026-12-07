// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/saved_linked_dart_observation.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';

import 'imported_linked_dart_diagnostics_test.dart'
    show Fixture, diagnosticsData;

void main() {
  test('linked v2 saved history restores exact support scope and retains full captured context', () {
    final f = Fixture(capturedSupport: true),
        request = f.diagnostics(includeCapturedSupport: true);
    final observed = ImportedLinkedDartDiagnosticsObservation.fromJson(
      jsonEncode(diagnosticsData(request)),
      request: request,
    );
    final saved = SavedLinkedDartObservation.capture(observed),
        restored = SavedLinkedDartObservation.decode(saved.recordJson);
    expect(
      restored.request.supportManifest!.recordJson,
      request.supportManifest!.recordJson,
    );
    expect(
      restored.request.diagnosticsProfile,
      ImportedLinkedDartDiagnosticsRequest.supportProfile,
    );
    expect(
      restored.request.sdkReviewRequest.matches(request.sdkReviewRequest),
      true,
    );
    expect(restored.request.authorizesExecution, false);
    expect(restored.observation.verifiesProject, false);
    expect(restored.recordJson, saved.recordJson);
    expect(
      restored.request.comparison.copyHistory.recordJson,
      request.comparison.copyHistory.recordJson,
    );
  });

  for (final status in ['unavailable', 'stopped']) {
    test('does not save $status as completed evidence', () {
      final request = Fixture().diagnostics(),
          data = diagnosticsData(Fixture().diagnostics());
      data['status'] = status;
      data['reason'] = status == 'stopped' ? 'stopped' : 'unavailable';
      data['protocol_version'] = null;
      final value = ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(data),
        request: request,
      );
      expect(
        () => SavedLinkedDartObservation.capture(value),
        throwsFormatException,
      );
    });
  }

  test('cold history retains exact context without authority', () {
    final r = Fixture().diagnostics();
    final o = ImportedLinkedDartDiagnosticsObservation.fromJson(
      jsonEncode(diagnosticsData(r)),
      request: r,
    );
    final saved = SavedLinkedDartObservation.capture(o),
        restored = SavedLinkedDartObservation.decode(
          SavedLinkedDartObservation.capture(o).recordJson,
        );
    expect(restored.request.requestJson, r.requestJson);
    expect(restored.observation.recordJson, o.recordJson);
    expect(restored.request.sdk.recordJson, r.sdk.recordJson);
    expect(restored.recordJson, saved.recordJson);
    expect(restored.observation.authorizesExecution, isFalse);
    expect(restored.observation.verifiesProject, isFalse);
  });
  test('rejects mismatched binding and noncanonical records', () {
    final r = Fixture().diagnostics();
    final saved = SavedLinkedDartObservation.capture(
      ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(diagnosticsData(r)),
        request: r,
      ),
    );
    final d = jsonDecode(saved.recordJson) as Map<String, dynamic>;
    final o = jsonDecode(d['observation'] as String) as Map<String, dynamic>;
    o['request_sha256'] = '0' * 64;
    for (final bad in [
      jsonEncode({...d, 'observation': jsonEncode(o)}),
      jsonEncode({...d, 'extra': 1}),
      jsonEncode({...d, 'version': 1.0}),
      '${saved.recordJson}\n',
      ' ' * (SavedLinkedDartObservation.byteLimit + 1),
    ]) {
      expect(
        () => SavedLinkedDartObservation.decode(bad),
        throwsFormatException,
      );
    }
  });
}
