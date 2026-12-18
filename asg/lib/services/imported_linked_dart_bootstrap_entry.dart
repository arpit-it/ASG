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
_marker_output = None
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
    global _uncertain, _marker_output
    marker_create = name == 'sdk-session.pending' and flags & os.O_CREAT and flags & os.O_EXCL
    if marker_create and _marker_output is not None: raise ValueError('marker_repeated')
    try:
        fd = os.open(name, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=parent)
        if marker_create:
            # Record exclusive native return BEFORE its first fallible fstat.
            _marker_output = dict(fd=fd, identity=None, written=0, verified=0,
                stamp=None, owner=None, synced=False, closed=False, unknown=False,
                link_attempted=False, linked=False, unlink_attempted=False, unlinked=False,
                published=False, published_stamp=None)
        try: acquired = _acquire(fd)
        except BaseException:
            if marker_create: _marker_output['unknown'] = True
            raise
        if marker_create: _marker_output['identity'] = _fds[fd]
        return acquired
    except OSError:
        if flags & os.O_CREAT: _uncertain = True
        raise
def _close(fd):
    global _uncertain, _root
    if fd not in _fds:
        _uncertain = True
        raise ValueError('cleanup_uncertain')
    expected = _fds.pop(fd)
    # Remove active ownership BEFORE the close attempt. Even the same inode can
    # be reopened into this integer before our post-close check runs.
    _quarantined[fd] = expected
    if fd == _root: _root = None
    try:
        if expected is None or _sig(os.fstat(fd))[:2] != expected:
            raise ValueError('cleanup_uncertain')
        try: os.close(fd)
        except OSError: _uncertain = True
        try: os.fstat(fd)
        except OSError as error:
            if error.errno == errno.EBADF:
                _quarantined.pop(fd, None)
                if _uncertain: raise ValueError('cleanup_uncertain')
                return
        raise ValueError('cleanup_uncertain')
    except BaseException:
        _uncertain = True
        raise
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
        # Quarantine BEFORE attempting close. A same-inode reopen into the
        # same integer is still a different lifetime and can never be retried.
        _quarantined[fd] = original_id
        _fds.pop(fd, None); state['fd'] = _root = None
        state['done'] = True
        try:
            if _sig(os.fstat(fd))[:2] != original_id:
                raise ValueError('cleanup_uncertain')
            try: os.close(fd)
            except OSError: unknown(owner)
            try: os.fstat(fd)
            except OSError as error:
                if error.errno == errno.EBADF:
                    _quarantined.pop(fd, None)
                    if state['unknown']: raise ValueError('cleanup_uncertain')
                    return
            raise ValueError('cleanup_uncertain')
        except BaseException:
            unknown(owner)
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
        # One attempt only: a lost close acknowledgement is sticky unknown,
        # never permission to retry a possibly retired/reused resource.
        try: scan.close()
        except BaseException: _uncertain = True
        if _uncertain: raise ValueError('cleanup_uncertain')
    _check()  # Stop during inventory retirement precedes session/file mutation.
    os.umask(0o077)
    os.setsid()
    _root = _open(root, os.O_RDONLY | os.O_DIRECTORY)
    _root_check()
    request = _read('request.json', _context['request_byte_length'], _context['request_sha256'], 65536)
    sources = {name: _read(name, row['byte_length'], row['sha256'], 1048576)
               for name, row in zip(_names, rows)}
    _root_check()
    # Markers are anchored to the original held root, after ALL trusted capture.
    fd = _open('sdk-session.pending', os.O_RDWR | os.O_CREAT | os.O_EXCL, _root)
    try:
        marker = str(os.getpid()).encode('ascii')
        if not 0 < len(marker) <= 32: raise ValueError('marker')
        info = os.fstat(fd)
        if (info.st_mode != stat.S_IFREG | 0o600 or info.st_nlink != 1 or info.st_size != 0
                or info.st_uid != os.geteuid()
                or _sig(info)[:2] != _marker_output['identity']): raise ValueError('marker')
        _marker_output['owner'] = (info.st_uid, info.st_gid)
        stamp = _sig(info)
        _marker_output['stamp'] = stamp
        def verify_prefix(expected, prefix):
            _root_check()
            held = os.fstat(fd)
            named = os.stat('sdk-session.pending', dir_fd=_root, follow_symlinks=False)
            if (_sig(held) != expected or _sig(named) != expected
                    or (held.st_uid, held.st_gid) != _marker_output['owner']
                    or (named.st_uid, named.st_gid) != _marker_output['owner']):
                raise ValueError('marker_identity')
            if os.pread(fd, len(prefix) + 1, 0) != prefix: raise ValueError('marker_prefix')
            held = os.fstat(fd)
            named = os.stat('sdk-session.pending', dir_fd=_root, follow_symlinks=False)
            if (_sig(held) != expected or _sig(named) != expected
                    or (held.st_uid, held.st_gid) != _marker_output['owner']
                    or (named.st_uid, named.st_gid) != _marker_output['owner']):
                raise ValueError('marker_identity')
            _check()
        offset = 0
        while offset < len(marker):
            verify_prefix(stamp, marker[:offset])
            _marker_output['stamp'] = None  # In-flight/ambiguous write is not a new baseline.
            count = os.write(fd, marker[offset:])
            if not 0 < count <= len(marker) - offset: raise ValueError('marker')
            offset += count
            _marker_output['written'] = offset  # Retain acknowledged progress BEFORE checks/Stop.
            info = os.fstat(fd)
            if (_sig(info)[:2] != _marker_output['identity'] or info.st_mode != stamp[2]
                    or info.st_nlink != 1 or info.st_size != offset
                    or (info.st_uid, info.st_gid) != _marker_output['owner']): raise ValueError('marker_identity')
            observed = _sig(info)  # Controlled output transition, never an input baseline.
            verify_prefix(observed, marker[:offset])
            stamp = observed
            _marker_output['stamp'] = stamp
            _marker_output['verified'] = offset
        verify_prefix(stamp, marker)
        os.fsync(fd)
        _marker_output['synced'] = True  # Native acknowledgement, not inferred durability.
        verify_prefix(stamp, marker)
        _marker_stamp = stamp
    except BaseException:
        _marker_output['unknown'] = True
        raise
    finally:
        try: _close(fd)
        except BaseException:
            _marker_output['unknown'] = True
            raise
        else: _marker_output['closed'] = True
    def _marker_check(name, links, exact=False):
        global _uncertain
        try: info = os.stat(name, dir_fd=_root, follow_symlinks=False)
        except BaseException:
            _uncertain = True
            raise
        if (not stat.S_ISREG(info.st_mode) or info.st_nlink != links
                or _sig(info)[:2] != _marker_stamp[:2] or info.st_size != len(marker)
                or info.st_mode != _marker_stamp[2]
                or (info.st_uid, info.st_gid) != _marker_output['owner']
                or exact and _sig(info) != _marker_stamp):
            _uncertain = True
            raise ValueError('marker_identity')
    _root_check()
    _marker_check('sdk-session.pending', 1, exact=True)
    _check()  # Last identity observation must not carry a prior Stop into link.
    _marker_output['link_attempted'] = True
    try: os.link('sdk-session.pending', 'sdk-session', src_dir_fd=_root, dst_dir_fd=_root, follow_symlinks=False)
    except BaseException:
        _uncertain = True
        raise
    _marker_output['linked'] = True  # Native return, BEFORE fallible identity checks.
    _marker_check('sdk-session.pending', 2)
    _marker_check('sdk-session', 2)
    _root_check()
    _marker_check('sdk-session.pending', 2)
    _marker_check('sdk-session', 2)
    _check()  # Retain both known marker names after a pre-unlink Stop.
    _marker_output['unlink_attempted'] = True
    try: os.unlink('sdk-session.pending', dir_fd=_root)
    except BaseException:
        _uncertain = True
        raise
    _marker_output['unlinked'] = True  # Never infer this from a missing pathname.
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
    _check()
    _marker_output['published_stamp'] = _capture_records['sdk-session'][0]
    _marker_output['published'] = True  # Six-entry/source-closure fact, not live consent.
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
    if _marker_output is not None: _marker_output['unknown'] = True
    _code = 2
    sys.stderr.write('Linked SDK bootstrap cleanup uncertain.\n')
elif _failed:
    sys.stderr.write('Linked SDK bootstrap unavailable.\n')
raise SystemExit(_code)
''';

/// Dedicated v2 inherited-parent preflight only. It imports no captured helpers,
/// exposes private marker preparation/publication without execution grants.
/// Keep the legacy v1 entry's raw-v2 refusal intact until private producer wiring.
const importedLinkedDartWorkspaceBootstrapPreflight =
    '_publication_probe=False\n_snapshot_precheck=False\n$_importedLinkedDartWorkspaceProgram';

/// Fixed metadata-only publication probe. The native purpose remains unadmitted.
const importedLinkedDartWorkspacePublicationProbe =
    '_publication_probe=True\n_snapshot_precheck=False\n$_importedLinkedDartWorkspaceProgram';

/// Fixed captured-helper parser precheck; native dispatch needs original-purpose admission;
/// parsing supplied diagnostic labels never adopts an SDK or execution grant.
const importedLinkedDartWorkspaceSnapshotPrecheck =
    '_publication_probe=True\n_snapshot_precheck=True\n$_importedLinkedDartWorkspaceProgram';

/// Fixed ownership-only preflight; native dispatch requires original-purpose admission.
/// It reads matching copies and settles borrowed parents; never reads SDK payload.
const importedLinkedDartWorkspaceOwnershipPrecheck =
    '_ownership_precheck=True\n$importedLinkedDartWorkspaceSnapshotPrecheck';

/// Fixed readonly SDK review; distinct from ownership-only preflight.
/// Native result parsing and original-purpose admission remain required.
const importedLinkedDartWorkspaceSdkReview =
    '_sdk_review=True\n$importedLinkedDartWorkspaceSnapshotPrecheck';

/// Fixed v3 input-only preflight requiring original native-stage admission.
/// Captures only sealed app/request data, never imports or executes captured source.
const _originalParentCapturePrefix =
    r'''import os,sys,stat,json,hashlib,time,signal,errno,types,re
_started=time.monotonic();_deadline=_started+5
_stopped=False;_uncertain=False;_fds={};_original={};_captured={};_sources={};_code=2
def _stop(*args):
 global _stopped
 _stopped=True
signal.signal(signal.SIGTERM,_stop);signal.signal(signal.SIGINT,_stop)
def _check():
 if _stopped or _uncertain or time.monotonic()>=_deadline:raise ValueError('inactive')
def _unique(pairs):
 value={}
 for key,item in pairs:
  if key in value:raise ValueError('duplicate')
  value[key]=item
 return value
def _sig(i):return (i.st_dev,i.st_ino,i.st_mode,i.st_nlink,i.st_size,i.st_mtime_ns,i.st_ctime_ns,i.st_uid,i.st_gid)
def _path(fd):
 raw=fcntl.fcntl(fd,getattr(fcntl,'F_GETPATH',50),b'\0'*1024)
 if b'\0' not in raw:raise ValueError('path')
 return raw.split(b'\0',1)[0].decode('utf-8')
def _retire(fd):
 global _uncertain
 expected=_fds.pop(fd)
 try:
  if expected is None or _sig(os.fstat(fd))[:2]!=expected:raise ValueError('closure')
  os.close(fd)
  try:os.fstat(fd)
  except OSError as error:
   if error.errno==errno.EBADF:return
  raise ValueError('closure')
 except BaseException:_uncertain=True;raise
def _catalog(fd,want):
 global _uncertain
 _check();scan=os.scandir(fd)
 try:
  seen=set()
  for entry in scan:
   _check()
   if len(seen)>=len(want) or entry.name not in want or entry.name in seen:raise ValueError('catalog')
   seen.add(entry.name)
  if seen!=want:raise ValueError('catalog')
 finally:
  try:scan.close()
  except BaseException:_uncertain=True;raise
 _check()
def _parents():
 _check()
 for fd,name in ((90,'root'),(91,'workspace_root'),(92,'staging_root')):
  if _sig(os.fstat(fd))!=_original[fd] or _path(fd)!=c[name] or os.get_inheritable(fd):raise ValueError('parent_changed')
 if _sig(os.stat(_stage_name,dir_fd=91,follow_symlinks=False))!=_original[92]:raise ValueError('stage_entry')
 for name,stamp in _captured.items():
  if _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=stamp:raise ValueError('source_changed')
 _check()
def _verify():
 _parents();_catalog(90,set(_names)|{'request.json'});_catalog(91,{_stage_name});_catalog(92,set());_parents()
def _capture(name,length,digest):
 global _uncertain
 _verify();before=os.stat(name,dir_fd=90,follow_symlinks=False)
 if (not stat.S_ISREG(before.st_mode) or before.st_nlink!=1 or before.st_mode&0o077
     or before.st_uid!=os.geteuid() or before.st_size!=length):raise ValueError('source')
 fd=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC,dir_fd=90)
 if type(fd) is not int or fd<3 or fd in _fds:_uncertain=True;raise ValueError('descriptor')
 _fds[fd]=None
 try:
  info=os.fstat(fd);_fds[fd]=(info.st_dev,info.st_ino)
  if _sig(info)!=_sig(before) or os.get_inheritable(fd):raise ValueError('source_changed')
  body=bytearray()
  while len(body)<=length:
   _parents();block=os.read(fd,min(16384,length+1-len(body)))
   if not block:break
   body.extend(block)
  if (len(body)!=length or hashlib.sha256(body).hexdigest()!=digest
      or _sig(os.fstat(fd))!=_sig(before)
      or _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=_sig(before)):raise ValueError('source_changed')
  text=body.decode('utf-8')
 finally:_retire(fd)
 _captured[name]=_sig(before);_sources[name]=text;_verify()
try:
 if sys.platform!='darwin' or len(sys.argv)!=2:raise ValueError('arguments')
 import fcntl
 raw=sys.argv[1]
 if type(raw) is not str or len(raw.encode('utf-8'))>8192:raise ValueError('context')
 c=json.loads(raw,object_pairs_hook=_unique)
 keys=('version','scope','root','device','inode','nonce','request_sha256','request_byte_length','assets','budget_ms','workspace_root','workspace_device','workspace_inode','staging_root','staging_device','staging_inode')
 if (type(c) is not dict or tuple(c)!=keys or json.dumps(c,ensure_ascii=False,separators=(',',':'))!=raw
     or type(c['version']) is not int):raise ValueError('context')
''';
const _legacyParentPurpose = r''' _source_only_mode=globals().get('_staging_source_only_diagnostics',False)
 if type(_source_only_mode) is not bool:raise ValueError('fixed_purpose')
 if (c['version'],c['scope'])!=((4,'imported-linked-dart-source-only-staging-launch') if _source_only_mode else (3,'imported-linked-dart-staging-launch')):raise ValueError('context')
''';
const _originalParentCaptureBody = r''' for name in ('device','inode','workspace_device','workspace_inode','staging_device','staging_inode','request_byte_length','budget_ms'):
  if type(c[name]) is not int:raise ValueError('context')
 if (min(c['device'],c['workspace_device'],c['staging_device'])<0 or min(c['inode'],c['workspace_inode'],c['staging_inode'])<=0
     or c['staging_device']!=c['workspace_device'] or not 0<=c['request_byte_length']<=65536
     or not 0<c['budget_ms']<=30000):raise ValueError('context')
 if (type(c['nonce']) is not str or len(c['nonce'])!=32 or any(ch not in '0123456789abcdef' for ch in c['nonce']) or c['nonce']=='0'*32
     or type(c['request_sha256']) is not str or len(c['request_sha256'])!=64 or any(ch not in '0123456789abcdef' for ch in c['request_sha256'])):raise ValueError('context')
 for name in ('root','workspace_root','staging_root'):
  value=c[name]
  if (type(value) is not str or not value.startswith('/') or value=='/' or '\0' in value
      or len(value.encode('utf-8'))>1023 or any(part in ('','.','..') for part in value.split('/')[1:])):raise ValueError('path')
 if (re.fullmatch(r'transport-[A-Za-z0-9]{6,64}',os.path.basename(c['root'])) is None
     or re.fullmatch(r'workspace-parent-[A-Za-z0-9]{6,64}',os.path.basename(c['workspace_root'])) is None):raise ValueError('path')
 _stage_name='stage-parent-'+c['nonce']
 if (c['root']==c['workspace_root'] or os.path.dirname(c['root'])!=os.path.dirname(c['workspace_root'])
     or c['staging_root']!=c['workspace_root']+'/'+_stage_name):raise ValueError('parents')
 identities=[(c['device'],c['inode']),(c['workspace_device'],c['workspace_inode']),(c['staging_device'],c['staging_inode'])]
 if len(set(identities))!=3:raise ValueError('parents')
 _names=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py')
 if type(c['assets']) is not list or len(c['assets'])!=4:raise ValueError('assets')
 for name,row in zip(_names,c['assets']):
  if (type(row) is not dict or tuple(row)!=('name','byte_length','sha256') or row['name']!=name
      or type(row['byte_length']) is not int or not 0<row['byte_length']<=1048576
      or type(row['sha256']) is not str or len(row['sha256'])!=64 or any(ch not in '0123456789abcdef' for ch in row['sha256'])):raise ValueError('assets')
 if sum(row['byte_length'] for row in c['assets'])>4194304:raise ValueError('assets')
 _deadline=min(_deadline,_started+c['budget_ms']/1000);_check()
 if os.getpid()<=1 or os.getpgrp()!=os.getpid():raise ValueError('group')
 os.umask(0o077)
 for fd,identity in zip((90,91,92),identities):
  _fds[fd]=None
  info=os.fstat(fd);_fds[fd]=(info.st_dev,info.st_ino)
  if (not stat.S_ISDIR(info.st_mode) or info.st_mode&0o077 or info.st_uid!=os.geteuid()
      or _fds[fd]!=identity):raise ValueError('parent')
  _original[fd]=_sig(info);os.set_inheritable(fd,False)
 _original=types.MappingProxyType(_original);_verify()
 _capture('request.json',c['request_byte_length'],c['request_sha256'])
 for row in c['assets']:_capture(row['name'],row['byte_length'],row['sha256'])
 _captured=types.MappingProxyType(_captured);_sources=types.MappingProxyType(_sources);_verify()
