// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_linked_index_intent.dart';
import 'structured_proposal_json.dart';

final class GitRemoteReadRequest {
  const GitRemoteReadRequest({required this.root, required this.python})
    : metadataRoot = null,
      commonRoot = null;
  const GitRemoteReadRequest._(
    this.root,
    this.python,
    this.metadataRoot,
    this.commonRoot,
  );
  final String root, python;
  final String? metadataRoot, commonRoot;
  bool get linked => metadataRoot != null;
  factory GitRemoteReadRequest.linked({
    required String root,
    required String python,
    required String metadataRoot,
    required String commonRoot,
  }) {
    ImportedLinkedIndexIntent(
      root: root,
      metadataRoot: metadataRoot,
      python: python,
    );
    ImportedLinkedIndexIntent(
      root: root,
      metadataRoot: commonRoot,
      python: python,
    );
    final prefix = '$commonRoot/worktrees/';
    if (!metadataRoot.startsWith(prefix) ||
        metadataRoot.substring(prefix.length).isEmpty ||
        metadataRoot.substring(prefix.length).contains('/')) {
      throw const FormatException('Invalid explicit linked remote inputs.');
    }
    return GitRemoteReadRequest._(root, python, metadataRoot, commonRoot);
  }
  String get digest => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            'version': 1,
            'scope': 'declared-linked-git-remotes-request',
            'root': root,
            'metadata_root': metadataRoot,
            'common_root': commonRoot,
            'python': python,
          }),
        ),
      )
      .toString();
}

final class DeclaredGitRemote {
  const DeclaredGitRemote._(
    this.name,
    this.kind,
    this.host,
    this.path,
    this.redacted,
  );
  final String name, kind;
  final String? host, path;
  final bool redacted;
  String get displayIdentity => host == null
      ? 'Unavailable URL identity'
      : redacted
      ? '$kind://$host · private URL omitted'
      : '$kind://$host$path';
}

/// Repository-local declarations only, never effective Git configuration or auth.
final class GitRemoteObservation {
  GitRemoteObservation._(
    this.status,
    this.reason,
    List<DeclaredGitRemote> remotes, {
    this.requestDigest,
    Map<String, String>? layoutDigests,
  }) : remotes = List.unmodifiable(remotes),
       layoutDigests = Map.unmodifiable(layoutDigests ?? {});
  final String? requestDigest;
  final Map<String, String> layoutDigests;
  final String status;
  final String? reason;
  final List<DeclaredGitRemote> remotes;
  static GitRemoteObservation parse(
    String raw, {
    GitRemoteReadRequest? request,
  }) {
    try {
      if (utf8.encode(raw).length > 16384) throw const FormatException();
      rejectDuplicateJsonMembers(raw);
      var d = jsonDecode(raw);
      String? requestDigest;
      Map<String, String>? layoutDigests;
      if (request?.linked == true) {
        if (d is! Map<String, dynamic> ||
            d.length != 5 ||
            !d.keys.toSet().containsAll({
              'version',
              'scope',
              'request_sha256',
              'layout_sha256',
              'observation',
            }) ||
            d['version'] is! int ||
            d['version'] != 1 ||
            d['scope'] != 'declared-linked-git-remotes' ||
            d['request_sha256'] != request!.digest) {
          throw const FormatException();
        }
        requestDigest = request.digest;
        final proof = d['layout_sha256'];
        if (proof != null) {
          if (proof is! Map<String, dynamic> ||
              proof.length != 3 ||
              !proof.keys.toSet().containsAll({
                'gitfile',
                'backlink',
                'commondir',
              }) ||
              proof.values.any(
                (v) =>
                    v is! String ||
                    v.length != 64 ||
                    !RegExp(r'^[a-f0-9]{64}$').hasMatch(v),
              )) {
            throw const FormatException();
          }
          layoutDigests = proof.cast<String, String>();
        }
        d = d['observation'];
        if (d is Map &&
            ['observed', 'unresolved', 'not_present'].contains(d['status']) &&
            layoutDigests == null) {
          throw const FormatException();
        }
      }

      const keys = {
        'version',
        'scope',
        'status',
        'reason',
        'remotes',
        'effective_configuration',
        'network_contacted',
        'credentials_retained',
      };
      if (d is! Map<String, dynamic> ||
          d.keys.toSet().difference(keys).isNotEmpty ||
          d.length != keys.length ||
          d['version'] is! int ||
          d['version'] != 1 ||
          d['scope'] != 'declared-git-remotes' ||
          d['effective_configuration'] != false ||
          d['network_contacted'] != false ||
          d['credentials_retained'] != false) {
        throw const FormatException();
      }
      const reasons = {
        'not_present': 'no_direct_config',
        'unresolved': 'unsupported_config',
        'changed': 'config_changed',
        'unavailable': 'read_unavailable',
        'unsupported': 'direct_git_directory_required',
      };
      if (d['status'] != 'observed' && !reasons.containsKey(d['status'])) {
        throw const FormatException();
      }
      if (d['reason'] !=
          (d['status'] == 'observed' ? null : reasons[d['status']])) {
        throw const FormatException();
      }
      final values = d['remotes'];
      if (values is! List ||
          values.length > 16 ||
          (d['status'] != 'observed' && values.isNotEmpty)) {
        throw const FormatException();
      }
      final result = <DeclaredGitRemote>[];
      final names = <String>{};
      for (final v in values) {
        if (v is! Map<String, dynamic> ||
            v.length != 5 ||
            !v.keys.toSet().containsAll({
              'name',
              'kind',
              'host',
              'path',
              'redacted',
            }) ||
            v['name'] is! String ||
            !RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(v['name'] as String) ||
            !names.add(v['name'] as String) ||
            !['https', 'ssh', 'unresolved'].contains(v['kind']) ||
            v['redacted'] is! bool) {
          throw const FormatException();
        }
        final host = v['host'], path = v['path'];
        if (host != null &&
            (host is! String ||
                host.length > 253 ||
                !host
                    .split('.')
                    .every(
                      (label) =>
                          RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$')
                              .hasMatch(label),
                    ))) {
          throw const FormatException();
        }
        if (v['kind'] == 'unresolved' &&
            (host != null || path != null || v['redacted'] != true)) {
          throw const FormatException();
        }
        if (v['kind'] != 'unresolved' && host == null) {
          throw const FormatException();
        }
        if (v['redacted'] == true) {
          if (path != null) throw const FormatException();
        } else if (path is! String ||
            path.length > 512 ||
            !RegExp(r'^/[A-Za-z0-9._/-]+$').hasMatch(path) ||
            path.split('/').any((p) => p == '.' || p == '..')) {
          throw const FormatException();
        }
        result.add(
          DeclaredGitRemote._(
            v['name'] as String,
            v['kind'] as String,
            host as String?,
            path as String?,
            v['redacted'] as bool,
          ),
        );
      }
      return GitRemoteObservation._(
        d['status'] as String,
        d['reason'] as String?,
        result,
        requestDigest: requestDigest,
        layoutDigests: layoutDigests,
      );
    } catch (_) {
      throw const FormatException(
        'Declared remote metadata is unavailable or invalid.',
      );
    }
  }
}
