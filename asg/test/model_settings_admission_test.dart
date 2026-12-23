// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/model_settings_store.dart';

import 'package:asg/services/record_storage.dart';

class AdmissionRecords implements RecordStorage {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];

  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class AdmissionProvider implements ModelProvider {
  final output = StreamController<String>();
  int generations = 0, cancellations = 0;
  @override
  Stream<String> generate(String prompt) {
    generations++;
    return output.stream;
  }

  @override
  Future<void> cancel() async {
    cancellations++;
  }
}

class AdmissionSettingsController extends ModelSettingsController {
  AdmissionSettingsController(
    super.store, {
    required super.createProvider,
    required super.inspectInventory,
  });
  void Function()? afterNotification;
  @override
  void update() {
    super.update();
    final callback = afterNotification;
    afterNotification = null;
    callback?.call();
  }
}

class BoundaryAdmissionProvider implements ModelProvider {
  BoundaryAdmissionProvider({
    this.onGenerate,
    this.onListen,
    this.onProviderCancel,
    this.onSubscriptionCancel,
  });
  final void Function()? onGenerate,
      onListen,
      onProviderCancel,
      onSubscriptionCancel;
  Stream<String>? returned;
  int listens = 0, cancellations = 0, subscriptionCancellations = 0;
  late final output = StreamController<String>(
    onListen: () {
      listens++;
      onListen?.call();
    },
    onCancel: () {
      subscriptionCancellations++;
      onSubscriptionCancel?.call();
    },
  );
  @override
  Stream<String> generate(String prompt) {
    onGenerate?.call();
    return returned ?? output.stream;
  }

  @override
  Future<void> cancel() async {
    cancellations++;
    onProviderCancel?.call();
  }
}

class ThrowingAdmissionStream extends Stream<String> {
  ThrowingAdmissionStream(this.fail);
  final void Function() fail;
  @override
  StreamSubscription<String> listen(
    void Function(String)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    fail();
    throw StateError('Unreachable controlled listen failure');
  }
}