''';
const _legacyParentReply = r''' reply=json.dumps(dict(version=1,scope='asg-linked-staging-parent-preflight',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5),separators=(',',':'))+'\n'
''';
const _originalParentCaptureTail =
    r''' if len(reply.encode('utf-8'))>2048:raise ValueError('response')
''';
const _importedLinkedDartStagingCapture =
    '$_originalParentCapturePrefix$_legacyParentPurpose$_originalParentCaptureBody$_legacyParentReply$_originalParentCaptureTail';
const _jointParentPurpose = r''' _source_only_mode=True
 if (c['version'],c['scope'])!=(5,'imported-joint-dart-source-only-staging-launch'):raise ValueError('context')
''';
const _jointParentReply = r''' reply=json.dumps(dict(version=1,scope='asg-joint-original-parent-preflight',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5),separators=(',',':'))+'\n'
''';

const _importedLinkedDartStagingPreflightFinish =
    r''' _check();sys.stdout.write(reply);sys.stdout.flush();_verify();_code=0
''';

const _importedLinkedDartStagingDrain = r'''except BaseException:_code=2
finally:
 for fd in reversed(tuple(_fds)):
  try:_retire(fd)
  except BaseException:_code=2
 if _uncertain or _stopped:_code=2
if _code:sys.stderr.write('Linked staging preflight unavailable.\n')
sys.exit(_code)
''';

const importedLinkedDartStagingBootstrapPreflight =
    '$_importedLinkedDartStagingCapture$_importedLinkedDartStagingPreflightFinish$_importedLinkedDartStagingDrain';

// A separately selected current-consent scope; labels never grant execution.
const importedLinkedDartSourceOnlyStagingPreflight =
    '_staging_source_only_diagnostics=True\n$importedLinkedDartStagingBootstrapPreflight';

// Fixed staging/SDK-tool purposes; original native release is mandatory.
const _importedLinkedDartStagingPrepareFinish =
    r''' _input_mode=globals().get('_staging_analyzer_inputs',False)
 _publisher_mode=globals().get('_staging_publisher_review',False)
 _handshake_mode=globals().get('_staging_analyzer_handshake',False)
 _diagnostics_mode=globals().get('_staging_selected_file_diagnostics',False)
 if _source_only_mode and (not _diagnostics_mode or _input_mode or _publisher_mode or _handshake_mode):raise ValueError('fixed_source_only_purpose')
 if any(type(value) is not bool for value in (_input_mode,_publisher_mode,_handshake_mode,_diagnostics_mode)) or sum((_input_mode,_publisher_mode,_handshake_mode,_diagnostics_mode))>1:raise ValueError('fixed_purpose')
 _deadline=min(_started+c['budget_ms']/1000,_started+30);_check()
 _epochs=tuple(_fds[fd] for fd in (90,91,92));_released=False
 _stage_candidate=None
 def _stage_stop(*args):
  _stop(*args)
  if _stage_candidate is not None:_stage_candidate.request_stop(None,None)
 signal.signal(signal.SIGTERM,_stage_stop);signal.signal(signal.SIGINT,_stage_stop)
 _check();sys.stdout.write(reply);sys.stdout.flush();_verify()
 import select
 if not stat.S_ISFIFO(os.fstat(0).st_mode):raise ValueError('release_pipe')
 expected=json.dumps(dict(version=1,scope='asg-linked-staging-parent-release',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),action='source-only-diagnostics-and-retire' if _source_only_mode else 'selected-file-diagnostics-and-retire' if _diagnostics_mode else 'analyzer-handshake-and-retire' if _handshake_mode else 'review-publishers-and-retire' if _publisher_mode else 'stage-analyzer-inputs-and-retire' if _input_mode else 'stage-and-retire'),separators=(',',':')).encode('utf-8')+b'\n'
 packet=bytearray()
 while len(packet)<len(expected):
  _verify();ready=select.select([0],[],[],min(.05,max(0,_deadline-time.monotonic())))[0];_check()
  if not ready:continue
  try:block=os.read(0,1025-len(packet))
  except BlockingIOError:continue
  if not block:raise ValueError('release_eof')
  packet.extend(block)
  if len(packet)>1024 or packet!=expected[:len(packet)]:raise ValueError('release_binding')
 _verify();_released=True
 files=_names;names=tuple(name[:-3] for name in files);missing=object()
 previous={name:sys.modules.get('asg_staging_'+name,missing) for name in names};modules={}
 try:
  for filename,name in zip(files,names):
   _verify();module=types.ModuleType('asg_staging_'+name);module.__file__='<asg-staging:'+name+'>'
   sys.modules[module.__name__]=module
   compiled=compile(_sources[filename],module.__file__,'exec',dont_inherit=True)
   _verify();exec(compiled,module.__dict__);modules[name]=module
   if name=='prepare_self_candidate':
    _stage_candidate=module
    if _stopped:module.request_stop(None,None)
   _verify()
  diagnostic,comparison,reader,candidate=(modules[name] for name in names)
  snapshot=(diagnostic,comparison,reader,candidate,_sources['request.json'])
  data,reviewed,compared,sdk_labels=diagnostic.diagnostics_request(snapshot[4],comparison,reader)
  if data['version']!=(1 if _source_only_mode else 2):raise ValueError('staging_profile')
  state=dict(sdk_attempted=False,sdk_invalidated=False,sdk_adopt_attempted=False,grant_attempted=False)
  def revoke():state['sdk_invalidated']=True
  def entries():
   if not _released or state['sdk_invalidated']:raise ValueError('staging_revoked')
   for fd,epoch in zip((90,91,92),_epochs):
    if _fds.get(fd) is not epoch:revoke();raise ValueError('staging_epoch')
   for fd,name in ((90,'root'),(91,'workspace_root'),(92,'staging_root')):
    stamp=_sig(os.fstat(fd))
    if (_path(fd)!=c[name] or os.get_inheritable(fd)
        or (fd!=92 and stamp!=_original[fd])
        or (fd==92 and tuple(stamp[i] for i in (0,1,2,7,8))!=tuple(_original[fd][i] for i in (0,1,2,7,8)))):
     revoke();raise ValueError('staging_parent')
   stamp=_sig(os.stat(_stage_name,dir_fd=91,follow_symlinks=False))
   if tuple(stamp[i] for i in (0,1,2,7,8))!=tuple(_original[92][i] for i in (0,1,2,7,8)):
    revoke();raise ValueError('staging_entry')
   for name,stamp in _captured.items():
    if _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=stamp:raise ValueError('staging_source')
   for fd,epoch in zip((90,91,92),_epochs):
    if _fds.get(fd) is not epoch:revoke();raise ValueError('staging_epoch')
  def fence():_check();entries();_check()
  class Producer:
   def verify_staging_entries(self):entries()
   def verify_staging_inputs(self):
    fence();_catalog(90,set(files)|{'request.json'});_catalog(91,{_stage_name});fence()
   def bind_staging_owner(self,owner,supplied,supplied_candidate,supplied_comparison,supplied_reader):
    if state['sdk_attempted']:revoke();raise ValueError('staging_repeated')
    state['sdk_attempted']=True
    fence()
    if (supplied!=snapshot[4] or supplied_candidate is not candidate or supplied_comparison is not comparison
        or supplied_reader is not reader or owner.candidate is not candidate
        or comparison.canonical(owner.intent)!=comparison.canonical(compared)):
     revoke();raise ValueError('staging_binding')
    owner._validate_sdk_request(data['sdk_review_request'],candidate,comparison,reader)
    owner.deadline=min(owner.deadline,_deadline);owner.check();fence();state['sdk_owner']=owner
   def adopt_staging_owner(self,owner):
    return diagnostic._adopt_captured_sdk_parents(state,owner,(90,92),fence,revoke)
   def create_staging_bootstrap(self,owner,sdk):
    if state['grant_attempted']:revoke();raise ValueError('staging_grant_repeated')
    state['grant_attempted']=True;fence()
    if (state.get('sdk_owner') is not owner or sdk.owner is not owner or sdk._sample is None
        or data['sdk_identity']!=diagnostic._sdk_identity_json(sdk._sample,sdk.root,reader)):
     revoke();raise ValueError('staging_grant_binding')
    parents=state['sdk_parents'];epochs=state['sdk_parent_epochs']
    if any(owner._sdk_parent_epochs.get(fd) is not epoch for fd,epoch in zip(parents,epochs)):
     revoke();raise ValueError('staging_grant_epoch')
    grant=diagnostic.OwnedJobBootstrapGrant(owner,held_fd=parents[1],path=c['staging_root'],expected_identity=_original[92][:2])
    fence();return grant
   def finish_staging_owner(self,owner):
    diagnostic._finish_captured_sdk_parents(state,owner,revoke)
  facts=(diagnostic._stage_source_only_workspace(Producer(),snapshot,_deadline) if _source_only_mode else diagnostic._stage_captured_workspace(Producer(),snapshot,_deadline,analyzer_inputs=_input_mode,publisher_review=_publisher_mode,handshake=_handshake_mode,selected_file=_diagnostics_mode))
  fence();_catalog(92,set());fence()
  if not state.get('sdk_finished'):raise ValueError('staging_unfinished')
  fields=dict(version=1,scope='asg-linked-staging-handshake-result' if _handshake_mode else 'asg-linked-staging-publisher-result' if _publisher_mode else 'asg-linked-staging-analyzer-input-result' if _input_mode else 'asg-linked-staging-parent-result',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],staged=facts['staged'],retired=facts['retired'],source_files=facts['source_files'],source_bytes=facts['source_bytes'])
  if _input_mode:
   if (facts.get('analyzer_inputs') is not True or facts.get('work_files')!=2
       or type(facts.get('work_bytes')) is not int or not 0<facts['work_bytes']<=16384):raise ValueError('fixed_input_result')
   fields.update(analyzer_inputs=True,work_files=2)
  if _publisher_mode:
   if facts.get('publisher_checked') is not True or facts.get('components')!=2:raise ValueError('fixed_publisher_result')
   fields.update(publisher_checked=True,components=2)
  if _handshake_mode:
   if facts.get('publisher_checked') is not True or type(facts.get('components')) is not int or facts['components']!=2 or facts.get('protocol_version')!='1.40.1' or facts.get('shutdown_completed') is not True:raise ValueError('fixed_handshake_result')
   fields.update(publisher_checked=True,components=2,protocol_version='1.40.1',shutdown_completed=True)
  if _diagnostics_mode:
   if facts.get('publisher_checked') is not True or type(facts.get('components')) is not int or facts['components']!=2 or facts.get('protocol_version')!='1.40.1' or facts.get('shutdown_completed') is not True or facts.get('selected_file_only') is not True:raise ValueError('fixed_diagnostics_result')
   data,reviewed,compared,_=diagnostic.diagnostics_request(snapshot[4],snapshot[1],snapshot[2])
   rows=facts['findings']
   record=diagnostic.diagnostics_binding(data,reviewed,compared,c['request_sha256'])
   record.update(status='incomplete' if any(row['code'].startswith('uri_') for row in rows) else 'issues' if rows else 'clean',reason=None,protocol_version='1.40.1',diagnostics=rows,source_verified=False,project_verified=False,mutation_authorized=False,execution_authorized=False,recorded_at=snapshot[2].timestamp())
   if len(snapshot[2].canonical(record).encode('utf-8'))>32768:raise ValueError('diagnostics_record_limit')
   fields=dict(version=1,scope='asg-linked-source-only-diagnostics-result' if _source_only_mode else 'asg-linked-staging-diagnostics-result',child_pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],staged=facts['staged'],retired=facts['retired'],source_files=facts['source_files'],source_bytes=facts['source_bytes'],publisher_checked=True,components=2,shutdown_completed=True,result=record)
  result=(snapshot[2].canonical(fields) if _diagnostics_mode else json.dumps(fields,separators=(',',':')))+'\n'
  if len(result.encode('utf-8'))>(34816 if _diagnostics_mode else 2048):raise ValueError('staging_result')
  fence();sys.stdout.write(result);sys.stdout.flush();fence();_code=0
 finally:
  _stage_candidate=None
  for name in names:
   key='asg_staging_'+name
   if name in modules and sys.modules.get(key) is not modules[name]:_uncertain=True
   if previous[name] is missing:sys.modules.pop(key,None)
   else:sys.modules[key]=previous[name]
''';

const importedLinkedDartStagingWorkspacePrepare =
    '$_importedLinkedDartStagingCapture$_importedLinkedDartStagingPrepareFinish$_importedLinkedDartStagingDrain';

// App-selected data preparation only; no request/history flag selects this purpose.
const importedLinkedDartStagingAnalyzerInputs =
    '_staging_analyzer_inputs=True\n$importedLinkedDartStagingWorkspacePrepare';

// Original native selection only; these OS checks never execute SDK code.
const importedLinkedDartStagingPublisherReview =
    '_staging_publisher_review=True\n$importedLinkedDartStagingWorkspacePrepare';

// Original owner only: fixed sandboxed SDK version/shutdown, never project code.
const importedLinkedDartStagingAnalyzerHandshake =
    '_staging_analyzer_handshake=True\n$importedLinkedDartStagingWorkspacePrepare';

// Original selected-file analysis only; public dispatch remains unadmitted.
const importedLinkedDartStagingSelectedFileDiagnostics =
    '_staging_selected_file_diagnostics=True\n$importedLinkedDartStagingWorkspacePrepare';

// Current source-only consent; original native purpose/release remain mandatory.
const importedLinkedDartSourceOnlyDiagnostics =
    '_staging_source_only_diagnostics=True\n_staging_selected_file_diagnostics=True\n$importedLinkedDartStagingWorkspacePrepare';

// Notes for the bounded fixed workspace program (outside its native argument).
// Supplied-data envelope/selected-source gate only. Full comparison, SDK
// geometry and physical ownership validation remain mandatory downstream.
// No imported helper is evaluated to interpret these captured bytes.
// Do not freeze a damaged active ledger as new ownership just because the
// current descriptor metadata still matches the original physical parents.
// Physical metadata cannot restore retired/replaced ownership. Fence the
// original active ledger BEFORE any descriptor operation, including after
// callbacks that might retire and reuse the same integer/inode.
// Consume the origin claim before any fallible validation/allocation. Only
// this closure can build the producer; labels or a copied constructor cannot.
// APFS counts regular directory entries in st_nlink; other admitted
// directory profiles keep it unchanged. Learn only this acknowledged,
// exclusive one-name OUTPUT transition, never a caller/history label.
// Additional bounded-program notes, retained outside the native argument.
// Canonical supplied labels, NOT verified SDK identity.
// Immutable scope facts, never a grant.
// Consume before any fallible input/lifetime observation.
// Opaque current-origin claim, NOT an SDK/cleanup grant.
// Parsing shares the same deadline/current input lifetime.
// Retain the attempt before the fallible native call.
// Unknown native return is never adopted from a pathname.
// Native return retained BEFORE first witness/Stop callback.
// An ambiguous write cannot advance the output witness.
// Native acknowledgement BEFORE fallible checks/Stop.
// Acknowledged once; never inferred or retried.
// Positive one-attempt native close + EBADF only.
// Controlled OUTPUT transition; original INPUT tuple stays unchanged.
// Freeze private proof separately from historical labels.
// Historical creation fact, not live consent.
// Consume before fallible observations.
// Only the acknowledged planned catalog is admitted.
// Positive read-source closure precedes any next mutation/freeze.
// Acknowledgement BEFORE Stop/identity observations.
// Physical six-entry/source-closure fact, not a grant.
// Consume before fallible lifetime/serialization checks.
// Observed metadata only; not creator/cleanup/SDK authority.
// Reserve before module construction/compile callbacks.
// Original inherited slot retained BEFORE first fallible fstat.
// Descriptor flag only; no parent pipe-state mutation.
// App-constant purpose prefix only; never a request/history selector.
// Revoke BEFORE any descriptor retirement/callback.
const _importedLinkedDartWorkspaceProgram = r'''import signal,time
_started=time.monotonic();_deadline=_started+5
_stopped=False;_uncertain=False;_fds={};_original={};_quarantined={}
_snapshot_candidate=None;_snapshot_attempted=False;_snapshot_invalidated=False;_snapshot_prechecked=False
def _stop(*args):
 global _stopped
 _stopped=True
 if _snapshot_candidate is not None:_snapshot_candidate.request_stop(*args)
