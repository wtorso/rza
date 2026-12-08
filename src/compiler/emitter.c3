// REZ3-ASM (.rza) -> C23. C3 0.8.5_1; shared runtime is in include/rza/.
// CLI: rez3asm file.rza [--emit-c | --emit-lib] [-o file.c]
//      rez3asm --lsp
// Ownership invariants use one pass; labels are resolved in a second pass.
// Loading or storing through a dead mediator is a runtime FAULT.
module rez3asm;

import std::io;
import std::io::file;
import std::core::dstring;
import std::core::mem::allocators;
import std::collections::list;
import std::hash::sha256;
const long ARENA_FRAME_MAX = 16777216;
const long ARENA_TOTAL_MAX = 67108864;
bool emit_crc_direct = false;
bool[NODE_MAX] hoist_med;
bool[NODE_MAX] hoist_ready;
struct Output {
    DString text;
    sz max_bytes;
    bool overflow;
}

struct ProcEmitInfo {
    int first_instr;
    int last_instr;
    bool seen;
    bool has_crc32c;
    bool frame_free;
}

ProcEmitInfo[NODE_MAX] proc_emit_info;
int async_cascade_total = -1;

fn void Output.init(Output* out, sz initial_bytes, sz max_bytes) {
    assert(initial_bytes > 0);
    assert(max_bytes > 0);
    sz capacity = initial_bytes < max_bytes ? initial_bytes : max_bytes;
    out.text = dstring::new_with_capacity(workmem, capacity);
    out.max_bytes = max_bytes;
    out.overflow = false;
}

fn bool Output.reserve(Output* out, sz amount) {
    assert(out.max_bytes > 0);
    if (out.overflow) return false;
    if (out.text.len() > out.max_bytes) {
        out.overflow = true;
        return false;
    }
    if (amount > out.max_bytes - out.text.len()) {
        out.overflow = true;
        return false;
    }
    return true;
}

fn sz? Output.write(Output* out, char[] bytes) @dynamic {
    if (!out.reserve(bytes.len)) return io::BUFFER_EXCEEDED~;
    out.text.append_string((String)bytes);
    return bytes.len;
}

fn void? Output.write_byte(Output* out, char c) @dynamic {
    char[1] byte = { c };
    if (catch written = out.write(byte[..])) return written~;
    return;
}

fn void Output.append_string(Output* out, String text) {
    if (!out.reserve(text.len)) return;
    out.text.append_string(text);
    assert(out.text.len() <= out.max_bytes);
}

fn sz? Output.appendf(Output* out, String format, args...) @maydiscard @format(1) {
    return io::fprintf((OutStream)out, format, ...args);
}

fn sz Output.len(Output* out) {
    assert(out.text.len() <= out.max_bytes);
    return out.text.len();
}

fn String Output.str_view(Output* out) {
    assert(out.text.len() <= out.max_bytes);
    return out.text.str_view();
}

fn String fexpr(int fi) {
    Frame* f = &frames[fi];
    if (f.is_field) return "ctx->f_field";
    if (f.is_procframe) return cat({"&ctx->", f.cname});
    return context_expr(f.cname);
}

fn String label_cname(int block, String name) {
    Block b = blocks[block];
    switch (b.kind) {
        case 0: return cat({"L_", name});
        case 1: return cat({"L_P_", procs[b.aux].name, "X", name});
        default: {
            DString d = dstring::new_with_capacity(workmem, 32);
            d.appendf("L_C%d_%s", b.aux, name);
            return d.copy_str(workmem);
        }
    }
}

fn void pad(Output* out, int ind) {
    for (int i = 0; i < ind; i++) out.append_string("    ");
}

fn void prepare_emit_info() {
    assert(procs.len() <= NODE_MAX);
    prepare_value_scans();
    for (sz i = 0; i < procs.len(); i++) {
        proc_emit_info[i] = { .first_instr = -1, .last_instr = -1, .frame_free = true };
    }
    int open_proc = -1;
    for (sz i = 0; i < instrs.len(); i++) {
        Instr* ins = &instrs[i];
        int pi = ins.func - 1;
        if (pi != open_proc) {
            if (open_proc >= 0) proc_emit_info[open_proc].last_instr = (int)i - 1;
            if (pi >= 0) {
                assert(!proc_emit_info[pi].seen);
                proc_emit_info[pi].first_instr = (int)i;
                proc_emit_info[pi].seen = true;
            }
            open_proc = pi;
        }
        if (pi < 0) continue;
        if (ins.op == Op.ALU3 && ins.alu_op == AluOp.CRC32C) {
            proc_emit_info[pi].has_crc32c = true;
        }
        switch (ins.op) {
            case Op.CAV: case Op.RES: case Op.MED: case Op.RAISE: case Op.DECAY:
            case Op.PROBE: case Op.CASC: case Op.AWAIT: case Op.CALL:
                proc_emit_info[pi].frame_free = false;
            default:
                break;
        }
    }
    if (open_proc >= 0) proc_emit_info[open_proc].last_instr = (int)instrs.len() - 1;
    for (sz i = 0; i < procs.len(); i++) {
        assert(proc_emit_info[i].seen);
        assert(proc_emit_info[i].first_instr >= 0);
        assert(proc_emit_info[i].last_instr >= proc_emit_info[i].first_instr);
    }
    async_cascade_total = 0;
    for (sz i = 0; i < cascades.len(); i++) {
        if (cascades[i].is_async) async_cascade_total++;
    }
}

fn void func_instr_bounds(int func, int* first, int* end) {
    if (func == 0) {
        *first = 0;
        *end = (int)instrs.len();
        return;
    }
    ProcEmitInfo* info = &proc_emit_info[func - 1];
    assert(info.seen);
    *first = info.first_instr;
    *end = info.last_instr + 1;
}

// Full global mediators are initialized when res or OUT is created.
fn void emit_hoisted_meds(Output* out, int ind, int cell) {
    for (int i = 0; i < cells[cell].med_count; i++) {
        int mi = cells[cell].med_idxs[i];
        if (meds[mi].scope != 0 || meds[mi].view_source >= 0) continue;
        pad(out, ind);
        out.appendf("%s = rez_issue_cell(%s, %s, %s, %d);\n",
                    med_expr(mi), fexpr(meds[mi].owner),
                    fexpr(cells[cell].home), cell_expr(cell), cells[cell].size);
    }
}

// A descendant may not be created in this pass: guard is required.
fn void emit_decay_subtree(Output* out, int ind, int f) {
    uint decay_id = frames[f].decay_id;
    int cur = subtree_next(f, f);
    assert(decay_id > 0);
    while (cur >= 0) {
        if (frames[cur].decay_id < decay_id) {
            cur = subtree_sibling_next(f, cur);
            continue;
        }
        assert(frames[cur].decay_id == decay_id);
        if (!frames[cur].is_field && !frames[cur].is_procframe) {
            pad(out, ind);
            out.appendf("if (%s) rez_decay(&ctx->g_runtime, %s);\n",
                        context_expr(frames[cur].cname), context_expr(frames[cur].cname));
        }
        cur = subtree_next(f, cur);
    }
}

fn int validated_access_layout(Instr* ins) {
    assert(ins.x >= 0 && ins.x < (int)meds.len());
    int layout = med_layout(ins.x);
    if (ins.y < 0) {
        assert(layout == -1);
        assert(ins.y == -1);
        return layout;
    }
    assert(layout >= 0 && layout < (int)layouts.len());
    Layout typed = layouts[layout];
    assert(ins.y >= typed.first_field);
    assert(ins.y < typed.first_field + typed.field_count);
    assert(ins.y < (int)layout_fields.len());
    assert(ins.scalar_type == layout_fields[ins.y].scalar_type);
    return layout;
}

fn void append_access_offset(DString* out, Instr* ins) {
    int layout = validated_access_layout(ins);
    if (layout < 0) {
        if (ins.c >= 0) { out.appendf("%s", value_cname(ins.c)); }
        else { out.appendf("%d", ins.b); }
        return;
    }
    int stride = layouts[layout].size_bytes;
    int field_offset = layout_fields[ins.y].offset_bytes;
    assert(stride > 0);
    int ci = med_concrete_cell(ins.x);
    if (ci >= 0) assert(cells[ci].element_count > 0);
    if (ins.c >= 0) {
        out.appendf("(uint64_t)%s * %d + %d",
            value_cname(ins.c), stride, field_offset);
    } else {
        assert(ins.b >= 0);
        long offset = (long)ins.b * stride + field_offset;
        if (ci >= 0) {
            Cell* cell = &cells[ci];
            assert(ins.b < cell.element_count);
            int width = scalar_width(ins.scalar_type);
            assert(offset >= 0 && offset + width <= cell.size);
        }
        out.appendf("%d", offset);
    }
    assert(out.len() < OFFSET_STRING_BYTES);
}

fn String fault_code(String reason) {
    switch (reason) {
        case "dead mediator": return "RZA_FAULT_DEAD_MEDIATOR";
        case "out of bounds": return "RZA_FAULT_OUT_OF_BOUNDS";
        case "arithmetic overflow": return "RZA_FAULT_ARITHMETIC_OVERFLOW";
        case "division": return "RZA_FAULT_DIVISION";
        case "shift": return "RZA_FAULT_SHIFT";
        case "invalid view": return "RZA_FAULT_VIEW";
        case "async queue full": return "RZA_FAULT_ASYNC_QUEUE";
        default: unreachable();
    }
}

fn void emit_coded_fault(Output* out, int ind, String code, int line,
        String reason, String name) {
    pad(out, ind);
    String subject = name.len == 0 ? "NULL" : cat({ "\"", name, "\"" });
    out.appendf("rez3asm_fault(ctx, %s, %d, \"%s\", %s);\n", code, line, reason, subject);
    pad(out, ind);
    out.append_string("goto rza_fault;\n");
}

fn void emit_fault(Output* out, int ind, int line, String reason, String name) {
    emit_coded_fault(out, ind, fault_code(reason), line, reason, name);
}

fn void emit_diagnostic_support(Output* out) {
    out.append_string("static void rez3asm_diagnostic(RzaContext *ctx,\n");
    out.append_string("    uint32_t fault, int line,\n");
    out.append_string("    const char *operation, const char *subject) {\n");
    out.append_string("    RzaDiagnostic diagnostic = {\n");
    out.append_string("        fault, (uint32_t)line, operation, subject\n");
    out.append_string("    };\n");
    if (g_lib_mode) {
        out.append_string("    if (ctx->g_diag != NULL) {\n");
        out.append_string("        ctx->g_diag(diagnostic, ctx->g_diag_context);\n    }\n");
    } else {
        out.append_string("    (void)ctx;\n    (void)diagnostic;\n");
        out.append_string("    if (fault == RZA_ABORT) {\n");
        out.append_string("        fprintf(\n");
        out.append_string("            stderr, \"ABORT line %d: cascade %s: \"\n");
        out.append_string("            \"dead mediator %s\\n\",\n");
        out.append_string("            line, operation, subject);\n");
        out.append_string("    } else if (fault == RZA_FAULT_ASYNC_PENDING) {\n");
        out.append_string("        fprintf(stderr, \"FAULT line %d: async task %s \"\n");
        out.append_string("            \"already pending\\n\", line, subject);\n");
        out.append_string("    } else if (fault == RZA_FAULT_ARENA) {\n");
        out.append_string("        fprintf(stderr, \"FAULT line %d: arena overflow \"\n");
        out.append_string("            \"(%s %s)\\n\", line, operation, subject);\n");
        out.append_string("    } else if (subject != NULL) {\n");
        out.append_string("        fprintf(stderr, \"FAULT line %d: %s %s\\n\",\n");
        out.append_string("            line, operation, subject);\n");
        out.append_string("    } else {\n");
        out.append_string("        fprintf(stderr, \"FAULT line %d: %s\\n\", line, operation);\n");
        out.append_string("    }\n");
    }
    out.append_string("}\n\n");
    out.append_string("static void rez3asm_fault(RzaContext *ctx, uint32_t fault,\n");
    out.append_string("    int line, const char *operation, const char *subject) {\n");
    out.append_string("    if (ctx->g_result.code != RZA_OK) return;\n");
    out.append_string("    ctx->g_result = (RzaResult){ fault, (uint32_t)line };\n");
    out.append_string("    rez3asm_diagnostic(ctx, fault, line, operation, subject);\n");
    out.append_string("}\n\n");
    out.append_string("[[maybe_unused]] static void rez3asm_abort(RzaContext *ctx,\n");
    out.append_string("    int line, const char *cascade, const char *name) {\n");
    out.append_string("    rez3asm_diagnostic(ctx, RZA_ABORT, line, cascade, name);\n");
    out.append_string("}\n\n");
}

