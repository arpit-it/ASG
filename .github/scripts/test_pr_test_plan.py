# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Focused PR selection regressions; all execution tests inject a mock runner."""
import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

import pr_test_plan as planner


class Fixture(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='asg-pr-plan-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.git('init', '-q')
        self.git('config', 'user.name', 'Fixture')
        self.git('config', 'user.email', 'fixture@example.invalid')
        for path in planner.POLICY_ONLY_TESTS:
            self.write(path, '# fixed test fixture\n')
        self.write('README.md', 'Fixture\n')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()

    def git(self, *args):
        result = subprocess.run(['git', *args], cwd=self.root,
                                capture_output=True, check=False)
        if result.returncode:
            self.fail('Disposable Git fixture command failed.')
        return result.stdout

    def write(self, path, text='// fixture\n'):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def commit(self):
        self.git('add', '--all')
        self.git('commit', '-qm', 'fixture')

    def plan(self):
        return planner.compute_plan(self.root, self.base)

    def configure(self, **groups):
        self.write(planner.MANIFEST, json.dumps({
            'version': 1, 'flutter': groups.get('flutter', []),
            'browser': groups.get('browser', []), 'python': groups.get('python', []),
        }))


class SelectionTests(Fixture):
    def test_settings_admission_runs_directly_in_flutter_vm(self):
        path = 'asg/test/model_settings_admission_test.dart'
        self.assertNotIn(path, planner.CANDIDATE_NATIVE_IMPORTERS)
        self.assertNotIn(path, planner.NATIVE_ACCEPTANCE_BYTES)
        self.write(path)
        self.commit()
        self.assertEqual(self.plan()['flutter_vm'], [path[4:]])

    def test_changed_helper_selects_direct_and_transitive_consumers(self):
        self.write('asg/test/shared.dart', 'const value = 1;\n')
        self.write('asg/test/middle.dart', "import 'shared.dart';\n")
        self.write('asg/test/direct_test.dart', "import 'shared.dart';\n")
        self.write('asg/test/transitive_test.dart', "import 'middle.dart';\n")
        self.write('asg/test/unrelated_test.dart')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('asg/test/shared.dart', 'const value = 2;\n')
        self.write('asg/test/unrelated_test.dart', '// unrelated change\n')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'direct and transitive'):
            self.plan()
        self.configure(flutter=['asg/test/direct_test.dart',
                                'asg/test/transitive_test.dart'])
        self.commit()
        self.assertEqual(self.plan()['flutter_vm'], [
            'test/direct_test.dart', 'test/transitive_test.dart',
            'test/unrelated_test.dart',
        ])

    def test_ambiguous_helper_source_is_not_parsed_or_executed(self):
        self.write('asg/test/shared.dart')
        self.write('asg/test/value_test.dart')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        # Conditional imports, cycles and escaping URIs are deliberately not
        # interpreted by the selector. Explicit reviewed coverage is required.
        self.write('asg/test/shared.dart',
                   "import '../outside.dart' if (dart.library.io) 'shared.dart';\n"
                   "export 'shared.dart';\n")
        self.write('asg/test/value_test.dart', '// changed test\n')
        self.configure()  # An empty changed manifest is insufficient.
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'changed explicit test manifest'):
            self.plan()

    def test_unchanged_manifest_cannot_authorize_changed_helper(self):
        self.write('asg/test/shared.dart')
        self.write('asg/test/value_test.dart')
        self.configure(flutter=['asg/test/value_test.dart'])
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('asg/test/shared.dart', '// changed helper\n')
        self.write('asg/test/value_test.dart', '// changed test\n')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'changed explicit test manifest'):
            self.plan()

    def test_deleted_helper_requires_explicit_consumer_plan(self):
        self.write('asg/test/shared.dart')
        self.write('asg/test/value_test.dart')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        (self.root / 'asg/test/shared.dart').unlink()
        self.write('asg/test/value_test.dart', '// changed test\n')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'changed explicit test manifest'):
            self.plan()

    def test_exact_modified_history_allowlist_needs_no_app_tests(self):
        for path in planner.HISTORY:
            self.write(path, 'before')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        for path in planner.HISTORY:
            self.write(path, 'after')
        self.commit()
        plan = self.plan()
        self.assertTrue(plan['history_only'])
        self.assertEqual(plan['python'] + plan['flutter_vm'] + plan['browser'], [])
        self.assertFalse(plan['requires_flutter'])

    def test_added_history_is_explicit_nonhistory_policy_only(self):
        self.write(next(iter(planner.HISTORY)), 'new history')
        self.commit()
        plan = self.plan()
        self.assertFalse(plan['history_only'])
        self.assertEqual(set(plan['python']), planner.POLICY_TESTS)
        self.assertFalse(plan['requires_flutter'])

    def test_docs_outside_allowlist_run_only_policy_tests(self):
        self.write('README.md', 'changed')
        self.commit()
        plan = self.plan()
        self.assertEqual(set(plan['python']), planner.POLICY_TESTS)
        self.assertEqual(plan['format'], [])
        self.assertFalse(plan['flutter_checks'])

    def test_changed_new_and_matching_flutter_tests_are_sorted_explicit(self):
        self.write('asg/test/value_test.dart')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('asg/lib/models/value.dart')
        self.write('asg/test/new_test.dart')
        self.commit()
        plan = self.plan()
        self.assertEqual(plan['flutter_vm'], ['test/new_test.dart', 'test/value_test.dart'])
        self.assertEqual(plan['format'], ['lib/models/value.dart', 'test/new_test.dart', 'test/value_test.dart'])
        self.assertTrue(plan['requires_flutter'])
        self.assertTrue(plan['flutter_checks'])

    def test_python_only_matching_test_does_not_require_sdk(self):
        self.write('asg/tools/test_value.py', '# fixture')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('asg/tools/value.py', '# changed runtime')
        self.commit()
        plan = self.plan()
        self.assertIn('asg/tools/test_value.py', plan['python'])
        self.assertFalse(plan['requires_flutter'])
        self.assertFalse(plan['requires_browser'])

    def test_policy_tests_cannot_cover_unrelated_python_runtime(self):
        self.write('asg/tools/value.py', '# runtime')
        self.write('.github/scripts/test_ci_scope.py', '# changed policy test')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'Changed Python runtime'):
            self.plan()

    def test_python_policy_source_selects_its_genuine_matching_policy_test(self):
        self.write('.github/scripts/pr_test_plan.py', '# selector fixture')
        self.commit()
        plan = self.plan()
        self.assertEqual(set(plan['python']), planner.POLICY_TESTS)
        self.assertFalse(plan['requires_flutter'])

    def test_missing_flutter_plan_refuses_instead_of_full_suite(self):
        self.write('asg/lib/unmatched.dart')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'Changed Flutter'):
            self.plan()

    def test_changed_manifest_supplies_nonmatching_relevant_tests(self):
        self.write('asg/lib/models/value.dart')
        self.write('asg/test/value_controller_test.dart')
        self.configure(flutter=['asg/test/value_controller_test.dart'])
        self.commit()
        plan = self.plan()
        self.assertEqual(plan['flutter_vm'], ['test/value_controller_test.dart'])

    def test_unchanged_stale_manifest_is_ignored(self):
        self.configure(flutter=['--invalid'])
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('README.md', 'changed')
        self.commit()
        self.assertFalse(self.plan()['requires_flutter'])

    def test_unchanged_manifest_cannot_rescue_missing_runtime_selection(self):
        self.write('asg/test/other_test.dart')
        self.configure(flutter=['asg/test/other_test.dart'])
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('asg/lib/unmatched.dart')
        self.commit()
        with self.assertRaises(planner.Refused):
            self.plan()

    def test_browser_prefix_and_shared_tests_use_correct_platforms(self):
        for name in ['browser_storage_test.dart', 'ask_screen_test.dart',
                     'agent_execution_checkpoint_number_test.dart']:
            self.write('asg/test/' + name)
        self.commit()
        plan = self.plan()
        self.assertEqual(plan['flutter_vm'], ['test/agent_execution_checkpoint_number_test.dart',
                                              'test/ask_screen_test.dart'])
        self.assertEqual(plan['browser'], ['test/agent_execution_checkpoint_number_test.dart',
                                          'test/ask_screen_test.dart', 'test/browser_storage_test.dart'])
        self.assertTrue(plan['requires_browser'])

    def test_browser_transport_selects_real_driver_not_skipped_bare_fixture(self):
        self.write(planner.TRANSPORT_DRIVER, '# fixed driver')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(planner.TRANSPORT_TEST)
        self.commit()
        plan = self.plan()
        self.assertIn(planner.TRANSPORT_DRIVER, plan['python'])
        self.assertEqual(plan['browser'], [])
        self.assertTrue(plan['requires_flutter'])
        self.assertTrue(plan['requires_browser'])

    def test_selected_python_integration_requires_sdk_without_unrelated_analysis(self):
        self.write('asg/tools/test_html_site_template.py', '# driver')
        self.commit()
        plan = self.plan()
        self.assertTrue(plan['requires_flutter'])
        self.assertTrue(plan['requires_browser'])
        self.assertFalse(plan['flutter_checks'])

    def test_inventory_json_infers_python_fixture_without_flutter(self):
        self.write('asg/tools/test_acceptance_inventory.py', '# test')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('asg/docs/development/acceptance_inventory.json', '{}')
        self.commit()
        plan = self.plan()
        self.assertIn('asg/tools/test_acceptance_inventory.py', plan['python'])
        self.assertFalse(plan['requires_flutter'])

    def test_workflow_change_selects_small_policy_and_shard_checks(self):
        self.write('.github/workflows/ci.yml', 'name: fixture')
        self.commit()
        self.assertEqual(set(self.plan()['python']), planner.POLICY_ONLY_TESTS)

    def test_unknown_runtime_and_dependency_changes_require_useful_tests(self):
        for path in ['script.sh', 'outside/value.dart', 'requirements.txt.lock',
                     'package.json', 'asg/pubspec.yaml', 'requirements.txt',
                     'asg/assets/messages.txt']:
            with self.subTest(path=path):
                self.write(path, 'runtime configuration')
                self.commit()
                with self.assertRaises(planner.Refused):
                    self.plan()
                (self.root / path).unlink()
                self.commit()

    def test_unknown_runtime_can_use_matching_python_test(self):
        self.write('asg/tools/test_script.py', '# test')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('script.sh', '# fixture')
        self.commit()
        self.assertIn('asg/tools/test_script.py', self.plan()['python'])

    def test_deleted_source_keeps_its_existing_matching_test(self):
        self.write('asg/lib/value.dart')
        self.write('asg/test/value_test.dart')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        (self.root / 'asg/lib/value.dart').unlink()
        self.commit()
        self.assertEqual(self.plan()['flutter_vm'], ['test/value_test.dart'])

    def test_deleted_test_requires_replacement_selection(self):
        self.write('asg/tools/test_removed.py', '# fixture')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        (self.root / 'asg/tools/test_removed.py').unlink()
        self.commit()
        with self.assertRaises(planner.Refused):
            self.plan()


