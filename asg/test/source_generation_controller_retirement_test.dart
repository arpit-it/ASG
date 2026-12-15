// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryRecords implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class SuppliedHost implements GenerationHost {
  int starts = 0, stops = 0, opens = 0, disposals = 0, unexpected = 0;
  Completer<Uri>? starting;
  Completer<void>? stopping;
  String? failure;
  void Function()? onDispose;
  @override
  bool get supported => true;
  @override
  Future<Uri> startPreview(GeneratedProject value) async {
    starts++;
    return starting?.future ?? Uri.parse('http://127.0.0.1:123/supplied/');
  }

  @override
  Future<void> stopPreview() async {
    stops++;
    await stopping?.future;
  }

  @override
  Future<void> openPreview(Uri uri) async {
    opens++;
  }

  @override
  Future<void> dispose() {
    disposals++;
    onDispose?.call();
    if (failure == 'sync') throw StateError('supplied cleanup failure');
    if (failure == 'async') {
      return Future.error(StateError('supplied cleanup failure'));
    }
    return Future.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected generation operation');
  }
}

class SuppliedPicker extends FolderPicker {
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<String?> pick() async {
    calls++;
    return '/supplied';
  }
}

const project = StudioProject(
  id: 'working',
  name: 'Working',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
const definition = AppDefinition(
  title: 'Working',
  theme: 'green',
  elements: [
    AppElement(id: 'heading', kind: ElementKind.heading, label: 'Working'),
  ],
);
({
  SourceGenerationController controller,
  MemoryRecords records,
  SuppliedHost host,
})
owner() {
  final records = MemoryRecords(), host = SuppliedHost();
  records.values['studio.generation.v1.working'] = jsonEncode(
    GeneratedProject(
      directory: '/supplied',
      sdk: '/supplied-sdk',
      python: 'python3',
      sources: {'lib/main.dart': 'a' * 64},
    ).toJson(),
  );
  GeneratedProject.fromJson(
    jsonDecode(records.values['studio.generation.v1.working']!)
        as Map<String, dynamic>,
  );
  final result = (
    controller: SourceGenerationController(
      project: project,
      definition: definition,
      store: SourceGenerationStore(records),
      host: host,
      createRollbackHost: () => throw StateError('unexpected rollback factory'),
    ),
    records: records,
    host: host,
  );
  if (!result.controller.available) {
    throw StateError(result.controller.error ?? 'unavailable fixture');
  }
  return result;
}

Future<void> capture(
  Future<void> Function(List<FlutterErrorDetails>) body,
) async {
  final errors = <FlutterErrorDetails>[], previous = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body(errors);
  } finally {
    FlutterError.onError = previous;
  }
}

void main() {
  test(
    'picker busy retirement cleans original host without picker or writes',
    () async {
      final f = owner(),
          picker = SuppliedPicker(),
          before = Map.of(f.records.values);
      await capture((errors) async {
        f.controller.addListener(f.controller.dispose);
        expect(await f.controller.chooseDirectory(picker), isNull);
        expect((errors.length, f.host.disposals), (0, 1));
        expect(picker.calls, 0);
        expect(f.records.values, before);
        f.controller.dispose();
        expect(f.host.disposals, 1);
      });
    },
  );
  for (final finalNotification in [false, true]) {
    test(
      'preview ${finalNotification ? 'final' : 'busy'} retirement cleans original host',
      () async {
        final f = owner(), before = Map.of(f.records.values);
        await capture((errors) async {
          f.controller.addListener(() {
            if (!finalNotification || !f.controller.busy) {
              f.controller.dispose();
            }
          });
          await f.controller.startPreview();
          expect((errors.length, f.host.disposals), (0, 1));
          expect(f.host.starts, finalNotification ? 1 : 0);
          await f.controller.openPreview();
          expect(f.host.opens, 0);
          expect(f.records.values, before);
          f.controller.dispose();
        });
      },
    );
  }
  test(
    'Stop notification retirement retains original pending cleanup',
    () async {
      final f = owner(), before = Map.of(f.records.values);
      await f.controller.startPreview();
      f.host.stopping = Completer<void>();
      await capture((errors) async {
        f.controller.addListener(f.controller.dispose);
        final pending = f.controller.stopPreview();
        expect((errors.length, f.host.disposals), (0, 1));
        expect(f.host.stops, 1);
        f.host.stopping!.complete();
        await pending;
        expect(f.records.values, before);
        f.controller.dispose();
        expect(f.host.disposals, 1);
      });
    },
  );
  test(
    'held original preview result closes after retirement without adoption',
    () async {
      final f = owner(), before = Map.of(f.records.values);
      f.host.starting = Completer<Uri>();
      final pending = f.controller.startPreview();
      f.controller.dispose();
      expect(f.host.disposals, 1);
      f.host.starting!.complete(Uri.parse('http://127.0.0.1:123/late/'));
      await pending;
      expect(f.host.stops, 1);
      expect(f.controller.preview, isNull);
      await f.controller.openPreview();
      expect(f.host.opens, 0);
      expect(f.records.values, before);
    },
  );
  for (final failure in ['none', 'sync', 'async']) {
    test(
      'notification cleanup isolates $failure and reentry exactly once',
      () async {
        final f = owner(), before = Map.of(f.records.values);
        f.host.failure = failure;
        f.host.onDispose = () {
          f.controller.dispose();
          unawaited(f.controller.startPreview());
        };
        await capture((errors) async {
          f.controller.addListener(f.controller.dispose);
          await f.controller.chooseDirectory(SuppliedPicker());
          await Future<void>.delayed(Duration.zero);
          expect((errors.length, f.host.disposals), (0, 1));
          expect(f.host.starts, 0);
          expect(f.host.unexpected, 0);
          expect(f.records.values, before);
          f.controller.dispose();
          expect(f.host.disposals, 1);
        });
      },
    );
  }
}
