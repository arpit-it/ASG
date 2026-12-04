// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

/// A setter was invoked but the exact intended generation record is unconfirmed.
/// The attempted observation must not authorize work or overwrite saved history.
final class GenerationSaveUnconfirmed extends StateError {
  GenerationSaveUnconfirmed() : super(guidance);
  static const guidance =
      'Build progress save could not be confirmed. The latest observed results are shown but may not be saved. Reopen Build and inspect saved history before another action.';
}
