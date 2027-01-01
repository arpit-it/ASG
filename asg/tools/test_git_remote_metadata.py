# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from git_remote_metadata import inspect, inspect_linked, parse_config, MAX_BYTES

class RemoteConfigTests(unittest.TestCase):
    def test_safe_literal_https_and_ssh_are_declarations_not_connections(self):
        raw=b'[core]\n repositoryformatversion = 0\n[remote "origin"]\n url = https://example.com/owner/repo.git\n fetch = +refs/heads/*:refs/remotes/origin/*\n[remote "backup"]\n url = ssh://example.org/owner/repo\n'
        value=parse_config(raw)
        self.assertEqual(value['status'],'observed')
        self.assertEqual([r['name'] for r in value['remotes']],['backup','origin'])
        self.assertEqual(value['remotes'][1]['path'],'/owner/repo.git')
        self.assertFalse(value['effective_configuration']); self.assertFalse(value['network_contacted'])

    def test_private_url_components_never_escape(self):
        token='PRIVATE_CREDENTIAL_CANARY'
        for url in [f'https://user:{token}@example.com/private/repo',f'https://example.com/private?token={token}',f'https://example.com/private#{token}',f'ssh://{token}@example.com/private',f'{token}@example.com:private/repo']:
            value=parse_config(f'[remote "origin"]\n url = {url}\n'.encode())
            self.assertNotIn(token,json.dumps(value));self.assertNotIn('/private',json.dumps(value))
            self.assertEqual(value['remotes'][0]['host'],'example.com');self.assertTrue(value['remotes'][0]['redacted'])

    def test_unsupported_grammar_and_duplicate_urls_refuse_privately(self):
        for raw in [b'[include]\n path = PRIVATE\n',b'[url "PRIVATE"]\n insteadOf = x\n',b'[remote "origin"]\n url = https://example.com/a\n url = PRIVATE\n',b'[remote "origin"]\n url = PRIVATE\\\ncontinued\n',b'[remote "origin"]\n url = PRIVATE\x00\n',b'x'*(MAX_BYTES+1),b'\xff']:
            value=parse_config(raw);self.assertEqual(value['status'],'unresolved');self.assertNotIn('PRIVATE',json.dumps(value));self.assertEqual(value['remotes'],[])

    def test_unknown_url_never_returns_raw_values(self):
        for url in ['ext::PRIVATE','file:///PRIVATE','https://bad%host/PRIVATE','../PRIVATE','https://example.com/a/../PRIVATE','https://example.com:443/PRIVATE']:
            value=parse_config(f'[remote "origin"]\nurl = {url}\n'.encode())
            self.assertEqual(value['remotes'][0]['kind'],'unresolved');self.assertNotIn('PRIVATE',json.dumps(value))

    def test_owned_direct_read_and_changed_refusal_leave_config_unchanged(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp).resolve();(root/'.git').mkdir();config=root/'.git/config';raw=b'[remote "origin"]\n url = https://example.com/owner/repo\n';config.write_bytes(raw)
            self.assertEqual(inspect(str(root))['status'],'observed');self.assertEqual(config.read_bytes(),raw)
            def change():config.write_bytes(raw+b'# changed\n')
            self.assertEqual(inspect(str(root),after_read=change)['status'],'changed')

    def test_missing_direct_config_must_still_be_absent_at_publication(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            (root / '.git').mkdir()
            config = root / '.git/config'
            self.assertEqual(inspect(str(root))['status'], 'not_present')
            self.assertFalse(config.exists())

            raw = b'[remote "origin"]\n url = https://example.com/owner/repo\n'
            raced = inspect(str(root), after_read=lambda: config.write_bytes(raw))
            self.assertEqual(raced['status'], 'changed')
            self.assertEqual(raced['remotes'], [])
            self.assertEqual(config.read_bytes(), raw)
            retry = inspect(str(root))
            self.assertEqual(retry['status'], 'observed')
            self.assertEqual(retry['remotes'][0]['name'], 'origin')

    def test_missing_direct_config_rechecks_the_entry_without_following_links(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            (root / '.git').mkdir()
            config = root / '.git/config'
            real_stat = os.stat

            def add_link_after_directory_check(name, **kwargs):
                info = real_stat(name, **kwargs)
                if name == '.git':
                    config.symlink_to('missing')
                return info

            with patch.object(os, 'stat', add_link_after_directory_check):
                raced = inspect(str(root))
            self.assertTrue(config.is_symlink())
            self.assertEqual(raced['status'], 'changed')
            self.assertEqual(raced['remotes'], [])

    def test_missing_direct_config_refuses_replaced_folders(self):
        for folder in ('repo', 'repo/.git'):
            with self.subTest(folder=folder), tempfile.TemporaryDirectory() as temp:
                base = Path(temp).resolve()
                root = base / 'repo'
                (root / '.git').mkdir(parents=True)

                def replace():
                    (base / folder).rename(base / 'previous')
                    (root / '.git').mkdir(parents=True)

                raced = inspect(str(root), after_read=replace)
                self.assertEqual(raced['status'], 'changed')
                self.assertEqual(raced['remotes'], [])
                self.assertEqual(inspect(str(root))['status'], 'not_present')

    def test_indirection_symlink_and_oversize_never_read_outside_config(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp).resolve();(root/'.git').write_text('gitdir: /PRIVATE')
            self.assertEqual(inspect(str(root))['status'],'unsupported');(root/'.git').unlink();(root/'.git').mkdir()
            target=root/'private';target.write_text('PRIVATE');(root/'.git/config').symlink_to(target)
            self.assertEqual(inspect(str(root))['status'],'unavailable');(root/'.git/config').unlink();(root/'.git/config').write_bytes(b'x'*(MAX_BYTES+1))
            self.assertEqual(inspect(str(root))['status'],'unavailable')

    def test_fixed_cli_stdout_stderr_never_contain_credentials(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp).resolve();(root/'.git').mkdir();config=root/'.git/config';config.write_text('[remote "origin"]\n url = https://PRIVATE_TOKEN@example.com/repo?PRIVATE_QUERY#PRIVATE_FRAGMENT\n')
            value=subprocess.run([sys.executable,'-I','-S','-B',str(Path(__file__).with_name('git_remote_metadata.py')),'--root',str(root)],capture_output=True,timeout=5,check=True)
            self.assertNotIn(b'PRIVATE',value.stdout+value.stderr);self.assertEqual(value.stderr,b'');self.assertTrue(json.loads(value.stdout)['remotes'][0]['redacted'])

    def test_fifo_hardlink_and_exact_byte_boundary(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp).resolve();(root/'.git').mkdir();config=root/'.git/config'
            os.mkfifo(config)
            value=subprocess.run([sys.executable,'-I','-S','-B',str(Path(__file__).with_name('git_remote_metadata.py')),'--root',str(root)],capture_output=True,timeout=3,check=True)
            self.assertEqual(json.loads(value.stdout)['status'],'unavailable');self.assertEqual(value.stderr,b'')
            config.unlink();target=root/'target';target.write_text('PRIVATE');os.link(target,config)
            self.assertEqual(inspect(str(root))['status'],'unavailable');config.unlink()
            raw=b'#'+b'a'*100+b'\n';raw=(raw*(MAX_BYTES//len(raw)+1))[:MAX_BYTES]
            config.write_bytes(raw);self.assertEqual(inspect(str(root))['status'],'observed')
            config.write_bytes(raw+b' ');self.assertEqual(inspect(str(root))['status'],'unavailable')

    def test_rename_of_config_or_root_refuses_previously_read_declarations(self):
        for change_root in (False,True):
            with tempfile.TemporaryDirectory() as temp:
                base=Path(temp).resolve();root=base/'project';root.mkdir();(root/'.git').mkdir();config=root/'.git/config';config.write_text('[remote "origin"]\nurl = https://example.com/repo\n')
                def change():
                    if change_root:root.rename(base/'moved')
                    else:config.rename(root/'.git/old-config')
                self.assertNotEqual(inspect(str(root),after_read=change)['status'],'observed')

    def test_malformed_private_uris_and_configuration_extensions_are_private(self):
        for url in ['https://PRIVATE@example.com:bad/repo','https://PRIVATE@[invalid/repo','ssh://PRIVATE@example.com:99999/repo']:
            value=parse_config(f'[remote "origin"]\nurl = {url}\n'.encode());self.assertNotIn('PRIVATE',json.dumps(value));self.assertEqual(value['remotes'][0]['kind'],'unresolved')
        for raw in [b'[credential]\nhelper = PRIVATE\n',b'[includeIf "PRIVATE"]\npath = PRIVATE\n',b'[url "PRIVATE"]\ninsteadOf = PRIVATE\n']:
            self.assertEqual(parse_config(raw)['status'],'unresolved');self.assertNotIn('PRIVATE',json.dumps(parse_config(raw)))

class LinkedRemoteConfigTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.base=Path(self.temp.name).resolve();self.root=self.base/'work';self.common=self.base/'common';self.private=self.common/'worktrees'/'one';self.root.mkdir();self.private.mkdir(parents=True)
        self.marker=self.root/'.git';self.backlink=self.private/'gitdir';self.commondir=self.private/'commondir';self.config=self.common/'config'
        self.marker.write_text('gitdir: '+str(self.private)+'\n');self.backlink.write_text(str(self.root)+'/.git\n');self.commondir.write_text('../..\n');self.config.write_text('[remote "origin"]\nurl = https://PRIVATE_USER:PRIVATE_SECRET@example.com/private?PRIVATE_QUERY#PRIVATE_FRAGMENT\n')
    def tearDown(self):self.temp.cleanup()
    def read(self,**kw):return inspect_linked(str(self.root),str(self.private),str(self.common),'/trusted/python',**kw)
    def test_malformed_unicode_inputs_refuse_before_filesystem_access(self):
        inputs=[str(self.root),str(self.private),str(self.common),'/trusted/python']
        for index in range(4):
            bad=list(inputs);bad[index]='/PRIVATE/\udcff'
            value=inspect_linked(*bad);self.assertEqual(value['observation']['status'],'unsupported');self.assertNotIn('PRIVATE',json.dumps(value));self.assertIsNone(value['layout_sha256'])
        value=subprocess.run([sys.executable,'-I','-S','-B',str(Path(__file__).with_name('git_remote_metadata.py')),'--root','/PRIVATE/\udcff','--metadata-root',str(self.private),'--common-root',str(self.common),'--reviewed-python','/trusted/python'],capture_output=True,timeout=3,check=True)
        self.assertEqual(value.stderr,b'');self.assertNotIn(b'PRIVATE',value.stdout);self.assertEqual(json.loads(value.stdout)['observation']['status'],'unsupported')
    def test_common_config_has_bound_distinct_scope_and_private_identity(self):
        before={p:p.read_bytes() for p in [self.marker,self.backlink,self.commondir,self.config]}
        value=self.read();self.assertEqual(value['scope'],'declared-linked-git-remotes');self.assertEqual(value['observation']['status'],'observed');self.assertEqual(len(value['layout_sha256']),3);self.assertEqual(len(value['request_sha256']),64);self.assertNotIn('PRIVATE',json.dumps(value));self.assertEqual(value['observation']['remotes'][0]['host'],'example.com');self.assertEqual(before,{p:p.read_bytes() for p in before})
        (self.private/'config.worktree').write_text('PRIVATE_UNREAD_INVALID')
        self.assertEqual(self.read()['observation']['status'],'observed')
    def test_no_discovery_or_alternate_pointer_target(self):
        for file,wrong in [(self.marker,'gitdir: /PRIVATE_UNREVIEWED\n'),(self.backlink,'/PRIVATE_UNREVIEWED/.git\n'),(self.commondir,'/PRIVATE_UNREVIEWED\n')]:
            before=file.read_bytes();file.write_text(wrong);value=self.read();self.assertEqual(value['observation']['status'],'unsupported');self.assertNotIn('PRIVATE',json.dumps(value));file.write_bytes(before)
    def test_changed_each_marker_or_config_refuses(self):
        for file in [self.marker,self.backlink,self.commondir,self.config]:
            before=file.read_bytes()
            value=self.read(after_read=lambda:file.write_bytes(before+b'# changed'))
            self.assertNotEqual(value['observation']['status'],'observed');self.assertEqual(value['observation']['remotes'],[]);file.write_bytes(before)
    def test_symlink_hardlink_fifo_and_oversize_are_bounded_refusals(self):
        for file in [self.marker,self.config]:
            before=file.read_bytes();file.unlink();target=self.base/'private';target.write_bytes(before);file.symlink_to(target);self.assertEqual(self.read()['observation']['status'],'unavailable');file.unlink();os.link(target,file);self.assertEqual(self.read()['observation']['status'],'unavailable');file.unlink();os.mkfifo(file);value=subprocess.run([sys.executable,'-I','-S','-B',str(Path(__file__).with_name('git_remote_metadata.py')),'--root',str(self.root),'--metadata-root',str(self.private),'--common-root',str(self.common),'--reviewed-python','/trusted/python'],capture_output=True,timeout=3,check=True);self.assertEqual(json.loads(value.stdout)['observation']['status'],'unavailable');self.assertEqual(value.stderr,b'');file.unlink();file.write_bytes(b'x'*(MAX_BYTES+1));self.assertEqual(self.read()['observation']['status'],'unavailable');file.write_bytes(before);target.unlink()
    def test_missing_config_and_creation_race_are_fenced(self):
        self.config.unlink();self.assertEqual(self.read()['observation']['status'],'not_present')
        value=self.read(after_read=lambda:self.config.write_text('PRIVATE'));self.assertNotEqual(value['observation']['status'],'not_present');self.assertEqual(value['observation']['remotes'],[])
    def test_root_geometry_and_aliases_refuse(self):
        self.assertEqual(inspect_linked(str(self.root),str(self.common),str(self.private),'/trusted/python')['observation']['status'],'unsupported')
        alias=self.base/'alias';alias.symlink_to(self.common,target_is_directory=True)
        self.assertEqual(inspect_linked(str(self.root),str(alias/'worktrees/one'),str(alias),'/trusted/python')['observation']['status'],'unavailable')
    def test_root_and_config_replacement_are_refused(self):
        value=self.read(after_read=lambda:self.config.rename(self.common/'old-config'));self.assertNotEqual(value['observation']['status'],'observed')
        (self.common/'old-config').rename(self.config)
        value=self.read(after_read=lambda:self.root.rename(self.base/'moved'));self.assertNotEqual(value['observation']['status'],'observed')
    def test_cli_fixed_linked_flags_never_emit_private_inputs(self):
        value=subprocess.run([sys.executable,'-I','-S','-B',str(Path(__file__).with_name('git_remote_metadata.py')),'--root',str(self.root),'--metadata-root',str(self.private),'--common-root',str(self.common),'--reviewed-python','/trusted/python'],capture_output=True,timeout=3,check=True)
        self.assertEqual(value.stderr,b'');self.assertNotIn(b'PRIVATE',value.stdout);self.assertEqual(json.loads(value.stdout)['observation']['status'],'observed')

if __name__=='__main__':unittest.main()
