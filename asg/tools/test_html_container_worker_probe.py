# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
import io
import subprocess
import sys
import unittest
from unittest.mock import Mock, patch

import html_container_worker_probe as p

ID = 'a' * 64
NONCE = 'b' * 32


def container():
    return {'Id': ID, 'Image': p.DIGEST,
            'Config': {'Labels': {p.LABEL: NONCE}, 'User': '1000:1000',
                       'Entrypoint': ['/usr/bin/node'], 'Cmd': ['-e', p.SCRIPT],
                       'WorkingDir': '/tmp', 'StopSignal': 'SIGTERM', 'OpenStdin': False, 'Tty': False},
            'HostConfig': {'NetworkMode': 'none', 'IpcMode': 'none', 'ReadonlyRootfs': True,
                           'Init': True, 'Privileged': False,
                           'RestartPolicy': {'Name': 'no', 'MaximumRetryCount': 0}, 'AutoRemove': False, 'PidMode': '', 'UTSMode': '',
                           'CapDrop': ['ALL'], 'CapAdd': None,
                           'SecurityOpt': ['no-new-privileges=true'],
                           'Memory': p.MEMORY, 'MemorySwap': p.MEMORY,
                           'NanoCpus': 500000000, 'PidsLimit': 32,
                           'Tmpfs': {'/tmp': p.TMPFS}, 'Binds': None,
                           'Devices': [], 'DeviceRequests': None, 'VolumesFrom': None,
                           'Ulimits': [{'Name': 'nofile', 'Soft': 64, 'Hard': 64},
                                       {'Name': 'core', 'Soft': 0, 'Hard': 0},
                                       {'Name': 'msgqueue', 'Soft': 0, 'Hard': 0}],
                           'LogConfig': {'Type': 'json-file',
                                         'Config': {'max-size': '64k', 'max-file': '1'}}},
            'Mounts': [], 'State': {'Running': False, 'Status': 'created', 'Pid': 0}}


class Daemon:
    def __init__(self):
        self.calls, self.value = [], container()
        self.malformed_id = self.changed_label = self.stop_fails = False
        self.nonlocal_host = self.missing_seccomp = self.start_timeout = False
        self.bad_ready = self.removal_unconfirmed = self.early_exit = False
        self.prior_probe = self.foreign_on_logs = False

    def __call__(self, argv):
        args = argv[3:] if len(argv) > 1 and argv[1] == '--host' else argv[1:]
        self.calls.append(args)
        if args[:2] == ['context', 'inspect']:
            return json.dumps('ssh://remote' if self.nonlocal_host else 'unix:///local.sock')
        if args[0] == 'version':
            return json.dumps({'Os': 'linux', 'Arch': 'arm64', 'Version': 'supplied'})
        if args[0] == 'info':
            return json.dumps([] if self.missing_seccomp else ['name=seccomp,profile=builtin'])
        if args[:2] == ['image', 'inspect']:
            return json.dumps([{'Id': p.DIGEST, 'Os': 'linux', 'Architecture': 'arm64',
                                'RepoDigests': [p.IMAGE]}])
        if args[0] == 'create':
            return 'ambiguous' if self.malformed_id else ID
        if args[:2] == ['container', 'inspect']:
            if self.changed_label:
                self.value['Config']['Labels'][p.LABEL] = 'foreign'
            return json.dumps([self.value])
        if args[0] == 'start':
            self.value['State'] = {'Running': True, 'Status': 'running', 'Pid': 123}
            if self.start_timeout:
                raise p.Refused('cli-deadline')
            return ID
        if args[0] == 'logs':
            if self.foreign_on_logs:
                self.value['Config']['Labels'][p.LABEL] = 'foreign'
            if self.early_exit:
                self.value['State'] = {'Running': False, 'Status': 'exited', 'Pid': 0, 'ExitCode': 0}
            return 'private malformed content' if self.bad_ready else json.dumps(
                {'kind': 'ASG_INERT_READY', 'child': 2})
        if args[0] == 'stop':
            if self.stop_fails:
                raise p.Refused('cli-failed')
            self.value['State'] = {'Running': False, 'Status': 'exited', 'Pid': 0, 'ExitCode': 137}
            return ID
        if args[0] == 'rm':
            return ID
        if args[:2] == ['container', 'ls']:
            if 'label=' + p.LABEL in args:
                return ID if self.prior_probe else ''
            return ID if self.removal_unconfirmed else ''
        raise AssertionError('Unexpected Docker operation')


