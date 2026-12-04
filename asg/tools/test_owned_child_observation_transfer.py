# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed owner-death refusal; no restart authority or orphan PID signalling."""
import hashlib
import json
import os
from pathlib import Path
import platform
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

MODULE = Path(__file__).with_name('owned_child_observation.py').resolve()
PARENT_BOUND = 4
CHILD_BOUND = 3
SETTLEMENT_BOUND = PARENT_BOUND + CHILD_BOUND + 1

# Every authored process has its own finite alarm. Neither orphan is signalled
# by the harness. A terminal handshake permits removing fixture files only;
# it is not an OS observation that every descendant ceased execution.
PARENT = r'''
import importlib.util,json,os,signal,subprocess,sys,time
from pathlib import Path
signal.alarm(4)
root=Path(sys.argv[1]);nonce=sys.argv[2]
spec=importlib.util.spec_from_file_location('owned_transfer_fixture',sys.argv[3])
m=importlib.util.module_from_spec(spec);sys.modules[spec.name]=m;spec.loader.exec_module(m)
child_source="import os,signal,sys,time;from pathlib import Path;signal.alarm(3);time.sleep(1.5);Path(sys.argv[1]).write_text(sys.argv[2]);os._exit(0)"
process=subprocess.Popen([sys.executable,'-I','-B','-c',child_source,str(root/'child-terminal'),nonce],start_new_session=True,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
lease=m.OwnedChildObservation.capture(process)
owner=os.getpid()
class Spy:
 calls=0
 def identity(self,*args):self.calls+=1;raise AssertionError('Unexpected inherited query')
 def exit(self,*args):self.calls+=1;raise AssertionError('Unexpected inherited query')
 def members(self,*args):self.calls+=1;raise AssertionError('Unexpected inherited query')
spy=Spy();lease._backend=spy
inheritor=os.fork()
if inheritor:os._exit(0)
signal.alarm(3)
report={'nonce':nonce,'ownerGoneObserved':False,'refused':False,'backendQueries':0,'observerFailed':False}
try:
 deadline=time.monotonic()+1
 while os.getppid()==owner and time.monotonic()<deadline:time.sleep(.005)
 report['ownerGoneObserved']=os.getppid()!=owner
 try:lease.observe_exit()
 except m.OwnedChildObservationError:report['refused']=True
except BaseException:
 report['observerFailed']=True
finally:
 report['backendQueries']=spy.calls
 (root/'inheritor-result.json').write_text(json.dumps(report))
 os._exit(0)
'''


def terminal_handshakes(root, nonce):
    try:
        report = json.loads((root / 'inheritor-result.json').read_text())
        return (report.get('nonce') == nonce and
                (root / 'child-terminal').read_text() == nonce)
    except (OSError, ValueError, TypeError, AttributeError):
        return False


def run_fixture(*, assert_parent=None):
    root = Path(tempfile.mkdtemp(prefix='asg-owner-transfer-')).resolve()
    nonce = secrets.token_hex(16)
    expires = time.monotonic() + SETTLEMENT_BOUND
    parent = None
    try:
        parent = subprocess.Popen(
            [sys.executable, '-I', '-B', '-c', PARENT, str(root), nonce, str(MODULE)],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL)
        parent.wait(timeout=PARENT_BOUND + 1)
        if assert_parent is not None:
            assert_parent(parent.returncode)  # Negative fixture validation seam.
        if parent.returncode != 0:
            raise AssertionError('Owned fixture parent did not settle successfully')
        while time.monotonic() < expires and not terminal_handshakes(root, nonce):
            time.sleep(.01)
        if not terminal_handshakes(root, nonce):
            raise AssertionError('Fixture terminal handshakes unavailable; private folder retained')
        return json.loads((root / 'inheritor-result.json').read_text())
    finally:
        if parent is not None and parent.returncode is None:
            parent.kill()  # Only this still-retained direct Popen handle.
            parent.wait(timeout=2)
        # Always settle before validation errors propagate. Unknown handshakes
        # retain the private folder; never erase a target still possibly in use.
        while time.monotonic() < expires and not terminal_handshakes(root, nonce):
            time.sleep(.01)
        if terminal_handshakes(root, nonce):
            shutil.rmtree(root)


@unittest.skipUnless(sys.platform == 'darwin' and platform.machine() == 'arm64',
                     'Actual inherited lease fixture requires Darwin ARM64; unavailable acceptance is deferred under #400.')
class OwnedChildTransferTests(unittest.TestCase):
    def test_owner_death_refuses_inherited_lease_before_backend_queries(self):
        source = hashlib.sha256(MODULE.read_bytes()).hexdigest()
        report = run_fixture()
        self.assertTrue(report['ownerGoneObserved'])
        self.assertTrue(report['refused'])
        self.assertFalse(report['observerFailed'])
        self.assertEqual(report['backendQueries'], 0)
        self.assertEqual(hashlib.sha256(MODULE.read_bytes()).hexdigest(), source)


    def test_early_observer_failure_waits_for_fixture_handshakes_before_removal(self):
        remove = shutil.rmtree
        removed = []

        def checked_remove(root):
            nonce = (root / 'child-terminal').read_text()
            self.assertTrue(terminal_handshakes(root, nonce))
            removed.append(True)
            remove(root)

        def fail_parent(_):
            raise AssertionError('Fixed injected observer validation failure')

        with patch.object(shutil, 'rmtree', side_effect=checked_remove):
            with self.assertRaisesRegex(AssertionError, '^Fixed injected observer validation failure$'):
                run_fixture(assert_parent=fail_parent)
        self.assertEqual(removed, [True])


if __name__ == '__main__':
    unittest.main()
