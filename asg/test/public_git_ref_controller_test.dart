// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/public_git_ref_controller.dart';
import 'package:asg/models/public_git_ref.dart';
import 'package:asg/services/public_git_ref_client.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_test.dart';
import 'public_git_ref_selection_store_test.dart';

class PublicClient implements PublicGitRefClient {
  @override
  bool supported = true;
  final requests = <PublicGitRefRequest>[];
  Future<PublicGitRefObservation> Function(PublicGitRefRequest)? read;
  Future<void> Function()? stop;
  int cancelled = 0, disposed = 0;
  @override
  Future<PublicGitRefObservation> inspect(PublicGitRefRequest r) {
    requests.add(r);
    return read?.call(r) ?? Future.value(publicObservation(r));
  }

  @override
  Future<void> cancel() {
    cancelled++;
    return stop?.call() ?? Future.value();
  }

  @override
  Future<void> dispose() async {
    disposed++;
  }
}

PublicGitRefController publicController(
  PublicClient client,
  PublicRecords records, {
  String root = '/workspace',
}) => PublicGitRefController(
  root: root,
  client: client,
  store: PublicGitRefSelectionStore(records, root),
);
PublicGitRefRequest preparePublic(PublicGitRefController c) =>
    c.prepare(owner: 'Example', repository: 'Repo', branch: 'feature/fix')!;

class _WithdrawingRecords extends PublicRecords {
  void Function()? afterRead;

  @override
  String? getString(String key) {
    final value = super.getString(key);
    final callback = afterRead;
    afterRead = null;
    callback?.call();
    return value;
  }
}

