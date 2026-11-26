// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/html/html_reviewed_check_observation.dart';
import '../../models/html/saved_reviewed_html.dart';
import '../record_storage.dart';

/// One exact-bound observation, separate from source and registration records.
class HtmlReviewedCheckStore {
  HtmlReviewedCheckStore(this.records);
  final RecordStorage records;
  static String key(SavedReviewedHtml saved) =>
      '${HtmlReviewedCheckObservation.prefix}${saved.projectId}';
  static String binding(SavedReviewedHtml saved) =>
      sha256.convert(utf8.encode(saved.encode())).toString();
  HtmlReviewedCheckObservation? load(SavedReviewedHtml saved) {
    final raw = records.getString(key(saved));
    if (raw == null) return null;
    final value = HtmlReviewedCheckObservation.decode(raw);
    final bytes = saved.proposal.files.values.fold<int>(
      0,
      (n, s) => n + utf8.encode(s).length,
    );
    if (value.binding != binding(saved) ||
        value.files != saved.proposal.files.length ||
        value.bytes != bytes) {
      throw StateError(
        'Historical observation does not match this registration.',
      );
    }
    return value;
  }

  Future<void> save(
    SavedReviewedHtml saved,
    HtmlReviewedCheckObservation observation, {
    required void Function() authorize,
  }) async {
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw UnsupportedError('Transactional history unavailable.');
    }
    final before = storage.getString(key(saved));
    // Never silently overwrite a corrupt or differently bound observation.
    load(saved);
    final bytes = saved.proposal.files.values.fold<int>(
      0,
      (n, s) => n + utf8.encode(s).length,
    );
    if (observation.binding != binding(saved) ||
        observation.files != saved.proposal.files.length ||
        observation.bytes != bytes) {
      throw StateError('Observation changed.');
    }
    authorize();
    await storage.commitRecords(
      expected: {key(saved): before},
      updates: {key(saved): observation.encode()},
      authorize: authorize,
    );
    if (storage.getString(key(saved)) != observation.encode()) {
      throw StateError('Saved identity observation changed after commit.');
    }
  }
}
