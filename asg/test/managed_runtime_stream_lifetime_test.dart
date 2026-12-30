// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:asg/services/managed_runtime_native.dart';
import 'package:flutter_test/flutter_test.dart';

// Only shorten the fixture's grace period. The native client's three-second
// status timer, bridge watcher, control socket and HTTP stream are real.
const _grace = Duration(seconds: 9);
const _python = '/usr/bin/python3';

Future<bool> _client(
  String root,
  int port, {
  required bool launch,
  required bool missStatus,
}) async {
  final client = ManagedRuntimeNative(
    port,
    () async => Directory(root),
    (_) {},
    () {},
  );
  if (launch) {
    await client.start(_python, ['-I', '-S', '-B', '$root/stream.py', '$port']);
  } else {
    await client.restoreOwnership();
  }
  final worker = client.identity;
  if (worker == null) throw StateError('No managed worker');
  if (launch) return true;
  if (missStatus) await File('$root/miss-status').create(exclusive: true);
  await Future<void>.delayed(_grace + const Duration(seconds: 1));
  // A missed poll retires prior admission even on successful reconnection.
  return client.ownsProcess &&
      !client.loading &&
      (missStatus
          ? !identical(client.identity, worker)
          : identical(client.identity, worker));
}

// Exiting the isolate drops its periodic timer without sending Stop.
Future<bool> _window(
  String root,
  int port, {
  required bool launch,
  bool missStatus = false,
}) => Isolate.run(
  () => _client(root, port, launch: launch, missStatus: missStatus),
);

void main() {
  _streamTest(missStatus: false);
  _streamTest(missStatus: true);
}

void _streamTest({required bool missStatus}) {
  test(
    missStatus
        ? 'an active stream survives one missed ready status and expires on exit'
        : 'an active stream survives reconnect but cannot keep an abandoned worker alive',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-stream-');
      addTearDown(() => root.delete(recursive: true));
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      expect(port, isNot(8765));

      for (final file in ['qwen_server.py', 'qwen_backends.py']) {
        await File('tools/$file').copy('${root.path}/$file');
      }
      await File('${root.path}/stream.py').writeAsString("""
import os, signal, sys
from concurrent.futures import ThreadPoolExecutor
from http.server import ThreadingHTTPServer
from pathlib import Path
root = Path(__file__).parent
sys.path.insert(0, str(root))
from qwen_server import create_handler, _managed_control, _ManagedAppLifetime

# Drop one authenticated status before extending the lifetime. The listener
# and generation stay available. Stop always goes through the real handler.
contact = _ManagedAppLifetime.contact
def miss_once(self, *, stopping):
    marker = root / 'miss-status'
    if not stopping and marker.exists():
        marker.unlink()
        return False
    return contact(self, stopping=stopping)
_ManagedAppLifetime.contact = miss_once

class Output:
    kind = 'mlx'
    declared_context_tokens = 8192

    def generate(self, messages, tokens, publish, cancelled, deadline):
        for _ in range(180):
            if cancelled.wait(0.2):
                break
            publish('token', 'partial')
        return {'finish_reason': 'stop'}

signal.signal(signal.SIGALRM, signal.default_int_handler)
signal.alarm(50)
port = int(sys.argv[1])
handler = create_handler(Output(), ThreadPoolExecutor(1), 'fixture', root)
server = ThreadingHTTPServer(('127.0.0.1', port), handler)
_ManagedAppLifetime._grace_seconds = ${_grace.inSeconds}
_managed_control(server, os.environ.pop('ASG_MANAGED_RUNTIME_KEY'), port,
                 expire_when_disconnected=True).set()
server.serve_forever()
""");
      addTearDown(() async {
        final cleanup = ManagedRuntimeNative(
          port,
          () async => root,
          (_) {},
          () {},
        );
        await cleanup.restoreOwnership();
        if (cleanup.ownsProcess) await cleanup.stop();
      });

      await _window(root.path, port, launch: true);
      final http = HttpClient()
        ..connectionTimeout = const Duration(seconds: 4)
        ..findProxy = (_) => 'DIRECT';
      addTearDown(() => http.close(force: true));
      final request = await http.post(
        '127.0.0.1',
        port,
        '/v1/chat/completions',
      );
      final body = utf8.encode(
        jsonEncode({
          'model': 'fixture',
          'messages': [
            {'role': 'user', 'content': 'Continue'},
          ],
          'stream': true,
        }),
      );
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set('X-ASG-Chat-Context', 'checkpoint');
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(
        const Duration(seconds: 4),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers.value('X-ASG-Chat-Context'), 'checkpoint');
      final first = Completer<void>();
      final closed = Completer<void>();
      var events = 0;
      final subscription = response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (!line.startsWith('data: ')) return;
            expect(line, isNot('data: [DONE]'));
            if (jsonDecode(line.substring(6)) case {
              'model': 'fixture',
              'choices': [{'delta': {'content': 'partial'}}],
            }) {
              events++;
              if (!first.isCompleted) first.complete();
            }
          }, onDone: closed.complete);
      addTearDown(subscription.cancel);
      await first.future.timeout(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(seconds: 2));
      final monitored = await _window(
        root.path,
        port,
        launch: false,
        missStatus: missStatus,
      );
      expect(await File('${root.path}/miss-status').exists(), isFalse);
      expect(closed.isCompleted, isFalse);
      expect(monitored, isTrue);

      // The original deadline has passed. Keep consuming the same stream
      // through the new grace period without any further app contacts.
      final before = events;
      final disconnected = Stopwatch()..start();
      await closed.future.timeout(_grace + const Duration(seconds: 4));
      expect(events, greaterThan(before));
      // The last status poll can precede exit by up to one polling interval.
      expect(disconnected.elapsed, greaterThan(const Duration(seconds: 4)));
      final released = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await released.close();
      final directory = '${root.path}/managed-$port';
      final current = File('$directory/lifetime.jsonl');
      final lines = await current.readAsLines();
      expect(lines, hasLength(2));
      final end = jsonDecode(lines.last) as Map<String, dynamic>;
      expect(end['reason'], 'grace_expired');
      expect(end['last_status_ms'], isA<int>());

      if (missStatus) {
        // The next launch rotates the expired worker's record. A signed
        // Stop of its replacement must leave that observation intact.
        await _window(root.path, port, launch: true);
        final replacement = ManagedRuntimeNative(
          port,
          () async => root,
          (_) {},
          () {},
        );
        await replacement.restoreOwnership();
        await replacement.stop();
        final previous = File('$directory/lifetime-previous.jsonl');
        expect(await previous.readAsLines(), lines);
        // The worker sends its reply before writing the observation.
        final wait = Stopwatch()..start();
        while ((await current.readAsLines()).length < 2 &&
            wait.elapsed < const Duration(seconds: 2)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final stop = jsonDecode((await current.readAsLines()).last);
        expect(stop['reason'], 'stop_reply_sent');
      }
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