signal.signal(signal.SIGTERM,_stop)
import os,sys,json,stat,fcntl,errno,re,hashlib,types,select
_captured={};_sources={};_release_used=False;_release_accepted=False
_origin_epoch=object();_origin_created=False;_origin=None;_session_producer=None;_session_output=None;_session_publication=None
def _check():
 if _stopped or _uncertain or time.monotonic()>=_deadline:raise ValueError('inactive')
def _unique(pairs):
 result={}
 for key,value in pairs:
  if key in result:raise ValueError('duplicate')
  result[key]=value
 return result
def _sig(i):
 return (i.st_dev,i.st_ino,i.st_mode,i.st_nlink,i.st_size,i.st_mtime_ns,i.st_ctime_ns,i.st_uid,i.st_gid)
def _path(fd):
 raw=fcntl.fcntl(fd,getattr(fcntl,'F_GETPATH',50),b'\0'*1024)
 if b'\0' not in raw:raise ValueError('path')
 return raw.split(b'\0',1)[0].decode('utf-8')
def _catalog(fd,expected):
 global _uncertain
 scan=os.scandir(fd)
 try:
  seen=set()
  for item in scan:
   _check()
   if len(seen)>=len(expected) or item.name not in expected or item.name in seen:raise ValueError('catalog')
   seen.add(item.name)
  if seen!=expected:raise ValueError('catalog')
 finally:
  try:scan.close()
  except BaseException:_uncertain=True;raise
 _check()
def _retire(fd):
 global _uncertain
 expected=_fds.pop(fd);_quarantined[fd]=expected
 try:
  if expected is None or _sig(os.fstat(fd))[:2]!=expected:raise ValueError('closure')
  os.close(fd)
  try:os.fstat(fd)
  except OSError as e:
   if e.errno==errno.EBADF:_quarantined.pop(fd,None);return
  raise ValueError('closure')
 except BaseException:_uncertain=True;raise
def _parents():
 _check()
 for fd,name in ((90,'root'),(91,'workspace_root')):
  if _sig(os.fstat(fd))!=_original[fd] or _path(fd)!=c[name] or os.get_inheritable(fd):raise ValueError('parent_changed')
 for name,record in _captured.items():
  if _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=record:raise ValueError('source_changed')
def _capture(name,length,digest):
 global _uncertain
 _verify()
 if len(_fds)!=2 or name not in ('request.json',*names):raise ValueError('capture')
 fd=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC,dir_fd=90)
 if type(fd) is not int or fd<3 or fd in _fds or fd in _quarantined:_uncertain=True;raise ValueError('descriptor')
 _fds[fd]=None
 try:
  info=os.fstat(fd);_fds[fd]=(info.st_dev,info.st_ino);original=_sig(info)
  if (info.st_mode!=stat.S_IFREG|0o400 or info.st_nlink!=1 or info.st_size!=length
      or info.st_uid!=os.geteuid() or os.get_inheritable(fd)):raise ValueError('source')
  def fence():
   _parents()
   if (_sig(os.fstat(fd))!=original or _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=original):raise ValueError('source_changed')
  fence();data=bytearray();remaining=length
  while remaining:
   fence();limit=min(65536,remaining);part=os.read(fd,limit)
   if not 0<len(part)<=limit:raise ValueError('source_read')
   data.extend(part);remaining-=len(part)
  fence()
  if os.read(fd,1):raise ValueError('source_eof')
  fence()
  if hashlib.sha256(data).hexdigest()!=digest:raise ValueError('source_digest')
  text=data.decode('utf-8')
 finally:_retire(fd)
 _check();_captured[name]=original;_sources[name]=text;_verify()
def _verify():
 _parents()
 _catalog(91,set())
 _catalog(90,set([r['name'] for r in c['assets']]+['request.json']))
 _parents()
