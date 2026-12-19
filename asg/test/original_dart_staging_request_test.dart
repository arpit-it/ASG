// SCRATCH ONLY: immutable request/launch/payload labels, no native resources.
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:asg/models/original_dart_staging_request.dart';
import 'package:asg/models/imported_joint_dart_diagnostics.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/models/imported_linked_dart_bootstrap_launch.dart';

import 'imported_linked_dart_diagnostics_test.dart' show Fixture;
import 'imported_joint_dart_diagnostics_test.dart'
    show suppliedRequest, restore;

final assets = {
  for (final n in ImportedLinkedDartBootstrapLaunch.names)
    n: '# fixed supplied helper\n',
};

// Lookups still succeed, but the provider lists one helper twice.
class _DuplicateHelper extends MapView<String, String> {
  _DuplicateHelper() : super(assets);

  @override
  Iterable<String> get keys => [assets.keys.first, ...assets.keys.take(3)];

  @override
  Iterable<MapEntry<String, String>> get entries =>
      keys.map((name) => MapEntry(name, assets[name]!));
}

ImportedLinkedDartWorkspaceLaunch jointLaunch(
  ImportedJointDartDiagnosticsRequest r, {
  int device = 1,
  int inode = 4,
  String parent = '/private/tmp/owned',
  Map<String, String>? files,
}) => ImportedLinkedDartWorkspaceLaunch.createJointSourceOnlyStaging(
  transportRoot: '$parent/transport-AAAAAA',
  transportDevice: 1,
  transportInode: 2,
  workspaceRoot: '$parent/workspace-parent-AAAAAA',
  workspaceDevice: 1,
  workspaceInode: 3,
  stagingDevice: device,
  stagingInode: inode,
  nonce: 'a' * 32,
  request: r,
  assets: files ?? assets,
  budgetMilliseconds: 1000,
);
ImportedLinkedDartWorkspaceLaunch legacySource(
  ImportedLinkedDartDiagnosticsRequest r,
) => ImportedLinkedDartWorkspaceLaunch.createSourceOnlyStaging(
  transportRoot: '/private/tmp/owned/transport-AAAAAA',
  transportDevice: 1,
  transportInode: 2,
  workspaceRoot: '/private/tmp/owned/workspace-parent-AAAAAA',
  workspaceDevice: 1,
  workspaceInode: 3,
  stagingDevice: 1,
  stagingInode: 4,
  nonce: 'a' * 32,
  request: r,
  assets: assets,
  budgetMilliseconds: 1000,
);
void main() {
  test(
    'joint domain replacement and SDK identity mutations cannot enter carrier',
    () {
      final r = suppliedRequest();
      final original = jsonDecode(r.requestJson) as Map<String, dynamic>;
      for (final key in original.keys) {
        final changed = Map<String, dynamic>.of(original);
        final value = original[key];
        changed[key] = switch (value) {
          int() => value + 1,
          String() => '$value-mutated',
          _ => null,
        };
        expect(
          () => restore(jsonEncode(changed), r),
          throwsFormatException,
          reason: 'full Joint request field $key',
        );
      }
    },
  );

  test('joint context has exact closed fields and every derived label', () {
    final r = suppliedRequest(), l = jointLaunch(suppliedRequest());
    expect(jsonDecode(l.contextJson), {
      'version': 5,
      'scope': 'imported-joint-dart-source-only-staging-launch',
      'root': '/private/tmp/owned/transport-AAAAAA',
      'device': 1,
      'inode': 2,
      'nonce': 'a' * 32,
      'request_sha256': r.digest,
      'request_byte_length': utf8.encode(r.requestJson).length,
      'assets': [
        for (final n in ImportedLinkedDartBootstrapLaunch.names)
          {
            'name': n,
            'byte_length': utf8.encode(assets[n]!).length,
            'sha256': sha256.convert(utf8.encode(assets[n]!)).toString(),
          },
      ],
      'budget_ms': 1000,
      'workspace_root': '/private/tmp/owned/workspace-parent-AAAAAA',
      'workspace_device': 1,
      'workspace_inode': 3,
      'staging_root':
          '/private/tmp/owned/workspace-parent-AAAAAA/stage-parent-${'a' * 32}',
      'staging_device': 1,
      'staging_inode': 4,
    });
  });
  test('joint launch refuses duplicate asset names in four entries', () {
    final request = suppliedRequest();
    final files = _DuplicateHelper();
    expect(files.entries, hasLength(4));
    expect(() => jointLaunch(request, files: files), throwsFormatException);
  });

  test('joint capture refuses duplicate asset names in four entries', () {
    final request = suppliedRequest();
    final launch = jointLaunch(request);
    expect(
      () => ImportedLinkedDartTransportPayload.captureJoint(
        launch: launch,
        request: request,
        assets: _DuplicateHelper(),
      ),
      throwsFormatException,
    );
  });

  test('joint launch and capture retain canonical order for identity maps', () {
    final request = suppliedRequest();
    final expected = {for (final name in assets.keys) name: '# $name\n'};
    final files = Map<String, String>.identity();
    for (final name in expected.keys.toList().reversed) {
      files[String.fromCharCodes(name.codeUnits)] = expected[name]!;
    }
    final launch = jointLaunch(request, files: files);
    expect(
      launch.contextJson,
      jointLaunch(request, files: expected).contextJson,
    );
    final payload = ImportedLinkedDartTransportPayload.captureJoint(
      launch: launch,
      request: request,
      assets: files,
    );
    expect(payload.files.map((file) => file.name), [
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
    ]);
    for (final file in payload.files.take(expected.length)) {
      expect(utf8.decode(file.bytes), expected[file.name]);
    }
    expect(payload.files.last.digest, request.digest);
  });

  test('every helper identity and missing or extra helper refuses', () {
    final r = suppliedRequest(), l = jointLaunch(suppliedRequest());
    for (final n in ImportedLinkedDartBootstrapLaunch.names) {
      for (final changed in [
        {...assets, n: 'altered'},
        {...assets}..remove(n),
        {...assets, 'foreign.py': assets[n]!},
      ]) {
        expect(
          () => ImportedLinkedDartTransportPayload.captureJoint(
            launch: l,
            request: r,
            assets: changed,
          ),
          throwsFormatException,
          reason: n,
        );
      }
    }
  });

  test(
    'closed carriers preserve exact request objects and provide no authority',
    () {
      final linked = Fixture().diagnostics(), joint = suppliedRequest();
      final a = OriginalDartStagingRequest.linked(linked),
          b = OriginalDartStagingRequest.joint(joint);
      expect(a.requestJson, linked.requestJson);
      expect(b.requestJson, joint.requestJson);
      expect(a.digest, linked.digest);
      expect(b.digest, joint.digest);
      expect(a, isA<LinkedDartStagingRequest>());
      expect(b, isA<JointDartStagingRequest>());
      expect(switch (a) {
        LinkedDartStagingRequest(:final request) => request,
        _ => null,
      }, same(linked));
      expect(switch (b) {
        JointDartStagingRequest(:final request) => request,
        _ => null,
      }, same(joint));
      for (final c in [a, b]) {
        expect(c.authorizesRead, false);
        expect(c.authorizesExecution, false);
        expect(c.establishesOwnership, false);
        expect(
          () => c.scope.protectedRoots.add('/foreign'),
          throwsUnsupportedError,
        );
      }
    },
  );
  test(
    'joint launch is fixed v5/source-only and keeps complete request digest',
    () {
      final r = suppliedRequest(), launch = jointLaunch(suppliedRequest());
      final d = jsonDecode(launch.contextJson);
      expect(d['version'], 5);
      expect(d['scope'], 'imported-joint-dart-source-only-staging-launch');
      expect(d['request_sha256'], r.digest);
      expect(d['request_byte_length'], utf8.encode(r.requestJson).length);
      expect(d['staging_device'], 1);
      expect(d['staging_inode'], 4);
      expect(
        d['staging_root'],
        '/private/tmp/owned/workspace-parent-AAAAAA/stage-parent-${'a' * 32}',
      );
      expect(launch.authorizesRead, false);
      expect(launch.authorizesExecution, false);
    },
  );
  test('original legacy v2/v3/v4 canonical bytes remain reviewed goldens', () {
    final support = Fixture(capturedSupport: true)
        .diagnostics(includeCapturedSupport: true);
    final workspace = ImportedLinkedDartWorkspaceLaunch.create(
      transportRoot: '/private/tmp/owned/transport-AAAAAA',
      transportDevice: 1,
      transportInode: 2,
      workspaceRoot: '/private/tmp/owned/workspace-parent-AAAAAA',
      workspaceDevice: 1,
      workspaceInode: 3,
      nonce: 'a' * 32,
      request: support,
      assets: assets,
      budgetMilliseconds: 1000,
    );
    final stage = ImportedLinkedDartWorkspaceLaunch.createStaging(
      transportRoot: '/private/tmp/owned/transport-AAAAAA',
      transportDevice: 1,
      transportInode: 2,
      workspaceRoot: '/private/tmp/owned/workspace-parent-AAAAAA',
      workspaceDevice: 1,
      workspaceInode: 3,
      stagingDevice: 1,
      stagingInode: 4,
      nonce: 'a' * 32,
      request: support,
      assets: assets,
      budgetMilliseconds: 1000,
    );
    expect(
      sha256.convert(utf8.encode(workspace.contextJson)).toString(),
      '734c27da476498254fda6a2c50c33c11f20f2b851170d7c4383673a0045395c6',
    );
    expect(
      sha256.convert(utf8.encode(stage.contextJson)).toString(),
      '182f1cd367d45e746c5ee0b35bfb571e5a96fe6679c24a1ab608ea8880ad70a3',
    );
    expect(
      sha256
          .convert(
            utf8.encode(legacySource(Fixture().diagnostics()).contextJson),
          )
          .toString(),
      '8f90c6e07075f0ed693aaac960b3140843810b490d9ffa5c7fe4642389093f62',
    );
  });
  test('joint payload captures exact immutable request and four app files', () {
    final r = suppliedRequest(), launch = jointLaunch(suppliedRequest());
    final provider = Map<String, String>.of(assets);
    final payload = ImportedLinkedDartTransportPayload.captureJoint(
      launch: launch,
      request: r,
      assets: provider,
    );
    expect(payload.files.map((f) => f.name), [
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
    ]);
    expect(utf8.decode(payload.files.last.bytes), r.requestJson);
    provider[ImportedLinkedDartBootstrapLaunch.names.first] = 'mutated';
    expect(utf8.decode(payload.files.first.bytes), '# fixed supplied helper\n');
    expect(() => payload.files.clear(), throwsUnsupportedError);
    expect(() => payload.files.last.bytes[0] = 0, throwsUnsupportedError);
    expect(payload.authorizesExecution, false);
  });
  test('cross-domain launch/request capture refuses without conversion', () {
    final joint = suppliedRequest(), linked = Fixture().diagnostics();
    expect(
      () => ImportedLinkedDartTransportPayload.captureJoint(
        launch: legacySource(linked),
        request: joint,
        assets: assets,
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedLinkedDartTransportPayload.capture(
        launch: jointLaunch(joint),
        request: linked,
        assets: assets,
      ),
      throwsFormatException,
    );
  });
  test(
    'joint pure parent aliases foreign devices and protected paths refuse',
    () {
      final r = suppliedRequest();
      for (final p in [(2, 4), (1, 0), (1, 2), (1, 3)]) {
        expect(
          () => jointLaunch(r, device: p.$1, inode: p.$2),
          throwsFormatException,
        );
      }
      expect(
        () => jointLaunch(r, parent: r.sdkReviewRequest.sdkRoot),
        throwsFormatException,
      );
    },
  );
  for (final label in ['transport-AAAAAA', 'workspace-parent-AAAAAA']) {
    final root = '/private/tmp/owned/$label';
    for (final sdk in [root, '$root/sdk', root.toLowerCase()]) {
      test('joint launch refuses an overlapping SDK at $sdk', () {
        final request = suppliedRequest(sdkRoot: sdk);
        expect(() => jointLaunch(request), throwsFormatException);
      });
    }
    test('joint launch allows a disjoint SDK sharing the $label prefix', () {
      final request = suppliedRequest(sdkRoot: '$root-other');
      expect(jointLaunch(request).requestDigest, request.digest);
    });
  }
  test('mutated asset bytes cannot match joint launch manifest', () {
    final r = suppliedRequest(), launch = jointLaunch(suppliedRequest());
    expect(
      () => ImportedLinkedDartTransportPayload.captureJoint(
        launch: launch,
        request: r,
        assets: {
          ...assets,
          ImportedLinkedDartBootstrapLaunch.names.first: 'different',
        },
      ),
      throwsFormatException,
    );
  });
}
