// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../controllers/html_reviewed_preview_controller.dart';
import 'runner_capabilities.dart';

class HtmlReviewedPreviewScreen extends StatefulWidget {
  const HtmlReviewedPreviewScreen({super.key, required this.controller});
  final HtmlReviewedPreviewController controller;
  @override
  State<HtmlReviewedPreviewScreen> createState() =>
      _HtmlReviewedPreviewScreenState();
}

class _HtmlReviewedPreviewScreenState extends State<HtmlReviewedPreviewScreen> {
  bool _leaving = false;
  bool _allowPop = false;

  Future<void> leave() async {
    if (_leaving) return;
    final c = widget.controller;
    final route = ModalRoute.of(context);
    setState(() => _leaving = true);
    try {
      await c.stop();
      if (!mounted ||
          !identical(c, widget.controller) ||
          c.isDisposed ||
          c.locked ||
          route?.isCurrent != true) {
        return;
      }
      setState(() => _allowPop = true);
      // PopScope must observe the permission before the explicit pop.
      await WidgetsBinding.instance.endOfFrame;
      if (mounted &&
          identical(c, widget.controller) &&
          !c.isDisposed &&
          !c.locked &&
          route?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() {
          _leaving = false;
          _allowPop = false;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(refresh);
  }

  @override
  void didUpdateWidget(covariant HtmlReviewedPreviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, widget.controller)) return;
    _allowPop = false;
    oldWidget.controller.removeListener(refresh);
    oldWidget.controller.dispose();
    widget.controller.addListener(refresh);
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(refresh);
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return PopScope(
      canPop: (_allowPop && !c.locked) || (!c.locked && !_leaving),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) leave();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Passive reviewed HTML preview')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Confirm a script-disabled browser preview of these exact reviewed files. Exported bytes are checked before startup; the server serves an immutable snapshot. JavaScript, forms and connections are blocked by the preview policy. Navigation may leave this preview and its policy. This is not a safety verdict, interaction verification, project registration or promotion.',
            ),
            if (c.runnerDescriptor case final descriptor?)
              RunnerCapabilities(
                descriptor: descriptor,
                description: c.runnerLimitations,
              ),
            SelectableText(c.directory),
            for (final entry in c.proposal.files.entries) ...[
              Text(entry.key),
              SelectableText(entry.value),
            ],
            FilledButton(
              onPressed: _leaving || c.locked || !c.supported
                  ? null
                  : c.confirm,
              child: const Text('Confirm script-disabled preview'),
            ),
            if (!c.supported)
              const Text('Reviewed HTML preview requires macOS.'),
            if (c.busy || c.stopping || c.opening)
              const LinearProgressIndicator(),
            if (c.busy) const Text('Waiting for preview startup to return…'),
            if (c.url != null) ...[
              SelectableText(c.url.toString()),
              OutlinedButton(
                onPressed: _leaving || c.opening || c.stopping ? null : c.open,
                child: const Text('Open passive preview in browser'),
              ),
            ],
            if (c.busy ||
                c.opening ||
                c.url != null ||
                c.stopping ||
                c.cleanupFailed)
              OutlinedButton(
                onPressed: _leaving || c.stopping ? null : c.stop,
                child: Text(
                  c.cleanupFailed
                      ? 'Retry passive preview cleanup'
                      : 'Stop passive preview',
                ),
              ),
            if (_leaving)
              const Text('Stopping the passive preview before leaving…'),
            if (c.error != null) SelectableText(c.error!),
          ],
        ),
      ),
    );
  }
}
