# RZA Ownership and Target Contract

This document defines the RZA ownership, lifetime, value, and backend contract. It is the
normative counterpart to the language overview in `README.md`. The host ABI is
`REZ3EXT_ABI == 6`, and its public runtime layouts are fixed. A divergence between code, tests,
and this contract requires an audit, not a silent reinterpretation of either side.

## 1. Model objects and invariants

### Frames

`field` is the immortal root frame. Every other frame has one earlier parent and owns a fixed arena.
A procedure frame is a child of `field`; its lifetime is one procedure invocation. Frame liveness
and generation are runtime state. `decay` invalidates the complete frame subtree, including
descendants created beneath it. A frame's descendants do not acquire independent physical storage
lifetimes.

### Cells

A cell has a current static `owner` and a permanent physical `home`. `res` creates zero-initialized
storage in the home arena with a checked size or layout. A cell never moves between arenas. Changing
its owner changes only subsequent static ownership decisions; it does not change the home, address,
extent, or lifetime. Cells have no implicit garbage collection or destructor behavior.

### Mediators

A mediator names a cell through an issuing frame. Its static metadata includes cell, owner, issuer,
owner generation, home generation, and extent. Runtime dereference requires non-null cell, owner,
and home; live owner and home; matching owner and home generations; and, when present, a matching
async allocation generation. A failed dereference is dead. It cannot be revived by later allocation
or frame reuse. The issuer is a static authorization relation; runtime validity additionally
requires both owner and home to remain valid.

### Views

A view is a mediator for a subrange of another mediator. It shares the source cell identity, owner,
home, issuer, generations, and async allocation generation, while replacing the address and extent
with the bounded subrange. It does not allocate or copy cell data. Nested views are relative to the
immediate parent and cannot widen it. An empty view, including one at the parent's end, is valid but
permits no element access. Dynamic extents remain subject to runtime bounds checks.

### Procedures and capabilities

Procedure values and mediator formals are local to an invocation. A header declares zero to 64
ordered value and mediator parameters. Each value formal is an entry definition in the callee.
`med input_m:ro` declares a raw read-only formal; `med entries_m:rw:Entry` declares a writable
formal with nominal layout `Entry`. A formal's identity is its procedure and parameter position.
Its root is the corresponding global `proc_params` index, with no concrete cell, owner, home,
generation, or extent. The same source name is valid in different procedures. Shadowing a global
mediator, a suffix entry, another formal, or a local mediator or view is invalid.

Calls resolve actuals positionally by formal kind. Value actuals are existing named runtime values
read into independent snapshots. Immediates and comptime expressions require an explicit `mov`
first. Mediator actuals name visible mediators and retain their ordered IDs, including repetitions.
Raw formals accept only raw actuals; typed formals require the same nominal layout, independent of
the actual cell's element count. Forwarding a formal preserves its identity and access. Wrong
actual kinds, unknown actuals, and layout mismatches are static violations. A procedure has one
terminal `ret` or `ret value`; its result source is also a named runtime value defined on every
path. A caller may bind a value result to a fresh destination or discard it with an unbound call.
Binding a void result is a violation, and discarding never skips the callee's normal return
obligations.

Global-access contracts are a separate suffix after the ordered parameter list, not mediator
parameters. A contracted procedure lists existing global mediators as `ro` or `rw`. A mediator
formal also makes its procedure contracted and carries its own capability. `ro` permits loads,
probes, views, and cascade inputs; `rw` additionally permits stores. Unlisted global access and new
mediator declarations in a contracted procedure are violations. A local view inherits its source
capability. A global view is a distinct contract entry. A caller must provide every capability its
callee declares, so `ro` cannot become `rw` through a direct or transitive call chain. Contracts
hold at most 64 global mediators independently of the ordered-parameter limit and are erased
before C generation without altering the host ABI.

Alias provenance is separate from lifetime. Different concrete cells do not alias even when they
share a home frame. Views retain their root while immediate offset and length chains normalize to
half-open byte regions using checked `uint128` addition and multiplication; typed views use the
nominal root layout's stride. Identical non-empty regions of one root may be `MustAlias`, and
disjoint non-empty regions may be `NoAlias`. Overlap, subset, nested, dynamic, unknown, and empty
same-root regions are `MayAlias`. Empty ranges are not access-validity proofs.

