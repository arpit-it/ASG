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


if __name__ == '__main__':
    unittest.main()
