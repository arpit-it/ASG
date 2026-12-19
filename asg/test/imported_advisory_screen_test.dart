// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_plan_test.dart' show Records;
import 'imported_advisory_test.dart' show AdvisoryProvider, controller;

Future<void> openDialog(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.byType(TextField),
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.enterText(
    find.byType(TextField),
    'Explain captured constraints',
  );
  await tester.ensureVisible(find.text('Review and send question'));
  await tester.tap(find.text('Review and send question'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('old recovery buttons cannot save or discard a later answer', (
    tester,
  ) async {
    final records = Records(), provider = AdvisoryProvider();
    final c = await controller(records, provider);
    records.fail = true;
    Future<void> answer() async {
      await tester.runAsync(
        () => c.ask('Explain current constraints', confirm: (_) async => true),
      );
      await tester.pumpAndSettle();
      expect(c.unsaved, isNotNull);
    }

    await answer();
    await tester.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
    );
    await tester.scrollUntilVisible(
      find.text('Discard unsaved answer'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    final discard = tester
        .widget<TextButton>(
          find.widgetWithText(TextButton, 'Discard unsaved answer'),
        )
        .onPressed!;
    final retry = tester
        .widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Retry saving'),
        )
        .onPressed!;
    final first = c.unsaved;
    discard();
    expect(c.unsaved, isNull);
    await answer();
    final second = c.unsaved;
    expect(second, isNot(same(first)));
    records.fail = false;
    final before = Map.of(records.values);
    retry();
    await tester.pumpAndSettle();
    expect(c.unsaved, same(second));
    expect(records.values, before);
    discard();
    await tester.pumpAndSettle();
    expect(c.unsaved, same(second));
    expect(provider.calls, 2);
    await tester.pumpWidget(const SizedBox());
  });
  for (final leaving in [false, true]) {
    final approve = leaving ? 'Leave without saving' : 'Send question';
    final decline = leaving ? 'Stay' : 'Cancel';
    for (final scenario in [
      'dismissed approval',
      'dismissed cancellation',
      'covered prompt',
      'covered page',
      if (!leaving) 'reverted question',
    ]) {
      testWidgets('advisory dialog $approve ignores $scenario', (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1100, 2000);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final records = Records(), provider = AdvisoryProvider();
        final c = await controller(records, provider);
        if (leaving) {
          records.fail = true;
          await t.runAsync(
            () => c.ask('Unsaved answer', confirm: (_) async => true),
          );
          expect(c.unsaved, isNotNull);
        }
        final answer = c.unsaved,
            saved = Map.of(records.values),
            calls = provider.calls;
        final nav = GlobalKey<NavigatorState>();
        await t.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            home: const Scaffold(body: Text('Home')),
          ),
        );
        nav.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => ImportedAdvisoryScreen(controller: c),
          ),
        );
        await t.pumpAndSettle();
        final page = t.element(find.byType(ImportedAdvisoryScreen));
        final question = t
            .widget<TextField>(find.byType(TextField))
            .controller!;
        if (!leaving) question.text = 'Explain captured constraints';
        VoidCallback action(String label) => t
            .widget<ButtonStyleButton>(
              find.ancestor(
                of: find.text(label),
                matching: find.bySubtype<ButtonStyleButton>(),
              ),
            )
            .onPressed!;
        Future<void> open() async {
          if (leaving) {
            await nav.currentState!.maybePop();
          } else {
            action('Review and send question')();
          }
          await t.pump();
        }

        Future<void> settle() async {
          await t.pump();
          await t.runAsync(() => Future<void>.delayed(Duration.zero));
          await t.pumpAndSettle();
        }

        await open();
        await t.pumpAndSettle();
        final yes = action(approve), no = action(decline);
        if (scenario.startsWith('dismissed')) {
          no();
          // Reopen before the dismissed route finishes animating out.
          await t.pump();
          await open();
          (scenario == 'dismissed approval' ? yes : no)();
          await settle();
        } else if (scenario.startsWith('covered')) {
          if (scenario == 'covered page') yes();
          final overlay = showDialog<void>(
            context: page,
            builder: (_) => const AlertDialog(title: Text('Other action')),
          );
          await settle();
          if (scenario == 'covered prompt') {
            yes();
            await settle();
          }
          expect(find.text('Other action'), findsOneWidget);
          nav.currentState!.pop();
          await overlay;
          await t.pumpAndSettle();
          if (scenario == 'covered page') await open();
        } else {
          final original = question.text;
          question.text = 'A different question';
          question.text = original;
          yes();
          await settle();
          expect(provider.calls, calls);
          await open();
        }
        await t.pumpAndSettle();
        expect(c.isDisposed, isFalse);
        expect(c.unsaved, same(answer));
        expect(records.values, saved);
        expect(provider.calls, calls);
        expect(find.text(approve), findsOneWidget);
        action(approve)();
        await settle();
        if (leaving) {
          expect(find.text('Home'), findsOneWidget);
          expect(provider.calls, calls);
          expect(records.values, saved);
        } else {
          expect(provider.calls, calls + 1);
          expect(c.saved!.answer, provider.text);
        }
        yes();
        no();
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('advisory dialog review cannot switch owners', (t) async {
    final old = await controller(Records(), AdvisoryProvider());
    final provider = AdvisoryProvider();
    final next = await controller(Records(), provider);
    await t.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: old)),
    );
    await openDialog(t);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    final review = t
        .widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Review and send question'),
        )
        .onPressed!;
    await t.pumpWidget(
      MaterialApp(home: ImportedAdvisoryScreen(controller: next)),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Question for next owner');
    review();
    await t.pumpAndSettle();
    expect(next.busy, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
    expect(provider.calls, 0);
    await openDialog(t);
    expect(find.text('Send question'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
  });

  for (final phase in ['confirmation', 'stream']) {
    testWidgets('old Stop leaves the next advisory $phase intact', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1100, 2000);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = Records(), provider = AdvisoryProvider();
      final c = await controller(records, provider);
      await t.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
      );
      VoidCallback stop() => t
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Stop'))
          .onPressed!;

      Future<void> settle(Future<void> request) async {
        await t.pump();
        // Drain subscription cancellation before checking the fake clock.
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump();
        expect(c.busy, isFalse);
        await request;
      }

      final confirmation = Completer<bool>();
      final first = c.ask(
        'First question',
        confirm: (_) => confirmation.future,
      );
      await t.pump();
      final oldStop = stop();
      confirmation.complete(true);
      await settle(first);
      expect(c.saved!.answer, provider.text);

      final answer = StreamController<String>();
      provider.source = answer.stream;
      final second = c.ask('Second question', confirm: (_) async => true);
      if (phase == 'confirmation') {
        expect(c.confirming, isTrue);
        oldStop();
      }
      await t.pump();
      answer.add('Next answer');
      await t.pump();
      if (phase == 'stream') {
        expect(c.draft, 'Next answer');
        oldStop();
      }
      unawaited(answer.close());
      await settle(second);
      expect(c.error, isNull);
      expect(c.saved!.answer, 'Next answer');
      expect(provider.calls, 2);
      expect(provider.cancels, 2);

      final saved = Map.of(records.values);
      final interrupted = StreamController<String>();
      provider.source = interrupted.stream;
      final closing = provider.closing = Completer<void>();
      final third = c.ask('Third question', confirm: (_) async => true);
      await t.pump();
      interrupted.add('Partial');
      await t.pump();
      expect(c.draft, 'Partial');
      final current = stop();
      var notifications = 0;
      c.addListener(() => notifications++);
      try {
        current();
        current();
        expect(notifications, 1);
        expect(c.draft, isEmpty);
        await t.pump();
        expect(provider.cancels, 3);
        expect(c.stopAction, isNull);
        expect(c.canAsk, isFalse);
        interrupted.add('Late answer');
      } finally {
        closing.complete();
        unawaited(interrupted.close());
        await settle(third);
      }
      expect(c.canAsk, isTrue);
      expect(c.error, contains('Stopped'));
      expect(c.saved!.answer, 'Next answer');
      expect(c.unsaved, isNull);
      expect(records.values, saved);
      await t.pumpWidget(const SizedBox());
      oldStop();
      current();
      expect(provider.cancels, 3);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('completed recovery invalidates an already open leave warning', (
    tester,
  ) async {
    final records = Records(), provider = AdvisoryProvider();
    final c = await controller(records, provider);
    records.fail = true;
    await tester.runAsync(
      () => c.ask('Explain current constraints', confirm: (_) async => true),
    );
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('Home')),
      ),
    );
    nav.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => ImportedAdvisoryScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await nav.currentState!.maybePop();
    await tester.pumpAndSettle();
    records.fail = false;
    await c.retrySaving();
    await tester.pumpAndSettle();
    expect(c.unsaved, isNull);
    final saved = Map.of(records.values);
    await tester.tap(find.text('Leave without saving'));
    await tester.pumpAndSettle();
    expect(find.byType(ImportedAdvisoryScreen), findsOneWidget);
    expect(c.isDisposed, isFalse);
    expect(provider.calls, 1);
    expect(records.values, saved);
    await nav.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets(
    'explicit Leave preserves the previous saved answer without another request',
    (tester) async {
      final records = Records(), provider = AdvisoryProvider();
      final c = await controller(records, provider);
      provider.text = 'Previous saved answer';
      await tester.runAsync(
        () => c.ask('Explain previous constraints', confirm: (_) async => true),
      );
      final saved = Map.of(records.values);
      provider.text = 'Completed but not saved';
      records.fail = true;
      await tester.runAsync(
        () => c.ask('Explain current constraints', confirm: (_) async => true),
      );
      expect(c.unsaved, isNotNull);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('Home')),
        ),
      );
      nav.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => ImportedAdvisoryScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      await nav.currentState!.maybePop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Leave without saving'));
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      expect(c.isDisposed, isTrue);
      expect(records.values, saved);
      expect(provider.calls, 2);
    },
  );
  for (final replace in [true, false]) {
    testWidgets(
      'leave consent cannot target replaced or disposed advisory owner replace=$replace',
      (tester) async {
        final records = Records(), provider = AdvisoryProvider();
        final c = await controller(records, provider);
        records.fail = true;
        await tester.runAsync(
          () =>
              c.ask('Explain current constraints', confirm: (_) async => true),
        );
        final current = ValueNotifier(c);
        final nav = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            home: const Scaffold(body: Text('Home')),
          ),
        );
        nav.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => ValueListenableBuilder(
              valueListenable: current,
              builder: (_, value, child) =>
                  ImportedAdvisoryScreen(controller: value),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await nav.currentState!.maybePop();
        await tester.pumpAndSettle();
        expect(find.text('Leave without saving answer?'), findsOneWidget);
        if (replace) {
          final nextProvider = AdvisoryProvider();
          final next = await controller(Records(), nextProvider);
          current.value = next;
          await tester.pumpAndSettle();
          await tester.tap(find.text('Leave without saving'));
          await tester.pumpAndSettle();
          expect(find.byType(ImportedAdvisoryScreen), findsOneWidget);
          expect(next.isDisposed, isFalse);
          expect(nextProvider.calls, 0);
          await nav.currentState!.maybePop();
          await tester.pumpAndSettle();
          expect(find.text('Home'), findsOneWidget);
        } else {
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
        }
        expect(c.isDisposed, isTrue);
        expect(provider.calls, 1);
        expect(tester.takeException(), isNull);
        current.dispose();
      },
    );
  }

  testWidgets('Back keeps a failed-save answer available for retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final records = Records(), provider = AdvisoryProvider();
    final c = await controller(records, provider);
    records.fail = true;
    await tester.runAsync(
      () => c.ask('Explain captured constraints', confirm: (_) async => true),
    );
    final answer = c.unsaved;
    expect(answer, isNotNull);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const Scaffold(body: Text('Home')),
      ),
    );
    nav.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => ImportedAdvisoryScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await nav.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving answer?'), findsOneWidget);
    expect(c.unsaved, same(answer));
    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();
    expect(c.isDisposed, isFalse);
    await nav.currentState!.maybePop();
    await tester.pump();
    await nav.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(c.isDisposed, isFalse);
    expect(c.unsaved, same(answer));
    expect(find.text('Leave without saving answer?'), findsNothing);
    records.fail = false;
    await tester.scrollUntilVisible(
      find.text('Retry saving'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry saving'));
    await tester.pumpAndSettle();
    expect(c.error, isNull);
    expect(c.saved, isNotNull);
    expect(c.saved!.answer, answer!.answer);
    expect(c.unsaved, isNull);
    expect(provider.calls, 1);
    await nav.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Leave without saving answer?'), findsNothing);
  });

  testWidgets(
    'source question consent names source and cancellation sends nothing',
    (tester) async {
      final records = Records(), p = AdvisoryProvider();
      final c = await controller(records, p, source: true);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
      );
      expect(find.text('Review captured source'), findsOneWidget);
      await openDialog(tester);
      expect(
        find.textContaining(
          'Captured source text is not copied into this answer record',
        ),
        findsOneWidget,
      );
      expect(p.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(p.calls, 0);
      await tester.tap(find.text('Review and send question'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(p.calls, 1);
      expect(c.saved, isNotNull);
    },
  );
  testWidgets(
    'confirmation separates captured-data transfer from local answer storage and cancel retains question',
    (tester) async {
      final records = Records(),
          p = AdvisoryProvider(),
          c = await controller(records, p);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
      );
      await openDialog(tester);
      final writes = records.writes;
      expect(
        find.textContaining('Destination: http://127.0.0.1:8765/v1/'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Requested model: Qwen3.8-27B-4bit'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Captured document text is not copied into this answer record',
        ),
        findsOneWidget,
      );
      expect(p.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(p.calls, 0);
      expect(records.writes, writes);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Explain captured constraints',
      );
      await tester.tap(find.text('Review and send question'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(p.calls, 1);
      expect(c.saved, isNotNull);
      expect(c.error, isNull);
      await tester.scrollUntilVisible(
        find.text('Last confirmed advisory answer · historical, unverified'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(p.text), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'settings change while confirmation is open refuses dispatch without deleting text',
    (tester) async {
      final records = Records(),
          p = AdvisoryProvider(),
          c = await controller(records, p);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
      );
      await openDialog(tester);
      await ModelSettingsStore(records)
          .save(const LocalModelConfig(chatOutputTokens: 512));
      final writes = records.writes;
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(p.calls, 0);
      expect(c.error, isNotNull);
      expect(records.writes, writes);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Explain captured constraints',
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'replaced controller revokes old dialog consent and clears previous question',
    (tester) async {
      final records = Records(),
          oldProvider = AdvisoryProvider(),
          old = await controller(records, oldProvider);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: old)),
      );
      await openDialog(tester);
      final nextProvider = AdvisoryProvider(),
          next = await controller(records, nextProvider);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: next)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(old.isDisposed, true);
      expect(oldProvider.calls, 0);
      expect(nextProvider.calls, 0);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'failed save shows retained answer and retry performs no second request',
    (tester) async {
      final records = Records(),
          p = AdvisoryProvider(),
          c = await controller(records, p);
      await tester.pumpWidget(
        MaterialApp(home: ImportedAdvisoryScreen(controller: c)),
      );
      await openDialog(tester);
      records.fail = true;
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(c.unsaved, isNotNull);
      expect(p.calls, 1);
      await tester.scrollUntilVisible(
        find.text('Retry saving'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      records.fail = false;
      await tester.tap(find.text('Retry saving'));
      await tester.pumpAndSettle();
      expect(c.unsaved, isNull);
      expect(c.saved, isNotNull);
      expect(p.calls, 1);
      expect(
        records.values.containsKey(ImportedAdvisoryStore.key('/project')),
        true,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'narrow enlarged-text sharing disclosure scrolls without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = await controller(Records(), AdvisoryProvider());
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ImportedAdvisoryScreen(controller: c),
        ),
      );
      await openDialog(tester);
      expect(find.text('Send question'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.saved, isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
