// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_git_remote_controller.dart';
import 'package:asg/models/git_remote_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/git_remote_host.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:flutter_test/flutter_test.dart';

GitRemoteObservation sampleObservation() => GitRemoteObservation.parse(
  jsonEncode({
    'version': 1,
    'scope': 'declared-git-remotes',
    'status': 'observed',
    'reason': null,
    'remotes': [
      {
        'name': 'origin',
        'kind': 'https',
        'host': 'example.com',
        'path': '/owner/repo',
        'redacted': false,
      },
    ],
    'effective_configuration': false,
    'network_contacted': false,
    'credentials_retained': false,
  }),
);

class NoWriteRecords implements RecordStorage {
  @override
  String? getString(String key) => null;
  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('No writes');
}

class SetupFixture extends RuntimeSetupStore {
  SetupFixture() : super(NoWriteRecords());
  String python = '/trusted/python';
  bool fail = false;
  int loads = 0;
  @override
  RuntimeSetup load() {
    loads++;
    if (fail) throw StateError('private-sentinel');
    return RuntimeSetup(python: python);
  }
}

class MetadataHostFixture implements GitRemoteHost {
  @override
  bool supported = true;
  final requests = <GitRemoteReadRequest>[];
  int cancellations = 0, disposals = 0;
  Future<GitRemoteObservation> Function()? read;
  Future<void> Function()? stop;
  @override
  Future<GitRemoteObservation> inspect(GitRemoteReadRequest request) {
    requests.add(request);
    return read?.call() ?? Future.value(sampleObservation());
  }

  @override
  Future<void> cancel() {
    cancellations++;
    return stop?.call() ?? Future.value();
  }

  @override
  Future<void> dispose() async {
    disposals++;
  }
}

ImportedGitRemoteController controllerFixture(
  MetadataHostFixture host,
  SetupFixture setup,
) => ImportedGitRemoteController(
  root: '/selected/folder',
  host: host,
  setupStore: setup,
  now: () => DateTime.utc(2026, 11, 20),
);

