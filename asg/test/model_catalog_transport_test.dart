// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/services/model_catalog_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _Client extends http.BaseClient {
  final headers = <Completer<http.StreamedResponse>>[];
  final paths = <String>[];
  int closes = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    paths.add(request.url.path);
    final response = Completer<http.StreamedResponse>();
    headers.add(response);
    return response.future;
  }

  @override
  void close() => closes++;
}

class _Body {
  _Body({bool failCancellation = false}) {
    stream = StreamController<List<int>>(
      onCancel: () {
        cancellations++;
        if (failCancellation) return Future<void>.error(StateError('PRIVATE'));
      },
    );
  }
  late final StreamController<List<int>> stream;
  int cancellations = 0;
  http.StreamedResponse response() => http.StreamedResponse(stream.stream, 200);
}

void main() {
  for (final check in [false, true]) {
    final name = check ? 'check' : 'search';
    Future<Object?> start(ModelCatalogService s) =>
        check ? s.check(codingModelCatalog.first) : s.search('Qwen');
    testWidgets('$name only resets idle timeout on received bytes', (
      tester,
    ) async {
      final client = _Client();
      final service = ModelCatalogService(client: client);
      final body = _Body();
      final failure = expectLater(
        start(service),
        throwsA(isA<ModelCatalogFailure>()),
      );
      client.headers.single.complete(body.response());
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      body.stream.add(utf8.encode(' '));
      await tester.pump();
      await tester.pump(const Duration(seconds: 14));
      final beforeDeadline = body.cancellations;
      body.stream.add(const <int>[]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final atDeadline = body.cancellations;

      // Dispose even if the idle timer was incorrectly extended.
      service.close();
      unawaited(body.stream.close());
      await tester.pump();
      await failure;
      expect(beforeDeadline, 0);
      expect(atDeadline, 1);
      expect(client.closes, 1);
    });
    testWidgets('$name cancels dripping body at total deadline', (
      tester,
    ) async {
      final client = _Client();
      final service = ModelCatalogService(client: client);
      final body = _Body();
      Object? result;
      unawaited(
        start(service).then<void>(
          (value) {
            result = value;
          },
          onError: (Object error) {
            result = error;
          },
        ),
      );
      client.headers.single.complete(body.response());
      await tester.pump();
      final deadline = check ? 35 : 20;
      for (var second = 1; second <= deadline; second++) {
        body.stream.add(utf8.encode(' '));
        await tester.pump(const Duration(seconds: 1));
        if (second < deadline) expect(result, isNull);
      }
      expect(result, isA<ModelCatalogFailure>());
      expect(body.cancellations, 1);
      expect(client.closes, 1);
      expect(client.headers, hasLength(1));
      service.close();
      unawaited(body.stream.close());
      await tester.pump();
    });
    testWidgets('$name disposal cancels body despite cleanup error', (
      tester,
    ) async {
      final client = _Client();
      final service = ModelCatalogService(client: client);
      final body = _Body(failCancellation: true);
      final failure = expectLater(
        start(service),
        throwsA(isA<ModelCatalogFailure>()),
      );
      client.headers.single.complete(body.response());
      await tester.pump();
      service.close();
      await tester.pump();
      await failure;
      expect(body.cancellations, 1);
      expect(client.closes, 1);
      expect(client.headers, hasLength(1));
      unawaited(body.stream.close());
      await tester.pump();
    });
    for (final disposal in [false, true]) {
      testWidgets('$name discards late headers after disposal=$disposal', (
        tester,
      ) async {
        final client = _Client();
        final service = ModelCatalogService(client: client);
        final body = _Body();
        final failure = expectLater(
          start(service),
          throwsA(isA<ModelCatalogFailure>()),
        );
        if (disposal) service.close();
        await tester.pump(
          disposal ? Duration.zero : const Duration(seconds: 15),
        );
        await failure;
        client.headers.single.complete(body.response());
        await tester.pump();
        expect(body.cancellations, 1);
        expect(client.headers, hasLength(1));
        expect(client.closes, 1);
        service.close();
        unawaited(body.stream.close());
        await tester.pump();
      });
    }
    testWidgets('$name disposal during header handoff cancels body', (
      tester,
    ) async {
      final client = _Client();
      final service = ModelCatalogService(client: client);
      final body = _Body();
      final failure = expectLater(
        start(service),
        throwsA(isA<ModelCatalogFailure>()),
      );
      // Runs after send's response handler, before the awaiting reader resumes.
      unawaited(
        client.headers.single.future.then<void>((_) => service.close()),
      );
      client.headers.single.complete(body.response());
      await tester.pump();
      await failure;
      expect(body.cancellations, 1);
      expect(client.headers, hasLength(1));
      expect(client.closes, 1);
      unawaited(body.stream.close());
      await tester.pump();
    });
    testWidgets('$name observes private late header errors', (tester) async {
      final client = _Client();
      final service = ModelCatalogService(client: client);
      final failure = expectLater(
        start(service),
        throwsA(isA<ModelCatalogFailure>()),
      );
      await tester.pump(const Duration(seconds: 15));
      await failure;
      client.headers.single.completeError(StateError('PRIVATE'));
      await tester.pump();
      expect(client.closes, 1);
      service.close();
    });
  }
  for (final stopAtIndex in [true, false]) {
    testWidgets(
      stopAtIndex
          ? 'closing a pinned index read prevents config dispatch'
          : 'pinned config reader shares the original check deadline',
      (tester) async {
        final client = _Client();
        final service = ModelCatalogService(client: client);
        addTearDown(service.close);
        final entry = codingModelCatalog.first;
        final revision = 'a' * 40;
        final prefix = '/${entry.repository}/resolve/$revision';
        final failure = expectLater(
          service.check(entry),
          throwsA(isA<ModelCatalogFailure>()),
        );
        Future<void> respond(Object data) async {
          await tester.pump(const Duration(seconds: 12));
          client.headers.last.complete(
            http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode(data))),
              200,
            ),
          );
          await tester.pump();
        }

        await respond({
          'id': entry.repository,
          'sha': revision,
          'siblings': [
            for (final name in [
              'config.json',
              'tokenizer.json',
              'tokenizer_config.json',
              'model.safetensors.index.json',
              'part.safetensors',
            ])
              {'rfilename': name, 'size': 512},
          ],
        });
        final expected = [
          '/api/models/${entry.repository}',
          '$prefix/model.safetensors.index.json',
        ];
        expect(client.paths, expected);
        if (!stopAtIndex) {
          await respond({
            'weight_map': {'layer': 'part.safetensors'},
          });
          expected.add('$prefix/config.json');
          expect(client.paths, expected);
        }
        final body = _Body();
        client.headers.last.complete(body.response());
        await tester.pump();
        expect(body.stream.hasListener, isTrue);
        if (stopAtIndex) {
          service.close();
        } else {
          // 24 seconds spent on prior stages. Neither local 15s timer
          // should be responsible for cancelling the final reader.
          await tester.pump(const Duration(seconds: 10));
          expect(body.cancellations, 0);
          expect(client.closes, 0);
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.pump();
        expect(body.cancellations, 1);
        expect(client.closes, 1);
        await failure;
        body.stream.add(
          utf8.encode('{"weight_map":{"layer":"part.safetensors"}}'),
        );
        unawaited(body.stream.close());
        await tester.pump();
        expect(client.paths, expected);
      },
    );
  }
  for (final config in [false, true]) {
    final stage = config ? 'pinned config' : 'search';
    testWidgets('$stage discards declared overflow without waiting for bytes', (
      tester,
    ) async {
      final client = _Client();
      final service = ModelCatalogService(client: client);
      addTearDown(service.close);
      final entry = codingModelCatalog.first;
      final failure = expectLater(
        config ? service.check(entry) : service.search('Qwen'),
        throwsA(
          isA<ModelCatalogFailure>().having(
            (error) => error.message,
            'guidance',
            'Model metadata exceeds the supported size.',
          ),
        ),
      );
      if (config) {
        final listing = {
          'id': entry.repository,
          'sha': 'a' * 40,
          'siblings': [
            for (final name in [
              'config.json',
              'tokenizer.json',
              'tokenizer_config.json',
              'model.safetensors',
            ])
              {'rfilename': name, 'size': 512},
          ],
        };
        client.headers.single.complete(
          http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(listing))),
            200,
          ),
        );
        await tester.pump();
        expect(client.paths.last, endsWith('/config.json'));
      }
      final body = _Body(failCancellation: true);
      final limit = (config ? 1 : 2) * 1024 * 1024;
      client.headers.last.complete(
        http.StreamedResponse(
          body.stream.stream,
          200,
          contentLength: limit + 1,
        ),
      );
      await tester.pump();
      final immediate = body.cancellations;
      unawaited(body.stream.close());
      await tester.pump();
      await failure;
      expect(immediate, 1);
      expect(client.closes, 1);
      final retry = service.search('Qwen');
      client.headers.last.complete(
        http.StreamedResponse(
          Stream.value(utf8.encode('[]'.padRight(2 * 1024 * 1024))),
          200,
          contentLength: 2 * 1024 * 1024,
        ),
      );
      await tester.pump();
      expect(await retry, isEmpty);
    });
  }
  testWidgets('idle and oversized bodies cancel; retry succeeds', (
    tester,
  ) async {
    final client = _Client();
    final service = ModelCatalogService(client: client);
    for (final oversized in [false, true]) {
      final body = _Body();
      final failure = expectLater(
        service.search('Qwen'),
        throwsA(isA<ModelCatalogFailure>()),
      );
      client.headers.last.complete(body.response());
      await tester.pump();
      if (oversized) body.stream.add(List.filled(2 * 1024 * 1024 + 1, 32));
      await tester.pump(
        oversized ? Duration.zero : const Duration(seconds: 16),
      );
      await failure;
      expect(body.cancellations, 1);
      unawaited(body.stream.close());
      await tester.pump();
    }
    final result = service.search('Qwen');
    client.headers.last.complete(
      http.StreamedResponse(Stream.value(utf8.encode('[]')), 200),
    );
    await tester.pump();
    expect(await result, isEmpty);
    expect(client.closes, 3);
    service.close();
  });
}
