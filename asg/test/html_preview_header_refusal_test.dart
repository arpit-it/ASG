// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/html/html_preview_host_native.dart';
import 'package:asg/services/html/html_site_template.dart';
import 'package:flutter_test/flutter_test.dart';

Future<({String status, Map<String, String> headers, String body})> exchange(
  Uri url,
  List<String> extra,
) async {
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    url.port,
  ).timeout(const Duration(seconds: 2));
  try {
    final response = utf8.decoder
        .bind(socket)
        .join()
        .timeout(const Duration(seconds: 3));
    socket.write(
      'GET ${url.path} HTTP/1.1\r\n'
      'Host: 127.0.0.1:${url.port}\r\n'
      '${extra.join('\r\n')}${extra.isEmpty ? '' : '\r\n'}'
      'Connection: close\r\n\r\n',
    );
    await socket.flush();
    final raw = await response;
    final end = raw.indexOf('\r\n\r\n');
    final lines = raw.substring(0, end).split('\r\n');
    final headers = <String, String>{};
    for (final line in lines.skip(1)) {
      final colon = line.indexOf(':');
      headers[line.substring(0, colon).toLowerCase()] = line
          .substring(colon + 1)
          .trim();
    }
    return (
      status: lines.first,
      headers: headers,
      body: raw.substring(end + 4),
    );
  } finally {
    socket.destroy();
  }
}

void main() {
  for (final reviewed in [false, true]) {
    test(
      '${reviewed ? 'reviewed' : 'fixed'} malformed policy headers refuse explicitly',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'asg402-policy-headers-',
        );
        final root = await temp.resolveSymbolicLinks();
        final host = HtmlPreviewHostNative();
        final input = HtmlSiteInput(
          title: 'Fixture',
          description: 'Authored static fixture',
        );
        final proposal = HtmlSourceProposal.decode(
          jsonEncode({
            'summary': 'Fixture',
            'files': {
              'index.html': '<!doctype html><p>Authored fixture</p>',
              'styles.css': 'p {color:black;}',
            },
          }),
        );
        final sources = reviewed
            ? proposal.files
            : HtmlSiteTemplate().generate(input);
        try {
          for (final entry in sources.entries) {
            final file = File('$root/${entry.key}');
            await file.parent.create(recursive: true);
            await file.writeAsString(entry.value);
          }
          final url = reviewed
              ? await host.startReviewed(
                  directory: root,
                  proposal: proposal,
                  authorizeRead: () {},
                )
              : await host.start(
                  directory: root,
                  input: input,
                  authorizeRead: () {},
                );
          final control = await exchange(url, []);
          expect(control.status, 'HTTP/1.1 200 OK');
          expect(control.body, sources['index.html']);
          final cases = <String, List<String>>{
            'origin': [
              'Origin: http://127.0.0.1:${url.port}',
              'Origin: https://foreign.invalid',
            ],
            'site': [
              'Sec-Fetch-Site: same-origin',
              'Sec-Fetch-Site: cross-site',
            ],
            // Fixed host reads mode/dest only for the cross-site navigation exception.
            'mode': [
              'Sec-Fetch-Site: cross-site',
              'Sec-Fetch-Mode: navigate',
              'Sec-Fetch-Mode: cors',
              'Sec-Fetch-Dest: document',
            ],
            'destination': [
              'Sec-Fetch-Site: cross-site',
              'Sec-Fetch-Mode: navigate',
              'Sec-Fetch-Dest: document',
              'Sec-Fetch-Dest: image',
            ],
          };
          final observed = <String, Object>{};
          for (final entry in cases.entries) {
            final response = await exchange(url, entry.value);
            observed[entry.key] = {
              'status': response.status,
              'bodyEmpty': response.body.isEmpty,
              'cache': response.headers['cache-control'],
              'nosniff': response.headers['x-content-type-options'],
              'csp': response.headers.containsKey('content-security-policy'),
            };
          }
          final after = await exchange(url, []);
          expect(after.status, 'HTTP/1.1 200 OK');
          expect(after.body, sources['index.html']);
          expect(host.url, url);
          for (final entry in sources.entries) {
            expect(
              await File('$root/${entry.key}').readAsString(),
              entry.value,
            );
          }
          expect(observed, {
            for (final name in cases.keys)
              name: {
                'status': 'HTTP/1.1 403 Forbidden',
                'bodyEmpty': true,
                'cache': 'no-store',
                'nosniff': 'nosniff',
                'csp': true,
              },
          });
        } finally {
          await host.stop();
          await temp.delete(recursive: true);
        }
      },
      skip: Platform.isMacOS
          ? false
          : 'Native HTML host requires macOS; #400 acceptance deferred.',
    );
  }
}
