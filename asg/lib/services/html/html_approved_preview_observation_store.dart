// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/html/html_approved_preview_observation.dart';
import '../record_storage.dart';
import '../requirements_store.dart';
import 'html_project_store.dart';
import 'html_starter_store.dart';
import 'html_reviewed_project_store.dart';
import 'html_reviewed_plan_consent_store.dart';

/// Latest successful startup only. History cannot authorize a future operation.
class HtmlApprovedPreviewObservationStore {
  HtmlApprovedPreviewObservationStore(this.consent, {DateTime Function()? now})
    : _now = now ?? (() => DateTime.now().toUtc());
  final HtmlReviewedPlanConsentStore consent;
  final DateTime Function() _now;
  static final _writers = Expando<Set<String>>();
  String get key =>
      '${HtmlApprovedPreviewObservation.prefix}${consent.saved.projectId}';
  bool get isSaving => _writers[consent.records]?.contains(key) ?? false;
  static String binding(String pinned) =>
      sha256.convert(utf8.encode(pinned)).toString();
  HtmlApprovedPreviewObservation? read() {
    final raw = consent.records.getString(key);
    if (raw == null) return null;
    final value = HtmlApprovedPreviewObservation.decode(raw);
    if (value.projectId != consent.saved.projectId) {
      throw StateError('Approved preview observation key mismatch.');
    }
    return value;
  }

  Future<void> save(
    String pinned, {
    required int files,
    required int bytes,
    required void Function() authorize,
  }) async {
    final storage = consent.records;
    if (storage is! ConditionalRecordStorage) {
      throw UnsupportedError('Transactional observation storage unavailable.');
    }
    final writers = _writers[storage] ??= <String>{};
    if (!writers.add(key)) throw StateError('Observation write pending.');
    try {
      final expected = {
        for (final k in [
          key,
          consent.key,
          HtmlProjectStore.projectsKey,
          HtmlStarterStore.key,
          HtmlReviewedProjectStore.key(consent.saved.projectId),
          RequirementsStore.key(consent.saved.projectId),
        ])
          k: storage.getString(k),
      };
      read(); // Preserve unreadable prior bytes instead of replacing them.
      final expectedBytes = consent.saved.proposal.files.values.fold<int>(
        0,
        (n, s) => n + utf8.encode(s).length,
      );
      if (files != consent.saved.proposal.files.length ||
          bytes != expectedBytes) {
        throw StateError('Approved preview counts changed.');
      }
      final observation = HtmlApprovedPreviewObservation(
        projectId: consent.saved.projectId,
        decision: binding(pinned),
        at: _now(),
        files: files,
        bytes: bytes,
      );
      void current() {
        authorize();
        consent.requireApproved(pinned);
        authorize();
        consent.requireApproved(pinned);
      }

      current();
      await storage.commitRecords(
        expected: expected,
        updates: {key: observation.encode()},
        authorize: current,
      );
      current();
      if (storage.getString(key) != observation.encode()) {
        throw StateError('Approved preview observation changed after commit.');
      }
    } finally {
      writers.remove(key);
    }
  }
}
