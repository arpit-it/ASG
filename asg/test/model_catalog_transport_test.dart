// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/services/model_catalog_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _Client extends http.BaseClient {
  final headers = <Completer<http.StreamedResponse>>[];
  int closes = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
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
