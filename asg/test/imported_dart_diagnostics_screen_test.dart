// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_dart_diagnostics_screen.dart';
import 'package:asg/models/imported_dart_diagnostics.dart';
import 'package:asg/services/imported_commit_edit_comparison_store.dart';
import 'package:asg/services/saved_dart_observation_store.dart';

import 'imported_commit_edit_comparison_controller_test.dart'
    show comparisonRecords;
import 'imported_dart_diagnostics_controller_test.dart'
    show DiagnosticHost, diagnosticController, supportControllerFixture;

Future<void> reveal(WidgetTester t, Finder finder) async {
  await t.scrollUntilVisible(
    finder,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await Scrollable.ensureVisible(t.element(finder), alignment: 0.5);
  await t.pump();
}

void main() {
  testWidgets(
    'captured support opt-in has separate exact consent and historical scope without restored consent',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final f = await supportControllerFixture(),
          c = f.controller,
          before = Map.of(f.records.values);
      await t.pumpWidget(
        MaterialApp(home: ImportedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = find.text(label);
        await reveal(t, target);
        await t.tap(target);
        await t.pumpAndSettle();
      }

      expect(c.includeCapturedSupport, false);
      await tap('Include captured Dart support files');
      expect(c.includeCapturedSupport, true);
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/trusted/sdk');
      await tap('Review SDK identity');
      await tap('Review diagnostics consent');
      expect(find.text('Captured support scope'), findsOneWidget);
      expect(find.text('Selected file: lib/src/main.dart'), findsOneWidget);
      expect(find.textContaining('lib/src/helper.dart:'), findsOneWidget);
      expect(
        find.textContaining('Errors in support files may be absent'),
        findsOneWidget,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(f.host.calls, 0);
      expect(f.records.values, before);
      await tap('Review diagnostics consent');
      await t.tap(find.text('Run isolated diagnostics'));
      await t.pumpAndSettle();
      expect(f.host.calls, 1);
      expect(c.resultRequest!.supportManifest, isNotNull);
      await tap('Review observation save');
      expect(
        find.textContaining('support file bodies are not included'),
        findsOneWidget,
      );
      await t.tap(find.text('Save observation locally'));
      await t.pumpAndSettle();
      expect(c.savedObservation!.request.supportManifest, isNotNull);
      final nextHost = DiagnosticHost(),
          next = diagnosticController(f.records, nextHost);
      await t.pumpWidget(
        MaterialApp(home: ImportedDartDiagnosticsScreen(controller: next)),
      );
      await t.pumpAndSettle();
      expect(next.includeCapturedSupport, false);
      expect(next.canDiagnose, false);
      expect(nextHost.calls, 0);
      expect(nextHost.reviews, 0);
      await reveal(t, find.text('Saved historical observation'));
      expect(find.text('Saved historical observation'), findsOneWidget);
      expect(
        next.savedObservation!.request.supportManifest!.selectedPath,
        'lib/src/main.dart',
      );
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'local save and replacement need separate consent and reopen as historical at double text',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h);
      Widget surface(Widget child) => MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: child,
      );
      await t.pumpWidget(surface(ImportedDartDiagnosticsScreen(controller: c)));
      await t.pumpAndSettle();
      final opening = Map.of(r.values);
      expect(c.savedObservation, isNull);
      expect(h.calls, 0);
      expect(r.values, opening);
      Future<void> top() async {
        t
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(0);
        await t.pumpAndSettle();
      }

      Future<void> tapScreen(String text) async {
        await top();
        await reveal(t, find.text(text));
        await t.tap(find.text(text));
        await t.pumpAndSettle();
      }

      Future<void> run(String sdk) async {
        await top();
        await reveal(t, find.byType(TextField));
        await t.enterText(find.byType(TextField), sdk);
        await tapScreen('Review SDK identity');
        await tapScreen('Review diagnostics consent');
        await t.tap(find.text('Run isolated diagnostics'));
        await t.pumpAndSettle();
      }

      await run('/trusted/sdk-A');
      final before = Map.of(r.values);
      await tapScreen('Review observation save');
      expect(find.text('Save historical observation?'), findsOneWidget);
      expect(
        find.textContaining('replacement source text below'),
        findsOneWidget,
      );
      expect(find.textContaining('does not rerun diagnostics'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(r.values, before);
      expect(c.savedObservation, isNull);
      expect(h.calls, 1);
      await tapScreen('Review observation save');
      await t.tap(find.text('Save observation locally'));
      await t.pumpAndSettle();
      final first = c.savedObservation!.recordJson;
      expect(r.values, {
        ...before,
        SavedDartObservationStore.key('/project'): first,
      });
      expect(h.calls, 1);
      expect(h.reviews, 1);
      await run('/trusted/sdk-B');
      await tapScreen('Review observation save');
      expect(find.text('Replace saved observation?'), findsOneWidget);
      expect(
        find.textContaining('replaces the previously saved observation'),
        findsOneWidget,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(c.savedObservation!.recordJson, first);
      expect(r.values[SavedDartObservationStore.key('/project')], first);
      await tapScreen('Review observation save');
      await t.tap(find.text('Replace observation locally'));
      await t.pumpAndSettle();
      final second = c.savedObservation!.recordJson;
      expect(second, isNot(first));
      expect(h.calls, 2);
      expect(h.reviews, 2);
      expect(r.values, {
        ...before,
        SavedDartObservationStore.key('/project'): second,
      });
      final nextHost = DiagnosticHost(),
          next = diagnosticController(r, nextHost);
      await t.pumpWidget(
        surface(ImportedDartDiagnosticsScreen(controller: next)),
      );
      await t.pumpAndSettle();
      expect(c.isDisposed, isTrue);
      expect(next.savedObservation!.recordJson, second);
      expect(next.request, isNull);
      expect(next.result, isNull);
      expect(next.canDiagnose, isFalse);
      expect(nextHost.calls, 0);
      expect(nextHost.reviews, 0);
      await tapScreen('Reload saved history');
      expect(r.values, {
        ...before,
        SavedDartObservationStore.key('/project'): second,
      });
      r.values[ImportedCommitEditComparisonStore.runtimeKey] = 'changed';
      await next.load();
      await t.pumpAndSettle();
      expect(next.error, isNotNull);
      expect(next.savedObservation!.recordJson, second);
      await top();
      await reveal(t, find.text('Saved historical observation'));
      expect(find.text('Saved historical observation'), findsOneWidget);
      await reveal(t, find.text('Observed SDK: /trusted/sdk-B'));
      expect(find.text('Observed SDK: /trusted/sdk-B'), findsOneWidget);
      expect(nextHost.calls, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('replaced diagnostics owner cannot inherit an open save dialog', (
    t,
  ) async {
    final r = await comparisonRecords(), h = DiagnosticHost();
    final c = diagnosticController(r, h);
    await t.pumpWidget(
      MaterialApp(home: ImportedDartDiagnosticsScreen(controller: c)),
    );
    await t.pumpAndSettle();
    await c.reviewSdk('/trusted/sdk');
    await c.diagnose(c.request!);
    await t.pumpAndSettle();
    final before = Map.of(r.values);
    await reveal(t, find.text('Review observation save'));
    await t.tap(find.text('Review observation save'));
    await t.pumpAndSettle();
    final nextHost = DiagnosticHost(), next = diagnosticController(r, nextHost);
    await t.pumpWidget(
      MaterialApp(home: ImportedDartDiagnosticsScreen(controller: next)),
    );
    await t.pumpAndSettle();
    expect(c.isDisposed, isTrue);
    await t.tap(find.text('Save observation locally'));
    await t.pumpAndSettle();
    expect(next.savedObservation, isNull);
    expect(next.canPrepareSave, isFalse);
    expect(r.values, before);
    expect(nextHost.calls, 0);
    expect(nextHost.reviews, 0);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'historical successful diagnostics keep SDK identity after unavailable retry',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await comparisonRecords(), h = DiagnosticHost();
      h.sdkForRoot = (root) => ImportedDartSdkIdentity.create(
        root: root,
        version: '3.13.5',
        runtimeHash: (root.endsWith('A') ? 'a' : 'd') * 64,
        analyzerHash: (root.endsWith('A') ? 'b' : 'e') * 64,
        libraryHash: (root.endsWith('A') ? 'c' : 'f') * 64,
        libraryFiles: 1,
        libraryBytes: 100,
      );
      final c = diagnosticController(r, h);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ImportedDartDiagnosticsScreen(controller: c),
        ),
      );
      await t.pumpAndSettle();
      Future<void> diagnose(String sdk) async {
        await reveal(t, find.byType(TextField));
        await t.enterText(find.byType(TextField), sdk);
        await reveal(t, find.text('Review SDK identity'));
        await Scrollable.ensureVisible(
          t.element(find.text('Review SDK identity')),
          alignment: 0.5,
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Review SDK identity'));
        await t.pumpAndSettle();
        await reveal(t, find.text('Review diagnostics consent'));
        await Scrollable.ensureVisible(
          t.element(find.text('Review diagnostics consent')),
          alignment: 0.5,
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Review diagnostics consent'));
        await t.pumpAndSettle();
        await t.tap(find.text('Run isolated diagnostics'));
        await t.pumpAndSettle();
      }

      await diagnose('/trusted/sdk-A');
      final historical = c.result!, originalRequest = c.resultRequest!;
      final before = Map.of(r.values);
      h.resultStatus = 'unavailable';
      await diagnose('/trusted/sdk-B');
      expect(c.result!.status.name, 'unavailable');
      expect(c.lastObserved, same(historical));
      expect(c.resultRequest!.sdk.root, '/trusted/sdk-B');
      expect(h.reviews, 2);
      expect(h.calls, 2);
      expect(r.values, before);
      await reveal(t, find.text('Historical isolated diagnostics: clean'));
      expect(
        find.text('Historical isolated diagnostics: clean'),
        findsOneWidget,
      );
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

      await showLabel('Diagnostics request SHA-256: ${originalRequest.digest}');
      await showLabel('Observed SDK: /trusted/sdk-A');
      await showLabel(
        'Observed runtime SHA-256: ${originalRequest.sdk.runtimeHash}',
      );
      await showLabel(
        'Observed analyzer SHA-256: ${originalRequest.sdk.analyzerHash}',
      );
      await showLabel(
        'Observed libraries SHA-256: ${originalRequest.sdk.libraryHash}',
      );
      await showLabel('Observed SDK: /trusted/sdk-B', reverse: true);
      await showLabel('Observed runtime SHA-256: ${'d' * 64}');
      await showLabel('Observed analyzer SHA-256: ${'e' * 64}');
      await showLabel('Observed libraries SHA-256: ${'f' * 64}');
      expect(r.values, before);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'SDK folder edits retain diagnostic evidence as historical at narrow double text',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ImportedDartDiagnosticsScreen(controller: c),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/trusted/sdk');
      await reveal(t, find.text('Review SDK identity'));
      await t.tap(find.text('Review SDK identity'));
      await t.pumpAndSettle();
      await reveal(t, find.text('Review diagnostics consent'));
      await t.tap(find.text('Review diagnostics consent'));
      await t.pumpAndSettle();
      await t.tap(find.text('Run isolated diagnostics'));
      await t.pumpAndSettle();
      expect(c.resultCurrent, isTrue);
      final result = c.result, request = c.resultRequest;
      final before = Map.of(r.values);
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/trusted/other-sdk');
      await t.pumpAndSettle();
      expect(c.resultCurrent, isFalse);
      expect(c.request, isNull);
      expect(c.result, same(result));
      expect(c.resultRequest, same(request));
      expect(c.lastObserved, same(result));
      expect(c.canDiagnose, isFalse);
      expect(h.reviews, 1);
      expect(h.calls, 1);
      expect(r.values, before);
      final button = find.widgetWithText(
        FilledButton,
        'Review diagnostics consent',
      );
      expect(t.widget<FilledButton>(button).onPressed, isNull);
      await reveal(t, find.text('Historical isolated diagnostics: clean'));
      expect(find.text('Completed isolated diagnostics: clean'), findsNothing);
      expect(
        find.text('Historical isolated diagnostics: clean'),
        findsOneWidget,
      );
      await reveal(t, find.text('Observed SDK: /trusted/sdk'));
      expect(find.text('Observed SDK: /trusted/sdk'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'SDK review is explicit and cancelled consent cannot dispatch; confirmed consent produces isolated evidence',
    (t) async {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h);
      await t.pumpWidget(
        MaterialApp(home: ImportedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      expect(h.reviews, 0);
      expect(h.calls, 0);
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/trusted/sdk');
      await t.pump();
      await t.tap(find.text('Review SDK identity'));
      await t.pumpAndSettle();
      expect(h.reviews, 1);
      expect(h.calls, 0);
      await reveal(t, find.text('Review diagnostics consent'));
      await t.tap(find.text('Review diagnostics consent'));
      await t.pumpAndSettle();
      expect(find.text('Run isolated file diagnostics?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(h.calls, 0);
      await t.tap(find.text('Review diagnostics consent'));
      await t.pumpAndSettle();
      await t.tap(find.text('Run isolated diagnostics'));
      await t.pumpAndSettle();
      expect(h.calls, 1);
      expect(c.resultCurrent, true);
      await reveal(t, find.text('Completed isolated diagnostics: clean'));
      expect(
        find.text(
          'No findings in the isolated file. The project remains unverified.',
        ),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets(
    'edited SDK path discards review and stale dialog consent cannot start a worker',
    (t) async {
      final r = await comparisonRecords(), h = DiagnosticHost();
      final c = diagnosticController(r, h);
      await t.pumpWidget(
        MaterialApp(home: ImportedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/trusted/sdk');
      await t.tap(find.text('Review SDK identity'));
      await t.pumpAndSettle();
      expect(c.request, isNotNull);
      await t.enterText(find.byType(TextField), '/trusted/other-sdk');
      await t.pump();
      expect(c.request, isNull);
      await t.tap(find.text('Review SDK identity'));
      await t.pumpAndSettle();
      await t.tap(find.text('Review diagnostics consent'));
      await t.pumpAndSettle();
      r.values[ImportedCommitEditComparisonStore.runtimeKey] = 'changed';
      await t.tap(find.text('Run isolated diagnostics'));
      await t.pumpAndSettle();
      expect(h.calls, 0);
      expect(c.stale, true);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets(
    'unsupported view retains identity and never offers enabled native actions at narrow large text',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final r = await comparisonRecords(),
          h = DiagnosticHost()..available = false;
      final c = diagnosticController(r, h);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ImportedDartDiagnosticsScreen(controller: c),
        ),
      );
      await t.pumpAndSettle();
      await reveal(
        t,
        find.text(
          'Native diagnostics are unavailable on this platform. Saved histories remain readable.',
        ),
      );
      expect(c.canReview, false);
      expect(h.calls, 0);
      expect(h.reviews, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
  testWidgets(
    'Stop during SDK review remains available and cannot reveal late consent',
    (t) async {
      final r = await comparisonRecords(),
          h = DiagnosticHost()..reviewGate = Completer();
      final c = diagnosticController(r, h);
      await t.pumpWidget(
        MaterialApp(home: ImportedDartDiagnosticsScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), '/trusted/sdk');
      await t.tap(find.text('Review SDK identity'));
      await t.pump();
      await t.pump();
      await reveal(t, find.text('Stop diagnostics'));
      await t.tap(find.text('Stop diagnostics'));
      await t.pumpAndSettle();
      expect(h.calls, 0);
      expect(c.request, isNull);
      expect(c.busy, false);
      await t.pumpWidget(const SizedBox());
      await t.pump();
    },
  );
}
