// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/model_catalog_controller.dart';
import 'package:asg/models/model_catalog.dart';
import 'package:asg/services/model_catalog_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

final metadata = ModelCatalogMetadata(
  revision: 'supplied',
  license: 'test',
  architecture: 'Qwen3_5ForConditionalGeneration',
  bits: 4,
  mlxFormat: true,
  weightBytes: 1,
  downloadBytes: 1,
  checkedAt: DateTime.utc(2026),
);

class Service extends ModelCatalogService {
  final gate = Completer<ModelCatalogMetadata>();
  int checks = 0, closes = 0;
  void Function()? onClose;
  @override
  Future<ModelCatalogMetadata> check(ModelCatalogEntry entry) {
    checks++;
    return gate.future;
  }

  @override
  Future<List<ModelCatalogEntry>> search(String query) async {
    searches++;
    return [];
  }

  int searches = 0;
  @override
  void close() {
    closes++;
    onClose?.call();
    super.close();
  }
}

void main() {
  final entry = codingModelCatalog.first;
  test(
    'busy retirement admits no new service check and closes once on reentry',
    () async {
      final errors = <FlutterErrorDetails>[];
      final original = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = original);
      final service = Service();
      final controller = ModelCatalogController(service: service);
      service.onClose = controller.dispose;
      controller.addListener(controller.dispose);
      final work = controller.check(entry);
      service.gate.complete(metadata);
      await work;
      expect(service.checks, 0);
      expect(service.closes, 1);
      expect(errors, isEmpty);
      expect(controller.isDisposed, isTrue);
      expect(controller.metadata(entry), isNull);
      controller.dispose();
      expect(service.closes, 1);
    },
  );
  test(
    'throwing reentrant close retires once and retains original failure',
    () {
      final service = Service();
      final controller = ModelCatalogController(service: service);
      final failure = StateError('supplied close failure');
      service.onClose = () {
        controller.dispose();
        throw failure;
      };
      expect(controller.dispose, throwsA(same(failure)));
      expect(controller.isDisposed, isTrue);
      expect(service.closes, 1);
      controller.dispose();
      expect(service.closes, 1);
    },
  );
  test('discovery busy retirement admits no new search', () async {
    final errors = <FlutterErrorDetails>[];
    final original = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = original);
    final service = Service();
    final controller = ModelCatalogController(service: service);
    controller.showPreferredOnly(false);
    controller.addListener(controller.dispose);
    await controller.discover();
    expect(service.searches, 0);
    expect(service.closes, 1);
    expect(controller.isDisposed, isTrue);
    expect(controller.busy, isFalse);
    expect(controller.searchError, isNull);
    expect(errors, isEmpty);
  });
  for (final fails in [false, true]) {
    test(
      'final ${fails ? 'failure' : 'success'} notification retires without error',
      () async {
        final errors = <FlutterErrorDetails>[];
        final original = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = original);
        final service = Service();
        final controller = ModelCatalogController(service: service);
        controller.addListener(() {
          if (!controller.busy) controller.dispose();
        });
        final work = controller.check(entry);
        if (fails) {
          service.gate.completeError(StateError('PRIVATE'));
        } else {
          service.gate.complete(metadata);
        }
        await work;
        expect(service.checks, 1);
        expect(service.closes, 1);
        expect(errors, isEmpty);
        expect(controller.isDisposed, isTrue);
        controller.dispose();
      },
    );
    test(
      'admitted ${fails ? 'failure' : 'success'} cannot adopt after disposal',
      () async {
        final service = Service();
        final controller = ModelCatalogController(service: service);
        final work = controller.check(entry);
        expect(service.checks, 1);
        controller.dispose();
        if (fails) {
          service.gate.completeError(StateError('PRIVATE'));
        } else {
          service.gate.complete(metadata);
        }
        await work;
        expect(controller.metadata(entry), isNull);
        expect(controller.error(entry), isNull);
        expect(service.closes, 1);
        expect(controller.busy, isFalse);
      },
    );
  }
}
