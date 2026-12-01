module rez3asm;

import std::core::dstring;

struct MigrationBlock {
    int first;
    int end;
    int label;
    int target;
    int next;
    int pred;
    int pred_count;
    bool implicit_pred;
    bool reachable;
    uint uses;
    uint writes;
    uint live_in;
    uint live_out;
    uint params;
    int[16] input;
    int[16] output;
    int[16] param_versions;
}

struct MigrationVersion {
    String name;
}

MigrationBlock[NODE_MAX] migration_blocks;
MigrationVersion[NODE_MAX * 2] migration_versions;
int[NODE_MAX] migration_label_blocks;
int[NODE_MAX] migration_line_instr;
int[NODE_MAX] migration_a;
int[NODE_MAX] migration_b;
int[NODE_MAX] migration_c;
int[NODE_MAX * 16] migration_edge_versions;
int[16] migration_current;
int[16] migration_serial;
int migration_block_count;
int migration_version_count;

fn bool migration_terminal(Op op) {
    return op == Op.JMP || op == Op.BRZ || op == Op.BRNZ || op == Op.RET;
}

fn int migration_label_at(Instr* ins) {
    for (sz i = 0; i < labels.len(); i++) {
        if (labels[i].line == ins.line && labels[i].block == ins.block) return (int)i;
    }
    return -1;
}

fn int migration_add_block(int first) {
    if (migration_block_count >= NODE_MAX) return -1;
    int index = migration_block_count++;
    MigrationBlock* block = &migration_blocks[index];
    *block = {
        .first = first, .label = -1, .target = -1, .next = -1, .pred = -1
    };
    for (int reg = 0; reg < 16; reg++) {
        block.input[reg] = -1;
        block.output[reg] = -1;
        block.param_versions[reg] = -1;
    }
    return index;
}

fn bool migration_build_blocks() {
    migration_block_count = 0;
    for (sz i = 0; i < instrs.len(); i++) {
        migration_a[i] = -1;
        migration_b[i] = -1;
        migration_c[i] = -1;
        for (int reg = 0; reg < 16; reg++) migration_edge_versions[i * 16 + reg] = -1;
        bool boundary = i == 0 || instrs[i].op == Op.LABEL ||
            migration_terminal(instrs[i - 1].op);
        if (!boundary) continue;
        int block = migration_add_block((int)i);
        if (block < 0) return false;
        int label = instrs[i].op == Op.LABEL ? migration_label_at(&instrs[i]) : -1;
        migration_blocks[block].label = label;
        if (label >= 0) migration_label_blocks[label] = block;
    }
    for (int block = 0; block < migration_block_count; block++) {
        int end = block + 1 < migration_block_count ?
            migration_blocks[block + 1].first : (int)instrs.len();
        migration_blocks[block].end = end;
    }
    return true;
}

fn int migration_target_block(Instr* ins) {
    int? found = label_map.get(label_key(ins.block, ins.s1));
    if (catch found) return -1;
    return migration_label_blocks[found];
}

fn void migration_add_pred(int target, int pred, bool implicit) {
    MigrationBlock* block = &migration_blocks[target];
    block.pred = block.pred_count == 0 ? pred : -2;
    block.pred_count++;
    block.implicit_pred |= implicit;
}

fn bool migration_connect_blocks() {
    for (int i = 0; i < migration_block_count; i++) {
        MigrationBlock* block = &migration_blocks[i];
        Instr* last = &instrs[(sz)(block.end - 1)];
        if (last.op == Op.JMP || last.op == Op.BRZ || last.op == Op.BRNZ) {
            block.target = migration_target_block(last);
            if (block.target < 0) return false;
            migration_add_pred(block.target, i, false);
        }
        if (last.op != Op.JMP && last.op != Op.RET && i + 1 < migration_block_count) {
            block.next = i + 1;
            migration_add_pred(block.next, i, true);
        }
    }
    return true;
}

fn bool migration_read(MigrationBlock* block, int id) {
    if (id < 0 || id >= 16) return false;
    uint bit = 1u << id;
    if ((block.writes & bit) == 0) block.uses |= bit;
    return true;
}

