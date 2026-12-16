// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/git_remote_observation.dart';
import 'git_remote_host.dart';

GitRemoteHost createGitRemoteHost() => UnsupportedGitRemoteHost();

class UnsupportedGitRemoteHost implements GitRemoteHost {
  @override
  bool get supported => false;
  @override
  Future<GitRemoteObservation> inspect(GitRemoteReadRequest request) =>
      Future.error(
        UnsupportedError('Declared remote inspection is unavailable.'),
      );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}
