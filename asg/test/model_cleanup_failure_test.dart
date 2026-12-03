// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/local_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _BrokenClose extends http.BaseClient {
  _BrokenClose({this.statusCode = 200});
  final int statusCode;
  final body = StreamController<List<int>>();
  bool aborted = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    unawaited(
      (request as http.AbortableRequest).abortTrigger!.then((_) {
        aborted = true;
      }),
    );
    return http.StreamedResponse(body.stream, statusCode);
  }

  @override
  void close() {
    throw StateError('PRIVATE_CLOSE_DIAGNOSTIC');
  }
}

void main() {
  test(
    'busy refusal survives throwing cleanup without reading error body',
    () async {
      final client = _BrokenClose(statusCode: 429);
      final provider = LocalModelProvider(
        const LocalModelConfig(),
        client: client,
      );
      Object? failure;
      try {
        await provider.generateEvents('private prompt').toList();
      } catch (error) {
        failure = error;
      }
      expect(failure.toString(), contains('local model is busy'));
      expect(failure.toString(), isNot(contains('PRIVATE_CLOSE')));
      expect(client.body.hasListener, isFalse);
      expect(client.aborted, isTrue);
      unawaited(client.body.close());
    },
  );
  for (final timeout in [true, false]) {
    test(
      'cleanup failure preserves ${timeout ? 'deadline' : 'cancel'} completion',
      () async {
        final client = _BrokenClose();
        final provider = LocalModelProvider(
          const LocalModelConfig(),
          client: client,
          totalTimeout: const Duration(milliseconds: 20),
        );
        final errors = <Object>[];
        final done = Completer<void>();
        final subscription = provider
            .generateEvents('private prompt')
            .listen(
              (_) {},
              onError: (Object error) {
                errors.add(error);
              },
              onDone: () {
                done.complete();
              },
            );
        await Future<void>.delayed(Duration.zero);
        Object? escaped;
        if (timeout) {
          await done.future.timeout(const Duration(seconds: 2));
        } else {
          try {
            await provider.cancel();
          } catch (error) {
            escaped = error;
          }
        }
        unawaited(client.body.close());
        await Future<void>.delayed(Duration.zero);
        await subscription.cancel();
        expect(escaped, isNull);
        expect(done.isCompleted, isTrue);
        if (timeout) {
          expect(errors.single, isA<TimeoutException>());
          expect(errors.single.toString(), isNot(contains('PRIVATE_CLOSE')));
        } else {
          expect(errors, isEmpty);
        }
        expect(client.aborted, isTrue);
        expect(provider.completedResponseModel, isNull);
      },
    );
  }
}
