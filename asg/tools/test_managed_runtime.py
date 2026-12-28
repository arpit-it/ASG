# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""No inference. Verify the managed bridge's pre-load admission boundary."""

import os
from pathlib import Path
import socket
import sys
import tempfile
import unittest
from unittest.mock import patch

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
