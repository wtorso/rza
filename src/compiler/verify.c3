module rez3asm;

ValueScan verify_value_scan;
int[NODE_MAX] verify_definition;
int[NODE_MAX] verify_param_entry;
int[NODE_MAX] verify_next_instruction;
int[NODE_MAX] verify_label_instruction;
int[NODE_MAX] verify_pred_head;
int[2 * NODE_MAX] verify_pred_node;
int[2 * NODE_MAX] verify_pred_next;
int[NODE_MAX] verify_idom;
int[NODE_MAX] verify_rpo;
int[NODE_MAX] verify_rpo_position;
int[NODE_MAX] verify_postorder;
int[NODE_MAX] verify_stack_node;
int[NODE_MAX] verify_stack_step;
bool[NODE_MAX] verify_visited;
bool[NODE_MAX] verify_async_required;
int verify_pred_count;
int verify_node_count;
int verify_rpo_count;
int verify_entry_instruction;

fn bool verify_struct_error(int line, String message) {
    viol(line, "STRUCT", message);
    return false;
}

fn bool verify_frame_index(int index) {
    return index >= 0 && index < (int)frames.len();
}

fn bool verify_cell_index(int index) {
    return index >= 0 && index < (int)cells.len();
}

fn bool verify_med_index(int index) {
    return index >= 0 && index < (int)meds.len();
}

fn bool verify_value_index(int index) {
    return index >= 0 && index < (int)values.len();
}

fn bool verify_frames() {
    if (frames.len() == 0 || !frames[0].is_field || frames[0].parent != -1) {
        return verify_struct_error(0, "invalid root frame");
    }
    for (sz i = 0; i < frames.len(); i++) {
        Frame frame = frames[i];
        if (i == 0) continue;
        if (!verify_frame_index(frame.parent) || frame.parent >= (int)i) {
            return verify_struct_error(frame.line, "invalid frame parent link");
        }
        if (frame.first_child >= 0 && (!verify_frame_index(frame.first_child) ||
                frames[frame.first_child].parent != (int)i)) {
            return verify_struct_error(frame.line, "invalid frame child link");
        }
        if (frame.next_sibling >= 0 && (!verify_frame_index(frame.next_sibling) ||
                frames[frame.next_sibling].parent != frame.parent)) {
            return verify_struct_error(frame.line, "invalid frame sibling link");
        }
    }
    bool[NODE_MAX] seen = {};
    int current = 0;
    int count = 0;
    while (current >= 0) {
        if (seen[current]) return verify_struct_error(frames[current].line, "frame tree cycle");
        seen[current] = true;
        count++;
        if (count > (int)frames.len()) return verify_struct_error(0, "frame tree overflow");
        current = subtree_next(0, current);
    }
    if (count != (int)frames.len()) return verify_struct_error(0, "disconnected frame tree");
    return true;
}

fn bool verify_cells() {
    for (sz i = 0; i < cells.len(); i++) {
        Cell cell = cells[i];
        if (!verify_frame_index(cell.owner)) {
            return verify_struct_error(cell.line, string::tformat(
                "cell %s has invalid owner frame", cell.name));
        }
        if (!verify_frame_index(cell.home)) {
            return verify_struct_error(cell.line, string::tformat(
                "cell %s has invalid home frame", cell.name));
        }
        if (cell.size <= 0 || cell.layout < -1 || cell.layout >= (int)layouts.len() ||
                cell.med_count < 0 || cell.med_count > CELL_MED_MAX) {
            return verify_struct_error(cell.line, string::tformat(
                "cell %s has invalid storage metadata", cell.name));
        }
        bool valid_site = !cell.async_out && cell.async_site == -1;
        if (cell.async_out && cell.async_site >= 0 &&
                cell.async_site < (int)cascades.len()) {
            Cascade allocation = cascades[(sz)cell.async_site];
            valid_site = allocation.is_async && allocation.out_cell == (int)i;
        }
        if (!valid_site) {
            return verify_struct_error(cell.line, string::tformat(
                "cell %s has invalid async allocation site", cell.name));
        }
    }
    return true;
}

fn bool verify_view_metadata(int index) {
    Med view = meds[index];
    Med source = meds[view.view_source];
    if (view.view_source >= index || view.cell != source.cell || view.owner != source.owner ||
            view.issuer != source.issuer || view.gen != source.gen ||
            view.home_gen != source.home_gen || view.root_kind != source.root_kind ||
            view.root != source.root) {
        return verify_struct_error(view.line, string::tformat(
            "view %s does not preserve source mediator metadata", view.name));
    }
    int access = proc_med_access(view.view_source, view.scope);
    if (access < 0 || view.read_only != (access == 0)) {
        return verify_struct_error(view.line, string::tformat(
            "view %s does not preserve source mediator metadata", view.name));
    }
    if (view.extent < -1 || source.extent < -1) {
        return verify_struct_error(view.line, string::tformat(
            "view %s has invalid extent", view.name));
    }
    if (view.view_length.operand_kind == OperandKind.IMMEDIATE) {
        long length = immediate_i64(view.view_length.immediate);
        if (length < 0 || view.extent < 0 || length != (long)view.extent) {
            return verify_struct_error(view.line, string::tformat(
                "view %s has invalid extent", view.name));
        }
    } else if (view.extent != -1) {
        return verify_struct_error(view.line, string::tformat(
            "view %s has invalid extent", view.name));
    }
    bool immediate_offset = view.view_offset.operand_kind == OperandKind.IMMEDIATE;
    long offset = immediate_i64(view.view_offset.immediate);
    if (immediate_offset && (offset < 0 || source.extent >= 0 && offset > source.extent)) {
        return verify_struct_error(view.line, string::tformat(
            "view %s has invalid offset", view.name));
    }
    if (view.extent < 0 || source.extent < 0) return true;
    if (!immediate_offset) return true;
    if (view.extent > source.extent - offset) {
        return verify_struct_error(view.line, string::tformat(
            "view %s exceeds its parent extent", view.name));
    }
    return true;
}

