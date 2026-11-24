# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import dataclasses
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest import mock

import owned_child_observation as module


class Backend:
    def __init__(self, identity):
        self.current = identity
        self.result = None
        self.calls = []

    def identity(self, pid):
        self.calls.append(('identity', pid))
        return self.current

    def exit(self, pid):
        self.calls.append(('exit', pid))
        if isinstance(self.result, Exception):
            raise self.result
        return self.result


class ObservationTests(unittest.TestCase):
    def setUp(self):
        self.process = SimpleNamespace(pid=12345, returncode=None)
        self.identity = module.ChildIdentity(12345, os.getpid(), os.getuid(), 12345, 123, 456)
        self.backend = Backend(self.identity)

    def capture(self):
        return module.OwnedChildObservation.capture(self.process, backend=self.backend)

    def test_live_read_and_repeatable_exit_do_not_mutate_process(self):
        lease = self.capture()
        self.assertIsNone(lease.observe_exit())
        self.backend.current = None  # This host cannot read zombie BSD metadata.
        self.backend.result = module.ChildExit(17)
        self.assertEqual(lease.observe_exit(), module.ChildExit(17))
        self.assertEqual(lease.observe_exit(), module.ChildExit(17))
        self.assertIsNone(self.process.returncode)
        self.assertEqual(lease.identity, self.identity)
        with self.assertRaises(AttributeError):
            lease.identity = dataclasses.replace(self.identity, pid=999)

    def test_capture_refuses_foreign_owner_uid_group_and_missing_start(self):
        for changes in ({'pid': 999}, {'parent': os.getpid()+1}, {'uid': os.getuid()+1},
                        {'group': 999}, {'start_seconds': 0}, {'start_seconds': True},
                        {'start_seconds': 1 << 65}, {'start_microseconds': 1000000}):
            with self.subTest(changes=changes):
                self.backend.current = dataclasses.replace(self.identity, **changes)
                with self.assertRaises(module.OwnedChildObservationError):
                    self.capture()
        self.backend.current = None
        with self.assertRaises(module.OwnedChildObservationError):
            self.capture()

    def test_changed_capture_snapshot_refuses(self):
        self.backend.identity = mock.Mock(side_effect=[self.identity, None])
        with self.assertRaises(module.OwnedChildObservationError):
            self.capture()

    def test_invalid_or_reaped_handle_refuses_before_backend_reads(self):
        for pid, result in ((True, None), (0, None), (2147483648, None), (12345, 0)):
            self.process.pid, self.process.returncode = pid, result
            with self.assertRaises(module.OwnedChildObservationError):
                self.capture()
        self.assertEqual(self.backend.calls, [])

    def test_changed_live_identity_invalidates_without_wait_query(self):
        lease = self.capture()
        self.backend.calls.clear()
        self.backend.current = dataclasses.replace(self.identity, start_seconds=124)
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()
        self.assertEqual(self.backend.calls, [('identity', 12345)])
        self.backend.current = self.identity
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()

    def test_unavailable_identity_with_no_exit_is_not_running_evidence(self):
        lease = self.capture()
        self.backend.current = None
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()

    def test_external_reap_or_close_or_owner_change_refuses(self):
        lease = self.capture()
        self.process.returncode = 17
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()
        self.process.returncode = None
        lease = self.capture()
        with mock.patch.object(module.os, 'getpid', return_value=os.getpid()+1):
            with self.assertRaises(module.OwnedChildObservationError):
                lease.observe_exit()
        lease = self.capture()
        with mock.patch.object(module.os, 'getuid', return_value=os.getuid()+1):
            with self.assertRaises(module.OwnedChildObservationError):
                lease.observe_exit()
        lease = self.capture()
        lease.close()
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()

    def test_wait_refusal_and_changed_exit_are_never_reused(self):
        lease = self.capture()
        self.backend.result = module.OwnedChildObservationError('not waitable')
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()
        self.backend.result = module.ChildExit(0)
        lease = self.capture()
        self.assertEqual(lease.observe_exit().returncode, 0)
        self.backend.result = module.ChildExit(1)
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()

    def test_malformed_exit_refuses(self):
        for value in (module.ChildExit(True), module.ChildExit(256), module.ChildExit(-999), 'exit'):
            lease = self.capture()
            self.backend.result = value
            with self.assertRaises(module.OwnedChildObservationError):
                lease.observe_exit()

    def test_close_during_backend_read_cannot_publish_a_result(self):
        lease = self.capture()
        def close_during_read(pid):
            lease.close()
            return module.ChildExit(0)
        self.backend.exit = close_during_read
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_exit()

    def test_unsupported_host_never_loads_native_libraries(self):
        with mock.patch.object(module.sys, 'platform', 'linux'), \
                mock.patch.object(module.ctypes, 'CDLL', side_effect=AssertionError('must not load')):
            with self.assertRaises(module.OwnedChildObservationError):
                module.OwnedChildObservation.capture(self.process)