fn bool migration_write(MigrationBlock* block, int id) {
    if (id < 0 || id >= 16) return false;
    block.writes |= 1u << id;
    return true;
}

fn bool migration_scan_view(MigrationBlock* block, Instr* ins) {
    Med* med = &meds[ins.x];
    if (med.view_offset.operand_kind == OperandKind.REGISTER &&
            !migration_read(block, med.view_offset.reg)) return false;
    if (med.view_length.operand_kind == OperandKind.REGISTER &&
            !migration_read(block, med.view_length.reg)) return false;
    return true;
}

fn bool migration_scan_instr(MigrationBlock* block, Instr* ins) {
    switch (ins.op) {
        case Op.MOV:
            if (ins.operand_kind == OperandKind.REGISTER && !migration_read(block, ins.b)) {
                return false;
            }
            return migration_write(block, ins.a);
        case Op.ALU1:
            return migration_read(block, ins.a) && migration_write(block, ins.a);
        case Op.ALU3:
            if (!migration_read(block, ins.b)) return false;
            if (ins.operand_kind == OperandKind.REGISTER && !migration_read(block, ins.c)) {
                return false;
            }
            return migration_write(block, ins.a);
        case Op.CVT: case Op.BITCAST:
            return migration_read(block, ins.b) && migration_write(block, ins.a);
        case Op.PRINT: case Op.BRZ: case Op.BRNZ:
            return migration_read(block, ins.a);
        case Op.LOAD:
            if (ins.c >= 0 && !migration_read(block, ins.c)) return false;
            return migration_write(block, ins.a);
        case Op.STORE:
            if (!migration_read(block, ins.a)) return false;
            return ins.c < 0 || migration_read(block, ins.c);
        case Op.VIEW:
            return migration_scan_view(block, ins);
        case Op.AWAIT:
            return migration_write(block, ins.a);
        default:
            return true;
    }
}

fn bool migration_scan_blocks() {
    for (int i = 0; i < migration_block_count; i++) {
        MigrationBlock* block = &migration_blocks[i];
        for (int j = block.first; j < block.end; j++) {
            if (!migration_scan_instr(block, &instrs[j])) return false;
        }
    }
    return true;
}

fn uint migration_successor_liveness(int index) {
    MigrationBlock* block = &migration_blocks[index];
    uint result = 0;
    if (block.target >= 0) result |= migration_blocks[block.target].live_in;
    if (block.next >= 0) result |= migration_blocks[block.next].live_in;
    return result;
}

fn bool migration_compute_liveness() {
    for (int iteration = 0; iteration <= migration_block_count * 16; iteration++) {
        bool changed = false;
        for (int i = migration_block_count - 1; i >= 0; i--) {
            MigrationBlock* block = &migration_blocks[i];
            uint out = migration_successor_liveness(i);
            uint incoming = block.uses | (out & ~block.writes);
            if (out == block.live_out && incoming == block.live_in) continue;
            block.live_out = out;
            block.live_in = incoming;
            changed = true;
        }
        if (!changed) return true;
    }
    return false;
}

fn bool migration_mark_reachable() {
    if (migration_block_count == 0) return true;
    migration_blocks[0].reachable = true;
    for (int iteration = 0; iteration < migration_block_count; iteration++) {
        bool changed = false;
        for (int i = 0; i < migration_block_count; i++) {
            if (!migration_blocks[i].reachable) continue;
            int target = migration_blocks[i].target;
            int next = migration_blocks[i].next;
            if (target >= 0 && !migration_blocks[target].reachable) {
                migration_blocks[target].reachable = true;
                changed = true;
            }
            if (next >= 0 && !migration_blocks[next].reachable) {
                migration_blocks[next].reachable = true;
                changed = true;
            }
        }
        if (!changed) break;
    }
    for (int i = 0; i < migration_block_count; i++) {
        MigrationBlock* block = &migration_blocks[i];
        if (!block.reachable && (block.uses != 0 || block.live_out != 0)) return false;
    }
    return true;
}