fn void emit_host_support(Output* out) {
    out.append_string("static RzaResult rez3asm_entry_result(RzaContext *ctx) {\n");
    out.append_string("    if (ctx != NULL && ctx->g_self == ctx &&\n");
    out.append_string("            ctx->g_activity == RZA_CONTEXT_IDLE &&\n");
    out.append_string("            ctx->g_state == RZA_CONTEXT_EXHAUSTED) {\n");
    out.append_string("        return (RzaResult){ RZA_FAULT_CONTEXT_EXHAUSTED, 0 };\n    }\n");
    out.append_string("    return (RzaResult){ RZA_FAULT_ENTRY_STATE, 0 };\n}\n\n");
    if (!g_lib_mode) return;
    out.append_string("static bool rez3asm_host_enter(RzaContext *ctx, uint32_t required,\n");
    out.append_string("    uint32_t activity) {\n");
    out.append_string("    if (ctx == NULL || ctx->g_self != ctx ||\n");
    out.append_string("            ctx->g_activity != RZA_CONTEXT_IDLE) return false;\n");
    out.append_string("    if (ctx->g_state == RZA_CONTEXT_EXHAUSTED ||\n");
    out.append_string("            (ctx->g_state != required &&\n");
    out.append_string("                !(required == RZA_CONTEXT_READY &&\n");
    out.append_string("                ctx->g_state == RZA_CONTEXT_BOOT_FAILED))) return false;\n");
    out.append_string("    ctx->g_activity = activity;\n");
    out.append_string("    ctx->g_result = (RzaResult){0};\n");
    out.append_string("    return true;\n}\n\n");
    out.append_string("static RzaResult rez3asm_host_leave(RzaContext *ctx) {\n");
    out.append_string("    ctx->g_activity = RZA_CONTEXT_IDLE;\n");
    out.append_string("    return ctx->g_result;\n}\n\n");
}

fn void emit_fault_support(Output* out) {
    emit_diagnostic_support(out);
    emit_host_support(out);
}

fn int mediator_export_count() {
    int count = 0;
    for (sz i = 0; i < meds.len(); i++) {
        if (!med_has_symbolic_extent((int)i)) count++;
    }
    return count;
}

fn uint mediator_export_id(int mi) {
    if (mi < 0 || mi >= (int)meds.len() || med_has_symbolic_extent(mi)) return 0;
    uint id = 1;
    for (int i = 0; i < mi; i++) {
        if (!med_has_symbolic_extent(i)) id++;
    }
    return id;
}

fn uint mediator_layout_id(int mi) {
    int layout = med_layout(mi);
    return layout >= 0 ? (uint)layout + 1 : 0;
}

fn void emit_mediator_origin_support(Output* out) {
    if (!g_lib_mode) return;
    int count = mediator_export_count();
    if (count == 0) return;
    out.append_string("typedef struct {\n    uint32_t layout_id;\n");
    out.append_string("    uint32_t capability;\n} Rez3asmMediatorOrigin;\n");
    out.appendf("static const Rez3asmMediatorOrigin rez3asm_mediator_origins[%d] = {\n",
        count);
    for (sz i = 0; i < meds.len(); i++) {
        if (med_has_symbolic_extent((int)i)) continue;
        out.appendf("    { %du, RZA_MEDIATOR_RW },\n", mediator_layout_id((int)i));
    }
    out.append_string("};\n\n");
}

fn void emit_mediator_validation_support(Output* out) {
    if (!g_lib_mode) return;
    int count = mediator_export_count();
    out.append_string("static bool rez3asm_mediator_contract_ok(RzaContext *ctx,\n");
    out.append_string("    RzaMediator mediator, uint32_t required_layout,\n");
    out.append_string("    bool read_only, bool requires_field_root) {\n");
    if (count == 0) {
        out.append_string("    (void)ctx; (void)mediator; (void)required_layout;\n");
        out.append_string("    (void)read_only; (void)requires_field_root;\n");
        out.append_string("    return false;\n}\n\n");
        return;
    }
    out.append_string("    if (mediator.context != ctx) return false;\n");
    out.append_string("    if (mediator.epoch != ctx->g_epoch) return false;\n");
    out.appendf("    if (mediator.export_id == 0 || mediator.export_id > %du) return false;\n",
        count);
    out.append_string("    Rez3asmMediatorOrigin origin =\n");
    out.append_string("        rez3asm_mediator_origins[mediator.export_id - 1];\n");
    out.append_string("    if (mediator.layout_id != origin.layout_id) return false;\n");
    out.append_string("    if (origin.capability != RZA_MEDIATOR_RO &&\n");
    out.append_string("            origin.capability != RZA_MEDIATOR_RW) return false;\n");
    out.append_string("    if (mediator.reserved != 0) return false;\n");
    out.append_string("    if (mediator.layout_id != required_layout) return false;\n");
    out.append_string("    if (mediator.capability != RZA_MEDIATOR_RO &&\n");
    out.append_string("            mediator.capability != RZA_MEDIATOR_RW) return false;\n");
    out.append_string("    if (mediator.capability != RZA_MEDIATOR_RO &&\n");
    out.append_string("            mediator.capability != origin.capability) return false;\n");
    out.append_string("    if (!read_only && mediator.capability != RZA_MEDIATOR_RW)\n");
    out.append_string("        return false;\n");
    out.append_string("    if (requires_field_root &&\n");
    out.append_string("            (mediator.snapshot.owner != ctx->f_field ||\n");
    out.append_string("            mediator.snapshot.home != ctx->f_field)) return false;\n");
    out.append_string("    return true;\n}\n\n");
}

fn String async_snapshot_name(int mi) {
    return cat({ "ac_med_", meds[mi].cname });
}

fn String bounds_med_name(Instr* ins) {
    if (is_async_block(ins.block) && med_is_formal(ins.x)) return async_snapshot_name(ins.x);
    return med_expr(ins.x);
}

fn void emit_dynamic_bounds_guard(Output* out, int ind, Instr* ins) {
    int layout = validated_access_layout(ins);
    int width = scalar_width(ins.scalar_type);
    String med_name = bounds_med_name(ins);
    pad(out, ind);
    if (layout >= 0 && ins.c >= 0) {
        int stride = layouts[layout].size_bytes;
        out.appendf("if (%s < 0 || (uint64_t)%s >= %s.size / %d) {\n",
            value_cname(ins.c), value_cname(ins.c), med_name, stride);
    } else {
        long offset = ins.b;
        if (layout >= 0) {
            int stride = layouts[layout].size_bytes;
            offset = offset * stride + layout_fields[ins.y].offset_bytes;
        }
        if (ins.c >= 0) {
            out.appendf("if (!rez_cell_bounds(%s, (uint64_t)%s, %d)) {\n",
                med_name, value_cname(ins.c), width);
        } else {
            out.appendf("if (!rez_cell_bounds(%s, %d, %d)) {\n",
                        med_name, offset, width);
        }
    }
    emit_fault(out, ind + 1, ins.line, "out of bounds", meds[ins.x].name);
    pad(out, ind);
    out.append_string("}\n");
}

fn void emit_bounds_guard(Output* out, int ind, Instr* ins) {
    int extent = meds[ins.x].extent;
    if (extent < 0) {
        emit_dynamic_bounds_guard(out, ind, ins);
        return;
    }
    if (ins.c < 0) return;
    int layout = validated_access_layout(ins);
    pad(out, ind);
    if (layout >= 0) {
        out.appendf("if (%s < 0 || (uint64_t)%s >= %d) {\n",
            value_cname(ins.c), value_cname(ins.c), extent);
    } else {
        int width = scalar_width(ins.scalar_type);
        assert(width > 0);
        if (extent < width) {
            out.append_string("if (1) {\n");
        } else {
            out.appendf("if ((uint64_t)%s > %d) {\n",
                value_cname(ins.c), extent - width);
        }
    }
    emit_fault(out, ind + 1, ins.line, "out of bounds", meds[ins.x].name);
    pad(out, ind);
    out.append_string("}\n");
}

fn String deref_helper(Instr* ins) {
    if (ins.func > 0 && proc_frame_free(ins.func - 1)) return "rez_deref_cell_inline";
    return "rez_deref_cell";
}

fn void emit_hoist_guard(Output* out, int ind, Instr* ins) {
    String name = meds[ins.x].name;
    pad(out, ind);
    out.appendf("void *p_%s = %s(%s);\n", name, deref_helper(ins), med_expr(ins.x));
    pad(out, ind);
    out.appendf("if (!p_%s) {\n", name);
    emit_fault(out, ind + 1, ins.line, "dead mediator", name);
    pad(out, ind);
    out.append_string("}\n");
}

fn void emit_casc_view_guard(Output* out, int ind, Instr* ins, bool in_casc) {
    if (!in_casc || meds[ins.x].cascade < 0) return;
    pad(out, ind);
    out.appendf("if (!p_%s) {\n", meds[ins.x].name);
    emit_fault(out, ind + 1, ins.line, "dead mediator", meds[ins.x].name);
    pad(out, ind);
    out.append_string("}\n");
}

fn void emit_load(Output* out, int ind, Instr* ins, bool in_casc) {
    DString* oex = load_offset_scratch.acquire(OFFSET_STRING_BYTES);
    assert(oex != null);
    defer assert(load_offset_scratch.release(oex));
    append_access_offset(oex, ins);
    bool hoisted = !in_casc && hoist_med[ins.x];
    String ptr = in_casc || hoisted ? cat({"p_", meds[ins.x].name}) : "p";
    if (hoisted && !hoist_ready[ins.x]) {
        emit_hoist_guard(out, ind, ins);
        hoist_ready[ins.x] = true;
    }
    if (!in_casc && !hoisted) {
        pad(out, ind);
        out.appendf("{ void *p = %s(%s);\n", deref_helper(ins), med_expr(ins.x));
        pad(out, ind);
        out.append_string("if (!p) {\n");
        emit_fault(out, ind + 1, ins.line, "dead mediator", meds[ins.x].name);
        pad(out, ind);
        out.append_string("}\n");
        ind++;
    }
    emit_casc_view_guard(out, ind, ins, in_casc);
    emit_bounds_guard(out, ind, ins);
    pad(out, ind);
    if (scalar_type_is_float(ins.scalar_type)) {
        emit_float_load(out, ind, ins, ptr, oex.str_view());
    } else if (ins.scalar_type == ScalarType.U8) {
        out.appendf("%s = (int64_t)*(unsigned char*)((char*)%s + %s);",
            value_cname(ins.a), ptr, oex.str_view());
    } else if (ins.scalar_type == ScalarType.I8) {
        out.appendf("%s = rez_i8_from_bits((uint64_t)*(unsigned char*)((char*)%s + %s));",
            value_cname(ins.a), ptr, oex.str_view());
    } else if (ins.scalar_type == ScalarType.I16 || ins.scalar_type == ScalarType.U16) {
        String helper = ins.scalar_type == ScalarType.I16
            ? "rez_i16_from_bits" : "rez_u16_from_bits";
        out.append_string("{ uint16_t value;\n");
        pad(out, ind + 1);
        out.appendf("memcpy(&value, (char*)%s + %s, 2);\n", ptr, oex.str_view());
        pad(out, ind + 1);
        out.appendf("%s = %s(value); }\n", value_cname(ins.a), helper);
    } else if (ins.scalar_type == ScalarType.I32 || ins.scalar_type == ScalarType.U32) {
        String helper = ins.scalar_type == ScalarType.I32
            ? "rez_i32_from_bits" : "rez_u32_from_bits";
        out.append_string("{ uint32_t value;\n");
        pad(out, ind + 1);
        out.appendf("memcpy(&value, (char*)%s + %s, 4);\n", ptr, oex.str_view());
        pad(out, ind + 1);
        out.appendf("%s = %s(value); }\n", value_cname(ins.a), helper);
    } else if (ins.scalar_type == ScalarType.U64) {
        out.append_string("{ uint64_t value;\n");
        pad(out, ind + 1);
        out.appendf("memcpy(&value, (char*)%s + %s, 8);\n", ptr, oex.str_view());
        pad(out, ind + 1);
        out.appendf("%s = rez_u64_from_bits(value); }\n", value_cname(ins.a));
    } else {
        out.appendf("memcpy(&%s, (char*)%s + %s, 8);",
            value_cname(ins.a), ptr, oex.str_view());
    }
    out.append_string(in_casc || hoisted ? "\n" : " }\n");
}

