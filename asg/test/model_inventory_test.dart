// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/advertised_request_limits.dart';
import 'package:asg/services/model_inventory.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:asg/views/model_settings.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'model_connection_presets_test.dart' show PresetRecords;

Map<String, Object?> limits([Object? context = 8192]) => {
  'schema_version': 1,
  'max_input_tokens': 4096,
  'max_output_tokens': 4096,
  'checkpoint_context_tokens': context,
};

class FaultSubscription implements StreamSubscription<List<int>> {
  FaultSubscription(this.real, this.synchronous, this.observed);
  final StreamSubscription<List<int>> real;
  final bool synchronous;
  final void Function() observed;
  @override
  Future<void> cancel() {
    observed();
    unawaited(real.cancel());
    if (synchronous) throw StateError('PRIVATE_CANCEL');
    return Future.error(StateError('PRIVATE_CANCEL'));
  }

  @override
  dynamic noSuchMethod(Invocation call) => super.noSuchMethod(call);
}

class OwnedBody extends Stream<List<int>> {
  OwnedBody(this.fault);
  final bool? fault;
  final controller = StreamController<List<int>>();
  int cancellations = 0;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final subscription = controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    if (fault != null) {
      return FaultSubscription(subscription, fault!, () => cancellations++);
    }
    return CountSubscription(subscription, () => cancellations++);
  }
}

class CountSubscription implements StreamSubscription<List<int>> {
  CountSubscription(this.real, this.observed);
  final StreamSubscription<List<int>> real;
  final void Function() observed;
  @override
  Future<void> cancel() {
    observed();
    return real.cancel();
  }

  @override
  dynamic noSuchMethod(Invocation call) => super.noSuchMethod(call);
}

