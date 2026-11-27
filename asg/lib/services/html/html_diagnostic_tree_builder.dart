// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:html/dom.dart' as dom;
// HtmlParser exposes a custom tree builder, but its types are internal to html.
// Keep this compatibility boundary isolated and covered by parser regressions.
// ignore: implementation_imports
import 'package:html/src/token.dart';
// ignore: implementation_imports
import 'package:html/src/treebuilder.dart';

/// Stops diagnostic parsing before another element deepens an excessive stack.
/// This is a nesting guard, not a general parser work or execution safety limit.
class HtmlDiagnosticTreeBuilder extends TreeBuilder {
  HtmlDiagnosticTreeBuilder() : super(true);

  void _checkDepth() {
    if (openElements.length >= 128) throw const HtmlDiagnosticDepthLimit();
  }

  @override
  dom.Element insertElementNormal(StartTagToken token) {
    _checkDepth();
    return super.insertElementNormal(token);
  }

  @override
  dom.Element insertElementTable(StartTagToken token) {
    _checkDepth();
    return super.insertElementTable(token);
  }
}

class HtmlDiagnosticDepthLimit implements Exception {
  const HtmlDiagnosticDepthLimit();
}