void main() {
  test(
    'synchronous Stop or disposal on busy notification prevents dispatch',
    () async {
      for (final dispose in [false, true]) {
        final host = MetadataHostFixture();
        final controller = controllerFixture(host, SetupFixture());
        final request = controller.prepare()!;
        controller.addListener(() {
          if (!controller.busy) return;
          if (dispose) {
            controller.dispose();
          } else {
            unawaited(controller.cancel());
          }
        });
        await controller.inspect(request, confirmed: true);
        expect(host.requests, isEmpty);
        expect(controller.observation, isNull);
        controller.dispose();
      }
    },
  );
  test('opening and cancelled confirmation never inspect or write', () async {
    final h = MetadataHostFixture(), s = SetupFixture();
    final controller = controllerFixture(h, s);
    expect(h.requests, isEmpty);
    expect(s.loads, 0);
    final request = controller.prepare()!;
    expect(h.requests, isEmpty);
    expect(controller.prepare(), isNull);
    await controller.inspect(request, confirmed: false);
    expect(h.requests, isEmpty);
    expect(controller.confirming, isFalse);
    controller.dispose();
  });
  test('changed Python consent refuses dispatch; stale return retains previous reading', () async {
    final h = MetadataHostFixture(), s = SetupFixture();
    final c = controllerFixture(h, s);
    await c.inspect(c.prepare()!, confirmed: true);
    final prior = c.observation;
    final request = c.prepare()!;
    s.python = '/changed/python';
    await c.inspect(request, confirmed: true);
    expect(h.requests, hasLength(1));
    expect(c.observation, same(prior));
    expect(c.stale, isTrue);
    final pending = Completer<GitRemoteObservation>();
    h.read = () => pending.future;
    final work = c.inspect(c.prepare()!, confirmed: true);
    s.python = '/another/python';
    pending.complete(sampleObservation());
    await work;
    expect(c.observation, same(prior));
    expect(c.stale, isTrue);
    c.dispose();
  });
  test(
    'forged equal request never substitutes explicit one-action consent',
    () async {
      final h = MetadataHostFixture(),
          c = controllerFixture(MetadataHostFixture(), SetupFixture());
      c.dispose();
      final value = controllerFixture(h, SetupFixture()),
          request = value.prepare()!;
      await value.inspect(
        GitRemoteReadRequest(root: request.root, python: request.python),
        confirmed: true,
      );
      expect(h.requests, isEmpty);
      await value.inspect(request, confirmed: true);
      expect(h.requests, hasLength(1));
      value.dispose();
    },
  );
  test('unsupported or invalid environment cannot start helper', () {
    final h = MetadataHostFixture(), s = SetupFixture();
    final c = controllerFixture(h, s);
    h.supported = false;
    expect(c.prepare(), isNull);
    expect(s.loads, 0);
    h.supported = true;
    for (final python in ['python3', '', '/bad\npython']) {
      s.python = python;
      expect(c.prepare(), isNull);
    }
    s.fail = true;
    expect(c.prepare(), isNull);
    expect(c.error, isNot(contains('private-sentinel')));
    expect(h.requests, isEmpty);
    c.dispose();
  });
  test(
    'transport failure keeps prior reading stale and waits cleanup',
    () async {
      final h = MetadataHostFixture(),
          c = controllerFixture(MetadataHostFixture(), SetupFixture());
      c.dispose();
      final controller = controllerFixture(h, SetupFixture());
      await controller.inspect(controller.prepare()!, confirmed: true);
      final prior = controller.observation, time = controller.readAt;
      final cleanup = Completer<void>();
      h.read = () => Future.error(StateError('private-sentinel'));
      h.stop = () => cleanup.future;
      final work = controller.inspect(controller.prepare()!, confirmed: true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.busy, isTrue);
      expect(controller.stale, isTrue);
      expect(controller.prepare(), isNull);
      expect(controller.observation, same(prior));
      expect(controller.error, isNot(contains('private-sentinel')));
      cleanup.complete();
      await work;
      expect(controller.busy, isFalse);
      expect(controller.readAt, time);
      controller.dispose();
    },
  );
  test(
    'cancelled late success cannot publish or unblock before cleanup',
    () async {
      final h = MetadataHostFixture(),
          c = controllerFixture(MetadataHostFixture(), SetupFixture());
      c.dispose();
      final controller = controllerFixture(h, SetupFixture());
      final read = Completer<GitRemoteObservation>(),
          cleanup = Completer<void>();
      h.read = () => read.future;
      h.stop = () => cleanup.future;
      final work = controller.inspect(controller.prepare()!, confirmed: true);
      final stop = controller.cancel();
      read.complete(sampleObservation());
      await Future<void>.delayed(Duration.zero);
      expect(controller.busy, isTrue);
      expect(controller.observation, isNull);
      expect(controller.prepare(), isNull);
      cleanup.complete();
      await stop;
      await work;
      expect(controller.busy, isFalse);
      expect(h.cancellations, 1);
      controller.dispose();
    },
  );
  test(
    'failed cleanup blocks further attempts with private guidance',
    () async {
      final h = MetadataHostFixture(),
          c = controllerFixture(MetadataHostFixture(), SetupFixture());
      c.dispose();
      final controller = controllerFixture(h, SetupFixture()),
          read = Completer<GitRemoteObservation>();
      h.read = () => read.future;
      h.stop = () => Future.error(StateError('private-sentinel'));
      final work = controller.inspect(controller.prepare()!, confirmed: true);
      await controller.cancel();
      read.completeError(StateError('cancelled'));
      await work;
      expect(controller.cleanupUncertain, isTrue);
      expect(controller.prepare(), isNull);
      expect(controller.error, isNot(contains('private-sentinel')));
      controller.dispose();
    },
  );
  test(
    'dispose drains owned cleanup and discards late notification/result',
    () async {
      final h = MetadataHostFixture(),
          c = controllerFixture(MetadataHostFixture(), SetupFixture());
      c.dispose();
      final controller = controllerFixture(h, SetupFixture()),
          read = Completer<GitRemoteObservation>();
      h.read = () => read.future;
      var notifications = 0;
      controller.addListener(() => notifications++);
      final work = controller.inspect(controller.prepare()!, confirmed: true);
      controller.dispose();
      final before = notifications;
      read.complete(sampleObservation());
      await work;
      expect(notifications, before);
      expect(controller.observation, isNull);
      expect(h.disposals, 1);
      expect(controller.prepare(), isNull);
    },
  );
}
