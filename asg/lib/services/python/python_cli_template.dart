// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../../models/python/python_cli_draft.dart';

/// Deterministic standard-library source only. Does not write, check or run it.
class PythonCliTemplate {
  static Map<String, String> render(PythonCliDraft draft) => Map.unmodifiable({
    'main.py':
        '''# Fixed Python CLI scaffold; review before running.
import argparse

PROJECT_NAME = ${jsonEncode(draft.name)}
PROJECT_DESCRIPTION = ${jsonEncode(draft.description)}


def greeting(name: str) -> str:
    return f"Hello, {name}!"


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        prog=PROJECT_NAME, description=PROJECT_DESCRIPTION
    )
    parser.add_argument("--name", default="world", help="Name to greet")
    args = parser.parse_args(argv)
    print(greeting(args.name))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
''',
    'test_main.py':
        '''# Fixed unit-test source; not executed by scaffold creation.
import unittest

from main import greeting


class GreetingTests(unittest.TestCase):
    def test_default_name(self):
        self.assertEqual(greeting("world"), "Hello, world!")

    def test_explicit_name(self):
        self.assertEqual(greeting("Ada"), "Hello, Ada!")


if __name__ == "__main__":
    unittest.main()
''',
    'README.md':
        '''# Python CLI scaffold

Project: `${draft.name}`

This is a fixed standard-library CLI scaffold, not a model-generated implementation
of the project description. The description is plain data in main.py.

- main.py defines a greeting function and an explicit command-line entry point.
- test_main.py contains unit-test source for the fixed greeting behavior.
- No external dependencies, installation, execution or project registration occur
  when ASG renders this source map.

The sources have not been executed by ASG. A Python runner, supported toolchain,
explicit export, review and approval workflow remain separate prerequisites.
Python project creation remains planned.
''',
  });
}
