// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import '../models/model_request_provenance.dart';
import '../models/repair_attempt.dart';
import '../models/structured_proposal_json.dart';
import '../models/selected_repair_request.dart';
import '../models/session_proposal_request.dart';
import 'repair_request_context.dart';
import 'record_storage.dart';
import 'requirements_store.dart';

/// Freezes selected input identity; the journal assigns the actual ordinal.
/// Neither capture nor preparation grants transport or execution authority.
final class SelectedRepairRequestCapture {
  SelectedRepairRequestCapture({
    required this.context,
    required Map<String, String> originals,
    required this.modelRequest,
  }) : sourceSha256 = Map.unmodifiable({
         for (final entry in originals.entries)
           entry.key: SelectedRepairRequest.fingerprint(entry.value),
       }) {
    if (context.selectedSessionBinding == null) {
      throw StateError('A selected repair session is required.');
    }
    context.requireCurrent();
  }

  final RepairRequestContext context;
  final ModelRequestProvenance modelRequest;
  final Map<String, String> sourceSha256;

  SelectedRepairRequest prepare(RepairAttempt reserved) {
    context.requireCurrent();
    final binding = context.selectedSessionBinding!;
    final board = RequirementsStore(context.records).load(context.projectId);
    final task = board.tasks.singleWhere((t) => t.id == binding.boardTaskId);
    final rawSession = context.selectedSessionRecord;
    if (rawSession == null || !context.matchesFailure(reserved.failure)) {
      throw StateError('Selected repair reservation context changed.');
    }
    final working = context.workingRecord;
    final origin = SelectedRepairRequest(
      projectId: context.projectId,
      attemptNumber: reserved.number,
      boardTaskId: task.id,
      requirementId: task.requirementId,
      requirementsRevision: board.revision,
      reservationSha256: SelectedRepairRequest.fingerprint(
        jsonEncode(reserved.toJson()),
      ),
      failedRunSha256: SelectedRepairRequest.fingerprint(
        jsonEncode(reserved.failure.toJson()),
      ),
      workingSha256: working == null
          ? null
          : SelectedRepairRequest.fingerprint(working),
      requestSessionRecord: rawSession,
      sourceSha256: sourceSha256,
      modelRequest: modelRequest,
    );
    origin.requireAttempt(reserved);
    return origin;
  }
}

/// A read-only page. Never refresh the cached execution or budget records
/// from a history operation.
abstract interface class SourceReviewHistoryStorage implements RecordStorage {
  Future<List<SessionProposalRequest>> readInitialHistory(
    String projectId,
    String sessionId,
  );

  Future<SelectedRepairHistory> readRepairHistory(
    String projectId,
    String sessionId,
  );
}

/// Reads historical identities without checking current approval or working state.
/// Missing optional provenance never removes legacy journal/budget evidence.
final class SelectedRepairRequestStore {
  SelectedRepairRequestStore(this.records, this.projectId);
  final RecordStorage records;
  final String projectId;
  static const maxVisibleProjectAttempts = 32;

  FutureOr<SelectedRepairHistory> reload(String sessionId) {
    final source = records;
    if (source is SourceReviewHistoryStorage) {
      return source.readRepairHistory(projectId, sessionId);
    }
    return load(sessionId);
  }

  static RepairAttemptJournal _decode(String? raw) {
    if (raw == null) return RepairAttemptJournal([]);
    final decoded = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    return RepairAttemptJournal.fromJson(decoded as Map<String, dynamic>);
  }

  static int _omitted(RepairAttemptJournal journal) =>
      journal.attempts.length > maxVisibleProjectAttempts
      ? journal.attempts.length - maxVisibleProjectAttempts
      : 0;

  static String _originKey(String projectId, RepairAttempt attempt) =>
      '${SelectedRepairRequest.prefix}$projectId.${attempt.number}';

  /// The caller keeps the journal and its visible origins in one transaction.
  static Future<SelectedRepairHistory> readSnapshot(
    String projectId,
    String sessionId,
    Future<String?> Function(String) read,
  ) async {
    final journal = _decode(await read('studio.repairAttempts.v1.$projectId'));
    final origins = <String, String?>{};
    for (final attempt in journal.attempts.skip(_omitted(journal))) {
      final key = _originKey(projectId, attempt);
      origins[key] = await read(key);
    }
    return _page(projectId, sessionId, journal, (key) => origins[key]);
  }

  SelectedRepairHistory load(String sessionId) {
    final reads = <String, String?>{};
    String? read(String key) {
      final value = records.getString(key);
      reads[key] = value;
      return value;
    }

    try {
      final raw = read('studio.repairAttempts.v1.$projectId');
      final page = _page(projectId, sessionId, _decode(raw), read);
      if (reads.entries.any((e) => records.getString(e.key) != e.value)) {
        throw StateError('Repair history changed while loading.');
      }
      return page;
    } catch (_) {
      throw StateError(
        'Saved repair history is unavailable. Retry loading it.',
      );
    }
  }

  static SelectedRepairHistory _page(
    String projectId,
    String sessionId,
    RepairAttemptJournal journal,
    String? Function(String) read,
  ) {
    final omitted = _omitted(journal);
    final entries = <SelectedRepairHistoryEntry>[];
    for (final attempt in journal.attempts.skip(omitted).toList().reversed) {
      SelectedRepairRequest? origin;
      SelectedRepairRequestReference? reference;
      try {
        final key = _originKey(projectId, attempt);
        final value = read(key);
        if (value != null) {
          final decoded = SelectedRepairRequest.decode(value);
          if (decoded.storageKey != key) {
            throw const FormatException('Repair origin identity changed.');
          }
          decoded.requireAttempt(attempt);
          if (decoded.requestSession.sessionId != sessionId) continue;
          origin = decoded;
          if (attempt.status == RepairAttemptStatus.proposed) {
            reference = SelectedRepairRequestReference.forProposed(
              decoded,
              attempt,
            );
          }
        }
      } catch (_) {
        origin = null;
        reference = null;
        // Optional unreadable records retain bare attempt facts only.
      }
      entries.add(
        SelectedRepairHistoryEntry(
          attempt: attempt,
          origin: origin,
          reference: reference,
        ),
      );
    }
    return SelectedRepairHistory(entries, omittedProjectAttempts: omitted);
  }
}
