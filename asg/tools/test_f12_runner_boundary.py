# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Portable deterministic boundary defenses; live Mac probes use explicit CLI."""
import contextlib
import signal
import io
import json
import os
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import patch, Mock

import f12_runner_boundary as boundary


class StageRootLifetimeTests(unittest.TestCase):
    def execute(self, *, lost=False, unsupported=False, close_error=False):
        events = []
        class Output(io.BytesIO):
            def close(self):
                super().close()
                if close_error:
                    raise OSError('owned pipe close failure')
        process = Mock(pid=12345, returncode=None, stdout=Output(b'fixed output'))
        process.poll.side_effect = AssertionError('poll reaps the owned root')
        def reap(timeout):
            events.append('reap')
            process.returncode = 17
        process.wait.side_effect = reap
        def observe(pid):
            self.assertEqual(pid, 12345)
            self.assertIsNone(process.returncode)
            events.append('observe')
            if lost:
                raise ChildProcessError('owned root unavailable')
            return 17
        def send(pid, sig):
            self.assertEqual(pid, 12345)
            self.assertIsNone(process.returncode, 'Signal/query after reap')
            self.assertNotEqual(sig, 0, 'No numeric group cleanup oracle')
            events.append(('signal', sig))
        def thread(*, target, daemon):
            return Mock(start=target, join=lambda timeout: None, is_alive=lambda: False)
        with tempfile.TemporaryDirectory() as temporary, \
                patch.object(boundary, '_nonreaping_wait', create=True,
                             side_effect=RuntimeError('unsupported') if unsupported else None,
                             return_value=observe), \
                patch.object(boundary.subprocess, 'Popen', return_value=process) as launch, \
                patch.object(boundary.os, 'killpg', side_effect=send) as kill, \
                patch.object(boundary.threading, 'Thread', side_effect=thread):
            try:
                result = boundary.run_stage(['fixed-tool'], Path(temporary), {}, '(deny default)')
            except Exception as error:
                result = error
            return result, events, process, launch.call_count, kill.call_count

    def test_fast_root_is_retained_through_final_group_signal(self):
        result, events, process, launches, signals = self.execute()
        self.assertIsInstance(result, dict)
        self.assertEqual(result['exitCode'], 17)
        self.assertEqual((launches, signals), (1, 2))
        self.assertEqual(events[-1], 'reap')
        self.assertTrue(result['rootReaped'])
        self.assertFalse(result['groupReaped'])
        self.assertEqual(result['groupCleanup'], 'unknown')
        self.assertEqual(result['reason'], 'cleanupUnknown')
        process.poll.assert_not_called()
        self.assertEqual(process.wait.call_count, 1)

    def test_lost_root_ownership_never_signals_or_reaps(self):
        result, _, process, _, signals = self.execute(lost=True)
        self.assertIsInstance(result, ChildProcessError)
        self.assertEqual(signals, 0)
        process.wait.assert_not_called()
        self.assertTrue(process.stdout.closed)

    def test_unsupported_nonreaping_wait_refuses_before_launch(self):
        result, _, _, launches, signals = self.execute(unsupported=True)
        self.assertIsInstance(result, RuntimeError)
        self.assertEqual((launches, signals), (0, 0))

    def test_close_failure_restores_stop_handlers(self):
        before = {sig: signal.getsignal(sig) for sig in (signal.SIGTERM, signal.SIGINT)}
        try:
            result, events, process, _, signals = self.execute(close_error=True)
            self.assertIsInstance(result, OSError)
            self.assertEqual(events[-1], 'reap')
            self.assertEqual(signals, 2)
            self.assertEqual({sig: signal.getsignal(sig) for sig in before}, before)
            process.poll.assert_not_called()
        finally:
            for sig, handler in before.items():
                signal.signal(sig, handler)