void main() {
  const config = LocalModelConfig();

  for (final cleanup in ['provider', 'subscription']) {
    testWidgets('$cleanup cancellation cannot settle a fresh test completion', (
      tester,
    ) async {
      final records = AdmissionRecords();
      late ModelSettingsController controller;
      Future<void>? retry;
      var factories = 0;
      final fresh = BoundaryAdmissionProvider();
      void replace() {
        controller.stopTest();
        retry = controller.test(config);
      }

      final stale = BoundaryAdmissionProvider(
        onProviderCancel: cleanup == 'provider' ? replace : null,
        onSubscriptionCancel: cleanup == 'subscription' ? replace : null,
      );
      controller = ModelSettingsController(
        ModelSettingsStore(records),
        createProvider: (_) => ++factories == 1 ? stale : fresh,
      );
      final first = controller.test(config);
      controller.stopTest();
      await first;
      await tester.pump();
      final busy = controller.busy, testing = controller.testing;
      final status = controller.status;
      final cancelledBeforeStop = fresh.cancellations;
      controller.stopTest();
      final cancelledAfterStop = fresh.cancellations;
      if (retry != null) await retry;
      controller.dispose();
      unawaited(stale.output.close());
      unawaited(fresh.output.close());
      await tester.pump(const Duration(seconds: 31));
      expect(busy, isTrue);
      expect(testing, isTrue);
      expect(status, contains('Connection test active.'));
      expect(cancelledBeforeStop, 0);
      expect(cancelledAfterStop, 1);
      expect(records.values, isEmpty);
    });
  }

  for (final action in ['stop', 'dispose']) {
    testWidgets('generate $action cannot subscribe its stale stream', (
      tester,
    ) async {
      final records = AdmissionRecords();
      late ModelSettingsController controller;
      final provider = BoundaryAdmissionProvider(
        onGenerate: () {
          if (action == 'stop') {
            controller.stopTest();
          } else {
            controller.dispose();
          }
        },
      );
      controller = ModelSettingsController(
        ModelSettingsStore(records),
        createProvider: (_) => provider,
      );
      await controller.test(config);
      final listens = provider.listens;
      if (!controller.isDisposed) controller.dispose();
      unawaited(provider.output.close());
      await tester.pump(const Duration(seconds: 31));
      expect(listens, 0);
      expect(provider.cancellations, 1);
      expect(records.values, isEmpty);
    });
  }

  for (final replace in [false, true]) {
    testWidgets(
      'listen revocation cancels only the stale subscription replace=$replace',
      (tester) async {
        final records = AdmissionRecords();
        late ModelSettingsController controller;
        Future<void>? retry;
        var factories = 0;
        final fresh = BoundaryAdmissionProvider();
        final stale = BoundaryAdmissionProvider(
          onListen: () {
            controller.stopTest();
            if (replace) retry = controller.test(config);
          },
        );
        controller = ModelSettingsController(
          ModelSettingsStore(records),
          createProvider: (_) => ++factories == 1 ? stale : fresh,
        );
        await controller.test(config);
        await tester.pump();
        final staleCancelled = stale.subscriptionCancellations;
        controller.stopTest();
        if (retry != null) await retry;
        final freshCancelled = fresh.subscriptionCancellations;
        controller.dispose();
        unawaited(stale.output.close());
        unawaited(fresh.output.close());
        await tester.pump(const Duration(seconds: 31));
        expect(staleCancelled, 1);
        if (replace) {
          expect(fresh.listens, 1);
          expect(freshCancelled, 1);
          expect(fresh.cancellations, 1);
        }
        expect(stale.cancellations, 1);
        expect(records.values, isEmpty);
      },
    );
  }

  for (final boundary in ['factory', 'generate', 'listen']) {
    testWidgets('stale $boundary failure cannot terminate a newer request', (
      tester,
    ) async {
      final records = AdmissionRecords();
      late ModelSettingsController controller;
      Future<void>? retry;
      var factories = 0;
      final fresh = BoundaryAdmissionProvider();
      void replaceAndThrow() {
        controller.stopTest();
        retry = controller.test(config);
        throw StateError('PRIVATE_BOUNDARY');
      }

      final stale = BoundaryAdmissionProvider(
        onGenerate: boundary == 'generate' ? replaceAndThrow : null,
      );
      if (boundary == 'listen') {
        stale.returned = ThrowingAdmissionStream(replaceAndThrow);
      }
      controller = ModelSettingsController(
        ModelSettingsStore(records),
        createProvider: (_) {
          if (++factories > 1) return fresh;
          if (boundary == 'factory') replaceAndThrow();
          return stale;
        },
      );
      await controller.test(config);
      final busy = controller.busy, testing = controller.testing;
      final cancelledBeforeStop = fresh.cancellations;
      controller.stopTest();
      if (retry != null) await retry;
      controller.dispose();
      unawaited(stale.output.close());
      unawaited(fresh.output.close());
      await tester.pump(const Duration(seconds: 31));
      expect(busy, isTrue);
      expect(testing, isTrue);
      expect(cancelledBeforeStop, 0);
      expect(fresh.cancellations, 1);
      expect(records.values, isEmpty);
    });
  }

  for (final action in ['stop', 'dispose']) {
    testWidgets('factory $action refuses returned provider generation', (
      tester,
    ) async {
      final records = AdmissionRecords();
      final provider = AdmissionProvider();
      late ModelSettingsController controller;
      controller = ModelSettingsController(
        ModelSettingsStore(records),
        createProvider: (_) {
          if (action == 'stop') {
            controller.stopTest();
          } else {
            controller.dispose();
          }
          return provider;
        },
      );
      await controller.test(config);
      final generated = provider.generations;
      final cancelled = provider.cancellations;
      if (!controller.isDisposed) controller.dispose();
      unawaited(provider.output.close());
      await tester.pump(const Duration(seconds: 31));
      expect(generated, 0);
      expect(cancelled, 1);
      expect(records.values, isEmpty);
    });
  }

  testWidgets('stale factory return cannot replace a newer test provider', (
    tester,
  ) async {
    final records = AdmissionRecords();
    final stale = AdmissionProvider(), fresh = AdmissionProvider();
    var factories = 0;
    late ModelSettingsController controller;
    controller = ModelSettingsController(
      ModelSettingsStore(records),
      createProvider: (_) {
        if (++factories == 1) {
          controller.stopTest();
          unawaited(controller.test(config));
          return stale;
        }
        return fresh;
      },
    );
    await controller.test(config);
    final staleGenerations = stale.generations;
    final freshGenerations = fresh.generations;
    controller.stopTest();
    final staleCancellations = stale.cancellations;
    final freshCancellations = fresh.cancellations;
    controller.dispose();
    unawaited(stale.output.close());
    unawaited(fresh.output.close());
    await tester.pump(const Duration(seconds: 31));
    expect(staleGenerations, 0);
    expect(freshGenerations, 1);
    expect(staleCancellations, 1);
    expect(freshCancellations, 1);
    expect(controller.testing, isFalse);
    expect(records.values, isEmpty);
  });
  testWidgets('disposal notification cannot admit a fresh connection test', (
    tester,
  ) async {
    final records = AdmissionRecords();
    final before = Map.of(records.values);
    final provider = AdmissionProvider();
    var factories = 0;
    final controller = AdmissionSettingsController(
      ModelSettingsStore(records),
      createProvider: (_) {
        factories++;
        return provider;
      },
      inspectInventory: (_) async => 'unused',
    );
    // Callback runs after notifyListeners unwinds, never during notification.
    controller.afterNotification = () => unawaited(controller.test(config));
    controller.dispose();
    final dispatched = factories;
    final testing = controller.testing;
    unawaited(provider.output.close());
    await tester.pump(const Duration(seconds: 31));
    expect(dispatched, 0);
    expect(provider.generations, 0);
    expect(testing, isFalse);
    expect(controller.isDisposed, isTrue);
    expect(records.values, before);
  });

  test(
    'inventory refuses dispatch after its status update closes the controller',
    () async {
      final records = AdmissionRecords();
      var requests = 0;
      final controller = AdmissionSettingsController(
        ModelSettingsStore(records),
        createProvider: (_) => AdmissionProvider(),
        inspectInventory: (_) async {
          requests++;
          return 'PRIVATE_LATE_INVENTORY';
        },
      );
      controller.afterNotification = controller.dispose;
      await controller.inspectInventory(config);
      expect(controller.isDisposed, isTrue);
      expect(requests, 0);
      expect(controller.busy, isFalse);
      expect(controller.inventoryStatus, isNot(contains('PRIVATE')));
      expect(records.values, isEmpty);
    },
  );

  for (final action in ['stop', 'dispose']) {
    testWidgets('initial connection status $action refuses provider dispatch', (
      tester,
    ) async {
      final records = AdmissionRecords();
      final provider = AdmissionProvider();
      var factories = 0;
      final controller = AdmissionSettingsController(
        ModelSettingsStore(records),
        createProvider: (_) {
          factories++;
          return provider;
        },
        inspectInventory: (_) async => 'unused',
      );
      controller.afterNotification = action == 'stop'
          ? () => controller.stopTest()
          : controller.dispose;
      await controller.test(config);
      final dispatched = factories;
      final status = controller.status;
      unawaited(provider.output.close());
      await tester.pump(const Duration(seconds: 31));
      if (!controller.isDisposed) controller.dispose();
      expect(dispatched, 0);
      expect(provider.generations, 0);
      expect(controller.testing, isFalse);
      expect(controller.busy, isFalse);
      if (action == 'stop') {
        expect(status, contains('Connection test stopped.'));
      }
      expect(records.values, isEmpty);
    });
  }
}
