// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/portable_archive_controller.dart';
import 'package:asg/models/portable_project_archive.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/archive_file_service.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int commits = 0;
  Map<String, String>? updates;
  Completer<void>? entered, gate;
  bool fail = false, lostAck = false;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Use CAS');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    this.updates = Map.of(updates);
    entered?.complete();
    await gate?.future;
    if (fail || expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Private storage failure');
    }
    authorize();
    values.addAll(updates);
    if (lostAck) throw StateError('Private acknowledgment loss');
  }
}

String archive() => PortableProjectArchive(
  requirements: RequirementsBoard(),
  messages: const [],
).encode();

class SuppliedFiles extends ArchiveFileService {
  int picks = 0, exports = 0;
  Completer<String?>? pick;
  Completer<bool>? exporting;
  @override
  Future<String?> pickImport() async {
    picks++;
    return pick == null ? archive() : await pick!.future;
  }

  @override
  Future<bool> export(String encoded) async {
    exports++;
    PortableProjectArchive.decode(encoded);
    return exporting == null ? true : await exporting!.future;
  }
}

void main() {
  for (final export in [false, true]) {
    for (final finalNotification in [false, true]) {
      test(
        '${export ? 'export' : 'pick'} ${finalNotification ? 'final' : 'busy'} notification retirement is safe',
        () async {
          final records = MemoryRecords(), files = SuppliedFiles();
          final c = PortableArchiveController('project', records, files: files);
          if (export) await c.prepareExport();
          final before = Map.of(records.values), preview = c.exportPreview;
          final errors = <FlutterErrorDetails>[];
          final previousHandler = FlutterError.onError;
          var retired = false;
          FlutterError.onError = errors.add;
          try {
            c.addListener(() {
              if (!retired && (finalNotification ? !c.busy : c.busy)) {
                retired = true;
                c.dispose();
                c.dispose(); // Reentrant retirement is idempotent.
                unawaited(c.pickImport());
              }
            });
            if (export) {
              await c.exportFile();
            } else {
              await c.pickImport();
            }
            expect(
              {
                'frameworkErrors': errors.length,
                'picks': files.picks,
                'exports': files.exports,
              },
              {
                'frameworkErrors': 0,
                'picks': !export && finalNotification ? 1 : 0,
                'exports': export && finalNotification ? 1 : 0,
              },
            );
            expect(retired, true);
            expect(records.values, before);
            expect(records.commits, 0);
            if (export) expect(c.exportPreview, same(preview));
            if (finalNotification && !export) {
              expect(c.importContents, archive());
            }
            final picks = files.picks, exports = files.exports;
            await c.pickImport();
            await c.exportFile();
            expect(files.picks, picks);
            expect(files.exports, exports);
          } finally {
            FlutterError.onError = previousHandler;
            if (!retired) c.dispose();
          }
        },
      );
    }
  }
  test('admitted picker result after closure is not adopted', () async {
    final records = MemoryRecords(),
        files = SuppliedFiles()..pick = Completer<String?>();
    final c = PortableArchiveController('project', records, files: files);
    final before = Map.of(records.values);
    final pending = c.pickImport();
    c.dispose();
    final status = c.status;
    files.pick!.complete(archive());
    await pending;
    expect(files.picks, 1);
    expect(c.importPreview, isNull);
    expect(c.status, status);
    expect(records.values, before);
    expect(records.commits, 0);
  });
  for (final failure in [false, true]) {
    test(
      'admitted export ${failure ? 'failure' : 'completion'} after closure leaves closed status and records',
      () async {
        final records = MemoryRecords(),
            files = SuppliedFiles()..exporting = Completer<bool>();
        final c = PortableArchiveController('project', records, files: files);
        await c.prepareExport();
        final preview = c.exportContents, before = Map.of(records.values);
        final pending = c.exportFile();
        c.dispose();
        final status = c.status, error = c.error;
        if (failure) {
          files.exporting!.completeError(StateError('Private file error'));
        } else {
          files.exporting!.complete(true);
        }
        await pending;
        expect(files.exports, 1);
        expect(c.status, status);
        expect(c.error, error);
        expect(c.exportContents, preview);
        expect(records.values, before);
      },
    );
  }
  for (final outcome in ['success', 'failure', 'lost acknowledgment']) {
    test(
      'admitted atomic restore $outcome after closure retains truthful historical outcome',
      () async {
        final records = MemoryRecords(), files = SuppliedFiles();
        final c = PortableArchiveController('project', records, files: files);
        await c.pickImport();
        final preview = c.importPreview, before = Map.of(records.values);
        records.entered = Completer<void>();
        records.gate = Completer<void>();
        records.fail = outcome == 'failure';
        records.lostAck = outcome == 'lost acknowledgment';
        final pending = c.restoreWorkspace('restored', 'Restored');
        await records.entered!.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {
            if (!records.gate!.isCompleted) records.gate!.complete();
            c.dispose();
            throw StateError('Restore did not enter supplied CAS');
          },
        );
        c.dispose();
        final status = c.status, error = c.error;
        records.gate!.complete();
        await pending;
        expect(records.commits, 1);
        expect(
          records.values,
          outcome == 'failure' ? before : {...before, ...records.updates!},
        );
        expect(records.values['studio.planApproval.v1.restored'], isNull);
        expect(c.importPreview, same(preview));
        expect(c.status, status);
        expect(c.error, error);
        await c.restoreWorkspace('another', 'Ignored');
        expect(records.commits, 1);
      },
    );
  }
}
