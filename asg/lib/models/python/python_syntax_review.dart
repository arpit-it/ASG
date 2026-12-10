// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// A fixed-scaffold text snapshot. It grants no file access or execution.
class PythonSyntaxRequest {
  factory PythonSyntaxRequest(Map<String, String> files) {
    if (files.length > filenames.length ||
        !files.containsKey('main.py') ||
        files.keys.any((name) => !filenames.contains(name))) {
      throw const FormatException(
        'Use main.py and optional test_main.py only.',
      );
    }
    final copy = <String, String>{};
    var bytes = 0;
    for (final name in filenames) {
      final text = files[name];
      if (text == null) continue;
      if (text.length > maxFileBytes ||
          text.trim().isEmpty ||
          !_wellFormed(text)) {
        throw const FormatException(
          'Use nonempty, well-formed Unicode source.',
        );
      }
      final size = utf8.encode(text).length;
      bytes += size;
      if (size > maxFileBytes || bytes > maxTotalBytes) {
        throw const FormatException(
          'Python source exceeds the review byte limit.',
        );
      }
      copy[name] = text;
    }
    final snapshot = Map<String, String>.unmodifiable(copy);
    final digest = sha256
        .convert(utf8.encode(jsonEncode({'version': 1, 'files': snapshot})))
        .toString();
    return PythonSyntaxRequest._(snapshot, bytes, digest);
  }

  const PythonSyntaxRequest._(this.files, this.bytes, this.digest);
  static const filenames = ['main.py', 'test_main.py'];
  static const maxFileBytes = 16 * 1024;
  static const maxTotalBytes = 24 * 1024;
  final Map<String, String> files;
  final int bytes;
  final String digest;
}

enum PythonSyntaxStatus {
  notRun,
  parsed,
  syntaxError,
  unsupported,
  toolFailure,
  cancelled,
}

/// One-based universal-newline line and Unicode scalar column positions.
/// Tabs count as one scalar. A column may point one past the line's last scalar.
/// A trailing newline creates a real empty EOF line; no extra line is invented.
class PythonSyntaxDiagnostic {
  PythonSyntaxDiagnostic({
    required this.file,
    required this.line,
    this.column,
    required String message,
  }) : message = _boundedMessage(message) {
    if (!PythonSyntaxRequest.filenames.contains(file) ||
        line < 1 ||
        line > PythonSyntaxRequest.maxFileBytes + 1 ||
        (column != null &&
            (column! < 1 || column! > PythonSyntaxRequest.maxFileBytes + 1)) ||
        this.message.isEmpty ||
        !_wellFormed(this.message) ||
        utf8.encode(this.message).length > maxMessageBytes ||
        this.message.runes.any(
          (r) => (r < 32 && r != 9 && r != 10) || (r >= 127 && r <= 159),
        )) {
      throw const FormatException('Invalid bounded Python syntax diagnostic.');
    }
  }

  static const maxMessageBytes = 512;
  final String file, message;
  final int line;
  final int? column;
  Map<String, Object?> toJson() => {
    'file': file,
    'line': line,
    'column': column,
    'message': message,
  };
}

/// Syntax evidence only. Even parsed source remains untrusted and unexecuted.
class PythonSyntaxReport {
  PythonSyntaxReport({
    required PythonSyntaxRequest request,
    required this.status,
    this.parserVersion,
    Iterable<PythonSyntaxDiagnostic> diagnostics = const [],
  }) : requestDigest = request.digest,
       diagnostics = _boundedDiagnostics(diagnostics) {
    final parsed =
        status == PythonSyntaxStatus.parsed ||
        status == PythonSyntaxStatus.syntaxError;
    if (this.diagnostics.length > maxDiagnostics ||
        (parsed &&
            (parserVersion == null ||
                parserVersion!.length > 10 ||
                parserVersion != parserVersion!.trim() ||
                !RegExp(r'^3\.[0-9]{1,3}(\.[0-9]{1,3})?$')
                    .hasMatch(parserVersion!))) ||
        (!parsed && parserVersion != null) ||
        (status == PythonSyntaxStatus.syntaxError
            ? this.diagnostics.isEmpty
            : this.diagnostics.isNotEmpty)) {
      throw const FormatException('Invalid Python syntax report state.');
    }
    final linesByFile = <String, List<String>>{};
    for (final diagnostic in this.diagnostics) {
      final source = request.files[diagnostic.file];
      if (source == null) {
        throw const FormatException(
          'Diagnostic does not belong to this source.',
        );
      }
      final lines = linesByFile.putIfAbsent(
        diagnostic.file,
        () => source.split(RegExp(r'\r\n|\r|\n')),
      );
      if (diagnostic.line > lines.length ||
          (diagnostic.column != null &&
              diagnostic.column! >
                  lines[diagnostic.line - 1].runes.length + 1)) {
        throw const FormatException('Diagnostic position exceeds this source.');
      }
    }
  }

  static const maxDiagnostics = 20;
  final String requestDigest;
  final PythonSyntaxStatus status;
  final String? parserVersion;
  final List<PythonSyntaxDiagnostic> diagnostics;
  bool get grantsExecution => false;
  String get summary => switch (status) {
    PythonSyntaxStatus.notRun => 'Python syntax review has not run.',
    PythonSyntaxStatus.parsed =>
      'Python AST parsing completed. Compiler context checks were not performed; '
          'code was not executed or approved.',
    PythonSyntaxStatus.syntaxError =>
      'Python syntax errors reported. Code was not executed.',
    PythonSyntaxStatus.unsupported =>
      'Python syntax review is unavailable on this host.',
    PythonSyntaxStatus.toolFailure =>
      'Python syntax review tool failed. No passing result.',
    PythonSyntaxStatus.cancelled =>
      'Python syntax review stopped. No passing result.',
  };
  Map<String, Object?> toJson() => {
    'version': 1,
    'requestDigest': requestDigest,
    'status': status.name,
    'parserVersion': parserVersion,
    'diagnostics': diagnostics.map((value) => value.toJson()).toList(),
  };
}

bool _wellFormed(String text) {
  final units = text.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        return false;
      }
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      return false;
    }
  }
  return true;
}

String _boundedMessage(String value) {
  if (value.length > PythonSyntaxDiagnostic.maxMessageBytes) {
    throw const FormatException('Python syntax diagnostic exceeds its limit.');
  }
  return value.trim();
}

List<PythonSyntaxDiagnostic> _boundedDiagnostics(
  Iterable<PythonSyntaxDiagnostic> values,
) {
  final copy = values.take(PythonSyntaxReport.maxDiagnostics + 1).toList();
  if (copy.length > PythonSyntaxReport.maxDiagnostics) {
    throw const FormatException('Too many Python syntax diagnostics.');
  }
  return List.unmodifiable(copy);
}
