// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/public_git_ref.dart';

abstract interface class PublicGitRefClient {
  bool get supported;
  Future<PublicGitRefObservation> inspect(PublicGitRefRequest request);
  Future<void> cancel();
  Future<void> dispose();
}