fn bool verify_formal_view(int index) {
    if (!verify_view_metadata(index)) return false;
    Med med = meds[index];
    if (med.cell != -1 || med.owner != -1 || med.issuer != -1 || med.gen != 0 ||
            med.home_gen != 0) {
        return verify_struct_error(med.line, string::tformat(
            "mediator %s has invalid symbolic metadata", med.name));
    }
    if (med_formal_param(index) < 0) {
        return verify_struct_error(med.line, string::tformat(
            "mediator %s has invalid symbolic root", med.name));
    }
    return true;
}

fn bool verify_formal_med(int index) {
    Med med = meds[index];
    if (med.cell != -1 || med.owner != -1 || med.issuer != -1 || med.gen != 0 ||
            med.home_gen != 0 || med.extent != -1 || med.view_source != -1 || med.cascade != -1) {
        return verify_struct_error(med.line, string::tformat(
            "mediator %s has invalid symbolic metadata", med.name));
    }
    int param = med_formal_param(index);
    if (param < 0 || proc_params[param].med != index) {
        return verify_struct_error(med.line, string::tformat(
            "mediator %s has invalid symbolic root", med.name));
    }
    if (med.name != proc_params[param].name || med.read_only != proc_params[param].read_only) {
        return verify_struct_error(med.line, string::tformat(
            "mediator %s has invalid symbolic metadata", med.name));
    }
    return true;
}

fn bool verify_meds() {
    for (sz i = 0; i < meds.len(); i++) {
        Med med = meds[i];
        if (med.view_source < -1 || med.view_source >= (int)meds.len()) {
            return verify_struct_error(med.line, string::tformat(
                "mediator %s has invalid view source", med.name));
        }
        if (med.root_kind == MedRootKind.FORMAL) {
            bool valid = med.view_source >= 0 ? verify_formal_view((int)i) :
                verify_formal_med((int)i);
            if (!valid) return false;
            continue;
        }
        if (med.root_kind != MedRootKind.CELL || !verify_cell_index(med.cell) ||
                med.root != med.cell || !verify_frame_index(med.owner) ||
                !verify_frame_index(med.issuer) || med.gen == 0 || med.home_gen == 0) {
            return verify_struct_error(med.line, string::tformat(
                "mediator %s has invalid ownership metadata", med.name));
        }
        if (med.view_source >= 0) {
            if (!verify_view_metadata((int)i)) return false;
            continue;
        }
        int extent = cells[med.cell].layout >= 0 ? cells[med.cell].element_count :
            cells[med.cell].size;
        if (med.extent != extent) {
            return verify_struct_error(med.line, string::tformat(
                "mediator %s has invalid cell extent", med.name));
        }
    }
    return true;
}

fn bool verify_cell_mediators() {
    int[NODE_MAX] positions = {};
    for (sz i = 0; i < meds.len(); i++) {
        Med med = meds[i];
        if (med.root_kind == MedRootKind.FORMAL) continue;
        int ci = med.cell;
        int position = positions[ci]++;
        if (position >= cells[ci].med_count || cells[ci].med_idxs[position] != (int)i) {
            Cell cell = cells[ci];
            return verify_struct_error(cell.line, string::tformat(
                "cell %s has invalid mediator inventory", cell.name));
        }
    }
    for (sz i = 0; i < cells.len(); i++) {
        Cell cell = cells[i];
        if (positions[i] != cell.med_count) {
            return verify_struct_error(cell.line, string::tformat(
                "cell %s has invalid mediator inventory", cell.name));
        }
    }
    return true;
}

fn bool verify_proc_param(ProcParam param) {
    if (param.kind == ProcParamKind.MEDIATOR) {
        if (param.value != -1 || !verify_med_index(param.med) || param.layout < -1 ||
                param.layout >= (int)layouts.len() || !med_is_formal(param.med)) {
            return verify_struct_error(param.line, "invalid procedure parameter metadata");
        }
        return true;
    }
    if (param.kind != ProcParamKind.VALUE) {
        return verify_struct_error(param.line, "invalid procedure parameter kind");
    }
    if (!verify_value_index(param.value)) {
        return verify_struct_error(param.line, "invalid procedure parameter value");
    }
    if (param.med != -1 || param.layout != -1 || param.read_only ||
            param.requires_field_root) {
        return verify_struct_error(param.line, "invalid procedure parameter metadata");
    }
    return true;
}

