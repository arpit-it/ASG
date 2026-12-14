# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import native_linked_history_restart as fixture


class RestartTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='asg-linked-history-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.report = self.root / 'launch-1.json'
        self.nonce = 'a' * 32

    def value(self, launch=1):
        return dict(version=1, bundle=fixture.BUNDLE, mode='linked-history',
                    nonce=self.nonce, launch=launch, pid=100 + launch,
                    mapSha256='a' * 64, historySha256='b' * 64, records=5,
                    historicalOnly=True, currentAuthority=False, workerCalls=0,
                    physicalContextVerified=False)

    def test_strict_report_and_duplicate_refusal(self):
        for key, value in [('workerCalls', 1), ('currentAuthority', True),
                           ('physicalContextVerified', True), ('historicalOnly', False),
                           ('launch', True), ('records', True), ('pid', 1), ('nonce', 'foreign'),
                           ('mapSha256', 'not a hash'), ('extra', None)]:
            data = self.value()
            data[key] = value
            self.report.write_text(json.dumps(data))
            with self.assertRaises(ValueError):
                fixture.read_report(self.report, self.nonce, 1)
        self.report.write_text('{"version":1,"version":1}')
        with self.assertRaises(ValueError):
            fixture.read_report(self.report, self.nonce, 1)
        self.report.write_text('x' * 4097)
        with self.assertRaises(ValueError):
            fixture.read_report(self.report, self.nonce, 1)

    def test_linked_report_refused(self):
        actual = self.root / 'actual'
        actual.write_text(json.dumps(self.value()))
        self.report.symlink_to(actual)
        with self.assertRaises(ValueError):
            fixture.read_report(self.report, self.nonce, 1)

    def run_mock(self, mutation=None):
        launches = []
        def launch(command, **kwargs):
            self.assertEqual(kwargs['timeout'], 30)
            self.assertTrue(kwargs['capture_output'])
            self.assertEqual(command, ['/owned/app'])
            challenge = json.loads((self.root / 'challenge.json').read_text())
            number = challenge['launch']
            value = self.value(number)
            value['nonce'] = challenge['nonce']
            if mutation:
                mutation(number, value)
            (self.root / f'launch-{number}.json').write_text(json.dumps(value))
            launches.append(number)
            return mock.Mock(returncode=0)
        return launches, launch

    def test_separate_processes_same_bytes_and_live_handle_bounds(self):
        launches, launch = self.run_mock()
        with mock.patch.object(fixture.sys, 'platform', 'darwin'), \
                mock.patch.object(fixture.tempfile, 'mkdtemp', return_value=str(self.root)), \
                mock.patch.object(fixture, 'inspect_bundle', return_value=(Path('/owned/app'), 'c' * 64)), \
                mock.patch.object(fixture.subprocess, 'run', side_effect=launch):
            result = fixture.run_probe('/owned/bundle')
        self.assertEqual(launches, [1, 2])
        self.assertFalse(result['nativeAnalysisVerified'])
        self.assertTrue(result['suppliedHistoricalFixture'])

    def test_changed_history_or_reused_process_refused(self):
        for key, value in [('historySha256', 'c' * 64), ('mapSha256', 'c' * 64), ('pid', 101)]:
            for old in self.root.iterdir():
                old.unlink()
            _, launch = self.run_mock(lambda number, data: data.update({key: value}) if number == 2 else None)
            with mock.patch.object(fixture.sys, 'platform', 'darwin'), \
                    mock.patch.object(fixture.tempfile, 'mkdtemp', return_value=str(self.root)), \
                    mock.patch.object(fixture, 'inspect_bundle', return_value=(Path('/owned/app'), 'c' * 64)), \
                    mock.patch.object(fixture.subprocess, 'run', side_effect=launch):
                with self.assertRaises(ValueError):
                    fixture.run_probe('/owned/bundle')

    def test_changed_binary_refused_before_second_launch(self):
        launches, launch = self.run_mock()
        with mock.patch.object(fixture.sys, 'platform', 'darwin'), \
                mock.patch.object(fixture.tempfile, 'mkdtemp', return_value=str(self.root)), \
                mock.patch.object(fixture, 'inspect_bundle', side_effect=[(Path('/owned/app'), 'a'), (Path('/owned/app'), 'a'), (Path('/owned/app'), 'b')]), \
                mock.patch.object(fixture.subprocess, 'run', side_effect=launch):
            with self.assertRaises(ValueError):
                fixture.run_probe('/owned/bundle')
        self.assertEqual(launches, [1])

    def test_failed_or_timed_out_owned_launch_never_restarts(self):
        for outcome in [mock.Mock(returncode=2), fixture.subprocess.TimeoutExpired('/owned/app', 30)]:
            for old in self.root.iterdir():
                old.unlink()
            with mock.patch.object(fixture.sys, 'platform', 'darwin'), \
                    mock.patch.object(fixture.tempfile, 'mkdtemp', return_value=str(self.root)), \
                    mock.patch.object(fixture, 'inspect_bundle', return_value=(Path('/owned/app'), 'c' * 64)), \
                    mock.patch.object(fixture.subprocess, 'run', side_effect=[outcome]) as launch:
                with self.assertRaises((ValueError, fixture.subprocess.TimeoutExpired)):
                    fixture.run_probe('/owned/bundle')
                self.assertEqual(launch.call_count, 1)

    def test_non_mac_and_failed_bundle_inspection_never_launch(self):
        with mock.patch.object(fixture.sys, 'platform', 'linux'), mock.patch.object(fixture.subprocess, 'run') as launch:
            with self.assertRaises(ValueError):
                fixture.run_probe('/unknown')
            launch.assert_not_called()
        with mock.patch.object(fixture.sys, 'platform', 'darwin'), mock.patch.object(fixture, 'inspect_bundle', side_effect=ValueError()), mock.patch.object(fixture.subprocess, 'run') as launch:
            with self.assertRaises(ValueError):
                fixture.run_probe('/unknown')
            launch.assert_not_called()


if __name__ == '__main__':
    unittest.main()
