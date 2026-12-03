# Continuous integration

PRs run a deterministic focused test plan covering the implemented change:
changed/new tests, matching existing tests, and any explicit changed test-only
manifest. Flutter changes run formatting/analysis and selected VM/browser tests;
Python changes run selected Python regressions. The scope/selector tests and
whitespace checks stay mandatory. Missing relevant tests or invalid paths/plans
fail clearly instead of running an unfiltered suite or silently passing.

The required status names stay `Flutter checks and web build` and `Python runtime
fixtures`, but PR CI does not build the app or generate an independent project.
Both statuses validate the focused job result, including failure/cancellation.
The historical Flutter status name is retained for protection compatibility.

The owner can manually dispatch the complete regression workflow when needed.
App and independent-project builds belong to the separate main build-only
workflow. Its approved owner-manual fallback, read-only permissions, action pins,
existing local-toolchain checks and ephemeral runner rules are unchanged. See
[CI policy](CI_POLICY.md) for the 3 December 2026 authorization, exact history-only
allowlist and optional changed `.github/pr-tests.json` format.

No default CI test establishes live Qwen inference or unavailable-platform device
support. A skipped live test is not an inference pass. Run relevant platform
checks when the behavior needs that evidence; report exact head/host and actual
passed/skipped results. Preserve approval, Stop, recovery, last working outputs,
independent review and required merge protections.

The app targets Android, iOS, web, macOS, Windows and Linux. Hosted Linux test
results do not establish those product/device capabilities. Keep source,
fixture, actual browser and native acceptance distinct.
