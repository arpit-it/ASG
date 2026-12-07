// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/project.dart';
import '../models/html/html_creation_draft.dart';
import '../models/project_runner.dart';
import '../services/project_runner_registry.dart';
import '../models/html/html_site_input.dart';
import '../models/project_blueprint.dart';
import '../models/output_stack.dart';
import '../services/project_discovery.dart';
import '../services/folder_picker.dart';
import 'base_controller.dart';

class ProjectWizardController extends BaseController {
  ProjectWizardController({
    FolderPicker? picker,
    ProjectDiscovery? discovery,
    ProjectRunnerRegistry? runners,
  }) : picker = picker ?? FolderPicker(),
       discovery = discovery ?? ProjectDiscovery(),
       _runners = runners ?? ProjectRunnerRegistry();
  final ProjectRunnerRegistry _runners;

  /// Read-only discovery never dispatches a tool or changes creation authority.
  ProjectRunnerDescriptor? get runnerDescriptor => _runners.discover(_type);
  final ProjectDiscovery discovery;
  final FolderPicker picker;
  String _type = 'Flutter';
  String get type => _type;
  OutputStack? get outputStack => OutputStack.forType(_type);
  String location = '';
  final Set<String> _platforms = {'macOS'};
  Set<String> get platforms => Set.unmodifiable(_platforms);
  String? error;
  CreationStep _step = CreationStep.idea;
  CreationStep get step => _step;
  String _idea = '';
  String get idea => _idea;
  ProjectBlueprint? _blueprint;
  ProjectBlueprint? get blueprint => _blueprint;
  String? _approachId;
  ProjectApproach? get approach {
    for (final option in ProjectBlueprint.approaches) {
      if (option.id == _approachId) return option;
    }
    return null;
  }

  final Set<String> _features = {};
  Set<String> get features => Set.unmodifiable(_features);
  bool discover(String value) {
    if (value.trim().length < 10) {
      error = 'Tell me a little more about what you want to create (at least 10 characters).';
      update();
      return false;
    }
    final changed = _idea != value.trim();
    _idea = value.trim();
    if (changed || _blueprint == null) {
      final suggested = discovery.suggest(_idea);
      _blueprint = suggested;
      selectApproach(suggested.recommendedApproach);
      _features
        ..clear()
        ..addAll(suggested.features.take(2));
    }
    error = null;
    _step = CreationStep.options;
    update();
    return true;
  }

  void selectApproach(String id) {
    final option = ProjectBlueprint.approaches
        .where((item) => item.id == id)
        .firstOrNull;
    if (option == null) return;
    _approachId = id;
    _platforms
      ..clear()
      ..addAll(option.platforms);
    update();
  }

  void toggleFeature(String feature, bool selected) {
    if (!(_blueprint?.features.contains(feature) ?? false)) return;
    selected ? _features.add(feature) : _features.remove(feature);
    update();
  }

  bool review() {
    if (!_validateStack()) return false;
    if (_blueprint == null || approach == null) {
      error = 'Choose how people will use your app.';
      update();
      return false;
    }
    error = null;
    _step = CreationStep.review;
    update();
    return true;
  }

  void back() {
    if (_step == CreationStep.review) {
      _step = CreationStep.options;
    } else if (_step == CreationStep.options) {
      _step = CreationStep.idea;
    }
    error = null;
    update();
  }

  StudioProject? createFromChoices(String name) {
    if (_step != CreationStep.review || _idea.isEmpty || approach == null) {
      error = 'Review your choices before creating the project.';
      update();
      return null;
    }
    return create(
      name,
      '$_idea\n\nSelected experience: ${approach!.title}\nInitial features: ${_features.isEmpty ? 'Basic starting screen' : _features.join(', ')}',
    );
  }

  /// A draft only: selected features/targets do not become generated promises.
  HtmlSiteInput? htmlStarterDraft() {
    if (isDisposed || _step != CreationStep.options || _type != 'HTML') {
      return null;
    }
    try {
      final input = HtmlSiteInput(
        title: _blueprint?.suggestedName ?? '',
        description: _idea,
      );
      error = null;
      return input;
    } on FormatException catch (failure) {
      error = failure.message;
      update();
      return null;
    }
  }

  HtmlCreationDraft? htmlCreationDraft() {
    if (isDisposed || _step != CreationStep.options || _type != 'HTML') {
      return null;
    }
    try {
      return HtmlCreationDraft(
        idea: _idea,
        experience: approach?.title ?? '',
        features: _features,
      );
    } on FormatException catch (failure) {
      error = failure.message;
      update();
      return null;
    }
  }

  static String? validateName(String? name) => StudioProject.validateName(name);

  void selectType(String value) {
    if (isDisposed) return;
    _type = value;
    if (_step == CreationStep.review) _step = CreationStep.options;
    error = null;
    update();
  }

  bool _validateStack() {
    final stack = outputStack;
    if (stack != null && stack.canCreate) return true;
    error = stack == null
        ? 'Unknown output stack. Choose an available stack before creating.'
        : '${stack.label} is planned and cannot be created yet. Your choices '
              'are retained. Select Flutter / Dart explicitly to use the current adapter.';
    update();
    return false;
  }

  void selectPlatform(String value, bool selected) {
    selected ? _platforms.add(value) : _platforms.remove(value);
    update();
  }

  Future<void> chooseFolder() async {
    if (isDisposed) return;
    try {
      final selected = await picker.pick();
      if (isDisposed) return;
      if (selected != null) location = selected;
      error = null;
    } catch (_) {
      if (isDisposed) return;
      error = 'Folder selection failed. Check that file selection is available on this device, then retry. Your previous selection is retained.';
    }
    update();
  }

  StudioProject? create(String name, String description) {
    if (isDisposed || !_validateStack()) return null;
    error = validateName(name);
    if (error == null && _platforms.isEmpty) {
      error = 'Choose at least one platform.';
    }
    if (error != null) {
      update();
      return null;
    }
    return StudioProject(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.trim(),
      description: description.trim(),
      type: type,
      platforms: _platforms.toList(),
      location: location,
    );
  }
}