fn bool migration_plan_params() {
    for (int i = 0; i < migration_block_count; i++) {
        MigrationBlock* block = &migration_blocks[i];
        if (i == 0 && block.pred_count > 0 && block.live_in != 0) return false;
        if (block.label < 0 || block.pred_count <= 1 || block.live_in == 0) continue;
        if (block.implicit_pred) return false;
        block.params = block.live_in;
    }
    return migration_mark_reachable();
}

fn int migration_fresh_version(int reg) {
    if (migration_version_count >= NODE_MAX * 2) return -1;
    for (int attempt = 0; attempt < NODE_MAX; attempt++) {
        int serial = migration_serial[reg]++;
        DString name = dstring::new(workmem);
        if (serial == 0) {
            name.appendf("_mr%d", reg);
        } else {
            name.appendf("_mr%d_%d", reg, serial);
        }
        String candidate = name.copy_str(workmem);
        if (value_find_in_scope(candidate, 0) >= 0) continue;
        int id = migration_version_count++;
        migration_versions[id].name = candidate;
        return id;
    }
    return -1;
}

fn int migration_read_version(int reg) {
    if (reg < 0 || reg >= 16) return -1;
    return migration_current[reg];
}

fn int migration_write_version(int reg) {
    if (reg < 0 || reg >= 16) return -1;
    int id = migration_fresh_version(reg);
    if (id >= 0) migration_current[reg] = id;
    return id;
}

fn bool migration_map_view(int index) {
    Med* med = &meds[instrs[index].x];
    if (med.view_offset.operand_kind == OperandKind.REGISTER) {
        migration_a[index] = migration_read_version(med.view_offset.reg);
        if (migration_a[index] < 0) return false;
    }
    if (med.view_length.operand_kind == OperandKind.REGISTER) {
        migration_b[index] = migration_read_version(med.view_length.reg);
        if (migration_b[index] < 0) return false;
    }
    return true;
}

fn bool migration_map_instr(int index) {
    Instr* ins = &instrs[index];
    switch (ins.op) {
        case Op.MOV:
            if (ins.operand_kind == OperandKind.REGISTER) {
                migration_b[index] = migration_read_version(ins.b);
                if (migration_b[index] < 0) return false;
            }
            migration_a[index] = migration_write_version(ins.a);
            return migration_a[index] >= 0;
        case Op.ALU1:
            migration_b[index] = migration_read_version(ins.a);
            migration_a[index] = migration_write_version(ins.a);
            return migration_b[index] >= 0 && migration_a[index] >= 0;
        case Op.ALU3:
            migration_b[index] = migration_read_version(ins.b);
            if (migration_b[index] < 0) return false;
            if (ins.operand_kind == OperandKind.REGISTER) {
                migration_c[index] = migration_read_version(ins.c);
                if (migration_c[index] < 0) return false;
            }
            migration_a[index] = migration_write_version(ins.a);
            return migration_a[index] >= 0;
        case Op.CVT: case Op.BITCAST:
            migration_b[index] = migration_read_version(ins.b);
            migration_a[index] = migration_write_version(ins.a);
            return migration_b[index] >= 0 && migration_a[index] >= 0;
        case Op.PRINT: case Op.BRZ: case Op.BRNZ:
            migration_a[index] = migration_read_version(ins.a);
            return migration_a[index] >= 0;
        case Op.LOAD:
            if (ins.c >= 0) migration_c[index] = migration_read_version(ins.c);
            migration_a[index] = migration_write_version(ins.a);
            return (ins.c < 0 || migration_c[index] >= 0) && migration_a[index] >= 0;
        case Op.STORE:
            migration_a[index] = migration_read_version(ins.a);
            if (ins.c >= 0) migration_c[index] = migration_read_version(ins.c);
            return migration_a[index] >= 0 && (ins.c < 0 || migration_c[index] >= 0);
        case Op.VIEW:
            return migration_map_view(index);
        case Op.AWAIT:
            migration_a[index] = migration_write_version(ins.a);
            return migration_a[index] >= 0;
        default:
            return true;
    }
}

