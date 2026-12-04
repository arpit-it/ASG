// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import '../../models/html/html_source_proposal.dart';
import 'html_reviewed_preview.dart';
import 'html_preview_host_native.dart';
import 'html_preview_native.dart';
import '../generation_preview_launcher_native.dart';

class NativeHtmlReviewedPreview implements HtmlReviewedPreview {
  NativeHtmlReviewedPreview({
    HtmlPreviewHostNative? host,
    NativeGenerationPreviewLauncher? launcher,
  }) {
    _host = host ?? HtmlPreviewHostNative();
    _launcher = HtmlPreviewNative(host: _host, launcher: launcher);
  }
  late final HtmlPreviewHostNative _host;
  late final HtmlPreviewNative _launcher;
  @override
  bool get supported => Platform.isMacOS;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) => _host.startReviewed(
    directory: directory,
    proposal: proposal,
    authorizeRead: authorizeRead,
  );
  @override
  Future<void> open() => _launcher.open();
  @override
  Future<void> stop() => _launcher.stop();
}

HtmlReviewedPreview createHtmlReviewedPreview() => NativeHtmlReviewedPreview();
