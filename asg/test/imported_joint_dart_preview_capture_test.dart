// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:asg/controllers/imported_joint_dart_sdk_review_controller.dart';
import 'package:asg/models/imported_joint_dart_diagnostics.dart';
import 'package:asg/models/imported_linked_dart_bootstrap_launch.dart';
import 'package:asg/models/original_dart_staging_request.dart';
import 'package:asg/services/imported_joint_dart_sdk_review_store.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart'
    show ImportedDartOriginalParentPolicy;
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_joint_dart_diagnostics_test.dart'
    show suppliedFinding, suppliedResult;
import 'imported_joint_dart_review_intent_test.dart' show previewOwner;
import 'imported_joint_dart_sdk_review_controller_test.dart'
    show SdkHost, controller;
import 'imported_linked_dart_bootstrap_launch_test.dart' show misnamedAssets;
import 'original_dart_staging_request_test.dart' show assets, jointLaunch;

class _ObservedAssets extends UnmodifiableMapView<String, String> {
  _ObservedAssets(this.observe) : super(assets);
  final void Function() observe;

  @override
  Iterable<MapEntry<String, String>> get entries {
    observe();
    return super.entries;
  }
}

void main() {
  test(
    'the rechecked request reaches v5 without intercepting the codec',
    () async {
      final records = ready(), host = SdkHost()..reviewed = true;
      final owner = controller(records, host);
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      final before = Map.of(records.values);
      await owner.load('/sdk');
      await owner.reviewSdk(owner.request!);
      final receipt = owner.result!;
      await owner.previewDiagnostics(receipt);
      final shown = owner.diagnosticsPreview!;
      final count = records.writes.length;
      expect(await owner.prepareOriginalRequest(receipt, shown), isNull);
      expect(records.writes, hasLength(count));
      await owner.recheckDiagnostics(receipt, shown);
      final checked = owner.diagnosticsReview!;
      final other = owner.store.acquire();
      try {
        expect(await owner.prepareOriginalRequest(receipt, shown), isNull);
        owner.store.requireLease(other);
        expect(owner.diagnosticsReview, checked);
      } finally {
        owner.store.release(other);
      }
      final packet = (await owner.prepareOriginalRequest(receipt, shown))!;
      expect(packet.request.reviewDetails, checked.details);
      expect(packet.digest, shown.digest);
      expect(packet.domain, OriginalDartStagingDomain.jointSourceOnly);
      expect(packet.establishesOwnership, isFalse);
      expect(packet.authorizesRead, isFalse);
      expect(packet.authorizesExecution, isFalse);
      expect(packet.request.authorizesMutation, isFalse);
      final launch = jointLaunch(packet.request);
      final payload = ImportedLinkedDartTransportPayload.captureJoint(
        launch: launch,
        request: packet.request,
        assets: assets,
      );
      final bytes = payload.files
          .singleWhere((f) => f.name == 'request.json')
          .bytes;
      expect(jsonDecode(launch.contextJson)['version'], 5);
      expect(sha256.convert(bytes).toString(), shown.digest);
      expect(bytes, orderedEquals(utf8.encode(packet.requestJson)));
      expect(owner.diagnosticsReview, checked);
      expect(records.writes, hasLength(count + 4));

      await owner.reviewFileChanges(receipt, shown);
      final match = (await owner.verifyFinalReview(owner.finalReview!))!;
      final taken = (await owner.takeVerifiedOriginalRequest(match))!;
      expect(taken.requestJson, packet.requestJson);
      expect(taken.request.fileDetails, match.file);
      final bound = ImportedLinkedDartTransportPayload.captureJoint(
        launch: launch,
        request: taken.request,
        assets: assets,
      );
      expect(
        bound.files.singleWhere((f) => f.name == 'request.json').bytes,
        orderedEquals(bytes),
      );
      expect(await owner.takeVerifiedOriginalRequest(match), isNull);
      expect(
        await owner.takeVerifiedOriginalPair(
          match,
          labels: _labels(),
          assets: assets,
        ),
        isNull,
      );
      expect(records.writes, hasLength(count + 10));

      // Exercise the full verified route with the production request codec.
      await owner.reviewFileChanges(receipt, shown);
      final fresh = (await owner.verifyFinalReview(owner.finalReview!))!;
      final captured = (await owner.takeVerifiedOriginalPayload(
        fresh,
        launch: launch,
        assets: assets,
      ))!;
      expect(captured.files.last.bytes, orderedEquals(bytes));
      expect(captured.launch.contextJson, launch.contextJson);
      expect(() => captured.files.clear(), throwsUnsupportedError);
      expect(() => captured.files.last.bytes[0] = 0, throwsUnsupportedError);
      expect(
        await owner.takeVerifiedOriginalPair(
          fresh,
          labels: _labels(),
          assets: assets,
        ),
        isNull,
      );
      expect(records.writes, hasLength(count + 16));
      expect(records.writes, everyElement(isEmpty));
      expect(records.values, before);
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 1);
    },
  );

  group('verified original pair', _verifiedPairTests);
  group('captured preview inputs', _capturedPreviewTests);
}

JointDiagnosticsLaunchLabels _labels({
  int stagingInode = 4,
  int budget = 1000,
  String? nonce,
}) => (
  transportRoot: '/private/tmp/owned/transport-AAAAAA',
  transportDevice: 1,
  transportInode: 2,
  workspaceRoot: '/private/tmp/owned/workspace-parent-AAAAAA',
  workspaceDevice: 1,
  workspaceInode: 3,
  stagingDevice: 1,
  stagingInode: stagingInode,
  nonce: nonce ?? 'a' * 32,
  budgetMilliseconds: budget,
);