fn bool migration_set_edge_versions(int block_index) {
    MigrationBlock* block = &migration_blocks[block_index];
    if (block.target < 0) return true;
    MigrationBlock* target = &migration_blocks[block.target];
    int index = block.end - 1;
    for (int reg = 0; reg < 16; reg++) {
        if ((target.params & (1u << reg)) == 0) continue;
        int version = migration_current[reg];
        if (version < 0) return false;
        migration_edge_versions[index * 16 + reg] = version;
    }
    return true;
}

fn bool migration_prepare_input(int index) {
    MigrationBlock* block = &migration_blocks[index];
    for (int reg = 0; reg < 16; reg++) migration_current[reg] = -1;
    if (index > 0 && block.pred_count == 1) {
        if (block.pred < 0 || block.pred >= index) return false;
        for (int reg = 0; reg < 16; reg++) {
            migration_current[reg] = migration_blocks[block.pred].output[reg];
        }
    }
    for (int reg = 0; reg < 16; reg++) {
        if ((block.params & (1u << reg)) == 0) continue;
        int version = migration_fresh_version(reg);
        if (version < 0) return false;
        block.param_versions[reg] = version;
        migration_current[reg] = version;
    }
    for (int reg = 0; reg < 16; reg++) block.input[reg] = migration_current[reg];
    return true;
}

fn bool migration_assign_versions() {
    migration_version_count = 0;
    for (int reg = 0; reg < 16; reg++) migration_serial[reg] = 0;
    for (int i = 0; i < migration_block_count; i++) {
        MigrationBlock* block = &migration_blocks[i];
        if (!migration_prepare_input(i)) return false;
        for (int j = block.first; j < block.end; j++) {
            if (!migration_map_instr(j)) return false;
        }
        if (!migration_set_edge_versions(i)) return false;
        for (int reg = 0; reg < 16; reg++) block.output[reg] = migration_current[reg];
    }
    return true;
}

fn String migration_version_name(int version) {
    assert(version >= 0 && version < migration_version_count);
    return migration_versions[version].name;
}

fn void migration_indent(String raw, DString* line) {
    sz count = 0;
    while (count < raw.len && (raw[count] == ' ' || raw[count] == '\t')) count++;
    line.append_string(raw[:count]);
}

fn void migration_comment(String raw, DString* line) {
    sz? comment = raw.index_of_char(';');
    if (catch comment) return;
    line.append_char(' ');
    line.append_string(raw[comment..]);
}

fn void migration_op_and_rest(String raw, String* op, String* rest) {
    String code = raw;
    sz? comment = code.index_of_char(';');
    if (try comment) code = code[:comment];
    code = code.trim();
    sz split = code.len;
    for (sz i = 0; i < code.len; i++) {
        if (code[i] == ' ' || code[i] == '\t') {
            split = i;
            break;
        }
    }
    *op = code[:split];
    *rest = split < code.len ? code[split + 1..].trim() : "";
}

fn void migration_append_params(DString* line, MigrationBlock* block) {
    bool first = true;
    for (int reg = 0; reg < 16; reg++) {
        if ((block.params & (1u << reg)) == 0) continue;
        if (!first) line.append_string(", ");
        line.append_string(migration_version_name(block.param_versions[reg]));
        first = false;
    }
}

fn void migration_append_arguments(DString* line, int index, MigrationBlock* target) {
    bool first = true;
    for (int reg = 0; reg < 16; reg++) {
        if ((target.params & (1u << reg)) == 0) continue;
        if (!first) line.append_string(", ");
        line.append_string(migration_version_name(migration_edge_versions[index * 16 + reg]));
        first = false;
    }
}

fn bool migration_emit_label(DString* output, String raw, int index) {
    int label = migration_label_at(&instrs[index]);
    MigrationBlock* block = &migration_blocks[migration_label_blocks[label]];
    if (block.params == 0) {
        output.append_string(raw);
        return true;
    }
    DString line = dstring::new(workmem);
    migration_indent(raw, &line);
    line.appendf("%s(", instrs[index].s1);
    migration_append_params(&line, block);
    line.append_string("):");
    migration_comment(raw, &line);
    output.append_string(line.str_view());
    return true;
}

