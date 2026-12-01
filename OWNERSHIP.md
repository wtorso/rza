# RZA Ownership and Target Contract

This document defines the current RZA ownership, lifetime, value, and backend contract. It is a
normative counterpart to the language overview in `README.md`, not a proposal for a new language.
The host ABI remains `REZ3EXT_ABI == 5`; public runtime layouts are outside this document's license
to change. A divergence between code, tests, and this contract requires an audit, not a silent
reinterpretation of either side.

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

Procedure values are local to an invocation. Calls exchange data through cells, not value parameters
or results. A contracted procedure lists existing global mediators as `ro` or `rw`. `ro` permits
loads, probes, views, and cascade inputs; `rw` additionally permits stores. Unlisted access and new
mediator declarations in a contracted procedure are violations. A local view inherits its source
capability. A global view is a distinct contract entry. A caller must provide every capability its
callee declares, so `ro` cannot become `rw` through a direct or transitive call chain. Contracts are
erased before C generation and do not alter the host ABI.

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
operations, cancels queued async work, and leaves repair or disposal of application state to the
program or host. Prior diagnostics and output are not withdrawn.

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
operands, and non-widening constant ranges. Invalid constant ranges are `VIOLATION`. Async bodies do
not construct views. At runtime the source must be alive and internally consistent; offset, length,
stride, and pointer arithmetic must define a subrange of the actual parent. Failure produces `FAULT`
with `invalid view` and clears the destination. Success changes mediator metadata only. Async OUT
views retain their bounded offset and length for generation-checked reconstruction after
publication.

### `raise cell, ancestor`

The current owner must be alive and the destination must be a live strict ancestor. Sideways,
downward, dead-source, and dead-destination raises are `VIOLATION`. The operation changes only the
static current owner used by later checks and new mediators. It emits no runtime memory operation.
Existing mediators retain their saved owner and generations; the home and physical lifetime do not
change.

### `decay frame`

Static rules reject an unknown frame, the root, an explicitly returning procedure frame, and a
double decay. Runtime decay invalidates the frame subtree, advances affected generations, and clears
arena access. Existing cell bytes in unrelated live frames are untouched. Later dereference of an
affected mediator fails; `probe` reports `DEAD`.

### `probe mediator`

Static rules require a visible mediator and at least `ro` capability when a contract applies. Probe
performs the same lifetime and generation dereference as other access but has no memory write. It
prints `ALIVE` for a non-null dereference and `DEAD` otherwise; a dead mediator is not itself a
probe fault.

### `load` and `store`

Static rules require a visible mediator, exact raw/layout access spelling, constant bounds validity,
cascade input permission, and `rw` for stores under a contract. Runtime first dereferences the
mediator and then checks the dynamic extent. A dead mediator therefore faults before an access
bounds error. Access outside the view or cell is `FAULT`, never C pointer overflow or out-of-bounds
C access. Loads and stores copy exactly the declared width. A failed access does not perform its
data transfer; earlier writes remain.

### `casc ... endc`

Static rules require visible inputs, an explicit live OUT frame, permitted body operations, and
valid value scopes. A statically dead input at declaration is `VIOLATION`. Runtime checks every
input before the body. The first dead input produces `ABORT`; the body and OUT
allocation/publication are skipped. On entry to a live body, operations execute synchronously in
source/CFG order. A body fault stops execution and prevents OUT publication but does not roll back
earlier body writes. Success allocates and publishes the zeroed eight-byte OUT cell and its
mediators.

### `acasc ... endc`

Static rules require visible inputs whose owner and home are rooted in `field`, an implicit field
OUT, valid captures, and permitted body operations. Enqueue checks duplicate pending state, live
inputs, generation availability, OUT storage, and queue capacity in the existing observable order.
A dead input produces `ABORT` and enqueues nothing; duplicate pending or
queue/generation/resource failure produces `FAULT`. After input and generation checks, enqueue
advances the OUT allocation generation and clears previous OUT mediators before queue insertion;
a later queue failure does not roll back that invalidation. Successful insertion snapshots
mediators and live outer values and appends one bounded FIFO task.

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

Static rules reject unknown procedures, recursion, and every unlisted or `ro`-to-`rw` call chain.
Each invocation starts with fresh runtime values and, when needed, a reset procedure frame. A callee
fault propagates to its caller. Return drains required async work before closing the procedure
frame; fault paths also close the frame and cancel queued work. Exported procedures may be called
again after either outcome. Top-level return drains pending async work. No return rolls back
completed writes.

## 4. Backend obligations

Every backend, including the C23 reference emitter, must:

- turn each defined runtime fault into its RZA outcome before any C undefined behavior;
- preserve owner, home, allocation-generation, and extent checks and never revive a stale mediator;
- reject or fault on every view widening instead of extending the declared subrange;
- preserve observable operation, diagnostic, fault, abort, cancellation, and publication order;
- keep completed memory writes visible after a fault and never add transactional rollback;
- use fixed storage after initialization and add no hidden heap allocation;
- preserve value definitions, scopes, parallel edge copies, and async capture snapshots;
- leave public ABI 5 and public runtime layouts unchanged.

C initialization, C pointer arithmetic, optimizer behavior, and generated helper structure are not
additional language semantics. Unaffected valid programs must retain byte-identical generated C when
the emitter itself is unchanged.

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

Each entry names its required result class and current directed or independent evidence.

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