void main() {
  test(
    'workspace removal during page check prevents public dispatch',
    () async {
      final client = PublicClient(), records = PublicRecords();
      final c = publicController(client, records);
      addTearDown(c.dispose);
      await c.inspect(preparePublic(c), confirmed: true);
      final previous = c.observation!;
      await c.inspect(
        preparePublic(c),
        confirmed: true,
        stillCurrent: () {
          records.values.clear();
          return true;
        },
      );
      expect(client.requests, hasLength(1));
      expect(c.observation, same(previous));
      expect(c.canSave, isFalse);
      expect(c.busy, isFalse);
      expect(records.values, isEmpty);
    },
  );

  test('reentrant Stop during failure cleanup cancels only once', () async {
    final host = PublicClient();
    final controller = publicController(host, PublicRecords());
    addTearDown(controller.dispose);
    final cleanup = Completer<void>();
    final entered = Completer<void>();
    host.read = (_) => Future.error(StateError('fixture'));
    String? failure;
    host.stop = () {
      if (!entered.isCompleted) {
        failure = controller.error;
        entered.complete();
        unawaited(controller.cancel());
      }
      return cleanup.future;
    };
    final work = controller.inspect(preparePublic(controller), confirmed: true);
    await entered.future;
    try {
      expect(failure, isNotNull);
      expect(controller.error, failure);
      expect(controller.busy, isTrue);
      expect(controller.stopping, isTrue);
      expect(controller.stopAction, isNull);
      expect(host.cancelled, 1);
    } finally {
      cleanup.complete();
      await work;
    }
    expect(controller.busy, isFalse);
    expect(controller.stopping, isFalse);
    expect(controller.cleanupUncertain, isFalse);
    host.read = null;
    await controller.inspect(preparePublic(controller), confirmed: true);
    expect(controller.observation, isNotNull);
  });

  for (final dispose in [false, true]) {
    test(
      'final workspace read respects ${dispose ? 'disposal' : 'input withdrawal'}',
      () async {
        final records = _WithdrawingRecords();
        final c = publicController(PublicClient(), records);
        addTearDown(c.dispose);
        await c.inspect(preparePublic(c), confirmed: true);
        final before = Map.of(records.values);
        records.beforeAuthorize = () async {
          records.afterRead = dispose ? c.dispose : c.inputsChanged;
        };
        await c.save();
        expect(records.values, before);
        expect(c.historical, isNull);
        expect(c.canSave, isFalse);
      },
    );
  }

  for (final afterReply in [false, true]) {
    test(
      'input withdrawal during workspace verification ${afterReply ? 'after reply' : 'before dispatch'}',
      () async {
        final client = PublicClient(), records = _WithdrawingRecords();
        final c = publicController(client, records);
        addTearDown(c.dispose);
        final request = preparePublic(c);
        if (afterReply) {
          client.read = (request) async {
            records.afterRead = c.inputsChanged;
            return publicObservation(request);
          };
        } else {
          records.afterRead = c.inputsChanged;
        }
        await c.inspect(request, confirmed: true);
        expect(client.requests, hasLength(afterReply ? 1 : 0));
        expect(c.observation, isNull);
        expect(c.canSave, isFalse);
        expect(c.busy, isFalse);
        expect(records.values, hasLength(1));
      },
    );
  }

  test(
    'a queued Save cannot transfer to the same reading under a new review',
    () async {
      final client = PublicClient(), records = PublicRecords();
      final c = publicController(client, records);
      addTearDown(c.dispose);
      final observed = publicObservation();
      client.read = (_) async => observed;
      await c.inspect(preparePublic(c), confirmed: true);
      final delayed = c.save;
      await c.inspect(preparePublic(c), confirmed: true);
      expect(c.observation, same(observed));
      await delayed();
      expect(c.historical, isNull);
      expect(c.canSave, isTrue);
      expect(records.values, hasLength(1));
      await c.save();
      expect(c.historical!.observation, same(observed));
      expect(client.requests, hasLength(2));
    },
  );

  test('a concurrent branch selection survives a queued Save', () async {
    final client = PublicClient(), records = PublicRecords();
    final c = publicController(client, records);
    addTearDown(c.dispose);
    await c.inspect(preparePublic(c), confirmed: true);
    final delayed = c.save;
    final key = PublicGitRefSelectionStore.key(c.root);
    records.values[key] = publicSelection().encode();
    final before = Map.of(records.values);
    await delayed();
    expect(records.values, before);
    expect(c.historical, isNull);
    expect(c.error, isNotNull);
    records.values.remove(key);
    await delayed();
    expect(records.values.containsKey(key), isFalse);
    expect(c.canSave, isFalse);
    expect(client.requests, hasLength(1));
  });
  test(
    'view/reopen/cancel read no provider and only explicit save persists',
    () async {
      final h = PublicClient(),
          r = PublicRecords(),
          c = publicController(h, PublicRecords());
      c.dispose();
      final value = publicController(h, r);
      expect(h.requests, isEmpty);
      await value.inspect(preparePublic(value), confirmed: false);
      expect(h.requests, isEmpty);
      await value.inspect(preparePublic(value), confirmed: true);
      expect(r.values.length, 1);
      await value.save();
      expect(value.historical, isNotNull);
      final reopened = publicController(PublicClient(), r);
      expect(reopened.historical!.observation.commit, 'a' * 40);
      expect(reopened.observation, isNull);
      value.dispose();
      reopened.dispose();
    },
  );
  test(
    'edited or disposed consent and reentrant busy disposal prevent dispatch',
    () async {
      for (final mode in ['edit', 'dispose', 'listener']) {
        final h = PublicClient(), c = publicController(h, PublicRecords());
        final q = preparePublic(c);
        if (mode == 'edit') c.inputsChanged();
        if (mode == 'dispose') c.dispose();
        if (mode == 'listener') {
          c.addListener(() {
            if (c.busy) c.dispose();
          });
        }
        await c.inspect(q, confirmed: true);
        expect(h.requests, isEmpty);
        c.dispose();
      }
    },
  );
  test(
    'Stop discards late response and uncertain cleanup blocks reuse',
    () async {
      final h = PublicClient(), c = publicController(h, PublicRecords());
      final reply = Completer<PublicGitRefObservation>();
      h.read = (_) => reply.future;
      h.stop = () => Future.error(StateError('PRIVATE'));
      final work = c.inspect(preparePublic(c), confirmed: true);
      await c.cancel();
      reply.complete(publicObservation());
      await work;
      expect(c.observation, isNull);
      expect(c.cleanupUncertain, isTrue);
      expect(c.error, isNot(contains('PRIVATE')));
      expect(c.prepare(owner: 'a', repository: 'b', branch: 'main'), isNull);
      c.dispose();
    },
  );
  test(
    'save failure retains reviewed reading for explicit retry without network',
    () async {
      final h = PublicClient(), r = PublicRecords(), c = publicController(h, r);
      await c.inspect(preparePublic(c), confirmed: true);
      final reading = c.observation;
      r.fail = true;
      await c.save();
      expect(c.observation, same(reading));
      expect(c.canSave, isTrue);
      expect(c.historical, isNull);
      expect(c.error, isNot(contains('PRIVATE')));
      r.fail = false;
      await c.save();
      expect(h.requests, hasLength(1));
      expect(c.historical, isNotNull);
      c.dispose();
    },
  );
  test(
    'late atomic authorization after Stop or disposal preserves prior records',
    () async {
      for (final dispose in [false, true]) {
        final h = PublicClient(),
            r = PublicRecords(),
            c = publicController(h, r);
        await c.inspect(preparePublic(c), confirmed: true);
        final gate = Completer<void>();
        r.beforeAuthorize = () => gate.future;
        final before = Map.of(r.values);
        final work = c.save();
        if (dispose) {
          c.dispose();
        } else {
          await c.cancel();
        }
        gate.complete();
        await work;
        expect(r.values, before);
        c.dispose();
      }
    },
  );
}
