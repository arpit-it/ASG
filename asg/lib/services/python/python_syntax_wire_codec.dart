// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../../models/python/python_syntax_review.dart';
import 'python_syntax_report_codec.dart';

/// Data framing only. This does not select or launch an interpreter.
class PythonSyntaxWireCodec {
  static const maxRequestBytes = 160 * 1024;

  /// Outer supervisor framing only. Logical EOF keeps its control input open
  /// for Stop; a future adapter must separately own physical pipe settlement.
  static List<int> encodeSupervisorRequest(PythonSyntaxRequest request) {
    final envelope = {
      'version': 1,
      'kind': 'request',
      'request': _requestData(request),
    };
    final bytes = utf8.encode('${jsonEncode(envelope)}\n');
    if (bytes.length > maxRequestBytes) {
      throw const FormatException(
        'Python syntax supervisor frame exceeds its byte limit.',
      );
    }
    return List<int>.unmodifiable(bytes);
  }

  /// Checked data bridge for the existing raw input producer. This does not
  /// dispatch input or authorize an adapter to close a physical control pipe.
  static List<int> encodeSupervisorWorkerRequest(List<int> raw) {
    try {
      final length = raw.length;
      if (length == 0 || length > maxRequestBytes) {
        throw const FormatException();
      }
      final snapshot = List<int>.generate(
        length,
        (index) => raw[index],
        growable: false,
      );
      if (snapshot.any((byte) => byte < 0 || byte > 255)) {
        throw const FormatException();
      }
      final value = jsonDecode(utf8.decode(snapshot, allowMalformed: false));
      if (value is! Map<String, Object?> ||
          value.length != 3 ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['requestDigest'] is! String ||
          value['files'] is! Map<String, Object?>) {
        throw const FormatException();
      }
      final files = value['files'] as Map<String, Object?>;
      if (files.values.any((source) => source is! String)) {
        throw const FormatException();
      }
      final request = PythonSyntaxRequest({
        for (final entry in files.entries) entry.key: entry.value as String,
      });
      if (value['requestDigest'] != request.digest) {
        throw const FormatException();
      }
      // Round-tripping rejects duplicate keys, extra whitespace/key ordering,
      // alternative escapes and any other ambiguity hidden by JSON decoding.
      final canonical = encode(request);
      if (canonical.length != snapshot.length) {
        throw const FormatException();
      }
      for (var index = 0; index < canonical.length; index++) {
        if (canonical[index] != snapshot[index]) {
          throw const FormatException();
        }
      }
      return encodeSupervisorRequest(request);
    } catch (_) {
      throw const FormatException('Python syntax raw input was refused.');
    }
  }

  static List<int> encodeSupervisorEof() =>
      List<int>.unmodifiable(utf8.encode('{"version":1,"kind":"eof"}\n'));

  static List<int> encodeSupervisorStop() =>
      List<int>.unmodifiable(utf8.encode('{"version":1,"kind":"stop"}\n'));

  static Map<String, Object> _requestData(PythonSyntaxRequest request) => {
    'version': 1,
    'requestDigest': request.digest,
    'files': request.files,
  };

  static List<int> encode(PythonSyntaxRequest request) {
    final bytes = utf8.encode(jsonEncode(_requestData(request)));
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
/// A raw inner-worker host closes its input after the request. A supervisor
/// adapter instead sends logical EOF and retains its physical control stream
/// for Stop. The host owns cleanup and calls finish only after exit and BOTH
/// output streams settle. This object supplies no process/cancellation authority.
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
