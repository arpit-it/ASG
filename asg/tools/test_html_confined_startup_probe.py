# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import os
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import html_confined_startup_probe as probe
import html_native_host_probe as native
import copy
import hashlib


class ConfinedStartupProbeTest(unittest.TestCase):
    def test_private_environment_drops_inherited_credentials(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {'SECRET_TOKEN': 'canary'}):
            environment, policy, arguments = probe.configuration(Path(directory))
            self.assertNotIn('SECRET_TOKEN', environment)
            self.assertEqual(environment['TMPDIR'], environment['MAC_CHROMIUM_TMPDIR'])
            self.assertTrue(Path(environment['TMPDIR']).is_absolute())
            self.assertNotIn('(allow network', policy)
            self.assertIn('SYS_setsid SYS_setpgid SYS_posix_spawn', policy)
            self.assertTrue(arguments[-1].startswith('data:text/html,'))
            self.assertNotIn('--no-sandbox', arguments)

    def test_explicit_opt_in_required_and_arbitrary_source_rejected(self):
        for arguments in ([], ['--synthetic-fixture', '--source', 'evil']):
            result = subprocess.run([sys.executable, probe.__file__, *arguments], capture_output=True)
            self.assertEqual(result.returncode, 2)
            self.assertEqual(result.stdout, b'')

    def test_marker_requires_complete_successful_unchanged_binary(self):
        for exit_code, incomplete, expected in ((0, False, 'fixed_document_observed'),
                                                (21, False, 'startup_refused'),
                                                (0, True, 'startup_refused')):
            with self.subTest(exit_code=exit_code, incomplete=incomplete), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                result = {'exitCode': exit_code, 'output': probe.MARKER,
                          'cancelled': False, 'timedOut': False,
                          'outputLimitExceeded': False, 'outputIncomplete': incomplete}
                with patch.object(probe.sys, 'platform', 'darwin'), \
                        patch.object(Path, 'is_file', return_value=True), \
                        patch.object(Path, 'read_bytes', return_value=b'fixed-binary'), \
                        patch.object(probe.tempfile, 'mkdtemp', return_value=directory), \
                        patch.object(probe, 'run', return_value=result) as launch:
                    report = probe.probe()
                self.assertEqual(report['status'], expected)
                self.assertFalse(report['interactiveExecutionAuthorized'])
                self.assertNotIn('output', report)
                self.assertEqual((root / 'result.json').stat().st_mode & 0o777, 0o600)
                self.assertEqual(launch.call_args.args[0], '/usr/bin/sandbox-exec')
                self.assertEqual(launch.call_args.args[3], 10)

    def test_raw_failure_is_not_printed(self):
        with patch.object(sys, 'argv', ['probe', '--synthetic-fixture']), \
                patch.object(probe, 'probe', side_effect=RuntimeError('/private/secret canary')), \
                patch('sys.stdout', new_callable=io.StringIO) as output:
            self.assertEqual(probe.main(), 1)
        report = json.loads(output.getvalue())
        self.assertEqual(report['status'], 'probe_failed_ownership_requires_inspection')
        self.assertNotIn('canary', output.getvalue())
        self.assertFalse(report['interactiveExecutionAuthorized'])

    def test_unavailable_platform_never_launches(self):
        with patch.object(probe.sys, 'platform', 'unsupported'), patch.object(probe, 'run') as launch:
            self.assertEqual(probe.probe()['status'], 'unavailable')
            launch.assert_not_called()


