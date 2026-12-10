# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import base64
import dataclasses
import hashlib
import json
import unittest
from unittest import mock
import python_syntax_supervisor_protocol as protocol


def request(files=None):
    files = files if files is not None else {"main.py": 'print("😀")\n'}
    canonical = json.dumps({"version": 1, "files": files}, ensure_ascii=False,
                           separators=(",", ":")).encode()
    return {"version": 1, "requestDigest": hashlib.sha256(canonical).hexdigest(),
            "files": files}


def frame(kind, **values):
    return (json.dumps({"version": 1, "kind": kind, **values}, ensure_ascii=False,
                       separators=(",", ":")).encode() + b"\n")


class ProtocolTests(unittest.TestCase):
    def test_actual_dart_wire_contract_keeps_logical_eof_distinct(self):
        # Golden bytes are asserted by the Dart producer test too. Decoding is
        # source-data validation only, never worker parsing or execution.
        wire = base64.b64decode("eyJ2ZXJzaW9uIjoxLCJraW5kIjoicmVxdWVzdCIsInJlcXVlc3QiOnsidmVyc2lvbiI6MSwicmVxdWVzdERpZ2VzdCI6IjEzZDVhNDFhY2RjNTMxMTUyYzMwN2IzNWNiY2EwYThjMjkxNmRlYjAyN2U0MzIwYWYwYjEyNzE4N2MyNDA2OTQiLCJmaWxlcyI6eyJtYWluLnB5IjoicHJpbnQoXCLwn5iAXCIpXG4ifX19Cg==", validate=True)
        eof, stop = b'{"version":1,"kind":"eof"}\n', b'{"version":1,"kind":"stop"}\n'
        self.assertEqual(len(wire), 178)
        with mock.patch.object(protocol.worker.ast, "parse") as parse, \
                mock.patch.object(protocol.worker, "review_request") as review:
            decoder = protocol.ControlDecoder()
            actions = []
            for byte in wire + eof:
                actions.extend(decoder.feed(bytes([byte])))
            self.assertEqual([a.kind for a in actions], ["request", "eof"])
            self.assertEqual(json.loads(actions[0].request_bytes), request())
            self.assertFalse(decoder.revoked)
            self.assertEqual([a.kind for a in decoder.finish()], ["stop"])
            self.assertTrue(decoder.revoked)
            decoder = protocol.ControlDecoder()
            actions = decoder.feed(wire + eof + stop)
            self.assertEqual([a.kind for a in actions], ["request", "eof", "stop"])
            self.assertTrue(decoder.revoked)
        parse.assert_not_called(); review.assert_not_called()

    def test_fragmented_unicode_request_eof_then_stop(self):
        decoder = protocol.ControlDecoder()
        actions = []
        for byte in frame("request", request=request()) + frame("eof") + frame("stop"):
            actions.extend(decoder.feed(bytes([byte])))
        self.assertEqual([a.kind for a in actions], ["request", "eof", "stop"])
        self.assertEqual(json.loads(actions[0].request_bytes), request())
        self.assertEqual(decoder.finish(), ())
        for action in actions:
            self.assertFalse(action.grants_execution or action.confirms_cleanup)
        with self.assertRaises(dataclasses.FrozenInstanceError):
            actions[0].kind = "run"

    def test_no_request_action_before_full_frame(self):
        wire = frame("request", request=request())
        decoder = protocol.ControlDecoder()
        self.assertEqual(decoder.feed(wire[:-1]), ())
        self.assertEqual(decoder.feed(wire[-1:])[0].kind, "request")

    def test_maximum_escaped_sources_fit(self):
        value = request({"main.py": "\x00" * 16384, "test_main.py": "\x00" * 8192})
        wire = frame("request", request=value)
        self.assertLessEqual(len(wire), protocol.MAX_FRAME_BYTES)
        self.assertEqual(json.loads(protocol.ControlDecoder().feed(wire)[0].request_bytes), value)

    def test_source_is_only_validated_not_parsed_or_executed(self):
        value = request({"main.py": '__import__("os").system("NEVER_RUN")\n'})
        with mock.patch.object(protocol.worker.ast, "parse") as parse, \
                mock.patch.object(protocol.worker, "review_request") as review:
            action = protocol.ControlDecoder().feed(frame("request", request=value))[0]
        self.assertEqual(json.loads(action.request_bytes), value)
        parse.assert_not_called(); review.assert_not_called()

    def test_control_eof_cancels_not_inner_eof(self):
        for prefix in (b"", frame("request", request=request()),
                       frame("request", request=request()) + frame("eof")):
            decoder = protocol.ControlDecoder(); decoder.feed(prefix)
            self.assertEqual([a.kind for a in decoder.finish()], ["stop"])
            with self.assertRaises(protocol.ProtocolRefused):
                decoder.feed(b"")

    def test_early_and_duplicate_stop(self):
        decoder = protocol.ControlDecoder()
        self.assertEqual([a.kind for a in decoder.feed(frame("stop"))], ["stop"])
        self.assertEqual(decoder.feed(frame("stop")), ())
        with self.assertRaises(protocol.ProtocolRefused):
            decoder.feed(frame("request", request=request()))

    def test_out_of_order_or_repeated_request_eof(self):
        first, eof, stop = frame("request", request=request()), frame("eof"), frame("stop")
        for wire in (eof, first + first, first + eof + eof, first + stop + eof):
            with self.assertRaises(protocol.ProtocolRefused):
                protocol.ControlDecoder().feed(wire)

    def test_schema_duplicates_versions_and_utf8_refuse_permanently(self):
        for wire in (b'{"version":1,"version":1,"kind":"stop"}\n',
                     b'{"version":1,"kind":"stop","k\\u0069nd":"stop"}\n',
                     b'\xff\n', b'\xef\xbb\xbf{}\n', b'[]\n', b'\n', frame("run"),
                     frame("stop", command="evil"), b'{"version":true,"kind":"stop"}\n',
                     b'{"version":2,"kind":"stop"}\n'):
            decoder = protocol.ControlDecoder()
            with self.assertRaises(protocol.ProtocolRefused): decoder.feed(wire)
            with self.assertRaises(protocol.ProtocolRefused): decoder.feed(frame("stop"))

    def test_digest_paths_and_unpaired_unicode(self):
        wrong = request(); wrong["requestDigest"] = "0" * 64
        surrogate = request(); surrogate["files"]["main.py"] = "\ud800"
        for value in (wrong, request({"../main.py": "x=1"}), surrogate):
            wire = json.dumps({"version": 1, "kind": "request", "request": value}).encode() + b"\n"
            with self.assertRaises(protocol.ProtocolRefused): protocol.ControlDecoder().feed(wire)

    def test_truncated_or_repeated_finish(self):
        decoder = protocol.ControlDecoder(); decoder.feed(b'{"version":1')
        with self.assertRaises(protocol.ProtocolRefused): decoder.finish()
        decoder = protocol.ControlDecoder(); decoder.finish()
        with self.assertRaises(protocol.ProtocolRefused): decoder.finish()

    def test_frame_control_count_and_byte_floods(self):
        for wire in (b"x" * (protocol.MAX_FRAME_BYTES + 1),
                     frame("stop") * (protocol.MAX_FRAMES + 1),
                     b" " * protocol.MAX_CONTROL_BYTES + frame("stop"),
                     b"x" * (protocol.MAX_TOTAL_BYTES + 1)):
            decoder = protocol.ControlDecoder()
            with self.assertRaises(protocol.ProtocolRefused): decoder.feed(wire)
            self.assertEqual(len(decoder._buffer), 0)

    def test_all_split_points_and_crlf_preserve_actions_and_revocation(self):
        value = request({"main.py": "first=1\r\nsecond=2\n"})
        wire = frame("request", request=value) + frame("eof") + frame("stop")
        whole = protocol.ControlDecoder().feed(wire)
        for split in range(len(wire) + 1):
            decoder = protocol.ControlDecoder()
            parts = decoder.feed(wire[:split]) + decoder.feed(wire[split:])
            self.assertEqual(parts, whole)
            self.assertTrue(decoder.revoked)
        self.assertEqual(protocol.ControlDecoder().feed(wire.replace(b"\n", b"\r\n")), whole)

    def test_exact_frame_and_control_byte_limits(self):
        wire = frame("request", request=request())
        padded = wire[:-1] + b" " * (protocol.MAX_FRAME_BYTES - len(wire)) + b"\n"
        decoder = protocol.ControlDecoder()
        self.assertEqual(decoder.feed(padded)[0].kind, "request")
        eof, stop = frame("eof"), frame("stop")
        stop = stop[:-1] + b" " * (protocol.MAX_CONTROL_BYTES - len(eof) - len(stop)) + b"\n"
        self.assertEqual([a.kind for a in decoder.feed(eof + stop)], ["eof", "stop"])
        with self.assertRaises(protocol.ProtocolRefused):
            decoder.feed(frame("stop"))

    def test_split_control_flood_and_refusal_revoke_earlier_actions(self):
        decoder = protocol.ControlDecoder()
        self.assertEqual(decoder.feed(frame("request", request=request()))[0].kind, "request")
        self.assertFalse(decoder.revoked)
        for unused in range(protocol.MAX_FRAMES - 1):
            decoder.feed(frame("stop"))
        with self.assertRaises(protocol.ProtocolRefused):
            decoder.feed(frame("stop"))
        self.assertTrue(decoder.revoked)
        with self.assertRaises(protocol.ProtocolRefused):
            decoder.finish()

    def test_refusal_hides_validation_exception_context(self):
        import traceback
        decoder = protocol.ControlDecoder()
        with mock.patch.object(protocol.worker, "_source_request", side_effect=ValueError("PRIVATE")):
            try:
                decoder.feed(frame("request", request=request()))
            except protocol.ProtocolRefused as error:
                self.assertNotIn("PRIVATE", "".join(traceback.format_exception(error)))
            else:
                self.fail("Expected refusal")
        self.assertTrue(decoder.revoked)

    def test_mutable_or_nonbyte_input(self):
        for chunk in (bytearray(frame("stop")), "stop", None):
            with self.assertRaises(protocol.ProtocolRefused): protocol.ControlDecoder().feed(chunk)


if __name__ == "__main__":
    unittest.main()
