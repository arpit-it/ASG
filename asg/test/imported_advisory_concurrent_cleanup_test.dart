// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider, controller, tick;
import 'imported_plan_test.dart' show Records;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'concurrent retries share a disposed owner cancellation until settlement',
    () async {
      final records = Records();
      final old = AdvisoryProvider()..failClose = true;
      final owner = await controller(records, old);
      await owner.ask('First question', confirm: (_) async => true);
      expect(owner.cleanupUncertain, isTrue);
      owner.dispose();
      await tick();

      final first = await controller(records, AdvisoryProvider());
      final second = await controller(records, AdvisoryProvider());
      final later = AdvisoryProvider()..text = 'Later answer';
      final next = await controller(records, later);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      addTearDown(next.dispose);

      for (final waiting in [first, second]) {
        await waiting.ask('Waiting question', confirm: (_) async => true);
        expect(waiting.error, contains('owns its app connection'));
      }
      final close = Completer<void>();
      old
        ..failClose = false
        ..closing = close;
      final cancels = old.cancels;
      final retries = Future.wait([first.retryStop(), second.retryStop()]);
      try {
        await tick();
        expect(first.busy, isTrue);
        expect(second.busy, isTrue);
        expect(old.cancels, cancels + 1);
        await next.ask('Blocked question', confirm: (_) async => true);
        expect(later.calls, 0);
        expect(next.canRetryStop, isTrue);
      } finally {
        close.complete();
        await retries;
      }
      expect(old.cancels, cancels + 1);
      expect(first.canRetryStop, isFalse);
      expect(second.canRetryStop, isFalse);
      expect(first.error, isNull);
      expect(second.error, isNull);
      await next.ask('Later question', confirm: (_) async => true);
      expect(later.calls, 1);
      expect(next.saved?.answer, later.text);
    },
  );
}