fn bool migration_emit_edge(DString* output, String raw, int index, String op) {
    Instr* ins = &instrs[index];
    MigrationBlock* block = &migration_blocks[migration_target_block(ins)];
    DString line = dstring::new(workmem);
    migration_indent(raw, &line);
    if (ins.op == Op.JMP) {
        line.appendf("%s %s", op, ins.s1);
    } else {
        line.appendf("%s %s, %s", op, migration_version_name(migration_a[index]), ins.s1);
    }
    if (block.params > 0) {
        line.append_char('(');
        migration_append_arguments(&line, index, block);
        line.append_char(')');
    }
    migration_comment(raw, &line);
    output.append_string(line.str_view());
    return true;
}

fn bool migration_emit_values(DString* output, String raw, int index, String op, String rest) {
    Instr* ins = &instrs[index];
    OpDesc desc;
    if (!resolve_op_desc(op, &desc)) return false;
    String[3] operands;
    split_ops(rest, &operands);
    DString line = dstring::new(workmem);
    migration_indent(raw, &line);
    line.appendf("%s ", op);
    switch (desc.op) {
        case Op.MOV:
            line.appendf("%s, ", migration_version_name(migration_a[index]));
            line.append_string(ins.operand_kind == OperandKind.IMMEDIATE ? operands[1] :
                migration_version_name(migration_b[index]));
        case Op.ALU1:
            line.appendf("%s, %s", migration_version_name(migration_a[index]),
                migration_version_name(migration_b[index]));
        case Op.ALU3:
            line.appendf("%s, %s, ", migration_version_name(migration_a[index]),
                migration_version_name(migration_b[index]));
            line.append_string(ins.operand_kind == OperandKind.IMMEDIATE ? operands[2] :
                migration_version_name(migration_c[index]));
        case Op.CVT: case Op.BITCAST:
            line.appendf("%s, %s", migration_version_name(migration_a[index]),
                migration_version_name(migration_b[index]));
        case Op.PRINT: case Op.AWAIT:
            line.append_string(migration_version_name(migration_a[index]));
        default:
            String code = raw;
            sz? comment = code.index_of_char(';');
            if (try comment) code = code[:comment];
            if (code.contains("%r")) return false;
            output.append_string(raw);
            return true;
    }
    migration_comment(raw, &line);
    output.append_string(line.str_view());
    return true;
}

fn bool migration_emit_source(String input, DString* output) {
    String[] lines = input.split(workmem, "\n");
    if (lines.len > NODE_MAX) return false;
    for (sz i = 0; i < NODE_MAX; i++) migration_line_instr[i] = -1;
    for (sz i = 0; i < instrs.len(); i++) migration_line_instr[instrs[i].line - 1] = (int)i;
    for (sz i = 0; i < lines.len; i++) {
        String raw = lines[i];
        int index = migration_line_instr[i];
        if (index < 0) {
            output.append_string(raw);
        } else {
            String op, rest;
            migration_op_and_rest(raw, &op, &rest);
            bool ok;
            if (instrs[index].op == Op.LABEL) {
                ok = migration_emit_label(output, raw, index);
            } else if (instrs[index].op == Op.JMP || instrs[index].op == Op.BRZ ||
                    instrs[index].op == Op.BRNZ) {
                ok = migration_emit_edge(output, raw, index, op);
            } else if (instrs[index].op == Op.RET) {
                output.append_string(raw);
                ok = true;
            } else {
                ok = migration_emit_values(output, raw, index, op, rest);
            }
            if (!ok) return false;
        }
        if (i + 1 < lines.len) output.append_char('\n');
    }
    return true;
}

fn bool migration_input_supported() {
    if (procs.len() != 0 || cascades.len() != 0 || block_params.len() != 0 ||
            block_edge_arg_count != 0) return false;
    for (sz i = 16; i < values.len(); i++) {
        if (values[i].kind == ValueKind.RUNTIME) return false;
    }
    for (sz i = 0; i < labels.len(); i++) migration_label_blocks[i] = -1;
    return true;
}

