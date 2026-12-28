# CI usage policy

## Focused PR validation — owner-authorized 3 December 2026

Ordinary PR publication runs implemented/relevant regression tests, not every
Flutter/Python test and not app builds or independent-project generation. The
required status names remain `Flutter checks and web build` and
`Python runtime fixtures` for compatibility; the first is a historical check
name, not a claim that a PR app build ran. Both gates require the focused job to
succeed and propagate failed, cancelled or unexpectedly skipped checks.

The deterministic planner `.github/scripts/pr_test_plan.py` selects changed/new
regression tests and existing matching tests. A PR may extend selection with a
changed `.github/pr-tests.json` containing only version 1 and explicit `flutter`,
`browser`, `python` test-path lists. An unchanged manifest is ignored to prevent
stale selection. Missing relevant tests for a runtime change or malformed/unsafe
plans refuse with an actionable error; there is no unfiltered suite fallback.
Selected paths must be regular contained tests, never executable declarations,
shell snippets, flags or test-query filters. Reviewers still assess whether the
selected tests cover the behavior and regressions.

Flutter changes retain formatting and analysis plus selected VM/Chrome tests.
Python-only changes run selected Python tests without downloading Flutter unless
a selected existing browser integration requires the SDK. Small scope/selection
policy tests and whitespace checks always run. Selected tests may exercise the
feature they cover; there is no blanket app-build/generation stage in PR CI.

Only modifications to the exact existing history allowlist qualify for the
history-only route: `asg/docs/REQUIREMENTS.md`,
`asg/docs/history/AGENT_MEMORY.md`, `asg/docs/history/PROGRESS.md`.
Its malformed/add/delete/rename cases remain explicitly tested. Other
non-runtime documentation uses policy checks; unknown runtime selections fail
rather than silently reporting coverage. Evidence remains tied to exact heads;
no live model/device result is reused as different-host acceptance.

The owner can explicitly dispatch `CI` to run the full regression suite. The
separate unchanged `Post-merge builds` workflow performs main web and independently
generated-project builds, or its approved owner-manual build-only fallback.
Ordinary PRs never select the local runner. Preserve read-only permissions, pinned
actions, required status names, repository visibility/protections and $0 budget.
This authorization supersedes older instructions requiring complete regressions
and builds for every PR; it does not bypass review or merge protection.

## Approved single-use local runner

The owner authorized the official repository-scoped runner on 24 November 2026,
including acceptance of the GitHub Customer Agreement. No paid budget increase,
repository visibility change, permanent service or unattended host execution is
authorized by this policy.

The manual CI `local_runner` input defaults to false. Only a repository-owner
manual dispatch can use the reviewed `asg-single-use` macOS/ARM64 label. Ordinary
PR events always target hosted Linux, including external forks; they cannot select
the local runner. Register one ephemeral worker per job, serialize the jobs and
retire it afterward. The dispatching owner must review the exact workflow/source
revision before starting the worker. Use existing Flutter 3.47.6, Python 3.12 and
Chrome; local jobs skip setup actions that would install replacement toolchains.
The scope job verifies these tools. Runner process PATH and CHROME_EXECUTABLE are
set explicitly; credentials and registration tokens stay outside the repository.
No inference workers are started, stopped or replaced by CI.

Local macOS CI is macOS evidence, not proof of unavailable Linux/device behavior.
Required CI must actually execute and pass on the exact published revision; local
logs or synthetic statuses cannot replace it. The zero-dollar account budget
remains unchanged. Monthly gross usage is not the same as net billed charges.

The `Post-merge builds` workflow also permits an explicit owner-manual
`local_runner=true` dispatch. Main pushes keep hosted build-only behavior;
non-owner or non-main manual dispatches are refused, and a push cannot select the local
runner. This fallback runs only the existing web and independently generated
project builds on the exact reviewed main revision. It does not rerun the full
regression suite already validated on its PR. Use the same approved ephemeral
runner, existing-toolchain verification and cleanup procedure; keep the input
false by default and workflow permissions read-only.

Reviewed recovery native acceptance and its import-only consumers have exact-path, SHA256-pinned focused routing. The planner requires selected pure recovery coverage and its tracked fixture, refuses changed bytes or explicit focused native requests, and still formats/analyzes those paths. Manual full discovery remains unchanged and retains these suites. This route does not certify native acceptance or permit general native exclusions.

Source-review acceptance preserves the entire reviewed legacy suite at an exact SHA256-pinned dedicated path. Its two import-only consumers require exact base/current migration proof and the union of pure review, candidate and recovery coverage. The replacement same-stem pure suite remains selected; changed review fixtures require explicit matching and retirement tests. Altered or explicitly focused native paths and unchanged future selected native consumers refuse. Manual full discovery and all native assertions remain unchanged.

The initial HTTP journal test has one exact migration from its original analysis
fixture to an approved source edit. The planner checks both SHA256 values and
still requires the pure candidate test and fixture. Run the journal itself on
macOS with supplied HTTP and separately with the real local worker. Its live
test stays opt-in. All other native import-only migrations retain their existing
byte comparison. The history allowlist and required checks are unchanged.
