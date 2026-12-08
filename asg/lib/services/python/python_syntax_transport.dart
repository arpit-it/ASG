// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../../models/python/python_syntax_review.dart';

/// One newly owned transport per controller, including after disposal.
///
/// A review future settles only when its request work settles. If cancellation
/// starts, both review and cancellation futures must settle before reuse.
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
