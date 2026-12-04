// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import '../../models/html/html_site_input.dart';
import '../generation_preview_launcher_native.dart';
import 'html_preview.dart';
import 'html_preview_host_native.dart';

class HtmlPreviewNative implements HtmlPreview {
  HtmlPreviewNative({
    HtmlPreviewHostNative? host,
    NativeGenerationPreviewLauncher? launcher,
  }) : _host = host ?? HtmlPreviewHostNative(),
       _launcher = launcher ?? NativeGenerationPreviewLauncher();
  final HtmlPreviewHostNative _host;
  final NativeGenerationPreviewLauncher _launcher;
  @override
  bool get supported => Platform.isMacOS;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSiteInput input,
    void Function()? authorizeRead,
  }) => _host.start(
    directory: directory,
    input: input,
    authorizeRead: authorizeRead,
  );

  @override
  Future<void> open() async {
    final url = _host.url;
    void authorizeLaunch() {
      if (!supported || url == null || _host.url != url) {
        throw StateError('Start a current preview first.');
      }
    }

    authorizeLaunch();
    // Only the service-owned tokenized loopback URL can reach the fixed launcher.
    await _launcher.open(url!, authorizeLaunch: authorizeLaunch);
  }

  @override
  Future<void> stop() => Future.wait<void>([
    Future<void>.sync(_launcher.cancelPending),
    Future<void>.sync(_host.stop),
  ]);
}

HtmlPreview createHtmlPreview() => HtmlPreviewNative();
