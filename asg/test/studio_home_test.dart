// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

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

void main() {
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
