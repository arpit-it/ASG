# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Explicit immutable commit manifest/source acquisition; never Git commands."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import stat
import sys
import time

PROFILE = 'explicit-linked-immutable-commit-source-v1'
REQUEST_LIMIT = 64 * 1024
RESPONSE_LIMIT = 128 * 1024
KEYS = ('version', 'scope', 'source_profile', 'root', 'metadata_root', 'common_root',
        'python', 'read_id', 'head_request_sha256', 'head_observation_sha256',
        'index_sha256', 'index_byte_length', 'layout_acquisition', 'commit', 'selected_paths')
PROOF_KEYS = ('gitfile_sha256', 'gitfile_byte_length', 'backlink_sha256',
              'backlink_byte_length', 'commondir_sha256', 'commondir_byte_length')


def _load(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


linked_head = _load('asg_linked_source_roots', 'imported_linked_head_index.py')


class Refusal(Exception):
    def __init__(self, reason):
        self.reason = reason


def request(raw, head):
    """A private data snapshot; no IO, implicit selection or parent authority."""
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid request.')
    data = json.loads(raw, object_pairs_hook=head.index.unique)
    if (not isinstance(data, dict) or set(data) != set(KEYS)
            or type(data['version']) is not int or data['version'] != 1
            or data['scope'] != 'imported-linked-commit-source-read-request'
            or data['source_profile'] != PROFILE
            or not all(head.label(data[key], 64) for key in (
                'head_request_sha256', 'head_observation_sha256', 'index_sha256'))
            or type(data['index_byte_length']) is not int
            or not 32 <= data['index_byte_length'] <= head.index.INDEX_LIMIT
            or not head.parser.valid_oid(data['commit'])):
        raise ValueError('Invalid request.')
    for key in ('metadata_root', 'common_root'):
        linked_head.linked.request(json.dumps({
            'version': 2, 'scope': 'imported-index-read-request', 'root': data['root'],
            'metadata_root': data[key], 'python': data['python'], 'read_id': data['read_id'],
            'layout_profile': linked_head.linked.PROFILE}), head.index)
    private = Path(data['metadata_root'])
    if private.parent.name != 'worktrees' or str(private.parent.parent) != data['common_root']:
        raise ValueError('Invalid request.')
    paths = head.parser.selection(data['selected_paths'])
    if list(paths) != sorted(paths):
        raise ValueError('Invalid request.')
    proof = data['layout_acquisition']
    if not isinstance(proof, dict) or set(proof) != set(PROOF_KEYS):
        raise ValueError('Invalid request.')
    for key, literal in [('gitfile', 'gitdir: ' + data['metadata_root']),
                         ('backlink', data['root'] + '/.git'), ('commondir', '../..')]:
        content = literal.encode('ascii')
        size = proof[key + '_byte_length']
        if (type(size) is not int or size not in (len(content), len(content) + 1)
                or proof[key + '_sha256'] != hashlib.sha256(
                    content + (b'\n' if size == len(content) + 1 else b'')).hexdigest()):
            raise ValueError('Invalid request.')
    data['selected_paths'] = list(paths)
    data['layout_acquisition'] = {key: proof[key] for key in PROOF_KEYS}
    return {key: data[key] for key in KEYS}


def canonical(data):
    return json.dumps(data, ensure_ascii=False, separators=(',', ':'))


def _response(data, request_hash, head, status, reason):
    return {'version': 1, 'scope': 'imported-linked-commit-source-observation',
            'source_profile': PROFILE, 'request_sha256': request_hash,
            'read_id': data['read_id'] if data else None, 'root': data['root'] if data else None,
            'metadata_root': data['metadata_root'] if data else None,
            'common_root': data['common_root'] if data else None,
            'status': status, 'reason': reason, 'recorded_at': head.index.timestamp(),
            'commit': None, 'tree': None, 'index_sha256': None, 'index_byte_length': None,
            'layout_acquisition': None, 'manifest_sha256': None, 'manifest_files': None,
            'manifest_directories': None, 'manifest': [], 'files': [], 'object_acquisition': None,
            'object_count': 0, 'object_bytes': 0, 'source_verified': False,
            'git_state_verified': False, 'repository_authenticated': False,
            'working_tree': 'unknown', 'conflict': 'unknown',
            'mutation_authorized': False, 'commit_authorized': False}


def _fingerprint(raw):
    return len(raw), hashlib.sha256(raw).hexdigest()


def _reason(reason):
    return {'bounds': 'object_limit', 'missing_loose_object': 'object_unavailable',
            'invalid_object': 'invalid_object', 'changed': 'changed', 'index_changed': 'changed',
            'unsupported_layout': 'unsupported_layout', 'unavailable': 'unavailable',
            'stopped': 'stopped'}.get(reason, 'unavailable')


def observe(raw, head):
    data = request(raw, head)
    digest = hashlib.sha256(canonical(data).encode('utf-8')).hexdigest()
    index, parser = head.index, head.parser
    reader, objects, value = None, None, None
    index._deadline = time.monotonic() + 10
    try:
        index.check()
        if (sys.platform != 'darwin' or not hasattr(linked_head.linked.fcntl, 'F_GETPATH')
                or not index.metadata.SUPPORTED_HOST):
            raise Refusal('unsupported_host')
        runtime = linked_head._runtime(data, head)
        reader = linked_head.linked._reader(index)
        root = reader.root(data['root'])
        reader.remember(root, '.git')
        marker = reader.read(root, '.git', 4096)
        proof = data['layout_acquisition']
        if (_fingerprint(marker) != (proof['gitfile_byte_length'], proof['gitfile_sha256'])
                or linked_head.linked._literal(marker, 'gitdir: ', index) != data['metadata_root']):
            raise Refusal('changed')
        private = reader.root(data['metadata_root'])
        for name in ('gitdir', 'commondir', 'index'):
            reader.remember(private, name)
        backlink = reader.read(private, 'gitdir', 4096)
        if (_fingerprint(backlink) != (proof['backlink_byte_length'], proof['backlink_sha256'])
                or linked_head.linked._literal(backlink, '', index) != data['root'] + '/.git'):
            raise Refusal('changed')
        common_line = reader.read(private, 'commondir', 4096)
        if (_fingerprint(common_line) != (proof['commondir_byte_length'], proof['commondir_sha256'])
                or index.metadata.line(common_line, 'layout') != '../..'):
            raise Refusal('changed')
        common = reader.root(data['common_root'])
        reader.remember(common, 'worktrees')
        captured_index = reader.read(private, 'index', index.INDEX_LIMIT)
        if _fingerprint(captured_index) != (data['index_byte_length'], data['index_sha256']):
            raise Refusal('changed')
        index.decode(captured_index)
        facade = linked_head.CommonFacade(reader, private, common, head)
        facade.layout()
        objects = linked_head._objects(facade, head)
        tree = parser.commit_tree(data['commit'], objects.read('commit', data['commit']))
        manifest, directories, metadata_bytes = [], 0, 0

        def visit(oid, prefix, depth):
            nonlocal directories, metadata_bytes
            index.check()
            directories += 1
            if depth > 16 or directories > parser.MAX_DIRECTORIES:
                raise Refusal('tree_limit')
            body = objects.read('tree', oid)
            metadata_bytes += len(body)
            if metadata_bytes > parser.TREE_LIMIT:
                raise Refusal('tree_limit')
            for entry in parser.tree_entries(oid, body):
                index.check()
                path = prefix + entry.name
                if len(path.encode('ascii')) > 512:
                    raise Refusal('tree_limit')
                if entry.mode == '40000':
                    visit(entry.oid, path + '/', depth + 1)
                else:
                    manifest.append({'path': path, 'mode': entry.mode, 'git_blob': entry.oid})
                    if len(manifest) > parser.MAX_FILES:
                        raise Refusal('tree_limit')

        visit(tree, '', 1)
        manifest.sort(key=lambda entry: entry['path'])
        lookup = {entry['path']: entry for entry in manifest}
        files, total = [], 0
        for path in data['selected_paths']:
            index.check()
            if path not in lookup:
                raise Refusal('missing_selection')
            entry = lookup[path]
            body = objects.read('blob', entry['git_blob'])
            total += len(body)
            if total > parser.AGGREGATE_LIMIT:
                raise Refusal('sources_limit')
            files.append({**parser.blob_record(path, entry['git_blob'], body), 'mode': entry['mode']})
        manifest_bytes = json.dumps(manifest, sort_keys=True, separators=(',', ':')).encode('ascii')
        actual_proof = {}
        for key, body in [('gitfile', marker), ('backlink', backlink), ('commondir', common_line)]:
            actual_proof[key + '_sha256'] = hashlib.sha256(body).hexdigest()
            actual_proof[key + '_byte_length'] = len(body)
        value = _response(data, digest, head, 'observed', None)
        value.update(commit=data['commit'], tree=tree, index_sha256=hashlib.sha256(captured_index).hexdigest(),
                     index_byte_length=len(captured_index), layout_acquisition=actual_proof,
                     manifest_sha256=hashlib.sha256(manifest_bytes).hexdigest(), manifest_files=len(manifest),
                     manifest_directories=directories, manifest=manifest, files=files,
                     object_acquisition=objects.store.provenance(), object_count=objects.store.object_count,
                     object_bytes=objects.store.expanded_bytes)
        if len(canonical(value).encode('utf-8')) > RESPONSE_LIMIT:
            raise Refusal('response_limit')
        for _ in range(2):
            reader.fence()
            facade.layout(changed=True)
            reader.validate()
        if linked_head._runtime(data, head) != runtime:
            raise Refusal('changed')
        index.check()
    except Refusal as error:
        value = _response(data, digest, head, 'refused', error.reason)
    except head.Refusal as error:
        value = _response(data, digest, head, 'refused', _reason(error.reason))
    except index.Refusal as error:
        status = 'stopped' if error.status == 'stopped' else 'refused'
        reason = 'stopped' if status == 'stopped' else 'changed' if error.status == 'changed' else 'object_limit' if error.reason == 'bounds' else 'unsupported_layout'
        value = _response(data, digest, head, status, reason)
    except index.metadata.Refusal as error:
        reason = 'changed' if error.status == 'changed' else 'object_limit' if error.reason == 'metadata_too_large' else 'unsupported_layout'
        value = _response(data, digest, head, 'refused', reason)
    except (parser.InvalidCommitSource, head.zlib.error):
        value = _response(data, digest, head, 'refused', 'invalid_object')
    except (OSError, ValueError, TypeError, UnicodeError, KeyboardInterrupt) as error:
        if objects is not None and isinstance(error, objects.pack.PackReadError):
            reason = _reason(error.reason)
        elif objects is not None and isinstance(error, objects.pack.PackFormatError):
            reason = 'invalid_object'
        else:
            reason = 'unavailable'
        value = _response(data, digest, head, 'refused', reason)
    finally:
        if reader is not None and not linked_head._close_owned(reader):
            value = _response(data, digest, head, 'refused', 'cleanup_uncertain')
        # Stop/deadline must never erase an uncertain descriptor close. The
        # native owner keeps its shared lease when this exact refusal is bound.
        if value is None or value['reason'] != 'cleanup_uncertain':
            if index._stop_requested:
                value = _response(data, digest, head, 'stopped', 'stopped')
            elif index._deadline is not None and time.monotonic() >= index._deadline:
                value = _response(data, digest, head, 'refused', 'deadline')
        index._deadline = None
    return value


def main(argv):
    try:
        head = _load('asg_linked_source_entry', 'imported_head_index.py')
        if len(argv) != 1:
            raise ValueError()
        os.umask(0o077)
        signal.signal(signal.SIGTERM, head.index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > REQUEST_LIMIT:
                raise ValueError()
            raw = os.read(fd, REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or head.index.metadata.signature(os.fstat(fd)) != head.index.metadata.signature(before):
                raise ValueError()
        finally:
            os.close(fd)
        data = request(raw, head)
        value = observe(raw, head)
        payload = canonical(value)
        if len(payload.encode('utf-8')) > RESPONSE_LIMIT:
            raise ValueError()
        if head.index._stop_requested and value['reason'] != 'cleanup_uncertain':
            digest = hashlib.sha256(canonical(data).encode('utf-8')).hexdigest()
            value = _response(data, digest, head, 'stopped', 'stopped')
            payload = canonical(value)
        print(payload)
        return 0 if value['status'] == 'observed' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        # Invalid input is intentionally unbound and cannot join app evidence.
        if 'head' not in locals():
            print('Immutable source unavailable.', file=sys.stderr)
        else:
            print(canonical(_response(None, None, head, 'refused', 'invalid_request')))
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