Generic formal/formal and formal/global queries are `MayAlias`. A query tied to one explicit call
instruction substitutes only that callee's formal roots through its ordered actuals, composing any
formal-derived views over the actual regions. A forwarded caller formal remains symbolic after
that one substitution. `AliasProof` retains the query coordinates, and validation recomputes the
relation and rejects forged coordinates, relations, callees, or call contexts. There is no global
alias cache, trusted noalias annotation, unconditional callsite summary, or runtime-check elision.

### Cascades

A cascade has ordered input mediators and one eight-byte OUT cell. A synchronous cascade uses an
explicit live OUT frame. An asynchronous cascade always uses `field` for OUT and owns a bounded FIFO
task site. Captured mediators and runtime values are snapshotted at enqueue. OUT has an allocation
generation in addition to owner/home generations.

### Values, blocks, and edges

A runtime value has one strict definition in its procedure scope. A source name must resolve before
use, and its definition must dominate every reachable use on the instruction control-flow graph.
C zero initialization is not a language-level definition. Block parameters are defined at their
label; each explicit edge supplies exactly the declared positional arguments. Edge argument reads
use their pre-edge values, so swaps and cycles have parallel semantics. Parameterized labels have no
implicit or conditional fall-through entry.

Cascade-local values do not escape `endc`. A reachable synchronous outer read must be defined on
every path to the cascade header; reads in unreachable synchronous body code impose no requirement.
An async header captures every lexical outer read at enqueue, including one in unreachable body
code, so each such capture must be defined at the header. An unreachable cascade header has no body
or enqueue read. Async execution uses the enqueue snapshot, not a later caller value. Comptime
values are folded constants, not runtime definitions or captures.

## 2. Outcome classes and side effects

- `VIOLATION` rejects a statically detectable invalid program before emission or execution.
- `FAULT` is a defined runtime failure with an operation and source line. The first fault wins.
- `ABORT` reports a dead cascade input and skips that cascade body. It is not a process fault and
  does not increment the await completed count.

There is no transactional rollback. Writes completed before a fault remain visible. A fault prevents
the faulting store or result publication when its guard precedes that effect, stops subsequent
operations, cancels that context's queued async work, and leaves repair or disposal of application
state to the program or host. Prior diagnostics and output are not withdrawn.

## 3. Operation contracts

### `cav name, parent`

Static rules require a known live parent, a unique visible name, and bounded fixed storage. Runtime
entry requires an unused frame slot, aligned backing storage, nonzero capacity, and available frame
generation. Failure produces `FAULT` for frame allocation. Success establishes a live frame, fresh
generation, parent link, and empty arena. It does not move existing cells.

### `res cell, frame, size`

Static rules require a known live frame, valid positive size or layout, unique cell name, and all
alignment, cell, frame, and total arena budgets. Runtime allocation is checked, aligned, and zeroed.
Exhaustion produces `FAULT` for arena allocation; no partial cell is published. Existing cells and
writes are unchanged.

### `med ref, cell, frame`

Static rules require a known cell and an issuer that is the current owner or its ancestor. The name
must be visible, globally unique for host access, and use the `_m` suffix. Contracted procedures
cannot declare new mediators. Issuing snapshots the current cell address, owner/home, generations,
and extent. It does not allocate the cell or extend its life. An unconstructed or stale mediator is
dead at runtime; conditional mediator construction is not definite assignment for a runtime value.

### `view dst, source, offset, length`

Static rules require a visible source, `ro` capability, cascade visibility/input permission, valid
operands, and non-widening constant ranges against known parent extents. Negative constant operands
are `VIOLATION` even when the parent extent is symbolic. A constant view over an unknown symbolic
parent is not statically too short. Formal-derived views retain the formal root, source lineage,
symbolic ownership sentinels, and source capability without consuming concrete cell mediator
capacity. Generic bodies are checked once; actual extents do not change definition-site diagnostics.
Async bodies do not construct views. At runtime the source must be alive and internally consistent;
offset, length, stride, and pointer arithmetic must define a subrange of the actual parent. Failure
produces `FAULT` with `invalid view` and clears the destination. Success changes mediator metadata
only. Async OUT views retain their bounded offset and length for generation-checked reconstruction
after publication.

### `raise cell, ancestor`

The current owner must be alive and the destination must be a live strict ancestor. Sideways,
downward, dead-source, and dead-destination raises are `VIOLATION`. The operation changes only the
static current owner used by later checks and new mediators. It emits no runtime memory operation.
Existing mediators retain their saved owner and generations; the home and physical lifetime do not
change.

