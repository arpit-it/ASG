// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/saved_html_starter.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int commits = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    throw StateError('Unexpected legacy write');
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Conflict');
    }
    authorize();
    values.addAll(updates);
  }
}

void main() {
  final starter = SavedHtmlStarter(
    directory: '/supplied/starter',
    input: HtmlSiteInput(
      title: 'Example',
      description: 'Synthetic saved export',
    ),
  );
  final addition = SavedHtmlStarter(
    directory: '/supplied/second',
    input: HtmlSiteInput(
      title: 'Second',
      description: 'Synthetic second export',
    ),
  );
  final members = [
    'schemaVersion',
    'adapterId',
    'runnerVersion',
    'directory',
    'title',
    'description',
    r'dir\u0065ctory',
  ];
  for (final member in members) {
    for (final save in [false, true]) {
      test(
        'duplicate $member refuses ${save ? 'save' : 'load'} and preserves bytes',
        () async {
          final records = Records();
          final raw =
              '[${jsonEncode(starter.toJson()).replaceFirst('{', '{"$member":"PRIVATE_conflict",')}]';
          records.values[HtmlStarterStore.key] = raw;
          final before = Map.of(records.values);
          final store = HtmlStarterStore(records);
          if (save) {
            await expectLater(store.save(addition), throwsFormatException);
          } else {
            expect(store.load, throwsFormatException);
          }
          expect(records.values, before);
          expect(records.commits, 0);
        },
      );
    }
  }
  test(
    'valid existing library and distinct explicit save retain compatibility',
    () async {
      final records = Records();
      records.values[HtmlStarterStore.key] = jsonEncode([starter.toJson()]);
      final store = HtmlStarterStore(records);
      expect(store.load().single.toJson(), starter.toJson());
      await store.save(addition);
      expect(store.load().map((s) => s.toJson()).toList(), [
        starter.toJson(),
        addition.toJson(),
      ]);
      expect(records.values['unrelated'], 'retained');
      expect(records.commits, 1);
    },
  );
}
