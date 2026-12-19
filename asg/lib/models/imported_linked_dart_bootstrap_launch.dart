// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_linked_dart_diagnostics.dart';
import 'imported_joint_dart_diagnostics.dart';
import 'original_dart_staging_request.dart';

/// Continuity labels supplied by the trusted current native launch, not consent,
/// transferable creator provenance or a capability restored from request JSON.
final class ImportedLinkedDartBootstrapLaunch {
  ImportedLinkedDartBootstrapLaunch._(
    this.contextJson,
    this.nonce,
    this.requestDigest,
  );
  static const names = [
    'imported_linked_dart_diagnostics.py',
    'imported_linked_commit_edit_comparison.py',
    'imported_linked_commit_copy_recheck.py',
    'prepare_self_candidate.py',
  ];
  final String contextJson, nonce, requestDigest;

  /// Freeze the four exact module names and bounded strings on the owner
  /// isolate. A provider may use case-insensitive or identity-based lookups.
  /// Launch and capture still validate the encoded bytes and manifest.
  static Map<String, String> snapshotAssets(Map<String, String> assets) {
    const invalid = FormatException('Invalid fixed SDK assets.');
    if (assets.length != names.length) throw invalid;
    final snapshot = <String, String>{};
    for (final MapEntry(key: name, value: text) in assets.entries) {
      if (!names.contains(name) ||
          snapshot.containsKey(name) ||
          text.length > 1024 * 1024) {
        throw invalid;
      }
      snapshot[name] = text;
    }
    if (snapshot.length != names.length) throw invalid;
    return Map.unmodifiable(snapshot);
  }

  factory ImportedLinkedDartBootstrapLaunch.create({
    required String root,
    required int device,
    required int inode,
    required String nonce,
    required String request,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) {
    void require(bool value) {
      if (!value) {
        throw const FormatException('Invalid fixed SDK launch context.');
      }
    }

    List<int> bytes(String value) {
      final result = utf8.encode(value);
      require(utf8.decode(result) == value);
      return result;
    }

    require(
      path.posix.isAbsolute(root) &&
          path.posix.normalize(root) == root &&
          root != '/' &&
          !root.contains('\u0000') &&
          bytes(root).length <= 1023,
    );
    require(
      device >= 0 &&
          inode > 0 &&
          RegExp(r'^[a-f0-9]{32}$').hasMatch(nonce) &&
          nonce != '0' * 32 &&
          budgetMilliseconds > 0 &&
          budgetMilliseconds <= 30000,
    );
    final snapshot = snapshotAssets(assets);
    final requestBytes = bytes(request);
    require(requestBytes.length <= 65536);
    final files = <Map<String, Object>>[];
    var total = 0;
    for (final name in names) {
      final body = bytes(snapshot[name]!);
      require(body.isNotEmpty && body.length <= 1024 * 1024);
      total += body.length;
      files.add({
        'name': name,
        'byte_length': body.length,
        'sha256': sha256.convert(body).toString(),
      });
    }
    require(total <= 4 * 1024 * 1024);
    final digest = sha256.convert(requestBytes).toString();
    final encoded = jsonEncode({
      'version': 1,
      'scope': 'asg-linked-sdk-bootstrap-launch',
      'root': root,
      'device': device,
      'inode': inode,
      'nonce': nonce,
      'request_sha256': digest,
      'request_byte_length': requestBytes.length,
      'assets': files,
      'budget_ms': budgetMilliseconds,
    });
    require(utf8.encode(encoded).length <= 8192);
    return ImportedLinkedDartBootstrapLaunch._(encoded, nonce, digest);
  }
}

/// Current native launch continuity for two separately created owned siblings.
/// This packet cannot establish creator provenance, consent or execution rights.
/// The fixed entry still refuses this mode until its physical handoff is admitted.
final class ImportedLinkedDartWorkspaceLaunch {
  ImportedLinkedDartWorkspaceLaunch._(
    this.contextJson,
    this.nonce,
    this.requestDigest,
  );

  final String contextJson, nonce, requestDigest;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;

