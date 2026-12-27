// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/views/cpu_runtime_launch_panel.dart';
import 'package:asg/views/runtime_setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cpu_checkpoint_view_test.dart' show field, reveal, verifyCpuActionRoute;
import 'runtime_setup_test.dart' as fixture;

Finder get launch =>
    find.widgetWithText(OutlinedButton, 'Launch experimental CPU');
Finder get consent => find.widgetWithText(
  CheckboxListTile,
  'Allow experimental CPU weight loading and launch',
);
Future<void> open(
  WidgetTester t,
  fixture.FakeRuntimeHost host, {
  bool narrow = false,
}) async {
  t.view.physicalSize = Size(narrow ? 320 : 1200, 1800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(narrow ? 1.8 : 1)),
        child: child!,
      ),
      home: RuntimeSetupScreen(controller: await fixture.controller(host)),
    ),
  );
  await t.pumpAndSettle();
  await reveal(t, field('Python executable'));
  await t.enterText(field('Python executable'), ' /python ');
  final title = find.text('Experimental CPU launch');
  await reveal(t, title);
  await t.tap(title);
  await t.pumpAndSettle();
}

Future<void> inputs(WidgetTester t) async {
  for (final entry in {
    'CPU launch checkpoint folder': ' /checkpoint ',
    'CPU launch model ID': ' cpu-model ',
  }.entries) {
    await reveal(t, field(entry.key));
    await t.enterText(field(entry.key), entry.value);
  }
  await reveal(t, consent);
  await t.tap(consent);
  await t.pumpAndSettle();
  await reveal(t, launch);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final change in [
    'checkpoint',
    'python',
    'reverted',
    'consent',
    'threads',
  ]) {
    testWidgets('queued CPU launch retires after $change', (t) async {
      final host = fixture.CpuLaunchRuntimeHost();
      await open(t, host);
      await inputs(t);
      final old = t.widget<OutlinedButton>(launch).onPressed!;
      final panel = t.widget<CpuRuntimeLaunchPanel>(
        find.byType(CpuRuntimeLaunchPanel),
      );
      final path = t
          .widget<TextField>(field('CPU launch checkpoint folder'))
          .controller!;
      if (change == 'consent') {
        await reveal(t, consent);
        for (var i = 0; i < 2; i++) {
          await t.tap(consent);
          await t.pumpAndSettle();
        }
      } else if (change == 'python') {
        panel.python.text = '/other/python';
      } else if (change == 'threads') {
        t.widget<TextField>(field('CPU launch threads')).controller!.text = '4';
      } else {
        final previous = path.text;
        path.text = '/other/checkpoint';
        if (change == 'reverted') path.text = previous;
      }
      old();
      await t.pumpAndSettle();
      expect(host.launches, 0);
      await reveal(t, launch);
      final current = t.widget<OutlinedButton>(launch).onPressed!;
      path.selection = const TextSelection.collapsed(offset: 1);
      current();
      await t.pumpAndSettle();
      expect(host.launches, 1);
    });
  }

  for (final closing in [false, true]) {
    testWidgets(
      'queued CPU launch ignores a ${closing ? 'closing' : 'covered'} route',
      (t) async {
        final host = fixture.CpuLaunchRuntimeHost();
        await verifyCpuActionRoute(
          t,
          host: host,
          panel: (controller, python) =>
              CpuRuntimeLaunchPanel(controller: controller, python: python),
          button: launch,
          calls: () => host.launches,
          closing: closing,
          fields: const {
            'CPU launch checkpoint folder': '/supplied/checkpoint',
            'CPU launch model ID': 'supplied-model',
          },
        );
      },
    );
  }
  testWidgets('CPU model ID blocks a retained launch until corrected', (
    t,
  ) async {
    final host = fixture.CpuLaunchRuntimeHost();
    await open(t, host);
    await inputs(t);
    final retained = t.widget<OutlinedButton>(launch).onPressed!;
    final id = field('CPU launch model ID');
    final model = t.widget<TextField>(id).controller!;
    final panel = t.widget<CpuRuntimeLaunchPanel>(
      find.byType(CpuRuntimeLaunchPanel),
    );
    for (final invalid in ['PRIVATE\tmodel', '\nmodel', ' ', 'a' * 4097]) {
      model.text = invalid;
      retained();
      await t.pumpAndSettle();
      expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
      final error = t.widget<TextField>(id).decoration!.errorText;
      expect(error, contains('4096'));
      expect(error, isNot(contains('PRIVATE')));
      expect(panel.controller.error, isNull);
      expect(host.launches, 0);
    }

    model.text = ' 模型 🚀 ';
    await t.pumpAndSettle();
    expect(t.widget<TextField>(id).decoration!.errorText, isNull);
    await t.tap(launch);
    await t.pumpAndSettle();
    expect(host.launches, 1);
    expect(host.model, '模型 🚀');
  });

  testWidgets('retained launch rejects invalid weight limit', (t) async {
    final host = fixture.CpuLaunchRuntimeHost();
    await open(t, host);
    await inputs(t);

    final limit = field('CPU launch maximum weight bytes on disk (optional)');
    await reveal(t, limit);
    await t.enterText(limit, '123');
    await t.pumpAndSettle();
    final stale = t.widget<OutlinedButton>(launch).onPressed!;
    await t.enterText(limit, '1.5');
    await t.pumpAndSettle();
    stale();
    await t.pumpAndSettle();
    expect(host.launches, 0);
    await t.enterText(limit, '456');
    await t.pumpAndSettle();
    await reveal(t, consent);
    await t.tap(consent);
    await t.pumpAndSettle();
    stale();
    await t.pumpAndSettle();
    expect(host.launches, 0);
    await reveal(t, consent);
    await t.tap(consent);
    await t.pumpAndSettle();
    t.widget<OutlinedButton>(launch).onPressed!();
    await t.pumpAndSettle();
    expect(host.launches, 1);
    expect(host.ceiling, 456);
  });

  testWidgets(
    'consent and independent inputs gate trimmed bounded launch without persistence',
    (t) async {
      final host = fixture.CpuLaunchRuntimeHost();
      await open(t, host);
      expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
      await inputs(t);
      await t.tap(consent);
      await t.pump();
      expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
      await t.tap(consent);
      await t.pump();
      await t.tap(launch);
      await t.pumpAndSettle();
      expect(host.launches, 1);
      expect(host.received!.python, '/python');
      expect(host.received!.modelPath, '/checkpoint');
      expect(host.model, 'cpu-model');
      expect(host.threads, 2);
      expect(host.deadline, const Duration(seconds: 180));
      expect(host.ceiling, isNull);
      expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      expect(find.textContaining('Verify health separately'), findsOneWidget);
    },
  );
  testWidgets(
    'busy exclusion private failure retry and stop pending acquisition',
    (t) async {
      final host = fixture.CpuLaunchRuntimeHost()
        ..fail = true
        ..gate = Completer<void>();
      await open(t, host);
      await inputs(t);
      await t.tap(launch);
      await t.pump();
      expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
      expect(t.widget<CheckboxListTile>(consent).onChanged, isNull);
      host.gate!.complete();
      await t.pumpAndSettle();
      expect(
        find.textContaining('Could not launch experimental CPU.'),
        findsOneWidget,
      );
      expect(find.textContaining('PRIVATE_CPU'), findsNothing);
      host.fail = false;
      host.gate = Completer<void>();
      await reveal(t, launch);
      await t.tap(launch);
      await t.pump();
      final stop = find.widgetWithText(OutlinedButton, 'Stop CPU launch');
      await t.ensureVisible(stop);
      await t.pump();
      await t.tap(stop);
      await t.pump();
      host.gate!.complete();
      await t.pumpAndSettle();
      expect(host.launches, 2);
      expect(host.ownsProcess, false);
      expect(host.stops, 1);
    },
  );
  testWidgets('late close cleans acquired process and consent resets', (
    t,
  ) async {
    final host = fixture.CpuLaunchRuntimeHost()..gate = Completer<void>();
    await open(t, host);
    await inputs(t);
    await t.tap(launch);
    await t.pump();
    await t.pumpWidget(const SizedBox());
    host.gate!.complete();
    await t.pumpAndSettle();
    expect(host.ownsProcess, false);
    expect(t.takeException(), isNull);
    await open(t, fixture.CpuLaunchRuntimeHost());
    expect(t.widget<CheckboxListTile>(consent).value, false);
  });
  testWidgets(
    'disk ceiling rejects invalid values and forwards exact trimmed bytes',
    (t) async {
      final host = fixture.CpuLaunchRuntimeHost()..fail = true;
      await open(t, host);
      await inputs(t);
      final limit = field('CPU launch maximum weight bytes on disk (optional)');
      for (final invalid in [
        '0',
        '-1',
        '1.5',
        '1e3',
        '0x10',
        '9007199254740992',
        'PRIVATE_INPUT',
      ]) {
        await reveal(t, limit);
        await t.enterText(limit, invalid);
        await t.pump();
        await reveal(t, launch);
        expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
        expect(
          find.text(
            'Enter whole bytes from 1 to 9007199254740991, or leave blank.',
          ),
          findsOneWidget,
        );
        expect(host.launches, 0);
        expect(t.takeException(), isNull);
      }
      for (final valid in [' 1 ', ' 9007199254740991 ']) {
        await reveal(t, limit);
        await t.enterText(limit, valid);
        await reveal(t, launch);
        await t.tap(launch);
        await t.pumpAndSettle();
        expect(host.ceiling, int.parse(valid.trim()));
        expect(t.widget<TextField>(limit).controller!.text, valid);
      }
      expect(host.launches, 2);
      host.fail = false;
      host.gate = Completer<void>();
      await reveal(t, launch);
      await t.tap(launch);
      await t.pump();
      expect(t.widget<TextField>(limit).enabled, false);
      expect(host.ceiling, 9007199254740991);
      host.gate!.complete();
      await t.pumpAndSettle();
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      await t.pumpWidget(const SizedBox());
      await open(t, fixture.CpuLaunchRuntimeHost());
      expect(t.widget<TextField>(limit).controller!.text, isEmpty);
    },
  );
  testWidgets(
    'load deadline validates exact seconds and retains retry inputs',
    (t) async {
      final host = fixture.CpuLaunchRuntimeHost()..fail = true;
      await open(t, host);
      await inputs(t);
      final input = field('CPU load deadline (seconds)');
      await reveal(t, input);
      expect(t.widget<TextField>(input).controller!.text, '180');
      for (final value in [
        '',
        '0',
        '3601',
        '-1',
        '+2',
        '1.5',
        '1e2',
        'NaN',
        '999999999999999999999999999',
      ]) {
        await reveal(t, input);
        await t.enterText(input, value);
        await reveal(t, launch);
        expect(
          t.widget<OutlinedButton>(launch).onPressed,
          isNull,
          reason: value,
        );
      }
      for (final value in [' 1 ', '3600']) {
        await reveal(t, input);
        await t.enterText(input, value);
        await reveal(t, launch);
        await t.tap(launch);
        await t.pumpAndSettle();
        expect(host.deadline, Duration(seconds: int.parse(value.trim())));
        expect(find.textContaining('PRIVATE_CPU'), findsNothing);
      }
      host.fail = false;
      host.gate = Completer<void>();
      await reveal(t, launch);
      await t.tap(launch);
      await t.pump();
      await t.ensureVisible(input);
      await t.pump();
      expect(t.widget<TextField>(input).enabled, false);
      expect(t.widget<TextField>(input).controller!.text, '3600');
      host.gate!.complete();
      await t.pumpAndSettle();
      expect(host.deadline, const Duration(hours: 1));
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      await t.pumpWidget(const SizedBox());
      await open(t, fixture.CpuLaunchRuntimeHost());
      await reveal(t, input);
      expect(t.widget<TextField>(input).controller!.text, '180');
    },
  );
  testWidgets(
    'thread count refuses invalid input and retains exact retry setting',
    (t) async {
      final host = fixture.CpuLaunchRuntimeHost()..fail = true;
      await open(t, host);
      await inputs(t);
      final input = field('CPU launch threads');
      await reveal(t, input);
      expect(t.widget<TextField>(input).controller!.text, '2');
      for (final value in [
        '',
        '0',
        '33',
        '-1',
        '+2',
        '1.5',
        '1e1',
        '0x10',
        'NaN',
        '９',
        '9' * 300,
      ]) {
        await reveal(t, input);
        await t.enterText(input, value);
        await reveal(t, launch);
        expect(
          t.widget<OutlinedButton>(launch).onPressed,
          isNull,
          reason: value,
        );
        expect(host.launches, 0);
        expect(
          find.text('Enter a whole thread count from 1 to 32.'),
          findsOneWidget,
        );
      }
      for (final value in [' 01 ', '32']) {
        await reveal(t, input);
        await t.enterText(input, value);
        await reveal(t, launch);
        await t.tap(launch);
        await t.pumpAndSettle();
        expect(host.threads, int.parse(value.trim()));
        expect(find.textContaining('PRIVATE_CPU'), findsNothing);
      }
      final title = find.text('Experimental CPU launch');
      await reveal(t, title);
      await t.tap(title);
      await t.pumpAndSettle();
      await t.tap(title);
      await t.pumpAndSettle();
      await reveal(t, input);
      expect(t.widget<TextField>(input).controller!.text, '32');
      host.fail = false;
      host.gate = Completer<void>();
      await reveal(t, launch);
      await t.tap(launch);
      await t.pump();
      await t.ensureVisible(input);
      await t.pump();
      expect(t.widget<TextField>(input).enabled, false);
      expect(host.threads, 32);
      host.gate!.complete();
      await t.pumpAndSettle();
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      await t.pumpWidget(const SizedBox());
      await open(t, fixture.CpuLaunchRuntimeHost());
      await reveal(t, input);
      expect(t.widget<TextField>(input).controller!.text, '2');
      expect(t.widget<CheckboxListTile>(consent).value, false);
    },
  );
  testWidgets('legacy and unsupported hosts have no CPU launch', (t) async {
    for (final host in [
      fixture.FakeRuntimeHost(),
      fixture.CpuLaunchRuntimeHost(supported: false),
    ]) {
      await t.pumpWidget(
        MaterialApp(
          home: RuntimeSetupScreen(controller: await fixture.controller(host)),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Experimental CPU launch'), findsNothing);
      await t.pumpWidget(const SizedBox());
    }
  });
  testWidgets('narrow enlarged text can fill and launch', (t) async {
    final host = fixture.CpuLaunchRuntimeHost();
    await open(t, host, narrow: true);
    await inputs(t);
    final limit = field('CPU launch maximum weight bytes on disk (optional)');
    await reveal(t, limit);
    await t.enterText(limit, '9007199254740992');
    await t.pump();
    expect(t.takeException(), isNull);
    await t.enterText(limit, '12345');
    final deadline = field('CPU load deadline (seconds)');
    await reveal(t, deadline);
    await t.enterText(deadline, '3601');
    await t.pump();
    expect(t.takeException(), isNull);
    await reveal(t, launch);
    expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
    await reveal(t, deadline);
    await t.enterText(deadline, '42');
    final threads = field('CPU launch threads');
    await reveal(t, threads);
    await t.enterText(threads, '33');
    await reveal(t, launch);
    expect(t.widget<OutlinedButton>(launch).onPressed, isNull);
    expect(t.takeException(), isNull);
    await reveal(t, threads);
    await t.enterText(threads, '3');
    await reveal(t, launch);
    await t.tap(launch);
    await t.pumpAndSettle();
    expect(host.launches, 1);
    expect(host.ceiling, 12345);
    expect(host.threads, 3);
    expect(host.deadline, const Duration(seconds: 42));
    expect(t.takeException(), isNull);
  });
}
