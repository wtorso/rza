module rza_tests;

import std::core::dstring;
import std::hash::sha256;
import std::io;
import std::io::file;
import std::io::path;

const long OUTPUT_BYTES_MAX = 67108864;
const sz ARTIFACT_READ_BYTES_MAX = 67108864;
char[ARTIFACT_READ_BYTES_MAX] artifact_output_buf;
char[1024 * 1024] artifact_source_buf;

const String ARTIFACT_SOURCE = "cav main, field\n"
    "res x, main, 8\n"
    "med x_m, x, main\n"
    "mov input, 42\n"
    "store [x_m + 0], input\n"
    "load result, [x_m + 0]\n"
    "print result\n"
    "decay main\n"
    "ret\n";

const String TYPED_ARTIFACT_SOURCE = "layout Entry: key:i64, value:i64\n"
    "res entries, field, Entry[2]\nmed entries_m, entries, field\n"
    "mov index, 1\nstore [entries_m + index].value, index\n"
    "load result, [entries_m + 0].key\nprint result\nret\n";

const String VIEW_ARTIFACT_SOURCE = "res raw, field, 16\nmed raw_m, raw, field\n"
    "mov length, 8\nview dynamic_m, raw_m, 0, length\n"
    "load result, [dynamic_m + 0]\nprint result\nret\n";

const String LIBRARY_PAIR_SOURCE = "res x, field, 8\nmed x_m, x, field\n"
    "proc add(a, b):\n    add result, a, b\n    ret result\n"
    "acasc work: x_m -> out\n    load value, [x_m + 0]\nendc\n"
    "med out_m, out, field\nret\n";

fn String? emit_artifact(String source, String output) {
    String[] command = { compiler_path(), source, "--emit-c", "-o", output };
    ProcessResult result = run_simple(command)!;
    if (!expect(result.status == 0 && result.stdout_text.len == 0 &&
            result.stderr_text.len == 0, "artifact emit diagnostics")) {
        print_result(result);
        return TEST_ERROR~;
    }
    long size = file::get_size(output)!;
    if (!expect(size <= OUTPUT_BYTES_MAX, "generated output exceeds budget")) {
        return TEST_ERROR~;
    }
    char[] data = read_file(output, artifact_output_buf[..])!;
    return (String)data;
}

fn String? emit_lib_artifact(String source, String output) {
    String[] command = { compiler_path(), source, "--emit-lib", "-o", output };
    ProcessResult result = run_simple(command)!;
    if (!expect(result.status == 0 && result.stdout_text.len == 0 &&
            result.stderr_text.len == 0, "lib artifact emit diagnostics")) {
        print_result(result);
        return TEST_ERROR~;
    }
    char[] data = read_file(output, artifact_output_buf[..])!;
    return dstring::temp((String)data).str_view();
}

fn String source_prefix(String source) {
    char[sha256::HASH_SIZE] digest = sha256::hash(source);
    DString prefix = dstring::temp("/* Source-SHA256: ");
    for (sz i = 0; i < digest.len; i++) prefix.appendf("%02x", digest[i] & 0xff);
    prefix.append(" */\n");
    return prefix.str_view();
}

fn String source_guard(String source) {
    char[sha256::HASH_SIZE] digest = sha256::hash(source);
    String digits = "0123456789ABCDEF";
    DString guard = dstring::temp("RZA_GENERATED_");
    for (sz i = 0; i < digest.len; i++) {
        guard.append(digits[(digest[i] >> 4) & 0x0f]);
        guard.append(digits[digest[i] & 0x0f]);
    }
    guard.append("_H");
    return guard.str_view();
}

fn String artifact_header_path(String c_path) {
    assert(c_path.ends_with(".c"));
    return string::tformat("%s.h", c_path[:c_path.len - 2]);
}

fn String? read_library_header(String c_path) {
    char[] data = read_file(artifact_header_path(c_path), artifact_output_buf[..])!;
    return dstring::temp((String)data).str_view();
}

fn int? check_repeat_and_change() {
    String source_path = temp_path("case.rza");
    write_file(source_path, ARTIFACT_SOURCE)!;
    String first = dstring::temp(emit_artifact(source_path, temp_path("first.c"))!).str_view();
    if (!expect(first.starts_with(source_prefix(ARTIFACT_SOURCE)),
            "source hash prefix")) return 1;
    String second = emit_artifact(source_path, temp_path("second.c"))!;
    if (!expect(first == second, "repeat emit is not byte-identical")) return 1;
    DString changed = dstring::temp("; changed input\n");
    changed.append(ARTIFACT_SOURCE);
    write_file(source_path, changed.str_view())!;
    String changed_c = emit_artifact(source_path, temp_path("changed.c"))!;
    if (!expect(changed_c.starts_with(source_prefix(changed.str_view())),
            "changed source hash")) return 1;
    if (!expect(changed_c != first, "changed source did not change C")) return 1;
    return 0;
}

fn int? check_library_pair_determinism() {
    path::mkdir(path::tnew(temp_path("pair-first"))!, true)!;
    path::mkdir(path::tnew(temp_path("pair-second"))!, true)!;
    String first_source = temp_path("pair-first/input.rza");
    String second_source = temp_path("pair-second/renamed.rza");
    write_file(first_source, LIBRARY_PAIR_SOURCE)!;
    write_file(second_source, LIBRARY_PAIR_SOURCE)!;
    String first_path = temp_path("pair-first/name.c");
    String second_path = temp_path("pair-second/name.rza.c");
    String first_c = dstring::temp(emit_lib_artifact(first_source, first_path)!).str_view();
    String first_h = dstring::temp(read_library_header(first_path)!).str_view();
    String repeated_c = dstring::temp(emit_lib_artifact(first_source, first_path)!).str_view();
    String repeated_h = read_library_header(first_path)!;
    String second_c = emit_lib_artifact(second_source, second_path)!;
    String second_h = read_library_header(second_path)!;
    String guard = source_guard(LIBRARY_PAIR_SOURCE);
    bool deterministic = first_c == repeated_c && first_h == repeated_h && first_h == second_h;
    bool hash = first_c.starts_with(source_prefix(LIBRARY_PAIR_SOURCE)) &&
        first_h.starts_with(source_prefix(LIBRARY_PAIR_SOURCE)) &&
        first_h.contains(string::tformat("#ifndef %s\n#define %s\n", guard, guard));
    bool includes = first_c.contains("#include \"name.h\"") &&
        second_c.contains("#include \"name.rza.h\"");
    bool context = first_h.contains("typedef struct RzaContext {") &&
        first_h.contains("    RezContext g_runtime;") &&
        first_h.contains("    AcState_1 ac_state_1;") &&
        first_h.contains("    RezAsyncQueue g_async;") &&
        !first_c.contains("typedef struct RzaContext {");
    bool declarations = first_h.contains("#include \"rez3ext.h\"") &&
        first_h.contains("void rza_context_init(RzaContext *ctx);") &&
        first_h.contains("RzaResult rza_context_reset(RzaContext *ctx);") &&
        first_h.contains("RzaResult rza_add(RzaContext *ctx, int64_t v0,") &&
        first_h.contains("int64_t v1, int64_t *rza_result);") &&
        first_h.contains("RzaResult rza_boot(RzaContext *ctx);") &&
        first_h.contains("RzaMediator rza_med_x_m(RzaContext *ctx);") &&
        first_h.contains("RzaMediator rza_med_ro(RzaMediator mediator);") &&
        first_h.contains("RzaAwaitResult rza_await(RzaContext *ctx);") &&
        first_h.contains("void *rza_deref_cell(RzaContext *ctx, RzaMediator mediator);") &&
        !first_h.contains("rza_boot(void)") && !first_h.contains("rza_add(int64_t");
    if (!expect(deterministic && hash && includes && context && declarations,
            "paired artifacts are deterministic, path-independent, and complete")) return 1;
    return 0;
}

fn int? check_library_pair_cli_contract() {
    String source = temp_path("pair-cli.rza");
    write_file(source, LIBRARY_PAIR_SOURCE)!;
    ProcessResult missing = run_simple({ compiler_path(), source, "--emit-lib" })!;
    bool required = missing.status == 2 && missing.stdout_text.len == 0 &&
        normalize_lines(missing.stderr_text) == "rez3asm: --emit-lib requires -o";
    if (!expect(required, "--emit-lib requires an output path")) {
        print_result(missing);
        return 1;
    }
    String c_path = temp_path("pair-cli.c");
    String h_path = artifact_header_path(c_path);
    write_file(c_path, "old C\n")!;
    write_file(h_path, "old header\n")!;
    write_file(source, "mov result, missing\nret\n")!;
    ProcessResult invalid = run_simple({ compiler_path(), source, "--emit-lib", "-o", c_path })!;
    char[] old_c = read_file(c_path, artifact_output_buf[..])!;
    char[16] old_h_buffer;
    char[] old_h = read_file(h_path, old_h_buffer[..])!;
    if (!expect(invalid.status == 1 && (String)old_c == "old C\n" &&
            (String)old_h == "old header\n", "validation errors preserve both outputs")) return 1;
    return 0;
}

fn int? check_library_pair_mediator_generation() {
    String source = temp_path("pair-generation.rza");
    write_file(source, "res raw, field, 8\nmed raw_m, raw, field\n"
        "proc generic(med input_m:ro):\n    ret\ncall generic(raw_m)\nret\n")!;
    String c_path = temp_path("pair-generation.c");
    String h_path = artifact_header_path(c_path);
    write_file(c_path, "old C\n")!;
    write_file(h_path, "old header\n")!;
    ProcessResult result = run_simple({ compiler_path(), source, "--emit-lib", "-o", c_path })!;
    String generated = dstring::temp(
        (String)read_file(c_path, artifact_output_buf[..])!).str_view();
    String header = read_library_header(c_path)!;
    bool typed = header.contains(
        "RzaResult rza_generic(RzaContext *ctx, RzaMediator m_Pgeneric_0);") &&
        generated.contains("RzaResult rza_generic(RzaContext *ctx, RzaMediator m_Pgeneric_0)") &&
        generated.contains("static bool p_generic(RzaContext *ctx, RezCellMed m_Pgeneric_0)");
    if (!expect(result.status == 0 && typed && generated != "old C\n" && header != "old header\n",
            "mediator-formal generation replaces both outputs with typed public ABI")) return 1;
    return 0;
}

