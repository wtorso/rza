module rez3asm;

import std::collections::list;

struct ValueScan {
	bool[NODE_MAX] reads;
	bool[NODE_MAX] semantic_reads;
	bool[NODE_MAX] writes;
	int[NODE_MAX] touched;
	int touched_count;
}

ValueScan function_value_scan;
ValueScan async_value_scan;
int[NODE_MAX] function_live_storage;
int[NODE_MAX] async_live_storage;
int[NODE_MAX] async_capture_storage;
List{int} function_live_values;
List{int} async_live_values;
List{int} async_capture_values;

const String[16] C_VALUE_NAMES = {
	"v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7",
	"v8", "v9", "v10", "v11", "v12", "v13", "v14", "v15"
};

fn String constant_value_cname(int value_id) {
	Immediate immediate = values[value_id].immediate;
	ScalarType scalar_type = values[value_id].scalar_type;
	if (scalar_type == ScalarType.F32) {
		return string::tformat("rez_f32_from_bits(0x%08xULL)", (uint)immediate.bits);
	}
	if (scalar_type == ScalarType.F64) {
		return string::tformat("rez_f64_from_bits(0x%016xULL)", immediate.bits);
	}
	if (scalar_type == ScalarType.U64) {
		return string::tformat("rez_u64_from_bits(0x%016xULL)", immediate.bits);
	}
	long value = immediate_i64(immediate);
	if (value == -9223372036854775807 - 1) return "INT64_MIN";
	return string::tformat("%dLL", value);
}

fn String value_cname(int value_id) {
	assert(value_id >= 0 && value_id < (int)values.len());
	if (values[value_id].kind == ValueKind.CONSTANT) {
		return constant_value_cname(value_id);
	}
	assert(values[value_id].kind == ValueKind.RUNTIME);
	if (value_id < 16) return C_VALUE_NAMES[value_id];
	DString out = dstring::new_with_capacity(workmem, 16);
	defer out.free();
	out.appendf("v%d", value_id);
	return out.copy_str(workmem);
}

fn void emit_value_decl(Output* out, int indent, int value_id) {
	assert(value_id >= 0 && value_id < (int)values.len());
	assert(values[value_id].kind == ValueKind.RUNTIME);
	pad(out, indent);
	out.appendf("int64_t %s = 0;\n", value_cname(value_id));
}

fn void prepare_value_scans() {
	function_live_values = {};
	async_live_values = {};
	async_capture_values = {};
	function_live_values.init_wrapping_array(workmem, function_live_storage[..]);
	async_live_values.init_wrapping_array(workmem, async_live_storage[..]);
	async_capture_values.init_wrapping_array(workmem, async_capture_storage[..]);
}

fn void clear_value_scan(ValueScan* scan) {
	for (int i = 0; i < scan.touched_count; i++) {
		int id = scan.touched[i];
		scan.reads[id] = false;
		scan.semantic_reads[id] = false;
		scan.writes[id] = false;
	}
	scan.touched_count = 0;
}

fn void touch_value(ValueScan* scan, int value_id) {
	if (!scan.reads[value_id] && !scan.semantic_reads[value_id] &&
			!scan.writes[value_id]) {
		assert(scan.touched_count < NODE_MAX);
		scan.touched[scan.touched_count++] = value_id;
	}
}

fn void mark_semantic_read(ValueScan* scan, int value_id) {
	assert(value_id >= 0 && value_id < (int)values.len());
	if (values[value_id].kind != ValueKind.RUNTIME) return;
	touch_value(scan, value_id);
	scan.semantic_reads[value_id] = true;
}

fn void mark_value(ValueScan* scan, int value_id, bool write) {
	assert(value_id >= 0 && value_id < (int)values.len());
	if (values[value_id].kind != ValueKind.RUNTIME) return;
	touch_value(scan, value_id);
	if (write) {
		scan.writes[value_id] = true;
	} else {
		scan.reads[value_id] = true;
		scan.semantic_reads[value_id] = true;
	}
}

fn void scan_label_writes(Instr* ins, ValueScan* scan) {
	int? found = label_map.get(label_key(ins.block, ins.s1));
	if (catch found) return;
	int successor = labels[found].param_block;
	if (successor < 0) return;
	Block block = blocks[successor];
	for (int i = 0; i < block.param_count; i++) {
		mark_value(scan, block_params[(sz)(block.first_param + i)].value, true);
	}
}

fn void scan_edge_reads(Instr* ins, ValueScan* scan) {
	BlockEdge edge = block_edges[ins.x];
	for (int i = 0; i < edge.arg_count; i++) {
		mark_value(scan, block_edge_args[edge.first_arg + i], false);
	}
}