class NativeHostProbeTest(unittest.TestCase):
    def test_no_source_command_policy_or_target_arguments(self):
        for args in ([], ['--synthetic-fixture', '--source', 'private'],
                     ['--synthetic-fixture', '--case', 'unknown'],
                     ['--synthetic-fixture', '--url', 'https://example.invalid']):
            result = subprocess.run([sys.executable, native.__file__, *args], capture_output=True)
            self.assertEqual(result.returncode, 2)
            self.assertEqual(result.stdout, b'')

    def test_packaged_source_matches_reviewed_identity(self):
        self.assertEqual(native.digest(native.SOURCE), native.SOURCE_SHA256)

    def test_policy_delegates_only_exact_private_root_read_class(self):
        with tempfile.TemporaryDirectory(prefix='asg-native-html-') as name:
            root = Path(name).resolve()
            with patch.object(native, 'ROOT_PARENT', root.parent), patch.dict(os.environ, {'SECRET_TOKEN': 'private'}):
                environment, policy = native.configuration(root)
            self.assertNotIn('SECRET_TOKEN', environment)
            grant = [line for line in policy.splitlines() if 'file-issue-extension' in line]
            self.assertEqual(len(grant), 1)
            self.assertIn('(literal ' + json.dumps(str(root)) + ')', grant[0])
            self.assertNotIn('subpath', grant[0])
            self.assertNotIn('read-write', grant[0])
            self.assertNotIn('(allow network', policy)
            self.assertIn('SYS_setsid SYS_setpgid SYS_posix_spawn', policy)
            root.chmod(0o755)
            with patch.object(native, 'ROOT_PARENT', root.parent), self.assertRaises(ValueError):
                native.configuration(root)
            root.chmod(0o700)

    def test_alias_wrong_parent_and_prefix_refuse(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name).resolve()
            with self.assertRaises(ValueError):
                native.configuration(root)
            link = root / 'alias'
            link.symlink_to(root, target_is_directory=True)
            with self.assertRaises(ValueError):
                native.configuration(link)

    def test_bound_reads_reject_links_hardlinks_and_oversize(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            item = native.write(root, 'fixed', 'fixed')
            self.assertEqual(native.digest(item), hashlib.sha256(b'fixed').hexdigest())
            link = root / 'alias'
            link.symlink_to(item)
            with self.assertRaises(OSError):
                native.digest(link)
            os.link(item, root / 'hard')
            with self.assertRaises(ValueError):
                native.digest(item)
            (root / 'hard').unlink()
            with patch.object(native, 'MAX_FILE_BYTES', 4), self.assertRaises(ValueError):
                native.digest(item)
            for invalid in ('../escape', '/absolute', '.', ''):
                with self.assertRaises(ValueError):
                    native.write(root, invalid, 'fixed')

    def test_substituted_resource_refuses_before_launch_and_after_completion(self):
        with tempfile.TemporaryDirectory(prefix='asg-native-html-') as name:
            root = Path(name).resolve()
            item = native.write(root, 'fixed', 'before')
            expected = {item: native.digest(item)}
            item.write_text('after')
            with patch.object(native, 'ROOT_PARENT', root.parent), patch.object(native, 'run') as launch:
                with self.assertRaises(ValueError):
                    native.execute(root, item, item, {}, 'assets', item, expected)
                launch.assert_not_called()
            expected = {item: native.digest(item)}
            def changed(*args, **kwargs):
                item.write_text('substituted')
                return {'exitCode': 0, 'cancelled': False, 'timedOut': False,
                        'outputLimitExceeded': False, 'output': 'OBSERVATION=fixed-assets-ok'}
            with patch.object(native, 'ROOT_PARENT', root.parent), patch.object(native, 'run', side_effect=changed):
                result = native.execute(root, item, item, {}, 'assets', item, expected)
            self.assertFalse(result['complete'])
            self.assertFalse(result['identityUnchanged'])

    def test_missing_platform_or_changed_source_never_compiles(self):
        with patch.object(native.sys, 'platform', 'other'), patch.object(native, 'run') as launch:
            self.assertEqual(native.probe('assets')['status'], 'unavailable')
            launch.assert_not_called()
        with patch.object(native.sys, 'platform', 'darwin'), patch.object(Path, 'is_file', return_value=True), patch.object(native, 'read_fixed', return_value=b'changed'), patch.object(native, 'run') as launch:
            with self.assertRaises(ValueError):
                native.probe('assets')
            launch.assert_not_called()

    def test_compile_input_mutation_never_reaches_native_execution(self):
        with tempfile.TemporaryDirectory() as directory:
            parent = Path(directory).resolve()
            def altered(*args, **kwargs):
                root = Path(args[2])
                native.write(root, 'fixture', 'fixed-binary')
                (root / 'policy.sb').write_text('changed-policy')
                return {'exitCode': 0, 'cancelled': False, 'timedOut': False,
                        'outputLimitExceeded': False, 'output': ''}
            with patch.object(native.sys, 'platform', 'darwin'), patch.object(native, 'ROOT_PARENT', parent), patch.object(Path, 'is_file', return_value=True), patch.object(native, 'run', side_effect=altered) as launch:
                with self.assertRaises(ValueError):
                    native.probe('assets')
                self.assertEqual(launch.call_count, 1)

    def test_cancelled_network_case_does_not_dispatch_later_cases(self):
        with tempfile.TemporaryDirectory() as directory:
            def compiled(*args, **kwargs):
                native.write(Path(args[2]), 'fixture', 'fixed-binary')
                return {'exitCode': 0, 'cancelled': False, 'timedOut': False,
                        'outputLimitExceeded': False, 'output': ''}
            cancelled = {'complete': False, 'observations': [], 'errors': [],
                         'networkDeadline': False, 'result': {'cancelled': True}}
            with patch.object(native.sys, 'platform', 'darwin'), patch.object(native, 'ROOT_PARENT', Path(directory).resolve()), patch.object(Path, 'is_file', return_value=True), patch.object(native, 'run', side_effect=compiled), patch.object(native, 'Canary') as server, patch.object(native.urllib.request, 'build_opener') as opener, patch.object(native, 'execute', return_value=cancelled) as execute:
                canary = server.return_value.__enter__.return_value
                canary.hits = []
                canary.overflow = False
                canary.url.return_value = 'http://127.0.0.1:1/fixed'
                opener.return_value.open.return_value.__enter__.return_value.read.return_value = b'fixed-canary-response'
                report = native.probe('network')
            self.assertEqual(list(report['cases']), ['network-fetch'])
            self.assertEqual(execute.call_count, 1)
            self.assertEqual(report['status'], 'fixture_refused')
            self.assertFalse(report['interactiveExecutionAuthorized'])

    def test_success_requires_complete_case_sets_and_positive_controls(self):
        asset = {'complete': True, 'observations': ['fixed-assets-ok']}
        self.assertTrue(native.accepted({'assets': asset}))
        self.assertFalse(native.accepted({'unknown': asset}))
        negative = {'complete': True, 'observations': [], 'errors': [('WebKitInternal', '0')], 'positiveSupervisorRead': True}
        self.assertFalse(native.accepted({'file-refusal': negative}))
        self.assertTrue(native.accepted({'assets': asset, 'file-refusal': negative}))
        network = {'network-' + key: {'complete': True, 'positiveSupervisorCanary': True,
                   'observations': [key], 'networkDeadline': True, 'canaryRequests': [],
                   'canaryOverflow': False} for key in ('fetch', 'image', 'websocket', 'navigation')}
        self.assertTrue(native.accepted(network))
        for field, value in [('complete', False), ('positiveSupervisorCanary', False),
                             ('observations', []), ('observations', ['fetch', 'fetch']),
                             ('networkDeadline', False), ('canaryRequests', ['fetch']),
                             ('canaryOverflow', True)]:
            bad = copy.deepcopy(network)
            bad['network-fetch'][field] = value
            self.assertFalse(native.accepted(bad), field)
        self.assertFalse(native.accepted({'network-fetch': network['network-fetch']}))
        stall = {'complete': True, 'finiteStallEntered': True, 'parentStallDeadline': True, 'elapsedSeconds': 1.5}
        self.assertTrue(native.accepted({'finite-stall': stall}))
        self.assertFalse(native.accepted({'finite-stall': {**stall, 'fallbackDeadline': True}}))
        self.assertFalse(native.accepted({'finite-stall': {**stall, 'elapsedSeconds': 4.1}}))
        self.assertFalse(native.accepted({'finite-stall': {**stall, 'elapsedSeconds': float('nan')}}))

    def test_incomplete_exit_cannot_be_an_observation(self):
        good = {'exitCode': 0, 'cancelled': False, 'timedOut': False, 'outputLimitExceeded': False}
        self.assertTrue(native.complete(good))
        for key, value in [('exitCode', False), ('exitCode', 1), ('cancelled', True),
                           ('timedOut', True), ('outputLimitExceeded', True), ('outputIncomplete', True)]:
            self.assertFalse(native.complete({**good, key: value}))

    def test_exception_never_discloses_private_failure(self):
        with patch.object(sys, 'argv', ['probe', '--synthetic-fixture']), patch.object(native, 'probe', side_effect=RuntimeError('/private/secret')), patch('sys.stdout', new_callable=io.StringIO) as output:
            self.assertEqual(native.main(), 1)
        self.assertNotIn('/private/secret', output.getvalue())
        self.assertFalse(json.loads(output.getvalue())['interactiveExecutionAuthorized'])


if __name__ == '__main__':
    unittest.main()
