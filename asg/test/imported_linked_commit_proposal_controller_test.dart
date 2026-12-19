// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_linked_commit_proposal_state_test.dart' show readyPreview;

void main() {
  for (final phase in ['load', 'preview', 'save']) {
    test('retained Stop cannot interrupt linked proposal $phase', () async {
      final f = await readyPreview();
      final c = f.c;
      await c.preview('lib/main.dart', '// prior\n');
      await c.save(c.proposal!);
      final previous = c.saved!.encode();
      final before = Map.of(f.records.values);
      final firstGate = Completer<void>();
      f.records.gate = firstGate;
      final first = c.preview('lib/main.dart', '// next\n');
      await waitUntil(() => c.busy && c.store.readBusy);
      final stale = c.stopAction!;
      firstGate.complete();
      await first;
      expect(c.canSave, isTrue);
      final gate = Completer<void>();
      if (phase == 'save') {
        f.records.writeGate = gate;
      } else {
        f.records.gate = gate;
      }
      final pending = switch (phase) {
        'load' => c.load(),
        'preview' => c.preview('lib/main.dart', '// next\n'),
        _ => c.save(c.proposal!),
      };
      await waitUntil(() => c.busy && c.store.readBusy);
      final current = c.stopAction!;
      try {
        stale();
        expect(c.canStop, isTrue);
        current();
        current();
        expect(c.canStop, isFalse);
        expect(c.store.readBusy, isTrue);
      } finally {
        gate.complete();
        await pending;
      }
      expect(c.store.readBusy, isFalse);
      expect(c.saved!.encode(), previous);
      expect(f.records.values, before);
      expect(c.canSave, isFalse);
    });
  }
}