### `decay frame`

Static rules reject an unknown frame, the root, an explicitly returning procedure frame, and a
double decay. Runtime decay invalidates the frame subtree, writes the current generation tombstone,
and clears arena access without incrementing or wrapping the generation counter. Decay cannot fail
and implicit frame cleanup adds no fault on success or while preserving an earlier fault. Existing
cell bytes in unrelated live frames are untouched. Later dereference of an affected mediator fails;
`probe` reports `DEAD`.

### `probe mediator`

Static rules require a visible mediator and at least `ro` capability when a contract applies. Probe
performs the same lifetime and generation dereference as other access but has no memory write. It
prints `ALIVE` for a non-null dereference and `DEAD` otherwise; a dead mediator is not itself a
probe fault.

### `load` and `store`

Static rules require a visible mediator, exact raw/layout access spelling, constant bounds validity
against known extents, cascade input permission, and `rw` for stores under a contract. A symbolic
parent extent does not create a concrete-cell bounds diagnostic; a known constant view extent still
does. Runtime first dereferences the mediator and then checks the dynamic extent. A dead mediator
therefore faults before an access bounds error. Access outside the view or cell is `FAULT`, never C
pointer overflow or out-of-bounds C access. Loads and stores copy exactly the declared width. A
failed access does not perform its data transfer; earlier writes remain.

### `casc ... endc`

Static rules require visible inputs, an explicit live OUT frame, permitted body operations, and
valid value scopes. A statically dead concrete input at declaration is `VIOLATION`. Symbolic
formals defer entry liveness to runtime, so a known-dead actual to a generic call is accepted.
Repeating an input name is `DUP`; different formals may alias one actual. Runtime checks every
input before the body. The first dead input produces `ABORT`; the body and OUT
allocation/publication are skipped. On entry to a live body, operations execute synchronously in
source/CFG order, including aliased accesses. A body fault stops execution and prevents OUT
publication but does not roll back earlier body writes. Success allocates and publishes the zeroed
eight-byte OUT cell and its mediators.

### `acasc ... endc`

Static rules require visible inputs, an implicit field OUT, valid captures, and permitted body
operations. Concrete inputs must have field-owned owner and home. Capturing a formal or
formal-derived view instead marks its root formal with a field-root requirement. Each ordered call
proves that requirement for a concrete actual or propagates it to the caller formal; symbolic
provenance alone is not concrete proof. Enqueue checks duplicate pending state, live inputs,
generation availability, OUT storage, and queue capacity in the existing observable order.
A dead input produces `ABORT` and enqueues nothing; duplicate pending or
queue/generation/resource failure produces `FAULT`. After input and generation checks, enqueue
advances the OUT allocation generation and clears previous OUT mediators before queue insertion;
a later queue failure does not roll back that invalidation. Successful insertion appends one bounded
FIFO task after copying complete `RezCellMed` values and live outer values. Capture identity is the
cascade, input position, and source mediator; task state never points to a C formal or local view.
Each async OUT records its allocation cascade for structural verification.

Execution rechecks captured mediators. A dead captured input produces `ABORT`; body writes before a
fault remain, and a fault prevents new OUT publication and cancels queued tasks. Success publishes
OUT with its current allocation generation and reconstructs bounded views. Re-enqueue makes old OUT
mediators and views stale, so they cannot mistake a later publication for the prior one.

### `await completed`

Await drains the bounded FIFO cooperatively. It returns the number of successful tasks; aborted
tasks do not increment that count. On a task fault, already completed work and writes remain,
remaining tasks and pending flags are cancelled, and the first fault is propagated. Cancelled tasks
do not publish OUT. Empty await succeeds with zero.

### `call` and `ret`

Static rules reject unknown procedures, recursion, wrong arity, actual kind or nominal layout
mismatches, non-runtime or non-dominating value actuals, invalid result binding and return forms,
and every unlisted or `ro`-to-`rw` call chain. Each invocation starts with fresh runtime values and,
when needed, a reset procedure frame. Actuals are resolved in positional order before any callee
instruction; no value argument aliases a caller value, and mediator forwarding preserves capability.
Direct internal C lowering takes `RzaContext *` first and passes mediator snapshots as ordered
by-value `RezCellMed` parameters, with an optional result pointer last. Passing a snapshot performs
no call-entry dereference. Public library exports instead take `RzaContext *`, ordered `int64_t`
values and by-value `RzaMediator` descriptors, and an optional `int64_t *` result pointer last.
`--emit-lib` supports mediator formals. Its wrappers validate descriptor context, epoch, immutable
origin, layout, capability, and reserved metadata in source order before frame reset or a procedure
call. Contract failure is `RZA_FAULT_MEDIATOR_CONTRACT` with line zero and no result publication,
queue mutation, arena allocation, cell write, or procedure-body effect.

