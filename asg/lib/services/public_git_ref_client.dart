// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/public_git_ref.dart';

/// Only fixed guidance may cross the transport boundary. GitHub response
/// bodies, headers and exception text must never become user-facing errors.
final class PublicBranchReadFailure extends StateError {
  PublicBranchReadFailure.notFound()
    : super(
        'GitHub could not find the requested public branch. Check the owner, repository and exact branch name.',
      );
  PublicBranchReadFailure.denied()
    : super(
        'GitHub declined the request. Check public access to the repository or try again later.',
      );
  PublicBranchReadFailure.rateLimited()
    : super(
        'GitHub reported a rate limit. Wait before reviewing the branch again.',
      );
  PublicBranchReadFailure.service()
    : super('GitHub returned a service error. Review the branch again later.');
}

abstract interface class PublicGitRefClient {
  bool get supported;
  Future<PublicGitRefObservation> inspect(PublicGitRefRequest request);
  Future<void> cancel();
  Future<void> dispose();
}
