// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'ask_controller_test.dart' show AskRecords;
import 'initial_request_live_readiness.dart';
import 'live_model_config.dart' show liveModelId, selectLiveModel;

Map<String, Object?> _health() => {
  'status': 'ready',
  'phase': 'idle',
  'backend': 'mlx',
  'device': 'metal',
  'model': liveModelId,
  'streaming': true,
};
Map<String, Object?> _limits() => {
  'schema_version': 1,
  'max_input_tokens': 4096,
  'max_output_tokens': 4096,
  'checkpoint_context_tokens': null,
};
Map<String, Object?> _inventory({Object? id = liveModelId, Object? limits}) => {
  'data': [
    {'id': id, 'asg_request_limits': limits ?? _limits()},
  ],
};

class _Client extends http.BaseClient {
  _Client(this.respond);
  final Future<http.StreamedResponse> Function(http.BaseRequest) respond;
  final requests = <http.BaseRequest>[];
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return respond(request);
  }

  @override
  void close() => closed = true;
}

http.StreamedResponse _reply(Object? value, {int status = 200}) =>
    http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(value))), status);

http.Client readyLiveMetadataClient() => _Client(
  (r) async => _reply(r.url.path == '/health' ? _health() : _inventory()),
);

void main() {
  test(
    'live selection verifies both routes before saving and retries safely',
    () async {
      final records = AskRecords()
        ..values[ModelSettingsStore.activeKey] = 'previous';
      final failed = _Client(
        (r) async => _reply(
          r.url.path == '/health'
              ? _health()
              : (_inventory()..['status'] = 'failed'),
        ),
      );
      await expectLater(
        http.runWithClient(() => selectLiveModel(records), () => failed),
        throwsStateError,
      );
      expect(failed.closed, isTrue);
      expect(failed.requests.map((r) => r.url.path), ['/health', '/v1/models']);
      expect(records.writes, 0);
      expect(records.values[ModelSettingsStore.activeKey], 'previous');

      await http.runWithClient(
        () => selectLiveModel(records),
        readyLiveMetadataClient,
      );
      expect(records.writes, 1);
      expect(ModelSettingsStore(records).load().model, liveModelId);
    },
  );

  test('malformed raw source metadata has fixed private diagnostics', () async {
    for (final bytes in [
      utf8.encode('"unterminated private-sentinel'),
      utf8.encode('}'),
      utf8.encode('{"status":'),
      [0xff],
    ]) {
      final client = _Client(
        (_) async => http.StreamedResponse(Stream.value(bytes), 200),
      );
      await expectLater(
        checkSourceRequestLiveReadiness(createClient: () => client),
        throwsA(
          isA<FormatException>()
              .having(
                (error) => error.message,
                'fixed message',
                'Invalid source readiness metadata.',
              )
              .having((error) => error.source, 'no raw metadata', isNull),
        ),
      );
      expect(client.closed, isTrue);
      expect(client.requests, hasLength(1));
    }
  });

  test(
    'duplicate raw source metadata is refused before readiness approval',
    () async {
      final health = jsonEncode(_health());
      final inventory = jsonEncode(_inventory());
      final cases = <(String, String)>[
        (
          '/health',
          health.replaceFirst(
            '"status":"ready"',
            '"status":"loading","status":"ready"',
          ),
        ),
        (
          '/health',
          health.replaceFirst(
            '"status":"ready"',
            '"status":"ready","status":"ready"',
          ),
        ),
        (
          '/health',
          health.replaceFirst(
            '"status":"ready"',
            r'"status":"loading","\u0073tatus":"ready"',
          ),
        ),
        (
          '/health',
          health.replaceFirst(
            '"streaming":true',
            '"streaming":false,"streaming":true',
          ),
        ),
        ('/v1/models', inventory.replaceFirst('"id":', '"id":"foreign","id":')),
        (
          '/v1/models',
          inventory.replaceFirst('"id":', '"id":"$liveModelId","id":'),
        ),
        (
          '/v1/models',
          inventory.replaceFirst('"id":', r'"\u0069d":"foreign","id":'),
        ),
        (
          '/v1/models',
          inventory.replaceFirst(
            '"max_input_tokens":4096',
            '"max_input_tokens":1,"max_input_tokens":4096',
          ),
        ),
        (
          '/v1/models',
          inventory.replaceFirst(
            '"max_output_tokens":4096',
            '"max_output_tokens":4096,"max_output_tokens":4096',
          ),
        ),
        (
          '/v1/models',
          inventory.replaceFirst(
            '"schema_version":1',
            r'"schema_version":0,"\u0073chema_version":1',
          ),
        ),
      ];
      for (final (path, raw) in cases) {
        final client = _Client(
          (request) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                request.url.path == path
                    ? raw
                    : request.url.path == '/health'
                    ? health
                    : inventory,
              ),
            ),
            200,
          ),
        );
        await expectLater(
          checkSourceRequestLiveReadiness(createClient: () => client),
          throwsFormatException,
          reason: raw,
        );
        expect(client.closed, isTrue);
        expect(
          client.requests.map((r) => r.url.path),
          path == '/health' ? ['/health'] : ['/health', '/v1/models'],
        );
        expect(
          client.requests.every((r) => r.method == 'GET' && !r.followRedirects),
          isTrue,
        );
      }
    },
  );
  test(
    'unique escaped source metadata passes shared and compatibility guards',
    () async {
      for (final compatibility in [false, true]) {
        final health = jsonEncode(_health())
            .replaceFirst('"status"', r'"\u0073tatus"');
        final inventory = jsonEncode(_inventory())
            .replaceFirst('"id"', r'"\u0069d"')
            .replaceFirst('"max_input_tokens"', r'"max_\u0069nput_tokens"');
        final client = _Client(
          (request) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(request.url.path == '/health' ? health : inventory),
            ),
            200,
          ),
        );
        if (compatibility) {
          await checkInitialRequestLiveReadiness(createClient: () => client);
        } else {
          await checkSourceRequestLiveReadiness(createClient: () => client);
        }
        expect(client.closed, isTrue);
        expect(client.requests, hasLength(2));
      }
    },
  );

  test(
    'accepts exact idle bridge assertions with the source request budget',
    () {
      requireInitialRequestLiveReadiness(_health(), _inventory());
    },
  );

  for (final (path, field, value) in [
    ('/health', 'error', false),
    ('/health', 'code', 'request_token_limit'),
    ('/v1/models', 'error', 'private-sentinel'),
    ('/v1/models', 'code', 'request_token_limit'),
    ('/v1/models', 'status', 'failed'),
    ('/v1/models', 'status', null),
  ]) {
    test(
      'refuses $path $field=$value despite matching identity and limits',
      () async {
        final health = _health(), inventory = _inventory();
        (path == '/health' ? health : inventory)[field] = value;
        final client = _Client(
          (r) async => _reply(r.url.path == '/health' ? health : inventory),
        );
        await expectLater(
          checkInitialRequestLiveReadiness(createClient: () => client),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'private diagnostic',
              isNot(contains('private-sentinel')),
            ),
          ),
        );
        expect(client.closed, isTrue);
        expect(
          client.requests.every((r) => r.method == 'GET' && !r.followRedirects),
          isTrue,
        );
      },
    );
  }

  test(
    'failed selected record blocks live model selection until retry',
    () async {
      final records = AskRecords()
        ..values[ModelSettingsStore.activeKey] = 'previous';
      Future<void> select(Map<String, Object?> fields) => selectLiveModel(
        records,
        createMetadataClient: () => _Client(
          (request) async => _reply(
            request.url.path == '/health'
                ? _health()
                : {
                    'data': [
                      {
                        'id': liveModelId,
                        'asg_request_limits': _limits(),
                        ...fields,
                      },
                    ],
                  },
          ),
        ),
      );
      for (final failure in <Map<String, Object?>>[
        {'error': false},
        {'error': 'private-sentinel'},
        {'code': 'request_token_limit'},
        {'status': 'failed'},
        {'status': 'loaded'},
        {'status': null},
      ]) {
        await expectLater(
          select(failure),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'private diagnostic',
              isNot(contains('private-sentinel')),
            ),
          ),
        );
        expect(records.writes, 0);
        expect(records.values[ModelSettingsStore.activeKey], 'previous');
      }
      await select({'error': null, 'status': 'ready'});
      expect(records.writes, 1);
      expect(ModelSettingsStore(records).load().model, liveModelId);
    },
  );

  test(
    'null errors preserve valid metadata with or without inventory status',
    () {
      final health = _health()..['error'] = null;
      final inventory = _inventory()..['error'] = null;
      requireSourceRequestLiveReadiness(health, inventory);
      requireInitialRequestLiveReadiness(
        health,
        inventory..['status'] = 'ready',
      );
    },
  );

  for (final changed in <String, Object?>{
    'status': 'loading',
    'phase': 'thinking',
    'backend': 'torch',
    'device': 'cpu',
    'model': 'different-model',
    'streaming': false,
  }.entries) {
    test('refuses ${changed.key} mismatch despite a matching inventory', () {
      final health = _health()..[changed.key] = changed.value;
      expect(
        () => requireInitialRequestLiveReadiness(health, _inventory()),
        throwsStateError,
      );
      health.remove(changed.key);
      expect(
        () => requireInitialRequestLiveReadiness(health, _inventory()),
        throwsStateError,
      );
    });
  }

  test('missing or malformed endpoint replies cannot authorize generation', () {
    for (final invalid in <Object?>[
      null,
      'ready',
      [],
      {'data': []},
    ]) {
      expect(
        () => requireInitialRequestLiveReadiness(invalid, _inventory()),
        throwsStateError,
      );
      expect(
        () => requireInitialRequestLiveReadiness(_health(), invalid),
        throwsStateError,
      );
    }
    expect(
      () => requireInitialRequestLiveReadiness(
        _health(),
        _inventory(id: 'different-model'),
      ),
      throwsStateError,
    );
    final ambiguous = _inventory();
    (ambiguous['data']! as List).add({'id': liveModelId});
    expect(
      () => requireInitialRequestLiveReadiness(_health(), ambiguous),
      throwsStateError,
    );
  });

  test('absent, insufficient or loosely typed limits refuse the live gate', () {
    for (final key in [
      'schema_version',
      'max_input_tokens',
      'max_output_tokens',
    ]) {
      for (final value in <Object?>[null, '4096', 4096.0, 2048, false]) {
        final limits = _limits()..[key] = value;
        expect(
          () => requireInitialRequestLiveReadiness(
            _health(),
            _inventory(limits: limits),
          ),
          throwsStateError,
          reason: '$key must be the exact typed bridge policy',
        );
      }
    }
  });
  test(
    'fixed-route reads are GET only, refuse redirects and close their client',
    () async {
      final client = _Client(
        (r) async => _reply(r.url.path == '/health' ? _health() : _inventory()),
      );
      await checkInitialRequestLiveReadiness(createClient: () => client);
      expect(client.requests.map((r) => r.url.toString()), [
        'http://127.0.0.1:8765/health',
        'http://127.0.0.1:8765/v1/models',
      ]);
      expect(
        client.requests.every((r) => r.method == 'GET' && !r.followRedirects),
        isTrue,
      );
      expect(client.closed, isTrue);
    },
  );

  for (final status in [302, 503]) {
    test('HTTP $status fails without retry or another request', () async {
      final client = _Client((_) async => _reply({}, status: status));
      await expectLater(
        checkInitialRequestLiveReadiness(createClient: () => client),
        throwsStateError,
      );
      expect(client.requests, hasLength(1));
      expect(client.closed, isTrue);
    });
  }
  test(
    'matching health cannot hide a different advertised model over HTTP',
    () async {
      final client = _Client(
        (r) async => _reply(
          r.url.path == '/health'
              ? _health()
              : _inventory(id: 'different-model'),
        ),
      );
      await expectLater(
        checkInitialRequestLiveReadiness(createClient: () => client),
        throwsStateError,
      );
      expect(client.requests.map((r) => r.url.path), ['/health', '/v1/models']);
      expect(client.requests.every((r) => r.method == 'GET'), isTrue);
      expect(client.closed, isTrue);
    },
  );

  test(
    'invalid JSON and oversized streams fail closed and close the client',
    () async {
      for (final bytes in [utf8.encode('not json'), List.filled(16385, 32)]) {
        final client = _Client(
          (_) async => http.StreamedResponse(Stream.value(bytes), 200),
        );
        await expectLater(
          checkInitialRequestLiveReadiness(createClient: () => client),
          throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
        );
        expect(client.requests, hasLength(1));
        expect(client.closed, isTrue);
      }
    },
  );
  test(
    'unavailable transport and stalled headers are bounded with no retries',
    () async {
      final stalled = Completer<http.StreamedResponse>();
      for (final pending in [
        Future<http.StreamedResponse>.error(
          http.ClientException('supplied unavailable'),
        ),
        stalled.future,
      ]) {
        final client = _Client((_) => pending);
        await expectLater(
          checkInitialRequestLiveReadiness(
            createClient: () => client,
            timeout: const Duration(milliseconds: 20),
          ),
          throwsA(anyOf(isA<http.ClientException>(), isA<TimeoutException>())),
        );
        expect(client.requests, hasLength(1));
        expect(client.closed, isTrue);
      }
      stalled.complete(_reply(_health()));
    },
  );
  test('a stalled response body is bounded and its client is closed', () async {
    final body = StreamController<List<int>>();
    final client = _Client(
      (_) async => http.StreamedResponse(body.stream, 200),
    );
    await expectLater(
      checkInitialRequestLiveReadiness(
        createClient: () => client,
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(client.closed, isTrue);
    expect(client.requests, hasLength(1));
    await body.close();
  });
}
