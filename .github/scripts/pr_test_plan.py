# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Select explicit relevant PR tests; never build apps or fall back to a full suite."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys

HISTORY = frozenset({
    'asg/docs/REQUIREMENTS.md', 'asg/docs/history/AGENT_MEMORY.md',
    'asg/docs/history/PROGRESS.md',
})
# Reviewed native acceptance and import-only consumers remain in manual full tests.
# Focused omission is tied to exact bytes and required pure recovery coverage.
CANDIDATE_VIEW_TEST = 'asg/test/source_candidate_view_test.dart'
CANDIDATE_VIEW_NATIVE = 'asg/test/source_candidate_view_native_acceptance_test.dart'
NATIVE_ACCEPTANCE_BYTES = {'asg/test/agent_session_publication_store_test.dart': '7026383dcfb154c6a5e46283a19107c8690938b1c8414dc992dc7eace0ad9010',
 'asg/test/agent_session_publication_test.dart': 'ed546556f5a047a5ae8090c4c94f464a8fad1a5ae4af85d46c3c03e563571843',
 'asg/test/agent_task_decision_store_test.dart': '399209aacb6a8ed40ed93c36fdc12762fa26bc3438da62425c884bad59a6fb0a',
 'asg/test/native_candidate_acknowledgement_close_test.dart': 'd412762d321b101d41e99f72bddffdf386b89ac623488af3ba0da25d3cc93dc2',
 'asg/test/native_recovery_initial_admission_test.dart': '9cb13586eb8f5390eeda9b2b5db22add08eaf8e9759aba24bb0af9e5ad847ab0',
 'asg/test/native_recovery_working_rollback_test.dart': '58811208eb609e848d11389b0a2e6e116386cda55a4ebc9b1314be23ff24bba4',
 'asg/test/native_request_task_confirmation_test.dart': '39c51f80e7c621043866d4bd340342c58a90eb980d8003d1853b1704a9dd0c2b',
 'asg/test/native_selected_repair_task_confirmation_test.dart': '316198ee1db1a14f16ab3b0cb97c0895316713439a0c37252e8a8226299e65f6',
 'asg/test/published_task_evidence_store_test.dart': 'bdc35899015d0ebcf1a155f1e6cd0d386a0416620fbe6698d002f1d3c643bb83',
 'asg/test/saved_candidate_recovery_native_acceptance_test.dart': '39d2d9bed35d0777b0cb2f1d1757edb0c57e5b9a5b9b0777389c939ad5dbed5a',
 'asg/test/saved_candidate_recovery_screen_test.dart': '4425d463408087ad754aa21d4cff6a1fd40678430a2e38d265177c5627701599',
 CANDIDATE_VIEW_NATIVE: '844833792c7158bfa3a1b7e709d19019edc1e94f8ea857dc29e81bd191523adf'}
NATIVE_PURE_TEST = 'asg/test/saved_candidate_recovery_controller_test.dart'
NATIVE_PURE_FIXTURE = 'asg/test/fixtures/saved_candidate_recovery_fixture.dart'

# One reviewed migration for the initial HTTP journal's explicit edit task.
# The new bytes are independently pinned in CANDIDATE_NATIVE_BYTES below.
INITIAL_JOURNAL = 'asg/test/initial_request_live_test.dart'
INITIAL_JOURNAL_BASE = 'bbdbdbc6dfd6ff072ac8dbd8e6117ebee4d6c6ecfe6d0dfb4dbc1c27cd7b2350'

# The approval withdrawal fixture must not trigger its own conditional write.
CANDIDATE_NATIVE = 'asg/test/source_candidate_native_acceptance_test.dart'
CANDIDATE_NATIVE_BASE = 'd3ef21146a40830637b5d6190f11e05d076d6fe489149e40123dbcaa79ee38b8'