class RefusalTests(Fixture):
    def test_malformed_diff_status_paths_utf8_duplicates_and_empty_refuse(self):
        for raw in [b'', b'M\0', b'M\0README.md', b'R100\0a\0b\0', b'T\0a\0',
                    b'M\0\xff\0', b'M\0../a\0', b'M\0a\0M\0a\0',
                    b'M\0asg/test/a_test.dart?name=secret\0', b'M\0/a\0',
                    b'M\0a\\b\0', b'M\0a//b\0', b'M\0a\nb\0', b'M\0--help\0', b'M\0asg/test/--flag_test.dart\0']:
            with self.subTest(raw=raw), self.assertRaises(planner.Refused):
                planner.parse_diff(raw)

    def test_base_missing_or_flag_or_noncommit_refuses(self):
        for base in [None, '--flag', 'HEAD', 'g' * 40, 'a' * 40]:
            with self.subTest(base=base), self.assertRaises(planner.Refused):
                planner.compute_plan(self.root, base)
        blob = self.git('rev-parse', 'HEAD:README.md').decode().strip()
        with self.assertRaisesRegex(planner.Refused, 'not a commit'):
            planner.compute_plan(self.root, blob)

    def test_manifest_rejects_unknown_version_keys_duplicates_and_flags(self):
        self.write('asg/test/value_test.dart')
        for raw in [
            '{"version":1,"version":1,"flutter":[],"browser":[],"python":[]}',
            '{"version":true,"flutter":[],"browser":[],"python":[]}',
            '{"version":2,"flutter":[],"browser":[],"python":[]}',
            '{"version":1,"flutter":[],"browser":[],"python":[],"command":"echo"}',
            '{"version":1,"flutter":["--help"],"browser":[],"python":[]}',
            '{"version":1,"flutter":["asg/test/value_test.dart?x=y"],"browser":[],"python":[]}',
            '{"version":1,"flutter":["asg/test/value_test.dart","asg/test/value_test.dart"],"browser":[],"python":[]}',
            '{"version":1,"flutter":"asg/test/value_test.dart","browser":[],"python":[]}',
        ]:
            with self.subTest(raw=raw):
                self.write(planner.MANIFEST, raw)
                self.commit()
                with self.assertRaises((planner.Refused, ValueError)):
                    self.plan()

    def test_untracked_missing_wrong_kind_symlink_and_hardlink_tests_refuse(self):
        self.write('asg/test/untracked_test.dart')
        tracked = planner.tracked_paths(self.root)
        with self.assertRaises(planner.Refused):
            planner.test_path(self.root, 'asg/test/untracked_test.dart', 'flutter', tracked)
        for path,kind in [('README.md', 'python'), ('asg/test/missing_test.dart', 'flutter')]:
            with self.assertRaises(planner.Refused):
                planner.test_path(self.root, path, kind, tracked)
        self.write('asg/test/real_test.dart')
        linked = self.root / 'asg/test/linked_test.dart'
        linked.symlink_to('real_test.dart')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'Linked'):
            self.plan()
        linked.unlink()
        os.link(self.root / 'asg/test/real_test.dart', linked)
        with self.assertRaisesRegex(planner.Refused, 'nonlinked'):
            planner.test_path(self.root, 'asg/test/linked_test.dart', 'flutter', planner.tracked_paths(self.root))

    def test_linked_parent_and_manifest_are_refused(self):
        self.write('asg/test/sub/value_test.dart')
        self.commit()
        target = self.root / 'asg/test/sub'
        target.rename(self.root / 'asg/test/actual')
        target.symlink_to('actual', target_is_directory=True)
        with self.assertRaisesRegex(planner.Refused, 'Linked'):
            planner.test_path(self.root, 'asg/test/sub/value_test.dart', 'flutter', planner.tracked_paths(self.root))
        manifest = self.root / planner.MANIFEST
        manifest.symlink_to('scripts/test_ci_scope.py')
        self.git('add', planner.MANIFEST)
        self.git('commit', '-qm', 'linked manifest')
        with self.assertRaises(planner.Refused):
            self.plan()

    def test_changed_python_source_and_modified_history_symlinks_refuse(self):
        self.write('asg/tools/test_value.py', '# test')
        self.write('outside.py', '# private fixture')
        source = self.root / 'asg/tools/value.py'
        source.symlink_to('../../outside.py')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'Linked'):
            self.plan()
        source.unlink()
        self.commit()
        for path in planner.HISTORY:
            self.write(path, 'before')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        linked = self.root / next(iter(planner.HISTORY))
        linked.unlink()
        linked.symlink_to(self.root / 'README.md')
        self.commit()
        with self.assertRaises(planner.Refused):
            self.plan()

    def test_real_diff_argv_and_git_failures_refuse_clearly(self):
        self.write('README.md', 'changed')
        self.commit()
        calls = []
        def run(argv, **kwargs):
            calls.append(argv)
            return subprocess.run(argv, **kwargs)
        planner.compute_plan(self.root, self.base, run=run)
        self.assertIn(['git', 'diff', '--no-renames', '--name-status', '-z',
                       self.base, 'HEAD'], calls)
        failed = Mock(return_value=Mock(returncode=1, stdout=b'private'))
        with self.assertRaisesRegex(planner.Refused, 'exact Git diff'):
            planner.compute_plan(self.root, self.base, run=failed)

    def test_mandatory_policy_tests_do_not_make_arbitrary_config_covered(self):
        self.write('script.sh', '# runtime')
        self.configure(python=sorted(planner.POLICY_TESTS))
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'runtime/configuration'):
            self.plan()


