// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'structured_proposal_json.dart';

/// A literal public identifier, never a URL, credential or Git command.
final class PublicGitRefRequest {
  PublicGitRefRequest._(this.owner, this.repository, this.branch);
  factory PublicGitRefRequest({
    required String owner,
    required String repository,
    required String branch,
  }) {
    final o = owner.toLowerCase(), r = repository.toLowerCase();
    if ([
          owner,
          repository,
          branch,
        ].any((v) => v.codeUnits.any((c) => c <= 32 || c >= 127)) ||
        !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?$').hasMatch(o) ||
        !RegExp(r'^[a-z0-9_.-]{1,100}$').hasMatch(r) ||
        r == '.' ||
        r == '..' ||
        r.endsWith('.git') ||
        branch.isEmpty ||
        branch.length > 128 ||
        !RegExp(r'^[A-Za-z0-9._/-]+$').hasMatch(branch) ||
        branch.contains('..') ||
        branch.contains('//') ||
        branch
            .split('/')
            .any(
              (v) =>
                  v.isEmpty ||
                  v.startsWith('.') ||
                  v.endsWith('.') ||
                  v.endsWith('.lock'),
            )) {
      throw const FormatException(
        'Use supported literal public owner, repository and branch names.',
      );
    }
    return PublicGitRefRequest._(o, r, branch);
  }
  final String owner, repository, branch;
  // Historical selections remain readable even when their names cannot
  // be used for a new literal branch lookup.
  bool get supportsBranchLookup => branch != 'HEAD' && !branch.startsWith('-');

  Uri get endpoint => Uri(
    scheme: 'https',
    host: 'api.github.com',
    pathSegments: ['repos', owner, repository, 'branches', branch],
  );
  Map<String, Object?> get data => {
    'owner': owner,
    'repository': repository,
    'branch': branch,
  };
  String get digest => sha256.convert(utf8.encode(jsonEncode(data))).toString();
}

/// A dated server assertion about a public branch, not local source verification.
final class PublicGitRefObservation {
  PublicGitRefObservation._(this.request, this.commit, this.observedAt);
  final PublicGitRefRequest request;
  final String commit;
  final DateTime observedAt;
  static bool _sha(Object? value) =>
      value is String &&
      value.length == 40 &&
      RegExp(r'^[a-f0-9]{40}$').hasMatch(value) &&
      value != '0' * 40;
  static PublicGitRefObservation parse(
    String raw, {
    required PublicGitRefRequest request,
    required DateTime observedAt,
  }) {
    try {
      if (utf8.encode(raw).length > 65536) throw const FormatException();
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      if (d is! Map<String, dynamic> ||
          d['name'] != request.branch ||
          d['commit'] is! Map<String, dynamic> ||
          !_sha(d['commit']['sha'])) {
        throw const FormatException();
      }
      return PublicGitRefObservation._(
        request,
        d['commit']['sha'] as String,
        observedAt.toUtc(),
      );
    } catch (_) {
      throw const FormatException(
        'Public branch metadata is invalid or does not match the reviewed branch.',
      );
    }
  }

  Map<String, Object?> get data => {
    'request': request.data,
    'request_sha256': request.digest,
    'commit': commit,
    'observed_at': observedAt.toUtc().toIso8601String(),
  };
  static PublicGitRefObservation _decode(Object? value) {
    if (value is! Map<String, dynamic> ||
        value.length != 4 ||
        !value.keys.toSet().containsAll({
          'request',
          'request_sha256',
          'commit',
          'observed_at',
        })) {
      throw const FormatException();
    }
    final q = value['request'];
    if (q is! Map<String, dynamic> ||
        q.length != 3 ||
        !q.keys.toSet().containsAll({'owner', 'repository', 'branch'}) ||
        q.values.any((v) => v is! String)) {
      throw const FormatException();
    }
    final r = PublicGitRefRequest(
      owner: q['owner'] as String,
      repository: q['repository'] as String,
      branch: q['branch'] as String,
    );
    if (q['owner'] != r.owner ||
        q['repository'] != r.repository ||
        value['request_sha256'] != r.digest ||
        !_sha(value['commit']) ||
        value['observed_at'] is! String) {
      throw const FormatException();
    }
    final time = DateTime.parse(value['observed_at'] as String);
    if (!time.isUtc || time.toIso8601String() != value['observed_at']) {
      throw const FormatException();
    }
    return PublicGitRefObservation._(r, value['commit'] as String, time);
  }
}

final class PublicGitRefSelection {
  PublicGitRefSelection({
    required this.workspaceId,
    required this.observation,
    required DateTime selectedAt,
  }) : selectedAt = selectedAt.toUtc() {
    if (workspaceId.length != 73 ||
        !RegExp(r'^imported-[a-f0-9]{64}$').hasMatch(workspaceId)) {
      throw const FormatException('Invalid public ref workspace.');
    }
  }
  final String workspaceId;
  final PublicGitRefObservation observation;
  final DateTime selectedAt;
  String encode() => jsonEncode({
    'version': 1,
    'scope': 'historical-public-github-branch',
    'workspace_id': workspaceId,
    'observation': observation.data,
    'selected_at': selectedAt.toUtc().toIso8601String(),
    'connection_verified': false,
    'execution_authorized': false,
  });
  static PublicGitRefSelection decode(String raw) {
    try {
      if (utf8.encode(raw).length > 4096) throw const FormatException();
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      if (d is! Map<String, dynamic> ||
          d.length != 7 ||
          !d.keys.toSet().containsAll({
            'version',
            'scope',
            'workspace_id',
            'observation',
            'selected_at',
            'connection_verified',
            'execution_authorized',
          }) ||
          d['version'] is! int ||
          d['version'] != 1 ||
          d['scope'] != 'historical-public-github-branch' ||
          d['workspace_id'] is! String ||
          d['selected_at'] is! String ||
          d['connection_verified'] != false ||
          d['execution_authorized'] != false) {
        throw const FormatException();
      }
      final time = DateTime.parse(d['selected_at'] as String);
      if (!time.isUtc || time.toIso8601String() != d['selected_at']) {
        throw const FormatException();
      }
      return PublicGitRefSelection(
        workspaceId: d['workspace_id'] as String,
        observation: PublicGitRefObservation._decode(d['observation']),
        selectedAt: time,
      );
    } catch (_) {
      throw const FormatException('Saved public branch selection is invalid.');
    }
  }
}
