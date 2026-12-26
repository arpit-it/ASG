// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/html_source_review_controller.dart';
import 'package:asg/models/html/html_creation_draft.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_source_review_controller_retirement_test.dart' as f;

/// Simulate the session cache surviving a change to the stored model settings.
class _Records extends f.DraftRecords {
  String? cached;
  bool unavailable = false;
  static const key = ModelSettingsStore.activeKey;

  @override
  String? getString(String key) =>
      key == ModelSettingsStore.activeKey ? cached : super.getString(key);

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) {
    if (unavailable) throw StateError('private storage failure');
    return super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
  }
}

Future<_Records> _records() async {
  final records = _Records()..values.addAll((await f.records()).values);
  records.cached = records.values[_Records.key];
  return records;
}

HtmlSourceReviewController _open(
  bool creation,
  _Records records,
  f.SuppliedProposer proposer, {
  Duration deadline = const Duration(seconds: 90),
}) => creation
    ? HtmlSourceReviewController.creation(
        draft: HtmlCreationDraft(
          idea: 'A gallery',
          experience: 'Web',
          features: const ['Gallery'],
        ),
        records: records,
        proposer: proposer,
        inspectReferences: f.Inspector().inspect,
        requestDeadline: deadline,
      )
    : f.owner(records, proposer, f.Inspector(), deadline: deadline);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final creation in [false, true]) {
    final scope = creation ? 'creation' : 'registered';
    test('$scope refuses a stale port and allows a refreshed retry', () async {
      final records = await _records();
      final proposer = f.SuppliedProposer();
      final c = _open(creation, records, proposer);
      addTearDown(c.dispose);
      records.values[_Records.key] = records.cached!.replaceFirst(
        '8765',
        '9123',
      );
      final before = Map.of(records.values);
      await c.request('Private idea');
      expect(proposer.calls, 0);
      expect(c.proposal, isNull);
      expect(c.error, isNotNull);
      expect(c.error, isNot(contains('9123')));
      expect(records.values, before);
      records.cached = records.values[_Records.key];
      await c.request('Explicit retry');
      expect(proposer.calls, 1);
      expect(proposer.lastConfig!.endpoint.port, 9123);
      expect(c.proposal, isNotNull);
      expect(records.values, before);
      expect(records.commits, 0);
    });

    for (final failure in ['changed port', 'storage failure']) {
      test(
        '$scope $failure before refinement retains last source privately',
        () async {
          final records = await _records();
          final proposer = f.SuppliedProposer();
          final c = _open(creation, records, proposer);
          addTearDown(c.dispose);
          await c.request('Original');
          final original = c.proposal!;
          if (failure == 'changed port') {
            records.values[_Records.key] = records.cached!.replaceFirst(
              '8765',
              '9123',
            );
          } else {
            records.unavailable = true;
          }
          final before = Map.of(records.values);
          await c.request('Private changes', refinement: original);
          expect(proposer.calls, 1);
          expect(c.lastCompletedSource, same(original));
          expect(() => c.authorizeProposal(original), throwsStateError);
          if (creation) {
            expect(c.proposal, isNull);
          } else {
            expect(c.proposal!.files, original.files);
          }
          expect(c.error, contains('Reopen'));
          expect(c.error!.toLowerCase(), isNot(contains('private')));
          expect(records.values, before);
          expect(records.commits, 0);
        },
      );
    }
    test('$scope request listener cannot redirect inference', () async {
      final records = await _records();
      final proposer = f.SuppliedProposer();
      final c = _open(creation, records, proposer);
      addTearDown(c.dispose);
      void change() {
        c.removeListener(change);
        records.cached = records.cached!.replaceFirst('8765', '9123');
      }

      c.addListener(change);
      await c.request('Greeting');
      expect(proposer.calls, 0);
      expect(records.commits, 0);
      expect(c.proposal, isNull);
    });
    test(
      '$scope cached destination changed after comparison is refused',
      () async {
        final records = await _records();
        final proposer = f.SuppliedProposer();
        final c = _open(creation, records, proposer);
        addTearDown(c.dispose);
        final compared = records.committed = Completer<void>();
        final release = records.acknowledgment = Completer<void>();
        final pending = c.request('Greeting');
        try {
          await compared.future.timeout(const Duration(seconds: 2));
          records.cached = records.cached!.replaceFirst('8765', '9123');
        } finally {
          release.complete();
          await pending;
        }
        expect(proposer.calls, 0);
        expect(records.commits, 0);
        expect(c.proposal, isNull);
      },
    );
    for (final action in ['Stop', 'dispose', 'deadline', 'context']) {
      testWidgets('$scope $action withdraws stalled connection check', (
        tester,
      ) async {
        final records = await _records();
        final proposer = f.SuppliedProposer()..cleanup = Completer<void>();
        final c = _open(
          creation,
          records,
          proposer,
          deadline: const Duration(seconds: 1),
        );
        final gate = records.admission = Completer<void>();
        final entered = records.entered = Completer<void>();
        final pending = c.request('Greeting');
        try {
          await tester.pump();
          expect(entered.isCompleted, true);
          expect(c.busy, true);
          await c.request('Overlap');
          switch (action) {
            case 'Stop':
              c.stop();
            case 'dispose':
              c.dispose();
            case 'deadline':
              await tester.pump(const Duration(seconds: 1));
              expect(c.status, contains('deadline'));
            case 'context':
              if (creation) {
                c.changeCreationIdea('Another gallery');
              } else {
                records.values['studio.chat.v1.${f.project.id}'] = 'changed';
                gate.complete();
              }
          }
          await tester.pump();
          expect(c.busy, false);
          expect(proposer.cancels, 0);
          expect(proposer.calls, 0);
        } finally {
          if (!gate.isCompleted) gate.complete();
          proposer.cleanup!.complete();
          await tester.pump();
          await pending;
          if (!c.isDisposed) c.dispose();
        }
        expect(proposer.calls, 0);
        expect(records.commits, 0);
      });
    }
    test(
      '$scope settings change after dispatch retains its existing consent rules',
      () async {
        final records = await _records();
        final proposer = f.SuppliedProposer()
          ..started = Completer<void>()
          ..pending = Completer();
        final c = _open(creation, records, proposer);
        addTearDown(c.dispose);
        final pending = c.request('Greeting');
        try {
          await proposer.started!.future.timeout(const Duration(seconds: 2));
          records.cached = records.values[_Records.key] = records.cached!
              .replaceFirst('8765', '9123');
        } finally {
          proposer.pending!.complete(f.supplied());
          await pending;
        }
        expect(proposer.calls, 1);
        expect(proposer.lastConfig!.endpoint.port, 8765);
        expect(c.proposal, creation ? isNull : isNotNull);
        expect(records.commits, 0);
      },
    );
  }
}
