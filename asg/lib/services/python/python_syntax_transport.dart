// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../../models/python/python_syntax_review.dart';

/// A review attempt returned without confirming release of all owned work.
/// Pending request, channel, exit and resource barriers remain the transport's
/// responsibility. The controller holds admission until explicit cancel/cleanup
/// retry joins those barriers and confirms successful owned release.
/// Carries no private paths, worker handles or permission to execute source.
class PythonSyntaxCleanupFailure implements Exception {
  const PythonSyntaxCleanupFailure();

  @override
  String toString() => 'Python syntax cleanup remains required.';
}

/// One newly owned transport per controller, including after disposal.
///
/// A successful review settles only after its request work and cleanup settle.
/// PythonSyntaxCleanupFailure transfers uncertain ownership to explicit recovery;
/// cancel must then join all retained work and confirm cleanup before returning.
/// If cancellation starts, both review and cancellation must settle before reuse.
/// Successful cancellation means owned cleanup settled, not that source ran.
/// No native implementation or execution/path/command API is admitted here.
abstract class PythonSyntaxTransport {
  static final Expando<bool> _claimed = Expando('Python syntax ownership');

  static void claim(PythonSyntaxTransport transport) {
    if (_claimed[transport] == true) {
      throw StateError('Python syntax transport already has an owner.');
    }
    _claimed[transport] = true;
  }

  bool get supported;
  Future<String> review(PythonSyntaxRequest request);
  Future<void> cancel();

  /// Final owned cleanup. A failure must remain recoverable by its owner.
  Future<void> dispose();
}

class UnsupportedPythonSyntaxTransport extends PythonSyntaxTransport {
  @override
  bool get supported => false;
  @override
  Future<String> review(PythonSyntaxRequest request) =>
      Future.error(UnsupportedError('Python syntax transport is unavailable.'));
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}