# Candidate acceptance uses independently reviewed exact bytes and migration pairs.
CANDIDATE_NATIVE_BYTES = {'asg/test/agent_execution_checkpoint_test.dart': 'a4e688adc7b18c169889e5f4fb4b6c92aa5abb1bc00b714f13fa2512283ba6f4',
 'asg/test/agent_session_admission_test.dart': '047479c09c9f7c289e9b541d3c37200de45eb53e9ae90eed18bc247d9e647628',
 'asg/test/agent_session_controller_test.dart': '91e5f38ad225941d1e3a6ae8c0f70b8fb72f42fce46946aeee652ba1e8e347f0',
 'asg/test/agent_session_run_status_test.dart': '19475b0fec81f241e60404f239533a6bd0a5a06cc91b281571427b969303b952',
 'asg/test/agent_session_screen_test.dart': '3b2d7ca8566b035bcc2ef7a29ef7c853fe4d18cb2fcaa1def5b6712224038afc',
 'asg/test/agent_session_store_test.dart': '4a1de6c5f57cde158513ebc33c085ef488c88f48fd128226ccd03a35743fbe6e',
 'asg/test/approved_source_proposer_test.dart': 'a089fd2bca45329a6485e6d6d3cf7d96de1670241267983528a024ae77afa006',
 'asg/test/candidate_promotion_native_test.dart': '9e49109c9a7f773a9f1dd285c36322bc2ee3e4ed74f9fe75ecd4d4cd6d494944',
 'asg/test/candidate_reopen_context_store_test.dart': 'b6f43c170b131fc72ec02e40ab3529b829165834e6c0e9937e42899b9246ee33',
 'asg/test/candidate_reopen_context_test.dart': '2bed56b8a050734ca408c5852124a74ff570fae63bd5ca40e325a2f5196d931c',
 'asg/test/candidate_repair_lineage_store_test.dart': 'e602b9c184f30899419b176dae827b84aad14065ed8120aefd2351188eecc2ec',
 'asg/test/candidate_repair_proposer_test.dart': '5ed4d11ef186867bcc03af3485f3e8c7c63844ca176f16e05ea3ba342f4d9d3c',
 'asg/test/candidate_request_lineage_test.dart': '5adc3df15fba9c450d5560eb42999a32c88e8a97096cd58e55875e65e2066fcf',
 'asg/test/candidate_task_history_store_test.dart': '108c3c8de8a5e9d9e38a03b94bb67ccf6a8e5da56c7485059bc9dfc245654c87',
 'asg/test/candidate_verification_store_test.dart': '3e512fb3e297b2dddbb461e813043712f1556895e47e20c4180e9f153ddda671',
 'asg/test/initial_request_http_journal_test.dart': 'bbb3d287dfc1f30ead8f4526f275f09324642f1735828d0c3658daa507ea8c8d',
 'asg/test/initial_request_live_test.dart': '915e51a908213dd5bebe0f96951abee38dbbb7afe475c9a91311f6e08e4c9df9',
 'asg/test/published_task_evidence_store_test.dart': 'd049a76ea919e3f029563290a70eac4fd406f02dc9d253b621728024993e6e44',
 'asg/test/repair_attempt_store_test.dart': 'f088107747dd004ee2c21ac881161b26fd37ce36c849ceb92cc3ba538bafe0bf',
 'asg/test/repair_history_test.dart': 'a3b3e6f56ec2aaa1009876a73c9a4cd5720a2f2969e274f75f3db1267bbee8f0',
 'asg/test/runtime_setup_disposal_test.dart': '83490fdbeca8883695ff08524441952da62c0793a6d5dea8646027c8a27ab278',
 'asg/test/saved_candidate_recovery_native_acceptance_test.dart': 'b2c2f96279b4aa13a7230f376a1cbef53de7a934eaf76cef4303c18aaa7c04c6',
 'asg/test/selected_repair_request_store_test.dart': '42768e1679894ae21c3c99806536823d1422b344d7b96cd4ceffdf92f0b96a39',
 'asg/test/session_proposal_request_store_test.dart': '616ce1c405341f8b2f06e1cbcfc711293bd8eed83c0ae3191d98028716e49ba6',
 'asg/test/source_candidate_execution_history_test.dart': '4cf16c5df3580d2dcd40ed4eac13f76ba3297ed9f681dab313d3985edee2df04',
 CANDIDATE_NATIVE: '489b565f93f1aefe88151a97f76217ed8ba412d69b722f097dd5398ab7241d45',
 'asg/test/source_connection_selection_test.dart': '7fd5ef16dc7a9286ce397d81e19551aa8b1053f4c6ae395446eee54190d86716',
 'asg/test/source_model_provenance_test.dart': '33b3a1744c556cb29530748656de3244c5ba153d94f7fb128a071e4666f89393',
 'asg/test/source_review_native_acceptance_test.dart': 'f9a07f21c2a76cbf6ea7ff59a313605623a327072ac91933345c97d8fb1df208',
 'asg/test/source_review_screen_test.dart': '430d7950b6de77b96d881e16c1756e67d4efb42dbc3c144ada1501f3936163c5'}
