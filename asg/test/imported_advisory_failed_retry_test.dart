// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider, controller, tick;
import 'imported_plan_test.dart' show Records;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('surviving retry caller sees failed cleanup and can recover', () async {
    final records = Records();
    final old = AdvisoryProvider()..failClose = true;
    final owner = await controller(records, old);
    await owner.ask('First question', confirm: (_) async => true);
    expect(owner.cleanupUncertain, isTrue);
    owner.dispose();
    await tick();

    final other = AdvisoryProvider();
    final current = AdvisoryProvider();
    final leaving = await controller(records, other);
    final survivor = await controller(records, current);
    addTearDown(survivor.dispose);
    await survivor.ask('Blocked question', confirm: (_) async => true);

    final close = Completer<void>();
    old
      ..failClose = false
      ..closing = close;
    final cancels = old.cancels;
    final retries = Future.wait([leaving.retryStop(), survivor.retryStop()]);
    leaving.dispose();
    close.completeError(StateError('private-close'));
    await retries;

    expect(old.cancels, cancels + 1);
    expect(survivor.busy, isFalse);
    expect(survivor.canRetryStop, isTrue);
    final warning = survivor.error;
    old.closing = null;
    await survivor.retryStopAction!();
    expect(old.cancels, cancels + 2);
    expect(survivor.canRetryStop, isFalse);
    expect(survivor.error, isNull);
    expect(old.calls, 1);
    expect(other.calls, 0);
    expect(current.calls, 0);
    expect(warning, contains('Retry Stop'));
    expect(warning, contains('Server inference may continue'));
    expect(warning, isNot(contains('private-close')));
  });
}
