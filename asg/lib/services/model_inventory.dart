// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/local_model_config.dart';
import '../models/structured_proposal_json.dart';
import '../models/advertised_request_limits.dart';

/// Read-only server assertion. Inventory membership never verifies loaded weights.
class ModelInventory {
  static const timeout = Duration(seconds: 3);
  static const maxBytes = 65536;

  static bool _validId(String id) =>
      id.isNotEmpty &&
      id.length <= 256 &&
      id.trim() == id &&
      // Runes combines valid pairs but leaves unpaired surrogates intact.
      !id.runes.any((r) => r < 32 || r == 127 || (r >= 0xd800 && r <= 0xdfff));

  static Future<bool> advertises(LocalModelConfig config) async {
    final client = http.Client();
    var found = false;
    try {
      await check(config, client: client, onVerified: () => found = true);
      return found;
    } finally {
      client.close();
    }
  }

  static Future<String> inspect(LocalModelConfig config) async {
    final client = http.Client();
    try {
      return await check(config, client: client);
    } finally {
      client.close();
    }
  }

  static Future<String> check(
    LocalModelConfig config, {
    required http.Client client,
    void Function()? onVerified,
  }) async {
    final abort = Completer<void>();
    StreamIterator<List<int>>? responseBody;
    try {
      config.validateChatLimit();
      final base = config.endpoint;
      if (!_validId(config.model)) throw const FormatException();
      return await (() async {
        final request = http.AbortableRequest(
          'GET',
          base.resolve('models'),
          abortTrigger: abort.future,
        )..followRedirects = false;
        final response = await client.send(request);
        final oversized = (response.contentLength ?? 0) > maxBytes;
        if (abort.isCompleted || response.statusCode != 200 || oversized) {
          // Discard without buffering, including late responses from clients
          // which ignored request abort. Cleanup cannot replace private guidance.
          _cancelInventoryResponse(() => response.stream.listen(null).cancel());
          if (!abort.isCompleted && response.statusCode == 200 && oversized) {
            throw const FormatException();
          }
          return 'Model inventory unavailable. Check the local server supports the models endpoint; no model was tested.';
        }
        final iterator = StreamIterator(response.stream);
        responseBody = iterator;
        final bytes = <int>[];
        while (await iterator.moveNext()) {
          final chunk = iterator.current;
          if (bytes.length + chunk.length > maxBytes) {
            throw const FormatException();
          }
          bytes.addAll(chunk);
        }
        final raw = utf8.decode(bytes);
        final body = jsonDecode(raw);
        rejectDuplicateJsonMembers(raw);
        if (body is! Map<String, dynamic> ||
            body['error'] != null ||
            body['code'] == 'request_token_limit' ||
            (body.containsKey('status') && body['status'] != 'ready') ||
            body['data'] is! List ||
            (body['data'] as List).length > 1000) {
          throw const FormatException();
        }
        final ids = <String>{};
        AdvertisedRequestLimits? selectedLimits;
        for (final entry in body['data'] as List) {
          if (entry is! Map<String, dynamic>) throw const FormatException();
          final id = entry['id'];
          if (id is! String || !_validId(id) || !ids.add(id)) {
            throw const FormatException();
          }
          if (id != config.model) continue;
          // Providers can report their own states such as loaded. Only an
          // explicit failure on the selected record invalidates its claims.
          final status = entry['status'];
          const failures = {
            'error',
            'failed',
            'failure',
            'unavailable',
            'refused',
            'rejected',
          };
          if (entry['error'] != null ||
              entry['code'] == 'request_token_limit' ||
              (status is String &&
                  failures.contains(status.trim().toLowerCase()))) {
            throw const FormatException();
          }
          if (entry.containsKey('asg_request_limits')) {
            selectedLimits = AdvertisedRequestLimits.fromJson(
              entry['asg_request_limits'],
            );
          }
        }
        if (ids.contains(config.model)) onVerified?.call();
        return ids.contains(config.model)
            ? 'Server advertises the exact draft model ID. This is a server assertion; loaded weights, context limits, structured output and inference remain unverified.${selectedLimits == null ? '' : ' ${selectedLimits.description} ${selectedLimits.describeDraftOutput(config.chatOutputTokens)}'}'
            : 'Server does not advertise the exact draft model ID. Check the ID and runtime before testing. Settings are unchanged.';
      })().timeout(timeout);
    } on TimeoutException {
      return 'Model inventory timed out after 3 seconds. Check the local server and retry.';
    } on FormatException {
      return 'Model inventory or draft settings are invalid or exceed limits. Check the local URL, exact model ID and server response; no model was tested.';
    } catch (_) {
      return 'Model inventory is not reachable. Check the local server and retry; no model was tested.';
    } finally {
      final iterator = responseBody;
      if (iterator != null) _cancelInventoryResponse(iterator.cancel);
      abort.complete();
    }
  }
}

void _cancelInventoryResponse(Future<void> Function() cancellation) {
  // Release owned subscriptions without waiting for arbitrary transport cleanup
  // or exposing synchronous/async cleanup failures in inventory results.
  unawaited(Future<void>.sync(cancellation).catchError((Object _) {}));
}
