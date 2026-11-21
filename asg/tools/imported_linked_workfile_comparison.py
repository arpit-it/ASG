# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Joint retained linked-index/selected-file read. No Git status or authority."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import stat
import sys
import time

PROFILE = 'explicit-linked-selected-workfile-v1'
CATALOG_COUNT = 32
CATALOG_NAMES = 64 * 1024
LEGACY_KEYS = {'version', 'scope', 'root', 'python', 'comparison_id',
               'index_request_sha256', 'index_observation_sha256', 'index_sha256',
               'index_byte_length', 'selected_files'}


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(filename))
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


linked = _load('asg_linked_workfile_reader', 'imported_linked_index.py')


def request(raw, workfile):
    """Pure lexical validation; parsing makes a private selection snapshot."""
    index = workfile.index
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > workfile.REQUEST_LIMIT:
        raise ValueError('Invalid request.')
    data = json.loads(raw, object_pairs_hook=index.unique)
    if (not isinstance(data, dict) or set(data) != LEGACY_KEYS | {
            'layout_profile', 'metadata_root', 'layout_acquisition'}
            or type(data['version']) is not int or data['version'] != 2
            or data['layout_profile'] != PROFILE):
        raise ValueError('Invalid request.')
    workfile.request(json.dumps({**{key: data[key] for key in LEGACY_KEYS}, 'version': 1}))
    linked.request(json.dumps({
        'version': 2, 'scope': 'imported-index-read-request', 'root': data['root'],
        'python': data['python'], 'read_id': data['comparison_id'],
        'layout_profile': linked.PROFILE, 'metadata_root': data['metadata_root']}), index)
    proof = data['layout_acquisition']
    if not isinstance(proof, dict) or set(proof) != {
            'gitfile_sha256', 'gitfile_byte_length', 'backlink_sha256', 'backlink_byte_length'}:
        raise ValueError('Invalid request.')
    for key, literal in [('gitfile', 'gitdir: ' + data['metadata_root']),
                         ('backlink', data['root'] + '/.git')]:
        size, label = proof[key + '_byte_length'], proof[key + '_sha256']
        content = literal.encode('ascii')
        if (type(size) is not int or size not in (len(content), len(content) + 1)
                or label != hashlib.sha256(content + (b'\n' if size == len(content) + 1 else b'')).hexdigest()):
            raise ValueError('Invalid request.')
    return data


def _response(raw, data, workfile, status, reason):
    return {'version': 2, 'scope': 'imported-workfile-comparison',
            'request_sha256': hashlib.sha256(raw.encode('utf-8')).hexdigest(),
            'comparison_id': data['comparison_id'], 'root': data['root'],
            'index_sha256': None, 'status': status, 'reason': reason, 'files': [],
            'git_state_verified': False, 'head_membership': 'unknown', 'filters': 'unknown',
            'working_tree': 'unknown', 'commit_authorized': False, 'mutation_authorized': False,
            'recorded_at': workfile.index.timestamp(), 'layout_profile': PROFILE,
            'metadata_root': data['metadata_root'], 'layout_acquisition': None,
            'repository_authenticated': False, 'common_objects': 'unknown', 'index_byte_length': None}


def _fingerprint(raw):
    return len(raw), hashlib.sha256(raw).hexdigest()


