# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded scoped filesystem/index names. Never Git status or write authority."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import stat
import sys
import time


def _load_index():
    name = 'asg_workspace_inventory_index'
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name('imported_index.py'))
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


index = _load_index()
REQUEST_LIMIT = 16384
RESPONSE_LIMIT = 524288
ENTRIES = 256
FILES = 128
DIRECTORIES = 64
NAME_BYTES = 65536
DEPTH = 8
PATH_BYTES = 1024
TOTAL_FDS = 224
INDEX_NAMESPACE_BYTES = 262144
INDEX_NAMESPACE_COUNT = 8192
_NAME = re.compile(r'[A-Za-z0-9_. @+()\-]+', re.ASCII)


class InventoryError(Exception):
    def __init__(self, status, reason):
        self.status, self.reason = status, reason


def _unsupported():
    raise InventoryError('unsupported', 'unsupported_layout')


def _bounds():
    raise InventoryError('invalid', 'bounds')


def scopes(value):
    # Snapshot first. The reviewed selection must not alias mutable caller state.
    if type(value) is not list:
        raise ValueError()
    selected = list(value)
    if (not 1 <= len(selected) <= 4 or not all(type(s) is str for s in selected)
            or selected != sorted(set(selected)) or len({s.lower() for s in selected}) != len(selected)):
        raise ValueError()
    if selected == ['.']:
        return tuple(selected)
    for scope in selected:
        if (scope.startswith('/') or len(scope.encode('utf-8')) > PATH_BYTES
                or len(scope.split('/')) > DEPTH
                or any(part in ('', '.', '..') or part.lower() == '.git' or _NAME.fullmatch(part) is None
                       for part in scope.split('/'))
                or any(other != scope and scope.lower().startswith(other.lower() + '/') for other in selected)):
            raise ValueError()
    return tuple(selected)


def request(raw):
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError()
    data = json.loads(raw, object_pairs_hook=index.unique)
    keys = {'version', 'scope', 'root', 'python', 'inventory_id', 'index_request_sha256',
            'index_observation_sha256', 'index_sha256', 'index_byte_length', 'scope_paths'}
    if (not isinstance(data, dict) or set(data) != keys or type(data['version']) is not int
            or data['version'] != 1 or data['scope'] != 'imported-workspace-inventory-request'
            or not all(isinstance(data[k], str) and re.fullmatch(r'[a-f0-9]{64}', data[k], re.ASCII)
                       for k in ('index_request_sha256', 'index_observation_sha256', 'index_sha256'))
            or type(data['index_byte_length']) is not int or not 32 <= data['index_byte_length'] <= index.INDEX_LIMIT):
        raise ValueError()
    index.request(json.dumps({'version': 1, 'scope': 'imported-index-read-request',
                             'root': data['root'], 'python': data['python'], 'read_id': data['inventory_id']}))
    data['scope_paths'] = scopes(data['scope_paths'])
    return data


class BoundedReader(index.Reader):
    def directory(self, parent, name):
        if len(self.fds) >= TOTAL_FDS:
            _bounds()
        return super().directory(parent, name)

    def read(self, parent, name, limit):
        if len(self.fds) >= TOTAL_FDS:
            _bounds()
        return super().read(parent, name, limit)


