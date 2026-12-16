// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/historical_model_observation_controller.dart';
import 'package:asg/models/historical_model_observation.dart';
import 'package:asg/services/historical_model_observation_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

final observation = HistoricalModelObservation(
  recordedAt: DateTime.utc(2026),
  sourceRevision: 'supplied',
  runs: const [],
  disconnectSeconds: 0,
  weightBytes: 1,
);

class Store extends HistoricalModelObservationStore {
  final gate = Completer<HistoricalModelObservation>();
  int reads = 0;
  @override
  Future<HistoricalModelObservation> load() {
    reads++;
    return gate.future;
  }
}

void main() {
  test(
    'retirement in busy notification admits no new read or notifier error',
    () async {
      final errors = <FlutterErrorDetails>[];
      final original = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = original);
      final store = Store();
      final controller = HistoricalModelObservationController(store: store);
      controller.addListener(controller.dispose);
      final work = controller.load();
      store.gate.complete(observation);
      await work;
      expect(store.reads, 0);
      expect(controller.isDisposed, isTrue);
      expect(controller.observation, isNull);
      expect(errors, isEmpty);
      controller.dispose();
      await controller.load();
      expect(store.reads, 0);
    },
  );
  for (final fails in [false, true]) {
    test(
      'final ${fails ? 'error' : 'success'} notification can retire safely',
      () async {
        final errors = <FlutterErrorDetails>[];
        final original = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = original);
        final store = Store();
        final controller = HistoricalModelObservationController(store: store);
        controller.addListener(() {
          if (!controller.loading) controller.dispose();
        });
        final work = controller.load();
        if (fails) {
          store.gate.completeError(StateError('PRIVATE'));
        } else {
          store.gate.complete(observation);
        }
        await work;
        expect(store.reads, 1);
        expect(controller.isDisposed, isTrue);
        expect(errors, isEmpty);
        controller.dispose();
      },
    );
    test(
      'already admitted ${fails ? 'failure' : 'success'} cannot adopt after retirement',
      () async {
        final store = Store();
        final controller = HistoricalModelObservationController(store: store);
        final work = controller.load();
        expect(store.reads, 1);
        controller.dispose();
        if (fails) {
          store.gate.completeError(StateError('PRIVATE'));
        } else {
          store.gate.complete(observation);
        }
        await work;
        expect(controller.observation, isNull);
        expect(controller.error, isNull);
        expect(controller.loading, isFalse);
      },
    );
  }
}
