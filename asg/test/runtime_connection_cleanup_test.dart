// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Subscription implements StreamSubscription<List<int>> {
  _Subscription(this.inner, this.synchronous, this.cancelled);
  final StreamSubscription<List<int>> inner;
  final bool synchronous;
  final void Function() cancelled;
  @override
  Future<void> cancel() {
    cancelled();
    unawaited(inner.cancel());
    if (synchronous) throw StateError('PRIVATE_HEALTH_CANCEL');
    return Future<void>.error(StateError('PRIVATE_HEALTH_CANCEL'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Body extends Stream<List<int>> {
  _Body(this.synchronous);
  final bool synchronous;
  final controller = StreamController<List<int>>();
  int cancellations = 0;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _Subscription(
    controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
    synchronous,
    () => cancellations++,
  );
}

class _Client extends http.BaseClient {
  _Client(this.body, this.kind);
  final _Body body;
  final String kind;
  http.AbortableRequest? request;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest value) async {
    request = value as http.AbortableRequest;
    if (kind == 'grown-body') {
      scheduleMicrotask(() => body.controller.add(List.filled(65537, 120)));
    }
    return http.StreamedResponse(
      body,
      kind == 'refused' ? 503 : 200,
      contentLength: kind == 'oversized-header' ? 65537 : null,
    );
  }
}

void main() {
  for (final synchronous in [false, true]) {
    for (final kind in ['refused', 'oversized-header', 'grown-body']) {
      test('health cleanup remains private $kind sync=$synchronous', () async {
        final uncaught = <Object>[], scenarioErrors = <Object>[];
        final done = Completer<void>();
        Future<void> scenario() async {
          final body = _Body(synchronous);
          final client = _Client(body, kind);
          final connection = RuntimeConnection(client: client);
          try {
            final health = await connection
                .check(const LocalModelConfig())
                .timeout(const Duration(seconds: 1));
            expect(health.ready, isFalse);
            expect(
              health.detail,
              kind == 'refused'
                  ? 'Runtime health endpoint did not respond successfully. Check the local server and connection URL.'
                  : 'Runtime health response or connection settings are invalid. Check the local server, URL and model ID.',
            );
            expect(health.detail, isNot(contains('PRIVATE')));
            await client.request!.abortTrigger!.timeout(
              const Duration(seconds: 1),
            );
            await Future<void>.delayed(Duration.zero);
            expect(body.cancellations, 1);
            final sibling = RuntimeConnection(
              client: MockClient(
                (_) async => http.Response(
                  jsonEncode({'status': 'ready', 'model': 'selected'}),
                  200,
                ),
              ),
            );
            try {
              final result = await sibling.check(
                const LocalModelConfig(model: 'selected'),
              );
              expect(result.ready, isTrue);
              expect(result.model, 'selected');
            } finally {
              sibling.close();
            }
          } finally {
            connection.close();
            unawaited(body.controller.close());
          }
        }

        runZonedGuarded(() {
          scenario().then(
            (_) => done.complete(),
            onError: (Object error) {
              scenarioErrors.add(error);
              done.complete();
            },
          );
        }, (error, stack) => uncaught.add(error));
        await done.future.timeout(const Duration(seconds: 3));
        expect(scenarioErrors, isEmpty);
        expect(uncaught, isEmpty);
      });
    }
  }
}