def observe(raw, workfile):
    """Use the caller's exact decoder and cancellation/deadline state."""
    data = request(raw, workfile)
    index = workfile.index
    reader, value = None, None
    index._deadline = time.monotonic() + 5
    try:
        index.check()
        if (sys.platform != 'darwin' or not hasattr(linked.fcntl, 'F_GETPATH')
                or not index.metadata.SUPPORTED_HOST):
            raise workfile.Refusal('unavailable')
        python = linked._interpreter(data, index)
        reader = linked._reader(index)
        total_names = 0

        def catalog(fd, required):
            nonlocal total_names
            index.check()
            if len(reader.catalogs) >= CATALOG_COUNT:
                raise workfile.Refusal('bounds')
            names = reader.catalog(fd, required)
            total_names += sum(len(name.encode('utf-8')) for name in names[0])
            if total_names > CATALOG_NAMES:
                raise workfile.Refusal('bounds')
            reader.catalogs.append((fd, required, names))

        root = reader.root(data['root'])
        catalog(root, '.git')
        gitfile = reader.read(root, '.git', linked.MARKER_LIMIT)
        proof = data['layout_acquisition']
        if (_fingerprint(gitfile) != (proof['gitfile_byte_length'], proof['gitfile_sha256'])
                or linked._literal(gitfile, 'gitdir: ', index) != data['metadata_root']):
            raise workfile.Refusal('changed')
        meta = reader.root(data['metadata_root'])
        catalog(meta, 'gitdir')
        backlink = reader.read(meta, 'gitdir', linked.MARKER_LIMIT)
        if (_fingerprint(backlink) != (proof['backlink_byte_length'], proof['backlink_sha256'])
                or linked._literal(backlink, '', index) != data['root'] + '/.git'):
            raise workfile.Refusal('changed')
        try:
            os.stat('index.lock', dir_fd=meta, follow_symlinks=False)
        except FileNotFoundError:
            reader.missing.append((meta, 'index.lock'))
        else:
            raise workfile.Refusal('changed')
        try:
            content = reader.read(meta, 'index', index.INDEX_LIMIT)
        except FileNotFoundError:
            raise workfile.Refusal('unsupported_index') from None
        if _fingerprint(content) != (data['index_byte_length'], data['index_sha256']):
            raise workfile.Refusal('index_changed')
        entries, _ = index.decode(content)
        declared = {entry['path']: entry for entry in entries}
        files, total = [], 0
        for expected in data['selected_files']:
            index.check()
            name = expected['path']
            if name not in declared:
                raise workfile.Refusal('unindexed')
            if declared[name] != expected:
                raise workfile.Refusal('index_changed')
            parts, parent = name.split('/'), root
            try:
                for component in parts[:-1]:
                    catalog(parent, component)
                    parent = reader.directory(parent, component)
                catalog(parent, parts[-1])
                source = reader.read(parent, parts[-1], workfile.FILE_LIMIT)
            except FileNotFoundError:
                raise workfile.Refusal('source_missing') from None
            total += len(source)
            if total > workfile.AGGREGATE_LIMIT:
                raise workfile.Refusal('bounds')
            executable = bool(os.fstat(reader.files[-1][2]).st_mode & 0o111)
            blob = hashlib.sha1(b'blob ' + str(len(source)).encode('ascii') + b'\0' + source).hexdigest()
            files.append({'path': name, 'byte_length': len(source),
                          'sha256': hashlib.sha256(source).hexdigest(), 'raw_blob': blob,
                          'executable': executable, 'raw_blob_matches': blob == expected['oid'],
                          'executable_matches': executable == (expected['mode'] == '100755')})
        value = _response(raw, data, workfile, 'observed', None)
        value.update(files=files, index_sha256=hashlib.sha256(content).hexdigest(),
                     index_byte_length=len(content), layout_acquisition={
                         'gitfile_sha256': hashlib.sha256(gitfile).hexdigest(),
                         'gitfile_byte_length': len(gitfile),
                         'backlink_sha256': hashlib.sha256(backlink).hexdigest(),
                         'backlink_byte_length': len(backlink)})
        if len(json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf-8')) > workfile.RESPONSE_LIMIT:
            raise workfile.Refusal('bounds')
        reader.fence()
        reader.validate()
        reader.fence()
        reader.validate()
        if linked._interpreter(data, index) != python:
            raise workfile.Refusal('changed')
        index.check()
    except workfile.Refusal as error:
        value = _response(raw, data, workfile, 'refused', error.reason)
    except index.Refusal as error:
        if error.status == 'stopped':
            status, reason = 'stopped', 'stopped'
        else:
            status = 'refused'
            reason = ('changed' if error.status == 'changed' else 'bounds' if error.reason == 'bounds'
                      else 'unsupported_index' if error.status in ('unsupported', 'invalid') else 'unavailable')
        value = _response(raw, data, workfile, status, reason)
    except index.metadata.Refusal as error:
        reason = ('changed' if error.status == 'changed' else
                  'bounds' if error.reason == 'metadata_too_large' else 'unsafe_source')
        value = _response(raw, data, workfile, 'refused', reason)
    except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt):
        value = _response(raw, data, workfile, 'refused', 'unavailable')
    finally:
        if reader is not None:
            reader.close()
        if index._stop_requested:
            value = _response(raw, data, workfile, 'stopped', 'stopped')
        elif index._deadline is not None and time.monotonic() >= index._deadline:
            value = _response(raw, data, workfile, 'refused', 'unavailable')
        index._deadline = None
    return value


def main(argv):
    """Trusted isolated five-asset entry for owned fixtures."""
    try:
        workfile = _load('asg_linked_workfile_entry', 'imported_workfile_comparison.py')
        index = workfile.index
        os.umask(0o077)
        if len(argv) != 1:
            raise ValueError()
        signal.signal(signal.SIGTERM, index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > workfile.REQUEST_LIMIT:
                raise ValueError()
            raw = os.read(fd, workfile.REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or index.metadata.signature(os.fstat(fd)) != index.metadata.signature(before):
                raise ValueError()
        finally:
            os.close(fd)
        value = observe(raw, workfile)
        payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        if len(payload.encode('utf-8')) > workfile.RESPONSE_LIMIT:
            raise ValueError()
        if index._stop_requested:
            value = _response(raw, request(raw, workfile), workfile, 'stopped', 'stopped')
            payload = json.dumps(value, ensure_ascii=False, separators=(',', ':'))
        print(payload)
        return 0 if value['status'] == 'observed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Selected working-file comparison unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