class ManualIdentityTests(Fixture):
    def setUp(self):
        super().setUp()
        self.write('asg/tools/test_value.py', '# fixed fixture\n')
        self.commit()
        self.head = self.git('rev-parse', 'HEAD').decode().strip()
        self.event = {
            'repository': {'full_name': 'owner/repository', 'owner': {'login': 'owner'}},
            'inputs': {'validation': 'focused', 'reviewed_head': self.head,
                       'reviewed_base': self.base},
        }
        self.environment = {
            'GITHUB_EVENT_NAME': 'workflow_dispatch', 'GITHUB_ACTOR': 'owner',
            'GITHUB_REPOSITORY_OWNER': 'owner', 'GITHUB_REPOSITORY': 'owner/repository',
            'GITHUB_SHA': self.head,
        }

    def invoke(self, event=None, environment=None, mode='--run'):
        path = self.root / 'manual-event.json'
        path.write_text(json.dumps(self.event if event is None else event))
        env = dict(self.environment if environment is None else environment,
                   GITHUB_EVENT_PATH=str(path))
        output = self.root / 'manual-output'
        runner = Mock(return_value=Mock(returncode=0))
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(io.StringIO()):
            result = planner.main([mode, '--github-output', str(output)],
                                  repo_root=self.root, environ=env, run=runner)
        return result, stdout.getvalue(), output, runner

    def assert_refused(self, event=None, environment=None):
        result, stdout, output, runner = self.invoke(event, environment)
        self.assertEqual(result, 2)
        self.assertEqual(stdout, '')
        self.assertFalse(output.exists())
        runner.assert_not_called()

    def test_valid_manual_identity_uses_identical_pr_plan_and_commands(self):
        result, stdout, output, runner = self.invoke()
        self.assertEqual(result, 0)
        expected = self.plan()
        self.assertEqual(json.loads(stdout), expected)
        self.assertEqual(output.read_text(), 'flutter=false\nbrowser=false\npython=true\n')
        self.assertEqual([call.args[0] for call in runner.call_args_list],
                         [argv for argv, _ in planner.commands(self.root, expected)])

    def test_manual_missing_or_mismatched_environment_refuses_before_execution(self):
        for key in self.environment:
            for value in (None, '', 'unrelated'):
                with self.subTest(key=key, value=value):
                    env = dict(self.environment)
                    if value is None:
                        del env[key]
                    else:
                        env[key] = value
                    self.assert_refused(environment=env)

    def test_manual_invalid_inputs_and_repository_refuse_without_outputs(self):
        for key in ('validation', 'reviewed_head', 'reviewed_base'):
            values = (None, '', 'full', True, [], {}, 'A' * 40, '0' * 39, '--help')
            for value in values:
                with self.subTest(key=key, value=value):
                    event = json.loads(json.dumps(self.event))
                    event['inputs'][key] = value
                    self.assert_refused(event)
            event = json.loads(json.dumps(self.event))
            del event['inputs'][key]
            self.assert_refused(event)
        for repository in (None, {}, {'full_name': 'other/repository'},
                           {'full_name': 'owner/repository', 'owner': {'login': 'other'}}):
            event = dict(self.event, repository=repository)
            self.assert_refused(event)

    def test_manual_valid_sha_with_wrong_head_or_unavailable_base_refuses(self):
        for key, value in (('reviewed_head', self.base), ('reviewed_base', '0' * 40)):
            event = json.loads(json.dumps(self.event))
            event['inputs'][key] = value
            self.assert_refused(event)
        self.git('checkout', '--detach', self.base)
        self.assert_refused()

    def test_manual_blob_and_nonancestor_base_refuse(self):
        blob = self.git('rev-parse', 'HEAD:README.md').decode().strip()
        event = json.loads(json.dumps(self.event))
        event['inputs']['reviewed_base'] = blob
        self.assert_refused(event)
        self.git('checkout', '--orphan', 'unrelated')
        self.git('commit', '--allow-empty', '-qm', 'unrelated fixture root')
        unrelated = self.git('rev-parse', 'HEAD').decode().strip()
        self.git('checkout', '--detach', self.head)
        event['inputs']['reviewed_base'] = unrelated
        self.assert_refused(event)

    def test_manual_empty_diff_and_uncovered_source_refuse_before_outputs(self):
        event = json.loads(json.dumps(self.event))
        event['inputs']['reviewed_base'] = self.head
        self.assert_refused(event)
        self.event['inputs']['reviewed_base'] = self.head
        self.write('asg/tools/uncovered.py', '# source without matching regression\n')
        self.git('add', 'asg/tools/uncovered.py')
        self.git('commit', '-qm', 'uncovered source fixture')
        self.head = self.git('rev-parse', 'HEAD').decode().strip()
        self.event['inputs']['reviewed_head'] = self.head
        self.environment['GITHUB_SHA'] = self.head
        self.assert_refused()

    def test_manual_list_selects_without_executing_and_unsafe_manifest_refuses(self):
        result, stdout, output, runner = self.invoke(mode='--list')
        self.assertEqual(result, 0)
        self.assertEqual(json.loads(stdout), self.plan())
        runner.assert_not_called()
        output.unlink()
        self.configure(python=['--help'])
        self.git('add', planner.MANIFEST)
        self.git('commit', '-qm', 'unsafe manifest fixture')
        self.head = self.git('rev-parse', 'HEAD').decode().strip()
        self.event['inputs']['reviewed_head'] = self.head
        self.environment['GITHUB_SHA'] = self.head
        self.assert_refused()


