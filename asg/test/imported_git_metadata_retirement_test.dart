// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_git_metadata_controller.dart';
import 'package:asg/models/git_head_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/git_metadata_host.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected write');
}

class Setup extends RuntimeSetupStore {
  Setup(super.records);
  @override
  RuntimeSetup load() => const RuntimeSetup(python: '/supplied/python');
}

GitHeadObservation observation() => GitHeadObservation.parse(
  jsonEncode({
    'version': 1,
    'layout': 'direct-dotgit-files',
    'scope': 'literal-file-declarations',
    'status': 'observed',
    'head_form': 'symbolic',
    'declared_ref': 'refs/heads/main',
    'declared_oid': 'a' * 40,
    'oid_source': 'loose_ref',
    'reason': null,
    'git_state_verified': false,
    'working_tree': 'unknown',
    'ahead_behind': 'unknown',
    'conflict': 'unknown',
  }),
);

class Host implements GitMetadataHost {
  int reads = 0, disposals = 0;
  void Function()? onDispose;
  final gate = Completer<GitHeadObservation>();
  @override
  bool get supported => true;
  @override
  Future<GitHeadObservation> inspect(GitMetadataReadRequest request) {
    reads++;
    return gate.future;
  }

  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() {
    disposals++;
    onDispose?.call();
    return Future.value();
  }
}

void main() {
  for (final phase in ['confirmation', 'busy', 'success', 'failure']) {
    test(
      '$phase notification retirement disposes original host once',
      () async {
        final errors = <FlutterErrorDetails>[];
        final previous = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = previous);
        final records = Records();
        final before = Map.of(records.values);
        final host = Host();
        final c = ImportedGitMetadataController(
          root: '/supplied/root',
          host: host,
          setupStore: Setup(records),
        );
        if (phase == 'confirmation') {
          c.addListener(c.dispose);
          c.prepare();
        } else {
          final request = c.prepare()!;
          c.addListener(() {
            if (phase == 'busy' ? c.busy : !c.busy) c.dispose();
          });
          final work = c.inspect(request, confirmed: true);
          if (phase == 'failure') {
            host.gate.completeError(StateError('PRIVATE'));
          } else {
            host.gate.complete(observation());
          }
          await work;
        }
        await Future<void>.delayed(Duration.zero);
        expect(host.disposals, 1);
        expect(errors, isEmpty);
        expect(c.isDisposed, isTrue);
        expect(records.values, before);
        if (phase == 'busy' || phase == 'confirmation') {
          expect(host.reads, 0);
          expect(c.observation, isNull);
        }
        c.dispose();
        expect(host.disposals, 1);
      },
    );
  }
  test(
    'reentrant throwing cleanup retires once and swallows original failure',
    () async {
      final records = Records();
      final host = Host();
      final c = ImportedGitMetadataController(
        root: '/supplied/root',
        host: host,
        setupStore: Setup(records),
      );
      host.onDispose = () {
        c.dispose();
        throw StateError('PRIVATE');
      };
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(host.disposals, 1);
      expect(c.isDisposed, isTrue);
      c.dispose();
      expect(host.disposals, 1);
    },
  );
  for (final fails in [false, true]) {
    test(
      'already admitted late ${fails ? 'failure' : 'success'} cannot adopt after retirement',
      () async {
        final records = Records();
        final before = Map.of(records.values);
        final host = Host();
        final c = ImportedGitMetadataController(
          root: '/supplied/root',
          host: host,
          setupStore: Setup(records),
        );
        final request = c.prepare()!;
        final work = c.inspect(request, confirmed: true);
        expect(host.reads, 1);
        c.dispose();
        if (fails) {
          host.gate.completeError(StateError('PRIVATE'));
        } else {
          host.gate.complete(observation());
        }
        await work;
        expect(c.observation, isNull);
        expect(host.disposals, 1);
        expect(records.values, before);
      },
    );
  }
}
