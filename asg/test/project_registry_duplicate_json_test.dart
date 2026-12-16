// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/project.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/saved_html_starter.dart';
import 'package:asg/services/html/html_project_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int commits = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected legacy write');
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

const html = StudioProject(
  id: 'html-old',
  name: 'HTML',
  description: 'Example',
  type: 'HTML',
  platforms: ['Web'],
  location: '/supplied/old',
);
const flutter = StudioProject(
  id: 'flutter-new',
  name: 'Flutter',
  description: 'Example',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
void main() {
  for (final member in [
    'id',
    'name',
    'description',
    'type',
    'platforms',
    'location',
    r't\u0079pe',
  ]) {
    for (final action in ['load', 'append', 'register']) {
      test('ambiguous $member refuses $action and preserves registry', () async {
        final records = Records();
        records.values[HtmlProjectStore.projectsKey] =
            '[${jsonEncode(html.toJson()).replaceFirst('{', '{"$member":"PRIVATE_conflict",')}]';
        final before = Map.of(records.values);
        final store = StudioStore(records);
        if (action == 'load') {
          expect(store.load, throwsFormatException);
        } else if (action == 'append') {
          await expectLater(store.append(flutter), throwsFormatException);
        } else {
          await expectLater(
            HtmlProjectStore(records).register(
              SavedHtmlStarter(
                directory: '/supplied/new',
                input: HtmlSiteInput(title: 'New', description: 'Example'),
              ),
              authorize: () {},
            ),
            throwsFormatException,
          );
        }
        expect(records.values, before);
        expect(records.commits, 0);
      });
    }
  }
  test(
    'valid mixed registry and distinct explicit append retain compatibility',
    () async {
      final records = Records();
      records.values[HtmlProjectStore.projectsKey] = jsonEncode([
        html.toJson(),
      ]);
      final store = StudioStore(records);
      expect(store.load().single.toJson(), html.toJson());
      final result = await store.append(flutter);
      expect(result.map((p) => p.toJson()).toList(), [
        html.toJson(),
        flutter.toJson(),
      ]);
      expect(store.load().map((p) => p.toJson()).toList(), [
        html.toJson(),
        flutter.toJson(),
      ]);
      expect(records.commits, 1);
      expect(records.values['unrelated'], 'retained');
    },
  );
}
