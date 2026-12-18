// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/models/original_dart_staging_request.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_dart_diagnostics_test.dart' show suppliedRequest;
import 'imported_joint_original_parent_preflight_test.dart' show assets;

void main() {
  const expected = {
    'jointParentPreflight': null,
    'jointCapturedSnapshotPrecheck': null,
    'jointReadonlyCapsulePrecheck': null,
    'jointCapturedSdkReadPrecheck': null,
    'jointOriginalInputCustodyPrecheck': null,
    'jointOutputReleasePrecheck': 'noOutput',
    'jointSourceFreeMarkerProbe': 'marker',
  };
  const labels = {
    'noOutput': (
      'asg-joint-original-output-input-carrier',
      'asg-joint-original-output-custody-release',
      'probe-owned-output-and-retire',
    ),
    'marker': (
      'asg-joint-original-marker-input-carrier',
      'asg-joint-original-marker-release',
      'source-free-marker-and-retire',
    ),
  };
  test('only the two output prechecks accept a release, each with its own wire labels', () {
    final programs = ImportedDartOriginalParentPolicy.programs;
    expect(programs, containsAll(expected.keys));
    for (final program in programs) {
      for (final release in [null, ...labels.keys]) {
        final reason = 'program=$program, release=$release';
        final check =
            ImportedDartOriginalParentPolicy.checkJointReleaseForTesting;
        if (expected.containsKey(program) && expected[program] == release) {
          expect(check(program, release), labels[release], reason: reason);
        } else {
          expect(
            () => check(program, release),
            throwsStateError,
            reason: reason,
          );
        }
      }
    }
  });

  test('unknown release labels cannot select a precheck', () {
    for (final program in expected.keys) {
      expect(
        () => ImportedDartOriginalParentPolicy.checkJointReleaseForTesting(
          program,
          'sourceStage',
        ),
        throwsArgumentError,
      );
    }
  });

  test('each joint entry allows only its own source-only program', () {
    final request = OriginalDartStagingRequest.joint(suppliedRequest());
    final checks = {
      'jointParentPreflight': ImportedDartOriginalParentPolicy.requirePurpose,
      'jointCapturedSnapshotPrecheck':
          ImportedDartOriginalParentPolicy.requireCapturedPurpose,
      'jointReadonlyCapsulePrecheck':
          ImportedDartOriginalParentPolicy.requireReadonlyCapsulePurpose,
      'jointCapturedSdkReadPrecheck':
          ImportedDartOriginalParentPolicy.requireCapturedSdkReadPurpose,
      'jointOriginalInputCustodyPrecheck':
          ImportedDartOriginalParentPolicy.requireInputCustodyPurpose,
      'jointOutputReleasePrecheck':
          ImportedDartOriginalParentPolicy.requireOutputReleasePurpose,
      'jointSourceFreeMarkerProbe':
          ImportedDartOriginalParentPolicy.requireMarkerPurpose,
    };
    for (final entry in checks.entries) {
      for (final program in ImportedDartOriginalParentPolicy.programs) {
        for (var mask = 0; mask < 64; mask++) {
          void check() => entry.value(
            request: request,
            program: program,
            sourceOnly: mask & 1 != 0,
            preparesWorkspace: mask & 2 != 0,
            preparesAnalyzerInputs: mask & 4 != 0,
            reviewsPublishers: mask & 8 != 0,
            handshakesAnalyzer: mask & 16 != 0,
            diagnosesSelectedFile: mask & 32 != 0,
          );
          if (program == entry.key && mask == 1) {
            check();
          } else {
            expect(
              check,
              throwsStateError,
              reason: '${entry.key} / $program / $mask',
            );
          }
        }
      }
    }
  });

  test('Stop blocks repeated and crossed release attempts before IO', () async {
    final request = suppliedRequest();
    final owner = ImportedLinkedDartWorkspaceDirectories()..stop();
    Never forbidden() => throw Exception('Stopped owner reached IO');
    await IOOverrides.runZoned(
      () async {
        for (final prepare in [
          owner.prepareJointSourceFreeMarkerOnlyForTesting,
          owner.prepareJointOutputReleaseOnlyForTesting,
          owner.prepareJointSourceFreeMarkerOnlyForTesting,
        ]) {
          await expectLater(
            prepare(
              request: request,
              nonce: 'a' * 32,
              assets: assets,
              budgetMilliseconds: 1000,
            ),
            throwsStateError,
          );
        }
      },
      createFile: (_) => forbidden(),
      createDirectory: (_) => forbidden(),
      getSystemTempDirectory: forbidden,
    );
    expect(owner.stagingPreflightEnteredForTesting, isFalse);
  });
}
