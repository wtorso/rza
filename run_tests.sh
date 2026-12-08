#!/usr/bin/env bash
# run_tests.sh — full REZ3-ASM run: build the transpiler (C3), translate,
# compile C23 with compiler-specific warnings/sanitizers, execute and compare exit/stdout,
# run negative tests, LSP, and fuzz. Exit 0 only when everything passes.
set -o nounset
cd "$(dirname "$0")"
. ./cc.sh

# C23 compiler for generated code
if [ -z "${CC:-}" ]; then
    if   command -v gcc   >/dev/null 2>&1; then CC="gcc"
    elif command -v zig   >/dev/null 2>&1; then CC="zig cc"
    elif command -v clang >/dev/null 2>&1; then CC="clang"
    else echo "FATAL: no C compiler (gcc | zig | clang)" >&2; exit 2; fi
fi
rza_cc_init sanitize include/rza . || exit 2
BUILD=".test-build-$$"
rm --recursive --force "$BUILD"
mkdir --parents "$BUILD"
trap 'rm --recursive --force "$BUILD"' EXIT

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1 -- $2"; }
ok_host() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY $1"
    else
        ok "$1"
    fi
}

run_style() {
    if ! "$BUILD/rza_tests.exe" line-style >"$BUILD/style.out" 2>&1; then
        bad style "lines longer than 100"
        cat "$BUILD/style.out"
        return
    fi
    ok_host style
}

require_c3c() {
    if command -v c3c >/dev/null 2>&1; then return; fi
    if [ -n "${LOCALAPPDATA:-}" ] && [ -x "$LOCALAPPDATA/c3/c3c.exe" ]; then return; fi
    echo "FATAL: no c3c" >&2
    exit 2
}

build_test_runner() {
    local c3c_bin="c3c"
    if ! command -v "$c3c_bin" >/dev/null 2>&1; then
        c3c_bin="${LOCALAPPDATA:-}/c3/c3c.exe"
    fi
    if ! "$c3c_bin" compile tests/support/runner.c3 tests/support/harness.c3 \
            tests/support/function_length.c3 tests/support/source_style.c3 \
            tests/integration/deterministic_artifacts.c3 \
            tests/integration/tiny_budgets.c3 tests/integration/fuzz_smoke.c3 \
            tests/oracles/ownership/ownership_model.c3 \
            tests/oracles/ownership/ownership_fuzz.c3 \
            tests/oracles/context/context_model.c3 \
            tests/oracles/context/context_coverage.c3 \
            tests/oracles/context/context_fuzz.c3 \
            tests/oracles/execution/execution_oracle.c3 \
            tests/oracles/execution/execution_proc_oracle.c3 \
            tests/oracles/execution/execution_proc_model.c3 \
            tests/oracles/execution/execution_cascade_oracle.c3 \
            tests/oracles/execution/execution_cascade_model.c3 \
            tests/oracles/execution/execution_shrink.c3 \
            tests/oracles/execution/execution_coverage.c3 \
            tests/oracles/numeric8/numeric8_oracle.c3 \
            tests/oracles/numeric8/numeric8_reference.c3 \
            tests/oracles/numeric8/numeric8_coverage.c3 \
            tests/oracles/numeric16/numeric16_oracle.c3 \
            tests/oracles/numeric16/numeric16_reference.c3 \
            tests/oracles/numeric16/numeric16_coverage.c3 \
            tests/oracles/numeric32/numeric32_oracle.c3 \
            tests/oracles/numeric32/numeric32_reference.c3 \
            tests/oracles/numeric32/numeric32_coverage.c3 \
            tests/oracles/numeric64/numeric64_oracle.c3 \
            tests/oracles/numeric64/numeric64_reference.c3 \
            tests/oracles/numeric64/numeric64_coverage.c3 \
            tests/oracles/float/float_bigint.c3 \
            tests/oracles/float/float_reference.c3 \
            tests/oracles/float/float_coverage.c3 \
            tests/oracles/float32/float32_oracle.c3 \
            tests/oracles/float64/float64_oracle.c3 \
            tests/integration/lsp/lsp_client.c3 \
            tests/integration/faults/fault_scenarios.c3 \
            tests/integration/faults/fault_smoke.c3 \
            tests/integration/contracts/proc_contracts.c3 \
            tests/integration/contracts/contract_model.c3 \
            tests/integration/contracts/contract_fuzz.c3 \
            tests/integration/procedures/procedure_calls.c3 \
            tests/integration/procedures/procedure_call_model.c3 \
            tests/integration/procedures/mediator_call_model.c3 \
            tests/integration/procedures/mediator_call_fuzz.c3 \
            tests/integration/procedures/procedure_call_fuzz.c3 \
            tests/integration/lsp/lsp_smoke.c3 \
            tests/integration/lsp/lsp_navigation_smoke.c3 \
            tests/integration/lsp/lsp_completion_smoke.c3 \
            tests/integration/lsp/lsp_references_smoke.c3 \
            tests/integration/lsp/lsp_memory_posix.c3 \
            tests/integration/lsp/lsp_memory_win32.c3 -o "$BUILD/rza_tests" \
            >"$BUILD/function_style.out" 2>&1; then
        echo "FATAL: C3 test runner build failed" >&2
        cat "$BUILD/function_style.out" >&2
        exit 2
    fi
    if [ -f "$BUILD/rza_tests" ] &&
            [ ! "$BUILD/rza_tests" -ef "$BUILD/rza_tests.exe" ]; then
        if ! mv --force "$BUILD/rza_tests" "$BUILD/rza_tests.exe"; then
            bad function_style "cannot normalize C3 test runner"
            return
        fi
    fi
}

run_function_style() {
    build_test_runner
    if ! "$BUILD/rza_tests.exe" function-style >>"$BUILD/function_style.out" 2>&1; then
        bad function_style "function length or scanner error"
        cat "$BUILD/function_style.out"
        return
    fi
    ok_host function_style
}

TEST_GROUP=${RZA_TEST_GROUP:-all}
case "$TEST_GROUP" in
    all|core|oracles|execution|integers|floats) ;;
    numeric8|numeric16|numeric32|numeric64|float32|float64) ;;
    *) echo "FATAL: unsupported RZA_TEST_GROUP: $TEST_GROUP" >&2; exit 2 ;;
esac
if [ -n "${RZA_TARGET_ARCH:-}" ] && [ "$TEST_GROUP" != all ]; then
    echo "FATAL: target suites require RZA_TEST_GROUP=all" >&2
    exit 2
fi
require_c3c
case "$TEST_GROUP" in
    all|core)
        run_function_style
        run_style
        ;;
    *) build_test_runner ;;
esac

echo "== build rez3asm (c3c) =="
if ! bash build_compiler.sh; then
    echo "FATAL: compiler build failed; refusing stale binary" >&2
    exit 2
fi
if [ -z "${RZA_COMPILER:-}" ]; then
    RZA_COMPILER="./build/bin/rez3asm"
    if [ "${OS:-}" = "Windows_NT" ]; then RZA_COMPILER="./build/bin/rez3asm.exe"; fi
fi
TR="$RZA_COMPILER"

compare_text() {
    local expected=$1 actual=$2
    tr --delete '\r' <"$expected" >"$BUILD/expected.lf"
    diff --unified "$BUILD/expected.lf" "$actual"
}

# Valid program: translates and compiles without warnings,
# and stdout matches adjacent $dir/$1.expected
run_good() {
    local t=$1
    local dir=${DIR:-tests/fixtures/core}
    if ! $TR "$dir/$t.rza" --emit-c -o "$BUILD/$t.c" \
            2>"$BUILD/$t.trerr"; then
        bad "$t" "transpile failed (want exit 0)"; cat "$BUILD/$t.trerr"
        return
    fi
    if ! rza_cc "$BUILD/$t.c" -o "$BUILD/$t.exe" \
            2>"$BUILD/$t.ccerr"; then
        bad "$t" "compile failed"; cat "$BUILD/$t.ccerr"
        return
    fi
    if [ -s "$BUILD/$t.ccerr" ]; then
        bad "$t" "compiler warnings (want zero)"; cat "$BUILD/$t.ccerr"
        return
    fi
    if ! rza_run "$BUILD/$t.exe" >"$BUILD/$t.out" 2>"$BUILD/$t.runerr"; then
        bad "$t" "runtime failed (want exit 0)"; cat "$BUILD/$t.runerr"
        return
    fi
    tr --delete '\r' <"$BUILD/$t.out" >"$BUILD/$t.out.lf"
    if ! compare_text "$dir/$t.expected" "$BUILD/$t.out.lf" >/dev/null 2>&1; then
        bad "$t" "stdout mismatch"
        compare_text "$dir/$t.expected" "$BUILD/$t.out.lf"
        return
    fi
    ok "$t"
}

# Runtime fault: $2 is a diagnostic substring; with $3=exact, compare full stderr.
run_dead() {
    local t=${1:-dead_link}
    local want=${2:-FAULT}
    local exact=${3:-}
    local dir=${DIR:-tests/fixtures/core}
    if ! $TR "$dir/$t.rza" --emit-c -o "$BUILD/$t.c" \
            2>"$BUILD/$t.trerr"; then
        bad "$t" "transpile failed (want exit 0: runtime-fault is legal)"
        cat "$BUILD/$t.trerr"
        return
    fi
    if ! rza_cc "$BUILD/$t.c" -o "$BUILD/$t.exe" \
            2>"$BUILD/$t.ccerr"; then
        bad "$t" "compile failed"; cat "$BUILD/$t.ccerr"
        return
    fi
    if [ -s "$BUILD/$t.ccerr" ]; then
        bad "$t" "compiler warnings (want zero)"; cat "$BUILD/$t.ccerr"
        return
    fi
    rza_run "$BUILD/$t.exe" >"$BUILD/$t.out" 2>"$BUILD/$t.runerr"
    local status=$?
    if [ "$status" -eq 0 ]; then
        bad "$t" "exited 0 (want runtime fault)"
        return
    fi
    if [ "$exact" = exact ] && [ "$status" -ne 1 ]; then
        bad "$t" "exit $status (want 1)"
        return
    fi
    if [ -f "$dir/$t.expected" ]; then
        tr --delete '\r' <"$BUILD/$t.out" >"$BUILD/$t.out.lf"
        if ! compare_text "$dir/$t.expected" "$BUILD/$t.out.lf" >/dev/null 2>&1; then
            bad "$t" "stdout mismatch before fault"
            compare_text "$dir/$t.expected" "$BUILD/$t.out.lf"
            return
        fi
    elif [ "$exact" = exact ] && [ -s "$BUILD/$t.out" ]; then
        bad "$t" "stdout before fault (want empty)"; cat "$BUILD/$t.out"
        return
    fi
    if [ "$exact" = exact ]; then
        printf '%s\n' "$want" >"$BUILD/$t.stderr.expected"
        tr --delete '\r' <"$BUILD/$t.runerr" >"$BUILD/$t.runerr.lf"
        if ! compare_text "$BUILD/$t.stderr.expected" "$BUILD/$t.runerr.lf" \
                >/dev/null 2>&1; then
            bad "$t" "stderr mismatch"
            compare_text "$BUILD/$t.stderr.expected" "$BUILD/$t.runerr.lf"
            return
        fi
    elif ! grep --quiet "$want" "$BUILD/$t.runerr"; then
        bad "$t" "missing diagnostic: $want"; cat "$BUILD/$t.runerr"
        return
    fi
    ok "$t"
}