RECOVERY_NATIVE_PATHS = frozenset(NATIVE_ACCEPTANCE_BYTES)
NATIVE_ACCEPTANCE_BYTES.update(CANDIDATE_NATIVE_BYTES)
CANDIDATE_NATIVE_IMPORTERS = frozenset(['asg/test/agent_execution_checkpoint_test.dart', 'asg/test/agent_session_admission_test.dart', 'asg/test/agent_session_controller_test.dart', 'asg/test/agent_session_run_status_test.dart', 'asg/test/agent_session_screen_test.dart', 'asg/test/agent_session_store_test.dart', 'asg/test/approved_source_proposer_test.dart', 'asg/test/candidate_promotion_native_test.dart', 'asg/test/candidate_reopen_context_store_test.dart', 'asg/test/candidate_reopen_context_test.dart', 'asg/test/candidate_repair_lineage_store_test.dart', 'asg/test/candidate_repair_proposer_test.dart', 'asg/test/candidate_request_lineage_test.dart', 'asg/test/candidate_task_history_store_test.dart', 'asg/test/candidate_verification_store_test.dart', 'asg/test/initial_request_http_journal_test.dart', 'asg/test/initial_request_live_test.dart', 'asg/test/published_task_evidence_store_test.dart', 'asg/test/repair_attempt_store_test.dart', 'asg/test/repair_history_test.dart', 'asg/test/runtime_setup_disposal_test.dart', 'asg/test/saved_candidate_recovery_native_acceptance_test.dart', 'asg/test/selected_repair_request_store_test.dart', 'asg/test/session_proposal_request_store_test.dart', 'asg/test/source_candidate_execution_history_test.dart', 'asg/test/source_connection_selection_test.dart', 'asg/test/source_model_provenance_test.dart', 'asg/test/source_review_screen_test.dart'])
CANDIDATE_PURE_TEST = 'asg/test/source_candidate_controller_test.dart'
CANDIDATE_RETIREMENT_TEST = 'asg/test/source_candidate_controller_retirement_test.dart'
CANDIDATE_PURE_FIXTURE = 'asg/test/fixtures/source_candidate_fixture.dart'

# Review acceptance requires the same pure coverage for the dedicated
# suite and its two import-only consumers. Pin both fixture revisions for
# the async capture and explicit selection update.
REVIEW_NATIVE = 'asg/test/source_review_native_acceptance_test.dart'
REVIEW_NATIVE_BASE = '85afcc27f769a84d5a6e5a37b1edeb05ca8999a8618147f34057bf49bd5dd47b'
REVIEW_PURE_TEST = 'asg/test/source_review_controller_test.dart'
REVIEW_RETIREMENT_TEST = 'asg/test/source_review_controller_retirement_test.dart'
REVIEW_PURE_FIXTURE = 'asg/test/fixtures/source_review_fixture.dart'
REVIEW_NATIVE_IMPORTERS = frozenset({
    'asg/test/native_request_task_confirmation_test.dart',
    'asg/test/native_selected_repair_task_confirmation_test.dart',
})
REVIEW_NATIVE_PATHS = REVIEW_NATIVE_IMPORTERS | {REVIEW_NATIVE}

MANIFEST = '.github/pr-tests.json'
POLICY_TESTS = frozenset({
    '.github/scripts/test_ci_scope.py', '.github/scripts/test_pr_test_plan.py',
})
POLICY_SOURCES = frozenset({
    '.github/scripts/ci_scope.py', '.github/scripts/pr_test_plan.py',
    '.github/scripts/flutter_test_shard.py',
})
SHARD_POLICY_TEST = '.github/scripts/test_flutter_test_shard.py'
POLICY_ONLY_TESTS = POLICY_TESTS | {SHARD_POLICY_TEST}
DOC_SUFFIXES = frozenset({'.md', '.rst', '.adoc'})
BROWSER_SHARED = frozenset({
    'test/ask_screen_test.dart', 'test/agent_execution_checkpoint_number_test.dart',
})
PYTHON_BROWSER = frozenset({
    'asg/tools/test_browser_model_transport.py', 'asg/tools/test_html_site_template.py',
})
TRANSPORT_TEST = 'asg/test/browser_model_transport_test.dart'
TRANSPORT_DRIVER = 'asg/tools/test_browser_model_transport.py'
MAX_DIFF_BYTES = 4 * 1024 * 1024
MAX_TESTS = 256


class Refused(ValueError):
    """A static actionable selection refusal, never raw Git diagnostics."""


def require(condition, message):
    if not condition:
        raise Refused(message)


def safe_path(value):
    require(isinstance(value, str) and 0 < len(value) <= 512,
            'Expected a bounded repository-relative path.')
    parts = value.split('/')
    require(all(p not in ('', '.', '..') and not p.startswith('-') and re.fullmatch(r'[A-Za-z0-9_.-]+', p)
                for p in parts) and not value.startswith('/'),
            'Unsafe path; flags, filters, traversal and linked inputs are refused.')
    return value