def _release():
 global _release_used,_release_accepted
 if _release_used:raise ValueError('release_repeated')
 _release_used=True
 _verify()
 want=(json.dumps(dict(version=1,scope='asg-linked-workspace-source-release',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n').encode('utf-8')
 if not 0<len(want)<=1024:raise ValueError('release_limit')
 got=bytearray()
 while len(got)<len(want):
  _verify()
  ready=select.select([0],[],[],max(0,min(.02,_deadline-time.monotonic())))[0]
  _verify()
  if not ready:continue
  left=min(128,len(want)-len(got));part=os.read(0,left)
  _verify()
  if not 0<len(part)<=left:raise ValueError('release_eof')
  got.extend(part)
  if got!=want[:len(got)]:raise ValueError('release_changed')
 _verify()
 if got!=want or select.select([0],[],[],0)[0]:raise ValueError('release_changed')
 _verify();_release_accepted=True
def _support_scope():
 def decode(value,limit,keys=None):
  _check()
  if type(value) is not str or len(value.encode('utf-8'))>limit:raise ValueError('request_limit')
  result=json.loads(value,object_pairs_hook=_unique)
  if (type(result) is not dict or (keys is not None and tuple(result)!=keys)
      or json.dumps(result,ensure_ascii=False,separators=(',',':'))!=value):raise ValueError('request_canonical')
  _check();return result
 def label(value,length,nonzero=False):
  return type(value) is str and re.fullmatch('[a-f0-9]{%d}'%length,value) is not None and (not nonzero or value!='0'*length)
 def selection(value):
  if type(value) is not str or not 1<=len(value)<=512:return False
  parts=value.split('/')
  return (2<=len(parts)<=16 and parts[0] in ('lib','test') and parts[-1].endswith('.dart')
      and all(p not in ('.','..') and re.fullmatch('[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}',p,re.ASCII) is not None for p in parts))
 keys=('version','scope','diagnostics_profile','sdk_review_request','sdk_review_receipt_sha256','sdk_identity','replacement','run_id','support_manifest','source_verified','project_verified','mutation_authorized','execution_authorized')
 data=decode(_sources['request.json'],65536,keys)
 if (type(data['version']) is not int or data['version']!=2 or data['scope']!='imported-linked-dart-diagnostics-request'
     or data['diagnostics_profile']!='explicit-linked-captured-dart-support-v2'
     or not label(data['sdk_review_receipt_sha256'],64) or not label(data['run_id'],32,True)
     or any(data[k] is not False for k in ('source_verified','project_verified','mutation_authorized','execution_authorized'))
     or type(data['replacement']) is not str):raise ValueError('request_profile')
 reviewed=decode(data['sdk_review_request'],65536,('version','scope','diagnostics_profile','comparison_request','comparison_receipt_sha256','sdk_root','review_id','source_verified','mutation_authorized','execution_authorized'))
 if (type(reviewed['version']) is not int or reviewed['version']!=1 or reviewed['scope']!='imported-linked-dart-sdk-review-request'
     or reviewed['diagnostics_profile']!='explicit-linked-isolated-dart-diagnostics-v1'
     or not label(reviewed['comparison_receipt_sha256'],64) or not label(reviewed['review_id'],32,True)
     or any(reviewed[k] is not False for k in ('source_verified','mutation_authorized','execution_authorized'))):raise ValueError('review_profile')
 compared=decode(reviewed['comparison_request'],32768)
 if (not selection(compared.get('path')) or type(compared.get('after_byte_length')) is not int
     or not label(compared.get('after_sha256'),64)):raise ValueError('selected_scope')
 selected=data['replacement'].encode('utf-8');length=len(selected)
 if (not 0<length<=16384 or length!=compared['after_byte_length']
     or hashlib.sha256(selected).hexdigest()!=compared['after_sha256']):raise ValueError('selected_identity')
 decode(data['sdk_identity'],8192)
 manifest=decode(data['support_manifest'],8192,('version','selected_path','selected_byte_length','files'))
 if (type(manifest['version']) is not int or manifest['version']!=1 or manifest['selected_path']!=compared['path']
     or type(manifest['selected_byte_length']) is not int or manifest['selected_byte_length']!=length
     or type(manifest['files']) is not list or not 1<=len(manifest['files'])<=3):raise ValueError('support_scope')
 paths=[manifest['selected_path']];total=length;rows=[]
 for row in manifest['files']:
  _check()
  if (type(row) is not dict or tuple(row)!=('path','byte_length','sha256') or not selection(row['path'])
      or type(row['byte_length']) is not int or not 0<=row['byte_length']<=32768
      or not label(row['sha256'],64)):raise ValueError('support_entry')
  paths.append(row['path']);total+=row['byte_length'];rows.append((row['path'],row['byte_length'],row['sha256']))
 folded=[p.lower() for p in paths]
 if (len(set(folded))!=len(paths) or total>65536
     or any(other.startswith(p+'/') for p in folded for other in folded)
     or paths[1:]!=sorted(paths[1:])):raise ValueError('support_alias')
 _check()
 return (paths[0],length,compared['after_sha256'],tuple(rows))
def _make_origin():
 global _origin_created
 if _origin_created:raise ValueError('origin_repeated')
 _origin_created=True
 _check()
 if (not _release_accepted or not _release_used or _origin_epoch is None or set(_fds)!={90,91} or _quarantined
     or any(_fds[fd]!=_original[fd][:2] for fd in (90,91))
     or not isinstance(_sources,types.MappingProxyType) or not isinstance(_captured,types.MappingProxyType)
     or set(_sources)!={'request.json',*names} or set(_captured)!=set(_sources)):raise ValueError('origin_inputs')
 _verify()
 epoch=_origin_epoch;sources=_sources;records=_captured;parent_records=_original;parents=tuple(sorted(_original.items()));context=raw
 deadline=_deadline;started=_started
 active_fds=_fds;owned_fds=tuple(sorted(_fds.items()));quarantine=_quarantined
 constructor_key=object();producer_key=object();instance=[None]
 state=dict(constructed=False,used=False,revoked=False,checking=False,transferred=False)
 def life(self,extra=None):
  if self is not instance[0]:raise ValueError('origin_instance')
  if state['revoked'] or epoch is not _origin_epoch:raise ValueError('origin_expired')
  expected_fds=owned_fds if extra is None else tuple(sorted((*owned_fds,extra)))
  if (_fds is not active_fds or tuple(sorted(_fds.items()))!=expected_fds
      or _quarantined is not quarantine or _quarantined):raise ValueError('origin_ownership')
  if (_sources is not sources or _captured is not records or _original is not parent_records or tuple(sorted(_original.items()))!=parents
      or raw!=context or json.dumps(c,ensure_ascii=False,separators=(',',':'))!=context
      or not _release_accepted or not _release_used or _deadline!=deadline or _started!=started):raise ValueError('origin_changed')
  _check()
 def inspect(self):
  if self is not instance[0]:raise ValueError('origin_instance')
  if state['checking']:state['revoked']=True;raise ValueError('origin_reentry')
  state['checking']=True
  try:life(self);_verify();life(self)
  except BaseException:state['revoked']=True;raise
  finally:state['checking']=False
 class Origin:
  __slots__=()
  def __new__(cls,key):
   if key is not constructor_key or state['constructed']:raise ValueError('origin_constructor')
   state['constructed']=True
   return object.__new__(cls)
  @property
  def authorizes_execution(self):return False
  def verify(self):
   if self is not instance[0] or state['transferred']:raise ValueError('origin_transferred')
   inspect(self)
  def claim(self):
   if self is not instance[0]:raise ValueError('origin_instance')
   if state['used'] or state['revoked']:raise ValueError('origin_claim_used')
   state['used']=True
   inspect(self)
   return producer_key
  def validate_claim(self,key):
   if self is not instance[0] or key is not producer_key or not state['used'] or state['transferred']:raise ValueError('origin_claim')
   inspect(self)
  def prepare_session(self):
   if self is not instance[0] or state['transferred']:raise ValueError('origin_instance')
   key=self.claim()
   self.validate_claim(key)
   scope=_support_scope()
   self.validate_claim(key)
   state['transferred']=True
   producer_constructor=object();producer_instance=[None]
   producer_state=dict(constructed=False,revoked=False,busy=False,attempted=False,pending=None,publish_attempted=False,receipt_used=False,snapshot_attempted=False,snapshot=None)
   def pending_fence(extra=None):
    life(self,extra)
    output=producer_state['pending']
    if output is None or not output['closed'] or output['unknown']:raise ValueError('pending_unverified')
    for fd,name in ((90,'root'),(91,'workspace_root')):
     expected=output['root'] if fd==90 else _original[91]
     if _sig(os.fstat(fd))!=expected or _path(fd)!=c[name] or os.get_inheritable(fd):raise ValueError('pending_parent')
    for name,record in records.items():
     if _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=record:raise ValueError('pending_input')
    for name in output['names']:
     if _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=output['stamp']:raise ValueError('pending_changed')
    life(self,extra)
   def pending_verify():
    pending_fence()
    _catalog(91,set());_catalog(90,set(records)|set(producer_state['pending']['names']))
    pending_fence()
   def producer_check(value,catalogs=True):
    if value is not producer_instance[0]:raise ValueError('producer_instance')
    if producer_state['revoked']:raise ValueError('producer_expired')
    if producer_state['busy']:producer_state['revoked']=True;state['revoked']=True;raise ValueError('producer_reentry')
    producer_state['busy']=True
    try:
     if not state['transferred'] or key is not producer_key:raise ValueError('producer_binding')
     if producer_state['pending'] is None:
      if catalogs:inspect(self)
      else:life(self);_parents();life(self)
     elif catalogs:pending_verify()
     else:pending_fence()
    except BaseException:producer_state['revoked']=True;state['revoked']=True;raise
    finally:producer_state['busy']=False
   class SessionProducer:
    __slots__=()
    def __new__(cls,token):
     if token is not producer_constructor or producer_state['constructed']:raise ValueError('producer_constructor')
     producer_state['constructed']=True
     return object.__new__(cls)
    @property
    def authorizes_execution(self):return False
    @property
    def support_file_count(value):
     producer_check(value);return len(scope[3])
    def create_pending(value):
     if producer_state.get('sdk_attempted') and not producer_state.get('sdk_finished'):raise ValueError('sdk_unsettled')
     global _session_output,_uncertain
     if value is not producer_instance[0] or producer_state['attempted']:raise ValueError('pending_repeated')
     producer_check(value)
     producer_state['attempted']=True;producer_state['busy']=True
     output=dict(attempted=True,fd=None,identity=None,stamp=None,root=None,entry_links=None,closed=False,unknown=False,verified=False,written=0,verified_prefix=0,synced=False,names=('sdk-session.pending',))
     _session_output=output
     try:
      life(self)
      try:fd=os.open('sdk-session.pending',os.O_RDWR|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC,0o600,dir_fd=90)
      except BaseException:_uncertain=True;raise
      output['fd']=fd
      if type(fd) is not int or fd<3 or fd in _fds or fd in _quarantined:_uncertain=True;raise ValueError('pending_descriptor')
      _fds[fd]=None
      try:
       info=os.fstat(fd);identity=(info.st_dev,info.st_ino);_fds[fd]=identity;output['identity']=identity
       _check()
       if (info.st_mode!=stat.S_IFREG|0o600 or info.st_nlink!=1 or info.st_size!=0
           or info.st_uid!=os.geteuid() or os.get_inheritable(fd)):raise ValueError('pending_file')
       stamp=_sig(info)
       if (_sig(os.stat('sdk-session.pending',dir_fd=90,follow_symlinks=False))!=stamp
           or os.pread(fd,1,0)!=b'' or _sig(os.fstat(fd))!=stamp):raise ValueError('pending_identity')
       _check();output['stamp']=stamp
       root_stamp=_sig(os.fstat(90))
       if any(root_stamp[i]!=_original[90][i] for i in (0,1,2,7,8)):raise ValueError('pending_root')
       entry_links=root_stamp[3]-_original[90][3]
       if entry_links not in (0,1):raise ValueError('pending_root_links')
       output['entry_links']=entry_links
       def parents_during_write():
        life(self,(fd,identity))
        for parent,name in ((90,'root'),(91,'workspace_root')):
         expected=root_stamp if parent==90 else _original[91]
         if _sig(os.fstat(parent))!=expected or _path(parent)!=c[name] or os.get_inheritable(parent):raise ValueError('pending_parent')
        for name,record in records.items():
         if _sig(os.stat(name,dir_fd=90,follow_symlinks=False))!=record:raise ValueError('pending_input')
        life(self,(fd,identity))
       def prefix_fence(expected,prefix):
        parents_during_write()
        if (os.get_inheritable(fd) or _sig(os.fstat(fd))!=expected
            or _sig(os.stat('sdk-session.pending',dir_fd=90,follow_symlinks=False))!=expected):raise ValueError('pending_identity')
        if os.pread(fd,len(prefix)+1,0)!=prefix:raise ValueError('pending_prefix')
        if (_sig(os.fstat(fd))!=expected or _sig(os.stat('sdk-session.pending',dir_fd=90,follow_symlinks=False))!=expected):raise ValueError('pending_identity')
        parents_during_write()
       marker=str(os.getpid()).encode('ascii')
       if not 0<len(marker)<=32:raise ValueError('pending_marker')
       offset=0
       while offset<len(marker):
        prefix_fence(stamp,marker[:offset])
        output['stamp']=None
        count=os.write(fd,marker[offset:])
        if type(count) is not int or not 0<count<=len(marker)-offset:raise ValueError('pending_write')
        offset+=count;output['written']=offset
        observed=_sig(os.fstat(fd))
        if any(observed[i]!=stamp[i] for i in (0,1,2,3,7,8)) or observed[4]!=offset:raise ValueError('pending_write_identity')
        prefix_fence(observed,marker[:offset])
        stamp=observed;output['stamp']=stamp;output['verified_prefix']=offset
       prefix_fence(stamp,marker)
       os.fsync(fd);output['synced']=True
       prefix_fence(stamp,marker)
      finally:
       _retire(fd);output['closed']=True
      life(self)
      observed=_sig(os.fstat(90))
      if observed!=root_stamp:raise ValueError('pending_root')
      output['root']=observed
      producer_state['pending']=types.MappingProxyType(dict(output))
      pending_verify();output['verified']=True
     except BaseException:
      output['unknown']=True;producer_state['revoked']=True;state['revoked']=True;raise
     finally:producer_state['busy']=False
    def publish_session(value):
     global _session_publication,_uncertain
     if value is not producer_instance[0] or producer_state['publish_attempted']:raise ValueError('publication_repeated')
     producer_state['publish_attempted']=True
     producer_check(value)
     original=producer_state['pending']
     if original is None or original['names']!=('sdk-session.pending',):raise ValueError('publication_inputs')
     producer_state['busy']=True
     result=dict(link_attempted=False,linked=False,unlink_attempted=False,unlinked=False,published=False,unknown=False,stamp=None)
     _session_publication=result
     def transition(output_names,links):
      life(self)
      previous=producer_state['pending']
      stamp=_sig(os.stat(output_names[0],dir_fd=90,follow_symlinks=False))
      if stamp[3]!=links or any(stamp[i]!=previous['stamp'][i] for i in (0,1,2,4,5,7,8)):raise ValueError('publication_identity')
      root=_sig(os.fstat(90))
      if any(root[i]!=_original[90][i] for i in (0,1,2,7,8)):raise ValueError('publication_root')
      if root[3]!=_original[90][3]+previous['entry_links']*len(output_names):raise ValueError('publication_root_links')
      producer_state['pending']=types.MappingProxyType(dict(previous,stamp=stamp,root=root,names=output_names))
      pending_verify()
     def readback():
      output=producer_state['pending'];name=output['names'][-1]
      pending_verify()
      try:fd=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC,dir_fd=90)
      except BaseException:_uncertain=True;raise
      if type(fd) is not int or fd<3 or fd in _fds or fd in _quarantined:_uncertain=True;raise ValueError('publication_descriptor')
      _fds[fd]=None
      try:
       info=os.fstat(fd);identity=(info.st_dev,info.st_ino);_fds[fd]=identity
       if _sig(info)!=output['stamp'] or os.get_inheritable(fd):raise ValueError('publication_source')
       def fence():
        pending_fence((fd,identity))
        if _sig(os.fstat(fd))!=output['stamp'] or os.get_inheritable(fd):raise ValueError('publication_source')
        life(self,(fd,identity))
       want=str(os.getpid()).encode('ascii')
       if not 0<len(want)<=32:raise ValueError('publication_marker')
       body=bytearray()
       while len(body)<len(want):
        fence();left=len(want)-len(body);part=os.read(fd,left)
        if not 0<len(part)<=left:raise ValueError('publication_read')
        body.extend(part)
       fence()
       if os.read(fd,1) or body!=want:raise ValueError('publication_prefix')
       fence()
      finally:_retire(fd)
      pending_verify()
     try:
      pending_verify();result['link_attempted']=True
      os.link('sdk-session.pending','sdk-session',src_dir_fd=90,dst_dir_fd=90,follow_symlinks=False)
      result['linked']=True
      transition(('sdk-session.pending','sdk-session'),2);readback()
      pending_verify();result['unlink_attempted']=True
      os.unlink('sdk-session.pending',dir_fd=90)
      result['unlinked']=True
      transition(('sdk-session',),1);readback();pending_verify()
      result['stamp']=producer_state['pending']['stamp'];result['published']=True
     except BaseException:
      result['unknown']=True;producer_state['revoked']=True;state['revoked']=True;raise
     finally:producer_state['busy']=False
    def publication_receipt(value):
     if producer_state.get('sdk_attempted') and not producer_state.get('sdk_finished'):raise ValueError('sdk_unsettled')
     output=producer_state['pending']
     if (value is not producer_instance[0] or output is None or output['names']!=('sdk-session',)
         or producer_state['receipt_used']):raise ValueError('publication_receipt_unavailable')
     producer_state['receipt_used']=True
     producer_check(value)
     reply=json.dumps(dict(version=1,scope='asg-linked-workspace-publication-probe',child_pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(context.encode('utf-8')).hexdigest(),transport=list(output['root']),workspace=list(parent_records[91]),session=list(output['stamp']),captured_files=len(records)),separators=(',',':'))+'\n'
     if not 0<len(reply.encode('utf-8'))<=1024:raise ValueError('publication_receipt_limit')
     producer_check(value)
     return reply
    def capture_snapshot(value):
     if value is not producer_instance[0]:raise ValueError('producer_instance')
     if producer_state['snapshot_attempted']:
      value.retire()
      raise ValueError('snapshot_capture_repeated')
     producer_state['snapshot_attempted']=True
     try:
      producer_check(value)
      captured=_precheck_snapshot_inputs()
      producer_check(value)
      producer_state['snapshot']=captured
     except BaseException:
      producer_state['snapshot']=None;producer_state['revoked']=True;state['revoked']=True;raise
    def verify_snapshot(value):
     producer_check(value)
     if producer_state['snapshot'] is None:raise ValueError('snapshot_capture_missing')
    def bind_sdk_owner(value,owner,raw,candidate,comparison,reader):
     value.verify_snapshot();s=producer_state['snapshot']
     return s[0]._bind_captured_sdk_owner(s,producer_state,owner,raw,candidate,comparison,reader,lambda:producer_check(value),value.retire)
    def adopt_sdk_owner(value,owner):
     value.verify_snapshot();s=producer_state['snapshot']
     return s[0]._adopt_captured_sdk_parents(producer_state,owner,(90,91),lambda:producer_check(value),value.retire)
    def finish_sdk_owner(value,owner):
     if value is not producer_instance[0]:raise ValueError('producer_instance')
     s=producer_state['snapshot']
     return s[0]._finish_captured_sdk_parents(producer_state,owner,value.retire)
    def preflight_sdk_owner(value):
     global _snapshot_candidate
     value.verify_snapshot();s=producer_state['snapshot'];_snapshot_candidate=s[3]
     try:s[0]._preflight_captured_sdk_owner(value,s,_deadline)
     finally:_snapshot_candidate=None
    def review_sdk_snapshot(value):
     global _snapshot_candidate
     value.verify_snapshot();s=producer_state['snapshot'];_snapshot_candidate=s[3]
     try:return s[0]._review_captured_sdk(value,s,_deadline)
     finally:_snapshot_candidate=None
    def sdk_review_result(value):
     result=value.review_sdk_snapshot();s=producer_state['snapshot']
     return s[0]._captured_sdk_result_frame(value,s,result,c['nonce'],hashlib.sha256(context.encode('utf-8')).hexdigest(),c['request_sha256'])
    def verify_input_entries(value):producer_check(value,False)
    def verify_inputs(value):producer_check(value)
    def retire(value):
     if value is not producer_instance[0]:raise ValueError('producer_instance')
     producer_state['revoked']=True;state['revoked']=True
     s=producer_state['snapshot'];owner=producer_state.get('sdk_cleanup_owner')
     try:
      if owner is not None and not producer_state.get('sdk_finish_attempted'):
       s[0]._finish_captured_sdk_parents(producer_state,owner,lambda:None)
     finally:
      producer_state.pop('sdk_owner',None);producer_state['snapshot']=None
   try:
    value=SessionProducer(producer_constructor);producer_instance[0]=value
    producer_check(value)
    return value
   except BaseException:producer_state['revoked']=True;state['revoked']=True;raise
  def retire(self):
   if self is not instance[0]:raise ValueError('origin_instance')
   state['revoked']=True
 instance[0]=Origin(constructor_key)
 return instance[0]
def _precheck_snapshot_inputs():
 global _snapshot_candidate,_snapshot_attempted,_snapshot_invalidated,_snapshot_prechecked
 if _snapshot_attempted:
  _snapshot_invalidated=True;raise ValueError('snapshot_precheck_repeated')
 _snapshot_attempted=True
 files=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py')
 names=tuple(name[:-3] for name in files)
 missing=object()
 previous={name:sys.modules.get('asg_snapshot_'+name,missing) for name in names}
 modules={}
 def fence():
  if _snapshot_invalidated:raise ValueError('snapshot_precheck_revoked')
  _session_producer.verify_inputs();_check()
 try:
  fence()
  for filename,name in zip(files,names):
   fence()
   module=types.ModuleType('asg_snapshot_'+name)
   module.__file__='<asg-snapshot:'+name+'>'
   sys.modules[module.__name__]=module
   compiled=compile(_sources[filename],module.__file__,'exec',dont_inherit=True)
   fence();exec(compiled,module.__dict__)
   modules[name]=module
   if name=='prepare_self_candidate':
    _snapshot_candidate=module
    if _stopped:module.request_stop(None,None)
   fence()
  nested=modules[names[0]]._precheck_captured_request(_sources['request.json'],c['request_sha256'],
   modules[names[3]],modules[names[1]],modules[names[2]],fence)
  _snapshot_prechecked=True
  return tuple(modules[name] for name in names)+(nested,)
 except BaseException:
  _snapshot_invalidated=True;raise
 finally:
  _snapshot_candidate=None
  for name in names:
   key='asg_snapshot_'+name
   if previous[name] is missing:sys.modules.pop(key,None)
   else:sys.modules[key]=previous[name]

code=2
try:
 if sys.platform!='darwin' or len(sys.argv)!=2:raise ValueError('arguments')
 raw=sys.argv[1]
 if len(raw.encode('utf-8'))>8192:raise ValueError('context')
 c=json.loads(raw,object_pairs_hook=_unique)
 keys=('version','scope','root','device','inode','nonce','request_sha256','request_byte_length','assets','budget_ms','workspace_root','workspace_device','workspace_inode')
 if (type(c) is not dict or tuple(c)!=keys or json.dumps(c,ensure_ascii=False,separators=(',',':'))!=raw
     or type(c['version']) is not int or c['version']!=2 or c['scope']!='imported-linked-dart-workspace-launch'):raise ValueError('context')
 for name in ('device','inode','workspace_device','workspace_inode','request_byte_length','budget_ms'):
  if type(c[name]) is not int:raise ValueError('context')
 if (min(c['device'],c['workspace_device'])<0 or min(c['inode'],c['workspace_inode'])<=0
     or not 0<=c['request_byte_length']<=65536 or not 0<c['budget_ms']<=30000):raise ValueError('context')
 _deadline=min(_deadline,_started+c['budget_ms']/1000)
 if (type(c['nonce']) is not str or re.fullmatch('[a-f0-9]{32}',c['nonce']) is None or c['nonce']=='0'*32
     or type(c['request_sha256']) is not str or re.fullmatch('[a-f0-9]{64}',c['request_sha256']) is None):raise ValueError('context')
 for name in ('root','workspace_root'):
  value=c[name]
  if (type(value) is not str or not value.startswith('/') or value=='/' or '\0' in value
      or len(value.encode('utf-8'))>1023 or any(p in ('','.','..') for p in value.split('/')[1:])):raise ValueError('path')
 if c['root']==c['workspace_root'] or os.path.dirname(c['root'])!=os.path.dirname(c['workspace_root']):raise ValueError('parents')
 names=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py')
 if type(c['assets']) is not list or len(c['assets'])!=4:raise ValueError('assets')
 for name,row in zip(names,c['assets']):
  if (type(row) is not dict or tuple(row)!=('name','byte_length','sha256') or row['name']!=name
      or type(row['byte_length']) is not int or not 0<row['byte_length']<=1048576
      or type(row['sha256']) is not str or re.fullmatch('[a-f0-9]{64}',row['sha256']) is None):raise ValueError('assets')
 if sum(r['byte_length'] for r in c['assets'])>4194304:raise ValueError('assets')
 _check()
 if os.getpid()<=1 or os.getpgrp()!=os.getpid():raise ValueError('group')
 for fd,device,inode in ((90,c['device'],c['inode']),(91,c['workspace_device'],c['workspace_inode'])):
  _fds[fd]=None
  info=os.fstat(fd);identity=(info.st_dev,info.st_ino);_fds[fd]=identity
  if (not stat.S_ISDIR(info.st_mode) or info.st_mode&0o077 or info.st_uid!=os.geteuid()
      or identity!=(device,inode)):raise ValueError('parent')
  _original[fd]=_sig(info)
  os.set_inheritable(fd,False)
 if _fds[90]==_fds[91]:raise ValueError('parents')
 _original=types.MappingProxyType(_original)
 _verify()
 _capture('request.json',c['request_byte_length'],c['request_sha256'])
 for row in c['assets']:_capture(row['name'],row['byte_length'],row['sha256'])
 _sources=types.MappingProxyType(_sources);_captured=types.MappingProxyType(_captured)
 _verify()
 reply=json.dumps(dict(version=1,scope='asg-linked-workspace-parent-preflight',pid=os.getpid(),nonce=c['nonce'],request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),captured_files=len(_sources)),separators=(',',':'))+'\n'
 if len(reply.encode('utf-8'))>1024:raise ValueError('response')
 _check();sys.stdout.write(reply);sys.stdout.flush();_verify()
 _release();_check()
 _origin=_make_origin();_origin.verify()
 _session_producer=_origin.prepare_session();_session_producer.verify_inputs()
 if _snapshot_precheck:_session_producer.capture_snapshot();_session_producer.verify_snapshot()
 if globals().get('_ownership_precheck',False):_session_producer.preflight_sdk_owner()
 sdk_result=None
 if globals().get('_sdk_review',False):sdk_result=_session_producer.sdk_review_result()
 if _publication_probe:
  _session_producer.create_pending();_session_producer.publish_session()
  receipt=_session_producer.publication_receipt()
  _session_producer.verify_inputs();_check();sys.stdout.write(receipt);sys.stdout.flush()
  _session_producer.verify_inputs()
  if sdk_result is not None:
   _check();sys.stdout.write(sdk_result);sys.stdout.flush();_session_producer.verify_inputs()
 code=0
except BaseException:
 code=2
finally:
 _origin_epoch=None
 if _session_producer is not None:
  try:_session_producer.retire()
  except BaseException:_uncertain=True
 for fd in tuple(_fds):
  try:_retire(fd)
  except BaseException:pass
if _uncertain or _stopped or time.monotonic()>=_deadline:code=2
if code:sys.stderr.write('Linked workspace parent preflight unavailable.\n')
raise SystemExit(code)
''';

/// Fixed read-only published-catalog observer. Native invocation remains denied.
/// A parent must independently own/reap this child; its frame is no SDK grant.
const importedLinkedDartCatalogObserver = r'''import signal,time
_started=time.monotonic();_deadline=_started+5;_stopped=False;_uncertain=False
_owned={};_closing=set()
def _stop(*args):
 global _stopped
 _stopped=True
signal.signal(signal.SIGTERM,_stop)
import os,sys,json,stat,errno,re,hashlib,select,fcntl
_names=('request.json','imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py','sdk-session')
def _check():
 if _stopped or _uncertain or time.monotonic()>=_deadline:raise ValueError('inactive')
def _unique(pairs):
 result={}
 for key,value in pairs:
  if key in result:raise ValueError('duplicate')
  result[key]=value
 return result
def _sig(i):
 return (i.st_dev,i.st_ino,i.st_mode,i.st_nlink,i.st_size,i.st_mtime_ns,i.st_ctime_ns,i.st_uid,i.st_gid)
def _parents():
 _check()
 for fd,witness in _owned.items():
  if witness is None:raise ValueError('parent_changed')
  current=_sig(os.fstat(fd))
  if fd==0:
   if current[:3]!=witness[:3] or current[7:]!=witness[7:] or fcntl.fcntl(0,fcntl.F_GETFL)&os.O_ACCMODE!=os.O_RDONLY:raise ValueError('input_changed')
  elif current!=witness:raise ValueError('parent_changed')
  if os.get_inheritable(fd):raise ValueError('parent_changed')
def _catalog(fd,expected):
 _parents();source=os.open('.',os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW|os.O_CLOEXEC|os.O_NONBLOCK,dir_fd=fd)
 if type(source) is not int or source<3 or source in _owned:raise ValueError('scan_descriptor')
 _owned[source]=None
 try:
  current=_sig(os.fstat(source));_owned[source]=current
  if current!=_owned[fd] or os.get_inheritable(source):raise ValueError('scan_identity')
  _parents();scan=os.scandir(source)
  try:
   seen=set()
   for item in scan:
    _parents()
    if len(seen)>=len(expected) or type(item.name) is not str or item.name not in expected or item.name in seen:raise ValueError('catalog')
    seen.add(item.name)
   _parents()
   if seen!=expected:raise ValueError('catalog')
  finally:scan.close()
 finally:_retire(source)
 _parents()
 return sorted(seen)
def _release(raw,c):
 _parents()
 expected=(json.dumps(dict(version=1,scope='asg-linked-catalog-observer-release',observer_pid=os.getpid(),nonce=c['nonce'],observer_context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n').encode('utf-8')
 if len(expected)>1024:raise ValueError('release_bound')
 data=bytearray()
 while not data.endswith(b'\n'):
  _parents()
  ready=select.select([0],[],[],max(0,min(.02,_deadline-time.monotonic())))[0]
  _parents()
  if not ready:continue
  part=os.read(0,min(128,1025-len(data)))
  _parents()
  if not part:raise ValueError('release_eof')
  data.extend(part)
  if len(data)>1024 or b'\n' in data[:-1]:raise ValueError('release_frame')
 if bytes(data)!=expected:raise ValueError('release_identity')
 _parents()
def _retire(fd):
 global _uncertain
 if fd in _closing:
  _uncertain=True;raise ValueError('close_replay')
 _closing.add(fd)
 try:
  witness=_owned[fd]
  if witness is None or _sig(os.fstat(fd))[:2]!=witness[:2]:raise ValueError('close_identity')
  os.close(fd)
  try:os.fstat(fd)
  except OSError as error:
   if error.errno==errno.EBADF:del _owned[fd];_closing.remove(fd);return
  raise ValueError('close_unconfirmed')
 except BaseException:_uncertain=True;raise
_code=2;_packet=None
try:
 if len(sys.argv)!=2 or type(sys.argv[1]) is not str or not 0<len(sys.argv[1].encode('utf-8'))<=2048:raise ValueError('arguments')
 raw=sys.argv[1];c=json.loads(raw,object_pairs_hook=_unique)
 keys=('version','scope','nonce','context_sha256','budget_ms','transport','workspace')
 if (type(c) is not dict or tuple(c)!=keys or json.dumps(c,separators=(',',':'))!=raw
     or type(c['version']) is not int or c['version']!=1 or c['scope']!='asg-linked-catalog-observer'
     or type(c['nonce']) is not str or re.fullmatch('[0-9a-f]{32}',c['nonce']) is None or c['nonce']=='0'*32
     or type(c['context_sha256']) is not str or re.fullmatch('[0-9a-f]{64}',c['context_sha256']) is None
     or type(c['budget_ms']) is not int or not 0<c['budget_ms']<=5000):raise ValueError('context')
 _deadline=min(_deadline,_started+c['budget_ms']/1000)
 for label in ('transport','workspace'):
  row=c[label]
  if (type(row) is not list or len(row)!=9 or any(type(v) is not int or v<0 for v in row)
      or row[1]<=0 or row[2]!=(stat.S_IFDIR|0o700) or row[3]<=0 or row[7]!=os.geteuid()):raise ValueError('witness')
 if c['transport'][:2]==c['workspace'][:2]:raise ValueError('parents')
 _check()
 for fd,label in ((90,'transport'),(91,'workspace')):
  _owned[fd]=None
  current=_sig(os.fstat(fd));_owned[fd]=current
  if current!=tuple(c[label]):raise ValueError('parent_changed')
  os.set_inheritable(fd,False)
 _owned[0]=None
 current=_sig(os.fstat(0));_owned[0]=current
 if not stat.S_ISFIFO(current[2]) or current[7]!=os.geteuid():raise ValueError('input')
 os.set_inheritable(0,False)
 _parents();_release(raw,c) # Wait for the original parent's PID/group continuity check.
 names=_catalog(90,set(_names));workspace=_catalog(91,set());_parents()
 pid=os.getpid()
 if type(pid) is not int or not 1<pid<=2147483647:raise ValueError('pid')
 _packet=json.dumps(dict(version=1,scope='asg-linked-catalog-observation',observer_pid=pid,nonce=c['nonce'],context_sha256=c['context_sha256'],transport=c['transport'],workspace=c['workspace'],names=names,workspace_names=workspace),separators=(',',':'))+'\n'
 if len(_packet.encode('utf-8'))>1024:raise ValueError('frame')
 _parents();_code=0
except BaseException:_code=2
finally:
 for fd in tuple(_owned):
  try:_retire(fd)
  except BaseException:_code=2
try:
 _check()
 if _code or _owned or _uncertain or _packet is None:raise ValueError('unsettled')
 sys.stdout.write(_packet);sys.stdout.flush();_check()
except BaseException:_code=2
if _code:sys.stderr.write('Linked catalog observation unavailable.\n')
raise SystemExit(_code)
''';

// Closed app-selected Joint parent observation only. No captured module runs.
const importedJointDartOriginalParentPreflight =
    '$_originalParentCapturePrefix$_jointParentPurpose$_originalParentCaptureBody$_jointParentReply$_originalParentCaptureTail$_importedLinkedDartStagingPreflightFinish$_importedLinkedDartStagingDrain';

const _jointCapturedParentStop = r''' _snapshot_candidate=None
 def _stop(*args):
  global _stopped
  _stopped=True
  if _snapshot_candidate is not None:_snapshot_candidate.request_stop(None,None)
 signal.signal(signal.SIGTERM,_stop);signal.signal(signal.SIGINT,_stop)
 _check()
''';
const _jointCapturedModulesLoad = r''' _snapshot_candidate=None
 _missing=object();_previous={};_modules={}
 _module_names=tuple(name[:-3] for name in _names)
 try:
  for name in _module_names:
   key='asg_snapshot_'+name;_previous[key]=sys.modules.get(key,_missing)
  for filename,name in zip(_names,_module_names):
   _verify();_check()
   module=types.ModuleType('asg_snapshot_'+name)
   module.__file__='<asg-snapshot:'+name+'>'
   sys.modules[module.__name__]=module
   code=compile(_sources[filename],module.__file__,'exec',dont_inherit=True)
   _verify();_check();exec(code,module.__dict__)
   _modules[name]=module
   if name=='prepare_self_candidate':
    _snapshot_candidate=module
    if _stopped:module.request_stop(None,None)
   _verify();_check()
  def _snapshot_fence():
   _verify();_check()
   for name,module in _modules.items():
    if sys.modules.get('asg_snapshot_'+name) is not module:raise ValueError('snapshot_module_changed')
  diagnostic,comparison,reader,candidate=tuple(_modules[name] for name in _module_names)
  _nested=diagnostic._precheck_joint_captured_request(_sources['request.json'],c['request_sha256'],candidate,comparison,reader,_snapshot_fence)
  _snapshot_fence();candidate.check_stop()
''';
const _jointCapturedModulesRestore = r''' finally:
  _snapshot_candidate=None
  for key,value in _previous.items():
   if value is _missing:sys.modules.pop(key,None)
   else:sys.modules[key]=value
''';
const _jointCapturedModulesReply = r''' reply=json.dumps(dict(version=1,scope='asg-joint-original-captured-precheck',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5,prechecked_modules=4,nested_request_sha256=hashlib.sha256(_nested.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n'
''';
const _jointCapturedModulesPrecheck =
    '$_jointCapturedModulesLoad$_jointCapturedModulesRestore$_jointCapturedModulesReply';
const _jointCapturedPrecheckFinish = r''' _verify();_check();sys.stdout.write(reply);sys.stdout.flush();_verify();_code=0
''';
const importedJointDartCapturedSnapshotPrecheck =
    '$_originalParentCapturePrefix$_jointCapturedParentStop$_jointParentPurpose$_originalParentCaptureBody$_jointCapturedModulesPrecheck$_originalParentCaptureTail$_jointCapturedPrecheckFinish$_importedLinkedDartStagingDrain';

const _jointReadonlyCapsuleAcquireBind = r'''  _owner=None;_owner_state={}
  def _revoke_owner():
   _owner_state['sdk_invalidated']=True
  try:
   _snapshot_fence();candidate.check_stop()
   _data,_reviewed,_compared,_sdk=diagnostic.joint_diagnostics_request(_sources['request.json'],comparison,reader)
   if _data['sdk_review_request']!=_nested:raise ValueError('nested_changed')
   _owner=diagnostic.joint_readonly_acquisition_owner_class(comparison,reader)(_compared,candidate)
   _owner.deadline=min(_owner.deadline,_deadline)
   _snapshot_fence();candidate.check_stop()
   _owner.acquire_copies_readonly()
   _snapshot_fence();candidate.check_stop()
   _snapshot=(diagnostic,comparison,reader,candidate,_nested)
   diagnostic._bind_captured_sdk_owner(_snapshot,_owner_state,_owner,_nested,candidate,comparison,reader,_snapshot_fence,_revoke_owner)
   _snapshot_fence();candidate.check_stop();_owner.check()
   if _owner_state.get('sdk_owner') is not _owner or _owner_state.get('sdk_invalidated'):raise ValueError('owner_revoked')
''';
const _jointReadonlyCapsuleClose = r'''  finally:
   try:
    if _owner is not None:_owner.finish_cleanup()
   finally:
    _revoke_owner();_owner_state.pop('sdk_owner',None)
  if _owner is None or not _owner._closed or _owner.uncertain or _owner.fds:raise ValueError('owner_cleanup_uncertain')
  _snapshot_fence();candidate.check_stop()
''';
const _jointReadonlyCapsuleBody =
    '$_jointReadonlyCapsuleAcquireBind$_jointReadonlyCapsuleClose';
const _jointReadonlyCapsuleReply = r''' reply=json.dumps(dict(version=1,scope='asg-joint-original-readonly-capsule',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5,prechecked_modules=4,owner_matched=True,owner_closed=True,nested_request_sha256=hashlib.sha256(_nested.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n'
''';
const importedJointDartReadonlyCapsulePrecheck =
    '$_originalParentCapturePrefix$_jointCapturedParentStop$_jointParentPurpose$_originalParentCaptureBody$_jointCapturedModulesLoad$_jointReadonlyCapsuleBody$_jointCapturedModulesRestore$_jointReadonlyCapsuleReply$_originalParentCaptureTail$_jointCapturedPrecheckFinish$_importedLinkedDartStagingDrain';

const _jointCapturedSdkRead = r'''   _sdk_verified=False;_sdk_sample=None
   _snapshot_fence();candidate.check_stop();_owner.check()
   _selected_sdk=diagnostic.SdkAcquisition(_owner,_reviewed['sdk_root'])
   _sdk_sample=_selected_sdk.acquire_readonly()
   _owner.fence(_selected_sdk)
   _observed_sdk=diagnostic._sdk_identity_json(_sdk_sample,_selected_sdk.root,reader)
   if _observed_sdk!=_data['sdk_identity']:raise reader.Refusal('input_changed')
   _snapshot_fence();candidate.check_stop();_owner.fence(_selected_sdk)
   _sdk_verified=True
''';
const _jointCapturedSdkReadReply =
    r''' if not _sdk_verified:raise ValueError('sdk_unverified')
 reply=json.dumps(dict(version=1,scope='asg-joint-original-sdk-read-precheck',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5,prechecked_modules=4,owner_matched=True,owner_closed=True,sdk_identity_matched=True,sdk_identity_sha256=hashlib.sha256(_data['sdk_identity'].encode('utf-8')).hexdigest(),nested_request_sha256=hashlib.sha256(_nested.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n'
''';
const importedJointDartCapturedSdkReadPrecheck =
    '$_originalParentCapturePrefix$_jointCapturedParentStop$_jointParentPurpose$_originalParentCaptureBody$_jointCapturedModulesLoad$_jointReadonlyCapsuleAcquireBind$_jointCapturedSdkRead$_jointReadonlyCapsuleClose$_jointCapturedModulesRestore$_jointCapturedSdkReadReply$_originalParentCaptureTail$_jointCapturedPrecheckFinish$_importedLinkedDartStagingDrain';

const _jointOriginalInputCustody = r'''   _joint_input_origin_created=False
   def _make_joint_input_origin():
       """Private fixed-entry object; no caller FD/fence/profile or escaping handle."""
       global _joint_input_origin_created
       if _joint_input_origin_created:
           raise ValueError('input_origin_repeated')
       _joint_input_origin_created = True
       key = object()
       instance = [None]
       state = dict(constructed=False, attempted=False, borrowed=False,
                    retirement_attempted=False, retired=False, invalidated=False)
       originals, ledger, sources, modules, context = _original, _fds, _sources, _modules, c
       context_text, full_text, nested_text = raw, _sources['request.json'], _nested
       module_names = ('imported_linked_dart_diagnostics', 'imported_linked_commit_edit_comparison',
                       'imported_linked_commit_copy_recheck', 'prepare_self_candidate')
       module_objects = tuple(modules[name] for name in module_names)
       owner, sdk, owner_state = _owner, _selected_sdk, _owner_state
       sdk_class, owner_profile = diagnostic.SdkAcquisition, diagnostic._JointReadonlyAcquisitionProfile
       parser_bindings = diagnostic._joint_readonly_module_bindings(comparison, reader)
       parser_guard, bind_method, stop_method = diagnostic._require_joint_readonly_module_bindings, diagnostic._bind_captured_sdk_owner, candidate.check_stop
       original_stamps = tuple(originals[fd] for fd in (90, 91, 92))
       fence, retire_fd = _snapshot_fence, _retire
       borrowed, epochs, quarantine = [], {}, []

       def binding():
           if (_original is not originals or _fds is not ledger or _sources is not sources
                   or _modules is not modules or c is not context or raw != context_text
                   or _nested != nested_text or sources['request.json'] != full_text
                   or json.dumps(context, ensure_ascii=False, separators=(',', ':')) != context_text
                   or hashlib.sha256(full_text.encode('utf-8')).hexdigest() != context['request_sha256']
                   or tuple(originals[fd] for fd in (90, 91, 92)) != original_stamps
                   or tuple(modules[name] for name in module_names) != module_objects
                   or (diagnostic, comparison, reader, candidate) != module_objects
                   or _snapshot_fence is not fence or _retire is not retire_fd):
               raise ValueError('input_origin_binding')
           if (diagnostic.SdkAcquisition is not sdk_class
                   or diagnostic._JointReadonlyAcquisitionProfile is not owner_profile
                   or diagnostic._bind_captured_sdk_owner is not bind_method
                   or diagnostic._require_joint_readonly_module_bindings is not parser_guard
                   or candidate.check_stop is not stop_method
                   or bind_method.__globals__ is not diagnostic.__dict__
                   or parser_guard.__globals__ is not diagnostic.__dict__
                   or stop_method.__globals__ is not candidate.__dict__):
               raise ValueError('input_origin_globals')
           parser_guard(comparison, reader, parser_bindings)
           for name, module in zip(module_names, module_objects):
               if sys.modules.get('asg_snapshot_' + name) is not module:
                   raise ValueError('input_origin_module')

       def quarantine_slot(fd, epoch, stamp):
           global _uncertain
           _uncertain = True
           state['invalidated'] = True
           record = dict(slot=fd, expected_stamp=stamp, ledger_binding=ledger.get(fd),
                         epoch_matches=epochs.get(fd) is epoch)
           quarantine.append((record, epoch))  # Retain opaque lifetime plus exact evidence.
           ledger.pop(fd, None)  # Unknown slot must never reach automatic drain.
           try:
               value = dict(scope='asg-joint-input-custody-quarantine',
                            request_sha256=context['request_sha256'], **record)
               payload = json.dumps(value, separators=(',', ':')) + '\n'
               if len(payload.encode('utf-8')) <= 1024:
                   sys.stderr.write(payload)
                   sys.stderr.flush()
           except BaseException:
               _uncertain = True

       class Origin:
           def __init__(self, supplied):
               if supplied is not key or state['constructed']:
                   raise ValueError('input_origin_constructor')
               state['constructed'] = True

           def current(self):
               if self is not instance[0] or state['invalidated'] or state['retired']:
                   raise ValueError('input_origin_inactive')
               binding()
               candidate.check_stop()
               if (_sdk_verified is not True or owner is None or sdk is None
                       or _owner is not owner or _selected_sdk is not sdk
                       or _owner_state is not owner_state
                       or owner_state.get('sdk_owner') is not owner
                       or owner_state.get('sdk_invalidated')
                       or not owner._copies_matching or owner._closed or owner.uncertain
                       or not isinstance(owner, owner_profile) or type(sdk) is not sdk_class
                       or sdk.owner is not owner):
                   raise ValueError('input_origin_phase')
               fence()
               owner.check()
               owner.fence(sdk)
               binding()
               candidate.check_stop()

           def borrow(self):
               global _uncertain
               if self is not instance[0] or state['attempted'] or state['retirement_attempted']:
                   state['invalidated'] = True
                   raise ValueError('input_origin_borrow_repeated')
               state['attempted'] = True
               try:
                   self.current()
                   if diagnostic.BASELINE_FDS + len(owner.fds) + len(owner.scans) + 2 > diagnostic.DESCRIPTORS:
                       raise reader.Refusal('descriptor_limit')
                   owner.sdk_budget.metadata(2048)
                   for parent in (90, 91):
                       self.current()
                       info = os.fstat(parent)
                       if (_sig(info) != originals[parent] or os.get_inheritable(parent)
                               or fcntl.fcntl(parent, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
                           raise ValueError('input_parent_changed')
                       try:
                           fd = os.open('.', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
                                        | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=parent)
                       except BaseException:
                           _uncertain = True
                           raise
                       if type(fd) is not int or fd < 3 or fd in ledger:
                           _uncertain = True
                           raise ValueError('input_borrow_unknown')
                       epoch = object()
                       ledger[fd] = None
                       epochs[fd] = epoch
                       record = [fd, epoch, None]
                       borrowed.append(record)  # Retain before first observation.
                       stamp = _sig(os.fstat(fd))
                       ledger[fd] = stamp[:2]
                       record[2] = stamp
                       if (stamp != originals[parent] or os.get_inheritable(fd)
                               or fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY
                               or not fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_NONBLOCK):
                           raise ValueError('input_borrow_changed')
                       self.current()
                   state['borrowed'] = True
               except BaseException:
                   state['invalidated'] = True
                   raise

           def retire(self):
               global _uncertain
               if self is not instance[0] or state['retirement_attempted']:
                   _uncertain = True
                   state['invalidated'] = True
                   raise ValueError('input_retirement_repeated')
               state['retirement_attempted'] = True
               for fd, epoch, stamp in reversed(borrowed):
                   # Epoch/ledger identity BEFORE any descriptor observation.
                   if (epochs.get(fd) is not epoch or stamp is None
                           or ledger.get(fd) != stamp[:2]):
                       quarantine_slot(fd, epoch, stamp)
                       continue
                   try:
                       if (_sig(os.fstat(fd)) != stamp or os.get_inheritable(fd)
                               or fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
                           raise ValueError('input_retirement_changed')
                       retire_fd(fd)  # Existing original close/EBADF proof, no copy.
                       epochs.pop(fd, None)
                   except BaseException:
                       quarantine_slot(fd, epoch, stamp)
               if quarantine or epochs:
                   raise ValueError('input_cleanup_uncertain')
               state['retired'] = True

           def verify_retired(self):
               if (self is not instance[0] or state['invalidated'] or not state['borrowed']
                       or not state['retired'] or len(borrowed) != 2 or quarantine or epochs):
                   raise ValueError('input_retirement_unproven')
               binding()
               fence()
               candidate.check_stop()
               return True

       instance[0] = Origin(key)
       return instance[0]
   _input_origin=_make_joint_input_origin()
   try:_input_origin.borrow()
   finally:_input_origin.retire()
   _input_retired=_input_origin.verify_retired()
''';
const _jointOriginalInputCustodyReply = r''' if _input_retired is not True:raise ValueError('input_retirement_unproven')
 if not _sdk_verified:raise ValueError('sdk_unverified')
 reply=json.dumps(dict(version=1,scope='asg-joint-original-input-custody-precheck',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5,prechecked_modules=4,owner_matched=True,owner_closed=True,sdk_identity_matched=True,input_parent_count=2,input_retired=True,sdk_identity_sha256=hashlib.sha256(_data['sdk_identity'].encode('utf-8')).hexdigest(),nested_request_sha256=hashlib.sha256(_nested.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n'
''';
const importedJointDartOriginalInputCustodyPrecheck =
    '$_originalParentCapturePrefix$_jointCapturedParentStop$_jointParentPurpose$_originalParentCaptureBody$_jointCapturedModulesLoad$_jointReadonlyCapsuleAcquireBind$_jointCapturedSdkRead$_jointOriginalInputCustody$_jointReadonlyCapsuleClose$_jointCapturedModulesRestore$_jointOriginalInputCustodyReply$_originalParentCaptureTail$_jointCapturedPrecheckFinish$_importedLinkedDartStagingDrain';

const _jointOutputInputPrelude = r''' class ExactReleaseEOF:
     def __init__(self, expected):
         if type(expected) is not bytes or not expected or len(expected)>1024:
             raise ValueError('release_expected')
         self.expected,self.buffer,self.complete,self.failed=expected,b'',False,False
     def feed(self, chunk):
         if self.failed or self.complete or type(chunk) is not bytes or not chunk:
             self.failed=True;raise ValueError('release_chunk_phase')
         if len(chunk)>len(self.expected)-len(self.buffer):
             self.failed=True;raise ValueError('release_trailing')
         self.buffer+=chunk
         if not self.expected.startswith(self.buffer):
             self.failed=True;raise ValueError('release_prefix')
     def eof(self):
         if self.failed or self.complete or self.buffer!=self.expected:
             self.failed=True;raise ValueError('release_eof')
         self.complete=True
     def cancel(self):
         self.failed=True

 class SealedInputMetadata:
     """Pure metadata equality only. Native origin/epoch must be checked separately."""
     @staticmethod
     def from_native(value):
         if type(value) is not list or len(value)!=9:
             raise ValueError('input_pipe_wire')
         inode=value[1]
         if (type(inode) is not str or not 1<=len(inode)<=20
             or any(c not in '0123456789' for c in inode)
             or len(inode)>1 and inode[0]=='0'):
             raise ValueError('input_pipe_inode_wire')
         number=int(inode)
         if not 0<number<=18446744073709551615:
             raise ValueError('input_pipe_inode_range')
         return SealedInputMetadata((value[0],number,*value[2:]))
     def __init__(self, expected):
         # dev, ino, mode, nlink, uid, gid, accessmode, nonblocking, inheritable.
         if (type(expected) is not tuple or len(expected)!=9
             or any(type(x) is not int or x<0 for x in expected[:7])
             or expected[1]==0 or expected[2]&0o170000!=0o010000
             or expected[3]!=0 or expected[6]!=0
             or expected[7] is not True or expected[8] is not True):
             raise ValueError('input_pipe_seal')
         self.expected=expected
     def check(self, observed):
         if (type(observed) is not tuple or len(observed)!=9
             or any(type(x) is not int for x in observed[:7])
             or any(type(x) is not bool for x in observed[7:])
             or observed!=self.expected):
             raise ValueError('input_pipe_changed')
 _joint_output_input_epoch=object()
 _joint_output_input_metadata=SealedInputMetadata.from_native(_joint_output_carrier['stdin'])
 _joint_output_input_expected=_joint_output_input_metadata.expected
 _joint_output_input_seal_key=object()
 _joint_output_input_seal_instance=[None]
 _joint_output_input_capture_attempted=False
 def _joint_output_input_observation():
  _check()
  info=os.fstat(0);status=fcntl.fcntl(0,fcntl.F_GETFL)
  value=(info.st_dev,info.st_ino,info.st_mode,info.st_nlink,info.st_uid,info.st_gid,
    status&os.O_ACCMODE,bool(status&os.O_NONBLOCK),os.get_inheritable(0))
  _joint_output_input_metadata.check(value)
  _check()
  return value
 class _JointOutputInputSeal:
  def __init__(self,key):
   global _joint_output_input_capture_attempted
   if key is not _joint_output_input_seal_key or _joint_output_input_capture_attempted:raise ValueError('output_input_constructor')
   _joint_output_input_capture_attempted=True
   _joint_output_input_observation()
  def require_current(self):
   if (self is not _joint_output_input_seal_instance[0]
       or _joint_output_input_epoch is not _joint_output_original_input_epoch
       or sys.argv[1]!=_joint_output_carrier['context']):raise ValueError('output_input_lifetime')
   _joint_output_input_observation()
 _joint_output_original_input_epoch=_joint_output_input_epoch
 _joint_output_input_seal=_JointOutputInputSeal(_joint_output_input_seal_key)
 _joint_output_input_seal_instance[0]=_joint_output_input_seal
 _joint_output_original_input_seal=_joint_output_input_seal
 sys.argv[1]=_joint_output_carrier['context']
 def _require_joint_output_input_seal(seal,epoch):
  if (seal is not _joint_output_original_input_seal or epoch is not _joint_output_original_input_epoch
      or _joint_output_input_seal is not seal or _joint_output_input_epoch is not epoch):raise ValueError('output_input_epoch')
  seal.require_current()
 _require_joint_output_input_seal(_joint_output_input_seal,_joint_output_input_epoch)
''';
const _jointOutputReleaseConsumer = r'''   _joint_output_origin_created=False
   def _make_joint_output_release_origin():
       """Private fixed-entry release consumer. No callback, FD or restore arguments.
       This precheck performs NO mkdir/write and cannot mint a writable grant.
       """
       global _joint_output_origin_created
       if _joint_output_origin_created:
           raise ValueError('output_origin_repeated')
       _joint_output_origin_created = True
       key, instance = object(), [None]
       state = dict(constructed=False, prepare_attempted=False, prepared=False,
                    read_attempted=False, received=False, gate_attempted=False, gate_used=False, invalidated=False,
                    policy=None, original_observation=None, expected=None)
       originals, ledger, sources, modules, context = _original, _fds, _sources, _modules, c
       context_text, full_text, nested_text = raw, _sources['request.json'], _nested
       names = ('imported_linked_dart_diagnostics', 'imported_linked_commit_edit_comparison',
                'imported_linked_commit_copy_recheck', 'prepare_self_candidate')
       module_objects = tuple(modules[name] for name in names)
       owner, sdk, owner_state = _owner, _selected_sdk, _owner_state
       parent_epochs = tuple(ledger.get(fd) for fd in (90, 91, 92))
       parent_stamps = tuple(originals[fd] for fd in (90, 91, 92))
       fence = _snapshot_fence
       policy_class = diagnostic._JointOutputRoleCompatibility
       held_class, snapshot_class = diagnostic._JointOutputHeldObservation, diagnostic._JointOutputRoleSnapshot
       packet_function, matcher_class = diagnostic._joint_output_release_packet, diagnostic._JointOutputReleaseMatcher
       # Native-only new-purpose bootstrap must install this private seal first.
       input_seal = globals().get('_joint_output_input_seal')
       input_epoch = globals().get('_joint_output_input_epoch')
       input_guard = _require_joint_output_input_seal
       sdk_class, owner_profile = diagnostic.SdkAcquisition, diagnostic._JointReadonlyAcquisitionProfile
       parser_bindings = diagnostic._joint_readonly_module_bindings(comparison, reader)
       parser_guard, stop_method = diagnostic._require_joint_readonly_module_bindings, candidate.check_stop

       def fail(reason):
           state['invalidated'] = True
           raise ValueError(reason)

       def binding():
           if (_require_joint_output_input_seal is not input_guard
                   or state['invalidated'] or _original is not originals or _fds is not ledger
                   or _sources is not sources or _modules is not modules or c is not context
                   or raw != context_text or _nested != nested_text or sources['request.json'] != full_text
                   or json.dumps(context, ensure_ascii=False, separators=(',', ':')) != context_text
                   or hashlib.sha256(full_text.encode('utf-8')).hexdigest() != context['request_sha256']
                   or tuple(originals[fd] for fd in (90, 91, 92)) != parent_stamps
                   or tuple(modules[name] for name in names) != module_objects
                   or (diagnostic, comparison, reader, candidate) != module_objects
                   or _snapshot_fence is not fence
                   or any(epoch is None or ledger.get(fd) is not epoch for fd,epoch in zip((90,91,92),parent_epochs))):
               fail('output_origin_binding')
           for name, module in zip(names, module_objects):
               if sys.modules.get('asg_snapshot_' + name) is not module:
                   fail('output_origin_module')
           if (diagnostic._JointOutputRoleCompatibility is not policy_class
                   or diagnostic._JointOutputHeldObservation is not held_class
                   or diagnostic._JointOutputRoleSnapshot is not snapshot_class
                   or diagnostic._joint_output_release_packet is not packet_function
                   or diagnostic._JointOutputReleaseMatcher is not matcher_class
                   or policy_class.__init__.__globals__ is not diagnostic.__dict__
                   or packet_function.__globals__ is not diagnostic.__dict__
                   or diagnostic.SdkAcquisition is not sdk_class
                   or diagnostic._JointReadonlyAcquisitionProfile is not owner_profile
                   or diagnostic._require_joint_readonly_module_bindings is not parser_guard
                   or candidate.check_stop is not stop_method
                   or stop_method.__globals__ is not candidate.__dict__):
               fail('output_origin_globals')
           parser_guard(comparison, reader, parser_bindings)
           candidate.check_stop()

       def scope():
           binding()
           if (_sdk_verified is not True
                   or owner is None or sdk is None or _owner is not owner or _selected_sdk is not sdk
                   or _owner_state is not owner_state or owner_state.get('sdk_owner') is not owner
                   or owner_state.get('sdk_invalidated') or not owner._copies_matching
                   or owner._closed or owner.uncertain or not isinstance(owner, owner_profile)
                   or type(sdk) is not sdk_class or sdk.owner is not owner):
               fail('output_origin_phase')
           fence()
           owner.check()
           owner.fence(sdk)
           binding()

       def observe_sealed_role():
           # Deliberately EMPTY-role only. A mutable-role observer/writer is not
           # implemented or admitted by this release precheck.
           scope()
           policy = state['policy']
           if policy is not None and policy.phase not in ('sealed', 'released'):
               fail('output_observation_phase')
           _catalog(90, set(_names) | {'request.json'})
           _catalog(91, {_stage_name})
           _catalog(92, set())
           parents = tuple(held_class(_sig(os.fstat(fd)), _path(fd), os.get_inheritable(fd)) for fd in (90, 91, 92))
           stage_entry = _sig(os.stat(_stage_name, dir_fd=91, follow_symlinks=False))
           entries = tuple((name, _sig(os.stat(name, dir_fd=90, follow_symlinks=False))) for name in sorted(_captured))
           result = snapshot_class(parents, stage_entry, entries, tuple(_names) + ('request.json',), (_stage_name,), ())
           scope()
           return result

       class Origin:
           def __init__(self, supplied):
               if supplied is not key or state['constructed']:
                   fail('output_origin_constructor')
               state['constructed'] = True
           def prepare(self):
               if self is not instance[0] or state['prepare_attempted']:
                   fail('output_prepare_repeated')
               state['prepare_attempted'] = True  # Before any fallible original fence.
               scope()
               original = observe_sealed_role()
               pid = os.getpid()
               expected = packet_function(pid=pid, nonce=context['nonce'],
                   context_sha256=hashlib.sha256(context_text.encode('utf-8')).hexdigest(),
                   request_sha256=context['request_sha256'], staging_identity=originals[92][:2])
               policy = policy_class(original, expected)
               scope()
               state['original_observation'], state['expected'], state['policy'] = original, expected, policy
               state['prepared'] = True
           def read_release_once(self):
               if self is not instance[0] or not state['prepared'] or state['read_attempted']:
                   fail('output_release_phase')
               state['read_attempted'] = True
               try:
                   scope()
                   if input_seal is None or input_epoch is None:
                       fail('output_input_unsealed')
                   # Explicit native setup is NOT implemented by this prototype.
                   # Fail closed rather than change flags on an unproved endpoint.
                   _require_joint_output_input_seal(input_seal, input_epoch)
                   codec = ExactReleaseEOF(state['expected'])
                   while not codec.complete:
                       _check()
                       binding()
                       _require_joint_output_input_seal(input_seal, input_epoch)
                       remaining = len(codec.expected) - len(codec.buffer)
                       try: chunk = os.read(0, min(256, remaining) if remaining else 1)
                       except BlockingIOError:
                           time.sleep(0.005)
                           continue
                       if not chunk:
                           codec.eof()
                           break
                       codec.feed(chunk)
                   _check()
                   _require_joint_output_input_seal(input_seal, input_epoch)
                   scope()
                   state['policy'].accept_release(codec.buffer)
                   state['policy'].current(observe_sealed_role())
                   state['received'] = True
               except BaseException:
                   state['invalidated'] = True
                   raise
           def before_first_write(self):
               if self is not instance[0] or not state['received'] or state['gate_attempted']:
                   fail('output_write_gate')
               state['gate_attempted'] = True
               try:
                   scope()
                   policy = state['policy']
                   if policy.phase != 'released' or not policy.matcher.complete or policy.matcher.failed or policy.stopped:
                       fail('output_release_unproven')
                   policy.current(observe_sealed_role())
                   state['gate_used'] = True
               except BaseException:
                   state['invalidated'] = True
                   raise
               # No write callback, descriptor, policy object or grant is returned.
           def verify_no_output(self):
               if self is not instance[0] or not state['gate_used']:
                   fail('output_no_output_phase')
               scope()
               observed = observe_sealed_role()
               state['policy'].current(observed)
               if observed != state['original_observation']:
                   fail('output_unexpected_mutation')
               return True
       instance[0] = Origin(key)
       return instance[0]
   _output_release_origin=_make_joint_output_release_origin()
   _output_release_origin.prepare()
   _ready=json.dumps(dict(version=1,scope='asg-joint-original-output-release-ready',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5,prechecked_modules=4,owner_matched=True,owner_closed=False,sdk_identity_matched=True,sdk_identity_sha256=hashlib.sha256(_data['sdk_identity'].encode('utf-8')).hexdigest(),nested_request_sha256=hashlib.sha256(_nested.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n'
   if len(_ready.encode('utf-8'))>2048:raise ValueError('output_ready_bound')
   _check();_require_joint_output_input_seal(_joint_output_input_seal,_joint_output_input_epoch)
   sys.stdout.write(_ready);sys.stdout.flush()
   _output_release_origin.read_release_once()
   _output_release_origin.before_first_write()
   _output_release_bound=_output_release_origin.verify_no_output()
''';
const _jointOutputReleaseReply = r''' if _output_release_bound is not True:raise ValueError('output_release_unbound')
 if not _sdk_verified:raise ValueError('sdk_unverified')
 reply=json.dumps(dict(version=1,scope='asg-joint-original-output-release-precheck',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5,prechecked_modules=4,owner_matched=True,owner_closed=True,sdk_identity_matched=True,sdk_identity_sha256=hashlib.sha256(_data['sdk_identity'].encode('utf-8')).hexdigest(),nested_request_sha256=hashlib.sha256(_nested.encode('utf-8')).hexdigest(),release_bound=True,output_created=False,writable_grant=False),separators=(',',':'))+'\n'
''';
const _jointOutputCarrierUnwrap = r'''import sys,json
try:
 _joint_output_carrier_text=sys.argv[1]
 def _joint_output_unique(pairs):
  value={}
  for key,item in pairs:
   if key in value:raise ValueError('output_input_duplicate')
   value[key]=item
  return value
 if type(_joint_output_carrier_text) is not str or len(_joint_output_carrier_text.encode('utf-8'))>8192:raise ValueError('output_input_carrier_bound')
 _joint_output_carrier=json.loads(_joint_output_carrier_text,object_pairs_hook=_joint_output_unique)
 if (type(_joint_output_carrier) is not dict or tuple(_joint_output_carrier)!=('version','scope','context','stdin')
     or type(_joint_output_carrier['version']) is not int or _joint_output_carrier['version']!=1
     or _joint_output_carrier['scope']!='asg-joint-original-output-input-carrier'
     or json.dumps(_joint_output_carrier,ensure_ascii=False,separators=(',',':'))!=_joint_output_carrier_text
     or type(_joint_output_carrier['context']) is not str
     or not 0<len(_joint_output_carrier['context'].encode('utf-8'))<=8192
     or type(_joint_output_carrier['stdin']) is not list):raise ValueError('output_input_carrier')
 sys.argv[1]=_joint_output_carrier['context']
except BaseException:
 sys.stderr.write('Joint output input carrier unavailable.\n');sys.exit(2)
''';
const importedJointDartOutputReleasePrecheck =
    '$_jointOutputCarrierUnwrap$_originalParentCapturePrefix$_jointCapturedParentStop$_jointOutputInputPrelude$_jointParentPurpose$_originalParentCaptureBody$_jointCapturedModulesLoad$_jointReadonlyCapsuleAcquireBind$_jointCapturedSdkRead$_jointOutputReleaseConsumer$_jointReadonlyCapsuleClose$_jointCapturedModulesRestore$_jointOutputReleaseReply$_originalParentCaptureTail$_jointCapturedPrecheckFinish$_importedLinkedDartStagingDrain';

const _jointFactoredOutputInputPrelude = r''' class SealedInputMetadata:
     """Pure metadata equality only. Native origin/epoch must be checked separately."""
     @staticmethod
     def from_native(value):
         if type(value) is not list or len(value)!=9:
             raise ValueError('input_pipe_wire')
         inode=value[1]
         if (type(inode) is not str or not 1<=len(inode)<=20
             or any(c not in '0123456789' for c in inode)
             or len(inode)>1 and inode[0]=='0'):
             raise ValueError('input_pipe_inode_wire')
         number=int(inode)
         if not 0<number<=18446744073709551615:
             raise ValueError('input_pipe_inode_range')
         return SealedInputMetadata((value[0],number,*value[2:]))
     def __init__(self, expected):
         # dev, ino, mode, nlink, uid, gid, accessmode, nonblocking, inheritable.
         if (type(expected) is not tuple or len(expected)!=9
             or any(type(x) is not int or x<0 for x in expected[:7])
             or expected[1]==0 or expected[2]&0o170000!=0o010000
             or expected[3]!=0 or expected[6]!=0
             or expected[7] is not True or expected[8] is not True):
             raise ValueError('input_pipe_seal')
         self.expected=expected
     def check(self, observed):
         if (type(observed) is not tuple or len(observed)!=9
             or any(type(x) is not int for x in observed[:7])
             or any(type(x) is not bool for x in observed[7:])
             or observed!=self.expected):
             raise ValueError('input_pipe_changed')
 _joint_output_input_epoch=object()
 _joint_output_input_metadata=SealedInputMetadata.from_native(_joint_output_carrier['stdin'])
 _joint_output_input_expected=_joint_output_input_metadata.expected
 _joint_output_input_seal_key=object()
 _joint_output_input_seal_instance=[None]
 _joint_output_input_capture_attempted=False
 def _joint_output_input_observation():
  _check()
  info=os.fstat(0);status=fcntl.fcntl(0,fcntl.F_GETFL)
  value=(info.st_dev,info.st_ino,info.st_mode,info.st_nlink,info.st_uid,info.st_gid,
    status&os.O_ACCMODE,bool(status&os.O_NONBLOCK),os.get_inheritable(0))
  _joint_output_input_metadata.check(value)
  _check()
  return value
 class _JointOutputInputSeal:
  def __init__(self,key):
   global _joint_output_input_capture_attempted
   if key is not _joint_output_input_seal_key or _joint_output_input_capture_attempted:raise ValueError('output_input_constructor')
   _joint_output_input_capture_attempted=True
   _joint_output_input_observation()
  def require_current(self):
   if (self is not _joint_output_input_seal_instance[0]
       or _joint_output_input_epoch is not _joint_output_original_input_epoch
       or sys.argv[1]!=_joint_output_carrier['context']):raise ValueError('output_input_lifetime')
   _joint_output_input_observation()
 _joint_output_original_input_epoch=_joint_output_input_epoch
 _joint_output_input_seal=_JointOutputInputSeal(_joint_output_input_seal_key)
 _joint_output_input_seal_instance[0]=_joint_output_input_seal
 _joint_output_original_input_seal=_joint_output_input_seal
 sys.argv[1]=_joint_output_carrier['context']
 def _require_joint_output_input_seal(seal,epoch):
  if (seal is not _joint_output_original_input_seal or epoch is not _joint_output_original_input_epoch
      or _joint_output_input_seal is not seal or _joint_output_input_epoch is not epoch):raise ValueError('output_input_epoch')
  seal.require_current()
 _require_joint_output_input_seal(_joint_output_input_seal,_joint_output_input_epoch)
''';
const _jointFactoredOutputReleaseConsumer =
    r'''   _joint_output_origin_created=False
   def _make_joint_output_release_origin():
       """Private fixed-entry release consumer. No callback, FD or restore arguments.
       This precheck performs NO mkdir/write and cannot mint a writable grant.
       """
       global _joint_output_origin_created
       if _joint_output_origin_created:
           raise ValueError('output_origin_repeated')
       _joint_output_origin_created = True
       key, instance = object(), [None]
       state = dict(constructed=False, prepare_attempted=False, prepared=False,
                    read_attempted=False, received=False, gate_attempted=False, gate_used=False, invalidated=False,
                    policy=None, original_observation=None, expected=None)
       originals, ledger, sources, modules, context = _original, _fds, _sources, _modules, c
       context_text, full_text, nested_text = raw, _sources['request.json'], _nested
       names = ('imported_linked_dart_diagnostics', 'imported_linked_commit_edit_comparison',
                'imported_linked_commit_copy_recheck', 'prepare_self_candidate')
       module_objects = tuple(modules[name] for name in names)
       owner, sdk, owner_state = _owner, _selected_sdk, _owner_state
       parent_epochs = tuple(ledger.get(fd) for fd in (90, 91, 92))
       parent_stamps = tuple(originals[fd] for fd in (90, 91, 92))
       fence = _snapshot_fence
       policy_class = diagnostic._JointOutputRoleCompatibility
       held_class, snapshot_class = diagnostic._JointOutputHeldObservation, diagnostic._JointOutputRoleSnapshot
       packet_function, matcher_class = diagnostic._joint_output_release_packet, diagnostic._JointOutputReleaseMatcher
       # Native-only new-purpose bootstrap must install this private seal first.
       input_seal = globals().get('_joint_output_input_seal')
       input_epoch = globals().get('_joint_output_input_epoch')
       input_guard = _require_joint_output_input_seal
       sdk_class, owner_profile = diagnostic.SdkAcquisition, diagnostic._JointReadonlyAcquisitionProfile
       parser_bindings = diagnostic._joint_readonly_module_bindings(comparison, reader)
       parser_guard, stop_method = diagnostic._require_joint_readonly_module_bindings, candidate.check_stop
       binding_verifier = diagnostic._joint_output_original_bindings_current
       eof_class = diagnostic._JointOutputExactReleaseEOF
       binding_capsule = (originals, ledger, sources, modules, context, context_text,
           full_text, nested_text, names, module_objects, parent_epochs, parent_stamps,
           fence, policy_class, held_class, snapshot_class, packet_function, matcher_class,
           sdk_class, owner_profile, parser_bindings, parser_guard, stop_method, input_guard)

       def fail(reason):
           state['invalidated'] = True
           raise ValueError(reason)

       def binding():
               if (state['invalidated']
                       or diagnostic._joint_output_original_bindings_current is not binding_verifier
                       or diagnostic._JointOutputExactReleaseEOF is not eof_class
                       or binding_verifier.__globals__ is not diagnostic.__dict__
                       or eof_class.feed.__globals__ is not diagnostic.__dict__):
                   fail('output_origin_globals')
               try:
                   binding_verifier(globals(), binding_capsule)
                   candidate.check_stop()
               except BaseException:
                   state['invalidated'] = True
                   raise

       def scope():
           binding()
           if (_sdk_verified is not True
                   or owner is None or sdk is None or _owner is not owner or _selected_sdk is not sdk
                   or _owner_state is not owner_state or owner_state.get('sdk_owner') is not owner
                   or owner_state.get('sdk_invalidated') or not owner._copies_matching
                   or owner._closed or owner.uncertain or not isinstance(owner, owner_profile)
                   or type(sdk) is not sdk_class or sdk.owner is not owner):
               fail('output_origin_phase')
           fence()
           owner.check()
           owner.fence(sdk)
           binding()

       def observe_sealed_role():
           # Deliberately EMPTY-role only. A mutable-role observer/writer is not
           # implemented or admitted by this release precheck.
           scope()
           policy = state['policy']
           if policy is not None and policy.phase not in ('sealed', 'released'):
               fail('output_observation_phase')
           _catalog(90, set(_names) | {'request.json'})
           _catalog(91, {_stage_name})
           _catalog(92, set())
           parents = tuple(held_class(_sig(os.fstat(fd)), _path(fd), os.get_inheritable(fd)) for fd in (90, 91, 92))
           stage_entry = _sig(os.stat(_stage_name, dir_fd=91, follow_symlinks=False))
           entries = tuple((name, _sig(os.stat(name, dir_fd=90, follow_symlinks=False))) for name in sorted(_captured))
           result = snapshot_class(parents, stage_entry, entries, tuple(_names) + ('request.json',), (_stage_name,), ())
           scope()
           return result

       class Origin:
           def __init__(self, supplied):
               if supplied is not key or state['constructed']:
                   fail('output_origin_constructor')
               state['constructed'] = True
           def prepare(self):
               if self is not instance[0] or state['prepare_attempted']:
                   fail('output_prepare_repeated')
               state['prepare_attempted'] = True  # Before any fallible original fence.
               scope()
               original = observe_sealed_role()
               pid = os.getpid()
               expected = packet_function(pid=pid, nonce=context['nonce'],
                   context_sha256=hashlib.sha256(context_text.encode('utf-8')).hexdigest(),
                   request_sha256=context['request_sha256'], staging_identity=originals[92][:2])
               policy = policy_class(original, expected)
               scope()
               state['original_observation'], state['expected'], state['policy'] = original, expected, policy
               state['prepared'] = True
           def read_release_once(self):
               if self is not instance[0] or not state['prepared'] or state['read_attempted']:
                   fail('output_release_phase')
               state['read_attempted'] = True
               try:
                   scope()
                   if input_seal is None or input_epoch is None:
                       fail('output_input_unsealed')
                   # Explicit native setup is NOT implemented by this prototype.
                   # Fail closed rather than change flags on an unproved endpoint.
                   _require_joint_output_input_seal(input_seal, input_epoch)
                   codec = eof_class(state['expected'])
                   while not codec.complete:
                       _check()
                       binding()
                       _require_joint_output_input_seal(input_seal, input_epoch)
                       remaining = len(codec.expected) - len(codec.buffer)
                       try: chunk = os.read(0, min(256, remaining) if remaining else 1)
                       except BlockingIOError:
                           time.sleep(0.005)
                           continue
                       if not chunk:
                           codec.eof()
                           break
                       codec.feed(chunk)
                   _check()
                   _require_joint_output_input_seal(input_seal, input_epoch)
                   scope()
                   state['policy'].accept_release(codec.buffer)
                   state['policy'].current(observe_sealed_role())
                   state['received'] = True
               except BaseException:
                   state['invalidated'] = True
                   raise
           def before_first_write(self):
               if self is not instance[0] or not state['received'] or state['gate_attempted']:
                   fail('output_write_gate')
               state['gate_attempted'] = True
               try:
                   scope()
                   policy = state['policy']
                   if policy.phase != 'released' or not policy.matcher.complete or policy.matcher.failed or policy.stopped:
                       fail('output_release_unproven')
                   policy.current(observe_sealed_role())
                   state['gate_used'] = True
               except BaseException:
                   state['invalidated'] = True
                   raise
               # No write callback, descriptor, policy object or grant is returned.
           def verify_no_output(self):
               if self is not instance[0] or not state['gate_used']:
                   fail('output_no_output_phase')
               scope()
               observed = observe_sealed_role()
               state['policy'].current(observed)
               if observed != state['original_observation']:
                   fail('output_unexpected_mutation')
               return True
       instance[0] = Origin(key)
       return instance[0]
   _output_release_origin=_make_joint_output_release_origin()
   _output_release_origin.prepare()
   _ready=json.dumps(dict(version=1,scope='asg-joint-original-output-release-ready',pid=os.getpid(),nonce=c['nonce'],context_sha256=hashlib.sha256(raw.encode('utf-8')).hexdigest(),request_sha256=c['request_sha256'],transport=list(_original[90]),workspace=list(_original[91]),staging=list(_original[92]),captured_files=5,prechecked_modules=4,owner_matched=True,owner_closed=False,sdk_identity_matched=True,sdk_identity_sha256=hashlib.sha256(_data['sdk_identity'].encode('utf-8')).hexdigest(),nested_request_sha256=hashlib.sha256(_nested.encode('utf-8')).hexdigest()),separators=(',',':'))+'\n'
   if len(_ready.encode('utf-8'))>2048:raise ValueError('output_ready_bound')
   _check();_require_joint_output_input_seal(_joint_output_input_seal,_joint_output_input_epoch)
   sys.stdout.write(_ready);sys.stdout.flush()
   _output_release_origin.read_release_once()
   _output_release_origin.before_first_write()
   _output_release_bound=_output_release_origin.verify_no_output()
''';
const importedJointDartFactoredOutputReleasePrecheck =
    '$_jointOutputCarrierUnwrap$_originalParentCapturePrefix$_jointCapturedParentStop$_jointFactoredOutputInputPrelude$_jointParentPurpose$_originalParentCaptureBody$_jointCapturedModulesLoad$_jointReadonlyCapsuleAcquireBind$_jointCapturedSdkRead$_jointFactoredOutputReleaseConsumer$_jointReadonlyCapsuleClose$_jointCapturedModulesRestore$_jointOutputReleaseReply$_originalParentCaptureTail$_jointCapturedPrecheckFinish$_importedLinkedDartStagingDrain';

const _jointMarkerCarrierUnwrap = r'''import sys,json
try:
 _joint_output_carrier_text=sys.argv[1]
 def _joint_output_unique(pairs):
  value={}
  for key,item in pairs:
   if key in value:raise ValueError('output_input_duplicate')
   value[key]=item
  return value
 if type(_joint_output_carrier_text) is not str or len(_joint_output_carrier_text.encode('utf-8'))>8192:raise ValueError('output_input_carrier_bound')
 _joint_output_carrier=json.loads(_joint_output_carrier_text,object_pairs_hook=_joint_output_unique)
 if (type(_joint_output_carrier) is not dict or tuple(_joint_output_carrier)!=('version','scope','context','stdin')
     or type(_joint_output_carrier['version']) is not int or _joint_output_carrier['version']!=1
     or _joint_output_carrier['scope']!='asg-joint-original-marker-input-carrier'
     or json.dumps(_joint_output_carrier,ensure_ascii=False,separators=(',',':'))!=_joint_output_carrier_text
     or type(_joint_output_carrier['context']) is not str
     or not 0<len(_joint_output_carrier['context'].encode('utf-8'))<=8192
     or type(_joint_output_carrier['stdin']) is not list):raise ValueError('output_input_carrier')
 sys.argv[1]=_joint_output_carrier['context']
except BaseException:
 sys.stderr.write('Joint output input carrier unavailable.\n');sys.exit(2)
''';
const _jointMarkerSnapshotBridge = r'''  _joint_marker_origin=None
  _joint_marker_strict_fence=_snapshot_fence
  def _snapshot_fence():
   if _joint_marker_origin is None:_joint_marker_strict_fence()
   else:_joint_marker_origin.role_fence()
''';
// Marker attempts are retained before fallible original fences. Its private
// gates return no descriptor, writer, policy object or grant. Native input seal
// setup is implemented by the closed marker purpose; it is not a DTO capability.
const _jointMarkerProbeConsumer = r'''   _joint_output_origin_created=False
   def _make_joint_output_release_origin():
       """Private fixed-entry release consumer. No callback, FD or restore arguments.
       Only explicit release permits the fixed literal marker in original staging.
       """
       global _joint_output_origin_created
       if _joint_output_origin_created:
           raise ValueError('output_origin_repeated')
       _joint_output_origin_created = True
       key, instance = object(), [None]
       state = dict(child=None, marker=None, removed=False, child_retirement=None, unlinked=False, creation_attempted=False, written=0, verified=False, finished=False, constructed=False, prepare_attempted=False, prepared=False,
                    read_attempted=False, received=False, gate_attempted=False, invalidated=False,
                    policy=None, original_observation=None, expected=None)
       originals, ledger, context = _original, _fds, c
       context_text = raw
       owner, sdk, owner_state = _owner, _selected_sdk, _owner_state
       fence = _snapshot_fence
       policy_class = diagnostic._joint_marker_new_policy
       held_class, snapshot_class = diagnostic._JointOutputHeldObservation, diagnostic._JointOutputRoleSnapshot
       # Native-only new-purpose bootstrap must install this private seal first.
       input_seal = globals().get('_joint_output_input_seal')
       input_epoch = globals().get('_joint_output_input_epoch')
       sdk_class, owner_profile = diagnostic.SdkAcquisition, diagnostic._JointReadonlyAcquisitionProfile
       binding_verifier = diagnostic._joint_marker_bindings_current
       eof_class = diagnostic._JointOutputExactReleaseEOF
       binding_capsule = diagnostic._joint_marker_capture_bindings(globals())

       def fail(reason):
           state['invalidated'] = True
           raise ValueError(reason)

       def binding():
           identity_current()
           candidate.check_stop()

       def scope():
           binding()
           if (_sdk_verified is not True
                   or owner is None or sdk is None or _owner is not owner or _selected_sdk is not sdk
                   or _owner_state is not owner_state or owner_state.get('sdk_owner') is not owner
                   or owner_state.get('sdk_invalidated') or not owner._copies_matching
                   or owner._closed or owner.uncertain or not isinstance(owner, owner_profile)
                   or type(sdk) is not sdk_class or sdk.owner is not owner):
               fail('output_origin_phase')
           fence()
           owner.check()
           owner.fence(sdk)
           binding()

       def observe_role():
           # Private fixed-entry method; no caller observation/FD/path arguments.
           policy = state['policy']
           def names(fd):
               diagnostic._joint_marker_descriptor_headroom(len(owner.fds), len(owner.scans), len(private_epochs))
               scan = os.scandir(fd)
               try:
                   values = []
                   for entry in scan:
                       if len(values) >= 6 or entry.name in values:
                           raise ValueError('output_catalog_bound')
                       values.append(entry.name)
                   return tuple(values)
               finally:
                   try:
                       scan.close()
                   except BaseException:
                       raise diagnostic._joint_marker_scan_refusal(policy)
           parents = tuple(held_class(_sig(os.fstat(fd)), _path(fd),
                                      os.get_inheritable(fd)) for fd in (90, 91, 92))
           stage_entry = _sig(os.stat(_stage_name, dir_fd=91, follow_symlinks=False))
           sources = tuple((name, _sig(os.stat(name, dir_fd=90, follow_symlinks=False)))
                           for name in sorted(_captured))
           child = child_entry = marker = marker_entry = None
           child_catalog = ()
           if state['child'] is not None and not state['removed']:
               child_fd, child_epoch = state['child']
               output_witness('child')
               child = held_class(_sig(os.fstat(child_fd)), _path(child_fd),
                                  os.get_inheritable(child_fd))
               child_entry = _sig(os.stat(policy.child_name, dir_fd=92, follow_symlinks=False))
               child_catalog = names(child_fd)
               if state['marker'] is not None and not state['unlinked']:
                   marker_fd, marker_epoch = state['marker']
                   output_witness('marker')
                   marker = held_class(_sig(os.fstat(marker_fd)), _path(marker_fd),
                                       os.get_inheritable(marker_fd))
                   marker_entry = _sig(os.stat(policy.marker_name, dir_fd=child_fd,
                                              follow_symlinks=False))
           observed = snapshot_class(parents, stage_entry, sources, names(90),
                                     names(91), names(92), child, child_entry,
                                     child_catalog, marker, marker_entry)
           return observed

       private_epochs = {}
       strict_capture_fence = _joint_marker_strict_fence
       restoration = (_previous, _missing)
       def identity_current():
           if (state['invalidated'] or _joint_marker_origin is not instance[0]
                   or diagnostic._joint_marker_bindings_current is not binding_verifier
                   or diagnostic._JointOutputExactReleaseEOF is not eof_class
                   or binding_verifier.__globals__ is not diagnostic.__dict__
                   or eof_class.feed.__globals__ is not diagnostic.__dict__):
               raise ValueError('marker_invalidated')
           binding_verifier(globals(), binding_capsule)
       def retain_private(label, fd):
           if type(fd) is not int or fd < 3 or fd in ledger or len(private_epochs) >= 2:
               state['policy'].unknown()
               raise ValueError('marker_descriptor')
           ledger[fd] = None
           epoch = object()
           state[label] = (fd, epoch)
           binding()
           info = os.fstat(fd)
           birth = (info.st_dev, info.st_ino)
           ledger[fd] = birth
           private_epochs[fd] = (epoch, birth)
           if os.get_inheritable(fd):
               state['policy'].unknown()
               raise ValueError('marker_inheritable')
       def output_witness(label):
           fd, epoch = state[label]
           record = private_epochs.get(fd)
           if record is None or record[0] is not epoch or ledger.get(fd) is not record[1]:
               state['policy'].unknown()
               raise ValueError('marker_close_epoch')
           return fd
       def close_private(label):
           fd = output_witness(label)
           if label == 'child':
               diagnostic._joint_marker_removal_ready(state)
               try: os.stat(state['policy'].child_name, dir_fd=92, follow_symlinks=False)
               except FileNotFoundError as error:
                   if error.errno != errno.ENOENT: raise diagnostic._joint_marker_absence_refusal(state)
               else: raise diagnostic._joint_marker_absence_refusal(state)
               diagnostic._joint_marker_removed_directory(state, _sig(os.fstat(fd)), observe_role())
           elif os.fstat(fd).st_nlink != 0:
               state['policy'].unknown()
               raise ValueError('marker_not_removed')
           _retire(fd)
           private_epochs.pop(fd)
           state[label] = None
       def cleanup_identity_current():
           identity_current()
           if _uncertain or state['policy'].uncertain or state['policy'].invalidated:
               raise ValueError('marker_cleanup_unknown')
           state['policy'].inputs(observe_role())
           identity_current()
       def pending_write_scope(written):
           binding()
           owner.check()
           owner.fence(sdk)
           diagnostic._joint_marker_pending_write_compatible(state['policy'], observe_role(), written)
           binding()
       def cleanup_marker():
           policy = state['policy']
           if policy is None or not state['creation_attempted'] or (state['child'] is None and not state['removed']):
               raise ValueError('marker_cleanup_unprepared')
           if state['child'] is not None:
               output_witness('child')
           cleanup_identity_current()
           if state['marker'] is not None and not state['unlinked']:
               policy.begin_unlink(observe_role())
               os.unlink(policy.marker_name, dir_fd=state['child'][0])
               state['unlinked'] = True
               policy.ack_unlinked(observe_role())
               close_private('marker')
           if state['child'] is not None and not state['removed']:
               cleanup_identity_current()
               diagnostic._joint_marker_begin_remove(state, observe_role())
               os.rmdir(policy.child_name, dir_fd=92)
               state['removed'] = True
               policy.ack_removed(observe_role())
               close_private('child')
           cleanup_identity_current()

       class Origin:
           def __init__(self, supplied):
               if supplied is not key or state['constructed']:
                   fail('output_origin_constructor')
               state['constructed'] = True
           def prepare(self):
               if self is not instance[0] or state['prepare_attempted']:
                   fail('output_prepare_repeated')
               state['prepare_attempted'] = True
               scope()
               original = observe_role()
               pid = os.getpid()
               expected = diagnostic._joint_marker_packet_from_context(pid, context, context_text, originals)
               policy = policy_class(original, expected)
               scope()
               state['original_observation'], state['expected'], state['policy'] = original, expected, policy
               state['prepared'] = True
           def read_release_once(self):
               if self is not instance[0] or not state['prepared'] or state['read_attempted']:
                   fail('output_release_phase')
               state['read_attempted'] = True
               try:
                   scope()
                   if input_seal is None or input_epoch is None:
                       fail('output_input_unsealed')
                   _require_joint_output_input_seal(input_seal, input_epoch)
                   codec = eof_class(state['expected'])
                   while not codec.complete:
                       _check()
                       binding()
                       _require_joint_output_input_seal(input_seal, input_epoch)
                       remaining = len(codec.expected) - len(codec.buffer)
                       try: chunk = os.read(0, min(256, remaining) if remaining else 1)
                       except BlockingIOError:
                           time.sleep(0.005)
                           continue
                       if not chunk:
                           codec.eof()
                           break
                       codec.feed(chunk)
                   _check()
                   _require_joint_output_input_seal(input_seal, input_epoch)
                   scope()
                   state['policy'].accept_release(codec.buffer)
                   state['policy'].current(observe_role())
                   state['received'] = True
               except BaseException:
                   state['invalidated'] = True
                   raise
           def before_first_write(self):
               if self is not instance[0] or not state['received'] or state['gate_attempted']:
                   fail('output_write_gate')
               state['gate_attempted'] = True
               try:
                   scope()
                   diagnostic._joint_marker_released_observation_compatible(state['policy'], observe_role())
               except BaseException:
                   state['invalidated'] = True
                   raise
           def role_fence(self):
               if self is not instance[0]:
                   fail('marker_instance')
               binding()
               if state['policy'] is None:
                   strict_capture_fence()
               elif state['policy'].phase == 'writing':
                   diagnostic._joint_marker_pending_write_compatible(state['policy'], observe_role(), state['written'])
               else:
                   state['policy'].current(observe_role())
               binding()
           def run_marker(self):
               self.before_first_write()
               policy = state['policy']
               try:
                   scope()
                   policy.begin_create(observe_role())
                   state['creation_attempted'] = True
                   os.mkdir(policy.child_name, 0o700, dir_fd=92)
                   binding()
                   diagnostic._joint_marker_descriptor_headroom(len(owner.fds), len(owner.scans), len(private_epochs))
                   fd = os.open(policy.child_name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=92)
                   retain_private('child', fd)
                   policy.ack_created(observe_role())
                   scope()
                   policy.begin_marker(observe_role())
                   diagnostic._joint_marker_descriptor_headroom(len(owner.fds), len(owner.scans), len(private_epochs))
                   marker = os.open(policy.marker_name, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600, dir_fd=fd)
                   retain_private('marker', marker)
                   policy.ack_marker(observe_role())
                   scope()
                   policy.begin_write(observe_role())
                   while state['written'] < len(policy.body):
                       pending_write_scope(state['written'])
                       count = os.write(marker, policy.body[state['written']:])
                       if not 0 < count <= len(policy.body) - state['written']:
                           raise ValueError('marker_write_count')
                       state['written'] += count
                   pending_write_scope(state['written'])
                   policy.ack_written(observe_role())
                   scope()
                   os.lseek(marker, 0, os.SEEK_SET)
                   body = os.read(marker, 129)
                   policy.readback(observe_role(), body)
                   state['verified'] = True
                   scope()
               except BaseException:
                   if _stopped or candidate._stop_requested or time.monotonic() >= _deadline:
                       policy.stop()
                   else:
                       policy.unknown()
               finally:
                   cleanup_marker()
               if not policy.retirement_compatible(observe_role()):
                   raise ValueError('marker_not_accepted')
               state['finished'] = True
           def terminal_report(self):
               if self is not instance[0]:
                   raise ValueError('marker_terminal_instance')
               diagnostic._joint_marker_restored_bindings_current(globals(), binding_capsule, restoration)
               report = diagnostic._joint_marker_terminal_report(state, state['policy'], owner, ledger)
               if report['cleanup_known'] and not _uncertain:
                   diagnostic._joint_marker_retired_state(state, private_epochs, owner)
                   state['policy'].retirement_compatible(observe_role())
                   diagnostic._joint_marker_restored_bindings_current(globals(), binding_capsule, restoration)
               return report
       instance[0] = Origin(key)
       return instance[0]
   _joint_marker_origin=_make_joint_output_release_origin()
   _joint_marker_origin.prepare()
   _ready=diagnostic._joint_marker_ready_json(c,os.getpid(),_original,_data,_nested,raw)
   _check();sys.stdout.write(_ready);sys.stdout.flush()
   _joint_marker_origin.read_release_once()
   _joint_marker_origin.run_marker()
''';
const importedJointDartSourceFreeMarkerProbe =
    '$_jointMarkerCarrierUnwrap$_originalParentCapturePrefix$_jointCapturedParentStop$_jointFactoredOutputInputPrelude$_jointParentPurpose$_originalParentCaptureBody$_jointCapturedModulesLoad$_jointMarkerSnapshotBridge$_jointReadonlyCapsuleAcquireBind$_jointCapturedSdkRead$_jointMarkerProbeConsumer$_jointReadonlyCapsuleClose$_jointCapturedModulesRestore$_jointMarkerTerminalFinish$_jointMarkerTerminalDrain';

const _jointMarkerTerminalFinish =
    r''' _marker_report=_joint_marker_origin.terminal_report()
 _code=0 if _marker_report['status']=='complete' else 2
''';
const _jointMarkerTerminalDrain = r'''except BaseException:_code=2
finally:
 _marker_report=None
 try:
  if globals().get('_joint_marker_origin') is not None:_marker_report=_joint_marker_origin.terminal_report()
 except BaseException:_code=2
 _marker_drain_failed=[]
 for fd in reversed(tuple(_fds)):
  try:_retire(fd)
  except BaseException:_code=2;_marker_drain_failed.append(fd)
 _marker_failed=_code!=0 and _marker_report is not None and _marker_report['status']=='complete'
 if _uncertain or _stopped:_code=2
 try:
  if _marker_report is not None:
   packet=diagnostic._joint_marker_terminal_packet(c,os.getpid(),_original,_data,_nested,raw,_marker_report,_marker_drain_failed,_uncertain or _marker_failed,_stopped)
   sys.stdout.write(packet);sys.stdout.flush()
 except BaseException:_code=2
if _code:sys.stderr.write('Joint marker terminal refused or stopped.\n')
sys.exit(_code)
''';