class InventoryClient extends http.BaseClient {
  InventoryClient(this.body, this.kind);
  final OwnedBody body;
  final String kind;
  http.BaseRequest? request;
  bool aborted = false, closed = false;
  int sends = 0;
  final headers = Completer<http.StreamedResponse>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest value) async {
    sends++;
    if (sends > 1) {
      return http.StreamedResponse(
        Stream.value(utf8.encode('{"data":[{"id":"Qwen3.8-27B-4bit"}]}')),
        200,
      );
    }
    request = value;
    if (value is http.AbortableRequest) {
      unawaited(value.abortTrigger!.then((_) => aborted = true));
    }
    if (kind == 'grown') {
      scheduleMicrotask(() => body.controller.add(List.filled(65537, 120)));
    }
    if (kind == 'late') {
      return headers.future; // Deliberately ignores transport abort.
    }
    return http.StreamedResponse(
      body,
      kind == 'refused' ? 503 : 200,
      contentLength: kind == 'oversized' ? 65537 : null,
    );
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  for (final fault in [false, true]) {
    for (final kind in ['refused', 'oversized', 'grown']) {
      test('inventory $kind cleanup private sync=$fault', () async {
        final uncaught = <Object>[], failures = <Object>[];
        final settled = Completer<void>();
        Future<void> scenario() async {
          final body = OwnedBody(fault);
          final owned = InventoryClient(body, kind);
          try {
            final result = await ModelInventory.check(
              const LocalModelConfig(),
              client: owned,
            );
            expect(
              result,
              contains(kind == 'refused' ? 'unavailable' : 'invalid'),
            );
            expect(result, isNot(contains('PRIVATE')));
            await Future<void>.delayed(Duration.zero);
            expect(
              {
                'abortable': owned.request is http.AbortableRequest,
                'aborted': owned.aborted,
                'cancels': body.cancellations,
                'closed': owned.closed,
              },
              {
                'abortable': true,
                'aborted': true,
                'cancels': 1,
                'closed': false,
              },
            );
            expect(
              await ModelInventory.check(
                const LocalModelConfig(),
                client: owned,
              ),
              contains('advertises the exact'),
            );
          } finally {
            unawaited(body.controller.close());
          }
        }

        runZonedGuarded(() {
          scenario().then(
            (_) => settled.complete(),
            onError: (Object e) {
              failures.add(e);
              settled.complete();
            },
          );
        }, (error, stack) => uncaught.add(error));
        await settled.future.timeout(const Duration(seconds: 5));
        expect(failures, isEmpty);
        expect(uncaught, isEmpty);
      });
    }
  }
  for (final kind in ['held', 'late']) {
    test('inventory $kind deadline cancels ignored-abort response', () async {
      final body = OwnedBody(null);
      final owned = InventoryClient(body, kind);
      try {
        final result = await ModelInventory.check(
          const LocalModelConfig(),
          client: owned,
        );
        expect(result, contains('timed out'));
        await Future<void>.delayed(Duration.zero);
        if (kind == 'late') {
          owned.headers.complete(http.StreamedResponse(body, 200));
          await Future<void>.delayed(Duration.zero);
        }
        expect(
          {
            'abortable': owned.request is http.AbortableRequest,
            'aborted': owned.aborted,
            'cancels': body.cancellations,
            'closed': owned.closed,
          },
          {'abortable': true, 'aborted': true, 'cancels': 1, 'closed': false},
        );
        expect(
          await ModelInventory.check(const LocalModelConfig(), client: owned),
          contains('advertises the exact'),
        );
      } finally {
        unawaited(body.controller.close());
      }
    });
  }

  test(
    'ambiguous inventory JSON refuses membership and advertised limits',
    () async {
      for (final raw in [
        '{"data":[],"data":[{"id":"Qwen3.8-27B-4bit"}]}',
        '{"data":[{"id":"wrong","id":"Qwen3.8-27B-4bit"}]}',
        r'{"data":[{"id":"wrong","i\u0064":"Qwen3.8-27B-4bit"}]}',
        '{"data":[{"id":"Qwen3.8-27B-4bit","asg_request_limits":{"schema_version":1,"max_input_tokens":1,"max_input_tokens":4096,"max_output_tokens":4096,"checkpoint_context_tokens":8192}}]}',
      ]) {
        final client = MockClient((_) async => http.Response(raw, 200));
        try {
          final result = await ModelInventory.check(
            const LocalModelConfig(),
            client: client,
          );
          expect(result, contains('invalid'));
          expect(result, isNot(contains('advertises the exact')));
        } finally {
          client.close();
        }
      }
    },
  );

  test(
    'errors and invalid statuses suppress model identity and limits',
    () async {
      const config = LocalModelConfig(model: 'chosen');
      var metadata = <String, Object?>{};
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            ...metadata,
            'data': [
              {'id': config.model, 'asg_request_limits': limits()},
            ],
          }),
          200,
        ),
      );
      addTearDown(client.close);
      for (final failure in <Map<String, Object?>>[
        {
          'error': {'message': 'private-sentinel'},
        },
        {'error': false},
        {'error': 0},
        {'error': ''},
        {'error': null, 'code': 'request_token_limit'},
        {'status': 'failed'},
        {'status': 'loading'},
        {'status': 'ready '},
        {'status': null},
        {'status': false},
        {
          'status': {'message': 'private-sentinel'},
        },
      ]) {
        metadata = failure;
        final result = await ModelInventory.check(config, client: client);
        expect(result, contains('invalid'));
        expect(result, isNot(contains('advertises the exact')));
        expect(result, isNot(contains('8192')));
        expect(result, isNot(contains('private-sentinel')));
      }
      for (final success in <Map<String, Object?>>[
        {'error': null},
        {'error': null, 'status': 'ready'},
      ]) {
        metadata = success;
        final retry = await ModelInventory.check(config, client: client);
        expect(retry, contains('advertises the exact'));
        expect(retry, contains('total context: 8192'));
      }
    },
  );

  test('failed selected record cannot advertise identity or limits', () async {
    const config = LocalModelConfig(model: 'chosen');
    var selected = <String, Object?>{};
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'status': 'ready',
          'data': [
            {'id': 'other', 'status': 'failed', 'error': 'private-sentinel'},
            {'id': config.model, ...selected},
          ],
        }),
        200,
      ),
    );
    addTearDown(client.close);
    for (final failure in <Map<String, Object?>>[
      {'error': false},
      {'error': 'private-sentinel'},
      {'code': 'request_token_limit'},
      {'status': 'failed'},
      {'status': 'ERROR'},
      {'status': 'unavailable'},
    ]) {
      selected = {...failure, 'asg_request_limits': limits()};
      final result = await ModelInventory.check(config, client: client);
      expect(result, contains('invalid'));
      expect(result, isNot(contains('advertises the exact')));
      expect(result, isNot(contains('8192')));
      expect(result, isNot(contains('private-sentinel')));
    }
    selected = {'error': 'private-sentinel'};
    expect(
      await ModelInventory.check(config, client: client),
      contains('invalid'),
    );
    selected = {
      'status': 'loaded',
      'error': null,
      'asg_request_limits': limits(),
    };
    final retry = await ModelInventory.check(config, client: client);
    expect(retry, contains('advertises the exact'));
    expect(retry, contains('total context: 8192'));
    expect(retry, isNot(contains('private-sentinel')));
  });

  test(
    'exact selected inventory limits are assertions and never applied',
    () async {
      for (final context in [null, 8192]) {
        final config = const LocalModelConfig(
          model: 'chosen',
          chatOutputTokens: 512,
        );
        final client = MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': [
                {'id': 'other', 'asg_request_limits': 'private sentinel'},
                {'id': 'chosen', 'asg_request_limits': limits(context)},
              ],
            }),
            200,
          ),
        );
        addTearDown(client.close);
        final result = await ModelInventory.check(config, client: client);
        expect(result, contains('4096 input tokens, 4096 output tokens'));
        expect(
          result,
          contains(
            context == null
                ? 'total context is unknown'
                : 'total context: 8192',
          ),
        );
        expect(result, contains('do not verify usable capacity'));
        expect(result, contains('Requests and settings are unchanged'));
        expect(result, isNot(contains('sentinel')));
        expect(config.chatOutputTokens, 512);
        expect(result, contains('Draft chat output budget: 512 tokens'));
        expect(result, contains('does not exceed the server-declared output'));
        expect(result, contains('Prompt tokens have not been counted'));
      }
    },
  );
  test('only the managed endpoint requests checkpoint chat for Qwen', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'data': [
            {'id': 'Qwen3.8-27B-4bit', 'asg_request_limits': limits(null)},
          ],
        }),
        200,
      ),
    );
    addTearDown(client.close);
    final managed = await ModelInventory.check(
      const LocalModelConfig(),
      client: client,
    );
    expect(managed, contains('Checkpoint total context is unknown'));
    expect(managed, contains('Ask and project chat request the remaining'));
    expect(managed, contains('support and usable capacity remain unverified'));
    expect(managed, isNot(contains('Draft chat output budget')));
    final other = await ModelInventory.check(
      const LocalModelConfig(baseUrl: 'http://127.0.0.1:8766/v1'),
      client: client,
    );
    expect(other, contains('Draft chat output budget: 1536 tokens'));
    expect(other, isNot(contains('remaining checkpoint context')));
  });

  test('draft budget comparisons never certify prompt fit', () {
    for (final ceiling in [511, 512, 513]) {
      for (final context in [null, 511, 512, 513]) {
        final declared = AdvertisedRequestLimits.fromJson({
          ...limits(context),
          'max_output_tokens': ceiling,
        });
        final result = declared.describeDraftOutput(512);
        expect(
          result,
          contains(
            ceiling < 512
                ? 'tokens; exceeds the server-declared output'
                : 'tokens; does not exceed the server-declared output',
          ),
        );
        expect(
          result,
          contains(
            context == null
                ? 'Total context is unknown'
                : context < 512
                ? 'alone exceeds'
                : context == 512
                ? 'leaving no room for a prompt'
                : 'alone is below',
          ),
        );
        expect(
          result,
          contains(
            'prompt-plus-output fit and usable model capacity remain unverified',
          ),
        );
        expect(
          result,
          contains('does not change budgets or authorize a request'),
        );
      }
    }
  });
  test('inventory ID rejects malformed drafts before HTTP', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response('{"data":[]}', 200);
    });
    addTearDown(client.close);
    for (final model in [' padded', 'padded ', 'x\uD800', '\uDC00x']) {
      final result = await ModelInventory.check(
        LocalModelConfig(model: model),
        client: client,
      );
      expect(result, contains('invalid'));
    }
    expect(calls, 0);
  });

  test(
    'inventory ID accepts paired Unicode but rejects lone surrogates',
    () async {
      const draft = LocalModelConfig(model: 'model-🚀');
      for (final other in ['valid', 'bad\uD800', '\uDC00bad']) {
        final client = MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'data': [
                  {'id': draft.model},
                  {'id': other},
                ],
              }),
            ),
            200,
          ),
        );
        addTearDown(client.close);
        final result = await ModelInventory.check(draft, client: client);
        expect(
          result,
          contains(other == 'valid' ? 'advertises the exact' : 'invalid'),
        );
      }
    },
  );

  test('invalid draft budget refuses before inventory HTTP', () async {
    final client = MockClient((_) async => fail('must not send'));
    addTearDown(client.close);
    for (final tokens in [-1, 0, 513, 4096]) {
      final result = await ModelInventory.check(
        LocalModelConfig(chatOutputTokens: tokens),
        client: client,
      );
      expect(result, contains('invalid or exceed limits'));
    }
  });
  test('missing selected limits cannot compare draft budget', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'data': [
            {
              'id': 'other',
              'asg_request_limits': {...limits(), 'max_output_tokens': 1},
            },
            {'id': 'chosen'},
          ],
        }),
        200,
      ),
    );
    addTearDown(client.close);
    final result = await ModelInventory.check(
      const LocalModelConfig(model: 'chosen'),
      client: client,
    );
    expect(result, contains('unverified'));
    expect(result, isNot(contains('Draft chat output budget')));
    expect(result, isNot(contains('ceiling of 1')));
  });
  test(
    'malformed selected limits fail privately and valid retry recovers',
    () async {
      final invalid = <Object?>[
        null,
        [],
        'sentinel',
        {},
        {...limits(), 'schema_version': 2},
        {...limits(), 'private': 'sentinel'},
        {...limits()}..remove('checkpoint_context_tokens'),
        for (final field in [
          'max_input_tokens',
          'max_output_tokens',
          'checkpoint_context_tokens',
        ])
          for (final value in [true, '8192', 0, -1, 1.5, 9007199254740992])
            {...limits(), field: value},
        {...limits(), 'max_input_tokens': null},
        {...limits(), 'max_output_tokens': null},
      ];
      for (final metadata in invalid) {
        var retry = false;
        final client = MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': [
                {
                  'id': 'chosen',
                  'asg_request_limits': retry ? limits() : metadata,
                },
              ],
            }),
            200,
          ),
        );
        addTearDown(client.close);
        final result = await ModelInventory.check(
          const LocalModelConfig(model: 'chosen'),
          client: client,
        );
        expect(result, contains('invalid or exceed'), reason: '$metadata');
        expect(result, isNot(contains('sentinel')));
        retry = true;
        expect(
          await ModelInventory.check(
            const LocalModelConfig(model: 'chosen'),
            client: client,
          ),
          contains('total context: 8192'),
        );
      }
    },
  );

  test('selected limits require integer wire tokens on every platform', () async {
    // Encoding 1.0 in JavaScript would send the valid integer 1 instead.
    const config = LocalModelConfig(
      baseUrl: 'http://127.0.0.1:8765/custom/v1',
      model: 'chosen-1.0',
    );
    const valid =
        r'{"schema_version":1,"max_input_tokens":4096,'
        r'"max_output_tokens":512,"checkpoint_context_tokens":1024}';
    var selected = valid;
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(
        r'{"data":[{"id":"other","asg_request_limits":{"schema_version":1.0}},'
        r'{"id":"chosen-1.0","note":"\"1.0\" 1e2","score":0.75,'
        r'"asg_request_\u006cimits":'
        '$selected}]}',
        200,
      );
    });
    addTearDown(client.close);
    var verified = 0;
    Future<String> check() => ModelInventory.check(
      config,
      client: client,
      onVerified: () => verified++,
    );
    final invalid = [
      valid.replaceFirst(':1,', ':1.0,'),
      valid.replaceFirst(':1,', ':1e0,'),
      valid.replaceFirst('4096', '4096.0'),
      valid.replaceFirst('512', '5.12E+2'),
      valid.replaceFirst('1024', '1024.00000000000001'),
    ];
    for (final raw in invalid) {
      selected = raw;
      expect(await check(), contains('invalid or exceed'), reason: raw);
      expect(verified, 0);
    }
    selected = valid;
    final retry = await check();
    expect(retry, contains('total context: 1024'));
    expect(retry, contains('output ceiling of 512'));
    expect(verified, 1);
    expect(requests, hasLength(invalid.length + 1));
    for (final request in requests) {
      expect(request.method, 'GET');
      expect(request.url.path, '/custom/v1/models');
      expect(request.bodyBytes, isEmpty);
    }
  });

  test('membership exact and arbitrary metadata private', () async {
    for (final id in ['chosen', 'Chosen', 'other']) {
      final client = MockClient((request) async {
        expect(request.followRedirects, isFalse);
        return http.Response(
          jsonEncode({
            'data': [
              {'id': id, 'private': 'sentinel'},
            ],
          }),
          200,
        );
      });
      addTearDown(client.close);
      final result = await ModelInventory.check(
        const LocalModelConfig(model: 'chosen'),
        client: client,
      );
      expect(result.contains('does not advertise'), id != 'chosen');
      expect(result, isNot(contains('sentinel')));
    }
  });
  test('invalid duplicate oversized metadata fails privately', () async {
    for (final body in [
      'sentinel',
      '[]',
      '{}',
      '{"data":{}}',
      '{"data":[{"id":null}]}',
      '{"data":[{"id":""}]}',
      '{"data":[{"id":" a"}]}',
      '{"data":[{"id":"a\\n"}]}',
      '{"data":[{"id":"a"},{"id":"a"}]}',
      jsonEncode({
        'data': List.generate(1001, (i) => {'id': '$i'}),
      }),
      jsonEncode({
        'data': [
          {'id': 'a' * 257},
        ],
      }),
      ' ' * 65537,
    ]) {
      final client = MockClient((_) async => http.Response(body, 200));
      addTearDown(client.close);
      final result = await ModelInventory.check(
        const LocalModelConfig(),
        client: client,
      );
      expect(result, contains('invalid or exceed'));
      expect(result, isNot(contains('sentinel')));
    }
  });
  test('HTTP failure redirect timeout and offline remain private', () async {
    for (final status in [302, 404, 503]) {
      final client = MockClient((_) async => http.Response('sentinel', status));
      addTearDown(client.close);
      expect(
        await ModelInventory.check(const LocalModelConfig(), client: client),
        contains('unavailable'),
      );
    }
    for (final error in [
      TimeoutException('sentinel'),
      http.ClientException('sentinel'),
    ]) {
      final client = MockClient((_) async => throw error);
      addTearDown(client.close);
      final result = await ModelInventory.check(
        const LocalModelConfig(),
        client: client,
      );
      expect(
        result,
        contains(error is TimeoutException ? 'timed out' : 'not reachable'),
      );
      expect(result, isNot(contains('sentinel')));
    }
  });
  test('remote credentialed and query destinations never send', () async {
    final client = MockClient((_) async => fail('must not send'));
    addTearDown(client.close);
    for (final url in [
      'https://example.com/v1',
      'http://u:p@localhost/v1',
      'http://localhost/v1?secret=x',
    ]) {
      expect(
        await ModelInventory.check(
          LocalModelConfig(baseUrl: url),
          client: client,
        ),
        contains('invalid'),
      );
    }
  });
  test('draft only; busy guard and stale observation clearing', () async {
    final records = PresetRecords();
    final pending = Completer<String>();
    var calls = 0;
    final c = ModelSettingsController(
      ModelSettingsStore(records),
      inspectInventory: (config) {
        expect(config.model, 'draft');
        calls++;
        return pending.future;
      },
    );
    final active = c.inspectInventory(const LocalModelConfig(model: 'draft'));
    await c.inspectInventory(const LocalModelConfig());
    await c.save(const LocalModelConfig(model: 'changed'));
    expect(calls, 1);
    expect(c.busy, isTrue);
    pending.complete('observed');
    await active;
    expect(c.inventoryStatus, 'observed');
    expect(records.values, isEmpty);
    c.clearInventory();
    expect(c.inventoryStatus, isNull);
    c.dispose();
    await c.inspectInventory(const LocalModelConfig());
    expect(calls, 1);
  });
  testWidgets(
    'narrow inventory follows chat policy and clears on draft edits',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = PresetRecords();
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': [
              for (final id in ['Qwen3.8-27B-4bit', 'other'])
                {
                  'id': id,
                  'asg_request_limits': {
                    ...limits(1024),
                    'max_output_tokens': 512,
                  },
                },
            ],
          }),
          200,
        ),
      );
      addTearDown(client.close);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: ModelSettings(
                store: ModelSettingsStore(records),
                inspectInventory: (config) =>
                    ModelInventory.check(config, client: client),
              ),
            ),
          ),
        ),
      );
      final inspect = find.text('Inspect draft model ID');
      Future<void> inspectDraft() async {
        await tester.ensureVisible(inspect);
        await tester.pumpAndSettle();
        await tester.tap(inspect);
        await tester.pumpAndSettle();
      }

      await inspectDraft();
      final observed = find.textContaining('Server advertises the exact draft');
      expect(observed, findsOneWidget);
      expect(
        find.textContaining(
          'fixed-budget API requests the server declares limits of 4096 input tokens and 512 output tokens',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Checkpoint-declared total context is 1024 tokens'),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(observed).data,
        contains(
          'Ask and project chat request the remaining checkpoint context',
        ),
      );
      expect(find.textContaining('Draft chat output budget'), findsNothing);
      expect(find.textContaining('output reservation'), findsNothing);
      expect(tester.takeException(), isNull);

      final field = find.widgetWithText(TextField, 'Exact server model ID');
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'other');
      await tester.pumpAndSettle();
      expect(observed, findsNothing);
      await inspectDraft();
      expect(
        find.textContaining(
          'exceeds the server-declared output ceiling of 512',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      final budget = find.byType(DropdownButtonFormField<int>);
      await tester.ensureVisible(budget);
      await tester.pumpAndSettle();
      await tester.tap(budget);
      await tester.pumpAndSettle();
      await tester.tap(find.text('512').last);
      await tester.pumpAndSettle();
      expect(observed, findsNothing);
      await inspectDraft();
      expect(
        find.textContaining('Draft chat output budget: 512 tokens'),
        findsOneWidget,
      );
      expect(
        find.textContaining('does not exceed the server-declared output'),
        findsOneWidget,
      );
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'Qwen3.8-27B-4bit');
      await tester.pumpAndSettle();
      expect(observed, findsNothing);
      expect(records.values, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  for (final phase in ['before dispatch', 'success', 'failure']) {
    test('cleared inventory stays clear on $phase and permits retry', () async {
      final records = PresetRecords();
      final pending = Completer<String>();
      var calls = 0;
      final c = ModelSettingsController(
        ModelSettingsStore(records),
        inspectInventory: (_) {
          calls++;
          return calls > 1 ? Future.value('fresh') : pending.future;
        },
      );
      addTearDown(c.dispose);
      const draft = LocalModelConfig();
      if (phase == 'before dispatch') {
        pending.complete('fresh');
        c.addListener(c.clearInventory);
        await c.inspectInventory(draft);
        c.removeListener(c.clearInventory);
        expect(calls, 0);
      } else {
        final active = c.inspectInventory(draft);
        c.clearInventory();
        expect(c.busy, isTrue);
        if (phase == 'failure') {
          pending.completeError(StateError('private'));
        } else {
          pending.complete('old');
        }
        await active;
      }
      expect(c.inventoryStatus, isNull);
      expect(c.busy, isFalse);
      expect(records.values, isEmpty);
      await c.inspectInventory(draft);
      expect(c.inventoryStatus, 'fresh');
      expect(calls, phase == 'before dispatch' ? 1 : 2);
    });
  }

  test('disposal suppresses late observation', () async {
    final pending = Completer<String>();
    final c = ModelSettingsController(
      ModelSettingsStore(PresetRecords()),
      inspectInventory: (_) => pending.future,
    );
    var notifications = 0;
    c.addListener(() => notifications++);
    final active = c.inspectInventory(const LocalModelConfig());
    c.dispose();
    final before = notifications;
    pending.complete('late');
    await active;
    expect(c.inventoryStatus, isNot('late'));
    expect(notifications, before);
  });
}
