// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:path_provider/path_provider.dart';

import '../models/local_model_config.dart';
import '../models/runtime_setup.dart';
import '../models/structured_proposal_json.dart';
import 'runtime_recovery.dart';

RuntimeRecovery? createRuntimeRecovery() => Platform.isMacOS
    ? NativeRuntimeRecovery(getApplicationSupportDirectory)
    : null;

class NativeRuntimeRecovery implements RuntimeRecovery {
  NativeRuntimeRecovery(this.support);
  final Future<Directory> Function() support;

  @override
  Future<bool> portAvailable() async {
    try {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 8765);
      await probe.close();
      return true;
    } on SocketException {
      return false;
    }
  }

  Future<File> _file() async =>
      File('${(await support()).path}/managed-launch-v1.json');

  static String _modelId(Object? value) {
    if (value is! String || !LocalModelConfig.isValidInventoryId(value)) {
      throw const FormatException('Invalid managed runtime model ID.');
    }
    return value;
  }

  Future<String> _fingerprint(RuntimeSetup setup) async {
    final python = File(setup.python);
    if (!python.isAbsolute ||
        !Directory(setup.modelPath).isAbsolute ||
        await Directory(setup.modelPath).resolveSymbolicLinks() !=
            setup.modelPath ||
        !await python.exists() ||
        await python.length() > 128 * 1024 * 1024) {
      throw const FormatException(
        'Choose an absolute Python executable and checkpoint.',
      );
    }
    final digest = await sha256.bind(python.openRead()).first;
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              setup.python,
              await python.resolveSymbolicLinks(),
              digest.toString(),
              setup.modelPath,
              setup.backend.argument,
            ]),
          ),
        )
        .toString();
  }

  @override
  Future<void> remember(
    RuntimeSetup setup,
    String model,
    LoadedRuntimeDevice device,
  ) async {
    final modelId = _modelId(model);
    final backend = switch (device) {
      LoadedRuntimeDevice.mlxMetal => RuntimeBackend.mlx,
      LoadedRuntimeDevice.torchMps => RuntimeBackend.torch,
      _ => throw const FormatException('Unsupported managed device.'),
    };
    final launch = RuntimeSetup(
      python: setup.python,
      modelPath: setup.modelPath,
      backend: backend,
    );
    if (!Directory(launch.modelPath).isAbsolute) {
      throw const FormatException('Choose an absolute checkpoint.');
    }
    // A manual start can use PATH. Keep its verified identity for reconnect,
    // but never launch the previous same-name checkpoint or a PATH lookup.
    String? fingerprint;
    try {
      fingerprint = await _fingerprint(launch);
    } on FileSystemException {
      // The verified process can outlive its interpreter on disk.
    } on FormatException {
      // Only an unambiguous interpreter may be started automatically.
    }
    final bytes = jsonEncode({
      'model': modelId,
      'launch': launch.toJson(),
      'fingerprint': fingerprint,
    });
    final file = await _file();
    final staging = await file.parent.createTemp('launch-');
    final tmp = File('${staging.path}/config');
    try {
      await tmp.writeAsString(bytes, flush: true);
      if ((await Process.run('/bin/chmod', ['600', tmp.path])).exitCode != 0) {
        throw const FileSystemException('Could not protect the launch record.');
      }
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
      await staging.delete();
    }
    if (fingerprint == null) {
      throw const FormatException('Automatic startup unavailable.');
    }
  }

  @override
  Future<RuntimeSetup?> trusted(String model) async =>
      (await _read(model, verify: true))?.setup;

  @override
  Future<RuntimeLaunchIdentity?> identity(String model) =>
      _read(model, verify: false);

  Future<List<int>?> _recordBytes(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file ||
        (await file.stat()).mode & 0x3f != 0 ||
        await file.length() > 65536) {
      throw const FormatException('Invalid launch record.');
    }
    return file.readAsBytes();
  }

  Future<RuntimeLaunchIdentity?> _read(
    String model, {
    required bool verify,
  }) async {
    final file = await _file();
    final bytes = await _recordBytes(file);
    if (bytes == null) return null;
    final record = decodeUniqueJsonBytes(bytes, allowLeadingBom: true);
    if (record is! Map<String, dynamic>) {
      throw const FormatException('Invalid launch record.');
    }
    // Only a valid, different model can make this checkpoint inapplicable.
    // Returning null for a damaged ID would drop the saved path constraint.
    if (_modelId(record['model']) != model) return null;
    final launch = RuntimeSetup.fromJson(
      record['launch'] as Map<String, dynamic>,
    );
    final fingerprint = record['fingerprint'];
    if (fingerprint != null &&
        (fingerprint is! String ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(fingerprint))) {
      throw const FormatException('Invalid launch fingerprint.');
    }
    if (verify && fingerprint == null) return null;
    if (launch.backend == RuntimeBackend.auto ||
        !Directory(launch.modelPath).isAbsolute ||
        (verify && fingerprint != await _fingerprint(launch))) {
      throw const FormatException('Managed runtime changed.');
    }
    // Another instance may replace the launch during the executable read.
    // Identical paths need not mean the same saved authorization.
    if (verify && !listEquals(bytes, await _recordBytes(file))) {
      throw const FormatException('Managed runtime changed.');
    }
    return (setup: launch, hasFingerprint: fingerprint != null);
  }
}
