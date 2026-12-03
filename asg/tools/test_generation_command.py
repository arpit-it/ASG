# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha

import contextlib
import io
import importlib.util
import os
import json
import subprocess
from pathlib import Path
import sys
import tempfile
import time
import threading
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location('generation_command', Path(__file__).with_name('generation_command.py'))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class CommandOutputLifetimeTests(unittest.TestCase):
    def test_open_writer_cannot_delay_or_publish_success(self):
        read_fd,writer=os.pipe();stream=os.fdopen(read_fd,'rb')
        process=mock.Mock(pid=12345,returncode=None,stdout=stream)
        process.wait.side_effect=lambda timeout:setattr(process,'returncode',0)
        lock=threading.Lock();released=False
        def release():
            nonlocal released
            with lock:
                if not released:
                    os.close(writer);released=True
        timer=threading.Timer(.8,release)
        before={sig:module.signal.getsignal(sig) for sig in (module.signal.SIGTERM,module.signal.SIGINT)}
        try:
            os.write(writer,b'last command output');timer.start()
            with tempfile.TemporaryDirectory() as temporary, \
                    mock.patch.object(module,'_nonreaping_wait',return_value=lambda pid:0), \
                    mock.patch.object(module.subprocess,'Popen',return_value=process), \
                    mock.patch.object(module.os,'killpg'):
                started=time.monotonic();result=module.run('never-executed',[],temporary,1);elapsed=time.monotonic()-started
            self.assertLess(elapsed,.4,'packaged command waited for writer EOF')
            self.assertEqual(set(result),{'exitCode','output','timedOut','outputLimitExceeded','cancelled','outputIncomplete'})
            self.assertEqual(result['exitCode'],0)
            self.assertIs(result['outputIncomplete'],True)
            self.assertEqual(result['output'],'last command output')
            self.assertFalse(result['cancelled'] or result['timedOut'] or result['outputLimitExceeded'])
            with tempfile.TemporaryDirectory(prefix='asg-unsettled-receipt-') as temporary:
                root=Path(temporary).resolve()
                candidate,sdk,receipts=[root/name for name in ('candidate','sdk','receipts')]
                candidate.mkdir();sdk.mkdir();receipts.mkdir(mode=0o700)
                context={'version':1,'dispatchId':'candidate-p-1:3','sourceFingerprint':'a'*64,
                         'approvalFingerprint':'b'*64,'executionFingerprint':'c'*64,'hostSessionId':'host-session'}
                (receipts/'context.json').write_text(json.dumps(context))
                receipt=module.CompletionReceipt(receipts,candidate,sdk,'resolve')
                try:receipt.publish(result)
                finally:receipt.close()
                saved=json.loads((receipts/'resolve.result.json').read_text())
                self.assertEqual(saved['result'],result)
                self.assertEqual(saved['cleanup'],'unknown')
            self.assertTrue(stream.closed)
            self.assertEqual({sig:module.signal.getsignal(sig) for sig in before},before)
        finally:
            release();timer.cancel();timer.join(1);stream.close()
            for sig,handler in before.items():module.signal.signal(sig,handler)


class RetainedRootTests(unittest.TestCase):
    def execute(self, *, query=None, signal_effect=None, timeout=5, factory_error=None, close_error=False, launch_observer=None):
        events = []
        class BrokenClose(io.BufferedReader):
            def close(self):
                if self.closed:
                    return
                super().close()
                raise OSError('owned output close failed')
        read_fd,writer=os.pipe();os.write(writer,b'finished');os.close(writer)
        raw=os.fdopen(read_fd,'rb',buffering=0)
        output = BrokenClose(raw) if close_error else io.BufferedReader(raw)
        process = mock.Mock(pid=12345, returncode=None, stdout=output)
        process.poll.side_effect = AssertionError('Root must not be reaped by poll')
        def wait(timeout):
            events.append('reap')
            process.returncode = 17
            return 17
        process.wait.side_effect = wait
        def observe(pid):
            self.assertEqual(pid, 12345)
            self.assertIsNone(process.returncode)
            events.append('observe')
            return 17 if query is None else query()
        def send(pid, sig):
            self.assertEqual(pid, 12345)
            self.assertIsNone(process.returncode, 'Group signal after root reap')
            events.append(('signal', sig))
            if signal_effect:
                signal_effect()
        with mock.patch.object(module, '_nonreaping_wait',
                               side_effect=factory_error, return_value=observe), \
                mock.patch.object(module.subprocess, 'Popen', return_value=process) as launch, \
                mock.patch.object(module.os, 'killpg', side_effect=send) as kill:
            try:
                result = module.run('fixed-tool', ['fixed-argument'], '/candidate', timeout, launch_observer=launch_observer)
            except Exception as error:
                if not launch.call_count:
                    output.close()
                return error, events, process, launch.call_count, kill.call_count
        return result, events, process, launch.call_count, kill.call_count

    def test_output_close_failure_restores_stop_handlers_after_reap(self):
        previous = {sig: module.signal.getsignal(sig) for sig in (module.signal.SIGTERM, module.signal.SIGINT)}
        try:
            result, events, process, _, signals = self.execute(close_error=True)
            self.assertIsInstance(result, OSError)
            self.assertEqual(str(result), 'owned output close failed')
            self.assertEqual(signals, 2)
            self.assertEqual(events[-1], 'reap')
            self.assertTrue(process.stdout.closed)
            self.assertEqual({sig: module.signal.getsignal(sig) for sig in previous}, previous)
        finally:
            for sig, handler in previous.items():
                module.signal.signal(sig, handler)

    def test_output_close_failure_restores_stop_handlers_after_lost_ownership(self):
        previous = {sig: module.signal.getsignal(sig) for sig in (module.signal.SIGTERM, module.signal.SIGINT)}
        def lost():
            raise ChildProcessError('not waitable')
        try:
            result, _, process, _, signals = self.execute(query=lost, close_error=True)
            self.assertIsInstance(result, OSError)
            self.assertEqual(signals, 0)
            process.wait.assert_not_called()
            self.assertEqual({sig: module.signal.getsignal(sig) for sig in previous}, previous)
        finally:
            for sig, handler in previous.items():
                module.signal.signal(sig, handler)

    def test_fast_exit_is_reaped_only_after_last_group_signal(self):
        result, events, process, launched, signals = self.execute()
        self.assertEqual(result['exitCode'], 17)
        self.assertEqual(result['output'], 'finished')
        self.assertEqual((launched, signals), (1, 2))
        self.assertEqual(events[-1], 'reap')
        self.assertEqual(process.wait.call_count, 1)
        process.poll.assert_not_called()

    def test_exited_group_permission_error_never_polls_or_signals_after_reap(self):
        def refused():
            raise PermissionError('empty group')
        result, events, process, _, signals = self.execute(signal_effect=refused)
        self.assertEqual(result['exitCode'], 17)
        self.assertEqual(signals, 2)
        self.assertEqual(events[-1], 'reap')
        process.poll.assert_not_called()

    def test_observation_publication_consumes_deadline_even_for_exited_root(self):
        clock = [0.0]
        def observe():
            clock[0] = 2.0
        with mock.patch.object(module.time, 'monotonic', side_effect=lambda: clock[0]):
            result, _, _, _, _ = self.execute(timeout=1, launch_observer=observe)
        self.assertIs(result['timedOut'], True)
        self.assertEqual(result['exitCode'], -1)

    def test_lost_ownership_does_not_publish_launch_observation(self):
        observer = mock.Mock()
        def lost():
            raise ChildProcessError('Owned child is no longer retained')
        result, _, _, _, signals = self.execute(query=lost, launch_observer=observer)
        self.assertIsInstance(result, ChildProcessError)
        observer.assert_not_called()
        self.assertEqual(signals, 0)

    def test_lost_kernel_ownership_prevents_group_signals(self):
        def lost():
            raise ChildProcessError('not waitable')
        result, _, process, _, signals = self.execute(query=lost)
        self.assertIsInstance(result, ChildProcessError)
        self.assertEqual(signals, 0)
        process.wait.assert_not_called()
        process.poll.assert_not_called()
        self.assertTrue(process.stdout.closed)

    def test_unsupported_wait_refuses_before_launch(self):
        result, _, _, launched, signals = self.execute(factory_error=RuntimeError('unsupported'))
        self.assertIsInstance(result, RuntimeError)
        self.assertEqual((launched, signals), (0, 0))

    def test_deadline_preserves_failure_and_reaps_after_cleanup(self):
        values = iter((None, 17, 17, 17))
        result, events, _, _, signals = self.execute(query=lambda: next(values), timeout=0)
        self.assertTrue(result['timedOut'])
        self.assertEqual(result['exitCode'], -1)
        self.assertEqual(signals, 2)
        self.assertEqual(events[-1], 'reap')

    def test_posix_wait_uses_exact_nonreaping_flags_and_decodes_exit(self):
        info = mock.Mock(si_pid=12345, si_code=1, si_status=17)
        with mock.patch.object(module.sys, 'platform', 'linux'), \
                mock.patch.object(module.os, 'waitid', return_value=info, create=True) as wait, \
                mock.patch.object(module.os, 'P_PID', 1, create=True):
            self.assertEqual(module._nonreaping_wait()(12345), 17)
            wait.assert_called_once_with(os.P_PID, 12345, os.WEXITED | os.WNOHANG | os.WNOWAIT)
            info.si_pid = 999
            with self.assertRaises(ChildProcessError):
                module._nonreaping_wait()(12345)