class RunnerTests(Fixture):
    def selected(self):
        self.write('asg/lib/value.dart')
        self.write('asg/test/value_test.dart')
        self.write('asg/test/browser_value_test.dart')
        self.write('asg/tools/test_value.py', '# fixture')
        self.commit()
        return self.plan()

    def test_fixed_argv_and_cwd_never_build_or_run_an_unfiltered_suite(self):
        plan = self.selected()
        commands = planner.commands(self.root, plan)
        expected = [
            (['dart', 'format', '--output=none', '--set-exit-if-changed',
              'lib/value.dart', 'test/browser_value_test.dart', 'test/value_test.dart'], self.root / 'asg'),
            (['flutter', 'analyze', '--no-pub'], self.root / 'asg'),
            (['flutter', 'test', '--no-pub', 'test/value_test.dart'], self.root / 'asg'),
            (['flutter', 'test', '--no-pub', '--platform', 'chrome', 'test/browser_value_test.dart'], self.root / 'asg'),
        ] + [([sys.executable, '-B', p], self.root) for p in sorted(plan['python'])]
        self.assertEqual(commands, expected)
        for argv, _ in commands:
            self.assertNotIn('build', argv)
            if argv[:2] == ['flutter', 'test']:
                self.assertTrue(any(p.endswith('_test.dart') for p in argv))
        runner = Mock(return_value=Mock(returncode=0))
        self.assertEqual(planner.run_plan(self.root, plan, run=runner), 0)
        self.assertEqual(runner.call_count, len(commands))

    def test_failures_stop_later_tests_and_preserve_exit_status(self):
        plan = self.selected()
        runner = Mock(side_effect=[Mock(returncode=0), Mock(returncode=7)])
        self.assertEqual(planner.run_plan(self.root, plan, run=runner), 7)
        self.assertEqual(runner.call_count, 2)

    def test_executor_revalidates_selected_paths_after_planning(self):
        plan = self.selected()
        plan['flutter_vm'] = ['--help']
        runner = Mock()
        with self.assertRaises(planner.Refused):
            planner.run_plan(self.root, plan, run=runner)
        runner.assert_not_called()

    def test_cli_outputs_and_run_share_exact_plan_and_args(self):
        plan = self.selected()
        event = self.root / 'event.json'
        event.write_text(json.dumps({'pull_request': {'base': {'sha': self.base}}}))
        output = self.root / 'github-output'
        env = {'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_EVENT_PATH': str(event)}
        stdout = io.StringIO()
        runner = Mock(return_value=Mock(returncode=0))
        with contextlib.redirect_stdout(stdout):
            result = planner.main(['--run', '--github-output', str(output)],
                                  repo_root=self.root, environ=env, run=runner)
        self.assertEqual(result, 0)
        self.assertEqual(json.loads(stdout.getvalue()), plan)
        self.assertEqual(output.read_text(), 'flutter=true\nbrowser=true\npython=true\n')
        expected = planner.commands(self.root, plan)
        self.assertEqual([c.args[0] for c in runner.call_args_list], [c for c,_ in expected])

    def test_list_is_command_free_and_python_only_outputs_no_sdk(self):
        self.write('asg/tools/test_value.py', '# test')
        self.commit()
        event = self.root / 'event.json'
        event.write_text(json.dumps({'pull_request': {'base': {'sha': self.base}}}))
        output = self.root / 'github-output'
        env = {'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_EVENT_PATH': str(event)}
        stdout = io.StringIO()
        runner = Mock()
        with contextlib.redirect_stdout(stdout):
            code = planner.main(['--list', '--github-output', str(output)],
                                repo_root=self.root, environ=env, run=runner)
        self.assertEqual(code, 0)
        self.assertFalse(json.loads(stdout.getvalue())['requires_flutter'])
        self.assertEqual(output.read_text(), 'flutter=false\nbrowser=false\npython=true\n')
        runner.assert_not_called()

    def test_missing_relevance_never_writes_success_outputs_or_runs_commands(self):
        self.write('asg/tools/uncovered.py', '# runtime')
        self.commit()
        event = self.root / 'event.json'
        event.write_text(json.dumps({'pull_request': {'base': {'sha': self.base}}}))
        output = self.root / 'github-output'
        env = {'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_EVENT_PATH': str(event)}
        runner = Mock()
        with contextlib.redirect_stderr(io.StringIO()):
            code = planner.main(['--run', '--github-output', str(output)],
                                repo_root=self.root, environ=env, run=runner)
        self.assertEqual(code, 2)
        self.assertFalse(output.exists())
        runner.assert_not_called()

    def test_malformed_event_and_mutually_exclusive_modes_refuse(self):
        event = self.root / 'event.json'
        event.write_text('{invalid')
        env = {'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_EVENT_PATH': str(event)}
        runner = Mock()
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(planner.main(['--list'], repo_root=self.root,
                                          environ=env, run=runner), 2)
            for args in [['--run', '--list'], ['--build']]:
                with self.assertRaises(SystemExit):
                    planner.main(args, repo_root=self.root, environ=env, run=runner)
        runner.assert_not_called()

    def test_manual_or_missing_event_refuses_without_running_tests(self):
        for env in [{}, {'GITHUB_EVENT_NAME': 'workflow_dispatch'}]:
            runner = Mock()
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(planner.main(['--run'], repo_root=self.root,
                                             environ=env, run=runner), 2)
            runner.assert_not_called()


