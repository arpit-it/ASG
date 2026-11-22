// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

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
    require(assets.length == names.length && names.every(assets.containsKey));
    final requestBytes = bytes(request);
    require(requestBytes.length <= 65536);
    final files = <Map<String, Object>>[];
    var total = 0;
    for (final name in names) {
      final body = bytes(assets[name]!);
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
