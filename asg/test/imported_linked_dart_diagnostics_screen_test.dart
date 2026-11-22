// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_dart_diagnostics_screen.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_linked_dart_diagnostics_controller_test.dart' as f;
import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;
import 'imported_commit_copy_screen_test.dart' show reveal;

void main() {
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