fn void emit_store(Output* out, int ind, Instr* ins, bool in_casc) {
    DString* sex = store_offset_scratch.acquire(OFFSET_STRING_BYTES);
    assert(sex != null);
    defer assert(store_offset_scratch.release(sex));
    append_access_offset(sex, ins);
    bool hoisted = !in_casc && hoist_med[ins.x];
    String ptr = in_casc || hoisted ? cat({"p_", meds[ins.x].name}) : "p";
    if (hoisted && !hoist_ready[ins.x]) {
        emit_hoist_guard(out, ind, ins);
        hoist_ready[ins.x] = true;
    }
    if (!in_casc && !hoisted) {
        pad(out, ind);
        out.appendf("{ void *p = %s(%s);\n", deref_helper(ins), med_expr(ins.x));
        pad(out, ind);
        out.append_string("if (!p) {\n");
        emit_fault(out, ind + 1, ins.line, "dead mediator", meds[ins.x].name);
        pad(out, ind);
        out.append_string("}\n");
        ind++;
    }
    emit_casc_view_guard(out, ind, ins, in_casc);
    emit_bounds_guard(out, ind, ins);
    pad(out, ind);
    if (scalar_type_is_float(ins.scalar_type)) {
        emit_float_store(out, ind, ins, ptr, sex.str_view());
    } else if (ins.scalar_type == ScalarType.I16 || ins.scalar_type == ScalarType.U16) {
        out.appendf("{ uint16_t value = (uint16_t)%s;\n", value_cname(ins.a));
        pad(out, ind + 1);
        out.appendf("memcpy((char*)%s + %s, &value, 2);\n", ptr, sex.str_view());
        pad(out, ind);
        out.append_string("}\n");
    } else if (ins.scalar_type == ScalarType.I32 || ins.scalar_type == ScalarType.U32) {
        out.appendf("{ uint32_t value = (uint32_t)%s;\n", value_cname(ins.a));
        pad(out, ind + 1);
        out.appendf("memcpy((char*)%s + %s, &value, 4);\n", ptr, sex.str_view());
        pad(out, ind);
        out.append_string("}\n");
    } else if (ins.scalar_type != ScalarType.I64 && ins.scalar_type != ScalarType.U64) {
        out.appendf("*(unsigned char*)((char*)%s + %s) = (unsigned char)%s;",
            ptr, sex.str_view(), value_cname(ins.a));
    } else if (values[ins.a].kind == ValueKind.CONSTANT) {
        out.appendf("{ int64_t value = %s;\n", value_cname(ins.a));
        pad(out, ind + 1);
        out.appendf("memcpy((char*)%s + %s, &value, 8);\n", ptr, sex.str_view());
        pad(out, ind);
        out.append_string("}\n");
    } else {
        out.appendf("memcpy((char*)%s + %s, &%s, 8);",
            ptr, sex.str_view(), value_cname(ins.a));
    }
    out.append_string(in_casc || hoisted ? "\n" : " }\n");
}

fn void emit_checked_arith(Output* out, int ind, Instr* ins, String helper, String rhs) {
    pad(out, ind);
    out.appendf("if (%s(%s, %s, &%s)) {\n",
        helper, value_cname(ins.b), rhs, value_cname(ins.a));
    emit_fault(out, ind + 1, ins.line, "arithmetic overflow", "");
    pad(out, ind);
    out.append_string("}\n");
}

fn String alu_emit_name(AluOp op) {
    switch (op) {
        case AluOp.INC: return "rez_i64_add";
        case AluOp.DEC: return "rez_i64_sub";
        case AluOp.ADD: return "rez_i64_add";
        case AluOp.SUB: return "rez_i64_sub";
        case AluOp.MUL: return "rez_i64_mul";
        case AluOp.DIV: return "rez_i64_div";
        case AluOp.MOD: return "rez_i64_mod";
        case AluOp.SHL: return "rez_i64_shl";
        case AluOp.SHR: return "rez_i64_shr";
        case AluOp.USHR: return "rez_i64_ushr";
        case AluOp.AND: return "&";
        case AluOp.OR: return "|";
        case AluOp.XOR: return "^";
        case AluOp.CRC32C:
            return emit_crc_direct ? "rez_crc32c_u64_x86" : "rez_crc32c_u64";
        default: unreachable();
    }
}

fn String numeric8_rhs(Instr* ins) {
    DString out = dstring::new(workmem);
    defer out.free();
    if (ins.operand_kind != OperandKind.IMMEDIATE) {
        out.appendf("%s", value_cname(ins.c));
        return out.copy_str(workmem);
    }
    bool shift = ins.alu_op == AluOp.SHL || ins.alu_op == AluOp.SHR ||
        ins.alu_op == AluOp.USHR;
    if (shift) {
        long value = immediate_i64(ins.immediate);
        if (value == -9223372036854775807 - 1) {
            out.append("INT64_MIN");
        } else {
            out.appendf("%dLL", value);
        }
    } else if (ins.scalar_type == ScalarType.U64) {
        out.appendf("rez_u64_from_bits(0x%016xULL)", (ulong)ins.immediate.bits);
    } else {
        out.appendf("0x%02xULL", (uint)ins.immediate.bits);
    }
    return out.copy_str(workmem);
}

fn String numeric8_wrap_helper(AluOp op, ScalarType type) {
    bool signed = type == ScalarType.I8 || type == ScalarType.I16 || type == ScalarType.I32;
    assert(signed || type == ScalarType.U8 || type == ScalarType.U16 ||
        type == ScalarType.U32 || type == ScalarType.U64);
    switch (op) {
        case AluOp.ADD:
            if (type == ScalarType.I16) return "rez_i16_add";
            if (type == ScalarType.U16) return "rez_u16_add";
            if (type == ScalarType.I32) return "rez_i32_add";
            if (type == ScalarType.U32) return "rez_u32_add";
            if (type == ScalarType.U64) return "rez_u64_add";
            return signed ? "rez_i8_add" : "rez_u8_add";
        case AluOp.SUB:
            if (type == ScalarType.I16) return "rez_i16_sub";
            if (type == ScalarType.U16) return "rez_u16_sub";
            if (type == ScalarType.I32) return "rez_i32_sub";
            if (type == ScalarType.U32) return "rez_u32_sub";
            if (type == ScalarType.U64) return "rez_u64_sub";
            return signed ? "rez_i8_sub" : "rez_u8_sub";
        case AluOp.MUL:
            if (type == ScalarType.I16) return "rez_i16_mul";
            if (type == ScalarType.U16) return "rez_u16_mul";
            if (type == ScalarType.I32) return "rez_i32_mul";
            if (type == ScalarType.U32) return "rez_u32_mul";
            if (type == ScalarType.U64) return "rez_u64_mul";
            return signed ? "rez_i8_mul" : "rez_u8_mul";
        default: unreachable();
    }
}

fn String numeric8_checked_helper(AluOp op, ScalarType type) {
    bool signed = type == ScalarType.I8 || type == ScalarType.I16 || type == ScalarType.I32;
    assert(signed || type == ScalarType.U8 || type == ScalarType.U16 ||
        type == ScalarType.U32 || type == ScalarType.U64);
    switch (op) {
        case AluOp.CADD:
            if (type == ScalarType.I16) return "rez_i16_cadd";
            if (type == ScalarType.U16) return "rez_u16_cadd";
            if (type == ScalarType.I32) return "rez_i32_cadd";
            if (type == ScalarType.U32) return "rez_u32_cadd";
            if (type == ScalarType.U64) return "rez_u64_cadd";
            return signed ? "rez_i8_cadd" : "rez_u8_cadd";
        case AluOp.CSUB:
            if (type == ScalarType.I16) return "rez_i16_csub";
            if (type == ScalarType.U16) return "rez_u16_csub";
            if (type == ScalarType.I32) return "rez_i32_csub";
            if (type == ScalarType.U32) return "rez_u32_csub";
            if (type == ScalarType.U64) return "rez_u64_csub";
            return signed ? "rez_i8_csub" : "rez_u8_csub";
        case AluOp.CMUL:
            if (type == ScalarType.I16) return "rez_i16_cmul";
            if (type == ScalarType.U16) return "rez_u16_cmul";
            if (type == ScalarType.I32) return "rez_i32_cmul";
            if (type == ScalarType.U32) return "rez_u32_cmul";
            if (type == ScalarType.U64) return "rez_u64_cmul";
            return signed ? "rez_i8_cmul" : "rez_u8_cmul";
        default: unreachable();
    }
}

fn void emit_numeric8_division(Output* out, int ind, Instr* ins, String rhs) {
    bool signed = ins.scalar_type == ScalarType.I8 || ins.scalar_type == ScalarType.I16 ||
        ins.scalar_type == ScalarType.I32;
    assert(signed || ins.scalar_type == ScalarType.U8 || ins.scalar_type == ScalarType.U16 ||
        ins.scalar_type == ScalarType.U32 || ins.scalar_type == ScalarType.U64);
    String guard;
    switch (ins.scalar_type) {
        case ScalarType.I8: guard = "rez_i8_div_invalid"; break;
        case ScalarType.U8: guard = "rez_u8_div_invalid"; break;
        case ScalarType.I16: guard = "rez_i16_div_invalid"; break;
        case ScalarType.U16: guard = "rez_u16_div_invalid"; break;
        case ScalarType.I32: guard = "rez_i32_div_invalid"; break;
        case ScalarType.U32: guard = "rez_u32_div_invalid"; break;
        case ScalarType.U64: guard = "rez_u64_div_invalid"; break;
        default: unreachable("unsupported narrow division");
    }
    pad(out, ind);
    out.appendf("if (%s(%s, %s)) {\n", guard, value_cname(ins.b), rhs);
    emit_fault(out, ind + 1, ins.line, "division", "");
    pad(out, ind);
    out.append_string("}\n");
    String helper;
    if (ins.alu_op == AluOp.DIV) {
        helper = signed ? "rez_i8_div" : "rez_u8_div";
        if (ins.scalar_type == ScalarType.I16) helper = "rez_i16_div";
        if (ins.scalar_type == ScalarType.U16) helper = "rez_u16_div";
        if (ins.scalar_type == ScalarType.I32) helper = "rez_i32_div";
        if (ins.scalar_type == ScalarType.U32) helper = "rez_u32_div";
        if (ins.scalar_type == ScalarType.U64) helper = "rez_u64_div";
    } else {
        helper = signed ? "rez_i8_mod" : "rez_u8_mod";
        if (ins.scalar_type == ScalarType.I16) helper = "rez_i16_mod";
        if (ins.scalar_type == ScalarType.U16) helper = "rez_u16_mod";
        if (ins.scalar_type == ScalarType.I32) helper = "rez_i32_mod";
        if (ins.scalar_type == ScalarType.U32) helper = "rez_u32_mod";
        if (ins.scalar_type == ScalarType.U64) helper = "rez_u64_mod";
    }
    pad(out, ind);
    out.appendf("%s = %s(%s, %s);\n",
        value_cname(ins.a), helper, value_cname(ins.b), rhs);
}

fn void emit_numeric8_shift(Output* out, int ind, Instr* ins, String rhs) {
    bool signed = ins.scalar_type == ScalarType.I8 || ins.scalar_type == ScalarType.I16 ||
        ins.scalar_type == ScalarType.I32;
    bool half = ins.scalar_type == ScalarType.I16 || ins.scalar_type == ScalarType.U16;
    bool word = ins.scalar_type == ScalarType.I32 || ins.scalar_type == ScalarType.U32;
    bool full = ins.scalar_type == ScalarType.U64;
    assert(signed || ins.scalar_type == ScalarType.U8 || ins.scalar_type == ScalarType.U16 ||
        word || full);
    String guard = half ? "rez_shift16_invalid" : "rez_shift8_invalid";
    if (word) guard = "rez_shift32_invalid";
    if (full) guard = "rez_shift64_invalid";
    pad(out, ind);
    out.appendf("if (%s(%s)) {\n", guard, rhs);
    emit_fault(out, ind + 1, ins.line, "shift", "");
    pad(out, ind);
    out.append_string("}\n");
    String helper;
    switch (ins.alu_op) {
        case AluOp.SHL:
            helper = signed ? "rez_i8_shl" : "rez_u8_shl";
            if (ins.scalar_type == ScalarType.I16) helper = "rez_i16_shl";
            if (ins.scalar_type == ScalarType.U16) helper = "rez_u16_shl";
            if (ins.scalar_type == ScalarType.I32) helper = "rez_i32_shl";
            if (ins.scalar_type == ScalarType.U32) helper = "rez_u32_shl";
            if (full) helper = "rez_u64_shl";
        case AluOp.SHR:
            helper = half ? "rez_i16_shr" : "rez_i8_shr";
            if (word) helper = "rez_i32_shr";
        case AluOp.USHR:
            helper = signed ? "rez_i8_ushr" : "rez_u8_ushr";
            if (ins.scalar_type == ScalarType.I16) helper = "rez_i16_ushr";
            if (ins.scalar_type == ScalarType.U16) helper = "rez_u16_ushr";
            if (ins.scalar_type == ScalarType.I32) helper = "rez_i32_ushr";
            if (ins.scalar_type == ScalarType.U32) helper = "rez_u32_ushr";
            if (full) helper = "rez_u64_ushr";
        default: unreachable();
    }
    pad(out, ind);
    out.appendf("%s = %s(%s, %s);\n",
        value_cname(ins.a), helper, value_cname(ins.b), rhs);
}

