// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'duplicate keys or explicit errors invalidate health metadata privately',
    () async {
      for (final raw in [
        '{"status":"loading","status":"ready","model":"private-sentinel"}',
        '{"status":"ready","status":"ready"}',
        r'{"status":"loading","\u0073tatus":"ready"}',
        '{"status":"ready","model":"wrong","model":"private-sentinel"}',
        '{"status":"ready","model_path":"/wrong","model_path":"/private-sentinel"}',
        '{"status":"ready","phase":"thinking","phase":"idle"}',
        '{"status":"ready","metadata":{"id":"private-sentinel","id":"private-sentinel"}}',
        '{"status":"ready","model":"private-sentinel","code":"request_token_limit"}',
        for (final error in [
          {'message': 'private-sentinel'},
          false,
          0,
          '',
        ])
          jsonEncode({
            'error': error,
            'status': 'ready',
            'phase': 'idle',
            'model': 'private-sentinel',
            'model_path': '/private-sentinel',
            'backend': 'mlx',
            'device': 'metal',
          }),
      ]) {
        var requests = 0;
        final connection = RuntimeConnection(
          client: MockClient((_) async {
            requests++;
            return http.Response(raw, 200);
          }),
        );
        final health = await connection.check(const LocalModelConfig());
        expect(health.ready, isFalse, reason: raw);
        expect(health.idle, isFalse);
        expect(health.model, isNull);
        expect(health.modelPath, isNull);
        expect(health.loadedDevice, isNull);
        expect(health.detail, contains('invalid'));
        expect(health.detail, isNot(contains('sentinel')));
        expect(requests, 1);
        connection.close();
      }
    },
  );
  test(
    'unique escaped health keys and values retain valid readiness',
    () async {
      final connection = RuntimeConnection(
        client: MockClient(
          (_) async => http.Response(
            r'{"\u0073tatus":"ready","phase":"idle","model":"safe\u002dmodel","metadata":{"a":1},"other":{"a":2}}',
            200,
          ),
        ),
      );
      final health = await connection.check(const LocalModelConfig());
      expect(health.ready, isTrue);
      expect(health.idle, isTrue);
      expect(health.model, 'safe-model');
      connection.close();
    },
  );

  test(
    'health messages omit server text and retain startup identity',
    () async {
      for (final status in ['ready', 'loading', 'error', 'private-sentinel']) {
        final connection = RuntimeConnection(
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'status': status,
                'backend': 'private-sentinel',
                'phase': 'private-sentinel',
                'model': 'private-model-sentinel',
                'model_path': '/private/path-sentinel',
              }),
              200,
            ),
          ),
        );
        final health = await connection.check(const LocalModelConfig());
        expect(health.detail, isNot(contains('sentinel')));
        expect(health.ready, status == 'ready');
        expect(health.requestActive, isFalse);
        if (status == 'ready') {
          expect(health.model, 'private-model-sentinel');
          expect(health.modelPath, '/private/path-sentinel');
          expect(health.detail, contains('state is unavailable'));
        }
        connection.close();
      }
    },
  );
  test(
    'only known phases describe active work and loading stays truthful',
    () async {
      for (final phase in [null, 'idle', 'thinking', 'writing']) {
        final connection = RuntimeConnection(
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({'status': 'ready', 'phase': phase}),
              200,
            ),
          ),
        );
        final health = await connection.check(const LocalModelConfig());
        expect(health.ready, isTrue);
        expect(health.idle, phase == 'idle');
        expect(health.requestActive, phase == 'thinking' || phase == 'writing');
        expect(
          health.detail,
          contains(switch (phase) {
            'idle' => 'No model request active',
            'thinking' => 'request is processing',
            'writing' => 'response is streaming',
            _ => 'state is unavailable',
          }),
        );
        connection.close();
      }
      final connection = RuntimeConnection(
        client: MockClient(
          (_) async =>
              http.Response('{"status":"loading","phase":"thinking"}', 200),
        ),
      );
      final health = await connection.check(const LocalModelConfig());
      expect(health.ready, isFalse);
      expect(health.idle, isFalse);
      expect(health.requestActive, isFalse);
      expect(health.detail, contains('model loading'));
      expect(health.detail, isNot(contains('ready')));
      connection.close();
    },
  );
  test(
    'health keeps decoding declared and implicit response encodings',
    () async {
      const body = '{"status":"ready","model":"modèle"}';
      final connection = RuntimeConnection(
        client: MockClient((request) async {
          final utf8Body = request.url.port == 8765;
          return http.Response.bytes(
            utf8Body ? utf8.encode(body) : latin1.encode(body),
            200,
            headers: {
              'content-type': utf8Body
                  ? 'application/json'
                  : 'application/json; charset=iso-8859-1',
            },
          );
        }),
      );
      addTearDown(connection.close);
      for (final port in [8765, 8766]) {
        final health = await connection.check(
          LocalModelConfig(baseUrl: 'http://127.0.0.1:$port/v1'),
        );
        expect(health.model, 'modèle');
        expect(health.ready, isTrue);
      }
    },
  );

  test(
    'invalid health model IDs refuse evidence privately and allow retry',
    () async {
      for (final bad in [
        'private-sentinel\u0000',
        '\t',
        'private-sentinel\u007f',
        'private-sentinel\uD800',
        '\uDC00private-sentinel',
        'x' * 4097,
        ' ' * 4097,
      ]) {
        const valid = ' 模型-🚀 ';
        var requests = 0;
        final connection = RuntimeConnection(
          client: MockClient(
            (_) async => http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'status': 'ready',
                  'phase': 'idle',
                  'model': ++requests == 1 ? bad : valid,
                  'model_path': '/private-sentinel',
                  'backend': 'mlx',
                  'device': 'metal',
                }),
              ),
              200,
            ),
          ),
        );
        addTearDown(connection.close);

        final invalid = await connection.check(const LocalModelConfig());
        expect(invalid.ready, isFalse);
        expect(invalid.idle, isFalse);
        expect(invalid.model, isNull);
        expect(invalid.modelPath, isNull);
        expect(invalid.loadedDevice, isNull);
        expect(invalid.detail, contains('invalid'));
        expect(invalid.detail, isNot(contains('sentinel')));

        final retry = await connection.check(const LocalModelConfig());
        expect(retry.ready, isTrue);
        expect(retry.idle, isTrue);
        expect(retry.model, valid);
        expect(retry.loadedDevice, isNotNull);
        expect(requests, 2);
      }
    },
  );

  test(
    'health keeps legacy missing IDs and exact maximum-length IDs',
    () async {
      final boundary = 'x' * 4096;
      for (final record in <Map<String, Object?>>[
        {},
        {'model': null},
        {'model': ''},
        {'model': '  '},
        {'model': boundary},
      ]) {
        final connection = RuntimeConnection(
          client: MockClient(
            (_) async =>
                http.Response(jsonEncode({'status': 'ready', ...record}), 200),
          ),
        );
        addTearDown(connection.close);
        final health = await connection.check(const LocalModelConfig());
        expect(health.ready, isTrue);
        expect(health.model, record['model'] == boundary ? boundary : null);
      }
    },
  );

  test('headerless health preserves UTF-8 model and path identity', () async {
    const body =
        '{"status":"ready","phase":"idle","model":"modèle","model_path":"/模型"}';
    final connection = RuntimeConnection(
      client: MockClient(
        (_) async => http.Response.bytes(utf8.encode(body), 200),
      ),
    );
    addTearDown(connection.close);

    final health = await connection.check(const LocalModelConfig());
    expect(health.ready, isTrue);
    expect(health.idle, isTrue);
    expect(health.model, 'modèle');
    expect(health.modelPath, '/模型');
    expect(health.detail, isNot(contains('modèle')));
    expect(health.detail, isNot(contains('/模型')));
  });

  test(
    'headerless health rejects malformed UTF-8 privately and retries',
    () async {
      var first = true;
      final connection = RuntimeConnection(
        client: MockClient((_) async {
          if (first) {
            first = false;
            return http.Response.bytes([
              ...utf8.encode(
                '{"status":"ready","phase":"idle","model":"private-sentinel',
              ),
              0xff,
              ...utf8.encode('"}'),
            ], 200);
          }
          return http.Response.bytes(
            utf8.encode('{"status":"ready","model":"retry"}'),
            200,
          );
        }),
      );
      addTearDown(connection.close);

      final health = await connection.check(const LocalModelConfig());
      expect(health.ready, isFalse);
      expect(health.idle, isFalse);
      expect(health.model, isNull);
      expect(health.modelPath, isNull);
      expect(health.detail, contains('invalid'));
      expect(health.detail, isNot(contains('sentinel')));

      final retry = await connection.check(const LocalModelConfig());
      expect(retry.ready, isTrue);
      expect(retry.model, 'retry');
    },
  );

  test('health timeout cancels only its unfinished body', () async {
    final cancelled = Completer<void>();
    final body = StreamController<List<int>>(onCancel: cancelled.complete);
    addTearDown(body.close);
    var stall = true;
    final connection = RuntimeConnection(
      client: MockClient.streaming((request, _) async {
        if (stall) return http.StreamedResponse(body.stream, 200);
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"status":"ready","model":"retry"}')),
          200,
        );
      }),
    );
    addTearDown(connection.close);

    final health = await connection.check(const LocalModelConfig());
    expect(health.detail, contains('timed out'));
    await cancelled.future.timeout(const Duration(seconds: 1));

    stall = false;
    final retry = await connection.check(const LocalModelConfig());
    expect(retry.model, 'retry');
    expect(retry.ready, isTrue);
  });

  test('invalid records fail privately without claiming ready', () async {
    for (final body in [
      'private-sentinel',
      '"unterminated private-sentinel',
      '}',
      '{"status":',
      '[]',
      'null',
      '{}',
      '{"status":"ready","model":42}',
      '{"status":"ready","model_path":[]}',
      for (final status in ['ready', 'loading', 'error'])
        jsonEncode({
          'status': status,
          'model': 'private-sentinel\n',
          'model_path': '/private-sentinel',
          'phase': 'writing',
          'backend': 'mlx',
          'device': 'metal',
        }),
    ]) {
      final connection = RuntimeConnection(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      final health = await connection.check(const LocalModelConfig());
      expect(health.ready, isFalse);
      expect(health.requestActive, isFalse);
      expect(health.model, isNull);
      expect(health.modelPath, isNull);
      expect(health.loadedDevice, isNull);
      expect(health.detail, contains('invalid'));
      expect(health.detail, isNot(contains('sentinel')));
      connection.close();
    }
  });
  test(
    'timeout offline and HTTP failure give distinct private guidance',
    () async {
      final clients = [
        MockClient((_) async => throw TimeoutException('private-sentinel')),
        MockClient((_) async => throw http.ClientException('private-sentinel')),
        MockClient((_) async => http.Response('private-sentinel', 503)),
      ];
      final expected = [
        'timed out',
        'not reachable',
        'did not respond successfully',
      ];
      for (var i = 0; i < clients.length; i++) {
        final connection = RuntimeConnection(client: clients[i]);
        final health = await connection.check(const LocalModelConfig());
        expect(health.ready, isFalse);
        expect(health.detail, contains(expected[i]));
        expect(health.detail, isNot(contains('sentinel')));
        connection.close();
      }
    },
  );
}
