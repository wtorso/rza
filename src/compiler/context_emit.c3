module rez3asm;

fn String context_expr(String name) {
    return cat({ "ctx->", name });
}

fn String cell_expr(int ci) {
    return context_expr(cells[ci].cname);
}

fn String med_expr(int mi) {
    if (med_is_formal_root(mi)) return meds[mi].cname;
    return context_expr(meds[mi].cname);
}

fn String view_expr(int mi, String kind) {
    return context_expr(view_snapshot_name(mi, kind));
}

fn void emit_context_view_storage(Output* out, int mi) {
    out.appendf("    uint64_t %s;\n", view_snapshot_name(mi, "off"));
    out.appendf("    uint64_t %s;\n", view_snapshot_name(mi, "len"));
    out.appendf("    uint64_t %s;\n", view_snapshot_name(mi, "next_off"));
    out.appendf("    uint64_t %s;\n", view_snapshot_name(mi, "next_len"));
    out.appendf("    bool %s;\n", view_snapshot_name(mi, "init"));
}

fn void emit_context_frame_storage(Output* out, int fi) {
    Frame* frame = &frames[fi];
    assert(frame.cname.len > 0);
    assert(frame.cap >= 64 && frame.cap <= ARENA_FRAME_MAX);
    assert(frame.scope >= 0);
    if (frame.is_field) {
        out.append_string("    RezCavity S_field;\n    RezCavity *f_field;\n");
        out.appendf("    _Alignas(REZ_ALIGNMENT) char A_field[%d];\n", frame.cap);
        return;
    }
    if (frame.is_procframe) {
        out.appendf("    RezCavity %s;\n", frame.cname);
    } else {
        out.appendf("    RezCavity S_%s;\n", frame.cname);
        out.appendf("    RezCavity *%s;\n", frame.cname);
    }
    out.appendf("    _Alignas(REZ_ALIGNMENT) char A_%s[%d];\n", frame.cname, frame.cap);
}

fn void emit_context_cell_storage(Output* out) {
    for (sz i = 0; i < cells.len(); i++) {
        assert(cells[i].owner >= 0 && cells[i].owner < (int)frames.len());
        assert(cells[i].home >= 0 && cells[i].home < (int)frames.len());
        out.appendf("    void *%s;\n", cells[i].cname);
    }
}

fn void emit_context_med_storage(Output* out) {
    for (sz i = 0; i < meds.len(); i++) {
        assert(meds[i].cname.len > 0);
        if (med_is_formal_root((int)i)) continue;
        if (!med_has_symbolic_extent((int)i)) {
            assert(meds[i].cell >= 0 && meds[i].cell < (int)cells.len());
            assert(meds[i].gen > 0);
        }
        out.appendf("    RezCellMed %s;\n", meds[i].cname);
        if (meds[i].view_source >= 0) emit_context_view_storage(out, (int)i);
    }
}

fn void emit_context_async_storage(Output* out) {
    for (sz i = 0; i < cascades.len(); i++) {
        Cascade* cascade = &cascades[i];
        if (!cascade.is_async) continue;
        out.appendf("    AcState_%d ac_state_%d;\n", cascade.seq, cascade.seq);
        out.appendf("    bool ac_pending_%d;\n", cascade.seq);
        out.appendf("    uint32_t ac_out_gen_%d;\n", cascade.seq);
    }
}

