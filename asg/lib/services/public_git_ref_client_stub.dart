// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/public_git_ref.dart';
import 'public_git_ref_client.dart';

PublicGitRefClient createPublicGitRefClient() =>
    UnsupportedPublicGitRefClient();

class UnsupportedPublicGitRefClient implements PublicGitRefClient {
  @override
  bool get supported => false;
  @override
  Future<PublicGitRefObservation> inspect(PublicGitRefRequest request) =>
      Future.error(
        StateError('Public branch review is unavailable on this platform.'),
      );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}