run_abort() {
    local t=$1 want=$2
    local dir=${DIR:-tests/fixtures/core}
    if ! $TR "$dir/$t.rza" --emit-c -o "$BUILD/$t.c" \
            2>"$BUILD/$t.trerr"; then
        bad "$t" "transpile failed"; cat "$BUILD/$t.trerr"
        return
    fi
    if ! rza_cc "$BUILD/$t.c" -o "$BUILD/$t.exe" \
            2>"$BUILD/$t.ccerr"; then
        bad "$t" "compile failed"; cat "$BUILD/$t.ccerr"
        return
    fi
    if [ -s "$BUILD/$t.ccerr" ]; then
        bad "$t" "compiler warnings"; cat "$BUILD/$t.ccerr"
        return
    fi
    if ! rza_run "$BUILD/$t.exe" >"$BUILD/$t.out" 2>"$BUILD/$t.runerr"; then
        bad "$t" "runtime failed (want exit 0 with abort)"; cat "$BUILD/$t.runerr"
        return
    fi
    tr --delete '\r' <"$BUILD/$t.out" >"$BUILD/$t.out.lf"
    if ! compare_text "$dir/$t.expected" "$BUILD/$t.out.lf" >/dev/null 2>&1; then
        bad "$t" "stdout mismatch"
        compare_text "$dir/$t.expected" "$BUILD/$t.out.lf"
        return
    fi
    if ! grep --quiet "$want" "$BUILD/$t.runerr"; then
        bad "$t" "missing abort diagnostic"; cat "$BUILD/$t.runerr"
        return
    fi
    ok "$t"
}

# Invalid program: exit 1, stderr contains [$2]; optional $3 is a complete golden file
run_viol() {
    local t=$1 rule=$2 expected=${3:-} status
    local dir=${DIR:-tests/fixtures/diagnostics}
    $TR "$dir/$t.rza" >"$BUILD/$t.out" 2>"$BUILD/$t.err"
    status=$?
    if [ "$status" -ne 1 ]; then
        bad "$t" "transpiler exit $status (want exit 1)"
        cat "$BUILD/$t.err"
        return
    fi
    if ! grep --quiet "\[$rule\]" "$BUILD/$t.err"; then
        bad "$t" "no [$rule] in stderr"; cat "$BUILD/$t.err"
        return
    fi
    if [ -n "$expected" ]; then
        tr --delete '\r' <"$BUILD/$t.err" >"$BUILD/$t.err.lf"
        if ! compare_text "$expected" "$BUILD/$t.err.lf" >/dev/null 2>&1; then
            bad "$t" "stderr mismatch"
            compare_text "$expected" "$BUILD/$t.err.lf"
            return
        fi
    fi
    ok_host "$t"
}

run_viol_contract() {
    local pass_before=$PASS fail_before=$FAIL previous_tr=$TR
    printf '%s\n' '#!/usr/bin/env bash' \
        'echo "VIOLATION line 1 [STRUCT]: fake" >&2' 'exit 2' \
        >"$BUILD/fake-compiler"
    chmod +x "$BUILD/fake-compiler"
    printf '%s\n' 'VIOLATION line 1 [STRUCT]: fake' >"$BUILD/fake.expected"
    TR="$BUILD/fake-compiler" run_viol fake_contract STRUCT "$BUILD/fake.expected" \
        >"$BUILD/fake-contract.log" 2>&1
    TR=$previous_tr
    if [ "$PASS" -ne "$pass_before" ]; then
        PASS=$pass_before
        bad run_viol_contract "accepted compiler exit 2"
        return
    fi
    if [ "$FAIL" -ne $((fail_before + 1)) ]; then
        bad run_viol_contract "did not reject compiler exit 2"
        return
    fi
    FAIL=$fail_before
    ok_host run_viol_contract
}

run_cli_contract() {
    local status
    "$TR" --help >"$BUILD/cli_help.out" 2>"$BUILD/cli_help.err"
    status=$?
    if [ "$status" -ne 0 ] || ! compare_text tests/fixtures/core/cli_help.expected \
            "$BUILD/cli_help.out" || [ -s "$BUILD/cli_help.err" ]; then
        bad cli_contract "--help must print exact help to stdout and exit 0"
        return
    fi
    "$TR" --version >"$BUILD/cli_version.out" 2>"$BUILD/cli_version.err"
    status=$?
    if [ "$status" -ne 2 ] || [ -s "$BUILD/cli_version.out" ]; then
        bad cli_contract "--version must be rejected as an unknown flag"
        return
    fi
    "$TR" >"$BUILD/cli_noargs.out" 2>"$BUILD/cli_noargs.err"
    status=$?
    if [ "$status" -ne 2 ] || [ -s "$BUILD/cli_noargs.out" ] || \
            ! compare_text tests/fixtures/core/cli_help.expected "$BUILD/cli_noargs.err"; then
        bad cli_contract "no arguments must print help to stderr and exit 2"
        return
    fi
    "$TR" --help tests/fixtures/core/fib.rza >"$BUILD/cli_mixed.out" 2>"$BUILD/cli_mixed.err"
    if [ "$?" -ne 2 ]; then
        bad cli_contract "--help with an input must be a usage error"
        return
    fi
    "$TR" tests/fixtures/core/fib.rza \
        tests/fixtures/core/counter.rza >"$BUILD/cli_two.out" 2>"$BUILD/cli_two.err"
    if [ "$?" -ne 2 ]; then
        bad cli_contract "want exit 2 for two input files"
        return
    fi
    ok_host cli_contract
}

run_c3() {
    local name=$1 command=$2
    if "$BUILD/rza_tests.exe" "$command"; then ok "$name"
    else bad "$name" "C3 scenario failed"; fi
}

run_lsp_smoke() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY lsp_smoke x86_64 language server"
    else
        run_c3 lsp_smoke lsp
    fi
}
run_fuzz() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY fuzz parser and checker"
    else
        run_c3 fuzz fuzz
    fi
}
run_ownership_fuzz() { run_c3 ownership_fuzz ownership; }
run_context_fuzz() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY context_fuzz independent lifecycle and interleaving model"
    else
        run_c3 context_fuzz context-fuzz
    fi
}
run_execution_oracle() { run_c3 execution_oracle oracle; }
run_numeric8_oracle() { run_c3 numeric8_oracle numeric8-oracle; }
run_numeric16_oracle() { run_c3 numeric16_oracle numeric16-oracle; }
run_numeric32_oracle() { run_c3 numeric32_oracle numeric32-oracle; }
run_numeric64_oracle() { run_c3 numeric64_oracle numeric64-oracle; }
run_float32_oracle() { run_c3 float32_oracle float32-oracle; }
run_float64_oracle() { run_c3 float64_oracle float64-oracle; }
run_fault_smoke() { run_c3 fault_smoke faults; }
run_proc_contracts() { run_c3 proc_contracts contracts; }
run_contract_fuzz() { run_c3 contract_fuzz contract-fuzz; }
run_procedure_calls() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY procedure_calls value and ordered mediator call integration"
    else
        run_c3 procedure_calls procedure-calls
    fi
}
run_procedure_fuzz() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY procedure_fuzz independent value call model"
    else
        run_c3 procedure_fuzz procedure-fuzz
    fi
}
run_mediator_fuzz() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY mediator_fuzz independent mediator call model"
    else
        run_c3 mediator_fuzz mediator-fuzz
    fi
}
run_deterministic_artifacts() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY deterministic_artifacts generated C text"
    else
        run_c3 deterministic_artifacts artifacts
    fi
}
run_tiny_budgets() { run_c3 tiny_budgets budgets; }

run_benchmark_sources() {
    if ! bash bench/check.sh "$BUILD/bench" >"$BUILD/bench.log" 2>&1; then
        bad benchmark_sources "workload outputs differ or build failed"
        cat "$BUILD/bench.log"
        return
    fi
    ok benchmark_sources
}

append_context_test_hook() {
    local generated=$1
    printf '%s\n' '' \
        'void rza_test_context_set_epoch(RzaContext *ctx, uint64_t value) {' \
        '    ctx->g_epoch = value;' \
        '}' \
        'uint64_t rza_test_context_epoch(RzaContext *ctx) { return ctx->g_epoch; }' \
        'void rza_test_context_set_generation(RzaContext *ctx, uint32_t value) {' \
        '    ctx->g_runtime.next_generation = value;' \
        '}' \
        'uint32_t rza_test_context_generation(RzaContext *ctx) {' \
        '    return ctx->g_runtime.next_generation;' \
        '}' \
        'void rza_test_context_set_crc(RzaContext *ctx, int32_t value) {' \
        '    ctx->g_runtime.crc32c_hw = value;' \
        '}' \
        'int32_t rza_test_context_crc(RzaContext *ctx) {' \
        '    return ctx->g_runtime.crc32c_hw;' \
        '}' \
        'uint32_t rza_test_context_out_generation(RzaContext *ctx) {' \
        '    return ctx->ac_out_gen_1;' \
        '}' \
        'int rza_test_context_queue_success(RzaContext *ctx) {' \
        '    return rez_async_enqueue(&ctx->g_async, ac_run_1, ctx,' \
        '        &ctx->ac_pending_1) ? 0 : 1;' \
        '}' \
        'int rza_test_context_queue_fault(RzaContext *ctx) {' \
        '    ctx->ac_state_2.meds[0] = rza_med_state_m(ctx).snapshot;' \
        '    return rez_async_enqueue(&ctx->g_async, ac_run_2, ctx,' \
        '        &ctx->ac_pending_2) ? 0 : 1;' \
        '}' \
        'bool rza_test_context_queue_clear(RzaContext *ctx) {' \
        '    return ctx->g_async.count == 0 && ctx->g_async.head == 0 &&' \
        '        !ctx->ac_pending_1 && !ctx->ac_pending_2;' \
        '}' >>"$generated"
}

