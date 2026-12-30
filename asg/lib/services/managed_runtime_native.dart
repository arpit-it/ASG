// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'managed_runtime_service.dart';

/// Control is separate from the public loopback model API. Never pass a
/// credential to the HTTP listener or use a PID to stop a detached process.
class ManagedRuntimeNative {
  ManagedRuntimeNative(this.port, this.support, this.log, this.onStop);

  final int port;
  final Future<Directory> Function() support;
  final void Function(String) log;
  final void Function() onStop;
  _Receipt? _owned;
  // One process-local match for deadline accounting. No control material
  // survives here, and a match is considered only after authentication.
  ({Digest fingerprint, Object launch})? _lastLaunch;
  // A launch race or lost control can leave a peer between polls.
  // Retain it only to recognize Stop. It never authorizes control.
  _Receipt? _observedPeer;
  Timer? _monitor;
  bool _checking = false;
  bool _loading = false;
  _Receipt? _stopping;

  bool get ownsProcess => _owned != null;
  Object? get identity => _owned?.identity;
  bool get loading => ownsProcess && _loading;

  Future<_Receipt?> _availableReceipt(Directory? initialRoot) async {
    // The previous launch's record may be unreadable until the new bridge
    // publishes its own. Neither restore nor startup can trust it.
    try {
      return await _readReceipt(initialRoot ?? await support());
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<_Receipt?> _readReceipt(Directory root) async {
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
      if (_hex(id, 32) && _hex(key, 64)) {
        return _Receipt(id, key, port, directory);
      }
    }
    return null;
  }

  void _claim(_Receipt receipt, String status) {
    final fingerprint = sha256.convert(
      ascii.encode('$port ${receipt.session} ${receipt.key}'),
    );
    final previous = _lastLaunch;
    final launch = previous != null && previous.fingerprint == fingerprint
        ? previous.launch
        : Object();
    _lastLaunch = (fingerprint: fingerprint, launch: launch);
    receipt.identity = ManagedRuntimeObservation(launch);
    _observedPeer = null;
    _owned = receipt;
    _loading = status == 'loading';
    _monitor ??= Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_check()),
    );
  }

  // Retire observations immediately and keep the startup slot until the
  // result of a local or racing peer Stop is known.
  void _retire(_Receipt receipt) {
    receipt.identity = ManagedRuntimeObservation(receipt.identity.launch);
    _loading = true;
  }

  void _clear(_Receipt receipt, {required bool stopped}) {
    if (!identical(receipt, _owned)) return;
    _owned = null;
    // Another window can still stop this worker before the next restore.
    _observedPeer = stopped ? null : receipt;
    _monitor?.cancel();
    _monitor = null;
    if (stopped) {
      _lastLaunch = null;
      onStop();
    }
    log('Managed runtime control closed.');
  }

  Future<void> _check() async {
    final receipt = _owned;
    if (_checking || receipt == null) return;
    bool current() =>
        identical(receipt, _owned) && !identical(receipt, _stopping);
    _checking = true;
    try {
      var status = await receipt.request('status');
      if (!current()) return;
      if (status == null) {
        // Invalidate Ready immediately. A loading worker is already gated.
        // Keep its identity during one same-receipt retry so a missed poll
        // cannot grant it another startup interval.
        final wasLoading = _loading;
        if (!wasLoading) _retire(receipt);
        status = await receipt.request('status');
        if (!current()) return;
        if (status == null && wasLoading) _retire(receipt);
      }
      if (status == null) {
        final stopped = await receipt.peerStopped();
        if (current()) _clear(receipt, stopped: stopped);
      } else {
        _loading = status == 'loading';
      }
    } finally {
      _checking = false;
    }
  }

  // Reconnect reads once. A new detached launch may need to wait for its
  // own private receipt. Share one monotonic budget across all polls and
  // status calls. Only time out observations, never a future that can claim
  // ownership or continue polling after the caller has moved on.
  Future<({_Receipt receipt, String status})?> _confirm({
    String? key,
    Directory? initialRoot,
  }) async {
    const window = Duration(seconds: 12);
    const interval = Duration(milliseconds: 100);
    final clock = Stopwatch()..start();
    try {
      do {
        if (key != null) {
          final remaining = window - clock.elapsed;
          if (remaining <= Duration.zero) break;
          await Future<void>.delayed(
            remaining < interval ? remaining : interval,
          );
        }
        final readBudget = window - clock.elapsed;
        if (readBudget <= Duration.zero) break;
        final receipt = await _availableReceipt(initialRoot)
            .timeout(readBudget);
        initialRoot = null;
        if (receipt == null) continue;
        final statusBudget = window - clock.elapsed;
        if (statusBudget <= Duration.zero) break;
        final status = await receipt.request('status').timeout(statusBudget);
        if (status != null && clock.elapsed < window) {
          // A live peer has already bound this port. End the losing
          // launch without claiming its worker. Only a separate restore
          // can take control. A stale receipt alone cannot end polling.
          if (key != null && receipt.key != key) {
            if (_owned == null) _observedPeer = receipt;
            return null;
          }
          return (receipt: receipt, status: status);
        }
      } while (key != null);
    } on TimeoutException {
      // A late read or reply cannot authenticate this attempt.
      return null;
    }
    return null;
  }

  // A peer may have stopped since the last recovery poll. Its signed
  // reply must take precedence over observing or starting a replacement.
  Future<bool> _peerStoppedOrChanged(
    _Receipt peer, {
    bool waitForReply = true,
  }) async {
    final stopped = await peer.peerStopped(waitForReply: waitForReply);
    if (_owned != null || !identical(peer, _observedPeer)) return true;
    if (!stopped) return false;
    _observedPeer = null;
    _lastLaunch = null;
    onStop();
    return true;
  }

  /// A peer may bind at any point between health check and startup.
  /// Remember only a verified session for Stop, without taking control.
  Future<bool> observePeer() async {
    final previous = _observedPeer;
    if (_owned != null || (previous != null && !previous.missedRestore)) {
      return false;
    }
    final peer = await _confirm();
    if (peer == null || _owned != null || !identical(previous, _observedPeer)) {
      return false;
    }
    if (previous != null && !previous.matches(peer.receipt)) {
      if (await _peerStoppedOrChanged(previous)) return false;
      if (_owned != null || !identical(previous, _observedPeer)) return false;
    }
    _observedPeer = peer.receipt;
    return true;
  }

  Future<void> restoreOwnership() async {
    // Never replace an existing observation while a peer Stop is settling.
    if (_owned != null) return;
    final peer = _observedPeer;
    bool current() => _owned == null && identical(peer, _observedPeer);
    var verified = await _confirm();
    if (!current()) return;
    if (peer != null && !peer.matches(verified?.receipt)) {
      // Stop closes the control socket before publishing the reply. Allow
      // the full wait on first loss, socket disappearance or replacement.
      // A stale socket after a crash must not delay every offline poll.
      final present = verified == null ? await peer.controlPresent() : false;
      if (!current()) return;
      final blocked = await _peerStoppedOrChanged(
        peer,
        waitForReply: present != true || !peer.missedRestore,
      );
      if (blocked || !current()) return;
      // If the listener could still be present, another app may stop it
      // later. Retain this observation solely to recognize that Stop.
      if (present != false) {
        peer.missedRestore = true;
        return;
      }
      // A missing notice is not Stop. Recheck a replacement after waiting.
      if (verified != null) verified = await _confirm();
      if (!current()) return;
      _observedPeer = null;
    }
    if (verified != null) {
      _claim(verified.receipt, verified.status);
      log('Reconnected to managed runtime.');
    }
  }

  // File locks coordinate separate apps. Within this isolate, avoid even
  // opening a second descriptor, since closing it can release a POSIX lock.
  static final _starting = <int>{};

  Future<RandomAccessFile> _openLaunchLock(Directory root) async {
    final file = File('${root.path}/managed-$port.launch');
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw const FileSystemException('Invalid runtime launch lock.');
    }
    // Never write or delete the lock file. Closing releases the lock,
    // including on app exit, without creating a second lock inode.
    return file.open(mode: FileMode.append);
  }

  Future<void> _releaseLaunch(RandomAccessFile? file) async {
    try {
      await file?.close();
    } finally {
      _starting.remove(port);
    }
  }

  Future<RandomAccessFile?> _reserveLaunch(Directory root) async {
    if (!_starting.add(port)) return null;
    RandomAccessFile? file;
    var reserved = false;
    try {
      file = await _openLaunchLock(root);
      // A peer can have started since the earlier host preflight.
      try {
        await file.lock(FileLock.exclusive);
        final socket = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        await socket.close();
      } on FileSystemException {
        return null;
      } on SocketException {
        return null;
      }
      reserved = true;
      return file;
    } finally {
      // Don't block a peer still completing its temporary port probe.
      if (!reserved) await _releaseLaunch(file);
    }
  }

  Future<void> start(String executable, List<String> arguments) async {
    final key = _randomHex(32);
    final root = await support().timeout(const Duration(seconds: 12));
    final reservation = await _reserveLaunch(root);
    try {
      // Stop frees the port before its acknowledgement is published.
      // Recheck after reservation, also when a peer won the launch race.
      final previous = _observedPeer;
      if (previous != null &&
          (await _peerStoppedOrChanged(previous) ||
              !identical(previous, _observedPeer))) {
        throw StateError('Runtime changed. Check status before starting.');
      }
      if (reservation != null) {
        await Process.start(
          executable,
          arguments,
          mode: ProcessStartMode.detached,
          environment: {'ASG_MANAGED_RUNTIME_KEY': key},
        );
      }
      // A concurrent caller can observe the winner for Stop, but must
      // never start another interpreter or claim the peer as its launch.
      final verified = await _confirm(key: key, initialRoot: root);
      if (reservation == null || verified == null) {
        throw StateError(
          'Managed startup did not confirm ownership. Check Python, the model and port availability.',
        );
      }
      _claim(verified.receipt, verified.status);
      log('Managed runtime started. Waiting for model readiness…');
    } finally {
      if (reservation != null) await _releaseLaunch(reservation);
    }
  }

  Future<void> stop() async {
    final receipt = _owned;
    if (receipt == null || _stopping != null) {
      throw StateError('No managed service available to stop.');
    }
    _stopping = receipt;
    try {
      if (await receipt.request('stop') != 'stopping') {
        throw StateError('The managed service did not confirm Stop.');
      }
      _retire(receipt);
      // A failed notice must never turn an acknowledged Stop into a failure.
      try {
        await receipt.publishStop().timeout(const Duration(seconds: 1));
      } on Exception {
        log(
          'Could not notify other open apps of Stop. They may restart the runtime.',
        );
      }
      _clear(receipt, stopped: true);
      log('Managed runtime stopped.');
    } finally {
      _stopping = null;
    }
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
  _Receipt(this.session, this.key, this.port, this.directory);
  final Directory directory;
  final int port;
  final String session;
  late ManagedRuntimeObservation identity;
  final String key;
  bool missedRestore = false;

  bool matches(_Receipt? other) =>
      other != null && session == other.session && key == other.key;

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

  // The control listener closes before the peer receives the signed reply.
  // Keep only that reply and its public challenges, never the control key or a
  // signed command. Each launch has a fresh key. Only a previously verified
  // session can identify its Stop after the control connection closes.
  late String _stopReply;
  static const confirmationWindow = Duration(seconds: 3);
  static const _replySize = 64 + 1 + 32 + 1 + 64;
  File get _confirmation => File('${directory.path}/last-stop');
  File get _sessionReply => File('${directory.path}/stop-$session');
  static const _retainedReplies = 8;

  Future<bool> _privateDirectory() async {
    final stat = await directory.stat();
    return stat.type == FileSystemEntityType.directory &&
        stat.mode & 0x3f == 0 &&
        !await FileSystemEntity.isLink(directory.path) &&
        !await FileSystemEntity.isLink(directory.parent.path);
  }

  Future<void> publishStop() async {
    if (!await _privateDirectory()) throw const FileSystemException();
    final staging = await directory.createTemp('ack-');
    final file = File('${staging.path}/reply');
    try {
      await file.writeAsString(_stopReply);
      // Replace only the directory entry. Never write through an existing link.
      final type = await FileSystemEntity.type(
        _confirmation.path,
        followLinks: false,
      );
      if ((type != FileSystemEntityType.notFound &&
              type != FileSystemEntityType.file) ||
          !await _privateDirectory()) {
        throw const FileSystemException();
      }
      await file.rename(_confirmation.path);
      // A second app can already have started and stopped a new session
      // before the first app polls. Preserve this reply only after the
      // legacy slot was published. Concurrent publishers own distinct paths.
      await _retainReply(file);
    } finally {
      if (await file.exists()) await file.delete();
      await staging.delete();
    }
  }

  Future<void> _retainReply(File staging) async {
    // Preserve the bytes from this session, never copy a competing reply.
    // Bound work even when the private directory has unrelated entries.
    const scanLimit = 32;
    Stream<FileSystemEntity> entries() => directory.list(followLinks: false);
    if (!await _privateDirectory() ||
        await entries().take(scanLimit + 1).length > scanLimit) {
      throw const FileSystemException();
    }
    await staging.create(exclusive: true);
    await staging.writeAsString(_stopReply);
    if (!await _privateDirectory() ||
        await FileSystemEntity.type(_sessionReply.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw const FileSystemException();
    }
    await staging.rename(_sessionReply.path);

    // Publish before pruning. Concurrent publishers may observe the same
    // old entry, but neither depends on that entry remaining in place.
    final recent = <({File file, DateTime time})>[];
    await for (final entry in entries().take(scanLimit)) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      if (!name.startsWith('stop-') || !_hex(name.substring(5), 32)) continue;
      try {
        if (await _readReply(entry) == null) continue;
        final stat = await entry.stat();
        if (stat.type == FileSystemEntityType.file) {
          recent.add((file: entry, time: stat.modified));
        }
      } on PathNotFoundException {
        continue;
      }
    }
    recent.sort((a, b) {
      final order = b.time.compareTo(a.time);
      return order != 0 ? order : a.file.path.compareTo(b.file.path);
    });
    for (final old in recent.skip(_retainedReplies)) {
      if (!await _privateDirectory()) throw const FileSystemException();
      try {
        if (await _readReply(old.file) != null) await old.file.delete();
      } on PathNotFoundException {
        continue;
      }
    }
  }

  Future<List<String>?> _readReply(File file) async {
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size != _replySize ||
        await FileSystemEntity.isLink(file.path)) {
      return null;
    }
    final bytes = await file
        .openRead(0, _replySize + 1)
        .expand<int>((part) => part)
        .toList();
    if (bytes.length != _replySize) return null;
    final parts = String.fromCharCodes(bytes).split(' ');
    return parts.length == 3 &&
            _hex(parts.first, 64) &&
            _hex(parts[1], 32) &&
            _hex(parts.last, 64)
        ? parts
        : null;
  }

  bool _authenticated(List<String> parts) =>
      parts.last == _proof('${parts.first} ${parts[1]} $port', 'stopping');

  Future<bool> _matchesStop() async {
    final latest = await _readReply(_confirmation);
    if (latest == null) return false;
    if (_authenticated(latest)) return true;
    final retained = await _readReply(_sessionReply);
    return retained != null && _authenticated(retained);
  }

  Future<bool> peerStopped({bool waitForReply = true}) =>
      _waitForStop(waitForReply)
          .timeout(confirmationWindow, onTimeout: () => false);

  Future<bool> _waitForStop(bool waitForReply) async {
    // Allow for the two-second control exchange and local publication.
    final watch = Stopwatch()..start();
    do {
      try {
        if (!await _privateDirectory()) return false;
        if (await _matchesStop()) return true;
      } on FileSystemException {
        // Atomic replacement can race a read. Missing evidence is never Stop.
      }
      if (!waitForReply) return false;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    } while (watch.elapsed < confirmationWindow);
    return false;
  }

  String get _controlPath => '/tmp/asg-$session/control';

  // Presence only affects how long to remember a previously verified peer.
  // Neither ownership nor a Stop can be inferred from a filesystem entry.
  Future<bool?> controlPresent() async {
    try {
      final type = await FileSystemEntity.type(
        _controlPath,
        followLinks: false,
      ).timeout(confirmationWindow);
      return type == FileSystemEntityType.unixDomainSock;
    } on TimeoutException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  Future<String?> request(String command) async {
    Socket? socket;
    try {
      final endpoint = InternetAddress(
        _controlPath,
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
        if (result.last != _proof(context, status)) return null;
        if (command == 'stop') _stopReply = '$nonce $challenge ${result.last}';
        return status;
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
