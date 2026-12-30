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

Future<void> _client(String root, int port, {required bool launch}) async {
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
  if (!launch) {
    await Future<void>.delayed(_grace + const Duration(seconds: 1));
    if (client.loading || !identical(client.identity, worker)) {
      throw StateError('Restored worker did not stay ready');
    }
  }
}

// Exiting the isolate drops its periodic timer without sending Stop.
Future<void> _window(String root, int port, {required bool launch}) =>
    Isolate.run(() => _client(root, port, launch: launch));

void main() {
  test(
    'an active stream survives reconnect but cannot keep an abandoned worker alive',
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
      await _window(root.path, port, launch: false);
      expect(closed.isCompleted, isFalse);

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
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