fn bool verify_proc_param_scope(Proc proc, int func, ProcParam param, int position) {
    for (int i = 0; i < position; i++) {
        ProcParam previous = proc_params[(sz)(proc.first_param + i)];
        if (previous.name == param.name) {
            return verify_struct_error(param.line, "invalid procedure parameter scope");
        }
    }
    if (param.kind == ProcParamKind.MEDIATOR) {
        Med med = meds[param.med];
        String cname = cat({ "m_P", proc.name, "_", string::tformat("%d", position) });
        if (!proc.contracted || med.scope != func || med.root != proc.first_param + position ||
                med.name != param.name || med.cname != cname ||
                proc_mediator_param(param.med, func) != position) {
            return verify_struct_error(param.line, "invalid procedure parameter scope");
        }
        return true;
    }
    Value value = values[param.value];
    if (value.kind != ValueKind.RUNTIME || value.block != proc.block ||
            param.name != value.source_name || proc_value_param(param.value, func) != position ||
            verify_param_entry[param.value] != 0) {
        return verify_struct_error(param.line, "invalid procedure parameter scope");
    }
    verify_param_entry[param.value] = func;
    return true;
}

fn bool verify_proc_return(Proc proc, int func) {
    int return_count = 0;
    int last = -1;
    for (sz i = 0; i < instrs.len(); i++) {
        if (instrs[i].block != proc.block) continue;
        last = (int)i;
        if (instrs[i].op == Op.RET) return_count++;
    }
    if (return_count != 1 || last < 0) {
        return verify_struct_error(proc.line, "invalid procedure return metadata");
    }
    Instr terminal = instrs[last];
    if (terminal.op != Op.RET || terminal.func != func) {
        return verify_struct_error(proc.line, "invalid procedure return metadata");
    }
    return true;
}

fn bool verify_procs() {
    int total_params = 0;
    for (sz i = 0; i < procs.len(); i++) {
        Proc proc = procs[i];
        if (!verify_frame_index(proc.frame) || !frames[proc.frame].is_procframe ||
                proc.block < 0 || proc.block >= (int)blocks.len() ||
                blocks[proc.block].kind != 1 || blocks[proc.block].aux != (int)i ||
                proc.med_count < 0 || proc.med_count > CASC_MED_MAX) {
            return verify_struct_error(proc.line, "invalid procedure metadata");
        }
        if (proc.first_param < 0 || proc.param_count < 0 ||
                proc.param_count > PROC_PARAM_MAX || proc.first_param > (int)proc_params.len() ||
                proc.param_count > (int)proc_params.len() - proc.first_param) {
            return verify_struct_error(proc.line, "invalid procedure parameter range");
        }
        for (int j = 0; j < proc.param_count; j++) {
            ProcParam param = proc_params[(sz)(proc.first_param + j)];
            if (!verify_proc_param(param) ||
                    !verify_proc_param_scope(proc, (int)i + 1, param, j)) return false;
        }
        total_params += proc.param_count;
        if (!verify_proc_return(proc, (int)i + 1)) return false;
        for (int j = 0; j < proc.med_count; j++) {
            int med = proc.med_idxs[j];
            if (!verify_med_index(med)) {
                return verify_struct_error(proc.line, "invalid procedure capability");
            }
            Med capability = meds[med];
            if (capability.root_kind != MedRootKind.CELL || capability.scope != 0 ||
                    capability.cascade != -1) {
                return verify_struct_error(proc.line, "invalid procedure capability");
            }
            for (int k = 0; k < j; k++) {
                if (proc.med_idxs[k] == med) {
                    return verify_struct_error(proc.line, "invalid procedure capability");
                }
            }
        }
    }
    return total_params == (int)proc_params.len() ||
        verify_struct_error(0, "invalid procedure parameter range");
}

fn bool verify_cascades() {
    for (sz i = 0; i < cascades.len(); i++) {
        Cascade cascade = cascades[i];
        if (cascade.block < 0 || cascade.block >= (int)blocks.len() ||
                blocks[cascade.block].kind != 2 || blocks[cascade.block].aux != cascade.seq ||
                !verify_cell_index(cascade.out_cell) || !verify_frame_index(cascade.out_frame) ||
                cascade.med_count <= 0 || cascade.med_count > CASC_MED_MAX) {
            return verify_struct_error(cascade.line, "invalid cascade metadata");
        }
        Cell out = cells[cascade.out_cell];
        if (out.size != 8 || out.async_out != cascade.is_async ||
                out.owner != cascade.out_frame || out.home != cascade.out_frame) {
            return verify_struct_error(cascade.line, "invalid cascade output metadata");
        }
        int expected_site = cascade.is_async ? (int)i : -1;
        if (out.async_site != expected_site) {
            return verify_struct_error(cascade.line, "invalid cascade output allocation site");
        }
        for (int j = 0; j < cascade.med_count; j++) {
            if (!verify_med_index(cascade.med_idxs[j])) {
                return verify_struct_error(cascade.line, "invalid cascade input mediator");
            }
            int input = cascade.med_idxs[j];
            for (int k = 0; k < j; k++) {
                if (cascade.med_idxs[k] == input) {
                    return verify_struct_error(cascade.line, "invalid cascade input mediator");
                }
            }
            if (cascade.is_async && !med_is_formal(input) && !med_has_field_root(input)) {
                return verify_struct_error(cascade.line, "async cascade input lacks field root");
            }
        }
    }
    return true;
}