class NativeAcceptanceRoutingTests(Fixture):
    def setUp(self):
        super().setUp()
        for name, value in [('CANDIDATE_NATIVE_BYTES', {}),
                            ('CANDIDATE_NATIVE_IMPORTERS', frozenset())]:
            patcher = patch.object(planner, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    native = 'asg/test/saved_candidate_recovery_native_acceptance_test.dart'

    def prepare(self):
        import hashlib
        self.write(self.native, '// preserved native acceptance\n')
        self.write(planner.NATIVE_PURE_TEST)
        self.write(planner.NATIVE_PURE_FIXTURE)
        self.write('asg/test/saved_candidate_recovery_controller_retirement_test.dart')
        self.configure(flutter=[planner.NATIVE_PURE_TEST,
                                'asg/test/saved_candidate_recovery_controller_retirement_test.dart'])
        self.commit()
        return {self.native: hashlib.sha256((self.root / self.native).read_bytes()).hexdigest()}

    def test_exact_preserved_native_routes_to_pure_but_keeps_format(self):
        pins = self.prepare()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            plan = self.plan()
        self.assertIn(planner.NATIVE_PURE_TEST[4:], plan['flutter_vm'])
        self.assertNotIn(self.native[4:], plan['flutter_vm'])
        self.assertIn(self.native[4:], plan['format'])
        self.assertTrue(planner.POLICY_TESTS <= set(plan['python']))

    def test_changed_native_bytes_refuse(self):
        pins = self.prepare()
        self.write(self.native, '// changed\n')
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'bytes changed'):
                self.plan()

    def test_explicit_native_selection_refuses(self):
        pins = self.prepare()
        self.configure(flutter=[planner.NATIVE_PURE_TEST, self.native,
                                'asg/test/saved_candidate_recovery_controller_retirement_test.dart'])
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'manual full'):
                self.plan()

    def test_missing_pure_fixture_refuses(self):
        pins = self.prepare()
        (self.root / planner.NATIVE_PURE_FIXTURE).unlink()
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaises(planner.Refused):
                self.plan()

    def test_unchanged_native_consumer_selected_by_future_runtime_refuses(self):
        import hashlib
        consumer = 'asg/test/source_candidate_view_test.dart'
        self.write(consumer, "import 'saved_candidate_recovery_native_acceptance_test.dart';\n")
        self.write(planner.NATIVE_PURE_TEST)
        self.write(planner.NATIVE_PURE_FIXTURE)
        self.write('asg/lib/views/source_candidate_view.dart')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        pins = {consumer: hashlib.sha256((self.root / consumer).read_bytes()).hexdigest()}
        self.write('asg/lib/views/source_candidate_view.dart', '// runtime changed\n')
        self.configure(flutter=[planner.NATIVE_PURE_TEST])
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'Unchanged native consumer'):
                self.plan()

    def test_native_consumer_requires_exact_base_import_only_delta(self):
        import hashlib
        consumer = 'asg/test/source_candidate_view_test.dart'
        self.write(consumer, "import 'saved_candidate_recovery_controller_test.dart';\n")
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(consumer, "import 'saved_candidate_recovery_native_acceptance_test.dart';\n// extra change\n")
        self.write(planner.NATIVE_PURE_TEST)
        self.write(planner.NATIVE_PURE_FIXTURE)
        self.write('asg/test/saved_candidate_recovery_controller_retirement_test.dart')
        self.configure(flutter=[planner.NATIVE_PURE_TEST,
                                'asg/test/saved_candidate_recovery_controller_retirement_test.dart'])
        self.commit()
        pins = {consumer: hashlib.sha256((self.root / consumer).read_bytes()).hexdigest()}
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'exact import-only'):
                self.plan()

    def test_shared_fixture_missing_retirement_consumer_refuses(self):
        pins = self.prepare()
        self.configure(flutter=[planner.NATIVE_PURE_TEST])
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'explicit pure matching'):
                self.plan()

    def test_missing_pure_counterpart_refuses(self):
        pins = self.prepare()
        (self.root / planner.NATIVE_PURE_TEST).unlink()
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaises(planner.Refused):
                self.plan()

    def test_fixture_only_change_requires_both_consumers_without_native_paths(self):
        self.write(planner.NATIVE_PURE_FIXTURE)
        self.write(planner.NATIVE_PURE_TEST)
        retirement = 'asg/test/saved_candidate_recovery_controller_retirement_test.dart'
        self.write(retirement)
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(planner.NATIVE_PURE_FIXTURE, '// changed fixture\n')
        self.configure(flutter=[planner.NATIVE_PURE_TEST])
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'explicit pure matching'):
            self.plan()
        self.configure(flutter=[planner.NATIVE_PURE_TEST, retirement])
        self.commit()
        self.assertIn(retirement[4:], self.plan()['flutter_vm'])

    def test_unrelated_native_name_still_selected(self):
        self.write('asg/test/unrelated_native_test.dart')
        self.commit()
        self.assertIn('test/unrelated_native_test.dart', self.plan()['flutter_vm'])


