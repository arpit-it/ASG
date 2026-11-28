// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'record_storage.dart';

import '../models/runtime_setup.dart';
import '../models/structured_proposal_json.dart';

class RuntimeSetupStore {
  RuntimeSetupStore(this.records);
  RuntimeSetupStore.fromPreferences(SharedPreferences preferences)
    : this(PreferenceRecords(preferences));
  final RecordStorage records;
  RuntimeSetup load() {
    final raw = records.getString('studio.runtimeSetup.v1');
    if (raw == null) return const RuntimeSetup();
    final value = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    return RuntimeSetup.fromJson(value as Map<String, dynamic>);
  }

  Future<void> save(RuntimeSetup setup) async {
    if (!await records.setString(
      'studio.runtimeSetup.v1',
      jsonEncode(setup.toJson()),
    )) {
      throw StateError('Runtime settings could not be saved.');
    }
  }
}
