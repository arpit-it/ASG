// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/project_inspection_controller.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/models/project_metadata_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/project_metadata_host.dart';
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

class Picker extends FolderPicker {
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<String?> pick() async {
    calls++;
    return '/supplied/root';
  }
}

ProjectMetadataObservation observation() => ProjectMetadataObservation.parse(
  jsonEncode({
    'version': 1,
    'scope': 'project-metadata-files',
    'status': 'observed',
    'reason': null,
    'manifest_base64': base64Encode(
      utf8.encode(
        'name: supplied\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\ndependencies:\n  flutter:\n    sdk: flutter\n',
      ),
    ),
    'included_runners': ['web'],
    'main_present': true,
    'source_verified': false,
  }),
);

class Host implements ProjectMetadataHost {
  int reads = 0, disposals = 0;
  void Function()? onDispose;
  final gate = Completer<ProjectMetadataObservation>();
  @override
  bool get supported => true;
  @override
  Future<ProjectMetadataObservation> inspect(
    ProjectMetadataReadRequest request,
  ) {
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
        final c = ProjectInspectionController(
          picker: Picker(),
          host: host,
          setupStore: Setup(records),
        );
        c.addListener(() {
          if (phase == 'busy'
              ? c.busy
              : phase == 'confirmation'
              ? c.confirming
              : !c.busy) {
            c.dispose();
          }
        });
        final work = c.chooseFolder(confirm: (_) async => true);
        await Future<void>.delayed(Duration.zero);
        if (phase == 'failure') {
          host.gate.completeError(StateError('PRIVATE'));
        } else {
          host.gate.complete(observation());
        }
        await work;
        await Future<void>.delayed(Duration.zero);
        expect(host.disposals, 1);
        expect(errors, isEmpty);
        expect(c.isDisposed, isTrue);
        expect(records.values, before);
        if (phase == 'busy' || phase == 'confirmation') {
          expect(host.reads, 0);
          expect(c.findings, isNull);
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
      final c = ProjectInspectionController(
        picker: Picker(),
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
      'already admitted late $fails read cannot adopt after retirement',
      () async {
        final records = Records();
        final before = Map.of(records.values);
        final host = Host();
        final c = ProjectInspectionController(
          picker: Picker(),
          host: host,
          setupStore: Setup(records),
        );
        final work = c.chooseFolder(confirm: (_) async => true);
        await Future<void>.delayed(Duration.zero);
        expect(host.reads, 1);
        c.dispose();
        if (fails) {
          host.gate.completeError(StateError('PRIVATE'));
        } else {
          host.gate.complete(observation());
        }
        await work;
        expect(c.findings, isNull);
        expect(host.disposals, 1);
        expect(records.values, before);
      },
    );
  }
}
