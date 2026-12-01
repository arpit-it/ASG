// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/session_proposal_request.dart';
import 'package:asg/views/source_request_history.dart';

import 'session_proposal_request_test.dart' show requestMetadata;

void main() {
  testWidgets(
    'no-change history identifies completed response without replay',
    (tester) async {
      final original = requestMetadata();
      final value = original.finish(
        SessionProposalRequestStatus.returnedNoChanges,
        at: original.startedAt,
        responseModel: 'Qwen3.8-27B-4bit',
      );
      var reloads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SourceRequestHistory(
                sessionId: 'session',
                requests: [value],
                error: null,
                onReload: () => reloads++,
              ),
            ),
          ),
        ),
      );
      expect(
        find.textContaining('Response completed without source changes.'),
        findsOneWidget,
      );
      expect(find.textContaining('Request failed locally.'), findsNothing);
      await tester.tap(find.text('Initial request 1 · Ttest'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Server-reported model: Qwen3.8-27B-4bit'),
        findsOneWidget,
      );
      expect(reloads, 0);
      expect(
        find.textContaining('Returned replacement fingerprint:'),
        findsNothing,
      );
    },
  );
}