The independent host-only `mediator-fuzz` model tests the source-level rules without becoming a
runtime contract. It owns cell bytes, value environments, view regions, lifetime and generation
state, outcomes, and an async FIFO. Source `print` operations expose expected completed writes;
neither production semantic helpers nor post-exit process memory are oracles. Its corpus contains
64 valid and 64 invalid programs with seed-preserving shrinking.

A successful value return snapshots the result, closes the procedure frame and subtree, and then
publishes the snapshot to a requested caller or host destination. Calls and returns never drain the
context's async FIFO. A void return has the same cleanup order without a snapshot or publication.
Discarding a result does not bypass cleanup.

A callee fault preserves the first fault, publishes no result, cancels only that context's queued
async work, closes the frame and subtree, and propagates to the caller. It does not roll back
completed writes or other visible effects. Exported procedures may be called again after either
outcome while the context remains `BOOTED`. Library boot and top-level return do not drain pending
async work and top-level return cannot return a value. Standalone finalization drains only after a
successful top-level return.

## 4. Backend and host obligations

### Generated library artifacts

`--emit-lib` requires `-o` and emits a C23 translation unit plus a public header. The header carries
the source hash, a path-independent guard, complete generated types and `RzaContext` storage, and
all public declarations. Generated C includes that header by basename; C hosts include the header
and compile separately from generated C. No host includes generated C. Both artifacts are staged
as sibling temporary files with backups and best-effort rollback; validation or generation errors
leave both outputs untouched. Cross-file, crash, and concurrent-reader atomicity are not claimed.
Repeated emission from fixed source and emitter bytes is deterministic and output-path independent.

### Context storage and lifecycle

The caller owns fixed `RzaContext` storage and initializes it once. An initialized context cannot be
copied, moved, or accessed concurrently. Every mutable frame, arena, cell, mediator, view, async,
queue, diagnostic, and runtime field is context-owned. There is no default context, mutable
file-scope generated program state, or host API that selects an implicit context.

Lifecycle constants are `RZA_CONTEXT_READY == 0`, `RZA_CONTEXT_BOOTED == 1`,
`RZA_CONTEXT_BOOT_FAILED == 2`, and `RZA_CONTEXT_EXHAUSTED == 3`. Activity constants are
`RZA_CONTEXT_IDLE == 0`, `RZA_CONTEXT_EXECUTING == 1`, `RZA_CONTEXT_DRAINING == 2`, and
`RZA_CONTEXT_RESETTING == 3`. Initialization produces `READY`; successful boot produces `BOOTED`,
ordinary boot failure produces `BOOT_FAILED`, and terminal epoch exhaustion produces `EXHAUSTED`.
Execution, drain, and reset reentry returns `RZA_FAULT_ENTRY_STATE` without recursive diagnostics.

Boot accepts only `READY`; boot failure requires reset. Exports and host await require idle
`BOOTED`; an ordinary export fault leaves `BOOTED` and permits another export. Explicit drains are
limited to RZA `await`, host `rza_await(ctx)`, and standalone finalization after successful
top-level return. Boot, exports, call, return, and library finalization do not drain. Await returns
successful completed count and preserves the first fault, cancelling remaining work in that context
only.

Reset accepts an idle initialized nonterminal context, cancels its queue, clears program state,
advances the epoch, and restores `READY`. It preserves the diagnostic handler and opaque handler
context, CRC feature cache, frame generation counter, and per-OUT generations. Existing descriptors
retain their old epoch and are stale. Active reset returns `ENTRY_STATE` before mutation. At
`UINT64_MAX` epoch, reset clears the program into terminal `EXHAUSTED` and reports
`RZA_FAULT_CONTEXT_EXHAUSTED` once. Subsequent boot, export, reset, and await calls return that
fault without additional diagnostics; await returns zero completed. Accessors then return `NULL`
or zero descriptors.

