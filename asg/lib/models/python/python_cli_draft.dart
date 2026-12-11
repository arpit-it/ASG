// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

/// Validated input for a fixed source scaffold, never execution approval.
class PythonCliDraft {
  PythonCliDraft({required String name, required String description})
    : name = name.trim(),
      description = description.trim() {
    if (this.name.length > maxNameLength ||
        !RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(this.name) ||
        _keywords.contains(this.name)) {
      throw const FormatException(
        'Use a Python project name of 1–50 lowercase letters, digits or underscores, starting with a letter and excluding Python keywords.',
      );
    }
    if (this.description.isEmpty ||
        this.description.length > maxDescriptionLength ||
        !_validText(this.description)) {
      throw const FormatException(
        'Use a description of 1–2000 characters without unsupported control characters or malformed Unicode.',
      );
    }
  }

  static const maxNameLength = 50;
  static const maxDescriptionLength = 2000;
  final String name;
  final String description;

  static const _keywords = {
    'and',
    'as',
    'assert',
    'async',
    'await',
    'break',
    'class',
    'continue',
    'def',
    'del',
    'elif',
    'else',
    'except',
    'finally',
    'for',
    'from',
    'global',
    'if',
    'import',
    'in',
    'is',
    'lambda',
    'nonlocal',
    'not',
    'or',
    'pass',
    'raise',
    'return',
    'try',
    'while',
    'with',
    'yield',
  };

  static bool _validText(String text) {
    final units = text.codeUnits;
    for (var i = 0; i < units.length; i++) {
      final unit = units[i];
      if ((unit < 32 && unit != 9 && unit != 10) ||
          (unit >= 127 && unit <= 159)) {
        return false;
      }
      if (unit >= 0xd800 && unit <= 0xdbff) {
        if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
          return false;
        }
      } else if (unit >= 0xdc00 && unit <= 0xdfff) {
        return false;
      }
    }
    return true;
  }
}
