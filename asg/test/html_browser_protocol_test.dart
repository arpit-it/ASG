// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tools/test_html_preview_browser.dart' show Protocol;

// Fault injection covers socket stream/send failures without browser execution.
class FaultSocket extends Stream<dynamic> implements WebSocket {
  final events = StreamController<dynamic>();
  bool failSend = false;
  @override
  void add(dynamic data) {
    if (failSend) throw StateError('fixture send failure');
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    unawaited(events.close());
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => events.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'socket stream failure settles commands and closes the transport',
    () async {
      final socket = FaultSocket();
      final protocol = Protocol(socket);
      final pending = expectLater(
        protocol.call('Page.enable'),
        throwsStateError,
      );
      socket.events.addError(StateError('fixture stream failure'));
      await pending;
      expect(protocol.pendingCount, 0);
      await expectLater(protocol.call('again'), throwsStateError);
      await protocol.close();
    },
  );
  test('synchronous send failure cannot leak a pending command', () async {
    final socket = FaultSocket()..failSend = true;
    final protocol = Protocol(socket);
    await expectLater(protocol.call('Page.enable'), throwsStateError);
    expect(protocol.pendingCount, 0);
    await protocol.close();
  });
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
  });
  test('closed browser transport settles pending command promptly', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<WebSocket>();
    final sub = server.listen((request) async {
      accepted.complete(await WebSocketTransformer.upgrade(request));
    });
    final socket = await WebSocket.connect('ws://127.0.0.1:${server.port}');
    final peer = await accepted.future;
    final protocol = Protocol(socket);
    final result = protocol
        .call('Page.enable')
        .then((_) => 'success', onError: (Object e) => 'error');
    try {
      await peer.close();
      final settled = await Future.any([
        result,
        Future<String>.delayed(
          const Duration(milliseconds: 200),
          () => 'pending',
        ),
      ]);
      expect(
        settled,
        'error',
        reason: 'Transport close must settle ownership, not wait for the 10s command timeout',
      );
    } finally {
      await protocol.close();
      await sub.cancel();
      await server.close(force: true);
    }
  });
  for (final payload in [
    '{',
    '[]',
    '{"id":1,"result":[]}',
    '{"id":1,"result":{},"error":{}}',
    [1, 2, 3],
    '{"method":"Log.entryAdded","params":{}}',
    'a' * (Protocol.maxMessageBytes + 1),
  ]) {
    test('invalid or oversized message fails closed', () async {
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = Completer<WebSocket>();
      final sub = server.listen(
        (r) async => accepted.complete(await WebSocketTransformer.upgrade(r)),
      );
      final socket = await WebSocket.connect('ws://127.0.0.1:${server.port}');
      final peer = await accepted.future;
      final protocol = Protocol(socket);
      try {
        final first = expectLater(
          protocol.call('Page.enable').timeout(const Duration(seconds: 1)),
          throwsStateError,
        );
        final second = expectLater(
          protocol.call('Log.enable').timeout(const Duration(seconds: 1)),
          throwsStateError,
        );
        peer.add(payload);
        await Future.wait([first, second]);
        expect(protocol.pendingCount, 0);
        await expectLater(protocol.call('again'), throwsStateError);
      } finally {
        await protocol.close();
        await peer.close();
        await sub.cancel();
        await server.close(force: true);
      }
    });
  }
  test(
    'valid replies, remote errors, bounded events and timeout recovery',
    () async {
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = Completer<WebSocket>();
      final sub = server.listen(
        (r) async => accepted.complete(await WebSocketTransformer.upgrade(r)),
      );
      final socket = await WebSocket.connect('ws://127.0.0.1:${server.port}');
      final peer = await accepted.future;
      final protocol = Protocol(
        socket,
        commandTimeout: const Duration(milliseconds: 200),
      );
      final listener = peer.listen((data) {
        final r = jsonDecode(data as String) as Map;
        if (r['method'] != 'slow') {
          peer.add(
            jsonEncode({
              'id': r['id'],
              if (r['method'] == 'fail')
                'error': {'code': -1}
              else
                'result': {'answer': 42},
            }),
          );
        }
      });
      try {
        expect(await protocol.call('ok'), {'answer': 42});
        await expectLater(protocol.call('fail'), throwsStateError);
        await expectLater(
          protocol.call('slow'),
          throwsA(isA<TimeoutException>()),
        );
        expect(protocol.pendingCount, 0);
        peer.add('{"id":3,"result":{}}');
        peer.add('{"id":999,"result":{}}');
        for (var i = 0; i < Protocol.maxErrors + 10; i++) {
          peer.add(
            jsonEncode({
              'method': 'Log.entryAdded',
              'params': {
                'entry': {'level': 'error', 'text': 'fixture $i'},
              },
            }),
          );
        }
        expect(await protocol.call('barrier'), {'answer': 42});
        expect(protocol.errors.length, Protocol.maxErrors);
        expect(protocol.errors.first.toString(), contains('fixture 0'));
        expect(() => protocol.errors.clear(), throwsUnsupportedError);
        final pending = expectLater(protocol.call('slow'), throwsStateError);
        final one = protocol.close();
        final two = protocol.close();
        expect(identical(one, two), true);
        await one;
        await pending;
        expect(protocol.pendingCount, 0);
      } finally {
        await protocol.close();
        await listener.cancel();
        await peer.close();
        await sub.cancel();
        await server.close(force: true);
      }
    },
  );
}
