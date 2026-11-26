// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:math';

import '../../models/html/html_approved_preview_attempt.dart';
import '../../models/html/html_approved_preview_attempt_journal.dart';
import '../record_storage.dart';
import '../requirements_store.dart';
import 'html_approved_preview_observation_store.dart';
import 'html_reviewed_plan_consent_store.dart';
import 'html_project_store.dart';
import 'html_starter_store.dart';
import 'html_reviewed_project_store.dart';

/// An in-memory exact reservation handle. Decoded metadata cannot construct it.
class HtmlPreviewAttemptReservation {
  HtmlPreviewAttemptReservation._(this.value, this._journal);
  final String _journal;
  final HtmlApprovedPreviewAttempt value;
}

/// Atomically writes latest-attempt and bounded journal metadata.
/// Settlement cannot grant source/runner authority.
class HtmlApprovedPreviewAttemptStore {
  HtmlApprovedPreviewAttemptStore(this.consent, {DateTime Function()? now})
    : _now = now ?? (() => DateTime.now().toUtc());
  final HtmlReviewedPlanConsentStore consent;
  final DateTime Function() _now;
  static final _writers = Expando<Set<String>>();
  HtmlPreviewAttemptReservation? _owned;
  String get key =>
      '${HtmlApprovedPreviewAttempt.prefix}${consent.saved.projectId}';
  String get journalKey =>
      '${HtmlApprovedPreviewAttemptJournal.prefix}${consent.saved.projectId}';

  /// Legacy latest metadata is included without writing or inferring an outcome.
  HtmlApprovedPreviewAttemptJournal readJournal() {
    final latest = read();
    final raw = consent.records.getString(journalKey);
    if (raw == null) {
      return HtmlApprovedPreviewAttemptJournal(
        projectId: consent.saved.projectId,
        attempts: [?latest],
      );
    }
    final journal = HtmlApprovedPreviewAttemptJournal.decode(raw);
    if (journal.projectId != consent.saved.projectId ||
        journal.attempts.isEmpty ||
        journal.attempts.last.encode() != latest?.encode()) {
      throw StateError('Attempt journal differs from latest metadata.');
    }
    return journal;
  }

  bool get isSaving => _writers[consent.records]?.contains(key) ?? false;
  HtmlApprovedPreviewAttempt? read() {
    final raw = consent.records.getString(key);
    if (raw == null) return null;
    final value = HtmlApprovedPreviewAttempt.decode(raw);
    if (value.projectId != consent.saved.projectId) {
      throw StateError('Attempt key mismatch.');
    }
    return value;
  }

  ConditionalRecordStorage get _storage {
    final storage = consent.records;
    if (storage is! ConditionalRecordStorage) {
      throw UnsupportedError('Transactional attempt storage unavailable.');
    }
    return storage;
  }

  Set<String> _lock() {
    final writers = _writers[consent.records] ??= <String>{};
    if (!writers.add(key)) throw StateError('Attempt write pending.');
    return writers;
  }

  Future<HtmlPreviewAttemptReservation> reserve(
    String pinned,
    void Function() authorize,
  ) async {
    if (_owned != null) throw StateError('Settle the owned attempt first.');
    final storage = _storage;
    final writers = _lock();
    try {
      final expected = {
        for (final k in [
          key,
          journalKey,
          consent.key,
          HtmlProjectStore.projectsKey,
          HtmlStarterStore.key,
          HtmlReviewedProjectStore.key(consent.saved.projectId),
          RequirementsStore.key(consent.saved.projectId),
        ])
          k: storage.getString(k),
      };
      final journal = readJournal();
      void current() {
        authorize();
        consent.requireApproved(pinned);
        authorize();
        consent.requireApproved(pinned);
      }

      current();
      final random = Random.secure();
      final value = HtmlApprovedPreviewAttempt(
        projectId: consent.saved.projectId,
        decision: HtmlApprovedPreviewObservationStore.binding(pinned),
        id: List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
        started: _now(),
        finished: null,
        status: HtmlPreviewAttemptStatus.reserved,
        phase: HtmlPreviewAttemptPhase.identity,
      );
      final nextJournal = journal.append(value).encode();
      await storage.commitRecords(
        expected: expected,
        updates: {key: value.encode(), journalKey: nextJournal},
        authorize: current,
      );
      current();
      if (storage.getString(key) != value.encode() ||
          storage.getString(journalKey) != nextJournal) {
        throw StateError('Attempt changed after reservation.');
      }
      return _owned = HtmlPreviewAttemptReservation._(value, nextJournal);
    } finally {
      writers.remove(key);
    }
  }

  Future<void> finish(
    HtmlPreviewAttemptReservation reservation, {
    required HtmlPreviewAttemptStatus status,
    required HtmlPreviewAttemptPhase phase,
  }) async {
    if (!identical(_owned, reservation) ||
        status == HtmlPreviewAttemptStatus.reserved) {
      throw StateError('Owned terminal attempt required.');
    }
    final storage = _storage;
    final writers = _lock();
    try {
      final prior = reservation.value;
      final value = HtmlApprovedPreviewAttempt(
        projectId: prior.projectId,
        decision: prior.decision,
        id: prior.id,
        started: prior.started,
        finished: _now(),
        status: status,
        phase: phase,
      );
      final nextJournal = HtmlApprovedPreviewAttemptJournal.decode(
        reservation._journal,
      ).settleLast(prior, value).encode();
      void owned() {
        if (!identical(_owned, reservation) ||
            storage.getString(key) != prior.encode() ||
            storage.getString(journalKey) != reservation._journal) {
          throw StateError('Attempt reservation changed.');
        }
      }

      owned();
      await storage.commitRecords(
        expected: {key: prior.encode(), journalKey: reservation._journal},
        updates: {key: value.encode(), journalKey: nextJournal},
        authorize: owned,
      );
      if (storage.getString(key) != value.encode() ||
          storage.getString(journalKey) != nextJournal) {
        throw StateError('Attempt changed after settlement.');
      }
      _owned = null;
    } finally {
      writers.remove(key);
    }
  }
}
