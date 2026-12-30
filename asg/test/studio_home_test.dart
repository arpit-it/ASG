// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/runtime_recovery_controller.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/views/dashboard.dart';
import 'package:asg/views/studio_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class _Recovery extends Fake
    with ChangeNotifier
    implements RuntimeRecoveryController {
  int retries = 0;
  @override
  bool get ready => retries > 0;
  @override
  RecoveryPhase get phase => ready ? RecoveryPhase.ready : RecoveryPhase.error;
  @override
  String get message => ready
      ? 'Ready · Qwen3.8-27B-4bit · MLX / Metal. Automatic startup is off. '
            'Start with an absolute Python path in Runtime setup when the port is free.'
      : 'Saved checkpoint changed. Scan and select it again.';

  @override
  Future<void> retry() async {
    retries++;
    notifyListeners();
  }
}

class _EmptyRecords extends Fake implements RecordStorage {
  @override
  String? getString(String key) => null;
}

// Home and setup both expose Retry for the shared runtime. Exercise callbacks
// before the first transition frame as well as after the route settles.
Future<void> verifyRetryRoute(
  WidgetTester tester, {
  required Widget screen,
  required bool closing,
  required RuntimeRecoveryController recovery,
  required int Function() retries,
}) async {
  RuntimeRecoveryController.instance = recovery;
  addTearDown(() {
    RuntimeRecoveryController.instance = null;
    recovery.dispose();
  });
  await tester.pumpWidget(const MaterialApp(home: Scaffold()));
  final navigator = tester.state<NavigatorState>(find.byType(Navigator));
  unawaited(navigator.push<void>(MaterialPageRoute(builder: (_) => screen)));
  await tester.pumpAndSettle();

  final retry = find.widgetWithText(TextButton, 'Retry connection');
  final queued = tester.widget<TextButton>(retry).onPressed!;
  if (closing) {
    navigator.pop();
  } else {
    unawaited(
      navigator.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
    );
  }
  queued();
  await tester.pumpAndSettle();
  queued();
  expect(retries(), 0);
  if (!closing) {
    navigator.pop();
    await tester.pumpAndSettle();
    final current = tester.widget<TextButton>(retry).onPressed!;
    RuntimeRecoveryController.instance = null;
    current();
    RuntimeRecoveryController.instance = recovery;
    expect(retries(), 0);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    current();
    expect(retries(), 1);
  }
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox());
}

void main() {
  for (final closing in [false, true]) {
    testWidgets(
      'Home Retry connection ignores a ${closing ? 'closing' : 'covered'} route',
      (tester) async {
        final recovery = _Recovery();
        await verifyRetryRoute(
          tester,
          screen: StudioHome(
            store: StudioStore(_EmptyRecords()),
            projects: const [],
          ),
          closing: closing,
          recovery: recovery,
          retries: () => recovery.retries,
        );
      },
    );
  }

  const project = StudioProject(
    id: 'local',
    name: 'Demo',
    type: 'Flutter',
    description: 'Local project',
    platforms: ['Web'],
    location: '',
  );
  for (final (size, active) in const [
    (Size(320, 760), false),
    (Size(320, 280), false),
    (Size(520, 480), false),
    (Size(780, 320), true),
    (Size(1000, 600), false),
    (Size(1000, 260), false),
    (Size(320, 760), true),
    (Size(320, 280), true),
  ]) {
    testWidgets(
      'Home keeps recovery and Projects usable at $size, active=$active',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        final recovery = _Recovery();
        RuntimeRecoveryController.instance = recovery;
        addTearDown(() {
          RuntimeRecoveryController.instance = null;
          recovery.dispose();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(size.width == 320 ? 2 : 1),
              ),
              child: child!,
            ),
            home: StudioHome(
              store: StudioStore(_EmptyRecords()),
              projects: [if (active) project],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        Future<void> expectReadableStatus() async {
          final guidance = find.text(recovery.message);
          final text = tester.renderObject<RenderParagraph>(guidance);
          expect(text.didExceedMaxLines, isFalse);
          expect(guidance.hitTestable(at: Alignment.topLeft), findsOneWidget);
          await Scrollable.ensureVisible(
            tester.element(guidance),
            alignment: 1,
          );
          await tester.pumpAndSettle();
          expect(
            guidance.hitTestable(at: const Alignment(0, 0.98)),
            findsOneWidget,
          );
        }

        await expectReadableStatus();
        final projects = find.byTooltip('Projects');
        await tester.ensureVisible(projects);
        await tester.pumpAndSettle();
        await tester.tap(projects);
        await tester.pumpAndSettle();
        expect(find.byType(Dashboard), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        final retry = find.text('Retry connection');
        await tester.ensureVisible(retry);
        await tester.pumpAndSettle();
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(recovery.retries, 1);
        expect(retry, findsNothing);
        await expectReadableStatus();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