Generation counters never wrap. A live frame cannot receive zero or `UINT32_MAX` generation, and
failed frame entry leaves the target unchanged. Async OUT exhaustion faults before queue insertion
or body effects. Decay is non-failing and uses the current generation as a tombstone without
incrementing it; implicit success or fault cleanup therefore adds no replacement fault.

### Public mediator descriptors

`RezCellMed` remains 56 bytes. `RzaMediator` is 88 bytes with alignment 8 and these exact offsets:
`context` 0, `snapshot` 8, `epoch` 64, `export_id` 72, `layout_id` 76, `capability` 80, and
`reserved` 84. Export IDs are one-based in source mediator order. Layout ID zero is raw; a typed
layout uses its one-based layout index. Numeric capabilities are `RZA_MEDIATOR_RO == 1` and
`RZA_MEDIATOR_RW == 2`; reserved must be zero. `rza_med_ro` only narrows exact RW to RO, performs no
validation, and preserves all other bytes.

Frame, mediator, and dereference accessors require idle `READY`, `BOOTED`, or `BOOT_FAILED`.
Mediator accessors return the current snapshot and never lazily issue it. Dereference first checks
descriptor context, epoch, immutable origin, layout, capability, and reserved metadata, then raw
metadata, context-owned frame/allocation pointers, and current liveness. It returns `NULL` on any
failure without manufacturing liveness. Arena allocation requires idle `BOOTED` and a cavity owned
by that context.

Public procedure signatures place `RzaContext *` first, preserve ordered value and by-value
`RzaMediator` parameters, and place an optional `int64_t *` result last. Null deliberately discards
a result; a nonnull destination must be valid writable storage and remains unchanged on non-OK.
Descriptor contract checks run in source order after lifecycle admission and before frame reset or
body effects. Failure returns `RZA_FAULT_MEDIATOR_CONTRACT` at line zero and leaves queue, arena,
cells, pending flags, and result storage unchanged.

Descriptor validation is not a memory-safety boundary for arbitrary C. Raw snapshot addresses,
actual object extents, host pointers, and host-managed object lifetimes remain trusted host input.
No raw-mediator host entry points, mutable generated globals, or compatibility wrappers are part of
the public contract.

### Backend obligations

Every backend, including the C23 reference emitter, must:

- turn each defined runtime fault into its RZA outcome before any C undefined behavior;
- preserve owner, home, allocation-generation, and extent checks and never revive a stale mediator;
- reject or fault on every view widening instead of extending the declared subrange;
- preserve observable operation, diagnostic, fault, abort, cancellation, and publication order;
- keep completed memory writes visible after a fault and never add transactional rollback;
- use fixed storage after initialization and add no hidden heap allocation;
- preserve value definitions, scopes, parallel edge copies, and async capture snapshots;
- read value arguments positionally into independent snapshots and enforce the 64-parameter limit;
- snapshot a result, close the frame without an implicit drain, and publish only after success;
- publish no result on fault and keep cancellation and queues local to each context;
- use public ABI 6 and its public runtime layouts.

C initialization, C pointer arithmetic, optimizer behavior, and generated helper structure are not
additional language semantics. For a fixed source and emitter, generated C and public headers are
byte-identical across builds; header guards and semantic header bytes are output-path independent.

## 5. Evidence and limits

The checker and verifier establish the static checks implemented in the compiler. Runtime tests,
host canaries, mutation checks, and independent execution models provide empirical evidence for the
stated behaviors; they are not a formal proof of all programs or all targets. Independent models do
not call production ownership helpers as their oracle. Execution logs can include mutation and
shrink attempts, which are not semantic test counts.

A C host remains responsible for arbitrary pointers, actual object extents, and host-managed object
lifetimes. RZA metadata checks cannot validate every non-null host address. Host-only execution is
not target evidence, and an unavailable toolchain is an infrastructure limitation rather than a
semantic skip.

## 6. Ownership conformance inventory

Each entry names its required result class and directed or independent evidence.

1. **Raised cell after home decay — runtime `FAULT`.**
   `tests/fixtures/ownership/raise_home.rza`; ownership oracle probes after child decay.
2. **Owner change does not move storage or extend life — accepted read, then later `FAULT`.**
   `tests/fixtures/ownership/raise_old_med.rza` reads 42 through the old mediator;
   `raise_home.rza` proves the original home still bounds lifetime.
