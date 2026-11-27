// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import 'services/studio_database.dart';

import 'services/studio_store.dart';
import 'views/studio_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final store = StudioStore(await StudioDatabase.open());
    final projects = store.load();
    runApp(StudioApp(store: store, initialProjects: projects));
  } catch (_) {
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Text(
              'Unable to load saved records. Your data has not been overwritten. Check local storage access, then reopen ASG to retry.',
            ),
          ),
        ),
      ),
    );
  }
}