append_async_fault_test_hook() {
    local generated=$1
    printf '%s\n' '' 'int rza_test_enqueue_three(RzaContext *ctx) {' \
        '    ctx->ac_state_1.meds[0] = rza_med_x_m(ctx).snapshot;' \
        '    ctx->ac_state_3.meds[0] = rza_med_x_m(ctx).snapshot;' \
        '    ctx->ac_state_4.meds[0] = rza_med_x_m(ctx).snapshot;' \
        '    ctx->c_P_bad_entryXbad_out = rez_cell_z(ctx->f_field, 8);' \
        '    ctx->c_P_later_entryXlater_out = rez_cell_z(ctx->f_field, 8);' \
        '    if (ctx->c_P_bad_entryXbad_out == NULL ||' \
        '            ctx->c_P_later_entryXlater_out == NULL) return 1;' \
        '    ctx->ac_out_gen_3++;' \
        '    ctx->ac_out_gen_4++;' \
        '    if (!rez_async_enqueue(&ctx->g_async, ac_run_1, ctx,' \
        '            &ctx->ac_pending_1)) return 2;' \
        '    if (!rez_async_enqueue(&ctx->g_async, ac_run_3, ctx,' \
        '            &ctx->ac_pending_3)) return 3;' \
        '    if (!rez_async_enqueue(&ctx->g_async, ac_run_4, ctx,' \
        '            &ctx->ac_pending_4)) return 4;' \
        '    return 0;' \
        '}' '' \
        'bool rza_test_async_fault_enqueue_clear(RzaContext *ctx) {' \
        '    return ctx->g_async.count == 0 && !ctx->ac_pending_1;' \
        '}' '' \
        'bool rza_test_async_fault_await_clear(RzaContext *ctx) {' \
        '    return ctx->g_async.count == 0 && !ctx->ac_pending_1 &&' \
        '        !ctx->ac_pending_3 && !ctx->ac_pending_4;' \
        '}' '' \
        'bool rza_test_async_fault_recovery_clear(RzaContext *ctx) {' \
        '    return !ctx->ac_pending_2;' \
        '}' '' \
        'void rza_test_async_fault_stale_pending_2(RzaContext *ctx) {' \
        '    ctx->ac_pending_2 = true;' \
        '}' >>"$generated"
}

append_value_test_hook() {
    local generated=$1
    printf '%s\n' '' 'bool rza_test_value_queue_clear(RzaContext *ctx) {' \
        '    return ctx->g_async.count == 0 && ctx->g_async.head == 0 &&' \
        '        !ctx->ac_pending_1 && !ctx->ac_pending_2 && !ctx->ac_pending_3;' \
        '}' '' \
        'void rza_test_value_stale_pending_2(RzaContext *ctx) {' \
        '    ctx->ac_pending_2 = true;' \
        '}' '' \
        'void rza_test_value_stale_head(RzaContext *ctx) {' \
        '    ctx->g_async.head = 1;' \
        '}' >>"$generated"
}

append_explicit_drain_test_hook() {
    local generated=$1
    printf '%s\n' '' \
        'uint32_t rza_test_explicit_queue_count(RzaContext *ctx) {' \
        '    return ctx->g_async.count;' \
        '}' '' \
        'uint32_t rza_test_explicit_activity(RzaContext *ctx) {' \
        '    return ctx->g_activity;' \
        '}' '' \
        'bool rza_test_explicit_queue_clear(RzaContext *ctx) {' \
        '    return ctx->g_async.count == 0 && ctx->g_async.head == 0 &&' \
        '        !ctx->ac_pending_1 && !ctx->ac_pending_2 &&' \
        '        !ctx->ac_pending_3 && !ctx->ac_pending_4 &&' \
        '        !ctx->ac_pending_5 && !ctx->ac_pending_6 &&' \
        '        !ctx->ac_pending_7 && !ctx->ac_pending_8 &&' \
        '        !ctx->ac_pending_9 && !ctx->ac_pending_10 &&' \
        '        !ctx->ac_pending_11 && !ctx->ac_pending_12;' \
        '}' '' \
        'static RzaResult rza_test_explicit_fifo_parent(void *opaque) {' \
        '    RzaContext *ctx = (RzaContext *)opaque;' \
        '    if (!rez_async_enqueue(&ctx->g_async, ac_run_12, ctx,' \
        '            &ctx->ac_pending_12)) return (RzaResult){ RZA_ABORT, 0 };' \
        '    return ac_run_9(ctx);' \
        '}' '' \
        'int rza_test_explicit_fifo(RzaContext *ctx) {' \
        '    if (ctx->g_async.count != 3) return 1;' \
        '    ctx->ac_state_12.meds[0] = rza_med_state_m(ctx).snapshot;' \
        '    ctx->c_P_thirdXfifo_three_out = rez_cell_z(ctx->f_field, 8);' \
        '    if (ctx->c_P_thirdXfifo_three_out == NULL) return 2;' \
        '    ctx->ac_out_gen_12++;' \
        '    uint32_t head = ctx->g_async.head;' \
        '    if (ctx->g_async.tasks[head].run != ac_run_9) return 3;' \
        '    ctx->g_async.tasks[head].run = rza_test_explicit_fifo_parent;' \
        '    return 0;' \
        '}' >>"$generated"
}

append_mediator_test_hook() {
    local generated=$1
    printf '%s\n' '' \
        'RezAsyncQueue rza_test_mediator_queue(RzaContext *ctx) {' \
        '    return ctx->g_async;' \
        '}' '' \
        'bool rza_test_mediator_queue_equal(' \
        '    RzaContext *ctx, const RezAsyncQueue *queue) {' \
        '    if (ctx->g_async.head != queue->head ||' \
        '            ctx->g_async.count != queue->count) return false;' \
        '    for (uint32_t i = 0; i < REZ_ASYNC_MAX; i++) {' \
        '        if (ctx->g_async.tasks[i].run != queue->tasks[i].run ||' \
        '                ctx->g_async.tasks[i].context != queue->tasks[i].context) {' \
        '            return false;' \
        '        }' \
        '    }' \
        '    return true;' \
        '}' '' \
        'bool rza_test_mediator_pending(RzaContext *ctx) {' \
        '    return ctx->ac_pending_1;' \
        '}' '' \
        'RezArena rza_test_mediator_field_arena(RzaContext *ctx) {' \
        '    return ctx->f_field->arena;' \
        '}' '' \
        'uint32_t rza_test_mediator_state(RzaContext *ctx) { return ctx->g_state; }' \
        'uint32_t rza_test_mediator_activity(RzaContext *ctx) {' \
        '    return ctx->g_activity;' \
        '}' '' \
        'void rza_test_mediator_set_generation(RzaContext *ctx, uint32_t value) {' \
        '    ctx->g_runtime.next_generation = value;' \
        '}' '' \
        'void rza_test_mediator_set_epoch(RzaContext *ctx, uint64_t value) {' \
        '    ctx->g_epoch = value;' \
        '}' >>"$generated"
}

append_exhaustion_test_hook() {
    local generated=$1
    printf '%s\n' '' \
        'void rza_test_exhaustion_set_epoch(RzaContext *ctx, uint64_t value) {' \
        '    ctx->g_epoch = value;' \
        '}' \
        'uint64_t rza_test_exhaustion_epoch(RzaContext *ctx) { return ctx->g_epoch; }' \
        'void rza_test_exhaustion_set_generation(RzaContext *ctx, uint32_t value) {' \
        '    ctx->g_runtime.next_generation = value;' \
        '}' \
        'uint32_t rza_test_exhaustion_generation(RzaContext *ctx) {' \
        '    return ctx->g_runtime.next_generation;' \
        '}' \
        'void rza_test_exhaustion_set_out_generation(' \
        '    RzaContext *ctx, uint32_t out, uint32_t value) {' \
        '    if (out == 0) ctx->ac_out_gen_2 = value;' \
        '    else ctx->ac_out_gen_3 = value;' \
        '}' \
        'uint32_t rza_test_exhaustion_out_generation(RzaContext *ctx, uint32_t out) {' \
        '    return out == 0 ? ctx->ac_out_gen_2 : ctx->ac_out_gen_3;' \
        '}' \
        'uint32_t rza_test_exhaustion_state(RzaContext *ctx) { return ctx->g_state; }' \
        'uint32_t rza_test_exhaustion_activity(RzaContext *ctx) {' \
        '    return ctx->g_activity;' \
        '}' \
        'RezAsyncQueue rza_test_exhaustion_queue(RzaContext *ctx) {' \
        '    return ctx->g_async;' \
        '}' \
        'bool rza_test_exhaustion_queue_equal(' \
        '    RzaContext *ctx, const RezAsyncQueue *queue) {' \
        '    if (ctx->g_async.head != queue->head ||' \
        '            ctx->g_async.count != queue->count) return false;' \
        '    for (uint32_t i = 0; i < REZ_ASYNC_MAX; i++) {' \
        '        if (ctx->g_async.tasks[i].run != queue->tasks[i].run ||' \
        '                ctx->g_async.tasks[i].context != queue->tasks[i].context) {' \
        '            return false;' \
        '        }' \
        '    }' \
        '    return true;' \
        '}' \
        'bool rza_test_exhaustion_pending(RzaContext *ctx, uint32_t out) {' \
        '    return out == 0 ? ctx->ac_pending_2 : ctx->ac_pending_3;' \
        '}' >>"$generated"
}

