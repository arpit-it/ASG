# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Explicit Mac root-pair/index observation. No common-store authority."""
import fcntl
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

PROFILE = 'explicit-absolute-gitfile-index-v1'
MARKER_LIMIT = 4096
ROOT_LIMIT = 1023
DESCRIPTORS = 128
CATALOG_ENTRIES = 64
CATALOG_BYTES = 4096
_LITERAL = re.compile(r'[A-Za-z0-9_. @+()/\-]+', re.ASCII)


def request(raw, index):
    """Validate only lexical request data, before touching either root."""
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > index.REQUEST_LIMIT:
        raise ValueError('Invalid request.')
    data = json.loads(raw, object_pairs_hook=index.unique)
    if (not isinstance(data, dict) or set(data) != {
            'version', 'scope', 'root', 'python', 'read_id', 'layout_profile', 'metadata_root'}
            or type(data['version']) is not int or data['version'] != 2
            or data['scope'] != 'imported-index-read-request'
            or data['layout_profile'] != PROFILE
            or not index.valid_path(data['python'])
            or not isinstance(data['read_id'], str)
            or re.fullmatch(r'[a-f0-9]{32}', data['read_id'], re.ASCII) is None
            or data['read_id'] == '0' * 32):
        raise ValueError('Invalid request.')
    for key in ('root', 'metadata_root'):
        path = data[key]
        if (not index.valid_path(path) or _LITERAL.fullmatch(path) is None
                or len(path.encode('ascii')) > ROOT_LIMIT or len(path.split('/')) > 33
                or index.inside(path, data['python']) or index.inside(data['python'], path)):
            raise ValueError('Invalid request.')
    if index.inside(data['root'], data['metadata_root']) or index.inside(data['metadata_root'], data['root']):
        raise ValueError('Invalid request.')
    return data


def _reader(index):
    class Reader(index.metadata.Reader):
        def __init__(self):
            super().__init__()
            self.roots, self.catalogs = [], []

        def bound(self):
            index.check()
            if len(self.fds) >= DESCRIPTORS:
                raise index.Refusal('invalid', 'bounds')

        def held_path(self, fd):
            raw = fcntl.fcntl(fd, fcntl.F_GETPATH, b'\0' * 1024)
            if b'\0' not in raw:
                raise index.Refusal('unsupported', 'layout')
            return raw.split(b'\0', 1)[0].decode('ascii')

        def root(self, path):
            self.bound()
            fd = super().root(path)
            if self.held_path(fd) != path:
                raise index.Refusal('unsupported', 'layout')
            self.roots.append((fd, path))
            return fd

        def directory(self, parent, name):
            self.bound()
            return super().directory(parent, name)

        def read(self, parent, name, limit):
            self.bound()
            value = super().read(parent, name, limit)
            index.check()
            return value

        def catalog(self, fd, required):
            self.bound()  # scandir duplicates this descriptor temporarily.
            before = index.metadata.signature(os.fstat(fd))
            names, size = [], 0
            with os.scandir(fd) as scan:
                for entry in scan:
                    index.check()
                    names.append(entry.name)
                    size += len(entry.name.encode('utf-8'))
                    if len(names) > CATALOG_ENTRIES or size > CATALOG_BYTES:
                        raise index.Refusal('invalid', 'bounds')
            if required not in names or sum(n.lower() == required.lower() for n in names) != 1:
                raise index.Refusal('unsupported', 'layout')
            return tuple(sorted(names)), before

        def remember(self, fd, required):
            self.catalogs.append((fd, required, self.catalog(fd, required)))

        def fence(self):
            for fd, required, expected in self.catalogs:
                index.check()
                if self.catalog(fd, required) != expected:
                    raise index.Refusal('changed', 'metadata_changed')

        def validate(self):
            index.check()
            super().validate()
            for fd, path in self.roots:
                if self.held_path(fd) != path:
                    raise index.Refusal('changed', 'metadata_changed')
            index.check()
    return Reader()


def _literal(raw, prefix, index):
    value = index.metadata.line(raw, 'layout')
    if not value.startswith(prefix):
        raise index.Refusal('unsupported', 'layout')
    value = value[len(prefix):]
    if not index.valid_path(value) or _LITERAL.fullmatch(value) is None:
        raise index.Refusal('unsupported', 'layout')
    return value


def _interpreter(data, index):
    value = index.python_identity(data)
    if index.inside(data['metadata_root'], value):
        raise index.Refusal('unavailable', 'invalid_request')
    return value


