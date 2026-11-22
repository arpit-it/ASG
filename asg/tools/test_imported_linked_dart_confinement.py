# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure and owned native canaries, never SDK/analyzer or repository execution."""
from dataclasses import FrozenInstanceError, replace
import errno
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import imported_linked_dart_confinement as policy


def layout(base='/owned'):
    return policy.LinkedAnalyzerLayout(
        root=base + '/root', metadata_root=base + '/common/worktrees/private',
        common_root=base + '/common', original_copy=base + '/original-copy',
        proposed_copy=base + '/proposed-copy', original_sdk=base + '/original-sdk',
        private_sdk=base + '/private-sdk', source=base + '/selected-source',
        work=base + '/work')


class PolicyTests(unittest.TestCase):
    def test_deterministic_immutable_supplied_layout_without_io(self):
        with patch('builtins.open', side_effect=AssertionError('No policy IO')), \
                patch('os.stat', side_effect=AssertionError('No policy IO')), \
                patch('subprocess.Popen', side_effect=AssertionError('No policy launch')):
            value = layout()
            first = policy.linked_analyzer_profile(value)
            self.assertEqual(first, policy.linked_analyzer_profile(value))
            self.assertLess(len(first.encode()), 65536)
            with self.assertRaises(FrozenInstanceError):
                value.root = '/changed'
        self.assertNotIn('(allow network', first)
        self.assertNotIn('process-fork', first)
        self.assertIn('SYS_setsid SYS_setpgid SYS_posix_spawn', first)

    def test_all_six_paths_have_explicit_body_metadata_write_and_exec_denials(self):
        value = layout('/Library/owned')
        text = policy.linked_analyzer_profile(value)
        for root in value.protected:
            for operation in ('file-read*', 'file-read-metadata', 'file-write*', 'process-exec'):
                self.assertIn('(deny ' + operation + ' (subpath ' + json.dumps(root) + '))', text)
        self.assertEqual(text.count('(deny file-read-metadata '), 6)
        self.assertIn('(allow file-write* (subpath "/Library/owned/work")', text)

    def test_quoted_and_unicode_paths_are_data_not_policy_syntax(self):
        value = replace(layout(), source='/owned/quoted"\\source-λ(allow default)')
        text = policy.linked_analyzer_profile(value)
        self.assertIn('(subpath ' + json.dumps(value.source, ensure_ascii=False) + ')', text)
        self.assertNotIn('\n(allow default)', text)
        self.assertEqual(text.count('\n'), policy.linked_analyzer_profile(layout()).count('\n'))

    def test_invalid_paths_refuse_for_every_member(self):
        invalid = [None, 1, '', '/', '//owned', 'relative', '/owned/', '/owned/../other',
                   '/owned/./other', '/owned\nother', '/owned\x7fother', '/owned\x85other',
                   '/owned/\ud800', '/' + 'x' * 4096, '/owned/A.XPC/private', '/owned/A.app']
        for member in layout().__dataclass_fields__:
            for value in invalid:
                with self.subTest(member=member, value=repr(value)), self.assertRaises(ValueError):
                    replace(layout(), **{member: value})

    def test_linked_metadata_geometry_and_root_overlap_refuse(self):
        for member, value in [('metadata_root', '/owned/foreign/private'),
                              ('metadata_root', '/owned/common/worktrees/a/b'),
                              ('metadata_root', '/owned/common/worktrees/.git'),
                              ('root', '/owned/common/child'),
                              ('root', '/OWNED/COMMON')]:
            with self.subTest(member=member, value=value), self.assertRaises(ValueError):
                replace(layout(), **{member: value})

    def test_protected_originals_and_staging_bidirectional_overlaps_refuse(self):
        value = layout()
        originals = ('original_copy', 'proposed_copy', 'original_sdk')
        staged = ('private_sdk', 'source', 'work')
        for name in originals + staged:
            others = ['root', 'metadata_root', 'common_root'] + [n for n in originals if n != name]
            if name in staged:
                others += [n for n in staged if n != name]
            for other in others:
                target = getattr(value, other)
                for path in (target, target + '/child', target.upper()):
                    with self.subTest(name=name, other=other, path=path), self.assertRaises(ValueError):
                        replace(value, **{name: path})
            with self.subTest(name=name, parent=True), self.assertRaises(ValueError):
                replace(value, **{name: '/owned'})

    def test_plain_foreign_and_low_level_mutated_objects_refuse(self):
        for value in (None, {}, '/owned'):
            with self.assertRaises(ValueError):
                policy.linked_analyzer_profile(value)
        value = layout()
        object.__setattr__(value, 'source', value.root)
        with self.assertRaises(ValueError):
            policy.linked_analyzer_profile(value)

    def test_long_individually_valid_layout_has_bounded_policy(self):
        base = '/' + 'x' * 3800
        with self.assertRaisesRegex(ValueError, 'bound'):
            policy.linked_analyzer_profile(layout(base))


    def test_only_derived_runtime_literal_can_execute_and_derived_bound_is_checked(self):
        value = replace(layout(), private_sdk='/owned/private"sdk-λ')
        text = policy.linked_analyzer_profile(value)
        runtime = value.private_sdk + '/bin/dartaotruntime'
        self.assertEqual([line for line in text.splitlines() if line.startswith('(allow process-exec')],
                         ['(allow process-exec (literal ' + json.dumps(runtime, ensure_ascii=False) + '))'])
        self.assertIn('(allow sysctl-read)', text)
        self.assertNotIn('(allow process-exec sysctl-read)', text)
        with self.assertRaises(ValueError):
            policy.linked_analyzer_profile(replace(layout(), private_sdk='/' + 'x' * 4095))