  /// Supplied labels for a distinct native staging purpose, never ownership.
  /// The host must create/retain this exact extra parent before sealing inputs.
  /// Legacy v2 workers reject this context; no existing dispatch is upgraded.
  factory ImportedLinkedDartWorkspaceLaunch.createStaging({
    required String transportRoot,
    required int transportDevice,
    required int transportInode,
    required String workspaceRoot,
    required int workspaceDevice,
    required int workspaceInode,
    required int stagingDevice,
    required int stagingInode,
    required String nonce,
    required ImportedLinkedDartDiagnosticsRequest request,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) {
    if (request.supportManifest == null ||
        request.diagnosticsProfile !=
            ImportedLinkedDartDiagnosticsRequest.supportProfile ||
        stagingDevice != workspaceDevice ||
        stagingInode <= 0 ||
        stagingInode == workspaceInode ||
        (stagingDevice == transportDevice && stagingInode == transportInode)) {
      throw const FormatException('Invalid fixed staging parent labels.');
    }
    final legacy = ImportedLinkedDartWorkspaceLaunch.create(
      transportRoot: transportRoot,
      transportDevice: transportDevice,
      transportInode: transportInode,
      workspaceRoot: workspaceRoot,
      workspaceDevice: workspaceDevice,
      workspaceInode: workspaceInode,
      nonce: nonce,
      request: request,
      assets: assets,
      budgetMilliseconds: budgetMilliseconds,
    );
    final stageRoot = '$workspaceRoot/stage-parent-$nonce';
    if (utf8.encode(stageRoot).length > 1023) {
      throw const FormatException('Staging parent label exceeds its bound.');
    }
    final data = jsonDecode(legacy.contextJson) as Map<String, dynamic>;
    data['version'] = 3;
    data['scope'] = 'imported-linked-dart-staging-launch';
    data['staging_root'] = stageRoot;
    data['staging_device'] = stagingDevice;
    data['staging_inode'] = stagingInode;
    final encoded = jsonEncode(data);
    if (utf8.encode(encoded).length > 8192) {
      throw const FormatException('Staging context exceeds its bound.');
    }
    return ImportedLinkedDartWorkspaceLaunch._(
      encoded,
      nonce,
      legacy.requestDigest,
    );
  }

  /// Current selected-only scope, including empty text, under a distinct purpose.
  /// These labels confer no ownership or SDK execution authority.
  factory ImportedLinkedDartWorkspaceLaunch.createSourceOnlyStaging({
    required String transportRoot,
    required int transportDevice,
    required int transportInode,
    required String workspaceRoot,
    required int workspaceDevice,
    required int workspaceInode,
    required int stagingDevice,
    required int stagingInode,
    required String nonce,
    required ImportedLinkedDartDiagnosticsRequest request,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) => ImportedLinkedDartWorkspaceLaunch._sourceOnlyOriginal(
    transportRoot: transportRoot,
    transportDevice: transportDevice,
    transportInode: transportInode,
    workspaceRoot: workspaceRoot,
    workspaceDevice: workspaceDevice,
    workspaceInode: workspaceInode,
    stagingDevice: stagingDevice,
    stagingInode: stagingInode,
    nonce: nonce,
    request: OriginalDartStagingRequest.linked(request),
    assets: assets,
    budgetMilliseconds: budgetMilliseconds,
  );
  factory ImportedLinkedDartWorkspaceLaunch.createJointSourceOnlyStaging({
    required String transportRoot,
    required int transportDevice,
    required int transportInode,
    required String workspaceRoot,
    required int workspaceDevice,
    required int workspaceInode,
    required int stagingDevice,
    required int stagingInode,
    required String nonce,
    required ImportedJointDartDiagnosticsRequest request,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) => ImportedLinkedDartWorkspaceLaunch._sourceOnlyOriginal(
    transportRoot: transportRoot,
    transportDevice: transportDevice,
    transportInode: transportInode,
    workspaceRoot: workspaceRoot,
    workspaceDevice: workspaceDevice,
    workspaceInode: workspaceInode,
    stagingDevice: stagingDevice,
    stagingInode: stagingInode,
    nonce: nonce,
    request: OriginalDartStagingRequest.joint(request),
    assets: assets,
    budgetMilliseconds: budgetMilliseconds,
  );
  factory ImportedLinkedDartWorkspaceLaunch._sourceOnlyOriginal({
    required String transportRoot,
    required int transportDevice,
    required int transportInode,
    required String workspaceRoot,
    required int workspaceDevice,
    required int workspaceInode,
    required int stagingDevice,
    required int stagingInode,
    required String nonce,
    required OriginalDartStagingRequest request,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) {
    if (request.hasCapturedSupport ||
        request.diagnosticsProfile !=
            (request.domain == OriginalDartStagingDomain.jointSourceOnly
                ? ImportedJointDartDiagnosticsRequest.profile
                : ImportedLinkedDartDiagnosticsRequest.profile) ||
        stagingDevice != workspaceDevice ||
        stagingInode <= 0 ||
        stagingInode == workspaceInode ||
        (stagingDevice == transportDevice && stagingInode == transportInode)) {
      throw const FormatException('Invalid fixed staging parent labels.');
    }
    final legacy = ImportedLinkedDartWorkspaceLaunch._createOriginal(
      transportRoot: transportRoot,
      transportDevice: transportDevice,
      transportInode: transportInode,
      workspaceRoot: workspaceRoot,
      workspaceDevice: workspaceDevice,
      workspaceInode: workspaceInode,
      nonce: nonce,
      request: request,
      assets: assets,
      budgetMilliseconds: budgetMilliseconds,
    );
    final stageRoot = '$workspaceRoot/stage-parent-$nonce';
    if (utf8.encode(stageRoot).length > 1023) {
      throw const FormatException('Staging parent label exceeds its bound.');
    }
    final data = jsonDecode(legacy.contextJson) as Map<String, dynamic>;
    data['version'] =
        request.domain == OriginalDartStagingDomain.jointSourceOnly ? 5 : 4;
    data['scope'] = request.domain == OriginalDartStagingDomain.jointSourceOnly
        ? 'imported-joint-dart-source-only-staging-launch'
        : 'imported-linked-dart-source-only-staging-launch';
    data['staging_root'] = stageRoot;
    data['staging_device'] = stagingDevice;
    data['staging_inode'] = stagingInode;
    final encoded = jsonEncode(data);
    if (utf8.encode(encoded).length > 8192) {
      throw const FormatException('Staging context exceeds its bound.');
    }
    return ImportedLinkedDartWorkspaceLaunch._(
      encoded,
      nonce,
      legacy.requestDigest,
    );
  }

  factory ImportedLinkedDartWorkspaceLaunch.create({
    required String transportRoot,
    required int transportDevice,
    required int transportInode,
    required String workspaceRoot,
    required int workspaceDevice,
    required int workspaceInode,
    required String nonce,
    required ImportedLinkedDartDiagnosticsRequest request,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) => ImportedLinkedDartWorkspaceLaunch._createOriginal(
    transportRoot: transportRoot,
    transportDevice: transportDevice,
    transportInode: transportInode,
    workspaceRoot: workspaceRoot,
    workspaceDevice: workspaceDevice,
    workspaceInode: workspaceInode,
    nonce: nonce,
    request: OriginalDartStagingRequest.linked(request),
    assets: assets,
    budgetMilliseconds: budgetMilliseconds,
  );
  factory ImportedLinkedDartWorkspaceLaunch._createOriginal({
    required String transportRoot,
    required int transportDevice,
    required int transportInode,
    required String workspaceRoot,
    required int workspaceDevice,
    required int workspaceInode,
    required String nonce,
    required OriginalDartStagingRequest request,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) {
    void require(bool value) {
      if (!value) {
        throw const FormatException('Invalid fixed workspace launch context.');
      }
    }

    final legacy = ImportedLinkedDartBootstrapLaunch.create(
      root: transportRoot,
      device: transportDevice,
      inode: transportInode,
      nonce: nonce,
      request: request.requestJson,
      assets: assets,
      budgetMilliseconds: budgetMilliseconds,
    );
    final bytes = utf8.encode(workspaceRoot);
    require(
      utf8.decode(bytes) == workspaceRoot &&
          bytes.length <= 1023 &&
          !workspaceRoot.contains('\u0000') &&
          path.posix.isAbsolute(workspaceRoot) &&
          path.posix.normalize(workspaceRoot) == workspaceRoot &&
          RegExp(r'^transport-[A-Za-z0-9]{6,64}$')
              .hasMatch(path.posix.basename(transportRoot)) &&
          path.posix.dirname(transportRoot) != '/' &&
          path.posix.dirname(workspaceRoot) ==
              path.posix.dirname(transportRoot) &&
          RegExp(r'^workspace-parent-[A-Za-z0-9]{6,64}$')
              .hasMatch(path.posix.basename(workspaceRoot)) &&
          workspaceDevice >= 0 &&
          workspaceInode > 0 &&
          (workspaceDevice != transportDevice ||
              workspaceInode != transportInode),
    );

    void requireDisjoint(String a, String b) {
      final left = a.toLowerCase(), right = b.toLowerCase();
      require(
        left != right &&
            !path.posix.isWithin(left, right) &&
            !path.posix.isWithin(right, left),
      );
    }

    requireDisjoint(transportRoot, workspaceRoot);
    final compared = request.scope;
    for (final protected in [
      ...compared.protectedRoots,
      compared.originalDestination,
      compared.proposedDestination,
      compared.sdkRoot,
      path.posix.dirname(request.python),
    ]) {
      requireDisjoint(transportRoot, protected);
      requireDisjoint(workspaceRoot, protected);
    }
    final data = jsonDecode(legacy.contextJson) as Map<String, dynamic>;
    data['version'] = 2;
    data['scope'] = 'imported-linked-dart-workspace-launch';
    data['workspace_root'] = workspaceRoot;
    data['workspace_device'] = workspaceDevice;
    data['workspace_inode'] = workspaceInode;
    final encoded = jsonEncode(data);
    require(utf8.encode(encoded).length <= 8192);
    return ImportedLinkedDartWorkspaceLaunch._(
      encoded,
      nonce,
      legacy.requestDigest,
    );
  }
}

/// An immutable in-memory fixed file, never a path or execution grant.
final class ImportedLinkedDartTransportFile {
  ImportedLinkedDartTransportFile._(this.name, this.bytes, this.digest);
  final String name, digest;
  final Uint8List bytes;
}

/// Exact native-memory bytes to be consumed by the pending fixed writer.
/// Capturing this object performs no I/O and confers no creator authority.
final class ImportedLinkedDartTransportPayload {
  ImportedLinkedDartTransportPayload._(
    this.launch,
    List<ImportedLinkedDartTransportFile> files,
  ) : files = List.unmodifiable(files);
  final ImportedLinkedDartWorkspaceLaunch launch;
  final List<ImportedLinkedDartTransportFile> files;
  int get byteLength =>
      files.fold(0, (total, file) => total + file.bytes.length);
  bool get authorizesRead => false;
  bool get authorizesExecution => false;

  factory ImportedLinkedDartTransportPayload.capture({
    required ImportedLinkedDartWorkspaceLaunch launch,
    required ImportedLinkedDartDiagnosticsRequest request,
    required Map<String, String> assets,
  }) => ImportedLinkedDartTransportPayload._captureOriginal(
    launch: launch,
    request: OriginalDartStagingRequest.linked(request),
    assets: assets,
  );
  factory ImportedLinkedDartTransportPayload.captureJoint({
    required ImportedLinkedDartWorkspaceLaunch launch,
    required ImportedJointDartDiagnosticsRequest request,
    required Map<String, String> assets,
  }) => ImportedLinkedDartTransportPayload._captureOriginal(
    launch: launch,
    request: OriginalDartStagingRequest.joint(request),
    assets: assets,
  );
  factory ImportedLinkedDartTransportPayload._captureOriginal({
    required ImportedLinkedDartWorkspaceLaunch launch,
    required OriginalDartStagingRequest request,
    required Map<String, String> assets,
  }) {
    void require(bool value) {
      if (!value) throw const FormatException('Fixed transport bytes changed.');
    }

    final names = ImportedLinkedDartBootstrapLaunch.names;
    final snapshot = ImportedLinkedDartBootstrapLaunch.snapshotAssets(assets);
    final context = jsonDecode(launch.contextJson) as Map<String, dynamic>;
    if (request.domain == OriginalDartStagingDomain.jointSourceOnly) {
      require(
        context['version'] == 5 &&
            context['scope'] ==
                'imported-joint-dart-source-only-staging-launch',
      );
    }
    final manifest = context['assets'] as List<dynamic>;
    require(request.digest == launch.requestDigest);
    final result = <ImportedLinkedDartTransportFile>[];
    var assetBytes = 0;
    for (var index = 0; index < names.length; index++) {
      final name = names[index], value = snapshot[name]!;
      final bytes = Uint8List.fromList(utf8.encode(value)).asUnmodifiableView();
      require(
        utf8.decode(bytes) == value &&
            bytes.isNotEmpty &&
            bytes.length <= 1024 * 1024,
      );
      final digest = sha256.convert(bytes).toString();
      final row = manifest[index] as Map<String, dynamic>;
      require(
        row['name'] == name &&
            row['byte_length'] == bytes.length &&
            row['sha256'] == digest,
      );
      assetBytes += bytes.length;
      require(assetBytes <= 4 * 1024 * 1024);
      result.add(ImportedLinkedDartTransportFile._(name, bytes, digest));
    }
    final requestBytes = Uint8List.fromList(utf8.encode(request.requestJson))
        .asUnmodifiableView();
    require(
      requestBytes.length <= 65536 &&
          requestBytes.length == context['request_byte_length'] &&
          sha256.convert(requestBytes).toString() == launch.requestDigest,
    );
    result.add(
      ImportedLinkedDartTransportFile._(
        'request.json',
        requestBytes,
        launch.requestDigest,
      ),
    );
    return ImportedLinkedDartTransportPayload._(launch, result);
  }
}
