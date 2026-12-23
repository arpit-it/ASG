// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:asg/services/model_catalog_service.dart';
import 'package:flutter_test/flutter_test.dart';

@JS('eval')
external JSAny? _js(JSString script);

Future<void> _waitFor(String event) async {
  await (_js('globalThis.__catalog.$event'.toJS) as JSPromise<JSAny?>).toDart
      .timeout(const Duration(seconds: 5));
}

void main() {
  for (final mode in [
    'late',
    'held',
    'refused',
    'oversized',
    'drip',
    'valid',
  ]) {
    test('catalog browser reader ownership: $mode', () async {
      // Hold headers independently of abort to exercise a late response.
      _js(
        '''(() => {
        const s = globalThis.__catalog = {original: fetch, cancels: 0, calls: 0};
        s.sent = new Promise(resolve => s.started = resolve);
        s.reading = new Promise(resolve => s.read = resolve);
        s.cancelled = new Promise(resolve => s.cancel = resolve);
        s.headers = new Promise(resolve => s.release = resolve);
        globalThis.fetch = async (url, init) => {
          s.calls++;
          s.signal = init.signal;
          s.started();
          if ('$mode' === 'late') await s.headers;
          const body = new ReadableStream({
            start(c) {
              s.body = c;
              if ('$mode' === 'drip') {
                s.interval = setInterval(() => c.enqueue(new Uint8Array([32])), 1000);
              } else if ('$mode' === 'valid') {
                c.enqueue(new TextEncoder().encode('[{"id":"mlx-community/Test-4bit"}]'));
                c.close();
              } else if ('$mode' === 'oversized') {
                c.enqueue(new Uint8Array(2097153));
              }
            },
            pull() { s.read(); },
            cancel() { clearInterval(s.interval); s.cancels++; s.cancel(); }
          }, {highWaterMark: 0});
          return new Response(body, {status: '$mode' === 'refused' ? 503 : 200});
        };
      })()'''
            .toJS,
      );
      final service = ModelCatalogService();
      try {
        final elapsed = Stopwatch()..start();
        final result = service.search('Test');
        if (mode == 'valid') {
          expect((await result).single.repository, 'mlx-community/Test-4bit');
        } else {
          final failure = expectLater(
            result,
            throwsA(isA<ModelCatalogFailure>()),
          );
          if (mode == 'late') {
            await _waitFor('sent');
            service.close();
            expect(
              (_js('__catalog.signal.aborted'.toJS) as JSBoolean).toDart,
              isTrue,
            );
            _js('__catalog.release()'.toJS);
          } else if (mode == 'held') {
            await _waitFor('reading');
            service.close();
          }
          await failure;
          await _waitFor('cancelled');
          if (mode == 'drip') {
            // The idle timer is 15s. Only the total deadline should fire.
            expect(
              elapsed.elapsed,
              greaterThanOrEqualTo(const Duration(seconds: 19)),
            );
          }
        }
        service.close();
        expect((_js('__catalog.calls'.toJS) as JSNumber).toDartInt, 1);
        expect(
          (_js('__catalog.cancels'.toJS) as JSNumber).toDartInt,
          mode == 'valid' ? 0 : 1,
        );
      } finally {
        service.close();
        _js(
          '''globalThis.fetch = __catalog.original;
          clearInterval(__catalog.interval);
          __catalog.release();
          try { __catalog.body?.close(); } catch (_) {}
          delete globalThis.__catalog;'''
              .toJS,
        );
      }
    });
  }
}
