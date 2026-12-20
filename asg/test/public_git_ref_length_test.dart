// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_client_test.dart';
import 'public_git_ref_test.dart';

void main() {
  final bytes = utf8.encode(publicReply());
  for (final length in [bytes.length - 1, bytes.length + 1, bytes.length, -1]) {
    test(
      'branch response of ${bytes.length} bytes with declared length $length',
      () async {
        final response = PublicResponse(
          contentLength: length,
          stream: Stream.fromIterable([bytes.sublist(0, 2), bytes.sublist(2)]),
        );
        final http = PublicHttp(response: response);
        final client = nativeFixture(http);
        addTearDown(client.dispose);
        final reading = client.inspect(publicRequest());
        if (length == -1 || length == bytes.length) {
          expect((await reading).commit, 'a' * 40);
        } else {
          await expectLater(reading, throwsStateError);
        }
        expect(http.closes, 1);
      },
    );
  }
}
