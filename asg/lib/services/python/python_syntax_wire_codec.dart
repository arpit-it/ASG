// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../../models/python/python_syntax_review.dart';
import 'python_syntax_report_codec.dart';

/// Data framing only. This does not select or launch an interpreter.
class PythonSyntaxWireCodec {
  static const maxRequestBytes = 160 * 1024;

  static List<int> encode(PythonSyntaxRequest request) {
    final bytes = utf8.encode(
      jsonEncode({
        'version': 1,
        'requestDigest': request.digest,
        'files': request.files,
      }),
    );
    if (bytes.length > maxRequestBytes) {
      throw const FormatException(
        'Python syntax request exceeds its byte limit.',
      );
    }
    return List<int>.unmodifiable(bytes);
  }
}

/// One reply's separate bounded channels. Never exposes partial passing data.
///
/// A future host must close stdin after writing the request, own process cleanup,
/// and call finish only after exit and BOTH output streams have settled. This
/// object supplies no process or cancellation authority.
class PythonSyntaxReplyCollector {
  PythonSyntaxReplyCollector(this.request);

  static const maxStderrBytes = 4 * 1024;
  final PythonSyntaxRequest request;
  final List<int> _stdout = [];
  int _stderrBytes = 0;
  bool _stdoutClosed = false, _stderrClosed = false;
  bool _failed = false, _finished = false;

  Never _refuse() {
    _failed = true;
    _stdout.clear();
    throw const FormatException('Python syntax worker reply was refused.');
  }

  void _open(bool closed) {
    if (_failed || _finished || closed) _refuse();
  }

  void addStdout(List<int> chunk) {
    _open(_stdoutClosed);
    if (chunk.length > PythonSyntaxReportCodec.maxReplyBytes - _stdout.length ||
        chunk.any((byte) => byte < 0 || byte > 255)) {
      _refuse();
    }
    _stdout.addAll(chunk);
  }

  void addStderr(List<int> chunk) {
    _open(_stderrClosed);
    if (chunk.length > maxStderrBytes - _stderrBytes ||
        chunk.any((byte) => byte < 0 || byte > 255)) {
      _refuse();
    }
    // Error output is never rendered or decoded as a report.
    _stderrBytes += chunk.length;
  }

  void closeStdout() {
    _open(_stdoutClosed);
    _stdoutClosed = true;
  }

  void closeStderr() {
    _open(_stderrClosed);
    _stderrClosed = true;
  }

  void abort() {
    _failed = true;
    _stdout.clear();
  }

  PythonSyntaxReport finish({required int exitCode}) {
    if (_failed ||
        _finished ||
        !_stdoutClosed ||
        !_stderrClosed ||
        exitCode != 0 ||
        _stderrBytes != 0) {
      _refuse();
    }
    _finished = true;
    try {
      // The fixed worker emits exactly one JSON line, including its final LF.
      final raw = utf8.decode(_stdout, allowMalformed: false);
      if (!raw.endsWith('\n') ||
          raw.substring(0, raw.length - 1).contains(RegExp(r'[\r\n]'))) {
        _refuse();
      }
      return PythonSyntaxReportCodec.decode(
        raw.substring(0, raw.length - 1),
        request: request,
      );
    } catch (_) {
      _refuse();
    } finally {
      _stdout.clear();
    }
  }
}