class DaemonJsonDepthTests(unittest.TestCase):
    raw = '[' * 30000 + '0' + ']' * 30000

    def test_bounded_deep_json_refuses_privately_and_valid_retry_decodes(self):
        self.assertLess(len(self.raw.encode()), 65536)
        with self.assertRaisesRegex(p.Refused, '^invalid-daemon-json$'):
            p.decoded(self.raw)
        self.assertEqual(p.decoded('{"Version":"valid"}'), {'Version': 'valid'})

    def test_deep_version_refuses_before_create_and_valid_retry_preflights(self):
        daemon = Daemon()
        def run(argv):
            if 'version' in argv:
                daemon.calls.append(['version'])
                return self.raw
            return daemon(argv)
        with self.assertRaisesRegex(p.Refused, '^invalid-daemon-json$'):
            p.Probe('/fixture-docker', run=run).preflight()
        self.assertFalse(any(x[0] == 'create' for x in daemon.calls))
        self.assertTrue(p.Probe('/fixture-docker', run=Daemon()).preflight()['eligible'])

    def test_cli_deep_version_has_structured_private_refusal(self):
        daemon = Daemon()
        original = p.Probe
        def run(argv):
            if 'version' in argv:
                return self.raw
            return daemon(argv)
        with patch.object(p.shutil, 'which', return_value='/fixture-docker'), \
                patch.object(p, 'Probe', side_effect=lambda docker: original(docker, run=run)), \
                patch('sys.stdout', new_callable=io.StringIO) as output:
            self.assertEqual(p.main([]), 1)
        value = json.loads(output.getvalue())
        self.assertEqual(value['failure'], 'preflight-refused')
        self.assertFalse(value['executed'])
        self.assertNotIn(self.raw, output.getvalue())
        self.assertFalse(any(x[0] == 'create' for x in daemon.calls))


