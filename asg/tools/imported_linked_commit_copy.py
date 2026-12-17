# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded original-only linked baseline. No Git discovery, replacement or tools."""
import errno
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import secrets
import signal
import stat
import sys
import time

PROFILE = 'explicit-linked-original-baseline-v1'
REQUEST_LIMIT = 65536
RESPONSE_LIMIT = 32768
PENDING = '.asg-linked-copy-pending'
KEYS = ('version', 'scope', 'copy_profile', 'source_request', 'source_request_sha256',
        'root', 'metadata_root', 'common_root', 'python', 'destination', 'attempt_id',
        'commit', 'tree', 'manifest_sha256', 'manifest_files', 'manifest_directories',
        'source_record_sha256', 'context_sha256', 'plan_sha256', 'proposal_sha256',
        'history_sha256', 'selected_files', 'source_verified', 'applies_replacement')
FACTS = ('copy_path', 'fingerprint', 'files', 'directories', 'bytes', 'index_sha256',
         'index_byte_length', 'layout_acquisition', 'object_acquisition', 'object_count',
         'object_bytes', 'descriptor_peak')


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


source = load('asg_linked_copy_source', 'imported_linked_commit_source.py')


class Refusal(Exception):
    def __init__(self, reason):
        self.reason = reason


def canonical(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':'))


def overlaps(a, b):
    a, b = a.casefold(), b.casefold()
    return a == b or a.startswith(b + '/') or b.startswith(a + '/')


def destination_path(value, index):
    return (index.valid_path(value) and not value.startswith('//')
            and not any(127 <= ord(c) <= 159 for c in value)
            and not any(part.casefold().endswith(suffix) for part in value.split('/')
                        for suffix in ('.app', '.framework', '.bundle', '.xctest', '.plugin', '.appex')))


def request(raw, head):
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid copy request.')
    data = json.loads(raw, object_pairs_hook=head.index.unique)
    if (not isinstance(data, dict) or set(data) != set(KEYS)
            or type(data['version']) is not int or data['version'] != 1
            or data['scope'] != 'imported-linked-commit-copy-request'
            or data['copy_profile'] != PROFILE or data['source_verified'] is not False
            or data['applies_replacement'] is not False
            or not isinstance(data['source_request'], str)
            or not destination_path(data['destination'], head.index)
            or not head.label(data['attempt_id'], 32) or data['attempt_id'] == '0' * 32
            or not all(head.label(data[k], 64) for k in (
                'source_request_sha256', 'manifest_sha256', 'source_record_sha256',
                'context_sha256', 'plan_sha256', 'proposal_sha256', 'history_sha256'))
            or not all(head.parser.valid_oid(data[k]) for k in ('commit', 'tree'))
            or type(data['manifest_files']) is not int or not 1 <= data['manifest_files'] <= 2048
            or type(data['manifest_directories']) is not int or not 1 <= data['manifest_directories'] <= 128):
        raise ValueError('Invalid copy request.')
    parent = source.request(data['source_request'], head)
    if (source.canonical(parent) != data['source_request']
            or hashlib.sha256(data['source_request'].encode('utf-8')).hexdigest() != data['source_request_sha256']
            or any(data[k] != parent[k] for k in ('root', 'metadata_root', 'common_root', 'python', 'commit'))
            or any(overlaps(data['destination'], p) for p in (
                data['root'], data['metadata_root'], data['common_root'], data['python'], str(Path(data['python']).parent)))):
        raise ValueError('Invalid copy request.')
    selected = data['selected_files']
    if not isinstance(selected, list) or len(selected) != len(parent['selected_paths']):
        raise ValueError('Invalid copy request.')
    checked, total = [], 0
    for item, path in zip(selected, parent['selected_paths']):
        if (not isinstance(item, dict) or set(item) != {'path', 'mode', 'git_blob', 'sha256', 'byte_length'}
                or item['path'] != path or item['mode'] not in ('100644', '100755')
                or not head.parser.valid_oid(item['git_blob']) or not head.label(item['sha256'], 64)
                or type(item['byte_length']) is not int or not 0 <= item['byte_length'] <= 32768):
            raise ValueError('Invalid copy request.')
        total += item['byte_length']
        checked.append({k: item[k] for k in ('path', 'mode', 'git_blob', 'sha256', 'byte_length')})
    if total > 65536:
        raise ValueError('Invalid copy request.')
    data['selected_files'] = checked
    result = {key: data[key] for key in KEYS}
    if canonical(result) != raw:
        raise ValueError('Noncanonical copy request.')
    return result


