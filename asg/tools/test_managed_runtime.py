# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""No inference. Verify the managed bridge's pre-load admission boundary."""

import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

import qwen_server as bridge


class ManagedRuntimeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        (self.root / 'config.json').write_text(
            '{"architectures":["Qwen3_5ForConditionalGeneration"]}')
        (self.root / 'model.safetensors').write_bytes(b'x' * 512)

    def run_managed(self, port, *options):
        args = ['qwen_server.py', '--model', str(self.root), '--port', str(port),
                '--backend', 'mlx', *options]
        with patch.dict(os.environ, ASG_MANAGED_RUNTIME_KEY='a' * 64), \
                patch.object(sys, 'argv', args), \
                patch.object(bridge, 'select_backend', return_value='mlx'), \
                patch.object(bridge, 'load_backend', side_effect=AssertionError('unexpected load')):
            bridge.main()

    def test_only_managed_mlx_enables_app_lifetime_before_loading(self):
        for kind, managed in [('mlx', True), ('torch', True), ('mlx', False)]:
            with self.subTest(kind=kind, managed=managed):
                args = ['qwen_server.py', '--model', str(self.root), '--backend', kind]
                with patch.dict(os.environ, {}), patch.object(sys, 'argv', args), \
                        patch.object(bridge, 'select_backend', return_value=kind), \
                        patch.object(bridge, 'ThreadingHTTPServer'), \
                        patch.object(bridge, '_managed_control') as control, \
                        patch.object(bridge, 'load_backend', side_effect=RuntimeError('fixture')):
                    if managed:
                        os.environ['ASG_MANAGED_RUNTIME_KEY'] = 'a' * 64
                    else:
                        os.environ.pop('ASG_MANAGED_RUNTIME_KEY', None)
                    with self.assertRaisesRegex(RuntimeError, 'fixture'):
                        bridge.main()
                    if managed:
                        self.assertEqual(control.call_args.kwargs['expire_when_disconnected'],
                                         kind == 'mlx')
                    else:
                        control.assert_not_called()

    def test_silent_launch_expires_once_and_rejects_late_reconnect(self):
        with patch.object(bridge, 'time') as clock:
            clock.monotonic.side_effect = [1, 1, 30.75, 31]
            lifetime = bridge._ManagedAppLifetime()
            expire = Mock()
            lifetime.watch(expire)
            self.assertEqual([call.args[0] for call in clock.sleep.call_args_list], [30, .25])
            expire.assert_called_once_with()
            self.assertFalse(lifetime.contact(stopping=False))
            lifetime.watch(expire)
            expire.assert_called_once_with()

    def test_multiple_windows_and_reconnect_extend_the_same_deadline(self):
        with patch.object(bridge, 'time') as clock:
            now = [0]
            clock.monotonic.side_effect = lambda: now[0]
            lifetime = bridge._ManagedAppLifetime()
            def advance(seconds):
                end = now[0] + seconds
                if end == 30:
                    now[0] = 3
                    self.assertTrue(lifetime.contact(stopping=False))
                    now[0] = 24  # A second app remains after the first quits.
                    self.assertTrue(lifetime.contact(stopping=False))
                elif end == 54:
                    now[0] = 53  # Reopen one second before expiry.
                    self.assertTrue(lifetime.contact(stopping=False))
                now[0] = end

            clock.sleep.side_effect = advance
            expired = []
            lifetime.watch(lambda: expired.append(now[0]))
            self.assertEqual(expired, [83])

    def test_late_heartbeat_cannot_revive_worker_before_watcher_wakes(self):
        for elapsed in (30, 45):
            with self.subTest(elapsed=elapsed), patch.object(bridge, 'time') as clock:
                clock.monotonic.return_value = 0
                lifetime = bridge._ManagedAppLifetime()
                clock.monotonic.return_value = elapsed
                self.assertFalse(lifetime.contact(stopping=False))
                expire = Mock()
                lifetime.watch(expire)
                lifetime.watch(expire)
                expire.assert_called_once_with()
                clock.sleep.assert_not_called()

    def test_deliberate_stop_preempts_pending_expiry(self):
        with patch.object(bridge, 'time') as clock:
            clock.monotonic.return_value = 2
            lifetime = bridge._ManagedAppLifetime()
            clock.sleep.side_effect = lambda _: lifetime.contact(stopping=True)
            lifetime.watch(lambda: self.fail('expiry raced explicit Stop'))
            self.assertFalse(lifetime.contact(stopping=False))

    def test_expiry_records_only_the_last_accepted_status(self):
        with patch.object(bridge, 'time') as clock:
            clock.monotonic.return_value = 1
            clock.time_ns.return_value = 1_000_000_000
            lifetime = bridge._ManagedAppLifetime(self.root)
            for at in (4, 16):
                clock.monotonic.return_value = at
                clock.time_ns.return_value = at * 1_000_000_000
                self.assertTrue(lifetime.contact(stopping=False))
            clock.monotonic.return_value = 46
            clock.time_ns.return_value = 46_000_000_000
            self.assertFalse(lifetime.contact(stopping=False))
            lifetime.watch(lambda: lifetime.record_exit('grace_expired'))

        path = self.root / 'lifetime.jsonl'
        self.assertEqual(path.stat().st_mode & 0o077, 0)
        self.assertEqual([json.loads(line) for line in path.read_text().splitlines()], [
            {'pid': os.getpid(), 'started_ms': 1000, 'grace_seconds': 30},
            {'reason': 'grace_expired', 'ended_ms': 46000, 'last_status_ms': 16000},
        ])

    def test_late_stop_cannot_be_attributed_to_a_new_launch(self):
        old = bridge._ManagedAppLifetime(self.root)
        self.assertTrue(old.contact(stopping=True))
        new = bridge._ManagedAppLifetime(self.root)
        old.record_exit('stop_reply_sent')
        current = self.root / 'lifetime.jsonl'
        previous = self.root / 'lifetime-previous.jsonl'
        stop = json.loads(previous.read_text().splitlines()[1])
        self.assertEqual(stop['reason'], 'stop_reply_sent')
        self.assertIsNone(stop['last_status_ms'])
        # A missing end record means unknown, even across another restart.
        start = current.read_text()
        self.assertEqual(len(start.splitlines()), 1)
        self.assertNotIn('reason', json.loads(start))
        new._events.close()
        third = bridge._ManagedAppLifetime(self.root)
        third.record_exit('grace_expired')
        self.assertEqual(previous.read_text(), start)
        self.assertEqual(len(list(self.root.glob('lifetime*'))), 2)

    def test_unavailable_diagnostics_do_not_disable_stop_or_expiry(self):
        with patch.object(bridge.os, 'open', side_effect=PermissionError):
            lifetime = bridge._ManagedAppLifetime(self.root)
            self.assertTrue(lifetime.contact(stopping=True))
            lifetime.record_exit('stop_reply_sent')
        with patch.object(bridge._ManagedAppLifetime, '_grace_seconds', 0):
            lifetime = bridge._ManagedAppLifetime(self.root)
            with patch.object(lifetime._events, 'write', side_effect=OSError):
                lifetime.watch(lambda: lifetime.record_exit('grace_expired'))
            self.assertTrue(lifetime._events.closed)
            self.assertFalse(lifetime.contact(stopping=False))

    @unittest.skipUnless(os.name == 'posix', 'Private control requires Unix sockets')
    def test_managed_watcher_writes_expiry_before_exiting(self):
        # Use a child for the real os._exit path. No model, HTTP or app contact.
        child = subprocess.run([sys.executable, '-B', '-c', """
import sys, time
from unittest.mock import Mock
import qwen_server as bridge
bridge.__file__ = sys.argv[1]
bridge._ManagedAppLifetime._grace_seconds = 0
bridge._managed_control(Mock(), 'a' * 64, 12345, expire_when_disconnected=True)
time.sleep(5)
sys.exit(1)
""", str(self.root / 'qwen_server.py')], cwd=Path(bridge.__file__).parent, timeout=10)
        self.assertEqual(child.returncode, 0)
        record = self.root / 'managed-12345' / 'lifetime.jsonl'
        start, end = map(json.loads, record.read_text().splitlines())
        self.assertEqual(start['grace_seconds'], 0)
        self.assertEqual(end['reason'], 'grace_expired')
        self.assertIsNone(end['last_status_ms'])

    def test_conflicting_diagnostic_path_does_not_move_unrelated_data(self):
        current = self.root / 'lifetime.jsonl'
        current.mkdir()
        lifetime = bridge._ManagedAppLifetime(self.root)
        self.assertTrue(lifetime.contact(stopping=True))
        lifetime.record_exit('stop_reply_sent')
        self.assertTrue(current.is_dir())
        self.assertFalse((self.root / 'lifetime-previous.jsonl').exists())

    def test_occupied_loopback_port_prevents_loading_and_receipt_replacement(self):
        with socket.socket() as occupied:
            occupied.bind(('127.0.0.1', 0))
            occupied.listen(1)
            with patch.object(bridge, '_managed_control') as publish:
                with self.assertRaises(OSError):
                    self.run_managed(occupied.getsockname()[1])
                publish.assert_not_called()
            occupied.settimeout(2)
            with socket.create_connection(occupied.getsockname(), timeout=2) as caller:
                caller.sendall(b'ok')
                with occupied.accept()[0] as peer:
                    peer.settimeout(2)
                    self.assertEqual(peer.recv(2), b'ok')

    @unittest.skipUnless(os.name == 'posix', 'Private control requires Unix sockets')
    def test_rejects_a_linked_control_directory_without_writing(self):
        target = self.root / 'other'
        target.mkdir(mode=0o700)
        (self.root / 'managed-8765').symlink_to(target)
        with patch.object(bridge, '__file__', str(self.root / 'qwen_server.py')):
            with self.assertRaises(PermissionError):
                bridge._managed_control(None, 'a' * 64, 8765)
        self.assertEqual(list(target.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