fn void scan_value_instruction(Instr* ins, ValueScan* scan) {
	switch (ins.op) {
		case Op.LOAD:
			mark_value(scan, ins.a, true);
			if (ins.c >= 0) mark_value(scan, ins.c, false);
		case Op.STORE:
			mark_value(scan, ins.a, false);
			if (ins.c >= 0) mark_value(scan, ins.c, false);
		case Op.VIEW:
			if (meds[ins.x].view_offset.operand_kind == OperandKind.REGISTER) {
				mark_value(scan, meds[ins.x].view_offset.reg, false);
			}
			if (meds[ins.x].view_length.operand_kind == OperandKind.REGISTER) {
				mark_value(scan, meds[ins.x].view_length.reg, false);
			}
		case Op.MOV:
			if (ins.operand_kind == OperandKind.REGISTER && ins.a == ins.b) break;
			mark_value(scan, ins.a, true);
			if (ins.operand_kind == OperandKind.REGISTER) mark_value(scan, ins.b, false);
		case Op.CVT: case Op.BITCAST:
			mark_value(scan, ins.a, true);
			mark_value(scan, ins.b, false);
		case Op.ALU3:
			mark_value(scan, ins.a, true);
			if (ins.alu_op == AluOp.SLT && ins.operand_kind == OperandKind.REGISTER
					&& ins.b == ins.c) {
				mark_semantic_read(scan, ins.b);
				break;
			}
			mark_value(scan, ins.b, false);
			if (ins.operand_kind == OperandKind.REGISTER) mark_value(scan, ins.c, false);
		case Op.ALU1:
			mark_value(scan, ins.a, false);
			mark_value(scan, ins.a, true);
		case Op.PRINT: mark_value(scan, ins.a, false);
		case Op.AWAIT: mark_value(scan, ins.a, true);
		case Op.LABEL: scan_label_writes(ins, scan);
		case Op.JMP: scan_edge_reads(ins, scan);
		case Op.BRZ: case Op.BRNZ:
			mark_value(scan, ins.a, false);
			scan_edge_reads(ins, scan);
		case Op.CALL:
			for (int i = 0; i < ins.c; i++) {
				CallArg arg = call_args[ins.b + i];
				if (arg.kind == ProcParamKind.VALUE) mark_value(scan, arg.value, false);
			}
			if (ins.a >= 0) mark_value(scan, ins.a, true);
		case Op.RET:
			if (ins.a >= 0) mark_value(scan, ins.a, false);
		default: break;
	}
}

fn bool value_is_async_local(int value_id) {
	int block = values[value_id].block;
	if (blocks[block].kind != 2) return false;
	int cascade = blocks[block].aux - 1;
	assert(cascade >= 0 && cascade < (int)cascades.len());
	return cascades[cascade].is_async;
}

fn bool value_belongs_to_cascade(int value_id, Cascade* cascade) {
	int block = values[value_id].block;
	return blocks[block].kind == 2 && blocks[block].aux == blocks[cascade.block].aux;
}

fn void scan_live_values(int func, List{int}* live) {
	live.clear();
	clear_value_scan(&function_value_scan);
	int first, end;
	func_instr_bounds(func, &first, &end);
	for (int i = first; i < end; i++) {
		Instr* ins = &instrs[i];
		if (func == 0 && ins.func != 0) continue;
		scan_value_instruction(ins, &function_value_scan);
	}
	for (int id = 0; id < (int)values.len(); id++) {
		bool used = function_value_scan.reads[id] || function_value_scan.writes[id];
		if (used && !value_is_async_local(id)) live.push(id);
	}
	if (func > 0) {
		Proc proc = procs[(sz)(func - 1)];
		for (int i = 0; i < proc.param_count; i++) {
			ProcParam param = proc_params[(sz)(proc.first_param + i)];
			if (param.kind == ProcParamKind.VALUE &&
					!function_value_scan.reads[param.value] &&
					!function_value_scan.writes[param.value]) live.push(param.value);
		}
	}
}

fn void scan_async_values(Cascade* cascade) {
	async_live_values.clear();
	async_capture_values.clear();
	clear_value_scan(&async_value_scan);
	foreach (ins : instrs) {
		if (ins.block != cascade.block) continue;
		scan_value_instruction(&ins, &async_value_scan);
	}
	for (int id = 0; id < (int)values.len(); id++) {
		if (async_value_scan.reads[id] || async_value_scan.writes[id]) {
			async_live_values.push(id);
		}
		if (async_value_scan.reads[id] && !value_belongs_to_cascade(id, cascade)) {
			async_capture_values.push(id);
		}
	}
}

fn bool emit_value_is_formal(int value_id) {
	int func = value_scope(values[value_id].block);
	return proc_value_param(value_id, func) >= 0;
}

fn void emit_value_decls(Output* out, int indent, List{int}* live) {
	foreach (id : *live) {
		if (!emit_value_is_formal(id)) emit_value_decl(out, indent, id);
	}
}

fn void emit_value_writeonly(Output* out, int indent, List{int}* live) {
	foreach (id : *live) {
		if (function_value_scan.reads[id]) continue;
		if (!function_value_scan.writes[id] && !emit_value_is_formal(id)) continue;
		pad(out, indent);
		out.appendf("(void)%s;\n", value_cname(id));
	}
}

fn void emit_async_value_capture(Output* out, Cascade* cascade) {
	scan_async_values(cascade);
	foreach (i, id : async_capture_values) {
		pad(out, 2);
		out.appendf("ctx->ac_state_%d.values[%d] = %s;\n",
			cascade.seq, i, value_cname(id));
	}
}

fn void emit_async_state_decl(Output* out, Cascade* cascade) {
	scan_async_values(cascade);
	out.appendf("typedef struct { RezCellMed meds[%d];", cascade.med_count);
	if (async_capture_values.len() > 0) {
		out.appendf(" int64_t values[%d];", async_capture_values.len());
	}
	out.appendf(" } AcState_%d;\n", cascade.seq);
}

fn void emit_async_callback_values(Output* out, Cascade* cascade) {
	foreach (id : async_live_values) emit_value_decl(out, 1, id);
	foreach (i, id : async_capture_values) {
		out.appendf("    %s = ctx->ac_state_%d.values[%d];\n",
			value_cname(id), cascade.seq, i);
	}
}

fn void emit_async_callback_writeonly(Output* out) {
	foreach (id : async_live_values) {
		if (!async_value_scan.writes[id] || async_value_scan.reads[id]) continue;
		out.appendf("    (void)%s;\n", value_cname(id));
	}
}
