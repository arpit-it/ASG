// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../models/build_history_entry.dart';
import '../models/structured_proposal_json.dart';
import '../models/source_generation.dart';
import '../models/generation_save_failure.dart';
import 'record_storage.dart';

/// Identifies one confirmed write, including its timestamped history bytes.
/// A retry can have the same directory, outputs and steps as an older success.
final class GenerationWrite {
  GenerationWrite._(this._key, this._project, this._previous, this._value);

  final String _key;
  final GeneratedProject _project;
  final Map<String, dynamic>? _previous;
  final String _value;
}

class SourceGenerationStore {
  SourceGenerationStore(this.records, {this.prefix = 'studio.generation.v1.'});
  final String prefix;
  final RecordStorage records;

  Map<String, dynamic>? _record(String id) {
    final raw = records.getString('$prefix$id');
    if (raw == null) return null;
    final value = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    return Map<String, dynamic>.from(value as Map);
  }

  GeneratedProject? load(String id) {
    final json = _record(id);
    if (json == null) return null;
    // Corruption must block writes and execution, not disappear.
    parseHistory(json);
    return GeneratedProject.fromJson(json);
  }

  static List<BuildHistoryEntry> parseHistory(Map<String, dynamic> json) {
    if (!json.containsKey('buildHistory') &&
        !json.containsKey('buildHistoryVersion')) {
      return const [];
    }
    if (json['buildHistoryVersion'] != 1 || json['buildHistory'] is! List) {
      throw const FormatException('Unsupported build history.');
    }
    return List.unmodifiable(
      (json['buildHistory'] as List).map(
        (entry) =>
            BuildHistoryEntry.fromJson(Map<String, dynamic>.from(entry as Map)),
      ),
    );
  }

  List<BuildHistoryEntry> history(String id) {
    final json = _record(id);
    return json == null ? const [] : parseHistory(json);
  }

  /// Current outcome and journal share one durable record/publication point.
  /// Promotion uses this same encoding in its conditional transaction.
  String encodeUpdate(String id, GeneratedProject project) =>
      _encodeUpdate(_record(id), project);

  String _encodeUpdate(
    Map<String, dynamic>? previous,
    GeneratedProject project,
  ) {
    GeneratedProject.fromJson(project.toJson());
    final entries = previous == null
        ? <BuildHistoryEntry>[]
        : [...parseHistory(previous)];
    if (previous != null) {
      final legacy = GeneratedProject.fromJson(previous);
      if (!previous.containsKey('buildHistory') &&
          (legacy.phase == SourceGenerationPhase.ready ||
              legacy.phase == SourceGenerationPhase.failed)) {
        entries.add(BuildHistoryEntry(recordedAt: null, project: legacy));
      }
    }
    final terminal =
        project.phase == SourceGenerationPhase.ready ||
        project.phase == SourceGenerationPhase.failed;
    if (terminal &&
        (entries.isEmpty ||
            previous?['phase'] == SourceGenerationPhase.verifying.name ||
            jsonEncode(entries.last.project.toJson()) !=
                jsonEncode(project.toJson()))) {
      entries.add(
        BuildHistoryEntry(recordedAt: DateTime.now().toUtc(), project: project),
      );
    }
    return jsonEncode({
      ...project.toJson(),
      'buildHistoryVersion': 1,
      'buildHistory': entries.map((entry) => entry.toJson()).toList(),
    });
  }

  /// Preserve the journal verbatim: selecting history is not a new test run.
  String encodeRollback(String id, BuildHistoryEntry selected) {
    final previous = _record(id);
    if (previous == null) throw StateError('No saved working build.');
    GeneratedProject.fromJson(previous);
    final entries = parseHistory(previous);
    if (selected.project.phase != SourceGenerationPhase.ready ||
        selected.project.sources.isEmpty ||
        selected.project.outputs.isEmpty ||
        !entries.any(
          (entry) =>
              jsonEncode(entry.toJson()) == jsonEncode(selected.toJson()),
        )) {
      throw StateError(
        'Select a saved successful version with artifact evidence.',
      );
    }
    return jsonEncode({
      ...selected.project.toJson(),
      'buildHistoryVersion': 1,
      'buildHistory': previous['buildHistory'],
    });
  }

  Future<GenerationWrite> save(String id, GeneratedProject project) async {
    // Encoding/validation precedes the setter. Reconciliation must use these
    // exact timestamped history bytes, without retrying the write or encoding.
    final previous = _record(id);
    final value = _encodeUpdate(previous, project);
    final key = '$prefix$id';
    await _write(key, value);
    return GenerationWrite._(key, project, previous, value);
  }

  /// The runner can settle after Build closes. Only its own last checkpoint
  /// may be completed, even if a newer run uses the same output directory.
  Future<GenerationWrite> saveReportedFailure(
    GenerationWrite checkpoint,
    GeneratedProject failure,
  ) async {
    if (failure.phase != SourceGenerationPhase.failed ||
        failure.failedOperation.isEmpty ||
        failure.directory != checkpoint._project.directory) {
      throw StateError('Expected a reported verification failure.');
    }
    final previous = jsonDecode(checkpoint._value) as Map<String, dynamic>;
    final value = _encodeUpdate(previous, failure);
    await _write(checkpoint._key, value, expected: checkpoint._value);
    return GenerationWrite._(checkpoint._key, failure, previous, value);
  }

  /// Stop or withdrawal arrived while the final verification was being saved.
  /// Rebuild from the journal before that write, never by dropping the latest
  /// successful entry or matching a directory. Refuse a superseded record.
  Future<GeneratedProject> rejectReady(
    GenerationWrite write,
    String reason,
  ) async {
    if (write._project.phase != SourceGenerationPhase.ready) {
      throw StateError('Expected a verified build.');
    }
    final failed = write._project.copy(
      phase: SourceGenerationPhase.failed,
      error: reason,
    );
    await _write(
      write._key,
      _encodeUpdate(write._previous, failed),
      expected: write._value,
    );
    return failed;
  }

  Future<void> _write(String key, String value, {String? expected}) async {
    try {
      final storage = records;
      if (expected != null && storage is ConditionalRecordStorage) {
        await storage.commitRecords(
          expected: {key: expected},
          updates: {key: value},
          authorize: () {},
        );
        return;
      }
      if (expected != null && storage.getString(key) != expected) {
        throw GenerationSaveUnconfirmed();
      }
      if (!await storage.setString(key, value)) {
        throw StateError('Generation outcome could not be saved.');
      }
    } catch (_) {
      var confirmed = false;
      try {
        confirmed =
            records.getString(key) == value && records.getString(key) == value;
      } catch (_) {
        // Cached old or unreadable bytes never establish a failed write.
      }
      if (!confirmed) throw GenerationSaveUnconfirmed();
    }
  }
}
