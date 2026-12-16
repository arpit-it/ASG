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
void main() {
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
