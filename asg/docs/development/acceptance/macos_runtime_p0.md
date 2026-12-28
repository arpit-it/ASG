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
