// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha

import 'package:flutter/material.dart';

import '../controllers/imported_linked_commit_edit_comparison_controller.dart';
import '../controllers/imported_linked_commit_edit_controller.dart';
import '../controllers/imported_linked_dart_diagnostics_controller.dart';
import '../services/imported_linked_commit_edit_comparison_host_factory.dart';
import '../services/imported_linked_commit_edit_comparison_store.dart';
import '../services/imported_linked_dart_diagnostics_host_factory.dart';
import '../services/imported_linked_dart_diagnostics_store.dart';
import 'imported_linked_commit_edit_comparison_screen.dart';
import 'imported_linked_commit_edit_screen.dart';
import 'imported_linked_dart_diagnostics_screen.dart';

/// Both the original copy and workspace history lead to this review.
/// Create each controller once per gesture, outside route rebuilds.
void openLinkedCommitEdit(
  BuildContext context,
  ImportedLinkedCommitEditController controller,
) {
  final navigator = Navigator.of(context);
  final records = controller.store.records;
  final edit = ImportedLinkedCommitEditScreen(
    controller: controller,
    onCompare: (history, attemptId) {
      final comparison = ImportedLinkedCommitEditComparisonController(
        root: controller.root,
        selectedAttemptId: attemptId,
        expectedEditHistoryDigest: history.digest,
        store: ImportedLinkedCommitEditComparisonStore(records),
        host: createImportedLinkedCommitEditComparisonHost(),
      );
      final review = ImportedLinkedCommitEditComparisonScreen(
        controller: comparison,
        onReviewSdk: (request, observation) {
          final diagnostics = ImportedLinkedDartDiagnosticsController(
            compared: request,
            observation: observation,
            store: ImportedLinkedDartDiagnosticsStore(records),
            host: createImportedLinkedDartDiagnosticsHost(),
          );
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  ImportedLinkedDartDiagnosticsScreen(controller: diagnostics),
            ),
          );
        },
      );
      navigator.push(MaterialPageRoute<void>(builder: (_) => review));
    },
  );
  navigator.push(MaterialPageRoute<void>(builder: (_) => edit));
}
