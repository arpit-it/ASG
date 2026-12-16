// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/imported_advisory_history_controller.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int reads = 0;
  @override
  String? getString(String key) {
    reads++;
    return values[key];
  }

  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected write');
}

String saved() => jsonEncode({
  'version': 1,
  'root': '/history',
  'question': 'Explain',
  'contextDigest': 'a' * 64,
  'requestDigest': 'b' * 64,
  'endpoint': 'http://127.0.0.1:8765/v1/',
  'model': 'supplied-model',
  'responseModel': 'supplied-model',
  'outputTokens': 512,
  'answer': 'Retained answer',
  'recordedAt': '2026-11-23T20:00:00Z',
});
void main() {
  for (final failure in [false, true]) {
    test(
      '${failure ? 'error' : 'success'} notification retirement retains original saved answer and records',
      () {
        final records = Records();
        records.values[ImportedAdvisoryStore.key('/history')] = saved();
        final c = ImportedAdvisoryHistoryController(
          root: '/history',
          store: ImportedAdvisoryStore(records),
        );
        c.load();
        final previous = c.saved;
        if (failure) {
          records.values[ImportedAdvisoryStore.key('/history')] =
              'PRIVATE corrupt';
        }
        final before = Map.of(records.values);
        final errors = <FlutterErrorDetails>[];
        final handler = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = handler);
        c.addListener(c.dispose);
        c.load();
        expect(c.saved?.answer, 'Retained answer');
        if (failure) {
          expect(c.saved, same(previous));
          expect(c.error, contains('could not be loaded'));
          expect(c.error, isNot(contains('PRIVATE')));
        } else {
          expect(c.error, isNull);
        }
        expect(c.isDisposed, isTrue);
        expect(errors, isEmpty);
        final reads = records.reads;
        c.load();
        expect(records.reads, reads);
        expect(records.values, before);
        c.dispose();
        c.dispose();
      },
    );
  }
}
