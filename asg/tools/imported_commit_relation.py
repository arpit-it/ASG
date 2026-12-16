# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Separately consented bounded linear commit relationship. No Git or network."""
import hashlib
import json
import os
import signal
import stat
import sys
import time
from pathlib import Path
import importlib.util


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


head = load('asg_relation_head', 'imported_head_index.py')
linked_head = load('asg_relation_linked', 'imported_linked_head_index.py')
index = head.index
LIMIT = 32


def parent(oid, body):
    """Tree and content SHA remain the existing parser's responsibility."""
    head.parser.commit_tree(oid, body)
    headers = body.partition(b'\n\n')[0].split(b'\n')
    result = None
    previous = None
    for line in headers[1:]:
        index.check()
        if line.startswith(b' '):
            if previous not in (b'gpgsig', b'gpgsig-sha256'):
                raise head.Refusal('invalid_object')
            continue
        key, separator, value = line.partition(b' ')
        if not separator or not key or any(c < 33 or c > 126 for c in key):
            raise head.Refusal('invalid_object')
        if key == b'parent':
            try:
                candidate = value.decode('ascii')
            except UnicodeError:
                raise head.Refusal('invalid_object') from None
            if previous is not None or result is not None or not head.parser.valid_oid(candidate):
                raise head.Refusal('nonlinear_history')
            result = candidate
        elif key == b'tree':
            raise head.Refusal('invalid_object')
        previous = key
    return result


def relationship(objects, local, public):
    """Acquire each visited commit before treating an intersection as evidence."""
    paths = [[], []]
    maps = [{}, {}]
    nexts = [local, public]
    visited = set()
    for _ in range(LIMIT * 2 + 2):
        for side in (0, 1):
            oid = nexts[side]
            if oid is None:
                continue
            if oid in maps[side]:
                raise head.Refusal('invalid_object')
            if oid not in visited:
                if len(visited) >= LIMIT:
                    raise head.Refusal('bounds')
                body = objects.read('commit', oid)
                up = parent(oid, body)
                visited.add(oid)
            else:
                up = parent(oid, objects.read('commit', oid))
            maps[side][oid] = len(paths[side])
            paths[side].append(oid)
            if oid in maps[1 - side]:
                distances = [maps[0][oid], maps[1][oid]]
                kind = ('same_tip' if distances == [0, 0] else
                        'local_descendant' if distances[1] == 0 else
                        'historical_descendant' if distances[0] == 0 else 'linear_fork')
                return kind, oid, distances[0], distances[1], len(visited)
            nexts[side] = up
        if nexts == [None, None]:
            return 'separate_complete_chains', None, None, None, len(visited)
    raise head.Refusal('bounds')


def request(raw):
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > 32768:
        raise ValueError()
    d = json.loads(raw, object_pairs_hook=index.unique)
    keys = {'version', 'scope', 'head_request', 'head_observation_sha256',
            'public_selection_sha256', 'public_oid', 'head_oid', 'head_form', 'declared_ref',
            'commondir_sha256', 'commondir_byte_length'}
    if (not isinstance(d, dict) or set(d) != keys or type(d['version']) is not int
            or d['version'] != 1 or d['scope'] != 'imported-commit-relation-request'
            or not head.label(d['head_observation_sha256'], 64)
            or not head.label(d['public_selection_sha256'], 64)
            or not head.parser.valid_oid(d['public_oid']) or not head.parser.valid_oid(d['head_oid'])):
        raise ValueError()
    h = d['head_request']
    if not isinstance(h, str):
        raise ValueError()
    decoded = json.loads(h, object_pairs_hook=index.unique)
    if not isinstance(decoded, dict):
        raise ValueError()
    baseline = linked_head.request(h, head) if decoded.get('version') == 3 else head.request(h)
    size = d['commondir_byte_length']
    if baseline['version'] == 3:
        if type(size) is not int or size not in (5, 6) or d['commondir_sha256'] != hashlib.sha256(b'../..' + (b'\n' if size == 6 else b'')).hexdigest():
            raise ValueError()
    elif size is not None or d['commondir_sha256'] is not None:
        raise ValueError()
    if (d['head_form'] not in ('symbolic', 'direct_oid')
            or (d['head_form'] == 'symbolic' and (not isinstance(d['declared_ref'], str) or not head.metadata.reference(d['declared_ref'])))
            or (d['head_form'] == 'direct_oid' and d['declared_ref'] is not None)):
        raise ValueError()
    return d, baseline


def response(raw, status='unknown', reason='unavailable', result=None):
    kind, common, local, public, count = result or ('unknown', None, None, None, 0)
    return {'version': 1, 'scope': 'imported-commit-relation-observation',
            'request_sha256': hashlib.sha256(raw.encode('utf-8')).hexdigest(),
            'status': status, 'reason': reason, 'relationship': kind,
            'common_oid': common, 'local_distance': local, 'historical_distance': public,
            'commit_count': count, 'recorded_at': index.timestamp(),
            'repository_authenticated': False, 'mutation_authorized': False,
            'ahead_behind': 'unknown'}


