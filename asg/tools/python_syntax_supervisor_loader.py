# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Closed loader of hash-pinned repository definitions, never request source.

Standard-library trust and an isolated interpreter are OUTER preconditions, not
established by this import allowlist. No entrypoint, extraction, native port,
worker main/check invocation, readiness or project execution is implemented.
"""
import ast
import builtins
import contextlib
import dataclasses
import enum
import hashlib
import itertools
import json
import math
import re
import sys
import threading
import types
import warnings

_REQUIRED_PYTHON = (3, 12)
_IDENTITIES = types.MappingProxyType({
    'tools/python_syntax_worker.py': ('python_syntax_worker', 7728, 'f3abea04b56a83480a2d733495086b92e328c9357be293d1de85e2d1436a7383'),
    'tools/python_syntax_supervisor_protocol.py': ('python_syntax_supervisor_protocol', 4570, 'b783cf5f51b056839acabb1f483220154657447891cd4a5f4a5ebb7ef8eba3bd'),
    'tools/python_syntax_supervisor_core.py': ('python_syntax_supervisor_core', 26797, 'dd088a61e446592eb08ed17ed6c6d88bd72a39d0a7315471b8b2d1fd94bb5373'),
    'tools/python_syntax_child_guard.py': ('python_syntax_child_guard', 14729, 'bc942a90a8c70bd01f8e8498cd94ea66fe4b3d6687d7d64a999e1153848c6e96'),
    'tools/python_syntax_child_bridge.py': ('python_syntax_child_bridge', 9209, '84d934df4f9cd1ae51124a0aa392d49601cbe58a0333a0922ced9c12a0d31ecc'),
})
_STDLIB = types.MappingProxyType({module.__name__: module for module in (
    ast, contextlib, dataclasses, enum, hashlib, json, math, re, sys, threading, warnings)})
_IMPORTS = types.MappingProxyType({
    'python_syntax_worker': frozenset(('ast', 'hashlib', 'json', 're', 'sys', 'warnings')),
    'python_syntax_supervisor_protocol': frozenset(('dataclasses', 'json', 'python_syntax_worker')),
    'python_syntax_supervisor_core': frozenset(('dataclasses', 'enum', 'math', 'threading', 'python_syntax_supervisor_protocol')),
    'python_syntax_child_guard': frozenset(('contextlib', 'dataclasses', 'python_syntax_supervisor_core')),
    'python_syntax_child_bridge': frozenset(('contextlib', 'python_syntax_child_guard', 'python_syntax_supervisor_core')),
})
_reservation = threading.Lock()
_namespaces = itertools.count(1)
_CREATED = object()
_compile = compile
_evaluate = exec


class SupervisorLoadError(ValueError):
    """Definition loading failed; carries no caller source or private paths."""


def _refuse():
    raise SupervisorLoadError('Fixed supervisor definitions are unavailable.') from None


def _copy_sources(sources):
    # Exact built-in types avoid user Mapping/sequence callbacks and coercions.
    if (type(sources) is not dict or len(sources) != len(_IDENTITIES)
            or any(type(key) is not str for key in sources)
            or set(sources) != set(_IDENTITIES)):
        _refuse()
    copied = {}
    for key, (_, length, digest) in _IDENTITIES.items():
        raw = sources[key]
        if type(raw) is memoryview:
            if (raw.ndim != 1 or raw.itemsize != 1 or raw.format != 'B'
                    or not raw.c_contiguous or raw.nbytes != length):
                _refuse()
        elif type(raw) not in (bytes, bytearray) or len(raw) != length:
            _refuse()
        snapshot = bytes(raw)
        if len(snapshot) != length or hashlib.sha256(snapshot).hexdigest() != digest:
            _refuse()
        copied[key] = snapshot
    return copied


def _remove_owned(owned):
    for name, module in owned.items():
        if sys.modules.get(name) is module:
            del sys.modules[name]


class LoadedSupervisor:
    """Owned private registry entries only, not a sandbox or cleanup receipt.

    close is idempotent and preserves foreign replacements. Previously returned
    Python objects remain callable/mutable; registry cleanup cannot revoke them.
    The future owner must retain this handle until its module use settles.
    Registry mutation must be serialized by that owner; the reservation covers
    loader APIs, not arbitrary writes by unrelated Python threads.
    """
    def __init__(self, token, namespace, modules, owned, active):
        if token is not _CREATED:
            _refuse()
        self._namespace, self._owned, self._active = namespace, owned, active
        self._modules = types.MappingProxyType(modules)
        self._closed = False

    @property
    def namespace(self):
        return self._namespace

    @property
    def modules(self):
        return self._modules

    @property
    def closed(self):
        return self._closed

    @property
    def grants_execution(self):
        return False

    @property
    def native_verified(self):
        return False

    def close(self):
        if self._closed:
            return
        if not _reservation.acquire(blocking=False):
            _refuse()
        try:
            self._active[0] = False
            _remove_owned(self._owned)
            self._closed = True
        finally:
            _reservation.release()


def load_supervisor_sources(sources):
    """Load ONLY the complete fixed asset-key -> bytes set, in memory.

    No caller compiler, module name, namespace, path or execution hook exists.
    Private hooks are test seams only. Public cached sibling names are ignored,
    never borrowed or modified; private name conflicts refuse before compiling.
    """
    if not _reservation.acquire(blocking=False):
        _refuse()
    owned = {}
    active = [True]
    try:
        if sys.version_info[:2] != _REQUIRED_PYTHON:
            _refuse()
        copied = _copy_sources(sources)  # Verify ALL before ANY compile.
        namespace = '_asg_fixed_syntax_' + str(next(_namespaces))
        names = [namespace] + [namespace + '.' + item[0] for item in _IDENTITIES.values()]
        if any(name in sys.modules for name in names):
            _refuse()
        compiled = {key: _compile(raw, '<asg-fixed:' + _IDENTITIES[key][0] + '>', 'exec',
                                  dont_inherit=True, optimize=0)
                    for key, raw in copied.items()}  # Compile ALL before ANY evaluation.
        package = types.ModuleType(namespace)
        package.__package__ = namespace
        package.__path__ = []
        owned[namespace] = package
        modules = {}
        for name, _, _ in _IDENTITIES.values():
            module = types.ModuleType(namespace + '.' + name)
            module.__package__ = namespace
            module.__file__ = '<asg-fixed:' + name + '>'
            modules[name] = module
            owned[module.__name__] = module
            setattr(package, name, module)
        initialized = set()

        def importer(caller):
            def checked_import(name, globals=None, locals=None, fromlist=(), level=0):
                if (not active[0] or type(name) is not str or level != 0
                        or name not in _IMPORTS[caller]):
                    raise ImportError('Fixed supervisor import refused.') from None
                if name in modules:
                    target = modules[name]
                    if name not in initialized or sys.modules.get(target.__name__) is not target:
                        raise ImportError('Fixed supervisor dependency unavailable.') from None
                    return target
                if name in _STDLIB:
                    return _STDLIB[name]
                raise ImportError('Fixed supervisor import refused.') from None
            return checked_import

        for name, module in modules.items():
            module.__dict__['__builtins__'] = {**vars(builtins), '__import__': importer(name)}
        # Dataclass evaluation resolves its own qualified module via sys.modules.
        # Reserve all entries before evaluating definitions, never public names.
        if any(name in sys.modules for name in owned):
            _refuse()
        for name, module in owned.items():
            # Atomic insertion never overwrites a newly introduced foreign entry.
            if sys.modules.setdefault(name, module) is not module:
                _refuse()
        for key, code in compiled.items():
            name = _IDENTITIES[key][0]
            _evaluate(code, modules[name].__dict__)
            if any(sys.modules.get(key) is not value for key, value in owned.items()):
                _refuse()
            initialized.add(name)
        return LoadedSupervisor(_CREATED, namespace, modules, owned, active)
    except BaseException:
        active[0] = False
        _remove_owned(owned)
        _refuse()
    finally:
        _reservation.release()
