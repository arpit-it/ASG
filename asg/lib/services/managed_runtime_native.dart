// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Control is separate from the public loopback model API. Never pass a
/// credential to the HTTP listener or use a PID to stop a detached process.
class ManagedRuntimeNative {
  ManagedRuntimeNative(this.port, this.support, this.log);

  final int port;
  final Future<Directory> Function() support;
  final void Function(String) log;
  _Receipt? _owned;
  Timer? _monitor;
  bool _checking = false;
  bool _loading = false;

  bool get ownsProcess => _owned != null;
  Object? get identity => _owned?.identity;
  bool get loading => ownsProcess && _loading;

  Future<_Receipt?> _read() async {
    final root = await support();
    final directory = Directory('${root.path}/managed-$port');
    final file = File('${directory.path}/service.json');
    for (final entity in [directory, file]) {
      final stat = await entity.stat();
      if (stat.type !=
              (entity is Directory
                  ? FileSystemEntityType.directory
                  : FileSystemEntityType.file) ||
          stat.mode & 0x3f != 0 ||
          await FileSystemEntity.isLink(entity.path)) {
        return null;
      }
    }
    final bytes = await file
        .openRead(0, 257)
        .expand<int>((chunk) => chunk)
        .toList();
    if (bytes.length > 256) return null;
    final value = jsonDecode(utf8.decode(bytes));
    if (value case {'session': final String id, 'key': final String key}) {
      if (_hex(id, 32) && _hex(key, 64)) return _Receipt(id, key, port);
    }
    return null;
  }

  void _claim(_Receipt receipt, String status) {
    _owned = receipt;
    _loading = status == 'loading';
    _monitor ??= Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_check()),
    );
  }

  void _clear(_Receipt receipt) {
    if (!identical(receipt, _owned)) return;
    _owned = null;
    _monitor?.cancel();
    _monitor = null;
    log('Managed runtime control closed.');
  }

  Future<void> _check() async {
    final receipt = _owned;
    if (_checking || receipt == null) return;
    _checking = true;
    try {
      final status = await receipt.request('status');
      if (status == null) {
        _clear(receipt);
      } else if (identical(receipt, _owned)) {
        _loading = status == 'loading';
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> restoreOwnership() async {
    final previous = _owned;
    try {
      final receipt = await _read();
      final status = await receipt?.request('status');
      if (receipt != null && status != null && identical(previous, _owned)) {
        _claim(receipt, status);
        log('Reconnected to managed runtime.');
      }
    } on FileSystemException {
      // A missing or inaccessible receipt must never grant control.
    } on FormatException {
      // A malformed receipt is not evidence of ownership.
    }
  }

  Future<void> start(String executable, List<String> arguments) async {
    final key = _randomHex(32);
    await Process.start(
      executable,
      arguments,
      mode: ProcessStartMode.detached,
      environment: {'ASG_MANAGED_RUNTIME_KEY': key},
    );
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 12)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final receipt = await _read();
      if (receipt == null || receipt.key != key) continue;
      final status = await receipt.request('status');
      if (status == null) continue;
      _claim(receipt, status);
      log('Managed runtime started. Waiting for model readiness…');
      return;
    }
    throw StateError(
      'Managed startup did not confirm ownership. Check Python, the model and port availability.',
    );
  }

  Future<void> stop() async {
    final receipt = _owned;
    if (receipt == null || await receipt.request('stop') != 'stopping') {
      throw StateError('The managed service did not confirm Stop.');
    }
    _clear(receipt);
    log('Managed runtime stopped.');
  }
}

String _randomHex(int length) {
  final random = Random.secure();
  return List.generate(
    length,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

bool _hex(String value, int length) =>
    value.length == length && !RegExp('[^0-9a-f]').hasMatch(value);

class _Receipt {
  _Receipt(this.session, this.key, this.port);
  final int port;
  final String session;
  final Object identity = Object();
  final String key;

  String _proof(String nonce, String message) {
    final bytes = [
      for (var i = 0; i < key.length; i += 2)
        int.parse(key.substring(i, i + 2), radix: 16),
    ];
    return Hmac(
      sha256,
      bytes,
    ).convert(ascii.encode('$nonce $message')).toString();
  }

  Future<String?> request(String command) async {
    Socket? socket;
    try {
      final endpoint = InternetAddress(
        '/tmp/asg-$session/control',
        type: InternetAddressType.unix,
      );
      final client = await Socket.connect(
        endpoint,
        0,
        timeout: const Duration(seconds: 1),
      );
      socket = client;
      Future<String?> exchange() async {
        final lines = StreamIterator(
          client.expand<int>((bytes) => bytes).take(160).transformBytes(),
        );
        if (!await lines.moveNext()) return null;
        final nonce = lines.current;
        if (!_hex(nonce, 64)) return null;
        final challenge = _randomHex(16);
        final context = '$nonce $challenge $port';
        client.writeln('$command $challenge ${_proof(context, command)}');
        await client.flush();
        if (!await lines.moveNext()) return null;
        final result = lines.current.split(' ');
        if (result.length != 2) return null;
        final status = result.first;
        if (command == 'stop'
            ? status != 'stopping'
            : !{'loading', 'ready'}.contains(status)) {
          return null;
        }
        return result.last == _proof(context, status) ? status : null;
      }

      return await exchange().timeout(const Duration(seconds: 2));
    } on Exception {
      return null;
    } finally {
      socket?.destroy();
    }
  }
}

extension on Stream<int> {
  Stream<String> transformBytes() async* {
    final buffer = <int>[];
    await for (final byte in this) {
      if (byte == 10) {
        yield ascii.decode(buffer);
        buffer.clear();
      } else {
        buffer.add(byte);
      }
    }
  }
}