fn String numeric_canonical_helper(ScalarType type) {
    switch (type) {
        case ScalarType.I8: return "rez_i8_from_bits";
        case ScalarType.U8: return "rez_u8_from_bits";
        case ScalarType.I16: return "rez_i16_from_bits";
        case ScalarType.U16: return "rez_u16_from_bits";
        case ScalarType.I32: return "rez_i32_from_bits";
        case ScalarType.U32: return "rez_u32_from_bits";
        case ScalarType.U64: return "rez_u64_from_bits";
        default: unreachable("unsupported narrow scalar");
    }
}

fn void emit_numeric8_alu3(Output* out, int ind, Instr* ins) {
    String rhs = numeric8_rhs(ins);
    if (ins.alu_op == AluOp.CADD || ins.alu_op == AluOp.CSUB || ins.alu_op == AluOp.CMUL) {
        String helper = numeric8_checked_helper(ins.alu_op, ins.scalar_type);
        emit_checked_arith(out, ind, ins, helper, rhs);
        return;
    }
    if (ins.alu_op == AluOp.DIV || ins.alu_op == AluOp.MOD) {
        emit_numeric8_division(out, ind, ins, rhs);
        return;
    }
    if (ins.alu_op == AluOp.SHL || ins.alu_op == AluOp.SHR || ins.alu_op == AluOp.USHR) {
        emit_numeric8_shift(out, ind, ins, rhs);
        return;
    }
    bool self_slt = ins.alu_op == AluOp.SLT &&
        ins.operand_kind == OperandKind.REGISTER && ins.b == ins.c;
    if (self_slt) {
        pad(out, ind);
        out.appendf("%s = 0;\n", value_cname(ins.a));
        return;
    }
    if (ins.alu_op == AluOp.ADD || ins.alu_op == AluOp.SUB || ins.alu_op == AluOp.MUL) {
        String helper = numeric8_wrap_helper(ins.alu_op, ins.scalar_type);
        pad(out, ind);
        out.appendf("%s = %s(%s, %s);\n",
        value_cname(ins.a), helper, value_cname(ins.b), rhs);
        return;
    }
    if (ins.alu_op == AluOp.ULT && ins.scalar_type == ScalarType.U64) {
        pad(out, ind);
        out.appendf("%s = rez_i64_bits(%s) < rez_i64_bits(%s);\n",
            value_cname(ins.a), value_cname(ins.b), rhs);
        return;
    }
    if (ins.alu_op == AluOp.SLT || ins.alu_op == AluOp.ULT) {
        String canonical = numeric_canonical_helper(ins.scalar_type);
        pad(out, ind);
        out.appendf("%s = %s(rez_i64_bits(%s)) < %s(%s);\n",
            value_cname(ins.a), canonical, value_cname(ins.b), canonical, rhs);
        return;
    }
    String operator;
    switch (ins.alu_op) {
        case AluOp.AND: operator = "&";
        case AluOp.OR: operator = "|";
        case AluOp.XOR: operator = "^";
        default: unreachable("non-bitwise numeric8 operation");
    }
    String canonical = numeric_canonical_helper(ins.scalar_type);
    pad(out, ind);
    out.appendf("%s = %s(rez_i64_bits(%s) %s rez_i64_bits(%s));\n",
        value_cname(ins.a), canonical, value_cname(ins.b), operator, rhs);
}

fn void emit_numeric8_alu1(Output* out, int ind, Instr* ins) {
    AluOp op = ins.alu_op == AluOp.INC ? AluOp.ADD : AluOp.SUB;
    assert(ins.alu_op == AluOp.INC || ins.alu_op == AluOp.DEC);
    String helper = numeric8_wrap_helper(op, ins.scalar_type);
    pad(out, ind);
    out.appendf("%s = %s(%s, 1);\n",
        value_cname(ins.a), helper, value_cname(ins.a));
}

fn void emit_alu3(Output* out, int ind, Instr* ins) {
    if (scalar_type_is_float(ins.scalar_type)) {
        emit_float_alu3(out, ind, ins);
        return;
    }
    if (ins.scalar_type != ScalarType.I64) {
        emit_numeric8_alu3(out, ind, ins);
        return;
    }
    DString rhs = dstring::new(workmem);
    defer rhs.free();
    bool immediate = ins.operand_kind == OperandKind.IMMEDIATE;
    long immediate_value = immediate_i64(ins.immediate);
    assert(ins.scalar_type == ScalarType.I64);
    if (immediate && immediate_value == -9223372036854775807 - 1) {
        rhs.append("INT64_MIN");
    } else if (immediate) { rhs.appendf("%dLL", immediate_value); }
    else { rhs.appendf("%s", value_cname(ins.c)); }
    if (ins.alu_op == AluOp.SLT) {
        pad(out, ind);
        if (!immediate && ins.b == ins.c) {
            out.appendf("%s = 0;\n", value_cname(ins.a));
        } else {
            out.appendf("%s = %s < %s;\n",
                value_cname(ins.a), value_cname(ins.b), rhs.str_view());
        }
        return;
    }
    bool division = ins.alu_op == AluOp.DIV || ins.alu_op == AluOp.MOD;
    bool shift = ins.alu_op == AluOp.SHL || ins.alu_op == AluOp.SHR || ins.alu_op == AluOp.USHR;
    if (division) {
        pad(out, ind);
        out.appendf("if (rez_i64_div_invalid(%s, %s)) {\n",
            value_cname(ins.b), rhs.str_view());
        emit_fault(out, ind + 1, ins.line, "division", "");
        pad(out, ind);
        out.append_string("}\n");
    }
    if (shift) {
        pad(out, ind);
        out.appendf("if (rez_i64_shift_invalid(%s)) {\n", rhs.str_view());
        emit_fault(out, ind + 1, ins.line, "shift", "");
        pad(out, ind);
        out.append_string("}\n");
    }
    String checked = "";
    switch (ins.alu_op) {
        case AluOp.CADD: checked = "rez_i64_cadd";
        case AluOp.CSUB: checked = "rez_i64_csub";
        case AluOp.CMUL: checked = "rez_i64_cmul";
        default: break;
    }
    if (checked.len > 0) {
        emit_checked_arith(out, ind, ins, checked, rhs.str_view());
        return;
    }
    String name = alu_emit_name(ins.alu_op);
    bool direct = ins.alu_op == AluOp.AND || ins.alu_op == AluOp.OR || ins.alu_op == AluOp.XOR;
    pad(out, ind);
    if (direct) {
        out.appendf("%s = %s %s %s;\n",
            value_cname(ins.a), value_cname(ins.b), name, rhs.str_view());
    } else if (ins.alu_op == AluOp.CRC32C && !emit_crc_direct) {
        out.appendf("%s = %s(&ctx->g_runtime, %s, %s);\n",
            value_cname(ins.a), name, value_cname(ins.b), rhs.str_view());
    } else {
        out.appendf("%s = %s(%s, %s);\n",
            value_cname(ins.a), name, value_cname(ins.b), rhs.str_view());
    }
}

fn void emit_label(Output* out, int ind, Instr* ins) {
    int? li = label_map.get(label_key(ins.block, ins.s1));
    if (catch li) return;
    if (!labels[li].referenced) return;
    pad(out, ind);
    out.appendf("%s:\n", label_cname(ins.block, ins.s1));
}

fn String view_operand_expr(ViewOperand operand) {
	long value = immediate_i64(operand.immediate);
	bool immediate = operand.operand_kind == OperandKind.IMMEDIATE;
	if (value == -9223372036854775807 - 1 && immediate) {
		return "(uint64_t)INT64_MIN";
	}
	DString out = dstring::new(workmem);
	defer out.free();
	if (immediate) {
		out.appendf("(uint64_t)%d", value);
	} else {
		out.appendf("(uint64_t)%s", value_cname(operand.reg));
	}
	return out.copy_str(workmem);
}

fn String view_snapshot_name(int mi, String kind) {
	return cat({ "v", kind, "_", meds[mi].cname });
}

fn void emit_view_build(Output* out, int ind, int mi) {
	int source = meds[mi].view_source;
	assert(source >= 0 && source < (int)meds.len());
	int layout = med_layout(mi);
	int stride = layout >= 0 ? layouts[layout].size_bytes : 1;
	pad(out, ind);
	out.append_string("if (!rez_view_cell(\n");
	pad(out, ind + 1);
	out.appendf("%s,\n", med_expr(source));
	pad(out, ind + 1);
	out.appendf("%s,\n", view_expr(mi, "next_off"));
	pad(out, ind + 1);
	out.appendf("%s,\n", view_expr(mi, "next_len"));
	pad(out, ind + 1);
	out.appendf("%d, &%s\n", stride, med_expr(mi));
	pad(out, ind);
	out.append_string(")) {\n");
	emit_fault(out, ind + 1, meds[mi].line, "invalid view", meds[mi].name);
	pad(out, ind);
	out.append_string("}\n");
}

fn void emit_view(Output* out, int ind, int mi, bool in_casc) {
	pad(out, ind);
	out.appendf("%s = %s;\n", view_expr(mi, "next_off"),
	            view_operand_expr(meds[mi].view_offset));
	pad(out, ind);
	out.appendf("%s = %s;\n", view_expr(mi, "next_len"),
	            view_operand_expr(meds[mi].view_length));
	emit_view_build(out, ind, mi);
	pad(out, ind);
	out.appendf("%s = %s;\n", view_expr(mi, "off"), view_expr(mi, "next_off"));
	pad(out, ind);
	out.appendf("%s = %s;\n", view_expr(mi, "len"), view_expr(mi, "next_len"));
	pad(out, ind);
	out.appendf("%s = true;\n", view_expr(mi, "init"));
	if (!in_casc) return;
	pad(out, ind);
	out.appendf("p_%s = %s.cell;\n", meds[mi].name, med_expr(mi));
}

fn void emit_own(Output* out, int ind, Instr* ins) {
    switch (ins.op) {
        case Op.CAV:
            pad(out, ind);
            out.appendf("%s = rez_cav_enter(&ctx->g_runtime,\n",
                        context_expr(frames[ins.x].cname));
            pad(out, ind + 1);
            out.appendf("%s, %s, ctx->A_%s, %d\n",
                        context_expr(frames[ins.x].cname), fexpr(ins.y),
                        frames[ins.x].cname, frames[ins.x].cap);
            pad(out, ind);
            out.append_string(");\n");
            pad(out, ind);
            out.appendf("if (!%s) {\n", context_expr(frames[ins.x].cname));
            emit_coded_fault(out, ind + 1, "RZA_FAULT_FRAME", ins.line,
                             "frame allocation", frames[ins.x].name);
            pad(out, ind);
            out.append_string("}\n");
        case Op.RES:
            pad(out, ind);
            out.appendf("%s = rez_cell_z(%s, %d);\n",
                        cell_expr(ins.x), fexpr(ins.y), ins.a);
            pad(out, ind);
            out.appendf("if (!%s) {\n", cell_expr(ins.x));
            emit_coded_fault(out, ind + 1, "RZA_FAULT_ARENA", ins.line,
                             "cell", cells[ins.x].name);
            pad(out, ind);
            out.append_string("}\n");
            emit_hoisted_meds(out, ind, ins.x);
        case Op.MED:
            if (ins.func == 0) break;
            int ci = meds[ins.x].cell;
            if (cells[ci].async_out) break;
            pad(out, ind);
            out.appendf("%s = rez_issue_cell(\n", med_expr(ins.x));
            pad(out, ind + 1);
            out.appendf("%s, %s, %s, %d\n",
                        fexpr(meds[ins.x].owner), fexpr(cells[ci].home),
                        cell_expr(ci), cells[ci].size);
            pad(out, ind);
            out.append_string(");\n");
        case Op.VIEW:
            emit_view(out, ind, ins.x, blocks[ins.block].kind == 2);
        case Op.RAISE:
            pad(out, ind);
            out.appendf("/* raise %s -> %s (line %d): static-only; "
                        "no runtime code */\n",
                        cells[ins.x].name, frames[ins.y].name, ins.line);
        case Op.DECAY:
            emit_decay_subtree(out, ind, ins.x);
            pad(out, ind);
            out.appendf("if (%s) rez_decay(&ctx->g_runtime, %s);\n", fexpr(ins.x), fexpr(ins.x));
        case Op.PROBE:
            pad(out, ind);
            out.appendf("printf(\"%%s\\n\", rez_deref_cell(%s) ? "
                        "\"ALIVE\" : \"DEAD\");\n", med_expr(ins.x));
        default: break;
    }
}

