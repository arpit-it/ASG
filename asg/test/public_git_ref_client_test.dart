// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/public_git_ref.dart';
import 'package:asg/services/public_git_ref_client_native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_test.dart';

class PublicHeaders implements HttpHeaders {
  final values = <String, List<String>>{};
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = [value.toString()];
  }

  @override
  String? value(String name) => values[name.toLowerCase()]?.single;
  @override
  void forEach(void Function(String, List<String>) action) =>
      values.forEach(action);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected header access');
}

class PublicResponse extends Stream<List<int>> implements HttpClientResponse {
  PublicResponse({
    this.statusCode = 200,
    this.contentLength = -1,
    Stream<List<int>>? stream,
  }) : source = stream ?? Stream.value(utf8.encode(publicReply()));
  final Stream<List<int>> source;
  @override
  final int statusCode, contentLength;
  @override
  final PublicHeaders headers = PublicHeaders();
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => source.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected response access');
}

class PublicRequest implements HttpClientRequest {
  PublicRequest(this.response);
  final Future<HttpClientResponse> response;
  @override
  final PublicHeaders headers = PublicHeaders();
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  int aborts = 0, closes = 0;
  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    aborts++;
  }

  @override
  Future<HttpClientResponse> close() {
    closes++;
    return response;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected request access');
}

class PublicHttp implements HttpClient {
  PublicHttp({Future<HttpClientRequest>? opening, PublicResponse? response}) {
    request = PublicRequest(Future.value(response ?? PublicResponse()));
    pendingOpen = opening ?? Future.value(request);
  }
  late final PublicRequest request;
  late Future<HttpClientRequest> pendingOpen;
  Uri? url;
  int closes = 0;
  bool failClose = false;
  @override
  String Function(Uri)? findProxy;
  @override
  Duration? connectionTimeout;
  @override
  int? maxConnectionsPerHost;
  @override
  bool autoUncompress = true;
  @override
  String? userAgent;
  @override
  Future<HttpClientRequest> getUrl(Uri value) {
    url = value;
    return pendingOpen;
  }

  @override
  void close({bool force = false}) {
    expect(force, isTrue);
    closes++;
    if (failClose) throw StateError('PRIVATE_CLOSE');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected credential/client access');
}

class PublicTimer implements Timer {
  PublicTimer(this.duration, this.callback);
  final Duration duration;
  final void Function() callback;
  bool active = true;
  @override
  bool get isActive => active;
  @override
  int get tick => 0;
  @override
  void cancel() {
    active = false;
  }

