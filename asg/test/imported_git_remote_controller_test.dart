// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'git_remote_observation_test.dart' as wire;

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
  void Function()? onLoad;
  int loads = 0;
  @override
  RuntimeSetup load() {
    loads++;
    final callback = onLoad;
    onLoad = null;
    callback?.call();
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
    'interpreter change during page check prevents remote inspection',
    () async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      final c = controllerFixture(host, setup);
      addTearDown(c.dispose);
      await c.inspect(c.prepare()!, confirmed: true);
      final previous = c.observation!;
      await c.inspect(
        c.prepare()!,
        confirmed: true,
        stillCurrent: () {
          setup.python = '/changed/python';
          return true;
        },
      );
      expect(host.requests, hasLength(1));
      expect(c.observation, same(previous));
      expect(c.stale, isTrue);
      expect(c.busy, isFalse);
    },
  );

  test('setup reentry preserves the newer confirmation', () async {
    final setup = SetupFixture();
    final host = MetadataHostFixture();
    final controller = controllerFixture(host, setup);
    addTearDown(controller.dispose);
    GitRemoteReadRequest? nested;
    setup.onLoad = () {
      nested = controller.prepare();
    };
    final outer = controller.prepare();
    expect(nested, isNotNull);
    expect(outer, isNull);
    await controller.inspect(nested!, confirmed: false);
    expect(controller.confirming, isFalse);
    expect(host.requests, isEmpty);
  });
  test('setup reentry disposal prevents confirmation', () {
    final setup = SetupFixture();
    final controller = controllerFixture(MetadataHostFixture(), setup);
    setup.onLoad = controller.dispose;
    expect(controller.prepare(), isNull);
    expect(controller.confirming, isFalse);
  });

  for (final stop in [true, false]) {
    test('interrupted timestamp retains prior reading (stop=$stop)', () async {
      final host = MetadataHostFixture();
      final first = DateTime.utc(2026);
      var interrupt = false;
      late final ImportedGitRemoteController controller;
      controller = ImportedGitRemoteController(
        root: '/selected/folder',
        host: host,
        setupStore: SetupFixture(),
        now: () {
          if (!interrupt) return first;
          if (!stop) throw StateError('timestamp unavailable');
          unawaited(controller.cancel());
          return DateTime.utc(2027);
        },
      );
      addTearDown(controller.dispose);
      await controller.inspect(controller.prepare()!, confirmed: true);
      final previous = controller.observation!;
      interrupt = true;
      await controller.inspect(controller.prepare()!, confirmed: true);
      expect(controller.observation, same(previous));
      expect(controller.readAt, first);
      expect(controller.stale, isTrue);
      expect(controller.error, isNotNull);
      expect(controller.busy, isFalse);
    });
  }

  test('reentrant Stop during failure cleanup cancels only once', () async {
    final host = MetadataHostFixture();
    final controller = controllerFixture(host, SetupFixture());
    addTearDown(controller.dispose);
    final cleanup = Completer<void>();
    final entered = Completer<void>();
    host.read = () => Future.error(StateError('fixture'));
    String? failure;
    host.stop = () {
      if (!entered.isCompleted) {
        failure = controller.error;
        entered.complete();
        unawaited(controller.cancel());
      }
      return cleanup.future;
    };
    final work = controller.inspect(controller.prepare()!, confirmed: true);
    await entered.future;
    try {
      expect(failure, isNotNull);
      expect(controller.error, failure);
      expect(controller.busy, isTrue);
      expect(controller.stopping, isTrue);
      expect(controller.stopAction, isNull);
      expect(host.cancellations, 1);
    } finally {
      cleanup.complete();
      await work;
    }
    expect(controller.busy, isFalse);
    expect(controller.stopping, isFalse);
    expect(controller.cleanupUncertain, isFalse);
    host.read = null;
    await controller.inspect(controller.prepare()!, confirmed: true);
    expect(controller.observation, isNotNull);
  });

  test('direct consent cannot accept a linked reading and linked late settings changes retain prior', () async {
    final h = MetadataHostFixture(),
        s = SetupFixture(),
        c = controllerFixture(h, s);
    await c.inspect(c.prepare()!, confirmed: true);
    final prior = c.observation;
    final linked = wire.linkedRequest();
    h.read = () => Future.value(
      GitRemoteObservation.parse(
        jsonEncode(wire.linkedReply(linked)),
        request: linked,
      ),
    );
    await c.inspect(c.prepare()!, confirmed: true);
    expect(c.observation, same(prior));
    expect(c.stale, isTrue);
    final request = c.prepare(
      metadataRoot: '/common/worktrees/one',
      commonRoot: '/common',
    )!;
    final pending = Completer<GitRemoteObservation>();
    h.read = () => pending.future;
    final work = c.inspect(request, confirmed: true);
    s.python = '/changed/python';
    pending.complete(
      GitRemoteObservation.parse(
        jsonEncode(wire.linkedReply(request)),
        request: request,
      ),
    );
    await work;
    expect(c.observation, same(prior));
    expect(c.stale, isTrue);
    c.dispose();
  });

  test('linked read has separate frozen consent and refuses unbound or changed response', () async {
    final h = MetadataHostFixture(),
        s = SetupFixture(),
        c = controllerFixture(MetadataHostFixture(), SetupFixture());
    c.dispose();
    final controller = controllerFixture(h, s);
    await controller.inspect(controller.prepare()!, confirmed: true);
    final prior = controller.observation;
    final r = controller.prepare(
      metadataRoot: '/common/worktrees/one',
      commonRoot: '/common',
    )!;
    expect(h.requests, hasLength(1));
    await controller.inspect(r, confirmed: false);
    expect(controller.observation, same(prior));
    expect(h.requests, hasLength(1));
    final selected = controller.prepare(
      metadataRoot: '/common/worktrees/one',
      commonRoot: '/common',
    )!;
    await controller.inspect(selected, confirmed: true);
    expect(controller.observation, same(prior));
    expect(controller.stale, isTrue);
    h.read = () => Future.value(
      GitRemoteObservation.parse(
        jsonEncode(wire.linkedReply(selected)),
        request: selected,
      ),
    );
    final next = controller.prepare(
      metadataRoot: '/common/worktrees/one',
      commonRoot: '/common',
    )!;
    await controller.inspect(next, confirmed: true);
    expect(controller.observation!.requestDigest, next.digest);
    expect(controller.stale, isFalse);
    controller.dispose();
  });
  test(
    'linked confirmation cannot survive settings change or disposal',
    () async {
      final h = MetadataHostFixture(),
          s = SetupFixture(),
          c = controllerFixture(h, s);
      final r = c.prepare(
        metadataRoot: '/common/worktrees/one',
        commonRoot: '/common',
      )!;
      s.python = '/changed/python';
      await c.inspect(r, confirmed: true);
      expect(h.requests, isEmpty);
      final next = c.prepare(
        metadataRoot: '/common/worktrees/one',
        commonRoot: '/common',
      )!;
      c.dispose();
      await c.inspect(next, confirmed: true);
      expect(h.requests, isEmpty);
    },
  );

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
