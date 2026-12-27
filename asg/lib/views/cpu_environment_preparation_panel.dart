// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../controllers/runtime_setup_controller.dart';

/// Session-only opt-in to checking installed experimental CPU dependencies.
class CpuEnvironmentPreparationPanel extends StatefulWidget {
  const CpuEnvironmentPreparationPanel({
    super.key,
    required this.controller,
    required this.python,
  });

  final RuntimeSetupController controller;
  final TextEditingController python;

  @override
  State<CpuEnvironmentPreparationPanel> createState() =>
      _CpuEnvironmentPreparationPanelState();
}

class _CpuEnvironmentPreparationPanelState
    extends State<CpuEnvironmentPreparationPanel> {
  bool consent = false;
  int _generation = 0;
  late String _pythonText;

  @override
  void initState() {
    super.initState();
    _watchPython();
  }

  void _watchPython() {
    _pythonText = widget.python.text;
    widget.python.addListener(_pythonChanged);
  }

  void _pythonChanged() {
    if (_pythonText == widget.python.text) return;
    _pythonText = widget.python.text;
    setState(() => _generation++);
  }

  @override
  void didUpdateWidget(CpuEnvironmentPreparationPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.python != widget.python) {
      oldWidget.python.removeListener(_pythonChanged);
      _watchPython();
      _generation++;
    }
  }

  @override
  void dispose() {
    widget.python.removeListener(_pythonChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final generation = _generation;
    bool canPrepare() =>
        generation == _generation &&
        mounted &&
        identical(controller, widget.controller) &&
        !controller.isDisposed &&
        ModalRoute.of(context)?.isCurrent == true &&
        !controller.busy &&
        consent &&
        widget.python.text.trim().isNotEmpty;

    return Card(
      child: ExpansionTile(
        title: const Text('Experimental CPU dependency check'),
        childrenPadding: const EdgeInsets.all(24),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Check installed Torch, Transformers and safetensors using the Python executable above. '
            'This prepares the local helper without installing packages, downloading models or loading weights. '
            'Success checks dependencies only: checkpoint compatibility, memory adequacy and CPU inference remain unverified. '
            'The active runtime and saved connection are unchanged.',
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow this experimental CPU dependency check'),
            subtitle: const Text(
              'Session only. Does not enable CPU inference.',
            ),
            value: consent,
            onChanged: controller.busy
                ? null
                : (value) => setState(() {
                    consent = value ?? false;
                    _generation++;
                  }),
          ),
          OutlinedButton.icon(
            onPressed: !canPrepare()
                ? null
                : () {
                    if (!canPrepare()) return;
                    controller.prepareCpuEnvironment(
                      widget.python.text,
                      experimentalCpu: consent,
                    );
                  },
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('Check CPU dependencies'),
          ),
          if (controller.busy) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