def regular(root, value):
    safe_path(value)
    current = root
    for index, part in enumerate(value.split('/')):
        current = current / part
        info = current.lstat()
        require(not stat.S_ISLNK(info.st_mode), 'Linked test/configuration paths are refused.')
        if index < len(value.split('/')) - 1:
            require(stat.S_ISDIR(info.st_mode), 'Expected a regular parent directory.')
        else:
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1,
                    'Expected a regular nonlinked file.')
    return current


def git(root, arguments, *, run=subprocess.run):
    result = run(['git', *arguments], cwd=root, capture_output=True,
                 check=False, timeout=30)
    require(result.returncode == 0 and isinstance(result.stdout, bytes),
            'Could not read the exact Git diff or tracked inventory.')
    require(len(result.stdout) <= MAX_DIFF_BYTES, 'Git metadata exceeds the supported bound.')
    return result.stdout


def parse_diff(raw):
    require(isinstance(raw, bytes) and 0 < len(raw) <= MAX_DIFF_BYTES,
            'An exact nonempty PR diff is required.')
    parts = raw.split(b'\0')
    require(parts[-1] == b'' and (len(parts) - 1) % 2 == 0,
            'Malformed name-status diff.')
    changes = []
    for status, path in zip(parts[:-1:2], parts[1:-1:2]):
        require(status in (b'A', b'M', b'D'),
                'Unsupported diff status; renames and type changes require explicit reconciliation.')
        try:
            value = path.decode('utf-8', errors='strict')
        except UnicodeError:
            raise Refused('Malformed UTF-8 diff path.') from None
        changes.append((status.decode(), safe_path(value)))
    require(len(changes) <= 4096 and len({p for _, p in changes}) == len(changes),
            'Duplicate or excessive changed paths.')
    return changes


def tracked_paths(root, *, run=subprocess.run):
    raw = git(root, ['ls-files', '-z'], run=run)
    require(raw.endswith(b'\0'), 'Missing tracked test inventory.')
    try:
        values = raw[:-1].decode('utf-8', errors='strict').split('\0')
    except UnicodeError:
        raise Refused('Malformed tracked inventory.') from None
    require(len(set(values)) == len(values), 'Duplicate tracked paths.')
    return frozenset(values)


def test_kind(path):
    value = PurePosixPath(path)
    if path.startswith('asg/test/') and value.name.endswith('_test.dart'):
        return 'flutter'
    if (path.startswith('asg/tools/') or path.startswith('.github/scripts/')) and \
            value.name.startswith('test_') and value.suffix == '.py':
        return 'python'
    return None


def test_path(root, path, kind, tracked):
    safe_path(path)
    require(test_kind(path) == kind and path in tracked,
            'Select an existing tracked test file of the declared language.')
    regular(root, path)
    return path


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, 'Duplicate manifest keys are refused.')
        result[key] = value
    return result


def manifest(root, changes, tracked):
    selected = {'flutter': [], 'browser': [], 'python': []}
    changed = next((status for status, path in changes if path == MANIFEST), None)
    if changed is None or changed == 'D':
        return selected  # An unchanged manifest is never authority for this PR.
    require(MANIFEST in tracked, 'Changed test manifest must be tracked.')
    path = regular(root, MANIFEST)
    require(path.stat().st_size <= 65536, 'Test manifest exceeds its bound.')
    value = json.loads(path.read_text(encoding='utf-8'), object_pairs_hook=unique_object)
    require(isinstance(value, dict) and set(value) == {'version', 'flutter', 'browser', 'python'}
            and type(value['version']) is int and value['version'] == 1,
            'Manifest must be version 1 with only flutter/browser/python path lists.')
    for key in selected:
        paths = value[key]
        require(isinstance(paths, list) and len(paths) <= MAX_TESTS,
                'Manifest test selections must be bounded path lists.')
        require(all(isinstance(p, str) for p in paths) and len(set(paths)) == len(paths),
                'Duplicate or non-string manifest paths are refused.')
        selected[key] = [test_path(root, p, 'python' if key == 'python' else 'flutter', tracked)
                         for p in paths]
    return selected


def documentation(path):
    name = PurePosixPath(path).name
    if name.lower().startswith('requirements') and name.endswith('.txt'):
        return False
    return (PurePosixPath(path).suffix in DOC_SUFFIXES or
            name in ('LICENSE', 'NOTICE', 'README', 'README.txt') or
            (path.startswith(('docs/', 'asg/docs/')) and path.endswith('.txt')))