fn void emit_clear_meds(Output* out, int ind, int cell) {
    for (int i = 0; i < cells[cell].med_count; i++) {
        int mi = cells[cell].med_idxs[i];
        pad(out, ind);
        out.appendf("rez_cell_med_clear(&%s);\n", med_expr(mi));
    }
}

fn void emit_acasc_enqueue(Output* out, int ind, Instr* ins) {
    Cascade* ca = &cascades[ins.a];
    pad(out, ind);
    out.appendf("if (ctx->ac_pending_%d) {\n", ca.seq);
    emit_coded_fault(out, ind + 1, "RZA_FAULT_ASYNC_PENDING", ca.line,
                     "async task", ca.name);
    pad(out, ind);
    out.append_string("}\n");
    for (int i = 0; i < ca.med_count; i++) {
        int mi = ca.med_idxs[i];
        pad(out, ind);
        out.appendf("if (!rez_deref_cell(%s)) {\n", med_expr(mi));
        pad(out, ind + 1);
        out.appendf("rez3asm_abort(ctx, %d, \"%s\", \"%s\");\n",
                    ca.line, ca.name, meds[mi].name);
        pad(out, ind + 1);
        out.appendf("goto casc_end_%d;\n", ca.seq);
        pad(out, ind);
        out.append_string("}\n");
    }
    pad(out, ind);
    out.appendf("if (ctx->ac_out_gen_%d == UINT32_MAX) {\n", ca.seq);
    emit_coded_fault(out, ind + 1, "RZA_FAULT_ASYNC_QUEUE", ca.line,
                     "async output generation exhausted", "");
    pad(out, ind);
    out.append_string("}\n");
    pad(out, ind);
    out.appendf("ctx->ac_out_gen_%d++;\n", ca.seq);
    pad(out, ind);
    out.appendf("if (%s == NULL) {\n", cell_expr(ca.out_cell));
    pad(out, ind + 1);
    out.appendf("%s = rez_cell_z(%s, 8);\n",
                cell_expr(ca.out_cell), fexpr(ca.out_frame));
    pad(out, ind);
    out.append_string("}\n");
    pad(out, ind);
    out.appendf("if (!%s) {\n", cell_expr(ca.out_cell));
    emit_coded_fault(out, ind + 1, "RZA_FAULT_ARENA", ca.line,
                     "out", cells[ca.out_cell].name);
    pad(out, ind);
    out.append_string("}\n");
    pad(out, ind);
    out.appendf("memset(%s, 0, 8);\n", cell_expr(ca.out_cell));
    emit_clear_meds(out, ind, ca.out_cell);
    emit_async_value_capture(out, ca);
    for (int i = 0; i < ca.med_count; i++) {
        int mi = ca.med_idxs[i];
        pad(out, ind);
        out.appendf("rez_cell_med_copy(&ctx->ac_state_%d.meds[%d], &%s);\n",
                    ca.seq, i, med_expr(mi));
    }
    pad(out, ind);
    out.appendf("if (!rez_async_enqueue(&ctx->g_async, ac_run_%d, "
                "ctx, &ctx->ac_pending_%d)) {\n", ca.seq, ca.seq);
    emit_fault(out, ind + 1, ca.line, "async queue full", "");
    pad(out, ind);
    out.append_string("}\n");
}

fn void emit_casc_start(Output* out, int ind, Instr* ins) {
    Cascade* ca = &cascades[ins.a];
    assert(ins.a >= 0);
    assert(ins.a < (int)cascades.len());
    assert(ca.med_count > 0);
    assert(ca.med_count <= CASC_MED_MAX);
    assert(ca.seq > 0);
    assert(ca.block >= 0);
    assert(ca.block < (int)blocks.len());
    assert(ca.out_cell >= 0);
    assert(ca.out_cell < (int)cells.len());
    assert(ca.out_frame >= 0);
    assert(ca.out_frame < (int)frames.len());
    assert(ca.name.len > 0);
    pad(out, ind);
    out.appendf("/* %s %s (line %d) */\n",
                ca.is_async ? "acasc" : "casc", ca.name, ca.line);
    pad(out, ind);
    out.append_string("{\n");
    ind++;
    if (ca.is_async) {
        emit_acasc_enqueue(out, ind, ins);
        return;
    }
    pad(out, ind);
    out.appendf("bool casc_ok_%d = false;\n", ca.seq);
    for (int i = 0; i < ca.med_count; i++) {
        int mi = ca.med_idxs[i];
        assert(mi >= 0);
        assert(mi < (int)meds.len());
        assert(med_is_formal(mi) || meds[mi].gen > 0);
        pad(out, ind);
        out.appendf("void *p_%s = rez_deref_cell(%s);\n",
                    meds[mi].name, med_expr(mi));
    }
    for (int i = 0; i < ca.med_count; i++) {
        int mi = ca.med_idxs[i];
        pad(out, ind);
        out.appendf("if (!p_%s) {\n", meds[mi].name);
        pad(out, ind + 1);
        out.appendf("rez3asm_abort(ctx, %d, \"%s\", \"%s\");\n",
                    ca.line, ca.name, meds[mi].name);
        pad(out, ind + 1);
        out.appendf("goto casc_end_%d;\n", ca.seq);
        pad(out, ind);
        out.append_string("}\n");
    }
    for (sz i = 0; i < meds.len(); i++) {
        if (meds[i].cascade != ca.seq - 1) continue;
        pad(out, ind);
        out.appendf("[[maybe_unused]] void *p_%s = NULL;\n", meds[i].name);
    }
    if (ca.out_cell < 0) return;
    emit_clear_meds(out, ind, ca.out_cell);
}

fn void emit_mov(Output* out, int ind, Instr* ins) {
    bool immediate = ins.operand_kind == OperandKind.IMMEDIATE;
    if (ins.scalar_type == ScalarType.I64 && !immediate && ins.a == ins.b) return;
    if (scalar_type_is_float(ins.scalar_type)) {
        emit_float_mov(out, ind, ins);
        return;
    }
    if (ins.scalar_type == ScalarType.U64) {
        pad(out, ind);
        if (immediate) {
            out.appendf("%s = rez_u64_from_bits(0x%016xULL);\n",
                value_cname(ins.a), (ulong)ins.immediate.bits);
        } else {
            out.appendf("%s = rez_u64_from_bits((uint64_t)%s);\n",
                value_cname(ins.a), value_cname(ins.b));
        }
        return;
    }
    if (ins.scalar_type != ScalarType.I64) {
        String helper;
        switch (ins.scalar_type) {
            case ScalarType.I8: helper = "rez_i8_from_bits"; break;
            case ScalarType.U8: helper = "rez_u8_from_bits"; break;
            case ScalarType.I16: helper = "rez_i16_from_bits"; break;
            case ScalarType.U16: helper = "rez_u16_from_bits"; break;
            case ScalarType.I32: helper = "rez_i32_from_bits"; break;
            case ScalarType.U32: helper = "rez_u32_from_bits"; break;
            default: unreachable("unsupported typed move");
        }
        pad(out, ind);
        if (immediate) {
            out.appendf("%s = %s(0x%02xULL);\n",
                value_cname(ins.a), helper, (uint)ins.immediate.bits);
        } else {
            out.appendf("%s = %s((uint64_t)%s);\n",
                value_cname(ins.a), helper, value_cname(ins.b));
        }
        return;
    }
    long value = immediate_i64(ins.immediate);
    pad(out, ind);
    if (immediate) {
        if (value == -9223372036854775807 - 1) {
            out.appendf("%s = INT64_MIN;\n", value_cname(ins.a));
        } else {
            out.appendf("%s = %dLL;\n", value_cname(ins.a), value);
        }
    } else {
        out.appendf("%s = %s;\n", value_cname(ins.a), value_cname(ins.b));
    }
}

fn void emit_edge_arguments(Output* out, int ind, Instr* ins) {
    block_emit_edge = ins.x;
    block_emit_indent = ind;
    emit_block_arguments(out, ins.block, block_edges[ins.x].successor);
    block_emit_edge = -1;
}

fn void emit_jump(Output* out, int ind, Instr* ins) {
    emit_edge_arguments(out, ind, ins);
    pad(out, ind);
    out.appendf("goto %s;\n", label_cname(ins.block, ins.s1));
}

fn void emit_branch(Output* out, int ind, Instr* ins) {
    String condition = ins.op == Op.BRZ ? "==" : "!=";
    int successor = block_edges[ins.x].successor;
    if (successor < 0) {
        pad(out, ind);
        out.appendf("if (%s %s 0) goto %s;\n",
            value_cname(ins.a), condition, label_cname(ins.block, ins.s1));
        return;
    }
    pad(out, ind);
    out.appendf("if (%s %s 0) {\n", value_cname(ins.a), condition);
    emit_edge_arguments(out, ind + 1, ins);
    pad(out, ind + 1);
    out.appendf("goto %s;\n", label_cname(ins.block, ins.s1));
    pad(out, ind);
    out.append_string("}\n");
}

fn void emit_casc_instructions(Output* out, int ind, Cascade* ca) {
    for (sz i = 0; i < instrs.len(); i++) {
        Instr* ins = &instrs[i];
        if (ins.block != ca.block || ins.op == Op.ENDC) continue;
        switch (ins.op) {
            case Op.LABEL: emit_label(out, ind, ins);
            case Op.LOAD: emit_load(out, ind, ins, true);
            case Op.STORE: emit_store(out, ind, ins, true);
            case Op.VIEW: emit_view(out, ind, ins.x, blocks[ins.block].kind == 2);
            case Op.MOV:
                emit_mov(out, ind, ins);
            case Op.CVT: case Op.BITCAST:
                emit_float_conversion(out, ind, ins);
            case Op.ALU3: emit_alu3(out, ind, ins);
            case Op.ALU1:
                if (ins.scalar_type != ScalarType.I64) {
                    emit_numeric8_alu1(out, ind, ins);
                } else {
                    pad(out, ind);
                    out.appendf("%s = %s(%s, 1);\n", value_cname(ins.a),
                                alu_emit_name(ins.alu_op), value_cname(ins.a));
                }
            case Op.PRINT:
                pad(out, ind);
                out.appendf("printf(\"%%lld\\n\", (long long)%s);\n", value_cname(ins.a));
            case Op.JMP: emit_jump(out, ind, ins);
            case Op.BRZ: case Op.BRNZ: emit_branch(out, ind, ins);
            default: break;
        }
    }
}

fn void emit_async_publish_view(Output* out, int ind, int cell, int mi) {
    int source = meds[mi].view_source;
    int ci = meds[mi].cell;
    int stride = cells[ci].layout >= 0 ? layouts[cells[ci].layout].size_bytes : 1;
    String source_name = meds[source].view_source >= 0
        ? view_snapshot_name(source, "pub") : med_expr(source);
    pad(out, ind);
    out.appendf("RezCellMed %s;\n", view_snapshot_name(mi, "pub"));
    pad(out, ind);
    out.appendf("rez_cell_med_clear(&%s);\n", view_snapshot_name(mi, "pub"));
    pad(out, ind);
    out.appendf("if (%s) {\n", view_expr(mi, "init"));
    pad(out, ind + 1);
    out.append_string("if (!rez_view_cell(\n");
    pad(out, ind + 2);
    out.appendf("%s,\n", source_name);
    pad(out, ind + 2);
    out.appendf("%s,\n", view_expr(mi, "off"));
    pad(out, ind + 2);
    out.appendf("%s,\n", view_expr(mi, "len"));
    pad(out, ind + 2);
    out.appendf("%d, &%s\n", stride, view_snapshot_name(mi, "pub"));
    pad(out, ind + 1);
    out.append_string(")) {\n");
    emit_clear_meds(out, ind + 2, cell);
    emit_fault(out, ind + 2, meds[mi].line, "invalid view", meds[mi].name);
    pad(out, ind + 1);
    out.append_string("}\n");
    pad(out, ind + 1);
    out.appendf("rez_cell_med_copy(&%s, &%s);\n",
                med_expr(mi), view_snapshot_name(mi, "pub"));
    pad(out, ind);
    out.append_string("}\n");
}

