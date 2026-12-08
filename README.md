# RZA

RZA is a low-level language and intermediate representation with explicit memory
lifetimes, checked memory access, and assembly-like control flow. Source files use the
`.rza` extension. The `rez3asm` compiler validates them and generates C23, leaving native
optimization and instruction selection to the C toolchain.

RZA is intended for small kernels that benefit from fixed memory budgets and defined fault
behavior. It is a tool for working explicitly with memory and control flow, not a high-level
application framework.

**Start here:** [Build and run](#build-and-run) · [Language guide](#language-guide) ·
[Examples and editors](#examples-and-editors) · [Embedding in C](#embedding-in-c) ·
[Build and verify](#build-and-verify).

## Requirements

Building from source requires [C3
0.8.5_1](https://github.com/c3lang/c3c/releases/tag/v0.8.5_1) with `c3c` in `PATH`, a C23
compiler (GCC, Clang, Zig, or MSVC on Windows), Bash, and standard command-line tools.
Running a packaged compiler does not require C3, but compiling its C23 output still requires
a C compiler. Rust is optional when building or using the compiler; the complete test suite
requires `rustc` for comparison programs and benchmark checks.

The commands below use a POSIX-compatible shell. CI also builds and tests the project on
Windows with Bash, Zig, and MSVC. Binary packaging supports Linux x86_64 and Windows x86_64.
The Windows binary uses the dynamic Microsoft C runtime
(`VCRUNTIME140.dll`) and `dbghelp.dll`; static CRT is not included.

## Build and run

Clone the repository and build the compiler:

```sh
git clone https://github.com/wtorso/rza.git
cd rza
bash build_compiler.sh
```

The build script writes `./build/bin/rez3asm` on POSIX and
`./build/bin/rez3asm.exe` on Windows. Compile and run the included standalone example:

```sh
mkdir -p build
./build/bin/rez3asm examples/hello.rza --emit-c -o build/hello.c
${CC:-cc} -std=c23 -O2 -pedantic -Wall -Wextra -Werror -I include/rza -I . \
  build/hello.c -o build/hello
./build/hello
```

On Windows with Zig, run `export CC="zig cc"` before these commands. Git Bash launches
`build/hello.exe` for `./build/hello`.

Expected output:

```text
41
```

To check a program without generating C, run:

```sh
./build/bin/rez3asm examples/hello.rza
```

A valid program produces no output and exits with status 0. Invalid input prints `VIOLATION`
diagnostics and exits with status 1. Command-line usage errors and file I/O failures exit
with status 2.

## Language guide

The [ownership and target contract](OWNERSHIP.md) defines the current memory, value, fault,
cascade, and backend invariants, together with their conformance evidence.

### Named values and memory

Programs use named runtime values as 64-bit bit containers rather than nominally typed variables.
Each instruction defines how those bits are interpreted, so different instructions can read the
same value with different integer interpretations. Memory is organized into cells and is never
addressed through a raw pointer in RZA code.

A destination name defines a value. Strict single assignment gives every source name one
definition in its procedure, including block parameters and cascade-local values. Redefinition or
shadowing in the same procedure is a static `VIOLATION`. Runtime values are procedure-local and
start from a fresh value environment on every call. The strict read-modify-write forms have
separate output and input names: `inc next, current`, `dec next, current`, `cinc next, current`,
and `cdec next, current`; one-operand read-modify-write syntax does not exist.

Control-flow joins declare their inputs as block parameters, and every edge supplies positional
block arguments explicitly:

```asm
comptime LIMIT:i64 = 4
mov acc, 0
mov index, 0
jmp loop(acc, index)

loop(current, i):
    add next, current, i
    inc following, i
    slt again, following, LIMIT
    brnz again, loop(next, following)

print next
ret
```

Plain labels without parameters remain valid; for zero-argument control flow, prefer `done:` and
`jmp done`. Labels are not procedure calls, and empty parentheses add no semantics. Every jump,
and the taken edge of `brz` or `brnz`, must supply exactly the declared number of arguments.
Arguments are checked by their consumers, not by nominal type equality between edges. There is
no name-based implicit mapping. Implicit fall-through, conditional or otherwise, cannot enter
a parameterized label; write an explicit `jmp` with its arguments instead. Edge copies have
parallel semantics: all arguments retain their pre-edge values, including swaps and cycles
between parameters.

Values defined inside a cascade are local to that cascade and cannot be referenced after `endc`.
Results leave through cells and mediators. Outer runtime values can be read where
region rules permit; async callbacks capture the required live values at enqueue.

The example compiled above reserves one eight-byte cell, reads and writes it through a
checked reference, and prints a value:

```asm
res  acc, field, 8
med  acc_m, acc, field

mov  zero, 0
store [acc_m + 0], zero
mov  answer, 41
load loaded, [acc_m + 0]
add  result, answer, loaded
store [acc_m + 0], result
print result
ret
```

The main memory and lifetime operations are:

- `field` is the root frame and lives for the whole program.
- `cav name, parent` creates a frame that owns a fixed-size memory arena.
- `res cell, frame, size` reserves a zero-initialized cell in a live frame.
- `med ref, cell, frame` creates a checked reference called a mediator. Generation checks
  prevent a stale mediator from referring to reused storage.
- `decay frame` invalidates the frame and all of its descendants. Later access through an
  affected mediator produces a runtime `FAULT`.
- `raise cell, ancestor` changes ownership only for static checking. It does not move memory
  or extend the lifetime of the original frame. The home frame must remain alive for access.
- `casc ... endc` checks all input mediators before executing a block. If an input is dead at
  runtime, the whole block is skipped with `ABORT`; its output is an 8-byte cell.
- `acasc ... endc` enqueues work in a bounded cooperative FIFO. `await` drains the queue and
  returns the number of successful tasks. This is not OS-thread parallelism or network
  asynchronous I/O.

RZA combines static validation with defined runtime outcomes. Statically detectable ownership
errors and constant out-of-bounds accesses produce `VIOLATION`. Dead mediators, dynamic
out-of-bounds accesses, invalid arithmetic, and exhausted runtime resources produce `FAULT`.
A cascade with a dead input skips its body with `ABORT`. These checks do not prove application
logic and do not cover raw pointers, offsets, or lifetimes manipulated by a C host.

The runtime uses fixed storage. After initialization it does not call `malloc`, `realloc`, or
`free`.

### Ordered integer comptime

A `comptime` declaration folds a pure integer expression during checking. The spelling is
`comptime NAME:TYPE = expression`, with no space before `:`:

```asm
comptime N:i64 = 40 + 2
comptime WRAPPED:u8 = 255 + 1
comptime FLAG:u8 = as<u8>(1 < 2)
mov answer, N
mov.u8 wrapped, WRAPPED
```

The supported declaration types are `i8`, `u8`, `i16`, `u16`, `i32`, `u32`, `i64`, and `u64`.
Declarations are ordered and can refer only to earlier comptime values. Forward references,
cycles, duplicate definitions, runtime-value references, memory access, procedure calls,
cascades, I/O, floating-point evaluation, and `crc32c` are rejected.

Comptime names also follow procedure scope. A procedure does not inherit top-level comptime
declarations; declare constants needed inside a procedure in that procedure.

Literals use the declaration type and must be representable in it. Expressions support prior
comptime names, parentheses, unary `+`, `-`, and `~`, arithmetic, bitwise operations, comparisons,
shifts, and explicit `as<T>` integer conversions. In addition to wrapping `+`, `-`, and `*`, the
checked spellings `c+`, `c-`, and `c*` produce a static `VIOLATION` on overflow. Division by zero,
overflowing division or remainder, and invalid shifts are also static violations. Arithmetic and
conversions retain the runtime wrapping, extension, and truncation rules. Comparisons produce
`i64` `0` or `1`; shift counts must be `i64` and use the runtime range checks. Other type
combinations require an explicit conversion rather than implicit coercion.

A comptime value folds to an immediate and is accepted only where an immediate of the same
semantic type is valid, including typed arithmetic, layout sizes, and view bounds. It is not a
runtime value: runtime-only operands reject it, and it receives no C local, runtime storage, or
async snapshot entry.

### RZIR and C23 lowering

RZIR is the compiler's shared semantic model for the parser, checker, C23 backend, execution
oracles, and LSP. It is not a second source language or a stable textual serialization. A value
has a program-unique `ValueId` and is `CONSTANT` or `RUNTIME`; blocks contain ordered parameters,
instructions, and explicit successor edges. Label parameters are the block-input mechanism, with
no hidden source-level phi insertion.

Internal C calls take `RzaContext *` first, followed by ordered `int64_t` values and by-value
`RezCellMed` snapshots, with an optional `int64_t *` result pointer last. Direct calls do not
dereference mediator snapshots at entry; each memory operation or probe retains its checked
dereference. Public library exports instead take ordered `int64_t` and by-value `RzaMediator`
parameters after the context pointer. `--emit-lib` supports mediator formals and validates their
public descriptor contracts before entering the procedure body. The backend emits a zero-initialized
`int64_t` local for each other live runtime `ValueId` and folds constants to immediates. Block
arguments lower to parallel copies with bounded temporaries when needed. Generated async state
captures only live outer runtime values in a compile-time-sized `values[N]` array.

Generated C uses `REZ3EXT_ABI` 6. The generated header describes the complete caller-owned context,
including fixed frame, arena, cell, mediator, view, queue, and async storage. Generated code
performs no heap allocation and implements bounds and lifetime checks, generation checks, checked
arithmetic, context-local async cancellation, diagnostics, and CRC behavior.

### Procedures and access contracts

Named values have procedure scope. Direct procedures can receive ordered 64-bit value parameters
and mediator parameters and return zero or one value. Calls name a previously declared procedure;
recursion and indirect calls are rejected. The grammar is:

```asm
proc convert(delta)(input_m: ro, result_m: rw):
    load input, [input_m + 0]
    add converted, input, delta
    ret converted

proc ring_push(value, med ring_m:rw:Ring):
    ret

call answer, convert(delta)
call convert(delta)
```

The first parenthesized list is one ordered list of value and mediator formals. A bare name declares
a value formal. `med input_m:ro` declares a raw read-only mediator formal;
`med entries_m:rw:Entry` declares a writable formal with nominal layout `Entry` and symbolic
element extent. Mediator names end in `_m`. The exact `med ` prefix distinguishes these formals from
legacy global entries, so `proc p(input_m:rw):` remains a global contract.

Generic bodies are checked once without substituting actual extents. Raw and typed formals support
loads, stores, probes, and views. Typed field resolution uses the formal's nominal layout. Unknown
symbolic parent extents do not make direct constant accesses or constant views static bounds errors;
a derived view's own constant extent still enables static access diagnostics.

The optional second list is the global-access contract suffix; its names refer to global mediators,
not mediator parameters. A suffix with no entries is written `proc name(value)():`. With no ordered
formals, `proc name:` is the uncontracted form and `proc pure():` declares an empty global contract.
A mediator formal makes its procedure contracted. Formal identity is the procedure and parameter
position. The same formal name may appear in different procedures, but shadowing a global mediator,
a suffix entry, another formal, or a local mediator or view is invalid.

For value formals, a call reads existing named runtime actuals positionally into independent value
snapshots before any callee instruction. Immediates and comptime expressions are not value actuals;
materialize them with `mov` first. Repeated actuals are allowed, and unused formals impose no result
obligation. Values and mediator formals share one 64-parameter limit; the 65th is a static
`VIOLATION`. Wrong arity, unknown or non-dominating value actuals, and invalid result definitions
are also static violations.

Each procedure has one terminal lexical `ret`. A void procedure uses `ret`; a value-returning
procedure uses `ret value`, with one existing named runtime value defined on every path to that
return. Immediates and comptime expressions require a named value here as well. Early or multiple
returns and instructions after the terminal return are rejected. Result arity follows this return
form. A caller may bind the result to a fresh destination or deliberately discard it with an unbound
call. Binding a void procedure's result is invalid; discarding a value result does not skip the
callee's return or cleanup.

On successful value return, RZA snapshots the result, closes the procedure frame and subtree, and
then publishes the snapshot to a requested destination. Calls and returns never drain async work.
A fault publishes no result, cancels only that context's queued work, closes the frame, and
propagates without rolling back completed writes. These rules also apply to discarded results.

The global contract suffix limits mediator access. `ro` permits reads, probes, views, and
cascade inputs; `rw` also permits stores. Access through an unlisted mediator and new mediator
declarations inside a contracted procedure are static violations. Local views inherit the source
capability. A global view is a separate mediator: listing its source does not list the view. A
contracted caller must expose every capability required by its callee and cannot escalate `ro` to
`rw`, including through a call chain. Contracts hold at most 64 global mediators independently of
the ordered-parameter limit and erase completely before C generation. Access diagnostics name the
procedure; call failures also name the direct callee.

### Integer operations

Without a type suffix, `add`, `sub`, `mul`, `inc`, and `dec` wrap modulo 2^64. Their checked
variants `cadd`, `csub`, `cmul`, `cinc`, and `cdec` instead produce `FAULT` on signed
overflow. Checked arithmetic does not enforce application rules such as a nonnegative quota;
those still need explicit validation. `shr` is an arithmetic right shift; `ushr` is a logical
right shift. Division by zero, overflowing signed division or remainder, and invalid shift
counts produce `FAULT`.

The `.i8`, `.u8`, `.i16`, `.u16`, `.i32`, `.u32`, `.i64`, and `.u64` suffixes select signed
or unsigned semantics for `mov`, `load`, `store`, `add`, `sub`, `mul`, `inc`, `dec`, `cadd`,
`csub`, `cmul`, `cinc`, `cdec`, `and`, `or`, `xor`, `div`, `mod`, `shl`, and `ushr`. Signed
types also support `shr` and `slt`; unsigned types support `ult`. The integer matrix contains
172 active operation/type spellings. Invalid operation/type pairs are rejected.
`loadb` and `storeb` are aliases only for `load.u8` and `store.u8`.

Typed operations read only the low 8, 16, 32, or 64 bits of their value operands. Signed
results sign-extend and unsigned results zero-extend into the 64-bit value container. Typed stores
write exactly that low-width bit pattern; 64-bit values use the full container. A layout field
requires the exact matching load/store type. Raw cells retain byte offsets; typed cells use
element indices. Fields have alignment 2 for 16-bit, 4 for 32-bit, and 8 for 64-bit types.
Raw multi-byte accesses may be unaligned and use defined byte copies (`memcpy` in the C23
output), never narrow pointer casts. Byte accesses use defined unsigned-char loads and
stores. Memory uses target byte order, not a portable wire format.

Wrapping arithmetic is modulo 256, 65536, 4294967296, or 2^64. Checked arithmetic faults
outside -128..127, -32768..32767, -2147483648..2147483647, or
-9223372036854775808..9223372036854775807 for signed operations, and 0..255, 0..65535,
0..4294967295, or 0..18446744073709551615 for unsigned operations. Signed division truncates
toward zero; zero divisors and signed minimum / -1 fault for both division and remainder.
Unsigned division and remainder fault only on zero. Shift counts are 0..7, 0..15, 0..31, or
0..63: `shl` discards high bits, signed `shr` fills the sign bit, and `ushr` fills zeroes.

Decimal literals use those same signed and unsigned ranges. Any leading minus on an unsigned
literal, including `-0`, is rejected. Typed hex ranges are `0x0`..`0xff`, `0x0`..`0xffff`,
`0x0`..`0xffffffff`, and `0x0`..`0xffffffffffffffff`; leading zeroes are allowed. Negative hex
is accepted only for typed i64 value immediates. Shift-count immediates use i64 parsing, including
negative hex, and negative counts become a runtime shift fault. `print` writes signed i64 output,
including for u64 values above INT64_MAX.

`crc32c DST, STATE, WORD` updates CRC32C over the eight little-endian bytes of `WORD`.
Initial and final XOR remain explicit. The runtime uses SSE4.2 when the CPU supports it and
otherwise produces the same result through a bitwise fallback.

### Floating-point values

`f32` and `f64` are IEEE binary32 and binary64 values stored in the same 64-bit value
containers. An f32 result occupies the low 32 bits and has zero upper bits; f64 uses all 64
bits. `print` writes signed i64 output, so it prints the container's bits rather than a
floating-point rendering.

Floating immediates are representation literals: exactly eight hexadecimal digits for f32 and
16 for f64, after `0x` or `0X`. Signs and decimal floating syntax are rejected. For example:

```asm
mov.f32 single, 0x3f800000
add.f32 sum, single, 0x40000000
cvt.f64.f32 wide, sum
bitcast.u64.f64 bits, wide
print bits
```

This prints `4613937818241073152`, the bits of `3.0` as a signed i64 container. Use raw stores
and integer loads when a byte-level representation is needed. Bitcopy operations preserve NaN
payloads exactly; after arithmetic or numeric conversion, only the is-NaN predicate is stable,
not the payload, sign, or quiet/signaling bit.

Both widths support `mov`, `load`, `store`, `add`, `sub`, `mul`, `div`, and ordered comparisons
`feq`, `fne`, `flt`, `fle`, `fgt`, and `fge`. `fne` is true for NaN; the other comparisons are
false for NaN operands. Arithmetic rounds to nearest-even at the declared result width, with
signed zero, infinities, and subnormals. Division by zero is non-trapping: it produces the IEEE
result rather than an integer division fault.

`cvt.DST.SRC` provides 32 integer/floating conversions and the two f32/f64 conversions. Integer
conversions use mathematical signed or unsigned values and nearest-even rounding. Conversion to
an integer truncates toward zero; NaN, infinity, and out-of-range results produce `FAULT` with
`invalid conversion`, before storing a result or publishing async OUT. The fault uses the
arithmetic-overflow result code in host ABI 6.

Eight equal-width `bitcast.DST.SRC` forms connect f32 with i32/u32 and f64 with i64/u64 in both
directions. Other pairs, same-type `cvt`, integer-to-integer `cvt`, f16/bf16, floating remainder,
and an FMA opcode are not part of the language.

Float fields use alignment 4 for f32 and 8 for f64. All float memory accesses copy exactly four
or eight bytes with `memcpy`, including unaligned raw access and bounded views. Callbacks and
async snapshots retain the canonical container bits.

Floating C23 output requires `-fno-fast-math -ffp-contract=off -fexcess-precision=standard` on
GCC, Clang, and Zig, or `/fp:strict /fp:except-` on MSVC. The generated translation unit checks
the representation and disables contraction. It requires the default round-to-nearest environment
with masked exceptions and gradual underflow; RZA does not change the host FP environment. These
rules are limited to the compilers and targets listed in this document, not arbitrary C flags or
untested platforms.

### Bounded views

`view DST, SOURCE, OFFSET, LENGTH` creates a mediator for a subrange of an existing mediator
without allocating or copying cell data:

```asm
view payload_m, input_m, offset, length
loadb result, [payload_m + index]
```

Offsets and lengths are bytes for raw cells and elements for typed cells. Each operand can be
an i64 immediate or a named value. Negative constant operands and ranges outside a known parent
extent are `VIOLATION`; dynamic failures and dead sources are `FAULT`. A formal source has an
unknown symbolic parent extent, so creating a constant view does not require a concrete-parent
bound. An immediate length fixes the destination extent for static access checks even when the
offset or parent extent is dynamic. Dynamic lengths retain runtime bounds checks. Empty views,
including one at the end of a cell, are valid; nested views cannot widen their parent.

Views inherit owner, home, lifetime, and generation checks. Hosts use generated descriptors,
optionally narrowed with `rza_med_ro`. The runtime checks descriptor origin, arithmetic, and
metadata consistency but cannot validate arbitrary non-null C addresses or foreign object extents.
Async OUT cells reuse their fixed eight bytes on each enqueue and advance a per-allocation
generation, so stale mediators and views cannot observe a later publication as if it were
the old one. Create views at top level, in procedures, or inside synchronous cascades.
Block-local views are visible only within that cascade. Async cascade bodies do not construct
views; both cascade forms accept preconstructed views as inputs.

Async capture of a formal or formal-derived view gives its root formal a field-root requirement.
Every callsite must either prove that a concrete actual has field-owned owner and home or propagate
the requirement to the corresponding caller formal. Symbolic lineage alone is not concrete proof.
Tasks own complete mediator snapshots, identified by cascade, input position, and source mediator;
they never retain pointers to C formals or local views. Later OUT publication updates only concrete
global OUT mediators and their bounded views, never an earlier task snapshot.

### Typed layouts

Flat records describe field widths, alignment, and element counts:

```asm
layout Entry: key:i64, value:i64
res entries, field, Entry[2]
med entries_m, entries, field

mov index, 0
mov answer, 42
store [entries_m + index].key, answer
store [entries_m + index].value, answer
load result, [entries_m + 0].value
print result
ret
```

The value after `+` is an element index for a typed cell, not a byte offset. The compiler
calculates the record stride and field offsets from each type's width and alignment. For i64
fields, both `load`/`store` and typed `load.i64`/`store.i64` are valid. Every other typed
field requires its exactly matching load/store suffix, including `load.u64` and `store.u64` for
u64. Raw cells use byte offsets and have no field selector.

See [the ring buffer example](examples/ring_buffer.rza) for typed state, an array of records,
and fixed-capacity index arithmetic.

## Command-line interface

```text
rez3asm file.rza [--emit-c | --emit-lib] [-o file.c]
rez3asm --lsp
rez3asm --help
```

- With no output flag, the compiler performs validation only.
- `--emit-c` generates a standalone C program with `main`.
- `--emit-lib` generates a C library and public header for a C host; it requires `-o`.
- `-o` writes generated C and enables generation even without an emit flag. Library mode replaces
  a final `.c` with `.h`, or appends `.h`, for the paired header. Without `-o`, `--emit-c` writes
  generated C to standard output.
- `--lsp` starts the language server on standard input and output.
- Sole `--help` prints usage and exits 0; no arguments prints it to stderr and exits 2.

`build_compiler.sh` creates the compiler but does not install it into `PATH`; invoke it by
its path or use the installer below.

## Install and binary packages

### User-local installation

From a source checkout:

```sh
PREFIX="$HOME/.local" bash install.sh
export PATH="$HOME/.local/bin:$PATH"
```

`PREFIX` defaults to `/usr/local`; `DESTDIR` is available for staged installs. The installer
never invokes sudo. It copies the native compiler, both runtime headers, and the license.
When compiling generated C after installation, add `-I "$HOME/.local/include/rza"` to the C
compiler flags.

From an extracted binary package, avoid rebuilding with C3 by selecting its compiler
explicitly:

```sh
RZA_COMPILER=./rez3asm PREFIX="$HOME/.local" bash install.sh
```

### Binary archives

Build and verify an archive from a clean source checkout:

```sh
bash release/verify.sh
tar -xzf build/release-verify/first/rza-linux-x86_64.tar.gz
cd rza-linux-x86_64
./rez3asm --help
```

Use `rza-windows-x86_64.tar.gz` on Windows. The archive contains the native compiler, runtime
headers, source, tests, benchmarks, and examples. The quickstart above also works from the
extracted directory. `RELEASE.txt` records the full source commit, target, C3 version, and
`RZA_DIRTY=0`. Release checks require byte-identical archives from repeated builds and independent
checkout paths. `release/verify.sh` prints the archive checksum; checksums verify integrity and
are not a signature.

## Generated programs on Linux ARM64 and RV64

The `rez3asm` executable remains an x86_64 host compiler. Its C23 output can be cross-compiled
for little-endian Linux AArch64 and RV64; the C3 compiler itself is not ported to those
architectures. The RZA CLI has no public target-selection option.

The validated configuration is:

- Zig 0.17.1 with Clang 22.1.8 as the cross-compiler.
- `aarch64-linux-musl`: little-endian LP64, static musl, no external sysroot, launched with
  `/usr/bin/qemu-aarch64-static` and no `-L` prefix.
- `riscv64-linux-musl`: little-endian LP64D, static musl, no external sysroot, launched with
  `/usr/bin/qemu-riscv64-static` and no `-L` prefix.
- QEMU 11.1.3 and `readelf` for execution and architecture checks.

For example, starting from the same `build/hello.c`:

```sh
zig cc -target aarch64-linux-musl -std=c23 -O2 -static \
  -pedantic -Wall -Wextra -Werror -I include/rza -I . \
  build/hello.c -o build/hello-arm64
qemu-aarch64-static build/hello-arm64

zig cc -target riscv64-linux-musl -std=c23 -O2 -static \
  -pedantic -Wall -Wextra -Werror -I include/rza -I . \
  build/hello.c -o build/hello-rv64
qemu-riscv64-static build/hello-rv64
```

Both programs print `41`. On non-x86 targets, SSE4.2 and other x86-only paths are compiled
out; CRC32C uses the portable fallback with independently known vectors. No ARM CRC
acceleration is claimed.

The internal test runner also supports a paired architecture and launcher setting:

```sh
CC="zig cc -target aarch64-linux-musl -static" \
RZA_TARGET_ARCH=aarch64 \
RZA_TARGET_LAUNCHER=qemu-aarch64-static \
RZA_TARGET_LOG="$PWD/build/target-aarch64.exec.log" \
RZA_TARGET_EXPECTED_PASS=228 \
bash run_tests.sh
```

For RV64, use `riscv64`, `riscv64-linux-musl`, `qemu-riscv64-static`, and a separate log path.
Every target executable is checked centrally for ELF64, little-endian, and the required
machine ID before QEMU execution. Missing settings or tools are an infrastructure failure,
never a fallback to host execution.

The target semantic gate is `PASS=228` on each architecture. CI reports the execution-log line
count for diagnostics; it includes mutation and shrink attempts and is not a semantic test count.
Coverage includes six numeric differential oracles, each with 64 valid and 64 fault programs, plus
directed standalone, separately compiled library, context, explicit-drain, mediator-contract,
fault, async, and exhaustion checks. C3/compiler internals, LSP, static diagnostics, deterministic
artifacts, release/package checks, native Rust comparisons, and timing are host-only or separate
native gates; they are not counted as ARM/RV64 execution evidence.

These results cover cross-build and QEMU user-mode validation only. They do not cover real
hardware, big-endian targets, other libc implementations or ABIs, ARM32, RV32, or cross-target
ASan/UBSan, and do not establish performance. Binary archives contain only the x86_64
host compiler; no ARM/RV64 compiler assets are created.

## Embedding in C

Generate a library and link it with the included host:

```sh
./build/bin/rez3asm examples/shop.rza --emit-lib -o build/shop.c
${CC:-cc} -std=c23 -O2 -pedantic -Wall -Wextra -Werror -I include/rza -I . \
  build/shop.c examples/shop_host.c -o build/shop_host
./build/shop_host
```

The command writes `build/shop.c` and `build/shop.h`. Generated C includes `shop.h` by basename;
the host includes `build/shop.h`, never the generated C. Compile the generated C and host as
separate translation units against the same ABI 6 headers. The header contains the source hash,
a path-independent include guard, complete generated context/types, and the public declarations.
Both files are generated before replacement and staged in sibling temporary files with backups
and best-effort rollback. The pair is not cross-file, crash, or concurrent-reader atomic.
Validation or generation errors touch neither output.

### Context lifecycle and drains

The caller owns each complete `RzaContext` and calls `rza_context_init(&ctx)` exactly once before
use. An initialized context must remain at its address; do not copy or move it. All mutable program,
runtime, diagnostic, and queue state belongs to that context. There is no generated default context,
mutable file-scope program state, or host API that selects an implicit context. Independent contexts
may be used independently, but one context is not reentrant or thread-safe.

Initialization produces `READY`. `rza_boot(ctx)` accepts only `READY`: success produces `BOOTED`,
and an ordinary boot fault produces `BOOT_FAILED`. A repeated boot is an `ENTRY_STATE` fault;
reset is required after `BOOT_FAILED`. Exported procedures and `rza_await` require idle `BOOTED`.
An ordinary export fault leaves the context `BOOTED`, so another export may be attempted. Reentry
from a diagnostic callback returns `RZA_FAULT_ENTRY_STATE` without recursive diagnostics; a nested
await also reports zero completed tasks.

Drains occur only at an RZA `await`, an explicit host `rza_await(ctx)`, and standalone finalization
after a successful top-level return. Boot, exported procedures, calls, returns, and library
finalization never drain implicitly. A successful value return snapshots the value, closes the
procedure frame, then publishes it without an intervening drain. A null result pointer discards
the value; every non-OK result leaves a supplied result destination unchanged.

`rza_context_reset(ctx)` accepts an idle initialized context in `READY`, `BOOTED`, or
`BOOT_FAILED`. It cancels queued work, clears program state, advances the epoch, and returns to
`READY`, while preserving the diagnostic handler, CRC feature cache, and generation counters.
Previously obtained descriptors become stale. Active reset reentry returns `ENTRY_STATE` before
changing state.

If the epoch cannot advance, reset clears the program and enters terminal `EXHAUSTED`, returning
`RZA_FAULT_CONTEXT_EXHAUSTED`. The terminal transition emits one diagnostic; later boot, export,
reset, and await attempts return the same fault without more diagnostics, and await completes zero
tasks. Frame and async-output generation counters do not wrap. Frame-entry exhaustion preserves
its target frame. Decay is non-failing: it writes a tombstone and clears arena access without
incrementing the generation counter or replacing an existing fault.

### Mediators and the host trust boundary

Generated `rza_med_*` accessors return an 88-byte, eight-byte-aligned `RzaMediator` by value. Its
fields are `context` at offset 0, a 56-byte `RezCellMed snapshot` at offset 8, `epoch` at 64,
`export_id` at 72, `layout_id` at 76, `capability` at 80, and `reserved` at 84. Export IDs are
nonzero and source-ordered. Layout ID zero denotes a raw cell; a typed layout uses its one-based
layout index. Capabilities are `RZA_MEDIATOR_RO == 1` and `RZA_MEDIATOR_RW == 2`; reserved is zero.
`rza_med_ro` is a pure narrowing operation and does not validate or otherwise change a descriptor.
The pure `rza_rez3ext_abi()` query returns 6.

Accessors and `rza_deref_cell(ctx, mediator)` operate only in idle `READY`, `BOOTED`, or
`BOOT_FAILED`; exhausted or active contexts return zero descriptors or `NULL`. Accessors snapshot
current state but never issue a mediator lazily. Dereference validates context, epoch, immutable
origin, layout, capability, reserved metadata, context-owned frame/allocation pointers, raw
metadata, and current liveness before returning a cell pointer. Mediator-formal exports validate
source-ordered descriptor contracts before frame or body side effects; a violation returns
`RZA_FAULT_MEDIATOR_CONTRACT` with line zero. `rza_arena_alloc` additionally requires `BOOTED` and
a frame owned by that context.

Descriptor checks do not make arbitrary host C safe. Raw snapshot pointers, addresses, actual
object extents, result destinations, and host-managed lifetimes remain trusted host input. RZA
cannot validate every nonnull C address or foreign object. Use generated accessors rather than
manufacturing descriptors or accessing internal snapshots directly.

Standalone programs print diagnostics and exit 1 on `FAULT`. A library returns the first fault
without exiting or printing by default; `rza_set_diagnostic_handler(ctx, handler, user)` installs
a context-local handler that survives reset. Execution faults cancel only that context's remaining
queue and pending flags. Completed writes remain, cancelled OUT cells are not published, and there
is no transactional rollback.

The shop host boots its context and explicitly awaits once. Its output matches
`examples/shop.expected` and ends with `DEAD` because the final `probe` observes the decayed cart
frame.

## Examples and editors

- [hello](examples/hello.rza): the smallest runnable program.
- [ring_buffer](examples/ring_buffer.rza): a bounded FIFO with typed state and full/empty
  rejection, including wraparound.
- [shop](examples/shop.rza): state transitions and embedding in a C host.

Each example has an adjacent `.expected` file where its output is applicable. The
[VS Code extension](https://github.com/wtorso/rza-vscode) provides syntax highlighting,
diagnostics, hover, definitions, references, and context-aware completion through the real
language server. Rename supports named values, comptime declarations, block parameters, layouts,
fields, frames, cells, mediators, and procedures, uses versioned edits, and is returned only when
the renamed program passes the checker. Since
each `.rza` file is a self-contained program, navigation and rename stay within the current
document; labels are not included. Lightweight support for
[Emacs](editors/emacs) and [Vim](editors/vim) is included in this repository.
[Neovim](https://github.com/wtorso/rza-nvim) adds optional LSP integration through the same
compiler. See [editor support](editors/README.md) for installation and ownership details.

## Benchmarks

On Linux, with `rustc` and `objdump` installed, run:

```sh
bash bench/run.sh
```

The benchmarks compare CRC32C, hash-table, ring-buffer, parser, and protocol workloads in RZA,
C, and Rust, with additional RZA-only call and async dispatch measurements. Compile and
runtime costs are recorded separately, and disassembly is saved. See
[the benchmark guide](bench/README.md) for toolchain selection, output files, and measurement
limits. Results apply only to the recorded machine, toolchain, and workload; they do not
establish a universal advantage over C or Rust.

## Current limits

- Flat integer and f32/f64 records and fixed-size arrays are supported. Nested and packed layouts,
  unions, bitfields, and a portable wire ABI are not implemented.
- Floating point is limited to strict f32/f64. There are no f16/bf16 types, decimal floating
  literals, floating remainder, FMA opcode, floating formatter, or separate FP value storage.
- There are no OS threads, garbage collection, recursion, physical memory moves, transactional
  rollback, or general-purpose networking primitives.
- RZA has no general SIMD or intrinsic interface and no native optimizing backend. The fixed
  `crc32c` opcode uses runtime feature detection and has a portable fallback. The selected C23
  compiler performs other target-specific code generation.
- Fixed budgets make resource limits explicit; they do not resize automatically.
- The checker does not prove application logic correct or sanitize host C.

## Build and verify

Build and run the complete suite:

```sh
bash build_compiler.sh
bash run_tests.sh
```

Expected `all` results are `PASS=359 FAIL=0` on POSIX and Windows MSVC, and `PASS=358 FAIL=0`
on Windows Zig. The corresponding `core` totals are 351 and 350; `all` includes eight oracle rows.
Benchmark correctness checks require `rustc` and run on POSIX and Windows MSVC.
Windows Zig does not run the benchmark correctness checks because Rust static-library linking
conflicts with Zig compiler-rt weak symbols; do not mask it with `FORCE:MULTIPLE`.
The full timing script `bench/run.sh` remains Linux-only; MSVC runs correctness and timer tests.

Other supported compiler selections are:

```sh
CC=clang bash run_tests.sh
CC="zig cc" RUST_CC=clang bash run_tests.sh
CC=cl bash run_tests.sh
```

`CC=cl` selects Microsoft `cl.exe` and requires Git Bash inside the x64 Native Tools
environment for Visual Studio 2022 with a Windows SDK. `cc.sh` supplies `/std:clatest`, `/W4`,
`/WX`, and `/TC`; `clang-cl` is a different frontend and is not a substitute for this check.
MSVC does not provide GCC-compatible UBSan, so sanitizer coverage remains with GCC, Clang,
and Zig. Windows Zig supports UBSan and packaging checks.

`RUST_CC` selects the linker for Rust static libraries; it does not replace the C compiler
used for generated RZA code. CI runs Linux GCC/Clang/Zig, Windows Zig, Windows MSVC `cl.exe`,
Linux AArch64/RV64 QEMU target jobs, and VS Code unit, packaging, Extension Host, and
production-dependency checks. Linux Clang additionally runs the full suite with ASan and
UBSan. Linux GCC and both Windows compilers also verify reproducible packages and staged
installation. The Release workflow runs manually and uploads verified archives.

## Repository layout

- `src/rez3asm.c3`: command-line entry point.
- `src/compiler/`: language model, numeric parsing, layouts, checker, and C23 emitter.
- `src/lsp/`: language server, navigation, completion, and references.
- `src/memory_guard.c3`, `src/scratch_memory.c3`: bounded compiler memory helpers.
- `include/rza/`: public fixed-storage C23 runtime headers.
- `build/bin/`: ignored native compiler output.
- `install.sh`: native compiler/header installation with `PREFIX` and `DESTDIR`.
- `release/`: reproducible packaging and smoke checks.
- `examples/`: focused runnable examples and expected output.
- `tests/`: support, unit, integration, oracles, fixtures, host drivers, and reference checks;
  see the [test suite guide](tests/README.md).
- `bench/`: comparable workloads, timing, and disassembly checks.
- `editors/`: local Emacs/Vim support, pinned Neovim and VS Code submodules, and the
  [editor support guide](editors/README.md).

## License

RZA is available under the [MIT License](LICENSE).
