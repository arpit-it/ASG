// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_commit_copy_request.dart';
import 'project_source_observation.dart';
import 'structured_proposal_json.dart';

/// Supplied byte identity only; native admission must recheck the copied file.
final class ImportedDartSupportFile {
  const ImportedDartSupportFile({
    required this.path,
    required this.byteLength,
    required this.digest,
  });
  final String path, digest;
  final int byteLength;
  Map<String, Object> toJson() => {
    'path': path,
    'byte_length': byteLength,
    'sha256': digest,
  };
}

/// Frozen opt-in support scope for diagnostics of one selected file only.
/// No file bodies, physical observations or execution consent are restored here.
final class ImportedDartSupportManifest {
  ImportedDartSupportManifest._(
    this.selectedPath,
    this.selectedByteLength,
    List<ImportedDartSupportFile> files,
    this.recordJson,
  ) : files = List.unmodifiable(files),
      digest = sha256.convert(utf8.encode(recordJson)).toString();
  static const byteLimit = 8192;
  static const supportFileLimit = 3;
  static const selectedFileLimit = 16 * 1024;
  static const supportByteLimit = 32 * 1024;
  static const aggregateLimit = 64 * 1024;
  final String selectedPath, recordJson, digest;
  final int selectedByteLength;
  final List<ImportedDartSupportFile> files;
  int get aggregateBytes =>
      files.fold(selectedByteLength, (total, file) => total + file.byteLength);
  bool get verifiesProject => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;

  factory ImportedDartSupportManifest.create({
    required String selectedPath,
    required int selectedByteLength,
    required Iterable<ImportedDartSupportFile> files,
  }) {
    final ordered = files.toList()..sort((a, b) => a.path.compareTo(b.path));
    return ImportedDartSupportManifest.decode(
      jsonEncode({
        'version': 1,
        'selected_path': selectedPath,
        'selected_byte_length': selectedByteLength,
        'files': ordered.map((f) => f.toJson()).toList(),
      }),
    );
  }

  factory ImportedDartSupportManifest.fromCaptured({
    required String selectedPath,
    required int selectedByteLength,
    required Iterable<ImportedCommitCopyFile> captured,
  }) {
    final all = captured.toList();
    if (all.where((f) => f.path == selectedPath).length != 1 ||
        !ProjectSourceObservation.validSelection(
          all.map((f) => f.path).toList(),
        )) {
      throw const FormatException('The selected file is not captured.');
    }
    return ImportedDartSupportManifest.create(
      selectedPath: selectedPath,
      selectedByteLength: selectedByteLength,
      files: [
        for (final file in all)
          if (file.path != selectedPath)
            ImportedDartSupportFile(
              path: file.path,
              byteLength: file.byteLength,
              digest: file.digest,
            ),
      ],
    );
  }

  factory ImportedDartSupportManifest.decode(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data.keys.join('|') !=
              'version|selected_path|selected_byte_length|files' ||
          data['version'] is! int ||
          data['version'] != 1 ||
          data['selected_path'] is! String ||
          data['selected_byte_length'] is! int ||
          data['files'] is! List) {
        throw const FormatException();
      }
      final selected = data['selected_path'] as String;
      final length = data['selected_byte_length'] as int;
      final rows = data['files'] as List;
      if (length < 1 ||
          length > selectedFileLimit ||
          rows.isEmpty ||
          rows.length > supportFileLimit) {
        throw const FormatException();
      }
      final files = <ImportedDartSupportFile>[];
      for (final row in rows) {
        if (row is! Map<String, dynamic> ||
            row.keys.join('|') != 'path|byte_length|sha256' ||
            row['path'] is! String ||
            row['byte_length'] is! int ||
            row['sha256'] is! String ||
            (row['byte_length'] as int) < 0 ||
            (row['byte_length'] as int) > supportByteLimit ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(row['sha256'] as String)) {
          throw const FormatException();
        }
        files.add(
          ImportedDartSupportFile(
            path: row['path'] as String,
            byteLength: row['byte_length'] as int,
            digest: row['sha256'] as String,
          ),
        );
      }
      final paths = [selected, ...files.map((f) => f.path)];
      if (!ProjectSourceObservation.validSelection(paths) ||
          files.fold(length, (n, f) => n + f.byteLength) > aggregateLimit) {
        throw const FormatException();
      }
      final normalized = paths.map((p) => p.toLowerCase()).toList();
      for (final p in normalized) {
        if (normalized.any((other) => other.startsWith('$p/'))) {
          throw const FormatException();
        }
      }
      for (var i = 1; i < files.length; i++) {
        if (files[i - 1].path.compareTo(files[i].path) >= 0) {
          throw const FormatException();
        }
      }
      if (jsonEncode(data) != raw) throw const FormatException();
      return ImportedDartSupportManifest._(selected, length, files, raw);
    } catch (_) {
      throw const FormatException('Invalid captured Dart support manifest.');
    }
  }
}
