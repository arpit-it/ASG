// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_inventory.dart';
import 'package:flutter_test/flutter_test.dart';

import 'model_inventory_test.dart' show limits;

class _RealHttp extends HttpOverrides {}

void main() {
  test(
    'actual HTTP uses draft base models route without inference',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final serving = server.first.then((request) async {
        expect(request.method, 'GET');
        expect(request.uri.path, '/custom/v1/models');
        expect(await utf8.decoder.bind(request).join(), isEmpty);
        request.response.write(
          jsonEncode({
            'data': [
              {'id': 'other', 'asg_request_limits': limits()},
              {
                'id': 'chosen',
                'asg_request_limits': {
                  ...limits(1024),
                  'max_output_tokens': 512,
                },
              },
            ],
          }),
        );
        await request.response.close();
      });
      final result = await ModelInventory.inspect(
        LocalModelConfig(
          baseUrl: 'http://127.0.0.1:${server.port}/custom/v1',
          model: 'chosen',
        ),
      );
      await serving;
      expect(result, contains('advertises the exact'));
      expect(result, contains('context limits'));
      expect(result, contains('total context: 1024'));
      expect(result, contains('Draft chat output budget: 1536 tokens'));
      expect(
        result,
        contains('exceeds the server-declared output ceiling of 512'),
      );
      expect(result, contains('alone exceeds the checkpoint-declared'));
      expect(result, contains('unverified'));
    }, _RealHttp()),
  );
}