fn void emit_async_publish(Output* out, int ind, int cell, int seq) {
    for (int i = 0; i < cells[cell].med_count; i++) {
        int mi = cells[cell].med_idxs[i];
        if (meds[mi].view_source >= 0) continue;
        pad(out, ind);
        out.appendf("%s = rez_issue_cell_versioned(\n", med_expr(mi));
        pad(out, ind + 1);
        out.appendf("%s, %s, %s, %d, &ctx->ac_out_gen_%d\n",
                    fexpr(meds[mi].owner), fexpr(cells[cell].home),
                    cell_expr(cell), cells[cell].size, seq);
        pad(out, ind);
        out.append_string(");\n");
    }
    for (int i = 0; i < cells[cell].med_count; i++) {
        int mi = cells[cell].med_idxs[i];
        if (meds[mi].view_source >= 0) emit_async_publish_view(out, ind, cell, mi);
    }
}

fn void emit_async_callback(Output* out, int ci) {
    Cascade* ca = &cascades[ci];
    scan_async_values(ca);
    out.appendf("static RzaResult ac_body_%d(RzaContext *ctx) {\n", ca.seq);
    emit_async_callback_values(out, ca);
    for (int i = 0; i < ca.med_count; i++) {
        int mi = ca.med_idxs[i];
        if (med_is_formal(mi)) {
            String snapshot = async_snapshot_name(mi);
            out.appendf("    RezCellMed %s = ctx->ac_state_%d.meds[%d];\n",
                        snapshot, ca.seq, i);
            out.appendf("    void *p_%s = rez_deref_cell(%s);\n",
                        meds[mi].name, snapshot);
        } else {
            out.appendf("    void *p_%s = rez_deref_cell(ctx->ac_state_%d.meds[%d]);\n",
                        meds[mi].name, ca.seq, i);
        }
        out.appendf("    if (!p_%s) {\n", meds[mi].name);
        out.appendf("        rez3asm_abort(ctx, %d, \"%s\", \"%s\");\n",
                    ca.line, ca.name, meds[mi].name);
        out.appendf("        ctx->ac_pending_%d = false;\n", ca.seq);
        out.appendf("        return (RzaResult){ RZA_ABORT, %d };\n", ca.line);
        out.append_string("    }\n");
    }
    emit_casc_instructions(out, 1, ca);
    emit_async_callback_writeonly(out);
    out.appendf("    ctx->ac_pending_%d = false;\n", ca.seq);
    emit_async_publish(out, 1, ca.out_cell, ca.seq);
    emit_drain_result_check(out);
    out.append_string("    return (RzaResult){0};\n");
    out.append_string("rza_fault:\n");
    out.appendf("    ctx->ac_pending_%d = false;\n", ca.seq);
    out.append_string("    return ctx->g_result;\n");
    out.append_string("}\n");
    out.appendf("static RzaResult ac_run_%d(void *opaque) {\n", ca.seq);
    out.append_string("    RzaContext *ctx = (RzaContext *)opaque;\n");
    out.appendf("    return ac_body_%d(ctx);\n", ca.seq);
    out.append_string("}\n\n");
}

fn int async_cascade_count() {
    assert(async_cascade_total >= 0);
    return async_cascade_total;
}

fn bool program_has_async() {
    return async_cascade_count() > 0;
}

fn bool program_single_async() {
    return async_cascade_count() == 1;
}

fn String async_drain_expr() {
    if (program_single_async()) return "rez3asm_async_drain_single(ctx)";
    return "rez_async_drain(&ctx->g_async)";
}

fn void emit_drain_result_check(Output* out) {
    out.append_string("    if (ctx->g_result.code != RZA_OK) goto rza_fault;\n");
}

fn void emit_async_callbacks(Output* out) {
    for (sz i = 0; i < cascades.len(); i++) {
        if (cascades[i].is_async) emit_async_callback(out, (int)i);
    }
}

fn void emit_async_cancel_support(Output* out) {
    out.append_string("[[maybe_unused]] static void rez3asm_cancel_async(RzaContext *ctx) {\n");
    out.append_string("    rez_async_cancel(&ctx->g_async);\n");
    for (sz i = 0; i < cascades.len(); i++) {
        if (cascades[i].is_async) {
            out.appendf("    ctx->ac_pending_%d = false;\n", cascades[i].seq);
        }
    }
    out.append_string("}\n\n");
}

fn void emit_async_single_drain(Output* out) {
    if (!program_single_async()) return;
    int seq = -1;
    for (sz i = 0; i < cascades.len(); i++) {
        if (cascades[i].is_async) seq = cascades[i].seq;
    }
    assert(seq > 0);
    out.append_string("[[maybe_unused]] static RzaAwaitResult\n");
    out.append_string("rez3asm_async_drain_single(RzaContext *ctx) {\n");
    out.append_string("    RzaAwaitResult drained = {0};\n");
    out.append_string("    assert(ctx->g_async.count <= REZ_ASYNC_MAX);\n");
    out.append_string("    while (ctx->g_async.count > 0) {\n");
    out.append_string("        RezAsyncTask task = ctx->g_async.tasks[ctx->g_async.head];\n");
    out.append_string("        RzaResult status;\n");
    out.appendf("        assert(task.run == ac_run_%d);\n", seq);
    out.append_string("        assert(task.context != NULL);\n");
    out.append_string("        ctx->g_async.tasks[ctx->g_async.head] = (RezAsyncTask){0};\n");
    out.append_string("        ctx->g_async.head = (ctx->g_async.head + 1) % REZ_ASYNC_MAX;\n");
    out.append_string("        ctx->g_async.count--;\n");
    out.appendf("        status = ac_run_%d(task.context);\n", seq);
    out.append_string("        if (status.code == RZA_OK) drained.completed++;\n");
    out.append_string("        if (status.code != RZA_OK && status.code != RZA_ABORT) {\n");
    out.append_string("            drained.result = status;\n");
    out.append_string("            rez_async_cancel(&ctx->g_async);\n");
    out.append_string("            return drained;\n        }\n");
    out.append_string("    }\n");
    out.append_string("    ctx->g_async.head = 0;\n    return drained;\n}\n\n");
}


fn void emit_casc_end(Output* out, int ind, Instr* ins) {
    Cascade* ca = &cascades[ins.a];
    assert(ins.a >= 0);
    assert(ins.a < (int)cascades.len());
    assert(ca.seq > 0);
    assert(ca.block >= 0);
    assert(ca.block < (int)blocks.len());
    assert(ca.name.len > 0);
    if (ca.is_async) {
        pad(out, ind);
        out.appendf("casc_end_%d:\n", ca.seq);
        pad(out, ind + 1);
        out.append_string("(void)0;\n");
        pad(out, ind);
        out.append_string("}\n");
        return;
    }
    pad(out, ind);
    out.appendf("casc_ok_%d = true;\n", ca.seq);
    pad(out, ind);
    out.appendf("casc_end_%d:\n", ca.seq);
    pad(out, ind + 1);
    out.append_string("(void)0;\n");
    pad(out, ind);
    out.appendf("if (casc_ok_%d) {\n", ca.seq);
    pad(out, ind + 1);
    out.appendf("%s = rez_cell_z(%s, 8);\n",
                cell_expr(ca.out_cell), fexpr(ca.out_frame));
    pad(out, ind + 1);
    out.appendf("if (!%s) {\n", cell_expr(ca.out_cell));
    emit_coded_fault(out, ind + 2, "RZA_FAULT_ARENA", ca.line,
                     "out", cells[ca.out_cell].name);
    pad(out, ind + 1);
    out.append_string("}\n");
    emit_hoisted_meds(out, ind + 1, ca.out_cell);
    pad(out, ind);
    out.append_string("}\n");
    pad(out, ind);
    out.append_string("}\n");
}

fn void emit_proc_signature(Output* out, Proc* p, String cname) {
    out.appendf("%s(RzaContext *ctx", cname);
    bool separator = true;
    for (int i = 0; i < p.param_count; i++) {
        ProcParam param = proc_params[(sz)(p.first_param + i)];
        if (param.kind == ProcParamKind.VALUE) {
            out.appendf("%sint64_t %s", separator ? ", " : "", value_cname(param.value));
        } else {
            assert(param.kind == ProcParamKind.MEDIATOR);
            out.appendf("%sRzaMediator %s", separator ? ", " : "", meds[param.med].cname);
        }
        separator = true;
    }
    if (p.returns_value) {
        out.appendf("%sint64_t *rza_result", separator ? ", " : "");
        separator = true;
    }
    if (!separator) out.append_string("void");
    out.append_string(")");
}

fn void emit_internal_proc_signature(Output* out, Proc* p, String cname) {
    out.appendf("%s(RzaContext *ctx", cname);
    for (int i = 0; i < p.param_count; i++) {
        ProcParam param = proc_params[(sz)(p.first_param + i)];
        if (param.kind == ProcParamKind.VALUE) {
            out.appendf(", int64_t %s", value_cname(param.value));
        } else {
            assert(param.kind == ProcParamKind.MEDIATOR);
            out.appendf(", RezCellMed %s", meds[param.med].cname);
        }
    }
    if (p.returns_value) out.append_string(", int64_t *rza_result");
    out.append_string(")");
}

fn void emit_proc_forward_arguments(Output* out, Proc* p, String result,
        bool snapshots = false) {
    out.append_string("ctx");
    bool separator = true;
    for (int i = 0; i < p.param_count; i++) {
        ProcParam param = proc_params[(sz)(p.first_param + i)];
        if (param.kind == ProcParamKind.VALUE) {
            out.appendf("%s%s", separator ? ", " : "", value_cname(param.value));
        } else {
            assert(param.kind == ProcParamKind.MEDIATOR);
            out.appendf("%s%s%s", separator ? ", " : "", meds[param.med].cname,
                snapshots ? ".snapshot" : "");
        }
        separator = true;
    }
    if (p.returns_value) out.appendf("%s%s", separator ? ", " : "", result);
}

fn void emit_call(Output* out, int ind, Instr* ins) {
    Proc* callee = &procs[ins.x];
    pad(out, ind);
    out.appendf("if (!%s(ctx", callee.cname);
    bool separator = true;
    for (int i = 0; i < ins.c; i++) {
        CallArg arg = call_args[ins.b + i];
        if (arg.kind == ProcParamKind.VALUE) {
            out.appendf("%s%s", separator ? ", " : "", value_cname(arg.value));
        } else {
            assert(arg.kind == ProcParamKind.MEDIATOR);
            out.appendf("%s%s", separator ? ", " : "", med_expr(arg.med));
        }
        separator = true;
    }
    if (callee.returns_value) {
        String result = ins.a >= 0 ? cat({ "&", value_cname(ins.a) }) : "NULL";
        out.appendf("%s%s", separator ? ", " : "", result);
    }
    out.append_string(")) goto rza_fault;\n");
}

fn void emit_proc_return_snapshot(Output* out, int ind, Instr* ins) {
    if (ins.a < 0) return;
    Proc* proc = &procs[(sz)(ins.func - 1)];
    pad(out, ind);
    out.appendf("int64_t ret_P_%s;\n", proc.name);
    pad(out, ind);
    out.appendf("ret_P_%s = %s;\n", proc.name, value_cname(ins.a));
}

fn void emit_await(Output* out, int ind, Instr* ins) {
    pad(out, ind);
    out.appendf("bool rza_resume_%d = ctx->g_activity == RZA_CONTEXT_EXECUTING;\n", ins.line);
    pad(out, ind);
    out.appendf("if (rza_resume_%d) ctx->g_activity = RZA_CONTEXT_DRAINING;\n", ins.line);
    pad(out, ind);
    out.appendf("RzaAwaitResult awaited_%d = %s;\n", ins.line, async_drain_expr());
    pad(out, ind);
    out.appendf("if (rza_resume_%d) ctx->g_activity = RZA_CONTEXT_EXECUTING;\n", ins.line);
    pad(out, ind);
    out.appendf("%s = (int64_t)awaited_%d.completed;\n", value_cname(ins.a), ins.line);
    pad(out, ind);
    out.appendf("if (awaited_%d.result.code != RZA_OK) goto rza_fault;\n", ins.line);
}