  void fire() {
    if (active) {
      active = false;
      callback();
    }
  }
}

NativePublicGitRefClient nativeFixture(
  PublicHttp h, {
  List<PublicTimer>? timers,
}) => NativePublicGitRefClient(
  createClient: () => h,
  supported: true,
  cleanupGrace: const Duration(milliseconds: 20),
  createTimer: timers == null
      ? null
      : (d, f) {
          final t = PublicTimer(d, f);
          timers.add(t);
          return t;
        },
);
void main() {
  test('historical branch aliases cannot start a native lookup', () async {
    var opened = false;
    final client = NativePublicGitRefClient(
      supported: true,
      createClient: () {
        opened = true;
        throw StateError('Unexpected transport');
      },
    );
    addTearDown(client.dispose);
    for (final branch in ['HEAD', '-draft']) {
      final request = PublicGitRefRequest(
        owner: 'Example',
        repository: 'Repo',
        branch: branch,
      );
      await expectLater(client.inspect(request), throwsStateError);
    }
    expect(opened, isFalse);
  });

  test(
    'unsupported platform refuses before creating any HTTP client',
    () async {
      var creates = 0;
      final c = NativePublicGitRefClient(
        supported: false,
        createClient: () {
          creates++;
          throw StateError('Forbidden');
        },
      );
      await expectLater(c.inspect(publicRequest()), throwsStateError);
      expect(creates, 0);
      await c.dispose();
    },
  );
  test(
    'unknown-length body exact64KiB accepted and split oversize refused',
    () async {
      final raw = utf8.encode(publicReply());
      final bytes = [...raw, ...List.filled(65536 - raw.length, 32)];
      for (final oversized in [false, true]) {
        final h = PublicHttp(
              response: PublicResponse(
                stream: Stream.fromIterable([
                  bytes,
                  if (oversized) [32],
                ]),
              ),
            ),
            c = nativeFixture(h);
        if (oversized) {
          await expectLater(c.inspect(publicRequest()), throwsStateError);
        } else {
          expect((await c.inspect(publicRequest())).commit, 'a' * 40);
        }
        await c.dispose();
      }
    },
  );
  test(
    'idle/total deadlines and EOF race cannot publish a late completed body',
    () async {
      for (final seconds in [3, 10]) {
        final stream = StreamController<List<int>>(),
            timers = <PublicTimer>[],
            h = PublicHttp(response: PublicResponse(stream: stream.stream)),
            c = nativeFixture(h, timers: timers);
        final failed = expectLater(
          c.inspect(publicRequest()),
          throwsStateError,
        );
        await Future<void>.delayed(Duration.zero);
        stream.add(utf8.encode(publicReply()));
        await Future<void>.delayed(Duration.zero);
        final deadline = timers.lastWhere(
          (t) => t.duration == Duration(seconds: seconds) && t.isActive,
        );
        final closing = seconds == 10 ? stream.close() : null;
        deadline.fire();
        await failed;
        await c.cancel();
        await (closing ?? stream.close());
        await c.dispose();
      }
    },
  );

  test('fresh fixed GET policy has direct proxy and no credential or redirect channels', () async {
    final h = PublicHttp(), client = nativeFixture(h);
    final v = await client.inspect(publicRequest());
    expect(v.commit, 'a' * 40);
    expect(h.url, publicRequest().endpoint);
    expect(h.findProxy!(h.url!), 'DIRECT');
    expect(h.connectionTimeout, const Duration(seconds: 5));
    expect(h.autoUncompress, isFalse);
    expect(h.request.followRedirects, isFalse);
    expect(h.request.maxRedirects, 0);
    expect(h.request.headers.values, {
      'accept': ['application/vnd.github+json'],
      'x-github-api-version': ['2026-03-10'],
      'accept-encoding': ['identity'],
    });
    expect(h.closes, 1);
    await client.dispose();
  });
  test('redirect/auth/error/oversize/header/compression and corrupt responses refuse privately', () async {
    for (final mode in [
      'redirect',
      'auth',
      'missing',
      'large',
      'headers',
      'gzip',
      'utf8',
      'branch',
    ]) {
      final response = PublicResponse(
        statusCode: mode == 'redirect'
            ? 301
            : mode == 'auth'
            ? 403
            : mode == 'missing'
            ? 404
            : 200,
        contentLength: mode == 'large' ? 65537 : -1,
        stream: mode == 'utf8'
            ? Stream.value([255])
            : mode == 'branch'
            ? Stream.value(utf8.encode(publicReply(branch: 'PRIVATE_WRONG')))
            : null,
      );
      if (mode == 'headers') response.headers.set('x-private', 'x' * 16385);
      if (mode == 'gzip') response.headers.set('content-encoding', 'gzip');
      final h = PublicHttp(response: response), c = nativeFixture(h);
      await expectLater(
        c.inspect(publicRequest()),
        throwsA(
          isA<StateError>().having(
            (e) => e.toString(),
            mode,
            isNot(contains('PRIVATE')),
          ),
        ),
      );
      expect(h.closes, greaterThan(0));
      await c.dispose();
    }
  });
  test('Stop waiting for getUrl is bounded and late request remains owned and aborted', () async {
    final opening = Completer<HttpClientRequest>(), h = PublicHttp();
    h.pendingOpen = opening.future;
    final c = nativeFixture(h),
        failed = expectLater(c.inspect(publicRequest()), throwsStateError);
    await Future<void>.delayed(Duration.zero);
    await expectLater(c.cancel(), throwsStateError);
    await failed;
    await expectLater(c.inspect(publicRequest()), throwsStateError);
    opening.complete(h.request);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(h.request.aborts, greaterThan(0));
    expect(h.request.closes, 0);
    await expectLater(c.dispose(), throwsStateError);
  });
  test(
    'Stop waiting for headers drains a late response without publishing it',
    () async {
      final headers = Completer<HttpClientResponse>(), h = PublicHttp();
      final request = PublicRequest(headers.future);
      h.pendingOpen = Future.value(request);
      final c = nativeFixture(h),
          failed = expectLater(c.inspect(publicRequest()), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      await expectLater(c.cancel(), throwsStateError);
      await failed;
      headers.complete(PublicResponse());
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(request.aborts, greaterThan(0));
      await expectLater(c.dispose(), throwsStateError);
    },
  );
  test('body cancellation that never settles yields sticky bounded cleanup uncertainty', () async {
    final cancel = Completer<void>(),
        stream = StreamController<List<int>>(onCancel: () => cancel.future);
    final h = PublicHttp(response: PublicResponse(stream: stream.stream)),
        c = nativeFixture(h);
    final failed = expectLater(c.inspect(publicRequest()), throwsStateError);
    await Future<void>.delayed(Duration.zero);
    stream.add(utf8.encode(publicReply()));
    await expectLater(c.cancel(), throwsStateError);
    await failed;
    await expectLater(c.inspect(publicRequest()), throwsStateError);
    cancel.complete();
    await stream.close();
    await expectLater(c.dispose(), throwsStateError);
  });
  test(
    'deadline and cleanup failure cannot return valid JSON as success',
    () async {
      final h = PublicHttp(), timers = <PublicTimer>[];
      h.failClose = true;
      final c = nativeFixture(h, timers: timers);
      await expectLater(
        c.inspect(publicRequest()),
        throwsA(
          isA<StateError>().having(
            (e) => e.toString(),
            'private',
            isNot(contains('PRIVATE')),
          ),
        ),
      );
      await expectLater(c.dispose(), throwsStateError);
      final open = Completer<HttpClientRequest>(), other = PublicHttp();
      other.pendingOpen = open.future;
      final timerList = <PublicTimer>[],
          d = nativeFixture(other, timers: timerList);
      final failed = expectLater(d.inspect(publicRequest()), throwsStateError);
      timerList
          .firstWhere((t) => t.duration == const Duration(seconds: 5))
          .fire();
      await failed;
      open.complete(other.request);
      await Future<void>.delayed(Duration.zero);
      await d.dispose();
    },
  );
}