make_value_cleanup_mutant() {
    local kind=$1 output=$2
    awk -v kind="$kind" '
        /CHECK\(rza_test_value_queue_clear\(ctx\) &&/ {
            seen++
            if (seen == 2) {
                if (kind == "pending") {
                    print "    rza_test_value_stale_pending_2(ctx); " \
                        "CHECK(rza_test_value_queue_clear(ctx) && !rza_frame_fail(ctx)->alive);"
                } else {
                    print "    rza_test_value_stale_head(ctx); " \
                        "CHECK(rza_test_value_queue_clear(ctx) && !rza_frame_fail(ctx)->alive);"
                }
                next
            }
        }
        { print }
    ' tests/fixtures/library/lib_value.harness.c >"$output"
}

run_cleanup_oracle_mutants() {
    local base=$1 kind status
    if ! sed 's/CHECK(recovered/rza_test_async_fault_stale_pending_2(\&ctx); CHECK(recovered/' \
            tests/fixtures/library/lib_async_fault.harness.c >"$base/stale_pending.c" ||
            ! rza_cc "$base/lib_async_fault.lib.c" "$base/stale_pending.c" \
                -I "$base" -o "$base/stale_pending.exe"; then
        bad async_cancel_mutation "stale-pending mutation build failed"
        return 1
    fi
    rza_run "$base/stale_pending.exe" >"$base/stale_pending.out" 2>&1
    status=$?
    if [ "$status" -ne 54 ]; then
        bad async_cancel_mutation "stale recovery pending was not rejected at line 54: $status"
        return 1
    fi
    echo "RED async_stale_pending (predicate line 54)"
    if ! $TR tests/fixtures/library/lib_value.rza --emit-lib -o "$base/lib_value.lib.c" ||
            ! append_value_test_hook "$base/lib_value.lib.c"; then
        bad async_cancel_mutation "value cleanup mutation setup failed"
        return 1
    fi
    for kind in pending head; do
        if ! make_value_cleanup_mutant "$kind" "$base/value-$kind.c" ||
                ! rza_cc "$base/lib_value.lib.c" "$base/value-$kind.c" \
                    -I "$base" -o "$base/value-$kind.exe"; then
            bad async_cancel_mutation "value $kind mutation build failed"
            return 1
        fi
        rza_run "$base/value-$kind.exe" >"$base/value-$kind.out" 2>&1
        status=$?
        if [ "$status" -ne 106 ]; then
            bad async_cancel_mutation "value $kind was not rejected at line 106: $status"
            return 1
        fi
        echo "RED value_stale_$kind (predicate line 106)"
    done
}

run_async_mutants() {
    local base="$BUILD/async-mutants"
    mkdir --parents "$base"
    if ! $TR tests/fixtures/library/lib_async_fault.rza --emit-lib \
            -o "$base/lib_async_fault.lib.c" ||
            ! append_async_fault_test_hook "$base/lib_async_fault.lib.c" ||
            ! sed 's/rez_async_cancel(&ctx->g_async);/(void)\&ctx->g_async;/' \
                "$base/lib_async_fault.lib.c" >"$base/no_cancel.c" ||
            ! rza_cc "$base/no_cancel.c" \
                tests/fixtures/library/lib_async_fault.harness.c -I "$base" \
                -o "$base/no_cancel.exe"; then
        bad async_cancel_mutation "build failed"
        return
    fi
    if rza_run "$base/no_cancel.exe" >"$base/no_cancel.out" 2>&1; then
        bad async_cancel_mutation "host accepted execution without cancellation"
        return
    fi
    if ! run_cleanup_oracle_mutants "$base"; then return; fi
    ok async_cancel_mutation

    if ! $TR tests/fixtures/async/view_async_out_widen.rza --emit-c -o "$base/view.c" ||
            ! sed -e 's/ctx->voff_m_tail_m,/0,/' -e 's/ctx->vlen_m_tail_m,/8,/' \
                -e 's/ctx->vnext_off_m_tail_m,/0,/' -e 's/ctx->vnext_len_m_tail_m,/8,/' \
                "$base/view.c" >"$base/widened.c" ||
            ! rza_cc "$base/widened.c" -o "$base/widened.exe"; then
        bad async_view_mutation "build failed"
        return
    fi
    if ! rza_run "$base/widened.exe" >"$base/widened.out" 2>&1; then
        bad async_view_mutation "widened view still faults"
        return
    fi
    ok async_view_mutation

    if ! $TR tests/fixtures/async/async_out_reuse.rza --emit-c -o "$base/gen.c" ||
            ! sed 's/rza_context_init(&ctx);/rza_context_init(\&ctx);\
    ctx.ac_out_gen_1 = 4294967295;/' "$base/gen.c" >"$base/exhausted.c" ||
            ! rza_cc "$base/exhausted.c" -o "$base/exhausted.exe"; then
        bad async_generation_exhaustion "build failed"
        return
    fi
    if rza_run "$base/exhausted.exe" >"$base/exhausted.out" 2>"$base/exhausted.err"; then
        bad async_generation_exhaustion "generation wrap was accepted"
        return
    fi
    if ! grep --quiet "FAULT line 5: async output generation exhausted" \
            "$base/exhausted.err"; then
        bad async_generation_exhaustion "missing generation diagnostic"
        return
    fi
    ok async_generation_exhaustion
}

write_corpus_fake() {
    local path=$1 behavior=$2
    printf '%s\n' '#!/usr/bin/env bash' 'out=' \
        'while [ "$#" -gt 0 ]; do' \
        '    if [ "$1" = -o ]; then out=$2; shift 2; else shift; fi' \
        'done' >"$path" || return
    case "$behavior" in
        clean|append)
            printf '%s\n' 'printf "int corpus;\\n" >"$out"' >>"$path"
            if [ "$behavior" = append ]; then
                printf '%s\n' 'printf "/* mismatch */\\n" >>"$out"' >>"$path"
            fi
            printf '%s\n' 'exit 0' >>"$path"
            ;;
        flip) printf '%s\n' 'exit 1' >>"$path" ;;
        no-output) printf '%s\n' 'exit 0' >>"$path" ;;
        tool) printf '%s\n' 'exit 2' >>"$path" ;;
        *) return 2 ;;
    esac
    chmod +x "$path"
}

prepare_corpus_case() {
    local root=$1
    mkdir --parents "$root/base" "$root/current" "$root/empty" || return
    printf 'ret\n' >"$root/base/tracked.rza"
    printf 'ret\n' >"$root/base/untracked.rza"
    git init --quiet "$root/base" || return
    git init --quiet "$root/empty" || return
    git -C "$root/base" add tracked.rza || return
    write_corpus_fake "$root/base-compiler" clean
}

check_corpus_case() {
    local name=$1 expected=$2 base=$3 compiler=$4 marker=$5
    local root=$BUILD/corpus-compare log=$BUILD/corpus-compare/$name.log
    bash tests/support/corpus_compare.sh "$base" "$root/base-compiler" \
        "$root/current" "$compiler" "$root/work-$name" >"$log" 2>&1
    local status=$?
    if [ "$status" -ne "$expected" ]; then
        bad "corpus_compare_$name" "exit $status, want $expected"
        cat "$log"
        return 1
    fi
    if ! grep --quiet --fixed-strings "$marker" "$log"; then
        bad "corpus_compare_$name" "missing summary: $marker"
        cat "$log"
        return 1
    fi
}

run_corpus_compare_cases() {
    local root=$BUILD/corpus-compare
    prepare_corpus_case "$root" || { bad corpus_compare "fixture setup failed"; return; }
    if ! write_corpus_fake "$root/clean-compiler" clean ||
            ! write_corpus_fake "$root/append-compiler" append ||
            ! write_corpus_fake "$root/flip-compiler" flip ||
            ! write_corpus_fake "$root/tool-compiler" tool; then
        bad corpus_compare "fake compiler setup failed"
        return
    fi
    check_corpus_case clean 0 "$root/base" "$root/clean-compiler" \
        'all rows=2 accepted=2 rejected=0 identical=2' || return
    check_corpus_case append 1 "$root/base" "$root/append-compiler" \
        'byte_mismatches=2 tool_errors=0' || return
    check_corpus_case flip 1 "$root/base" "$root/flip-compiler" \
        'status_mismatches=2 byte_mismatches=0' || return
    check_corpus_case tool 1 "$root/base" "$root/tool-compiler" \
        'status_mismatches=0 byte_mismatches=0 tool_errors=2' || return
    check_corpus_case empty 1 "$root/empty" "$root/clean-compiler" \
        'FATAL: empty baseline corpus' || return
    if ! write_corpus_fake "$root/base-compiler" no-output; then
        bad corpus_compare "mixed fake compiler setup failed"
        return
    fi
    check_corpus_case mixed 1 "$root/base" "$root/flip-compiler" \
        'status_mismatches=2 byte_mismatches=0 tool_errors=2' || return
    ok corpus_compare
}

run_float_async_guard_mutation() {
    local base="$BUILD/float-async-mutant"
    mkdir --parents "$base"
    if ! $TR tests/fixtures/async/float_cvt_async_overflow.rza --emit-c \
            -o "$base/clean.c" ||
            ! sed 's/if (rez_f32_to_u64(/if (false \&\& rez_f32_to_u64(/' \
                "$base/clean.c" >"$base/mutant.c" ||
            ! grep --quiet 'if (false && rez_f32_to_u64(' "$base/mutant.c" ||
            ! rza_cc "$base/mutant.c" -o "$base/mutant.exe" \
                2>"$base/compile.err"; then
        bad float_async_guard_mutation "mutation build or anchor failed"
        return
    fi
    if [ -s "$base/compile.err" ]; then
        bad float_async_guard_mutation "compiler warnings"
        return
    fi
    if ! rza_run "$base/mutant.exe" >"$base/run.out" 2>"$base/run.err"; then
        bad float_async_guard_mutation "mutant retained the conversion fault"
        return
    fi
    printf '1\n0\n0\n' >"$base/expected"
    if ! compare_text "$base/expected" "$base/run.out" >/dev/null 2>&1 ||
            [ -s "$base/run.err" ]; then
        bad float_async_guard_mutation "missing fault or OUT publication mismatch"
        return
    fi
    echo "RED float_async_guard_mutation (fault removed, OUT published)"
}

