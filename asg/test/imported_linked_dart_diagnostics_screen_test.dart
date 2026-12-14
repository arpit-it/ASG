// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'saved_linked_dart_observation_store_test.dart'
    show SavingRecords, linkedSavedFixture;

import 'package:asg/services/saved_linked_dart_observation_store.dart';

import 'package:flutter/material.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/models/saved_linked_dart_observation.dart';

import 'imported_linked_dart_diagnostics_test.dart'
    show reviewData, diagnosticsData, Fixture;
import 'imported_linked_dart_diagnostics_store_test.dart'
    show recordsForDiagnosticFixture;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_dart_diagnostics_screen.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_linked_dart_diagnostics_controller_test.dart' as f;
import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;
import 'imported_commit_copy_screen_test.dart' show reveal;

void main() {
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
