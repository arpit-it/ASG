# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Explicit linked-index inventory; canonical traversal, no source contents."""
import errno
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import stat
import sys
import time

PROFILE = 'explicit-linked-literal-workspace-inventory-v1'
LEGACY_KEYS = {'version', 'scope', 'root', 'python', 'inventory_id',
               'index_request_sha256', 'index_observation_sha256', 'index_sha256',
               'index_byte_length', 'scope_paths'}


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(filename))
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


linked = _load('asg_linked_inventory_reader', 'imported_linked_index.py')


def request(raw, inventory):
    """Parse a private immutable-by-ownership snapshot before filesystem reads."""
    index = inventory.index
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > inventory.REQUEST_LIMIT:
        raise ValueError('Invalid request.')
    data = json.loads(raw, object_pairs_hook=index.unique)
    if (not isinstance(data, dict) or set(data) != LEGACY_KEYS | {
            'layout_profile', 'metadata_root', 'layout_acquisition'}
            or type(data['version']) is not int or data['version'] != 2
            or data['layout_profile'] != PROFILE):
        raise ValueError('Invalid request.')
    inventory.request(json.dumps({**{key: data[key] for key in LEGACY_KEYS}, 'version': 1}))
    linked.request(json.dumps({
        'version': 2, 'scope': 'imported-index-read-request', 'root': data['root'],
        'python': data['python'], 'read_id': data['inventory_id'],
        'layout_profile': linked.PROFILE, 'metadata_root': data['metadata_root']}), index)
    proof = data['layout_acquisition']
    if not isinstance(proof, dict) or set(proof) != {
            'gitfile_sha256', 'gitfile_byte_length', 'backlink_sha256', 'backlink_byte_length'}:
        raise ValueError('Invalid request.')
    for key, literal in [('gitfile', 'gitdir: ' + data['metadata_root']),
                         ('backlink', data['root'] + '/.git')]:
        content = literal.encode('ascii')
        size = proof[key + '_byte_length']
        if (type(size) is not int or size not in (len(content), len(content) + 1)
                or proof[key + '_sha256'] != hashlib.sha256(
                    content + (b'\n' if size == len(content) + 1 else b'')).hexdigest()):
            raise ValueError('Invalid request.')
    data['scope_paths'] = inventory.scopes(data['scope_paths'])
    return data


def _fingerprint(raw):
    return len(raw), hashlib.sha256(raw).hexdigest()


def _extend(value, data, proof=None):
    value.update(version=2, layout_profile=PROFILE, metadata_root=data['metadata_root'],
                 layout_acquisition=proof, common_objects='unknown')
    return value


def _blank(request_hash, data, inventory, status, reason):
    return _extend(inventory.response(request_hash, status, reason), data)