class RetainedStageRootTests(unittest.TestCase):
    def test_reaped_root_blocks_both_signal_paths_before_os_calls(self):
        process = Mock(pid=123, returncode=None)
        query = Mock(return_value=0)
        with patch.object(boundary, '_nonreaping_wait', return_value=query), \
                patch.object(boundary.os, 'killpg') as group, patch.object(boundary.os, 'kill') as root:
            ownership = boundary.RetainedStageRoot()
            ownership.bind(process)
            process.returncode = 0
            for send in (ownership.signal_group, ownership.signal_root):
                with self.assertRaises(ChildProcessError):
                    send(signal.SIGKILL)
            query.assert_not_called()
            group.assert_not_called()
            root.assert_not_called()

    def test_zero_signal_is_not_a_cleanup_oracle(self):
        query = Mock(return_value=0)
        with patch.object(boundary, '_nonreaping_wait', return_value=query), patch.object(boundary.os, 'killpg') as send:
            ownership = boundary.RetainedStageRoot()
            ownership.bind(Mock(pid=123, returncode=None))
            with self.assertRaises(ValueError):
                ownership.signal_group(0)
            query.assert_not_called()
            send.assert_not_called()

    def test_rebinding_changed_pid_or_forked_owner_refuses(self):
        query = Mock(return_value=0)
        with patch.object(boundary, '_nonreaping_wait', return_value=query):
            ownership = boundary.RetainedStageRoot()
            process = Mock(pid=123, returncode=None)
            ownership.bind(process)
            with self.assertRaises(ChildProcessError):
                ownership.bind(Mock(pid=124, returncode=None))
            process.pid = 124
            with self.assertRaises(ChildProcessError):
                ownership.exit()
            process.pid = 123
            with patch.object(boundary.os, 'getpid', return_value=-1):
                with self.assertRaises(ChildProcessError):
                    ownership.exit()
            query.assert_not_called()

    def test_live_permission_denial_raises_and_exited_denial_is_not_cleanup(self):
        query = Mock(return_value=None)
        with patch.object(boundary, '_nonreaping_wait', return_value=query), patch.object(boundary.os, 'killpg', side_effect=PermissionError):
            ownership = boundary.RetainedStageRoot()
            ownership.bind(Mock(pid=123, returncode=None))
            with self.assertRaises(PermissionError):
                ownership.signal_group(signal.SIGTERM)
            query.return_value = 0
            self.assertFalse(ownership.signal_group(signal.SIGKILL))

    def test_lost_kernel_handle_cannot_be_reused_after_apparent_return(self):
        query = Mock(side_effect=[ChildProcessError('lost handle'), 0])
        with patch.object(boundary, '_nonreaping_wait', return_value=query), patch.object(boundary.os, 'killpg') as send:
            ownership = boundary.RetainedStageRoot()
            ownership.bind(Mock(pid=123, returncode=None))
            with self.assertRaises(ChildProcessError):
                ownership.exit()
            with self.assertRaises(ChildProcessError):
                ownership.signal_group(signal.SIGKILL)
            self.assertEqual(query.call_count, 1)
            send.assert_not_called()

    def test_direct_root_signal_uses_retained_handle(self):
        process = Mock(pid=123, returncode=None)
        with patch.object(boundary, '_nonreaping_wait', return_value=lambda pid: 0), patch.object(boundary.os, 'kill') as send:
            ownership = boundary.RetainedStageRoot()
            ownership.bind(process)
            ownership.signal_root(signal.SIGTERM)
            send.assert_called_once_with(123, signal.SIGTERM)


