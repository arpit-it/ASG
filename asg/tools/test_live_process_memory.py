# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import copy
import json
import os
import unittest

from live_process_memory import MAX_SUMMARY_BYTES, parse_footprint


def summary():
    return {
        'unit': 'byte', 'bytes per unit': 1,
        'errors': [], 'warnings': [], 'total footprint': 16000,
        'processes': [{'pid': 321, 'footprint': 16000,
                       'auxiliary': {'phys_footprint': 16000,
                                     'phys_footprint_peak': 18000}}],
    }


class FootprintSummaryTests(unittest.TestCase):
    def test_one_process_bytes_and_lifetime_peak_remain_distinct(self):
        result = parse_footprint(json.dumps(summary()), 321)
        self.assertEqual(result['physical_footprint_bytes'], 16000)
        self.assertEqual(result['process_lifetime_peak_bytes'], 18000)
        self.assertIn('not attributed', result['scope'])

    def test_wrong_process_units_errors_and_inconsistent_numbers_refuse(self):
        changes = [
            lambda d: d.update(unit='page'),
            lambda d: d.update({'bytes per unit': True}),
            lambda d: d.update(errors=['refused']),
            lambda d: d.update(warnings=['partial']),
            lambda d: d.update(processes=[]),
            lambda d: d['processes'].append(copy.deepcopy(d['processes'][0])),
            lambda d: d['processes'][0].update(pid=322),
            lambda d: d['processes'][0].update(pid=True),
            lambda d: d.update({'total footprint': 16001}),
            lambda d: d['processes'][0]['auxiliary'].update(phys_footprint=True),
            lambda d: d['processes'][0]['auxiliary'].update(phys_footprint_peak=-1),
            lambda d: d['processes'][0]['auxiliary'].update(phys_footprint_peak=15999),
            lambda d: d['processes'][0]['auxiliary'].update(phys_footprint_peak=1 << 64),
        ]
        for change in changes:
            with self.subTest(change=changes.index(change)):
                data = summary()
                change(data)
                with self.assertRaises(ValueError):
                    parse_footprint(json.dumps(data), 321)

    def test_duplicate_members_in_otherwise_valid_summaries_refuse(self):
        raw = json.dumps(summary(), separators=(',', ':'))
        for token, duplicate in [
            ('"unit":"byte"', '"unit":"page","unit":"byte"'),
            ('"pid":321', '"p\\u0069d":322,"pid":321'),
            ('"phys_footprint_peak":18000',
             '"phys_footprint_peak":1,"phys_footprint_peak":18000'),
        ]:
            with self.subTest(token=token):
                ambiguous = raw.replace(token, duplicate, 1)
                self.assertNotEqual(ambiguous, raw)
                self.assertEqual(json.loads(ambiguous), summary())
                with self.assertRaises(ValueError):
                    parse_footprint(ambiguous, 321)

    def test_duplicate_members_invalid_pid_and_oversized_input_refuse(self):
        for raw in ['{"unit":"page","unit":"byte"}',
                    '{"processes":[{"pid":322,"p\\u0069d":321}]}',
                    ' ' * (MAX_SUMMARY_BYTES + 1), 'null', '{bad']:
            with self.subTest(raw=raw[:50]):
                with self.assertRaises(ValueError):
                    parse_footprint(raw, 321)
        for pid in [True, 0, -1, 1 << 31, '321']:
            with self.subTest(pid=pid):
                with self.assertRaises(ValueError):
                    parse_footprint(json.dumps(summary()), pid)