run_c3_unit() {
    if [ -n "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY c3_unit x86_64 compiler internals"
        return
    fi
    local c3c_bin="c3c"
    if ! command -v "$c3c_bin" >/dev/null 2>&1; then
        c3c_bin="${LOCALAPPDATA:-}/c3/c3c.exe"
    fi
    if ! "$c3c_bin" compile-test src/rez3asm.c3 src/compiler/model.c3 \
            src/compiler/mediator.c3 src/compiler/value.c3 src/compiler/block.c3 \
            src/compiler/numeric.c3 src/compiler/numeric_parse.c3 \
            src/compiler/layout.c3 src/compiler/comptime.c3 \
            src/compiler/checker.c3 src/compiler/value_emit.c3 \
            src/compiler/verify.c3 \
            src/compiler/float_emit.c3 src/compiler/context_emit.c3 \
            src/compiler/library_artifact.c3 src/compiler/emitter.c3 src/lsp/server.c3 \
            src/lsp/navigation.c3 src/lsp/completion.c3 src/lsp/references.c3 \
            src/memory_guard.c3 src/scratch_memory.c3 tests/unit/output_writer_test.c3 \
            tests/unit/library_artifact_test.c3 \
            tests/unit/memory_guard_test.c3 tests/unit/checker_budget_test.c3 \
            tests/unit/numeric_model_test.c3 tests/unit/numeric8_test.c3 \
            tests/unit/numeric16_test.c3 tests/unit/numeric32_test.c3 \
            tests/unit/numeric64_test.c3 tests/unit/float_test.c3 \
            tests/unit/layout_test.c3 tests/unit/view_test.c3 \
            tests/unit/mediator_test.c3 tests/unit/value_test.c3 tests/unit/block_test.c3 \
            tests/unit/procedure_test.c3 tests/unit/verify_test.c3 \
            tests/unit/comptime_test.c3 tests/unit/emitter_value_test.c3 \
            tests/unit/lsp_navigation_test.c3 \
            tests/support/harness.c3 tests/support/function_length.c3 \
            tests/support/source_style.c3 tests/unit/source_style_test.c3 \
            tests/unit/function_length_test.c3 \
            -o c3_tests --output-dir "$BUILD" >"$BUILD/c3_tests.log" 2>&1; then
        bad c3_unit "C3 unit tests failed"; cat "$BUILD/c3_tests.log"
        return
    fi
    ok c3_unit
}

run_explicit_drain_standalone() {
    local base="$BUILD/lib_explicit_drain.standalone"
    if ! $TR tests/fixtures/library/lib_explicit_drain.rza --emit-c -o "$base.c" ||
            ! rza_cc "$base.c" -o "$base.exe" 2>"$base.ccerr"; then
        bad lib_explicit_drain "standalone finalization build failed"
        return 1
    fi
    if [ -s "$base.ccerr" ]; then
        bad lib_explicit_drain "standalone compiler warnings"
        return 1
    fi
    if ! rza_run "$base.exe" >"$base.out" 2>"$base.runerr"; then
        bad lib_explicit_drain "standalone finalization failed"
        return 1
    fi
    tr --delete '\r' <"$base.out" >"$base.out.lf"
    if [ -s "$base.runerr" ] || ! compare_text \
            tests/fixtures/library/lib_explicit_drain.expected "$base.out.lf" >/dev/null; then
        bad lib_explicit_drain "standalone finalization output mismatch"
        return 1
    fi
}

# Library mode: emit a C/header pair, compile it and its matching harness as separate
# translation units, run, and compare with adjacent $dir/$1.expected
run_lib() {
    local t=$1
    local dir=${DIR:-tests/fixtures/library}
    if ! $TR "$dir/$t.rza" --emit-lib -o "$BUILD/$t.lib.c" \
            2>"$BUILD/$t.trerr"; then
        bad "$t" "transpile --emit-lib failed"; cat "$BUILD/$t.trerr"
        return
    fi
    if [ "$t" = lib_context ] && ! append_context_test_hook "$BUILD/$t.lib.c"; then
        bad "$t" "cannot append context test hooks"
        return
    fi
    if [ "$t" = lib_async_fault ] &&
            ! append_async_fault_test_hook "$BUILD/$t.lib.c"; then
        bad "$t" "cannot append test-only queue setup"
        return
    fi
    if [ "$t" = lib_value ] && ! append_value_test_hook "$BUILD/$t.lib.c"; then
        bad "$t" "cannot append test-only queue predicate"
        return
    fi
    if [ "$t" = lib_explicit_drain ] &&
            ! append_explicit_drain_test_hook "$BUILD/$t.lib.c"; then
        bad "$t" "cannot append explicit-drain test hooks"
        return
    fi
    if [ "$t" = lib_mediator ] && ! append_mediator_test_hook "$BUILD/$t.lib.c"; then
        bad "$t" "cannot append mediator test hooks"
        return
    fi
    if [ "$t" = lib_exhaustion ] && ! append_exhaustion_test_hook "$BUILD/$t.lib.c"; then
        bad "$t" "cannot append exhaustion test hooks"
        return
    fi
    if [ -f "$dir/$t.harness.c" ]; then
        HARNESS="$dir/$t.harness.c"
    else
        HARNESS="tests/fixtures/library/lib_harness.c"
    fi
    if ! rza_cc "$BUILD/$t.lib.c" "$HARNESS" -I "$BUILD" \
            -o "$BUILD/$t.exe" 2>"$BUILD/$t.ccerr"; then
        bad "$t" "compile failed"; cat "$BUILD/$t.ccerr"
        return
    fi
    if [ -s "$BUILD/$t.ccerr" ]; then
        bad "$t" "compiler warnings (want zero)"; cat "$BUILD/$t.ccerr"
        return
    fi
    if ! rza_run "$BUILD/$t.exe" >"$BUILD/$t.out" 2>"$BUILD/$t.runerr"; then
        bad "$t" "runtime failed (want exit 0)"; cat "$BUILD/$t.runerr"
        return
    fi
    if [ -s "$BUILD/$t.runerr" ]; then
        bad "$t" "library wrote stderr by default"; cat "$BUILD/$t.runerr"
        return
    fi
    tr --delete '\r' <"$BUILD/$t.out" >"$BUILD/$t.out.lf"
    if ! compare_text "$dir/$t.expected" "$BUILD/$t.out.lf" >/dev/null 2>&1; then
        bad "$t" "stdout mismatch"
        compare_text "$dir/$t.expected" "$BUILD/$t.out.lf"
        return
    fi
    if [ "$t" = lib_explicit_drain ] && ! run_explicit_drain_standalone; then
        return
    fi
    ok "$t"
}

# Library mode: translate and compile only (no execution)
run_lib_compile() {
    local t=$1
    local dir=${DIR:-tests/fixtures/library}
    if ! $TR "$dir/$t.rza" --emit-lib -o "$BUILD/$t.lib.c" \
            2>"$BUILD/$t.trerr"; then
        bad "$t" "transpile --emit-lib failed"; cat "$BUILD/$t.trerr"
        return
    fi
    if ! rza_cc_compile -c "$BUILD/$t.lib.c" -o "$BUILD/$t.lib.o" \
            2>"$BUILD/$t.ccerr"; then
        bad "$t" "compile failed"; cat "$BUILD/$t.ccerr"
        return
    fi
    if [ -s "$BUILD/$t.ccerr" ]; then
        bad "$t" "compiler warnings (want zero)"; cat "$BUILD/$t.ccerr"
        return
    fi
    ok "$t"
}

run_crc32c_portable() {
    if [ -z "${RZA_TARGET_ARCH:-}" ]; then
        echo "HOST_ONLY crc32c_portable_vectors non-x86 target only"
        return
    fi
    if ! rza_cc tests/host/crc32c_portable_vectors.c -o "$BUILD/crc32c_portable.exe" \
            2>"$BUILD/crc32c_portable.ccerr"; then
        bad crc32c_portable "compile failed"; cat "$BUILD/crc32c_portable.ccerr"
        return
    fi
    if [ -s "$BUILD/crc32c_portable.ccerr" ]; then
        bad crc32c_portable "compiler warnings"; cat "$BUILD/crc32c_portable.ccerr"
        return
    fi
    if ! rza_run "$BUILD/crc32c_portable.exe"; then
        bad crc32c_portable "known vector mismatch"
        return
    fi
    ok crc32c_portable
}

run_runtime_safety() {
    if ! rza_cc tests/host/runtime_safety.c -o "$BUILD/runtime_safety.exe" \
            2>"$BUILD/runtime_safety.ccerr"; then
        bad runtime_safety "compile failed"; cat "$BUILD/runtime_safety.ccerr"
        return
    fi
    if [ -s "$BUILD/runtime_safety.ccerr" ]; then
        bad runtime_safety "compiler warnings (want zero)"
        cat "$BUILD/runtime_safety.ccerr"
        return
    fi
    if ! rza_run "$BUILD/runtime_safety.exe"; then
        bad runtime_safety "runtime checks failed"
        return
    fi
    ok runtime_safety
}

run_shop() {
    if ! rza_cc tests/reference/shop.c -o "$BUILD/shop.exe" \
            2>"$BUILD/shop.ccerr"; then
        bad shop "compile failed"; cat "$BUILD/shop.ccerr"
        return
    fi
    if ! rza_run "$BUILD/shop.exe" >"$BUILD/shop.out" 2>"$BUILD/shop.runerr"; then
        bad shop "runtime failed"; cat "$BUILD/shop.runerr"
        return
    fi
    tr --delete '\r' <"$BUILD/shop.out" >"$BUILD/shop.out.lf"
    if ! compare_text tests/fixtures/core/shop.expected "$BUILD/shop.out.lf"; then
        bad shop "stdout mismatch"
        return
    fi
    ok shop
}

run_reference() {
    if ! rza_cc tests/reference/rez3check.c \
            -o "$BUILD/rez3check.exe" 2>"$BUILD/rez3check.ccerr"; then
        bad reference "C23 compile failed"; cat "$BUILD/rez3check.ccerr"
        return
    fi
    if [ -s "$BUILD/rez3check.ccerr" ]; then
        bad reference "compiler warnings (want zero)"; cat "$BUILD/rez3check.ccerr"
        return
    fi
    : >"$BUILD/deep.rz3"
    echo "frame f0 -" >>"$BUILD/deep.rz3"
    i=1
    # MAXF=256 includes field, so f0..f254 is the limit without LIMIT.
    while [ "$i" -lt 255 ]; do
        echo "frame f$i f$((i - 1))" >>"$BUILD/deep.rz3"
        i=$((i + 1))
    done
    echo "leave f0" >>"$BUILD/deep.rz3"
    if ! rza_run "$BUILD/rez3check.exe" "$BUILD/deep.rz3" >"$BUILD/deep.ref.out"; then
        bad reference "deep decay failed"; cat "$BUILD/deep.ref.out"
        return
    fi
    if ! grep --quiet "violations=0" "$BUILD/deep.ref.out"; then
        bad reference "unexpected violations"; cat "$BUILD/deep.ref.out"
        return
    fi
    # Old link after raise remains alive: its owner/home did not change.
    printf 'frame A -\nframe B A\ncell X B\nlink M X B\nraise X A\ncasc C M > OUT A\n' \
        >"$BUILD/raise_old.ref.rz3"
    if ! rza_run "$BUILD/rez3check.exe" "$BUILD/raise_old.ref.rz3" \
            >"$BUILD/raise_old.ref.out"; then
        bad reference "live mediator rejected after raise"; cat "$BUILD/raise_old.ref.out"
        return
    fi
    if ! grep --quiet "violations=0" "$BUILD/raise_old.ref.out"; then
        bad reference "unexpected raise violations"; cat "$BUILD/raise_old.ref.out"
        return
    fi
    printf '%s\n' 'await completed' >"$BUILD/await.ref.rz3"
    if ! rza_run "$BUILD/rez3check.exe" "$BUILD/await.ref.rz3" >"$BUILD/await.ref.out"; then
        bad reference "valid await rejected"; cat "$BUILD/await.ref.out"
        return
    fi
    if ! grep --quiet "violations=0" "$BUILD/await.ref.out"; then
        bad reference "unexpected await violations"; cat "$BUILD/await.ref.out"
        return
    fi
    ok reference
}

check_ref_reject() {
    local name=$1 expected=$2 status
    rza_run "$BUILD/rez3check.exe" >"$BUILD/$name.out"
    status=$?
    if [ "$status" -ne 1 ]; then
        bad "$name" "want exit 1, got $status"; cat "$BUILD/$name.out"
        return 1
    fi
    if ! grep --quiet "$expected" "$BUILD/$name.out"; then
        bad "$name" "missing $expected"; cat "$BUILD/$name.out"
        return 1
    fi
    return 0
}

run_reference_invalid() {
    check_ref_reject ref_malformed STRUCT \
        < <(printf 'frame only_one_operand\n') || return
    check_ref_reject ref_overlong "line too long" \
        < <(printf '%512s\n' x) || return
    check_ref_reject ref_source_limit "source bytes" \
        < <(printf '%1048577s' x) || return
    check_ref_reject ref_raise_dead_source I4 \
        < <(printf 'frame A -\nframe B A\ncell X B\nleave A\nraise X field\n') || return
    check_ref_reject ref_raise_home_casc I3 \
        < <(printf '%s\n' 'frame A -' 'frame B A' 'cell X B' 'raise X A' \
            'link X_M X A' 'leave B' 'casc C X_M > OUT A') || return
    check_ref_reject ref_await_suffix STRUCT \
        < <(printf '%s\n' 'await completed junk') || return
    check_ref_reject ref_await_missing STRUCT \
        < <(printf '%s\n' 'await') || return
    check_ref_reject ref_await_extra STRUCT \
        < <(printf '%s\n' 'await first second') || return
    check_ref_reject ref_await_range STRUCT \
        < <(printf '%s\n' 'await @invalid') || return
    ok reference_invalid
}

run_build_parallel() {
    local p1 p2 status
    if ! bash tests/support/infrastructure_cases.sh >"$BUILD/infrastructure.log" 2>&1; then
        bad build_parallel "compiler infrastructure contract failed"
        cat "$BUILD/infrastructure.log"
        return
    fi
    bash build_compiler.sh >"$BUILD/parallel1.log" 2>&1 & p1=$!
    bash build_compiler.sh >"$BUILD/parallel2.log" 2>&1 & p2=$!
    status=0
    wait "$p1" || status=1
    wait "$p2" || status=1
    if [ "$status" -ne 0 ]; then
        bad build_parallel "concurrent compiler builds failed"
        cat "$BUILD/parallel1.log" "$BUILD/parallel2.log"
        return
    fi
    local expected="./build/bin/rez3asm"
    if [ "${OS:-}" = "Windows_NT" ]; then expected="./build/bin/rez3asm.exe"; fi
    if [ ! -x "$expected" ]; then
        bad build_parallel "native compiler missing: $expected"
        return
    fi
    ok_host build_parallel
}

if [ "$TEST_GROUP" = all ] || [ "$TEST_GROUP" = core ]; then
run_viol_contract

echo "== REZ3-ASM test run (compiler: $CC) =="
for t in fib counter indexed mangle_label mangle_proc mangle_cav no_cells unaligned; do
    run_good "$t"
done
DIR=tests/fixtures/values run_good named_basic
DIR=tests/fixtures/values run_good named_float
DIR=tests/fixtures/values run_good named_loop
DIR=tests/fixtures/values run_good comptime_wrap
DIR=tests/fixtures/values run_good async_values
DIR=tests/fixtures/cascades run_good back_button
DIR=tests/fixtures/cascades run_good cascade
DIR=tests/fixtures/ownership run_good decay_subtree
DIR=tests/fixtures/cascades run_good casc_out_med
run_good imm_bounds
run_good arith_wrap
run_good shift_guard
run_good ushr
run_good checked_arith
run_good crc32c_u64
DIR=tests/fixtures/library run_good crc32c_name_collision
run_good hoist_prefix
run_good hoist_dead_branch
run_good hoist_call
run_good mov_self
run_good slt_self
run_good capacity_guard
DIR=tests/fixtures/layouts run_good typed_table
run_good compare_edges
DIR=tests/fixtures/cascades run_good skipped_decay
DIR=tests/fixtures/ownership run_good cav_reuse
DIR=tests/fixtures/async run_good async_fifo
DIR=tests/fixtures/async run_good async_out_reuse
DIR=tests/fixtures/async run_good async_await_empty
DIR=tests/fixtures/async run_abort async_abort "ABORT line 11: cascade blocked: dead mediator out_m"
DIR=tests/fixtures/async \
    run_abort view_async_abort "ABORT line 18: cascade job: dead mediator produced_m"
DIR=tests/fixtures/ownership \
    run_abort typed_ownership "ABORT line 39: cascade blocked: dead mediator temp_m"
DIR=tests/fixtures/async run_good async_proc_drain
DIR=tests/fixtures/async run_good async_framefree_drain
DIR=tests/fixtures/async run_good async_proc_pending
DIR=tests/fixtures/async run_good async_proc_repeat
DIR=tests/fixtures/async \
    run_abort async_proc_abort "ABORT line 10: cascade blocked: dead mediator out_m"
DIR=tests/fixtures/async run_dead async_pending_out "FAULT line 12: dead mediator out_m"
DIR=tests/fixtures/async run_dead async_repeat "FAULT line 6: async task bump already pending"
DIR=tests/fixtures/async run_dead async_queue_full "FAULT line 259: async queue full"
DIR=tests/fixtures/async run_viol viol_async_home I3
run_viol viol_await_operand STRUCT
run_viol viol_await_casc STRUCT
run_viol viol_host_await STRUCT
run_good i64_immediates
run_good storeb
run_good slt
DIR=tests/fixtures/numeric8 run_good numeric8_access
DIR=tests/fixtures/numeric8 run_good numeric8_wrap
DIR=tests/fixtures/numeric8 run_good numeric8_div_shift
DIR=tests/fixtures/numeric8 run_good numeric8_async
DIR=tests/fixtures/numeric16 run_good numeric16_access
DIR=tests/fixtures/numeric16 run_good numeric16_layout
DIR=tests/fixtures/numeric16 run_good numeric16_wrap
DIR=tests/fixtures/numeric16 run_good numeric16_div_shift
DIR=tests/fixtures/numeric16 run_good numeric16_async
DIR=tests/fixtures/numeric32 run_good numeric32_access
DIR=tests/fixtures/numeric32 run_good numeric32_layout
DIR=tests/fixtures/numeric32 run_good numeric32_wrap
DIR=tests/fixtures/numeric32 run_good numeric32_div_shift
DIR=tests/fixtures/numeric32 run_good numeric32_async
DIR=tests/fixtures/numeric64 run_good numeric64_access
DIR=tests/fixtures/numeric64 run_good numeric64_layout
DIR=tests/fixtures/numeric64 run_good numeric64_wrap
DIR=tests/fixtures/numeric64 run_good numeric64_div_shift
DIR=tests/fixtures/numeric64 run_good numeric64_async
DIR=tests/fixtures/core run_good float_access
DIR=tests/fixtures/layouts run_good float_layout
DIR=tests/fixtures/core run_good float_moves
DIR=tests/fixtures/views run_good float_views
DIR=tests/fixtures/async run_good float_async
DIR=tests/fixtures/core run_good float_unaligned
DIR=tests/fixtures/core run_good float_arith
DIR=tests/fixtures/core run_good float_compare
DIR=tests/fixtures/core run_good float_special
DIR=tests/fixtures/core run_good float_nontrapping
DIR=tests/fixtures/core run_good float_cvt
DIR=tests/fixtures/core run_good float_bitcast
DIR=tests/fixtures/core run_good float_cvt_boundaries
DIR=tests/fixtures/core run_dead float_cvt_invalid "FAULT line 5: invalid conversion" exact
DIR=tests/fixtures/async \
    run_dead float_cvt_async_overflow "FAULT line 7: invalid conversion" exact
if [ -n "${RZA_TARGET_ARCH:-}" ]; then run_float_async_guard_mutation; fi
DIR=tests/fixtures/diagnostics run_viol viol_float_cvt_same STRUCT \
    tests/fixtures/diagnostics/viol_float_cvt_same.stderr
DIR=tests/fixtures/diagnostics run_viol viol_float_cvt_pair STRUCT \
    tests/fixtures/diagnostics/viol_float_cvt_pair.stderr
DIR=tests/fixtures/diagnostics run_viol viol_float_bitcast_width STRUCT \
    tests/fixtures/diagnostics/viol_float_bitcast_width.stderr
DIR=tests/fixtures/diagnostics run_viol viol_float_reserved STRUCT \
    tests/fixtures/diagnostics/viol_float_reserved.stderr
DIR=tests/fixtures/diagnostics run_viol viol_float_negative_hex STRUCT \
    tests/fixtures/diagnostics/viol_float_negative_hex.stderr
DIR=tests/fixtures/views run_dead float_view_raw_oob "FAULT line 5: out of bounds raw_v_m" exact
DIR=tests/fixtures/views \
    run_dead float_view_typed_oob "FAULT line 6: out of bounds pairs_v_m" exact
DIR=tests/fixtures/ownership run_dead float_dead "FAULT line 5: dead mediator raw_m" exact
DIR=tests/fixtures/diagnostics run_viol viol_float_literal STRUCT \
    tests/fixtures/diagnostics/viol_float_literal.stderr
DIR=tests/fixtures/diagnostics run_viol viol_float_layout_mismatch STRUCT \
    tests/fixtures/diagnostics/viol_float_layout_mismatch.stderr
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_cadd_i64_overflow "FAULT line 2: arithmetic overflow" exact
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_cinc_i64_overflow "FAULT line 2: arithmetic overflow" exact
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_cdec_u64_underflow "FAULT line 2: arithmetic overflow" exact
DIR=tests/fixtures/numeric64 run_dead numeric64_div_i64_min_minus_one "FAULT line 2: division" exact
DIR=tests/fixtures/numeric64 run_dead numeric64_div_u64_zero "FAULT line 3: division" exact
DIR=tests/fixtures/numeric64 run_dead numeric64_shift_i64_negative "FAULT line 2: shift" exact
DIR=tests/fixtures/numeric64 run_dead numeric64_shift_u64_sixty_four "FAULT line 2: shift" exact
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_checked_index_attack "FAULT line 4: arithmetic overflow" exact
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_checked_index_proc "FAULT line 5: arithmetic overflow" exact
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_checked_index_sync "FAULT line 5: arithmetic overflow" exact
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_checked_index_async "FAULT line 5: out of bounds data_m" exact
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_async_overflow "FAULT line 5: arithmetic overflow" exact
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_cadd_i32_overflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_cinc_i32_overflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_cdec_u32_underflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric32 run_dead numeric32_div_i32_min_minus_one "FAULT line 2: division"
DIR=tests/fixtures/numeric32 run_dead numeric32_div_u32_zero "FAULT line 3: division"
DIR=tests/fixtures/numeric32 run_dead numeric32_shift_i32_negative "FAULT line 2: shift"
DIR=tests/fixtures/numeric32 run_dead numeric32_shift_u32_thirty_two "FAULT line 2: shift"
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_checked_index_attack "FAULT line 4: arithmetic overflow"
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_checked_index_proc "FAULT line 5: arithmetic overflow"
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_checked_index_sync "FAULT line 5: arithmetic overflow"
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_checked_index_async "FAULT line 5: arithmetic overflow"
DIR=tests/fixtures/numeric8 run_dead numeric8_cadd_i8_overflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric8 run_dead numeric8_cadd_u8_overflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric8 run_dead numeric8_cinc_i8_overflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric8 run_dead numeric8_cdec_u8_underflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric8 run_dead numeric8_div_i8_min_minus_one "FAULT line 2: division"
DIR=tests/fixtures/numeric8 run_dead numeric8_div_u8_zero "FAULT line 3: division"
DIR=tests/fixtures/numeric8 run_dead numeric8_shift_u8_eight "FAULT line 2: shift"
DIR=tests/fixtures/numeric8 \
    run_dead numeric8_checked_index_attack "FAULT line 4: arithmetic overflow"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_cadd_i16_overflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_cinc_i16_overflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_cdec_u16_underflow "FAULT line 2: arithmetic overflow"
DIR=tests/fixtures/numeric16 run_dead numeric16_div_i16_min_minus_one "FAULT line 2: division"
DIR=tests/fixtures/numeric16 run_dead numeric16_div_u16_zero "FAULT line 3: division"
DIR=tests/fixtures/numeric16 run_dead numeric16_shift_i16_negative "FAULT line 2: shift"
DIR=tests/fixtures/numeric16 run_dead numeric16_shift_u16_sixteen "FAULT line 2: shift"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_checked_index_attack "FAULT line 4: arithmetic overflow"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_checked_index_proc "FAULT line 5: arithmetic overflow"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_checked_index_sync "FAULT line 5: arithmetic overflow"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_checked_index_async "FAULT line 5: arithmetic overflow"
DIR=tests/fixtures/numeric16 run_dead numeric16_view_raw_oob "FAULT line 5: out of bounds raw_v_m"
DIR=tests/fixtures/numeric16 \
    run_dead numeric16_view_typed_oob "FAULT line 6: out of bounds pairs_v_m"
DIR=tests/fixtures/numeric32 run_dead numeric32_view_raw_oob "FAULT line 5: out of bounds raw_v_m"
DIR=tests/fixtures/numeric32 \
    run_dead numeric32_view_typed_oob "FAULT line 6: out of bounds pairs_v_m"
DIR=tests/fixtures/numeric64 run_dead numeric64_view_raw_oob "FAULT line 5: out of bounds raw_v_m"
DIR=tests/fixtures/numeric64 \
    run_dead numeric64_view_typed_oob "FAULT line 6: out of bounds pairs_v_m"
DIR=tests/fixtures/numeric8 \
    run_viol viol_numeric8_i8_literal STRUCT tests/fixtures/numeric8/viol_numeric8_i8_literal.stderr
DIR=tests/fixtures/numeric8 \
    run_viol viol_numeric8_u8_literal STRUCT tests/fixtures/numeric8/viol_numeric8_u8_literal.stderr
DIR=tests/fixtures/numeric8 \
    run_viol viol_numeric8_negative_hex STRUCT \
    tests/fixtures/numeric8/viol_numeric8_negative_hex.stderr
DIR=tests/fixtures/numeric8 \
    run_viol viol_numeric8_opcode_type STRUCT \
    tests/fixtures/numeric8/viol_numeric8_opcode_type.stderr
DIR=tests/fixtures/numeric8 \
    run_viol viol_numeric8_layout_mismatch STRUCT \
    tests/fixtures/numeric8/viol_numeric8_layout_mismatch.stderr
DIR=tests/fixtures/numeric8 \
    run_viol viol_numeric8_reserved STRUCT tests/fixtures/numeric8/viol_numeric8_reserved.stderr
DIR=tests/fixtures/numeric16 \
    run_viol viol_numeric16_i16_literal STRUCT \
    tests/fixtures/numeric16/viol_numeric16_i16_literal.stderr
DIR=tests/fixtures/numeric16 \
    run_viol viol_numeric16_u16_literal STRUCT \
    tests/fixtures/numeric16/viol_numeric16_u16_literal.stderr
DIR=tests/fixtures/numeric16 \
    run_viol viol_numeric16_negative_hex STRUCT \
    tests/fixtures/numeric16/viol_numeric16_negative_hex.stderr
DIR=tests/fixtures/numeric16 \
    run_viol viol_numeric16_opcode_type STRUCT \
    tests/fixtures/numeric16/viol_numeric16_opcode_type.stderr
DIR=tests/fixtures/numeric16 \
    run_viol viol_numeric16_layout_mismatch STRUCT \
    tests/fixtures/numeric16/viol_numeric16_layout_mismatch.stderr
DIR=tests/fixtures/numeric16 \
    run_viol viol_numeric16_reserved STRUCT tests/fixtures/numeric16/viol_numeric16_reserved.stderr
DIR=tests/fixtures/numeric16 \
    run_viol viol_numeric16_view_bounds STRUCT \
    tests/fixtures/numeric16/viol_numeric16_view_bounds.stderr
DIR=tests/fixtures/numeric32 \
    run_viol viol_numeric32_i32_literal STRUCT \
    tests/fixtures/numeric32/viol_numeric32_i32_literal.stderr
DIR=tests/fixtures/numeric32 \
    run_viol viol_numeric32_u32_literal STRUCT \
    tests/fixtures/numeric32/viol_numeric32_u32_literal.stderr
DIR=tests/fixtures/numeric32 \
    run_viol viol_numeric32_negative_hex STRUCT \
    tests/fixtures/numeric32/viol_numeric32_negative_hex.stderr
DIR=tests/fixtures/numeric32 \
    run_viol viol_numeric32_opcode_type STRUCT \
    tests/fixtures/numeric32/viol_numeric32_opcode_type.stderr
DIR=tests/fixtures/numeric32 \
    run_viol viol_numeric32_layout_mismatch STRUCT \
    tests/fixtures/numeric32/viol_numeric32_layout_mismatch.stderr
DIR=tests/fixtures/numeric32 \
    run_viol viol_numeric32_reserved STRUCT tests/fixtures/numeric32/viol_numeric32_reserved.stderr
DIR=tests/fixtures/numeric32 \
    run_viol viol_numeric32_view_bounds STRUCT \
    tests/fixtures/numeric32/viol_numeric32_view_bounds.stderr
DIR=tests/fixtures/numeric64 \
    run_viol viol_numeric64_i64_literal STRUCT \
    tests/fixtures/numeric64/viol_numeric64_i64_literal.stderr
DIR=tests/fixtures/numeric64 \
    run_viol viol_numeric64_u64_literal STRUCT \
    tests/fixtures/numeric64/viol_numeric64_u64_literal.stderr
DIR=tests/fixtures/numeric64 \
    run_viol viol_numeric64_negative_hex STRUCT \
    tests/fixtures/numeric64/viol_numeric64_negative_hex.stderr
DIR=tests/fixtures/numeric64 \
    run_viol viol_numeric64_opcode_type STRUCT \
    tests/fixtures/numeric64/viol_numeric64_opcode_type.stderr
DIR=tests/fixtures/numeric64 \
    run_viol viol_numeric64_layout_mismatch STRUCT \
    tests/fixtures/numeric64/viol_numeric64_layout_mismatch.stderr
DIR=tests/fixtures/numeric64 \
    run_viol viol_numeric64_reserved STRUCT tests/fixtures/numeric64/viol_numeric64_reserved.stderr
DIR=tests/fixtures/numeric64 \
    run_viol viol_numeric64_view_bounds STRUCT \
    tests/fixtures/numeric64/viol_numeric64_view_bounds.stderr
run_viol viol_i64_immediate STRUCT
run_viol viol_i64_hex STRUCT
run_viol viol_storeb STRUCT
DIR=tests/fixtures/layouts \
    run_viol viol_layout_decl STRUCT tests/fixtures/layouts/viol_layout_decl.stderr
DIR=tests/fixtures/layouts \
    run_viol viol_layout_dup DUP tests/fixtures/layouts/viol_layout_dup.stderr
DIR=tests/fixtures/layouts \
    run_viol viol_layout_use STRUCT tests/fixtures/layouts/viol_layout_use.stderr
DIR=tests/fixtures/layouts \
    run_viol viol_layout_access STRUCT tests/fixtures/layouts/viol_layout_access.stderr
DIR=tests/fixtures/layouts \
    run_viol viol_layout_scope STRUCT tests/fixtures/layouts/viol_layout_scope.stderr
DIR=tests/fixtures/layouts \
    run_viol viol_layout_index STRUCT tests/fixtures/layouts/viol_layout_index.stderr
DIR=tests/fixtures/views run_good views
DIR=tests/fixtures/views run_good view_sync
DIR=tests/fixtures/views run_dead view_sync_skipped "FAULT line 8: dead mediator local_m"
DIR=tests/fixtures/async run_good view_async_out
DIR=tests/fixtures/views run_good view_unconstructed
DIR=tests/fixtures/views run_dead view_fault_range "FAULT line 4: invalid view bad_m"
DIR=tests/fixtures/views run_dead view_fault_access "FAULT line 5: out of bounds dynamic_m"
DIR=tests/fixtures/views run_dead view_fault_dead "FAULT line 6: dead mediator dead_view_m"
DIR=tests/fixtures/views run_dead view_fault_typed "FAULT line 5: invalid view bad_typed_m"
DIR=tests/fixtures/async run_dead view_async_out_widen "FAULT line 22: out of bounds tail_m"
DIR=tests/fixtures/views run_viol viol_view_range STRUCT tests/fixtures/views/viol_view_range.stderr
DIR=tests/fixtures/views run_viol viol_view_async STRUCT tests/fixtures/views/viol_view_async.stderr
DIR=tests/fixtures/views \
    run_viol viol_view_escape SCOPE tests/fixtures/views/viol_view_escape.stderr
DIR=tests/fixtures/views \
    run_viol viol_view_noninput STRUCT tests/fixtures/views/viol_view_noninput.stderr
run_dead storeb_oob "FAULT line 5: out of bounds x_m"
DIR=tests/fixtures/layouts run_dead typed_index_negative "FAULT line 5: out of bounds entries_m"
DIR=tests/fixtures/layouts run_dead typed_index_min "FAULT line 5: out of bounds entries_m"
DIR=tests/fixtures/layouts run_dead typed_index_huge "FAULT line 5: out of bounds entries_m"
DIR=tests/fixtures/layouts run_dead typed_scalar_index "FAULT line 5: out of bounds entries_m"
DIR=tests/fixtures/ownership run_dead cav_reentry "FAULT line 3: frame allocation f"
DIR=tests/fixtures/ownership run_dead raise_home "FAULT line 9: dead mediator x_m"
run_dead bounds_dynamic "FAULT line 6: out of bounds x_m"
run_dead bounds_narrow_dynamic "FAULT line 4: out of bounds x_m"
run_dead bounds_casc_dynamic "FAULT line 7: out of bounds x_m"
run_dead div_zero "FAULT line 3: division"
run_dead div_overflow "FAULT line 4: division"
run_dead mod_overflow "FAULT line 4: division"
run_dead shift_range "FAULT line 2: shift"
run_dead shift_negative "FAULT line 3: shift"
run_dead ushr_range "FAULT line 2: shift"
run_dead ushr_negative "FAULT line 3: shift"
run_dead shift_ibft "FAULT line 6: shift"
run_dead checked_add_overflow "FAULT line 2: arithmetic overflow"
run_dead checked_sub_overflow "FAULT line 2: arithmetic overflow"
run_dead checked_mul_overflow "FAULT line 2: arithmetic overflow"
run_dead checked_inc_overflow "FAULT line 2: arithmetic overflow"
run_dead checked_dec_overflow "FAULT line 2: arithmetic overflow"
run_dead checked_proc_overflow "FAULT line 3: arithmetic overflow"
run_dead checked_casc_overflow "FAULT line 7: arithmetic overflow"
run_dead checked_quota_attack "FAULT line 4: arithmetic overflow"
run_dead checked_index_attack "FAULT line 6: arithmetic overflow"
run_dead checked_numeric_overflow "FAULT line 16: arithmetic overflow"
run_viol viol_bounds_imm STRUCT
run_viol viol_bounds_negative STRUCT
run_viol viol_aligned_size STRUCT
run_viol viol_res_sum_overflow STRUCT
run_viol viol_cap_out_overflow STRUCT
run_viol viol_frame_static_budget STRUCT
run_viol viol_total_static_budget STRUCT
run_runtime_safety
run_crc32c_portable
run_shop
run_reference
run_reference_invalid
run_build_parallel

# Examples with independently derived expected output
for t in hello ring_buffer shop; do
    DIR=examples run_good "$t"
done
DIR=tests/fixtures/procedures run_good value_basic
DIR=tests/fixtures/procedures run_good value_contract
DIR=tests/fixtures/procedures run_good value_async
DIR=tests/fixtures/procedures run_dead value_fault "FAULT line 8: arithmetic overflow" exact
DIR=tests/fixtures/procedures \
    run_dead value_async_fault "FAULT line 14: arithmetic overflow" exact
run_dead dead_link "FAULT line 10: dead mediator acc_m"
run_dead ret_dead "FAULT line 8: dead mediator x_m"
run_dead hoist_dead_prefix "FAULT line 6: dead mediator x_m"
run_dead hoist_dead_decay "FAULT line 10: dead mediator x_m"
DIR=tests/fixtures/ownership run_good raise_old_med
run_viol viol_raise_home_casc I3
DIR=tests/fixtures/cascades run_viol viol_casc_missing_frame STRUCT
run_viol viol_host_abi STRUCT
run_viol viol_proc_colon STRUCT
run_viol viol_i2        I2
run_viol viol_i4        I4
run_viol viol_jump      STRUCT
run_viol viol_jump_casc STRUCT
run_viol viol_scope     SCOPE
run_viol viol_i1        I1
run_viol viol_i3sync    I3
run_viol viol_i3async   I3
run_viol viol_decay     DECAY
run_viol viol_decay_field DECAY
run_viol viol_dup       DUP
run_viol viol_extra_ops STRUCT
DIR=tests/fixtures/cascades run_viol viol_casc_dup  DUP
run_viol viol_recursive STRUCT
run_viol viol_shadow    DUP
# Checker branch coverage.
run_viol viol_res_overflow STRUCT
run_viol viol_ret_casc I3
run_viol viol_bad_name  STRUCT
DIR=tests/fixtures/values run_viol viol_value_redefinition DUP
DIR=tests/fixtures/values run_viol viol_value_cfg_scope SCOPE \
    tests/fixtures/values/viol_value_cfg_scope.stderr
DIR=tests/fixtures/values run_viol viol_block_arity STRUCT
DIR=tests/fixtures/values run_viol viol_implicit_fallthrough STRUCT
DIR=tests/fixtures/values run_viol viol_cascade_escape SCOPE
DIR=tests/fixtures/values run_viol viol_comptime_checked STRUCT
DIR=tests/fixtures/values run_viol viol_comptime_forward STRUCT
DIR=tests/fixtures/values run_viol viol_comptime_type STRUCT
run_viol viol_bad_size  STRUCT
DIR=tests/fixtures/ownership run_viol viol_cav_parent I1
run_viol viol_raise_dead I4
run_viol viol_decay_proc DECAY
DIR=tests/fixtures/cascades run_viol viol_casc_out_dead I1
DIR=tests/fixtures/ownership run_viol viol_med_suffix STRUCT
DIR=tests/fixtures/ownership run_viol viol_med_cell  I2
DIR=tests/fixtures/ownership run_viol viol_med_issuer I2
run_viol viol_probe     STRUCT
run_viol viol_mem       STRUCT
run_viol viol_after_ret STRUCT
run_viol viol_struct_misc STRUCT
run_viol viol_unterm_proc STRUCT
run_viol viol_unterm_casc STRUCT
run_viol viol_nested_proc STRUCT
DIR=tests/fixtures/cascades run_viol viol_casc_noinput STRUCT
DIR=tests/fixtures/cascades run_viol viol_casc_op   STRUCT
run_viol viol_jump_unknown STRUCT
run_viol viol_dup_label DUP
run_viol viol_imm       STRUCT
DIR=tests/fixtures/cascades run_viol viol_casc_med  STRUCT
run_viol viol_dup_proc  DUP
DIR=tests/fixtures/cascades run_viol viol_casc_header STRUCT
DIR=tests/fixtures/cascades run_viol viol_casc_suffix STRUCT
run_viol viol_acasc_out STRUCT
run_viol viol_proc_header STRUCT
# Offset overflows and host API collisions.
run_viol viol_mem_overflow STRUCT
run_viol viol_host_boot   STRUCT
run_viol viol_host_prefix STRUCT tests/fixtures/diagnostics/viol_host_prefix.stderr
DIR=tests/fixtures/ownership run_viol viol_cav_proc    DUP
DIR=tests/fixtures/ownership \
    run_viol viol_med_gdup    DUP tests/fixtures/ownership/viol_med_gdup.stderr
run_lib lib_hello
run_lib lib_context
run_lib lib_typed
run_lib lib_result
run_lib lib_value
run_lib lib_boot_fault
run_lib lib_sync_fault
run_lib lib_view_reconstruct
run_lib_compile crc32c_name_collision
run_lib_compile lib_scope
run_lib_compile lib_fault_name
run_lib lib_abort
run_lib lib_raise
run_lib lib_async
run_lib lib_async_boot
run_lib lib_explicit_drain
run_lib lib_mediator
run_lib lib_exhaustion
run_lib lib_async_fault
run_async_mutants
run_corpus_compare_cases
run_cli_contract
run_lsp_smoke
fi
if [ "$TEST_GROUP" = all ] || [ "$TEST_GROUP" = oracles ] || [ "$TEST_GROUP" = execution ]; then
    run_ownership_fuzz
    run_execution_oracle
fi
case "$TEST_GROUP" in
    all|oracles|integers|numeric8) run_numeric8_oracle ;;