def response(data, digest, head, reason, run=None):
    value = {'version': 1, 'scope': 'imported-linked-commit-copy', 'copy_profile': PROFILE,
             'request_sha256': digest, 'attempt_id': data['attempt_id'], 'root': data['root'],
             'metadata_root': data['metadata_root'], 'common_root': data['common_root'],
             'destination': data['destination'], 'commit': data['commit'], 'tree': data['tree'],
             'source_request_sha256': data['source_request_sha256'], 'source_record_sha256': data['source_record_sha256'],
             'context_sha256': data['context_sha256'], 'plan_sha256': data['plan_sha256'],
             'proposal_sha256': data['proposal_sha256'], 'history_sha256': data['history_sha256'],
             'manifest_sha256': data['manifest_sha256'], 'manifest_files': data['manifest_files'],
             'manifest_directories': data['manifest_directories'], 'status': 'refused' if reason else 'prepared',
             'reason': reason, 'run_name': run}
    value.update({key: None for key in FACTS})
    value.update(source_verified=False, applies_replacement=False, working_tree='unknown',
                 conflict='unknown', recorded_at=head.index.timestamp())
    return value


class Budget:
    """Private generic-module OS proxy; linked-reader descriptors remain shared."""
    def __init__(self, reader, index):
        self.reader, self.index = reader, index
        self.fds, self.scans, self.peak = {}, 0, len(reader.fds)
        self.reader_active, self.uncertain, self.ignore_cancel = True, False, False
        def bound():
            self.reserve()
        reader.bound = bound

    def count(self):
        return (len(self.reader.fds) if self.reader_active else 0) + len(self.fds) + self.scans

    def reserve(self):
        if not self.ignore_cancel: self.index.check()
        if self.count() >= 128:
            raise Refusal('descriptor_limit')
        self.peak = max(self.peak, self.count() + 1)

    def __getattr__(self, key):
        return getattr(os, key)

    def _acquired(self, fd):
        # Ownership starts at acquisition, before any fallible identity operation.
        self.fds[fd] = None
        try:
            info = os.fstat(fd)
        except BaseException:
            self.uncertain = True
            try:
                self.close(fd)
            except BaseException:
                pass
            raise Refusal('cleanup_uncertain') from None
        self.fds[fd] = (info.st_dev, info.st_ino)
        return fd

    def open(self, *args, **kwargs):
        self.reserve()
        return self._acquired(os.open(*args, **kwargs))

    def dup(self, fd):
        self.reserve()
        return self._acquired(os.dup(fd))

    def close(self, fd):
        identity = self.fds.get(fd)
        failed = False
        for _ in range(3):
            try:
                os.close(fd)
            except OSError:
                self.uncertain = failed = True
            try:
                current = os.fstat(fd)
            except OSError as error:
                if error.errno == errno.EBADF:
                    self.fds.pop(fd, None)
                    if failed: raise Refusal('cleanup_uncertain')
                    return
                self.uncertain = True
                break
            self.uncertain = True
            if identity != (current.st_dev, current.st_ino):
                break
        raise Refusal('cleanup_uncertain')

    def fdopen(self, fd, *args, **kwargs):
        budget, stream = self, os.fdopen(fd, *args, **kwargs)
        class Stream:
            def __enter__(self):
                return stream.__enter__()
            def __exit__(self, *exc):
                try:
                    return stream.__exit__(*exc)
                except OSError:
                    budget.uncertain = True
                    raise Refusal('cleanup_uncertain') from None
                finally:
                    try:
                        os.fstat(fd)
                    except OSError as error:
                        if error.errno == errno.EBADF:
                            budget.fds.pop(fd, None)
                        else:
                            budget.uncertain = True
                    else:
                        budget.uncertain = True
                        budget.close(fd)
        return Stream()

    def scandir(self, *args, **kwargs):
        self.reserve()
        budget = self
        iterator = os.scandir(*args, **kwargs)
        budget.scans += 1
        class Scan:
            def __enter__(self):
                return iterator.__enter__()
            def __exit__(self, *exc):
                for _ in range(3):
                    try:
                        iterator.close()
                    except OSError:
                        budget.uncertain = True
                    else:
                        budget.scans -= 1
                        return False
                raise Refusal('cleanup_uncertain')
        return Scan()


