# RZA test suite

Run the complete suite from the repository root:

```sh
bash build_compiler.sh
bash run_tests.sh
```

The root runner remains the public entry point. Source lists are explicit; do not replace them
with recursive file discovery. Test names, expected output, and host/target classifications stay
stable when files move.

For native development, `RZA_TEST_GROUP=core` runs the main suite and `RZA_TEST_GROUP=oracles`
runs the eight execution, ownership, and numeric oracles. The `execution`, `integers`, and
`floats` groups select two, four, and two of those oracles respectively. Individual
`numeric8`/`numeric16`/`numeric32`/`numeric64` and `float32`/`float64` groups select one.
The default `all` runs everything and is required for target evidence. `RZA_EXPECTED_PASS`
optionally enforces the expected count. Core-group CI totals are 350 on Windows Zig and 351 on
POSIX and Windows MSVC; full native `all` totals are 358 on Windows Zig and 359 on POSIX and
Windows MSVC. The `all` group includes all eight oracle rows. Target suites require `PASS=228`
through `RZA_TARGET_EXPECTED_PASS`.

## Directory guide

- `support/`: the C3 test runner, shared harness and style helpers, and shell/target
  infrastructure such as `target_run.sh` and `target_runner_cases.sh`.
- `unit/`: C3 `@test` unit tests for the compiler model, numeric descriptors, layouts, memory
  helpers, and source-style rules.
- `integration/`: compiler-level integration checks. It contains `lsp/`, `faults/`, `contracts/`,
  `procedures/`, `deterministic_artifacts.c3`, `tiny_budgets.c3`, and `fuzz_smoke.c3`.
- `oracles/`: independent execution, ownership, and context lifecycle/interleaving models plus
  numeric8, numeric16, numeric32, numeric64, and exact-rational float32/float64 differential
  oracles with closed coverage masks.
- `fixtures/`: RZA programs and their expected diagnostics or output, grouped by language area.
- `host/`: C drivers for public ABI, fault, canary, runtime-safety, and architecture-vector checks.
- `reference/`: the C23 reference checker and static reference program.

## Fixture categories

- `core/`: basic instructions, arithmetic, control flow, and standalone behavior.
- `ownership/`: frames, cells, mediators, lifetimes, and ownership transitions.
- `layouts/`: typed records, field access, element indices, and layout violations.
- `views/`: bounded views, dynamic extents, nested views, and view-specific failures.
- `cascades/`: synchronous cascade behavior and output handling.
- `async/`: cooperative asynchronous cascades, queueing, OUT publication, and async failures.
- `library/`: generated-library programs and their C harnesses.
- `diagnostics/`: static violations and exact compiler diagnostics.
- `values/`: named runtime values, block arguments, comptime declarations, and value diagnostics.
- `numeric8/`, `numeric16/`, `numeric32/`, `numeric64/`: fixed-width typed operations, boundary
  cases, exact-width memory access, and checked-index contexts.

Every `.rza` source stays next to its applicable `.expected` and `.stderr` companions with the
same basename. Do not rename a fixture merely to change its category.

## Add or move a check

1. Choose the directory by responsibility, not by file extension alone.
2. Keep the logical test ID and companion files unchanged.
3. Register the source and every expected artifact explicitly in the applicable runner,
   `run_tests.sh`, `project.json`, or host harness.
4. Keep host-only checks separate from generated-program target evidence. C3/compiler internals,
   LSP, static diagnostics, deterministic artifacts, release/package checks, native Rust
   comparisons, and timing do not prove AArch64/RV64 execution.
5. For a new differential family, add closed coverage masks, known-answer checks, and deliberate
   mismatch detection. A non-empty corpus alone is not sufficient evidence.