fn bool verify_blocks() {
    int total_params = 0;
    for (sz i = 0; i < blocks.len(); i++) {
        Block block = blocks[i];
        if (block.kind < 0 || block.kind > 2 || block.first_param < 0 ||
                block.param_count < 0 || block.first_param > (int)block_params.len() ||
                block.param_count > (int)block_params.len() - block.first_param) {
            return verify_struct_error(0, "invalid block parameter range");
        }
        for (int j = 0; j < block.param_count; j++) {
            BlockParam param = block_params[(sz)(block.first_param + j)];
            if (param.block != (int)i || !verify_value_index(param.value) ||
                    values[param.value].kind != ValueKind.RUNTIME) {
                return verify_struct_error(param.line, "invalid block parameter");
            }
        }
        total_params += block.param_count;
    }
    return total_params == (int)block_params.len() ||
        verify_struct_error(0, "unattached block parameters");
}

fn bool verify_edges() {
    if (block_edge_count < 0 || block_edge_count > NODE_MAX ||
            block_edge_arg_count < 0 || block_edge_arg_count > NODE_MAX) {
        return verify_struct_error(0, "invalid block edge inventory");
    }
    for (int i = 0; i < block_edge_count; i++) {
        BlockEdge edge = block_edges[i];
        if (edge.source < 0 || edge.source >= (int)blocks.len() || edge.successor < -1 ||
                edge.successor >= (int)blocks.len() || edge.first_arg < 0 || edge.arg_count < 0 ||
                edge.first_arg > block_edge_arg_count ||
                edge.arg_count > block_edge_arg_count - edge.first_arg) {
            return verify_struct_error(edge.line, "invalid block edge range");
        }
        int expected = edge.successor < 0 ? 0 : blocks[edge.successor].param_count;
        if (edge.arg_count != expected || edge.is_fallthrough && expected > 0) {
            return verify_struct_error(edge.line, "invalid block edge arity");
        }
        for (int j = 0; j < edge.arg_count; j++) {
            if (!verify_value_index(block_edge_args[edge.first_arg + j])) {
                return verify_struct_error(edge.line, "invalid block argument value");
            }
        }
    }
    return true;
}

fn bool verify_call_argument(CallArg arg, int line) {
    if (arg.kind == ProcParamKind.MEDIATOR) {
        if (arg.value != -1 || !verify_med_index(arg.med)) {
            return verify_struct_error(line, "invalid call argument mediator");
        }
        return true;
    }
    if (arg.kind != ProcParamKind.VALUE) {
        return verify_struct_error(line, "invalid call argument kind");
    }
    if (!verify_value_index(arg.value) || values[arg.value].kind != ValueKind.RUNTIME ||
            arg.med != -1) {
        return verify_struct_error(line, "invalid call argument value");
    }
    return true;
}

fn bool verify_mediator_call_argument(Instr ins, ProcParam formal, CallArg actual) {
    if (med_layout(actual.med) != formal.layout) {
        return verify_struct_error(ins.line, "invalid call argument layout");
    }
    Med med = meds[actual.med];
    int access = med_actual_access(ins.func, actual.med);
    bool wrong_scope = med.scope != 0 && med.scope != ins.func;
    if (med.cascade >= 0 || wrong_scope || access < 0) {
        return verify_struct_error(ins.line, "invalid call argument substitution");
    }
    if (!formal.read_only && access == 0) {
        return verify_struct_error(ins.line, "invalid call argument capability");
    }
    return true;
}

fn bool verify_call_signature(Instr ins) {
    Proc callee = procs[ins.x];
    if (ins.func > 0 && ins.x == ins.func - 1 || callee.line >= ins.line) {
        return verify_struct_error(ins.line, "invalid call procedure reference");
    }
    if (ins.c != callee.param_count) {
        return verify_struct_error(ins.line, "invalid call argument count");
    }
    for (int i = 0; i < ins.c; i++) {
        ProcParam formal = proc_params[(sz)(callee.first_param + i)];
        CallArg actual = call_args[ins.b + i];
        if (actual.kind != formal.kind) {
            return verify_struct_error(ins.line, "invalid call argument signature");
        }
        if (formal.kind == ProcParamKind.MEDIATOR) {
            if (!verify_mediator_call_argument(ins, formal, actual)) return false;
        } else if (values[actual.value].block != ins.block) {
            return verify_struct_error(ins.line, "invalid call argument value");
        }
    }
    if (!callee.returns_value && ins.a != -1) {
        return verify_struct_error(ins.line, "invalid call result arity");
    }
    if (ins.a >= 0 && (values[ins.a].kind != ValueKind.RUNTIME ||
            values[ins.a].block != ins.block)) {
        return verify_struct_error(ins.line, "invalid call result value");
    }
    return true;
}

