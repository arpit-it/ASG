// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('mac-os || linux')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:asg/models/source_generation.dart';
import 'package:asg/services/generation_fingerprint_reader_native.dart';
import 'package:asg/services/generation_host_native.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('slow preview responses retain admission until drained or stopped', () async {
    final temp = await Directory.systemTemp.createTemp(
      'asg-response-admission-',
    );
    final root = await temp.resolveSymbolicLinks();
    final bytes = Uint8List(8 * 1024 * 1024);
    var readers = 0;
    final host = NativeGenerationHost(
      createPreviewReader: () {
        readers++;
        return NativeGenerationFingerprintReader();
      },
    );
    final clients = <HttpClient>[];
    final responses = <HttpClientResponse>[];
    try {
      await File('$root/main.dart').writeAsBytes([7]);
      await Directory('$root/build/web').create(recursive: true);
      await File('$root/build/web/asset.bin').writeAsBytes(bytes);
      final project = GeneratedProject(
        directory: root,
        sdk: '/unused',
        python: 'unused',
        sources: {
          'main.dart': sha256.convert([7]).toString(),
        },
        outputs: {'asset.bin': sha256.convert(bytes).toString()},
        phase: SourceGenerationPhase.ready,
      );
      final uri = await host.startPreview(project);
      for (var i = 0; i < 7; i++) {
        final client = HttpClient();
        clients.add(client);
        final response = await (await client.getUrl(uri.resolve('asset.bin')))
            .close()
            .timeout(const Duration(seconds: 10));
        responses.add(response);
      }
      expect(responses.take(6).map((r) => r.statusCode), everyElement(200));
      expect(responses.last.statusCode, HttpStatus.serviceUnavailable);
      expect(readers, 6);
      await responses.last.drain<void>();
      await responses.first.drain<void>().timeout(const Duration(seconds: 10));
      final retry = await (await clients.last.getUrl(uri.resolve('asset.bin')))
          .close()
          .timeout(const Duration(seconds: 10));
      expect(retry.statusCode, 200);
      expect(readers, 7);
      // Stop must settle even while the remaining clients leave bodies unread.
      await host.stopPreview().timeout(const Duration(seconds: 10));
    } finally {
      for (final client in clients) {
        client.close(force: true);
      }
      await host.dispose().timeout(const Duration(seconds: 10));
      await temp.delete(recursive: true);
    }
  });
}