class BoundaryTests(unittest.TestCase):
    def message(self):
        return dict(schemaVersion=1, stage='engine', family='127.0.0.1', nonce='session',
                    sourceHash='source', kernelHash='kernel', observations={key: True for key in
                    ('engineApi', 'readDenied', 'writeDenied', 'spawnDenied', 'canaryV4Denied', 'canaryV6Denied')})

    def parse(self, data):
        return boundary.broker_message(data, nonce='session', source_hash='source', kernel_hash='kernel')

    def test_fixed_fixture_bytes_are_reviewed(self):
        self.assertEqual(set(boundary.fixture_sources()), set(boundary.FIXTURES))
        with patch.dict(boundary.FIXTURES, {'hook_probe.dart': 'unreviewed'}):
            with self.assertRaisesRegex(ValueError, 'identity'):
                boundary.fixture_sources()

    def test_protocol_accepts_exact_frame_only(self):
        good = json.dumps(self.message()).encode() + b'\n'
        self.assertEqual(self.parse(good)['stage'], 'engine')
        bad = [good[:-1], good + b'\n', good + b'{}', b'x' * (boundary.FRAME_LIMIT + 1),
               b'[]\n', b'{}\n', good.replace(b'"stage": "engine"', b'"stage":"engine","stage":"engine"')]
        for frame in bad:
            with self.subTest(frame=frame[:30]), self.assertRaises((ValueError, TypeError)):
                self.parse(frame)

    def test_protocol_binds_every_session_identity_and_boolean(self):
        mutations = [('schemaVersion', True), ('stage', 'compile'), ('family', 'external'),
                     ('nonce', 'old-session'), ('sourceHash', 'other'), ('kernelHash', 'other')]
        for key, value in mutations:
            message = self.message()
            message[key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.parse(json.dumps(message).encode() + b'\n')
        for value in (False, 1, 'true', None):
            message = self.message()
            message['observations']['readDenied'] = value
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.parse(json.dumps(message).encode() + b'\n')
        message = self.message()
        message['observations']['unexpected'] = True
        with self.assertRaises(ValueError):
            self.parse(json.dumps(message).encode() + b'\n')

    def test_profiles_confine_stages_and_exact_port(self):
        compiler = boundary.profile('/sdk', '/source', '/compile')
        self.assertNotIn('network-', compiler)
        self.assertNotIn('process-fork', compiler)
        self.assertIn('SYS_posix_spawn', compiler)
        self.assertNotIn('/engine', compiler)
        engine = boundary.profile('/sdk', '/source', '/engine', kernel='/compile/fixed.dill', port=43210)
        self.assertEqual(engine.count('network-outbound'), 1)
        self.assertIn('localhost:43210', engine)
        self.assertNotIn('network-inbound', engine)
        for port in (0, 65536, True, '43210'):
            with self.assertRaises(ValueError):
                boundary.profile('/sdk', '/source', '/engine', port=port)

    def test_regular_files_refuse_links_special_and_oversize(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original = root / 'file'
            original.write_bytes(b'fixed')
            self.assertEqual(boundary.regular_bytes(original, 5), b'fixed')
            with self.assertRaises(ValueError):
                boundary.regular_bytes(original, 4)
            linked = root / 'linked'
            linked.symlink_to(original)
            with self.assertRaises(OSError):
                boundary.regular_bytes(linked, 5)
            hard = root / 'hard'
            os.link(original, hard)
            with self.assertRaises(ValueError):
                boundary.regular_bytes(original, 5)
            fifo = root / 'fifo'
            os.mkfifo(fifo)
            with self.assertRaises(ValueError):
                boundary.regular_bytes(fifo, 5)

    def test_unknown_sdk_fails_before_launch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            (root / 'bin/cache').mkdir(parents=True)
            (root / 'bin/cache/flutter.version.json').write_text('{"frameworkRevision":"unknown"}')
            with self.assertRaisesRegex(ValueError, 'reviewed Flutter'):
                boundary.toolchain(root)

    def test_both_address_families_are_owned_until_release(self):
        ports = boundary.OwnedPorts()
        port = ports.port
        try:
            for family, host in ((socket.AF_INET, '127.0.0.1'), (socket.AF_INET6, '::1')):
                with socket.socket(family, socket.SOCK_STREAM) as outsider:
                    if family == socket.AF_INET6:
                        outsider.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
                    with self.assertRaises(OSError):
                        outsider.bind((host, port))
        finally:
            ports.close()
        self.assertEqual(ports.sockets, [])
        for family, host in ((socket.AF_INET, '127.0.0.1'), (socket.AF_INET6, '::1')):
            with socket.socket(family, socket.SOCK_STREAM) as released:
                released.bind((host, port))

    def test_second_family_failure_releases_first(self):
        first = unittest.mock.Mock()
        first.getsockname.return_value = ('127.0.0.1', 43210)
        with patch.object(boundary.socket, 'socket', side_effect=[first, OSError('v6 unavailable')]):
            with self.assertRaises(OSError):
                boundary.OwnedPorts()
        first.close.assert_called_once()

    def test_failed_preparation_never_launches_engine(self):
        for failure in ('hook', 'compile', 'missing-kernel', 'corrupt-kernel', 'changed-tools', 'cleanup-unknown'):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as directory:
                root = Path(directory).resolve()
                tools = {key: root / key for key in ('dart', 'aot', 'frontend', 'platform', 'engine', 'icu')}
                stages = []
                def stage(argv, cwd, env, policy, **kwargs):
                    stages.append(cwd.name)
                    result = dict(exitCode=0, reason=None, groupReaped=True,
                                  output=json.dumps({k: True for k in ('readDenied', 'writeDenied', 'spawnDenied', 'networkDenied')}))
                    if failure == 'cleanup-unknown':
                        result.update(rootReaped=True, groupReaped=False, groupCleanup='unknown', reason='cleanupUnknown')
                    if cwd.name == failure:
                        result['exitCode'] = 2
                    if cwd.name == 'compile' and failure != 'missing-kernel':
                        (cwd / 'engine.dill').write_bytes(b'bad' if failure == 'corrupt-kernel' else b'\x90\xab\xcd\xeffixed')
                    return result
                chain = (root, {}, tools, {'identity': 'first'})
                chains = [chain, (root, {}, tools, {'identity': 'changed'}), (root, {}, tools, {'identity': 'changed'})] if failure == 'changed-tools' else None
                with patch.object(boundary.platform, 'system', return_value='Darwin'), \
                        patch.object(boundary.threading, 'active_count', return_value=1), \
                        patch.object(boundary, 'toolchain', side_effect=chains, return_value=chain), \
                        patch.object(boundary, 'run_stage', side_effect=stage):
                    report = boundary.exercise(root)
                self.assertFalse(report['pass'])
                self.assertNotIn('engine', stages)
                if failure == 'cleanup-unknown':
                    self.assertEqual(stages, ['hook'])
                self.assertTrue(report['sentinelPreserved'])
                # Only roots created by this isolated mocked exercise are removed.
                import shutil
                shutil.rmtree(report['run'])

    def test_cli_cannot_accept_candidate_source_or_command(self):
        for extra in ('--source', '--command', '--entrypoint'):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                boundary.main(['--synthetic-fixture', '--sdk', '/sdk', extra, 'untrusted'])
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            boundary.main(['--sdk', '/sdk'])


if __name__ == '__main__':
    unittest.main()