fn bool is_async_block(int block) {
    if (block < 0 || block >= (int)blocks.len()) return false;
    if (blocks[block].kind != 2) return false;
    int ci = blocks[block].aux - 1;
    assert(ci >= 0);
    assert(ci < (int)cascades.len());
    return cascades[ci].is_async;
}

fn void hoist_reset() {
    for (sz i = 0; i < meds.len(); i++) {
        hoist_med[i] = false;
        hoist_ready[i] = false;
    }
}

fn bool hoist_allowed(Op op) {
    switch (op) {
        case Op.LOAD: case Op.STORE: case Op.MOV: case Op.CVT: case Op.BITCAST:
        case Op.ALU3: case Op.ALU1: case Op.PRINT: case Op.LABEL: case Op.JMP:
        case Op.BRZ: case Op.BRNZ:
        case Op.RET: case Op.RAISE: case Op.PROBE: case Op.VIEW:
            return true;
        default:
            return false;
    }
}

fn void proc_hoist_prepare(int pi) {
    hoist_reset();
    int first, end;
    func_instr_bounds(pi + 1, &first, &end);
    for (int i = first; i < end; i++) {
        if (!hoist_allowed(instrs[i].op)) return;
    }
    bool prefix = true;
    for (int i = first; i < end; i++) {
        Instr* ins = &instrs[i];
        if (ins.op == Op.JMP || ins.op == Op.BRZ || ins.op == Op.BRNZ) prefix = false;
        if (prefix && (ins.op == Op.LOAD || ins.op == Op.STORE)) hoist_med[ins.x] = true;
    }
}

fn void emit_body(Output* out, int func) {
    int ind = 1;
    assert(func >= 0 && func <= (int)procs.len());
    if (func == 0) {
        hoist_reset();
    } else {
        proc_hoist_prepare(func - 1);
    }
    int first, end;
    func_instr_bounds(func, &first, &end);
    for (int i = first; i < end; i++) {
        Instr* ins = &instrs[i];
        if ((func == 0 && ins.func != 0) || is_async_block(ins.block)) continue;
        assert(ins.line > 0);
        assert(ins.block < (int)blocks.len());
        bool in_casc = blocks[ins.block].kind == 2;
        switch (ins.op) {
            case Op.LABEL:
                emit_label(out, ind, ins);
            case Op.CAV: case Op.RES: case Op.MED: case Op.VIEW:
            case Op.RAISE: case Op.DECAY: case Op.PROBE:
                emit_own(out, ind, ins);
            case Op.CASC:
                emit_casc_start(out, ind, ins);
                ind++;
            case Op.ENDC:
                ind--;
                emit_casc_end(out, ind, ins);
            case Op.LOAD:
                emit_load(out, ind, ins, in_casc);
            case Op.STORE:
                emit_store(out, ind, ins, in_casc);
            case Op.MOV:
                emit_mov(out, ind, ins);
            case Op.ALU3:
                emit_alu3(out, ind, ins);
            case Op.ALU1:
                if (ins.scalar_type != ScalarType.I64) {
                    emit_numeric8_alu1(out, ind, ins);
                } else {
                    pad(out, ind);
                    out.appendf("%s = %s(%s, 1);\n", value_cname(ins.a),
                                alu_emit_name(ins.alu_op), value_cname(ins.a));
                }
            case Op.CVT: case Op.BITCAST:
                emit_float_conversion(out, ind, ins);
            case Op.PRINT:
                pad(out, ind);
                out.appendf("printf(\"%%lld\\n\", (long long)%s);\n", value_cname(ins.a));
            case Op.JMP: emit_jump(out, ind, ins);
            case Op.BRZ: case Op.BRNZ: emit_branch(out, ind, ins);
            case Op.CALL: emit_call(out, ind, ins);
            case Op.AWAIT: emit_await(out, ind, ins);
            case Op.RET: emit_proc_return_snapshot(out, ind, ins);
            case Op.LAYOUT:
                // Procedure and top-level epilogues close frames without draining.
                // Standalone main finalizes only after a successful top-level return.
        }
    }
}

fn bool proc_has_crc32c(int pi) {
    assert(pi >= 0 && pi < (int)procs.len());
    assert(proc_emit_info[pi].seen);
    return proc_emit_info[pi].has_crc32c;
}

fn bool crc_name_used(String candidate) {
    for (sz i = 0; i < procs.len(); i++) {
        String existing = g_lib_mode ? cat({ "rza_", procs[i].name }) : procs[i].cname;
        if (existing == candidate) return true;
    }
    return false;
}

fn String crc_variant_name(String base, String kind) {
    int salt = 0;
    while (true) {
        assert(salt >= 0 && salt <= (int)procs.len());
        DString out = dstring::new(workmem);
        defer out.free();
        out.appendf("%s_crc%d_%s", base, salt, kind);
        String candidate = out.copy_str(workmem);
        if (!crc_name_used(candidate)) return candidate;
        salt++;
    }
}

fn bool proc_frame_free(int pi) {
    assert(pi >= 0 && pi < (int)procs.len());
    assert(proc_emit_info[pi].seen);
    return proc_emit_info[pi].frame_free && !proc_emit_info[pi].has_crc32c;
}

fn void emit_proc_entry(Output* out, Proc* p) {
    out.append_string("[[maybe_unused]] static bool ");
    emit_internal_proc_signature(out, p, p.cname);
    out.append_string(" {\n");
}

fn void emit_proc_frame_reset(Output* out, Proc* p) {
    out.appendf("    if (!rez_frame_reset(&ctx->g_runtime, &ctx->%s, "
                "ctx->f_field, ctx->A_%s, %d)) {\n",
                frames[p.frame].cname, frames[p.frame].cname, frames[p.frame].cap);
    emit_coded_fault(out, 2, "RZA_FAULT_FRAME", p.line, "frame allocation", p.name);
    out.append_string("    }\n");
}

fn void emit_proc_frame_decay(Output* out, Proc* p) {
    emit_decay_subtree(out, 1, p.frame);
    out.appendf("    rez_decay(&ctx->g_runtime, &ctx->%s);\n", frames[p.frame].cname);
}

fn void emit_cancel_on_fault(Output* out, int ind) {
    if (!program_has_async()) return;
    pad(out, ind);
    out.append_string("rez3asm_cancel_async(ctx);\n");
}

fn void emit_proc_result_publish(Output* out, Proc* p) {
    if (!p.returns_value) return;
    out.appendf("    if (rza_result != NULL) *rza_result = ret_P_%s;\n", p.name);
}

fn void emit_proc_mediator_references(Output* out, Proc* p) {
    for (int i = 0; i < p.param_count; i++) {
        ProcParam param = proc_params[(sz)(p.first_param + i)];
        if (param.kind != ProcParamKind.MEDIATOR) continue;
        out.appendf("    (void)%s;\n", meds[param.med].cname);
    }
}

fn void emit_proc_body(Output* out, int pi, bool lifecycle) {
    Proc* p = &procs[pi];
    scan_live_values(pi + 1, &function_live_values);
    emit_value_decls(out, 1, &function_live_values);
    if (lifecycle) emit_proc_frame_reset(out, p);
    emit_body(out, pi + 1);
    emit_value_writeonly(out, 1, &function_live_values);
    emit_proc_mediator_references(out, p);
    emit_drain_result_check(out);
    if (lifecycle) emit_proc_frame_decay(out, p);
    emit_proc_result_publish(out, p);
    out.append_string("    return true;\n");
    out.append_string("rza_fault:\n");
    emit_cancel_on_fault(out, 1);
    if (lifecycle) emit_proc_frame_decay(out, p);
    out.append_string("    return false;\n}\n");
}

fn void emit_host_enter(Output* out) {
    out.append_string("    if (!rez3asm_host_enter(ctx, RZA_CONTEXT_BOOTED,\n");
    out.append_string("            RZA_CONTEXT_EXECUTING)) {\n");
    out.append_string("        return rez3asm_entry_result(ctx);\n    }\n");
}

fn void emit_proc_mediator_validation(Output* out, Proc* p) {
    for (int i = 0; i < p.param_count; i++) {
        ProcParam param = proc_params[(sz)(p.first_param + i)];
        if (param.kind != ProcParamKind.MEDIATOR) continue;
        uint layout = param.layout >= 0 ? (uint)param.layout + 1 : 0;
        out.appendf("    if (!rez3asm_mediator_contract_ok(ctx, %s, %du, %s, %s)) {\n",
            meds[param.med].cname, layout, param.read_only ? "true" : "false",
            param.requires_field_root ? "true" : "false");
        out.append_string("        rez3asm_fault(ctx, RZA_FAULT_MEDIATOR_CONTRACT, 0,\n");
        out.appendf("            \"mediator contract\", \"%s\");\n", param.name);
        out.append_string("        return rez3asm_host_leave(ctx);\n    }\n");
    }
}

fn void emit_proc_host_call(Output* out, Proc* p, String result) {
    out.appendf("    (void)%s(", p.cname);
    emit_proc_forward_arguments(out, p, result, true);
    out.append_string(");\n");
}

fn void emit_proc_wrapper(Output* out, Proc* p) {
    out.append_string("RzaResult ");
    emit_proc_signature(out, p, cat({ "rza_", p.name }));
    out.append_string(" {\n");
    emit_host_enter(out);
    emit_proc_mediator_validation(out, p);
    emit_proc_host_call(out, p, "rza_result");
    out.append_string("    return rez3asm_host_leave(ctx);\n}\n\n");
}

fn void emit_proc_host(Output* out, int pi) {
    Proc* p = &procs[pi];
    out.append_string("RzaResult ");
    emit_proc_signature(out, p, cat({ "rza_", p.name }));
    out.append_string(" {\n");
    if (p.returns_value) out.append_string("    int64_t rza_host_result;\n");
    emit_host_enter(out);
    emit_proc_mediator_validation(out, p);
    emit_proc_frame_reset(out, p);
    String result = p.returns_value ? "&rza_host_result" : "rza_result";
    emit_proc_host_call(out, p, result);
    emit_drain_result_check(out);
    emit_proc_frame_decay(out, p);
    if (p.returns_value) {
        out.append_string("    if (rza_result != NULL) *rza_result = rza_host_result;\n");
    }
    out.append_string("    return rez3asm_host_leave(ctx);\n");
    out.append_string("rza_fault:\n");
    emit_cancel_on_fault(out, 1);
    emit_proc_frame_decay(out, p);
    out.append_string("    return rez3asm_host_leave(ctx);\n}\n\n");
}

fn void emit_proc(Output* out, int pi) {
    Proc* p = &procs[pi];
    assert(pi >= 0 && pi < (int)procs.len());
    assert(p.frame >= 0 && p.frame < (int)frames.len());
    assert(p.block >= 0 && p.block < (int)blocks.len());
    assert(p.line > 0 && p.cname.len > 0);
    assert(frames[p.frame].is_procframe);
    assert(frames[p.frame].cap <= ARENA_FRAME_MAX);
    if (proc_frame_free(pi)) {
        emit_proc_entry(out, p);
        emit_proc_body(out, pi, false);
        if (g_lib_mode) emit_proc_host(out, pi);
        return;
    }
    if (!proc_has_crc32c(pi)) {
        emit_proc_entry(out, p);
        emit_proc_body(out, pi, true);
        if (g_lib_mode) emit_proc_wrapper(out, p);
        return;
    }
    String base = g_lib_mode ? cat({ "rza_", p.name }) : p.cname;
    String portable = crc_variant_name(base, "portable");
    String hardware = crc_variant_name(base, "sse42");
    out.append_string("static bool ");
    emit_internal_proc_signature(out, p, portable);
    out.append_string(" {\n");
    emit_crc_direct = false;
    emit_proc_body(out, pi, true);
    out.append_string("#if REZ_CRC32C_X86\n#if REZ_CRC32C_GNU\n");
    out.append_string("__attribute__((target(\"sse4.2\")))\n#endif\n");
    out.append_string("static bool ");
    emit_internal_proc_signature(out, p, hardware);
    out.append_string(" {\n");
    emit_crc_direct = true;
    emit_proc_body(out, pi, true);
    emit_crc_direct = false;
    out.append_string("#endif\n");
    emit_proc_entry(out, p);
    out.append_string("#if REZ_CRC32C_X86\n");
    out.appendf("    if (rez_crc32c_hardware(&ctx->g_runtime)) return %s(", hardware);
    emit_proc_forward_arguments(out, p, "rza_result");
    out.append_string(");\n#endif\n");
    out.appendf("    return %s(", portable);
    emit_proc_forward_arguments(out, p, "rza_result");
    out.append_string(");\n}\n\n");
    if (g_lib_mode) emit_proc_wrapper(out, p);
}

