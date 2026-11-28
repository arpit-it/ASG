# CI usage policy

Code, tests, tools, dependencies, workflow changes, unknown diffs and manual dispatches of the `CI` workflow
retain the complete Flutter and Python regressions. Both required status names
remain: `Flutter checks and web build` and `Python runtime fixtures`.

Only modifications to these exact non-runtime Markdown records qualify for the
history-only path: `asg/docs/REQUIREMENTS.md`,
`asg/docs/history/AGENT_MEMORY.md`, `asg/docs/history/PROGRESS.md`.
Adds, deletions, renames, unknown paths, malformed diffs and missing bases require
full checks. The scope job always runs classifier regressions and whitespace
validation. The Flutter aggregate accepts skipped expensive jobs only for a
successful history-only classification; failures, cancellation and unknown
outputs fail closed. The Python required job validates scope before conditional
runtime steps. This policy does not reuse model/device evidence.

PRs run validation once. Main pushes run web and independently generated-project
builds, without duplicating the already reviewed PR regression suite. History-only
main pushes skip builds. Manual `CI` workflow runs always run the complete suite and then
build. All existing validation/build commands, pinned actions, read-only workflow
permissions and time limits are preserved.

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
