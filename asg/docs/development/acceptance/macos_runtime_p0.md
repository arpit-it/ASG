# macOS runtime recovery and inference

28 December 2026 · F15-MAC-R1–R3 and F17-MAC-I1/A1 · #396 and #404

## Scope and identity

Apple M4 Max, arm64 macOS 27.0.1. ASG 1.0.0+1, packaged Flutter
macOS Release, isolated bundle ID and support database. Only the two saved
runtime and model settings were copied from the development profile. No
production install, login item, environment, or weights were replaced.
The synthetic conversation stayed in the isolated profile.

Parent `0e441182db92938f523d5761103dc542d7eced7a`. The exact source delta from
`git diff <parent> <head> -- asg/lib asg/test asg/tools` has SHA-256
`5b6cf2dad68af6454c6a598dfaa4f412b1108552d1c852bba9f6b4728f241327`.
[PR #1603 review](https://github.com/arpit-it/ASG/pull/1603#pullrequestreview-6526350307)
records the tested head `6898a9353dede77f9e89d60900528c438b7ae3f9` and
its exact rerun evidence. Protected merge `a0d092440f3f95c687f42c80bfe06f8795bb5b1d`
preserved tree `a1b6ddc5f0842ca3c7e41c85305eebd536428bbb`.
Keep earlier observations separate from final revision results.

Every model request uses the existing local Qwen3.8-27B-4bit checkpoint
on MLX/Metal at `http://127.0.0.1:8765/v1`. The idle health response, model
inventory, bridge SHA-256 values and reported response ID must agree. HTTP
identity is a server assertion. The advertised 262144-token checkpoint
context is metadata. The bridge caps input and output at 4096 tokens each.

## Diagnosis and native evidence

| Scenario | Action and observed result |
| --- | --- |
| Baseline debug app | Saved absolute interpreter, Auto backend, exact checkpoint and local model settings. The live bridge answered READY. After quitting, stopping the prior session's idle bridge and reopening the isolated baseline, PID 22609 still had no listener after eight seconds. Loopback refused the connection. |
| Root cause | The managed bridge watched its UI parent's PID. Setup persisted the form and URL, but startup had no service recovery path. A separately running worker could mask this on reopen. |
| First release iteration | Started via setup. Command-Q left PID 25294 running under PID 1. Reopen reused it. Ask answered 42 for 23 + 19. Closing the last window and reopening preserved the answer and model in storage. Concurrent launches shared one listener. |
| Negative cases on development release | A world-readable launch record was refused. A temporary listener successively supplied an incompatible response, another model ID, and the correct ID on a different backend. ASG displayed occupied or incompatible status. The fixture received health GETs only, no inference or Stop. It exited on its own. |
| Cold launch and worker loss on development release | Explicit Stop stayed stopped after Refresh. Relaunch without a worker automatically loaded the selected model as PID 63575. Test inference produced first text in 2111 ms and completed in 2682 ms. Terminating just this idle test worker produced exactly one replacement, PID 64125, ready in 10.29 s. |
| Release built from the source delta above | PID 72481 reconnected to the same worker (64125), reported the matching model and MLX/Metal, and kept explicit Stop in effect through Refresh. |
| Stop during automatic loading | For these timing cases only, a process-local Python profiling hook paused entry to the real MLX loader for at most 275 seconds. The packaged binary, bridge and API responses were unchanged. PID 72747 displayed Loading and Stop. Stop removed worker 72764 and released the listener before model initialization completed. |

## Published release checks

These observations are for the tested head of #1603. The temporary delay
was removed before the ordinary cold launch and all subsequent cases.

| Exercise | Observed result |
| --- | --- |
| Readiness timeout and Retry | Delayed the real loader for 205.94 s. The three-minute deadline exposed Retry and Stop. Retry returned to Loading on PID 72958. The same PID became Ready, and Test inference completed in 1925 ms. |
| Ordinary restart | Stop, quit and reopen without the hook loaded PID 75630. Further quits and launches reused that worker. The existing Ask conversation and its model provenance reopened. |
| Worker failure | After an unexpected idle exit a single replacement (80699) answered READY with the exact model ID. Readiness took 11.08 s. |
| Settings | Inspect draft model ID reported 4096 input and 4096 output. Test model took 9830 ms. Test JSON format returned the exact expected object in 1193 ms. |
| Project persistence | Created a native planner while the model was busy. Checked item 1603 and reopened the app. An offline counter edit produced v2. A streamed Qwen title and theme edit produced v3 with matching response identity. Stopping the next generation and relaunching preserved v3, the checked item and the counter without replay. |
| Promoted previews | The repaired and source-edited outputs each resolved, tested, analyzed, built and reopened their receipts. In the in-app browser each added a task, toggled it from 0 to 1 and removed it. The candidate displayed F04 Model Verified. |

## Serial live tests

Run from `asg/` with the existing Flutter and Dart SDK directories assigned
to `ASG_FLUTTER_SDK` and `ASG_PUBLISHER_SDK`. Use a single idle worker.
The table maps the single invocation to every applicable case. The first
pass had six failures. Two hosts reused a disposed receipt service, two
advisories inherited a widget HTTP override and two journal tests had
insufficient edit or diagnostic context. All six passed after correction.
No expected answer or model output was substituted.

```sh
flutter test --no-pub --concurrency=1 -r expanded \
  --dart-define=ASG_REAL_INFERENCE=true \
  --name 'real local Qwen|real configured local model answers|real Qwen review|binds one live response to reopened storage|owner Qwen' \
  $(rg -l 'ASG_REAL_INFERENCE' test | sort)
```

| Test source | Live case on PID 64125 and again on PID 75630 | Result |
| --- | --- | --- |
| [application_loop](../../../test/application_loop_test.dart) | real local Qwen instruction updates a saved application revision | Passed |
| [ask_live](../../../test/ask_live_test.dart) | real configured local model answers standalone Ask and persists suggestion | Passed |
| [automatic_repair_real](../../../test/automatic_repair_real_test.dart) | real local Qwen automatically repairs an actual analyzer failure | Passed |
| [candidate_real](../../../test/candidate_real_test.dart) | real local Qwen source candidate verifies promotes and refreshes actual preview | Passed |
| [discuss_live](../../../test/discuss_live_test.dart) | real local Qwen Discuss streams one project reply and survives native reopen | Passed |
| [imported_advisory_live](../../../test/imported_advisory_live_test.dart) | original native captured source binds one live response to reopened storage | Passed |
| [imported_advisory_live](../../../test/imported_advisory_live_test.dart) | owned captured-source advisory binds one live response to reopened storage | Passed |
| [imported_linked_dart_diagnostics_host](../../../test/imported_linked_dart_diagnostics_host_test.dart) | owner Qwen repaired source passes original fixed SDK diagnostics | Passed |
| [initial_request_live](../../../test/initial_request_live_test.dart) | owner Qwen initial request retains exact response identity across native reopen | Passed |
| [initial_source_edit_native_journal](../../../test/initial_source_edit_native_journal_test.dart) | owner Qwen explicit source edit journal survives native reopen | Passed |
| [planning_conversation](../../../test/planning_conversation_test.dart) | real local Qwen planning streams and saves a valid starter task contract | Passed |
| [prototype_review](../../../test/prototype_review_test.dart) | real Qwen review streams an advisory report from supplied prototype | Passed |
| [repair_request_live](../../../test/repair_request_live_test.dart) | owner Qwen selected repair retains exact response identity across native reopen | Passed |
| [repair_source_edit_native_journal](../../../test/repair_source_edit_native_journal_test.dart) | owner Qwen source local selected repair retains exact response identity across native reopen | Passed |
| [saved_linked_source_advisory_store](../../../test/saved_linked_source_advisory_store_test.dart) | saved linked committed source advisory binds one live response to reopened storage | Passed |

## Related checks and remaining acceptance

- 15 live passes in 482 seconds before the last endpoint and ownership UI
  corrections. All 15 passed again on the published head in 582 seconds with
  `ASG_BROWSER_REVIEW=true`, `ASG_ACCEPTANCE_PROVENANCE=true` and
  `ASG_TESTED_REVISION` set to the full head above. The second duration
  includes two manual browser inspection windows. Both F10 receipts matched
  the revision. The log SHA-256 was
  `1388663d54327927b558a8d2decfd7c6f26da3e53535966c3578d893fcf31dc2`. The two source-generation cases passed
  in 57 seconds using `ASG_REAL_GENERATION=true` on
  [source generation](../../../test/source_generation_test.dart) and
  [candidate](../../../test/candidate_real_test.dart). Both built real output.
- [Receipt storage](../../../test/candidate_receipt_native_test.dart) and
  [named Flutter results](../../../test/named_flutter_test_native_test.dart)
  passed against the installed SDK via `ASG_REAL_RECEIPT_SDK` and
  `ASG_REAL_NAMED_TEST_SDK`. Focused regression results on the final source
  were 941 Flutter VM passes, four Chrome passes, clean analysis and a
  successful Release build. The 15 live opt-ins were excluded in the
  ordinary VM pass. Python fixtures ran 183 tests with the optional random
  CPU model fixture skipped. All 111 CI policy tests passed.
- Run the [live profiler](../../../tools/live_mlx_profile.py) alone after a
  clean start. Use the exact commit, `--require-bridge-source`,
  `--require-response-model`, `--check-input-limit`,
  `--check-near-input-limit` and `--confirm-live`. With `--observe-process-memory-pid 75630`,
  JSON, nine structured SSE chunks, 4083-token marker retrieval, over-limit
  refusal, disconnect to idle in 0.211 s and retry passed. The report SHA-256
  was `36e96a6230644ae433ec2aceba46b949a663970455642c29f3cb01ec8422dd8b`.
- GUI setup checks need the packaged application. A successful live
  transport test alone does not establish the manual project workflow.
  Keep the wider create, approved plan, review, repair, stop, rollback,
  archive and existing-repository scenarios open until their individual
  evidence is recorded. Machine reboot was not performed. Windows/CUDA
  stays deferred under #400.

## Follow-up Plan persistence check

The [planning test](../../../test/planning_conversation_test.dart) now makes
one request and opens the same temporary native database four times. It checks
the persisted structured four-step draft and both model IDs, verifies no
initial approval, approves only that draft, reopens, revokes and reopens
again. Chat bytes must remain unchanged throughout and no second provider
or operation consent is allowed. The deterministic stream and a separate
real MLX run passed. The latter used PID 80699 after recovery and took 44 s.
Run the serial live command above with only this file and the name
`real local Qwen planning`. This follow-up is separate from the 15-case
run on #1603. The wider native Plan UI workflow remains a distinct check.

## Signed main follow-up on 28 December 2026

[PR #1604](https://github.com/arpit-it/ASG/pull/1604) merged at
`227ca0a7add02ee59440f5b95e8adda446258e9a`. The application, packaged
macOS sources and runtime tools match the tested #1603 head. The only
test delta is the stronger Plan test described above. The earlier run
on that head remains separate.

- [PR jobs](https://github.com/arpit-it/ASG/actions/runs/52233247156),
  [review](https://github.com/arpit-it/ASG/pull/1604#pullrequestreview-6526417044)
  and [both main builds](https://github.com/arpit-it/ASG/actions/runs/52233927961)
  passed their respective gates. Review was COMMENTED. No approving vote was required.
- On this exact merge the serial command above with
  `--dart-define=ASG_ACCEPTANCE_PROVENANCE=true` and
  `--dart-define=ASG_TESTED_REVISION=227ca0a7add02ee59440f5b95e8adda446258e9a`
  passed **all 15 cases in 14 files, zero skipped**, in 7 min 14 s on
  PID 80699 after worker recovery. The separate browser hold was disabled
  for this rerun. The bounded repair and reviewed candidate F10 saved-run
  digests were `66270271ee639c188b901da8e4625ab9460fa0dcf1976af6022331eb77e7034e`
  and `819fca0e9bb8ddd06365dac775ada3c1ec006855a79b923d729ccb352c5cce00`.
  Expanded log SHA-256
  `a39b987476d5375ba398e46cb1ddd8c722c9a58f63d2c61ef72b1cc2631af85b`.
  All 160 focused archive, Stop, deadline and rollback tests also passed.
- The bridge returned HTTP 400 for each output field separately
  (`max_tokens` and `max_completion_tokens`) set to 4097. The service was
  idle after each refusal and a valid request returned READY with the
  selected model ID. The tool rejects a timeout over 90 seconds and
  the system Python lacks MLX metadata. Use the existing MLX environment.
  The first strict attempt there failed at near-input-limit without a
  report or a specific cause. With the test UI closed, two strict passes
  retrieved both markers at 4083 tokens in 22.175 s and 21.858 s, checked
  oversized input refusal, JSON, nine SSE chunks, cancellation to idle in
  0.211 s and retry. Both verified source fingerprints and response IDs.
  Final CLI report SHA-256
  `68821a1063088bb47ceb893608c2f1f6e17e37f6f3d42dfb8701aeba1cb7a419`.

### Packaged UI with the same recovered worker

Use only the disposable test profile and synthetic planner. No other
project or stable application was changed.

1. Open the four-task Plan, approve the draft, quit and reopen. Withdraw
   it, then reopen and confirm no approval. Ask Discuss which day should
   start the week. Request a Review of the saved task list and counter.
   After quit and reopen the advisory named Continuity Demo. All three
   replies preserved the requested and reported model ID. The six-message
   conversation, prototype, project list and withdrawn decision matched
   their pre-reopen bytes. No automatic request ran.
2. Export Portable records through the native file picker. Unsupported
   JSON was refused without replacing existing records. Reimport the real
   export into a separate project, select it, quit and reopen. The checked
   item, counter, revision 3, definition and all six message bodies matched.
   The original records were unchanged. The copy granted no Plan approval
   and showed no fabricated request provenance.
3. Return to the original fixture. Approve its saved four-operation Plan,
   inspect the installed tools, and separately consent to offline generation
   into an empty temporary parent. Resolve, analyze, test and build all
   exited zero. Start the built preview. In the in-app browser the task
   added, toggled and removed correctly and the counter advanced from 0 to 1.
4. Reopen with operation consent clear. Generate a second starter in a new
   directory under fresh consent. Inspect the earlier history entry and
   select rollback after the source and output match. Confirm the selected
   and retained directories. The automatically reopened preview responded
   to counter input. Stop the preview, quit and reopen. The first build was
   ready, the second retained as previous. Each matched all 12 recorded
   source and 34 output hashes. Withdraw the disposable Plan after use.

### Stop and deadline at the real native command boundary

A separate temporary copy of the fixed starter added one synthetic
Flutter test that marks entry, then waits five minutes with a ten-minute
test timeout. For each step invoke `tools/generation_command.py` with
`--confined`, the installed SDK, the temporary directory, the caller PID
and the operation. Resolve and analyze passed. Signal only the first
owned test runner with SIGTERM after entry. Retry the identical test
without a signal. Keep the production three-minute command limit.

| Invocation | Elapsed | Exit code | Cancelled | Timed out |
| --- | ---: | ---: | --- | --- |
| Explicit Stop signal | 3.613 s | -1 | Yes | No |
| Command deadline | 180.112 s | -1 | No | Yes |

Neither run overflowed its output allowance. The probe requested no
build or promotion. The original starter's 43-file comparison stayed
unchanged. This tests the confined supervisor directly. The paired
in-app Stop/deadline workflow still needs the same approved board task,
reviewed slow-test candidate and saved UI journals on the final revision.
A physical Mac reboot was outside this run. F17-MAC-A1 and #404 remain
open for the full existing-repository workflow in an authorized disposable
checkout. Windows/CUDA remains deferred under #400.

### Pending paired check on the restored copy

With the same worker on `227ca0a7`, the restored synthetic planner saved
requirement R396, queued task T396 and a new Plan. Its requested and
returned IDs were both `Qwen3.8-27B-4bit`. ASG validated the fixed
resolve, analyze, test and web build sequence. This draft does not add
the delayed test. Plan approval remains pending. No new approval or
generation record exists for this copy. Both temporary parents are empty.
Resume with explicit consent for this Plan and isolated starter generation.
Review only the slow test diff separately before any confined verification.
Compare the two persisted command outcomes after reopening and recheck
the last working outputs. Do not promote this test candidate.

### Native persistence regressions on the next test revision

On parent `227ca0a7add02ee59440f5b95e8adda446258e9a` the SHA-256 of
`git diff <parent> <head> -- asg/test` is
`b59e6e22d6fd2761acabbb5bf177f6cc1dd38bab4c538c3c52258b38889f85dc`.
Application and runtime sources are unchanged. The same recovered
MLX/Metal worker on port 8765 was idle before and after this run.
Health, bridge hashes, inventory and each returned model ID matched.

```sh
flutter test --no-pub --concurrency=1 -r expanded \
  --dart-define=ASG_REAL_INFERENCE=true test/application_loop_test.dart \
  test/ask_live_test.dart test/prototype_review_test.dart
```

All 32 tests passed in 27 seconds, including the three live selectors
in the matrix above. Each live case used a disposable native database and
reloaded the saved result after closing the controller and file. The
three live cases each made one request with no replay.

- The prototype kept its elements, title and theme changes at revision 2.
  A supplied mismatched response preserved the original revision.
- Ask saved the exact answer and its provenance after 223 streamed updates.
  Seven supplied readiness failures left the records empty.
- Review stored the advisory and its provenance without changing the
  application or authorizing a Plan. A supplied wrong model left only the
  question. A missing model could not count as verified live evidence.

Expanded log SHA-256
`07d067b33a66a685928ac30a8fd8fbda803adaea037146b8108bc0d3de99f8b2`.

### Verified persistence merge and saved connection changes

[PR #1605](https://github.com/arpit-it/ASG/pull/1605) passed all 32 tests
again in 33 seconds on `1f9db8ebbe01d5db4aabc82cac982ab33e795324`.
Log SHA-256
`5b9661dd40bc3c27b159d0d02dc5a7f86e9b301e94981aadab1a4c1e08ceb0e7`.
The signed merge `8634f9f6e1f483f702d456930611ed362fe9699a` retained the
tested tree. Both post-merge builds passed in
[Actions 52239888585](https://github.com/arpit-it/ASG/actions/runs/52239888585).

For F15-MAC-R2 the SHA-256 of the next `git diff <parent> <head> -- asg/lib asg/test`
from that merge is
`39454b203449b313915a5d187be503d3c58bc3c68c789d6b04e39b81ca2f906b`.

- Before the fix, seven cases failed in `test/runtime_recovery_test.dart`.
  In one reproduction the mock transport actually returned OK on a changed
  host before its inventory was checked. A superseded scan also left zero
  starts for the next valid poll. After the fix, all 20 passed. The wider
  runtime, settings, transport and architecture selection passed 425 tests.
- Built macOS Release with the installed Flutter SDK and launched an
  isolated copy with a unique bundle ID and only the two saved settings.
  The app reached Ready using the running MLX/Metal service. Ask answered
  81 for 46 plus 35. Both model IDs matched `Qwen3.8-27B-4bit`.
  Closed the last window, verified app exit, worker health and inventory,
  then reopened. Ready returned automatically. The same Ask conversation
  reopened with exactly two messages and identical stored bytes after the
  second close. The original listener stayed on PID 80699, idle on loopback.
  This checks warm reconnection. The interrupted scan used a test host.

### Runtime recovery merge and native acceptance deadlines

[PR #1606](https://github.com/arpit-it/ASG/pull/1606) passed all 15 live
cases in 14 files with zero skipped in 409 seconds on
`badb082656c1b09afd11ff91312ea41cf288805e`. The serial command above used
`ASG_ACCEPTANCE_PROVENANCE=true` and this exact `ASG_TESTED_REVISION`.
PID 80699 was idle before and after. The expanded log SHA-256 was
`d6c1cbc62d829eae23481c8af8f6c8b4bbc6387214638e675a58affa7e8ee595`.
The saved-run hashes were
`32f20dbcf1507599b75d8defc06890e0791f943c69a69888085135bed914a52f`
for bounded repair and
`a8f5d22a05e99fe661802b82eb48e2f2997be1b0e7234faf6dc109b2903f2290`
for the reviewed candidate. Signed main
`16ba99c8df9851a7f053f65bef43dd5b75c45d10` matched the reviewed tree.
[Both main builds passed](https://github.com/arpit-it/ASG/actions/runs/52246301668).

The separate profiler failed at near-input on this revision. A diagnostic
rerun located a socket timeout in `getresponse()` while waiting for headers.
The non-streaming marker request could spend 30 seconds processing the
prompt before any response arrived. The next change lets those headers
use the remaining operation time. The absolute deadline still applies.
The regular connect, send, body and streaming timeouts stay in effect.

On this parent the next test and tool delta from
`git diff <parent> <head> -- asg/test asg/tools` has SHA-256
`dfc717e443fca208d205aa1fea1c00c810f40f7470ba514fd187eaafbf208b60`.
With the installed Dart SDK root in `ASG_PUBLISHER_SDK`, run from `asg/`:

```sh
flutter test --no-pub -r expanded --concurrency=1 \
  test/imported_linked_dart_diagnostics_host_test.dart \
  --plain-name 'production source receipt original chain scope=captured'
```

The captured source case passed in 15 seconds. An earlier run hit the
test framework's 30-second limit. The opt-in harness now allows three
minutes for both native stages and cleanup. Production deadlines are
unchanged. The isolated Git fixture retained its source, plan, proposal,
copy and edit records after closing the database. Declined save and stale
consent wrote nothing. A fresh save added the observation. Reopen retained
the comparison and refused replay without calling the native host. This
covers the diagnostic chain within #404. The broader workflow remains open.

The six native Stop cases at settlement failed before their Stop hook
ran. The child must succeed and return before the parent verifies the
empty stage. All six cases now check that sequence and pass. Stop during
confirmation invalidated success, retained all five transport inputs and
prevented retirement. Stops during output and result still require child
failure.

## Native diagnostics and profiler after recovery

[PR #1607](https://github.com/arpit-it/ASG/pull/1607) tested
`2213fb8549343e7556f09c17ff60aa8c6c4dfa8d` with the existing
Qwen3.8-27B-4bit MLX/Metal worker (PID 80699). The strict profile command
above used this head and PID after health, inventory and source checks.
Both markers matched for 4,083 prompt tokens in 25.002 s. Over-limit
refusal, JSON, nine SSE chunks, disconnect to idle in 0.215 s and retry
passed. The profile SHA-256 was
`63cd5835db8cbc0827cc8b2fd4481a0d764908cbb20852a3500df850df9c8f8a`.
A separate installed-SDK run of the original linked repair selector
passed in 31 s. Its log SHA-256 was
`0817ed8d46bbe550b9858a95c91c64adcfb23ac35e3cbf9b48f65f4cc855fc03`.
The captured database check and all six settled Stop checks passed.
The ordinary linked suite passed 324 cases and skipped 25 gated cases.

## Recheck before dispatch

On parent `6168e406a97f95ae2fbd872bfeefdf3573429dea`, the SHA-256 of
`git diff <parent> <head> -- asg/lib asg/test asg/tools` is
`ea8c5c35102d02976706dff991a0aafca872a6b437e6b65ea855808865be446b`.
The four managed cases in `test/runtime_recovery_test.dart` under
`HTTP dispatch after thinking` reproduced a request leaving after Stop,
controller disposal, a saved host change or a saved model change. After
the correction, each recorded zero sends and no response identity or
metrics. A fresh request could use the rechecked host. An unrelated
connection still worked during managed Stop. All 628 cases in 32 focused
suites passed. These injected cases test callback ordering separately
from the live selectors.

## Dispatch fix and follow-up profiler diagnostics

[PR #1608](https://github.com/arpit-it/ASG/pull/1608) tested
`559c8e0b78eb166c981ac4c5faa14f7530ae4317`. The signed merge
`099862f6270f7ada7b1ba868f8cc8c28870fa9de` retained that tree.
[Required checks](https://github.com/arpit-it/ASG/actions/runs/52251369128)
and [both main builds](https://github.com/arpit-it/ASG/actions/runs/52252941474)
passed.

- The serial command above passed all 15 live cases in all 14 files
  with zero skips in 383 s. It used the exact head, provenance enabled
  and the same single Qwen3.8-27B-4bit MLX/Metal worker on PID 80699.
  Health, inventory, bridge hashes and response IDs agreed.
  The expanded log SHA-256 was
  `1d318a3d8d9c0e154d46111203ead2f2edab74aad48d17f84a39195c5e13f02f`.
  The bounded repair and reviewed candidate saved-run hashes were
  `2baebea6245390d7e8f115b5f428f59970cc607672e038d650dda2ed6a9799da` and
  `9fa37b7248732881e5feeb522d011e8b56a2597ef67ee600e2a009dbab9cb9ad`.
- The strict profile matched both markers for 4,083 tokens in 45.603 s.
  This exceeded the old header wait but remained within the 90 s deadline.
  Over-limit refusal, JSON, nine SSE chunks, disconnect to idle in 0.324 s
  and retry passed. Report SHA-256
  `d94cdf1c445a860833c4f09bc68d666abc67bdbf911d7cfece2b36d10b3e5321`.
- The two real generation tests, confined receipts and named test outcomes
  passed in 52 s with the installed Flutter SDK. Log SHA-256
  `65a95efb2a04d6d5a3a87c53cfc26e84e3fb9573dbba695e374e8ef45ab254ed`.
- Built macOS Release into the worktree. A separate ad-hoc signed copy
  opened a copy of the earlier synthetic profile and showed Ready.
  Ask retained 81 and answered 67 for 28 plus 39. Both responses had the
  requested and reported model IDs. Closed the last window and verified
  process exit. Reopen reached Ready without manual setup and showed both
  turns. The database remained byte-identical through the second exit.
  The same worker was idle throughout both exit checks. No installed
  application was replaced. This exercises app relaunch on a running Mac.
- The paired in-app Stop and deadline check still needs explicit consent
  for the saved starter Plan. No physical reboot or Windows/CUDA test ran.

The next profiler delta from this merge, limited to `asg/tools`, has
SHA-256 `46b67585a2912a6aaf04ff920631db5c8a818fe8eedc0e5caeac988608c9ee09`.
Six loopback cases originally returned a generic error for a deadline
or socket timeout. The updated checks require only the stage and safe retry
guidance, no private response bytes or passing report. Malformed or
incorrect marker results must stay distinguishable from timeouts.

On the #1608 head above, a separate serial run of the linked diagnostics
host suite with the installed Dart SDK in `ASG_PUBLISHER_SDK` passed 32
cases in 249 s with zero skips. This covered the eight original source
receipt scenarios plus 24 installed SDK cases. Use the following selector
with the captured case command above in place of its `--plain-name` filter.

```sh
--name 'original native publisher signed components|actual native SDK transport|existing SDK|production controller native durable|production controller refuses changed physical|production source receipt original chain'
```

Log SHA-256
`fbc2b25bd0b909e44c766a433d1087eaf3badc6684be3f7c578014a970c35f2d`.
These controls used disposable fixtures. The full linked repository
workflow under #404 stays open.

## Timeout diagnostics and original selected-file reopen

[PR #1609](https://github.com/arpit-it/ASG/pull/1609) tested
`537e5d00c70273cd9b9163f03489f773e073afad`. The strict profile on
PID 80699 passed on that head. With Qwen3.8-27B-4bit on MLX/Metal it
retrieved both markers in 22.709 s for 4,083 tokens. The oversized
request was refused. JSON, nine streamed chunks, disconnect to idle in
0.221 s and retry passed. Report SHA-256
`66dc6b825aef67b21f7c8ea0661a6ad7f1be198c8025ab4eb84d2eb88544fe6d`.

The next `git diff <parent> <head> -- asg/test` from the verified merge
`c073bb50b009be9766c7fb8a9c4637fcde5efa18` has SHA-256
`37096b0cde2a5a5b955cdbd1203a9d8845dab51fb45077e1df3b9664e1607b21`.
Use the captured case command above with the filter
`--plain-name 'production source receipt original chain'`. With the
installed Dart SDK, all eight cases passed in 42 s. Expanded log SHA-256
`7cbcc635e21570de37e332252de647957f257b5e13a505ab00a942195883e1f4`.

Previously only the captured-support path kept the full chain on disk.
Both selected-only and captured-support now use production storage from
the original source receipt. Reopen preserves the selected path and
the precise optional support manifest. Neither path restores permission
to execute or review the SDK. The saved record cannot authorize replay.
This verifies local diagnostic history within #404. It does not establish
the entire existing-repository coding workflow.

## Command deadline and Stop

[PR #1610](https://github.com/arpit-it/ASG/pull/1610) ran the serial
suite and strict profile on `87ddffafa4584caee0a0d907094fd4906ac6d19d`.
All 15 live tests passed with zero skips in 403 s. The same MLX/Metal
worker returned the exact model ID. Both F10 receipts matched the head.
The expanded log SHA-256 was
`8a5c7de4a4d0df5a89b49c76d4488b13a67bf8cd4b83d28bfa1d064066060193`.
The strict 4,083-token marker check passed in 35.906 s and disconnect
returned to idle in 0.225 s. Report SHA-256
`bc201f8511bcee5ec387809c8a106eb56553b2606fba496488bd63161800dac0`.

The command explanation change from parent
`0dfb48fafe19790c6f516bf88baeb34e6257a7ad` has SHA-256
`759c4512bfd8c1f9e07abe8cfae46587a1ba43cfc75f0dec882373265751bc0c`
for `git diff <parent> <head> -- asg/lib asg/test`. The injected command
result selector `verification deadline survives serialization` in
`test/source_generation_test.dart` checks zero and negative exits and
a concurrent Stop. Timeout had incorrectly suggested fixing the installed
toolchain. The saved message now identifies the operation that timed out.
Stop still takes precedence. Both flags, the exit and partial output
survived serialization and no later operation ran. All 165 tests in the
six focused suites passed with the independent generated app enabled.

To finish the paired interactive check, first recheck the unapproved
Plan for R396/T396 in the restored disposable planner. Verify the exact
fixed four-step starter before accepting explicit owner consent. Review
the delayed test separately. Compare the two journal entries after
reopening and verify that the last working output was preserved. The
injected results above do not satisfy this interactive check.

## Final command results and paired verification prerequisite

[PR #1611](https://github.com/arpit-it/ASG/pull/1611) tested
`36bd6b6fe75125daa75e3c7a6a1b684292c63cd6`.
[The exact checks](https://github.com/arpit-it/ASG/actions/runs/52258447273)
passed. Signed merge `eebd4623f9c346bd2a960d54cc61c62d372c1034`
preserved tree `3bd893a0d3ee7c7ffa07416e54850a77cc2cf125`.
[The main build](https://github.com/arpit-it/ASG/actions/runs/52259813521)
passed both the web build and independent generated project.

The 15 serial live selectors in 14 files passed with no skips in 384 s.
The same local Qwen3.8-27B-4bit worker on MLX/Metal, PID 80699, was idle
before and after. Health, inventory, source fingerprints and response
IDs matched. The expanded log SHA-256 was
`35c66ccf40cd159caf7057fd3981221b8f94e25a04854092e6eb8b816b7d00f6`.
Bounded repair and reviewed candidate saved-run SHA-256 values were
`3375c04b7f506368159b8ef2bd2ed2e9dec3650cfb68536cfea786e4ec5553ed` and
`a8b020cdb25a8c08124f352cfbb45c8fa0030357b040c836fe2b57fa15c2ec9d`.
The strict profile matched both 4,083-token markers in 36.153 s.
Input refusal, JSON, nine streamed chunks, disconnect to idle in 0.216 s
and retry passed. Report SHA-256
`01fa30f97d6f73769e40491e19d2af6db465b74351bb3ac3ddafb45b569e2ab8`.
The real SDK suite passed all four generation, candidate, receipt and
named-test cases in 52 s. Log SHA-256
`8c8f5ae15bce42df559e03c29392463f321ef8909fd4b053f5e0680a2aece0be`.
The macOS Release build also passed in its isolated worktree.

On the signed merge, 107 recovery, Stop, approval and rollback tests
passed and all 32 linked diagnostics controls passed with the installed
SDK. Their log SHA-256 values were
`21ffb8011d6711c2ff891d0c4ca460722db9a248b8edaff9e70a6e18b7339a2d`
and `93bc20961b5156f907c379e4a149d5762c02c440a7c63fe9baff42f25d708726`.

Restored P0 Planner has queued task T396 and no local Plan approval or
generation record. The saved Plan content has SHA-256
`2fd881c958805c562a74d460af66ca7ab85cf2107c2c6522117e6a3e608769f0`.
Automatic approval review declined approving this draft without the
owner's explicit consent. Recheck the draft and current board. After
consent, generate the fixed starter in an empty temporary parent,
resolve offline, analyze, test and build the web output. Separately review
the single delayed test for T396 and obtain any applicable consent before
verification. Compare the explicit Stop and production deadline outcomes
on the same candidate after reopen. Do not promote it. Confirm previous
output hashes remain unchanged. No physical restart or Windows/CUDA
acceptance was performed.

## Worker replacement and Stop during inference

On 28 December 2026 the integration worktree started at
`eebd4623f9c346bd2a960d54cc61c62d372c1034`. SHA-256 of the tested
`git diff -- asg/lib asg/test asg/tools` was
`7289e4b6b51879471ed67cda8964a54c8f84635996f6ac6c26267b695dcbd2de`.

- In the original provider, Stop left a proposal waiting for admission.
  A stalled body could turn Stop into a timeout. Tests now cover both late
  data and late errors and verify a retry while admission is still pending.
- A changed managed worker could inherit readiness and write a new model
  selection from stale health. Both Start and Connect reproduced the write
  before the fix. Tests cover health, inventory, transactional authorization,
  a completed write awaiting acknowledgement, status, catalog and the last
  check before HTTP. A committed selection is preserved and must be verified
  again. An external service has no owned worker token and still requires
  matching health and inventory.
- The focused plan passed 122 tests with two opt-ins skipped and all 99
  policy checks. Recovery, setup, chat, Ask, provider, editing and architecture
  suites passed 722 tests with three opt-ins skipped. The Chrome provider and
  proposer suites passed 73 tests. The VM and Chrome logs have SHA-256 values
  `43ac4e4b7a181d3dee3285a7b99a1bb385259e725c7ac8d604bb88a2ac06c966`
  and `c202bad6b5b5de107d94a664f50621f1daf2eb07e6769b5809b2abc226388a98`.

The serial selector above now includes a sixteenth case in
[ask_live_test.dart](../../../test/ask_live_test.dart), named
`real local Qwen Ask stops mid-stream and reopens one explicit retry`.
Stop on the first streamed draft. Only the question should be saved.
Wait for idle and verify MLX/Metal and the single model inventory again.
Retry exactly once and verify the reply and response model after reopening
the native database. No request may be replayed on reopen. These are
separate checks from the pending interactive Plan and machine reboot.

## Reconnection and Ask Stop on the reviewed revision

On 28 December 2026 [PR #1612](https://github.com/arpit-it/ASG/pull/1612)
passed [focused CI](https://github.com/arpit-it/ASG/actions/runs/52263408678).
The [fresh review](https://github.com/arpit-it/ASG/pull/1612#pullrequestreview-6528336214)
was COMMENTED on `1762aed0e53ebdd8b4a07cf5380d8b17140af6c7`. The
signed merge `393de2f620071c8bde9525bd7b61b12627e102f5` retained tree
`969cee225c8c5efe10e7210728bdb25642de85f9`. Both
[main builds](https://github.com/arpit-it/ASG/actions/runs/52265152848) passed.

On the exact PR head the 15 serial selectors in the table and the new Ask
case all passed in 448 s with zero skips. The existing single MLX/Metal
worker, PID 80699, reported Qwen3.8-27B-4bit at the loopback endpoint.
Health and inventory were idle and exact before and after the run. The
ordinary Ask case took 11.574 s. The new Stop case took 12.673 s for two
requests, preserved the question alone at Stop, verified idle again and
reopened the 864-character reply and matching model ID without replay.
Both runs observed 223 updates for the completed answer. The expanded
log SHA-256 was `575c4f1cbc49e581f40878bfed2a2ef36379f56d4a801d5054c5f07fff2db36a`.
The bounded repair and reviewed candidate F10 saved-run hashes were
`d985da0983c02bf84a7839367f40853e9da373b99e350491da4ed35cfe970f34`
and `54c1b06bb4f9e0fa790de7de5459729cb6cf86e03a5facb777016b3305e796d0`.

The strict profiler required matching bridge source and completion model
IDs. The 4,083-token markers matched in 49.953 s. Oversize refusal, JSON,
nine SSE chunks, idle 0.285 s after disconnect and retry passed. Report
SHA-256 `194a9fe106102d4c597d5cb7c145d963009d80cafce8b1dfe15f5bdda6711cbf`.
All four independent installed-SDK cases passed in 65 s. Their log SHA-256
was `575c150b405a99d417d197bf4ebeca27a243833b7a5e96cb5ae50f8de8a9ffd6`.
The isolated macOS Release build passed.

## Explicit Stop across open app instances

On the preceding code, two private bridge tests timed out after eight
seconds waiting for a peer Stop. One service was loading and one was ready.
The new [native tests](../../../test/managed_runtime_native_test.dart)
use disposable ports and a real detached bridge with stubbed model loading.
A second authenticated host stops the service. The first verifies the
session-specific reply before reporting Stop to its recovery controller.
Subsequent checks, Retry and prompt admission stay suppressed. A new host
can still start a new service. An unexpected exit with the old notice
does not report Stop. The code and test diff against the preceding merge
has SHA-256 `7ac602ad0e1f5343c804f8ae9bc8ed1e05e5da457de7cd94d6f6d9e2b3a45224`.

A peer waits up to three seconds after losing control. A missing, unsafe,
late or superseded notice may leave it treating the loss as a crash.
This exercise did not stop the owner's listener or establish packaged
dual-app, full machine reboot or restored Plan acceptance.

## Managed Stop merge and release re-entry

On 28 December 2026 [PR #1613](https://github.com/arpit-it/ASG/pull/1613)
passed [focused CI](https://github.com/arpit-it/ASG/actions/runs/52266303162).
The [fresh review](https://github.com/arpit-it/ASG/pull/1613#pullrequestreview-6528605032)
was COMMENTED on `5bfd05a820c05aff735c5ffb684681cedd0078f2`. The
signed merge `6a1dcda74301813118c92f6673aec348ed063364` retained tree
`5452135ec926cab8ae45f71cccf5598acef6ec96`. Both the web build and
independent generated Flutter project passed in
[main job 161641067845](https://github.com/arpit-it/ASG/actions/runs/52269018238/job/161641067845).

### Local checks on the PR head

All 16 live selectors from the table and Ask addition above ran serially
in 14 files in 392 s. Zero skipped or failed. The existing Qwen3.8-27B-4bit
MLX/Metal listener on port 8765, PID 80699, reported matching health,
inventory, response IDs and bridge source. The regular Ask case took
11.443 s. Stop and retry took 12.472 s, with 223 streamed updates and an
864-character reply after reopening. The expanded log SHA-256 was
`d0ccbdc899c7c60cda1cd2763d56bf5e13ee52f4d1ac33fd83f2cf93b58799ba`.
The F10 bounded repair and reviewed candidate saved-run hashes matched
`3a16abeeb0412e84d7c6117cf1b78620d18924c44d5874d7dfbd5fe74731d666`
and `2c7c41e598ccf9e93d0e5e38aa3380ec7913e3d9933346a43648f99614849a45`.

The strict profile matched both 4,083-token markers in 38.972 s.
Oversize refusal (400), JSON, nine streamed chunks, idle after disconnect
in 0.329 s and retry passed. Report SHA-256
`f94e3568eb101757a04dc2eeafe0a9471fd571ff2763e5f94c08e284ebc2cf41`.
The four installed-SDK tests passed in 54 s. Log SHA-256
`7b9c55c09f815c7d6e0467746c22a4ae30eb30136ba8c84b352dc8cb6a83fe32`.
The isolated macOS release build passed. The two opt-in Ask cases omitted
from the 652 broader regressions both ran in the live suite.

### Native application and separate process checks

In an isolated ad hoc copy of this release, open the synthetic four-message
Ask history, send 36 plus 43 and verify the response 79 with the matching
reported model. Quit the app fully, relaunch and observe Ready on MLX/Metal
without selecting Connect. All six messages and all three response IDs
reopened correctly. While this profile was Ready, a second copy of the
same release with an intentionally mismatched saved model ID showed
“Different model, checkpoint or device” at launch and after Retry.
The first remained Ready. Quit the mismatched copy and close the matching
window normally. The original PID remained idle, with matching health,
source and inventory. The six-message database stayed unchanged across the
second launch and close, SHA-256
`c203f3242d7fca6cee7cceebc3614451b2a40645440a698645234593f385b8b2`.

For private control, two independent Dart processes on the PR head observed
one confirmed peer Stop while loading and again when ready. A new observer
inherited no Stop. The temporary driver SHA-256 was
`3ff0d25716d049db6eb9c797c7044492d4c65d78c8147bb5b05182fab4b73951`.
On the signed merge, repeat with the launching process exiting fully
before opening the second process. Reconnection saw the correct phase
and Stop succeeded once in both cases. Driver SHA-256
`0da6f5e71fa176e7d79b533c0f7c10f922c186898c0a73cd2f16712aaee22823`.
Both used the real detached bridge control with a disposable loader on
a random port. The 137 signed-main lifecycle, Ask, project connection,
approval recovery and rollback cases passed. Log SHA-256
`4a9cd3eb61a921ec3639b7d09d5bd6eb3e676be7c8ea6f0def79f931ae3656d9`.

### Remaining checks

Use a dedicated test window with the owner listener safely out of use to
verify two open packaged instances sharing the managed runtime. Stop from
one during loading and again when ready. Confirm that the other stays stopped
through Retry and rejects inference. Quit and relaunch, then verify a single
new worker, exact response ID and saved history. Check cold app launch after
a physical machine restart when available. Do not interrupt the running
owner service. The separate Restored P0 Planner T396 approval, starter,
delayed-test Stop versus deadline and output preservation steps above are
still pending. Preserve the approval boundary and do not promote test output.

## Replacement deadlines and chat dispatch

Follow-up to #1613, 28 December 2026. Parent `6a1dcda74301813118c92f6673aec348ed063364`.
The app and test diff SHA-256 from `git diff -- asg/lib asg/test` was
`8c231b653d12cf7994d1e749f21d1b65acafd87938b26b763f7d13315fdcc79e`.

- Reproduce the expired deadline with a restored service that spends three
  minutes loading. Replace it with another authenticated service or permit
  one automatic start. Both paths previously went straight to Error.
  The replacement gets its own interval. Polling the same worker does not
  extend that interval. Explicit Retry still works.
- Capture Stop on an owned parent-bound process, let that process exit and
  restore a detached worker. The old callback previously stopped the new
  worker. Only a current Stop should affect the replacement.
- Change a saved destination while runtime admission is waiting. An Ask
  retry or project chat request previously reached the old HTTP client.
  Check the durable request again after admission, including a changed
  selection with lost acknowledgement. Check the cache and worker before
  sending. A refusal keeps the saved question and never resends it.
  These checks cannot retract a request that has already left the app.

The controlled clock and HTTP fixtures passed on the VM. The broader set
passed 825 cases and reserved two Ask opt-ins for serial MLX verification.
Three native socket and filesystem tests initially failed under Chrome
because the browser lacks those Dart IO operations. All three passed on
the macOS VM and the other 75 cases passed on Chrome. VM and Chrome
suite log SHA-256 values were
`5c058dba67e907cd152c15106bd36e6c38fa4d46497de41a2af1539b3b7a08ff`
and `3a424f7cb118f84b174657efad95b0687d66f4e9e4a045312d451ed168b381ee`.
The interactive Plan, physical reboot and deliberate packaged peer Stop
still need separate acceptance.

## Worker replacement and connection recheck delivery

The owner merged [#1614](https://github.com/arpit-it/ASG/pull/1614) at
signed a199fb06051e6618b87d47e8d4eff6a3ca205310. Its tree matches
817438ad412b18bcdbdea7f7c64040ac08706390. The [fresh review](https://github.com/arpit-it/ASG/pull/1614#pullrequestreview-6528949798)
was COMMENTED. [PR checks](https://github.com/arpit-it/ASG/actions/runs/52273198605)
and [both main builds](https://github.com/arpit-it/ASG/actions/runs/52303567069/job/161756177192)
passed. All 16 live cases on that PR head passed serially in 450 seconds.

On the separate local revision 9f06aba49810cc9245cc13a48404bbf31dd6f94b
based on 6a1dcda7, 18 live cases passed in 416 seconds on macOS arm64.
The isolated release refused a missing model ID despite a healthy listener.
After the tester corrected the saved ID and path, the app automatically
reconnected to the original Qwen3.8-27B-4bit MLX/Metal worker on port 8765.
Ask returned 92 for 38 + 54. A full quit and reopen retained the answer,
reported model, eight previous messages and settings. This check did not
restart the service or authorize a Plan. Repeat on the integrated revision.

## Reconnect and profile boundaries on 28 December 2026

| PR and reviewed head | Review and signed merge | Passing jobs in scope, focused, Flutter, Python order | Main builds |
| --- | --- | --- | --- |
| [#1615](https://github.com/arpit-it/ASG/pull/1615) 0042dd23e352ab461d5ebe2d10fc8a78f5092888 | [COMMENTED](https://github.com/arpit-it/ASG/pull/1615#pullrequestreview-6531206689) 7dc43d7bbb2cb234bbb25635bda9ff94de07b288 | [161763850152, 161765059223, 161767422570, 161767422579](https://github.com/arpit-it/ASG/actions/runs/52305842199) | [161768420819](https://github.com/arpit-it/ASG/actions/runs/52307188043/job/161768420819) |
| [#1616](https://github.com/arpit-it/ASG/pull/1616) 34657e43c29a158710a8838b2eecba49facb181a | [COMMENTED](https://github.com/arpit-it/ASG/pull/1616#pullrequestreview-6531306606) a4fd3aa32bab437ec72024f45cbdca6bdb06af6f | [161772666648, 161773976341, 161775762134, 161775762268](https://github.com/arpit-it/ASG/actions/runs/52308451334) | [161776329912](https://github.com/arpit-it/ASG/actions/runs/52309535478/job/161776329912) |

Both reviews recorded local decisions without GitHub approval votes.
Both manual full jobs skipped on each PR. Both merged trees matched.
The initial Linux startup fixture failure in run 52304555532 passed
after isolating the interpreter and setting private directory permissions.

At 0042dd23 all 18 live tests in 14 files passed serially in 403 seconds
on Qwen3.8-27B-4bit MLX/Metal. At 7dc43d7b the strict profile passed
both markers at 4,083 prompt tokens, input refusal, JSON, streaming and
retry. Disconnect returned to idle in 0.213 seconds. The worker stayed up.

At 34657e43 all five macOS control tests passed on disposable ports.
A separate profile with no receipt or a retired receipt could not stop
the worker. Model loading was simulated. Production and isolated profiles
had matching endpoint, model and checkpoint selections on this Mac, but
only the isolated profile had a launch record. A managed start from
the intended profile is still required when its port is free. Dedicated
two-instance packaged Stop, post-reboot launch and the restored Planner
consent workflow remain open.

## Connection and startup eligibility

[PR #1617](https://github.com/arpit-it/ASG/pull/1617) at
077b760cfc065493be2a5508abe5877d3fc2c781 had a [COMMENTED author review](https://github.com/arpit-it/ASG/pull/1617#pullrequestreview-6531450453)
with a distinct local review verdict. [Actions 52310363340](https://github.com/arpit-it/ASG/actions/runs/52310363340)
passed scope 161779157746, focused 161780269809, Flutter 161782014659
and Python 161782014753. Both manual full jobs skipped. Signed main
bf46b3e4f15b945e851cf2d1650e0c4160335235 matched the tested tree and
[main builds passed](https://github.com/arpit-it/ASG/actions/runs/52311374685/job/161782557077).

On that revision, an isolated controller with a saved connection and
no local launch record reported Ready with automatic startup off.
The original MLX/Metal worker returned 29 for 13 + 16 with the exact
Qwen3.8-27B-4bit response ID. The profile remained empty. The native
scan found one compatible checkpoint. Three shards covered 2,180 tensor
entries with consistent offsets. Two device discovery runs reported
Metal ready and no missing MLX dependencies. Neither probe loaded weights
or restarted the worker. Packaged peer Stop and post-reboot acceptance
remain pending.

A separate launch record can retain the exact checkpoint after a manual
start without an absolute interpreter. Test that this still constrains
a connection, displays setup guidance and avoids scanning or starting
a worker on disconnect. A saved fingerprint still requires validation
before any automatic launch.

## Reconnect-only profiles and offline polling

[PR #1618](https://github.com/arpit-it/ASG/pull/1618) at
b119102f3a8f86de55ac23d0bc358dca4ae49622 had a [COMMENTED author review](https://github.com/arpit-it/ASG/pull/1618#pullrequestreview-6533606227)
with a separate local decision. [Actions 52342040456](https://github.com/arpit-it/ASG/actions/runs/52342040456)
passed scope 161887590116, focused 161888825367, Flutter 161890766131
and Python 161890766184. Both manual full jobs skipped. Signed main
87fb7bbf4d7532a4d1856b0b7cf2b12f04b957e6 matched the tested tree and
[main builds passed](https://github.com/arpit-it/ASG/actions/runs/52343158320/job/161891413055).
The isolated controller refused a different checkpoint. After the tester
corrected the identity, initialization reconnected to Qwen3.8-27B-4bit
on MLX/Metal and a live question returned 29. Automatic startup stayed
disabled. The worker remained available throughout.

On that baseline, a second offline check replaced the instruction to rescan
a changed checkpoint with a generic disconnect error. Test repeated checks,
a changed worker or connection, a new launch path, explicit retry and
reconnection. Keep unverified startup blocked. These controller fixtures
do not establish packaged Stop or reboot acceptance.

  - F15-MAC-R2 / #396. PR #1619 at 3621449f passed fresh local review
    (6534368939 COMMENTED). Run 52353208228 passed scope 161925944472,
    focused 161927131202, Python 161929143238 and Flutter 161929143283.
    Signed merge 8d18e0d4 matched the tested tree. Main builds passed
    (52354650973/161930850713). All 18 live cases passed on the PR head,
    including the separate SDK rerun. On that merge, a failed scan for
    a superseded connection prevented the next automatic start. Verify
    one attempt for the new connection and no repeat for the failed one.
    Packaged Stop, reboot and Planner consent remain pending.

  - F15-MAC-R2 / #396. PR #1620 at 1a3d103a passed local review
    (6535808570 COMMENTED). Run 52375344335 passed scope 162001798828,
    focused 162002816963, Flutter 162004742698 and Python 162004742825.
    Signed merge 0556772b matched the tested tree. Main builds passed
    (52376796376/162006787435). All 18 live tests passed on the PR head.
    On that merge, manual and automatic checks accepted stale inventory
    when the saved checkpoint changed. Recheck the launch after inventory
    and require a fresh poll after a change. Packaged Stop, reboot and
    Planner consent remain pending.

  - F15-MAC-R1–R3 / #396. PR #1621 at 62065ef0 passed fresh review
    (6539478077 COMMENTED). Run 52438432637 passed scope 162215171099,
    focused 162215920796, Flutter 162217370949 and Python 162217370960.
    Signed merge 4203e1f7 matched the tested tree. Main builds passed
    (52439372267/162218331921). All 18 live tests passed on that merge.
    An isolated macOS release reconnected to the same Qwen MLX worker
    after quit and last-window close. Ask retained 83 and inferred 64
    on follow-up. A second profile refused a different checkpoint and
    backend. Correcting the fixture restored Ready. Explicit retry saved
    57 once. Ask described a blocked send as a possible timeout. Explain
    the readiness failure, retain the question and offer explicit retry.
    Cold restart, peer Stop, reboot and Planner consent remain pending.

  - F15-MAC-R1/R2 / #396. PR #1622 at c7e474f0 passed fresh local
    review (6540467975 COMMENTED). Run 52456150000 passed scope
    162273737774, focused 162274557798, Flutter 162276118257 and
    Python 162276118247. Signed main ea033464 matched the tested tree.
    Post-merge builds passed in 52457369685, job 162277735784. All 18
    live MLX cases passed on the PR head in 7 min 59 s. Ask now explains
    a blocked send. On this merge, Discuss reported a discarded reply
    and fixed probes suggested a streaming API failure before any POST.
    Retain the saved message or observation, explain runtime readiness
    and wait for an explicit follow-up or retest. Cold restart, peer Stop,
    reboot and Planner consent remain open.

  - F15-MAC-R1–R3 / #396. PR #1623 at 88818952 passed fresh local
    review (6540575515 COMMENTED). Actions 52458218548 passed scope
    162280530521, focused 162281310228, Flutter 162282550080 and
    Python 162282549999. Signed main ab042cae matched the tested tree.
    Post-merge builds passed in 52459832107, job 162285787455. Both
    live Discuss cases passed on the PR tree. On ea033464 the packaged
    Ask retest preserved the pending question across quit and reconnect.
    A single explicit retry saved 57 with the expected Qwen model ID.
    On ab042cae a concurrent setup operation could consume the automatic
    launch before a start was attempted. Defer while setup is working,
    recheck readiness and trust, and retain Stop and failure limits.
    Live cold restart, peer Stop, reboot and Planner consent remain open.

  - F15-MAC-R1–R3 / #396. PR #1624 at b1d21784 passed fresh local
    review (6541308940 COMMENTED). Run 52470033613 passed scope
    162319197940, focused 162320109603, Flutter 162321450508 and
    Python 162321450518. Signed main 750f92dd matched the tested tree.
    Main builds passed in 52471382000, job 162323630835. All 18 live
    MLX cases passed on b1d21784 across two serial runs. The first
    passed 17 and skipped one. Supplying ASG_PUBLISHER_SDK for the
    fixed diagnostics rerun closed that gap. Nine native process fixtures
    also passed. Offscreen readiness guidance reproduced in the settings
    dialog and long Discuss histories on desktop and compact layouts.
    Reveal the result after layout without sending another request or
    losing saved messages. Packaged UI retest, cold startup, peer Stop,
    reboot and separate Planner consent remain open.

  - F15-MAC-R1–R3 / #396. PR #1625 at 10cf513b passed fresh local
    review (6541468487 COMMENTED). Run 52472444272 passed scope
    162327104832, focused 162327905075, Flutter 162329481058 and
    Python 162329481032. Signed main 8984e3fd matched the tested tree.
    Main builds passed in 52473244679, job 162329752691. Five Discuss
    cases (two live) and the strict MLX profile passed on 10cf513b.
    Both markers survived 4,083 tokens. The server returned to idle
    0.218s after disconnect. On long Ask threads the refusal was offscreen
    and a retained Retry could target another conversation. Keep guidance
    with Retry, reject stale callbacks and allow scrolling when the keyboard
    leaves little space. Packaged UI retest, cold startup, peer Stop, reboot
    and separate Planner consent remain open.
    PR #1626 head 999252af passed all 18 live cases and a three-process
    Ask reopen check with zero, one and zero requests. Fresh review
    6541601890 was COMMENTED. Run 52474174680 blocked merge when Chrome
    failed three cases in job 162333572329. Let the refusal finish on
    the browser event loop before advancing the widget test clock.

  - F15-MAC-R1/R2 and F17-MAC-I1 / #396. PR #1626 at 1d7aa020
    passed fresh local review (6541715092 COMMENTED). Run 52475955116
    passed scope 162338627388, focused 162339501005, Flutter 162340937829
    and Python 162340937781. Signed main 28b4bc7b matched the tested tree.
    Main builds passed in 52476987608, job 162342016431. All 18 live
    MLX cases passed on 1d7aa020 in 396s. A separate three-process Ask
    check observed 0/1/0 model requests on refusal, explicit Retry and
    reopen. Four installed SDK cases passed. On 28b4bc7b, connecting
    elsewhere after or during Stop could silently re-enable startup.
    Preserve Stop until a verified managed reconnect or manual start.
    The new Ask test reopens native storage in one process and checks
    admission before sending. Packaged UI, cold launch, peer Stop,
    reboot and separate Plan consent remain open.

  - F15-MAC-R2/R3 and F17-MAC-I1 / #396. PR #1627 at 99da571a
    passed fresh local review (6541952341 COMMENTED). Run 52479154140
    passed scope 162349137915, focused 162350080198, Flutter 162351717905
    and Python 162351717891. Signed main 6054e9e8 matched the tested tree.
    Main builds passed in 52480142512, job 162352401086. All 19 MLX
    cases passed on 99da571a, including Ask refusal and explicit Retry
    with no replay. Across two rapid detached fixture launches, the
    second Stop could replace the first notice before the first app
    observed it. Retain bounded session replies and verify each against
    its own session. Packaged peer Stop, cold launch, reboot and
    separate Plan consent remain open.

### Signed merge of #1627 and the next peer Stop regression

29 December 2026. The serial command above ran all **19 cases in 15 files**
on `99da571a3b2778d299a942d7843ddc69d39418dc` in 397 seconds.
The 15 cases listed above all passed again. The additional cases were as
follows. After verifying health, inventory and bridge source hashes, the
same Qwen3.8-27B-4bit MLX/Metal worker (PID 80699) served the suite and
returned to idle. No second worker or production profile was used.

| Test source | Additional case | Result |
| --- | --- | --- |
| [ask_live](../../../test/ask_live_test.dart) | Stop midstream, explicit retry, reopen | Passed |
| [ask_live](../../../test/ask_live_test.dart) | Stop, reopen pending question, explicit retry | Passed |
| [ask_runtime_reconnect](../../../test/ask_runtime_reconnect_test.dart) | Wrong checkpoint, correct identity, reopen, retry once and reopen again | Passed |
| [discuss_live](../../../test/discuss_live_test.dart) | Stop midstream and reopen before a distinct follow-up | Passed |

The live log SHA-256 was
`14de68db6ca1f6d54191fe8e86a8bc1b6a1a6466f5f64a09293b95f57c8dafbe`.
The strict profile passed on this head, including JSON, streaming, an
oversize HTTP 400, 4,083 input tokens and a successful retry. The worker
became idle 0.218 seconds after disconnect. Four real SDK checks and
seven disposable joint copy/edit cases passed. Browser inspection and
packaged peer Stop were outside this run.

  - F15-MAC-R2/R3 and F17-MAC-I1 / #396. PR #1628 at b253e8fd
    passed fresh local review (6542085086 COMMENTED). Run 52481170720
    passed scope 162355814153, focused 162356978867, Flutter 162358705035
    and Python 162358705045. Signed main f357a87d matched tree 42462312.
    Main builds passed in 52482381776, job 162359916013. All 19 MLX
    cases passed in 458 seconds. See #396 comment 8179626746 for the
    isolated loss, retry and peer Stop results. Retain the controller
    regression for automatic replacement, Stop and a fresh launch.
    A peer could replace the saved launch during interpreter verification
    without changing paths. Reject stale startup and allow explicit retry
    after correction. Packaged peer Stop, cold launch, reboot and separate
    Planner consent remain open.

  - F15-MAC-R2/R3 and F17-MAC-I1 / #396. Fresh review 6542592328
    (COMMENTED) covered #1629 at 3dcd6e20 against f357a87d. Actions
    52488457405 passed scope 162380294343, focused 162381340866, Flutter
    162383428714 and Python 162383428748. Signed main 41da189b matched
    tree e02c0f3f. Main builds passed in 52489864852, job 162385020509.
    All 19 live MLX cases passed in 8m25s. Ask refused the wrong
    checkpoint, sent one explicit retry and reopened without replay.
    See #396 comment 8180810697. With a delayed directory lookup the
    launcher still claimed a worker after 13.5 seconds. Bound receipt
    reads and status checks to the 12-second confirmation window and
    admit a fresh retry without granting late ownership. Keep packaged
    peer Stop, cold launch, reboot and Planner consent open.

  - F15-MAC-R2/R3 and F17-MAC-I1 / #396. PR #1630 reviewed at
    8d9daf75 against 41da189b (6542758930 COMMENTED) merged as signed
    ebbea0ff, matching tree 8157731e. Run 52491032175 passed scope
    162388936132, focused 162390144357, Flutter 162391860393 and Python
    162391860461. Post-merge builds passed in run 52492822061, job
    162394988852. All 19 live MLX cases passed in 10m27s. A delayed
    receipt or reply could no longer grant late control. Paired controllers
    stayed stopped during load and after readiness. Two simultaneous cold
    opens loaded one synthetic backend but showed a temporary restore
    error in the second app. If the port becomes occupied after preflight,
    verify the service before reporting failure. Keep deliberate Stop,
    manual retry and model checks intact. Packaged peer Stop, a physical
    reboot and T396 Plan consent remain separate acceptance items.

  - F15-MAC-R2/R3 and F17-MAC-I1 / #396. PR #1631 at 64a0ebf4
    against ebbea0ff passed fresh review 6543007250 (COMMENTED). Run
    52494386127 passed scope 162400290807, focused 162401385532, Python
    162402965979 and Flutter 162402966096. Signed merge b7d158b2 matched
    tree 0da35b4e. Post-merge builds passed in 52495860230, job
    162405229467. All 19 MLX cases passed in 8m20s. See #396 comment
    8181722046. Two cold opens with isolated bridge fixtures loaded one
    backend without a false error, but the second waited 12.39 seconds.
    End a losing launch promptly on a verified peer status. Require
    separate reconnect for control. Unanswered stale receipts must not
    prevent startup. Keep packaged peer Stop, cold launch, reboot and
    the separate T396 approval pending.

  - F15-MAC-R2/R3 and F17-MAC-I1 / #396. PR #1632 at 8a49a421
    against b7d158b2 passed fresh review 6543555715 and follow-up
    6543650260 (COMMENTED). Run 52502444557 passed scope 162427506567,
    focused 162428506982, Python 162430281125 and Flutter 162430281165.
    Signed merge 55d1bd53 matched tree a4b1a9f2. Post-merge run
    52504173151 passed job 162433428192. All 19 MLX cases passed in
    8m50s. See #396 comment 8182995725. Simultaneous starts loaded one
    synthetic backend and both windows honored Stop before reconnect.
    A separate slow scan reached the occupied port before the launcher
    and Retry loaded a second backend after Stop. Retain verified peer
    Stop at that preflight without granting control. Keep packaged peer
    Stop, cold launch, reboot and T396 consent open.

  - F15-MAC-R2/R3 and F17-MAC-I1 / #396. PR #1633 at 997eb18e
    against 55d1bd53 passed fresh review 6543752942 (COMMENTED). Run
    52505456324 passed scope 162437798530, focused 162438959884, Python
    162440834506 and Flutter 162440834712. Signed merge b1cd1917 matched
    tree a9070c44. Post-merge run 52506788500 passed job 162442272767.
    All 19 MLX cases passed in 7m11s. See #396 comment 8183415903.
    Retry after a delayed scan retained one backend load. An earlier
    collision between health and discovery still loaded twice after Stop
    with both a loading and a ready peer. A successful health reply from
    a newly started peer reproduced the same error. Remember a verified
    peer in both paths, leaving control and dispatch to normal reconnect
    checks. Packaged peer Stop, cold launch, reboot and T396 consent
    remain open.

  - F15-MAC-R2/R3 and F17-MAC-I1/A1 / #396 and #404. PR #1634 at
    a522ab88 against b1cd1917 passed fresh review 6544026779 (COMMENTED).
    Run 52509455899 passed scope 162451249691, focused 162452239522,
    Python 162453762112 and Flutter 162453762155. Signed merge 28a35b04
    matched tree 19bc0a97. Main run 52510965842 passed job 162456378407.
    All 19 cases above passed in 8m12s on Qwen3.8-27B-4bit MLX/Metal.
    See #396 comment 8184053458 for the log hash, profile and native
    evidence. The health and port races retained one load after Stop.
    A clean release build passed signing checks after the incremental
    bundle failed verification. Packaged peer Stop, cold startup, reboot
    and explicit T396 consent remain open. The reopened #404 session
    overview showed identical exit labels with and without a saved
    deadline. Display only timeout flags from the matching results.

  - F17-MAC-A1/I1 and CE01 / #404. PR #1635 at 9bcac8ac against
    28a35b04 passed fresh review 6544209390 (COMMENTED). Run 52512192461
    passed scope 162460458235, focused 162461382301, Flutter 162463317596
    and Python 162463317608. Signed merge 2505c18f matched tree cd408e89.
    Main run 52513513727 passed job 162464879118. All 19 live cases on
    Qwen3.8-27B-4bit MLX/Metal passed in 7m38s. See #404 comment
    8184440984 for the exact matrix and paired reopen evidence.
    Session history distinguished deadlines from Stop but omitted output
    capture failures, including exit zero. Show the matching run's limit
    and incomplete-output flags without copying command text or changing
    stored observations. T396 consent, packaged Stop, cold launch and
    physical reboot remain open.

  - F15-MAC-R2/R3 and F17-MAC-A1/I1 / #396 and #404. PR #1636 at
    8cec74e1 against 2505c18f passed review 6544416703 (COMMENTED).
    Run 52515299627 passed scope 162470887505, focused 162471745736,
    Flutter 162473338023 and Python 162473338005. Signed merge 0d2f1ea7
    matched tree 62777813. Main run 52516698166 passed job 162475594042.
    All 19 live cases on Qwen3.8-27B-4bit MLX/Metal passed in 6m55s.
    See #404 comment 8184950893 for the matrix and four command outcomes
    preserved across separate history readers. Changing the chat limit
    while another window starts can hide its Stop. Reproduced duplicate
    launches with ready and loading workers during health or port checks.
    Preserve verified peer evidence for the same model and endpoint while
    requiring current settings for readiness and launch. Packaged peer Stop,
    cold start, physical reboot and T396 consent remain open.

  - F15-MAC-R2/R3 and F17-MAC-A1/I1 / #396 and #404. PR #1637 at
    10337153 against 0d2f1ea7 passed fresh review 6544615250 (COMMENTED).
    Run 52517930104 passed scope 162479748986, focused 162480667766,
    Flutter 162482648367 and Python 162482648919. Signed merge 7b53a671
    matched tree a842b171. Main run 52519292666 passed job 162484345926.
    All 19 live cases on Qwen3.8-27B-4bit MLX/Metal passed in 6m57s.
    See #396 comment 8185328226 for the matrix and eight separate-process
    Stop checks. A Stop or Plan withdrawal during the final build save left
    a spurious successful rollback entry. Correct only the confirmed write
    and preserve previous attempts. Keep unconfirmed outcomes locked.
    Packaged peer Stop, cold launch, physical reboot and T396 consent
    remain open.

  - F17-MAC-A1 and F15-MAC-R2 / #404 and #396. PR #1638 at ce280711
    against 7b53a671 passed fresh review 6544905166 (COMMENTED).
    Run 52522139068 passed scope 162493976805, focused 162495037008,
    Python 162496655008 and Flutter 162496655103. Signed merge a17eae18
    matched tree 73184e73. Main run 52523050907 passed job 162497071464.
    Stop and Plan withdrawal during final verification no longer leave a
    new successful rollback target after a confirmed correction. See #404
    comment 8185929002 for native reopen, SDK and both live Qwen cases.
    On managed health loss after matching Ready, Busy or failed inventory,
    keep Retry available without authorizing dispatch. Recheck idle health,
    inventory and saved launch. Preserve startup deadlines for new workers.
    Packaged peer Stop, physical reboot and T396 consent remain open.

  - F15-MAC-R2/R3 and F17-MAC-I1/A1 / #396 and #404. PR #1639 at
    a7c53508 against a17eae18 passed fresh review 6545040039 (COMMENTED).
    Run 52524118789 passed scope 162500716506, focused 162501663529,
    Python 162503594324 and Flutter 162503594428. Signed merge 9a8db48d
    matched tree 13b096c4. Main run 52525838760 passed job 162506622070.
    All 19 live Qwen3.8-27B-4bit MLX/Metal cases passed in 9m23s.
    See #396 comment 8186362091 for the matrix, three Ask processes,
    strict profile and isolated reconnect and peer Stop evidence.
    A rethrown analyzer failure recorded two failed builds for one attempt.
    Preserve its completed steps and record one safe failure even when the
    screen closes. Retain each deliberate retry and any newer working build.
    Packaged peer Stop, physical reboot and T396 consent remain open.

  - F17-MAC-A1/I1 and F15-MAC-R2 / #404 and #396. PR #1640 at
    2f75bd9a against 9a8db48d passed fresh review 6545241777 (COMMENTED).
    Run 52526884625 passed scope 162510097488, focused 162511179809,
    Flutter 162512817058 and Python 162512817107. Signed merge 7c721023
    matched tree b16151ab. Main run 52528662797 passed job 162516140148.
    See #404 comment 8186822991 for the 19 live Qwen3.8-27B-4bit passes
    in 7m55s, 20 isolated reconnect checks and one failure per attempt.
    A chat limit change during health loss or inventory retired the last
    matching observation and hid Retry. Retain it only for the same managed
    worker, model and endpoint. Require fresh verification before dispatch.
    Packaged peer Stop, physical reboot and T396 consent remain open.

  - F15-MAC-R2 and F17-MAC-A1/I1 / #396 and #404. PR #1641 at
    284699a3 against 7c721023 passed fresh review 6545531001 (COMMENTED).
    Run 52530716830 passed scope 162523165453, focused 162524435428,
    Flutter 162526086317 and Python 162526086385. Signed merge 299b4ed3
    matched tree bb75573b. Main run 52532240798 passed job 162528400839.
    See #396 comment 8187395727 for 19 live Qwen3.8-27B-4bit cases in
    7m46s and 14 isolated bridge cases. Retry survives a chat limit save.
    A candidate runner exception could reach listeners and the journal
    before the final failure handler. Use safe guidance from the first
    report, preserve real exits and keep unresolved operations unfinished.
    Packaged peer Stop, physical reboot and T396 consent remain open.

  - F17-MAC-A1/I1 / #404. PR #1642 at 67858de2 against 299b4ed3
    passed fresh review 6545762031 (COMMENTED). Run 52533950592 passed
    scope 162534259936, focused 162535406220, Flutter 162537311412 and
    Python 162537311489. Signed merge 512f7aec matched tree a3401770.
    Main run 52535851070 passed job 162540828604. See #404 comment
    8187954358 for 19 live Qwen3.8-27B-4bit cases in 7m18s, interrupted
    candidate reopen checks, safe failure reports and approval withdrawal.
    Two source review tests also failed on the unchanged base. Wait for
    capture to start before closing and use the visible task, file and
    proposal controls before verifying consent at 320 px and 2× text.
    Packaged peer Stop, physical reboot and T396 consent remain open.

  - F17-MAC-A1/I1 / #404. PR #1643 at 0a3699ac against 512f7aec
    passed fresh review 6545977690 (COMMENTED). Run 52536793493 passed
    scope 162544012674, focused 162545109235, Python 162547181967 and
    Flutter 162547182059. Signed merge e826a14a matched tree a8874316.
    Main run 52538210972 passed job 162548872978. See #404 comment
    8188336673 for 19 live Qwen3.8-27B-4bit cases in 6m44s and three
    Ask processes. Two subsequent approval withdrawals reproduced stale
    promotion feedback. Recheck Plan consent on tap and at publication,
    disable the obsolete action and show guidance beside it at 320 px
    and 2× text. Preserve verified and working outputs. Packaged peer
    Stop, physical reboot and T396 consent remain open.

  - F15-MAC-R2 / #396 and F17-MAC-A1/I1 / #404. PR #1644 at
    9bd9f523 against e826a14a passed fresh review 6546296674 (COMMENTED).
    Run 52541029211 passed scope 162558578995, focused 162559667361,
    Flutter 162561329849 and Python 162561330010. Signed merge a955512a
    matched tree 98a478a4. Main build 52542757381 passed job 162564516704.
    See #404 comment 8189059627 for both promotion refusal points, four
    installed-SDK checks and all 19 live Qwen3.8-27B-4bit cases in 8m16s.
    Native fixture reopen with a moved folder or missing config.json lost
    the recovery message on the next poll. Preserve scan and launch advice
    across preference-only saves, scope it to the same connection and show
    Retry without clipping local projects at 2× text. Packaged peer Stop,
    physical reboot and restored Plan consent remain open.

  - F15-MAC-R2/R3 / #396 and F17-MAC-I1. PR #1645 at ab57e86f
    against a955512a passed fresh review 6546507365 (COMMENTED).
    Run 52544026608 passed scope 162568923417, focused 162570399972,
    Flutter 162572181929 and Python 162572182104. Signed merge c1fa6083
    matched tree 78b67142. Main run 52548841759 passed job 162585534196.
    See #396 comment 8190000704 for 19 live Qwen3.8-27B-4bit cases in
    8m25s, three Ask processes, the MLX profile, four installed-SDK checks
    and the packaged app reconnecting after quit with unchanged history.
    Seven Home layouts still truncated the Ready warning for a connection
    without automatic startup. Keep the warning readable after Retry and
    preserve access to local projects. Packaged peer Stop, physical reboot
    and restored Plan consent remain open.

  - F15-MAC-R2/R3 / #396 and F17-MAC-I1. PR #1646 at 61625db4
    against c1fa6083 passed fresh review 6547002768 (COMMENTED).
    Run 52550732737 passed scope 162592067691, focused 162593882909,
    Flutter 162596110448 and Python 162596110483. Signed merge cb46bf48
    matched tree 763cab93. Main run 52552282621 passed job 162597460529.
    See #396 comment 8190530381 for all 19 live Qwen3.8-27B-4bit cases
    in 7m06s, three Ask processes, eight Ready layouts, two database
    reopens and eight separate-process Stop fixtures. During a subsequent
    Connect & save, Setup reported success before the final inventory
    check. Preserve the saved model but withhold success if another window
    stops the worker or the final check fails. Packaged peer Stop, physical
    reboot and consent for the restored Plan remain open.

  - F15-MAC-R2/R3 / #396 and F17-MAC-I1/A1 / #404. PR #1647 at
    05abe71f against cb46bf48 passed fresh review 6547852403 (COMMENTED).
    Run 52562631457 passed scope 162633584912, focused 162635012436,
    Flutter 162636965769 and Python 162636965786. Signed merge da49d8e9
    matched tree c3224382. Main run 52564167053 passed job 162638943885.
    See #396 comment 8192381362 for 19 live Qwen3.8-27B-4bit cases in
    7m40s, three Ask processes and four native project reopen checks with
    a peer Stop during inventory. Interrupted candidate verification still
    offered Verify before resolution and displayed verifying after confirmed
    acknowledgement. Reconcile the matching result, separate live work
    from unresolved history and require fresh consent without replay.
    Packaged peer Stop, physical reboot and restored Plan consent remain open.

  - F17-MAC-A1 / #404. PR #1648 fixed interrupted verification status
    and required fresh consent after acknowledgement. Review 6548070408
    was COMMENTED on 62deee09 against da49d8e9. Run 52565876207 passed
    scope 162644869826, focused 162646212794, Python 162648396015 and
    Flutter 162648396057. Signed merge ad59a44c matched tree 866be5f9.
    Main build 52567579497 passed job 162650833212. See #404 comment
    8192998726 for the 19 live cases in 8m21s and native reopen results.
    Three new failures on that merge showed that Reload saved history
    could miss a peer's new diagnostics, show stale results or hide
    corruption. Refresh only the requested history entry and revoke stale
    save consent. Verify exact history after a cold database reopen without
    replaying analysis or changing local edits. Packaged peer Stop, reboot
    and approval for the restored Plan remain open.

  - F17-MAC-A1 / #404. PR #1649 refreshed saved diagnostics for original
    and linked repositories. Review 6548714304 was COMMENTED on 7438953a
    against ad59a44c. Run 52574830120 passed scope 162676131221, focused
    162677309504, Flutter 162680731977 and Python 162680732059. Signed
    merge 7ec1d866 matched tree 67c89e14. Main build 52576578679 passed
    job 162682227779. See #404 comment 8194369542 for 211 selected tests,
    five native Git flows, 19 live cases in 8m36s and the Ask retries.
    Two more native cases found that Reload saved answer missed a peer's
    first or replacement answer. Read only the folder's validated answer
    when opening or reloading either advisory screen. Keep unsaved copies,
    require fresh consent and prevent review during reads or after a read
    error. Packaged peer Stop, physical reboot and separate approval for
    the restored Plan remain pending.

  - F17-MAC-A1 / #404. PR #1650 refreshed saved advisory answers when
    opened or reloaded. Fresh review 6549006643 was COMMENTED on fc868ffa
    against 7ec1d866. CI 52578801155 passed scope 162689968872, focused
    162691464833, Python 162694188249 and Flutter 162694188364. Signed
    merge b2167bf5 matched tree e57b2801. Main build 52580428119 passed
    job 162695649079. See #404 comment 8194896688 for 230 VM cases,
    seven Chrome tests, 19 live cases in 7m58s and the restart checks.
    Six native plan cases then showed stale approval after replacement,
    deletion or damage. Refresh only the saved plan on open, explicit
    reload and preparation of a new advisory draft. Keep editor changes
    and pinned review inputs. Existing review consent cannot transfer to
    a replacement. Packaged peer Stop, reboot and separate consent for
    the restored Plan remain pending.

  - F17-MAC-A1 / #404. PR #1651 refreshed plan approval. Review
    6549223967 was COMMENTED on e0ec9fcf against b2167bf5. CI 52581932670
    passed scope 162700802979, focused 162702224793, Flutter 162704039475
    and Python 162704039559. Signed merge bac05d11 matched tree 4e58fdeb.
    Main build 52583426843 passed job 162705998597. See #404 comment
    8195338508 for the 19 live cases and 291 planning regressions.
    Refresh linked comparison history under the existing lease and read
    the plan separately for active review. Six peer reload failures now
    pass locally. Preserve prior history on corruption and refuse stale
    saves. Packaged peer Stop, reboot and restored Plan consent remain open.

  - F17-MAC-A1 / #404. PR #1652 refreshed linked comparisons. Review
    6549397974 was COMMENTED on d5e2a03f against bac05d11. CI 52584562760
    passed scope 162709952061, focused 162711220683, Python 162712940430
    and Flutter 162712940472. Signed merge 63bda8c3 matched tree ebc141ab.
    Main build 52585559480 passed job 162713397983. See #404 comment
    8195671985 for 81 tests and three original comparison reload failures.
    Refresh original comparison history on open and reload. Recheck the
    saved plan separately for active review. Keep historical data read-only.

  - F17-MAC-A1 / #404. PR #1653 restored original comparison reloads
    after first save, deletion and repair. Review 6549907223 was COMMENTED
    on bbc6cad5 against 63bda8c3. Actions 52592180645 passed scope
    162736242871, focused 162737475300, Flutter 162739345355 and Python
    162739345372. Signed merge 99e002e7 matched tree cd80eda1.
    Main build 52595573117 job 162747905811 passed. All 19 MLX cases
    passed across reruns. Restored Plan and starter consent remain pending.
  - F22 / #396. Code is ASG's conversational worker. Keep model provenance
    separate, preserve saved turns beyond the former Ask limits and render
    selectable Markdown without fetching images. Verify Ask, project chat,
    long history, Stop, retry and narrow layouts. The configured P0 macOS
    profile started Qwen3.8-27B-4bit on MLX Metal from an empty port.
    The default profile had no managed launch record. Reboot remains open.

  - F22 / #396. PR #1654 added Code identity, recent chat context,
    selectable Markdown and a pinned Ask composer. The first CI run caught
    formatting in two views. Fresh review 6550978635 was COMMENTED on
    4a70fc95 against 99e002e7. CI 52607207626 passed scope 162787932605,
    focused 162789340785, Python 162791892925 and Flutter 162791892946.
    Signed merge b67e4beb matched tree e8a70676. Main builds 52608572265
    job 162792570818 passed. Three live Ask scenarios passed before the
    layout changes. Physical reboot remains open.
  - F15-MAC-R2 and F22 / #396. On the managed MLX endpoint, Ask and project
    chat request the remaining checkpoint context. Keep fixed budgets for
    other servers and reviewed operations. Preserve questions and older
    threads across reload. Stop remains explicit. Expire managed MLX after
    30 seconds without an authenticated ASG heartbeat. A model-free process
    exited and released its listener after 30.079 seconds. Real packaged
    quit and reconnect with the updated bridge remain to be verified.