fn int migration_legacy_register(String text) {
    sz? found = text.index_of("%r");
    if (catch found) return -1;
    sz first = (sz)found;
    sz end = first + 2;
    while (end < text.len && text[end] >= '0' && text[end] <= '9') end++;
    if (end == first + 2) return -1;
    if (end < text.len && (text[end] == '_' ||
            (text[end] >= '0' && text[end] <= '9') ||
            (text[end] >= 'A' && text[end] <= 'Z') ||
            (text[end] >= 'a' && text[end] <= 'z'))) return -1;
    int reg = text[first + 2..end - 1].to_int() ?? -1;
    return reg >= 0 && reg <= 15 ? reg : -1;
}

fn int migration_legacy_arity(Op op) {
    switch (op) {
        case Op.MOV: case Op.LOAD: case Op.STORE: case Op.CVT: case Op.BITCAST:
        case Op.BRZ: case Op.BRNZ:
            return 2;
        case Op.ALU3: return 3;
        case Op.PRINT: case Op.AWAIT: return 1;
        case Op.VIEW: return 4;
        case Op.ALU1: return -1;
        default: return 0;
    }
}

fn void migration_legacy_operand(DString* line, String token, bool destination, int number) {
    int reg = migration_legacy_register(token);
    if (reg < 0) {
        line.append_string(token);
        return;
    }
    sz found = token.index_of("%r") ?? 0;
    sz end = found + 2;
    while (end < token.len && token[end] >= '0' && token[end] <= '9') end++;
    line.append_string(token[:found]);
    if (destination) {
        line.appendf("_legacy_w%d_%d", reg, number);
    } else {
        line.appendf("_legacy_r%d", reg);
    }
    line.append_string(token[end..]);
}

fn void migration_legacy_transform_line(String raw, int number, DString* output) {
    String op, rest;
    migration_op_and_rest(raw, &op, &rest);
    OpDesc desc;
    if (op.len == 0 || !resolve_op_desc(op, &desc)) {
        output.append_string(raw);
        return;
    }
    int arity = migration_legacy_arity(desc.op);
    String[4] operands;
    int count = split_ops(rest, &operands);
    if (arity == 0 || count != arity && desc.op != Op.ALU1) {
        output.append_string(raw);
        return;
    }
    DString line = dstring::new(workmem);
    migration_indent(raw, &line);
    if (desc.op == Op.ALU1) {
        if (count != 1 || migration_legacy_register(operands[0]) < 0) {
            output.append_string(raw);
            return;
        }
        line.appendf("%s ", op);
        migration_legacy_operand(&line, operands[0], true, number);
        line.append_string(", ");
        migration_legacy_operand(&line, operands[0], false, number);
    } else {
        line.appendf("%s ", op);
        switch (desc.op) {
            case Op.MOV: case Op.LOAD: case Op.CVT: case Op.BITCAST: case Op.ALU3:
                migration_legacy_operand(&line, operands[0], true, number);
                line.append_string(", ");
                migration_legacy_operand(&line, operands[1], false, number);
                if (desc.op == Op.ALU3) {
                    line.append_string(", ");
                    migration_legacy_operand(&line, operands[2], false, number);
                }
            case Op.AWAIT:
                migration_legacy_operand(&line, operands[0], true, number);
            case Op.VIEW:
                line.appendf("%s, %s, ", operands[0], operands[1]);
                migration_legacy_operand(&line, operands[2], false, number);
                line.append_string(", ");
                migration_legacy_operand(&line, operands[3], false, number);
            default:
                migration_legacy_operand(&line, operands[0], false, number);
                if (desc.op == Op.STORE || desc.op == Op.BRZ || desc.op == Op.BRNZ) {
                    line.append_string(", ");
                    migration_legacy_operand(&line, operands[1], false, number);
                }
        }
    }
    migration_comment(raw, &line);
    output.append_string(line.str_view());
}

