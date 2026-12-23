// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

/// True only when the Git review and all enclosing pages are visible.
bool gitReviewRouteIsCurrent(ModalRoute<dynamic>? route) {
  if (route == null) return false;
  // A nested navigator can still report its top page as current when the
  // enclosing workspace is covered. Check each enclosing page as well.
  while (route != null) {
    final navigator = route.navigator;
    if (!route.isCurrent || navigator == null || !navigator.mounted) {
      return false;
    }
    route = ModalRoute.of(navigator.context);
  }
  return true;
}