class ProcessCollectorTests(unittest.TestCase):
    def collector(self, *, change=False, fault=None, system='darwin'):
        import os
        from pathlib import Path
        from types import SimpleNamespace
        from live_process_memory import observe_process_memory
        self.calls = []
        self.root = None
        def run(argv, **options):
            self.calls.append((argv, options))
            self.assertIs(options['check'], True)
            self.assertLessEqual(options['timeout'], 5)
            self.assertNotIn('shell', options)
            self.assertEqual(options['env'], {'PATH': '/usr/bin:/bin', 'LC_ALL': 'C'})
            if argv[0] == '/bin/ps':
                self.assertEqual(argv, ['/bin/ps', '-p', '321', '-o', 'uid=', '-o', 'lstart=', '-o', 'comm='])
                suffix = '01' if change and len(self.calls) == 3 else '00'
                return SimpleNamespace(stdout=f'{os.getuid()} Wed Dec 16 10:00:{suffix} 2026 /owned/Python\n'.encode())
            self.assertEqual(argv[:7], ['/usr/bin/footprint', '-p', '321', '--noCategories', '-f', 'bytes', '-j'])
            output = Path(argv[7])
            self.root = output.parent
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)
            self.assertEqual(output.parent.stat().st_mode & 0o777, 0o700)
            if fault == 'timeout':
                import subprocess
                raise subprocess.TimeoutExpired(argv, 5, stderr=b'PRIVATE')
            if fault == 'oversized':
                output.write_bytes(b'x' * (MAX_SUMMARY_BYTES + 1))
            elif fault == 'fifo':
                output.unlink()
                os.mkfifo(output, 0o600)
            elif fault == 'symlink':
                output.unlink()
                output.symlink_to(output.parent / 'absent')
            else:
                output.write_text('{PRIVATE' if fault == 'malformed' else json.dumps(summary()))
            return SimpleNamespace(returncode=0)
        return observe_process_memory(321, run=run, system=system)

    def test_fixed_summary_command_private_output_cleanup_and_identity(self):
        result = self.collector()
        self.assertEqual(len(self.calls), 3)
        self.assertEqual(len(result['process_identity_sha256']), 64)
        self.assertNotIn('/owned', str(result))
        self.assertFalse(self.root.exists())
        self.assertIn('one-second', result['selection_scope'])

    def test_failure_and_detectable_process_change_refuse_and_cleanup(self):
        for fault in ['timeout', 'oversized', 'symlink', 'malformed', None]:
            with self.subTest(fault=fault):
                with self.assertRaises(ValueError) as raised:
                    self.collector(fault=fault, change=fault is None)
                self.assertNotIn('PRIVATE', str(raised.exception))
                self.assertFalse(self.root.exists())

    @unittest.skipUnless(hasattr(os, 'mkfifo'), 'POSIX FIFO refusal fixture')
    def test_fifo_summary_refuses_without_blocking(self):
        if os.environ.get('ASG_MEMORY_FIFO_CHILD') == '1':
            with self.assertRaises(ValueError):
                self.collector(fault='fifo')
            self.assertFalse(self.root.exists())
            return
        import subprocess
        import sys
        import tempfile
        from pathlib import Path
        with tempfile.TemporaryDirectory() as root:
            environment = dict(os.environ, TMPDIR=root, ASG_MEMORY_FIFO_CHILD='1')
            result = subprocess.run([
                sys.executable, '-B', str(Path(__file__).resolve()),
                'ProcessCollectorTests.test_fifo_summary_refuses_without_blocking',
            ], env=environment, capture_output=True, timeout=3)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_unsupported_host_never_runs_a_command(self):
        with self.assertRaises(ValueError):
            self.collector(system='linux')
        self.assertEqual(self.calls, [])


class ProfileMemoryIntegrationTests(unittest.TestCase):
    def functions(self, pid, observer):
        import ast
        from pathlib import Path
        from types import SimpleNamespace
        source = Path(__file__).with_name('live_mlx_profile.py').read_text()
        tree = ast.parse(source)
        nodes = [node for node in tree.body if isinstance(node, ast.FunctionDef)
                 and node.name in {'collect_memory_before', 'collect_memory_after'}]
        self.assertEqual(len(nodes), 2)
        namespace = {'args': SimpleNamespace(observe_process_memory_pid=pid),
                     'observe_selected_process': observer}
        exec(compile(ast.Module(body=nodes, type_ignores=[]), 'profile-memory-functions', 'exec'), namespace)
        return namespace

    def test_default_never_observes_or_changes_report(self):
        def unexpected():
            self.fail('Default profile invoked OS process observation')
        functions = self.functions(None, unexpected)
        report = {'checks': {'json': 'retained'}}
        functions['collect_memory_before'](report, {})
        functions['collect_memory_after'](report)
        self.assertEqual(report, {'checks': {'json': 'retained'}})

    def test_unready_runtime_and_observer_refusal_preserve_report(self):
        calls = []
        def refused():
            calls.append(True)
            raise ValueError('Unavailable')
        functions = self.functions(321, refused)
        report = {'checks': 'retained'}
        for health in [{}, {'status': 'busy'}, {'status': 'ready'}]:
            with self.subTest(health=health), self.assertRaises(ValueError):
                functions['collect_memory_before'](report, health)
            self.assertEqual(report, {'checks': 'retained'})
            self.assertEqual(len(calls), 1 if health.get('status') == 'ready' else 0)

    def test_changed_process_never_publishes_after_snapshot(self):
        samples = iter([{'process_identity_sha256': 'a' * 64},
                        {'process_identity_sha256': 'b' * 64}])
        functions = self.functions(321, lambda: next(samples))
        report = {}
        functions['collect_memory_before'](report, {'status': 'ready'})
        with self.assertRaises(ValueError):
            functions['collect_memory_after'](report)
        self.assertEqual(report, {'process_memory': {'before': {'process_identity_sha256': 'a' * 64}}})

    def test_matching_snapshots_keep_os_and_server_metrics_separate(self):
        sample = {'process_identity_sha256': 'a' * 64, 'physical_footprint_bytes': 16000}
        functions = self.functions(321, lambda: dict(sample))
        report = {'checks': {'json': {'metrics': {'peak_memory_gb': 1}}}}
        functions['collect_memory_before'](report, {'status': 'ready'})
        functions['collect_memory_after'](report)
        self.assertEqual(report['process_memory'], {'before': sample, 'after': sample})
        self.assertEqual(report['checks']['json']['metrics']['peak_memory_gb'], 1)


