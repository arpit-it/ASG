# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from git_remote_metadata import inspect, parse_config, MAX_BYTES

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

if __name__=='__main__':unittest.main()