fn bool migration_legacy_transform(String input, DString* output) {
    String[] lines = input.split(workmem, "\n");
    if (lines.len > NODE_MAX) return false;
    for (sz i = 0; i < lines.len; i++) {
        migration_legacy_transform_line(lines[i], (int)i + 1, output);
        if (i + 1 < lines.len) output.append_char('\n');
    }
    return true;
}

fn void migration_legacy_bindings() {
    for (int reg = 0; reg < 16; reg++) {
        String name = string::tformat("_legacy_r%d", reg);
        int id = value_new(ValueKind.RUNTIME, ScalarType.NONE, 0, name);
        assert(id == reg);
        value_names.set(name, id);
    }
}

fn void migration_legacy_patch_instr(Instr* ins, OpDesc* desc, String[] operands) {
    switch (desc.op) {
        case Op.MOV:
            ins.a = migration_legacy_register(operands[0]);
            if (ins.operand_kind == OperandKind.REGISTER) {
                ins.b = migration_legacy_register(operands[1]);
            }
        case Op.ALU3:
            ins.a = migration_legacy_register(operands[0]);
            ins.b = migration_legacy_register(operands[1]);
            if (ins.operand_kind == OperandKind.REGISTER) {
                ins.c = migration_legacy_register(operands[2]);
            }
        case Op.ALU1:
            ins.a = migration_legacy_register(operands[0]);
            ins.b = ins.a;
        case Op.CVT: case Op.BITCAST:
            ins.a = migration_legacy_register(operands[0]);
            ins.b = migration_legacy_register(operands[1]);
        case Op.PRINT: case Op.AWAIT:
            ins.a = migration_legacy_register(operands[0]);
        case Op.LOAD:
            ins.a = migration_legacy_register(operands[0]);
            ins.c = migration_legacy_register(operands[1]);
        case Op.STORE:
            ins.a = migration_legacy_register(operands[1]);
            ins.c = migration_legacy_register(operands[0]);
        case Op.VIEW:
            Med* med = &meds[ins.x];
            if (med.view_offset.operand_kind == OperandKind.REGISTER) {
                med.view_offset.reg = migration_legacy_register(operands[2]);
            }
            if (med.view_length.operand_kind == OperandKind.REGISTER) {
                med.view_length.reg = migration_legacy_register(operands[3]);
            }
        case Op.BRZ: case Op.BRNZ:
            ins.a = migration_legacy_register(operands[0]);
        default: break;
    }
}

fn void migration_legacy_patch_model(String input) {
    String[] lines = input.split(workmem, "\n");
    for (sz i = 0; i < instrs.len(); i++) {
        Instr* ins = &instrs[i];
        if (ins.line <= 0 || ins.line > (int)lines.len) continue;
        String op, rest;
        migration_op_and_rest(lines[(sz)(ins.line - 1)], &op, &rest);
        OpDesc desc;
        if (!resolve_op_desc(op, &desc)) continue;
        String[4] operands;
        split_ops(rest, &operands);
        migration_legacy_patch_instr(ins, &desc, operands[..]);
    }
}

fn bool migration_legacy_parse(String input) {
    reset_state();
    g_lsp_mode = true;
    DString transformed = dstring::new(workmem);
    if (!migration_legacy_transform(input, &transformed)) return false;
    migration_legacy_bindings();
    run(transformed.str_view());
    if (violations != 0) return false;
    migration_legacy_patch_model(input);
    values.clear();
    value_names.clear();
    return true;
}

fn bool migration_rewrite_source(String input, DString* output) {
    output.clear();
    if (!migration_legacy_parse(input) || !migration_input_supported()) return false;
    if (!migration_build_blocks() || !migration_connect_blocks() ||
            !migration_scan_blocks() || !migration_compute_liveness() ||
            !migration_plan_params() || !migration_assign_versions()) return false;
    DString migrated = dstring::new(workmem);
    if (!migration_emit_source(input, &migrated)) return false;
    reset_state();
    g_lsp_mode = true;
    run_verified(migrated.str_view());
    if (violations != 0) return false;
    output.append_string(migrated.str_view());
    return true;
}