class Attempt:
    def __init__(self, data, head, candidate):
        self.data, self.head, self.candidate = data, head, candidate
        self.index = head.index
        self.digest = hashlib.sha256(canonical(data).encode('utf-8')).hexdigest()
        self.reader = self.budget = self.objects = None
        self.run = self.run_fd = self.stage_fd = None
        self.run_identity = self.destination_identity = None
        self.marker_removed = False
        self._old = candidate.os, candidate.check_stop, candidate.MAX_FILE_BYTES, candidate.MAX_TOTAL_BYTES, candidate.MAX_FILES

    def restore_module(self):
        (self.candidate.os, self.candidate.check_stop, self.candidate.MAX_FILE_BYTES,
         self.candidate.MAX_TOTAL_BYTES, self.candidate.MAX_FILES) = self._old

    def fences(self):
        self.index.check()
        self.reader.fence()
        self.facade.layout(changed=True)
        self.reader.validate()
        if source.linked_head._runtime(self.parent, self.head) != self.runtime:
            raise Refusal('input_changed')
        self.index.check()

    def acquire(self):
        d, head, index = self.data, self.head, self.index
        self.parent = source.request(d['source_request'], head)
        self.runtime = source.linked_head._runtime(self.parent, head)
        actual_python = self.runtime[0]
        if any(overlaps(d['destination'], p) for p in (actual_python, str(Path(actual_python).parent))):
            raise Refusal('destination_unavailable')
        self.reader = source.linked_head.linked._reader(index)
        self.budget = Budget(self.reader, index)
        self.candidate.os = self.budget
        self.candidate.check_stop = index.check
        self.candidate.MAX_FILE_BYTES = 32768
        self.candidate.MAX_TOTAL_BYTES = 262144
        self.candidate.MAX_FILES = 2048
        root = self.reader.root(d['root'])
        self.reader.remember(root, '.git')
        marker = self.reader.read(root, '.git', 4096)
        proof = self.parent['layout_acquisition']
        if (source._fingerprint(marker) != (proof['gitfile_byte_length'], proof['gitfile_sha256'])
                or source.linked_head.linked._literal(marker, 'gitdir: ', index) != d['metadata_root']):
            raise Refusal('input_changed')
        private = self.reader.root(d['metadata_root'])
        for name in ('gitdir', 'commondir', 'index'):
            self.reader.remember(private, name)
        backlink = self.reader.read(private, 'gitdir', 4096)
        common_line = self.reader.read(private, 'commondir', 4096)
        for key, raw in [('backlink', backlink), ('commondir', common_line)]:
            if source._fingerprint(raw) != (proof[key + '_byte_length'], proof[key + '_sha256']):
                raise Refusal('input_changed')
        if (source.linked_head.linked._literal(backlink, '', index) != d['root'] + '/.git'
                or index.metadata.line(common_line, 'layout') != '../..'):
            raise Refusal('input_changed')
        common = self.reader.root(d['common_root'])
        self.reader.remember(common, 'worktrees')
        storage = self.reader.root(str(Path(actual_python).parent))
        protected_ids = {(os.fstat(fd).st_dev, os.fstat(fd).st_ino) for fd in (root, private, common, storage)}
        ancestor_ids = {(os.fstat(fd).st_dev, os.fstat(fd).st_ino) for fd in self.reader.fds}
        before = len(self.reader.fds)
        try:
            self.destination_fd = self.reader.root(d['destination'])
        except (OSError, ValueError, UnicodeError):
            raise Refusal('destination_unavailable') from None
        self.destination_identity = (os.fstat(self.destination_fd).st_dev, os.fstat(self.destination_fd).st_ino)
        destination_ancestors = {(os.fstat(fd).st_dev, os.fstat(fd).st_ino) for fd in self.reader.fds[before:]}
        if self.destination_identity in ancestor_ids or protected_ids & destination_ancestors:
            raise Refusal('destination_unavailable')
        raw_index = self.reader.read(private, 'index', index.INDEX_LIMIT)
        if source._fingerprint(raw_index) != (self.parent['index_byte_length'], self.parent['index_sha256']):
            raise Refusal('input_changed')
        index.decode(raw_index)
        self.facade = source.linked_head.CommonFacade(self.reader, private, common, head)
        self.facade.layout()
        self.objects = source.linked_head._objects(self.facade, head)
        tree = head.parser.commit_tree(d['commit'], self.objects.read('commit', d['commit']))
        if tree != d['tree']:
            raise Refusal('input_changed')
        self.directories, self.files = [], []
        manifest, metadata_bytes = [], 0
        def visit(oid, prefix, depth):
            nonlocal metadata_bytes
            index.check()
            if depth > 16 or len(self.directories) >= 128:
                raise Refusal('tree_limit')
            self.directories.append(prefix.rstrip('/'))
            body = self.objects.read('tree', oid)
            metadata_bytes += len(body)
            if metadata_bytes > head.parser.TREE_LIMIT:
                raise Refusal('tree_limit')
            for entry in head.parser.tree_entries(oid, body):
                index.check()
                path = prefix + entry.name
                if len(path.encode('ascii')) > 512:
                    raise Refusal('tree_limit')
                if entry.mode == '40000':
                    visit(entry.oid, path + '/', depth + 1)
                else:
                    manifest.append({'path': path, 'mode': entry.mode, 'git_blob': entry.oid})
                    if len(manifest) > 2048:
                        raise Refusal('tree_limit')
        visit(tree, '', 1)
        manifest.sort(key=lambda item: item['path'])
        manifest_hash = hashlib.sha256(json.dumps(manifest, sort_keys=True, separators=(',', ':')).encode('ascii')).hexdigest()
        if (manifest_hash != d['manifest_sha256'] or len(manifest) != d['manifest_files']
                or len(self.directories) != d['manifest_directories']):
            raise Refusal('input_changed')
        total, selected = 0, {f['path']: f for f in d['selected_files']}
        for entry in manifest:
            index.check()
            body = self.objects.read('blob', entry['git_blob'])
            total += len(body)  # Count every path, including reused objects.
            if len(body) > 32768 or total > 262144:
                raise Refusal('output_limit')
            expected = selected.pop(entry['path'], None)
            if expected is not None and expected != {
                    **entry, 'sha256': hashlib.sha256(body).hexdigest(), 'byte_length': len(body)}:
                raise Refusal('input_changed')
            self.files.append((entry, body))
        if selected:
            raise Refusal('input_changed')
        self.total = total
        self.manifest = manifest
        self.proof = {}
        for key, raw in [('gitfile', marker), ('backlink', backlink), ('commondir', common_line)]:
            self.proof[key + '_sha256'] = hashlib.sha256(raw).hexdigest()
            self.proof[key + '_byte_length'] = len(raw)
        self.fences()

    def identity(self, path, fd):
        self.candidate.require_directory_identity(path, fd)
        if self.reader.held_path(fd) != str(path):
            raise Refusal('output_changed')

    def marker(self):
        fd = self.budget.open(PENDING, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=self.run_fd)
        try:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                    or os.read(fd, 65) != self.digest.encode('ascii') or info.st_size != 64):
                raise Refusal('output_changed')
        finally:
            self.budget.close(fd)

    def scan(self, path, allow_pending=False):
        if not allow_pending:
            try:
                os.stat(PENDING, dir_fd=self.run_fd, follow_symlinks=False)
            except FileNotFoundError:
                pass
            else:
                raise Refusal('output_changed')
        found_dirs, total = {''}, 0
        def sink(name, body, mode):
            nonlocal total
            if body is None:
                found_dirs.add(name)
            else:
                total += len(body)
        fingerprint, entries = self.candidate.scan_candidate(
            path, sink=sink, allow_incomplete=path.name == 'incomplete',
            allow_pending_publication=allow_pending, deadline=self.index._deadline,
            entry_limit=2048 + 128)
        if (found_dirs != set(self.directories) or total != self.total
                or {e['path']: (e['mode'], e['git_blob']) for e in self.manifest} != entries):
            raise Refusal('output_changed')
        # Rebuild tree identity, including literal empty/reused directory paths.
        nodes = {name: [] for name in found_dirs}
        for name, (mode, oid) in entries.items():
            parent, _, leaf = name.rpartition('/')
            nodes[parent].append((leaf, mode, oid))
        tree_ids = {}
        for directory in sorted(found_dirs, key=lambda s: (s.count('/'), len(s)), reverse=True):
            rows = list(nodes[directory])
            for child in found_dirs - {''}:
                parent, _, leaf = child.rpartition('/')
                if parent == directory:
                    rows.append((leaf, '40000', tree_ids[child]))
            rows.sort(key=lambda row: row[0] + ('/' if row[1] == '40000' else ''))
            body = b''.join(mode.encode('ascii') + b' ' + name.encode('ascii') + b'\0' + bytes.fromhex(oid)
                            for name, mode, oid in rows)
            tree_ids[directory] = hashlib.sha1(b'tree ' + str(len(body)).encode('ascii') + b'\0' + body).hexdigest()
        if tree_ids[''] != self.data['tree']:
            raise Refusal('output_changed')
        return fingerprint

    def write(self):
        d, budget, candidate = self.data, self.budget, self.candidate
        self.index.check()
        self.identity(Path(d['destination']), self.destination_fd)
        name = 'asg-self-candidate-' + secrets.token_hex(4)
        os.mkdir(name, 0o700, dir_fd=self.destination_fd)
        self.run = Path(d['destination']) / name
        self.run_fd = budget.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=self.destination_fd)
        info = os.fstat(self.run_fd)
        self.run_identity = info.st_dev, info.st_ino
        marker = budget.open(PENDING, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=self.run_fd)
        with budget.fdopen(marker, 'wb') as stream:
            stream.write(self.digest.encode('ascii')); stream.flush(); os.fsync(stream.fileno())
        os.mkdir('incomplete', 0o700, dir_fd=self.run_fd)
        self.stage_fd = budget.open('incomplete', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=self.run_fd)
        for directory in sorted(set(self.directories) - {''}, key=lambda s: (s.count('/'), s)):
            self.index.check()
            parent = budget.dup(self.stage_fd)
            try:
                parts = directory.split('/')
                for part in parts[:-1]:
                    child = budget.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
                    budget.close(parent); parent = child
                os.mkdir(parts[-1], 0o700, dir_fd=parent)
            finally:
                budget.close(parent)
        for entry, body in self.files:
            self.index.check()
            candidate.write_blob(self.stage_fd, entry['path'].split('/'), 0o700 if entry['mode'] == '100755' else 0o600, body)
        staging = self.run / 'incomplete'
        self.ready = self.run / ('source-' + d['commit'])
        first = self.scan(staging, allow_pending=True)
        self.fences(); self.identity(self.run, self.run_fd); self.identity(staging, self.stage_fd)
        candidate.exclusive_rename(self.run_fd, 'incomplete', self.ready.name)
        self.identity(self.ready, self.stage_fd)
        if self.scan(self.ready, allow_pending=True) != first:
            raise Refusal('output_changed')
        self.fences()
        if self.scan(self.ready, allow_pending=True) != first:
            raise Refusal('output_changed')
        self.fences(); self.identity(self.run, self.run_fd); self.identity(self.ready, self.stage_fd); self.marker()
        self.fingerprint = first

    def restore_pending(self):
        if self.run is None or self.run_identity is None or self.budget is None:
            return
        budget = self.budget
        budget.ignore_cancel = True
        fd = None
        try:
            fd = self.candidate.open_directory_no_links(self.run)
            info = os.fstat(fd)
            if ((info.st_dev, info.st_ino) != self.run_identity
                    or self.reader.held_path(fd) != str(self.run)):
                raise Refusal('cleanup_uncertain')
            try:
                marker = budget.open(PENDING, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=fd)
            except FileExistsError:
                return
            with budget.fdopen(marker, 'wb') as stream:
                stream.write(self.digest.encode('ascii')); stream.flush(); os.fsync(stream.fileno())
            self.marker_removed = False
        except (OSError, ValueError, Refusal, self.index.Refusal):
            budget.uncertain = True
        finally:
            if fd is not None:
                try: budget.close(fd)
                except Refusal: budget.uncertain = True
            budget.ignore_cancel = False

    def emit_response(self, reason, run=None):
        return response(self.data, self.digest, self.head, reason, run)

    def refuse(self, reason):
        if self.marker_removed:
            self.restore_pending()
        if self.budget is not None and self.budget.uncertain:
            reason = 'cleanup_uncertain'
        return self.emit_response(reason, self.run.name if self.run else None)

    def prepare(self):
        value, reason = None, None
        self.deadline = time.monotonic() + 30
        self.index._deadline = self.deadline
        try:
            self.index.check()
            if sys.platform != 'darwin':
                raise Refusal('unsupported_host')
            self.acquire()
            self.write()
            value = self.emit_response(None, self.run.name)
            value.update(copy_path=str(self.ready), fingerprint=self.fingerprint, files=len(self.files),
                         directories=len(self.directories), bytes=self.total,
                         index_sha256=self.parent['index_sha256'], index_byte_length=self.parent['index_byte_length'],
                         layout_acquisition=self.proof, object_acquisition=self.objects.store.provenance(),
                         object_count=self.objects.store.object_count, object_bytes=self.objects.store.expanded_bytes,
                         descriptor_peak=self.budget.peak)
            if len(canonical(value).encode('utf-8')) > RESPONSE_LIMIT:
                raise Refusal('response_limit')
        except Refusal as error:
            reason = error.reason
        except self.head.Refusal as error:
            reason = {'bounds': 'object_limit', 'missing_loose_object': 'object_unavailable', 'changed': 'input_changed',
                      'invalid_object': 'invalid_object', 'unsupported_layout': 'unsupported_layout'}.get(error.reason, 'unavailable')
        except self.index.Refusal as error:
            reason = 'stopped' if error.status == 'stopped' else 'input_changed' if error.status == 'changed' else 'descriptor_limit' if error.reason == 'bounds' else 'unavailable'
        except self.index.metadata.Refusal as error:
            reason = 'input_changed' if error.status == 'changed' else 'object_limit' if error.reason == 'metadata_too_large' else 'unsupported_layout'
        except (self.head.parser.InvalidCommitSource, self.head.zlib.error):
            reason = 'invalid_object'
        except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt) as error:
            if self.objects is not None and isinstance(error, self.objects.pack.PackReadError):
                reason = {'bounds': 'object_limit', 'missing_loose_object': 'object_unavailable', 'changed': 'input_changed',
                          'invalid_object': 'invalid_object', 'unsupported_layout': 'unsupported_layout'}.get(error.reason, 'unavailable')
            elif self.objects is not None and isinstance(error, self.objects.pack.PackFormatError):
                reason = 'invalid_object'
            else:
                reason = 'copy_unavailable' if self.run else 'unavailable'
        finally:
            budget = self.budget
            if budget is not None:
                # Keep only the run descriptor until every other owned close is checked.
                for fd in tuple(budget.fds):
                    if fd == self.run_fd: continue
                    try: budget.close(fd)
                    except Refusal: budget.uncertain = True
                source_closed = source.linked_head._close_owned(self.reader)
                if not source_closed: budget.uncertain = True
                # Unknown closes still own budget. Count the entire retained set
                # conservatively until process exit, including recovery opens.
                budget.reader_active = not source_closed
                if budget.uncertain: reason = 'cleanup_uncertain'
                elif self.index._stop_requested: reason = 'stopped'
                elif self.index._deadline is not None and time.monotonic() >= self.index._deadline: reason = 'deadline'
                if reason is None:
                    try:
                        self.marker()
                        os.unlink(PENDING, dir_fd=self.run_fd)
                        self.marker_removed = True
                    except (OSError, Refusal, self.index.Refusal):
                        reason = 'cleanup_uncertain' if budget.uncertain else 'output_changed'
                if self.run_fd in budget.fds:
                    try: budget.close(self.run_fd)
                    except Refusal: budget.uncertain = True
                if budget.uncertain: reason = 'cleanup_uncertain'
            if self.index._stop_requested and reason != 'cleanup_uncertain': reason = 'stopped'
            elif self.index._deadline is not None and time.monotonic() >= self.index._deadline and reason != 'cleanup_uncertain': reason = 'deadline'
            self.index._deadline = None
        if reason is not None or value is None:
            return self.refuse(reason or 'unavailable')
        value['descriptor_peak'] = self.budget.peak
        return value