fn void emit_context_definition(Output* out) {
    for (sz i = 0; i < cascades.len(); i++) {
        if (cascades[i].is_async) emit_async_state_decl(out, &cascades[i]);
    }
    out.append_string("#define RZA_CONTEXT_READY 0u\n#define RZA_CONTEXT_BOOTED 1u\n");
    out.append_string("#define RZA_CONTEXT_BOOT_FAILED 2u\n");
    out.append_string("#define RZA_CONTEXT_EXHAUSTED 3u\n#define RZA_CONTEXT_IDLE 0u\n");
    out.append_string("#define RZA_CONTEXT_EXECUTING 1u\n#define RZA_CONTEXT_DRAINING 2u\n");
    out.append_string("#define RZA_CONTEXT_RESETTING 3u\n");
    out.append_string("/* Initialize once; an initialized context must stay at its address. */\n");
    out.append_string("#if defined(_MSC_VER)\n#pragma warning(push)\n");
    out.append_string("#pragma warning(disable: 4324)\n#endif\n");
    out.append_string("/* Aligned arena storage intentionally pads RzaContext. */\n");
    out.append_string("typedef struct RzaContext {\n");
    out.append_string("    RezContext g_runtime;\n    RzaResult g_result;\n");
    out.append_string("    RzaDiagnosticHandler g_diag;\n    void *g_diag_context;\n");
    out.append_string("    struct RzaContext *g_self;\n    uint64_t g_epoch;\n");
    out.append_string("    uint32_t g_state;\n    uint32_t g_activity;\n");
    for (sz i = 0; i < frames.len(); i++) emit_context_frame_storage(out, (int)i);
    emit_context_cell_storage(out);
    emit_context_med_storage(out);
    emit_context_async_storage(out);
    out.append_string("    RezAsyncQueue g_async;\n} RzaContext;\n");
    out.append_string("#if defined(_MSC_VER)\n#pragma warning(pop)\n#endif\n\n");
}

fn void emit_library_public_declarations(Output* out) {
    for (sz i = 0; i < procs.len(); i++) {
        Proc* p = &procs[i];
        out.append_string("RzaResult ");
        emit_proc_signature(out, p, cat({ "rza_", p.name }));
        out.append_string(";\n");
    }
    out.append_string("void rza_context_init(RzaContext *ctx);\n");
    out.append_string("RzaResult rza_context_reset(RzaContext *ctx);\n");
    out.append_string("RzaResult rza_boot(RzaContext *ctx);\n");
    for (sz i = 0; i < frames.len(); i++) {
        out.appendf("RezCavity *rza_frame_%s(RzaContext *ctx);\n", frames[i].name);
    }
    for (sz i = 0; i < meds.len(); i++) {
        if (med_has_symbolic_extent((int)i)) continue;
        out.appendf("RzaMediator rza_med_%s(RzaContext *ctx);\n", meds[i].name);
    }
    out.append_string("RzaMediator rza_med_ro(RzaMediator mediator);\n");
    out.append_string("uint32_t rza_rez3ext_abi(void);\n");
    out.append_string("void rza_set_diagnostic_handler(RzaContext *ctx,\n");
    out.append_string("    RzaDiagnosticHandler handler, void *context);\n");
    out.append_string("RzaAwaitResult rza_await(RzaContext *ctx);\n");
    out.append_string("void *rza_arena_alloc(RzaContext *ctx, RezCavity *cavity,\n");
    out.append_string("    uint64_t size);\n");
    out.append_string("void *rza_deref_cell(RzaContext *ctx, RzaMediator mediator);\n");
}

fn void emit_context_clear_program(Output* out) {
    out.append_string("static void rez3asm_context_clear(RzaContext *ctx) {\n");
    out.append_string("    RzaDiagnosticHandler diagnostic = ctx->g_diag;\n");
    out.append_string("    void *diagnostic_context = ctx->g_diag_context;\n");
    out.append_string("    uint32_t next_generation = ctx->g_runtime.next_generation;\n");
    out.append_string("    int32_t crc32c_hw = ctx->g_runtime.crc32c_hw;\n");
    out.append_string("    uint64_t epoch = ctx->g_epoch;\n");
    out.append_string("    uint32_t activity = ctx->g_activity;\n");
    for (sz i = 0; i < cascades.len(); i++) {
        if (!cascades[i].is_async) continue;
        out.appendf("    uint32_t out_generation_%d = ctx->ac_out_gen_%d;\n",
            cascades[i].seq, cascades[i].seq);
    }
    out.append_string("    memset(ctx, 0, sizeof(*ctx));\n");
    out.append_string("    ctx->g_diag = diagnostic;\n");
    out.append_string("    ctx->g_diag_context = diagnostic_context;\n");
    out.append_string("    ctx->g_runtime.next_generation = next_generation;\n");
    out.append_string("    ctx->g_runtime.crc32c_hw = crc32c_hw;\n");
    out.append_string("    ctx->g_epoch = epoch;\n    ctx->g_activity = activity;\n");
    out.append_string("    ctx->g_self = ctx;\n");
    for (sz i = 0; i < frames.len(); i++) {
        Frame* frame = &frames[i];
        if (frame.is_procframe) continue;
        String pointer = frame.is_field ? "f_field" : frame.cname;
        String storage = frame.is_field ? "S_field" : cat({ "S_", frame.cname });
        out.appendf("    ctx->%s = &ctx->%s;\n", pointer, storage);
    }
    for (sz i = 0; i < cascades.len(); i++) {
        if (!cascades[i].is_async) continue;
        out.appendf("    ctx->ac_out_gen_%d = out_generation_%d;\n",
            cascades[i].seq, cascades[i].seq);
    }
    out.append_string("}\n\n");
}