class Inventory:
    def __init__(self, data):
        self.data = data
        self.scope_paths = tuple(data['scope_paths'])
        self.reader = BoundedReader()
        self.catalogs, self.files = {}, []
        self.entry_count = self.name_bytes = 0

    def catalog(self, fd):
        # scandir(fd) transiently duplicates fd. Reserve that descriptor too.
        if len(self.reader.fds) >= TOTAL_FDS:
            _bounds()
        names = []
        with os.scandir(fd) as scan:
            for entry in scan:
                index.check()
                names.append(entry.name)
                if len(names) > ENTRIES:
                    _bounds()
        return tuple(sorted(names))

    def remember(self, fd, prefix):
        if fd in self.catalogs:
            return self.catalogs[fd][0]
        if len(self.catalogs) >= DIRECTORIES:
            _bounds()
        before = index.metadata.signature(os.fstat(fd))
        names = self.catalog(fd)
        self.entry_count += len(names)
        try:
            self.name_bytes += sum(len(name.encode('utf-8')) for name in names)
        except UnicodeError:
            _unsupported()
        if self.entry_count > ENTRIES or self.name_bytes > NAME_BYTES:
            _bounds()
        if any(name.lower() == '.git' and (prefix or name != '.git') for name in names):
            _unsupported()
        self.catalogs[fd] = (names, before)
        return names

    def hold(self, parent, name, before):
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1:
            _unsupported()
        reader = self.reader
        if len(reader.fds) >= TOTAL_FDS:
            _bounds()
        fd = os.open(name, reader.file_flags, dir_fd=parent)
        reader.fds.append(fd)
        expected = index.metadata.signature(before)
        if expected != index.metadata.signature(os.fstat(fd)):
            raise InventoryError('changed', 'changed')
        reader.files.append((parent, name, fd, expected))

    def path(self, path):
        if len(path.encode('ascii')) > PATH_BYTES:
            _bounds()
        declared = self.namespace.get(path.lower())
        if declared is not None and declared != path:
            _unsupported()

    def walk(self, fd, prefix, depth):
        index.check()
        if depth > DEPTH:
            _bounds()
        seen = set()
        for name in self.remember(fd, prefix):
            index.check()
            if _NAME.fullmatch(name) is None or name in ('.', '..') or name.lower() in seen:
                _unsupported()
            seen.add(name.lower())
            if name == '.git' and prefix == '':
                continue
            path = prefix + name
            self.path(path)
            self.name_bytes += len(prefix.encode('ascii'))
            if self.name_bytes > NAME_BYTES:
                _bounds()
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
            if stat.S_ISDIR(info.st_mode):
                if path in self.index_paths:
                    _unsupported()
                if depth >= DEPTH:
                    _bounds()
                self.walk(self.reader.directory(fd, name), path + '/', depth + 1)
            elif stat.S_ISREG(info.st_mode):
                if path in self.index_directories:
                    _unsupported()
                if len(self.files) >= FILES:
                    _bounds()
                self.hold(fd, name, info)
                self.files.append({'path': path, 'index_declaration': 'indexed' if path in self.index_paths else 'not_declared'})
            else:
                _unsupported()

    def fence(self):
        for directory, (names, expected) in self.catalogs.items():
            index.check()
            if names != self.catalog(directory) or expected != index.metadata.signature(os.fstat(directory)):
                raise InventoryError('changed', 'changed')

    def candidate(self, raw, request_hash):
        files = sorted(self.files, key=lambda item: item['path'])
        observed = {item['path'] for item in files}
        missing = sorted(path for path in self.index_paths - observed if self.scope_paths == ('.',)
                         or any(path == scope or path.startswith(scope + '/') for scope in self.scope_paths))
        if (len(files) + len(missing) > ENTRIES
                or self.name_bytes + sum(len(path.encode('ascii')) for path in missing) > NAME_BYTES):
            _bounds()
        value = response(request_hash, 'observed', None)
        value.update(index_sha256=hashlib.sha256(raw).hexdigest(), index_byte_length=len(raw),
                     scope_paths=list(self.scope_paths), files=files, index_paths_not_seen=missing)
        return value

    def acquire_index(self):
        reader = self.reader
        root = reader.root(self.data['root'])
        reader.git = reader.directory(root, '.git')
        reader.layout()
        return root, reader.read(reader.git, 'index', index.INDEX_LIMIT)

    def acquire(self, request_hash):
        reader, data = self.reader, self.data
        index.check()
        root, raw = self.acquire_index()
        if len(raw) != data['index_byte_length'] or hashlib.sha256(raw).hexdigest() != data['index_sha256']:
            raise InventoryError('changed', 'index_changed')
        entries, _ = index.decode(raw)
        self.index_paths = {entry['path'] for entry in entries}
        self.namespace = {}
        self.index_directories = set()
        namespace_bytes = 0
        for path in self.index_paths:
            parts = path.split('/')
            for i in range(1, len(parts) + 1):
                index.check()
                prefix = '/'.join(parts[:i])
                key = prefix.lower()
                if (key in self.namespace and self.namespace[key] != prefix
                        or i < len(parts) and prefix in self.index_paths):
                    _unsupported()
                if key not in self.namespace:
                    namespace_bytes += len(prefix.encode('ascii'))
                    if len(self.namespace) >= INDEX_NAMESPACE_COUNT or namespace_bytes > INDEX_NAMESPACE_BYTES:
                        _bounds()
                self.namespace[key] = prefix
                if i < len(parts):
                    self.index_directories.add(prefix)
        directories = {'': root}
        for scope in self.scope_paths:
            if scope == '.':
                self.walk(root, '', 0)
                continue
            parent, prefix = root, ''
            for name in scope.split('/'):
                names = self.remember(parent, prefix)
                if name not in names or sum(n.lower() == name.lower() for n in names) != 1:
                    _unsupported()
                path = prefix + name
                self.path(path)
                if path in self.index_paths:
                    _unsupported()
                if path not in directories:
                    directories[path] = reader.directory(parent, name)
                parent, prefix = directories[path], path + '/'
            self.walk(parent, prefix, len(scope.split('/')))
        value = self.candidate(raw, request_hash)
        self.fence()
        reader.validate()
        self.fence()
        reader.validate()
        index.check()
        return value