def flutter_runtime(path):
    return path.startswith('asg/') and (
        path.endswith('.dart') or path in ('asg/pubspec.yaml', 'asg/pubspec.lock') or
        any(path.startswith('asg/' + platform + '/')
            for platform in ('android', 'ios', 'macos', 'windows', 'linux', 'web')))


def make_plan(root, changes, tracked, *, base_contents=None):
    root = Path(root).resolve()
    require(bool(changes), 'An exact nonempty PR diff is required.')
    for status, path in changes:
        safe_path(path)
        if status != 'D':
            regular(root, path)
    if all(status == 'M' and path in HISTORY for status, path in changes):
        return {'version': 1, 'history_only': True, 'flutter_vm': [], 'browser': [],
                'python': [], 'format': [], 'flutter_checks': False,
                'requires_flutter': False, 'requires_browser': False}
    chosen = manifest(root, changes, tracked)
    # A same-stem or concurrently changed test does not establish coverage of
    # shared fixtures. Dart imports can be conditional, exported or generated;
    # do not guess a dependency graph from a permissive text scan. A changed
    # explicit manifest is the existing reviewable authority for this case.
    shared_helpers = [path for _, path in changes
                      if path.startswith('asg/test/') and path.endswith('.dart')
                      and test_kind(path) is None]
    require(not shared_helpers or chosen['flutter'] or chosen['browser'],
            'Changed shared Dart test helpers need a changed explicit test manifest '
            'listing relevant direct and transitive consumer tests.')
    dart = set(chosen['flutter'])
    browser_explicit = set(chosen['browser'])
    python = set(chosen['python'])
    needs_flutter_coverage = False
    needs_python_coverage = False
    nonpolicy_python_runtime = False
    unknown_runtime_changed = False
    workflow_changed = False
    changed_dart = set()
    for status, path in changes:
        kind = test_kind(path)
        workflow_changed |= path.startswith('.github/workflows/')
        if (kind is None and not documentation(path) and path != MANIFEST and
                not path.startswith('.github/workflows/')):
            stem = PurePosixPath(path).stem
            dart.update(p for p in tracked if test_kind(p) == 'flutter' and
                        PurePosixPath(p).name == stem + '_test.dart')
            python.update(p for p in tracked if test_kind(p) == 'python' and
                          PurePosixPath(p).name == 'test_' + stem + '.py')
            if not flutter_runtime(path) and not path.endswith('.py'):
                unknown_runtime_changed = True
        if status != 'D' and kind:
            test_path(root, path, kind, tracked)
            (dart if kind == 'flutter' else python).add(path)
        if flutter_runtime(path):
            needs_flutter_coverage = True
            if status != 'D' and path.endswith('.dart'):
                regular(root, path)
                changed_dart.add(path[4:])
            if kind != 'flutter':
                expected = PurePosixPath(path).stem + '_test.dart'
                dart.update(p for p in tracked if test_kind(p) == 'flutter' and
                            PurePosixPath(p).name == expected)
        if path.endswith('.py'):
            needs_python_coverage = True
            nonpolicy_python_runtime |= kind != 'python' and path not in POLICY_SOURCES
            expected = 'test_' + PurePosixPath(path).stem + '.py'
            python.update(p for p in tracked if test_kind(p) == 'python' and
                          PurePosixPath(p).name == expected)
    if TRANSPORT_TEST in dart or TRANSPORT_TEST in browser_explicit:
        dart.discard(TRANSPORT_TEST)
        browser_explicit.discard(TRANSPORT_TEST)
        python.add(test_path(root, TRANSPORT_DRIVER, 'python', tracked))
    if NATIVE_PURE_FIXTURE in {path for _, path in changes}:
        require({NATIVE_PURE_TEST,
                 'asg/test/saved_candidate_recovery_controller_retirement_test.dart'} <=
                set(chosen['flutter']),
                'Changed recovery fixture requires explicit pure matching and retirement consumers.')
    if CANDIDATE_PURE_FIXTURE in {path for _, path in changes}:
        require({CANDIDATE_PURE_TEST, CANDIDATE_RETIREMENT_TEST} <= set(chosen['flutter']),
                'Changed candidate fixture requires explicit pure matching and retirement consumers.')
    if REVIEW_PURE_FIXTURE in {path for _, path in changes}:
        require({REVIEW_PURE_TEST, REVIEW_RETIREMENT_TEST} <= set(chosen['flutter']),
                'Changed review fixture requires explicit pure matching and retirement consumers.')
    # The repair store has standalone retained-provenance coverage. Keep its
    # reviewed legacy importer in manual full validation, never execute it here.
    repair_native = 'asg/test/repair_attempt_store_test.dart'
    changed = {path: status for status, path in changes}
    if (repair_native in dart and repair_native not in changed and
            changed.get('asg/lib/services/repair_attempt_store.dart') == 'M'):
        require(repair_native not in set(chosen['flutter']) | set(chosen['browser']),
                'Native acceptance requires explicit manual full validation, not focused selection.')
        pure = {'asg/test/repair_attempt_duplicate_json_test.dart',
                'asg/test/model_request_provenance_test.dart'}
        require(pure <= set(chosen['flutter']),
                'Repair store routing requires explicit journal and provenance coverage.')
        for path in pure | {repair_native}:
            require(path in tracked, 'Repair store routing requires tracked coverage.')
            regular(root, path)
        require(hashlib.sha256((root / repair_native).read_bytes()).hexdigest() ==
                NATIVE_ACCEPTANCE_BYTES.get(repair_native),
                'Native acceptance bytes changed; review explicit acceptance routing.')
        dart.remove(repair_native)
        changed_dart.add(repair_native[4:])
    # The selected repair history store has standalone retained-provenance coverage. Keep its
    # reviewed legacy importer in manual full validation, never execute it here.
    history_native = 'asg/test/selected_repair_request_store_test.dart'
    changed = {path: status for status, path in changes}
    if (history_native in dart and history_native not in changed and
            changed.get('asg/lib/services/selected_repair_request_store.dart') == 'M'):
        require(history_native not in set(chosen['flutter']) | set(chosen['browser']),
                'Native acceptance requires explicit manual full validation, not focused selection.')
        pure = {'asg/test/selected_repair_history_duplicate_json_test.dart',
                'asg/test/selected_repair_request_test.dart'}
        require(pure <= set(chosen['flutter']),
                'Selected repair history routing requires explicit journal and provenance coverage.')
        for path in pure | {history_native}:
            require(path in tracked, 'Selected repair history routing requires tracked coverage.')
            regular(root, path)
        require(hashlib.sha256((root / history_native).read_bytes()).hexdigest() ==
                NATIVE_ACCEPTANCE_BYTES.get(history_native),
                'Native acceptance bytes changed; review explicit acceptance routing.')
        dart.remove(history_native)
        changed_dart.add(history_native[4:])
    native_paths = set(NATIVE_ACCEPTANCE_BYTES) & (dart | browser_explicit | {p for _, p in changes})
    if native_paths:
        require(not native_paths & (set(chosen['flutter']) | set(chosen['browser'])),
                'Native acceptance requires explicit manual full validation, not focused selection.')
        for path in native_paths:
            require(path in tracked, 'Native acceptance path must remain tracked.')
            regular(root, path)
            if path in (CANDIDATE_NATIVE, REVIEW_NATIVE) and ('M', path) in changes:
                previous = (base_contents or {}).get(path)
                expected, name = ((CANDIDATE_NATIVE_BASE, 'candidate approval')
                                  if path == CANDIDATE_NATIVE else
                                  (REVIEW_NATIVE_BASE, 'source review'))
                require(isinstance(previous, bytes) and
                        hashlib.sha256(previous).hexdigest() == expected,
                        f'Unexpected {name} fixture baseline.')
            if path == CANDIDATE_VIEW_NATIVE:
                # Only the original, pinned native suite can move out of the VM test.
                require(changed.get(path) == 'A' and changed.get(CANDIDATE_VIEW_TEST) == 'M'
                        and CANDIDATE_VIEW_TEST in dart
                        and (base_contents or {}).get(CANDIDATE_VIEW_TEST) == (root / path).read_bytes(),
                        'Candidate view requires the exact native suite move and focused widget tests.')
            elif (path in CANDIDATE_NATIVE_IMPORTERS or path not in {
                    'asg/test/saved_candidate_recovery_native_acceptance_test.dart',
                    CANDIDATE_NATIVE,
                    REVIEW_NATIVE}):
                require(dict((p, status) for status, p in changes).get(path) == 'M',
                        'Unchanged native consumer requires separate focused coverage review.')
                previous = (base_contents or {}).get(path)
                old_import, new_import = (
                    (b'source_review_controller_test.dart',
                     b'source_review_native_acceptance_test.dart')
                    if path in REVIEW_NATIVE_IMPORTERS else
                    (b'source_candidate_controller_test.dart',
                     b'source_candidate_native_acceptance_test.dart')
                    if path in CANDIDATE_NATIVE_IMPORTERS else
                    (b'saved_candidate_recovery_controller_test.dart',
                     b'saved_candidate_recovery_native_acceptance_test.dart'))
                if path == INITIAL_JOURNAL:
                    require(isinstance(previous, bytes) and
                            hashlib.sha256(previous).hexdigest() == INITIAL_JOURNAL_BASE,
                            'Unexpected initial journal baseline.')
                else:
                    require(isinstance(previous, bytes) and
                            previous.count(old_import) == 1 and
                            previous.replace(old_import, new_import) ==
                            (root / path).read_bytes(),
                            'Native consumer routing requires the exact import-only migration.')
            require(hashlib.sha256((root / path).read_bytes()).hexdigest() ==
                    NATIVE_ACCEPTANCE_BYTES[path],
                    'Native acceptance bytes changed; review explicit acceptance routing.')
        required_groups = set()
        if native_paths & RECOVERY_NATIVE_PATHS:
            required_groups.add((NATIVE_PURE_TEST, NATIVE_PURE_FIXTURE))
        if CANDIDATE_VIEW_NATIVE in native_paths or native_paths & set(CANDIDATE_NATIVE_BYTES):
            required_groups.add((CANDIDATE_PURE_TEST, CANDIDATE_PURE_FIXTURE))
        if native_paths & REVIEW_NATIVE_PATHS:
            required_groups.add((REVIEW_PURE_TEST, REVIEW_PURE_FIXTURE))
            required_groups.add((CANDIDATE_PURE_TEST, CANDIDATE_PURE_FIXTURE))
            required_groups.add((NATIVE_PURE_TEST, NATIVE_PURE_FIXTURE))
        for pure_test, fixture in required_groups:
            require(pure_test in dart, 'Native acceptance routing requires selected pure recovery tests.')
            for path in (pure_test, fixture):
                require(path in tracked, 'Native acceptance routing requires tracked pure coverage.')
                regular(root, path)
        dart.difference_update(native_paths)
        browser_explicit.difference_update(native_paths)
        changed_dart.update(path[4:] for path in native_paths)
    relevant_python = python - POLICY_ONLY_TESTS if nonpolicy_python_runtime else python
    require(not needs_python_coverage or relevant_python,
            'Changed Python runtime needs relevant tests; add matching tests or a changed test manifest.')
    require(not needs_flutter_coverage or dart or browser_explicit or python & PYTHON_BROWSER,
            'Changed Flutter runtime/tests need relevant tests; add matching tests or a changed test manifest.')
    require(not unknown_runtime_changed or dart or browser_explicit or python - POLICY_ONLY_TESTS,
            'Changed runtime/configuration needs relevant tests; provide matching tests or a changed test manifest.')
    if workflow_changed:
        python.add(SHARD_POLICY_TEST)
    vm, browser = set(), set(p[4:] for p in browser_explicit)
    for path in dart:
        relative = path[4:]
        if PurePosixPath(path).name.startswith('browser_'):
            browser.add(relative)
        else:
            vm.add(relative)
            if relative in BROWSER_SHARED:
                browser.add(relative)
    flutter_checks = needs_flutter_coverage or bool(dart or browser_explicit)
    python.update(POLICY_TESTS)
    for path in python:
        test_path(root, path, 'python', tracked)
    for relative in vm | browser:
        test_path(root, 'asg/' + relative, 'flutter', tracked)
    require(len(vm | browser) + len(python) <= MAX_TESTS, 'Too many selected tests.')
    formatted = changed_dart | vm | browser
    needs_sdk = flutter_checks or bool(python & PYTHON_BROWSER)
    return {'version': 1, 'history_only': False, 'flutter_vm': sorted(vm),
            'browser': sorted(browser), 'python': sorted(python),
            'format': sorted(formatted), 'flutter_checks': flutter_checks,
            'requires_flutter': needs_sdk,
            'requires_browser': bool(browser or python & PYTHON_BROWSER)}