class CandidateAcceptanceRoutingTests(Fixture):
    native = 'asg/test/source_candidate_native_acceptance_test.dart'

    def prepare_candidate(self):
        import hashlib
        self.write(self.native, '// preserved candidate native\n')
        self.write(planner.CANDIDATE_PURE_TEST)
        self.write(planner.CANDIDATE_RETIREMENT_TEST)
        self.write(planner.CANDIDATE_PURE_FIXTURE)
        self.configure(flutter=[planner.CANDIDATE_PURE_TEST,
                                planner.CANDIDATE_RETIREMENT_TEST])
        self.commit()
        return {self.native: hashlib.sha256((self.root / self.native).read_bytes()).hexdigest()}

    def test_exact_candidate_native_requires_candidate_pure_coverage(self):
        pins = self.prepare_candidate()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins), patch.object(
                planner, 'CANDIDATE_NATIVE_BYTES', pins):
            plan = self.plan()
        self.assertNotIn(self.native[4:], plan['flutter_vm'])
        self.assertIn(planner.CANDIDATE_PURE_TEST[4:], plan['flutter_vm'])
        self.assertIn(self.native[4:], plan['format'])

    def test_overlapping_importer_requires_both_original_groups(self):
        import hashlib
        consumer = 'asg/test/published_task_evidence_store_test.dart'
        self.write(consumer, "import 'source_candidate_controller_test.dart';\n")
        for path in (planner.CANDIDATE_PURE_TEST, planner.CANDIDATE_PURE_FIXTURE,
                     planner.NATIVE_PURE_TEST, planner.NATIVE_PURE_FIXTURE):
            self.write(path)
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(consumer, "import 'source_candidate_native_acceptance_test.dart';\n")
        self.configure(flutter=[planner.CANDIDATE_PURE_TEST])
        self.commit()
        pins = {consumer: hashlib.sha256((self.root / consumer).read_bytes()).hexdigest()}
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins), patch.object(
                planner, 'CANDIDATE_NATIVE_BYTES', pins), patch.object(
                planner, 'CANDIDATE_NATIVE_IMPORTERS', frozenset({consumer})), patch.object(
                planner, 'RECOVERY_NATIVE_PATHS', frozenset({consumer})):
            with self.assertRaisesRegex(planner.Refused, 'selected pure recovery'):
                self.plan()
            self.configure(flutter=[planner.CANDIDATE_PURE_TEST, planner.NATIVE_PURE_TEST])
            self.commit()
            plan = self.plan()
            self.assertIn(planner.NATIVE_PURE_TEST[4:], plan['flutter_vm'])
            self.assertIn(planner.CANDIDATE_PURE_TEST[4:], plan['flutter_vm'])
            self.assertNotIn(consumer[4:], plan['flutter_vm'])

    def test_initial_journal_requires_exact_pair_and_candidate_coverage(self):
        import hashlib
        path = planner.INITIAL_JOURNAL
        old, new = 'original fixture\n', 'explicit task fixture\n'
        for item in (planner.CANDIDATE_PURE_TEST, planner.CANDIDATE_PURE_FIXTURE):
            self.write(item)
        self.write(path, old)
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(path, new)
        self.commit()
        pins = {path: hashlib.sha256(new.encode()).hexdigest()}
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins), patch.object(
                planner, 'CANDIDATE_NATIVE_BYTES', pins), patch.object(
                planner, 'INITIAL_JOURNAL_BASE', hashlib.sha256(old.encode()).hexdigest()):
            with self.assertRaisesRegex(planner.Refused, 'selected pure recovery'):
                self.plan()
            self.configure(flutter=[planner.CANDIDATE_PURE_TEST])
            self.commit()
            plan = self.plan()
            self.assertIn(planner.CANDIDATE_PURE_TEST[4:], plan['flutter_vm'])
            self.assertIn(path[4:], plan['format'])
            with patch.object(planner, 'INITIAL_JOURNAL_BASE', '0' * 64):
                with self.assertRaisesRegex(planner.Refused, 'journal baseline'):
                    self.plan()
            self.write(path, new + '// unreviewed\n')
            self.commit()
            with self.assertRaisesRegex(planner.Refused, 'Native acceptance bytes'):
                self.plan()

    def test_candidate_approval_fixture_requires_exact_base_and_result(self):
        import hashlib
        baseline = self.prepare_candidate()[self.native]
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        changed = '// one withdrawal during publication\n'
        self.write(self.native, changed)
        self.commit()
        pins = {self.native: hashlib.sha256(changed.encode()).hexdigest()}
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins), patch.object(
                planner, 'CANDIDATE_NATIVE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'approval fixture baseline'):
                self.plan()
            with patch.object(planner, 'CANDIDATE_NATIVE_BASE', baseline):
                with self.assertRaisesRegex(planner.Refused, 'selected pure recovery'):
                    self.plan()
                self.configure(flutter=[planner.CANDIDATE_PURE_TEST])
                self.commit()
                plan = self.plan()
                self.assertNotIn(self.native[4:], plan['flutter_vm'])
                self.assertIn(self.native[4:], plan['format'])
                self.assertIn(planner.CANDIDATE_PURE_TEST[4:], plan['flutter_vm'])
                self.write(self.native, changed + '// different bytes\n')
                self.commit()
                with self.assertRaisesRegex(planner.Refused, 'bytes changed'):
                    self.plan()

    def test_changed_candidate_native_refuses(self):
        pins = self.prepare_candidate()
        self.write(self.native, '// altered native\n')
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins), patch.object(
                planner, 'CANDIDATE_NATIVE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'bytes changed'):
                self.plan()

    def test_candidate_fixture_only_requires_retirement(self):
        self.prepare_candidate()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(planner.CANDIDATE_PURE_FIXTURE, '// changed fixture\n')
        self.configure(flutter=[planner.CANDIDATE_PURE_TEST])
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'candidate fixture'):
            self.plan()