def response(request_hash, status, reason):
    return {'version': 1, 'scope': 'imported-workspace-inventory-observation',
            'request_sha256': request_hash, 'status': status, 'reason': reason, 'recorded_at': index.timestamp(),
            'index_sha256': None, 'index_byte_length': None, 'scope_paths': [], 'files': [], 'index_paths_not_seen': [],
            'git_state_verified': False, 'git_untracked': 'unknown', 'git_ignored': 'unknown', 'git_filters': 'unknown',
            'repository_authenticated': False, 'mutation_authorized': False, 'commit_authorized': False}


def observe(raw):
    # The distinct linked profile alone loads its two additional trusted assets.
    if len(raw.encode('utf-8')) <= REQUEST_LIMIT:
        header = json.loads(raw)
        if (isinstance(header, dict) and type(header.get('version')) is int and header['version'] == 2
                and header.get('layout_profile') == 'explicit-linked-literal-workspace-inventory-v1'):
            spec = importlib.util.spec_from_file_location(
                'asg_linked_workspace_inventory', Path(__file__).with_name('imported_linked_workspace_inventory.py'))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module.observe(raw, sys.modules[__name__])
    data = request(raw)
    request_hash = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    inventory, value = None, response(request_hash, 'unavailable', 'unavailable')
    index._deadline = time.monotonic() + 5
    try:
        index.check()
        python = index.python_identity(data)
        inventory = Inventory(data)
        value = inventory.acquire(request_hash)
        if index.python_identity(data) != python:
            raise InventoryError('changed', 'changed')
        index.check()
    except InventoryError as error:
        value = response(request_hash, error.status, error.reason)
    except index.Refusal as error:
        status = error.status
        reason = 'stopped' if status == 'stopped' else 'changed' if status == 'changed' else 'bounds' if error.reason == 'bounds' else 'unsupported_layout' if status == 'unsupported' else 'invalid_index' if status == 'invalid' else 'unavailable'
        value = response(request_hash, status, reason)
    except index.metadata.Refusal as error:
        status = 'changed' if error.status == 'changed' else 'invalid' if error.reason == 'metadata_too_large' else 'unsupported'
        value = response(request_hash, status, 'changed' if status == 'changed' else 'bounds' if status == 'invalid' else 'unsupported_layout')
    except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt):
        value = response(request_hash, 'unavailable', 'unavailable')
    finally:
        if inventory is not None:
            inventory.reader.close()
        if index._stop_requested:
            value = response(request_hash, 'stopped', 'stopped')
        elif index._deadline is not None and time.monotonic() >= index._deadline:
            value = response(request_hash, 'unavailable', 'unavailable')
        index._deadline = None
    return value


def main(argv):
    try:
        os.umask(0o077)
        if len(argv) != 1 or not index.metadata.SUPPORTED_HOST:
            raise ValueError()
        signal.signal(signal.SIGTERM, index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > REQUEST_LIMIT:
                raise ValueError()
            raw = os.read(fd, REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or index.metadata.signature(os.fstat(fd)) != index.metadata.signature(before):
                raise ValueError()
        finally:
            os.close(fd)
        value = observe(raw)
        payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        if len(payload.encode('utf-8')) > RESPONSE_LIMIT:
            raise ValueError()
        if index._stop_requested:
            stopped = response(value['request_sha256'], 'stopped', 'stopped')
            if value['version'] == 2:
                stopped.update(version=2, layout_profile=value['layout_profile'],
                               metadata_root=value['metadata_root'], layout_acquisition=None,
                               common_objects='unknown')
            value = stopped
            payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        print(payload)
        return 0 if value['status'] == 'observed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Workspace inventory unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
