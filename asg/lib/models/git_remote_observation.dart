// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'structured_proposal_json.dart';

final class GitRemoteReadRequest {
  const GitRemoteReadRequest({required this.root, required this.python});
  final String root, python;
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
    List<DeclaredGitRemote> remotes,
  ) : remotes = List.unmodifiable(remotes);
  final String status;
  final String? reason;
  final List<DeclaredGitRemote> remotes;
  static GitRemoteObservation parse(String raw) {
    try {
      if (utf8.encode(raw).length > 16384) throw const FormatException();
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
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
      );
    } catch (_) {
      throw const FormatException(
        'Declared remote metadata is unavailable or invalid.',
      );
    }
  }
}