The separate `context-fuzz` command contributes exactly one host-only PASS row. Its independent
model owns two contexts, lifecycle/activity states, epochs, generation counters, descriptors,
queues, diagnostics, and abstract completed writes. It calls no production semantic helper and
performs no post-exit process-memory inspection. The corpus executes 64 valid and 64 invalid host
operation sequences with closed `0x1ffff`, `0xff`, and `0xbff` scenario/operation masks; the ALIAS
operation bit is deliberately excluded. Known answers cover lifecycle transitions, fault retry,
exhausted awaits, reset persistence, terminal epoch exhaustion, stale and cross-context descriptors,
RO/RW narrowing, explicit FIFO drains, and A/B isolation. Callsite-local alias facts are model-only.
Flipped-observation self-tests check mismatch detection; shrinking preserves the seed and mismatch
class.

The production adapter emits a generated C/header pair for every sequence, compiles generated C and
its host as separate translation units, and compares public-ABI observations before process exit.
Descriptor observations use actual export/layout metadata, not seed root/callsite/layout fields.
Pending queue observations use callback identity/order and actual `ac_state_N.values`/`.meds`
captures; pending fault/line/OUT/abort/reentry fields are not inferred from the seed. Epoch,
generation-counter, and captured-state hooks exist only in generated test variants, never in
production APIs. Differential coverage includes sequential generated drains and terminal reset.
Enqueue-during-drain FIFO is covered only by C callbacks through the real runtime queue helper in
`tests/host/runtime_safety.c`; the current RZA grammar rejects nested RZA enqueue, so no end-to-end
nested-RZA coverage is claimed.

The separate `procedure-fuzz` command contributes exactly one host-only PASS row, distinct from the
directed `procedure-calls` command. Its test-only model executes a small three-procedure value world
without calling production semantic helpers. The corpus contains 64 valid and 64 invalid semantic
programs, including the dedicated 64/65-parameter boundary. Closed masks cover repeated actuals,
unused formals, call chains, joins, discarded and bound results, wrong arity, unknown/comptime
actuals, non-dominating values, wrong return forms, and missing results. Known-answer and
flipped-expectation self-tests check the harness itself. A mismatch triggers shrinking of calls,
parameters, and operations only while the original mismatch class and seed remain unchanged;
shrink executions are diagnostics, never additional semantic tests. The generated smoke suite also
compiles and executes a 96-procedure value-accumulation chain with an independently calculated
result and unchanged budgets.

The separate `mediator-fuzz` command contributes exactly one host-only PASS row and no target
semantic row. Its independent model owns two typed-cell byte arrays, value environments, view
regions, lifetime/generation state, outcomes, and an async FIFO. It calls no production semantic
helper and inspects no process memory after exit. Three mixed-parameter procedures generate 64
valid and 64 invalid programs with closed `0xffff` and `0x1fe` masks. Coverage includes repeated
and forwarded actuals, extents, empty/short views, aliases, dead formals, sync ABORT, async
forwarding/staleness/FIFO/cancellation, partial writes, first faults, and all static call-error
classes. Malformed in-memory provenance remains covered by the verifier matrix.

Known answers and flipped stdout/diagnostic self-tests check the mediator harness itself. Accepted
programs compare silent emission, zero-warning C compilation, exact status/stdout/stderr, and the
completed-write trace exposed by source `print` operations. Rejected programs also require absent
C and executable artifacts. Seed/mismatch-preserving shrinking covers calls, parameters, views,
and operations; shrink attempts are diagnostics, never additional semantic tests.

`tests/support/corpus_compare.sh` checks both emit modes against a clean baseline. Accepted-side C
output is validated even when the other side rejects the source, so a mixed accept-without-C/reject
row increments both `tool_errors` and `status_mismatches` and still fails closed. Empty corpora,
tool errors, status changes, and generated-C byte changes are failures.

Target suites assert exactly 1560 executions per architecture. Execution logs include mutation and
shrink attempts, so execution counts are not semantic test counts. QEMU results do not imply
real-hardware, big-endian, other-libc/ABI, or performance claims.
