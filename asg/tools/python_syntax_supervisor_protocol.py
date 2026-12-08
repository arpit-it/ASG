# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Data-only framing; actions neither launch work nor confirm cleanup.

Outer control remains independent of logical inner-worker input EOF. Consumers
must check revoked before dispatch, including coalesced request/EOF/Stop batches;
refusal also revokes actions returned by earlier feeds without confirming cleanup.
"""
from dataclasses import dataclass
import json
import python_syntax_worker as worker

MAX_FRAME_BYTES = worker.MAX_REQUEST_BYTES
MAX_CONTROL_BYTES = 2048
MAX_FRAMES = 8
MAX_TOTAL_BYTES = MAX_FRAME_BYTES + MAX_CONTROL_BYTES


class ProtocolRefused(ValueError):
    """Permanent refusal; the caller still owns actual resources."""


@dataclass(frozen=True)
class ControlAction:
    kind: str
    request_bytes: bytes | None = None

    @property
    def grants_execution(self):
        return False

    @property
    def confirms_cleanup(self):
        return False


class ControlDecoder:
    def __init__(self):
        self._buffer = bytearray()
        self._total = self._controls = self._frames = 0
        self._request = self._input_eof = self._stopped = False
        self._failed = self._closed = False

    @property
    def revoked(self):
        return self._failed or self._stopped or self._closed

    def _refuse(self):
        self._failed = True
        self._buffer.clear()
        raise ProtocolRefused("Fixed syntax control protocol refused.") from None

    def feed(self, chunk):
        if self._failed or self._closed or type(chunk) is not bytes:
            self._refuse()
        if len(chunk) > MAX_TOTAL_BYTES - self._total:
            self._refuse()
        self._total += len(chunk)
        actions, offset = [], 0
        while offset < len(chunk):
            end = chunk.find(b"\n", offset)
            complete = end >= 0
            end = end if complete else len(chunk)
            size = len(self._buffer) + end - offset + int(complete)
            limit = (MAX_CONTROL_BYTES - self._controls
                     if self._request or self._stopped else MAX_FRAME_BYTES)
            if size > limit:
                self._refuse()
            self._buffer.extend(chunk[offset:end])
            offset = end + int(complete)
            if complete:
                line = bytes(self._buffer)
                self._buffer.clear()
                action = self._frame(line, size)
                if action is not None:
                    actions.append(action)
        return tuple(actions)

    def _frame(self, line, size):
        self._frames += 1
        if self._frames > MAX_FRAMES:
            self._refuse()
        try:
            data = worker.decode_request(line)
            if (not isinstance(data, dict) or type(data.get("version")) is not int
                    or data["version"] != 1):
                self._refuse()
            kind = data.get("kind")
            if kind == "request":
                if (set(data) != {"version", "kind", "request"}
                        or self._request or self._stopped):
                    self._refuse()
                files, digest = worker._source_request(data["request"])
                raw = json.dumps({"version": 1, "requestDigest": digest,
                                  "files": files}, ensure_ascii=False,
                                 separators=(",", ":")).encode("utf-8")
                if len(raw) > worker.MAX_REQUEST_BYTES:
                    self._refuse()
                self._request = True
                return ControlAction("request", raw)
            if set(data) != {"version", "kind"} or kind not in ("eof", "stop"):
                self._refuse()
            self._controls += size
            if self._controls > MAX_CONTROL_BYTES:
                self._refuse()
            if kind == "eof":
                if not self._request or self._input_eof or self._stopped:
                    self._refuse()
                self._input_eof = True
                return ControlAction("eof")
            if self._stopped:
                return None
            self._stopped = True
            return ControlAction("stop")
        except (ValueError, TypeError, KeyError, UnicodeError, RecursionError):
            self._refuse()

    def finish(self):
        """Outer EOF cancels; never supplies inner EOF or cleanup proof."""
        if self._failed or self._closed or self._buffer:
            self._refuse()
        self._closed = True
        if self._stopped:
            return ()
        self._stopped = True
        return (ControlAction("stop"),)
