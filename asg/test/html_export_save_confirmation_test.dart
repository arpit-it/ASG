// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/html_export_controller.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/html/html_source_export.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/services/html/html_project_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  final durable = <String, String>{'unrelated': 'retained'};
  final cache = <String, String>{'unrelated': 'retained'};
  bool stale = false;
  int commits = 0;
  Map<String, String>? lastUpdate;
  @override
  String? getString(String key) => cache[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected legacy write');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('Conflict');
    }
    authorize();
    commits++;
    lastUpdate = Map.of(updates);
    durable.addAll(updates);
    if (!stale) cache.addAll(updates);
    throw StateError('PRIVATE_ACK_FAILURE');
  }
}

class Picker extends FolderPicker {
  @override
  bool get supported => true;
  @override
  Future<String?> pick() async => '/supplied';
}

class Exporter implements HtmlSourceExport {
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<String> export({
    required HtmlExportRequest request,
    required HtmlExportRequest? confirmedRequest,
    required void Function() authorizeWrite,
  }) async {
    expect(request, same(confirmedRequest));
    authorizeWrite();
    calls++;
    return '/supplied/site';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final register in [false, true]) {
    for (final stale in [false, true]) {
      test(
        '${register ? 'register' : 'save'} unconfirmed metadata stale=$stale',
        () async {
          final records = Records()..stale = stale;
          final exporter = Exporter();
          final controller = HtmlExportController(
            exporter: exporter,
            starterStore: HtmlStarterStore(records),
            folderPicker: Picker(),
          );
          try {
            controller.edit(
              title: 'Example',
              description: 'Synthetic export',
              folder: 'site',
            );
            await controller.pickParent();
            controller.prepareReview();
            await controller.confirm(controller.review!);
            expect(exporter.calls, 1);
            expect(records.commits, 0);
            final before = Map.of(records.durable);
            if (register) {
              await controller.registerProject();
            } else {
              await controller.saveStarter();
            }
            final error = register
                ? controller.registrationError
                : controller.saveError;
            expect(error, contains('could not be confirmed'));
            expect(error, contains('may already have been saved'));
            expect(error, contains('before closing'));
            expect(error, contains('do not export again'));
            expect(error, isNot(contains('PRIVATE')));
            expect(records.commits, 1);
            expect(records.durable, {...before, ...records.lastUpdate!});
            expect(
              records.lastUpdate!.keys.toSet(),
              register
                  ? {HtmlStarterStore.key, HtmlProjectStore.projectsKey}
                  : {HtmlStarterStore.key},
            );
            expect(records.cache, stale ? before : records.durable);
            expect(controller.saved, isFalse);
            expect(controller.registeredProject, isNull);
            expect(controller.exportedDirectory, '/supplied/site');
            expect(controller.title, 'Example');
            expect(exporter.calls, 1);
            final fresh = Records()..cache.addAll(records.durable);
            expect(
              HtmlStarterStore(fresh).load().single.directory,
              '/supplied/site',
            );
            if (register) {
              expect(
                StudioStore(fresh).load().single.location,
                '/supplied/site',
              );
            }
            expect(fresh.commits, 0);
          } finally {
            controller.dispose();
          }
        },
      );
    }
  }
}
