// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'imported_dart_diagnostics.dart';
import 'structured_proposal_json.dart';

/// Explicitly retained historical evidence, never current execution authority.
final class SavedDartObservation {
  SavedDartObservation._(this.request, this.observation, this.recordJson);
  static const byteLimit = 256 * 1024;
  final ImportedDartDiagnosticsRequest request;
  final ImportedDartDiagnosticsObservation observation;
  final String recordJson;
  String get root => request.root;

  factory SavedDartObservation.capture({
    required ImportedDartDiagnosticsRequest request,
    required ImportedDartDiagnosticsObservation observation,
  }) => SavedDartObservation.decode(
    jsonEncode({
      'version': 1,
      'request': request.requestJson,
      'observation': observation.recordJson,
    }),
  );

  factory SavedDartObservation.decode(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic> ||
          value.length != 3 ||
          !value.keys.toSet().containsAll({
            'version',
            'request',
            'observation',
          }) ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['request'] is! String ||
          value['observation'] is! String) {
        throw const FormatException();
      }
      final request = ImportedDartDiagnosticsRequest.restore(
        value['request'] as String,
      );
      final observation = ImportedDartDiagnosticsObservation.fromJson(
        value['observation'] as String,
        request: request,
      );
      if (!observation.completed) throw const FormatException();
      final canonical = jsonEncode({
        'version': 1,
        'request': request.requestJson,
        'observation': observation.recordJson,
      });
      if (raw != canonical) throw const FormatException();
      return SavedDartObservation._(request, observation, canonical);
    } catch (_) {
      throw const FormatException('Saved isolated observation is invalid.');
    }
  }
}
