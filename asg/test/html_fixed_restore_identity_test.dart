// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/html_project_controller.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/saved_html_starter.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/html/html_project_store.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    throw StateError('Unexpected write');
  }
}

StudioProject project(
  String id,
  String type, {
  String location = '/supplied/html',
}) => StudioProject(
  id: id,
  name: id,
  description: 'Example',
  type: type,
  platforms: const ['Web'],
  location: location,
);

void main() {
  for (final otherType in ['HTML', 'Flutter']) {
    for (final action in ['resolve', 'controller']) {
      test('duplicate destination with $otherType refuses $action', () {
        final records = Records();
        final original = project('original', 'HTML');
        final starter = SavedHtmlStarter(
          directory: original.location,
          input: HtmlSiteInput(title: 'Original', description: 'Example'),
        );
        records.values[HtmlProjectStore.projectsKey] = jsonEncode([
          original.toJson(),
          project('other', otherType).toJson(),
        ]);
        records.values[HtmlStarterStore.key] = jsonEncode([starter.toJson()]);
        final before = Map.of(records.values);
        final store = HtmlProjectStore(records);
        if (action == 'resolve') {
          expect(() => store.resolve(original), throwsStateError);
        } else {
          final controller = HtmlProjectController(store, original);
          addTearDown(controller.dispose);
          expect(controller.starter, isNull);
          expect(controller.reviewed, isNull);
          expect(controller.error, isNotNull);
        }
        expect(records.values, before);
        expect(records.writes, 0);
      });
    }
  }
  test('unique fixed project restores original inputs without writes', () {
    final records = Records();
    final original = project('original', 'HTML');
    final starter = SavedHtmlStarter(
      directory: original.location,
      input: HtmlSiteInput(title: 'Original', description: 'Example'),
    );
    records.values[HtmlProjectStore.projectsKey] = jsonEncode([
      original.toJson(),
      project('unrelated', 'Flutter', location: '/supplied/other').toJson(),
    ]);
    records.values[HtmlStarterStore.key] = jsonEncode([starter.toJson()]);
    final before = Map.of(records.values);
    final store = HtmlProjectStore(records);
    expect(store.resolve(original).toJson(), starter.toJson());
    final controller = HtmlProjectController(store, original);
    addTearDown(controller.dispose);
    expect(controller.starter?.toJson(), starter.toJson());
    expect(controller.error, isNull);
    expect(records.values, before);
    expect(records.writes, 0);
  });
}
