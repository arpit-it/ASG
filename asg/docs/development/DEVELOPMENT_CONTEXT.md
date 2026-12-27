# Focused development reads

Run these commands from the repository root with Python 3.9+ and Git.
The helper keeps no cache or separate backlog. Follow AGENTS.md, the
[coordination procedure](PARALLEL_DEVELOPMENT.md) and [CI policy](CI_POLICY.md).

## Ownership

```sh
python3 asg/tools/development_coordinator.py status | python3 asg/tools/development_context.py --owners
```

The view includes current owners, paths, expiry flags and the integration
revision pair. Released and reconciled records are counted. An expired
claim still occupies a slot. Check active worktrees, preserve local edits
and acquire the required lease through the coordinator before writing.
On error inspect the original status. Never treat an unreadable snapshot
as a free slot.

## Requirements and handoff

Verify main through the GitHub connector and synchronize local refs safely.
Compare the printed commit with that verified revision. Pin subsequent
reads to the same commit until the base changes.

```sh
revision=$(git rev-parse --verify origin/main)
python3 asg/tools/development_context.py --ref "$revision"
python3 asg/tools/development_context.py --ref "$revision" --feature F22
python3 asg/tools/development_context.py --ref "$revision" --feature CE01
```

Use `--repo PATH --ref WORKTREE` for local edits in an owned worktree.
Local files can change between reads. For repeat calls, pass `--since KEY`
only while the prior overview is still in context. The key covers displayed
selection rules and open rows. Always refresh the chosen contract, recent
evidence, active claims and remote state. Recheck affected source and
tests after changes. The key cannot authorize reuse of verification.

The 16 KiB views show source line numbers. Repeated long evidence lines
reference the first identical copy. Read relevant omitted sections, issue
details and failure logs directly. The canonical queue remains in
[REQUIREMENTS.md](../REQUIREMENTS.md). On a layout or size error, inspect
the original documents at the verified revision.

Run `python3 -B asg/tools/test_development_context.py` for focused regressions.