class ReviewAcceptanceRoutingTests(Fixture):
    coverage = (planner.REVIEW_PURE_TEST, planner.REVIEW_RETIREMENT_TEST,
                planner.CANDIDATE_PURE_TEST, planner.CANDIDATE_RETIREMENT_TEST,
                planner.NATIVE_PURE_TEST,
                'asg/test/saved_candidate_recovery_controller_retirement_test.dart')

    def test_candidate_view_split_preserves_native_and_runs_widget(self):
        import hashlib
        view, native = planner.CANDIDATE_VIEW_TEST, planner.CANDIDATE_VIEW_NATIVE
        original = "import 'saved_candidate_recovery_native_acceptance_test.dart';\n"
        self.write(view, original)
        for path in self.coverage + (planner.CANDIDATE_PURE_FIXTURE, planner.NATIVE_PURE_FIXTURE):
            self.write(path)
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(native, original)
        self.write(view, '// pure widget coverage\n')
        self.configure(flutter=list(self.coverage))
        self.commit()
        pins = {native: hashlib.sha256(original.encode()).hexdigest()}
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            plan = self.plan()
            self.assertIn(view[4:], plan['flutter_vm'])
            self.assertIn(native[4:], plan['format'])
            self.assertNotIn(native[4:], plan['flutter_vm'])
            for missing in (planner.CANDIDATE_PURE_TEST, planner.NATIVE_PURE_TEST):
                self.configure(flutter=[p for p in self.coverage if p != missing])
                self.commit()
                with self.assertRaisesRegex(planner.Refused, 'selected pure recovery'):
                    self.plan()
            self.configure(flutter=list(self.coverage))
            self.write(native, original + '// changed\n')
            self.commit()
            with self.assertRaisesRegex(planner.Refused, 'exact native suite move'):
                self.plan()
            self.write(native, original)
            self.commit()
            with patch.dict(pins, {native: '0' * 64}):
                with self.assertRaisesRegex(planner.Refused, 'bytes changed'):
                    self.plan()

    def prepare_review(self, consumer=False):
        import hashlib
        for path in self.coverage + (planner.REVIEW_PURE_FIXTURE,
                                     planner.CANDIDATE_PURE_FIXTURE,
                                     planner.NATIVE_PURE_FIXTURE):
            self.write(path)
        target = ('asg/test/native_request_task_confirmation_test.dart'
                  if consumer else planner.REVIEW_NATIVE)
        if consumer:
            self.write(target, "import 'source_review_controller_test.dart';\n")
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(target, "import 'source_review_native_acceptance_test.dart';\n"
                   if consumer else '// preserved review acceptance\n')
        self.configure(flutter=list(self.coverage))
        self.commit()
        pins = {target: hashlib.sha256((self.root / target).read_bytes()).hexdigest()}
        patcher = patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins)
        patcher.start()
        self.addCleanup(patcher.stop)
        return target

    def test_review_native_keeps_format_and_selects_all_pure_groups(self):
        target = self.prepare_review()
        plan = self.plan()
        self.assertNotIn(target[4:], plan['flutter_vm'])
        self.assertIn(target[4:], plan['format'])
        for path in self.coverage:
            self.assertIn(path[4:], plan['flutter_vm'])

    def test_review_fixture_update_requires_reviewed_baseline_and_result(self):
        import hashlib
        path = self.prepare_review()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        baseline = hashlib.sha256((self.root / path).read_bytes()).hexdigest()
        self.write(path, '// wait for source capture before disposal\n')
        self.configure(flutter=list(reversed(self.coverage)))
        self.commit()
        current = hashlib.sha256((self.root / path).read_bytes()).hexdigest()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', {path: current}):
            with self.assertRaisesRegex(planner.Refused, 'source review fixture baseline'):
                self.plan()
            with patch.object(planner, 'REVIEW_NATIVE_BASE', baseline):
                plan = self.plan()
                self.assertIn(path[4:], plan['format'])
                self.assertNotIn(path[4:], plan['flutter_vm'])
                for selected in self.coverage:
                    self.assertIn(selected[4:], plan['flutter_vm'])
                self.write(path, '// different native test\n')
                self.commit()
                with self.assertRaisesRegex(planner.Refused, 'bytes changed'):
                    self.plan()

    def test_review_native_missing_candidate_or_recovery_group_refuses(self):
        self.prepare_review()
        for missing in (planner.CANDIDATE_PURE_TEST, planner.NATIVE_PURE_TEST):
            self.configure(flutter=[p for p in self.coverage if p != missing])
            self.commit()
            with self.assertRaisesRegex(planner.Refused, 'selected pure recovery'):
                self.plan()

    def test_review_native_altered_bytes_and_explicit_selection_refuse(self):
        target = self.prepare_review()
        self.configure(flutter=list(self.coverage) + [target])
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'manual full'):
            self.plan()
        self.configure(flutter=list(self.coverage))
        self.write(target, '// altered native\n')
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'bytes changed'):
            self.plan()

    def test_review_consumer_exact_migration_retains_union_and_refuses_extra_delta(self):
        target = self.prepare_review(consumer=True)
        self.assertNotIn(target[4:], self.plan()['flutter_vm'])
        self.write(target, "import 'source_review_native_acceptance_test.dart';\n// extra\n")
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'exact import-only'):
            self.plan()

    def test_unchanged_review_native_consumer_cannot_be_silently_omitted(self):
        target = self.prepare_review(consumer=True)
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('asg/lib/services/native_request_task_confirmation.dart')
        self.configure(flutter=list(self.coverage))
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'Unchanged native consumer'):
            self.plan()

    def test_review_fixture_only_change_requires_retirement_consumer(self):
        self.prepare_review()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(planner.REVIEW_PURE_FIXTURE, '// changed fixture\n')
        self.configure(flutter=[planner.REVIEW_PURE_TEST])
        self.commit()
        with self.assertRaisesRegex(planner.Refused, 'review fixture'):
            self.plan()
        self.configure(flutter=[planner.REVIEW_PURE_TEST, planner.REVIEW_RETIREMENT_TEST])
        self.commit()
        self.assertIn(planner.REVIEW_PURE_TEST[4:], self.plan()['flutter_vm'])