fn bool verify_return_signature(Instr ins) {
    bool returns_value = ins.func > 0 && procs[(sz)(ins.func - 1)].returns_value;
    if (returns_value != (ins.a >= 0)) {
        return verify_struct_error(ins.line, "invalid return arity");
    }
    if (ins.a >= 0 && (values[ins.a].kind != ValueKind.RUNTIME ||
            values[ins.a].block != ins.block)) {
        return verify_struct_error(ins.line, "invalid return value");
    }
    return true;
}

fn bool verify_signature_instruction(Instr ins) {
    switch (ins.op) {
        case Op.CALL:
            if (ins.a != -1 && !verify_value_index(ins.a)) {
                return verify_struct_error(ins.line, "invalid call result value");
            }
            if (ins.b < 0 || ins.c < 0 || ins.b > call_arg_count ||
                    ins.c > call_arg_count - ins.b) {
                return verify_struct_error(ins.line, "invalid call argument range");
            }
            for (int i = 0; i < ins.c; i++) {
                if (!verify_call_argument(call_args[ins.b + i], ins.line)) return false;
            }
            return verify_call_signature(ins);
        case Op.RET:
            if (ins.a != -1 && !verify_value_index(ins.a)) {
                return verify_struct_error(ins.line, "invalid return value");
            }
            return verify_return_signature(ins);
        default: break;
    }
    return true;
}

fn bool verify_signature_instructions() {
    if (call_arg_count < 0 || call_arg_count > NODE_MAX) {
        return verify_struct_error(0, "invalid call argument range");
    }
    int expected_arg = 0;
    for (sz i = 0; i < instrs.len(); i++) {
        Instr ins = instrs[i];
        if (!verify_signature_instruction(ins)) return false;
        if (ins.op != Op.CALL) continue;
        if (ins.b != expected_arg) {
            return verify_struct_error(ins.line, "invalid call argument range");
        }
        expected_arg += ins.c;
    }
    return expected_arg == call_arg_count ||
        verify_struct_error(0, "invalid call argument range");
}

fn bool verify_async_capture_requirement(int func, int param) {
    foreach (cascade : cascades) {
        if (!cascade.is_async || cascade.scope != func) continue;
        for (int i = 0; i < cascade.med_count; i++) {
            int input = cascade.med_idxs[i];
            if (med_is_formal(input) && med_formal_param(input) == param) return true;
        }
    }
    return false;
}

fn bool verify_async_forward_requirement(int func, int param) {
    foreach (ins : instrs) {
        if (ins.op != Op.CALL || ins.func != func) continue;
        Proc callee = procs[ins.x];
        for (int i = 0; i < callee.param_count; i++) {
            int formal = callee.first_param + i;
            if (!verify_async_required[formal]) continue;
            CallArg actual = call_args[ins.b + i];
            if (actual.kind == ProcParamKind.MEDIATOR && med_is_formal(actual.med) &&
                    med_formal_param(actual.med) == param) return true;
        }
    }
    return false;
}

fn bool verify_async_call_actuals(int func) {
    foreach (ins : instrs) {
        if (ins.op != Op.CALL || ins.func != func) continue;
        Proc callee = procs[ins.x];
        for (int i = 0; i < callee.param_count; i++) {
            if (!verify_async_required[callee.first_param + i]) continue;
            CallArg actual = call_args[ins.b + i];
            if (med_is_formal(actual.med)) {
                int caller = med_formal_param(actual.med);
                if (caller < 0 || !verify_async_required[caller]) {
                    return verify_struct_error(ins.line, "missing async field-root requirement");
                }
            } else if (!med_has_field_root(actual.med)) {
                return verify_struct_error(ins.line, "async call actual lacks field root");
            }
        }
    }
    return true;
}

fn bool verify_async_requirements() {
    for (sz i = 0; i < proc_params.len(); i++) verify_async_required[i] = false;
    for (sz i = 0; i < procs.len(); i++) {
        Proc proc = procs[i];
        int func = (int)i + 1;
        for (int j = 0; j < proc.param_count; j++) {
            int index = proc.first_param + j;
            ProcParam param = proc_params[(sz)index];
            if (param.kind != ProcParamKind.MEDIATOR) continue;
            bool required = verify_async_capture_requirement(func, index) ||
                verify_async_forward_requirement(func, index);
            verify_async_required[index] = required;
            if (param.requires_field_root == required) continue;
            String message = required ? "missing async field-root requirement" :
                "unexpected async field-root requirement";
            return verify_struct_error(param.line, message);
        }
        if (!verify_async_call_actuals(func)) return false;
    }
    return verify_async_call_actuals(0);
}

fn bool verify_call_return_region(Instr ins) {
    Block region = blocks[ins.block];
    if (region.kind == 0) return ins.func == 0;
    if (region.kind == 1) return ins.func == region.aux + 1;
    return false;
}

