// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/structured_proposal_json.dart';
import 'package:http/http.dart' as http;

const requiredLiveModelId = 'Qwen3.8-27B-4bit';

bool _inventoryRefused(Map<String, Object?> value) =>
    value['error'] != null ||
    value['code'] == 'request_token_limit' ||
    (value.containsKey('status') && value['status'] != 'ready');

/// Checks the owner's fixed bridge, server identity and advertised budgets.
/// This neither authenticates weights nor proves a later response's model ID.
void requireSourceRequestLiveReadiness(Object? health, Object? inventory) {
  if (health is! Map<String, Object?> ||
      health['error'] != null ||
      health['code'] == 'request_token_limit' ||
      health['status'] != 'ready' ||
      health['phase'] != 'idle' ||
      health['backend'] != 'mlx' ||
      health['device'] != 'metal' ||
      health['model'] != requiredLiveModelId ||
      health['streaming'] != true) {
    throw StateError('Source-request live runtime is not ready on MLX/Metal.');
  }
  if (inventory is! Map<String, Object?> || _inventoryRefused(inventory)) {
    throw StateError('Source-request live model inventory is invalid.');
  }
  final data = inventory['data'];
  if (data is! List || data.length != 1) {
    throw StateError('Expected the single configured live model.');
  }
  final entry = data.single;
  if (entry is! Map<String, Object?> || entry['id'] != requiredLiveModelId) {
    throw StateError('Source-request live model identity does not match.');
  }
  if (_inventoryRefused(entry)) {
    throw StateError('The selected live model is unavailable.');
  }
  final limits = entry['asg_request_limits'];
  if (limits is! Map<String, Object?> ||
      limits['schema_version'] is! int ||
      limits['schema_version'] != 1 ||
      limits['max_input_tokens'] is! int ||
      limits['max_input_tokens'] != 4096 ||
      limits['max_output_tokens'] is! int ||
      limits['max_output_tokens'] != 4096) {
    throw StateError('Source-request live source budget is not verified.');
  }
}

/// Reads only the owner's fixed bridge routes. No redirect, retry or inference.
/// The client created here is always closed, including timeout/parser failures.
Future<void> checkSourceRequestLiveReadiness({
  http.Client Function()? createClient,
  Duration timeout = const Duration(seconds: 5),
}) async {
  if (timeout <= Duration.zero) throw ArgumentError.value(timeout, 'timeout');
  final client = (createClient ?? http.Client.new)();
  Future<Object?> read(String path) async {
    final request = http.Request('GET', Uri.parse('http://127.0.0.1:8765$path'))
      ..followRedirects = false;
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw StateError('Live readiness endpoint refused the check.');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 16384) {
        throw StateError(
          'Live readiness reply exceeds the bounded metadata size.',
        );
      }
      bytes.addAll(chunk);
    }
    try {
      final raw = utf8.decode(bytes);
      rejectDuplicateJsonMembers(raw);
      return jsonDecode(raw);
    } catch (_) {
      throw const FormatException('Invalid source readiness metadata.');
    }
  }

  try {
    final health = await read('/health').timeout(timeout);
    final inventory = await read('/v1/models').timeout(timeout);
    requireSourceRequestLiveReadiness(health, inventory);
  } finally {
    client.close();
  }
}

/// Retains the existing initial-request harness API with the same strict guard.
void requireInitialRequestLiveReadiness(Object? health, Object? inventory) =>
    requireSourceRequestLiveReadiness(health, inventory);

/// Compatibility entry point; shares the fixed routes, limits and client cleanup.
Future<void> checkInitialRequestLiveReadiness({
  http.Client Function()? createClient,
  Duration timeout = const Duration(seconds: 5),
}) => checkSourceRequestLiveReadiness(
  createClient: createClient,
  timeout: timeout,
);