class RepairStoreRoutingTests(Fixture):
    source = 'asg/lib/services/repair_attempt_store.dart'
    native = 'asg/test/repair_attempt_store_test.dart'
    pure = ('asg/test/repair_attempt_duplicate_json_test.dart',
            'asg/test/model_request_provenance_test.dart')

    def prepare(self):
        import hashlib
        self.write(self.source)
        self.write(self.native, '// retained native acceptance\n')
        for path in self.pure:
            self.write(path)
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(self.source, '// changed repair store\n')
        self.configure(flutter=list(self.pure))
        self.commit()
        return {self.native: hashlib.sha256((self.root / self.native).read_bytes()).hexdigest()}

    def test_exact_repair_store_routes_only_to_required_pure_tests(self):
        pins = self.prepare()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            plan = self.plan()
        self.assertEqual(plan['flutter_vm'], sorted(p[4:] for p in self.pure))
        self.assertIn(self.native[4:], plan['format'])
        self.assertNotIn(self.native[4:], plan['browser'])
        self.assertTrue(planner.POLICY_TESTS <= set(plan['python']))

    def test_either_missing_pure_test_refuses(self):
        pins = self.prepare()
        for missing in self.pure:
            with self.subTest(missing=missing):
                self.configure(flutter=[p for p in self.pure if p != missing])
                self.commit()
                with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
                    with self.assertRaises(planner.Refused):
                        self.plan()

    def test_explicit_native_vm_or_browser_refuses(self):
        pins = self.prepare()
        for group in ('flutter', 'browser'):
            with self.subTest(group=group):
                groups = {'flutter': list(self.pure)}
                groups.setdefault(group, []).append(self.native)
                self.configure(**groups)
                self.commit()
                with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
                    with self.assertRaisesRegex(planner.Refused, 'manual full'):
                        self.plan()

    def test_changed_or_deleted_native_refuses(self):
        pins = self.prepare()
        self.write(self.native, '// altered native\n')
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaises(planner.Refused):
                self.plan()
        (self.root / self.native).unlink()
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaises(planner.Refused):
                self.plan()

    def test_native_hash_mismatch_refuses(self):
        self.prepare()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', {self.native: '0' * 64}):
            with self.assertRaises(planner.Refused):
                self.plan()

    def test_missing_or_symlink_pure_test_refuses(self):
        pins = self.prepare()
        target = self.root / self.pure[0]
        target.unlink()
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaises(planner.Refused):
                self.plan()
        target.symlink_to(self.root / self.pure[1])
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaises(planner.Refused):
                self.plan()

    def test_other_native_consumer_is_not_exempted(self):
        import hashlib
        pins = self.prepare()
        other_source = 'asg/lib/services/other_store.dart'
        other_native = 'asg/test/other_store_test.dart'
        self.write(other_source)
        self.write(other_native, '// another retained native consumer\n')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        pins[other_native] = hashlib.sha256((self.root / other_native).read_bytes()).hexdigest()
        self.write(self.source, '// second repair change\n')
        self.write(other_source, '// unrelated runtime change\n')
        self.configure(flutter=list(reversed(self.pure)))
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'Unchanged native consumer'):
                self.plan()

    def test_new_source_does_not_qualify_for_modified_source_route(self):
        pins = self.prepare()
        self.git('rm', self.source)
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()
        self.write(self.source)
        self.configure(flutter=list(reversed(self.pure)))
        self.commit()
        with patch.object(planner, 'NATIVE_ACCEPTANCE_BYTES', pins):
            with self.assertRaisesRegex(planner.Refused, 'Unchanged native consumer'):
                self.plan()


class SelectedRepairHistoryRoutingTests(RepairStoreRoutingTests):
    source = 'asg/lib/services/selected_repair_request_store.dart'
    native = 'asg/test/selected_repair_request_store_test.dart'
    pure = ('asg/test/selected_repair_history_duplicate_json_test.dart',
            'asg/test/selected_repair_request_test.dart')


if __name__ == '__main__':
    unittest.main()