void _verifiedPairTests() {
  late Records records;
  late ImportedJointDartSdkReviewController owner;
  late JointDiagnosticsFinalReview checked;

  Future<void> verifyCurrent() async {
    final receipt = owner.result!;
    await owner.previewDiagnostics(receipt);
    final displayed = owner.diagnosticsPreview!;
    await owner.recheckDiagnostics(receipt, displayed);
    await owner.reviewFileChanges(receipt, displayed);
    checked = (await owner.verifyFinalReview(owner.finalReview!))!;
  }

  setUp(() async {
    records = ready();
    final host = SdkHost()..reviewed = true;
    owner = controller(records, host);
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 1);
      expect(records.writes, everyElement(isEmpty));
    });
    await owner.load('/sdk');
    await owner.reviewSdk(owner.request!);
    await verifyCurrent();
  });

  Future<JointDiagnosticsOriginalPair?> take({
    JointDiagnosticsLaunchLabels? labels,
    Map<String, String>? files,
  }) => owner.takeVerifiedOriginalPair(
    checked,
    labels: labels ?? _labels(),
    assets: files ?? assets,
  );

  test(
    'one match supplies request and v5 bytes without a prior packet',
    () async {
      final before = Map.of(records.values), count = records.writes.length;
      final events = <String>[];
      records.beforeCommit = () => events.add('check ${owner.store.readBusy}');
      final pending = take(
        files: _ObservedAssets(
          () => events.add('assets ${owner.store.readBusy}'),
        ),
      );
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      expect(await take(), isNull);
      final pair = (await pending)!;
      expect(events, ['check true', 'assets true', 'check true']);
      expect(records.writes, hasLength(count + 2));
      expect(records.values, before);
      expect(owner.store.readBusy, isFalse);
      final packet = pair.request, payload = pair.payload;
      expect(packet.digest, checked.preview.digest);
      expect(packet.request.fileDetails, checked.file);
      expect(packet.request.reviewDetails, checked.details);
      expect(packet.establishesOwnership, isFalse);
      expect(packet.authorizesRead, isFalse);
      expect(packet.authorizesExecution, isFalse);
      expect(payload.authorizesRead, isFalse);
      expect(payload.authorizesExecution, isFalse);
      final launch = jointLaunch(packet.request);
      expect(payload.launch.contextJson, launch.contextJson);
      final expected = ImportedLinkedDartTransportPayload.captureJoint(
        launch: launch,
        request: packet.request,
        assets: assets,
      );
      expect(payload.files.map((f) => f.name), [
        ...ImportedLinkedDartBootstrapLaunch.names,
        'request.json',
      ]);
      for (final (i, file) in payload.files.indexed) {
        expect(file.bytes, orderedEquals(expected.files[i].bytes));
        expect(file.digest, expected.files[i].digest);
      }
      expect(
        payload.files.last.bytes,
        orderedEquals(utf8.encode(packet.requestJson)),
      );
      expect(payload.files.last.digest, checked.preview.digest);
      final result = suppliedResult(packet.request);
      final observation = pair.decodeResponse(utf8.encode(jsonEncode(result)));
      expect(observation.request, same(packet.request));
      expect(observation.status, ImportedJointDartDiagnosticsStatus.clean);
      expect(observation.requestDigest, payload.files.last.digest);
      expect(observation.authorizesExecution, isFalse);
      expect(
        () => pair.decodeResponse(
          utf8.encode(jsonEncode({...result, 'request_sha256': '0' * 64})),
        ),
        throwsFormatException,
      );
      expect(
        await owner.takeVerifiedOriginalPayload(
          checked,
          launch: launch,
          assets: assets,
        ),
        isNull,
      );
      expect(await take(), isNull);
      expect(records.writes, hasLength(count + 2));
    },
  );

  test(
    'supplied responses stay bound to the pair and confer no permission',
    () async {
      final pair = (await take())!;
      final request = pair.request.request;
      final result = suppliedResult(request);
      final before = Map.of(records.values), count = records.writes.length;
      final refusal = {
        ...result,
        'status': 'unavailable',
        'reason': 'output_limit',
        'protocol_version': null,
      };
      final row = suppliedFinding(0, 1, 1);
      final issues = {
        ...result,
        'status': 'issues',
        'diagnostics': [row],
      };
      final otherRun = request.runId == 'e' * 32 ? 'f' * 32 : 'e' * 32;
      for (final invalid in [
        {...result, 'run_id': otherRun},
        {...result, 'execution_authorized': true},
        {...result, 'mutation_authorized': true},
        {
          ...refusal,
          'diagnostics': [row],
        },
      ]) {
        expect(
          () => pair.decodeResponse(utf8.encode(jsonEncode(invalid))),
          throwsFormatException,
        );
      }
      final signed = Uint8List.fromList([
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode(jsonEncode(result)),
      ]);
      expect(() => pair.decodeResponse(signed), throwsFormatException);
      for (final response in [refusal, issues]) {
        final raw = jsonEncode(response);
        final parsed = pair.decodeResponse(utf8.encode(raw));
        expect(parsed.status.name, response['status']);
        expect(parsed.reason, response['reason']);
        expect(parsed.recordJson, raw);
        expect(parsed.requestDigest, pair.payload.launch.requestDigest);
        expect(parsed.verifiesProject, isFalse);
        expect(parsed.sourceVerified, isFalse);
        expect(parsed.authorizesRead, isFalse);
        expect(parsed.authorizesExecution, isFalse);
        expect(parsed.authorizesProjectExecution, isFalse);
        expect(parsed.authorizesMutation, isFalse);
      }
      expect(records.writes, hasLength(count));
      expect(records.values, before);
      expect(await take(), isNull);
    },
  );

  test(
    'two verified runs on the same file cannot exchange supplied responses',
    () async {
      final first = (await take())!;
      await verifyCurrent();
      final second = (await take())!;
      expect(
        first.request.request.selectedPath,
        second.request.request.selectedPath,
      );
      expect(
        first.request.request.sdkReviewReceiptDigest,
        second.request.request.sdkReviewReceiptDigest,
      );
      expect(first.request.request.runId, isNot(second.request.request.runId));
      for (final (current, other) in [(first, second), (second, first)]) {
        final frame = utf8.encode(
          jsonEncode(suppliedResult(current.request.request)),
        );
        expect(
          current.decodeResponse(frame).requestDigest,
          current.payload.launch.requestDigest,
        );
        expect(() => other.decodeResponse(frame), throwsFormatException);
      }
    },
  );

  test('a stale match cannot consume a replacement or read assets', () async {
    await owner.reviewFileChanges(owner.result!, checked.preview);
    final fresh = (await owner.verifyFinalReview(owner.finalReview!))!;
    final count = records.writes.length;
    var readAssets = false;
    expect(await take(files: _ObservedAssets(() => readAssets = true)), isNull);
    expect(readAssets, isFalse);
    expect(records.writes, hasLength(count));
    final pair = (await owner.takeVerifiedOriginalPair(
      fresh,
      labels: _labels(stagingInode: 7),
      assets: assets,
    ))!;
    expect(
      pair.payload.launch.contextJson,
      jointLaunch(pair.request.request, inode: 7).contextJson,
    );
  });

  for (final mode in ['shared parent', 'nonce', 'budget', 'asset alias']) {
    test('invalid $mode returns neither half and consumes the match', () async {
      final labels = switch (mode) {
        'shared parent' => _labels(stagingInode: 3),
        'nonce' => _labels(nonce: '0' * 32),
        'budget' => _labels(budget: 0),
        _ => _labels(),
      };
      expect(
        await take(
          labels: labels,
          files: mode == 'asset alias' ? misnamedAssets(assets) : assets,
        ),
        isNull,
      );
      expect(await take(), isNull);
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      expect(owner.resultCurrent, isTrue);
    });
  }

  test(
    'a changed saved record at the second check withdraws the pair',
    () async {
      var checks = 0;
      final key = InspectedFolderStore.key;
      final saved = records.values[key]!;
      records.beforeCommit = () {
        if (++checks == 2) records.values[key] = '[]';
      };
      expect(await take(), isNull);
      expect(checks, 2);
      records.values[key] = saved;
      expect(owner.resultCurrent, isFalse);
      expect(await take(), isNull);
    },
  );

  for (final mode in ['Stop', 'dispose']) {
    test('$mode while capturing assets returns neither half', () async {
      var observed = false;
      final files = _ObservedAssets(() {
        observed = true;
        if (mode == 'Stop') {
          owner.stop();
        } else {
          owner.dispose();
        }
      });
      expect(await take(files: files), isNull);
      expect(observed, isTrue);
      expect(await take(), isNull);
      if (mode == 'Stop') expect(owner.preparationStopped, isTrue);
    });
  }
}

