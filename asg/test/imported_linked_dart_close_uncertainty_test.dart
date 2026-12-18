// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// A real failed close leaves ownership ambiguous. Check the private boundary
// without exposing a descriptor injection hook or closing a test runner handle.
String _source(String unit) =>
    File('lib/services/imported_linked_dart_$unit.dart')
        .readAsStringSync()
        .replaceAll(RegExp(r'\s+'), ' ');

void main() {
  final host = _source('diagnostics_host_native');
  final resources = _source('native_resources');
  const direct = '_TransportNative.close(fd)';
  const stream = '_closeStream!(_stream!)';

  test('only a successful close permits the callback and EBADF probe', () {
    final start = host.indexOf('bool _confirmDescriptorClosure(');
    expect(start, isNonNegative);
    final body = host.indexOf('{', start);
    expect(
      host.substring(body, host.indexOf('}', body) + 1),
      '{ if (code != 0) return false; afterClose?.call(fd); '
      'return _Stamp.tryDescriptor(fd) == null; }',
    );
    expect(direct.allMatches(host), hasLength(3));
    expect(direct.allMatches(resources), hasLength(1));
    expect(stream.allMatches(resources), hasLength(1));
  });

  test('marker recovery rejects an uncertain close before any new probe', () {
    final start = resources.indexOf('void verifyAckCurrent() {');
    final end = resources.indexOf('void verifySettledRead()', start);
    final check = resources.substring(start, end);
    final guard = check.indexOf(
      'if (handle.closeAttempted && !handle.closed) {',
    );
    expect(guard, isNonNegative);
    final refusal = check.indexOf('throw StateError(', guard);
    expect(refusal, greaterThan(guard));
    expect(refusal, lessThan(check.indexOf('}', guard)));
    expect(check.indexOf('_Stamp.read('), greaterThan(refusal));
    expect(check.indexOf('_Stamp.tryDescriptor('), greaterThan(refusal));
  });

  void check(
    String name,
    String source, {
    String attempted = 'closeAttempted',
    String close = direct,
    String arguments = 'fd, code',
    String failure = 'throw ',
    String success = 'closed = true;',
  }) {
    test('$name rejects uncertain closure before retiring ownership', () {
      final gate =
          '$attempted = true; final code = $close; '
          'if (!_confirmDescriptorClosure($arguments)) { ';
      final matches = gate.allMatches(source);
      expect(matches.length, 1, reason: name);
      final start = matches.single.end;
      final end = source.indexOf('}', start);
      expect(source.substring(start, end), startsWith(failure));
      expect(source.startsWith(' $success', end + 1), isTrue, reason: success);
    });
  }

  check('workspace parent', host, arguments: 'fd, code, afterClose');
  check(
    'transport root',
    host,
    attempted: '_transportCloseAttempted',
    arguments: 'fd, code, _afterTransportClose',
    failure: '_unknown = true; throw ',
    success:
        '_transportDescriptor = null; _transportDescriptorIdentity = null; '
        '_transportCloseAttempted = false;',
  );
  check('transport file', host);
  check(
    'pipe',
    resources,
    arguments: 'fd, code, (fd) => after?.call(role, fd)',
  );
  check(
    'catalog stream',
    resources,
    attempted: 'source.closeAttempted',
    close: stream,
    arguments: 'source.fd, code',
    success: 'source.closed = true;',
  );
}
