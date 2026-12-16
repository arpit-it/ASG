// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../models/requirements_board.dart';
import '../models/structured_proposal_json.dart';
import 'record_storage.dart';

class RequirementsStore {
  RequirementsStore(this.records);
  final RecordStorage records;
  static String key(String projectId) => 'studio.requirements.v1.$projectId';
  // Serializes same-session editors through the app's shared storage instance.
  static final _writers = Expando<Set<String>>();
  RequirementsBoard load(String projectId) {
    final raw = records.getString(key(projectId));
    if (raw == null) return RequirementsBoard();
    try {
      final value = jsonDecode(raw);
      rejectDuplicateJsonMembers(raw);
      return RequirementsBoard.fromJson(value as Map<String, dynamic>);
    } catch (_) {
      throw const FormatException(
        'Saved requirements are unreadable. They have not been replaced.',
      );
    }
  }

  Future<RequirementsBoard> save(
    String projectId,
    RequirementsBoard original,
    RequirementsBoard draft, {
    void Function()? authorize,
    bool preserveUnchanged = false,
    Map<String, String?> additionalExpectedInputs = const {},
  }) async {
    final inputs = Map<String, String?>.unmodifiable(additionalExpectedInputs);
    void check() {
      authorize?.call();
      if (inputs.entries.any(
        (entry) => records.getString(entry.key) != entry.value,
      )) {
        throw StateError('Related requirements inputs changed. Reopen review.');
      }
    }

    check();
    final writers = _writers[records] ??= <String>{};
    if (!writers.add(projectId)) {
      throw StateError(
        'Requirements are being saved. Retry after the current save.',
      );
    }
    try {
      original.validate();
      draft.validate();
      final previous = records.getString(key(projectId));
      if (inputs.containsKey(key(projectId)) &&
          inputs[key(projectId)] != previous) {
        throw StateError('Requirements inputs changed. Reopen review.');
      }
      final current = load(projectId);
      current.validate();
      if (jsonEncode(current.toJson()) != jsonEncode(original.toJson())) {
        throw StateError(
          'Requirements changed. Reopen the board before editing.',
        );
      }
      final comparable = RequirementsBoard(
        revision: current.revision,
        requirements: draft.requirements,
        tasks: draft.tasks,
      );
      comparable.validate();
      final unchanged =
          preserveUnchanged &&
          previous != null &&
          jsonEncode(comparable.toJson()) == jsonEncode(current.toJson());
      final saved = unchanged
          ? current
          : RequirementsBoard(
              revision: current.revision + 1,
              requirements: draft.requirements,
              tasks: draft.tasks,
            );
      saved.validate();
      // A no-op still traverses the original same-byte CAS and authorization.
      final encoded = unchanged ? previous : jsonEncode(saved.toJson());
      final storage = records;
      check();
      // Legacy adapters retain their immediate prewrite check, not a durable
      // multi-record transaction across an asynchronous setString.
      if (storage is ConditionalRecordStorage) {
        // Compare durable bytes, not just this session's potentially stale cache.
        await storage.commitRecords(
          expected: {...inputs, key(projectId): previous},
          updates: {key(projectId): encoded},
          authorize: check,
        );
      } else if (!await storage.setString(key(projectId), encoded)) {
        throw StateError('Requirements could not be saved. Retry your edit.');
      }
      return saved;
    } finally {
      writers.remove(projectId);
    }
  }
}
