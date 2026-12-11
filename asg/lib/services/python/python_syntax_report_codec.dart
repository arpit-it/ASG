// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../../models/python/python_syntax_review.dart';

/// Strict data decoding only. No checker, process or runner is admitted here.
class PythonSyntaxReportCodec {
  static const maxReplyBytes = 16 * 1024;

  static PythonSyntaxReport decode(
    String raw, {
    required PythonSyntaxRequest request,
  }) {
    if (raw.length > maxReplyBytes || utf8.encode(raw).length > maxReplyBytes) {
      throw const FormatException(
        'Python syntax reply exceeds its byte limit.',
      );
    }
    _checkStructure(raw);
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic> ||
        !_keys(data, const {
          'version',
          'requestDigest',
          'status',
          'parserVersion',
          'diagnostics',
        }) ||
        data['version'] is! int ||
        data['version'] != 1 ||
        data['requestDigest'] != request.digest ||
        (data['parserVersion'] != null && data['parserVersion'] is! String) ||
        data['diagnostics'] is! List) {
      throw const FormatException('Invalid or stale Python syntax reply.');
    }
    final status = switch (data['status']) {
      'notRun' => PythonSyntaxStatus.notRun,
      'parsed' => PythonSyntaxStatus.parsed,
      'syntaxError' => PythonSyntaxStatus.syntaxError,
      'unsupported' => PythonSyntaxStatus.unsupported,
      'toolFailure' => PythonSyntaxStatus.toolFailure,
      'cancelled' => PythonSyntaxStatus.cancelled,
      _ => throw const FormatException('Unknown Python syntax status.'),
    };
    final values = data['diagnostics'] as List;
    if (values.length > PythonSyntaxReport.maxDiagnostics) {
      throw const FormatException('Too many Python syntax diagnostics.');
    }
    final diagnostics = <PythonSyntaxDiagnostic>[];
    for (final value in values) {
      if (value is! Map<String, dynamic> ||
          !_keys(value, const {'file', 'line', 'column', 'message'}) ||
          value['file'] is! String ||
          value['line'] is! int ||
          (value['column'] != null && value['column'] is! int) ||
          value['message'] is! String) {
        throw const FormatException('Malformed Python syntax diagnostic.');
      }
      diagnostics.add(
        PythonSyntaxDiagnostic(
          file: value['file'] as String,
          line: value['line'] as int,
          column: value['column'] as int?,
          message: value['message'] as String,
        ),
      );
    }
    return PythonSyntaxReport(
      request: request,
      status: status,
      parserVersion: data['parserVersion'] as String?,
      diagnostics: diagnostics,
    );
  }

  // Detect duplicate object keys before jsonDecode can overwrite them.
  // Decode key tokens separately so escaped spellings have the same identity.
  static void _checkStructure(String raw) {
    final stack = <_ReplyContainer>[];
    var inString = false;
    var escaped = false;
    var key = false;
    var start = 0;
    for (var i = 0; i < raw.length; i++) {
      final unit = raw.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (unit == 92) {
          escaped = true;
        } else if (unit == 34) {
          inString = false;
          if (key) {
            final name = jsonDecode(raw.substring(start, i + 1)) as String;
            final frame = stack.last;
            if (!frame.keys.add(name)) {
              throw const FormatException(
                'Duplicate Python syntax reply field.',
              );
            }
            frame.expectsKey = false;
          }
        }
      } else if (unit == 34) {
        inString = true;
        start = i;
        key = stack.isNotEmpty && stack.last.object && stack.last.expectsKey;
      } else if (unit == 123 || unit == 91) {
        if (stack.length >= 4) {
          throw const FormatException(
            'Python syntax reply nesting exceeds its limit.',
          );
        }
        stack.add(_ReplyContainer(unit == 123));
      } else if (unit == 125 || unit == 93) {
        if (stack.isEmpty || stack.last.object != (unit == 125)) {
          throw const FormatException('Malformed Python syntax reply.');
        }
        stack.removeLast();
      } else if (unit == 44 && stack.isNotEmpty && stack.last.object) {
        stack.last.expectsKey = true;
      }
    }
    if (inString || stack.isNotEmpty) {
      throw const FormatException('Incomplete Python syntax reply.');
    }
  }

  static bool _keys(Map<String, dynamic> value, Set<String> expected) =>
      value.length == expected.length && value.keys.every(expected.contains);
}

class _ReplyContainer {
  _ReplyContainer(this.object);
  final bool object;
  final Set<String> keys = {};
  bool expectsKey = true;
}
