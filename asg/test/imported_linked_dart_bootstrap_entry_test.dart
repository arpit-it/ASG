// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/services/imported_linked_dart_bootstrap_entry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('complete original marker entry fits the native argument limit', () {
    // Measure the actual assembled entry, including capture and terminal drain.
    // Fragment lengths cannot establish whether the native launch will accept it.
    expect(
      utf8.encode(importedJointDartSourceFreeMarkerProbe).length,
      lessThanOrEqualTo(32768),
    );
  });
}
