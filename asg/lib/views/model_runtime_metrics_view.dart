// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../models/model_runtime_metrics.dart';

class ModelRuntimeMetricsView extends StatelessWidget {
  const ModelRuntimeMetricsView({
    super.key,
    required this.metrics,
    this.historical = false,
  });
  final ModelRuntimeMetrics metrics;
  final bool historical;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ServerReportedMetrics(metrics: metrics),
      Text(
        historical
            ? ModelRuntimeMetrics.historicalGuidance
            : ModelRuntimeMetrics.guidance,
      ),
    ],
  );
}

/// Shared readings for temporary tests, saved observations and comparisons.
class ServerReportedMetrics extends StatelessWidget {
  const ServerReportedMetrics({super.key, required this.metrics});

  final ModelRuntimeMetrics? metrics;

  static String _reading(double? value, String unit) =>
      value == null ? 'unavailable' : '${value.toStringAsFixed(2)} $unit';

  @override
  Widget build(BuildContext context) {
    final report = metrics;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          report == null
              ? 'Server-reported test token counts: unavailable (not recorded).'
              : 'Server-reported test tokens: ${report.promptTokens} prompt, '
                    '${report.completionTokens} completion.',
        ),
        Text(
          'Server-reported generation speed: '
          '${_reading(report?.tokensPerSecond, 'tokens/s')}.',
        ),
        Text(
          'Server-reported peak memory: '
          '${_reading(report?.peakMemoryGb, 'GB')}.',
        ),
      ],
    );
  }
}
