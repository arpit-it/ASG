# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded AST-only text worker. No project imports, execution or path reads.

Not wired to an ASG host or runner. A future host must separately own interpreter
selection, isolated launch, deadline, Stop and process cleanup.
"""
import ast
import hashlib
import json
import re
import sys
import warnings

FILENAMES = ("main.py", "test_main.py")
MAX_FILE_BYTES = 16 * 1024
MAX_TOTAL_BYTES = 24 * 1024
MAX_REQUEST_BYTES = 160 * 1024
MAX_REPLY_BYTES = 16 * 1024
NEWLINES = re.compile(r"\r\n|\r|\n")
# Unicode White_Space plus BOM, matching Dart String.trim for empty inputs.
EMPTY_SPACE = "".join(chr(value) for value in (
    *range(9, 14), 32, 133, 160, 5760, *range(8192, 8203),
    8232, 8233, 8239, 8287, 12288, 65279))


class RequestRefused(ValueError):
    """Invalid input has no source-bound passing report."""


def _object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise RequestRefused("Duplicate request field.")
        result[key] = value
    return result


def _depth(raw):
    depth, quoted, escaped = 0, False, False
    for char in raw:
        if quoted:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                quoted = False
        elif char == '"':
            quoted = True
        elif char in "{[":
            depth += 1
            if depth > 4:
                raise RequestRefused("Request nesting exceeds its limit.")
        elif char in "}]":
            depth -= 1
            if depth < 0:
                raise RequestRefused("Malformed request.")
    if quoted or depth:
        raise RequestRefused("Incomplete request.")


def decode_request(raw):
    if not isinstance(raw, bytes) or len(raw) > MAX_REQUEST_BYTES:
        raise RequestRefused("Request exceeds its byte limit.")
    try:
        text = raw.decode("utf-8", errors="strict")
        _depth(text)
        return json.loads(text, object_pairs_hook=_object,
                          parse_constant=lambda _: _refuse())
    except (UnicodeError, ValueError, RecursionError) as error:
        raise RequestRefused("Invalid request JSON.") from error


def _refuse():
    raise RequestRefused("Unsupported JSON constant.")


def _source_request(data):
    if (not isinstance(data, dict)
            or set(data) != {"version", "requestDigest", "files"}
            or type(data["version"]) is not int or data["version"] != 1
            or not isinstance(data["requestDigest"], str)
            or not re.fullmatch(r"[0-9a-f]{64}", data["requestDigest"])):
        raise RequestRefused("Invalid request schema.")
    files = data["files"]
    if (not isinstance(files, dict) or "main.py" not in files
            or not set(files).issubset(FILENAMES)):
        raise RequestRefused("Use fixed Python source names only.")
    ordered, total = {}, 0
    for name in FILENAMES:
        if name not in files:
            continue
        source = files[name]
        if not isinstance(source, str) or len(source) > MAX_FILE_BYTES or not source.strip(EMPTY_SPACE):
            raise RequestRefused("Use bounded nonempty source text.")
        try:
            size = len(source.encode("utf-8", errors="strict"))
        except UnicodeError as error:
            raise RequestRefused("Source Unicode is malformed.") from error
        total += size
        if size > MAX_FILE_BYTES or total > MAX_TOTAL_BYTES:
            raise RequestRefused("Source exceeds its byte limit.")
        ordered[name] = source
    canonical = json.dumps({"version": 1, "files": ordered}, ensure_ascii=False,
                           separators=(",", ":")).encode("utf-8")
    digest = hashlib.sha256(canonical).hexdigest()
    if digest != data["requestDigest"]:
        raise RequestRefused("Source identity changed.")
    return ordered, digest


def _report(digest, status, diagnostics=()):
    return {"version": 1, "requestDigest": digest, "status": status,
            "parserVersion": ".".join(map(str, sys.version_info[:3]))
            if status in ("parsed", "syntaxError") else None,
            "diagnostics": list(diagnostics)}


def _message(value):
    # Do not return source lines, private filenames, tracebacks or terminal controls.
    clean = "".join(char if (ord(char) >= 32 and not 127 <= ord(char) <= 159)
                    or char in "\t\n" else " " for char in str(value)).strip()
    encoded = clean.encode("utf-8", errors="replace")
    if len(encoded) > 512:
        clean = encoded[:500].decode("utf-8", errors="ignore") + " [truncated]"
    return clean or "Python syntax error."


def _position(file, source, line, column, message):
    lines = NEWLINES.split(source)
    if type(line) is not int or not 1 <= line <= len(lines):
        raise ValueError("Parser position is unavailable.")
    if column is not None and (type(column) is not int
                               or not 1 <= column <= len(lines[line - 1]) + 1):
        raise ValueError("Parser column is unavailable.")
    return {"file": file, "line": line, "column": column,
            "message": _message(message)}


def review_request(data):
    """Return syntax evidence only; malformed requests raise RequestRefused."""
    files, digest = _source_request(data)
    if sys.version_info[:2] != (3, 12):
        return _report(digest, "unsupported")
    diagnostics = []
    try:
        for file, source in files.items():
            if "\x00" in source:
                prefix = NEWLINES.split(source[:source.index("\x00")])
                diagnostics.append(_position(file, source, len(prefix), len(prefix[-1]) + 1,
                                             "Source contains a null byte."))
                continue
            try:
                # Parsing is not linting. Ignore advisory parser warnings before
                # formatting can consult linecache or a same-named CWD file.
                # The one-request worker restores the caller's warning policy.
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore")
                    ast.parse(source, filename=file, mode="exec")
            except SyntaxError as error:
                diagnostics.append(_position(file, source, error.lineno, error.offset, error.msg))
    except KeyboardInterrupt:
        return _report(digest, "cancelled")
    except Exception:
        return _report(digest, "toolFailure")
    return _report(digest, "syntaxError" if diagnostics else "parsed", diagnostics)


def encode_report(report):
    raw = json.dumps(report, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(raw) + 1 > MAX_REPLY_BYTES:
        raise ValueError("Reply exceeds its byte limit.")
    return raw


def _diagnostic(message):
    # A closed/failed stderr must not turn a fixed refusal into a traceback.
    try:
        sys.stderr.write(message)
        sys.stderr.flush()
    except Exception:
        pass


def main():
    try:
        try:
            raw = sys.stdin.buffer.read(MAX_REQUEST_BYTES + 1)
            report = review_request(decode_request(raw))
            payload = encode_report(report) + b"\n"
            written = sys.stdout.buffer.write(payload)
            if type(written) is not int or written != len(payload):
                raise OSError("Incomplete worker output.")
            sys.stdout.buffer.flush()
            return 0
        except (RequestRefused, ValueError):
            _diagnostic("Python syntax request refused.\n")
            return 2
        except Exception:
            _diagnostic("Python syntax worker failed.\n")
            return 3
    except KeyboardInterrupt:
        # Includes interruption while reporting a prior failure.
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