def observe(raw):
    d, data = request(raw)
    reader = objects = facade = None
    value = response(raw)
    index._deadline = time.monotonic() + 5
    try:
        index.check()
        if not head.metadata.SUPPORTED_HOST:
            raise head.Refusal('unsupported_layout')
        runtime = index.python_identity(data)
        runtime_sig = head.metadata.signature(os.stat(runtime, follow_symlinks=False))
        if data['version'] == 3:
            roots = linked_head.linked
            if index.inside(data['common_root'], runtime) or index.inside(data['metadata_root'], runtime):
                raise head.Refusal('unavailable')
            reader = roots._reader(index)
            root = reader.root(data['root'])
            reader.remember(root, '.git')
            marker = reader.read(root, '.git', 4096)
            proof = data['layout_acquisition']
            if (linked_head._fingerprint(marker) != (proof['gitfile_byte_length'], proof['gitfile_sha256'])
                    or roots._literal(marker, 'gitdir: ', index) != data['metadata_root']):
                raise head.Refusal('changed')
            private = reader.root(data['metadata_root'])
            for name in ('gitdir', 'commondir', 'HEAD'):
                reader.remember(private, name)
            backlink = reader.read(private, 'gitdir', 4096)
            if (linked_head._fingerprint(backlink) != (proof['backlink_byte_length'], proof['backlink_sha256'])
                    or roots._literal(backlink, '', index) != data['root'] + '/.git'):
                raise head.Refusal('changed')
            common_line = reader.read(private, 'commondir', 4096)
            if linked_head._fingerprint(common_line) != (d['commondir_byte_length'], d['commondir_sha256']) or index.metadata.line(common_line, 'layout') != '../..':
                raise head.Refusal('unsupported_layout')
            common = reader.root(data['common_root'])
            reader.remember(common, 'worktrees')
            worktrees = reader.directory(common, 'worktrees')
            name = Path(data['metadata_root']).name
            reader.remember(worktrees, name)
            bound = reader.directory(worktrees, name)
            if (os.fstat(bound).st_dev, os.fstat(bound).st_ino) != (os.fstat(private).st_dev, os.fstat(private).st_ino):
                raise head.Refusal('changed')
            facade = linked_head.CommonFacade(reader, private, common, head)
            facade.layout()
            objects = linked_head._objects(facade, head)
        else:
            reader = head.Reader()
            root = reader.root(data['root'])
            reader.git = reader.directory(root, '.git')
            reader.layout()
            facade = reader
            objects = head.PackedObjects(reader)
        graft_parent = None
        try:
            graft_parent = facade.directory(facade.git, 'info')
        except FileNotFoundError:
            pass
        if graft_parent is not None:
            try:
                os.stat('grafts', dir_fd=graft_parent, follow_symlinks=False)
            except FileNotFoundError:
                reader.missing.append((graft_parent, 'grafts'))
            else:
                raise head.Refusal('unsupported_layout')
        actual = head.declared_head(facade)
        if actual != (d['head_form'], d['declared_ref'], d['head_oid']):
            raise head.Refusal('changed')
        result = relationship(objects, d['head_oid'], d['public_oid'])
        facade.layout(changed=True)
        if hasattr(reader, 'fence'):
            reader.fence()
        objects.store.validate()
        reader.validate()
        if head.declared_head(facade) != actual:
            raise head.Refusal('changed')
        reader.validate()
        if (index.python_identity(data) != runtime or
                head.metadata.signature(os.stat(runtime, follow_symlinks=False)) != runtime_sig):
            raise head.Refusal('changed')
        index.check()
        value = response(raw, 'observed', None, result)
    except head.Refusal as error:
        value = response(raw, reason=error.reason if error.reason in {'changed', 'bounds', 'nonlinear_history', 'invalid_object', 'missing_loose_object', 'unsupported_layout'} else 'unavailable')
    except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt,
            index.Refusal, index.metadata.Refusal, head.parser.InvalidCommitSource, head.zlib.error):
        value = response(raw)
    finally:
        if reader is not None and not linked_head._close_owned(reader):
            value = response(raw)
        if index._stop_requested:
            value = response(raw, reason='stopped')
        elif time.monotonic() >= index._deadline:
            value = response(raw, reason='bounds')
        index._deadline = None
    return value


def main(argv):
    try:
        os.umask(0o077)
        if len(argv) != 1:
            raise ValueError()
        signal.signal(signal.SIGTERM, index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > 32768:
                raise ValueError()
            raw = os.read(fd, 32769).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or head.metadata.signature(os.fstat(fd)) != head.metadata.signature(before):
                raise ValueError()
        finally:
            os.close(fd)
        value = observe(raw)
        if index._stop_requested:
            value = response(raw, reason='stopped')
        print(json.dumps(value, separators=(',', ':')))
        return 0 if value['status'] == 'observed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError, head.parser.InvalidCommitSource):
        print('Commit relationship unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