def _response(raw, data, index, status, reason):
    return {'version': 2, 'scope': 'imported-index-observation',
            'request_sha256': hashlib.sha256(raw.encode('utf-8')).hexdigest(),
            'read_id': data['read_id'], 'root': data['root'], 'status': status,
            'reason': reason, 'format': None, 'index_sha256': None,
            'index_byte_length': None, 'optional_caches': [], 'entries': [],
            'git_state_verified': False, 'working_tree': 'unknown',
            'head_membership': 'unknown', 'commit_authorized': False,
            'mutation_authorized': False, 'recorded_at': index.timestamp(),
            'layout_profile': PROFILE, 'metadata_root': data['metadata_root'],
            'layout_acquisition': None, 'repository_authenticated': False,
            'common_objects': 'unknown'}


def observe(raw, index):
    """Use the caller's decoder, cancellation state and deadline primitives."""
    data = request(raw, index)
    reader = None
    value = None
    index._deadline = time.monotonic() + 5
    try:
        index.check()
        if sys.platform != 'darwin' or not hasattr(fcntl, 'F_GETPATH') or not index.metadata.SUPPORTED_HOST:
            raise index.Refusal('unsupported', 'host')
        interpreter = _interpreter(data, index)
        reader = _reader(index)
        root = reader.root(data['root'])
        reader.remember(root, '.git')
        gitfile = reader.read(root, '.git', MARKER_LIMIT)
        if _literal(gitfile, 'gitdir: ', index) != data['metadata_root']:
            raise index.Refusal('unsupported', 'layout')
        target = reader.root(data['metadata_root'])
        reader.remember(target, 'gitdir')
        backlink = reader.read(target, 'gitdir', MARKER_LIMIT)
        if _literal(backlink, '', index) != data['root'] + '/.git':
            raise index.Refusal('unsupported', 'layout')
        try:
            os.stat('index.lock', dir_fd=target, follow_symlinks=False)
        except FileNotFoundError:
            reader.missing.append((target, 'index.lock'))
        else:
            raise index.Refusal('changed', 'lock_changed')
        try:
            content = reader.read(target, 'index', index.INDEX_LIMIT)
        except FileNotFoundError:
            raise index.Refusal('invalid', 'missing_index') from None
        entries, caches = index.decode(content)
        value = _response(raw, data, index, 'observed', None)
        value.update(format='index-v2-sha1', index_sha256=hashlib.sha256(content).hexdigest(),
                     index_byte_length=len(content), optional_caches=caches, entries=entries,
                     layout_acquisition={
                         'gitfile_sha256': hashlib.sha256(gitfile).hexdigest(),
                         'gitfile_byte_length': len(gitfile),
                         'backlink_sha256': hashlib.sha256(backlink).hexdigest(),
                         'backlink_byte_length': len(backlink)})
        if len(json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf-8')) > index.RESPONSE_LIMIT:
            raise index.Refusal('invalid', 'bounds')
        reader.fence()
        reader.validate()
        reader.fence()
        reader.validate()
        if _interpreter(data, index) != interpreter:
            raise index.Refusal('changed', 'metadata_changed')
        index.check()
    except index.Refusal as error:
        value = _response(raw, data, index, error.status, error.reason)
    except index.metadata.Refusal as error:
        if error.status == 'changed':
            status, reason = 'changed', 'metadata_changed'
        elif error.reason == 'metadata_too_large':
            status, reason = 'invalid', 'bounds'
        else:
            status, reason = 'unsupported', 'layout'
        value = _response(raw, data, index, status, reason)
    except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt):
        value = _response(raw, data, index, 'unavailable', 'read_unavailable')
    finally:
        if reader is not None:
            reader.close()
        if index._stop_requested:
            value = _response(raw, data, index, 'stopped', 'stopped')
        elif index._deadline is not None and time.monotonic() >= index._deadline:
            value = _response(raw, data, index, 'unavailable', 'read_unavailable')
        index._deadline = None
    return value


def main(argv):
    """Standalone trusted three-asset entry, also useful for owned fixtures."""
    try:
        spec = importlib.util.spec_from_file_location('asg_linked_index_entry', Path(__file__).with_name('imported_index.py'))
        index = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(index)
        os.umask(0o077)
        if len(argv) != 1:
            raise ValueError()
        signal.signal(signal.SIGTERM, index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > index.REQUEST_LIMIT:
                raise ValueError()
            raw = os.read(fd, index.REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or index.metadata.signature(os.fstat(fd)) != index.metadata.signature(before):
                raise ValueError()
        finally:
            os.close(fd)
        value = observe(raw, index)
        if index._stop_requested:
            value = _response(raw, request(raw, index), index, 'stopped', 'stopped')
        payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        if len(payload.encode('utf-8')) > index.RESPONSE_LIMIT:
            raise ValueError()
        print(payload)
        return 0 if value['status'] == 'observed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Original-index observation unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
