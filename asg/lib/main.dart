// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import 'controllers/runtime_recovery_controller.dart';
import 'services/runtime_recovery_stub.dart'
    if (dart.library.io) 'services/runtime_recovery_native.dart';
import 'services/runtime_host_factory.dart';
import 'services/model_settings_store.dart';
import 'services/local_model.dart';

import 'services/studio_database.dart';

import 'services/studio_store.dart';
import 'views/studio_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final store = StudioStore(await StudioDatabase.open());
    final projects = store.load();
    final recovery = createRuntimeRecovery();
    if (recovery != null) {
      final controller = RuntimeRecoveryController(
        host: createRuntimeHost(),
        settings: ModelSettingsStore(store.records),
        recovery: recovery,
      );
      RuntimeRecoveryController.instance = controller;
      LocalModelProvider.admission = (
        permits: controller.permits,
        canDispatch: controller.canDispatch,
      );
      controller.initialize();
    }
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
