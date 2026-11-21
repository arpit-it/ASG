// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'imported_head_index_observation.dart';
import 'imported_linked_commit_source_intent.dart';
import 'imported_linked_commit_source_observation.dart';
import 'structured_proposal_json.dart';

/// Historical data only. Reopening never restores consent or currentness.
final class ImportedLinkedCommitSourceRecord {
  ImportedLinkedCommitSourceRecord._(this.request, this.observation);
  final ImportedLinkedCommitSourceIntent request;
  final ImportedLinkedCommitSourceObservation observation;
  factory ImportedLinkedCommitSourceRecord.capture(
    ImportedLinkedCommitSourceIntent request,
    ImportedLinkedCommitSourceObservation observation,
  ) => ImportedLinkedCommitSourceRecord._(
    ImportedLinkedCommitSourceIntent.restore(
      request.requestJson,
      headRequest: request.headRequest,
      headObservation: request.headObservation,
    ),
    ImportedLinkedCommitSourceObservation.fromJson(
      observation.recordJson,
      request: request,
    ),
  );
  Map<String, String> get data => {
    'head_request': request.headRequest.requestJson,
    'head_observation': request.headObservation.recordJson,
    'request': request.requestJson,
    'observation': observation.recordJson,
  };
  static ImportedLinkedCommitSourceRecord decode(Object? value) {
    if (value is! Map<String, dynamic> ||
        value.length != 4 ||
        !value.keys.toSet().containsAll({
          'head_request',
          'head_observation',
          'request',
          'observation',
        }) ||
        value.values.any((v) => v is! String)) {
      throw const FormatException();
    }
    final head = ImportedHeadIndexRequest.restore(value['head_request']);
    final parent = ImportedHeadIndexObservation.fromJson(
      value['head_observation'],
      request: head,
    );
    final request = ImportedLinkedCommitSourceIntent.restore(
      value['request'],
      headRequest: head,
      headObservation: parent,
    );
    return ImportedLinkedCommitSourceRecord.capture(
      request,
      ImportedLinkedCommitSourceObservation.fromJson(
        value['observation'],
        request: request,
      ),
    );
  }
}

final class ImportedLinkedCommitSourceHistory {
  ImportedLinkedCommitSourceHistory({
    required this.latest,
    required this.lastObserved,
  }) {
    if (lastObserved != null &&
        (!lastObserved!.observation.observed ||
            lastObserved!.request.roots.root != latest.request.roots.root)) {
      throw const FormatException('Invalid linked source history.');
    }
    if (latest.observation.observed &&
        (lastObserved == null ||
            jsonEncode(latest.data) != jsonEncode(lastObserved!.data))) {
      throw const FormatException(
        'Observed history must retain its successful record.',
      );
    }
  }
  final ImportedLinkedCommitSourceRecord latest;
  final ImportedLinkedCommitSourceRecord? lastObserved;
  String get recordJson => jsonEncode({
    'version': 1,
    'root': latest.request.roots.root,
    'latest': latest.data,
    'last_observed': lastObserved?.data,
  });
  factory ImportedLinkedCommitSourceHistory.decode(String raw) {
    try {
      if (raw.length > 1024 * 1024 || utf8.encode(raw).length > 1024 * 1024) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      if (d is! Map<String, dynamic> ||
          d.length != 4 ||
          !d.keys.toSet().containsAll({
            'version',
            'root',
            'latest',
            'last_observed',
          }) ||
          d['version'] is! int ||
          d['version'] != 1) {
        throw const FormatException();
      }
      final latest = ImportedLinkedCommitSourceRecord.decode(d['latest']);
      if (d['root'] != latest.request.roots.root) throw const FormatException();
      return ImportedLinkedCommitSourceHistory(
        latest: latest,
        lastObserved: d['last_observed'] == null
            ? null
            : ImportedLinkedCommitSourceRecord.decode(d['last_observed']),
      );
    } catch (_) {
      throw const FormatException('Invalid linked source history.');
    }
  }
}
