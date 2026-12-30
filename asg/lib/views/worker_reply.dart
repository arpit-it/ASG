// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

/// Display untrusted model text without launching links or fetching images.
class WorkerReply extends StatelessWidget {
  const WorkerReply(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => MarkdownBody(
    data: text,
    selectable: true,
    // Let wide tables scroll so cell padding cannot squeeze text to zero width.
    styleSheet: MarkdownStyleSheet(
      tableColumnWidth: const IntrinsicColumnWidth(),
    ),
    imageBuilder: (_, _, alt) => Text(alt ?? 'Image omitted'),
  );
}
