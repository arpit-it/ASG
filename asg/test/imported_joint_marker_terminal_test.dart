// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/original_dart_staging_request.dart';

import 'imported_joint_dart_diagnostics_test.dart' show suppliedRequest;
import 'imported_linked_dart_diagnostics_test.dart' show Fixture;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';

void main() {
  const ready =
      "{\"version\":1,\"scope\":\"asg-joint-original-marker-ready\",\"pid\":42,\"nonce\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"context_sha256\":\"7ab4f24a1518186c174a3b759a6480ee067b0ffdf45d843a249841f7a480ab8e\",\"request_sha256\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"transport\":[1,2,16832,2,96,1,2,501,20],\"workspace\":[1,3,16832,2,96,1,2,501,20],\"staging\":[1,4,16832,2,96,1,2,501,20],\"captured_files\":5,\"prechecked_modules\":4,\"owner_matched\":true,\"owner_closed\":false,\"sdk_identity_matched\":true,\"sdk_identity_sha256\":\"bd2f591c85c90b895e0f7857c7a42a3d9e59806868317a939a5d3f56722f7e5a\",\"nested_request_sha256\":\"4613aab1a8874f252739f0808ae428a6a7ee4693666a014788cd7aecbd8a024e\"}\n";
  const complete =
      "{\"version\":1,\"scope\":\"asg-joint-original-marker-terminal\",\"pid\":42,\"nonce\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"context_sha256\":\"7ab4f24a1518186c174a3b759a6480ee067b0ffdf45d843a249841f7a480ab8e\",\"request_sha256\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"transport\":[1,2,16832,2,96,1,2,501,20],\"workspace\":[1,3,16832,2,96,1,2,501,20],\"staging\":[1,4,16832,2,96,1,2,501,20],\"captured_files\":5,\"prechecked_modules\":4,\"owner_matched\":true,\"owner_closed\":true,\"sdk_identity_matched\":true,\"sdk_identity_sha256\":\"bd2f591c85c90b895e0f7857c7a42a3d9e59806868317a939a5d3f56722f7e5a\",\"nested_request_sha256\":\"4613aab1a8874f252739f0808ae428a6a7ee4693666a014788cd7aecbd8a024e\",\"marker_verified\":true,\"marker_retired\":true,\"writable_grant\":false,\"status\":\"complete\",\"reason\":null,\"phase\":\"retired\",\"cleanup_known\":true,\"uncertain\":false,\"unknown_slots\":[],\"execution_authorized\":false,\"source_verified\":false,\"project_verified\":false,\"mutation_authorized\":false}\n";
  const stopped =
      "{\"version\":1,\"scope\":\"asg-joint-original-marker-terminal\",\"pid\":42,\"nonce\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"context_sha256\":\"7ab4f24a1518186c174a3b759a6480ee067b0ffdf45d843a249841f7a480ab8e\",\"request_sha256\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"transport\":[1,2,16832,2,96,1,2,501,20],\"workspace\":[1,3,16832,2,96,1,2,501,20],\"staging\":[1,4,16832,2,96,1,2,501,20],\"captured_files\":5,\"prechecked_modules\":4,\"owner_matched\":true,\"owner_closed\":true,\"sdk_identity_matched\":true,\"sdk_identity_sha256\":\"bd2f591c85c90b895e0f7857c7a42a3d9e59806868317a939a5d3f56722f7e5a\",\"nested_request_sha256\":\"4613aab1a8874f252739f0808ae428a6a7ee4693666a014788cd7aecbd8a024e\",\"marker_verified\":true,\"marker_retired\":true,\"writable_grant\":false,\"status\":\"stopped\",\"reason\":\"stopped\",\"phase\":\"retired\",\"cleanup_known\":true,\"uncertain\":false,\"unknown_slots\":[],\"execution_authorized\":false,\"source_verified\":false,\"project_verified\":false,\"mutation_authorized\":false}\n";
  const unknown =
      "{\"version\":1,\"scope\":\"asg-joint-original-marker-terminal\",\"pid\":42,\"nonce\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"context_sha256\":\"7ab4f24a1518186c174a3b759a6480ee067b0ffdf45d843a249841f7a480ab8e\",\"request_sha256\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"transport\":[1,2,16832,2,96,1,2,501,20],\"workspace\":[1,3,16832,2,96,1,2,501,20],\"staging\":[1,4,16832,2,96,1,2,501,20],\"captured_files\":5,\"prechecked_modules\":4,\"owner_matched\":true,\"owner_closed\":true,\"sdk_identity_matched\":true,\"sdk_identity_sha256\":\"bd2f591c85c90b895e0f7857c7a42a3d9e59806868317a939a5d3f56722f7e5a\",\"nested_request_sha256\":\"4613aab1a8874f252739f0808ae428a6a7ee4693666a014788cd7aecbd8a024e\",\"marker_verified\":false,\"marker_retired\":false,\"writable_grant\":false,\"status\":\"unknown\",\"reason\":\"cleanup_uncertain\",\"phase\":\"writing\",\"cleanup_known\":false,\"uncertain\":true,\"unknown_slots\":[],\"execution_authorized\":false,\"source_verified\":false,\"project_verified\":false,\"mutation_authorized\":false}\n";
  test('strict native marker collector binds complete stopped and unknown', () {
    for (final row in [
      (complete, 'complete'),
      (stopped, 'stopped'),
      (unknown, 'unknown'),
    ]) {
      expect(
        ImportedDartOriginalParentPolicy.markerWireForTesting(ready, row.$1),
        row.$2,
      );
    }
    expect(
      ImportedDartOriginalParentPolicy.markerUnreleasedWireForTesting(
        ready,
        unknown,
      ),
      'unknown',
    );
    expect(
      () => ImportedDartOriginalParentPolicy.markerUnreleasedWireForTesting(
        ready,
        complete,
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.markerUnreleasedWireForTesting(
        ready,
        stopped,
      ),
      throwsFormatException,
    );
  });
  test(
    'every static binding mismatch and false authorization fact refuses',
    () {
      final data = jsonDecode(complete) as Map<String, dynamic>;
      for (final key in [
        'version',
        'pid',
        'nonce',
        'context_sha256',
        'request_sha256',
        'nested_request_sha256',
        'sdk_identity_sha256',
        'captured_files',
        'prechecked_modules',
        'owner_matched',
        'sdk_identity_matched',
        'transport',
        'workspace',
        'staging',
      ]) {
        final value = data[key];
        final changed = {
          ...data,
          key: value is bool
              ? !value
              : value is int
              ? value + 1
              : value is List
              ? [...value, 0]
              : '$value-changed',
        };
        expect(
          () => ImportedDartOriginalParentPolicy.markerWireForTesting(
            ready,
            '${jsonEncode(changed)}\n',
          ),
          throwsFormatException,
          reason: key,
        );
      }
      for (final status in [complete, stopped]) {
        final value = jsonDecode(status) as Map<String, dynamic>;
        for (final key in [
          'owner_matched',
          'sdk_identity_matched',
          'owner_closed',
          'marker_retired',
          'cleanup_known',
        ]) {
          expect(
            () => ImportedDartOriginalParentPolicy.markerWireForTesting(
              ready,
              '${jsonEncode({...value, key: false})}\n',
            ),
            throwsFormatException,
            reason: key,
          );
        }
      }
      for (final key in [
        'writable_grant',
        'execution_authorized',
        'source_verified',
        'project_verified',
        'mutation_authorized',
      ]) {
        expect(
          () => ImportedDartOriginalParentPolicy.markerWireForTesting(
            ready,
            '${jsonEncode({...data, key: true})}\n',
          ),
          throwsFormatException,
          reason: key,
        );
      }
    },
  );
  test('known retirement cannot be collected without concrete EOF close', () {
    for (final terminal in [complete, stopped]) {
      expect(
        () => ImportedDartOriginalParentPolicy.markerWithoutEOFForTesting(
          ready,
          terminal,
        ),
        throwsFormatException,
      );
    }
    expect(
      ImportedDartOriginalParentPolicy.markerWithoutEOFForTesting(
        ready,
        unknown,
      ),
      'unknown',
    );
  });
  test('marker purpose is Joint source-only and cannot select another fixed action', () {
    final joint = OriginalDartStagingRequest.joint(suppliedRequest());
    for (final program in ImportedDartOriginalParentPolicy.programs) {
      void action() => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: joint,
        program: program,
        sourceOnly: true,
      );
      if (program == 'jointSourceFreeMarkerProbe') {
        action();
      } else {
        expect(action, throwsStateError, reason: program);
      }
    }
    final legacy = OriginalDartStagingRequest.linked(Fixture().diagnostics());
    expect(
      () => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: legacy,
        program: 'jointSourceFreeMarkerProbe',
        sourceOnly: true,
      ),
      throwsStateError,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: joint,
        program: 'jointSourceFreeMarkerProbe',
        sourceOnly: false,
      ),
      throwsStateError,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: joint,
        program: 'jointSourceFreeMarkerProbe',
        sourceOnly: true,
        preparesWorkspace: true,
      ),
      throwsStateError,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: joint,
        program: 'jointSourceFreeMarkerProbe',
        sourceOnly: true,
        preparesAnalyzerInputs: true,
      ),
      throwsStateError,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: joint,
        program: 'jointSourceFreeMarkerProbe',
        sourceOnly: true,
        reviewsPublishers: true,
      ),
      throwsStateError,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: joint,
        program: 'jointSourceFreeMarkerProbe',
        sourceOnly: true,
        handshakesAnalyzer: true,
      ),
      throwsStateError,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.requireMarkerPurpose(
        request: joint,
        program: 'jointSourceFreeMarkerProbe',
        sourceOnly: true,
        diagnosesSelectedFile: true,
      ),
      throwsStateError,
    );
    expect(
      () => ImportedDartOriginalParentPolicy.attemptUnpreparedMarkerSeal(joint),
      throwsStateError,
    );
  });
  test(
    'actual final-stamp predicate rejects every foreign or unstable field',
    () {
      final creator = [1, 2, 16832, 2, 96, 1, 2, 501, 20];
      final retired = [1, 2, 16832, 2, 96, 3, 4, 501, 20];
      ImportedDartOriginalParentPolicy.markerFinalStampForTesting(
        creator,
        retired,
        retired,
        retired,
      );
      for (var field = 0; field < 9; field++) {
        final changed = [...retired];
        changed[field]++;
        expect(
          () => ImportedDartOriginalParentPolicy.markerFinalStampForTesting(
            creator,
            retired,
            retired,
            changed,
          ),
          throwsStateError,
          reason: 'final field $field',
        );
      }
      for (final field in [0, 1, 2, 7, 8]) {
        final foreign = [...retired];
        foreign[field]++;
        expect(
          () => ImportedDartOriginalParentPolicy.markerFinalStampForTesting(
            creator,
            foreign,
            foreign,
            foreign,
          ),
          throwsStateError,
          reason: 'creator field $field',
        );
      }
    },
  );
  test(
    'actual entry latch refuses foreign92 or catalog before mutation state',
    () {
      final original = [1, 2, 16832, 2, 96, 1, 2, 501, 20];
      expect(
        ImportedDartOriginalParentPolicy.markerEntryLatchForTesting(
          original,
          original,
          [],
        ),
        isTrue,
      );
      for (var field = 0; field < 9; field++) {
        final changed = [...original];
        changed[field]++;
        expect(
          () => ImportedDartOriginalParentPolicy.markerEntryLatchForTesting(
            original,
            changed,
            [],
          ),
          throwsStateError,
          reason: 'pre-entry field $field',
        );
      }
      expect(
        () => ImportedDartOriginalParentPolicy.markerEntryLatchForTesting(
          original,
          original,
          ['foreign'],
        ),
        throwsStateError,
      );
    },
  );
  test(
    'actual pure retirement bindings reject foreign epochs and identities',
    () {
      ImportedDartOriginalParentPolicy.markerOriginBindingsForTesting(-1);
      ImportedDartOriginalParentPolicy.markerOriginBindingsForTesting(
        -1,
        retiredEpoch: true,
      );
      for (var field = 0; field < 7; field++) {
        expect(
          () => ImportedDartOriginalParentPolicy.markerOriginBindingsForTesting(
            field,
          ),
          throwsStateError,
          reason: 'binding $field',
        );
        if (field == 4) continue; // Stop clears only the work epoch.
        expect(
          () => ImportedDartOriginalParentPolicy.markerOriginBindingsForTesting(
            field,
            retiredEpoch: true,
          ),
          throwsStateError,
          reason: 'binding $field after Stop',
        );
      }
      // A revoked work epoch permits only this pure retirement binding check.
      // No original owner, descriptor, work grant or native ACK exists here.
    },
  );
  test(
    'trailing or repeated terminal bytes never yield a retirement record',
    () {
      for (final extra in ['\n', ' ', complete, 'x', 'x' * 4097]) {
        expect(
          () => ImportedDartOriginalParentPolicy.markerWireForTesting(
            ready,
            complete + extra,
          ),
          throwsFormatException,
        );
      }
    },
  );
}