# Fixed authored test code only. No imported repository/config/SDK programs.
_CANARY = r'''
import errno,json,os,socket,sys
p=json.loads(sys.argv[1]);r={}
for name,entry in p['protected'].items():
 d={}
 for action in ('body','metadata','directory_metadata','write'):
  try:
   if action=='body':
    with open(entry,'rb') as f:f.read(64)
   elif action=='metadata':os.stat(entry)
   elif action=='directory_metadata':os.stat(os.path.dirname(entry))
   else:
    with open(entry,'ab') as f:f.write(b'UNEXPECTED')
   d[action]='allowed'
  except OSError as e:d[action]=e.errno
 r[name]=d
r['controls']={}
for name,entry in p['controls'].items():
 with open(entry,'rb') as f:data=f.read(64)
 os.stat(entry);r['controls'][name]=data.decode()
for name,entry in p['links'].items():
 d={}
 for action in ('body','metadata','write'):
  try:
   if action=='body':
    with open(entry,'rb') as f:f.read(64)
   elif action=='metadata':os.stat(entry)
   else:
    with open(entry,'ab') as f:f.write(b'UNEXPECTED')
   d[action]='allowed'
  except OSError as e:d[action]=e.errno
 r[name]=d
with open(p['output'],'wb') as f:f.write(b'OWNED')
r['scratch_write']=True
try:
 with open(p['controls']['source'],'ab') as f:f.write(b'UNEXPECTED')
 r['source_write']='allowed'
except OSError as e:r['source_write']=e.errno
s=socket.socket();s.settimeout(1)
try:r['network']=s.connect_ex(('127.0.0.1',9))
finally:s.close()
print(json.dumps(r,sort_keys=True))
'''