@unittest.skipUnless(os.name == "posix", "POSIX process groups required")
class CommandTests(unittest.TestCase):
    def test_success_failure_and_exact_output_boundary(self):
        with tempfile.TemporaryDirectory() as directory:
            result = module.run(sys.executable, ['-c', 'import sys; sys.stdout.write("x" * 65536)'], directory, 5)
            self.assertEqual(result['exitCode'], 0)
            self.assertEqual(len(result['output']), 65536)
            self.assertFalse(result['timedOut'])
            self.assertFalse(result['outputLimitExceeded'])
            self.assertFalse(result['cancelled'])
            result = module.run(sys.executable, ['-c', 'raise SystemExit(7)'], directory, 5)
            self.assertEqual(result['exitCode'], 7)
    def test_output_exhaustion_kills_descendants_and_stops_before_deadline(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = str(Path(directory) / 'unexpected')
            child = 'import time; from pathlib import Path; time.sleep(1); Path(' + repr(marker) + ').write_text("bad")'
            parent = 'import subprocess,sys,time; subprocess.Popen([sys.executable,"-c",' + repr(child) + ']); sys.stdout.write("x" * 65537); sys.stdout.flush(); time.sleep(10)'
            started = time.monotonic()
            result = module.run(sys.executable, ['-c', parent], directory, 5)
            self.assertLess(time.monotonic() - started, 4)
            self.assertTrue(result['outputLimitExceeded'])
            self.assertFalse(result['timedOut'])
            self.assertNotEqual(result['exitCode'], 0)
            self.assertEqual(len(result['output']), 65536)
            time.sleep(1.1)
            self.assertFalse(Path(marker).exists())

    def test_exited_zero_command_over_limit_is_still_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            for stream in ('stdout', 'stderr'):
                result = module.run(sys.executable, ['-c', 'import sys; sys.' + stream + '.write("x" * 65537)'], directory, 5)
                self.assertTrue(result['outputLimitExceeded'])
                self.assertNotEqual(result['exitCode'], 0)
                self.assertFalse(result['timedOut'])

    def test_timeout_kills_owned_descendant_before_it_writes(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = str(Path(directory) / 'unexpected')
            child = 'import time; from pathlib import Path; time.sleep(1); Path(' + repr(marker) + ').write_text("bad")'
            parent = 'import subprocess,sys,time; subprocess.Popen([sys.executable,"-c",' + repr(child) + ']); time.sleep(5)'
            result = module.run(sys.executable, ['-c', parent], directory, 0.15)
            self.assertTrue(result['timedOut'])
            time.sleep(1.1)
            self.assertFalse(Path(marker).exists())
    def test_permission_error_for_exited_group_does_not_mask_success(self):
        with tempfile.TemporaryDirectory() as directory:
            with mock.patch.object(module.os, 'killpg', side_effect=PermissionError('empty group')):
                result = module.run(sys.executable, ['-c', 'print("finished")'], directory, 5)
            self.assertEqual(result['exitCode'], 0)
            self.assertIn('finished', result['output'])
    def test_signal_cancellation_is_explicit_and_kills_descendants(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = str(Path(directory) / 'unexpected')
            descendant = 'import time; from pathlib import Path; time.sleep(1); Path(' + repr(marker) + ').write_text("bad")'
            child = 'import subprocess,sys,os,signal,time; subprocess.Popen([sys.executable,"-c",' + repr(descendant) + ']); print("started",flush=True); os.kill(os.getppid(),signal.SIGTERM); time.sleep(10)'
            runner = 'import sys; sys.path.insert(0,' + repr(str(Path(__file__).parent)) + '); import generation_command as g; import json; print(json.dumps(g.run(sys.executable,["-c",' + repr(child) + '],' + repr(directory) + ',5)))'
            completed = subprocess.run([sys.executable, '-c', runner], capture_output=True, text=True, timeout=8)
            self.assertEqual(completed.returncode, 0, completed.stderr)
            result = json.loads(completed.stdout)
            self.assertTrue(result['cancelled'])
            self.assertFalse(result['timedOut'])
            self.assertNotEqual(result['exitCode'], 0)
            self.assertIn('started', result['output'])
            time.sleep(1.1)
            self.assertFalse(Path(marker).exists())

    def test_parent_loss_is_cancellation_even_when_child_exits_zero(self):
        with tempfile.TemporaryDirectory() as directory:
            ready = Path(directory) / 'ready'
            child = 'import signal,time,sys; from pathlib import Path; signal.signal(signal.SIGTERM,lambda *_: (print("stopped",flush=True),sys.exit(0))); Path(' + repr(str(ready)) + ').touch(); time.sleep(10)'
            with mock.patch.object(module.os, 'getppid', side_effect=lambda: 999 if ready.exists() else 123):
                result = module.run(sys.executable, ['-c', child], directory, 5, parent_pid=123)
            self.assertTrue(result['cancelled'])
            self.assertFalse(result['timedOut'])
            self.assertNotEqual(result['exitCode'], 0)
            self.assertIn('stopped', result['output'])

    def test_actual_parent_exit_cancels_helper_and_cleans_descendant(self):
        with tempfile.TemporaryDirectory(prefix='asg-parent-crash-') as directory:
            root = Path(directory).resolve()
            ready, marker = [root / name for name in ('ready', 'unexpected')]
            project, sdk, receipts = [root / name for name in ('candidate', 'sdk', 'receipts')]
            project.mkdir(); sdk.mkdir(); receipts.mkdir(mode=0o700)
            context = {'version': 1, 'dispatchId': 'candidate-p-1:3', 'sourceFingerprint': 'a' * 64,
                       'approvalFingerprint': 'b' * 64, 'executionFingerprint': 'c' * 64, 'hostSessionId': 'host-session'}
            (receipts / 'context.json').write_text(json.dumps(context))
            result_path = receipts / 'resolve.result.json'
            descendant = ('import time; from pathlib import Path; time.sleep(1); Path('
                          + repr(str(marker)) + ').write_text("unexpected")')
            tool = ('import subprocess,sys,time; from pathlib import Path; '
                    'subprocess.Popen([sys.executable,"-c",' + repr(descendant) + ']); '
                    'print("started",flush=True); Path(' + repr(str(ready)) + ').touch(); time.sleep(10)')
            helper = root / 'helper.py'
            helper.write_text(
                'import sys,os,json; from pathlib import Path\n'
                'sys.path.insert(0,' + repr(str(Path(__file__).parent)) + ')\n'
                'import generation_command as g\n'
                'receipt=g.CompletionReceipt(' + repr(str(receipts)) + ',' + repr(str(project)) + ',' + repr(str(sdk)) + ',"resolve")\n'
                'result=g.run(sys.executable,["-c",' + repr(tool) + '],'
                + repr(str(project)) + ',5,parent_pid=int(sys.argv[1]))\n'
                'receipt.publish(result); receipt.close()\n')
            supervisor = root / 'supervisor.py'
            supervisor.write_text(
                'import subprocess,sys,os,time; from pathlib import Path\n'
                'helper=subprocess.Popen([sys.executable,"-I","-B",' + repr(str(helper))
                + ',str(os.getpid())],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)\n'
                'deadline=time.monotonic()+4\n'
                'while not Path(' + repr(str(ready)) + ').exists():\n'
                '    if helper.poll() is not None or time.monotonic()>deadline:\n'
                '        helper.terminate(); helper.wait(timeout=8); raise SystemExit(2)\n'
                '    time.sleep(0.01)\n'
                '# Actual parent death: the owned helper is deliberately not reaped here.\n'
                'os._exit(0)\n')
            completed = subprocess.run([sys.executable, '-I', '-B', str(supervisor)],
                                       capture_output=True, text=True, timeout=15)
            self.assertEqual(completed.returncode, 0, completed.stderr)
            deadline = time.monotonic() + 15
            while not result_path.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(result_path.exists(), 'Owned helper did not finish within its bounded deadline')
            saved_receipt = json.loads(result_path.read_text())
            self.assertEqual(saved_receipt['context'], context)
            self.assertEqual(saved_receipt['cleanup'], 'unknown')
            result = saved_receipt['result']
            self.assertTrue(result['cancelled'])
            self.assertFalse(result['timedOut'])
            self.assertNotEqual(result['exitCode'], 0)
            self.assertIn('started', result['output'])
            time.sleep(1.1)
            self.assertFalse(marker.exists(), 'Descendant survived parent-loss cleanup')

    def test_lost_parent_before_launch_creates_no_tool_or_exit_result(self):
        with mock.patch.object(module.os, 'getppid', return_value=456), \
                mock.patch.object(module.subprocess, 'Popen') as launch:
            with self.assertRaises(InterruptedError):
                module.run(sys.executable, ['-c', 'raise SystemExit(0)'], tempfile.gettempdir(), 3, parent_pid=123)
            launch.assert_not_called()

    def test_completion_receipt_refuses_duplicate_context_members_before_publication(self):
        for duplicate in ('"version":1,', '"ver\\u0073ion":1,', '"dispatchId":"foreign:9",'):
            with self.subTest(duplicate=duplicate), tempfile.TemporaryDirectory(prefix='asg-receipt-duplicate-') as temporary:
                root = Path(temporary).resolve()
                project, sdk, receipts = [root / name for name in ('candidate', 'sdk', 'receipts')]
                project.mkdir(); sdk.mkdir(); receipts.mkdir(mode=0o700)
                context = {'version': 1, 'dispatchId': 'candidate-p-1:3',
                           'sourceFingerprint': 'a' * 64, 'approvalFingerprint': 'b' * 64,
                           'executionFingerprint': 'c' * 64, 'hostSessionId': 'host-one'}
                raw = '{' + duplicate + json.dumps(context)[1:]
                (receipts / 'context.json').write_text(raw)
                with self.assertRaises(ValueError):
                    module.CompletionReceipt(receipts, project, sdk, 'resolve')
                self.assertEqual((receipts / 'context.json').read_text(), raw)
                self.assertEqual(sorted(p.name for p in receipts.iterdir()), ['context.json'])

    def test_launch_envelope_preflight_fits_metadata_reader_budget(self):
        with tempfile.TemporaryDirectory(prefix='asg-intent-budget-') as temporary:
            root = Path(temporary).resolve()
            project, sdk = root / 'candidate', root / 'sdk'
            project.mkdir(); sdk.mkdir()
            context = {'version': 1, 'dispatchId': 'owned:1', 'sourceFingerprint': 'a' * 64,
                       'approvalFingerprint': 'b' * 64, 'executionFingerprint': 'c' * 64,
                       'hostSessionId': 'd' * 64}
            one = {'version': 1, 'context': context, 'operation': 'resolve',
                   'observation': 'commandRootCreated'}
            digits = 4096 - len(json.dumps(one, separators=(',', ':')).encode('ascii')) + 1
            for extra in (0, 1, 46):
                folder = root / str(extra); folder.mkdir(mode=0o700)
                value = {**context, 'dispatchId': 'owned:' + '1' * (digits + extra)}
                raw = json.dumps(value, separators=(',', ':'))
                self.assertLessEqual(len(raw.encode('ascii')), 4096)
                (folder / 'context.json').write_text(raw)
                if extra == 0:
                    writer = module.CompletionReceipt(folder, project, sdk, 'resolve')
                    try:
                        self.assertLess((folder / 'resolve.intent.json').stat().st_size, 4096)
                        writer.observe_launch()
                        self.assertEqual((folder / 'resolve.launch.json').stat().st_size, 4096)
                        writer.publish({'exitCode': 7, 'output': 'synthetic no-command fixture',
                                        'timedOut': False, 'cancelled': False, 'outputLimitExceeded': False})
                    finally:
                        writer.close()
                    self.assertEqual(json.loads((folder / 'resolve.result.json').read_text())['cleanup'], 'unknown')
                else:
                    with self.assertRaisesRegex(ValueError, 'Oversized completion receipt'):
                        module.CompletionReceipt(folder, project, sdk, 'resolve')
                    self.assertEqual([p.name for p in folder.iterdir()], ['context.json'])
                    arguments = ['generation_command.py', '--operation', 'resolve', '--confined',
                                 '--sdk', str(sdk), '--directory', str(project),
                                 '--completion-receipts', str(folder), '--owner-pid', str(os.getppid())]
                    with mock.patch.object(sys, 'argv', arguments), \
                            mock.patch.object(module, 'confined_operation') as dispatch, \
                            mock.patch.object(module.subprocess, 'Popen') as launch:
                        with self.assertRaisesRegex(ValueError, 'Oversized completion receipt'):
                            module.main()
                        dispatch.assert_not_called()
                        launch.assert_not_called()
                    self.assertEqual([p.name for p in folder.iterdir()], ['context.json'])

    @contextlib.contextmanager
    def launch_receipt_fixture(self):
        with tempfile.TemporaryDirectory(prefix='asg-launch-observation-') as temporary:
            root = Path(temporary).resolve()
            project, sdk, receipts = [root / name for name in ('candidate', 'sdk', 'receipts')]
            project.mkdir(); sdk.mkdir(); receipts.mkdir(mode=0o700)
            context = {'version': 1, 'dispatchId': 'candidate-p-1:3', 'sourceFingerprint': 'a' * 64,
                       'approvalFingerprint': 'b' * 64, 'executionFingerprint': 'c' * 64,
                       'hostSessionId': 'host-session'}
            (receipts / 'context.json').write_text(json.dumps(context))
            yield project, sdk, receipts, context

    def test_launch_observation_follows_retained_query_and_preserves_result_wire(self):
        with self.launch_receipt_fixture() as (project, sdk, receipts, context):
            writer = module.CompletionReceipt(receipts, project, sdk, 'resolve')
            observed = []
            query = module._nonreaping_wait()
            def retain(pid):
                value = query(pid)
                observed.append('query')
                return value
            def observe():
                self.assertEqual(observed[-1], 'query')
                self.assertTrue((receipts / 'resolve.intent.json').exists())
                self.assertFalse((receipts / 'resolve.result.json').exists())
                writer.observe_launch()
                observed.append('publication')
            try:
                with mock.patch.object(module, '_nonreaping_wait', return_value=retain):
                    result = module.run(sys.executable, ['-I', '-B', '-c', 'print("fixed")'],
                                        project, 3, launch_observer=observe)
                self.assertIn('publication', observed)
                self.assertEqual(set(result), {'exitCode', 'output', 'timedOut',
                                               'outputLimitExceeded', 'cancelled'})
                self.assertEqual(result['exitCode'], 0)
                self.assertEqual(json.loads((receipts / 'resolve.launch.json').read_text()),
                                 {'version': 1, 'context': context, 'operation': 'resolve',
                                  'observation': 'commandRootCreated'})
                writer.publish(result)
                self.assertEqual(json.loads((receipts / 'resolve.result.json').read_text())['cleanup'], 'unknown')
            finally:
                writer.close()

    def test_fast_exited_retained_root_can_publish_before_reap(self):
        with self.launch_receipt_fixture() as (project, sdk, receipts, _):
            writer = module.CompletionReceipt(receipts, project, sdk, 'resolve')
            real_start = module.subprocess.Popen
            query = module._nonreaping_wait()
            children = []
            def start(*args, **kwargs):
                child = real_start(*args, **kwargs)
                children.append(child)
                deadline = time.monotonic() + 2
                while query(child.pid) is None:
                    if time.monotonic() >= deadline:
                        raise RuntimeError('Fixed child exit deadline')
                    time.sleep(.005)
                return child  # Still waitable; never poll/wait before publication.
            def observe():
                self.assertIsNone(children[0].returncode)
                self.assertEqual(query(children[0].pid), 0)
                writer.observe_launch()
            try:
                with mock.patch.object(module.subprocess, 'Popen', side_effect=start):
                    result = module.run(sys.executable, ['-I', '-B', '-c', 'pass'],
                                        project, 3, launch_observer=observe)
                self.assertEqual(result['exitCode'], 0)
                self.assertEqual(children[0].returncode, 0)
                self.assertTrue((receipts / 'resolve.launch.json').is_file())
            finally:
                writer.close()
                for child in children:
                    if child.returncode is None:
                        child.kill(); child.wait(timeout=2)
                    child.stdout.close()

    def test_failed_spawn_never_calls_launch_observer(self):
        with self.launch_receipt_fixture() as (project, sdk, receipts, _):
            writer = module.CompletionReceipt(receipts, project, sdk, 'resolve')
            observer = mock.Mock(wraps=writer.observe_launch)
            try:
                with mock.patch.object(module.subprocess, 'Popen', side_effect=OSError('fixed spawn refusal')):
                    with self.assertRaises(OSError):
                        module.run('not-executed', [], project, 3, launch_observer=observer)
                observer.assert_not_called()
                self.assertTrue((receipts / 'resolve.intent.json').is_file())
                self.assertFalse((receipts / 'resolve.launch.json').exists())
                self.assertFalse((receipts / 'resolve.result.json').exists())
            finally:
                writer.close()

    def test_launch_publication_failure_reaps_owned_root_and_refuses_privately(self):
        with self.launch_receipt_fixture() as (project, sdk, receipts, _):
            writer = module.CompletionReceipt(receipts, project, sdk, 'resolve')
            real_start = module.subprocess.Popen
            children = []
            def start(*args, **kwargs):
                child = real_start(*args, **kwargs); children.append(child); return child
            try:
                with mock.patch.object(module.subprocess, 'Popen', side_effect=start), \
                        mock.patch.object(writer, '_publish', side_effect=OSError('PRIVATE_PUBLICATION')):
                    with self.assertRaisesRegex(RuntimeError, '^Command-root observation could not be retained$'):
                        module.run(sys.executable, ['-I', '-B', '-c', 'import time; time.sleep(5)'],
                                   project, 3, launch_observer=writer.observe_launch)
                self.assertIsNotNone(children[0].returncode)
                self.assertTrue(children[0].stdout.closed)
                self.assertEqual(sorted(p.name for p in receipts.iterdir()), ['context.json', 'resolve.intent.json'])
            finally:
                writer.close()
                for child in children:
                    if child.returncode is None:
                        child.kill(); child.wait(timeout=2)
                    child.stdout.close()

    def test_launch_observation_is_exclusive_context_bound_and_closed_after_release(self):
        with self.launch_receipt_fixture() as (project, sdk, receipts, context):
            writer = module.CompletionReceipt(receipts, project, sdk, 'resolve')
            try:
                writer.observe_launch()  # Synthetic publication-unit fixture, no process claim.
                saved = (receipts / 'resolve.launch.json').read_bytes()
                with self.assertRaises(FileExistsError):
                    writer.observe_launch()
                self.assertEqual((receipts / 'resolve.launch.json').read_bytes(), saved)
                changed = {**context, 'hostSessionId': 'different-host'}
                (receipts / 'context.json').write_text(json.dumps(changed))
                with self.assertRaisesRegex(ValueError, '^Completion receipt context changed$'):
                    writer.observe_launch()
                self.assertEqual((receipts / 'resolve.launch.json').read_bytes(), saved)
            finally:
                writer.close()
            with self.assertRaisesRegex(ValueError, '^Closed completion receipt$'):
                writer.observe_launch()

    def test_cli_observer_is_wired_only_through_ordinary_confined_receipt_path(self):
        with self.launch_receipt_fixture() as (project, sdk, receipts, _):
            arguments = ['generation_command.py', '--operation', 'resolve', '--confined',
                         '--sdk', str(sdk), '--directory', str(project),
                         '--completion-receipts', str(receipts), '--owner-pid', str(os.getppid())]
            def confined(directory, sdk_path, operation, timeout, parent_pid, **kwargs):
                self.assertEqual(set(kwargs), {'launch_observer'})
                self.assertTrue(callable(kwargs['launch_observer']))
                return module.run(sys.executable, ['-I', '-B', '-c', 'pass'], directory,
                                  3, parent_pid, launch_observer=kwargs['launch_observer'])
            with mock.patch.object(sys, 'argv', arguments), \
                    mock.patch.object(module, 'confined_operation', side_effect=confined), \
                    contextlib.redirect_stdout(io.StringIO()):
                module.main()
            self.assertTrue((receipts / 'resolve.launch.json').is_file())
            self.assertTrue((receipts / 'resolve.result.json').is_file())
            for options in ({'offline': True}, {'test_file': 'test/x_test.dart', 'test_name': 'fixed'}):
                with self.assertRaisesRegex(ValueError, '^Launch observation requires ordinary confined verification$'):
                    module.confined_operation(project, sdk, 'test', 3, os.getppid(),
                                              launch_observer=lambda: None, **options)

    def test_confined_operation_forwards_observer_to_fixed_supervisor(self):
        with self.launch_receipt_fixture() as (project, sdk, _, _):
            cache = project.parent / 'external-cache'; cache.mkdir()
            for relative in ('bin/cache/dart-sdk/bin/dart', 'bin/cache/flutter_tools.snapshot',
                             'packages/flutter_tools/.dart_tool/package_config.json', 'bin/cache/lockfile'):
                target = sdk / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text('fixed initialized-SDK fixture; never executed')
            original_is_file = Path.is_file
            def is_file(value):
                return str(value) == '/usr/bin/sandbox-exec' or original_is_file(value)
            observer = mock.Mock()
            result = {'exitCode': 7, 'output': 'fixed fixture', 'timedOut': False,
                      'outputLimitExceeded': False, 'cancelled': False}
            with mock.patch.dict(os.environ, {'PUB_CACHE': str(cache)}), \
                    mock.patch.object(module.platform, 'system', return_value='Darwin'), \
                    mock.patch.object(Path, 'is_file', is_file), \
                    mock.patch.object(module, 'run', return_value=result) as run:
                self.assertEqual(module.confined_operation(project, sdk, 'analyze', 3, os.getppid(),
                                                          launch_observer=observer), result)
            self.assertEqual(run.call_args.args[0], '/usr/bin/sandbox-exec')
            self.assertEqual(run.call_args.kwargs, {'launch_observer': observer})
            self.assertEqual(run.call_args.args[2], str(project))
            observer.assert_not_called()  # The mocked boundary establishes no creation observation.

    def test_process_creation_before_launch_publication_crash_remains_ambiguous(self):
        with self.launch_receipt_fixture() as (project, sdk, receipts, _):
            marker = project / 'fixed-side-effect'
            script = '\n'.join([
                'import sys,os,time',
                'from pathlib import Path',
                'sys.path.insert(0,' + repr(str(Path(__file__).parent)) + ')',
                'import generation_command as g',
                'receipt=g.CompletionReceipt(' + repr(str(receipts)) + ',' + repr(str(project)) + ',' + repr(str(sdk)) + ',"resolve")',
                'query=g._nonreaping_wait()',
                'def crash_before_observation(pid):',
                '    deadline=time.monotonic()+2',
                '    while query(pid) is None:',
                '        if time.monotonic()>deadline: os._exit(20)',
                '        time.sleep(.005)',
                '    os._exit(19)',
                'g._nonreaping_wait=lambda:crash_before_observation',
                'g.run(sys.executable,["-I","-B","-c",' + repr('from pathlib import Path; Path(' + repr(str(marker)) + ').write_text("once")') + '],'
                + repr(str(project)) + ',3,launch_observer=receipt.observe_launch)',
            ])
            result = subprocess.run([sys.executable, '-I', '-B', '-c', script],
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 19)
            self.assertEqual(marker.read_text(), 'once')
            self.assertEqual(sorted(p.name for p in receipts.iterdir()), ['context.json', 'resolve.intent.json'])

    def test_completion_receipt_is_exclusive_bounded_and_preserves_actual_result(self):
        with tempfile.TemporaryDirectory(prefix='asg-receipt-') as temporary:
            root = Path(temporary).resolve()
            project, sdk, receipts = [root / name for name in ('candidate', 'sdk', 'receipts')]
            project.mkdir(); sdk.mkdir(); receipts.mkdir(mode=0o700)
            context = {'version': 1, 'dispatchId': 'candidate-p-1:3', 'sourceFingerprint': 'a' * 64,
                       'approvalFingerprint': 'b' * 64, 'executionFingerprint': 'c' * 64, 'hostSessionId': 'host-session'}
            (receipts / 'context.json').write_text(json.dumps(context))
            writer = module.CompletionReceipt(receipts, project, sdk, 'resolve')
            try:
                self.assertTrue((receipts / 'resolve.intent.json').is_file())
                with self.assertRaises(FileExistsError):
                    module.CompletionReceipt(receipts, project, sdk, 'resolve')
                result = module.run(sys.executable, ['-c', 'print("actual"); raise SystemExit(7)'], project, 3)
                writer.publish(result)
                saved = (receipts / 'resolve.result.json').read_bytes()
                receipt = json.loads(saved)
                self.assertEqual(receipt['context'], context)
                self.assertEqual(receipt['result']['exitCode'], 7)
                self.assertEqual(receipt['result']['output'], 'actual\n')
                self.assertEqual(receipt['cleanup'], 'unknown')
                with self.assertRaises(FileExistsError):
                    writer.publish(result)
                self.assertEqual((receipts / 'resolve.result.json').read_bytes(), saved)
            finally:
                writer.close()
            with self.assertRaises(ValueError):
                writer.publish(result)
            refused = subprocess.run([sys.executable, '-B', str(Path(__file__).with_name('generation_command.py')),
                                      '--operation', 'test', '--sdk', str(sdk), '--directory', str(project),
                                      '--completion-receipts', str(receipts)], capture_output=True, text=True, timeout=5)
            self.assertNotEqual(refused.returncode, 0)
            self.assertIn('ordinary confined', refused.stderr)
            self.assertFalse((receipts / 'test.intent.json').exists())
            wrong_parent = subprocess.run([sys.executable, '-I', '-B', str(Path(__file__).with_name('generation_command.py')),
                '--operation', 'test', '--confined', '--sdk', str(sdk), '--directory', str(project),
                '--completion-receipts', str(receipts), '--owner-pid', str(os.getpid() + 1000000)],
                capture_output=True, text=True, timeout=5)
            self.assertNotEqual(wrong_parent.returncode, 0)
            self.assertIn('current parent', wrong_parent.stderr)
            self.assertFalse((receipts / 'test.intent.json').exists())

            with self.assertRaises(ValueError):
                module.CompletionReceipt(project, project, sdk, 'resolve')
            linked = root / 'linked'; linked.symlink_to(receipts)
            with self.assertRaises(ValueError):
                module.CompletionReceipt(linked, project, sdk, 'analyze')
            changed = module.CompletionReceipt(receipts, project, sdk, 'analyze')
            try:
                (receipts / 'context.json').write_text(json.dumps(dict(context, dispatchId='different:3')))
                with self.assertRaises(ValueError):
                    changed.publish(result)
                self.assertFalse((receipts / 'analyze.result.json').exists())
            finally:
                changed.close()
            (receipts / 'context.json').unlink()
            external = root / 'external-context'; external.write_text(json.dumps(context))
            (receipts / 'context.json').symlink_to(external)
            with self.assertRaises(OSError):
                module.CompletionReceipt(receipts, project, sdk, 'test')
            (receipts / 'context.json').unlink()
            (receipts / 'context.json').write_text(json.dumps(context))
            invalid = module.CompletionReceipt(receipts, project, sdk, 'build')
            try:
                for bad in (dict(result, output='x' * 65537), dict(result, exitCode=True),
                            dict(result, output='😀' * 65536)):
                    with self.assertRaises(ValueError):
                        invalid.publish(bad)
                    self.assertFalse((receipts / 'build.result.json').exists())
            finally:
                invalid.close()
            receipts.chmod(0o755)
            with self.assertRaises(ValueError):
                module.CompletionReceipt(receipts, project, sdk, 'analyze')

    def test_completion_receipt_allows_absent_external_cache_but_refuses_descendant_cache(self):
        with tempfile.TemporaryDirectory(prefix='asg-receipt-cold-cache-') as temporary:
            root = Path(temporary).resolve()
            project, sdk, receipts = [root / name for name in ('candidate', 'sdk', 'receipts')]
            project.mkdir(); sdk.mkdir(); receipts.mkdir(mode=0o700)
            context = {'version': 1, 'dispatchId': 'candidate-p-1:3', 'sourceFingerprint': 'a' * 64,
                       'approvalFingerprint': 'b' * 64, 'executionFingerprint': 'c' * 64, 'hostSessionId': 'host-session'}
            (receipts / 'context.json').write_text(json.dumps(context))
            absent = root / 'cache-not-created'
            with mock.patch.dict(os.environ, {'PUB_CACHE': str(absent)}):
                writer = module.CompletionReceipt(receipts, project, sdk, 'resolve')
                writer.close()
            self.assertFalse(absent.exists())
            with mock.patch.dict(os.environ, {'PUB_CACHE': str(receipts / 'cache-not-created')}):
                with self.assertRaises(ValueError):
                    module.CompletionReceipt(receipts, project, sdk, 'analyze')
            self.assertFalse((receipts / 'analyze.intent.json').exists())

    def test_completion_receipt_survives_broken_stdout_without_inventing_cleanup(self):
        with tempfile.TemporaryDirectory(prefix='asg-receipt-pipe-') as temporary:
            root = Path(temporary).resolve()
            project, sdk, receipts = [root / name for name in ('candidate', 'sdk', 'receipts')]
            project.mkdir(); sdk.mkdir(); receipts.mkdir(mode=0o700)
            context = {'version': 1, 'dispatchId': 'candidate-p-1:3', 'sourceFingerprint': 'a' * 64,
                       'approvalFingerprint': 'b' * 64, 'executionFingerprint': 'c' * 64, 'hostSessionId': 'host-session'}
            (receipts / 'context.json').write_text(json.dumps(context))
            script = ('import sys,json; sys.path.insert(0,' + repr(str(Path(__file__).parent)) + '); '
                      'import generation_command as g; '
                      'r=g.CompletionReceipt(' + repr(str(receipts)) + ',' + repr(str(project)) + ',' + repr(str(sdk)) + ',"resolve"); '
                      'result=g.run(sys.executable,["-c","print(123)"],' + repr(str(project)) + ',3); '
                      'r.publish(result); r.close(); print(json.dumps(result),flush=True)')
            process = subprocess.Popen([sys.executable, '-I', '-B', '-c', script], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            process.stdout.close()
            self.assertNotEqual(process.wait(timeout=8), 0)
            receipt = json.loads((receipts / 'resolve.result.json').read_text())
            self.assertEqual(receipt['result']['exitCode'], 0)
            self.assertEqual(receipt['result']['output'], '123\n')
            self.assertEqual(receipt['cleanup'], 'unknown')

    def test_cli_rejects_policy_output_expansion_before_execution(self):
        with tempfile.TemporaryDirectory() as directory:
            for limit in ('0', '65535', '65537', '999999999'):
                result = subprocess.run(
                    [sys.executable, '-B', str(Path(__file__).with_name('generation_command.py')),
                     '--operation', 'resolve', '--sdk', directory, '--directory', directory,
                     '--output-limit', limit], capture_output=True, text=True, timeout=5)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('invalid choice', result.stderr)

    def test_offline_tools_and_cache_cannot_overlap_the_prepared_snapshot(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp).resolve()
            run = base / 'asg-self-candidate-a1b2c3d4'
            snapshot = run / ('source-' + 'a' * 40)
            project = snapshot / 'asg'
            project.mkdir(parents=True)
            embedded = snapshot / 'tools'
            embedded.mkdir()
            external = base / 'trusted'
            external.mkdir()
            linked = base / 'linked'
            linked.symlink_to(embedded, target_is_directory=True)
            case_alias = snapshot.with_name(snapshot.name.upper()) / embedded.name
            cases = [
                (project, embedded, external),
                (project, external, embedded),
                (project, linked, external),
                (project, external, linked),
                (project, snapshot, external),
                (project, external, run),
            ]
            if case_alias.is_dir():
                cases.extend([
                    (project, case_alias, external),
                    (case_alias.parent / 'ASG', embedded, external),
                ])

            with mock.patch.object(module.platform, 'system', return_value='Darwin'), \
                 mock.patch.object(Path, 'is_file', return_value=True), \
                 mock.patch.object(module, 'offline_snapshot_slot') as slot:
                for directory, sdk, cache in cases:
                    with self.subTest(directory=directory, sdk=sdk, cache=cache), \
                         mock.patch.dict(os.environ, {'PUB_CACHE': str(cache)}):
                        with self.assertRaisesRegex(ValueError, 'Snapshot overlaps tool or cache roots'):
                            module.confined_operation(directory, sdk, 'resolve', 1, os.getppid(),
                                                      offline=True)
                slot.assert_not_called()
            self.assertEqual(list(project.iterdir()), [])

            # A generic offline project keeps its existing project-only boundary.
            generic = base / 'generic'
            generic.mkdir()
            for name in ('bin/cache/dart-sdk/bin/dart', 'bin/cache/flutter_tools.snapshot',
                         'packages/flutter_tools/.dart_tool/package_config.json', 'bin/cache/lockfile'):
                file = embedded / name
                file.parent.mkdir(parents=True, exist_ok=True)
                file.touch()
            with mock.patch.object(module.platform, 'system', return_value='Darwin'), \
                 mock.patch.object(Path, 'is_file', return_value=True), \
                 mock.patch.object(module, 'offline_snapshot_slot',
                                   side_effect=RuntimeError('Reached offline setup')) as slot, \
                 mock.patch.dict(os.environ, {'PUB_CACHE': str(external)}):
                with self.assertRaisesRegex(RuntimeError, 'Reached offline setup'):
                    module.confined_operation(generic, embedded, 'resolve', 1, os.getppid(),
                                              offline=True)
                slot.assert_called_once_with(generic)

    def test_offline_sdk_startup_files_cannot_point_into_prepared_snapshot(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp).resolve()
            snapshot = base / 'asg-self-candidate-a1b2c3d4' / ('source-' + 'a' * 40)
            project = snapshot / 'asg'
            project.mkdir(parents=True)
            linked_inputs = snapshot / 'linked-inputs'
            linked_inputs.mkdir()
            sdk = base / 'sdk'
            cache = base / 'pub-cache'
            cache.mkdir()
            files = [
                sdk / 'bin/cache/dart-sdk/bin/dart',
                sdk / 'bin/cache/flutter_tools.snapshot',
                sdk / 'packages/flutter_tools/.dart_tool/package_config.json',
                sdk / 'bin/cache/lockfile',
            ]
            for file in files:
                file.parent.mkdir(parents=True, exist_ok=True)
                file.touch()

            original_is_file = Path.is_file
            with mock.patch.object(module.platform, 'system', return_value='Darwin'), \
                 mock.patch.object(Path, 'is_file', autospec=True,
                                   side_effect=lambda path: path == Path('/usr/bin/sandbox-exec')
                                   or original_is_file(path)), \
                 mock.patch.object(module, 'offline_snapshot_slot',
                                   side_effect=AssertionError('Reached offline setup')) as slot, \
                 mock.patch.dict(os.environ, {'PUB_CACHE': str(cache)}):
                for file in files:
                    with self.subTest(file=file):
                        target = linked_inputs / file.name
                        target.touch()
                        file.unlink()
                        file.symlink_to(target)
                        try:
                            with self.assertRaisesRegex(ValueError, 'SDK startup file overlaps snapshot'):
                                module.confined_operation(project, sdk, 'resolve', 1,
                                                          os.getppid(), offline=True)
                        finally:
                            file.unlink()
                            file.touch()
                dart = files[0]
                dart.unlink()
                os.link(linked_inputs / dart.name, dart)
                with self.assertRaisesRegex(ValueError, 'refuse hard-linked SDK startup files'):
                    module.confined_operation(project, sdk, 'resolve', 1, os.getppid(), offline=True)
                dart.unlink()
                dart.touch()
                lock = files[-1]
                lock.unlink()
                os.mkfifo(lock)
                with self.assertRaisesRegex(ValueError, 'require regular SDK startup files'):
                    module.confined_operation(project, sdk, 'resolve', 1, os.getppid(), offline=True)
                lock.unlink()
                lock.touch()
                dart.unlink()
                dart.parent.rmdir()
                (linked_inputs / dart.name).touch()
                dart.parent.symlink_to(linked_inputs, target_is_directory=True)
                with self.assertRaisesRegex(ValueError, 'SDK startup file overlaps snapshot'):
                    module.confined_operation(project, sdk, 'resolve', 1, os.getppid(), offline=True)
                slot.assert_not_called()
            self.assertEqual(list(project.iterdir()), [])

    def test_offline_cli_refuses_bundle_and_alias_before_setup(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            snapshot = root / 'FixedFixture.ApP' / 'Contents' / 'snapshot' / 'asg'
            snapshot.mkdir(parents=True)
            manifest = snapshot / 'pubspec.yaml'
            manifest.write_text('name: fixture\n')
            alias = root / 'snapshot-alias'
            alias.symlink_to(snapshot, target_is_directory=True)
            for operation in ('resolve', 'analyze', 'build'):
                for directory, error in (
                    (snapshot, 'Choose a snapshot outside application bundles.'),
                    (alias, 'Expected a canonical generated project directory'),
                ):
                    with self.subTest(operation=operation, directory=directory):
                        result = subprocess.run(
                            [sys.executable, '-I', '-B', str(Path(__file__).with_name('generation_command.py')),
                             '--confined', '--offline-snapshot-check', '--operation', operation,
                             '--sdk', str(root / 'missing-sdk'), '--directory', str(directory)],
                            capture_output=True, text=True, timeout=5)
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn(error, result.stderr)
                        self.assertEqual(list(snapshot.iterdir()), [manifest])

    def test_cli_deadline_matches_saved_policy_before_dispatch(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = str(Path(directory).resolve())
            arguments = ['generation_command.py', '--operation', 'resolve',
                         '--sdk', directory, '--directory', directory]
            for value in ('0', '1', '179', '181', '300', '301', '999999999', '1.5', 'invalid'):
                with self.subTest(timeout=value), mock.patch.object(sys, 'argv', arguments + ['--timeout', value]), mock.patch.object(module, 'run') as run, contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as error:
                        module.main()
                    self.assertEqual(error.exception.code, 2)
                    run.assert_not_called()
            for explicit in ([], ['--timeout', '180']):
                with self.subTest(arguments=explicit), mock.patch.object(sys, 'argv', arguments + explicit), mock.patch.object(module, 'run', return_value={'exitCode': 0}) as run, contextlib.redirect_stdout(io.StringIO()):
                    module.main()
                    run.assert_called_once_with(str(Path(directory) / 'bin/flutter'),
                                                ['--no-version-check', *module.OPERATIONS['resolve']],
                                                directory, 180, os.getppid())

    def test_named_target_requires_confined_test_and_complete_selectors(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            (root / 'test').mkdir()
            (root / 'test/a_test.dart').touch()
            base = ['runner', '--sdk', str(root), '--directory', str(root)]
            selectors = ['--test-file', 'test/a_test.dart', '--test-name', 'group literal .* [中文]']
            for operation, extra in [('test', selectors), ('build', ['--confined', *selectors]),
                                     ('test', ['--confined', *selectors[:2]]),
                                     ('test', ['--confined', *selectors[2:]])]:
                with self.subTest(operation=operation, extra=extra), mock.patch.object(sys, 'argv', base + ['--operation', operation, *extra]), mock.patch.object(module, 'run') as run, mock.patch.object(module, 'confined_operation') as confined, contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit):
                        module.main()
                    run.assert_not_called(); confined.assert_not_called()
            with mock.patch.object(sys, 'argv', base + ['--operation', 'test', '--confined', *selectors]), mock.patch.object(module, 'confined_operation', return_value={'exitCode': 0}) as confined, contextlib.redirect_stdout(io.StringIO()):
                module.main()
                confined.assert_called_once_with(root, str(root), 'test', 180, os.getppid(),
                                                 test_file='test/a_test.dart', test_name='group literal .* [中文]')

    def test_named_target_literal_argv_and_path_policy(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            (root / 'test').mkdir()
            (root / 'test/a_test.dart').touch()
            name = ' group literal .* [中文] $;`command` '
            arguments = module.named_test_arguments(root, 'test/a_test.dart', name)
            self.assertEqual(arguments[:5], ['test', '--no-pub', '--reporter', 'json', '--name'])
            self.assertEqual(arguments[-1], 'test/a_test.dart')
            self.assertIsNotNone(module.re.fullmatch(arguments[-2], name))
            for different in (name + 'suffix', 'prefix' + name, name.strip()):
                self.assertIsNone(module.re.fullmatch(arguments[-2], different))
            for file in ('../a_test.dart', '/test/a_test.dart', 'test/../a_test.dart',
                         'test/a.dart', 'test/a_test.dart --help', 'test/a_test.dart\n',
                         'test//a_test.dart', 'test/-a_test.dart', 'test/missing_test.dart'):
                with self.subTest(file=file), self.assertRaises(ValueError):
                    module.named_test_arguments(root, file, name)
            for bad_name in ('', ' ', 'a' * 201, 'a\nb', 'a\x00b'):
                with self.assertRaises(ValueError):
                    module.named_test_arguments(root, 'test/a_test.dart', bad_name)
            (root / 'test/linked_test.dart').symlink_to(root / 'test/a_test.dart')
            (root / 'test/linked').symlink_to(root / 'test', target_is_directory=True)
            for file in ('test/linked_test.dart', 'test/linked/a_test.dart'):
                with self.assertRaisesRegex(ValueError, 'Linked'):
                    module.named_test_arguments(root, file, name)
            with mock.patch.object(module, 'run') as run:
                with self.assertRaises(ValueError):
                    module.confined_operation(root, str(root), 'build', 180, os.getppid(), 'test/a_test.dart', name)
                run.assert_not_called()

    def test_named_json_result_requires_one_completed_unskipped_exact_test(self):
        name = 'group literal .* [中文]'
        events = [
            {'type': 'start', 'protocolVersion': '0.1.1'},
            {'type': 'testStart', 'test': {'id': 1, 'name': 'loading'}},
            {'type': 'testDone', 'testID': 1, 'result': 'success', 'skipped': False, 'hidden': True},
            {'type': 'testStart', 'test': {'id': 2, 'name': name}},
            {'type': 'print', 'message': 'PRIVATE_TEXT'},
            {'type': 'testDone', 'testID': 2, 'result': 'success', 'skipped': False, 'hidden': False},
            {'type': 'done', 'success': True},
        ]
        def result(values=events, **overrides):
            return module.named_test_result({'exitCode': 0, 'cancelled': False,
                'timedOut': False, 'outputLimitExceeded': False,
                'output': '\n'.join(json.dumps(v) for v in values), **overrides}, 'test/a_test.dart', name)
        good = result()
        self.assertEqual(good['exitCode'], 0)
        self.assertEqual(good['targetedTest']['status'], 'passed')
        self.assertNotIn('PRIVATE_TEXT', json.dumps(good))
        incomplete = result(outputIncomplete=True)
        self.assertEqual(incomplete['exitCode'], 0)
        self.assertIs(incomplete['outputIncomplete'], True)
        self.assertEqual(incomplete['targetedTest']['status'], 'notPassed')
        self.assertNotIn('PRIVATE_TEXT', json.dumps(incomplete))
        variants = [events[:-1], events + [events[-1]], events[1:],
                    events[:3] + events[-1:],
                    events[:5] + events[-1:],
                    events[:5] + [events[5], events[5], events[-1]],
                    events[:5] + [dict(events[5], skipped=True), events[-1]],
                    events[:5] + [dict(events[5], result='failure'), events[-1]],
                    events[:5] + [dict(events[5], testID=99), events[-1]],
                    events[:5] + [dict(events[5], hidden=True), events[-1]],
                    events[:5] + [dict(events[5], hidden=0), events[-1]],
                    events[:3] + [dict(events[3], test={'id': 2, 'name': name + ' suffix'})] + events[4:],
                    events[:3] + [events[3], events[3]] + events[4:],
                    events[:-1] + [dict(events[3], test={'id': 3, 'name': name}), dict(events[5], testID=3), events[-1]],
                    events[:-1] + [{'type': 'error'}, events[-1]],
                    events[:-1] + [dict(events[-1], success=False)],
                    events[:-1] + [dict(events[-1], success=1)],
                    events[:-1] + [None, events[-1]],
                    [dict(events[0], protocolVersion='future')] + events[1:]]
        for values in variants:
            with self.subTest(values=values):
                failed = result(values)
                self.assertNotEqual(failed['exitCode'], 0)
                self.assertEqual(failed['targetedTest']['status'], 'notPassed')
                self.assertNotIn('PRIVATE_TEXT', json.dumps(failed))
        for overrides in ({'exitCode': 7}, {'cancelled': True}, {'timedOut': True},
                          {'outputLimitExceeded': True}, {'output': 'not json'}):
            with self.subTest(overrides=overrides):
                self.assertNotEqual(result(**overrides)['exitCode'], 0)

    @unittest.skipUnless(sys.platform == 'darwin' and os.environ.get('ASG_REAL_NAMED_TEST_SDK'),
                         'opt-in initialized macOS Flutter SDK required')
    def test_real_confined_named_test_pass_skip_missing_and_failure(self):
        sdk = os.environ['ASG_REAL_NAMED_TEST_SDK']
        with tempfile.TemporaryDirectory(prefix='asg-named-test-') as temp:
            root = Path(temp).resolve()
            (root / 'test').mkdir()
            (root / 'pubspec.yaml').write_text(
                'name: named_fixture\nenvironment:\n  sdk: ">=3.9.0 <4.0.0"\n'
                'dependencies:\n  flutter:\n    sdk: flutter\n'
                'dev_dependencies:\n  flutter_test:\n    sdk: flutter\n')
            (root / 'test/named_test.dart').write_text(
                "import 'package:flutter_test/flutter_test.dart';\n"
                "void main() { test('literal [x].*', () => expect(2 + 2, 4)); "
                "test('literal [x].* suffix', () => fail('PRIVATE_FAILURE')); "
                "test('skipped', () {}, skip: true); }\n")
            resolved = module.confined_operation(root, sdk, 'resolve', 180, os.getppid())
            self.assertEqual(resolved['exitCode'], 0, resolved['output'])
            for name, passed in [('literal [x].*', True), ('literal [x].* suffix', False),
                                 ('skipped', False), ('missing', False)]:
                with self.subTest(name=name):
                    result = module.confined_operation(root, sdk, 'test', 180, os.getppid(),
                                                       'test/named_test.dart', name)
                    self.assertEqual(result['exitCode'] == 0, passed, result)
                    self.assertEqual(result['targetedTest']['status'], 'passed' if passed else 'notPassed')
                    self.assertNotIn('PRIVATE_FAILURE', json.dumps(result))
                    self.assertNotIn(str(root), json.dumps(result))

    def test_operations_are_fixed_and_no_remote_package_install(self):
        self.assertEqual(set(module.OPERATIONS), {'resolve', 'analyze', 'test', 'build'})
        self.assertIn('--offline', module.OPERATIONS['resolve'])
        self.assertIn('--no-pub', module.OPERATIONS['build'])


class BrowserCleanupTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location(
            'browser_transport_fixture', Path(__file__).with_name('test_browser_model_transport.py'))
        self.fixture = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.fixture)
        self.process = mock.Mock(pid=12345)

    def test_darwin_exited_root_permission_error_does_not_mask_browser_success(self):
        self.process.poll.return_value = 0
        with mock.patch.object(self.fixture.sys, 'platform', 'darwin'), \
                mock.patch.object(self.fixture.os, 'killpg', side_effect=PermissionError(self.fixture.errno.EPERM, 'fixture')):
            self.fixture.cleanup_owned_process_group(self.process)
        self.process.wait.assert_called_once_with(timeout=5)

    def test_live_root_permission_error_still_fails_closed(self):
        self.process.poll.return_value = None
        with mock.patch.object(self.fixture.sys, 'platform', 'darwin'), \
                mock.patch.object(self.fixture.os, 'killpg', side_effect=PermissionError(self.fixture.errno.EPERM, 'fixture')):
            with self.assertRaises(PermissionError):
                self.fixture.cleanup_owned_process_group(self.process)
        self.process.wait.assert_not_called()

    def test_other_platform_permission_error_is_not_reclassified(self):
        self.process.poll.return_value = 0
        with mock.patch.object(self.fixture.sys, 'platform', 'linux'), \
                mock.patch.object(self.fixture.os, 'killpg', side_effect=PermissionError(self.fixture.errno.EPERM, 'fixture')):
            with self.assertRaises(PermissionError):
                self.fixture.cleanup_owned_process_group(self.process)
        self.process.wait.assert_not_called()

    def test_other_permission_errno_is_not_reclassified(self):
        self.process.poll.return_value = 0
        with mock.patch.object(self.fixture.sys, 'platform', 'darwin'), \
                mock.patch.object(self.fixture.os, 'killpg', side_effect=PermissionError(self.fixture.errno.EACCES, 'fixture')):
            with self.assertRaises(PermissionError):
                self.fixture.cleanup_owned_process_group(self.process)
        self.process.wait.assert_not_called()

    def test_missing_group_still_reaps_owned_process(self):
        with mock.patch.object(self.fixture.os, 'killpg', side_effect=ProcessLookupError):
            self.fixture.cleanup_owned_process_group(self.process)
        self.process.wait.assert_called_once_with(timeout=5)

if __name__ == '__main__':
    unittest.main()
