// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/record_storage.dart';
import 'package:http/http.dart' as http;

import 'initial_request_live_readiness.dart';

const liveModelId = requiredLiveModelId;

/// All opt-in callers must verify the fixed bridge before changing settings.
Future<void> selectLiveModel(
  RecordStorage records, {
  http.Client Function()? createMetadataClient,
}) async {
  await checkSourceRequestLiveReadiness(
    createClient: createMetadataClient,
    timeout: const Duration(seconds: 3),
  );
  await ModelSettingsStore(records).save(
    const LocalModelConfig(
      baseUrl: 'http://127.0.0.1:8765/v1',
      model: liveModelId,
    ),
  );
}

class LiveResponseModelProvider extends LocalModelProvider {
  LiveResponseModelProvider(
    super.config, {
    required super.maxTokens,
    super.checkpointChat,
    super.client,
    super.idleTimeout,
    super.totalTimeout,
  });

  String? responseModelBeforeCleanup;

  @override
  Future<void> cancel() async {
    responseModelBeforeCleanup ??= completedResponseModel;
    await super.cancel();
  }
}