class ProbeTests(unittest.TestCase):
    def run_probe(self, daemon):
        with patch.object(p.secrets, 'token_hex', return_value=NONCE):
            return p.Probe('/docker', run=daemon).execute()

    def test_plan_cannot_pull_mount_credentials_or_weaken_security(self):
        args = p.create_arguments(NONCE)
        for required in ['--pull=never', '--read-only', '--init', 'none', 'ALL',
                         'no-new-privileges=true', '1000:1000', p.IMAGE, p.SCRIPT]:
            self.assertIn(required, args)
        for forbidden in ['--privileged', '--volume', '--mount', '--env', '--env-file',
                          '--pid', '--device', 'seccomp=unconfined', '--no-sandbox']:
            self.assertNotIn(forbidden, args)
        with self.assertRaises(p.Refused):
            p.create_arguments('../foreign')

    def test_success_checks_identity_before_stop_and_removal(self):
        daemon = Daemon()
        result = self.run_probe(daemon)
        self.assertTrue(result['passed'])
        self.assertEqual(result['observed_exit_code'], 137)
        operations = [c[0] for c in daemon.calls]
        self.assertLess(operations.index('stop'), operations.index('rm'))
        for i, call in enumerate(daemon.calls):
            if call[0] in ('start', 'stop', 'rm'):
                self.assertEqual(daemon.calls[i - 1][:2], ['container', 'inspect'])

    def test_changed_identity_or_malformed_create_never_stops_unknown_object(self):
        for field in ('malformed_id', 'changed_label'):
            daemon = Daemon()
            setattr(daemon, field, True)
            result = self.run_probe(daemon)
            self.assertFalse(result['passed'])
            self.assertEqual(result['cleanup'], 'unknown')
            self.assertFalse(any(c[0] in ('start', 'stop', 'rm') for c in daemon.calls))

    def test_local_endpoint_and_default_seccomp_are_preconditions(self):
        for field in ('nonlocal_host', 'missing_seccomp'):
            daemon = Daemon()
            setattr(daemon, field, True)
            with self.assertRaises(p.Refused):
                self.run_probe(daemon)
            self.assertFalse(any(c[0] == 'create' for c in daemon.calls))

    def test_all_observed_policy_dimensions_fail_closed(self):
        changes = [('Config', 'User', '0'), ('Config', 'Cmd', ['untrusted']),
                   ('HostConfig', 'Privileged', True), ('HostConfig', 'NetworkMode', 'host'),
                   ('HostConfig', 'SecurityOpt', ['seccomp=unconfined']),
                   ('HostConfig', 'Memory', 0), ('HostConfig', 'PidsLimit', 0),
                   ('HostConfig', 'NanoCpus', 0), ('HostConfig', 'ReadonlyRootfs', False),
                   ('HostConfig', 'Binds', ['/private:/host']), ('HostConfig', 'Tmpfs', {}),
                   ('HostConfig', 'LogConfig', {}), ('HostConfig', 'Ulimits', []),
                   ('HostConfig', 'CapAdd', ['SYS_ADMIN']),
                   ('HostConfig', 'RestartPolicy', {'Name': 'always', 'MaximumRetryCount': 0}),
                   ('Config', 'StopSignal', 'SIGKILL'), ('HostConfig', 'Init', False)]
        for section, key, value in changes:
            with self.subTest(section=section, key=key):
                data = container()
                data[section][key] = value
                with self.assertRaises(p.Refused):
                    p.validate_container(data, ID, NONCE)
        data = container()
        data['HostConfig']['Ulimits'][0]['Name'] = []
        with self.assertRaises(p.Refused):
            p.validate_container(data, ID, NONCE)
        for section in ('Config', 'HostConfig', 'Mounts', 'State'):
            data = container()
            data[section] = 'malformed'
            with self.assertRaises(p.Refused):
                p.validate_container(data, ID, NONCE)

    def test_zero_msgqueue_is_explicit_and_observed_before_actions(self):
        args = p.create_arguments(NONCE)
        position = args.index('msgqueue=0:0')
        self.assertEqual(args[position - 1], '--ulimit')
        for mutation in ['missing', 'soft', 'hard', 'boolean', 'duplicate']:
            daemon = Daemon()
            limits = daemon.value['HostConfig']['Ulimits']
            if mutation == 'missing': limits.pop()
            elif mutation == 'soft': limits[-1]['Soft'] = 819200
            elif mutation == 'hard': limits[-1]['Hard'] = 819200
            elif mutation == 'boolean': limits[-1]['Soft'] = False
            else: limits[-1]['Name'] = 'core'
            result = self.run_probe(daemon)
            self.assertFalse(result['passed'], mutation)
            self.assertFalse(any(c[0] in ('start', 'stop', 'rm') for c in daemon.calls), mutation)

    def test_uncertain_start_is_cleaned_only_after_owned_inspection(self):
        daemon = Daemon()
        daemon.start_timeout = True
        result = self.run_probe(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertTrue(any(c[0] == 'stop' for c in daemon.calls))

    def test_cleanup_failure_retains_identity_without_forced_remove(self):
        daemon = Daemon()
        daemon.stop_fails = True
        result = self.run_probe(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['container_id'], ID)
        self.assertEqual(result['failure'], 'cleanup-unconfirmed')
        self.assertFalse(any(c[0] == 'rm' for c in daemon.calls))

    def test_bad_protocol_does_not_leak_output_or_claim_success(self):
        daemon = Daemon()
        daemon.bad_ready = True
        result = self.run_probe(daemon)
        self.assertFalse(result['passed'])
        self.assertNotIn('private', json.dumps(result))
        self.assertEqual(result['cleanup'], 'own-container-removed')

    def test_removal_requires_positive_daemon_confirmation(self):
        daemon = Daemon()
        daemon.removal_unconfirmed = True
        self.assertFalse(self.run_probe(daemon)['passed'])

    def test_exit_before_stop_cannot_become_a_stop_pass(self):
        daemon = Daemon()
        daemon.early_exit = True
        result = self.run_probe(daemon)
        self.assertFalse(result['passed'])
        self.assertFalse(result['stop_requested'])
        self.assertEqual(result['cleanup'], 'own-container-removed')

    def test_residue_blocks_new_worker_without_touching_existing_object(self):
        daemon = Daemon()
        daemon.prior_probe = True
        with self.assertRaises(p.Refused):
            self.run_probe(daemon)
        self.assertFalse(any(c[0] in ('create', 'start', 'stop', 'rm') for c in daemon.calls))

    def test_identity_changed_after_ready_never_grants_stop(self):
        daemon = Daemon()
        daemon.foreign_on_logs = True
        result = self.run_probe(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertFalse(any(c[0] in ('stop', 'rm') for c in daemon.calls))

    def test_inert_parent_and_child_have_finite_crash_fallbacks(self):
        fallback = 'setTimeout(()=>process.exit(0),15000)'
        self.assertIn(fallback, p.CHILD)
        self.assertEqual(p.SCRIPT.count(fallback), 2)

    def test_atomic_fixed_name_prevents_concurrent_create_admission(self):
        first = p.create_arguments('a' * 32)
        second = p.create_arguments('b' * 32)
        self.assertEqual(first[first.index('--name') + 1], p.NAME)
        self.assertEqual(second[second.index('--name') + 1], p.NAME)
        self.assertNotEqual(first[first.index('--label') + 1], second[second.index('--label') + 1])

    def test_duplicate_metadata_and_malformed_json_refuse(self):
        for raw in ['{"id":1,"id":2}', '{bad']:
            with self.assertRaises(p.Refused):
                p.decoded(raw)

    def test_ready_after_deadline_cannot_pass(self):
        daemon = Daemon()
        times = iter([0, 10])
        with patch.object(p.secrets, 'token_hex', return_value=NONCE):
            result = p.Probe('/docker', run=daemon, now=lambda: next(times)).execute()
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')

    @staticmethod
    def _exited_cli():
        child = Mock()
        child.poll.return_value = 0
        child.returncode = 0
        capture = Mock(overflow=False)
        capture.data = b'fixed fixture output\n'
        return child, capture

    def _assert_timeout_refused_before_launch(self, timeout):
        child, capture = self._exited_cli()
        with patch.object(p.subprocess, 'Popen', return_value=child) as launch, \
                patch.object(p, 'BoundedStageOutput', return_value=capture) as output:
            with self.assertRaisesRegex(p.Refused, '^cli-invalid-timeout$'):
                p.command(['/fixture-docker'], timeout=timeout)
        launch.assert_not_called()
        output.assert_not_called()
        child.kill.assert_not_called()
        child.wait.assert_not_called()

    def test_nonpositive_timeouts_refuse_before_process_creation(self):
        for timeout in [0, 0.0, -0.0, -1, -.1]:
            with self.subTest(timeout=timeout):
                self._assert_timeout_refused_before_launch(timeout)

    def test_nonfinite_timeouts_refuse_before_process_creation(self):
        for timeout in [float('inf'), float('-inf'), float('nan')]:
            with self.subTest(timeout=timeout):
                self._assert_timeout_refused_before_launch(timeout)

    def test_nonnumeric_and_boolean_timeouts_refuse_privately_before_launch(self):
        for timeout in [None, True, False, 'PRIVATE_TIMEOUT', b'10', 1 + 2j,
                        [], {}, object()]:
            with self.subTest(type=type(timeout).__name__):
                self._assert_timeout_refused_before_launch(timeout)

    def test_timeout_validation_does_not_invoke_caller_numeric_coercion(self):
        class CoercionTrap:
            def __float__(self):
                raise AssertionError('Caller coercion must not run.')
        self._assert_timeout_refused_before_launch(CoercionTrap())

    def test_unrepresentable_integer_timeouts_refuse_before_launch(self):
        for timeout in [10 ** 1000, -(10 ** 1000)]:
            with self.subTest(sign=timeout > 0):
                self._assert_timeout_refused_before_launch(timeout)

    def test_positive_finite_boundaries_preserve_owned_cli_behavior(self):
        # No arbitrary duration cap: both representable extremes remain valid.
        for timeout in [1, .1, 10, 1.0, 5e-324, sys.float_info.max, 10 ** 308]:
            with self.subTest(timeout=timeout):
                child, capture = self._exited_cli()
                with patch.object(p.subprocess, 'Popen', return_value=child) as launch, \
                        patch.object(p, 'BoundedStageOutput', return_value=capture), \
                        patch.object(p.time, 'monotonic', return_value=0):
                    self.assertEqual(p.command(['/fixture-docker'], timeout=timeout),
                                     'fixed fixture output')
                launch.assert_called_once()
                child.kill.assert_not_called()
                child.wait.assert_called_once_with(timeout=2)
                capture.close.assert_called_once_with()

    def test_partial_launch_delay_leaves_only_remaining_capture_budget(self):
        child, capture = self._exited_cli()
        clock = [0.0]

        def launch(*args, **kwargs):
            clock[0] = .96
            return child

        with patch.object(p.subprocess, 'Popen', side_effect=launch), \
                patch.object(p, 'BoundedStageOutput', return_value=capture), \
                patch.object(p.time, 'monotonic', side_effect=lambda: clock[0]):
            self.assertEqual(p.command(['/fixture-docker'], timeout=1),
                             'fixed fixture output')
        self.assertAlmostEqual(capture.drain.call_args.args[0], .04)
        capture.close.assert_called_once_with()
        child.wait.assert_called_once_with(timeout=2)

    def test_launch_acquisition_spends_original_cli_budget(self):
        for launch_delay, capture_delay in [(2, 0), (1, 0), (.6, .5)]:
            with self.subTest(launch=launch_delay, capture=capture_delay):
                child, capture = self._exited_cli()
                clock = [0.0]

                def launch(*args, **kwargs):
                    clock[0] += launch_delay
                    return child

                def setup(_):
                    clock[0] += capture_delay
                    return capture

                with patch.object(p.subprocess, 'Popen', side_effect=launch), \
                        patch.object(p, 'BoundedStageOutput', side_effect=setup), \
                        patch.object(p.time, 'monotonic', side_effect=lambda: clock[0]):
                    with self.assertRaisesRegex(p.Refused, '^cli-deadline$'):
                        p.command(['/fixture-docker'], timeout=1)
                capture.drain.assert_not_called()
                capture.close.assert_called_once_with()
                child.wait.assert_called_once_with(timeout=2)
                child.kill.assert_not_called()

    def test_completed_cli_refuses_when_capture_setup_exhausts_budget(self):
        child, capture = self._exited_cli()
        clock = [0.0]

        def create_capture(_):
            clock[0] = .1
            return capture

        with patch.object(p.subprocess, 'Popen', return_value=child), \
                patch.object(p, 'BoundedStageOutput', side_effect=create_capture), \
                patch.object(p.time, 'monotonic', side_effect=lambda: clock[0]):
            with self.assertRaisesRegex(p.Refused, '^cli-deadline$'):
                p.command(['/fixture-docker'], timeout=.1)
        capture.drain.assert_not_called()
        capture.close.assert_called_once()
        child.kill.assert_not_called()
        child.wait.assert_called_once_with(timeout=2)

    def test_completed_cli_refuses_output_when_final_drain_exhausts_budget(self):
        for elapsed in [.1, .2]:
            with self.subTest(elapsed=elapsed):
                child, capture = self._exited_cli()
                capture.data = b'PRIVATE_LATE_OUTPUT'
                clock = [0.0]

                def drain(_):
                    clock[0] = elapsed

                capture.drain.side_effect = drain
                with patch.object(p.subprocess, 'Popen', return_value=child), \
                        patch.object(p, 'BoundedStageOutput', return_value=capture), \
                        patch.object(p.time, 'monotonic', side_effect=lambda: clock[0]):
                    with self.assertRaisesRegex(p.Refused, '^cli-deadline$'):
                        p.command(['/fixture-docker'], timeout=.1)
                capture.close.assert_called_once()
                child.kill.assert_not_called()
                child.wait.assert_called_once_with(timeout=2)

    def test_final_drain_uses_only_remaining_budget(self):
        for budget, expected in [(.03, .03), (1, .1)]:
            with self.subTest(budget=budget):
                child, capture = self._exited_cli()
                with patch.object(p.subprocess, 'Popen', return_value=child), \
                        patch.object(p, 'BoundedStageOutput', return_value=capture), \
                        patch.object(p.time, 'monotonic', return_value=0):
                    self.assertEqual(p.command(['/fixture-docker'], timeout=budget),
                                     'fixed fixture output')
                capture.drain.assert_called_once_with(expected)
                capture.close.assert_called_once()

    def test_default_positive_timeout_preserves_owned_cli_behavior(self):
        child, capture = self._exited_cli()
        with patch.object(p.subprocess, 'Popen', return_value=child) as launch, \
                patch.object(p, 'BoundedStageOutput', return_value=capture):
            self.assertEqual(p.command(['/fixture-docker']), 'fixed fixture output')
        launch.assert_called_once()
        child.wait.assert_called_once_with(timeout=2)
        capture.close.assert_called_once_with()

    def test_capture_setup_failure_reaps_owned_cli(self):
        spawned = []
        original = p.subprocess.Popen
        def capture(*args, **kwargs):
            child = original(*args, **kwargs)
            spawned.append(child)
            return child
        with patch.object(p.subprocess, 'Popen', side_effect=capture), \
                patch.object(p, 'BoundedStageOutput', side_effect=OSError('fixture')):
            with self.assertRaises(OSError):
                p.command([sys.executable, '-c', 'import time; time.sleep(5)'])
        self.assertIsNotNone(spawned[0].poll())
        self.assertTrue(spawned[0].stdout.closed)

    def test_capture_closes_when_owned_cli_kill_fails(self):
        child = Mock()
        child.poll.return_value = None
        child.kill.side_effect = OSError('private kill failure')
        capture = Mock(overflow=True)
        with patch.object(p.subprocess, 'Popen', return_value=child), \
                patch.object(p, 'BoundedStageOutput', return_value=capture):
            with self.assertRaises(OSError):
                p.command(['/fixture-docker'])
        capture.close.assert_called_once_with()
        child.kill.assert_called_once_with()

    def test_capture_closes_when_owned_cli_wait_times_out(self):
        child = Mock()
        child.poll.return_value = None
        child.wait.side_effect = subprocess.TimeoutExpired('fixture', 2)
        capture = Mock(overflow=True)
        with patch.object(p.subprocess, 'Popen', return_value=child), \
                patch.object(p, 'BoundedStageOutput', return_value=capture):
            with self.assertRaises(subprocess.TimeoutExpired):
                p.command(['/fixture-docker'])
        capture.close.assert_called_once_with()
        child.wait.assert_called_once_with(timeout=2)

    def test_stdout_closes_when_capture_setup_and_owned_wait_fail(self):
        child = Mock()
        child.poll.return_value = None
        child.wait.side_effect = subprocess.TimeoutExpired('fixture', 2)
        with patch.object(p.subprocess, 'Popen', return_value=child), \
                patch.object(p, 'BoundedStageOutput', side_effect=OSError('setup')):
            with self.assertRaises(subprocess.TimeoutExpired):
                p.command(['/fixture-docker'])
        child.stdout.close.assert_called_once_with()
        child.wait.assert_called_once_with(timeout=2)

    def test_real_cli_capture_has_output_and_time_bounds(self):
        with self.assertRaisesRegex(p.Refused, 'cli-output-limit'):
            p.command([sys.executable, '-c', "print('x' * 100000)"], timeout=2)
        with self.assertRaisesRegex(p.Refused, 'cli-deadline'):
            p.command([sys.executable, '-c', 'import time; time.sleep(5)'], timeout=.1)


class WorkerStdioPolicyTests(unittest.TestCase):
    def execute(self, daemon):
        with patch.object(p.secrets, 'token_hex', return_value=NONCE):
            return p.Probe('/fixed-docker', run=daemon).execute()

    def test_explicit_false_observations_preserve_fixed_probe_control(self):
        daemon = Daemon()
        result = self.execute(daemon)
        self.assertTrue(result['passed'])
        self.assertEqual([c[0] for c in daemon.calls if c[0] in ('start', 'stop', 'rm')],
                         ['start', 'stop', 'rm'])

    def test_missing_or_nonboolean_falsey_stdio_policy_refuses_all_lifecycle(self):
        for field in ('OpenStdin', 'Tty'):
            for label, value in [('missing', None), ('null', None), ('zero', 0),
                                 ('empty-string', ''), ('empty-list', []), ('empty-map', {})]:
                with self.subTest(field=field, value=label):
                    daemon = Daemon()
                    if label == 'missing':
                        del daemon.value['Config'][field]
                    else:
                        daemon.value['Config'][field] = value
                    result = self.execute(daemon)
                    self.assertEqual({'passed': result['passed'],
                                      'actions': [c[0] for c in daemon.calls
                                                  if c[0] in ('start', 'stop', 'rm')]},
                                     {'passed': False, 'actions': []})
                    self.assertEqual(result['cleanup'], 'unknown')
                    self.assertNotIn('observed_exit_code', result)
                    self.assertNotIn('private', str(result).lower())


class StateObservationDaemon(Daemon):
    """Malformed observations only; never invokes a real Docker client."""
    def __init__(self, phase=None, state=None):
        super().__init__()
        self.phase, self.state = phase, state
        if phase == 'created':
            self.value['State'] = dict(state)

    def __call__(self, argv):
        args = argv[3:] if argv[1:2] == ['--host'] else argv[1:]
        result = super().__call__(argv)
        if (args[0] == 'start' and self.phase == 'running') or \
                (args[0] == 'stop' and self.phase == 'exited'):
            self.value['State'] = dict(self.state)
        return result


STATE_OBSERVATION_CASES = [
    ('created-missing-pid', 'created', {'Status': 'created', 'Running': False}),
    ('running-status-exited', 'running', {'Status': 'exited', 'Running': True, 'Pid': 0}),
    ('running-zero-pid', 'running', {'Status': 'running', 'Running': True, 'Pid': 0}),
    ('running-missing-pid', 'running', {'Status': 'running', 'Running': True}),
    ('running-boolean-pid', 'running', {'Status': 'running', 'Running': True, 'Pid': True}),
    ('exited-missing-code', 'exited', {'Status': 'exited', 'Running': False, 'Pid': 0}),
]


class WorkerLifecycleStateTests(unittest.TestCase):
    def test_transient_malformed_observation_cannot_regain_cleanup_authority(self):
        daemon = Daemon()
        original = daemon.__call__
        inspections = 0

        def run(argv):
            nonlocal inspections
            args = argv[3:] if argv[1:2] == ['--host'] else argv[1:]
            value = original(argv)
            if args[:2] == ['container', 'inspect']:
                inspections += 1
                if inspections == 1:
                    observed = json.loads(value)
                    observed[0]['State'].pop('Pid')
                    return json.dumps(observed)
            return value

        with patch.object(p.secrets, 'token_hex', return_value=NONCE):
            result = p.Probe('/fixture-docker', run=run).execute()
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertFalse(any(c[0] in ('start', 'stop', 'rm') for c in daemon.calls))
        self.assertEqual(inspections, 1)

    def test_worker_phase_refusal_and_normal_control(self):
        for name, phase, state in [('normal', None, None)] + STATE_OBSERVATION_CASES:
            with self.subTest(case=name):
                daemon = StateObservationDaemon(phase, state)
                with patch.object(p.secrets, 'token_hex', return_value=NONCE):
                    result = p.Probe('/fixture-docker', run=daemon).execute()
                actions = [c[0] for c in daemon.calls if c[0] in ('start', 'stop', 'rm')]
                expected = {'created': [], 'running': ['start'], 'exited': ['start', 'stop'],
                            None: ['start', 'stop', 'rm']}[phase]
                self.assertEqual({'passed': result['passed'], 'cleanup': result['cleanup'],
                                  'actions': actions},
                                 {'passed': phase is None,
                                  'cleanup': 'own-container-removed' if phase is None else 'unknown',
                                  'actions': expected})
                if phase is not None:
                    self.assertNotIn('observed_exit_code', result)


class ReadyChildDaemon(Daemon):
    """Deliver only a synthetic marker; all lifecycle calls remain fixtures."""
    def __init__(self, child):
        super().__init__()
        self.child = child

    def __call__(self, argv):
        args = argv[3:] if argv[1:2] == ['--host'] else argv[1:]
        value = super().__call__(argv)
        if args[0] == 'logs':
            return json.dumps({'kind': 'ASG_INERT_READY', 'child': self.child})
        return value


READY_CHILD_CASES = [(1, True), (2147483647, True), (True, False),
                     (1.0, False), (0, False), (-1, False),
                     (2147483648, False), (10 ** 100, False)]


class ReadyChildTests(unittest.TestCase):
    def test_full_execution_refuses_impossible_child_without_ready_or_pass(self):
        for child, accepted in READY_CHILD_CASES:
            with self.subTest(child=child, kind=type(child).__name__):
                daemon = ReadyChildDaemon(child)
                with patch.object(p.secrets, 'token_hex', return_value=NONCE):
                    result = p.Probe('/fixture-docker', run=daemon).execute()
                self.assertEqual(result['passed'], accepted)
                self.assertEqual(result.get('ready', False), accepted)
                self.assertEqual(result['cleanup'], 'own-container-removed')
                self.assertTrue(result['stop_requested'])
                self.assertEqual([c[0] for c in daemon.calls
                                  if c[0] in ('start', 'stop', 'rm')], ['start', 'stop', 'rm'])


class ReadyDeadlineDaemon(Daemon):
    def __init__(self, phase):
        super().__init__()
        self.phase, self.clock, self.logs, self.running_inspections = phase, 0.0, 0, 0

    def now(self):
        return self.clock

    def pause(self, _):
        self.clock = 6.0

    def __call__(self, argv):
        args = argv[3:] if argv[1:2] == ['--host'] else argv[1:]
        value = super().__call__(argv)
        if args[:2] == ['container', 'inspect'] and self.value['State']['Running']:
            self.running_inspections += 1
            if self.phase == 'inspection' and self.running_inspections == 1:
                self.clock = 6.0
        if args[0] == 'logs':
            self.logs += 1
            if self.phase == 'pause':
                return ''
            if self.phase == 'late-marker':
                self.clock = 6.0
        return value


class ReadyDeadlineTests(unittest.TestCase):
    def test_no_new_poll_after_budget_without_blocking_verified_cleanup(self):
        for phase, expected_logs in [('normal', 1), ('pause', 1),
                                     ('inspection', 0), ('late-marker', 1)]:
            with self.subTest(phase=phase):
                daemon = ReadyDeadlineDaemon(phase)
                with patch.object(p.secrets, 'token_hex', return_value=NONCE):
                    result = p.Probe('/fixture-docker', run=daemon,
                                     now=daemon.now, pause=daemon.pause).execute()
                self.assertEqual(daemon.logs, expected_logs)
                # One polling inspection plus one independent cleanup inspection.
                self.assertEqual(daemon.running_inspections, 2)
                self.assertEqual(result['passed'], phase == 'normal')
                self.assertEqual(result.get('ready', False), phase == 'normal')
                self.assertEqual(result['cleanup'], 'own-container-removed')
                self.assertTrue(result['stop_requested'])


if __name__ == '__main__':
    unittest.main()
