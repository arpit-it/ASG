// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/model_settings_store.dart';

import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;
import 'runtime_setup_test.dart' show FakeRuntimeHost;

class DisposalPickerHost extends FakeRuntimeHost {
  int folders = 0, interpreters = 0;
  @override
  Future<String?> chooseDirectory() async {
    folders++;
    return '/fixture-model';
  }

  @override
  Future<String?> choosePython() async {
    interpreters++;
    return '/fixture-python';
  }
}

class DisposalCallbackClient extends http.BaseClient {
  int closes = 0, requests = 0;
  void Function()? onClose;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    throw StateError('Unexpected network request');
  }

  @override
  void close() {
    closes++;
    final callback = onClose;
    onClose = null;
    callback?.call();
  }
}

class DisposalEventsHost extends DisposalPickerHost {
  int listens = 0;
  late final eventsController = StreamController<String>.broadcast(
    onListen: () => listens++,
  );
  @override
  Stream<String> get events => eventsController.stream;
}

class DisposalControlledTimer implements Timer {
  bool active = true;
  @override
  void cancel() => active = false;
  @override
  bool get isActive => active;
  @override
  int get tick => 0;
}

void main() {
  test('cleanup cannot initialize subscriptions or a timer on a closed runtime setup', () async {
    final host = DisposalEventsHost()..ownsProcess = true;
    final client = DisposalCallbackClient();
    final records = AtomicRecords();
    final timers = <DisposalControlledTimer>[];
    final controller = RuntimeSetupController(
      store: RuntimeSetupStore(records),
      modelStore: ModelSettingsStore(records),
      host: host,
      connection: RuntimeConnection(client: client),
    );
    client.onClose = controller.initialize;
    try {
      runZoned(
        controller.dispose,
        zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (self, parent, zone, duration, callback) {
            final timer = DisposalControlledTimer();
            timers.add(timer);
            return timer;
          },
        ),
      );
      host.eventsController.add('controlled late event');
      await Future<void>.delayed(Duration.zero);
      expect(controller.isDisposed, isTrue);
      expect(host.listens, 0);
      expect(timers, isEmpty);
      expect(controller.logs, isEmpty);
      expect(client.requests, 0);
      expect(client.closes, 1);
      expect(records.values, isEmpty);
      expect(host.stops, 0);
      expect(host.ownsProcess, isTrue);
    } finally {
      for (final timer in timers) {
        timer.cancel();
      }
      await host.eventsController.close();
    }
  });
  for (final mode in ['folder', 'python', 'dispose']) {
    test(
      'runtime disposal revokes $mode callback before owned cleanup',
      () async {
        final records = AtomicRecords();
        final client = DisposalCallbackClient();
        final host = DisposalPickerHost()..ownsProcess = true;
        final controller = RuntimeSetupController(
          store: RuntimeSetupStore(records),
          modelStore: ModelSettingsStore(records),
          host: host,
          connection: RuntimeConnection(client: client),
        );
        final before = Map.of(records.values);
        bool? closedInCallback;
        Future<String?>? picker;
        client.onClose = () {
          closedInCallback = controller.isDisposed;
          if (mode == 'folder') picker = controller.chooseDirectory();
          if (mode == 'python') picker = controller.choosePython();
          if (mode == 'dispose') controller.dispose();
        };
        Object? escaped;
        try {
          controller.dispose();
        } catch (error) {
          escaped = error;
        }
        final selected = picker == null ? null : await picker;
        await Future<void>.delayed(Duration.zero);
        expect(escaped, isNull);
        expect(controller.isDisposed, isTrue);
        expect(closedInCallback, isTrue);
        expect(selected, isNull);
        expect(host.folders, 0);
        expect(host.interpreters, 0);
        expect(client.requests, 0);
        expect(client.closes, 1);
        expect(host.stops, 0);
        expect(host.ownsProcess, isTrue);
        expect(records.values, before);
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(client.closes, 1);
        expect(host.stops, 0);
      },
    );
  }
}
