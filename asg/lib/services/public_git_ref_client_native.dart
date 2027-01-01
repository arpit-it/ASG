// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/public_git_ref.dart';
import 'public_git_ref_client.dart';

const _failed =
    'Public branch metadata is unavailable or outside the supported format. No selection was changed.';
const _stopped = 'Public branch review stopped or exceeded its deadline.';
const _uncertain =
    'Public branch transport cleanup could not be confirmed. Reopen after reconciliation.';

PublicGitRefClient createPublicGitRefClient() => NativePublicGitRefClient();

final class _Job {
  _Job() {
    unawaited(
      result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(
      done.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final result = Completer<PublicGitRefObservation>(), done = Completer<void>();
  HttpClient? client;
  HttpClientRequest? request;
  StreamIterator<List<int>>? body;
  HttpClientResponse? unreadResponse;
  Future<void>? cancellingBody;
  Timer? total, headers, idle;
  bool stopped = false, cleanupFailed = false;
  void check() {
    if (stopped) throw StateError(_stopped);
  }

  void interrupt() {
    stopped = true;
    if (body != null && cancellingBody == null) {
      cancellingBody = Future<void>.sync(body!.cancel).catchError((Object _) {
        cleanupFailed = true;
      });
    }
    try {
      request?.abort();
    } catch (_) {
      cleanupFailed = true;
    }
    try {
      client?.close(force: true);
    } catch (_) {
      cleanupFailed = true;
    }
    if (!result.isCompleted) result.completeError(StateError(_stopped));
  }
}

/// Production always creates a fresh credential-free, direct, ordinary-TLS client.
/// Injectors exist for deterministic fixed-request lifecycle fixtures only.
class NativePublicGitRefClient implements PublicGitRefClient {
  NativePublicGitRefClient({
    HttpClient Function()? createClient,
    bool? supported,
    DateTime Function()? now,
    Timer Function(Duration, void Function())? createTimer,
    this.cleanupGrace = const Duration(seconds: 2),
  }) : _createClient = createClient ?? HttpClient.new,
       _supported = supported ?? Platform.isMacOS,
       _now = now ?? DateTime.now,
       _timer = createTimer ?? Timer.new;
  final Duration cleanupGrace;
  final HttpClient Function() _createClient;
  final bool _supported;
  final DateTime Function() _now;
  final Timer Function(Duration, void Function()) _timer;
  bool _disposed = false;
  _Job? _job;
  @override
  bool get supported => _supported;
  @override
  Future<PublicGitRefObservation> inspect(PublicGitRefRequest request) {
    if (!request.supportsBranchLookup ||
        !_supported ||
        _disposed ||
        _job != null ||
        cleanupGrace <= Duration.zero ||
        cleanupGrace > const Duration(seconds: 2)) {
      return Future.error(StateError(_failed));
    }
    final job = _Job();
    _job = job;
    job.total = _timer(const Duration(seconds: 10), job.interrupt);
    unawaited(_read(job, request));
    return job.result.future;
  }

  Future<void> _read(_Job job, PublicGitRefRequest input) async {
    PublicGitRefObservation? observation;
    Object? failure;
    try {
      job.check();
      final client = _createClient();
      job.client = client;
      client.findProxy = (_) => 'DIRECT';
      client.connectionTimeout = const Duration(seconds: 5);
      client.maxConnectionsPerHost = 1;
      client.autoUncompress = false;
      client.userAgent = 'ASG';
      // No authenticate/authenticateProxy or certificate override is installed.
      job.headers = _timer(const Duration(seconds: 5), job.interrupt);
      final request = await client.getUrl(input.endpoint);
      job.request = request;
      if (job.stopped) request.abort();
      job.check();
      request.followRedirects = false;
      request.maxRedirects = 0;
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      request.headers.set('X-GitHub-Api-Version', '2026-03-10');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close();
      job.unreadResponse = response;
      job.headers?.cancel();
      job.check();
      // This is an acceptance bound after dart:io parses headers, not a 16KiB wire-allocation claim.
      var headerBytes = 0, headerCount = 0;
      response.headers.forEach((name, values) {
        headerCount++;
        if (headerCount > 64 || name.length > 128 || values.length > 64) {
          throw const FormatException();
        }
        for (final value in values) {
          if (value.length > 8192) throw const FormatException();
          headerBytes +=
              utf8.encode(name).length + utf8.encode(value).length + 4;
          if (headerBytes > 16384) throw const FormatException();
        }
      });
      final status = response.statusCode;
      if (status == 429 ||
          (status == 403 &&
              response.headers.value('x-ratelimit-remaining') == '0')) {
        throw PublicBranchReadFailure.rateLimited();
      }
      if (status == 404) throw PublicBranchReadFailure.notFound();
      if (status == 401 || status == 403) {
        throw PublicBranchReadFailure.denied();
      }
      if (status >= 500 && status < 600) {
        throw PublicBranchReadFailure.service();
      }
      final encoding = response.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      final length = response.contentLength;
      if (status != 200 ||
          length < -1 ||
          length > 65536 ||
          (encoding != null && encoding != 'identity')) {
        throw const FormatException();
      }
      final body = StreamIterator<List<int>>(response);
      job.body = body;
      Future<bool> next() {
        job.check();
        final pending = body.moveNext();
        job.unreadResponse = null;
        return pending;
      }

      final limit = length < 0 ? 65536 : length;
      final bytes = <int>[];
      void idle() {
        job.idle?.cancel();
        job.idle = _timer(const Duration(seconds: 3), job.interrupt);
      }

      idle();
      while (await next()) {
        job.check();
        final chunk = body.current;
        if (chunk.length > limit - bytes.length) throw const FormatException();
        bytes.addAll(chunk);
        idle();
      }
      job.check();
      if (length >= 0 && bytes.length != length) throw const FormatException();
      observation = PublicGitRefObservation.parse(
        utf8.decode(bytes),
        request: input,
        observedAt: _now(),
      );
    } on PublicBranchReadFailure catch (error) {
      failure = job.stopped ? StateError(_stopped) : error;
    } catch (_) {
      failure = StateError(job.stopped ? _stopped : _failed);
    } finally {
      job.total?.cancel();
      job.headers?.cancel();
      job.idle?.cancel();
      try {
        job.client?.close(force: true);
      } catch (_) {
        job.cleanupFailed = true;
      }
      try {
        final unread = job.unreadResponse;
        if (unread != null) {
          job.unreadResponse = null;
          job.cancellingBody = Future<void>.sync(
            () => unread.listen(null).cancel(),
          );
        }
        await (job.cancellingBody ?? job.body?.cancel())?.timeout(cleanupGrace);
      } catch (_) {
        job.cleanupFailed = true;
      }
      if (job.cleanupFailed) failure = StateError(_uncertain);
      if (!job.result.isCompleted) {
        if (failure != null || observation == null) {
          job.result.completeError(failure ?? StateError(_failed));
        } else {
          job.result.complete(observation);
        }
      }
      if (job.cleanupFailed) {
        job.done.completeError(StateError(_uncertain));
      } else {
        if (identical(_job, job)) _job = null;
        job.done.complete();
      }
    }
  }

  @override
  Future<void> cancel() async {
    final job = _job;
    if (job == null) return;
    job.interrupt();
    try {
      await job.done.future.timeout(cleanupGrace);
    } catch (_) {
      job.cleanupFailed = true;
      throw StateError(_uncertain);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await cancel();
  }
}
