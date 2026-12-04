// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_inventory.dart';

@JS('eval')
external JSAny? js(JSString source);
void main() {
  for (final kind in ['held', 'refused', 'oversized', 'valid']) {
    test('actual inventory $kind owns request cleanup', () async {
      final status = kind == 'refused' ? 503 : 200;
      js(
        '''globalThis.__oldFetch=globalThis.fetch;globalThis.__inventorySignal=null;
 globalThis.__inventoryReads=0;globalThis.__inventoryFetches=0;
 globalThis.fetch=async function(url,init){globalThis.__inventoryFetches++;globalThis.__inventorySignal=init.signal;
 const body=new ReadableStream({start(c){globalThis.__inventoryBody=c;}});
 const original=body.getReader.bind(body);body.getReader=function(){globalThis.__inventoryReads++;return original();};
 init.signal.addEventListener('abort',()=>{try{globalThis.__inventoryBody.error(new DOMException('Aborted','AbortError'));}catch(_){}});
 if('$kind'==='valid'){globalThis.__inventoryBody.enqueue(new TextEncoder().encode('{"data":[{"id":"Qwen3.8-27B-4bit"}]}'));globalThis.__inventoryBody.close();}
 return new Response(body,{status:$status,headers:'$kind'==='oversized'?{'content-length':'65537'}:{}});};'''
            .toJS,
      );
      try {
        final result = await ModelInventory.inspect(const LocalModelConfig());
        // AbortableRequest delivers its signal asynchronously; let the owned
        // cleanup turn settle before observing the actual fetch AbortSignal.
        await Future<void>.delayed(Duration.zero);
        expect(
          result,
          contains(switch (kind) {
            'held' => 'timed out',
            'refused' => 'unavailable',
            'oversized' => 'invalid',
            _ => 'advertises the exact',
          }),
        );
        expect((js('__inventoryFetches'.toJS) as JSNumber).toDartInt, 1);
        expect((js('__inventoryReads'.toJS) as JSNumber).toDartInt, 1);
        if (kind != 'valid') {
          expect(
            (js('__inventorySignal.aborted'.toJS) as JSBoolean).toDart,
            true,
          );
        }
      } finally {
        js(
          '''try{globalThis.__inventoryBody.close();}catch(_){}globalThis.fetch=globalThis.__oldFetch;
 delete globalThis.__oldFetch;delete globalThis.__inventorySignal;delete globalThis.__inventoryBody;
 delete globalThis.__inventoryReads;delete globalThis.__inventoryFetches;'''
              .toJS,
        );
      }
    });
  }
}