def compute_plan(root, base, *, run=subprocess.run):
    require(isinstance(base, str) and re.fullmatch(r'[a-f0-9]{40}', base),
            'A valid exact pull-request base commit is required.')
    require(git(root, ['cat-file', '-t', base], run=run).strip() == b'commit',
            'Pull-request base is not a commit.')
    changes = parse_diff(git(root, ['diff', '--no-renames', '--name-status', '-z', base, 'HEAD'], run=run))
    base_contents = {path: git(root, ['show', base + ':' + path], run=run)
                     for status, path in changes
                     if status == 'M' and (path in NATIVE_ACCEPTANCE_BYTES or
                                           (path == CANDIDATE_VIEW_TEST and
                                            ('A', CANDIDATE_VIEW_NATIVE) in changes))}
    return make_plan(root, changes, tracked_paths(root, run=run), base_contents=base_contents)


def commands(root, plan):
    """Build fixed argument vectors only; there is no command/flag manifest input."""
    root = Path(root).resolve()
    tracked = tracked_paths(root)
    for p in plan['python']:
        test_path(root, p, 'python', tracked)
    for p in plan['flutter_vm'] + plan['browser']:
        test_path(root, 'asg/' + p, 'flutter', tracked)
    result = []
    if plan['flutter_checks']:
        for path in plan['format']:
            require(isinstance(path, str) and path.endswith('.dart'),
                    'Unexpected Flutter format path.')
            regular(root, 'asg/' + path)
        if plan['format']:
            result.append((['dart', 'format', '--output=none', '--set-exit-if-changed',
                            *plan['format']], root / 'asg'))
        result.append((['flutter', 'analyze', '--no-pub'], root / 'asg'))
    if plan['flutter_vm']:
        result.append((['flutter', 'test', '--no-pub', *plan['flutter_vm']], root / 'asg'))
    if plan['browser']:
        result.append((['flutter', 'test', '--no-pub', '--platform', 'chrome',
                        *plan['browser']], root / 'asg'))
    result.extend(([sys.executable, '-B', p], root) for p in plan['python'])
    return result