fn void emit_top_core(Output* out, String name) {
    out.appendf("static bool %s(RzaContext *ctx) {\n", name);
    scan_live_values(0, &function_live_values);
    assert(frames[0].is_field);
    assert(frames[0].cap >= 64 && frames[0].cap <= ARENA_FRAME_MAX);
    emit_value_decls(out, 1, &function_live_values);
    out.appendf("    if (!rez_frame_reset(&ctx->g_runtime, "
                "ctx->f_field, NULL, ctx->A_field, %d)) {\n", frames[0].cap);
    emit_coded_fault(out, 2, "RZA_FAULT_FRAME", 0, "frame allocation", "field");
    out.append_string("    }\n");
    emit_body(out, 0);
    emit_value_writeonly(out, 1, &function_live_values);
    emit_drain_result_check(out);
    out.append_string("    return true;\n");
    out.append_string("rza_fault:\n");
    emit_cancel_on_fault(out, 1);
    out.append_string("    return false;\n}\n\n");
}

fn void emit_main(Output* out) {
    emit_top_core(out, "rez3asm_main");
    out.append_string("int main(void) {\n    static RzaContext ctx;\n");
    out.append_string("    rza_context_init(&ctx);\n");
    out.append_string("    (void)rez3asm_main(&ctx);\n");
    if (program_has_async()) {
        out.append_string("    if (ctx.g_result.code == RZA_OK && ctx.g_async.count != 0) {\n");
        if (program_single_async()) {
            out.append_string("        (void)rez3asm_async_drain_single(&ctx);\n");
        } else {
            out.append_string("        (void)rez_async_drain(&ctx.g_async);\n");
        }
        out.append_string("        if (ctx.g_result.code != RZA_OK) rez3asm_cancel_async(&ctx);\n");
        out.append_string("    }\n");
    }
    out.append_string("    return ctx.g_result.code == RZA_OK ? 0 : 1;\n}\n");
}

fn void emit_boot(Output* out) {
    emit_top_core(out, "rez3asm_boot");
    out.append_string("RzaResult rza_boot(RzaContext *ctx) {\n");
    out.append_string("    if (!rez3asm_host_enter(ctx, RZA_CONTEXT_READY,\n");
    out.append_string("            RZA_CONTEXT_EXECUTING)) {\n");
    out.append_string("        return rez3asm_entry_result(ctx);\n    }\n");
    out.append_string("    (void)rez3asm_boot(ctx);\n");
    out.append_string("    RzaResult result = rez3asm_host_leave(ctx);\n");
    out.append_string("    ctx->g_state = result.code == RZA_OK ?\n");
    out.append_string("        RZA_CONTEXT_BOOTED : RZA_CONTEXT_BOOT_FAILED;\n");
    out.append_string("    return result;\n}\n");
}

fn void emit_frame_ownership(Output* out) {
    out.append_string("static bool rez3asm_frame_owned(RzaContext *ctx, RezCavity *cavity) {\n");
    out.append_string("    if (cavity == NULL) return false;\n");
    for (sz i = 0; i < frames.len(); i++) {
        out.appendf("    if (cavity == %s) return true;\n", fexpr((int)i));
    }
    out.append_string("    return false;\n}\n\n");
}

fn void emit_allocation_ownership(Output* out) {
    out.append_string("static bool rez3asm_allocation_owned(\n");
    out.append_string("    RzaContext *ctx, uint32_t *allocation) {\n");
    out.append_string("    (void)ctx;\n");
    out.append_string("    if (allocation == NULL) return true;\n");
    for (sz i = 0; i < cascades.len(); i++) {
        if (!cascades[i].is_async) continue;
        out.appendf("    if (allocation == &ctx->ac_out_gen_%d) return true;\n",
            cascades[i].seq);
    }
    out.append_string("    return false;\n}\n\n");
}

fn void emit_accessor_support(Output* out) {
    out.append_string("static bool rez3asm_accessor_ok(RzaContext *ctx) {\n");
    out.append_string("    if (ctx == NULL || ctx->g_self != ctx ||\n");
    out.append_string("            ctx->g_activity != RZA_CONTEXT_IDLE) return false;\n");
    out.append_string("    return ctx->g_state == RZA_CONTEXT_READY ||\n");
    out.append_string("        ctx->g_state == RZA_CONTEXT_BOOTED ||\n");
    out.append_string("        ctx->g_state == RZA_CONTEXT_BOOT_FAILED;\n}\n\n");
    emit_frame_ownership(out);
    emit_allocation_ownership(out);
}

fn void emit_frame_accessors(Output* out) {
    for (sz i = 0; i < frames.len(); i++) {
        assert(frames[i].name.len > 0);
        assert(frames[i].cname.len > 0);
        assert(frames[i].scope >= 0);
        out.appendf("RezCavity *rza_frame_%s(RzaContext *ctx) {\n", frames[i].name);
        out.append_string("    if (!rez3asm_accessor_ok(ctx)) return NULL;\n");
        out.appendf("    return %s;\n}\n", fexpr((int)i));
    }
}

fn void emit_mediator_accessors(Output* out) {
    for (sz i = 0; i < meds.len(); i++) {
        if (med_has_symbolic_extent((int)i)) continue;
        assert(meds[i].cell >= 0 && meds[i].cell < (int)cells.len());
        assert(meds[i].name.len > 0 && meds[i].gen > 0);
        out.appendf("RzaMediator rza_med_%s(RzaContext *ctx) {\n", meds[i].name);
        out.append_string("    if (!rez3asm_accessor_ok(ctx)) return (RzaMediator){0};\n");
        out.append_string("    return (RzaMediator){\n");
        out.appendf("        .context = ctx, .snapshot = %s, .epoch = ctx->g_epoch,\n",
            med_expr((int)i));
        out.appendf("        .export_id = %du, .layout_id = %du,\n",
            mediator_export_id((int)i), mediator_layout_id((int)i));
        out.append_string("        .capability = RZA_MEDIATOR_RW\n    };\n}\n");
    }
    out.append_string("RzaMediator rza_med_ro(RzaMediator mediator) {\n");
    out.append_string("    if (mediator.capability == RZA_MEDIATOR_RW) {\n");
    out.append_string("        mediator.capability = RZA_MEDIATOR_RO;\n    }\n");
    out.append_string("    return mediator;\n}\n");
}

fn void emit_await_and_arena(Output* out) {
    out.append_string("RzaAwaitResult rza_await(RzaContext *ctx) {\n");
    out.append_string("    if (!rez3asm_host_enter(ctx, RZA_CONTEXT_BOOTED,\n");
    out.append_string("            RZA_CONTEXT_DRAINING)) {\n");
    out.append_string("        return (RzaAwaitResult){ .result = rez3asm_entry_result(ctx) };\n");
    out.append_string("    }\n");
    out.appendf("    RzaAwaitResult drained = %s;\n", async_drain_expr());
    out.append_string("    if (drained.result.code != RZA_OK) rez3asm_cancel_async(ctx);\n");
    out.append_string("    drained.result = rez3asm_host_leave(ctx);\n");
    out.append_string("    return drained;\n}\n");
    out.append_string("void *rza_arena_alloc(RzaContext *ctx, RezCavity *cavity,\n");
    out.append_string("    uint64_t size) {\n");
    out.append_string("    if (!rez3asm_accessor_ok(ctx) ||\n");
    out.append_string("            ctx->g_state != RZA_CONTEXT_BOOTED) return NULL;\n");
    out.append_string("    if (!rez3asm_frame_owned(ctx, cavity)) return NULL;\n");
    out.append_string("    return rez_cell_z(cavity, size);\n}\n");
}

fn void emit_host_api(Output* out) {
    assert(g_lib_mode);
    assert(frames.len() <= NODE_MAX);
    assert(meds.len() <= NODE_MAX);
    out.append_string("\n/* Host API: frames, mediators, and arena. */\n");
    emit_accessor_support(out);
    emit_frame_accessors(out);
    emit_mediator_accessors(out);
    out.append_string("uint32_t rza_rez3ext_abi(void) { return REZ3EXT_ABI; }\n");
    out.append_string("void rza_set_diagnostic_handler(RzaContext *ctx,\n");
    out.append_string("    RzaDiagnosticHandler handler, void *context) {\n");
    out.append_string("    if (ctx == NULL || ctx->g_self != ctx) return;\n");
    out.append_string("    ctx->g_diag = handler;\n    ctx->g_diag_context = context;\n}\n");
    emit_await_and_arena(out);
    out.append_string("void *rza_deref_cell(RzaContext *ctx, RzaMediator mediator) {\n");
    out.append_string("    if (!rez3asm_accessor_ok(ctx)) return NULL;\n");
    out.append_string("    if (!rez3asm_mediator_contract_ok(\n");
    out.append_string("            ctx, mediator, mediator.layout_id, true, false))\n");
    out.append_string("        return NULL;\n");
    out.append_string("    if (!rez_cell_med_metadata_ok(mediator.snapshot) ||\n");
    out.append_string("            !rez3asm_frame_owned(ctx, mediator.snapshot.owner) ||\n");
    out.append_string("            !rez3asm_frame_owned(ctx, mediator.snapshot.home) ||\n");
    out.append_string("            !rez3asm_allocation_owned(\n");
    out.append_string("                ctx, mediator.snapshot.allocation)) {\n");
    out.append_string("        return NULL;\n    }\n");
    out.append_string("    return rez_deref_cell(mediator.snapshot);\n}\n");
}

fn void emit_generated_include(Output* out, String library_header) {
    if (g_lib_mode) {
        out.appendf("#include \"%s\"\n\n", library_header);
        return;
    }
    out.append_string("#include \"rez3ext.h\"\n\n");
}

fn String emit(String library_header = "") {
    assert(violations == 0);
    assert(frames.len() > 0 && frames[0].is_field);
    assert(!g_lib_mode || library_header.len > 0);
    Output out;
    out.init(8192, OUTPUT_BYTES_MAX);
    assert(frames.len() <= NODE_MAX);
    assert(cells.len() <= NODE_MAX);
    assert(meds.len() <= NODE_MAX);
    assert(procs.len() <= NODE_MAX);
    assert(cascades.len() <= NODE_MAX);
    assert(blocks.len() <= NODE_MAX);
    assert(labels.len() <= NODE_MAX);
    assert(instrs.len() <= NODE_MAX);
    assert(out.max_bytes == OUTPUT_BYTES_MAX);
    assert(out.text.len() == 0);
    prepare_emit_info();
    out.append_string("/* Source-SHA256: ");
    foreach (byte : source_hash) out.appendf("%02x", (uint)byte);
    out.append_string(" */\n");
    out.append_string("/* Generated by rez3asm (C3) — REZ3-ASM -> C23 */\n");
    out.append_string("#include <stdio.h>\n");
    out.append_string("#include <stdint.h>\n");
    out.append_string("#include <stdlib.h>\n");
    emit_float_support(&out);
    emit_generated_include(&out, library_header);
    out.append_string("#if defined(_MSC_VER)\n");
    out.append_string("/* Generated labels may follow unconditional jumps. */\n");
    out.append_string("#pragma warning(disable: 4702)\n#endif\n\n");
    if (!g_lib_mode) emit_context_definition(&out);
    emit_fault_support(&out);
    emit_mediator_origin_support(&out);
    emit_mediator_validation_support(&out);
    emit_context_lifecycle(&out);
    emit_async_callbacks(&out);
    emit_async_cancel_support(&out);
    emit_async_single_drain(&out);
    for (sz i = 0; i < procs.len(); i++) {
        Proc* p = &procs[i];
        if (g_lib_mode && proc_frame_free((int)i)) {
            out.append_string("static bool ");
            emit_internal_proc_signature(&out, p, p.cname);
            out.append_string(";\n");
        }
        if (!g_lib_mode) {
            out.append_string("[[maybe_unused]] static bool ");
            emit_internal_proc_signature(&out, p, p.cname);
            out.append_string(";\n");
        }
    }
    if (procs.len() > 0) out.append_string("\n");
    for (sz i = 0; i < procs.len(); i++) {
        emit_proc(&out, (int)i);
        out.append_string("\n");
    }
    if (g_lib_mode) {
        emit_boot(&out);
        emit_host_api(&out);
    } else {
        emit_main(&out);
    }
    out.append_string("\n");
    if (out.overflow) {
        viol(0, "STRUCT", "generated C exceeds static budget");
        return "";
    }
    return out.str_view();
}
