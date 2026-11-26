// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/html/html_reviewed_operation_plan.dart';
import '../../models/html/html_reviewed_plan_consent.dart';
import '../../models/html/saved_reviewed_html.dart';
import '../../models/project.dart';
import '../../models/requirements_board.dart';
import '../record_storage.dart';
import '../requirements_store.dart';
import 'html_project_store.dart';
import 'html_reviewed_project_store.dart';
import 'html_starter_store.dart';

/// Separate reviewed-only decisions. Loading a record alone never authorizes IO.
class HtmlReviewedPlanConsentStore {
  HtmlReviewedPlanConsentStore(
    this.records, {
    required this.project,
    required this.saved,
    DateTime Function()? now,
  }) : _now = now ?? (() => DateTime.now().toUtc());
  final RecordStorage records;
  final StudioProject project;
  final SavedReviewedHtml saved;
  final DateTime Function() _now;
  String get key => '${HtmlReviewedPlanConsent.prefix}${saved.projectId}';
  static final _writers = Expando<Set<String>>();
  bool get isSaving => _writers[records]?.contains(key) ?? false;

  HtmlReviewedPlanConsent? read() {
    final raw = records.getString(key);
    if (raw == null) return null;
    final value = HtmlReviewedPlanConsent.decode(raw);
    if (value.projectId != saved.projectId) {
      throw StateError('Reviewed-plan decision key mismatch.');
    }
    return value;
  }

  ({String binding, RequirementsBoard board, Map<String, String?> expected})
  _capture() {
    final expected = {
      for (final k in [
        HtmlProjectStore.projectsKey,
        HtmlStarterStore.key,
        HtmlReviewedProjectStore.key(saved.projectId),
        RequirementsStore.key(saved.projectId),
      ])
        k: records.getString(k),
    };
    if (project.id != saved.projectId ||
        project.type != 'HTML' ||
        HtmlReviewedProjectStore(records).resolve(project)?.encode() !=
            saved.encode()) {
      throw StateError('Reviewed-plan source registration changed.');
    }
    final board = RequirementsStore(records).load(project.id);
    board.validate();
    board.planDocument(project.name);
    final fullBoard = jsonEncode(board.toJson());
    if (utf8.encode(fullBoard).length > 65536 ||
        expected.entries.any((e) => records.getString(e.key) != e.value)) {
      throw StateError(
        'Complete reviewed-plan context changed or is too large.',
      );
    }
    final binding = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              'adapter': HtmlReviewedOperationPlan.adapter,
              'project': project.toJson(),
              'source': saved.encode(),
              'board': board.toJson(),
            }),
          ),
        )
        .toString();
    return (binding: binding, board: board, expected: expected);
  }

  void _validateGraph(String content, RequirementsBoard board) {
    final plan = HtmlReviewedOperationPlan.parse(content, board: board);
    if (board.tasks.isNotEmpty &&
        plan.tasks.any((t) => t.boardTaskId == null)) {
      throw StateError(
        'Map every operation to a current board task before consent.',
      );
    }
  }

  /// Complete metadata identity used by the displayed review, without consent.
  String reviewIdentity() {
    final context = _capture();
    return jsonEncode({
      'source': saved.encode(),
      'board': jsonEncode(context.board.toJson()),
    });
  }

  String contextFor(String content) {
    final context = _capture();
    _validateGraph(content, context.board);
    return context.binding;
  }

  /// Null means stale or absent; malformed records are surfaced, never replaced.
  HtmlReviewedPlanConsent? loadCurrent({String? content}) {
    final before = _capture();
    final value = read();
    if (value == null) return null;
    if (value.context != before.binding ||
        (content != null && content != value.content)) {
      return null;
    }
    _validateGraph(value.content, before.board);
    if (_capture().binding != before.binding) {
      throw StateError('Reviewed-plan context changed while loading.');
    }
    return value;
  }

  /// Re-read durable consent and context at each operation boundary.
  HtmlReviewedPlanConsent requireApproved(String pinned) {
    if (isSaving) throw StateError('Reviewed-plan decision write is pending.');
    final value = loadCurrent();
    if (value == null || !value.approved || value.encode() != pinned) {
      throw StateError('Current reviewed-plan consent required.');
    }
    return value;
  }

  Future<HtmlReviewedPlanConsent> save(
    String content, {
    required bool approved,
    required void Function() authorize,
  }) async {
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw UnsupportedError(
        'Reviewed-plan consent requires transactional storage.',
      );
    }
    final writers = _writers[records] ??= <String>{};
    if (!writers.add(key)) {
      throw StateError('Wait for the pending reviewed-plan decision write.');
    }
    try {
      final prior = storage.getString(key);
      read(); // Refuse silent replacement of malformed existing decisions.
      final context = _capture();
      _validateGraph(content, context.board);
      final decision = HtmlReviewedPlanConsent(
        projectId: saved.projectId,
        context: context.binding,
        content: content,
        approved: approved,
        at: _now(),
      );
      void current() {
        authorize();
        if (contextFor(content) != context.binding) {
          throw StateError('Reviewed-plan context changed before commit.');
        }
        // Bounded context validation must not outlive the owner's deadline.
        authorize();
      }

      current();
      await storage.commitRecords(
        expected: {...context.expected, key: prior},
        updates: {key: decision.encode()},
        authorize: current,
      );
      current();
      if (storage.getString(key) != decision.encode()) {
        throw StateError('Reviewed-plan decision changed after commit.');
      }
      return decision;
    } finally {
      writers.remove(key);
    }
  }
}