void _capturedPreviewTests() {
  late Records records;
  late ImportedJointDartSdkReviewController owner;
  late JointDiagnosticsIntentJob original;
  late JointDiagnosticsPreview displayed;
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
    displayed = owner.diagnosticsPreview!;
    expect(owner.diagnosticsPreview!.digest, first.digest);
    expect(owner.store.readBusy, isFalse);
  });

  Future<void> recheck() =>
      owner.recheckDiagnostics(original.receipt, displayed);

  test(
    'a fresh selection check preserves the exact preview bytes in v5',
    () async {
      final before = records.writes.length;
      expect(owner.diagnosticsReview!.details, isNull);
      await recheck();
      expect(owner.diagnosticsReview!.details, latest.reviewDetails);
      expect(owner.diagnosticsPreview, displayed);
      final checked = latest;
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
    'supplied release frames bind the rechecked preview and its SDK review',
    () async {
      String digest(String raw) => sha256.convert(utf8.encode(raw)).toString();

      Future<({String ready, String done})> checkedFrames() async {
        final preview = owner.diagnosticsPreview!;
        final previewed = latest;
        await owner.recheckDiagnostics(original.receipt, preview);
        expect(owner.diagnosticsReview, (
          preview: preview,
          details: latest.reviewDetails,
        ));
        expect(latest.requestJson, previewed.requestJson);
        expect(preview.digest, digest(previewed.requestJson));
        final launch = jointLaunch(latest);
        expect(launch.nonce, 'a' * 32);
        final request = OriginalDartStagingRequest.joint(latest);
        expect(request.establishesOwnership, isFalse);
        expect(request.authorizesRead, isFalse);
        expect(request.authorizesExecution, isFalse);

        // Identical supplied process and directory labels for every frame.
        // No native owner is acquired or closed by these checks.
        String frame({required bool ready}) {
          final raw = ImportedDartOriginalParentPolicy.outputReleaseFrame(
            request: request,
            context: launch.contextJson,
            child: 42,
            nonce: launch.nonce,
            transport: List.filled(9, 1),
            workspace: List.filled(9, 2),
            staging: List.filled(9, 3),
            ready: ready,
          );
          final data = jsonDecode(raw) as Map<String, dynamic>;
          expect(
            data['scope'],
            ready
                ? 'asg-joint-original-output-release-ready'
                : 'asg-joint-original-output-release-precheck',
          );
          expect(data['request_sha256'], preview.digest);
          expect(data['context_sha256'], digest(launch.contextJson));
          expect(
            data['sdk_identity_sha256'],
            digest(original.receipt.sdk!.recordJson),
          );
          expect(
            data['nested_request_sha256'],
            digest(original.review.requestJson),
          );
          expect(data['owner_matched'], isTrue);
          expect(data['owner_closed'], !ready);
          expect(data['sdk_identity_matched'], isTrue);
          if (ready) {
            expect(data.containsKey('release_bound'), isFalse);
            expect(data.containsKey('writable_grant'), isFalse);
          } else {
            expect(data['release_bound'], isTrue);
            expect(data['output_created'], isFalse);
            expect(data['writable_grant'], isFalse);
          }
          return raw;
        }

        return (ready: frame(ready: true), done: frame(ready: false));
      }

      final earlier = await checkedFrames();
      await owner.previewDiagnostics(original.receipt);
      expect(latest.selectedPath, first.selectedPath);
      expect(latest.replacement, first.replacement);
      expect(latest.sdkReviewReceiptDigest, first.sdkReviewReceiptDigest);
      expect(latest.runId, isNot(first.runId));
      final current = await checkedFrames();
      final frames = {
        'earlier ready': earlier.ready,
        'earlier final': earlier.done,
        'current ready': current.ready,
        'current final': current.done,
      };
      for (final expected in frames.entries) {
        for (final actual in frames.entries) {
          bool accept() => ImportedDartOriginalParentPolicy.acceptCapturedFrame(
            expected: expected.value,
            actual: actual.value,
          );
          if (expected.key == actual.key) {
            expect(accept(), isTrue);
          } else {
            expect(
              accept,
              throwsFormatException,
              reason: '${actual.key} cannot substitute for ${expected.key}',
            );
          }
        }
      }
    },
  );

  test(
    'two valid runs on the same file cannot exchange launch payloads',
    () async {
      await recheck();
      expect(owner.diagnosticsReview!.details, latest.reviewDetails);
      await owner.previewDiagnostics(original.receipt);
      final second = latest;
      expect(owner.diagnosticsReview!.details, isNull);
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
      final before = records.writes.length;
      await recheck();
      expect(records.writes, hasLength(before));
      expect(latest, same(second));
      expect(owner.diagnosticsReview!.details, isNull);
      expect(owner.diagnosticsPreview!.digest, second.digest);
    },
  );

  test(
    'a changed summary with the same digest cannot request a recheck',
    () async {
      final before = records.writes.length;
      await owner.recheckDiagnostics(original.receipt, (
        selectedPath: displayed.selectedPath,
        proposedByteLength: displayed.proposedByteLength + 1,
        proposedSha256: displayed.proposedSha256,
        digest: displayed.digest,
      ));
      expect(records.writes, hasLength(before));
      expect(latest, same(first));
      expect(owner.diagnosticsReview, (preview: displayed, details: null));
    },
  );

  test(
    'discard retires one request without changing the SDK or lease',
    () async {
      await recheck();
      await owner.reviewFileChanges(original.receipt, displayed);
      expect(owner.fileReview, first.fileDetails);
      final writes = records.writes.length;
      final other = owner.store.acquire();
      try {
        owner.discardDiagnosticsRequest(original.receipt, displayed);
        owner.store.requireLease(other);
      } finally {
        owner.store.release(other);
      }
      expect(owner.fileReview, isNull);
      expect(owner.diagnosticsReview, isNull);
      expect(owner.result, same(original.receipt));
      expect(owner.resultCurrent, isTrue);
      expect(owner.preparationStopped, isFalse);
      await recheck();
      expect(
        await owner.prepareOriginalRequest(original.receipt, displayed),
        isNull,
      );
      expect(records.writes, hasLength(writes));

      await owner.previewDiagnostics(original.receipt);
      final replacement = owner.diagnosticsPreview!;
      expect(replacement.digest, isNot(displayed.digest));
      owner.discardDiagnosticsRequest(original.receipt, displayed);
      expect(owner.diagnosticsPreview, replacement);
      owner.discardDiagnosticsRequest(original.receipt, replacement);
      expect(owner.diagnosticsPreview, isNull);
    },
  );

  Future<JointDiagnosticsFinalReview> reviewFile() async {
    await recheck();
    await owner.reviewFileChanges(original.receipt, displayed);
    return owner.finalReview!;
  }

  Future<JointDiagnosticsFinalReview> matchFile() async =>
      (await owner.verifyFinalReview(await reviewFile()))!;

  test(
    'verified request binds supplied finding coordinates to the file',
    () async {
      final checked = await matchFile();
      final request = (await owner.takeVerifiedOriginalRequest(checked))!
          .request;
      final data = {...suppliedResult(request), 'status': 'issues'};
      ImportedJointDartDiagnosticsObservation parse(int line, int column) =>
          ImportedJointDartDiagnosticsObservation.fromJson(
            jsonEncode({
              ...data,
              'diagnostics': [suppliedFinding(0, line, column)],
            }),
            request: request,
          );
      final accepted = parse(1, 1);
      expect(accepted.requestDigest, checked.preview.digest);
      expect(accepted.authorizesExecution, isFalse);
      expect(accepted.authorizesMutation, isFalse);
      expect(accepted.verifiesProject, isFalse);
      expect(() => parse(2, 1), throwsFormatException);
      expect(() => parse(1, 2), throwsFormatException);
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
    },
  );

  Future<ImportedLinkedDartTransportPayload?> takePayload(
    JointDiagnosticsFinalReview checked, {
    Map<String, String>? files,
    ImportedLinkedDartWorkspaceLaunch? launch,
  }) => owner.takeVerifiedOriginalPayload(
    checked,
    launch: launch ?? jointLaunch(first),
    assets: files ?? assets,
  );

  test(
    'verified v5 payload captures the exact five files between saved checks',
    () async {
      final checked = await matchFile();
      final before = Map.of(records.values), count = records.writes.length;
      final observations = <(bool, int)>[];
      final files = _ObservedAssets(() {
        observations.add((owner.store.readBusy, records.writes.length - count));
      });
      final pending = takePayload(checked, files: files);
      expect(owner.isFinalReviewCurrent(checked), isFalse);
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      expect(await takePayload(checked), isNull);
      final payload = (await pending)!;
      expect(observations, [(true, 1)]);
      expect(records.writes, hasLength(count + 2));
      expect(records.values, before);
      expect(payload.launch.contextJson, jointLaunch(first).contextJson);
      expect(payload.authorizesRead, isFalse);
      expect(payload.authorizesExecution, isFalse);
      expect(payload.files.map((f) => f.name), [
        ...ImportedLinkedDartBootstrapLaunch.names,
        'request.json',
      ]);
      for (final file in payload.files.take(4)) {
        expect(file.bytes, orderedEquals(utf8.encode(assets[file.name]!)));
      }
      final file = payload.files.last;
      expect(file.digest, checked.preview.digest);
      expect(file.bytes, orderedEquals(utf8.encode(first.requestJson)));
      expect(jsonDecode(utf8.decode(file.bytes))['run_id'], original.runId);
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      expect(await takePayload(checked), isNull);
      expect(records.writes, hasLength(count + 2));
    },
  );

  test(
    'an identical replacement and a competing request retire payload use',
    () async {
      final stale = await matchFile(), current = await matchFile();
      expect(stale.preview, current.preview);
      final count = records.writes.length;
      expect(await takePayload(stale), isNull);
      final other = owner.store.acquire();
      try {
        expect(await takePayload(current), isNull);
        owner.store.requireLease(other);
      } finally {
        owner.store.release(other);
      }
      expect(records.writes, hasLength(count));
      final pending = owner.takeVerifiedOriginalRequest(current);
      expect(await takePayload(current), isNull);
      expect(await pending, isNotNull);
      expect(await takePayload(current), isNull);
      expect(records.writes, hasLength(count + 2));
    },
  );

  for (final mode in ['changed file', 'alias', 'different run']) {
    test('verified payload refuses $mode and consumes the attempt', () async {
      final checked = await matchFile();
      final files = switch (mode) {
        'alias' => misnamedAssets(assets),
        'changed file' => {...assets, assets.keys.first: 'changed'},
        _ => assets,
      };
      final launch = mode == 'different run'
          ? jointLaunch(
              runJointDiagnosticsIntentJob((
                review: original.review,
                receipt: original.receipt,
                runId: original.runId == 'a' * 32 ? 'b' * 32 : 'a' * 32,
              )),
            )
          : jointLaunch(first);
      expect(await takePayload(checked, files: files, launch: launch), isNull);
      expect(await takePayload(checked), isNull);
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      expect(owner.result, same(original.receipt));
    });
  }

  for (final mode in ['optional input', 'Stop', 'dispose']) {
    test('verified payload withdrawn during asset capture on $mode', () async {
      final checked = await matchFile();
      final key = ImportedPlanStore.key(owner.root);
      expect(records.values.containsKey(key), isFalse);
      var observed = false;
      final files = _ObservedAssets(() {
        observed = true;
        switch (mode) {
          case 'optional input':
            records.values[key] = 'changed';
          case 'Stop':
            owner.stop();
          case 'dispose':
            owner.dispose();
        }
      });
      expect(await takePayload(checked, files: files), isNull);
      expect(observed, isTrue);
      records.values.remove(key);
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      expect(await takePayload(checked), isNull);
      if (mode == 'optional input') expect(owner.resultCurrent, isFalse);
      if (mode == 'Stop') expect(owner.preparationStopped, isTrue);
    });
  }

  test(
    'a conflict at the second durable check discards the captured payload',
    () async {
      final checked = await matchFile();
      var checks = 0;
      records.beforeCommit = () {
        if (++checks == 2) throw StateError('durable conflict');
      };
      expect(await takePayload(checked), isNull);
      expect(checks, 2);
      expect(owner.resultCurrent, isFalse);
      expect(await takePayload(checked), isNull);
    },
  );

  for (final mode in ['Stop', 'dispose', 'worker']) {
    test(
      'completion listener can withdraw a captured payload with $mode',
      () async {
        final checked = await matchFile();
        Object? worker;
        var called = false;
        void withdraw() {
          if (owner.busy) return;
          owner.removeListener(withdraw);
          called = true;
          switch (mode) {
            case 'Stop':
              owner.stop();
            case 'dispose':
              owner.dispose();
            case 'worker':
              worker = owner.store.acquire();
          }
        }

        owner.addListener(withdraw);
        try {
          expect(await takePayload(checked), isNull);
          expect(called, isTrue);
          if (mode == 'worker') owner.store.requireLease(worker!);
        } finally {
          if (worker != null) owner.store.release(worker!);
        }
        expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      },
    );
  }

  test('verified request still requires exact asset names', () async {
    final checked = await matchFile();
    final packet = (await owner.takeVerifiedOriginalRequest(checked))!;
    final files = misnamedAssets(assets);
    expect(
      () => jointLaunch(packet.request, files: files),
      throwsFormatException,
    );
    final launch = jointLaunch(packet.request);
    expect(
      () => ImportedLinkedDartTransportPayload.captureJoint(
        launch: launch,
        request: packet.request,
        assets: files,
      ),
      throwsFormatException,
    );
    expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
    expect(launch.requestDigest, checked.preview.digest);
    expect(packet.establishesOwnership, isFalse);
  });

  test('one settled match yields one fresh inert original request', () async {
    final review = await reviewFile();
    final initial = Map.of(records.values), writes = records.writes.length;
    expect(await owner.takeVerifiedOriginalRequest(review), isNull);
    expect(records.writes, hasLength(writes));

    Future<JointDartStagingRequest?>? premature;
    late JointDiagnosticsFinalReview witnessed;
    void duringPublication() {
      final pending = owner.finalReview;
      if (pending == null || !pending.savedInputsMatched) return;
      owner.removeListener(duringPublication);
      witnessed = pending;
      premature = owner.takeVerifiedOriginalRequest(pending);
    }

    owner.addListener(duringPublication);
    final checked = (await owner.verifyFinalReview(review))!;
    expect(premature, isNotNull);
    expect(await premature, isNull);
    expect(await owner.takeVerifiedOriginalRequest(witnessed), isNull);
    expect(await takePayload(witnessed), isNull);
    expect(records.writes, hasLength(writes + 2));
    final prior = latest;
    final pending = owner.takeVerifiedOriginalRequest(checked);
    expect(owner.isFinalReviewCurrent(checked), isFalse);
    expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
    final packet = (await pending)!;
    expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
    expect(records.writes, hasLength(writes + 4));
    expect(latest, isNot(same(prior)));
    expect(packet.requestJson, first.requestJson);
    expect(packet.digest, checked.preview.digest);
    expect(packet.request.reviewDetails, checked.details);
    expect(packet.request.fileDetails, checked.file);
    expect(packet.establishesOwnership, isFalse);
    expect(packet.authorizesRead, isFalse);
    expect(packet.authorizesExecution, isFalse);
    expect(packet.request.authorizesMutation, isFalse);
    final launch = jointLaunch(first);
    final payload = ImportedLinkedDartTransportPayload.captureJoint(
      launch: launch,
      request: packet.request,
      assets: assets,
    );
    expect(jsonDecode(launch.contextJson)['version'], 5);
    final file = payload.files.singleWhere((f) => f.name == 'request.json');
    expect(file.bytes, orderedEquals(utf8.encode(first.requestJson)));
    expect(file.digest, checked.preview.digest);
    expect(records.values, initial);
    expect(owner.result, same(original.receipt));
  });

  test('an identical replacement cannot reuse an old match', () async {
    final earlier = await matchFile(), fresh = await matchFile();
    expect(earlier.preview, fresh.preview);
    final count = records.writes.length;
    expect(await owner.takeVerifiedOriginalRequest(earlier), isNull);
    expect(owner.isFinalReviewCurrent(fresh), isTrue);
    final other = owner.store.acquire();
    try {
      expect(await owner.takeVerifiedOriginalRequest(fresh), isNull);
      owner.store.requireLease(other);
    } finally {
      owner.store.release(other);
    }
    expect(records.writes, hasLength(count));
    expect(
      (await owner.takeVerifiedOriginalRequest(fresh))!.digest,
      fresh.preview.digest,
    );
  });

  test('a witnessed change permanently retires a verified review', () async {
    final checked = await matchFile();
    final count = records.writes.length;
    final value = records.values[InspectedFolderStore.key]!;
    records.values[InspectedFolderStore.key] = '[]';
    expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
    records.values[InspectedFolderStore.key] = value;
    expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
    expect(records.writes, hasLength(count));
    expect(owner.result, same(original.receipt));
    expect(owner.resultCurrent, isFalse);
  });

  for (final failure in [1, 2]) {
    test(
      'a durable conflict at handoff check $failure consumes the match',
      () async {
        final checked = await matchFile();
        final initial = Map.of(records.values);
        var checks = 0;
        records.beforeCommit = () {
          if (++checks == failure) throw StateError('durable mismatch');
        };
        expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
        expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
        expect(checks, failure);
        expect(owner.resultCurrent, isFalse);
        expect(owner.result, same(original.receipt));
        expect(records.values, initial);
      },
    );
  }

  for (final mode in [
    'Stop',
    'discard',
    'edit',
    'dispose',
    'worker',
    'replace',
  ]) {
    test('verified original request withdrawn on final $mode', () async {
      final checked = await matchFile();
      Object? lease;
      Future<void>? followup;
      void withdraw() {
        if (owner.busy) return;
        owner.removeListener(withdraw);
        switch (mode) {
          case 'Stop':
            followup = owner.stop();
          case 'discard':
            owner.discardDiagnosticsRequest(original.receipt, displayed);
          case 'edit':
            owner.sdkFolderEdited();
          case 'dispose':
            owner.dispose();
          case 'worker':
            lease = owner.store.acquire();
          case 'replace':
            followup = owner.reviewFileChanges(original.receipt, displayed);
        }
      }

      owner.addListener(withdraw);
      try {
        expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
        await followup;
        expect(owner.result, same(original.receipt));
        if (mode == 'worker') owner.store.requireLease(lease!);
        if (mode == 'Stop') expect(owner.preparationStopped, isTrue);
        if (mode == 'replace') expect(owner.finalReview!.preview, displayed);
      } finally {
        if (lease != null) owner.store.release(lease!);
      }
      final count = records.writes.length;
      expect(await owner.takeVerifiedOriginalRequest(checked), isNull);
      expect(records.writes, hasLength(count));
    });
  }

  test(
    'one confirmation verifies exactly the displayed file and SDK',
    () async {
      final review = await reviewFile();
      expect(review.savedInputsMatched, isFalse);
      final writes = records.writes.length;
      final initial = Map.of(records.values);
      final checked = latest;
      final checking = owner.verifyFinalReview(review);
      expect(await owner.verifyFinalReview(review), isNull);
      final result = (await checking)!;
      expect(result.savedInputsMatched, isTrue);
      expect(result.preview, review.preview);
      expect(result.details, review.details);
      expect(result.file, review.file);
      expect(owner.isFinalReviewCurrent(result), isTrue);
      expect(owner.isFinalReviewCurrent(review), isFalse);
      expect(await owner.verifyFinalReview(review), isNull);
      expect(records.writes, hasLength(writes + 2));
      expect(records.values, initial);
      expect(latest, isNot(same(checked)));
      expect(latest.requestJson, first.requestJson);
      expect(owner.finalReview!.savedInputsMatched, isTrue);
      final next = await reviewFile();
      expect(next.preview, review.preview);
      expect(next.savedInputsMatched, isFalse);
      final count = records.writes.length;
      expect(await owner.verifyFinalReview(result), isNull);
      expect(owner.isFinalReviewCurrent(next), isTrue);
      expect(records.writes, hasLength(count));
    },
  );

  for (final failure in [1, 2]) {
    test(
      'durable conflict at saved input check $failure retires the review',
      () async {
        final review = await reviewFile();
        final initial = Map.of(records.values);
        var checks = 0;
        // The local cache is unchanged. Only the durable comparison fails.
        records.beforeCommit = () {
          if (++checks == failure) throw StateError('durable mismatch');
        };
        expect(await owner.verifyFinalReview(review), isNull);
        expect(checks, failure);
        expect(records.values, initial);
        expect(owner.finalReview, isNull);
        expect(owner.resultCurrent, isFalse);
        expect(owner.result, same(original.receipt));
        expect(owner.error, contains('could not be confirmed'));
        expect(await owner.verifyFinalReview(review), isNull);
        expect(checks, failure);
      },
    );
  }

  for (final action in ['Stop', 'discard', 'worker']) {
    test(
      '$action at the matched review notification prevents success',
      () async {
        final review = await reviewFile();
        Object? lease;
        Future<void>? stopping;
        JointDiagnosticsFinalReview? witnessed;
        void withdraw() {
          final current = owner.finalReview;
          if (current?.savedInputsMatched != true) return;
          owner.removeListener(withdraw);
          witnessed = current;
          switch (action) {
            case 'Stop':
              stopping = owner.stop();
            case 'discard':
              owner.discardDiagnosticsRequest(original.receipt, displayed);
            case 'worker':
              lease = owner.store.acquire();
          }
        }

        owner.addListener(withdraw);
        try {
          expect(await owner.verifyFinalReview(review), isNull);
          await stopping;
          expect(witnessed, isNotNull);
          expect(owner.result, same(original.receipt));
          expect(owner.finalReview, isNull);
          expect(owner.preparationStopped, action == 'Stop');
          if (action == 'worker') owner.store.requireLease(lease!);
        } finally {
          if (lease != null) owner.store.release(lease!);
        }
        expect(owner.finalReview?.savedInputsMatched, isNot(true));
        expect(owner.isFinalReviewCurrent(witnessed!), isFalse);
      },
    );
  }

  test('only the current reviewed file can supply a final summary', () async {
    expect(owner.finalReview, isNull);
    await recheck();
    expect(owner.finalReview, isNull);
    await owner.reviewFileChanges(original.receipt, displayed);
    final writes = records.writes.length, checked = latest;
    final review = owner.finalReview!;
    expect(review.preview, displayed);
    expect(review.details, first.reviewDetails);
    expect(review.file, first.fileDetails);
    expect(owner.checkFinalReviewAction(review), isTrue);
    final lease = owner.store.acquire();
    try {
      expect(owner.finalReview, isNull);
      expect(owner.checkFinalReviewAction(review), isFalse);
      owner.store.requireLease(lease);
    } finally {
      owner.store.release(lease);
    }
    expect(owner.checkFinalReviewAction(review), isTrue);
    expect(records.writes, hasLength(writes));
    expect(latest, same(checked));
  });

  test(
    'a fresh review of identical bytes retires the earlier summary',
    () async {
      final earlier = await reviewFile();
      final openEarlier = owner.openFinalReview!;
      final current = await reviewFile();
      expect(current.preview, earlier.preview);
      expect(current.details, earlier.details);
      expect(current.file, earlier.file);
      var updates = 0;
      owner.addListener(() => updates++);
      expect(openEarlier(), isNull);
      expect(owner.isFinalReviewCurrent(earlier), isFalse);
      expect(owner.checkFinalReviewAction(earlier), isFalse);
      expect(updates, 0);
      expect(owner.isFinalReviewCurrent(current), isTrue);
      expect(owner.checkFinalReviewAction(current), isTrue);
      expect(owner.fileReview, current.file);
    },
  );

  test(
    'another controller cannot use a summary at the same generation',
    () async {
      final review = await reviewFile();
      final other = previewOwner(records, SdkHost()..reviewed = true);
      addTearDown(() async {
        other.dispose();
        await other.cleanupFuture;
      });
      await other.load('/sdk');
      await other.reviewSdk(other.request!);
      final receipt = other.result!;
      await other.previewDiagnostics(receipt);
      final preview = other.diagnosticsPreview!;
      await other.recheckDiagnostics(receipt, preview);
      await other.reviewFileChanges(receipt, preview);
      final own = other.finalReview!;
      final writes = records.writes.length;
      expect(other.checkFinalReviewAction(review), isFalse);
      expect(await other.verifyFinalReview(review), isNull);
      expect(records.writes, hasLength(writes));
      expect(other.checkFinalReviewAction(own), isTrue);

      final foreign = (await owner.verifyFinalReview(review))!;
      final current = (await other.verifyFinalReview(own))!;
      final before = records.writes.length;
      expect(await other.takeVerifiedOriginalRequest(foreign), isNull);
      expect(
        await other.takeVerifiedOriginalPayload(
          foreign,
          launch: jointLaunch(latest),
          assets: assets,
        ),
        isNull,
      );
      expect(other.isFinalReviewCurrent(current), isTrue);
      expect(records.writes, hasLength(before));
    },
  );

  for (final duringBuild in [false, true]) {
    test(
      'stale final review refreshes only on action (build first $duringBuild)',
      () async {
        final review = await reviewFile();
        final writes = records.writes.length;
        var updates = 0;
        owner.addListener(() => updates++);
        final saved = records.values[InspectedFolderStore.key]!;
        records.values[InspectedFolderStore.key] = '[]';
        if (duringBuild) {
          expect(owner.isFinalReviewCurrent(review), isFalse);
          expect(owner.finalReview, isNull);
          expect(updates, 0);
          records.values[InspectedFolderStore.key] = saved;
        }
        expect(owner.checkFinalReviewAction(review), isFalse);
        expect(updates, 1);
        records.values[InspectedFolderStore.key] = saved;
        expect(owner.result, same(original.receipt));
        expect(owner.resultCurrent, isFalse);
        expect(owner.fileReview, isNull);
        expect(owner.error, isNotNull);
        expect(records.writes, hasLength(writes));
      },
    );
  }

  for (final mode in ['discard', 'edit', 'dispose', 'Stop']) {
    test('a final review cannot survive $mode', () async {
      final review = await reviewFile();
      switch (mode) {
        case 'discard':
          owner.discardDiagnosticsRequest(original.receipt, displayed);
        case 'edit':
          owner.sdkFolderEdited();
        case 'dispose':
          owner.dispose();
        case 'Stop':
          final pending = recheck();
          expect(owner.busy, isTrue);
          expect(owner.checkFinalReviewAction(review), isFalse);
          await owner.stop();
          await pending;
          expect(owner.preparationStopped, isTrue);
      }
      expect(owner.finalReview, isNull);
      expect(owner.checkFinalReviewAction(review), isFalse);
    });
  }

  test('discard at handoff prevents return of the withdrawn request', () async {
    await recheck();
    void withdraw() {
      if (owner.busy) return;
      owner.removeListener(withdraw);
      owner.discardDiagnosticsRequest(original.receipt, displayed);
    }

    owner.addListener(withdraw);
    expect(
      await owner.prepareOriginalRequest(original.receipt, displayed),
      isNull,
    );
    expect(owner.diagnosticsReview, isNull);
    expect(owner.resultCurrent, isTrue);
    expect(owner.canStop, isFalse);
  });

  test(
    'reviewing the compared file requires the same checked request',
    () async {
      Future<void> show() =>
          owner.reviewFileChanges(original.receipt, displayed);
      await show();
      expect(owner.fileReview, isNull);
      await recheck();
      final calls = records.writes.length;
      final lease = owner.store.acquire();
      try {
        await show();
        expect(owner.fileReview, isNull);
        expect(owner.workerBlocked, isTrue);
        owner.store.requireLease(lease);
        expect(records.writes, hasLength(calls));
      } finally {
        owner.store.release(lease);
      }
      await show();
      expect(owner.fileReview, first.fileDetails);
      expect(owner.error, isNull);
      expect(records.writes, hasLength(calls + 2));
      await recheck();
      expect(owner.fileReview, isNull);
      await show();
      expect(owner.fileReview, first.fileDetails);
      await owner.previewDiagnostics(original.receipt);
      final next = owner.diagnosticsPreview!;
      expect(owner.fileReview, isNull);
      await owner.recheckDiagnostics(original.receipt, next);
      await show();
      expect(owner.fileReview, isNull);
      expect(owner.diagnosticsPreview, next);
      await owner.reviewFileChanges(original.receipt, next);
      expect(owner.fileReview!.requestDigest, next.digest);
      final saved = records.values[InspectedFolderStore.key]!;
      records.values[InspectedFolderStore.key] = '[]';
      expect(owner.fileReview, isNull);
      records.values[InspectedFolderStore.key] = saved;
      expect(owner.fileReview, isNull);
      expect(owner.result, same(original.receipt));
    },
  );

  for (final mode in ['Stop', 'edit', 'dispose', 'worker', 'replace']) {
    test(
      'a completion listener can withhold the file review by $mode',
      () async {
        await recheck();
        Object? lease;
        Future<void>? pending;
        void withdraw() {
          if (owner.busy) return;
          owner.removeListener(withdraw);
          switch (mode) {
            case 'Stop':
              pending = owner.stop();
            case 'edit':
              owner.sdkFolderEdited();
            case 'dispose':
              owner.dispose();
            case 'worker':
              lease = owner.store.acquire();
            case 'replace':
              pending = owner.previewDiagnostics(original.receipt);
          }
        }

        owner.addListener(withdraw);
        try {
          await owner.reviewFileChanges(original.receipt, displayed);
          await pending;
          expect(owner.fileReview, isNull);
          expect(owner.result, same(original.receipt));
          if (mode == 'Stop') expect(owner.preparationStopped, isTrue);
          if (mode == 'replace') {
            expect(owner.diagnosticsPreview!.digest, isNot(displayed.digest));
          }
          if (mode == 'worker') owner.store.requireLease(lease!);
        } finally {
          if (lease != null) owner.store.release(lease!);
        }
      },
    );
  }

  test('a worker acquired by a completion listener keeps its lease', () async {
    await recheck();
    final checked = owner.diagnosticsReview!;
    late Object lease;
    void takeLease() {
      if (owner.busy) return;
      owner.removeListener(takeLease);
      lease = owner.store.acquire();
    }

    owner.addListener(takeLease);
    final packet = await owner.prepareOriginalRequest(
      original.receipt,
      displayed,
    );
    try {
      expect(packet, isNull);
      owner.store.requireLease(lease);
      expect(owner.diagnosticsReview, checked);
    } finally {
      owner.store.release(lease);
    }

    final writes = records.writes.length;
    final retried = await owner.prepareOriginalRequest(
      original.receipt,
      displayed,
    );
    expect(retried!.digest, displayed.digest);
    expect(records.writes, hasLength(writes + 2));
  });

  test('Stop during completion withdraws only the pending handoff', () async {
    await recheck();
    Future<void>? stopped;
    void stopAtCompletion() {
      if (owner.busy) return;
      owner.removeListener(stopAtCompletion);
      stopped = owner.stop();
    }

    owner.addListener(stopAtCompletion);
    final packet = await owner.prepareOriginalRequest(
      original.receipt,
      displayed,
    );
    expect(stopped, isNotNull);
    await stopped;
    expect(packet == null, isTrue, reason: 'Stop must withhold the request');
    expect(owner.preparationStopped, isTrue);
    expect(owner.canStop, isFalse);
    expect(owner.diagnosticsReview, isNull);
    expect(owner.result, same(original.receipt));
    expect(owner.resultCurrent, isTrue);
    expect(owner.store.readBusy, isFalse);
    expect(
      await owner.prepareOriginalRequest(original.receipt, displayed),
      isNull,
    );

    await owner.previewDiagnostics(original.receipt);
    final fresh = owner.diagnosticsPreview!;
    expect(fresh.digest, isNot(displayed.digest));
    await owner.recheckDiagnostics(original.receipt, fresh);
    final next = await owner.prepareOriginalRequest(original.receipt, fresh);
    expect(next!.digest, fresh.digest);
    expect(owner.canStop, isFalse);
    await owner.stop();
    expect(owner.diagnosticsReview!.details, next.request.reviewDetails);
  });

  for (final mode in ['edit', 'dispose', 'conflict', 'replacement']) {
    test(
      'completion listener can withdraw the original request by $mode',
      () async {
        await recheck();
        Future<void>? replacement;
        void withdraw() {
          if (owner.busy) return;
          owner.removeListener(withdraw);
          switch (mode) {
            case 'edit':
              owner.sdkFolderEdited();
            case 'dispose':
              owner.dispose();
            case 'conflict':
              records.values[InspectedFolderStore.key] = '[]';
            case 'replacement':
              replacement = owner.previewDiagnostics(original.receipt);
          }
        }

        owner.addListener(withdraw);
        final packet = await owner.prepareOriginalRequest(
          original.receipt,
          displayed,
        );
        await replacement;
        expect(packet, isNull);
        expect(owner.result, same(original.receipt));
        if (mode == 'replacement') {
          expect(owner.diagnosticsPreview!.digest, isNot(displayed.digest));
          expect(owner.diagnosticsReview!.details, isNull);
        } else {
          expect(owner.diagnosticsReview, isNull);
        }
      },
    );
  }

  for (final edit in [false, true]) {
    test(
      'final selection check refuses a ${edit ? 'withdrawn' : 'stale'} preview',
      () async {
        final saved = records.values[InspectedFolderStore.key]!;
        var checks = 0;
        records.beforeCommit = () {
          if (++checks != 2) return;
          if (edit) {
            owner.sdkFolderEdited();
          } else {
            records.values[InspectedFolderStore.key] = '[]';
          }
        };
        await recheck();
        records.values[InspectedFolderStore.key] = saved;
        expect(owner.resultCurrent, isFalse);
        expect(owner.result, same(original.receipt));
        expect(checks, 2);
        expect(owner.diagnosticsPreview, isNull);
        expect(owner.store.readBusy, isFalse);
      },
    );
  }
}
