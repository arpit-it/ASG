// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_dart_bootstrap_launch.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';

import 'imported_linked_dart_diagnostics_test.dart' show Fixture;

Map<String, String> misnamedAssets(Map<String, String> files) {
  final result = SplayTreeMap<String, String>(
    (a, b) => a.toLowerCase().compareTo(b.toLowerCase()),
  );
  for (final entry in files.entries) {
    result[entry.key.toUpperCase()] = entry.value;
  }
  return result;
}

void main() {
  final assets = {
    for (final name in ImportedLinkedDartBootstrapLaunch.names)
      name: '# ASG fixed source\n',
  };
  ImportedLinkedDartBootstrapLaunch create({
    String root = '/private/tmp/owned',
    int device = 1,
    int inode = 2,
    String nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    String request = '{}',
    Map<String, String>? files,
    int budget = 30000,
  }) => ImportedLinkedDartBootstrapLaunch.create(
    root: root,
    device: device,
    inode: inode,
    nonce: nonce,
    request: request,
    assets: files ?? assets,
    budgetMilliseconds: budget,
  );
  final diagnostic = Fixture(capturedSupport: true)
      .diagnostics(includeCapturedSupport: true);
  ImportedLinkedDartWorkspaceLaunch workspace({
    String transport = '/private/tmp/owned-job/transport-abc123',
    String parent = '/private/tmp/owned-job/workspace-parent-def456',
    int device = 1,
    int inode = 3,
  }) => ImportedLinkedDartWorkspaceLaunch.create(
    transportRoot: transport,
    transportDevice: 1,
    transportInode: 2,
    workspaceRoot: parent,
    workspaceDevice: device,
    workspaceInode: inode,
    nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    request: diagnostic,
    assets: assets,
    budgetMilliseconds: 30000,
  );
  ImportedLinkedDartWorkspaceLaunch staging({
    int device = 1,
    int inode = 4,
    ImportedLinkedDartDiagnosticsRequest? request,
  }) => ImportedLinkedDartWorkspaceLaunch.createStaging(
    transportRoot: '/private/tmp/owned-job/transport-abc123',
    transportDevice: 1,
    transportInode: 2,
    workspaceRoot: '/private/tmp/owned-job/workspace-parent-def456',
    workspaceDevice: 1,
    workspaceInode: 3,
    stagingDevice: device,
    stagingInode: inode,
    nonce: 'a' * 32,
    request: request ?? diagnostic,
    assets: assets,
    budgetMilliseconds: 30000,
  );
  test('distinct staging labels bind a fixed extra parent without upgrading legacy context', () {
    final original =
        jsonDecode(workspace().contextJson) as Map<String, dynamic>;
    expect(original['version'], 2);
    expect(original.containsKey('staging_root'), false);
    final launch = staging();
    final data = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    expect(data['version'], 3);
    expect(data['scope'], 'imported-linked-dart-staging-launch');
    expect(
      data['staging_root'],
      '/private/tmp/owned-job/workspace-parent-def456/stage-parent-${'a' * 32}',
    );
    expect(data['staging_device'], 1);
    expect(data['staging_inode'], 4);
    expect(launch.requestDigest, diagnostic.digest);
    expect(launch.authorizesRead, false);
    expect(launch.authorizesExecution, false);
  });
  test('staging labels reject absent support foreign devices and parent identity aliases', () {
    for (final (device, inode) in [(2, 4), (1, 0), (1, 2), (1, 3)]) {
      expect(
        () => staging(device: device, inode: inode),
        throwsFormatException,
      );
    }
    expect(
      () => staging(request: Fixture().diagnostics()),
      throwsFormatException,
    );
  });

  ImportedLinkedDartWorkspaceLaunch sourceOnly({
    int device = 1,
    int inode = 4,
    ImportedLinkedDartDiagnosticsRequest? request,
  }) => ImportedLinkedDartWorkspaceLaunch.createSourceOnlyStaging(
    transportRoot: '/private/tmp/owned-job/transport-abc123',
    transportDevice: 1,
    transportInode: 2,
    workspaceRoot: '/private/tmp/owned-job/workspace-parent-def456',
    workspaceDevice: 1,
    workspaceInode: 3,
    stagingDevice: device,
    stagingInode: inode,
    nonce: 'a' * 32,
    request: request ?? Fixture().diagnostics(),
    assets: assets,
    budgetMilliseconds: 30000,
  );
  test(
    'source-only staging preserves empty consent under a distinct purpose',
    () {
      for (final text in ['', 'void main() {}']) {
        final request = Fixture(replacement: text).diagnostics();
        final launch = sourceOnly(request: request);
        final data = jsonDecode(launch.contextJson) as Map<String, dynamic>;
        expect(data['version'], 4);
        expect(
          data['scope'],
          'imported-linked-dart-source-only-staging-launch',
        );
        expect(launch.requestDigest, request.digest);
        expect(request.supportManifest, isNull);
        expect(launch.authorizesExecution, false);
        expect(launch.authorizesRead, false);
      }
      expect(() => sourceOnly(request: diagnostic), throwsFormatException);
      for (final (device, inode) in [(2, 4), (1, 0), (1, 2), (1, 3)]) {
        expect(
          () => sourceOnly(device: device, inode: inode),
          throwsFormatException,
        );
      }
    },
  );

  test('transport payload freezes exactly five current bound files with read-only bytes', () {
    final source = Map<String, String>.of(assets);
    final launch = ImportedLinkedDartWorkspaceLaunch.create(
      transportRoot: '/private/tmp/owned-job/transport-abc123',
      transportDevice: 1,
      transportInode: 2,
      workspaceRoot: '/private/tmp/owned-job/workspace-parent-def456',
      workspaceDevice: 1,
      workspaceInode: 3,
      nonce: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      request: diagnostic,
      assets: source,
      budgetMilliseconds: 30000,
    );
    final payload = ImportedLinkedDartTransportPayload.capture(
      launch: launch,
      request: diagnostic,
      assets: source,
    );
    expect(payload.files.map((file) => file.name), [
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
    ]);
    final first = payload.files.first;
    source[first.name] = 'changed provider';
    expect(utf8.decode(first.bytes), assets[first.name]);
    expect(first.digest, sha256.convert(first.bytes).toString());
    expect(utf8.decode(payload.files.last.bytes), diagnostic.requestJson);
    expect(payload.files.last.digest, diagnostic.digest);
    expect(() => first.bytes[0] = 0, throwsUnsupportedError);
    expect(
      () => first.bytes.buffer.asUint8List()[0] = 0,
      throwsUnsupportedError,
    );
    expect(() => payload.files.clear(), throwsUnsupportedError);
    expect(payload.authorizesRead, false);
    expect(payload.authorizesExecution, false);
    expect(
      payload.byteLength,
      payload.files.fold<int>(0, (total, file) => total + file.bytes.length),
    );
    expect(
      () => ImportedLinkedDartTransportPayload.capture(
        launch: launch,
        request: diagnostic,
        assets: source,
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedLinkedDartTransportPayload.capture(
        launch: launch,
        request: Fixture(replacement: 'void main() { print(1); }')
            .diagnostics(),
        assets: assets,
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedLinkedDartTransportPayload.capture(
        launch: launch,
        request: diagnostic,
        assets: {...assets, 'extra.py': 'not admitted'},
      ),
      throwsFormatException,
    );
  });
  test('separate workspace continuity binds typed diagnostics without changing legacy wire', () {
    final before = create().contextJson;
    final value = workspace();
    final data = jsonDecode(value.contextJson) as Map<String, dynamic>;
    expect(data['version'], 2);
    expect(data['scope'], 'imported-linked-dart-workspace-launch');
    expect(data['root'], '/private/tmp/owned-job/transport-abc123');
    expect(
      data['workspace_root'],
      '/private/tmp/owned-job/workspace-parent-def456',
    );
    expect(data['workspace_device'], 1);
    expect(data['workspace_inode'], 3);
    expect(data['request_sha256'], diagnostic.digest);
    expect(
      data['request_byte_length'],
      utf8.encode(diagnostic.requestJson).length,
    );
    expect(value.requestDigest, diagnostic.digest);
    expect(value.authorizesRead, false);
    expect(value.authorizesExecution, false);
    expect(create().contextJson, before);
    expect((jsonDecode(before) as Map)['version'], 1);
  });
  test('workspace label refuses nested, foreign, aliased and protected parent scopes', () {
    for (final root in [
      '/private/tmp/owned-job/transport-abc123/workspace-parent',
      '/private/tmp/other-job/workspace-parent',
      '/private/tmp/owned-job/workspace-parent-def456/../workspace-parent',
      '/private/tmp/owned-job/workspace-parent-def456\u0000',
      'relative',
    ]) {
      expect(() => workspace(parent: root), throwsFormatException);
    }
    expect(() => workspace(inode: 2), throwsFormatException);
    expect(() => workspace(device: -1), throwsFormatException);
    expect(
      () => workspace(transport: '/private/tmp/owned-job/other'),
      throwsFormatException,
    );
    final root = diagnostic.root;
    expect(
      () => workspace(
        transport: '$root/transport-abc123',
        parent: '$root/workspace-parent-def456',
      ),
      throwsFormatException,
    );
  });
  test(
    'immutable exact ordered context binds original witness and trusted bytes',
    () {
      final value = create(
        root: '/private/tmp/owned 😀',
        request: '{"text":"\ufeff😀\\r\\n"}',
      );
      final data = jsonDecode(value.contextJson) as Map<String, dynamic>;
      expect(
        data.keys.join('|'),
        'version|scope|root|device|inode|nonce|request_sha256|request_byte_length|assets|budget_ms',
      );
      expect(data['device'], 1);
      expect(data['inode'], 2);
      expect(data['nonce'], value.nonce);
      expect(data['request_sha256'], value.requestDigest);
      final rows = data['assets'] as List;
      expect(
        rows.map((row) => row['name']),
        ImportedLinkedDartBootstrapLaunch.names,
      );
      for (final row in rows) {
        expect(row.keys.join('|'), 'name|byte_length|sha256');
        expect(
          row['sha256'],
          sha256.convert(utf8.encode(assets[row['name']]!)).toString(),
        );
      }
      final mutable = {...assets};
      final retained = create(files: mutable);
      mutable.clear();
      expect(retained.contextJson, create().contextJson);
    },
  );
  test('invalid original roots witness nonces and budgets refuse', () {
    for (final root in [
      '/',
      'relative',
      '/a/../b',
      '/a//b',
      '/a/',
      '/a\u0000b',
      '/${'x' * 1024}',
    ]) {
      expect(() => create(root: root), throwsFormatException);
    }
    expect(() => create(inode: 0), throwsFormatException);
    expect(() => create(device: -1), throwsFormatException);
    expect(() => create(nonce: '0' * 32), throwsFormatException);
    expect(() => create(nonce: 'a' * 31), throwsFormatException);
    for (final budget in [0, -1, 30001]) {
      expect(() => create(budget: budget), throwsFormatException);
    }
  });
  test('launch nonce labels reject terminal and embedded separators', () {
    for (final suffix in [
      '\n',
      '\r',
      '\r\n',
      '\u2028',
      '\u2029',
      ' ',
      '\u0000',
    ]) {
      expect(() => create(nonce: '${'a' * 32}$suffix'), throwsFormatException);
      expect(
        () => create(nonce: '${'a' * 16}$suffix${'a' * 16}'),
        throwsFormatException,
      );
    }
  });
  test('worker input freezes only the four exact bounded modules', () {
    final source = Map<String, String>.identity()..addAll(assets);
    final snapshot = ImportedLinkedDartBootstrapLaunch.snapshotAssets(source);
    source.clear();
    expect(snapshot, assets);
    expect(snapshot.clear, throwsUnsupportedError);
    for (final invalid in [
      misnamedAssets(assets),
      {...assets, assets.keys.first: 'x' * 1048577},
      {...assets}..remove(assets.keys.last),
    ]) {
      expect(
        () => ImportedLinkedDartBootstrapLaunch.snapshotAssets(invalid),
        throwsFormatException,
      );
    }
  });

  test('bootstrap requires exact asset names despite matching lookups', () {
    final files = misnamedAssets(assets);
    expect(assets.keys.every(files.containsKey), isTrue);
    expect(() => create(files: files), throwsFormatException);
  });
  test('linked capture requires exact asset names despite matching bytes', () {
    final launch = workspace();
    expect(
      () => ImportedLinkedDartTransportPayload.capture(
        launch: launch,
        request: diagnostic,
        assets: misnamedAssets(assets),
      ),
      throwsFormatException,
    );
  });
  test('fixed whitelist UTF8 and natural per-file/request limits', () {
    expect(
      () => create(files: {...assets, 'unknown.py': '# source'}),
      throwsFormatException,
    );
    expect(() => create(files: {}), throwsFormatException);
    expect(
      () => create(files: {...assets, assets.keys.first: ''}),
      throwsFormatException,
    );
    expect(
      () => create(files: {...assets, assets.keys.first: '\ud800'}),
      throwsFormatException,
    );
    expect(() => create(request: '\ud800'), throwsFormatException);
    expect(
      () =>
          create(files: {for (final name in assets.keys) name: 'x' * 1048576}),
      returnsNormally,
    );
    expect(
      () => create(files: {...assets, assets.keys.first: 'x' * 1048577}),
      throwsFormatException,
    );
    expect(() => create(request: 'x' * 65536), returnsNormally);
    expect(() => create(request: 'x' * 65537), throwsFormatException);
  });
}
