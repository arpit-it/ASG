// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'startup storage failures stay private and preserve recovery guidance',
    (tester) async {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            throw PlatformException(
              code: 'storage',
              message: 'PRIVATE_STARTUP token=secret /private/project',
            );
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      await app.main();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Unable to load saved records.'),
        findsOneWidget,
      );
      for (final marker in [
        'PRIVATE_STARTUP',
        'token=secret',
        '/private/project',
        'PlatformException',
      ]) {
        expect(find.textContaining(marker), findsNothing);
      }
      expect(find.textContaining('not been overwritten'), findsOneWidget);
    },
  );
}