fn void emit_context_init(Output* out) {
    out.append_string("void rza_context_init(RzaContext *ctx) {\n");
    out.append_string("    if (ctx == NULL) return;\n");
    out.append_string("    memset(ctx, 0, sizeof(*ctx));\n");
    out.append_string("    ctx->g_self = ctx;\n    ctx->g_epoch = 1;\n");
    out.append_string("    ctx->g_runtime.next_generation = 1;\n");
    out.append_string("    ctx->g_runtime.crc32c_hw = -1;\n");
    for (sz i = 0; i < frames.len(); i++) {
        Frame* frame = &frames[i];
        if (frame.is_procframe) continue;
        String pointer = frame.is_field ? "f_field" : frame.cname;
        String storage = frame.is_field ? "S_field" : cat({ "S_", frame.cname });
        out.appendf("    ctx->%s = &ctx->%s;\n", pointer, storage);
    }
    for (sz i = 0; i < cascades.len(); i++) {
        if (!cascades[i].is_async) continue;
        out.appendf("    ctx->ac_out_gen_%d = 1;\n", cascades[i].seq);
    }
    out.append_string("}\n\n");
}

fn void emit_context_exhausted_reset(Output* out) {
    out.append_string("    if (ctx->g_epoch == UINT64_MAX) {\n");
    out.append_string("        rez3asm_context_clear(ctx);\n");
    out.append_string("        ctx->g_state = RZA_CONTEXT_EXHAUSTED;\n");
    out.append_string("        ctx->g_result = (RzaResult){ RZA_FAULT_CONTEXT_EXHAUSTED, 0 };\n");
    out.append_string("        rez3asm_diagnostic(ctx, RZA_FAULT_CONTEXT_EXHAUSTED,\n");
    out.append_string("            0, \"context reset\", NULL);\n");
    out.append_string("        ctx->g_activity = RZA_CONTEXT_IDLE;\n");
    out.append_string("        return ctx->g_result;\n    }\n");
}

fn void emit_context_reset(Output* out) {
    out.append_string("RzaResult rza_context_reset(RzaContext *ctx) {\n");
    out.append_string("    if (ctx == NULL || ctx->g_self != ctx ||\n");
    out.append_string("            ctx->g_activity != RZA_CONTEXT_IDLE) {\n");
    out.append_string("        return rez3asm_entry_result(ctx);\n    }\n");
    out.append_string("    if (ctx->g_state == RZA_CONTEXT_EXHAUSTED) {\n");
    out.append_string("        return rez3asm_entry_result(ctx);\n    }\n");
    out.append_string("    ctx->g_activity = RZA_CONTEXT_RESETTING;\n");
    emit_context_exhausted_reset(out);
    out.append_string("    ctx->g_epoch++;\n    rez3asm_context_clear(ctx);\n");
    out.append_string("    ctx->g_state = RZA_CONTEXT_READY;\n");
    out.append_string("    ctx->g_activity = RZA_CONTEXT_IDLE;\n");
    out.append_string("    return (RzaResult){0};\n}\n\n");
}

fn void emit_context_lifecycle(Output* out) {
    emit_context_clear_program(out);
    emit_context_init(out);
    emit_context_reset(out);
}
