// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/local_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/browser_client.dart';

@JS('eval')
external JSAny? evaluateFixture(JSString source);
@JS('__asgReadStarted')
external set onBodyReader(JSFunction callback);

// Fixed, synthetic fetch only. No request reaches the network. The assertions
// establish delivery of an owned AbortSignal, not physical connection cleanup.
void installFixture(int status, void Function() bodyReader) {
  onBodyReader = bodyReader.toJS;
  evaluateFixture(
    '''
    globalThis.__asgOriginalFetch = globalThis.fetch;
    globalThis.__asgSignal = null;
    globalThis.__asgFetches = 0;
    globalThis.__asgByPath = {};
    globalThis.fetch = async function(url, init) {
      globalThis.__asgFetches++;
      globalThis.__asgSignal = init.signal;
      const key = url.includes('/refused/') ? 'refused' : 'held';
      globalThis.__asgByPath[key] = init.signal;
      let controller;
      const body = new ReadableStream({start(c) { controller = c; }});
      const originalReader = body.getReader.bind(body);
      body.getReader = function() {
        globalThis.__asgReadStarted();
        return originalReader();
      };
      init.signal.addEventListener('abort', function() {
        controller.error(new DOMException('Aborted fixture', 'AbortError'));
      });
      return new Response(body, {status: $status === 0 ? (key === 'refused' ? 429 : 200) : $status});
    };
  '''
        .toJS,
  );
}

void restoreFixture() {
  evaluateFixture(
    '''
    globalThis.fetch = globalThis.__asgOriginalFetch;
    delete globalThis.__asgOriginalFetch;
    delete globalThis.__asgSignal;
    delete globalThis.__asgFetches;
    delete globalThis.__asgByPath;
    delete globalThis.__asgReadStarted;
  '''
        .toJS,
  );
}

bool get aborted => (evaluateFixture(
  'globalThis.__asgSignal.aborted'.toJS,
) as JSBoolean).toDart;
int get fetches =>
    (evaluateFixture('globalThis.__asgFetches'.toJS) as JSNumber).toDartInt;

void main() {
  test(
    'browser refusal abort leaves an independent held request active',
    () async {
      final reading = Completer<void>();
      installFixture(0, () {
        if (!reading.isCompleted) reading.complete();
      });
      final refused = LocalModelProvider(
        const LocalModelConfig(baseUrl: 'http://127.0.0.1:8765/refused/v1'),
        client: BrowserClient(),
      );
      final held = LocalModelProvider(
        const LocalModelConfig(baseUrl: 'http://127.0.0.1:8765/held/v1'),
        client: BrowserClient(),
      );
      final refusal = expectLater(
        refused.generate('fixed').join(),
        throwsStateError,
      );
      final errors = <Object>[];
      final subscription = held
          .generate('fixed')
          .listen((_) {}, onError: errors.add);
      try {
        await reading.future.timeout(const Duration(seconds: 5));
        await refusal;
        expect(fetches, 2);
        expect(
          (evaluateFixture(
            'globalThis.__asgByPath.refused.aborted'.toJS,
          ) as JSBoolean).toDart,
          isTrue,
        );
        expect(
          (evaluateFixture(
            'globalThis.__asgByPath.held.aborted'.toJS,
          ) as JSBoolean).toDart,
          isFalse,
        );
        final cancelling = subscription.cancel();
        await held.cancel();
        await cancelling;
        expect(
          (evaluateFixture(
            'globalThis.__asgByPath.held.aborted'.toJS,
          ) as JSBoolean).toDart,
          isTrue,
        );
        expect(errors, isEmpty);
      } finally {
        final cancelling = subscription.cancel();
        await held.cancel();
        await cancelling;
        await refused.cancel();
        restoreFixture();
      }
    },
  );

  for (final status in [429, 503]) {
    test('actual BrowserClient aborts refused $status after headers', () async {
      var bodyReads = 0;
      installFixture(status, () {
        bodyReads++;
      });
      final provider = LocalModelProvider(
        const LocalModelConfig(),
        client: BrowserClient(),
      );
      try {
        await expectLater(
          provider.generate('fixed fixture').join(),
          throwsStateError,
        );
        expect(fetches, 1);
        expect(aborted, isTrue);
        expect(bodyReads, 0);
        expect(provider.completedResponseModel, isNull);
        expect(provider.completedMetrics, isNull);
      } finally {
        await provider.cancel();
        restoreFixture();
      }
    });
  }

  test(
    'cancel aborts actual BrowserClient after success headers before data',
    () async {
      final reading = Completer<void>();
      installFixture(200, () {
        if (!reading.isCompleted) reading.complete();
      });
      final provider = LocalModelProvider(
        const LocalModelConfig(),
        client: BrowserClient(),
      );
      final text = <String>[];
      final errors = <Object>[];
      final subscription = provider
          .generate('fixed fixture')
          .listen(text.add, onError: errors.add);
      try {
        await reading.future.timeout(const Duration(seconds: 5));
        expect(fetches, 1);
        expect(aborted, isFalse);
        final cancelling = subscription.cancel();
        await provider.cancel();
        await cancelling;
        expect(aborted, isTrue);
        expect(text, isEmpty);
        expect(errors, isEmpty);
        expect(provider.completedResponseModel, isNull);
        expect(provider.completedMetrics, isNull);
      } finally {
        final cancelling = subscription.cancel();
        await provider.cancel();
        await cancelling;
        restoreFixture();
      }
    },
  );
}
