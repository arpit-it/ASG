# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
import unittest
from unittest.mock import patch

import html_container_browser_probe as browser
import html_container_worker_probe as worker
from test_html_container_worker_probe import Daemon, ID, NONCE


class BrowserDaemon(Daemon):
    def __init__(self, ready=True):
        super().__init__()
        self.value['Config']['Cmd'] = ['-e', browser.SCRIPT]
        self.ready = ready

    def __call__(self, argv):
        args = argv[3:] if len(argv) > 1 and argv[1] == '--host' else argv[1:]
        if args[0] == 'logs':
            self.calls.append(args)
            return json.dumps({'kind': 'ASG_BROWSER_STARTUP_READY', 'child': 2}
                              if self.ready else {'kind': 'ASG_BROWSER_REFUSED', 'reason': 'sandbox-startup-refused'})
        return super().__call__(argv)


class BrowserProbeTests(unittest.TestCase):
    def execute(self, daemon):
        with patch.object(worker.secrets, 'token_hex', return_value=NONCE):
            return browser.BrowserProbe('/docker', run=daemon).execute()

    def test_fixed_command_preserves_restrictions_and_no_library_defaults(self):
        args = worker.create_arguments(NONCE, script=browser.SCRIPT)
        self.assertEqual(args[:-1], worker.create_arguments(NONCE)[:-1])
        for forbidden in ['--no-sandbox', '--disable-setuid-sandbox', '--disable-seccomp-filter-sandbox',
                          'shell:true', 'require(\'playwright\')']:
            self.assertNotIn(forbidden, browser.SCRIPT)
        self.assertIn("env:{HOME:'/tmp',TMPDIR:'/tmp',PATH:'/usr/bin:/bin'}", browser.SCRIPT)
        self.assertIn('chrome-linux-arm64/chrome', browser.SCRIPT)
        self.assertIn('32768', browser.SCRIPT)
        self.assertIn('15000', browser.SCRIPT)

    def test_browser_command_cannot_be_mistaken_for_inert_identity(self):
        daemon = BrowserDaemon()
        with self.assertRaises(worker.Refused):
            worker.validate_container(daemon.value, ID, NONCE)
        self.assertEqual(worker.validate_container(daemon.value, ID, NONCE,
                         script=browser.SCRIPT)['Status'], 'created')
        daemon.value['Config']['Cmd'] = ['-e', worker.SCRIPT]
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertFalse(any(x[0] in ('start', 'stop', 'rm') for x in daemon.calls))

    def test_ready_requires_browser_protocol_and_cleanup(self):
        daemon = BrowserDaemon()
        result = self.execute(daemon)
        self.assertTrue(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertIn('not renderer Stop', result['limitations'])

    def test_browser_refusal_cleans_owned_wrapper_and_never_passes(self):
        daemon = BrowserDaemon(ready=False)
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'own-container-removed')
        self.assertTrue(result['stop_requested'])
        self.assertEqual(result['startup_refusal'], 'sandbox-startup-refused')

    def test_unknown_ownership_never_removes_or_stops(self):
        daemon = BrowserDaemon()
        daemon.changed_label = True
        result = self.execute(daemon)
        self.assertFalse(result['passed'])
        self.assertEqual(result['cleanup'], 'unknown')
        self.assertFalse(any(x[0] in ('stop', 'rm') for x in daemon.calls))

    def test_diagnostics_refuse_private_or_unbounded_layout(self):
        for layout in [['/private/secret'], ['x'] * 33, ['../secret/extra'], [True]]:
            raw = json.dumps({'kind': 'ASG_BROWSER_REFUSED',
                              'reason': 'sandbox-startup-refused', 'layout': layout})
            probe = browser.BrowserProbe('/docker', run=lambda args: raw)
            self.assertEqual(probe.call('logs', ID), raw)
            self.assertEqual(probe.refusal, 'sandbox-startup-refused')
            self.assertFalse(hasattr(probe, 'layout'))

    def test_unknown_refusal_text_cannot_become_shared_diagnostic(self):
        raw = json.dumps({'kind': 'ASG_BROWSER_REFUSED', 'reason': '/private/secret',
                          'layout': ['chromium-1248/chrome-linux-arm64']})
        probe = browser.BrowserProbe('/docker', run=lambda args: raw)
        probe.call('logs', ID)
        self.assertFalse(hasattr(probe, 'refusal'))
        self.assertFalse(hasattr(probe, 'layout'))

    def test_malformed_diagnostic_reason_never_escapes_cleanup(self):
        for reason in [[], {}, True, None]:
            raw = json.dumps({'kind': 'ASG_BROWSER_REFUSED', 'reason': reason})
            probe = browser.BrowserProbe('/docker', run=lambda args: raw)
            self.assertEqual(probe.call('logs', ID), raw)
            self.assertFalse(hasattr(probe, 'refusal'))

    def test_cli_does_not_admit_source_image_url_or_browser_flags(self):
        for option in ['--source', '--image', '--url', '--no-sandbox']:
            with self.subTest(option=option), patch('sys.stderr'), self.assertRaises(SystemExit):
                browser.main([option, 'untrusted'])


if __name__ == '__main__':
    unittest.main()