fn bool verify_instruction_indices() {
    for (sz i = 0; i < instrs.len(); i++) {
        Instr ins = instrs[i];
        bool valid = ins.block >= 0 && ins.block < (int)blocks.len() &&
            ins.func >= 0 && ins.func <= (int)procs.len();
        switch (ins.op) {
            case Op.CAV: valid = valid && verify_frame_index(ins.x) && verify_frame_index(ins.y);
            case Op.RES: valid = valid && verify_cell_index(ins.x) && verify_frame_index(ins.y);
            case Op.RAISE: valid = valid && verify_cell_index(ins.x) && verify_frame_index(ins.y);
            case Op.DECAY: valid = valid && verify_frame_index(ins.x);
            case Op.MED: case Op.VIEW: case Op.PROBE: case Op.LOAD: case Op.STORE:
                valid = valid && verify_med_index(ins.x);
            case Op.CASC: case Op.ENDC:
                valid = valid && ins.a >= 0 && ins.a < (int)cascades.len();
            case Op.CALL:
                valid = valid && ins.x >= 0 && ins.x < (int)procs.len() &&
                    verify_call_return_region(ins);
            case Op.RET: valid = valid && verify_call_return_region(ins);
            case Op.JMP: case Op.BRZ: case Op.BRNZ:
                valid = valid && ins.x >= 0 && ins.x < block_edge_count &&
                    block_edges[ins.x].source == ins.block;
            default: break;
        }
        if (!valid) return verify_struct_error(ins.line, "invalid RZIR instruction index");
    }
    return true;
}

fn bool verify_instruction_values() {
    for (sz i = 0; i < instrs.len(); i++) {
        Instr ins = instrs[i];
        bool valid = true;
        switch (ins.op) {
            case Op.LOAD: case Op.AWAIT:
                valid = verify_value_index(ins.a) && (ins.c < 0 || verify_value_index(ins.c));
            case Op.STORE:
                valid = verify_value_index(ins.a) && (ins.c < 0 || verify_value_index(ins.c));
            case Op.MOV:
                valid = verify_value_index(ins.a) &&
                    (ins.operand_kind != OperandKind.REGISTER || verify_value_index(ins.b));
            case Op.CVT: case Op.BITCAST: case Op.PRINT:
                valid = verify_value_index(ins.a) &&
                    (ins.op == Op.PRINT || verify_value_index(ins.b));
            case Op.ALU3:
                valid = verify_value_index(ins.a) && verify_value_index(ins.b) &&
                    (ins.operand_kind != OperandKind.REGISTER || verify_value_index(ins.c));
            case Op.ALU1: case Op.BRZ: case Op.BRNZ: valid = verify_value_index(ins.a);
            case Op.CALL:
                valid = ins.a < 0 || verify_value_index(ins.a);
                for (int j = 0; j < ins.c; j++) {
                    CallArg arg = call_args[ins.b + j];
                    valid = valid && (arg.kind != ProcParamKind.VALUE ||
                        verify_value_index(arg.value));
                }
            case Op.RET: valid = ins.a < 0 || verify_value_index(ins.a);
            case Op.VIEW:
                Med med = meds[ins.x];
                valid = med.view_offset.operand_kind != OperandKind.REGISTER ||
                    verify_value_index(med.view_offset.reg);
                valid = valid && (med.view_length.operand_kind != OperandKind.REGISTER ||
                    verify_value_index(med.view_length.reg));
            default: break;
        }
        if (!valid) return verify_struct_error(ins.line, "invalid RZIR value reference");
    }
    return true;
}

fn int verify_label_target(Instr ins) {
    int? found = label_map.get(label_key(ins.block, ins.s1));
    if (catch found) return -1;
    return verify_label_instruction[found];
}

fn int verify_successor(int instruction, int which) {
    if (which < 0 || which >= 2) return -1;
    Instr ins = instrs[instruction];
    if (ins.op == Op.RET) return -1;
    if (ins.op == Op.JMP) return which == 0 ? verify_label_target(ins) : -1;
    if (ins.op == Op.BRZ || ins.op == Op.BRNZ) {
        return which == 0 ? verify_label_target(ins) : verify_next_instruction[instruction];
    }
    return which == 0 ? verify_next_instruction[instruction] : -1;
}

fn bool verify_add_predecessor(int node, int predecessor) {
    if (verify_pred_count >= 2 * NODE_MAX) {
        return verify_struct_error(instrs[node].line, "too many RZIR CFG predecessors");
    }
    int index = verify_pred_count++;
    verify_pred_node[index] = predecessor;
    verify_pred_next[index] = verify_pred_head[node];
    verify_pred_head[node] = index;
    return true;
}

fn int verify_dominator_intersection(int left, int right) {
    for (int steps = 0; steps < NODE_MAX && left != right; steps++) {
        while (verify_rpo_position[left] > verify_rpo_position[right]) left = verify_idom[left];
        while (verify_rpo_position[right] > verify_rpo_position[left]) right = verify_idom[right];
    }
    return left == right ? left : -1;
}

