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
        self.pids = (identity.pid,)

    def identity(self, pid):
        self.calls.append(('identity', pid))
        return self.current

    def members(self, group):
        self.calls.append(('members', group))
        return self.pids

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


class MembershipTests(unittest.TestCase):
    setUp = ObservationTests.setUp
    capture = ObservationTests.capture
    def test_sorted_immutable_membership_and_root_exit(self):
        lease = self.capture()
        self.backend.pids = (12346, 12345)
        result = lease.observe_membership()
        self.assertEqual(result, module.GroupMembership((12345, 12346), None))
        with self.assertRaises(dataclasses.FrozenInstanceError):
            result.pids = ()
        self.backend.current = None
        self.backend.result = module.ChildExit(17)
        self.assertEqual(lease.observe_membership().root_exit, module.ChildExit(17))
        self.assertIsNone(self.process.returncode)

    def test_malformed_or_missing_root_membership_refuses(self):
        for value in ((), [12345], (12345, 12345), (12346,), (12345, True),
                      (12345, 0), (12345, 1 << 32), tuple(range(12345, 12475))):
            with self.subTest(value=value):
                lease = self.capture()
                self.backend.pids = value
                with self.assertRaises(module.OwnedChildObservationError):
                    lease.observe_membership()
                with self.assertRaises(module.OwnedChildObservationError):
                    lease.observe_exit()

    def test_changed_membership_or_root_exit_refuses(self):
        lease = self.capture()
        self.backend.members = mock.Mock(side_effect=[(12345,), (12345, 12346)])
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_membership()
        self.backend.members = mock.Mock(return_value=(12345,))
        lease = self.capture()
        self.backend.exit = mock.Mock(side_effect=[None, module.ChildExit(17)])
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_membership()

    def test_close_reap_and_native_refusal_during_membership_refuse(self):
        for effect in ('close', 'reap', 'refuse'):
            lease = self.capture()
            def read(group):
                if effect == 'close': lease.close()
                if effect == 'reap': self.process.returncode = 0
                if effect == 'refuse': raise OSError('refused')
                return (12345,)
            self.backend.members = read
            with self.assertRaises((module.OwnedChildObservationError, OSError)):
                lease.observe_membership()
            self.process.returncode = None

    def test_closed_lease_does_not_query_group(self):
        lease = self.capture()
        lease.close()
        self.backend.calls.clear()
        with self.assertRaises(module.OwnedChildObservationError):
            lease.observe_membership()
        self.assertEqual(self.backend.calls, [])


class MembershipDecodeTests(unittest.TestCase):
    def test_raw_pid_bytes_and_saturation_fail_closed(self):
        backend = object.__new__(module._DarwinBackend)
        for count in (-1, 0, 3, 4 * (module.MAX_GROUP_MEMBERS + 1), 999999):
            backend.proc = SimpleNamespace(proc_listpids=mock.Mock(return_value=count))
            with self.subTest(count=count), self.assertRaises(module.OwnedChildObservationError):
                backend.members(12345)
        def read(kind, group, data, size):
            self.assertEqual((kind, group, size), (2, 12345, 4 * (module.MAX_GROUP_MEMBERS + 1)))
            data[0], data[1] = 12345, 12346
            return 8
        backend.proc = SimpleNamespace(proc_listpids=read)
        self.assertEqual(backend.members(12345), (12345, 12346))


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


    def test_confined_descendant_membership_survives_root_exit(self):
        from generation_command import candidate_profile
        from test_candidate_confinement import native_python
        def until(test, seconds=4):
            deadline = time.monotonic() + seconds
            while time.monotonic() < deadline:
                if test():
                    return
                time.sleep(.01)
            self.fail('Bounded confined membership deadline')
        with tempfile.TemporaryDirectory(prefix='asg-owned-membership-') as temporary:
            root = Path(temporary).resolve()
            candidate, scratch = root/'candidate', root/'scratch'
            candidate.mkdir(); scratch.mkdir()
            profile = root/'candidate.sb'
            profile.write_text(candidate_profile(candidate, '/sdk', '/cache', scratch))
            ready, root_release = candidate/'ready', candidate/'root-release'
            child_release, done = candidate/'child-release', candidate/'done'
            code = ('import os,time\nfrom pathlib import Path\nbase=Path(' + repr(str(candidate)) + ')\n'
                    'def wait(name):\n deadline=time.monotonic()+8\n'
                    ' while not (base/name).exists() and time.monotonic()<deadline:time.sleep(.01)\n'
                    'child=os.fork()\nif child==0:\n'
                    ' (base/"ready").write_text(str(os.getpid()))\n wait("child-release")\n'
                    ' (base/"done").write_text("done")\n os._exit(0)\n'
                    'wait("root-release")\nos._exit(17)\n')
            process = subprocess.Popen(['/usr/bin/sandbox-exec', '-f', str(profile), native_python(), '-I', '-B', '-c', code],
                                       cwd=candidate, start_new_session=True, stdin=subprocess.DEVNULL,
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            lease = None
            try:
                until(ready.exists)
                child = int(ready.read_text())
                lease = module.OwnedChildObservation.capture(process)
                live = lease.observe_membership()
                self.assertEqual(live.pids, tuple(sorted((process.pid, child))))
                self.assertIsNone(live.root_exit)
                root_release.write_text('release')
                until(lambda: lease.observe_exit() == module.ChildExit(17))
                exited = lease.observe_membership()
                self.assertIn(child, exited.pids)
                self.assertEqual(exited.root_exit, module.ChildExit(17))
                self.assertIsNone(process.returncode)
                child_release.write_text('release')
                until(done.exists)
                # Wait only for this owned group to settle, without reaping its
                # root. A production observation itself never retries changes.
                until(lambda: lease._backend.members(process.pid) == (process.pid,))
                settled = lease.observe_membership()
                self.assertEqual(settled, module.GroupMembership((process.pid,), module.ChildExit(17)))
                process.wait(timeout=2)
                self.assertEqual(process.returncode, 17)
                with self.assertRaises(module.OwnedChildObservationError):
                    lease.observe_membership()
            finally:
                root_release.write_text('release'); child_release.write_text('release')
                if lease is not None:
                    lease.close()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill(); process.wait(timeout=2)
                if ready.exists():
                    until(done.exists, seconds=10)


if __name__ == '__main__':
    unittest.main()
