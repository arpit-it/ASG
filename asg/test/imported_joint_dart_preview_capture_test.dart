// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/imported_joint_dart_sdk_review_controller.dart';
import 'package:asg/models/imported_joint_dart_diagnostics.dart';
import 'package:asg/models/imported_linked_dart_bootstrap_launch.dart';
import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_joint_dart_review_intent_test.dart' show previewOwner;
import 'imported_joint_dart_sdk_review_controller_test.dart' show SdkHost;
import 'original_dart_staging_request_test.dart' show assets, jointLaunch;

void main() {
  late Records records;
  late ImportedJointDartSdkReviewController owner;
  late JointDiagnosticsIntentJob original;
  late ImportedJointDartDiagnosticsRequest first;
  late ImportedJointDartDiagnosticsRequest latest;

  setUp(() async {
    records = ready();
    final host = SdkHost()..reviewed = true;
    // Only the test observes the immutable inputs to the real preview codec.
    late JointDiagnosticsIntentJob job;
    owner = previewOwner(
      records,
      host,
      runner: (input) async {
        job = input;
        latest = runJointDiagnosticsIntentJob(input);
        return latest;
      },
    );
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 1);
      expect(records.writes, everyElement(isEmpty));
    });
    await owner.load('/sdk');
    await owner.reviewSdk(owner.request!);
    await owner.previewDiagnostics(owner.result!);
    original = job;
    first = latest;
    expect(owner.diagnosticsPreview!.digest, first.digest);
    expect(owner.store.readBusy, isFalse);
  });

  Future<ImportedJointDartDiagnosticsRequest> rebuild() =>
      owner.store.prepareDiagnosticsIntent(
        review: original.review,
        receipt: original.receipt,
        runId: original.runId,
        requireCurrent: () {
          if (!identical(owner.result, original.receipt) ||
              owner.diagnosticsPreview?.digest != first.digest) {
            throw StateError('Preview withdrawn.');
          }
        },
      );

  test(
    'a fresh selection check preserves the exact preview bytes in v5',
    () async {
      final before = records.writes.length;
      final checked = await rebuild();
      expect(checked, isNot(same(first)));
      expect(checked.requestJson, first.requestJson);
      expect(checked.authorizesMutation, isFalse);
      expect(records.writes, hasLength(before + 2));
      expect(owner.store.readBusy, isFalse);
      final launch = jointLaunch(first);
      final payload = ImportedLinkedDartTransportPayload.captureJoint(
        launch: launch,
        request: checked,
        assets: assets,
      );
      final context = jsonDecode(launch.contextJson) as Map<String, dynamic>;
      final bytes = utf8.encode(first.requestJson);
      final digest = sha256.convert(bytes).toString();
      expect(context['version'], 5);
      expect(context['request_byte_length'], bytes.length);
      expect(context['request_sha256'], digest);
      expect(digest, owner.diagnosticsPreview!.digest);
      final file = payload.files.singleWhere((f) => f.name == 'request.json');
      expect(file.bytes, orderedEquals(bytes));
      expect(file.digest, digest);
      expect(launch.authorizesExecution, isFalse);
      expect(launch.authorizesRead, isFalse);
      expect(payload.authorizesExecution, isFalse);
      expect(payload.authorizesRead, isFalse);
    },
  );

  test(
    'two valid runs on the same file cannot exchange launch payloads',
    () async {
      await owner.previewDiagnostics(original.receipt);
      final second = latest;
      expect(owner.diagnosticsPreview!.digest, second.digest);
      expect(second.sdkReviewReceiptDigest, first.sdkReviewReceiptDigest);
      expect(second.replacement, first.replacement);
      expect(second.runId, isNot(first.runId));
      for (final (previewed, other) in [(first, second), (second, first)]) {
        final launch = jointLaunch(previewed);
        expect(
          () => ImportedLinkedDartTransportPayload.captureJoint(
            launch: launch,
            request: other,
            assets: assets,
          ),
          throwsFormatException,
        );
      }
      await expectLater(rebuild(), throwsStateError);
      expect(owner.diagnosticsPreview!.digest, second.digest);
    },
  );

  for (final edit in [false, true]) {
    test(
      'final selection check refuses a ${edit ? 'withdrawn' : 'stale'} preview',
      () async {
        var checks = 0;
        records.beforeCommit = () {
          if (++checks != 2) return;
          if (edit) {
            owner.sdkFolderEdited();
          } else {
            records.values[InspectedFolderStore.key] = '[]';
          }
        };
        await expectLater(rebuild(), throwsStateError);
        expect(checks, 2);
        expect(owner.diagnosticsPreview, isNull);
        expect(owner.store.readBusy, isFalse);
      },
    );
  }
}