3. **Stale mediator cannot access reused storage — runtime dead dereference.**
   `tests/host/abi_faults.c` checks owner/home generation mismatches;
   `tests/host/runtime_safety.c` checks allocation generations and same-arena reuse.
4. **Nested view cannot widen its parent — static `VIOLATION` or dynamic `FAULT` by range kind.**
   `tests/fixtures/views/viol_view_range.rza`; execution oracle `NESTED_INVALID`;
   `runtime_safety.c::check_view_ranges`.
5. **Empty view is valid but has no accessible element — accepted probe, access `FAULT`.**
   `tests/fixtures/views/views.rza`; execution oracle `EMPTY`;
   `runtime_safety.c::check_view_ranges`.
6. **Dynamic out-of-bounds remains runtime `FAULT`, not static `VIOLATION`.**
   `tests/fixtures/core/bounds_dynamic.rza` and typed-index fault fixtures;
   constant-bound fixtures separately require `VIOLATION`.
7. **Dead cascade input skips the body with `ABORT`.**
   `tests/fixtures/library/lib_abort.rza` and its harness; ownership oracle `own_abort`;
   cascade oracle sync/async abort scenarios.
8. **A skipped cascade publishes neither body effects nor OUT.**
   `lib_abort` proves the body print is skipped; `tests/fixtures/async/async_abort.rza`
   proves blocked OUT is `DEAD`; `lib_async_fault` checks unpublished cancelled OUT cells.
9. **Old OUT mediators/views cannot accept a later publication — runtime dead dereference.**
   `tests/fixtures/library/lib_async_fault.harness.c` checks a stale view after re-enqueue;
   `runtime_safety.c::check_allocation_generation`; async generation mutation in `run_tests.sh`.
10. **Fault cancels queued async tasks — runtime `FAULT` with cancellation.**
    `lib_async_fault.harness.c`; cascade oracle cancellation state and pending-flag checks.
11. **Completed writes survive a fault — runtime `FAULT` without rollback.**
    `lib_async_fault.harness.c` observes the first task's write after a later task faults.
12. **Direct/transitive calls cannot escalate `ro` to `rw` — static `VIOLATION`.**
    `tests/integration/contracts/proc_contracts.c3`; independent contract model and fuzz.
13. **Local views inherit source capability — accepted valid use or static `VIOLATION`.**
    `proc_contracts.c3` view-read/view-write and view-readonly cases.
14. **Global views are separate procedure contract entries — static `VIOLATION`.**
    `proc_contracts.c3` global-view unlisted and readonly cases.
15. **Cascade-local values cannot escape — static `VIOLATION`.**
    `tests/fixtures/values/viol_cascade_escape.rza`; block unit scope test.
16. **Block argument swaps/cycles preserve parallel semantics — accepted runtime result.**
    `tests/fixtures/values/named_loop.rza`; block and emitter unit copy tests;
    generated-style three-parameter cycle coverage.
17. **Generated-style CFG cannot bypass value definition/scope rules — static `VIOLATION`.**
    `tests/fixtures/values/viol_value_cfg_scope.rza`;
    `tests/unit/verify_test.c3` procedure/cascade/async and valid-cycle cases.
18. **Compiler budget exhaustion is deterministic — accepted at budget, `VIOLATION` above it.**
    `tests/integration/tiny_budgets.c3` and generated-style capacity cases in `fuzz_smoke.c3`;
    no assert, signal, or malformed C is an accepted exhaustion outcome.
19. **Value arguments are positional snapshots — accepted exact result.**
    Directed nested/repeated/discarded calls in `procedure_calls.c3`; the independent procedure
    model derives results without production helpers.
20. **Result publication follows snapshot, cleanup, then publication without an implicit drain.**
    `value_async.rza`, `value_async_fault.rza`, `lib_value` and `lib_explicit_drain` host canaries,
    and artifact-order checks; faults leave result storage unchanged and explicit drains preserve
    the already published value.
21. **Call and return contract failures are static `VIOLATION`s.**
    Directed wrong-arity, unknown/comptime actual, wrong return, missing-result, and dominance
    cases; the independent invalid model predicts their static classes.
22. **Generated value calls preserve composition and budgets.**
    `procedure-fuzz` covers 64 valid and 64 invalid semantic programs plus the 64/65-parameter
    boundary; `fuzz_smoke.c3` executes a 96-procedure value-accumulation chain. Shrink executions
    remain diagnostic and are excluded from semantic counts.