fn bool verify_compute_dominators(int region) {
    int depth = 0;
    int post_count = 0;
    verify_stack_node[0] = verify_entry_instruction;
    verify_stack_step[0] = 0;
    verify_visited[verify_entry_instruction] = true;
    depth++;
    while (depth > 0) {
        int node = verify_stack_node[depth - 1];
        int step = verify_stack_step[depth - 1]++;
        if (step < 2) {
            int successor = verify_successor(node, step);
            if (successor >= 0 && !verify_visited[successor]) {
                verify_visited[successor] = true;
                verify_stack_node[depth] = successor;
                verify_stack_step[depth++] = 0;
            }
            continue;
        }
        verify_postorder[post_count++] = node;
        depth--;
    }
    verify_rpo_count = post_count;
    for (int i = 0; i < post_count; i++) {
        int node = verify_postorder[post_count - 1 - i];
        verify_rpo[i] = node;
        verify_rpo_position[node] = i;
    }
    verify_idom[verify_entry_instruction] = verify_entry_instruction;
    for (int pass = 0; pass <= verify_node_count; pass++) {
        bool changed = false;
        for (int i = 1; i < verify_rpo_count; i++) {
            int node = verify_rpo[i];
            int dominator = -1;
            for (int p = verify_pred_head[node]; p >= 0; p = verify_pred_next[p]) {
                int predecessor = verify_pred_node[p];
                if (verify_rpo_position[predecessor] < 0 || verify_idom[predecessor] < 0) continue;
                dominator = dominator < 0 ? predecessor :
                    verify_dominator_intersection(dominator, predecessor);
            }
            if (dominator < 0) {
                return verify_struct_error(instrs[node].line, "invalid CFG dominance");
            }
            if (verify_idom[node] != dominator) {
                verify_idom[node] = dominator;
                changed = true;
            }
        }
        if (!changed) return true;
    }
    return verify_struct_error(0, string::tformat(
        "CFG dominance did not converge in block %d", region));
}

fn bool verify_build_cfg(int region) {
    verify_entry_instruction = -1;
    verify_pred_count = 0;
    verify_node_count = 0;
    for (sz i = 0; i < instrs.len(); i++) {
        verify_next_instruction[i] = -1;
        verify_pred_head[i] = -1;
        verify_idom[i] = -1;
        verify_rpo_position[i] = -1;
        verify_visited[i] = false;
    }
    for (sz i = 0; i < labels.len(); i++) verify_label_instruction[i] = -1;
    int previous = -1;
    for (sz i = 0; i < instrs.len(); i++) {
        Instr ins = instrs[i];
        if (ins.block != region) continue;
        if (verify_entry_instruction < 0) verify_entry_instruction = (int)i;
        if (previous >= 0) verify_next_instruction[previous] = (int)i;
        previous = (int)i;
        verify_node_count++;
        if (ins.op == Op.LABEL) {
            int? label = label_map.get(label_key(ins.block, ins.s1));
            if (try label) verify_label_instruction[label] = (int)i;
        }
    }
    if (verify_entry_instruction < 0) return true;
    for (sz i = 0; i < instrs.len(); i++) {
        if (instrs[i].block != region) continue;
        for (int which = 0; which < 2; which++) {
            int successor = verify_successor((int)i, which);
            if (successor >= 0 && !verify_add_predecessor(successor, (int)i)) return false;
        }
    }
    return verify_compute_dominators(region);
}

fn bool verify_value_error(int value, int line) {
    String message = string::tformat(
        "value %s is not defined on every path (definition at line %d)",
        values[value].source_name, values[value].line);
    viol(line, "SCOPE", message);
    return false;
}

fn bool verify_dominates(int definition, int use) {
    if (definition < 0 || definition == use || verify_rpo_position[definition] < 0) return false;
    int current = use;
    for (int steps = 0; steps <= verify_node_count && current >= 0; steps++) {
        if (current == definition) return true;
        current = verify_idom[current];
    }
    return false;
}

fn bool verify_record_definitions(int region) {
    for (sz i = 0; i < instrs.len(); i++) {
        Instr* ins = &instrs[i];
        if (ins.block != region) continue;
        clear_value_scan(&verify_value_scan);
        scan_value_instruction(ins, &verify_value_scan);
        for (int j = 0; j < verify_value_scan.touched_count; j++) {
            int value = verify_value_scan.touched[j];
            if (!verify_value_scan.writes[value]) continue;
            bool formal_redefinition = verify_entry_formal(value, region);
            if (formal_redefinition ||
                    verify_definition[value] >= 0 && verify_definition[value] != (int)i) {
                return verify_struct_error(ins.line, "runtime value has multiple RZIR definitions");
            }
            verify_definition[value] = (int)i;
        }
    }
    return true;
}

fn bool verify_entry_formal(int value, int region) {
    if (blocks[region].kind != 1) return false;
    return verify_param_entry[value] == blocks[region].aux + 1;
}

