// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'public_git_ref_client.dart';
import 'public_git_ref_client_stub.dart'
    if (dart.library.io) 'public_git_ref_client_native.dart'
    as platform;

PublicGitRefClient createPublicGitRefClient() =>
    platform.createPublicGitRefClient();
