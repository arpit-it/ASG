# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Memory-only Darwin waitid ABI fixtures; never load a library or wait on a child.

These exercise the existing helper's Darwin branch using installed ctypes scalar
layout and a fake CDLL/function. Expected offsets/constants match the inspected
Mac SDK declarations; passing does not establish real kernel ownership/cleanup.
Kept separate from legacy command tests so selecting this file launches no tools.
"""
import contextlib
import ctypes
import unittest
from unittest import mock

import generation_command as module


class DarwinNonreapingWaitTests(unittest.TestCase):
    DARWIN_SIGCHLD = 20
    DARWIN_NSIG = 32

    def setUp(self):
        # A missing nested mock must fail rather than call any real boundary.
        forbidden = "Native library/process/wait/signal invocation is forbidden."
        for target, name in ((ctypes, "CDLL"), (module.os, "waitid"),
                             (module.os, "waitpid"), (module.os, "killpg"),
                             (module.subprocess, "Popen")):
            patch = mock.patch.object(target, name, side_effect=AssertionError(forbidden), create=True)
            patch.start()
            self.addCleanup(patch.stop)

    @classmethod
    def event(cls, **changes):
        return {"signo": cls.DARWIN_SIGCHLD, "pid": 12345,
                "code": 1, "status": 17, **changes}

    @contextlib.contextmanager
    def fake_query(self, responses):
        test = self

        class FakeWaitid:
            argtypes = restype = None

            def __init__(self):
                self.responses = list(responses)
                self.calls = []
                self.initial_bytes = []

            def __call__(self, identifier, pid, pointer, options):
                test.assertEqual((identifier, pid, options), (1, 12345, 0x25))
                test.assertIs(type(identifier), int)
                test.assertIs(type(pid), int)
                test.assertIs(type(options), int)
                test.assertIsNotNone(self.argtypes)
                info_type = self.argtypes[2]._type_
                info = ctypes.cast(pointer, self.argtypes[2]).contents
                initial = ctypes.string_at(ctypes.addressof(info), ctypes.sizeof(info_type))
                self.initial_bytes.append(initial)
                test.assertEqual(initial, bytes(104), "Each query must zero a new siginfo buffer")
                response = self.responses.pop(0)
                for name, value in response.items():
                    if name != "return":
                        setattr(info, name, value)
                self.calls.append((identifier, pid, options))
                return response.get("return", 0)

        class FakeLibrary:
            def __init__(self):
                self.waitid = FakeWaitid()

        library = FakeLibrary()
        with mock.patch.object(module.sys, "platform", "darwin"), \
                mock.patch.object(module.platform, "machine", return_value="arm64"), \
                mock.patch.object(module.signal, "SIGCHLD", self.DARWIN_SIGCHLD), \
                mock.patch.object(module.signal, "NSIG", self.DARWIN_NSIG), \
                mock.patch.object(ctypes, "CDLL", return_value=library) as load:
            query = module._nonreaping_wait()
            load.assert_called_once_with("/usr/lib/libSystem.B.dylib", use_errno=True)
            yield query, library.waitid

    def test_fixed_library_signature_and_exact_sdk_layout(self):
        with self.fake_query([self.event()]) as (query, wait):
            self.assertEqual(query(12345), 17)
            info_type = wait.argtypes[2]._type_
            self.assertEqual(wait.argtypes, [ctypes.c_int, ctypes.c_uint,
                                            ctypes.POINTER(info_type), ctypes.c_int])
            self.assertIs(wait.restype, ctypes.c_int)
            self.assertEqual(ctypes.sizeof(ctypes.c_void_p), 8)
            self.assertEqual(ctypes.sizeof(info_type), 104)
            self.assertEqual(ctypes.alignment(info_type), 8)
            self.assertEqual({name: getattr(info_type, name).offset for name, _ in info_type._fields_}, {
                "signo": 0, "error": 4, "code": 8, "pid": 12, "uid": 16,
                "status": 20, "address": 24, "value": 32, "band": 40, "padding": 48})
            fields = dict(info_type._fields_)
            self.assertIs(fields["signo"], ctypes.c_int)
            self.assertIs(fields["error"], ctypes.c_int)
            self.assertIs(fields["code"], ctypes.c_int)
            self.assertIs(fields["pid"], ctypes.c_int)
            self.assertIs(fields["uid"], ctypes.c_uint)
            self.assertIs(fields["status"], ctypes.c_int)
            self.assertIs(fields["address"], ctypes.c_void_p)
            self.assertIs(fields["band"], ctypes.c_long)
            self.assertIs(fields["padding"]._type_, ctypes.c_ulong)
            self.assertEqual(fields["padding"]._length_, 7)
            value_type = fields["value"]
            self.assertEqual(ctypes.sizeof(value_type), 8)
            self.assertEqual(value_type._fields_, [("integer", ctypes.c_int), ("pointer", ctypes.c_void_p)])
            self.assertEqual([(name, getattr(value_type, name).offset) for name, _ in value_type._fields_],
                             [("integer", 0), ("pointer", 0)])
            self.assertEqual(wait.calls, [(1, 12345, 0x25)])
            self.assertFalse(wait.responses)

    def test_zero_pid_pending_and_new_buffer_after_previous_exit(self):
        with self.fake_query([self.event(status=255), {}, self.event(status=0)]) as (query, wait):
            self.assertEqual(query(12345), 255)
            self.assertIsNone(query(12345))
            self.assertEqual(query(12345), 0)
            self.assertEqual(wait.initial_bytes, [bytes(104)] * 3)
            self.assertEqual(len(wait.calls), 3)

    def test_exit_status_boundaries_and_signal_event_decoding(self):
        for code, status, expected in ((1, 0, 0), (1, 255, 255),
                                       (2, 1, -1), (2, module.signal.SIGTERM, -module.signal.SIGTERM),
                                       (3, module.signal.SIGABRT, -module.signal.SIGABRT),
                                       (3, self.DARWIN_NSIG - 1, -(self.DARWIN_NSIG - 1))):
            with self.subTest(code=code, status=status):
                with self.fake_query([self.event(code=code, status=status)]) as (query, wait):
                    self.assertEqual(query(12345), expected)
                    self.assertEqual(len(wait.calls), 1)

    def test_mismatched_child_or_non_child_event_refuses(self):
        for changes in ({"pid": 12346}, {"pid": -1},
                        {"signo": 0}, {"signo": 17}, {"signo": module.signal.SIGTERM}):
            with self.subTest(changes=changes):
                with self.fake_query([self.event(**changes)]) as (query, wait):
                    with self.assertRaises(ChildProcessError):
                        query(12345)
                    self.assertEqual(len(wait.calls), 1)

    def test_unknown_codes_and_invalid_status_ranges_refuse(self):
        for code, status in ((0, 0), (4, 17), (5, 17), (6, 17), (-1, 17),
                             (1, -1), (1, 256), (1, 2**31 - 1),
                             (2, 0), (2, -1), (2, self.DARWIN_NSIG),
                             (3, 0), (3, -1), (3, self.DARWIN_NSIG)):
            with self.subTest(code=code, status=status):
                with self.fake_query([self.event(code=code, status=status)]) as (query, wait):
                    with self.assertRaises(ChildProcessError):
                        query(12345)
                    self.assertEqual(len(wait.calls), 1)

    def test_failed_wait_refuses_even_if_buffer_contains_an_apparent_exit(self):
        for result in (-1, 1):
            with self.subTest(result=result):
                with self.fake_query([self.event(status=0, error=10, **{"return": result})]) as (query, wait):
                    with self.assertRaises(ChildProcessError):
                        query(12345)
                    self.assertEqual(len(wait.calls), 1)
        with self.fake_query([{"return": -1}]) as (query, wait):
            with self.assertRaises(ChildProcessError):
                query(12345)  # Failed wait is not pending just because pid is zero.
            self.assertEqual(len(wait.calls), 1)

    def test_unsupported_machine_refuses_before_loading_library(self):
        for machine in ("x86_64", "arm64e", "armv7", ""):
            with self.subTest(machine=machine):
                with mock.patch.object(module.sys, "platform", "darwin"), \
                        mock.patch.object(module.platform, "machine", return_value=machine), \
                        mock.patch.object(ctypes, "CDLL") as load:
                    with self.assertRaises(RuntimeError):
                        module._nonreaping_wait()
                    load.assert_not_called()

    def test_unsupported_pointer_or_siginfo_size_refuses_before_loading_library(self):
        native_sizeof = ctypes.sizeof
        for wrong_pointer in (True, False):
            def size_of(value):
                if wrong_pointer and value is ctypes.c_void_p:
                    return 4
                if not wrong_pointer and getattr(value, "__name__", "") == "SigInfo":
                    return 96
                return native_sizeof(value)
            with self.subTest(wrong_pointer=wrong_pointer):
                with mock.patch.object(module.sys, "platform", "darwin"), \
                        mock.patch.object(module.platform, "machine", return_value="arm64"), \
                        mock.patch.object(ctypes, "sizeof", side_effect=size_of), \
                        mock.patch.object(ctypes, "CDLL") as load:
                    with self.assertRaises(RuntimeError):
                        module._nonreaping_wait()
                    load.assert_not_called()


if __name__ == "__main__":
    unittest.main()