def run_plan(root, plan, *, run=subprocess.run):
    for command, cwd in commands(root, plan):
        result = run(command, cwd=cwd, check=False)
        if result.returncode:
            return result.returncode
    return 0


def event_base(root, event, environment):
    """Validate real event identity before selecting or executing any tests.

    Manual planning is only a prerequisite: this does not dispatch CI, admit a
    local runner, or attest that GitHub required checks accept a manual run.
    """
    kind = environment.get('GITHUB_EVENT_NAME')
    if kind == 'pull_request':
        return event['pull_request']['base']['sha']
    require(kind == 'workflow_dispatch', 'Unsupported focused selection event.')
    inputs = event['inputs']
    require(inputs.get('validation') == 'focused',
            'Manual selection requires explicit focused mode; full CI is separate.')
    owner = environment.get('GITHUB_REPOSITORY_OWNER')
    repository = environment.get('GITHUB_REPOSITORY')
    require(isinstance(owner, str) and re.fullmatch(r'[A-Za-z0-9_.-]+', owner)
            and environment.get('GITHUB_ACTOR') == owner,
            'Focused manual selection requires the repository owner.')
    require(isinstance(repository, str)
            and re.fullmatch(re.escape(owner) + r'/[A-Za-z0-9_.-]+', repository)
            and event['repository']['full_name'] == repository
            and event['repository']['owner']['login'] == owner,
            'Manual event repository identity does not match the run.')
    head, base = inputs.get('reviewed_head'), inputs.get('reviewed_base')
    require(all(isinstance(value, str) and re.fullmatch(r'[a-f0-9]{40}', value)
                for value in (head, base)),
            'Manual selection requires exact reviewed head and base commits.')
    require(environment.get('GITHUB_SHA') == head
            and git(root, ['rev-parse', '--verify', 'HEAD']).strip().decode('ascii') == head,
            'Reviewed head does not match the run and checkout.')
    for revision in (head, base):
        require(git(root, ['cat-file', '-t', revision]).strip() == b'commit',
                'Reviewed identities must be available commit objects.')
    git(root, ['merge-base', '--is-ancestor', base, head])
    return base


