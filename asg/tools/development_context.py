#!/usr/bin/env python3
"""Show ASG queue rules and recent evidence, or one feature. Never writes or fetches."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[2]
REQ = "asg/docs/REQUIREMENTS.md"
MEMORY = "asg/docs/history/AGENT_MEMORY.md"
PROGRESS = "asg/docs/history/PROGRESS.md"
LIMIT = 16 * 1024
ROW = re.compile(r"^- \[([ xX])\] (F\d{2,})\s+")
HEADINGS = (
    "## Completion and selection rules",
    "### Owner-authorized implementation and platform-validation separation",
    "### Owner priority and pending tracking",
    "### Owner-authorized coordinated development",
    "## Ordered feature queue",
    "## Post-current-queue marketplace and universal work",
    "### Child feature ledger",
    "## Adding new tasks",
)


def git(repo, *args):
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_OPTIONAL_LOCKS="0")
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY"):
        env.pop(name, None)
    result = subprocess.run(
        ["git", "--no-replace-objects", "-C", str(repo), *args],
        capture_output=True, env=env, timeout=20,
    )
    if result.returncode:
        raise ValueError(result.stderr.decode(errors="replace").strip()[:400] or "Git failed")
    return result.stdout.decode("utf-8")


def read_docs(repo, ref, paths):
    repo = repo.expanduser().resolve(strict=True)
    if Path(git(repo, "rev-parse", "--show-toplevel").strip()).resolve() != repo:
        raise ValueError("--repo must be the root of an ASG checkout")
    local = ref == "WORKTREE"
    rev = "HEAD" if local else ref
    sha = git(repo, "rev-parse", "--verify", "--end-of-options", rev + "^{commit}").strip()
    docs = {}
    for path in paths:
        if local:
            file = repo / path
            if file.resolve(strict=True) != file or not file.is_file():
                raise ValueError("Expected a regular local file at " + path)
            data = file.read_bytes().decode("utf-8")
        else:
            data = git(repo, "cat-file", "blob", sha + ":" + path)
        if not data.strip():
            raise ValueError("Empty document: " + path)
        docs[path] = data
    label = "WORKTREE including local edits, non-atomic, HEAD " if local else "commit "
    return label + sha, docs


def structure(lines):
    positions = []
    for title in HEADINGS:
        matches = [i for i, line in enumerate(lines)
                   if line == title or line.startswith(title + " — ")]
        if len(matches) != 1:
            raise ValueError(f"Expected exactly one heading {title!r}, found {len(matches)}")
        positions.append(matches[0])
    if positions != sorted(positions):
        raise ValueError("Unexpected order of ASG queue headings")
    _, _, _, _, start, gate, children, end = positions
    rows = {}
    for i in range(start + 1, end):
        if not lines[i].startswith("- ["):
            continue
        row = ROW.match(lines[i])
        if not row or row[2] in rows or gate < i < children:
            raise ValueError(f"Unexpected or duplicate queue row at L{i + 1}")
        rows[row[2]] = i
    if not any(i < gate for i in rows.values()) or not any(i > children for i in rows.values()):
        raise ValueError("Missing queue or child ledger rows")
    return positions, rows


def numbered(lines, indexes):
    return "".join(f"L{i + 1} {lines[i].strip()}\n" for i in indexes if lines[i].strip())


def section(lines, start):
    end = next((i for i in range(start + 1, len(lines))
                if lines[i].startswith(("#", "|"))), len(lines))
    if not any(s.strip() for s in lines[start + 1:end]):
        raise ValueError(f"Missing rule text after L{start + 1}")
    return numbered(lines, range(start, end))


def overview(lines, headings, rows):
    rules, platform, priority, owners, queue, gate, children, additions = headings
    text = "".join(section(lines, i) for i in (rules, platform, priority, owners, additions))
    for name in ("Selection gate", "Execution order"):
        matches = [i for i in range(gate, children) if lines[i].startswith(f"**{name}:** ")]
        if len(matches) != 1:
            raise ValueError(f"Expected one {name} rule")
        text += numbered(lines, matches)
    active = [i for i in rows.values() if i < gate and lines[i].startswith("- [ ]")]
    text += (f"\nOpen rows in L{queue + 1}–{gate}, in document order. "
             f"Completed rows and gated ledger L{children + 1}–{additions} omitted.\n")
    return text + (numbered(lines, active) or "No open rows here. Inspect the gate and ledger.\n")


def engine(lines, feature=None):
    boundaries = []
    for title in ("## Coding engine development phase", "### Existing requirements and implementation gaps"):
        matches = [i for i, line in enumerate(lines) if line == title]
        if len(matches) != 1:
            raise ValueError(f"Check coding priorities in {REQ}, expected one {title!r}")
        boundaries.append(matches[0])
    start, end = boundaries
    entries = {}
    for i in range(start + 1, end):
        if not lines[i].startswith("| CE"):
            continue
        fields = [v.strip() for v in lines[i].strip("|").split("|")]
        key = fields[0]
        if len(fields) != 5 or not re.fullmatch(r"CE\d+", key) or key in entries:
            raise ValueError(f"Check coding engine table at L{i+1}")
        entries[key] = i
    if not entries:
        raise ValueError("Missing coding engine table")
    if feature:
        if feature not in entries:
            raise ValueError(f"Missing coding priority {feature}")
        return (section(lines, start) + numbered(lines, [entries[feature]])
                + numbered(lines, range(max(entries.values()) + 1, end))
                + f"Check the related F requirements at L{end+1} and their delivery evidence.\n")
    priority = next(i for i in range(start + 1, end) if lines[i].strip())
    return (numbered(lines, [start, priority]) +
            f"CE priorities and dependencies L{start+1}–{end}, F crosswalk L{end+1}. "
            "Use --feature CE01 or the applicable CE ID.\n")


def detail(lines, headings, rows, feature):
    if feature.startswith("CE"):
        return engine(lines, feature)
    if feature not in rows:
        raise ValueError(f"No queue row for {feature}")
    start = rows[feature]
    end = min(i for i in (*rows.values(), headings[5], headings[-1]) if i > start)
    title = f"{feature} L{start + 1}–{end}. Overview and history omitted.\n"
    if start > headings[5]:
        title += f"Gated child. Read shared rules L{headings[5] + 1}–{headings[6]} first.\n"
    excerpt = numbered(lines, range(start, end))
    if len(excerpt.encode()) > 5500:
        keys = re.compile(r"^(?:- )?(?:Accept when |[^:]{0,48}(?:acceptance|scope|validation|priority|"
                          r"dependencies|runner contract|delivery|milestones|evidence)(?:/\w+)?:)", re.I)
        chosen = [i for i in range(start + 1, end)
                  if keys.match(lines[i].strip().replace("**", ""))]
        if not any("accept" in lines[i].lower() for i in chosen):
            raise ValueError(f"Cannot isolate acceptance. Inspect L{start + 1}–{end}")
        title += "Selected contract lines only. Inspect the source range for omitted detail.\n"
        excerpt = numbered(lines, [start, *chosen])
    return title + excerpt


def tail(path, data, budget, seen):
    lines = data.splitlines()
    result = ""
    additions = {}
    for i in reversed(range(max(0, len(lines) - 8), len(lines))):
        line = lines[i]
        entry = (f"L{i + 1} = {seen[line]}\n" if line in seen else numbered(lines, [i]))
        candidate = entry + result
        if len(candidate.encode()) > budget:
            if not result:
                prefix = lines[i].encode()[:budget - 80].decode("utf-8", "ignore")
                result = f"L{i + 1} {prefix}… [line truncated]\n"
            break
        result = candidate
        if len(line) > 80 and line not in seen:
            additions[line] = f"{Path(path).name}:L{i + 1}"
    seen.update(additions)
    return f"\n{path} ending at L{len(lines)} (earlier lines omitted)\n" + result


def render(source, docs, feature=None, since=None):
    lines = docs[REQ].splitlines()
    headings, rows = structure(lines)
    size = sum(len(data.encode()) for data in docs.values())
    text = (f"ASG {source}\nExcerpts only. Verify main, issues, PRs and claims independently. "
            f"Follow current AGENTS.md and owner instructions.\n{REQ}\n")
    if feature:
        text += detail(lines, headings, rows, feature)
    else:
        summary = engine(lines) + overview(lines, headings, rows)
        signature = hashlib.sha256(summary.encode()).hexdigest()[:16]
        text += f"Overview key {signature}\n"
        text += ("Same displayed rules and open rows. Recheck selected detail and evidence.\n"
                 if since == signature else summary)
        budget = (LIMIT - len(text.encode()) - 512) // 3
        if budget < 300:
            raise ValueError("Queue rules exceed the overview budget. Inspect the source directly.")
        seen = {}
        for path in (REQ, MEMORY, PROGRESS):
            text += tail(path, docs[path], budget, seen)
    footer = f"\nUTF-8 bytes read {size:,} | output {{:5d}} bytes\n"
    total = len((text + footer.format(0)).encode())
    if total > LIMIT:
        raise ValueError("Selection exceeds 16 KiB. Inspect the source range directly.")
    return text + footer.format(total)


def owners(status):
    """Filter a fresh coordinator status snapshot, retaining every unresolved lease."""
    if (not isinstance(status, dict) or not isinstance(status.get("claims"), list)
            or "integration" not in status):
        raise ValueError("Expected complete coordinator status on stdin")
    active = {}
    for row in status["claims"]:
        if not isinstance(row, dict):
            raise ValueError("Malformed coordinator claim")
        if row.get("status") in ("released", "reconciled"):
            continue
        fields = ("task", "owner", "worktree", "requirement")
        scope = row.get("scope")
        if (row.get("status") != "active" or type(row.get("expired")) is not bool
                or type(row.get("expires")) not in (int, float) or not math.isfinite(row["expires"])
                or not isinstance(scope, list) or not scope
                or any(not isinstance(p, str) or not p for p in scope)
                or any(not isinstance(row.get(k), str) or not row[k] for k in fields)
                or row["task"] in active):
            raise ValueError("Unknown or ambiguous claim. Inspect ownership before any edits.")
        active[row["task"]] = {k: row[k] for k in (*fields, "scope", "expired", "expires")}
    lock = status["integration"]
    if lock is not None:
        if (not isinstance(lock, dict) or not isinstance(lock.get("task"), str)
                or lock["task"] not in active or any(
                    not isinstance(lock.get(k), str) or not re.fullmatch("[a-f0-9]{40}", lock[k])
                    for k in ("head", "base"))):
            raise ValueError("Ambiguous integration. Inspect the coordinator directly.")
        lock = {k: lock[k] for k in ("task", "head", "base")}
    result = json.dumps({"active": list(active.values()), "integration": lock,
                         "retired_omitted": len(status["claims"]) - len(active),
                         "notice": "Snapshot only. Expired claims remain occupied until reconciled."})
    if len(result) > LIMIT:
        raise ValueError("Inspect full active scopes directly. No lease was changed.")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=ROOT, help="ASG repository root")
    source_type = parser.add_mutually_exclusive_group(required=True)
    source_type.add_argument("--ref", help="local Git revision, or WORKTREE for local edits")
    source_type.add_argument("--owners", action="store_true", help="read coordinator status JSON from stdin")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--feature", type=str.upper, help="show only one feature, e.g. F22 or CE01")
    mode.add_argument("--since", help="omit unchanged overview text already read with this key")
    args = parser.parse_args()
    try:
        if args.owners:
            if args.feature or args.since:
                parser.error("--owners cannot select ledger excerpts")
            print(owners(json.load(sys.stdin)))
            return
        source, docs = read_docs(args.repo, args.ref, [REQ] if args.feature else [REQ, MEMORY, PROGRESS])
        sys.stdout.buffer.write(render(source, docs, args.feature, args.since).encode("utf-8"))
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        parser.error(str(error)[:500])


if __name__ == "__main__":
    main()