class ProfileMemoryCliTests(unittest.TestCase):
    def test_pid_requires_both_strict_flags_before_any_observation(self):
        import subprocess
        import sys
        import tempfile
        from pathlib import Path
        script = Path(__file__).with_name('live_mlx_profile.py')
        for flags in [[], ['--require-bridge-source'], ['--require-response-model']]:
            with self.subTest(flags=flags), tempfile.TemporaryDirectory() as root:
                output = Path(root) / 'report.json'
                result = subprocess.run([
                    sys.executable, '-B', str(script), '--origin', 'http://127.0.0.1:1',
                    '--model', 'supplied', '--checkpoint', str(Path(root) / 'PRIVATE'),
                    '--source-revision', 'a' * 40, '--output', str(output),
                    '--confirm-live', '--observe-process-memory-pid', '321', *flags,
                ], capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 2)
                self.assertIn(b'requires', result.stderr)
                self.assertNotIn(b'PRIVATE', result.stderr)
                self.assertFalse(output.exists())

    def test_invalid_pid_refused_without_report(self):
        import subprocess
        import sys
        import tempfile
        from pathlib import Path
        script = Path(__file__).with_name('live_mlx_profile.py')
        for pid in ['0', '-1', str(1 << 31), 'True']:
            with self.subTest(pid=pid), tempfile.TemporaryDirectory() as root:
                output = Path(root) / 'report.json'
                result = subprocess.run([
                    sys.executable, '-B', str(script), '--origin', 'http://127.0.0.1:1',
                    '--model', 'supplied', '--checkpoint', str(Path(root) / 'PRIVATE'),
                    '--source-revision', 'a' * 40, '--output', str(output),
                    '--confirm-live', '--observe-process-memory-pid', pid,
                    '--require-bridge-source', '--require-response-model',
                ], capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 2)
                self.assertNotIn(b'Traceback', result.stderr)
                self.assertFalse(output.exists())


class ProfileMemoryEndToEndTests(unittest.TestCase):
    def test_optional_snapshots_survive_only_matching_successful_profile(self):
        import subprocess
        import tempfile
        from unittest.mock import patch
        from test_live_mlx_profile import ProbeIdentityTest
        import test_live_mlx_profile as fixtures
        real_run = subprocess.run
        for outcome in ['success', 'before-refusal', 'after-refusal', 'changed']:
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as root:
                prefix = (
                    "import sys,types\n"
                    "memory_calls=[]\n"
                    "memory=types.ModuleType('live_process_memory')\n"
                    "def snapshot(pid):\n"
                    " assert pid==321\n"
                    " memory_calls.append(pid)\n"
                    f" outcome={outcome!r}\n"
                    " if (outcome=='before-refusal' and len(memory_calls)==1) or (outcome=='after-refusal' and len(memory_calls)==2): raise ValueError('PRIVATE-FOOTPRINT')\n"
                    " identity='b' if outcome=='changed' and len(memory_calls)==2 else 'a'\n"
                    " return {'pid':pid,'process_identity_sha256':identity*64,'physical_footprint_bytes':16000,'sample':len(memory_calls)}\n"
                    "memory.observe_process_memory=snapshot\n"
                    "sys.modules['live_process_memory']=memory\n"
                )
                def invoke(argv, **options):
                    self.assertEqual(argv[2], '-c')
                    command = list(argv)
                    command[3] = prefix + command[3]
                    command += ['--observe-process-memory-pid', '321']
                    return real_run(command, **options)
                with patch.object(fixtures.subprocess, 'run', side_effect=invoke):
                    result, output, seen = ProbeIdentityTest().probe(
                        root, actual_handler=True, require_bridge_source=True,
                        require_response_model=True,
                    )
                self.assertEqual(result.returncode == 0, outcome == 'success', result.stderr)
                self.assertEqual(output.exists(), outcome == 'success')
                self.assertNotIn(b'PRIVATE-FOOTPRINT', result.stdout + result.stderr)
                self.assertNotIn(b'Traceback', result.stderr)
                if outcome == 'before-refusal':
                    self.assertEqual(seen, [])
                else:
                    self.assertEqual(seen, ['json', 'structured', 'disconnect', 'retry'])
                if outcome == 'success':
                    report = json.loads(output.read_text())
                    self.assertEqual(report['process_memory']['before']['sample'], 1)
                    self.assertEqual(report['process_memory']['after']['sample'], 2)
                    self.assertEqual(report['checks']['json']['metrics']['peak_memory_gb'], 1)


if __name__ == '__main__':
    unittest.main()
