# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Parse the shared Dart-rendered scaffold fixture; never execute its source."""
import ast
import json
from pathlib import Path
import unittest


class PythonCliTemplateTests(unittest.TestCase):
    def test_shared_rendered_literals_preserve_data_and_fixed_module_shape(self):
        path = Path(__file__).resolve().parents[1] / 'test/fixtures/python_cli_scaffold.json'
        fixture = json.loads(path.read_text(encoding='utf-8'))
        self.assertEqual(fixture['version'], 1)
        self.assertEqual(len(fixture['cases']), 9)
        normalized = None
        test_source = None
        for index, case in enumerate(fixture['cases']):
            with self.subTest(case=index):
                self.assertEqual(set(case), {'name', 'description', 'files'})
                self.assertEqual(set(case['files']), {'main.py', 'test_main.py', 'README.md'})
                module = ast.parse(case['files']['main.py'], filename='main.py')
                self.assertEqual([type(node) for node in module.body],
                                 [ast.Import, ast.Assign, ast.Assign,
                                  ast.FunctionDef, ast.FunctionDef, ast.If])
                self.assertEqual([(alias.name, alias.asname) for alias in module.body[0].names],
                                 [('argparse', None)])
                for node, target, expected in (
                        (module.body[1], 'PROJECT_NAME', case['name']),
                        (module.body[2], 'PROJECT_DESCRIPTION', case['description'])):
                    self.assertEqual(len(node.targets), 1)
                    self.assertIsInstance(node.targets[0], ast.Name)
                    self.assertEqual(node.targets[0].id, target)
                    self.assertIsInstance(node.value, ast.Constant)
                    self.assertIsInstance(node.value.value, str)
                    self.assertEqual(ast.literal_eval(node.value), expected)
                    node.value = ast.Constant(value=target)
                shape = ast.dump(module, include_attributes=False)
                if normalized is None:
                    normalized = shape
                    test_source = case['files']['test_main.py']
                self.assertEqual(shape, normalized)
                self.assertEqual(case['files']['test_main.py'], test_source)
                tests = ast.parse(test_source, filename='test_main.py')
                self.assertEqual([type(node) for node in tests.body],
                                 [ast.Import, ast.ImportFrom, ast.ClassDef, ast.If])


if __name__ == '__main__':
    unittest.main()