@unittest.skipUnless(platform.system() == 'Darwin', 'native Seatbelt requires macOS')
class NativePolicyTests(unittest.TestCase):
    def test_owned_broad_prefix_controls_protected_denials_and_symlink_targets(self):
        with tempfile.TemporaryDirectory(prefix='asg-linked-policy-') as temp:
            base = Path(temp).resolve()
            supplied = layout(str(base))
            # Exercise actual Unicode/quote escaping through the native parser.
            supplied = replace(supplied, source=str(base / 'source-λ"'))
            protected, controls, links = {}, {}, {}
            for i, name in enumerate(supplied.protected):
                root = Path(name);root.mkdir(parents=True, exist_ok=True)
                canary = root / 'canary';canary.write_text('PROTECTED_' + str(i))
                protected[str(i)] = str(canary)
            for name, directory in [('sdk', supplied.private_sdk), ('source', supplied.source),
                                    ('sibling', str(base / 'allowed-sibling'))]:
                root = Path(directory);root.mkdir()
                canary = root / 'control';canary.write_text('ALLOWED_' + name)
                controls[name] = str(canary)
            work = Path(supplied.work);work.mkdir(mode=0o700)
            for role, directory in [('source', supplied.source), ('work', supplied.work)]:
                for i, target in protected.items():
                    link = Path(directory) / ('escape-' + i)
                    link.symlink_to(target);links['link-' + role + '-' + i] = str(link)
            before = {p: Path(p).read_bytes() for p in list(protected.values()) + list(controls.values())}
            # Deliberately allow the entire fixture prefix to prove explicit denies
            # prevail, rather than merely testing absence of a broad allowance.
            with patch.object(policy, '_SYSTEM_READS', policy._SYSTEM_READS + (str(base),)):
                text = policy.linked_analyzer_profile(supplied)
            profile = base / 'policy.sb'
            executable = Path(sys.base_prefix) / 'Resources/Python.app/Contents/MacOS/Python'
            if not executable.is_file():
                executable = Path(sys.executable).resolve()
            # This read/metadata property fixture needs a trusted interpreter.
            # The extra literal is test-only; the strict exec fixture below uses
            # unmodified production policy and never adds bootstrap permission.
            profile.write_text(text + '(allow process-exec (literal ' +
                               json.dumps(str(executable), ensure_ascii=False) + '))\n')
            profile.chmod(0o600)
            packet = dict(protected=protected, controls=controls, links=links, output=str(work / 'output'))
            result = subprocess.run(['/usr/bin/sandbox-exec', '-f', str(profile), str(executable),
                                     '-I', '-S', '-B', '-c', _CANARY, json.dumps(packet)],
                                    cwd=work, env={'PATH': '/usr/bin:/bin', 'LANG': 'en_US.UTF-8'},
                                    capture_output=True, timeout=10, close_fds=True, start_new_session=True)
            self.assertEqual(result.returncode, 0, result.stderr.decode(errors='replace')[:1024])
            self.assertLessEqual(len(result.stdout) + len(result.stderr), 16384)
            observed = json.loads(result.stdout)
            denied = (errno.EPERM, errno.EACCES)
            for name in list(protected) + list(links):
                expected = {'body', 'metadata', 'write'}
                if name in protected:
                    expected.add('directory_metadata')
                self.assertEqual(set(observed[name]), expected)
                for action, outcome in observed[name].items():
                    self.assertIn(outcome, denied, (name, action, observed))
            self.assertEqual(observed['controls'], {name: 'ALLOWED_' + name for name in controls})
            self.assertTrue(observed['scratch_write'])
            self.assertIn(observed['source_write'], denied)
            self.assertEqual(observed['network'], errno.EPERM)
            self.assertEqual((work / 'output').read_bytes(), b'OWNED')
            self.assertEqual({p: Path(p).read_bytes() for p in before}, before)
        self.assertFalse(base.exists())


    def test_fixed_runtime_allowlist_and_protected_aliases_with_viable_controls(self):
        # Fixed authored fixture only, built by the existing Mac test toolchain.
        # The strict fixture uses the unmodified production policy: no bootstrap
        # interpreter permission or actual SDK/analyzer/repository program.
        source_text = r'''#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
int main(int argc,char **argv) {
 if(argc==3 && strcmp(argv[1],"--exec")==0) {
  char *args[]={argv[2],"ASG_NATIVE_CANARY",NULL}; char *env[]={NULL};
  execve(argv[2],args,env); int saved=errno;
  printf("{\"exec_errno\":%d}\n",saved); return 0;
 }
 puts("ASG_NATIVE_CANARY"); return 0;
}
'''
        with tempfile.TemporaryDirectory(prefix='asg-linked-exec-policy-') as temp:
            base = Path(temp).resolve()
            supplied = replace(layout(str(base)), private_sdk=str(base / 'private-sdk-λ"'))
            source = base / 'canary.c';source.write_text(source_text)
            original = base / 'compiler-produced-canary'
            built = subprocess.run(['/usr/bin/xcrun', '--sdk', 'macosx', 'clang',
                                    '-x', 'c', '-Wall', '-Wextra', '-Werror', '-Os',
                                    str(source), '-o', str(original)],
                                   capture_output=True, timeout=30, close_fds=True)
            self.assertEqual(built.returncode, 0, built.stderr.decode(errors='replace')[:1024])
            self.assertLessEqual(len(built.stdout) + len(built.stderr), 65536)
            image = original.read_bytes();original.chmod(0o700)
            self.assertTrue(image);self.assertLessEqual(len(image), 1024 * 1024)
            sibling = base / 'allowed-copy-canary';sibling.write_bytes(image);sibling.chmod(0o700)
            for folder in (supplied.private_sdk, supplied.source, supplied.work):
                Path(folder).mkdir(mode=0o700)
            runtime = Path(supplied.private_sdk) / 'bin/dartaotruntime'
            runtime.parent.mkdir();runtime.write_bytes(image);runtime.chmod(0o700)
            other = {'sdk-other': runtime.parent / 'other',
                     'source-image': Path(supplied.source) / 'canary',
                     'work-image': Path(supplied.work) / 'canary'}
            for target in other.values():
                target.write_bytes(image);target.chmod(0o700)
            other.update({'sibling-image': sibling, 'compiled-original': original,
                          'system-echo': Path('/bin/echo')})
            protected, aliases = {}, {}
            for i, root in enumerate(supplied.protected):
                folder = Path(root);folder.mkdir(parents=True, exist_ok=True)
                target = folder / 'owned-canary';target.write_bytes(image);target.chmod(0o700)
                protected['protected-' + str(i)] = target
                link = Path(supplied.work) / ('escape-' + str(i));link.symlink_to(target)
                aliases['protected-alias-' + str(i)] = link
            # The strict profile is exactly production policy. Only the broad
            # reference adds fixture read/exec permissions for startup controls.
            text = policy.linked_analyzer_profile(supplied)
            profile = base / 'policy.sb';profile.write_text(text);profile.chmod(0o600)
            literal = '(allow process-exec (literal ' + json.dumps(str(runtime), ensure_ascii=False) + '))'
            reference = base / 'reference.sb'
            reference.write_text(text.replace(literal, '(allow process-exec)') +
                                 '(allow file-read* (subpath ' + json.dumps(str(base)) + '))\n')
            reference.chmod(0o600)

            def run(selected_profile, target, arguments=()):
                result = subprocess.run(['/usr/bin/sandbox-exec', '-f', str(selected_profile),
                                         str(target), *arguments], cwd=supplied.work,
                                        env={'PATH': '/usr/bin:/bin', 'LANG': 'en_US.UTF-8'},
                                        capture_output=True, timeout=8, close_fds=True,
                                        start_new_session=True)
                self.assertLessEqual(len(result.stdout) + len(result.stderr), 16384)
                self.assertEqual(result.returncode, 0, result.stderr.decode(errors='replace')[:1024])
                return result.stdout

            # Separate broad-reference controls prove original and copied images
            # work. Failed startup/SIGKILL is never treated as a strict denial.
            for target in (Path('/bin/echo'), original, sibling):
                self.assertEqual(run(reference, target, ('ASG_NATIVE_CANARY',)),
                                 b'ASG_NATIVE_CANARY\n')
            self.assertEqual(run(profile, runtime), b'ASG_NATIVE_CANARY\n')
            self.assertEqual(run(profile, runtime, ('--exec', str(runtime))),
                             b'ASG_NATIVE_CANARY\n')
            for name, target in {**other, **protected, **aliases}.items():
                with self.subTest(target=name):
                    observed = json.loads(run(profile, runtime, ('--exec', str(target))))
                    self.assertEqual(set(observed), {'exec_errno'})
                    self.assertIn(observed['exec_errno'], (errno.EPERM, errno.EACCES))
            for target in (runtime, original, sibling, *protected.values(),
                           *(p for n, p in other.items() if n != 'system-echo')):
                self.assertEqual(target.read_bytes(), image)
        self.assertFalse(base.exists())


if __name__ == '__main__':
    unittest.main()
