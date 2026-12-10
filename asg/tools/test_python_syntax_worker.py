# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import ast
import contextlib
import io
import hashlib
import importlib.util
import json
import linecache
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
import warnings
from unittest.mock import Mock, patch

SPEC = importlib.util.spec_from_file_location("syntax_worker", Path(__file__).with_name("python_syntax_worker.py"))
worker = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(worker)


def request(files=None):
    files = files if files is not None else {"main.py": "x=1\n"}
    ordered = {name: files[name] for name in worker.FILENAMES if name in files}
    raw = json.dumps({"version": 1, "files": ordered}, ensure_ascii=False,
                     separators=(",", ":")).encode("utf-8", errors="surrogatepass")
    return {"version": 1, "requestDigest": hashlib.sha256(raw).hexdigest(), "files": files}


class SyntaxWorkerTests(unittest.TestCase):
    def test_valid_hostile_text_is_parsed_never_executed(self):
        with tempfile.TemporaryDirectory() as root:
            marker = Path(root, "must_not_exist")
            source = 'import nonexistent_project_module\nopen(' + repr(str(marker)) + ', "w").write("bad")\nraise RuntimeError("bad")\n'
            data = request({"main.py": source, "test_main.py": "import main\n"})
            before = dict(data["files"])
            report = worker.review_request(data)
            self.assertEqual(report["status"], "parsed")
            self.assertEqual(report["requestDigest"], data["requestDigest"])
            self.assertEqual(report["diagnostics"], [])
            self.assertFalse(marker.exists())
            self.assertNotIn("nonexistent_project_module", sys.modules)
            self.assertEqual(data["files"], before)
            self.assertEqual(set(report), {"version", "requestDigest", "status", "parserVersion", "diagnostics"})

    def test_ast_scope_does_not_claim_compiler_context_validation(self):
        # These fixed inputs are parsed to AST only, never compiled for execution.
        for source in ['return 1\n', 'break\n', 'nonlocal x\n']:
            with self.subTest(source=source):
                data = request({'main.py': source})
                report = worker.review_request(data)
                self.assertEqual(report['status'], 'parsed')
                self.assertEqual(report['diagnostics'], [])
                self.assertEqual(report['requestDigest'], data['requestDigest'])
                self.assertEqual(data['files'], {'main.py': source})

    def test_source_byte_limits_and_order(self):
        files = {"test_main.py": "x" * 8192, "main.py": "#" + "🐍" * 4095 + "xxx"}
        self.assertEqual(sum(len(v.encode()) for v in files.values()), worker.MAX_TOTAL_BYTES)
        self.assertIn(worker.review_request(request(files))["status"], ("parsed", "syntaxError"))
        for invalid in [
            {"main.py": "x" * (worker.MAX_FILE_BYTES + 1)},
            {"main.py": "🐍" * 4097},
            {"main.py": "x" * 16384, "test_main.py": "x" * 8193},
        ]:
            with self.subTest(size=sum(len(v) for v in invalid.values())):
                with self.assertRaises(worker.RequestRefused):
                    worker.review_request(request(invalid))

    def test_invalid_sources_and_identity(self):
        for files in [{}, {"test_main.py": "x"}, {"../main.py": "x"},
                      {"main.py": "x", "README.md": "text"}, {"main.py": ""},
                      {"main.py": " \n\t"}, {"main.py": 1}, {"main.py": "\ud800"}, {"main.py": "\ufeff"}]:
            with self.subTest(keys=list(files)):
                with self.assertRaises(worker.RequestRefused):
                    worker.review_request(request(files) if all(isinstance(v, str) for v in files.values()) else {"version": 1, "requestDigest": "0" * 64, "files": files})
        data = request()
        data["files"]["main.py"] = "changed"
        with self.assertRaises(worker.RequestRefused):
            worker.review_request(data)

    def test_request_schema(self):
        mutations = [lambda d: d.update(version=True), lambda d: d.update(version=1.0),
                     lambda d: d.update(version=2), lambda d: d.update(execute=True),
                     lambda d: d.update(requestDigest="wrong"), lambda d: d.pop("files")]
        for mutate in mutations:
            data = request()
            mutate(data)
            with self.assertRaises(worker.RequestRefused):
                worker.review_request(data)

    def test_wire_refusals(self):
        valid = json.dumps(request(), separators=(",", ":")).encode()
        duplicates = [valid.replace(b'"version":1', b'"version":0,"version":1'),
                      valid.replace(b'"version":1', rb'"ver\u0073ion":0,"version":1'),
                      valid.replace(b'"main.py":"x=1\\n"', b'"main.py":"bad","main.py":"x=1\\n"')]
        for raw in [b"{", b"\xff", b"[" * 1000 + b"]" * 1000,
                    b" " * (worker.MAX_REQUEST_BYTES + 1), b'{"version":NaN}', *duplicates]:
            with self.subTest(prefix=raw[:40]):
                with self.assertRaises(worker.RequestRefused):
                    worker.review_request(worker.decode_request(raw))

    def test_unicode_newline_eof_and_nul_positions(self):
        for source in ['é +\n', 'x = "é" +\n', '🐍=1\n', 'x=1\r\ny =\r',
                       '\tx =\n', 'def f():\n', 'x = (\n', 'x=1\r\ny=\x00\n',
                       '(' * 300 + '0' + ')' * 300]:
            with self.subTest(source=source):
                report = worker.review_request(request({"main.py": source}))
                self.assertEqual(report["status"], "syntaxError")
                value = report["diagnostics"][0]
                lines = worker.NEWLINES.split(source)
                self.assertGreaterEqual(value["line"], 1)
                self.assertLessEqual(value["line"], len(lines))
                self.assertGreaterEqual(value["column"], 1)
                self.assertLessEqual(value["column"], len(lines[value["line"] - 1]) + 1)
        value = worker.review_request(request({"main.py": "x=1\r\ny=\x00\n"}))["diagnostics"][0]
        self.assertEqual((value["line"], value["column"]), (2, 3))

    def test_parser_failures_cancellation_and_unsupported_are_not_passes(self):
        for error, status in [(MemoryError(), "toolFailure"), (RecursionError(), "toolFailure"),
                              (RuntimeError("PRIVATE"), "toolFailure"), (KeyboardInterrupt(), "cancelled")]:
            with patch.object(worker.ast, "parse", side_effect=error):
                report = worker.review_request(request())
            self.assertEqual(report["status"], status)
            self.assertIsNone(report["parserVersion"])
            self.assertEqual(report["diagnostics"], [])
            self.assertNotIn("PRIVATE", json.dumps(report))
        with patch.object(worker.sys, "version_info", (3, 13, 0)), patch.object(worker.ast, "parse") as parse:
            self.assertEqual(worker.review_request(request())["status"], "unsupported")
            parse.assert_not_called()

    def test_bad_parser_positions_fail_and_messages_are_clean_bounded(self):
        invalid = SyntaxError("bad", ("/private/secret.py", 100, 16000, "PRIVATE"))
        with patch.object(worker.ast, "parse", side_effect=invalid):
            self.assertEqual(worker.review_request(request())["status"], "toolFailure")
        error = SyntaxError("🐍" * 300 + "\x1b[31m", ("/private/secret.py", 1, 1, "PRIVATE"))
        with patch.object(worker.ast, "parse", side_effect=error):
            report = worker.review_request(request())
        message = report["diagnostics"][0]["message"]
        self.assertLessEqual(len(message.encode()), 512)
        self.assertNotIn("\x1b", message)
        self.assertNotIn("PRIVATE", json.dumps(report))
        self.assertNotIn("/private/", json.dumps(report))
        self.assertLessEqual(len(worker.encode_report(report)) + 1, worker.MAX_REPLY_BYTES)

    def test_parser_warning_policy_is_explicit_and_does_not_read_lines(self):
        source = 'private_label = "' + chr(92) + 'q"\n'
        with warnings.catch_warnings():
            warnings.simplefilter("error")
            previous = list(warnings.filters)
            with patch.object(linecache, "getline", side_effect=AssertionError("CWD read")) as read:
                report = worker.review_request(request({"main.py": source}))
            self.assertEqual(report["status"], "parsed")
            read.assert_not_called()
            self.assertEqual(warnings.filters, previous)

    def test_isolated_cli_parser_warning_cannot_leak_same_named_cwd_file(self):
        with tempfile.TemporaryDirectory() as root:
            Path(root, "main.py").write_text("UNRELATED_CWD_FILE_SENTINEL\n")
            source = 'private_label = "' + chr(92) + 'q"\n'
            raw = json.dumps(request({"main.py": source})).encode()
            for filters in ([], ["-W", "error"]):
                result = subprocess.run([sys.executable, "-I", "-S", *filters,
                                         str(Path(worker.__file__).resolve())],
                                        input=raw, cwd=root, capture_output=True,
                                        timeout=5, check=False)
                self.assertEqual(result.returncode, 0)
                self.assertEqual(result.stderr, b"")
                self.assertEqual(json.loads(result.stdout)["status"], "parsed")
                self.assertNotIn(b"UNRELATED_CWD_FILE_SENTINEL", result.stdout)

    def test_isolated_known_worker_cli_does_not_load_project_modules(self):
        with tempfile.TemporaryDirectory() as root:
            marker = Path(root, "loaded")
            Path(root, "ast.py").write_text('open(' + repr(str(marker)) + ', "w").write("bad")')
            data = request({"main.py": "import ast\nraise RuntimeError('UNEXECUTED')\n"})
            result = subprocess.run([sys.executable, "-I", "-S", str(Path(worker.__file__).resolve())],
                                    input=json.dumps(data).encode(), cwd=root,
                                    capture_output=True, timeout=5, check=False)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(json.loads(result.stdout)["status"], "parsed")
            self.assertEqual(result.stderr, b"")
            self.assertFalse(marker.exists())
            refused = subprocess.run([sys.executable, "-I", "-S", str(Path(worker.__file__).resolve())],
                                     input=b"{}", cwd=root, capture_output=True, timeout=5, check=False)
            self.assertEqual(refused.returncode, 2)
            self.assertEqual(refused.stdout, b"")
            self.assertEqual(refused.stderr, b"Python syntax request refused.\n")