def _inventory(data, inventory):
    """Specialize acquisition only; keep the canonical namespace/walk semantics."""
    index = inventory.index

    class JointInventory(inventory.Inventory):
        def __init__(self):
            super().__init__(data)
            self.reader = linked._reader(index)
            self.proof = None

        def catalog(self, fd):
            self.reader.bound()  # Reserve the transient scandir descriptor.
            return super().catalog(fd)

        def hold(self, parent, name, before):
            self.reader.bound()
            return super().hold(parent, name, before)

        def fence(self):
            self.reader.fence()
            super().fence()

        def acquire_index(self):
            reader = self.reader
            root = reader.root(data['root'])
            reader.remember(root, '.git')
            marker = reader.read(root, '.git', linked.MARKER_LIMIT)
            proof = data['layout_acquisition']
            if (_fingerprint(marker) != (proof['gitfile_byte_length'], proof['gitfile_sha256'])
                    or linked._literal(marker, 'gitdir: ', index) != data['metadata_root']):
                raise inventory.InventoryError('changed', 'changed')
            meta = reader.root(data['metadata_root'])
            reader.remember(meta, 'gitdir')
            backlink = reader.read(meta, 'gitdir', linked.MARKER_LIMIT)
            if (_fingerprint(backlink) != (proof['backlink_byte_length'], proof['backlink_sha256'])
                    or linked._literal(backlink, '', index) != data['root'] + '/.git'):
                raise inventory.InventoryError('changed', 'changed')
            try:
                os.stat('index.lock', dir_fd=meta, follow_symlinks=False)
            except FileNotFoundError:
                reader.missing.append((meta, 'index.lock'))
            else:
                raise inventory.InventoryError('changed', 'changed')
            self.proof = {
                'gitfile_sha256': hashlib.sha256(marker).hexdigest(),
                'gitfile_byte_length': len(marker),
                'backlink_sha256': hashlib.sha256(backlink).hexdigest(),
                'backlink_byte_length': len(backlink)}
            return root, reader.read(meta, 'index', index.INDEX_LIMIT)

        def candidate(self, raw, request_hash):
            value = _extend(super().candidate(raw, request_hash), data, self.proof)
            if len(json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf-8')) > inventory.RESPONSE_LIMIT:
                raise inventory.InventoryError('invalid', 'bounds')
            return value

    return JointInventory()


def _close_owned(reader):
    """Check every owned close; recover interrupted closes without hiding doubt."""
    held = tuple(reader.fds)
    identities = {}
    certain = True
    for fd in held:
        try:
            info = os.fstat(fd)
            identities[fd] = (info.st_dev, info.st_ino)
        except OSError:
            certain = False
    try:
        reader.close()
    except (OSError, ValueError, KeyboardInterrupt):
        certain = False
    for fd in held:
        for _ in range(3):
            try:
                info = os.fstat(fd)
            except OSError as error:
                if error.errno != errno.EBADF:
                    certain = False
                break
            # A still-open descriptor after the canonical close invalidates facts.
            certain = False
            if identities.get(fd) != (info.st_dev, info.st_ino):
                break  # Never close a foreign/reused descriptor.
            try:
                os.close(fd)
            except OSError:
                pass
        try:
            os.fstat(fd)
        except OSError as error:
            if error.errno != errno.EBADF:
                certain = False
        else:
            certain = False
    return certain


def observe(raw, inventory):
    data = request(raw, inventory)
    index = inventory.index
    request_hash = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    joint, value = None, None
    index._deadline = time.monotonic() + 5
    try:
        index.check()
        if (sys.platform != 'darwin' or not hasattr(linked.fcntl, 'F_GETPATH')
                or not index.metadata.SUPPORTED_HOST):
            raise inventory.InventoryError('unsupported', 'unsupported_layout')
        python = linked._interpreter(data, index)
        joint = _inventory(data, inventory)
        value = joint.acquire(request_hash)
        if linked._interpreter(data, index) != python:
            raise inventory.InventoryError('changed', 'changed')
        index.check()
    except inventory.InventoryError as error:
        value = _blank(request_hash, data, inventory, error.status, error.reason)
    except index.Refusal as error:
        status = error.status
        reason = ('stopped' if status == 'stopped' else 'changed' if status == 'changed'
                  else 'bounds' if error.reason == 'bounds' else 'unsupported_layout' if status == 'unsupported'
                  else 'invalid_index' if status == 'invalid' else 'unavailable')
        value = _blank(request_hash, data, inventory, status, reason)
    except index.metadata.Refusal as error:
        status = 'changed' if error.status == 'changed' else 'invalid' if error.reason == 'metadata_too_large' else 'unsupported'
        value = _blank(request_hash, data, inventory, status,
                       'changed' if status == 'changed' else 'bounds' if status == 'invalid' else 'unsupported_layout')
    except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt):
        value = _blank(request_hash, data, inventory, 'unavailable', 'unavailable')
    finally:
        if joint is not None and not _close_owned(joint.reader):
            value = _blank(request_hash, data, inventory, 'unavailable', 'unavailable')
        if index._stop_requested:
            value = _blank(request_hash, data, inventory, 'stopped', 'stopped')
        elif index._deadline is not None and time.monotonic() >= index._deadline:
            value = _blank(request_hash, data, inventory, 'unavailable', 'unavailable')
        index._deadline = None
    return value


def main(argv):
    """Trusted isolated five-asset entry for owned fixtures."""
    try:
        inventory = _load('asg_linked_inventory_entry', 'imported_workspace_inventory.py')
        index = inventory.index
        os.umask(0o077)
        if len(argv) != 1:
            raise ValueError()
        signal.signal(signal.SIGTERM, index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > inventory.REQUEST_LIMIT:
                raise ValueError()
            raw = os.read(fd, inventory.REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or index.metadata.signature(os.fstat(fd)) != index.metadata.signature(before):
                raise ValueError()
        finally:
            os.close(fd)
        value = observe(raw, inventory)
        payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        if len(payload.encode('utf-8')) > inventory.RESPONSE_LIMIT:
            raise ValueError()
        if index._stop_requested:
            value = _blank(hashlib.sha256(raw.encode('utf-8')).hexdigest(), request(raw, inventory), inventory, 'stopped', 'stopped')
            payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        print(payload)
        return 0 if value['status'] == 'observed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Workspace inventory unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