def prepare_copy(raw, candidate, head):
    data = request(raw, head)
    attempt = Attempt(data, head, candidate)
    try:
        return attempt.prepare()
    finally:
        attempt.restore_module()


def main(argv):
    attempt = None
    try:
        head = load('asg_linked_copy_head', 'imported_head_index.py')
        candidate = load('asg_linked_copy_candidate', 'prepare_self_candidate.py')
        os.umask(0o077)
        if len(argv) != 1: raise ValueError()
        signal.signal(signal.SIGTERM, head.index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > REQUEST_LIMIT: raise ValueError()
            raw = os.read(fd, REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or head.index.metadata.signature(os.fstat(fd)) != head.index.metadata.signature(before): raise ValueError()
        finally: os.close(fd)
        data = request(raw, head)
        attempt = Attempt(data, head, candidate)
        value = attempt.prepare()
        payload = canonical(value)
        if len(payload.encode('utf-8')) > RESPONSE_LIMIT: value = attempt.refuse('response_limit'); payload = canonical(value)
        if head.index._stop_requested and value['reason'] != 'cleanup_uncertain': value = attempt.refuse('stopped'); payload = canonical(value)
        elif value['reason'] != 'cleanup_uncertain' and (time.monotonic() >= attempt.deadline or head.index._deadline is not None and time.monotonic() >= head.index._deadline): value = attempt.refuse('deadline'); payload = canonical(value)
        sys.stdout.write(payload)
        return 0 if value['status'] == 'prepared' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Original linked baseline unavailable.', file=sys.stderr)
        return 2
    finally:
        if attempt is not None: attempt.restore_module()


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
