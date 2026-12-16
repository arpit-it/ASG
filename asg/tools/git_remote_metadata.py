# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Explicit bounded repository-local declarations, never effective Git config.

Does not invoke Git, contact hosts, read global config, expand includes/rewrites,
resolve credentials, write project data or emit raw URL values.
"""
import argparse
import contextlib
import json
import os
import re
import stat
from urllib.parse import urlsplit

MAX_BYTES = 65536
_NAME = re.compile(r'[A-Za-z0-9._-]{1,64}\Z')
_HOST_LABEL = re.compile(r'[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\Z')
_PATH = re.compile(r'/[A-Za-z0-9._/-]+\Z')

def _host(value):
    if not value or len(value) > 253 or not value.isascii():
        return None
    value = value.lower()
    return value if all(_HOST_LABEL.fullmatch(label) for label in value.split('.')) else None

def _path(value):
    return value if (len(value) <= 512 and _PATH.fullmatch(value) and
                     all(part not in ('.', '..') for part in value.split('/'))) else None

def _identity(name, value):
    unknown = dict(name=name, kind='unresolved', host=None, path=None, redacted=True)
    if len(value) > 2048 or any(ord(c) < 33 or ord(c) == 127 for c in value):
        return unknown
    try:
        if value.startswith(('https://', 'ssh://')):
            parsed = urlsplit(value)
            host = _host(parsed.hostname)
            if host is None or parsed.port is not None:
                return unknown
            private = parsed.username is not None or parsed.password is not None or bool(parsed.query or parsed.fragment)
            path = None if private else _path(parsed.path)
            if not private and path is None:
                return unknown
            return dict(name=name, kind=parsed.scheme, host=host, path=path, redacted=private)
        if '://' in value or '::' in value:
            return unknown
        # SCP-like syntax is never executed. User-bearing forms expose host only.
        match = re.fullmatch(r'(?:(?P<user>[^@:/]+)@)?(?P<host>[A-Za-z0-9.-]+):(?P<path>[^:]+)', value)
        if match and (host := _host(match['host'])):
            private = match['user'] is not None or '?' in match['path'] or '#' in match['path']
            path = None if private else _path('/' + match['path'].lstrip('/'))
            if private or path is not None:
                return dict(name=name, kind='ssh', host=host, path=path, redacted=private)
    except (ValueError, UnicodeError):
        pass
    return unknown

def result(status, remotes=None):
    reason = dict(not_present='no_direct_config', unresolved='unsupported_config',
                  changed='config_changed', unavailable='read_unavailable',
                  unsupported='direct_git_directory_required').get(status)
    return dict(version=1, scope='declared-git-remotes', status=status,
                reason=reason, remotes=remotes or [], effective_configuration=False,
                network_contacted=False, credentials_retained=False)

def parse_config(raw):
    """Intentionally small literal grammar. Unsupported syntax stays unresolved."""
    try:
        if not isinstance(raw, bytes) or len(raw) > MAX_BYTES:
            raise ValueError()
        text = raw.decode('utf-8')
        section, subsection = None, None
        remotes, seen_keys = {}, set()
        for line in text.split('\n'):
            if len(line) > 4096 or '\r' in line or '\x00' in line:
                raise ValueError()
            line = line.strip(' \t')
            if not line or line.startswith(('#', ';')):
                continue
            if line.startswith('['):
                match = re.fullmatch(r'\[(core|remote|branch)(?: "([A-Za-z0-9._/-]{1,128})")?\]', line)
                if not match:
                    raise ValueError()
                section, subsection = match.groups()
                if (section == 'core') != (subsection is None):
                    raise ValueError()
                if section == 'remote':
                    if not _NAME.fullmatch(subsection) or subsection in remotes or len(remotes) >= 16:
                        raise ValueError()
                    remotes[subsection] = None
                continue
            match = re.fullmatch(r'([A-Za-z][A-Za-z0-9]*)\s*=\s*(.*)', line)
            if section is None or not match:
                raise ValueError()
            key, value = match.groups()
            key = key.lower()
            if (section, subsection, key) in seen_keys or '\\' in value:
                raise ValueError()
            seen_keys.add((section, subsection, key))
            if value.startswith('"'):
                if len(value) < 2 or not value.endswith('"') or '"' in value[1:-1]:
                    raise ValueError()
                value = value[1:-1]
            elif '"' in value:
                raise ValueError()
            if any(ord(c) < 32 or ord(c) == 127 for c in value):
                raise ValueError()
            if section == 'remote':
                if key == 'url':
                    remotes[subsection] = _identity(subsection, value)
                elif key != 'fetch':
                    raise ValueError()
            elif section == 'core':
                if key not in {'repositoryformatversion', 'filemode', 'bare', 'logallrefupdates', 'ignorecase', 'precomposeunicode'} or not re.fullmatch(r'[A-Za-z0-9]+', value):
                    raise ValueError()
            elif key not in {'remote', 'merge'} or not re.fullmatch(r'[A-Za-z0-9._/*+-]+', value):
                raise ValueError()
        if any(value is None for value in remotes.values()):
            raise ValueError()
        return result('observed', [remotes[name] for name in sorted(remotes)])
    except (ValueError, UnicodeError, TypeError):
        return result('unresolved')

def _signature(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_nlink,
            info.st_size, info.st_mtime_ns, info.st_ctime_ns)

def inspect(root, *, after_read=None):
    """Owned descriptors only; any detectable path/read change refuses output."""
    if not hasattr(os, 'O_NOFOLLOW') or not isinstance(root, str) or not root.startswith('/') or root == '/' or os.path.normpath(root) != root or len(root) > 4096 or any(ord(c) < 32 or ord(c) == 127 for c in root):
        return result('unavailable')
    parts = root.split('/')[1:]
    if len(parts) > 64:
        return result('unavailable')
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        with contextlib.ExitStack() as stack:
            def owned(fd):
                stack.callback(os.close, fd)
                return fd
            parent = owned(os.open('/', flags))
            entries = []
            for name in parts:
                child = owned(os.open(name, flags, dir_fd=parent))
                info = os.fstat(child)
                entries.append((parent, name, _signature(info)))
                parent = child
            try:
                git = owned(os.open('.git', flags, dir_fd=parent))
            except OSError:
                return result('unsupported')
            entries.append((parent, '.git', _signature(os.fstat(git))))
            try:
                fd = owned(os.open('config', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=git))
            except FileNotFoundError:
                return result('not_present')
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 <= info.st_size <= MAX_BYTES:
                return result('unavailable')
            entries.append((git, 'config', _signature(info)))
            chunks, count = [], 0
            while count <= MAX_BYTES:
                block = os.read(fd, min(8192, MAX_BYTES + 1 - count))
                if not block:
                    break
                chunks.append(block)
                count += len(block)
            if count > MAX_BYTES:
                return result('unavailable')
            observed = parse_config(b''.join(chunks))
            if after_read is not None:
                after_read()
            if _signature(os.fstat(fd)) != _signature(info) or any(
                    _signature(os.stat(name, dir_fd=directory, follow_symlinks=False)) != signature
                    for directory, name, signature in entries):
                return result('changed')
            return observed
    except (OSError, ValueError, UnicodeError):
        return result('unavailable')

def main():
    parser = argparse.ArgumentParser(description='Read declared local remote identities without Git or network.')
    parser.add_argument('--root', required=True)
    args = parser.parse_args()
    print(json.dumps(inspect(args.root), separators=(',', ':')))

if __name__ == '__main__':
    main()