fn bool verify_local_uses(int region) {
    for (sz i = 0; i < instrs.len(); i++) {
        Instr* ins = &instrs[i];
        if (ins.block != region || verify_rpo_position[i] < 0) continue;
        clear_value_scan(&verify_value_scan);
        scan_value_instruction(ins, &verify_value_scan);
        for (int j = 0; j < verify_value_scan.touched_count; j++) {
            int value = verify_value_scan.touched[j];
            if (!verify_value_scan.semantic_reads[value] || values[value].block != region) {
                continue;
            }
            if (verify_entry_formal(value, region)) continue;
            if (!verify_dominates(verify_definition[value], (int)i)) {
                return verify_value_error(value, ins.line);
            }
        }
    }
    return true;
}

fn int verify_cascade_header(int cascade, int parent_region) {
    for (sz i = 0; i < instrs.len(); i++) {
        Instr ins = instrs[i];
        if (ins.block == parent_region && ins.op == Op.CASC && ins.a == cascade) return (int)i;
    }
    return -1;
}

int[NODE_MAX] verify_parent_idom;
int[NODE_MAX] verify_parent_position;
bool[NODE_MAX] verify_cascade_active;
bool[NODE_MAX] verify_outer_defined;
int verify_parent_node_count;

fn void verify_save_parent_cfg() {
    verify_parent_node_count = verify_node_count;
    for (sz i = 0; i < instrs.len(); i++) {
        verify_parent_idom[i] = verify_idom[i];
        verify_parent_position[i] = verify_rpo_position[i];
    }
}

fn bool verify_parent_dominates(int definition, int use) {
    if (definition < 0 || definition == use || verify_parent_position[definition] < 0) {
        return false;
    }
    int current = use;
    for (int steps = 0; steps <= verify_parent_node_count && current >= 0; steps++) {
        if (current == definition) return true;
        current = verify_parent_idom[current];
    }
    return false;
}

fn void verify_prepare_externals(int cascade_index, int parent_region, int header) {
    Cascade* cascade = &cascades[cascade_index];
    for (sz i = 0; i < instrs.len(); i++) {
        Instr* ins = &instrs[i];
        if (ins.block != cascade.block) continue;
        clear_value_scan(&verify_value_scan);
        scan_value_instruction(ins, &verify_value_scan);
        for (int j = 0; j < verify_value_scan.touched_count; j++) {
            int value = verify_value_scan.touched[j];
            if (!verify_value_scan.semantic_reads[value] ||
                    values[value].block == cascade.block) continue;
            verify_outer_defined[value] = verify_entry_formal(value, parent_region) ||
                values[value].block == parent_region &&
                verify_parent_dominates(verify_definition[value], header);
        }
    }
}

fn bool verify_check_externals(int cascade_index) {
    Cascade* cascade = &cascades[cascade_index];
    for (sz i = 0; i < instrs.len(); i++) {
        Instr* ins = &instrs[i];
        if (ins.block != cascade.block ||
                !cascade.is_async && verify_rpo_position[i] < 0) continue;
        clear_value_scan(&verify_value_scan);
        scan_value_instruction(ins, &verify_value_scan);
        for (int j = 0; j < verify_value_scan.touched_count; j++) {
            int value = verify_value_scan.touched[j];
            if (!verify_value_scan.semantic_reads[value] ||
                    values[value].block == cascade.block) continue;
            if (!verify_outer_defined[value]) return verify_value_error(value, ins.line);
        }
    }
    return true;
}

fn bool verify_cascade_body(int cascade_index, int parent_region, int header) {
    int block = cascades[cascade_index].block;
    verify_prepare_externals(cascade_index, parent_region, header);
    if (!verify_build_cfg(block) || !verify_record_definitions(block) ||
            !verify_check_externals(cascade_index) || !verify_local_uses(block)) return false;
    return true;
}

fn bool verify_region_family(int region) {
    if (!verify_build_cfg(region) || !verify_record_definitions(region) ||
            !verify_local_uses(region)) return false;
    verify_save_parent_cfg();
    for (sz i = 0; i < cascades.len(); i++) {
        int header = verify_cascade_header((int)i, region);
        verify_cascade_active[i] = header >= 0 && verify_rpo_position[header] >= 0;
    }
    for (sz i = 0; i < cascades.len(); i++) {
        if (!verify_cascade_active[i]) continue;
        int header = verify_cascade_header((int)i, region);
        if (!verify_cascade_body((int)i, region, header)) return false;
    }
    return true;
}

fn void verify_model() {
    for (sz i = 0; i < values.len(); i++) {
        verify_definition[i] = -1;
        verify_param_entry[i] = 0;
    }
    if (!verify_frames() || !verify_cells() || !verify_meds() || !verify_cell_mediators() ||
            !verify_procs() || !verify_cascades() || !verify_blocks() || !verify_edges() ||
            !verify_instruction_indices() || !verify_signature_instructions() ||
            !verify_async_requirements() || !verify_instruction_values()) return;
    if (!verify_region_family(0)) return;
    for (sz i = 0; i < procs.len(); i++) {
        if (!verify_region_family(procs[i].block)) return;
    }
}