esac
case "$TEST_GROUP" in
    all|oracles|integers|numeric16) run_numeric16_oracle ;;
esac
case "$TEST_GROUP" in
    all|oracles|integers|numeric32) run_numeric32_oracle ;;
esac
case "$TEST_GROUP" in
    all|oracles|integers|numeric64) run_numeric64_oracle ;;
esac
case "$TEST_GROUP" in
    all|oracles|floats|float32) run_float32_oracle ;;
esac
case "$TEST_GROUP" in
    all|oracles|floats|float64) run_float64_oracle ;;
esac
if [ "$TEST_GROUP" = all ] || [ "$TEST_GROUP" = core ]; then
    run_fault_smoke
    run_proc_contracts
    run_contract_fuzz
    run_context_fuzz
    run_procedure_calls
    run_procedure_fuzz
    run_mediator_fuzz
    run_deterministic_artifacts
    run_tiny_budgets
    run_fuzz
    if [ "${OS:-}" != "Windows_NT" ] || rza_cc_is_msvc; then
        run_benchmark_sources
    fi
    run_c3_unit
fi
echo "----------------------------------------"
echo "PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -ne 0 ]; then exit 1; fi
EXPECTED_PASS=358
if [ -n "${RZA_TARGET_ARCH:-}" ]; then
    case ${RZA_TARGET_EXPECTED_PASS:-} in
        ''|*[!0-9]*)
            echo "FATAL: RZA_TARGET_EXPECTED_PASS must be a decimal integer" >&2
            exit 2
            ;;
    esac
    EXPECTED_PASS=$RZA_TARGET_EXPECTED_PASS
fi
if [ "${OS:-}" = "Windows_NT" ] && ! rza_cc_is_msvc; then EXPECTED_PASS=357; fi
case "$TEST_GROUP" in
    oracles) EXPECTED_PASS=8 ;;
    execution) EXPECTED_PASS=2 ;;
    integers) EXPECTED_PASS=4 ;;
    floats) EXPECTED_PASS=2 ;;
    numeric8|numeric16|numeric32|numeric64|float32|float64) EXPECTED_PASS=1 ;;
    core) EXPECTED_PASS=$((EXPECTED_PASS - 8)) ;;
esac
case ${RZA_EXPECTED_PASS:-} in
    '') ;;
    *[!0-9]*) echo "FATAL: RZA_EXPECTED_PASS must be a decimal integer" >&2; exit 2 ;;
    *) EXPECTED_PASS=$RZA_EXPECTED_PASS ;;
esac
if [ "$PASS" -ne "$EXPECTED_PASS" ]; then
    echo "FAIL pass count: got $PASS, want $EXPECTED_PASS"
    exit 1
fi
exit 0