class NativeDecodeTests(unittest.TestCase):
    def decode(self, *, reported_pid=12345, code=1, status=17, success=True):
        backend = object.__new__(module._DarwinBackend)
        def waitid(kind, pid, pointer, flags):
            self.assertEqual((kind, pid, flags), (1, 12345, 0x25))
            info = module.ctypes.cast(pointer, module.ctypes.POINTER(module._SigInfo)).contents
            info.pid, info.signo = reported_pid, module.signal.SIGCHLD
            info.code, info.status, info.uid = code, status, 0
            return 0 if success else -1
        backend.system = SimpleNamespace(waitid=waitid)
        return backend.exit(12345)

    def test_exits_and_signals_decode_without_relying_on_exit_uid(self):
        self.assertEqual(self.decode(status=0), module.ChildExit(0))
        self.assertEqual(self.decode(status=255), module.ChildExit(255))
        self.assertEqual(self.decode(code=2, status=module.signal.SIGTERM),
                         module.ChildExit(-module.signal.SIGTERM))
        self.assertEqual(self.decode(code=3, status=module.signal.SIGABRT),
                         module.ChildExit(-module.signal.SIGABRT))

    def test_no_event_is_not_an_exit(self):
        self.assertIsNone(self.decode(reported_pid=0, code=0, status=0))

    def test_foreign_or_malformed_exit_refuses(self):
        for values in ({'reported_pid': 999}, {'code': 0}, {'status': 256},
                       {'code': 2, 'status': 0}, {'code': 2, 'status': module.signal.NSIG}):
            with self.subTest(values=values), self.assertRaises(module.OwnedChildObservationError):
                self.decode(**values)

    def test_kernel_wait_refusal_is_not_a_result(self):
        with self.assertRaises(module.OwnedChildObservationError):
            self.decode(success=False)


@unittest.skipUnless(sys.platform == 'darwin' and platform.machine() == 'arm64',
                     'native owned-child observation currently verified on Mac ARM64 only')
class ConfinedNativeTests(unittest.TestCase):
    def test_confined_live_identity_and_nonreaping_exit_until_explicit_caller_reap(self):
        from generation_command import candidate_profile
        from test_candidate_confinement import native_python
        with tempfile.TemporaryDirectory(prefix='asg-owned-observation-') as temporary:
            root = Path(temporary).resolve()
            candidate, scratch = root/'candidate', root/'scratch'
            candidate.mkdir(); scratch.mkdir()
            profile = root/'candidate.sb'
            profile.write_text(candidate_profile(candidate, '/sdk', '/cache', scratch))
            ready, release = candidate/'ready', candidate/'release'
            code = ('import os,time\nfrom pathlib import Path\nPath('+repr(str(ready))+').write_text("ready")\n'
                    'deadline=time.monotonic()+3\nwhile not Path('+repr(str(release))+').exists() and time.monotonic()<deadline: time.sleep(.01)\n'
                    'os._exit(17 if Path('+repr(str(release))+').exists() else 18)\n')
            process = subprocess.Popen(['/usr/bin/sandbox-exec', '-f', str(profile), native_python(), '-I', '-B', '-c', code],
                                       cwd=candidate, start_new_session=True, stdin=subprocess.DEVNULL,
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            lease = None
            try:
                deadline = time.monotonic()+2
                while not ready.exists() and time.monotonic()<deadline:
                    time.sleep(.01)
                self.assertTrue(ready.is_file(), 'Confined child did not start')
                lease = module.OwnedChildObservation.capture(process)
                self.assertIsNone(lease.observe_exit())
                release.write_text('release')
                deadline = time.monotonic()+3
                result = lease.observe_exit()
                while result is None and time.monotonic()<deadline:
                    time.sleep(.01)
                    result = lease.observe_exit()
                self.assertEqual(result, module.ChildExit(17))
                self.assertEqual(lease.observe_exit(), result)
                self.assertIsNone(process.returncode)
                pid, status = os.waitpid(process.pid, os.WNOHANG)
                self.assertEqual(pid, process.pid)
                process.returncode = os.waitstatus_to_exitcode(status)
                self.assertEqual(process.returncode, 17)
                with self.assertRaises(module.OwnedChildObservationError):
                    lease.observe_exit()
            finally:
                if lease is not None:
                    lease.close()
                if process.returncode is None:
                    try:
                        process.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        process.kill(); process.wait(timeout=3)


if __name__ == '__main__':
    unittest.main()
