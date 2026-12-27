// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/model_catalog_controller.dart';
import 'package:asg/services/model_catalog_service.dart';
import 'package:asg/models/model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final entry = codingModelCatalog.first;
  final revision = 'a' * 40;
  String metadata() => jsonEncode({
    'id': entry.repository,
    'sha': revision,
    'cardData': {'license': 'apache-2.0'},
    'siblings': [
      {'rfilename': 'config.json', 'size': 100},
      {'rfilename': 'tokenizer.json', 'size': 200},
      {'rfilename': 'tokenizer_config.json', 'size': 80},
      {'rfilename': 'model.safetensors', 'size': 1000},
    ],
  });
  const config =
      '{"architectures":["Qwen3_5ForConditionalGeneration"],"quantization":{"bits":4,"group_size":64}}';
  for (final kind in ['identity', 'license', 'escaped', 'config', 'index']) {
    test('ambiguous $kind refuses and clean retry succeeds', () async {
      var invalid = true;
      final paths = <String>[];
      final service = ModelCatalogService(
        client: MockClient((request) async {
          paths.add(request.url.path);
          if (request.url.path.endsWith('model.safetensors.index.json')) {
            return http.Response(
              invalid
                  ? '{"weight_map":{"layer":"PRIVATE_missing.safetensors","layer":"model.safetensors"}}'
                  : '{"weight_map":{"layer":"model.safetensors"}}',
              200,
            );
          }
          if (request.url.path.endsWith('config.json')) {
            return http.Response(
              invalid && kind == 'config'
                  ? config.replaceFirst('"bits":4', '"bits":8,"bits":4')
                  : config,
              200,
            );
          }
          var body = metadata();
          if (kind == 'index') {
            final doc = jsonDecode(body) as Map<String, dynamic>;
            (doc['siblings'] as List).add({
              'rfilename': 'model.safetensors.index.json',
              'size': 100,
            });
            body = jsonEncode(doc);
          }
          if (invalid) {
            if (kind == 'identity') {
              body = body.replaceFirst('{', '{"id":"PRIVATE_wrong",');
            } else if (kind == 'license') {
              body = body.replaceFirst(
                '"license":',
                '"license":"PRIVATE_wrong","license":',
              );
            } else if (kind == 'escaped') {
              body = body.replaceFirst('{', r'{"\u0069d":"PRIVATE_wrong",');
            }
          }
          return http.Response(body, 200);
        }),
      );
      try {
        await expectLater(
          service.check(entry),
          throwsA(isA<ModelCatalogFailure>()),
        );
        expect(paths, hasLength(['config', 'index'].contains(kind) ? 2 : 1));
        invalid = false;
        paths.clear();
        final result = await service.check(entry);
        expect(result.bits, 4);
        expect(result.revision, revision);
        expect(paths, hasLength(kind == 'index' ? 3 : 2));
      } finally {
        service.close();
      }
    });
  }
  for (final file in ['config.json', 'model.safetensors.index.json']) {
    test('pinned $file rejects a BOM and invalid UTF-8 before choice', () async {
      var sha = revision;
      var prefix = <int>[];
      final service = ModelCatalogService(
        client: MockClient((request) async {
          final path = request.url.path;
          if (path.startsWith('/api/')) {
            final doc = jsonDecode(metadata()) as Map<String, dynamic>;
            doc['sha'] = sha;
            (doc['siblings'] as List).add({
              'rfilename': 'model.safetensors.index.json',
              'size': 100,
            });
            // The listing is an HTTP response, never saved as checkpoint JSON.
            return http.Response.bytes(
              utf8.encode('\uFEFF${jsonEncode(doc)}'),
              200,
            );
          }
          final name = request.url.pathSegments.last;
          expect(path, '/${entry.repository}/resolve/$sha/$name');
          final body = name == 'config.json'
              ? config.replaceFirst('{', '{"note":"PRIVATE\uFEFF模型",')
              : '{"weight_map":{"PRIVATE\uFEFF模型":"model.safetensors"}}';
          return http.Response.bytes([
            if (name == file) ...prefix,
            ...utf8.encode(body),
          ], 200);
        }),
      );
      final catalog = ModelCatalogController(
        service: service,
        probe: () async => const ModelHardware(
          appleSilicon: true,
          memoryBytes: 36 * gib,
          availableBytes: 24 * gib,
        ),
      );
      addTearDown(catalog.dispose);
      await catalog.initialize();
      await catalog.check(entry);
      final oldChoice = catalog.choiceAction(entry);
      expect(oldChoice()?.metadata.revision, revision);
      sha = 'b' * 40;
      for (final bytes in [
        [0xef, 0xbb, 0xbf],
        [0xff],
      ]) {
        prefix = bytes;
        await catalog.check(entry);
        expect(catalog.metadata(entry), isNull);
        expect(catalog.choose(entry), isNull);
        expect(oldChoice(), isNull);
        expect(catalog.error(entry), isNotNull);
        expect(catalog.error(entry), isNot(contains('PRIVATE')));
      }
      prefix = [];
      sha = 'c' * 40;
      await catalog.check(entry);
      expect(catalog.error(entry), isNull);
      expect(catalog.choiceAction(entry)()?.metadata.revision, sha);
      expect(oldChoice(), isNull);
    });
  }
  test('ambiguous search refuses', () async {
    var sends = 0;
    final service = ModelCatalogService(
      client: MockClient((_) async {
        sends++;
        return http.Response(
          '[{"id":"PRIVATE_wrong","id":"mlx-community/New-4bit"}]',
          200,
        );
      }),
    );
    try {
      await expectLater(
        service.search('Qwen'),
        throwsA(isA<ModelCatalogFailure>()),
      );
      expect(sends, 1);
      await expectLater(
        service.check(
          const ModelCatalogEntry(
            repository: 'mlx-community/New-4bit',
            name: 'New',
            description: '',
            github: '',
          ),
        ),
        throwsA(isA<ModelCatalogFailure>()),
      );
      expect(sends, 1);
    } finally {
      service.close();
    }
  });
}