def main(argv=None, *, repo_root=None, environ=None, run=subprocess.run):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--list', action='store_true')
    mode.add_argument('--run', action='store_true')
    parser.add_argument('--github-output')
    args = parser.parse_args(argv)
    environment = os.environ if environ is None else environ
    root = Path(repo_root or Path(__file__).resolve().parents[2]).resolve()
    try:
        event_path = Path(environment['GITHUB_EVENT_PATH'])
        require(event_path.stat().st_size <= 1024 * 1024, 'Event payload exceeds its bound.')
        event = json.loads(event_path.read_text(encoding='utf-8'))
        base = event_base(root, event, environment)
        plan = compute_plan(root, base)
        if args.github_output is not None:
            require(bool(args.github_output), 'An output file path is required.')
            with open(args.github_output, 'a', encoding='utf-8') as output:
                for key, value in [('flutter', plan['requires_flutter']),
                                   ('browser', plan['requires_browser']),
                                   ('python', bool(plan['python']))]:
                    output.write(key + '=' + str(value).lower() + '\n')
        print(json.dumps(plan, sort_keys=True))
        return run_plan(root, plan, run=run) if args.run else 0
    except (Refused, OSError, ValueError, TypeError, AttributeError, KeyError,
            subprocess.SubprocessError) as error:
        print('Focused PR test selection refused: ' + str(error), file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
