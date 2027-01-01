// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'saved_linked_dart_observation_store_test.dart'
    show SavingRecords, linkedSavedFixture;

import 'package:asg/services/saved_linked_dart_observation_store.dart';

import 'package:flutter/material.dart';
import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';

import 'imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt, parse;

import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/models/saved_linked_dart_observation.dart';

import 'imported_linked_dart_diagnostics_test.dart'
    show reviewData, diagnosticsData, Fixture, row;
import 'imported_linked_dart_diagnostics_store_test.dart'
    show recordsForDiagnosticFixture, storeFor;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_dart_diagnostics_screen.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/record_storage.dart' show CopyReviewStorage;
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_linked_dart_diagnostics_controller_test.dart' as f;
import 'imported_linked_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_commit_copy_screen_test.dart' show reveal;

// A peer changes durable receipts without updating this screen's cached view.
class _PeerReceipts extends Records implements CopyReviewStorage {
  final peer = ready().values;

  _PeerReceipts() {
    values.addAll(peer);
  }

  @override
  Future<void> refreshEditComparison(
    String root, {
    required bool linked,
  }) async {
    if (!linked) throw StateError('Expected linked comparison');
    for (final key in [
      ImportedLinkedCommitCopyStore.key(root),
      ImportedLinkedCommitEditStore.key(root),
    ]) {
      final receipt = peer[key];
      if (receipt == null) {
        values.remove(key);
      } else {
        values[key] = receipt;
      }
    }
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (expected.entries.any((e) => peer[e.key] != e.value)) {
      throw StateError('A peer changed the comparison');
    }
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
  }
}

void _linkedPromptTests() {
  for (final (receipt, keyFor) in [
    ('original', ImportedLinkedCommitCopyStore.key),
    ('edited', ImportedLinkedCommitEditStore.key),
  ]) {
    testWidgets(
      'restoring the $receipt receipt needs a comparison reload and fresh SDK consent',
      (t) async {
        final records = _PeerReceipts(), host = f.Host();
        final owner = f.controller(records, host);
        await t.pumpWidget(
          MaterialApp(
            home: ImportedLinkedDartDiagnosticsScreen(controller: owner),
          ),
        );
        await t.pumpAndSettle();
        const review = 'Review SDK read scope';
        const allow = 'Allow one SDK review read';
        const reload = 'Reload current comparison';
        final read = find.widgetWithText(OutlinedButton, review);
        final analysis = find.widgetWithText(
          FilledButton,
          'Review isolated analysis scope',
        );
        Future<void> press(String text) async {
          if (text != allow) await reveal(t, find.text(text));
          await t.tap(find.text(text));
          await t.pumpAndSettle();
        }

        await t.enterText(find.byType(TextField), '/installed/dart-sdk');
        await press(review);
        final oldId = owner.preparedSdkRequest!.reviewId;
        final key = keyFor(owner.compared.root);
        final initial = records.peer.remove(key)!;
        expect(records.values[key], initial);
        await press(allow);
        expect(host.reviews, 0);
        expect(owner.preparedSdkRequest, isNull);
        expect(t.widget<OutlinedButton>(read).onPressed, isNull);
        await press(reload);
        expect(records.values[key], isNull);
        expect(t.widget<OutlinedButton>(read).onPressed, isNull);

        records.peer[key] = initial;
        await press('Reload saved history');
        expect(records.values[key], isNull);
        expect(t.widget<OutlinedButton>(read).onPressed, isNull);
        await press(reload);
        expect(records.values[key], initial);
        expect(t.widget<OutlinedButton>(read).onPressed, isNotNull);
        expect(t.widget<FilledButton>(analysis).onPressed, isNull);
        expect(find.text(allow), findsNothing);
        await press(review);
        expect(owner.preparedSdkRequest!.reviewId, isNot(oldId));
        expect(host.reviews, 0);
        await press(allow);
        expect(host.reviews, 1);
        expect(t.widget<FilledButton>(analysis).onPressed, isNotNull);
        expect(host.analyses, 0);
        expect(records.writes, everyElement(isEmpty));
        expect(records.values, records.peer);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      },
    );
  }

  for (final (entry, accept) in [
    ('Review SDK read scope', 'Allow one SDK review read'),
    ('Review isolated analysis scope', 'Allow one isolated analysis'),
    ('Review observation save', 'Save observation locally'),
  ]) {
    for (final step in ['approve', 'cancel', 'covered']) {
      testWidgets('$entry ignores a retired $step reply', (t) async {
        final records = SavingRecords()..values.addAll(ready().values);
        final host = f.Host(), owner = f.controller(records, host);
        await t.pumpWidget(
          MaterialApp(
            home: ImportedLinkedDartDiagnosticsScreen(controller: owner),
          ),
        );
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), '/installed/dart-sdk');
        final read = entry == 'Review SDK read scope';
        final save = entry == 'Review observation save';
        if (!read) await f.sdkReady(owner);
        if (save) await owner.diagnose(owner.diagnosticRequest!);
        await t.pumpAndSettle();

        VoidCallback button(String label) => t
            .widget<ButtonStyleButton>(
              find.ancestor(
                of: find.text(label),
                matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
              ),
            )
            .onPressed!;
        final page = t.element(
          find.byType(ImportedLinkedDartDiagnosticsScreen),
        );
        final before = (host.reviews, host.analyses, records.saves);
        button(entry)();
        await t.pumpAndSettle();
        final retired = button(step == 'cancel' ? 'Cancel' : accept);
        if (step == 'covered') {
          retired();
          final covering = showDialog<void>(
            context: page,
            builder: (_) => const AlertDialog(title: Text('Another task')),
          );
          await t.pumpAndSettle();
          expect((host.reviews, host.analyses, records.saves), before);
          Navigator.of(page).pop();
          await covering;
          await t.pumpAndSettle();
          button(entry)();
        } else {
          button('Cancel')();
          await t.pump();
          button(entry)();
          await t.pump();
          retired();
        }
        await t.pumpAndSettle();
        expect((host.reviews, host.analyses, records.saves), before);
        expect(find.text(accept), findsOneWidget);
        final fresh = button(accept);
        fresh();
        fresh();
        await t.pumpAndSettle();
        expect(host.reviews, 1);
        expect(host.analyses, read ? 0 : 1);
        expect(records.saves, save ? 1 : 0);
        expect(owner.store.readBusy, isFalse);
        await t.pumpWidget(const SizedBox());
        expect(retired, returnsNormally);
        expect(fresh, returnsNormally);
      });
    }
  }
}

