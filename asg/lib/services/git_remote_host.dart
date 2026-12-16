// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/git_remote_observation.dart';

abstract interface class GitRemoteHost {
  bool get supported;
  Future<GitRemoteObservation> inspect(GitRemoteReadRequest request);
  Future<void> cancel();
  Future<void> dispose();
}
