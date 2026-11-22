// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

/// Fixed trusted metadata-only startup; never loaded from bootstrap files.
const importedLinkedDartBootstrapEntry = r'''import signal, time
_started = time.monotonic()
_stopped = [False]
_candidate = [None]
def _stop(*args):
    _stopped[0] = True
    if _candidate[0] is not None:
        _candidate[0].request_stop(*args)
signal.signal(signal.SIGTERM, _stop)
import os, sys, json, stat, hashlib, time, fcntl, types, errno
_deadline = _started + 30
_fds = {}
_root = None
_quarantined = {}
_capture_records = {}
_producer_created = False
_uncertain = False
_names = ('imported_linked_dart_diagnostics.py', 'imported_linked_commit_edit_comparison.py',
          'imported_linked_commit_copy_recheck.py', 'prepare_self_candidate.py')
def _unique(pairs):
    value = {}
    for key, item in pairs:
        if key in value: raise ValueError('duplicate')
        value[key] = item
    return value
def _check():
    if _uncertain: raise ValueError('cleanup_uncertain')
    if _stopped[0]: raise ValueError('stopped')
    if time.monotonic() >= _deadline: raise ValueError('deadline')
def _sig(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_nlink,
            info.st_size, info.st_mtime_ns, info.st_ctime_ns)
def _acquire(fd):
    _fds[fd] = None
    global _uncertain
    try:
        _fds[fd] = _sig(os.fstat(fd))[:2]
        if os.get_inheritable(fd): raise ValueError('inheritable')
    except BaseException:
        _uncertain = True
        raise
    return fd
def _open(name, flags, parent=None):
    _check()
    # Only held root + one file are retained. Preserve startup headroom, not a
    # second SDK 128-descriptor ledger. Every FD is registered before fstat.
    if len(_fds) >= 2: raise ValueError('descriptor_limit')
    global _uncertain
    try: return _acquire(os.open(name, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=parent))
    except OSError:
        if flags & os.O_CREAT: _uncertain = True
        raise
def _close(fd):
    global _uncertain, _root
    if _fds.get(fd) is not None:
        try: before = os.fstat(fd)
        except OSError:
            _uncertain = True; _quarantined[fd] = _fds.pop(fd)
            if fd == _root: _root = None
            raise ValueError('cleanup_uncertain')
        if _sig(before)[:2] != _fds[fd]:
            _uncertain = True; _quarantined[fd] = _fds.pop(fd)
            if fd == _root: _root = None
            raise ValueError('cleanup_uncertain')
    for attempt in range(3):
        try: os.close(fd)
        except OSError: _uncertain = True
        try: info = os.fstat(fd)
        except OSError as error:
            if error.errno == errno.EBADF:
                del _fds[fd]
                if _uncertain: raise ValueError('cleanup_uncertain')
                return
            _uncertain = True
            break
        _uncertain = True
        if _sig(info)[:2] != _fds[fd]: break
    raise ValueError('cleanup_uncertain')
def _held(fd):
    raw = fcntl.fcntl(fd, getattr(fcntl, 'F_GETPATH', 50), b'\0' * 1024)
    if b'\0' not in raw: raise ValueError('literal')
    return raw.split(b'\0', 1)[0].decode('utf-8')
def _root_check():
    _check()
    info = os.fstat(_root)
    if (not stat.S_ISDIR(info.st_mode) or info.st_mode & 0o077
            or (info.st_dev, info.st_ino) != (_context['device'], _context['inode'])
            or _held(_root) != _context['root']): raise ValueError('identity')
def _read(name, length, digest, limit):
    _root_check()
    fd = _open(name, os.O_RDONLY, _root)
    try:
        before = os.fstat(fd)
        if (not stat.S_ISREG(before.st_mode) or before.st_nlink != 1
                or before.st_size != length or length > limit): raise ValueError('transport')
        data = bytearray()
        while len(data) < length:
            _root_check()
            part = os.read(fd, min(65536, length - len(data)))
            if not part: raise ValueError('truncated')
            data.extend(part)
            _check()
        if (_sig(before) != _sig(os.fstat(fd)) or
                _sig(before) != _sig(os.stat(name, dir_fd=_root, follow_symlinks=False))
                or hashlib.sha256(data).hexdigest() != digest): raise ValueError('transport')
        text = bytes(data).decode('utf-8')
        _capture_records[name] = (_sig(before), length, digest)
        _root_check()
        return text
    finally: _close(fd)
def _make_transport():
    # Minted ONLY here from the original live verified launch, never from FD,
    # tuple, path or JSON arguments. One closure, even if its methods are copied.
    global _producer_created
    if _producer_created: raise ValueError('producer_repeated')
    _producer_created = True
    original_fd = _root
    original_id = (_context['device'], _context['inode'])
    original_root = _context['root']
    original_request, original_digest, original_nonce = request, _context['request_sha256'], _context['nonce']
    original_deadline = _deadline
    original_directory = _transport_directory
    records = types.MappingProxyType(dict(_capture_records))
    fixed_names = tuple(sorted((*_names, 'request.json', 'sdk-session')))
    module_identity = tuple((name, module) for name, module in modules.items())
    state = {'owner': None, 'used': False, 'done': False, 'unknown': False, 'fd': original_fd}

    def unknown(owner=None):
        global _uncertain
        _uncertain = state['unknown'] = True
        if owner is not None: owner.uncertain = True

    def retire(owner):
        global _root
        if state['done']: return
        fd = state['fd']
        if fd is None:
            state['done'] = True
            return
        # Never close an externally closed/reused original integer. Retargeting
        # alone does not change ownership of the still-held original inode.
        for attempt in range(3):
            try: info = os.fstat(fd)
            except OSError:
                unknown(owner); _quarantined[fd] = original_id
                _fds.pop(fd, None); state['fd'] = _root = None
                state['done'] = True
                raise ValueError('cleanup_uncertain')
            if _sig(info)[:2] != original_id:
                unknown(owner); _quarantined[fd] = original_id
                _fds.pop(fd, None); state['fd'] = _root = None
                state['done'] = True
                raise ValueError('cleanup_uncertain')
            try: os.close(fd)
            except OSError: unknown(owner)
            try: after = os.fstat(fd)
            except OSError as error:
                if error.errno == errno.EBADF:
                    _fds.pop(fd, None); state['fd'] = _root = None
                    state['done'] = True
                    if state['unknown']: raise ValueError('cleanup_uncertain')
                    return
                unknown(owner)
                break
            unknown(owner)
            if _sig(after)[:2] != original_id:
                _quarantined[fd] = original_id; _fds.pop(fd, None)
                state['fd'] = _root = None; state['done'] = True
                break
        raise ValueError('cleanup_uncertain')

    class Transport:
        # Read-only fixed six-entry readset: NOT a creator/manager grant.
        def __init__(self, owner, fd):
            self.owner, self.fd = owner, fd

        def check(self):
            owner = self.owner
            owner.check()
            info = os.fstat(self.fd)
            if (self.fd not in owner.fds or _sig(info) != original_directory
                    or _sig(info)[:2] != original_id or info.st_mode & 0o077
                    or owner.held_path(self.fd) != original_root):
                raise owner.sdk_reader.Refusal('input_changed')

        def verify_catalogs(self):
            owner = self.owner
            self.check()
            owner.reserve()
            scan = os.scandir(self.fd)
            owner.scans.add(scan)
            names = []
            try:
                for entry in scan:
                    owner.check()
                    if len(names) >= 6: raise owner.sdk_reader.Refusal('input_changed')
                    name = os.fsencode(entry.name)
                    owner.sdk_budget.metadata(len(name) + 64)
                    names.append(name.decode('utf-8'))
            finally: owner.close_scan(scan)
            if tuple(sorted(names)) != fixed_names:
                raise owner.sdk_reader.Refusal('input_changed')
            self.check()
            # ALL transport body/hash work is in global catalog phase, BEFORE
            # the complete copy/SDK/transport entry-signature pass.
            for name in fixed_names:
                expected, length, digest = records[name]
                fd = owner.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, self.fd)
                try:
                    if _sig(os.fstat(fd)) != expected: raise owner.sdk_reader.Refusal('input_changed')
                    total, hashed = 0, hashlib.sha256()
                    while total < length:
                        owner.check()
                        count = min(65536, length - total)
                        owner.sdk_budget.read(count)
                        part = os.read(fd, count)
                        if not part: raise owner.sdk_reader.Refusal('input_changed')
                        hashed.update(part); total += len(part)
                    if (hashed.hexdigest() != digest or _sig(os.fstat(fd)) != expected
                            or _sig(os.stat(name, dir_fd=self.fd, follow_symlinks=False)) != expected):
                        raise owner.sdk_reader.Refusal('input_changed')
                finally: owner.close(fd)
            self.check()

        def verify_entries(self):
            self.check()
            for name in fixed_names:
                self.owner.check()
                if _sig(os.stat(name, dir_fd=self.fd, follow_symlinks=False)) != records[name][0]:
                    raise self.owner.sdk_reader.Refusal('input_changed')
            self.check()

        def verify_root_metadata(self): self.verify_entries()

        def cleanup_check(self):
            # Output-transport metadata only, through the final retained close.
            # Never reopen SDK/input paths or read bodies after the global pass;
            # Stop/deadline must not prevent draining known owned descriptors.
            owner = self.owner
            if self.fd not in owner.fds or _sig(os.fstat(self.fd)) != original_directory:
                raise owner.sdk_reader.Refusal('input_changed')
            if owner.held_path(self.fd) != original_root:
                raise owner.sdk_reader.Refusal('input_changed')
            for name in fixed_names:
                if _sig(os.stat(name, dir_fd=self.fd, follow_symlinks=False)) != records[name][0]:
                    raise owner.sdk_reader.Refusal('input_changed')
            if _sig(os.fstat(self.fd)) != original_directory:
                raise owner.sdk_reader.Refusal('input_changed')

    class Producer:
        @property
        def owner(self): return state['owner']
        @property
        def retired(self): return state['done']

        def bind(self, owner, raw, candidate, comparison, reader):
            if state['owner'] is not None or state['used'] or state['done']:
                raise modules['imported_linked_commit_copy_recheck'].Refusal('invalid_output')
            if (raw != original_request or hashlib.sha256(raw.encode('utf-8')).hexdigest() != original_digest
                    or _context['nonce'] != original_nonce or sys.argv[2] != original_nonce
                    or candidate is not _candidate[0]
                    or comparison is not modules['imported_linked_commit_edit_comparison']
                    or reader is not modules['imported_linked_commit_copy_recheck']
                    or tuple(modules.items()) != module_identity
                    or getattr(owner, 'candidate', None) is not candidate or getattr(owner, 'sdk_reader', None) is not reader
                    or not getattr(owner, '_copies_matching', False)):
                raise modules['imported_linked_commit_copy_recheck'].Refusal('invalid_output')
            reviewed, compared = modules['imported_linked_dart_diagnostics'].sdk_review_request(raw, comparison, reader)
            if comparison.canonical(owner.intent) != comparison.canonical(compared):
                raise reader.Refusal('invalid_output')
            owner.deadline = min(owner.deadline, original_deadline)
            owner.check()
            state['owner'] = owner
            # Charge the retained immutable records BEFORE owned acquisition.
            owner.sdk_budget.metadata(len(json.dumps([
                original_root, original_directory, [(n, records[n]) for n in fixed_names]],
                ensure_ascii=False, separators=(',', ':')).encode('utf-8')))

        def adopt(self, owner):
            if owner is not state['owner'] or state['used'] or state['done']:
                raise modules['imported_linked_commit_copy_recheck'].Refusal('invalid_output')
            state['used'] = True
            owner.reserve(); _root_check()
            # New duplicate is registered before its first fallible identity.
            fd = owner.dup(state['fd'])
            value = Transport(owner, fd)
            value.check()
            owner.disjoint(fd, [held for _, held, _ in owner.roots])
            value.verify_catalogs(); value.verify_entries()
            retire(owner)
            owner.check()  # No grant/readset return after retirement Stop/deadline.
            return value

        def finish(self, owner):
            bound = state['owner']
            if owner is not None and bound is not None and owner is not bound:
                unknown(bound)
                raise ValueError('cleanup_uncertain')
            retire(bound if bound is not None else owner)
    return Producer()

_code = 2
_failed = False
try:
    if sys.platform != 'darwin' or len(sys.argv) != 4: raise ValueError('arguments')
    raw = sys.argv[1]
    if len(raw.encode('utf-8')) > 8192: raise ValueError('context')
    _context = json.loads(raw, object_pairs_hook=_unique)
    keys = ('version', 'scope', 'root', 'device', 'inode', 'nonce', 'request_sha256',
            'request_byte_length', 'assets', 'budget_ms')
    if (type(_context) is not dict or tuple(_context) != keys
            or json.dumps(_context, ensure_ascii=False, separators=(',', ':')) != raw
            or type(_context['version']) is not int or _context['version'] != 1
            or _context['scope'] != 'asg-linked-sdk-bootstrap-launch'
            or any(type(_context[k]) is not int for k in ('device', 'inode', 'request_byte_length', 'budget_ms'))
            or _context['device'] < 0 or _context['inode'] <= 0
            or not 0 <= _context['request_byte_length'] <= 65536
            or not 0 < _context['budget_ms'] <= 30000): raise ValueError('context')
    import re
    label = lambda value, size: type(value) is str and re.fullmatch('[a-f0-9]{%d}' % size, value) is not None
    root = _context['root']
    if (type(root) is not str or not root.startswith('/') or root == '/' or '\0' in root
            or len(root.encode('utf-8')) > 1023 or any(p in ('', '.', '..') for p in root.split('/')[1:])
            or not label(_context['nonce'], 32) or _context['nonce'] == '0' * 32
            or not label(_context['request_sha256'], 64)
            or _context['nonce'] != sys.argv[2] or _context['request_sha256'] != sys.argv[3]): raise ValueError('context')
    rows = _context['assets']
    if type(rows) is not list or len(rows) != 4: raise ValueError('assets')
    for name, row in zip(_names, rows):
        if (type(row) is not dict or tuple(row) != ('name', 'byte_length', 'sha256')
                or row['name'] != name or type(row['byte_length']) is not int
                or not 0 < row['byte_length'] <= 1048576 or not label(row['sha256'], 64)):
            raise ValueError('assets')
    if sum(row['byte_length'] for row in rows) > 4194304: raise ValueError('assets')
    _deadline = min(_deadline, _started + _context['budget_ms'] / 1000)
    _check()
    # Fixed startup headroom, not a second 128-FD owner. All captured/marker
    # descriptors close BEFORE the SDK acquisition owner performs its own census.
    scan = os.scandir('/dev/fd')
    try:
        baseline = 0
        for item in scan:
            _check()
            baseline += 1
            if baseline > 17: raise ValueError('descriptor_limit')
    finally:
        for attempt in range(3):
            try:
                scan.close()
                break
            except BaseException:
                _uncertain = True
        if _uncertain: raise ValueError('cleanup_uncertain')
    os.umask(0o077)
    os.setsid()
    _root = _open(root, os.O_RDONLY | os.O_DIRECTORY)
    _root_check()
    request = _read('request.json', _context['request_byte_length'], _context['request_sha256'], 65536)
    sources = {name: _read(name, row['byte_length'], row['sha256'], 1048576)
               for name, row in zip(_names, rows)}
    _root_check()
    # Markers are anchored to the original held root, after ALL trusted capture.
    fd = _open('sdk-session.pending', os.O_WRONLY | os.O_CREAT | os.O_EXCL, _root)
    try:
        marker = str(os.getpid()).encode('ascii')
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1: raise ValueError('marker')
        offset = 0
        while offset < len(marker):
            _root_check()
            count = os.write(fd, marker[offset:])
            if count <= 0: raise ValueError('marker')
            offset += count
        os.fsync(fd)
        _marker_stamp = _sig(os.fstat(fd))
    finally: _close(fd)
    def _marker_check(name, links, exact=False):
        global _uncertain
        try: info = os.stat(name, dir_fd=_root, follow_symlinks=False)
        except BaseException:
            _uncertain = True
            raise
        if (not stat.S_ISREG(info.st_mode) or info.st_nlink != links
                or _sig(info)[:2] != _marker_stamp[:2] or info.st_size != len(marker)
                or info.st_mode != _marker_stamp[2] or exact and _sig(info) != _marker_stamp):
            _uncertain = True
            raise ValueError('marker_identity')
    _root_check()
    _marker_check('sdk-session.pending', 1, exact=True)
    try: os.link('sdk-session.pending', 'sdk-session', src_dir_fd=_root, dst_dir_fd=_root, follow_symlinks=False)
    except BaseException:
        _uncertain = True
        raise
    _marker_check('sdk-session.pending', 2)
    _marker_check('sdk-session', 2)
    _root_check()
    _marker_check('sdk-session.pending', 2)
    _marker_check('sdk-session', 2)
    try: os.unlink('sdk-session.pending', dir_fd=_root)
    except BaseException:
        _uncertain = True
        raise
    _marker_check('sdk-session', 1)
    try: os.stat('sdk-session.pending', dir_fd=_root, follow_symlinks=False)
    except FileNotFoundError: pass
    else:
        _uncertain = True
        raise ValueError('marker_reappearance')
    _root_check()
    # Final published session baseline, not its pre-link ctime/nlink stamp.
    session = _read('sdk-session', len(marker), hashlib.sha256(marker).hexdigest(), 32)
    if session != marker.decode('ascii'): raise ValueError('session')
    _transport_directory = _sig(os.fstat(_root))
    fixed = set((*_names, 'request.json', 'sdk-session'))
    scan = os.scandir(_root)
    try:
        observed = set()
        for item in scan:
            _root_check()
            if item.name not in fixed or item.name in observed: raise ValueError('transport_catalog')
            observed.add(item.name)
        if observed != fixed: raise ValueError('transport_catalog')
    finally:
        try: scan.close()
        except BaseException:
            _uncertain = True
            raise
    for name in fixed:
        if _sig(os.stat(name, dir_fd=_root, follow_symlinks=False)) != _capture_records[name][0]:
            raise ValueError('transport_changed')
    if _sig(os.fstat(_root)) != _transport_directory: raise ValueError('transport_changed')
    modules = {}
    for filename in _names:
        _root_check()
        name = filename[:-3]
        module = types.ModuleType('asg_snapshot_' + name)
        module.__file__ = '<asg-snapshot:' + name + '>'
        sys.modules[module.__name__] = module
        code = compile(sources[filename], module.__file__, 'exec', dont_inherit=True)
        _check()
        exec(code, module.__dict__)
        modules[name] = module
        if name == 'prepare_self_candidate':
            _candidate[0] = module
            if _stopped[0]: module.request_stop(None, None)
        _root_check()
    _producer = _make_transport()
    _check()
    _code = modules['imported_linked_dart_diagnostics'].run_sdk_review_snapshot(
        request, modules, deadline=_deadline, _transport=_producer)
except BaseException:
    _failed = True
finally:
    for fd in tuple(_fds):
        try: _close(fd)
        except BaseException: _uncertain = True
if _uncertain:
    _code = 2
    sys.stderr.write('Linked SDK bootstrap cleanup uncertain.\n')
elif _failed:
    sys.stderr.write('Linked SDK bootstrap unavailable.\n')
raise SystemExit(_code)
''';
