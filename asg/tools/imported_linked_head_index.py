# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Explicit three-root selected working/index/HEAD read; no Git authority."""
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

PROFILE = 'explicit-linked-head-index-v1'
LEGACY_KEYS = {'version', 'scope', 'root', 'python', 'read_id', 'workfile_request_sha256',
               'workfile_observation_sha256', 'index_sha256', 'index_byte_length',
               'selected_files', 'object_profile'}


def _load(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


linked = _load('asg_linked_head_roots', 'imported_linked_index.py')


def request(raw, head):
    index = head.index
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > head.REQUEST_LIMIT:
        raise ValueError('Invalid request.')
    data = json.loads(raw, object_pairs_hook=index.unique)
    if (not isinstance(data, dict) or set(data) != LEGACY_KEYS | {
            'layout_profile', 'metadata_root', 'common_root', 'layout_acquisition'}
            or type(data['version']) is not int or data['version'] != 3
            or data['layout_profile'] != PROFILE):
        raise ValueError('Invalid request.')
    head.request(json.dumps({**{k: data[k] for k in LEGACY_KEYS}, 'version': 2}))
    for key in ('metadata_root', 'common_root'):
        linked.request(json.dumps({
            'version': 2, 'scope': 'imported-index-read-request', 'root': data['root'],
            'metadata_root': data[key], 'python': data['python'], 'read_id': data['read_id'],
            'layout_profile': linked.PROFILE}), index)
    private = Path(data['metadata_root'])
    if private.parent.name != 'worktrees' or str(private.parent.parent) != data['common_root']:
        raise ValueError('Invalid request.')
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
    return data


def _fingerprint(raw):
    return len(raw), hashlib.sha256(raw).hexdigest()


def _runtime(data, head):
    value = linked._interpreter(data, head.index)
    if head.index.inside(data['common_root'], value):
        raise head.Refusal('unavailable')
    return value, head.index.metadata.signature(os.stat(value, follow_symlinks=False))


class CommonFacade:
    """Explicit common-object/ref parent; only HEAD is routed to private metadata."""
    def __init__(self, reader, private, common, head):
        self.reader, self.private, self.git, self.head = reader, private, common, head
        self.objects = self.ref_parent = self.ref_name = None
        self.reference_acquisition = self.pack_store = None

    def __getattr__(self, key):
        return getattr(self.reader, key)

    def directory(self, parent, name):
        try:
            os.stat(name, dir_fd=parent, follow_symlinks=False)
        except FileNotFoundError:
            self.reader.missing.append((parent, name))
            raise
        self.reader.remember(parent, name)
        return self.reader.directory(parent, name)

    def read(self, parent, name, limit):
        if parent == self.git and name == 'HEAD':
            parent = self.private
        try:
            os.stat(name, dir_fd=parent, follow_symlinks=False)
        except FileNotFoundError:
            self.reader.missing.append((parent, name))
            raise
        self.reader.remember(parent, name)
        return self.reader.read(parent, name, limit)

    def absent(self, parent, name, changed=False):
        self.head.index.check()
        try:
            os.stat(name, dir_fd=parent, follow_symlinks=False)
        except FileNotFoundError:
            self.reader.missing.append((parent, name))
        else:
            raise self.head.Refusal('changed' if changed else 'unsupported_layout')

    def layout(self, changed=False):
        for name in ('shallow', 'reftable', 'commondir', 'gitdir'):
            self.absent(self.git, name, changed)
        self.absent(self.git, 'packed-refs.lock', True)
        for name in ('config.worktree', 'reftable', 'shallow'):
            self.absent(self.private, name, changed)
        for name in ('HEAD.lock', 'index.lock'):
            self.absent(self.private, name, True)
        try:
            refs = self.directory(self.git, 'refs')
        except FileNotFoundError:
            pass
        else:
            self.absent(refs, 'replace', changed)
        if self.objects is not None:
            try:
                info = self.directory(self.objects, 'info')
            except FileNotFoundError:
                pass
            else:
                for name in ('alternates', 'http-alternates'):
                    self.absent(info, name, changed)
        if self.ref_parent is not None:
            self.absent(self.ref_parent, self.ref_name + '.lock', True)
        if self.pack_store is not None:
            self.pack_store.validate()


def _objects(facade, head):
    pack = head.load('asg_linked_head_pack', 'imported_pack_objects.py')

    class BoundedStore(pack.PackStore):
        def _catalog(self):
            facade.reader.bound()  # scandir's extra descriptor counts too.
            return super()._catalog()

        def _hold(self, name, limit):
            facade.reader.bound()
            facade.reader.remember(self.pack_fd, name)
            return super()._hold(name, limit)

    class LinkedObjects(head.PackedObjects):
        def __init__(self):
            head.Objects.__init__(self, facade)
            self.pack = pack
            self.store = BoundedStore(facade, head.index.check, head.parser.verified_object,
                                      head.index.metadata.signature)
            facade.pack_store = self.store
    return LinkedObjects()


def _response(raw, data, head, status, reason):
    return {'version': 4, 'scope': 'imported-head-index-observation',
            'request_sha256': hashlib.sha256(raw.encode('utf-8')).hexdigest(),
            'read_id': data['read_id'], 'root': data['root'], 'status': status, 'reason': reason,
            'acquisition': None, 'reference_acquisition': None, 'head_form': None,
            'declared_ref': None, 'head_oid': None, 'tree_oid': None, 'index_sha256': None,
            'object_count': 0, 'object_bytes': 0, 'files': [], 'git_state_verified': False,
            'repository_authenticated': False, 'working_tree': 'unknown', 'head_membership': 'unknown',
            'filters': 'unknown', 'untracked': 'unknown', 'commit_authorized': False,
            'mutation_authorized': False, 'recorded_at': head.index.timestamp(),
            'object_acquisition': None, 'layout_profile': PROFILE,
            'metadata_root': data['metadata_root'], 'common_root': data['common_root'],
            'layout_acquisition': None, 'index_byte_length': None}


def _close_owned(reader):
    certain = True
    held = tuple(reader.fds)
    for fd in reversed(held):
        try:
            info = os.fstat(fd)
        except OSError:
            certain = False
            continue
        identity = info.st_dev, info.st_ino
        for _ in range(3):
            try:
                os.close(fd)
            except OSError:
                certain = False
            try:
                current = os.fstat(fd)
            except OSError as error:
                if error.errno != errno.EBADF:
                    certain = False
                break
            certain = False
            if (current.st_dev, current.st_ino) != identity:
                break  # Never close a reused foreign descriptor.
    for fd in held:
        try:
            os.fstat(fd)
        except OSError as error:
            if error.errno != errno.EBADF:
                certain = False
        else:
            certain = False
    return certain


def observe(raw, head):
    data = request(raw, head)
    index, reader, objects = head.index, None, None
    value = None
    index._deadline = time.monotonic() + 5
    try:
        index.check()
        if (sys.platform != 'darwin' or not hasattr(linked.fcntl, 'F_GETPATH')
                or not index.metadata.SUPPORTED_HOST):
            raise head.Refusal('unsupported_layout')
        runtime = _runtime(data, head)
        reader = linked._reader(index)
        root = reader.root(data['root'])
        reader.remember(root, '.git')
        marker = reader.read(root, '.git', linked.MARKER_LIMIT)
        proof = data['layout_acquisition']
        if (_fingerprint(marker) != (proof['gitfile_byte_length'], proof['gitfile_sha256'])
                or linked._literal(marker, 'gitdir: ', index) != data['metadata_root']):
            raise head.Refusal('changed')
        private = reader.root(data['metadata_root'])
        for name in ('gitdir', 'commondir', 'index', 'HEAD'):
            reader.remember(private, name)
        backlink = reader.read(private, 'gitdir', linked.MARKER_LIMIT)
        if (_fingerprint(backlink) != (proof['backlink_byte_length'], proof['backlink_sha256'])
                or linked._literal(backlink, '', index) != data['root'] + '/.git'):
            raise head.Refusal('changed')
        common_line = reader.read(private, 'commondir', linked.MARKER_LIMIT)
        if index.metadata.line(common_line, 'layout') != '../..':
            raise head.Refusal('unsupported_layout')
        common = reader.root(data['common_root'])
        reader.remember(common, 'worktrees')
        facade = CommonFacade(reader, private, common, head)
        facade.layout()
        content = reader.read(private, 'index', index.INDEX_LIMIT)
        if _fingerprint(content) != (data['index_byte_length'], data['index_sha256']):
            raise head.Refusal('index_changed')
        entries, _ = index.decode(content)
        declared = {entry['path']: entry for entry in entries}
        working = []
        total = 0
        for expected in data['selected_files']:
            index.check()
            name = expected['path']
            if declared.get(name) != {'path': name, 'mode': expected['index_mode'], 'oid': expected['index_oid']}:
                raise head.Refusal('index_changed')
            parent, parts = root, name.split('/')
            try:
                for part in parts[:-1]:
                    reader.remember(parent, part)
                    parent = reader.directory(parent, part)
                reader.remember(parent, parts[-1])
                source = reader.read(parent, parts[-1], min(32768, 65536 - total))
            except FileNotFoundError:
                raise head.Refusal('working_file_changed') from None
            total += len(source)
            if total > 65536:
                raise head.Refusal('bounds')
            executable = bool(os.fstat(reader.files[-1][2]).st_mode & 0o111)
            blob = hashlib.sha1(b'blob ' + str(len(source)).encode('ascii') + b'\0' + source).hexdigest()
            if (len(source) != expected['working_byte_length']
                    or hashlib.sha256(source).hexdigest() != expected['working_sha256']
                    or blob != expected['working_raw_blob'] or executable != expected['working_executable']):
                raise head.Refusal('working_file_changed')
            working.append((expected, blob, executable))
        form, ref, oid = head.declared_head(facade)
        objects = _objects(facade, head)
        tree = head.parser.commit_tree(oid, objects.read('commit', oid))
        files = []
        for expected, blob, executable in working:
            leaf = objects.selected(tree, expected['path'])
            files.append({'path': expected['path'], 'tree_oid': leaf.oid if leaf else None,
                          'tree_mode': leaf.mode if leaf else None,
                          'index_matches_tree': leaf is not None and (leaf.oid, leaf.mode) == (expected['index_oid'], expected['index_mode']),
                          'working_bytes_match_tree': leaf is not None and leaf.oid == blob,
                          'working_executable_matches_tree': leaf is not None and executable == (leaf.mode == '100755')})
        value = _response(raw, data, head, 'observed', None)
        actual_proof = {
            'gitfile_sha256': hashlib.sha256(marker).hexdigest(), 'gitfile_byte_length': len(marker),
            'backlink_sha256': hashlib.sha256(backlink).hexdigest(), 'backlink_byte_length': len(backlink),
            'commondir_sha256': hashlib.sha256(common_line).hexdigest(), 'commondir_byte_length': len(common_line)}
        value.update(acquisition=head.OBJECT_PROFILE, reference_acquisition=facade.reference_acquisition,
                     head_form=form, declared_ref=ref, head_oid=oid, tree_oid=tree,
                     index_sha256=hashlib.sha256(content).hexdigest(), index_byte_length=len(content),
                     object_count=objects.store.object_count, object_bytes=objects.store.expanded_bytes,
                     object_acquisition=objects.store.provenance(), files=files, layout_acquisition=actual_proof)
        if len(json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf-8')) > head.RESPONSE_LIMIT:
            raise head.Refusal('bounds')
        facade.layout(changed=True)
        reader.fence()
        objects.store.validate()
        reader.validate()
        reader.fence()
        objects.store.validate()
        reader.validate()
        if _runtime(data, head) != runtime:
            raise head.Refusal('changed')
        index.check()
    except head.Refusal as error:
        value = _response(raw, data, head, 'refused', error.reason)
    except index.Refusal as error:
        status = 'stopped' if error.status == 'stopped' else 'refused'
        reason = ('stopped' if status == 'stopped' else 'changed' if error.status == 'changed'
                  else 'bounds' if error.reason == 'bounds' else 'unsupported_layout')
        value = _response(raw, data, head, status, reason)
    except index.metadata.Refusal as error:
        reason = 'changed' if error.status == 'changed' else 'bounds' if error.reason == 'metadata_too_large' else 'unsupported_layout'
        value = _response(raw, data, head, 'refused', reason)
    except (head.parser.InvalidCommitSource, head.zlib.error):
        value = _response(raw, data, head, 'refused', 'invalid_object')
    except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt) as error:
        if objects is not None and isinstance(error, objects.pack.PackReadError):
            reason = error.reason
        elif objects is not None and isinstance(error, objects.pack.PackFormatError):
            reason = 'invalid_object'
        else:
            reason = 'unavailable'
        value = _response(raw, data, head, 'refused', reason)
    finally:
        if reader is not None and not _close_owned(reader):
            value = _response(raw, data, head, 'refused', 'unavailable')
        if index._stop_requested:
            value = _response(raw, data, head, 'stopped', 'stopped')
        elif index._deadline is not None and time.monotonic() >= index._deadline:
            value = _response(raw, data, head, 'refused', 'unavailable')
        index._deadline = None
    return value


def main(argv):
    try:
        head = _load('asg_linked_head_entry', 'imported_head_index.py')
        index = head.index
        os.umask(0o077)
        if len(argv) != 1:
            raise ValueError()
        signal.signal(signal.SIGTERM, index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > head.REQUEST_LIMIT:
                raise ValueError()
            raw = os.read(fd, head.REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or index.metadata.signature(os.fstat(fd)) != index.metadata.signature(before):
                raise ValueError()
        finally:
            os.close(fd)
        value = observe(raw, head)
        payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        if len(payload.encode('utf-8')) > head.RESPONSE_LIMIT:
            raise ValueError()
        if index._stop_requested:
            value = _response(raw, request(raw, head), head, 'stopped', 'stopped')
            payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        print(payload)
        return 0 if value['status'] == 'observed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Declared-object read unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
