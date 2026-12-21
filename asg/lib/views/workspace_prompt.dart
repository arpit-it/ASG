// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

/// Owns a panel's dialog without dismissing other routes above it.
class WorkspacePrompt {
  DialogRoute<dynamic>? _prompt;

  Future<T?> show<T>(BuildContext context, WidgetBuilder builder) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final prompt = DialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      builder: builder,
    );
    _prompt = prompt;
    try {
      return await navigator.push(prompt);
    } finally {
      if (identical(_prompt, prompt)) _prompt = null;
    }
  }

  void retire() {
    final prompt = _prompt;
    _prompt = null;
    if (prompt == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (prompt.isActive) prompt.navigator?.removeRoute(prompt);
    });
  }
}
