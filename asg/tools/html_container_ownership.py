# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Private fixed-inert-probe identity records; never lifecycle authorization.

The caller must supply an already private, external directory. This module does
not create directories, contact Docker, authenticate observations, or recover a
worker. Live identity/policy revalidation is required before any future action.
"""
import hashlib
import json
import os
from pathlib import Path
import posixpath
import re
import secrets
import stat

import html_container_worker_probe as probe

LIMIT = 4096
NAME = 'ownership.json'
INTENT_NAME = 'creation-intent.json'


def _hash(value):
    return hashlib.sha256(value).hexdigest()


def _policy():
    # Normalize only the per-run nonce. Bind every existing fixed create option.
    return _hash(json.dumps(probe.create_arguments('0' * 32),
                            separators=(',', ':')).encode('utf-8'))


def identity(daemon, identifier, nonce):
    """Describe supplied observations, without claiming they are authentic."""
    value = {'version': 1, 'kind': 'fixed-inert-probe-ownership',
             'daemon': daemon, 'containerId': identifier, 'nonce': nonce,
             'image': probe.IMAGE, 'scriptSha256': _hash(probe.SCRIPT.encode()),
             'policySha256': _policy()}
    _validate(value)
    return value


def creation_intent(daemon, nonce):
    """Record a planned fixed Create, not ownership, launch or cleanup."""
    value = {'version': 1, 'kind': 'fixed-inert-creation-intent',
             'daemon': daemon, 'nonce': nonce, 'image': probe.IMAGE,
             'scriptSha256': _hash(probe.SCRIPT.encode()), 'policySha256': _policy()}
    _validate_intent(value)
    return value


def _validate_intent(value):
    if (not isinstance(value, dict) or set(value) != {
            'version', 'kind', 'daemon', 'nonce', 'image', 'scriptSha256', 'policySha256'} or
            type(value['version']) is not int or value['version'] != 1 or
            value['kind'] != 'fixed-inert-creation-intent' or
            any(type(value[key]) is not str for key in set(value) - {'version'})):
        raise ValueError('Invalid fixed creation intent')
    _validate_binding(value)


def _validate(value):
    if (not isinstance(value, dict) or set(value) != {
            'version', 'kind', 'daemon', 'containerId', 'nonce', 'image',
            'scriptSha256', 'policySha256'} or
            type(value['version']) is not int or value['version'] != 1 or
            value['kind'] != 'fixed-inert-probe-ownership' or
            any(type(value[key]) is not str for key in set(value) - {'version'})):
        raise ValueError('Invalid fixed probe ownership record')
    if not re.fullmatch(r'[a-f0-9]{64}', value['containerId']):
        raise ValueError('Invalid fixed probe container identity')
    _validate_binding(value)


def _validate_binding(value):
    require_endpoint(value['daemon'])
    if (not re.fullmatch(r'[a-f0-9]{32}', value['nonce']) or
            value['image'] != probe.IMAGE or
            value['scriptSha256'] != _hash(probe.SCRIPT.encode()) or
            value['policySha256'] != _policy()):
        raise ValueError('Invalid fixed probe ownership identity')


def require_endpoint(endpoint):
    """Refuse ambiguous/remote transport before an owned create is attempted."""
    if type(endpoint) is not str or len(endpoint) > 1024:
        raise ValueError('Invalid ownership daemon endpoint')
    match = re.fullmatch(r'unix://(/[A-Za-z0-9._/-]+)', endpoint)
    if (match is None or match[1] == '/' or match[1].startswith('//') or
            posixpath.normpath(match[1]) != match[1]):
        raise ValueError('Invalid ownership daemon endpoint')


def require_empty(directory):
    """Read-only admission check, not a reservation; publish stays exclusive."""
    root = _directory(directory)
    try:
        with os.scandir(root) as entries:
            if next(entries, None) is not None:
                raise ValueError('Ownership directory is not empty')
    finally:
        os.close(root)


def _directory(directory):
    directory = Path(directory)
    if not directory.is_absolute() or directory.resolve(strict=True) != directory:
        raise ValueError('Ownership directory must be canonical')
    descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        metadata = os.fstat(descriptor)
        if metadata.st_uid != os.getuid() or stat.S_IMODE(metadata.st_mode) & 0o077:
            raise ValueError('Ownership directory must be private and owned')
        return descriptor
    except BaseException:
        os.close(descriptor)
        raise


def _publish(directory, name, value, validator):
    """Exclusive durable publication. Any failure leaves settlement unknown.

    A directory-fsync failure may leave the final record present. Never replace
    it or infer launch/cleanup from this function's success or failure.
    """
    if name not in (NAME, INTENT_NAME):
        raise ValueError('Invalid private record role')
    validator(value)
    encoded = json.dumps(value, separators=(',', ':'), ensure_ascii=True).encode()
    if len(encoded) > LIMIT:
        raise ValueError('Oversized ownership record')
    root = _directory(directory)
    temporary = '.ownership-' + secrets.token_hex(16)
    created = False
    try:
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                             os.O_NOFOLLOW, 0o600, dir_fd=root)
        created = True
        with os.fdopen(descriptor, 'wb') as stream:
            stream.write(encoded)
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temporary, name, src_dir_fd=root, dst_dir_fd=root,
                follow_symlinks=False)
        os.fsync(root)
    finally:
        try:
            if created:
                os.unlink(temporary, dir_fd=root)
        finally:
            os.close(root)


def _read(directory, name, validator):
    """Read strict recorded identity only; absence/malformed data grants nothing."""
    if name not in (NAME, INTENT_NAME):
        raise ValueError('Invalid private record role')
    root = _directory(directory)
    try:
        descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                             dir_fd=root)
        with os.fdopen(descriptor, 'rb') as stream:
            metadata = os.fstat(stream.fileno())
            if (not stat.S_ISREG(metadata.st_mode) or
                    metadata.st_uid != os.getuid() or
                    stat.S_IMODE(metadata.st_mode) & 0o077 or metadata.st_size > LIMIT):
                raise ValueError('Invalid ownership record file')
            encoded = stream.read(LIMIT + 1)
        if len(encoded) > LIMIT:
            raise ValueError('Oversized ownership record')
        def unique(pairs):
            value = {}
            for key, item in pairs:
                if key in value:
                    raise ValueError('Duplicate ownership field')
                value[key] = item
            return value
        value = json.loads(encoded.decode('utf-8'), object_pairs_hook=unique)
        validator(value)
        return value
    finally:
        os.close(root)


def publish(directory, value):
    """Publish legacy ownership exclusively; no lifecycle authority is granted."""
    _publish(directory, NAME, value, _validate)


def read(directory):
    """Read ownership only; an intent is never substituted for a missing ID."""
    return _read(directory, NAME, _validate)


def publish_intent(directory, value):
    """Publish a separate exclusive intent before any Create request."""
    _publish(directory, INTENT_NAME, value, _validate_intent)


def read_intent(directory):
    """Read a plan only. Its presence never establishes an external effect."""
    return _read(directory, INTENT_NAME, _validate_intent)
