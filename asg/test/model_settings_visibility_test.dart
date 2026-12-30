// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/views/model_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'model_settings_admission_test.dart' show AdmissionRecords;

Future<void> _open(WidgetTester tester, AdmissionRecords records) async {
  await tester.pumpWidget(const MaterialApp(home: Scaffold()));
  unawaited(
    showDialog<void>(
      context: tester.element(find.byType(Scaffold)),
      builder: (_) => ModelSettings(
        store: ModelSettingsStore(records),
        createProvider: (config) => LocalModelProvider(
          config,
          client: MockClient((_) async => fail('Unexpected probe request')),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('narrow settings explain launch and fixed output scope', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 820);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final records = AdmissionRecords();
    await _open(tester, records);

    Future<void> reveal(Finder guidance) async {
      expect(guidance, findsOneWidget);
      await tester.ensureVisible(guidance);
      await tester.pumpAndSettle();
      final viewport = tester.getRect(
        find
            .ancestor(
              of: guidance,
              matching: find.byType(SingleChildScrollView),
            )
            .first,
      );
      final bounds = tester.getRect(guidance);
      expect(bounds.top, greaterThanOrEqualTo(viewport.top - 0.01));
      expect(bounds.bottom, lessThanOrEqualTo(viewport.bottom + 0.01));
    }

    await reveal(find.textContaining('In the macOS app, open Set up runtime'));
    expect(find.textContaining('choose or download a model'), findsOneWidget);
    expect(
      find.textContaining('verified launch with an absolute Python path'),
      findsOneWidget,
    );
    expect(find.textContaining('does not install a runtime'), findsNothing);
    await reveal(find.text('Fixed output tokens'));
    await reveal(
      find.textContaining(
        'saved limit for imported project advisory questions you approve',
      ),
    );
    expect(
      find.textContaining(
        'Ask and project chat request the remaining checkpoint context',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('other chat connections'), findsOneWidget);
    expect(find.textContaining('separate limits'), findsOneWidget);
    expect(find.text('Chat output tokens (other servers)'), findsNothing);
    expect(records.values, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final (action, size) in [
    ('Test model', const Size(960, 740)),
    ('Test JSON format', const Size(560, 440)),
  ]) {
    testWidgets('$action reveals runtime refusal without losing the draft', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final previous = LocalModelProvider.admission;
      addTearDown(() => LocalModelProvider.admission = previous);
      LocalModelProvider.admission = (
        permits: (_) async => false,
        canDispatch: (_) => false,
      );
      final records = AdmissionRecords();
      await _open(tester, records);
      final title = find.text('Local model connection');
      final top = tester.getTopLeft(title);
      final model = tester
          .widget<TextField>(find.byType(TextField).at(1))
          .controller!;
      model.text = 'unsaved-model';
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(title), top);

      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      final refusal = find.textContaining('No test prompt was sent');
      expect(refusal, findsOneWidget);
      final viewport = tester.getRect(
        find
            .ancestor(of: refusal, matching: find.byType(SingleChildScrollView))
            .first,
      );
      final bounds = tester.getRect(refusal);
      expect(bounds.top, greaterThanOrEqualTo(viewport.top));
      expect(bounds.bottom, lessThanOrEqualTo(viewport.bottom + 0.01));
      expect(model.text, 'unsaved-model');
      expect(records.values, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a late runtime refusal cannot scroll a reopened dialog', (
    tester,
  ) async {
    final previous = LocalModelProvider.admission;
    addTearDown(() => LocalModelProvider.admission = previous);
    final gate = Completer<bool>();
    LocalModelProvider.admission = (
      permits: (_) => gate.future,
      canDispatch: (_) => false,
    );
    final records = AdmissionRecords();
    await _open(tester, records);
    await tester.tap(find.text('Test model'));
    await tester.pump();
    expect(find.text('Stop test'), findsOneWidget);
    await tester.tap(find.text('Close'));
    gate.complete(false);
    await tester.pumpAndSettle();
    expect(find.byType(ModelSettings), findsNothing);
    await _open(tester, records);
    expect(find.text('Local model connection').hitTestable(), findsOneWidget);
    expect(find.textContaining('No test prompt was sent'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
