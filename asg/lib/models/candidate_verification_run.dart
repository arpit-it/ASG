// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'source_generation.dart';

/// Manual candidate checks, not automatic model repair attempts or authority.
class CandidateVerificationRun {
  const CandidateVerificationRun({
    required this.number,
    required this.startedAt,
    required this.snapshot,
    required this.finished,
    this.dispatchId,
  });
  final int number;
  final DateTime startedAt;
  final GeneratedProject snapshot;
  final bool finished;
  final String? dispatchId;

  String get status => !finished
      ? 'interrupted or still active'
      : snapshot.phase == SourceGenerationPhase.ready
      ? 'checks passed'
      : 'stopped';

  Map<String, Object> toJson() => {
    'number': number,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'snapshot': snapshot.toJson(),
    'finished': finished,
    'dispatchId': ?dispatchId,
  };

  factory CandidateVerificationRun.fromJson(Map<String, dynamic> json) {
    final dispatchId = json['dispatchId'];
    if (json.length != (json.containsKey('dispatchId') ? 5 : 4) ||
        (json.containsKey('dispatchId') &&
            (dispatchId is! String ||
                !RegExp(r'^[a-zA-Z0-9_-]{1,128}:[1-9][0-9]*$')
                    .hasMatch(dispatchId))) ||
        json['number'] is! int ||
        (json['number'] as int) < 1 ||
        json['startedAt'] is! String ||
        json['finished'] is! bool ||
        json['snapshot'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid candidate verification run.');
    }
    final snapshot = GeneratedProject.fromJson(
      json['snapshot'] as Map<String, dynamic>,
    );
    if (!snapshot.confined ||
        (json['finished'] == true &&
            snapshot.phase != SourceGenerationPhase.ready &&
            snapshot.phase != SourceGenerationPhase.failed)) {
      throw const FormatException('Invalid candidate verification outcome.');
    }
    final startedAt = _verificationTimestamp(json['startedAt'] as String);
    return CandidateVerificationRun(
      number: json['number'] as int,
      startedAt: startedAt,
      snapshot: snapshot,
      finished: json['finished'] as bool,
      dispatchId: dispatchId as String?,
    );
  }
}

class CandidateVerificationJournal {
  CandidateVerificationJournal(Iterable<CandidateVerificationRun> runs)
    : runs = List.unmodifiable(runs);
  final List<CandidateVerificationRun> runs;
  Map<String, Object> toJson() => {
    'version': 1,
    'runs': runs.map((run) => run.toJson()).toList(),
  };

  factory CandidateVerificationJournal.fromJson(Map<String, dynamic> json) {
    if (json.length != 2 ||
        json['version'] is! int ||
        json['version'] != 1 ||
        json['runs'] is! List) {
      throw const FormatException(
        'Unsupported candidate verification journal.',
      );
    }
    final runs = (json['runs'] as List)
        .map(
          (run) => CandidateVerificationRun.fromJson(
            Map<String, dynamic>.from(run as Map),
          ),
        )
        .toList();
    for (var i = 0; i < runs.length; i++) {
      if (runs[i].number != i + 1) {
        throw const FormatException('Invalid verification run sequence.');
      }
    }
    return CandidateVerificationJournal(runs);
  }
}

// Keep DateTime.parse's legacy syntax/UTC conversion, but not its silent
// normalization of impossible calendar or clock components. This is not a
// general ISO conformance parser or a timestamp migration.
DateTime _verificationTimestamp(String text) {
  const invalid = FormatException('Invalid verification timestamp.');
  final syntax = RegExp(
    r'^([+-]?\d{4,6})-?(\d\d)-?(\d\d)'
    r'(?:[ T](\d\d)(?::?(\d\d)(?::?(\d\d)(?:[.,](\d+))?)?)?'
    r'( ?[zZ]| ?([-+])(\d\d)(?::?(\d\d))?)?)?$',
  );
  try {
    final match = syntax.firstMatch(text);
    if (match == null) throw invalid;
    int component(int group) => int.parse(match[group] ?? '0');
    final year = component(1), month = component(2), day = component(3);
    final leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    final days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    if (month < 1 || month > 12 || day < 1 || day > days[month - 1]) {
      throw invalid;
    }
    final hour = component(4), minute = component(5), second = component(6);
    // Preserve the legacy exactly-zero 24:00 end-of-day notation. Nonzero
    // overflow and leap-second normalization would invent a different reading.
    final endOfDay =
        hour == 24 &&
        minute == 0 &&
        second == 0 &&
        !RegExp(r'[1-9]').hasMatch(match[7] ?? '');
    if ((hour > 23 && !endOfDay) ||
        minute > 59 ||
        second > 59 ||
        component(10) > 23 ||
        component(11) > 59) {
      throw invalid;
    }
    final value = DateTime.parse(text);
    if (!value.isUtc) throw invalid;
    return value;
  } on FormatException {
    // DateTime's parsing errors may include the original private record text.
    throw invalid;
  }
}