fn int? check_library_pair_separate_tu() {
    String c_path = temp_path("pair-separate.c");
    emit_lib_artifact("tests/fixtures/library/lib_hello.rza", c_path)!;
    DString host = dstring::temp("#include \"");
    host.append(artifact_header_path(c_path));
    host.append_string("\"\nint main(void) {\n"
        "    static RzaContext ctx;\n    rza_context_init(&ctx);\n"
        "    if (rza_boot(&ctx).code != RZA_OK) return 1;\n"
        "    return rza_greet(&ctx).code == RZA_OK ? 0 : 2;\n}\n");
    String host_path = temp_path("pair-separate-host.c");
    String executable = temp_path("pair-separate.exe");
    write_file(host_path, host.str_view())!;
    ProcessResult compiled = compile_c_sources({ c_path, host_path }, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "generated and host translation units compile without warnings")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({ executable })!;
    if (!expect(runtime.status == 0 && normalize_lines(runtime.stdout_text) == "42" &&
            runtime.stderr_text.len == 0, "separate translation units execute")) {
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_library_pair_artifacts() {
    if (check_library_pair_determinism()! != 0) return 1;
    if (check_library_pair_cli_contract()! != 0) return 1;
    if (check_library_pair_mediator_generation()! != 0) return 1;
    return check_library_pair_separate_tu();
}

fn int? check_paths_and_indexed() {
    path::mkdir(path::tnew(temp_path("first-path"))!, true)!;
    path::mkdir(path::tnew(temp_path("second-path"))!, true)!;
    String one = temp_path("first-path/one.rza");
    String two = temp_path("second-path/different-name.rza");
    write_file(one, ARTIFACT_SOURCE)!;
    write_file(two, ARTIFACT_SOURCE)!;
    String first = dstring::temp(emit_artifact(one,
        temp_path("first-path/out.c"))!).str_view();
    String second = emit_artifact(two, temp_path("second-path/out.c"))!;
    if (!expect(first == second, "same bytes differ across paths")) return 1;
    write_file(one, TYPED_ARTIFACT_SOURCE)!;
    write_file(two, TYPED_ARTIFACT_SOURCE)!;
    String typed_first = emit_artifact(one, temp_path("typed-first.c"))!;
    String typed_second = emit_artifact(two, temp_path("typed-second.c"))!;
    if (!expect(typed_first == typed_second &&
            typed_first.starts_with(source_prefix(TYPED_ARTIFACT_SOURCE)),
            "typed artifact paths or hash")) return 1;
    write_file(one, VIEW_ARTIFACT_SOURCE)!;
    write_file(two, VIEW_ARTIFACT_SOURCE)!;
    String view_first = emit_artifact(one, temp_path("view-first.c"))!;
    String view_second = emit_artifact(two, temp_path("view-second.c"))!;
    if (!expect(view_first == view_second &&
            view_first.starts_with(source_prefix(VIEW_ARTIFACT_SOURCE)) &&
            view_first.contains("rez_view_cell(") &&
            view_first.contains("rez_cell_bounds(ctx->m_dynamic_m, 0, 8)"),
            "view artifact paths, hash, or dynamic bounds")) return 1;
    char[] indexed = read_file("tests/fixtures/core/indexed.rza", artifact_source_buf[..])!;
    String first_c = dstring::temp(emit_artifact("tests/fixtures/core/indexed.rza",
        temp_path("indexed-first.c"))!).str_view();
    if (!expect(first_c.starts_with(source_prefix((String)indexed)),
            "indexed source hash")) return 1;
    String second_c = emit_artifact("tests/fixtures/core/indexed.rza",
        temp_path("indexed-second.c"))!;
    if (!expect(first_c == second_c, "indexed emit is not deterministic")) return 1;
    if (!expect(first_c.contains("if ((uint64_t)v11 > 56) {") &&
            !first_c.contains("rez_cell_bounds("), "constant raw cell bounds")) return 1;
    String casc_c = emit_artifact("tests/fixtures/core/bounds_casc_dynamic.rza",
        temp_path("bounds-casc.c"))!;
    if (!expect(casc_c.contains("if ((uint64_t)v0 > 0) {") &&
            !casc_c.contains("rez_cell_bounds("), "constant cascade bounds")) return 1;
    return 0;
}

fn int text_count(String text, String needle) {
    assert(needle.len > 0);
    int count = 0;
    String rest = text;
    while (rest.len > 0) {
        sz? found = rest.index_of(needle);
        if (catch found) break;
        count++;
        rest = rest[found + needle.len..];
    }
    return count;
}

fn String artifact_function(String text, String header) {
    sz? start = text.index_of(header);
    if (catch start) return "";
    sz? end = text[start..].index_of("\n}\n");
    if (catch end) return "";
    return text[start..start + end + 3];
}

fn bool forbidden_program_global(String text) {
    String[] patterns = {
        "static RezContext g_runtime", "static RezCavity S_",
        "static RezCavity *f_", "static RezCavity f_",
        "_Alignas(REZ_ALIGNMENT) static char A_", "static void *c_",
        "static RezCellMed m_", "static uint64_t v", "static bool v",
        "static AcState_", "static bool ac_pending_", "static uint32_t ac_out_gen_",
        "\nRezAsyncQueue g_async;", "static RzaResult g_result;",
        "static RzaDiagnosticHandler g_diag;", "static void *g_diag_context;",
        "static bool g_active;", "static bool g_boot_started;",
        "static RzaContext g_", "static uint64_t g_epoch;",
        "static uint32_t g_state;", "static uint32_t g_activity;",
    };
    foreach (pattern : patterns) {
        if (text.contains(pattern)) return true;
    }
    return false;
}

fn int? check_context_storage_artifact() {
    String generated = dstring::temp(emit_artifact("tests/fixtures/async/async_fifo.rza",
        temp_path("context-storage.c"))!).str_view();
    String repeated = emit_artifact("tests/fixtures/async/async_fifo.rza",
        temp_path("context-storage-repeat.c"))!;
    bool complete = generated.contains("typedef struct RzaContext {") &&
        generated.contains("    RezContext g_runtime;") &&
        generated.contains("    RezCavity S_field;") &&
        generated.contains("    RezCavity *f_field;") &&
        generated.contains("    void *c_a;") && generated.contains("    RezCellMed m_a_m;") &&
        generated.contains("    AcState_1 ac_state_1;") &&
        generated.contains("    bool ac_pending_1;") &&
        generated.contains("    uint32_t ac_out_gen_1;") &&
        generated.contains("    RezAsyncQueue g_async;") &&
        generated.contains("    RzaResult g_result;");
    bool standalone = generated.contains("int main(void) {\n    static RzaContext ctx;\n") &&
        generated.contains("    rza_context_init(&ctx);\n") &&
        generated.contains("(void)rez3asm_main(&ctx);") &&
        generated.contains("return ctx.g_result.code == RZA_OK ? 0 : 1;") &&
        !generated.contains("static RzaContext g_rza_default_context");
    if (!expect(complete, "complete program-specific context storage")) return 1;
    if (!expect(standalone, "standalone static context initialization")) return 1;
    if (!expect(!forbidden_program_global(generated),
            "standalone emits no file-scope mutable program state")) return 1;
    if (!expect(generated == repeated, "context emission is byte-identical")) return 1;
    String view = emit_artifact("tests/fixtures/views/view_sync.rza",
        temp_path("context-view-storage.c"))!;
    if (!expect(view.contains("    uint64_t voff_") && view.contains("    uint64_t vlen_") &&
            view.contains("    uint64_t vnext_off_") && view.contains("    uint64_t vnext_len_") &&
            !forbidden_program_global(view), "view snapshots move into context storage")) return 1;
    String procedure_path = temp_path("context-procedure-frame.rza");
    write_file(procedure_path, "proc work:\n    cav scratch, work\n    ret\n"
        "call work\nret\n")!;
    String procedure = emit_artifact(procedure_path, temp_path("context-procedure-frame.c"))!;
    if (!expect(procedure.contains("    RezCavity f_P_work;") &&
            !forbidden_program_global(procedure),
            "procedure frames move into context storage")) return 1;
    return 0;
}

fn int? check_context_async_artifact() {
    String generated = emit_artifact("tests/fixtures/library/lib_async.rza",
        temp_path("context-async.c"))!;
    bool body = generated.contains("static RzaResult ac_body_1(RzaContext *ctx) {") &&
        generated.contains("ctx->ac_state_1.meds[0]") &&
        generated.contains("rez_async_enqueue(&ctx->g_async, ac_run_1, ctx,") &&
        generated.contains("&ctx->ac_pending_1))");
    bool adapter = generated.contains("static RzaResult ac_run_1(void *opaque) {\n"
        "    RzaContext *ctx = (RzaContext *)opaque;\n"
        "    return ac_body_1(ctx);\n}\n");
    bool drain = generated.contains("rez3asm_async_drain_single(RzaContext *ctx)") &&
        generated.contains("assert(task.run == ac_run_1);") &&
        generated.contains("status = ac_run_1(task.context);");
    if (!expect(body && adapter && drain,
            "async bodies are context-first behind unchanged queue adapters")) return 1;
    String multiple = emit_artifact("tests/fixtures/async/async_fifo.rza",
        temp_path("context-async-generic.c"))!;
    if (!expect(multiple.contains("rez_async_drain(&ctx->g_async)"),
            "generic async drain retains the runtime queue algorithm")) return 1;
    return 0;
}

fn int? check_context_library_artifact() {
    String library = emit_lib_artifact("tests/fixtures/library/lib_async.rza",
        temp_path("context-library.c"))!;
    bool no_singleton = !library.contains("g_rza_default_context") &&
        !library.contains("static RzaContext ");
    bool wrappers = library.contains("static bool p_bump(RzaContext *ctx)") &&
        library.contains("RzaResult rza_bump(RzaContext *ctx)") &&
        library.contains("RzaResult rza_boot(RzaContext *ctx)") &&
        library.contains("RzaAwaitResult rza_await(RzaContext *ctx)") &&
        library.contains("void rza_context_init(RzaContext *ctx)") &&
        library.contains("RzaResult rza_context_reset(RzaContext *ctx)");
    bool no_heap = !library.contains("malloc(") && !library.contains("calloc(") &&
        !library.contains("realloc(");
    if (!expect(no_singleton && wrappers && no_heap && !forbidden_program_global(library),
            "library is context-only, lifecycle-complete, and heap-free")) return 1;
    String calls = emit_lib_artifact("bench/calls.rza", temp_path("context-calls.c"))!;
    if (!expect(calls.contains("static bool p_work(RzaContext *ctx)") &&
            calls.contains("if (!p_work(ctx)) goto rza_fault;") &&
            calls.contains("RzaResult rza_work(RzaContext *ctx)"),
            "internal and public calls are context-first")) return 1;
    return 0;
}

fn bool msvc_context_pragma_scoped(String generated) {
    String prefix = "#if defined(_MSC_VER)\n#pragma warning(push)\n"
        "#pragma warning(disable: 4324)\n#endif\n"
        "/* Aligned arena storage intentionally pads RzaContext. */\n";
    String type = "typedef struct RzaContext {";
    String suffix = "} RzaContext;\n#if defined(_MSC_VER)\n#pragma warning(pop)\n#endif\n\n";
    sz? start = generated.index_of(prefix);
    if (catch start) return false;
    sz? type_start = generated.index_of(type);
    if (catch type_start) return false;
    sz? end = generated.index_of(suffix);
    if (catch end) return false;
    if (start + prefix.len != type_start || end <= type_start) return false;
    String before = generated[:start];
    String after = generated[end + suffix.len..];
    return text_count(generated, "#pragma warning(push)") == 1 &&
        text_count(generated, "#pragma warning(pop)") == 1 &&
        text_count(generated, "#pragma warning(disable: 4324)") == 1 &&
        !before.contains("#pragma warning(disable: 4324)") &&
        !after.contains("#pragma warning(disable: 4324)");
}

fn int? check_msvc_context_padding_pragma() {
    String standalone = emit_artifact("tests/fixtures/async/async_fifo.rza",
        temp_path("msvc-context-standalone.c"))!;
    String library_path = temp_path("msvc-context-library.c");
    emit_lib_artifact("tests/fixtures/library/lib_async.rza", library_path)!;
    String header = read_library_header(library_path)!;
    if (!expect(msvc_context_pragma_scoped(standalone) &&
            msvc_context_pragma_scoped(header),
            "MSVC C4324 suppression is scoped exactly around RzaContext")) return 1;
    return 0;
}

fn int? check_context_artifacts() {
    if (check_msvc_context_padding_pragma()! != 0) return 1;
    if (check_context_storage_artifact()! != 0) return 1;
    if (check_context_async_artifact()! != 0) return 1;
    return check_context_library_artifact();
}

fn int mediator_deref_count(String text) {
    return text_count(text, "rez_deref_cell(ctx->m_x_m)") +
        text_count(text, "rez_deref_cell_inline(ctx->m_x_m)");
}

fn int? check_prefix_hoist_artifact() {
    String generated = emit_artifact("tests/fixtures/core/hoist_prefix.rza",
        temp_path("hoist-prefix.c"))!;
    if (!expect(mediator_deref_count(generated) == 2,
            "prefix mediator is checked once per procedure")) return 1;
    generated = emit_artifact("tests/fixtures/core/hoist_call.rza", temp_path("hoist-call.c"))!;
    if (!expect(mediator_deref_count(generated) == 3,
            "call disables mediator hoisting")) return 1;
    return 0;
}

fn int? check_crc_variant(String body, String name, bool hardware) {
    bool success = name == "crc_value";
    String left = success ? "v0" : "v4";
    String right = success ? "v1" : "v5";
    String helper = hardware ? string::tformat("rez_crc32c_u64_x86(%s, %s)", left, right) :
        string::tformat("rez_crc32c_u64(&ctx->g_runtime, %s, %s)", left, right);
    bool numeric = body.contains(helper) && (hardware || !body.contains("rez_crc32c_u64_x86"));
    String declaration = string::tformat("int64_t ret_P_%s;", name);
    String returned = success ? "v3" : "v6";
    String snapshot = string::tformat("ret_P_%s = %s;", name, returned);
    String publication = string::tformat(
        "if (rza_result != NULL) *rza_result = ret_P_%s;", name);
    String reset = string::tformat("rez_frame_reset(&ctx->g_runtime, &ctx->f_P_%s", name);
    String decay = string::tformat("rez_decay(&ctx->g_runtime, &ctx->f_P_%s);", name);
    bool one_epilogue = text_count(body, declaration) == 1 &&
        text_count(body, snapshot) == 1 && text_count(body, publication) == 1 &&
        text_count(body, "return true;") == 1 && text_count(body, "rza_fault:\n") == 1 &&
        text_count(body, "if (ctx->g_result.code != RZA_OK) goto rza_fault;") == 1 &&
        text_count(body, reset) == 1 && text_count(body, decay) == 2 &&
        text_count(body, "RZA_FAULT_FRAME") == 1;
    int success_decay = value_artifact_offset(body, decay);
    int publish = value_artifact_offset(body, publication);
    int fault_label = value_artifact_offset(body, "rza_fault:\n");
    bool fault_safe = fault_label >= 0 && body[(sz)fault_label..].contains(decay) &&
        !body[(sz)fault_label..].contains("*rza_result =") &&
        !body[(sz)fault_label..].contains("RZA_FAULT_FRAME");
    bool cleanup_safe = success_decay >= 0 && success_decay < publish && fault_safe;
    if (!expect(body.len > 0 && numeric && one_epilogue && cleanup_safe,
            "CRC context calls and non-failing success/fault cleanup")) return 1;
    return 0;
}

fn int? check_crc_value_artifact() {
    String path = temp_path("crc-value-artifact.rza");
    write_file(path, CRC_VALUE_SOURCE)!;
    String generated = dstring::temp(emit_artifact(path,
        temp_path("crc-value-artifact.c"))!).str_view();
    String[] names = { "crc_value", "crc_fault" };
    foreach (name : names) {
        for (int variant = 0; variant < 2; variant++) {
            String kind = variant == 0 ? "portable" : "sse42";
            String header = string::tformat("static bool p_%s_crc0_%s(", name, kind);
            String body = artifact_function(generated, header);
            if (check_crc_variant(body, name, variant == 1)! != 0) return 1;
        }
    }
    String header = "static bool p_crc_value(RzaContext *ctx, int64_t v0, int64_t v1, "
        "int64_t *rza_result) {";
    String dispatch = artifact_function(generated, header);
    bool forwards = dispatch.contains("p_crc_value_crc0_sse42(ctx, v0, v1, rza_result)") &&
        dispatch.contains("return p_crc_value_crc0_portable(ctx, v0, v1, rza_result);");
    bool context = generated.contains("    RezContext g_runtime;") &&
        generated.contains("    ctx->g_runtime.next_generation = 1;") &&
        generated.contains("rez_crc32c_hardware(&ctx->g_runtime)");
    if (!expect(forwards && context,
            "CRC dispatcher and generated runtime context")) return 1;
    return 0;
}

fn int? run_cleanup_exhaustion_driver(String library, String c_path) {
    DString code = dstring::temp(library);
    code.append_string("\nuint32_t cleanup_test_generation(RzaContext *ctx) {\n"
        "    return ctx->g_runtime.next_generation;\n}\n"
        "void cleanup_test_set_generation(RzaContext *ctx, uint32_t value) {\n"
        "    ctx->g_runtime.next_generation = value;\n}\n");
    write_file(c_path, code.str_view())!;
    String host_path = temp_path("cleanup-exhaustion-host.c");
    write_library_host(host_path, artifact_header_path(c_path),
        "uint32_t cleanup_test_generation(RzaContext *ctx);\n"
        "void cleanup_test_set_generation(RzaContext *ctx, uint32_t value);\n"
        "static uint32_t diagnostics;\n"
        "static void observe(RzaDiagnostic diagnostic, void *user) {\n"
        "    (void)user;\n    (void)diagnostic;\n    diagnostics++;\n"
        "}\n"
        "int main(void) {\n"
        "    static RzaContext ctx;\n    static RzaContext other;\n"
        "    rza_context_init(&ctx);\n    rza_context_init(&other);\n"
        "    rza_set_diagnostic_handler(&ctx, observe, NULL);\n"
        "    if (rza_boot(&ctx).code != RZA_OK || rza_boot(&other).code != RZA_OK) return 1;\n"
        "    int64_t result = 0;\n"
        "    RzaResult status = rza_succeed(&other, &result);\n"
        "    if (status.code != RZA_OK || result != 42) return 2;\n"
        "    uint32_t other_generation = cleanup_test_generation(&other);\n"
        "    status = rza_succeed(&ctx, &result);\n"
        "    if (status.code != RZA_OK || result != 42 || diagnostics != 0) return 3;\n"
        "    if (cleanup_test_generation(&ctx) != UINT32_MAX ||\n"
        "            cleanup_test_generation(&other) != other_generation) return 4;\n"
        "    cleanup_test_set_generation(&ctx, 3);\n"
        "    status = rza_fail(&ctx);\n"
        "    if (status.code != RZA_FAULT_ARITHMETIC_OVERFLOW || status.line != 8 ||\n"
        "            diagnostics != 1) return 5;\n"
        "    if (cleanup_test_generation(&ctx) != UINT32_MAX ||\n"
        "            cleanup_test_generation(&other) != other_generation) return 6;\n"
        "    diagnostics = 0;\n"
        "    observe((RzaDiagnostic){ .fault = RZA_FAULT_FRAME }, NULL);\n"
        "    if (diagnostics != 1) return 7;\n"
        "    return 0;\n}\n")!;
    String executable = temp_path("cleanup-exhaustion-driver.exe");
    ProcessResult compiled = compile_c_sources({ c_path, host_path }, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "cleanup exhaustion driver compilation")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({ executable })!;
    if (!expect(runtime.status == 0 && runtime.stdout_text.len == 0 &&
            runtime.stderr_text.len == 0, "implicit cleanup preserves result and fault")) {
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_cleanup_exhaustion_artifact() {
    String source = temp_path("cleanup-exhaustion.rza");
    write_file(source, "proc succeed:\n    cav success_scratch, succeed\n"
        "    mov result, 42\n    ret result\n"
        "proc fail:\n    cav fault_scratch, fail\n"
        "    mov maximum, 9223372036854775807\n    cadd overflow, maximum, 1\n    ret\nret\n")!;
    String c_path = temp_path("cleanup-exhaustion.c");
    String library = emit_lib_artifact(source, c_path)!;
    bool success_changed;
    library = float_artifact_replace(library, "    ret_P_succeed = v0;\n",
        "    ctx->g_runtime.next_generation = UINT32_MAX;\n    ret_P_succeed = v0;\n",
        &success_changed);
    bool fault_changed;
    library = float_artifact_replace(library, "    if (rez_i64_cadd(v1, 1LL, &v2)) {\n",
        "    ctx->g_runtime.next_generation = UINT32_MAX;\n"
        "    if (rez_i64_cadd(v1, 1LL, &v2)) {\n", &fault_changed);
    if (!expect(success_changed && fault_changed, "cleanup exhaustion mutation anchors")) return 1;
    return run_cleanup_exhaustion_driver(library, c_path);
}

fn int? check_crc_dispatch_artifact() {
    String generated = emit_artifact("bench/crc32c_hw.rza",
        temp_path("crc-dispatch.c"))!;
    if (!expect(generated.contains("static bool p_checksum_crc0_portable(RzaContext *ctx)") &&
            generated.contains("static bool p_checksum_crc0_sse42(RzaContext *ctx)") &&
            generated.contains("rez_crc32c_u64_x86(v3"),
            "CRC procedure has portable and hardware variants")) return 1;
    return check_crc_value_artifact();
}

fn int? check_async_drain_artifact() {
    String synchronous = emit_artifact("tests/fixtures/core/hoist_prefix.rza",
        temp_path("sync-no-drain.c"))!;
    if (!expect(!synchronous.contains("ctx->g_async.count"),
            "programs without async tasks omit the queue check")) return 1;
    String library = emit_lib_artifact("bench/calls.rza",
        temp_path("sync-library-drain.c"))!;
    String core = artifact_function(library, "static bool p_work(RzaContext *ctx) {");
    String wrapper = artifact_function(library, "RzaResult rza_work(RzaContext *ctx) {");
    String driver = artifact_function(library, "static bool p_workload(RzaContext *ctx) {");
    String boot = artifact_function(library, "static bool rez3asm_boot(RzaContext *ctx) {");
    bool no_implicit = !core.contains("rez_async_drain") &&
        !wrapper.contains("rez_async_drain") && !driver.contains("rez_async_drain") &&
        !boot.contains("rez_async_drain") && !core.contains("ctx->g_async.count") &&
        !wrapper.contains("ctx->g_async.count") && !driver.contains("ctx->g_async.count") &&
        !boot.contains("ctx->g_async.count") && wrapper.contains("rez_decay");
    if (!expect(no_implicit, "library boot, exports, calls, and returns never drain")) return 1;
    String asynchronous = emit_artifact("tests/fixtures/async/async_fifo.rza",
        temp_path("async-drain.c"))!;
    String main = artifact_function(asynchronous, "int main(void) {");
    int returned = value_artifact_offset(main, "(void)rez3asm_main(&ctx);");
    int finalized = value_artifact_offset(main, "rez_async_drain(&ctx.g_async);");
    bool finalization = returned >= 0 && returned < finalized &&
        main.contains("ctx.g_result.code == RZA_OK && ctx.g_async.count != 0");
    if (!expect(finalization,
            "standalone finalization drains only after successful top-level return")) return 1;
    String async_proc = emit_artifact("tests/fixtures/async/async_framefree_drain.rza",
        temp_path("async-proc-drain.c"))!;
    String async_core = artifact_function(async_proc,
        "static bool p_framefree(RzaContext *ctx) {");
    String async_main = artifact_function(async_proc,
        "static bool rez3asm_main(RzaContext *ctx) {");
    bool no_return_drain = !async_core.contains("g_async.count") &&
        !async_main.contains("g_async.count") && !async_core.contains("rez_async_drain") &&
        !async_main.contains("rez_async_drain");
    if (!expect(no_return_drain, "procedure and top-level return paths do not drain")) return 1;
    String single = emit_lib_artifact("bench/async_single.rza",
        temp_path("async-single-drain.c"))!;
    String direct = artifact_function(single,
        "rez3asm_async_drain_single(RzaContext *ctx) {");
    String work = artifact_function(single, "static bool p_work(RzaContext *ctx) {");
    bool await_transition = work.contains(
            "bool rza_resume_20 = ctx->g_activity == RZA_CONTEXT_EXECUTING;") &&
        work.contains("if (rza_resume_20) ctx->g_activity = RZA_CONTEXT_DRAINING;") &&
        work.contains("if (rza_resume_20) ctx->g_activity = RZA_CONTEXT_EXECUTING;") &&
        !work.contains("ctx->g_async.count");
    if (!expect(direct.contains("status = ac_run_1(task.context);") &&
            !direct.contains("status = task.run(task.context);") &&
            single.contains("RzaAwaitResult drained = rez3asm_async_drain_single(ctx);") &&
            await_transition,
            "explicit await uses the direct drain and restores executing activity")) return 1;
    String queue = emit_lib_artifact("bench/async_queue.rza",
        temp_path("async-queue-drain.c"))!;
    if (!expect(!queue.contains("rez3asm_async_drain_single") &&
            queue.contains("RzaAwaitResult drained = rez_async_drain(&ctx->g_async);"),
            "multiple async callbacks retain the generic drain")) return 1;
    return 0;
}

fn int? check_fault_helper_artifact() {
    String checked = emit_artifact("tests/fixtures/core/checked_add_overflow.rza",
        temp_path("checked-helper.c"))!;
    if (!expect(text_count(checked, "static void rez3asm_fault(") == 1 &&
            !checked.contains("[[noreturn]]") &&
            checked.contains("rez3asm_fault(ctx, RZA_FAULT_ARITHMETIC_OVERFLOW, 2,") &&
            !checked.contains("fprintf(stderr, \"FAULT line 2: arithmetic overflow"),
            "checked overflow uses the cold helper")) return 1;
    String bounds = emit_artifact("tests/fixtures/core/bounds_dynamic.rza",
        temp_path("bounds-helper.c"))!;
    if (!expect(bounds.contains("rez3asm_fault(ctx, RZA_FAULT_OUT_OF_BOUNDS, 6,") &&
            !bounds.contains("fprintf(stderr, \"FAULT line 6: out of bounds"),
            "dynamic bounds use the cold helper")) return 1;
    String asynchronous = emit_artifact("tests/fixtures/async/async_repeat.rza",
        temp_path("async-cold-helpers.c"))!;
    if (!expect(asynchronous.contains("rez3asm_fault(ctx, RZA_FAULT_ARENA, 1, \"cell\", \"x\");") &&
            asynchronous.contains("rez3asm_fault(ctx, RZA_FAULT_FRAME, 0,") &&
            asynchronous.contains("rez3asm_fault(ctx, RZA_FAULT_ASYNC_PENDING, 6,") &&
            asynchronous.contains("rez3asm_fault(ctx, RZA_FAULT_ARENA, 6, \"out\", \"out\");") &&
            asynchronous.contains("rez3asm_fault(ctx, RZA_FAULT_ASYNC_QUEUE, 6,") &&
            asynchronous.contains("rez3asm_abort(ctx, 6, \"bump\", \"x_m\");") &&
            !asynchronous.contains("fprintf(stderr, \"FAULT line 6:") &&
            !asynchronous.contains("fprintf(stderr, \"ABORT line 6:"),
            "async ownership and queue diagnostics use cold helpers")) return 1;
    String library = emit_lib_artifact("tests/fixtures/library/lib_result.rza",
        temp_path("controlled-library.c"))!;
    if (!expect(!library.contains("exit(") && !library.contains("fprintf(") &&
            library.contains("RzaResult rza_fail(RzaContext *ctx)"),
            "library returns faults without process output or termination")) return 1;
    return 0;
}

fn int? check_frame_free_artifact() {
    String hello = emit_lib_artifact("tests/fixtures/library/lib_hello.rza",
        temp_path("frame-free-hello.c"))!;
    if (!expect(hello.contains("static bool p_greet(RzaContext *ctx) {") &&
            text_count(hello, "rez_frame_reset(&ctx->g_runtime, &ctx->f_P_greet") == 1 &&
            text_count(hello, "rez_decay(&ctx->g_runtime, &ctx->f_P_greet);") == 2,
            "frame-free host cleans its frame on success and fault")) return 1;
    if (!expect(hello.contains("    return rez_deref_cell(mediator.snapshot);\n}") &&
            !hello.contains("{ return rez_deref_cell_inline(mediator); }"),
            "public deref wrapper keeps the portable helper")) return 1;
    String ring = emit_lib_artifact("bench/ring.rza",
        temp_path("frame-free-ring.c"))!;
    if (!expect(text_count(ring, "if (!p_push(ctx)) goto rza_fault;") == 1 &&
            !ring.contains("rza_push(ctx);"),
            "internal calls bypass empty proc lifecycle")) return 1;
    String raised = emit_lib_artifact("tests/fixtures/library/lib_raise.rza",
        temp_path("frame-owning-raise.c"))!;
    if (!expect(raised.contains("static bool p_setup(RzaContext *ctx) {") &&
            raised.contains("RzaResult rza_setup(RzaContext *ctx) {") &&
            text_count(raised, "rez_frame_reset(&ctx->g_runtime, &ctx->f_P_setup") == 1,
            "frame-owning procedure keeps core and host wrappers separate")) return 1;
    String[] sources = {
        "tests/fixtures/cascades/cascade.rza", "bench/table.rza", "bench/parser.rza"
    };
    for (sz i = 0; i < sources.len; i++) {
        String generated = emit_artifact(sources[i], temp_path("deref-negative.c"))!;
        if (!expect(!generated.contains("rez_deref_cell_inline("),
                "non-frame-free paths keep the original helper")) return 1;
    }
    return 0;
}

fn int? check_self_move_artifact() {
    String generated = emit_artifact("tests/fixtures/core/mov_self.rza",
        temp_path("self-move.c"))!;
    if (!expect(!generated.contains("v0 = v0;"),
            "self move is omitted from generated C")) return 1;
    return 0;
}

fn int? check_value_library_artifact() {
    String library = emit_lib_artifact("tests/fixtures/library/lib_value.rza",
        temp_path("value-library.c"))!;
    String add = artifact_function(library,
        "RzaResult rza_add(RzaContext *ctx, int64_t v0, int64_t v1, int64_t *rza_result) {");
    int decay = value_artifact_offset(add, "rez_decay(&ctx->g_runtime, &ctx->f_P_add);");
    int publish = value_artifact_offset(add, "*rza_result = rza_host_result;");
    int fault_label = value_artifact_offset(add, "rza_fault:\n");
    bool staged = add.contains("int64_t rza_host_result;") &&
        add.contains("(void)p_add(ctx, v0, v1, &rza_host_result);");
    bool add_safe = decay >= 0 && decay < publish && fault_label >= 0 &&
        !add.contains("rez_async_drain") && !add.contains("async_drain_single") &&
        !add[(sz)fault_label..].contains("*rza_result =");
    if (!expect(staged && add_safe,
            "value host stages and publishes only after cleanup")) return 1;
    String fail = artifact_function(library,
        "static bool p_fail(RzaContext *ctx, int64_t v3, int64_t *rza_result) {");
    fault_label = value_artifact_offset(fail, "rza_fault:\n");
    bool fail_safe = fail.len > 0 && fault_label >= 0 &&
        !fail[(sz)fault_label..].contains("*rza_result =");
    if (!expect(fail_safe, "value fault path never publishes its result")) return 1;
    String legacy = emit_lib_artifact("tests/fixtures/library/lib_hello.rza",
        temp_path("value-legacy-library.c"))!;
    if (!expect(legacy.contains("RzaResult rza_greet(RzaContext *ctx)"),
            "zero-value export keeps its context-first form")) return 1;
    return 0;
}

fn int? check_lifecycle_name_rejection(String name) {
    String source = temp_path(string::tformat("reserved-%s.rza", name));
    write_file(source, string::tformat("proc %s:\n    ret\nret\n", name))!;
    String absent = temp_path(string::tformat("reserved-%s-absent.c", name));
    String absent_h = artifact_header_path(absent);
    ProcessResult missing = run_simple({ compiler_path(), source, "--emit-lib", "-o", absent })!;
    String diagnostic = string::tformat(
        "VIOLATION line 1 [STRUCT]: procedure name %s collides with lib host API\n"
        "VIOLATION line 3 [STRUCT]: code after top-level ret", name);
    bool valid = expect(missing.status == 1 && missing.stdout_text.len == 0 &&
        normalize_lines(missing.stderr_text) == diagnostic, "reserved lifecycle diagnostic");
    if (!valid) print_result(missing);
    valid = expect(!path::exists(path::tnew(absent)!) &&
        !path::exists(path::tnew(absent_h)!), "reserved lifecycle creates no artifacts") && valid;
    String existing = temp_path(string::tformat("reserved-%s-existing.c", name));
    String existing_h = artifact_header_path(existing);
    write_file(existing, "old C\n")!;
    write_file(existing_h, "old header\n")!;
    ProcessResult present = run_simple({ compiler_path(), source, "--emit-lib", "-o", existing })!;
    valid = expect(present.status == 1 && present.stdout_text.len == 0 &&
        normalize_lines(present.stderr_text) == diagnostic,
        "reserved lifecycle existing-output diagnostic") && valid;
    char[] old_c = read_file(existing, artifact_output_buf[..])!;
    char[16] old_h_buffer;
    char[] old_h = read_file(existing_h, old_h_buffer[..])!;
    valid = expect((String)old_c == "old C\n" && (String)old_h == "old header\n",
        "reserved lifecycle preserves existing artifacts") && valid;
    return valid ? 0 : 1;
}

fn int? check_lifecycle_name_rejections() {
    if (check_lifecycle_name_rejection("context_init")! != 0) return 1;
    if (check_lifecycle_name_rejection("context_reset")! != 0) return 1;
    io::printn("RESERVED_LIFECYCLE_NAMES_OK (2 programs)");
    return 0;
}

struct BenchmarkResetCase {
    String name;
    String source;
    String host;
    String definition;
    uint expected_resets;
}

fn String artifact_replace_all(String text, String before, String replacement) {
    DString out = dstring::temp();
    String rest = text;
    while (true) {
        sz? found = rest.index_of(before);
        if (catch found) {
            out.append_string(rest);
            break;
        }
        out.append_string(rest[:found]);
        out.append_string(replacement);
        rest = rest[found + before.len..];
    }
    return out.str_view();
}

fn void? write_benchmark_probe_host(BenchmarkResetCase item, String header, String path) {
    char[] original = read_file(item.host, artifact_source_buf[..])!;
    String renamed = artifact_replace_all((String)original,
        "rza_context_reset(", "benchmark_probe_context_reset(");
    renamed = artifact_replace_all(renamed, "rza_reset(", "benchmark_probe_reset(");
    renamed = artifact_replace_all(renamed, "rza_boot(", "benchmark_probe_boot(");
    DString host = dstring::temp();
    host.appendf("#define GENERATED_RZA_HEADER \"%s\"\n", header);
    host.appendf("#define %s 1\n", item.definition);
    host.appendf("#include \"%s\"\n", header);
    host.append_string("RzaResult benchmark_probe_boot(RzaContext *ctx);\n"
        "RzaResult benchmark_probe_reset(RzaContext *ctx);\n"
        "RzaResult benchmark_probe_context_reset(RzaContext *ctx);\n");
    host.append_string(renamed);
    write_file(path, host.str_view())!;
}

fn void? write_benchmark_probe_main(BenchmarkResetCase item, String header, String path) {
    DString probe = dstring::temp();
    probe.appendf("#include <stdint.h>\n#include <stdio.h>\n#include \"%s\"\n", header);
    probe.append_string("static uint64_t boots;\nstatic uint64_t resets;\n"
        "static uint64_t context_resets;\n"
        "RzaResult benchmark_probe_boot(RzaContext *ctx) {\n"
        "    boots++;\n    return rza_boot(ctx);\n}\n"
        "RzaResult benchmark_probe_reset(RzaContext *ctx) {\n"
        "    resets++;\n    return rza_reset(ctx);\n}\n"
        "RzaResult benchmark_probe_context_reset(RzaContext *ctx) {\n"
        "    context_resets++;\n    return rza_context_reset(ctx);\n}\n"
        "void workload_prepare(void);\nuint64_t workload_step(void);\n"
        "int main(void) {\n"
        "    workload_prepare();\n"
        "    uint64_t first = workload_step();\n"
        "    uint64_t second = workload_step();\n");
    probe.appendf("    printf(\"BENCHMARK_PROBE name=%s ", item.name);
    probe.append_string("boot=%llu reset=%llu context_resets=%llu\\n\",\n");
    probe.append_string("        (unsigned long long)boots,\n");
    probe.append_string("        (unsigned long long)resets,\n"
        "        (unsigned long long)context_resets);\n"
        "    if (first != second) return 90;\n");
    probe.appendf("    if (boots != 1 || resets != %d || context_resets != 0) return 91;\n",
        item.expected_resets);
    probe.append_string("    return 0;\n}\n");
    write_file(path, probe.str_view())!;
}

fn int? check_benchmark_reset_case(BenchmarkResetCase item) {
    String generated = temp_path(string::tformat("benchmark-%s.c", item.name));
    emit_lib_artifact(item.source, generated)!;
    String header = artifact_header_path(generated);
    String host = temp_path(string::tformat("benchmark-%s-host.c", item.name));
    String probe = temp_path(string::tformat("benchmark-%s-probe.c", item.name));
    write_benchmark_probe_host(item, header, host)!;
    write_benchmark_probe_main(item, header, probe)!;
    String executable = temp_path(string::tformat("benchmark-%s.exe", item.name));
    ProcessResult compiled = compile_c_sources({ generated, host, probe }, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "benchmark reset probe compilation")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({ executable })!;
    String expected = string::tformat("BENCHMARK_PROBE name=%s boot=1 reset=%d context_resets=0",
        item.name, item.expected_resets);
    if (!expect(runtime.status == 0 && normalize_lines(runtime.stdout_text) == expected &&
            runtime.stderr_text.len == 0, "benchmark exported reset call sequence")) {
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_benchmark_reset_calls() {
    BenchmarkResetCase[] cases = {
        { .name = "async-single", .source = "bench/async_single.rza",
            .host = "bench/rza_async_host.c", .definition = "ASYNC_SINGLE",
            .expected_resets = 2048 },
        { .name = "async-queue", .source = "bench/async_queue.rza",
            .host = "bench/rza_async_host.c", .definition = "ASYNC_QUEUE",
            .expected_resets = 256 },
        { .name = "calls-direct", .source = "bench/calls.rza",
            .host = "bench/rza_calls_host.c", .definition = "CALLS_ABI_DIRECT",
            .expected_resets = 2 },
        { .name = "calls-indirect", .source = "bench/calls.rza",
            .host = "bench/rza_calls_host.c", .definition = "CALLS_ABI_INDIRECT",
            .expected_resets = 2 },
    };
    foreach (item : cases) {
        if (check_benchmark_reset_case(item)! != 0) return 1;
    }
    io::printn("BENCHMARK_RESET_CALLS_OK (4 programs)");
    return 0;
}

fn int artifacts_main() {
    defer (void)cleanup_temp_dir();
    int? status = artifacts_run();
    if (catch status) {
        io::eprintn("DETERMINISTIC_ARTIFACTS FAILED");
        return 1;
    }
    return status;
}

fn int? artifacts_run() {
    assert(ARTIFACT_READ_BYTES_MAX == OUTPUT_BYTES_MAX);
    reset_temp_dir()!;
    if (check_lifecycle_name_rejections()! != 0) return 1;
    if (check_benchmark_reset_calls()! != 0) return 1;
    if (check_repeat_and_change()! != 0) return 1;
    if (check_library_pair_artifacts()! != 0) return 1;
    if (check_paths_and_indexed()! != 0) return 1;
    if (check_context_artifacts()! != 0) return 1;
    if (check_cleanup_exhaustion_artifact()! != 0) return 1;
    if (check_crc_dispatch_artifact()! != 0) return 1;
    if (check_prefix_hoist_artifact()! != 0) return 1;
    if (check_async_drain_artifact()! != 0) return 1;
    if (check_fault_helper_artifact()! != 0) return 1;
    if (check_frame_free_artifact()! != 0) return 1;
    if (check_self_move_artifact()! != 0) return 1;
    if (check_value_library_artifact()! != 0) return 1;
    if (check_numeric8_artifact()! != 0) return 1;
    if (check_numeric16_artifact()! != 0) return 1;
    if (check_numeric32_artifact()! != 0) return 1;
    if (check_numeric64_artifact()! != 0) return 1;
    if (check_float_profile_artifact()! != 0) return 1;
    if (check_float_memory_artifact()! != 0) return 1;
    if (check_float_fault_artifacts()! != 0) return 1;
    if (check_float_fault_mutations()! != 0) return 1;
    if (check_float_rhs_mutations()! != 0) return 1;
    if (check_numeric64_fault_abi()! != 0) return 1;
    io::printn("DETERMINISTIC_ARTIFACTS OK");
    return 0;
}

fn String artifact_body(String text) {
    sz? newline = text.index_of_char('\n');
    if (catch newline) return "";
    return text[newline + 1..];
}

fn int? check_numeric8_artifact() {
    DString source = dstring::temp("cav main, field\nres raw, main, 2\n"
        "med raw_m, raw, main\nmov.i8 input, 0x80\nstore.i8 [raw_m + 0], input\n"
        "load.i8 loaded, [raw_m + 0]\nadd.i8 next, loaded, 1\n"
        "mov.u8 two, 2\ncadd.u8 sum, two, 3\ndiv.i8 quotient, next, 2\n"
        "shl.u8 shifted, sum, 1\nprint quotient\nret\n");
    path::mkdir(path::tnew(temp_path("numeric8-first"))!, true)!;
    path::mkdir(path::tnew(temp_path("numeric8-second"))!, true)!;
    String first_source = temp_path("numeric8-first/input.rza");
    String second_source = temp_path("numeric8-second/renamed.rza");
    write_file(first_source, source.str_view())!;
    write_file(second_source, source.str_view())!;
    String first = dstring::temp(emit_artifact(first_source,
        temp_path("numeric8-first/output.c"))!).str_view();
    String second = emit_artifact(second_source, temp_path("numeric8-second/output.c"))!;
    if (!expect(first == second && first.starts_with(source_prefix(source.str_view())),
            "numeric8 artifact repeat/path hash")) return 1;
    String[] required = {
        "rez_i8_from_bits", "rez_i8_add", "rez_u8_cadd",
        "rez_i8_div_invalid", "rez_shift8_invalid", "rez_u8_shl",
    };
    foreach (needle : required) {
        if (!expect(first.contains(needle), "numeric8 artifact semantic helper")) return 1;
    }
    String legacy_source = "res raw, field, 2\nmed raw_m, raw, field\n"
        "mov input, 255\nstoreb [raw_m + 0], input\nloadb loaded, [raw_m + 0]\n"
        "print loaded\nret\n";
    String typed_source = "res raw, field, 2\nmed raw_m, raw, field\n"
        "mov input, 255\nstore.u8 [raw_m + 0], input\nload.u8 loaded, [raw_m + 0]\n"
        "print loaded\nret\n";
    write_file(temp_path("legacy-byte.rza"), legacy_source)!;
    String legacy = emit_artifact(temp_path("legacy-byte.rza"), temp_path("legacy-byte.c"))!;
    write_file(temp_path("typed-byte.rza"), typed_source)!;
    String typed = emit_artifact(temp_path("typed-byte.rza"), temp_path("typed-byte.c"))!;
    if (!expect(artifact_body(legacy) == artifact_body(typed),
            "legacy and typed byte access bodies differ")) return 1;
    return 0;
}


fn int? check_numeric16_artifact() {
    DString source = dstring::temp("cav main, field\nres raw, main, 4\n"
        "med raw_m, raw, main\nmov.i16 input, 0x8000\nstore.i16 [raw_m + 1], input\n"
        "load.i16 loaded, [raw_m + 1]\nadd.i16 next, loaded, 1\n"
        "mov.u16 two, 2\ncadd.u16 sum, two, 3\ndiv.i16 quotient, next, 2\n"
        "shl.u16 shifted, sum, 1\nprint quotient\nret\n");
    path::mkdir(path::tnew(temp_path("numeric16-first"))!, true)!;
    path::mkdir(path::tnew(temp_path("numeric16-second"))!, true)!;
    String first_source = temp_path("numeric16-first/input.rza");
    String second_source = temp_path("numeric16-second/renamed.rza");
    write_file(first_source, source.str_view())!;
    write_file(second_source, source.str_view())!;
    String first = dstring::temp(emit_artifact(first_source,
        temp_path("numeric16-first/output.c"))!).str_view();
    String second = emit_artifact(second_source, temp_path("numeric16-second/output.c"))!;
    if (!expect(first == second && first.starts_with(source_prefix(source.str_view())),
            "numeric16 artifact repeat/path hash")) return 1;
    String[] required = {
        "memcpy(&value, (char*)p + 1, 2)", "memcpy((char*)p + 1, &value, 2)",
        "v1 = rez_i16_from_bits(value)",
        "rez_i16_add", "rez_u16_cadd", "rez_i16_div_invalid",
        "rez_shift16_invalid", "rez_u16_shl",
    };
    foreach (needle : required) {
        if (!expect(first.contains(needle), "numeric16 artifact semantic helper")) return 1;
    }
    return 0;
}

fn int? check_numeric32_artifact() {
    DString source = dstring::temp("cav main, field\nres raw, main, 8\n"
        "med raw_m, raw, main\nmov.i32 input, 0x80000000\nstore.i32 [raw_m + 1], input\n"
        "load.i32 loaded, [raw_m + 1]\nadd.i32 next, loaded, 1\n"
        "mov.u32 two, 2\ncadd.u32 sum, two, 3\ndiv.i32 quotient, next, 2\n"
        "shl.u32 shifted, sum, 1\nprint quotient\nret\n");
    path::mkdir(path::tnew(temp_path("numeric32-first"))!, true)!;
    path::mkdir(path::tnew(temp_path("numeric32-second"))!, true)!;
    String first_source = temp_path("numeric32-first/input.rza");
    String second_source = temp_path("numeric32-second/renamed.rza");
    write_file(first_source, source.str_view())!;
    write_file(second_source, source.str_view())!;
    String first = dstring::temp(emit_artifact(first_source,
        temp_path("numeric32-first/output.c"))!).str_view();
    String second = emit_artifact(second_source, temp_path("numeric32-second/output.c"))!;
    if (!expect(first == second && first.starts_with(source_prefix(source.str_view())),
            "numeric32 artifact repeat/path hash")) return 1;
    String[] exact_access = {
        "memcpy(&value, (char*)p + 1, 4)", "memcpy((char*)p + 1, &value, 4)",
        "v1 = rez_i32_from_bits(value)",
    };
    foreach (needle : exact_access) {
        if (!expect(first.contains(needle), "numeric32 artifact exact four-byte access")) {
            return 1;
        }
    }
    String[] guards = {
        "rez_i32_add", "rez_u32_cadd", "rez_i32_div_invalid",
        "rez_shift32_invalid", "rez_u32_shl",
    };
    foreach (needle : guards) {
        if (!expect(first.contains(needle), "numeric32 artifact semantic guard")) return 1;
    }
    return 0;
}

fn int? check_numeric64_artifact() {
    DString source = dstring::temp("cav main, field\nres raw, main, 16\n"
        "med raw_m, raw, main\nmov.u64 input, 0xffffffffffffffff\nstore.u64 [raw_m + 1], input\n"
        "load.u64 loaded, [raw_m + 1]\nadd.i64 next, loaded, 1\n"
        "mov.u64 two, 2\ncadd.u64 sum, two, 3\ndiv.i64 quotient, next, 2\n"
        "shl.u64 shifted, sum, 1\nprint quotient\nret\n");
    path::mkdir(path::tnew(temp_path("numeric64-first"))!, true)!;
    path::mkdir(path::tnew(temp_path("numeric64-second"))!, true)!;
    String first_source = temp_path("numeric64-first/input.rza");
    String second_source = temp_path("numeric64-second/renamed.rza");
    write_file(first_source, source.str_view())!;
    write_file(second_source, source.str_view())!;
    String first = dstring::temp(emit_artifact(first_source,
        temp_path("numeric64-first/output.c"))!).str_view();
    String second = emit_artifact(second_source, temp_path("numeric64-second/output.c"))!;
    if (!expect(first == second && first.starts_with(source_prefix(source.str_view())),
            "numeric64 artifact repeat/path hash")) return 1;
    String[] exact_access = {
        "memcpy(&value, (char*)p + 1, 8)", "memcpy((char*)p + 1, &v0, 8)",
        "v1 = rez_u64_from_bits(value)",
    };
    foreach (needle : exact_access) {
        if (!expect(first.contains(needle), "numeric64 artifact exact eight-byte access")) {
            return 1;
        }
    }
    String[] guards = {
        "rez_i64_add", "rez_u64_cadd", "rez_i64_div_invalid",
        "rez_shift64_invalid", "rez_u64_shl",
    };
    foreach (needle : guards) {
        if (!expect(first.contains(needle), "numeric64 artifact semantic guard")) return 1;
    }
    return 0;
}


struct Numeric64FaultCase {
    String name;
    String code;
    int line;
    String cell;
    String out_cell;
    int guard_offset;
}

fn int? check_numeric64_fault_case(Numeric64FaultCase item) {
    String source = string::tformat("tests/fixtures/numeric64/%s.rza", item.name);
    String generated = temp_path(string::tformat("%s-lib.c", item.name));
    DString code = dstring::temp(emit_lib_artifact(source, generated)!);
    DString host = dstring::temp();
    host.appendf("#define NUMERIC64_EXPECTED_CODE %s\n", item.code);
    host.appendf("#define NUMERIC64_EXPECTED_LINE %d\n", item.line);
    if (item.cell.len > 0) {
        append_cell_accessor(&code, "numeric64_test_data_cell", item.cell);
        host.append_string("void *numeric64_test_data_cell(RzaContext *ctx);\n");
        host.append_string("#define NUMERIC64_DATA_CELL numeric64_test_data_cell(&ctx)\n");
    }
    if (item.out_cell.len > 0) {
        append_cell_accessor(&code, "numeric64_test_out_cell", item.out_cell);
        host.append_string("void *numeric64_test_out_cell(RzaContext *ctx);\n");
        host.append_string("#define NUMERIC64_OUT_CELL numeric64_test_out_cell(&ctx)\n");
    }
    if (item.guard_offset > 0) {
        host.appendf("#define NUMERIC64_GUARD_OFFSET %d\n", item.guard_offset);
    }
    char[] host_body = read_file("tests/host/numeric64_fault_host.c", artifact_source_buf[..])!;
    host.append_string((String)host_body);
    write_file(generated, code.str_view())!;
    String host_path = temp_path(string::tformat("%s-host.c", item.name));
    String executable = temp_path(string::tformat("%s-driver.exe", item.name));
    write_library_host(host_path, artifact_header_path(generated), host.str_view())!;
    ProcessResult compiled = compile_c_sources({ generated, host_path }, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "numeric64 ABI fault compilation")) {
        io::eprintn(item.name);
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({ executable })!;
    if (!expect(runtime.status == 0 && runtime.stdout_text.len == 0 &&
            runtime.stderr_text.len == 0, "numeric64 ABI fault result or canary")) {
        io::eprintn(item.name);
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_numeric64_fault_abi() {
    Numeric64FaultCase[] cases = {
        { .name = "numeric64_cadd_i64_overflow", .code = "RZA_FAULT_ARITHMETIC_OVERFLOW",
            .line = 2 },
        { .name = "numeric64_cinc_i64_overflow", .code = "RZA_FAULT_ARITHMETIC_OVERFLOW",
            .line = 2 },
        { .name = "numeric64_cdec_u64_underflow", .code = "RZA_FAULT_ARITHMETIC_OVERFLOW",
            .line = 2 },
        { .name = "numeric64_div_i64_min_minus_one", .code = "RZA_FAULT_DIVISION",
            .line = 2 },
        { .name = "numeric64_div_u64_zero", .code = "RZA_FAULT_DIVISION", .line = 3 },
        { .name = "numeric64_shift_i64_negative", .code = "RZA_FAULT_SHIFT", .line = 2 },
        { .name = "numeric64_shift_u64_sixty_four", .code = "RZA_FAULT_SHIFT", .line = 2 },
        { .name = "numeric64_checked_index_attack", .code = "RZA_FAULT_ARITHMETIC_OVERFLOW",
            .line = 4, .cell = "c_data" },
        { .name = "numeric64_checked_index_proc", .code = "RZA_FAULT_ARITHMETIC_OVERFLOW",
            .line = 5, .cell = "c_data" },
        { .name = "numeric64_checked_index_sync", .code = "RZA_FAULT_ARITHMETIC_OVERFLOW",
            .line = 5, .cell = "c_data" },
        { .name = "numeric64_checked_index_async", .code = "RZA_FAULT_OUT_OF_BOUNDS",
            .line = 5, .cell = "c_data", .out_cell = "c_out", .guard_offset = 8 },
        { .name = "numeric64_async_overflow", .code = "RZA_FAULT_ARITHMETIC_OVERFLOW",
            .line = 5, .cell = "c_result", .out_cell = "c_async_out" },
    };
    int failures = 0;
    foreach (item : cases) {
        if (check_numeric64_fault_case(item)! != 0) failures++;
    }
    if (!expect(failures == 0, "numeric64 ABI fault cases")) return 1;
    io::printn("NUMERIC64_ABI_FAULTS OK (12 programs)");
    return 0;
}


const String FLOAT_MEMORY_SOURCE = "res data, field, 32\n"
    "med data_m, data, field\nproc canonical(data_m: rw):\n"
    "    mov input, -1\n    mov.f32 single, input\n    store [data_m + 0], single\n"
    "    mov.f32 other, 0x3f800000\n    store.f32 [data_m + 8], other\n"
    "    mov.f64 double, 0x3ff0000000000000\n    store.f64 [data_m + 16], double\n"
    "    ret\n";

const String FLOAT_MEMORY_HOST = "\nstatic int float_memory_fail(const char *name) {\n"
    "    printf(\"%s\\r\\n\", name);\n    return 1;\n}\n\n"
    "int main(void) {\n"
    "    static RzaContext ctx;\n    rza_context_init(&ctx);\n"
    "    RzaResult result = rza_boot(&ctx);\n"
    "    if (result.code != RZA_OK) return float_memory_fail(\"BOOT\");\n"
    "    unsigned char *data = rza_deref_cell(&ctx, rza_med_data_m(&ctx));\n"
    "    if (data == NULL) return float_memory_fail(\"DATA\");\n"
    "    memset(data, 0x5a, 32);\n"
    "    result = rza_canonical(&ctx);\n"
    "    if (result.code != RZA_OK) return float_memory_fail(\"CALL\");\n"
    "    uint64_t container;\n"
    "    memcpy(&container, data, sizeof(container));\n"
    "    if (container != UINT64_C(0x00000000ffffffff)) {\n"
    "        return float_memory_fail(\"F32_UPPER\");\n"
    "    }\n"
    "    uint32_t single;\n"
    "    memcpy(&single, data + 8, sizeof(single));\n"
    "    if (single != UINT32_C(0x3f800000)) return float_memory_fail(\"F32_BITS\");\n"
    "    if (data[12] != 0x5a) return float_memory_fail(\"F32_CANARY\");\n"
    "    uint64_t word;\n"
    "    memcpy(&word, data + 16, sizeof(word));\n"
    "    if (word != UINT64_C(0x3ff0000000000000)) {\n"
    "        return float_memory_fail(\"F64_BITS\");\n"
    "    }\n"
    "    if (data[24] != 0x5a) return float_memory_fail(\"F64_CANARY\");\n"
    "    return 0;\n}\n";

fn String float_artifact_replace(String text, String needle, String replacement, bool* changed) {
    DString out = dstring::temp();
    sz? found = text.index_of(needle);
    if (catch found) {
        *changed = false;
        return text;
    }
    out.append_string(text[:found]);
    out.append_string(replacement);
    out.append_string(text[found + needle.len..]);
    *changed = true;
    return out.str_view();
}

fn String artifact_basename(String path) {
    sz start = 0;
    for (sz i = 0; i < path.len; i++) {
        if (path[i] == '/' || path[i] == '\\') start = i + 1;
    }
    return path[start..];
}

fn void? write_library_host(String path, String header_path, String body) {
    DString host = dstring::temp("#include \"");
    host.append(header_path);
    host.append_string("\"\n");
    host.append_string(body);
    write_file(path, host.str_view())!;
}

fn void append_cell_accessor(DString* library, String function, String member) {
    library.appendf("\nvoid *%s(RzaContext *ctx) {\n    return ctx->%s;\n}\n",
        function, member);
}

fn String? write_library_variant(String directory, String generated_path, String library) {
    String original_h = artifact_header_path(generated_path);
    String variant_h = string::tformat("%s/%s", directory, artifact_basename(original_h));
    char[] header = read_file(original_h, artifact_output_buf[..])!;
    write_file(variant_h, (String)header)!;
    write_file(string::tformat("%s/library.c", directory), library)!;
    return variant_h;
}

fn int? run_float_memory_driver(String library, String name, String expected) {
    String source = temp_path(string::tformat("%s.c", name));
    String host_path = temp_path(string::tformat("%s-host.c", name));
    String executable = temp_path(string::tformat("%s.exe", name));
    write_file(source, library)!;
    DString host = dstring::temp("#include <stdio.h>\n#include <string.h>\n");
    host.append_string(FLOAT_MEMORY_HOST);
    write_library_host(host_path, temp_path("float-memory.h"), host.str_view())!;
    ProcessResult compiled = compile_c_sources({ source, host_path }, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "float memory driver compilation")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({ executable })!;
    bool clean = expected.len == 0;
    bool valid = clean ? runtime.status == 0 && runtime.stdout_text.len == 0
        : runtime.status == 1 && normalize_lines(runtime.stdout_text) == normalize_lines(expected);
    if (!expect(valid && runtime.stderr_text.len == 0, "float memory observation")) {
        io::eprintn(name);
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_float_memory_mutation(String library, String name, String before,
        String after, String expected) {
    bool changed;
    String mutated = float_artifact_replace(library, before, after, &changed);
    if (!expect(changed, "float memory mutation anchor")) return 1;
    return run_float_memory_driver(mutated, name, expected);
}

fn int? check_float_memory_artifact() {
    String source = temp_path("float-memory.rza");
    write_file(source, FLOAT_MEMORY_SOURCE)!;
    String library = emit_lib_artifact(source, temp_path("float-memory.c"))!;
    if (run_float_memory_driver(library, "float-memory-clean", "")! != 0) return 1;
    if (check_float_memory_mutation(library, "float-memory-upper",
            "v1 = rez_f32_from_bits((uint64_t)v0);", "v1 = v0;",
            "F32_UPPER\n")! != 0) return 1;
    String f32_before = "{ uint32_t value = (uint32_t)rez_i64_bits(v2);\n"
        "        memcpy((char*)p_data_m + 8, &value, 4);";
    String f32_after = "{ uint64_t value[2] = { rez_i64_bits(v2), 0 };\n"
        "        memcpy((char*)p_data_m + 8, &value, 8);";
    if (check_float_memory_mutation(library, "float-memory-wide32", f32_before,
            f32_after, "F32_CANARY\n")! != 0) return 1;
    String f64_before = "{ uint64_t value = (uint64_t)rez_i64_bits(v3);\n"
        "        memcpy((char*)p_data_m + 16, &value, 8);";
    String f64_after = "{ uint64_t value[2] = { rez_i64_bits(v3), 0 };\n"
        "        memcpy((char*)p_data_m + 16, &value, 16);";
    if (check_float_memory_mutation(library, "float-memory-wide64", f64_before,
            f64_after, "F64_CANARY\n")! != 0) return 1;
    io::printn("FLOAT_MEMORY_ABI OK (4 programs)");
    return 0;
}


struct FloatFaultCase {
    String name;
    String source;
    int line;
    String data_cell;
    uint data_size;
    ulong data_expected;
    int callback_offset;
    String out_cell;
    String out_mediator;
}

fn void? prepare_float_fault_driver(DString* code, DString* host, FloatFaultCase item) {
    host.append_string("#define FLOAT_EXPECTED_CODE RZA_FAULT_ARITHMETIC_OVERFLOW\n");
    host.appendf("#define FLOAT_EXPECTED_LINE %d\n", item.line);
    if (item.data_cell.len > 0) {
        append_cell_accessor(code, "float_test_data_cell", item.data_cell);
        host.append_string("void *float_test_data_cell(RzaContext *ctx);\n");
        host.append_string("#define FLOAT_DATA_CELL float_test_data_cell(&ctx)\n");
        host.appendf("#define FLOAT_DATA_SIZE %d\n", item.data_size);
        host.appendf("#define FLOAT_DATA_EXPECTED UINT64_C(0x%016x)\n", item.data_expected);
    }
    if (item.callback_offset > 0) {
        host.appendf("#define FLOAT_CALLBACK_OFFSET %d\n", item.callback_offset);
    }
    if (item.out_cell.len > 0) {
        append_cell_accessor(code, "float_test_out_cell", item.out_cell);
        host.append_string("void *float_test_out_cell(RzaContext *ctx);\n");
        host.append_string("#define FLOAT_OUT_CELL float_test_out_cell(&ctx)\n");
    }
    if (item.out_mediator.len > 0) {
        host.appendf("#define FLOAT_OUT_MEDIATOR %s\n", item.out_mediator);
    }
    char[] body = read_file("tests/host/float_fault_host.c", artifact_source_buf[..])!;
    host.append_string((String)body);
}

fn int? run_float_fault_driver(FloatFaultCase item, String library,
        String header, String variant, bool clean, String generated_path) {
    String directory = temp_path(string::tformat("%s-%s", item.name, variant));
    path::mkdir(path::tnew(directory)!, true)!;
    DString code = dstring::temp(library);
    DString host = dstring::temp();
    prepare_float_fault_driver(&code, &host, item)!;
    String variant_h = write_library_variant(directory, generated_path, code.str_view())!;
    String host_path = string::tformat("%s/host.c", directory);
    write_library_host(host_path, variant_h, host.str_view())!;
    if (header.len > 0) {
        write_file(string::tformat("%s/rez3ext.h", directory), string::tformat("%s\n", header))!;
    }
    String library_path = string::tformat("%s/library.c", directory);
    String executable = string::tformat("%s/driver.exe", directory);
    ProcessResult compiled = compile_c_sources({ library_path, host_path }, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "float fault driver compilation")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({ executable })!;
    bool valid = clean ? runtime.status == 0 && runtime.stdout_text.len == 0 &&
        runtime.stderr_text.len == 0 : runtime.status != 0;
    if (!expect(valid, clean ? "float fault clean driver" : "float fault mutation mismatch")) {
        io::eprintn(item.name);
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_float_fault_case(FloatFaultCase item) {
    String generated = temp_path(string::tformat("%s.c", item.name));
    String library = emit_lib_artifact(item.source, generated)!;
    if (run_float_fault_driver(item, library, "", "clean", true, generated)! != 0) return 1;
    return 0;
}

fn int? check_float_fault_mutation(FloatFaultCase item, String header_before,
        String header_after, String guard_before, String guard_after, String variant) {
    String generated = temp_path(string::tformat("%s-mutant.c", item.name));
    String library = emit_lib_artifact(item.source, generated)!;
    String header = "";
    if (header_before.len > 0) {
        char[] original = read_file("include/rza/rez3ext.h", artifact_source_buf[..])!;
        bool changed;
        header = float_artifact_replace(normalize_lines((String)original),
            header_before, header_after, &changed);
        if (!expect(changed, "float fault header mutation anchor")) return 1;
    }
    if (guard_before.len > 0) {
        bool changed;
        library = float_artifact_replace(library, guard_before, guard_after, &changed);
        if (!expect(changed, "float fault guard mutation anchor")) return 1;
    }
    return run_float_fault_driver(item, library, header, variant, false, generated);
}

fn int? check_float_fault_artifacts() {
    FloatFaultCase invalid = {
        .name = "float-cvt-invalid", .source = "tests/fixtures/core/float_cvt_invalid.rza",
        .line = 5, .data_cell = "c_data", .data_size = 16, .callback_offset = 4,
    };
    FloatFaultCase asynchronous = {
        .name = "float-cvt-async", .source = "tests/fixtures/async/float_cvt_async_overflow.rza",
        .line = 7, .data_cell = "c_data", .data_size = 8,
        .data_expected = 0x7f800000, .out_cell = "c_out", .out_mediator = "rza_med_out_m",
    };
    if (check_float_fault_case(invalid)! != 0) return 1;
    if (check_float_fault_case(asynchronous)! != 0) return 1;
    String lower_path = temp_path("float-cvt-lower.rza");
    write_file(lower_path, "mov.f32 input, 0xc3010000\ncvt.i8.f32 result, input\nret\n")!;
    FloatFaultCase lower = { .name = "float-cvt-lower", .source = lower_path, .line = 2 };
    if (check_float_fault_case(lower)! != 0) return 1;
    String upper_path = temp_path("float-cvt-upper.rza");
    write_file(upper_path, "mov.f32 input, 0x5f800000\ncvt.u64.f32 result, input\nret\n")!;
    FloatFaultCase upper = { .name = "float-cvt-upper", .source = upper_path, .line = 2 };
    if (check_float_fault_case(upper)! != 0) return 1;
    String[] names = { "float-cvt-next32", "float-cvt-next64", "float-cvt-next64-f64" };
    String[] sources = {
        "mov.f32 first, 0xcf000001\ncvt.i32.f32 second, first\nret\n",
        "mov.f32 third, 0xdf000001\ncvt.i64.f32 fourth, third\nret\n",
        "mov.f64 fifth, 0xc3e0000000000001\ncvt.i64.f64 sixth, fifth\nret\n",
    };
    for (usz i = 0; i < names.len; i++) {
        String source = temp_path(string::tformat("%s.rza", names[i]));
        write_file(source, sources[i])!;
        FloatFaultCase item = { .name = names[i], .source = source, .line = 2 };
        if (check_float_fault_case(item)! != 0) return 1;
    }
    return 0;
}

fn int? check_float_fault_mutations() {
    FloatFaultCase invalid = {
        .name = "float-cvt-invalid", .source = "tests/fixtures/core/float_cvt_invalid.rza",
        .line = 5, .data_cell = "c_data", .data_size = 16, .callback_offset = 4,
    };
    String finite_before = "static bool rez_f32_to_i32(int64_t container, int64_t *out) {\n"
        "    assert(out != NULL);\n    if (!rez_f32_finite(container)) return true;";
    String finite_after = "static bool rez_f32_to_i32(int64_t container, int64_t *out) {\n"
        "    assert(out != NULL);\n    if (false) return true;";
    if (check_float_fault_mutation(invalid, finite_before, finite_after, "", "",
            "finite")! != 0) return 1;
    FloatFaultCase lower = {
        .name = "float-cvt-lower", .source = temp_path("float-cvt-lower.rza"), .line = 2,
    };
    if (check_float_fault_mutation(lower, "value <= -129.0f", "value < -129.0f",
            "", "", "lower")! != 0) return 1;
    FloatFaultCase upper = {
        .name = "float-cvt-upper", .source = temp_path("float-cvt-upper.rza"), .line = 2,
    };
    if (check_float_fault_mutation(upper, "value >= 0x1p64f", "value > 0x1p64f",
            "", "", "upper")! != 0) return 1;
    if (check_float_fault_mutation(invalid, "", "", "if (rez_f32_to_i32(",
            "if (v1 && rez_f32_to_i32(", "guard")! != 0) return 1;
    io::printn("FLOAT_CONVERSION_FAULTS OK (11 programs)");
    return 0;
}


fn int? run_float_rhs_program(String generated, String name, String expected,
        bool require_match) {
    String executable = temp_path(string::tformat("%s.exe", name));
    ProcessResult compiled = compile_c(generated, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "float RHS mutation compilation")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({ executable })!;
    String actual = normalize_lines(runtime.stdout_text);
    String wanted = normalize_lines(expected);
    bool output_ok = require_match ? actual == wanted : actual != wanted;
    if (!expect(runtime.status == 0 && runtime.stderr_text.len == 0 && output_ok,
            "float RHS mutation observation")) {
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_float_rhs_mutation(String source_text, String name) {
    String source = temp_path(string::tformat("%s.rza", name));
    write_file(source, source_text)!;
    String generated_path = temp_path(string::tformat("%s.c", name));
    String generated = emit_artifact(source, generated_path)!;
    if (run_float_rhs_program(generated_path, string::tformat("%s-clean", name),
            "1077936128\r\n", true)! != 0) return 1;
    bool changed;
    String mutated = float_artifact_replace(generated, "rez_f32_add", "rez_f32_sub", &changed);
    if (!expect(changed, "float RHS mutation anchor")) return 1;
    String mutant_path = temp_path(string::tformat("%s-mutant.c", name));
    write_file(mutant_path, mutated)!;
    return run_float_rhs_program(mutant_path, string::tformat("%s-mutant", name),
        "1077936128\r\n", false);
}

fn int? check_float_rhs_mutations() {
    if (check_float_rhs_mutation("mov.f32 input, 0x3f800000\n"
            "add.f32 result, input, 0x40000000\nprint result\nret\n",
            "float-rhs-immediate")! != 0) return 1;
    if (check_float_rhs_mutation("mov.f32 first, 0x3f800000\n"
            "mov.f32 second, 0x40000000\nadd.f32 result, first, second\nprint result\nret\n",
            "float-rhs-register")! != 0) return 1;
    io::printn("FLOAT_RHS_MUTATIONS OK (4 programs)");
    return 0;
}


fn bool float_pragmas_before_runtime(String text) {
    String[] markers = {
        "#include <float.h>", "#pragma clang fp reassociate(off)",
        "#pragma GCC optimize (\"fp-contract=off\")", "#pragma float_control(precise, on)",
        "#if defined(_MSC_VER) && !defined(__clang__)",
    };
    foreach (marker : markers) {
        sz? position = text.index_of(marker);
        sz? runtime = text.index_of("#include \"rez3ext.h\"");
        if (catch position) return false;
        if (catch runtime) return false;
        if (position >= runtime) return false;
    }
    return true;
}

fn int? check_float_profile_artifact() {
    String legacy = emit_artifact("tests/fixtures/core/mov_self.rza",
        temp_path("legacy-without-float.c"))!;
    if (!expect(!legacy.contains("#include <float.h>") &&
            !legacy.contains("FLT_EVAL_METHOD") && !legacy.contains("fp reassociate"),
            "legacy generated C must not acquire strict FP guards")) return 1;
    String unaligned = emit_artifact("tests/fixtures/core/float_unaligned.rza",
        temp_path("float-exact-access.c"))!;
    if (!expect(float_pragmas_before_runtime(unaligned),
            "floating pragmas must precede runtime helpers")) return 1;
    char[] probe = read_file("tests/host/fp_toolchain_probe.c", artifact_source_buf[..])!;
    if (!expect(float_pragmas_before_runtime((String)probe),
            "probe pragmas must precede runtime helpers")) return 1;
    if (!expect(unaligned.contains("#include <float.h>") &&
            unaligned.contains("#pragma GCC optimize (\"fp-contract=off\")") &&
            unaligned.contains("memcpy((char*)p + 1, &value, 4)") &&
            unaligned.contains("memcpy((char*)p + 9, &value, 8)"),
            "float strict profile or exact-width access")) return 1;
    String conversion = emit_artifact("tests/fixtures/core/float_cvt_invalid.rza",
        temp_path("float-conversion-guard.c"))!;
    if (!expect(conversion.contains("if (rez_f32_to_i32(v0, &v1))") &&
            conversion.contains("\"invalid conversion\""),
            "float conversion guard artifact")) return 1;
    io::printn("FLOAT_ARTIFACT_PROFILE OK");
    return 0;
}