class SyntaxWorkerBoundaryTests(unittest.TestCase):
    """Injected streams only: no CLI, child, project import or source execution."""
    def run_main(self, *, raw=b"{}", read_error=None, write_error=None, diagnostic_error=None,
                 flush_error=None, diagnostic_flush_error=None, output_buffer=None):
        source, output, diagnostic = io.BytesIO(raw), io.BytesIO(), io.StringIO()
        if output_buffer is not None:
            output = output_buffer
        if read_error is not None:
            source = Mock(); source.read.side_effect = read_error
        if write_error is not None:
            output = Mock(); output.write.side_effect = write_error
        if diagnostic_error is not None:
            diagnostic = Mock(); diagnostic.write.side_effect = diagnostic_error
        if flush_error is not None:
            output = Mock(wraps=output); output.flush.side_effect = flush_error
        if diagnostic_flush_error is not None:
            diagnostic = Mock(wraps=diagnostic)
            diagnostic.flush.side_effect = diagnostic_flush_error
        with contextlib.ExitStack() as stack:
            launches = []
            for name in ("Popen", "run"):
                launches.append(stack.enter_context(patch.object(subprocess, name,
                    side_effect=AssertionError("No native launch"))))
            for name, value in (("stdin", SimpleNamespace(buffer=source)),
                                ("stdout", SimpleNamespace(buffer=output)),
                                ("stderr", diagnostic)):
                stack.enter_context(patch.object(worker.sys, name, value))
            code = worker.main()
            for launch in launches:
                launch.assert_not_called()
        return (code, output.getvalue() if write_error is None and output_buffer is None else b"",
                diagnostic.getvalue() if diagnostic_error is None else "")

    def test_buffered_failure_retains_bytes_and_close_can_repeat_uncertain_write(self):
        class MemoryRaw(io.RawIOBase):
            def __init__(self):
                self.attempts, self.accepted, self.fail = [], bytearray(), True

            def writable(self):
                return True

            def fileno(self):
                raise AssertionError("No native descriptor")

            def write(self, data):
                data = bytes(data)
                self.attempts.append(data)
                if self.fail:
                    # Explicit fake uncertainty, not a claim about kernel writes.
                    self.accepted.extend(data[:2])
                    raise OSError("PRIVATE buffered fixture")
                self.accepted.extend(data)
                return len(data)

        for settlement in ("retry", "close"):
            with self.subTest(settlement=settlement):
                raw = MemoryRaw()
                output = io.BufferedWriter(raw, buffer_size=1024)
                try:
                    code, unused, diagnostic = self.run_main(
                        raw=json.dumps(request()).encode(), output_buffer=output)
                    self.assertEqual((code, diagnostic), (3, "Python syntax worker failed.\n"))
                    self.assertEqual(len(raw.attempts), 1)
                    payload = raw.attempts[0]
                    self.assertEqual(raw.accepted, payload[:2])
                    self.assertFalse(output.closed or raw.closed)
                    if settlement == "retry":
                        raw.fail = False
                        output.flush()
                        self.assertEqual(raw.accepted, payload[:2] + payload)
                        output.close()
                    else:
                        with self.assertRaises(OSError):
                            output.close()
                        self.assertEqual(raw.accepted, payload[:2] * 2)
                    self.assertEqual(raw.attempts, [payload, payload])
                    self.assertTrue(output.closed and raw.closed)
                    with self.assertRaises(ValueError):
                        output.flush()
                    self.assertEqual(len(raw.attempts), 2)
                finally:
                    if not output.closed:
                        try:
                            output.close()
                        except OSError:
                            pass

    def test_incomplete_or_invalid_output_count_cannot_claim_delivery(self):
        class CountedBuffer:
            def __init__(self, count):
                self.count, self.writes, self.flushes = count, 0, 0

            def write(self, data):
                self.writes += 1
                return len(data) + 1 if self.count == "oversize" else self.count

            def flush(self):
                self.flushes += 1

        for count in (0, 1, None, True, -1, "oversize"):
            with self.subTest(count=count):
                output = CountedBuffer(count)
                code, unused, diagnostic = self.run_main(
                    raw=json.dumps(request()).encode(), output_buffer=output)
                self.assertEqual((code, diagnostic), (3, "Python syntax worker failed.\n"))
                self.assertEqual((output.writes, output.flushes), (1, 0))

    def test_unexpected_stream_failures_have_fixed_nonpassing_diagnostic(self):
        for error in (OSError("PRIVATE input fixture"), MemoryError("PRIVATE memory fixture")):
            with self.subTest(error=type(error)):
                self.assertEqual(self.run_main(read_error=error),
                                 (3, b"", "Python syntax worker failed.\n"))
        self.assertEqual(self.run_main(raw=json.dumps(request()).encode(),
                                       write_error=BrokenPipeError("PRIVATE output fixture")),
                         (3, b"", "Python syntax worker failed.\n"))

        code, unused, diagnostic = self.run_main(raw=json.dumps(request()).encode(),
                                                 flush_error=OSError("PRIVATE flush fixture"))
        self.assertEqual((code, diagnostic), (3, "Python syntax worker failed.\n"))

    def test_failed_diagnostic_is_best_effort_and_never_claims_success(self):
        self.assertEqual(self.run_main(diagnostic_error=OSError("PRIVATE diagnostic fixture")),
                         (2, b"", ""))
        self.assertEqual(self.run_main(read_error=OSError("PRIVATE input fixture"),
                                       diagnostic_error=OSError("PRIVATE diagnostic fixture")),
                         (3, b"", ""))

        self.assertEqual(self.run_main(diagnostic_flush_error=OSError("PRIVATE flush fixture")),
                         (2, b"", "Python syntax request refused.\n"))

    def test_interrupt_during_input_or_diagnostic_preserves_cancellation(self):
        self.assertEqual(self.run_main(read_error=KeyboardInterrupt()), (130, b"", ""))
        self.assertEqual(self.run_main(diagnostic_error=KeyboardInterrupt()), (130, b"", ""))

    def test_normal_and_refused_stream_behavior_remains_explicit(self):
        self.assertEqual(self.run_main(), (2, b"", "Python syntax request refused.\n"))
        code, output, diagnostic = self.run_main(raw=json.dumps(request()).encode())
        self.assertEqual((code, diagnostic), (0, ""))
        self.assertEqual(json.loads(output)["status"], "parsed")


if __name__ == "__main__":
    unittest.main()
