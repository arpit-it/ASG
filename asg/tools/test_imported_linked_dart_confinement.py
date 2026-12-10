# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure and owned native canaries, never SDK/analyzer or repository execution."""
from dataclasses import FrozenInstanceError, replace
import errno
import hashlib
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


    def test_executable_mapping_denial_is_separate_from_ordinary_reads(self):
        value = replace(layout(), private_sdk='/owned/private"sdk-λ')
        text = policy.linked_analyzer_profile(value)
        mapping = [line for line in text.splitlines()
                   if line.startswith('(deny file-map-executable ')]
        self.assertEqual(len(mapping), 1)
        expected = [('literal', value.private_sdk + '/bin/dartaotruntime'),
                    ('literal', value.private_sdk + '/bin/snapshots/analysis_server_aot.dart.snapshot'),
                    ('subpath', '/System/Library'), ('subpath', '/usr/lib')]
        self.assertEqual(mapping[0], '(deny file-map-executable (require-all ' +
                         ' '.join('(require-not (' + kind + ' ' +
                                  json.dumps(path, ensure_ascii=False) + '))'
                                  for kind, path in expected) + '))')
        self.assertIn('(allow file-read* (subpath ' + json.dumps(value.private_sdk,
                      ensure_ascii=False) + ') (subpath "/owned/selected-source")', text)
        self.assertNotIn('(allow file-map-executable', text)
        # The longer snapshot path must fit independently of the runtime path.
        with self.assertRaises(ValueError):
            policy.linked_analyzer_profile(replace(layout(), private_sdk='/' + 'x' * 4050))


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
            # Keep this legacy interpreter-based read property fixture on its
            # prior baseline. It does not test executable mapping or strict entry;
            # the new inert native fixture below covers the production profile.
            mapping = next(line for line in text.splitlines()
                           if line.startswith('(deny file-map-executable ')) + '\n'
            profile.write_text(text.replace(mapping, '') + '(allow process-exec (literal ' +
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


    def test_fixed_launch_closes_fixture_descriptors_with_viable_inheritance_controls(self):
        import fcntl
        source_text = r"""#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>
int main(int argc,char **argv) {
 if(argc!=2)return 2;
 int fd=atoi(argv[1]);errno=0;int flags=fcntl(fd,F_GETFD);int fe=errno;
 struct stat st;errno=0;int fs=fstat(fd,&st);int se=errno;
 char body[64];errno=0;ssize_t count=read(fd,body,sizeof(body));int re=errno;
 printf("{\"flags\":%d,\"flags_errno\":%d,\"fstat\":%d,\"fstat_errno\":%d,\"device\":%llu,\"inode\":%llu,\"read_count\":%zd,\"read_errno\":%d}\n",flags,fe,fs,se,fs==0?(unsigned long long)st.st_dev:0,fs==0?(unsigned long long)st.st_ino:0,count,re);
 return 0;
}
"""
        marker = b'ASG_OWNED_FD_CANARY'
        with tempfile.TemporaryDirectory(prefix='asg-linked-fd-policy-') as temp:
            base = Path(temp).resolve()
            supplied = layout(str(base))
            for name in supplied.__dataclass_fields__:
                Path(getattr(supplied, name)).mkdir(mode=0o700, parents=True, exist_ok=True)
            source = base / 'fd-canary.c'
            source.write_text(source_text)
            original = base / 'compiler-canary'
            built = subprocess.run(['/usr/bin/xcrun', '--sdk', 'macosx', 'clang',
                                    '-x', 'c', '-fno-modules', '-Wall', '-Wextra', '-Werror', '-Os',
                                    str(source), '-o', str(original)],
                                   capture_output=True, timeout=30, close_fds=True)
            self.assertEqual(built.returncode, 0, built.stderr.decode(errors='replace')[:1024])
            runtime = Path(supplied.private_sdk) / 'bin/dartaotruntime'
            runtime.parent.mkdir(mode=0o700)
            runtime.write_bytes(original.read_bytes())
            runtime.chmod(0o700)
            profile = base / 'policy.sb'
            profile.write_text(policy.linked_analyzer_profile(supplied))
            profile.chmod(0o600)
            target = Path(supplied.original_copy) / 'owned-marker'
            target.write_bytes(marker)
            initial = os.open(target, os.O_RDONLY | os.O_NOFOLLOW)
            try:
                held = fcntl.fcntl(initial, fcntl.F_DUPFD_CLOEXEC, 64)
            finally:
                os.close(initial)
            try:
                self.assertTrue(64 <= held < 128)
                os.set_inheritable(held, True)
                identity = os.fstat(held)
                for sandboxed in (False, True):
                    for inherit in (True, False):
                        with self.subTest(sandboxed=sandboxed, deliberate_inheritance=inherit):
                            os.lseek(held, 0, os.SEEK_SET)
                            argv = (['/usr/bin/sandbox-exec', '-f', str(profile)] if sandboxed else [])
                            argv += [str(runtime), str(held)]
                            options = dict(cwd=supplied.work, env={'PATH': '/usr/bin:/bin', 'LANG': 'en_US.UTF-8'},
                                           stdin=subprocess.DEVNULL, capture_output=True, timeout=10,
                                           close_fds=True, start_new_session=False)
                            if inherit:
                                options['pass_fds'] = (held,)
                            # Configuration matches the production launch's descriptor
                            # boundary; the deliberate control is the only pass_fds use.
                            result = subprocess.run(argv, **options)
                            self.assertEqual(result.returncode, 0, result.stderr.decode(errors='replace'))
                            observed = json.loads(result.stdout)
                            if inherit:
                                self.assertGreaterEqual(observed['flags'], 0)
                                self.assertEqual(observed['fstat'], 0)
                                self.assertEqual(observed['read_count'], len(marker))
                                self.assertEqual((observed['device'], observed['inode']),
                                                 (identity.st_dev, identity.st_ino))
                            else:
                                self.assertEqual((observed['flags'], observed['flags_errno']), (-1, errno.EBADF))
                                self.assertEqual((observed['fstat'], observed['fstat_errno']), (-1, errno.EBADF))
                                self.assertEqual(observed['read_errno'], errno.EBADF)
                after = os.fstat(held)
                self.assertEqual((after.st_dev, after.st_ino), (identity.st_dev, identity.st_ino))
                os.lseek(held, 0, os.SEEK_SET)
                self.assertEqual(os.read(held, 64), marker)
                self.assertEqual(target.read_bytes(), marker)
            finally:
                os.close(held)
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
            # Preserve this pre-existing broad process-exec reference unchanged;
            # the separate mapping fixture below uses only the stricter production
            # policy and its immutable prior baseline, without bootstrap grants.
            mapping = next(line for line in text.splitlines()
                           if line.startswith('(deny file-map-executable ')) + '\n'
            reference.write_text(text.replace(mapping, '').replace(literal, '(allow process-exec)') +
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


@unittest.skipUnless(platform.system() == 'Darwin', 'native Seatbelt requires macOS')
class NativeExecutableMappingTests(unittest.TestCase):
    def test_readable_images_cannot_load_through_disallowed_paths_in_either_order(self):
        self.assertFalse(sys.flags.optimize, "Native fixture assertions must remain enabled.")
        # Fixed inert authored images only, compiled with the existing toolchain.
        # Baseline removes only the newly added denial; no extra allow/bootstrap.
        # Fresh children do not reset OS image state, so test both policy orders.
        C = r'''
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/mman.h>
int main(int argc,char **argv) {
 if(argc!=3) return 64;
 if(!strcmp(argv[1],"entry")){puts("ASG_ENTRY");return 0;}
 if(!strcmp(argv[1],"stat")){struct stat s;if(stat(argv[2],&s)){printf("ERRNO:%d\n",errno);return 2;}printf("STAT_OK:%lld\n",(long long)s.st_size);return 0;}
 if(!strcmp(argv[1],"dlopen")){void *h=dlopen(argv[2],RTLD_NOW|RTLD_LOCAL);if(!h){const char *e=dlerror();printf("DLOPEN_ERROR:%.512s\n",e?e:"unknown");return 2;}int (*f)(void)=(int(*)(void))dlsym(h,"asg_fixture");if(!f){dlclose(h);puts("SYMBOL_ERROR");return 2;}int v=f();Dl_info image;if(dladdr((void*)f,&image)){printf("DLOPEN_IMAGE:%.1024s\n",image.dli_fname?image.dli_fname:"unknown");}int closed=dlclose(h);printf("DLOPEN_OK:%d:CLOSE:%d\n",v,closed);return v==0x415347&&closed==0?0:2;}
 int fd=open(argv[2],O_RDONLY|O_NOFOLLOW);if(fd<0){printf("ERRNO:%d\n",errno);return 2;}
 if(!strcmp(argv[1],"read")){char b[16];ssize_t n=read(fd,b,sizeof(b));int e=errno;close(fd);if(n<0){printf("ERRNO:%d\n",e);return 2;}printf("READ_OK:%lld\n",(long long)n);return 0;}
 struct stat s;if(fstat(fd,&s)||s.st_size<=0||s.st_size>1048576){close(fd);return 65;}
 int executable=!strcmp(argv[1],"mapexec");if(!executable&&strcmp(argv[1],"mapread")){close(fd);return 64;}
 void *m=mmap(NULL,(size_t)s.st_size,PROT_READ|(executable?PROT_EXEC:0),MAP_PRIVATE,fd,0);int e=errno;close(fd);if(m==MAP_FAILED){printf("ERRNO:%d\n",e);return 2;}volatile unsigned char b=*(unsigned char*)m;(void)b;munmap(m,(size_t)s.st_size);printf("MAP_OK:%s\n",executable?"EXEC":"READ");return 0;
}
'''
        D = '__attribute__((visibility("default"))) int asg_fixture(void){return 0x415347;}\n'
        def sha(path):
            return hashlib.sha256(path.read_bytes()).hexdigest()

        def stamp(path):
            value = path.stat()
            return (value.st_dev, value.st_ino, value.st_mode, value.st_nlink,
                    value.st_size, value.st_mtime_ns, value.st_ctime_ns)

        def census():
            with os.scandir('/dev/fd') as scan:
                return len(tuple(scan)) - 1

        for baseline_first in (True, False):
            with self.subTest(baseline_first=baseline_first):
                baseline = census()
                results = []
                with tempfile.TemporaryDirectory(prefix='asg-linked-map-policy-', dir='/private/tmp') as temp:
                    base = Path(temp).resolve()
                    layout = policy.LinkedAnalyzerLayout(root=str(base / 'root'), metadata_root=str(base / 'common/worktrees/private'), common_root=str(base / 'common'), original_copy=str(base / 'original-copy'), proposed_copy=str(base / 'proposed-copy'), original_sdk=str(base / 'original-sdk'), private_sdk=str(base / 'private-sdk'), source=str(base / 'selected-source'), work=str(base / 'work'))
                    for value in (*layout.protected, layout.private_sdk, layout.source, layout.work):
                        Path(value).mkdir(parents=True, exist_ok=True, mode=0o700)
                    runtime = Path(layout.private_sdk) / 'bin/dartaotruntime'
                    runtime.parent.mkdir(mode=0o700)
                    private = runtime.parent / 'snapshots/analysis_server_aot.dart.snapshot'
                    private.parent.mkdir(mode=0o700)
                    loader_source = base / 'fixed-loader.c'
                    loader_source.write_text(C)
                    dylib_source = base / 'fixed-image.c'
                    dylib_source.write_text(D)
                    for src, target, flags in [(loader_source, runtime, []), (dylib_source, private, ['-dynamiclib', '-fvisibility=hidden'])]:
                        built = subprocess.run(['/usr/bin/xcrun', '--sdk', 'macosx', 'clang', '-x', 'c', '-Wall', '-Wextra', '-Werror', '-Os', *flags, str(src), '-o', str(target)], capture_output=True, timeout=30, close_fds=True)
                        assert len(built.stdout) + len(built.stderr) <= 65536
                        if built.returncode:
                            raise RuntimeError(built.stderr.decode(errors='replace')[:4096])
                        assert 0 < target.stat().st_size <= 1048576
                    runtime.chmod(0o500)
                    private.chmod(0o400)
                    image = private.read_bytes()
                    targets = {'private': private, 'sibling': private.with_name('sibling.snapshot'), 'source': Path(layout.source) / 'canary.snapshot', 'work': Path(layout.work) / 'canary.snapshot', 'outside': base / 'outside/canary.snapshot', 'fresh-late-sibling': private.with_name('fresh-late-sibling.snapshot')}
                    targets.update({'protected-' + str(i): Path(folder) / 'canary.snapshot' for i, folder in enumerate(layout.protected)})
                    for name, p in targets.items():
                        if name == 'private':
                            continue
                        p.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                        p.write_bytes(image)
                        p.chmod(0o400)
                    for name, p, target in [('alias-protected', private.with_name('alias-protected'), targets['protected-0']), ('alias-outside', private.with_name('alias-outside'), targets['outside']), ('alias-private', base / 'alias-private', private)]:
                        p.symlink_to(target)
                        targets[name] = p
                    for role in ('sibling', 'source', 'work'):
                        alias = private.with_name('alias-readable-' + role)
                        alias.symlink_to(targets[role])
                        targets['alias-readable-' + role] = alias
                    targets['parent-source'] = Path(layout.work) / '..' / Path(layout.source).name / 'canary.snapshot'
                    upper_source = targets['source'].with_name(targets['source'].name.upper())
                    if upper_source.exists() and stamp(upper_source) == stamp(targets['source']):
                        targets['case-source'] = upper_source
                    hard_private = Path(layout.source) / 'hardlink-private'
                    os.link(private, hard_private)
                    targets['hardlink-private'] = hard_private
                    hard_source = private.with_name('hardlink-source')
                    os.link(targets['source'], hard_source)
                    targets['hardlink-source'] = hard_source
                    targets['lexical-parent'] = Path(layout.work) / '..' / Path(layout.private_sdk).name / 'bin/snapshots/analysis_server_aot.dart.snapshot'
                    upper = private.with_name(private.name.upper())
                    case_alias = upper.exists() and stamp(upper) == stamp(private)
                    if case_alias:
                        targets['case-alias-private'] = upper
                    production_profile = policy.linked_analyzer_profile(layout)
                    allowed = [('literal', str(runtime)), ('literal', str(private)), ('subpath', '/System/Library'), ('subpath', '/usr/lib')]
                    restriction = '(deny file-map-executable (require-all ' + ' '.join(('(require-not (' + kind + ' ' + json.dumps(path) + '))' for kind, path in allowed)) + '))\n'
                    assert production_profile.count(restriction) == 1
                    original_profile = production_profile.replace(restriction, '')
                    profile = production_profile
                    assert profile.startswith(original_profile) and profile[len(original_profile):].startswith('(deny file-map-executable ')
                    profile_path = base / 'narrower.sb'
                    profile_path.write_text(profile)
                    tracked = {p: (stamp(p), sha(p), tuple((p.lstat().st_dev, p.lstat().st_ino, p.lstat().st_mode))) for p in [runtime, private, loader_source, dylib_source, profile_path, *targets.values()]}
                    assert all((p.read_bytes() == image for p in targets.values()))

                    def run(label, op, target):
                        current = subprocess.run(['/usr/bin/sandbox-exec', '-f', str(profile_path), str(runtime), op, str(target)], cwd=layout.work, env={}, capture_output=True, timeout=5, close_fds=True)
                        assert len(current.stdout) + len(current.stderr) <= 4096
                        result = {'target': label, 'operation': op, 'returncode': current.returncode, 'signal': -current.returncode if current.returncode < 0 else None, 'stdout': current.stdout.decode(errors='replace'), 'stderr': current.stderr.decode(errors='replace')}
                        results.append(result)
                        assert all((stamp(p) == s and sha(p) == h and (tuple((p.lstat().st_dev, p.lstat().st_ino, p.lstat().st_mode)) == link) for p, (s, h, link) in tracked.items()))
                        return result
                    for profile_label, profile_text in [('baseline', original_profile), ('candidate', profile)] if baseline_first else [('candidate', profile), ('baseline', original_profile)]:
                        active_path = base / (profile_label + '.sb')
                        active_path.write_text(profile_text)
                        profile_path = active_path
                        tracked[active_path] = (stamp(active_path), sha(active_path), tuple((active_path.lstat().st_dev, active_path.lstat().st_ino, active_path.lstat().st_mode)))
                        start = len(results)
                        assert run('private', 'entry', private)['returncode'] == 0
                        for label, target in targets.items():
                            for op in ['stat', 'read', 'mapread', 'mapexec', 'dlopen']:
                                run(label, op, target)
                            if label in ('private', 'sibling', 'source', 'work', 'fresh-late-sibling'):
                                run(label + '-post-dlopen', 'mapexec', target)
                        for row in results[start:]:
                            row['profile'] = profile_label
                        positive = [x for x in results[start:] if x['target'] == 'private' and x['operation'] == 'dlopen'][0]
                        assert positive['returncode'] == 0 and 'DLOPEN_OK:4281159:CLOSE:0' in positive['stdout']
                        for role in ('private', 'sibling', 'source', 'work', 'fresh-late-sibling'):
                            for op in ('stat', 'read', 'mapread'):
                                assert next((x for x in results[start:] if x['target'] == role and x['operation'] == op))['returncode'] == 0
                        for role in ('sibling', 'source', 'work', 'fresh-late-sibling', 'alias-readable-sibling', 'alias-readable-source', 'alias-readable-work', 'parent-source', 'case-source', 'hardlink-private', 'hardlink-source'):
                            if role not in targets:
                                continue
                            row = next((x for x in results[start:] if x['target'] == role and x['operation'] == 'dlopen'))
                            assert row['returncode'] == (0 if profile_label == 'baseline' else 2), row
                    assert all((row['returncode'] in (0, 2) and row['signal'] is None for row in results))
                    for selected in ('baseline', 'candidate'):
                        rows = [row for row in results if row['profile'] == selected]
                        for role in ('private', 'alias-private', 'lexical-parent', 'case-alias-private'):
                            if role not in targets:
                                continue
                            row = next((row for row in rows if row['target'] == role and row['operation'] == 'dlopen'))
                            assert row['returncode'] == 0 and 'DLOPEN_OK:4281159:CLOSE:0' in row['stdout'], row
                        for role in ('outside', *[name for name in targets if name.startswith('protected-')], 'alias-protected', 'alias-outside'):
                            assert next((row for row in rows if row['target'] == role and row['operation'] == 'dlopen'))['returncode'] == 2
                        if selected == 'candidate':
                            for role in ('sibling', 'source', 'work', 'fresh-late-sibling', 'parent-source', 'case-source', 'hardlink-private', 'hardlink-source'):
                                if role not in targets:
                                    continue
                                assert next((row for row in rows if row['target'] == role and row['operation'] == 'mapexec'))['returncode'] == 2
                            for role in ('sibling', 'source', 'work', 'fresh-late-sibling'):
                                assert next((row for row in rows if row['target'] == role + '-post-dlopen' and row['operation'] == 'mapexec'))['returncode'] == 2
                            assert next((row for row in rows if row['target'] == 'private-post-dlopen' and row['operation'] == 'mapexec'))['returncode'] == 0
                assert census() == baseline
                assert not base.exists()


if __name__ == '__main__':
    unittest.main()
