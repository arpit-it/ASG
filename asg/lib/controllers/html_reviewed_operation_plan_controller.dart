// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../models/html/html_reviewed_operation_plan.dart';
import '../models/html/saved_reviewed_html.dart';
import '../models/requirements_board.dart';
import '../services/requirements_store.dart';
import 'base_controller.dart';

/// Metadata-only review. Owns no approval, source reader, model or runner.
class HtmlReviewedOperationPlanController extends BaseController {
  HtmlReviewedOperationPlanController({
    required this.saved,
    required this.projectName,
    required this.requirements,
    required this.authorizeSource,
  });
  final SavedReviewedHtml saved;
  final String projectName;
  final RequirementsStore requirements;
  final void Function() authorizeSource;
  int _generation = 0;
  HtmlReviewedOperationPlan? _plan;
  String? _identity, _error;
  String? get error => _error;
  int? _boardRevision;
  int? get boardRevision => _boardRevision;
  void _current(int generation) {
    if (isDisposed || generation != _generation) {
      throw StateError('Review revoked.');
    }
  }

  ({RequirementsBoard board, String identity}) _context(int generation) {
    _current(generation);
    authorizeSource();
    _current(generation);
    final board = requirements.load(saved.projectId);
    _current(generation);
    board.validate();
    board.planDocument(projectName);
    final boardJson = jsonEncode(board.toJson());
    if (boardJson.length > 65536) {
      throw StateError('Complete board exceeds the review bound.');
    }
    final identity = jsonEncode({'source': saved.encode(), 'board': boardJson});
    authorizeSource();
    _current(generation);
    final checked = requirements.load(saved.projectId);
    _current(generation);
    checked.validate();
    checked.planDocument(projectName);
    if (jsonEncode(checked.toJson()) != boardJson) {
      throw StateError('Requirements changed during source authorization.');
    }
    return (board: board, identity: identity);
  }

  HtmlReviewedOperationPlan? get plan {
    final value = _plan;
    if (value == null || isDisposed) return null;
    final generation = _generation;
    try {
      if (_context(generation).identity != _identity) {
        throw StateError('Context changed.');
      }
      return value;
    } catch (_) {
      if (!isDisposed && generation == _generation) {
        _plan = null;
        _error = 'Saved source, registration or requirements changed. Review the current context again. No operation was approved or run.';
      }
      return null;
    }
  }

  void invalidate() {
    if (isDisposed) return;
    _generation++;
    _plan = null;
    _identity = null;
    _error = null;
    _boardRevision = null;
    update();
  }

  void review(String content) {
    if (isDisposed) return;
    final generation = ++_generation;
    _plan = null;
    _identity = null;
    _error = null;
    _boardRevision = null;
    try {
      final before = _context(generation);
      final parsed = HtmlReviewedOperationPlan.parse(
        content,
        board: before.board,
      );
      final after = _context(generation);
      if (before.identity != after.identity) {
        throw StateError('Context changed during review.');
      }
      _current(generation);
      _identity = after.identity;
      _boardRevision = after.board.revision;
      _plan = parsed;
    } catch (_) {
      if (!isDisposed && generation == _generation) _error = 'Review refused. Use only the two reviewed-source operations, exact dependencies and valid complete board mapping. Check the current registration and complete readable requirements. Nothing was read from source files, saved, approved or run.';
    }
    if (!isDisposed && generation == _generation) update();
  }

  void recheck() {
    if (isDisposed) return;
    plan;
    update();
  }

  @override
  void dispose() {
    _generation++;
    _plan = null;
    _identity = null;
    super.dispose();
  }
}