void main() {
  for (final action in ['review', 'reload', 'support', 'folder']) {
    testWidgets('old $action cannot clear a new SDK review on the same page', (
      t,
    ) async {
      final fixture = Fixture(capturedSupport: true), host = f.Host();
      final records = recordsForDiagnosticFixture(fixture);
      final owner = f.controller(records, host, fixture: fixture);
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedDartDiagnosticsScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();
      const folder = '/installed/dart-sdk';
      final field = find.byType(TextField);
      final support = find.byType(CheckboxListTile);
      final start = find.widgetWithText(
        OutlinedButton,
        'Review SDK read scope',
      );
      final reload = find.widgetWithText(
        OutlinedButton,
        'Reload current comparison',
      );
      await t.enterText(field, folder);
      await t.pumpAndSettle();
      Future<void> review() async {
        await t.tap(start);
        await t.pumpAndSettle();
        await t.tap(find.text('Allow one SDK review read'));
        await t.pumpAndSettle();
        expect(owner.canDiagnose, isTrue);
      }

      await review();
      final first = owner.diagnosticRequest!;
      final oldReview = t.widget<OutlinedButton>(start).onPressed!;
      final oldReload = t.widget<OutlinedButton>(reload).onPressed!;
      final oldSupport = t.widget<CheckboxListTile>(support).onChanged!;
      final oldField = t.widget<TextField>(field);
      final oldFolder = oldField.onChanged!;
      await review();
      final current = owner.diagnosticRequest!;
      expect(current, isNot(same(first)));
      final checks = records.writes.length;
      switch (action) {
        case 'review':
          oldReview();
        case 'reload':
          oldReload();
        case 'support':
          oldSupport(true);
        case 'folder':
          oldFolder('/obsolete');
          oldFolder(folder);
      }
      await t.pumpAndSettle();
      expect(owner.sdkReviewCurrent, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      expect(owner.canDiagnose, isTrue);
      expect(owner.diagnosticRequest, same(current));
      expect(owner.includeCapturedSupport, isFalse);
      expect(records.writes, hasLength(checks));

      switch (action) {
        case 'review':
          await t.tap(start);
          await t.pumpAndSettle();
          expect(find.text('Allow one SDK review read'), findsOneWidget);
          await t.tap(find.text('Cancel'));
        case 'reload':
          await t.ensureVisible(reload);
          await t.tap(reload);
        case 'support':
          await t.tap(find.text('Include captured Dart support files'));
        case 'folder':
          await t.showKeyboard(field);
          // A real edit may arrive before the busy frame disables the field.
          final reload = owner.reloadSavedObservation();
          expect(owner.busy, isTrue);
          t.testTextInput.enterText('/installed/other-sdk');
          await reload;
      }
      await t.pumpAndSettle();
      expect(owner.sdkReviewCurrent, isFalse);
      expect(owner.canDiagnose, isFalse);
      expect(owner.diagnosticRequest, isNull);
      expect(owner.includeCapturedSupport, action == 'support');
      expect(
        oldField.controller!.text,
        action == 'folder' ? '/installed/other-sdk' : folder,
      );
      expect((host.reviews, host.analyses), (2, 0));
      expect(records.writes, everyElement(isEmpty));
    });
  }

  for (final toggle in [false, true]) {
    testWidgets('retired SDK input cannot change replacement toggle=$toggle', (
      t,
    ) async {
      final fixture = Fixture(capturedSupport: true);
      final records = recordsForDiagnosticFixture(fixture);
      final old = f.controller(records, f.Host(), fixture: fixture);
      final host = f.Host();
      final next = f.controller(records, host, fixture: fixture);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: old)),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Include captured Dart support files'));
      final field = t.widget<TextField>(find.byType(TextField)).onChanged!;
      final support = t
          .widget<CheckboxListTile>(find.byType(CheckboxListTile))
          .onChanged!;
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedDartDiagnosticsScreen(controller: next),
        ),
      );
      await t.pumpAndSettle();
      await f.sdkReady(next);
      await t.pumpAndSettle();
      final request = next.diagnosticRequest;
      expect(request, isNotNull);
      if (toggle) {
        support(true);
      } else {
        field('/obsolete');
      }
      await t.pumpAndSettle();
      expect(next.includeCapturedSupport, isFalse);
      expect(next.diagnosticRequest, same(request));
      expect(host.analyses, 0);
    });
  }

  group('linked consent', _linkedPromptTests);
  VoidCallback stop(WidgetTester t) => t
      .widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Stop current work'),
      )
      .onPressed!;

  testWidgets('retained SDK Stop cannot cancel the next analysis', (t) async {
    final host = f.Host(), c = f.controller(ready(), host);
    await t.pumpWidget(
      MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
    );
    await t.pumpAndSettle();
    await f.sdkReady(c);
    await c.diagnose(c.diagnosticRequest!);
    final previous = c.lastObserved!;
    final review = Completer<ImportedLinkedDartSdkReviewObservation>();
    host.review = (_) => review.future;
    final request = (await c.prepareSdkReview('/installed/dart-sdk'))!;
    final reviewing = c.reviewSdk(request);
    await t.pump();
    final stale = stop(t);
    review.complete(f.reviewed(request));
    await reviewing;

    // The SDK button is still mounted when the next operation starts.
    final result = Completer<ImportedLinkedDartDiagnosticsObservation>();
    host.analysis = (_) => result.future;
    final scope = c.diagnosticRequest!;
    final analysis = c.diagnose(scope);
    await t.idle();
    expect(host.analyses, 2);
    stale();
    await t.pump();
    expect(host.cancels, 0);
    expect(c.canStop, isTrue);

    final cleanup = Completer<void>();
    host.cancelling = () => cleanup.future;
    final current = stop(t);
    current();
    current();
    result.complete(f.analyzed(scope));
    await analysis;
    expect(host.cancels, 1);
    expect(c.lastObserved, same(previous));
    expect(c.resultCurrent, isFalse);
    expect(c.store.readBusy, isTrue);
    cleanup.complete();
    await c.cleanupFuture;
    expect(c.store.readBusy, isFalse);
    expect(c.canPrepareSdkReview, isTrue);
    await t.pumpWidget(const SizedBox());
    expect(current, returnsNormally);
    await c.cleanupFuture;
    expect(host.cancels, 1);
  });

  for (final phase in ['preparation', 'confirmation']) {
    testWidgets('retained analysis Stop cannot invalidate save $phase', (
      t,
    ) async {
      final records = SavingRecords()..values.addAll(ready().values);
      final host = f.Host(), c = f.controller(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await f.sdkReady(c);
      final result = Completer<ImportedLinkedDartDiagnosticsObservation>();
      host.analysis = (_) => result.future;
      final scope = c.diagnosticRequest!;
      final analysis = c.diagnose(scope);
      await t.pump();
      final stale = stop(t);
      result.complete(f.analyzed(scope));
      await analysis;
      final preparation = c.prepareObservationSave();
      if (phase == 'preparation') stale();
      final selection = await preparation;
      expect(selection, isNotNull);
      expect(records.saves, 0);
      final save = c.saveObservation(selection!, consent: true);
      if (phase == 'confirmation') stale();
      expect(await save, isTrue);
      expect(records.saves, 1);
      expect(c.resultCurrent, isTrue);
      expect(c.savedObservation!.recordJson, selection.record.recordJson);
      expect(host.cancels, 0);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('retained withdrawal cannot cancel a retry of the same save', (
    t,
  ) async {
    final records = SavingRecords()..values.addAll(ready().values);
    final c = f.controller(records, f.Host());
    await t.pumpWidget(
      MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
    );
    await t.pumpAndSettle();
    await f.sdkReady(c);
    await c.diagnose(c.diagnosticRequest!);
    final selection = (await c.prepareObservationSave())!;
    final gate = Completer<void>();
    records.beforeUpdate = () async {
      await gate.future;
      throw StateError('Write failed');
    };
    VoidCallback withdraw() => t
        .widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Withdraw save confirmation'),
        )
        .onPressed!;
    final first = c.saveObservation(selection, consent: true);
    await t.pump();
    final stale = withdraw();
    gate.complete();
    expect(await first, isFalse);
    expect(records.saves, 0);
    final retry = Completer<void>();
    records.beforeUpdate = () => retry.future;
    final next = c.saveObservation(selection, consent: true);
    stale();
    await t.pump();
    expect(c.saveError, isNull);
    final current = withdraw();
    current();
    current();
    retry.complete();
    expect(await next, isFalse);
    expect(records.saves, 0);
    expect(c.saveError, contains('withdrawn'));
    expect(c.resultCurrent, isTrue);
    records.beforeUpdate = null;
    final fresh = (await c.prepareObservationSave())!;
    final save = c.saveObservation(fresh, consent: true);
    current();
    expect(await save, isTrue);
    expect(records.saves, 1);
    await t.pumpWidget(const SizedBox());
    expect(current, returnsNormally);
  });

  testWidgets('owned recovery requires a fresh retry after refusal', (t) async {
    final host = f.Host()
      ..review = (r) async => f.reviewed(r, reason: 'cleanup_uncertain');
    host.confirmsRecovery = false;
    final c = f.controller(ready(), host);
    await t.pumpWidget(
      MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
    );
    await t.pumpAndSettle();
    await f.sdkReady(c);
    await t.pumpAndSettle();
    final button = find.widgetWithText(OutlinedButton, 'Recover owned cleanup');
    final stale = t.widget<OutlinedButton>(button).onPressed!;
    await c.recover();
    expect(host.recoveries, 1);
    host.confirmsRecovery = true;
    stale();
    await t.pumpAndSettle();
    expect(host.recoveries, 1);
    expect(c.store.readBusy, isTrue);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(host.recoveries, 2);
    expect(c.store.readBusy, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('retained recovery cannot release a replacement owner', (
    t,
  ) async {
    final records = ready();
    f.Host uncertain() =>
        f.Host()..disposing = () async => throw StateError('Uncertain cleanup');
    final original = uncertain();
    await f.close(f.controller(records, original));
    final c = f.controller(records, f.Host());
    await t.pumpWidget(
      MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
    );
    await t.pumpAndSettle();
    final button = find.widgetWithText(
      OutlinedButton,
      'Recover previous diagnostics cleanup',
    );
    final stale = t.widget<OutlinedButton>(button).onPressed!;
    await c.recoverRetainedCleanup();
    expect(original.recoveries, 1);
    final replacement = uncertain();
    await f.close(f.controller(records, replacement));
    expect(c.canRecoverRetainedCleanup, isTrue);
    stale();
    await t.pumpAndSettle();
    expect(replacement.recoveries, 0);
    expect(c.store.readBusy, isTrue);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(replacement.recoveries, 1);
    expect(c.store.readBusy, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('retained recovery expires after another viewer retries', (
    t,
  ) async {
    final records = ready();
    final original = f.Host()
      ..confirmsRecovery = false
      ..disposing = () async => throw StateError('Uncertain cleanup');
    await f.close(f.controller(records, original));
    final c = f.controller(records, f.Host());
    final other = f.controller(records, f.Host());
    addTearDown(() => f.close(other));
    await t.pumpWidget(
      MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
    );
    await t.pumpAndSettle();
    final button = find.widgetWithText(
      OutlinedButton,
      'Recover previous diagnostics cleanup',
    );
    final stale = t.widget<OutlinedButton>(button).onPressed!;
    await other.recoverRetainedCleanup();
    expect(original.recoveries, 1);
    original.confirmsRecovery = true;
    stale();
    await t.pumpAndSettle();
    expect(original.recoveries, 1);
    expect(c.store.readBusy, isTrue);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(original.recoveries, 2);
    expect(c.store.readBusy, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('retained Stop cannot withdraw a later cleanup recovery', (
    t,
  ) async {
    final records = ready();
    final original = f.Host()
      ..confirmsRecovery = false
      ..disposing = () async => throw StateError('Uncertain cleanup');
    await f.close(f.controller(records, original));
    final host = f.Host(), c = f.controller(records, host);
    await t.pumpWidget(
      MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
    );
    await t.pumpAndSettle();
    final gate = Completer<void>();
    original.recovering = () => gate.future;
    final first = c.recoverRetainedCleanup();
    await t.pump();
    final stale = stop(t);
    gate.complete();
    await first;
    expect(c.canRecoverRetainedCleanup, isTrue);

    final retry = Completer<void>();
    original.confirmsRecovery = true;
    original.recovering = () => retry.future;
    final next = c.recoverRetainedCleanup();
    stale();
    expect(c.canStop, isTrue);
    expect(c.store.readBusy, isTrue);
    retry.complete();
    await next;
    expect(c.store.readBusy, isFalse);
    expect(c.canPrepareSdkReview, isTrue);
    expect(c.canDiagnose, isFalse);
    expect(original.recoveries, 2);
    expect(host.recoveries + host.cancels + original.cancels, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'navigation exposes explicit recovery for the original uncertain cleanup owner',
    (t) async {
      final records = ready();
      final oldHost = f.Host()
        ..disposing = () async {
          throw StateError('Original cleanup uncertain');
        };
      final old = f.controller(records, oldHost);
      final nextHost = f.Host();
      final next = f.controller(records, nextHost);
      final before = Map.of(records.values);
      const key = ValueKey('cleanup-navigation');
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedDartDiagnosticsScreen(key: key, controller: old),
        ),
      );
      await t.pumpAndSettle();
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedDartDiagnosticsScreen(key: key, controller: next),
        ),
      );
      await t.pumpAndSettle();
      expect(old.isDisposed, true);
      expect(next.workerBlocked, true);
      expect(find.text('Recover previous diagnostics cleanup'), findsOneWidget);
      await t.tap(find.text('Recover previous diagnostics cleanup'));
      await t.pumpAndSettle();
      expect(oldHost.recoveries, 1);
      expect(nextHost.recoveries, 0);
      expect(next.store.readBusy, false);
      expect(next.sdkReviewCurrent, false);
      expect(next.canDiagnose, false);
      expect(records.values, before);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  for (final analysis in [false, true]) {
    testWidgets(
      'replaced linked owner cannot inherit open ${analysis ? 'analysis' : 'SDK'} consent',
      (t) async {
        final records = ready(), oldHost = f.Host(), nextHost = f.Host();
        final old = f.controller(records, oldHost);
        final next = f.controller(records, nextHost);
        final before = Map.of(records.values);
        const key = ValueKey('linked-owner');
        await t.pumpWidget(
          MaterialApp(
            home: ImportedLinkedDartDiagnosticsScreen(
              key: key,
              controller: old,
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), '/installed/dart-sdk');
        await t.tap(find.text('Review SDK read scope'));
        await t.pumpAndSettle();
        if (analysis) {
          await t.tap(find.text('Allow one SDK review read'));
          await t.pumpAndSettle();
          await reveal(t, find.text('Review isolated analysis scope'));
          await t.tap(find.text('Review isolated analysis scope'));
          await t.pumpAndSettle();
        }
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.pumpWidget(
          MaterialApp(
            home: ImportedLinkedDartDiagnosticsScreen(
              key: key,
              controller: next,
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(
          find.text(
            analysis
                ? 'Allow one isolated analysis'
                : 'Allow one SDK review read',
          ),
        );
        await t.pumpAndSettle();
        expect(old.isDisposed, isTrue);
        expect(oldHost.reviews, analysis ? 1 : 0);
        expect(oldHost.analyses, 0);
        expect((nextHost.reviews, nextHost.analyses), (0, 0));
        expect(next.preparedSdkRequest, isNull);
        expect(next.diagnosticRequest, isNull);
        expect(records.values, before);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await t.pumpAndSettle();
      },
    );
  }
  testWidgets(
    'saved captured scope stays visible without current inputs or authority',
    (t) async {
      final fixture = Fixture(capturedSupport: true);
      final request = fixture.diagnostics(includeCapturedSupport: true);
      final saved = SavedLinkedDartObservation.capture(
        ImportedLinkedDartDiagnosticsObservation.fromJson(
          jsonEncode(diagnosticsData(request)),
          request: request,
        ),
      );
      final records = SavingRecords()
        ..values.addAll(recordsForDiagnosticFixture(fixture).values);
      records.values[SavedLinkedDartObservationStore.key(saved.root)] =
          saved.recordJson;
      records.values[InspectedFolderStore.key] = '[]';
      final host = f.Host()
        ..supported = false
        ..analysisSupported = false;
      final c = f.controller(records, host, fixture: fixture);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      expect(c.savedObservation!.recordJson, saved.recordJson);
      await reveal(
        t,
        find.textContaining(
          'Historical provenance does not restore review consent',
        ),
      );
      expect(
        find.textContaining(
          'Historical provenance does not restore review consent',
        ),
        findsOneWidget,
      );
      await reveal(
        t,
        find.text(
          'Context selected file: ${request.supportManifest!.selectedPath}',
        ),
      );
      expect(
        find.text(
          'Context selected file: ${request.supportManifest!.selectedPath}',
        ),
        findsOneWidget,
      );
      await reveal(t, find.textContaining(request.supportManifest!.digest));
      expect(
        find.textContaining(request.supportManifest!.digest),
        findsOneWidget,
      );
      await reveal(
        t,
        find.textContaining(request.supportManifest!.files.single.digest),
      );
      expect(
        find.textContaining(request.supportManifest!.files.single.digest),
        findsOneWidget,
      );
      expect((host.reviews, host.analyses), (0, 0));
      expect(c.canDiagnose, false);
      expect(c.sdkReviewCurrent, false);
      expect(c.includeCapturedSupport, false);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'captured peers require explicit scope and frozen confirmation before dispatch',
    (t) async {
      final fixture = Fixture(capturedSupport: true), host = f.Host();
      final records = recordsForDiagnosticFixture(fixture);
      final c = f.controller(records, host, fixture: fixture);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Include captured Dart support files'));
      await t.tap(find.text('Include captured Dart support files'));
      await t.pumpAndSettle();
      expect(c.includeCapturedSupport, true);
      expect((host.reviews, host.analyses), (0, 0));
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/installed/dart-sdk');
      await reveal(t, find.text('Review SDK read scope'));
      await t.tap(find.text('Review SDK read scope'));
      await t.pumpAndSettle();
      await t.tap(find.text('Allow one SDK review read'));
      await t.pumpAndSettle();
      final manifest = c.diagnosticRequest!.supportManifest!;
      await reveal(t, find.text('Review isolated analysis scope'));
      await t.tap(find.text('Review isolated analysis scope'));
      await t.pumpAndSettle();
      expect(
        find.text('Explicit captured Dart context (data only):'),
        findsOneWidget,
      );
      expect(find.textContaining(manifest.digest), findsOneWidget);
      expect(find.textContaining(manifest.files.single.digest), findsOneWidget);
      expect(host.analyses, 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(host.analyses, 0);
      await reveal(t, find.text('Review isolated analysis scope'));
      await t.tap(find.text('Review isolated analysis scope'));
      await t.pumpAndSettle();
      await t.tap(find.text('Allow one isolated analysis'));
      await t.pumpAndSettle();
      expect(host.analyses, 1);
      final beforeSave = Map.of(records.values);
      await reveal(t, find.text('Review observation save'));
      await t.tap(find.text('Review observation save'));
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining(manifest.digest),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining(manifest.files.single.digest),
        ),
        findsOneWidget,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(records.values, beforeSave);
      expect(records.writes, everyElement(isEmpty));
      expect(host.analyses, 1);
      await reveal(t, find.textContaining(manifest.digest));
      expect(find.textContaining(manifest.digest), findsOneWidget);
      expect(
        c.result!.request.supportManifest!.recordJson,
        manifest.recordJson,
      );

      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  for (final scenario in ['same comparison', 'other edit', 'other receipt']) {
    testWidgets('saved findings identify their own source for $scenario', (
      t,
    ) async {
      final saved = linkedSavedFixture();
      final source = saved.request.comparison;
      final fixture = Fixture(
        replacement: scenario == 'other edit'
            ? 'void main() { print(42); }\n'
            : null,
      );
      expect(fixture.compared.selectedPath, source.selectedPath);
      expect(
        fixture.compared.afterHash == source.afterHash,
        scenario != 'other edit',
      );
      final records = SavingRecords()
        ..values.addAll(recordsForDiagnosticFixture(fixture).values);
      records.values[SavedLinkedDartObservationStore.key(saved.root)] =
          saved.recordJson;
      final host = f.Host();
      final c = ImportedLinkedDartDiagnosticsController(
        compared: fixture.compared,
        observation: scenario == 'other receipt'
            ? parse(
                receipt(fixture.compared)
                  ..['recorded_at'] = '2026-11-23T00:00:00.000Z',
                fixture.compared,
              )
            : fixture.observed,
        store: storeFor(records),
        host: host,
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Saved historical observation'));
      expect(find.text('Saved file: ${source.selectedPath}'), findsOneWidget);
      expect(find.text('Source commit: ${source.commit}'), findsOneWidget);
      expect(
        find.text('Edited file SHA-256: ${source.afterHash}'),
        findsOneWidget,
      );
      expect(
        find.textContaining('from a different comparison'),
        scenario == 'same comparison' ? findsNothing : findsOneWidget,
      );
      await reveal(t, find.text('Ask about saved observation'));
      expect(
        t
            .widget<OutlinedButton>(
              find.widgetWithText(
                OutlinedButton,
                'Ask about saved observation',
              ),
            )
            .onPressed,
        isNotNull,
      );
      expect((host.reviews, host.analyses, records.saves), (0, 0, 0));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'saved linked history remains readable without current inputs or restored consent',
    (t) async {
      final records = SavingRecords()..values.addAll(ready().values);
      final saved = linkedSavedFixture();
      records.values[SavedLinkedDartObservationStore.key(saved.root)] =
          saved.recordJson;
      records.values[InspectedFolderStore.key] = '[]';
      final host = f.Host(), c = f.controller(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      final target = find.text('Saved historical observation');
      await reveal(t, target);
      await t.pumpAndSettle();
      expect(target, findsOneWidget);
      expect(c.savedObservation!.recordJson, saved.recordJson);
      expect(c.canDiagnose, false);
      expect(c.sdkReviewCurrent, false);
      expect(host.reviews, 0);
      expect(host.analyses, 0);
      expect(records.saves, 0);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'incomplete URI guidance follows the result through save and history',
    (t) async {
      final records = SavingRecords()..values.addAll(ready().values);
      final host = f.Host()
        ..analysis = (r) async {
          final data = diagnosticsData(r)
            ..['status'] = 'incomplete'
            ..['diagnostics'] = [row(code: 'uri_does_not_exist')];
          return ImportedLinkedDartDiagnosticsObservation.fromJson(
            jsonEncode(data),
            request: r,
          );
        };
      final c = f.controller(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await f.sdkReady(c);
      await c.diagnose(c.diagnosticRequest!);
      await t.pumpAndSettle();
      final warning = find.textContaining(
        'Check the full project before changing imports.',
      );
      await reveal(t, find.text('Current isolated-file result: incomplete'));
      expect(warning, findsOneWidget);
      final save = find.text('Review observation save');
      await t.scrollUntilVisible(
        save,
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      await t.tap(save);
      await t.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(AlertDialog), matching: warning),
        findsOneWidget,
      );
      expect(records.saves, 0);
      await t.tap(find.text('Save observation locally'));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      final next = f.controller(records, host);
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedDartDiagnosticsScreen(controller: next),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Historical isolated-file result: incomplete'));
      expect(warning, findsOneWidget);
      expect(next.canDiagnose, false);
      expect(records.saves, 1);
      expect(host.analyses, 1);
    },
  );

  testWidgets(
    'separate linked save dialog cancels without writes and saves exactly once',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final records = SavingRecords()..values.addAll(ready().values),
          host = f.Host();
      final c = f.controller(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      Future<void> tapScreen(String text) async {
        final target = find.text(text);
        await reveal(t, target);
        await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }

      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/installed/dart-sdk');
      await tapScreen('Review SDK read scope');
      await t.tap(find.text('Allow one SDK review read'));
      await t.pumpAndSettle();
      await tapScreen('Review isolated analysis scope');
      await t.tap(find.text('Allow one isolated analysis'));
      await t.pumpAndSettle();
      expect(host.analyses, 1);
      expect(records.saves, 0);
      await tapScreen('Review observation save');
      expect(find.text('Save historical observation?'), findsOneWidget);
      expect(
        find.textContaining('linked copy/edit/comparison provenance locally.'),
        findsOneWidget,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(records.saves, 0);
      await tapScreen('Review observation save');
      await t.tap(find.text('Save observation locally'));
      await t.pumpAndSettle();
      expect(records.saves, 1);
      expect(host.reviews, 1);
      expect(host.analyses, 1);
      expect(c.savedObservation, isNotNull);
      final previous = c.savedObservation!.recordJson;
      await f.sdkReady(c);
      await c.diagnose(c.diagnosticRequest!);
      await t.pumpAndSettle();
      await tapScreen('Review observation save');
      expect(find.text('Replace saved observation?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(c.savedObservation!.recordJson, previous);
      expect(records.saves, 1);
      await tapScreen('Review observation save');
      await t.tap(find.text('Replace observation locally'));
      await t.pumpAndSettle();
      expect(records.saves, 2);
      expect(c.savedObservation!.recordJson, isNot(previous));
      expect(host.analyses, 2);

      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets('linked historical diagnostics retain their own SDK provenance', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final records = ready(), host = f.Host();
    host.review = (request) async {
      final data = reviewData(request);
      final identity =
          jsonDecode(data['sdk_identity'] as String) as Map<String, dynamic>;
      final first = request.sdkRoot.endsWith('-a');
      identity['runtime_sha256'] = (first ? 'a' : 'd') * 64;
      identity['analyzer_sha256'] = (first ? 'b' : 'e') * 64;
      identity['library_manifest_sha256'] = (first ? 'c' : 'f') * 64;
      data['sdk_identity'] = jsonEncode(identity);
      return ImportedLinkedDartSdkReviewObservation.fromJson(
        jsonEncode(data),
        request: request,
      );
    };
    final c = f.controller(records, host);
    await t.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedLinkedDartDiagnosticsScreen(controller: c),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tapScreen(String label) async {
      final target = find.text(label);
      await reveal(t, target);
      await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    Future<void> diagnose(String sdk) async {
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), sdk);
      await tapScreen('Review SDK read scope');
      await t.tap(find.text('Allow one SDK review read'));
      await t.pumpAndSettle();
      await tapScreen('Review isolated analysis scope');
      await t.tap(find.text('Allow one isolated analysis'));
      await t.pumpAndSettle();
    }

    await diagnose('/installed/sdk-a');
    final historical = c.result!;
    final before = Map.of(records.values);
    host.analysis = (request) async =>
        f.analyzed(request, reason: 'unavailable');
    await diagnose('/installed/sdk-b');
    expect(c.lastObserved, same(historical));
    expect(c.result!.status.name, 'unavailable');
    expect(c.result!.request.sdk.root, '/installed/sdk-b');
    expect(host.reviews, 2);
    expect(host.analyses, 2);
    expect(records.values, before);
    await reveal(t, find.text('Historical isolated-file result: clean'));
    expect(find.text('Diagnostic SDK: /installed/sdk-a'), findsOneWidget);
    Future<void> showLabel(String label, {bool reverse = false}) async {
      final target = find.text(label);
      await t.scrollUntilVisible(
        target,
        reverse ? -180 : 180,
        scrollable: find.byType(Scrollable).first,
      );
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      expect(target, findsOneWidget);
    }

    await showLabel('Diagnostic SDK: /installed/sdk-a');
    await showLabel('Diagnostic runtime SHA-256: ${'a' * 64}');
    await showLabel('Diagnostic analyzer SHA-256: ${'b' * 64}');
    await showLabel('Diagnostic libraries SHA-256: ${'c' * 64}');
    await showLabel('Diagnostic SDK: /installed/sdk-b', reverse: true);
    await showLabel('Diagnostic runtime SHA-256: ${'d' * 64}');
    await showLabel('Diagnostic analyzer SHA-256: ${'e' * 64}');
    await showLabel('Diagnostic libraries SHA-256: ${'f' * 64}');
    expect(records.values, before);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
    await c.cleanupFuture;
  });

  testWidgets(
    'opening and cancellation have zero SDK effects; SDK and analysis require distinct confirmations',
    (tester) async {
      final records = ready(), host = f.Host();
      final c = f.controller(records, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(host.reviews, 0);
      expect(host.analyses, 0);
      await tester.enterText(find.byType(TextField), '/installed/dart-sdk');
      await tester.tap(find.text('Review SDK read scope'));
      await tester.pumpAndSettle();
      expect(
        find.text('Read SDK identity and both saved copies?'),
        findsOneWidget,
      );
      expect(host.reviews, 0);
      expect(
        find.textContaining('SDK programs are not executed.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.preparedSdkRequest, isNull);
      expect(host.reviews, 0);
      await tester.tap(find.text('Review SDK read scope'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow one SDK review read'));
      await tester.pumpAndSettle();
      expect(host.reviews, 1);
      expect(host.analyses, 0);
      await reveal(tester, find.text('Current SDK read: reviewed'));
      expect(find.text('Current SDK read: reviewed'), findsOneWidget);
      await reveal(tester, find.text('Review isolated analysis scope'));
      await tester.tap(find.text('Review isolated analysis scope'));
      await tester.pumpAndSettle();
      expect(
        find.text('Run isolated selected-file diagnostics?'),
        findsOneWidget,
      );
      expect(host.analyses, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.analyses, 0);
      expect(records.writes, everyElement(isEmpty));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('changed inputs while SDK consent is open never dispatch', (
    tester,
  ) async {
    final records = ready(), host = f.Host();
    final c = f.controller(records, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '/installed/dart-sdk');
    await tester.tap(find.text('Review SDK read scope'));
    await tester.pumpAndSettle();
    records.values[InspectedFolderStore.key] = '[]';
    await tester.tap(find.text('Allow one SDK review read'));
    await tester.pumpAndSettle();
    expect(host.reviews, 0);
    expect(c.preparedSdkRequest, isNull);
    expect(c.sdkReview, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'unadmitted analysis remains disabled after successful SDK review',
    (tester) async {
      final host = f.Host()..analysisSupported = false;
      final c = f.controller(ready(), host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedDartDiagnosticsScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '/installed/dart-sdk');
      await tester.tap(find.text('Review SDK read scope'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow one SDK review read'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review isolated analysis scope'));
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(
                FilledButton,
                'Review isolated analysis scope',
              ),
            )
            .onPressed,
        isNull,
      );
      expect(host.reviews, 1);
      expect(host.analyses, 0);
      await tester.scrollUntilVisible(
        find.textContaining('pending native confinement'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('pending native confinement'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unsupported host and narrow scaled view remain readable without effects',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final host = f.Host()
        ..supported = false
        ..analysisSupported = false;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ImportedLinkedDartDiagnosticsScreen(
            controller: f.controller(ready(), host),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review SDK read scope'));
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review SDK read scope'),
            )
            .onPressed,
        isNull,
      );
      expect(host.reviews, 0);
      expect(host.analyses, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
