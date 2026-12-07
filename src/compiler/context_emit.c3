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
    out.append_string("typedef struct RzaContext {\n");
    out.append_string("    RezContext g_runtime;\n    RzaResult g_result;\n");
    if (g_lib_mode) {
        out.append_string("    RzaDiagnosticHandler g_diag;\n    void *g_diag_context;\n");
        out.append_string("    bool g_active;\n    bool g_boot_started;\n");
    }
    for (sz i = 0; i < frames.len(); i++) emit_context_frame_storage(out, (int)i);
    emit_context_cell_storage(out);
    emit_context_med_storage(out);
    emit_context_async_storage(out);
    out.append_string("    RezAsyncQueue g_async;\n} RzaContext;\n\n");
}

fn void emit_library_public_declarations(Output* out) {
    for (sz i = 0; i < procs.len(); i++) {
        Proc* p = &procs[i];
        out.append_string("RzaResult ");
        emit_proc_signature(out, p, cat({ "rza_", p.name }));
        out.append_string(";\n");
    }
    out.append_string("RzaResult rza_boot(void);\n");
    for (sz i = 0; i < frames.len(); i++) {
        out.appendf("RezCavity *rza_frame_%s(void);\n", frames[i].name);
    }
    for (sz i = 0; i < meds.len(); i++) {
        if (med_has_symbolic_extent((int)i)) continue;
        out.appendf("RezCellMed rza_med_%s(void);\n", meds[i].name);
    }
    out.append_string("uint32_t rza_rez3ext_abi(void);\n");
    out.append_string("void rza_set_diagnostic_handler(\n");
    out.append_string("    RzaDiagnosticHandler handler, void *context);\n");
    out.append_string("RzaAwaitResult rza_await(void);\n");
    out.append_string("void *rza_arena_alloc(RezCavity *cavity, uint64_t size);\n");
    out.append_string("void *rza_deref_cell(RezCellMed mediator);\n");
}

fn void emit_context_initializer(Output* out, String name, int indent) {
    pad(out, indent);
    out.appendf("static RzaContext %s = {\n", name);
    pad(out, indent + 1);
    out.append_string(".g_runtime = { .next_generation = 1, .crc32c_hw = -1 },\n");
    for (sz i = 0; i < frames.len(); i++) {
        Frame* frame = &frames[i];
        if (frame.is_procframe) continue;
        String pointer = frame.is_field ? "f_field" : frame.cname;
        String storage = frame.is_field ? "S_field" : cat({ "S_", frame.cname });
        pad(out, indent + 1);
        out.appendf(".%s = &%s.%s,\n", pointer, name, storage);
    }
    for (sz i = 0; i < cascades.len(); i++) {
        if (!cascades[i].is_async) continue;
        pad(out, indent + 1);
        out.appendf(".ac_out_gen_%d = 1,\n", cascades[i].seq);
    }
    pad(out, indent);
    out.append_string("};\n");
}

fn void emit_library_default_context(Output* out) {
    out.append_string("/* Temporary Task 3 ABI 5 default context. */\n");
    emit_context_initializer(out, "g_rza_default_context", 0);
    out.append_string("\n");
}

fn void emit_default_context_binding(Output* out) {
    out.append_string("    RzaContext *ctx = &g_rza_default_context;\n");
}
