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
    global _uncertain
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
        _root_check()
        return text
    finally: _close(fd)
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
    _close(_root)
    _check()
    _code = modules['imported_linked_dart_diagnostics'].run_sdk_review_snapshot(
        request, modules, deadline=_deadline)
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
