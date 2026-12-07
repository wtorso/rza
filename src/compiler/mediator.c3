module rez3asm;

enum AliasRelation : char { MAY_ALIAS, MUST_ALIAS, NO_ALIAS }

struct ByteRegion {
	uint128 start;
	uint128 end;
	bool known;
}

struct AliasProof {
	AliasRelation relation;
	int left;
	int right;
	int call;
}

struct MedAliasPath {
	MedRootKind root_kind;
	int root;
	ByteRegion region;
	bool valid;
}

fn bool region_add(uint128 left, uint128 right, uint128* result) {
	uint128 maximum = ~((uint128)0);
	if (right > maximum - left) return false;
	*result = left + right;
	return true;
}

fn bool region_mul(uint128 left, uint128 right, uint128* result) {
	if (left == 0 || right == 0) {
		*result = 0;
		return true;
	}
	uint128 maximum = ~((uint128)0);
	if (left > maximum / right) return false;
	*result = left * right;
	return true;
}

fn bool med_is_formal(int mi) {
	if (mi < 0 || mi >= (int)meds.len()) return false;
	return meds[mi].root_kind == MedRootKind.FORMAL;
}

fn bool med_is_formal_root(int mi) {
	return med_is_formal(mi) && meds[mi].view_source < 0;
}

fn bool med_has_symbolic_extent(int mi) {
	return med_is_formal(mi);
}

fn int med_concrete_cell(int mi) {
	if (mi < 0 || mi >= (int)meds.len() || med_has_symbolic_extent(mi)) return -1;
	return meds[mi].cell;
}

fn int med_formal_param(int mi) {
	if (!med_is_formal(mi)) return -1;
	int root = meds[mi].root;
	if (root < 0 || root >= (int)proc_params.len()) return -1;
	if (proc_params[root].kind != ProcParamKind.MEDIATOR) return -1;
	return root;
}

fn bool med_has_field_root(int mi) {
	if (mi < 0 || mi >= (int)meds.len() || med_is_formal(mi)) return false;
	Med med = meds[mi];
	if (med.root_kind != MedRootKind.CELL || med.cell < 0 ||
			med.cell >= (int)cells.len()) return false;
	Cell cell = cells[med.cell];
	if (cell.owner < 0 || cell.owner >= (int)frames.len() ||
			cell.home < 0 || cell.home >= (int)frames.len()) return false;
	return frames[cell.owner].is_field && frames[cell.home].is_field;
}

fn int med_layout(int mi) {
	if (mi < 0 || mi >= (int)meds.len()) return -1;
	if (med_is_formal(mi)) {
		int param = med_formal_param(mi);
		return param >= 0 ? proc_params[param].layout : -1;
	}
	Med med = meds[mi];
	if (med.root_kind != MedRootKind.CELL || med.root < 0 ||
			med.root >= (int)cells.len()) return -1;
	return cells[med.root].layout;
}

fn int med_home(int mi) {
	if (mi < 0 || mi >= (int)meds.len() || med_is_formal(mi)) return -1;
	Med med = meds[mi];
	if (med.root_kind != MedRootKind.CELL || med.root < 0 ||
			med.root >= (int)cells.len()) return -1;
	return cells[med.root].home;
}

fn int med_actual_access(int caller, int actual_med) {
	if (caller < 0 || caller > (int)procs.len() || actual_med < 0 ||
			actual_med >= (int)meds.len()) return -1;
	if (med_is_formal(actual_med)) {
		int position = proc_mediator_param(actual_med, caller);
		if (position < 0) return -1;
		Proc proc = procs[(sz)(caller - 1)];
		return proc_params[(sz)(proc.first_param + position)].read_only ? 0 : 1;
	}
	return proc_med_access(actual_med, caller);
}

fn int proc_mediator_param(int med, int func) {
	if (med < 0 || med >= (int)meds.len() || func <= 0 ||
			func > (int)procs.len()) return -1;
	Proc proc = procs[(sz)(func - 1)];
	if (proc.first_param < 0 || proc.param_count < 0 ||
			proc.param_count > PROC_PARAM_MAX) return -1;
	if (proc.first_param > (int)proc_params.len() ||
			proc.param_count > (int)proc_params.len() - proc.first_param) return -1;
	for (int i = 0; i < proc.param_count; i++) {
		ProcParam param = proc_params[(sz)(proc.first_param + i)];
		if (param.kind == ProcParamKind.MEDIATOR && param.med == med) return i;
	}
	return -1;
}

fn bool program_has_mediator_formals() {
	for (sz i = 0; i < proc_params.len(); i++) {
		if (proc_params[i].kind == ProcParamKind.MEDIATOR) return true;
	}
	return false;
}

fn bool med_proc_param_valid(int param, int func) {
	if (param < 0 || param >= (int)proc_params.len() || func <= 0 ||
			func > (int)procs.len()) return false;
	Proc proc = procs[(sz)(func - 1)];
	if (proc.first_param < 0 || proc.param_count < 0 ||
			proc.first_param > (int)proc_params.len() ||
			proc.param_count > (int)proc_params.len() - proc.first_param) return false;
	return param >= proc.first_param && param < proc.first_param + proc.param_count &&
		proc_params[(sz)param].kind == ProcParamKind.MEDIATOR;
}

fn int med_call_callee(int call) {
	if (call < 0 || call >= (int)instrs.len()) return -1;
	Instr ins = instrs[(sz)call];
	if (ins.op != Op.CALL || ins.x < 0 || ins.x >= (int)procs.len()) return -1;
	Proc callee = procs[(sz)ins.x];
	if (ins.c != callee.param_count || ins.b < 0 || ins.c < 0 ||
			ins.b > call_arg_count || ins.c > call_arg_count - ins.b) return -1;
	return ins.x;
}

fn int med_call_actual(int call, int param) {
	int callee_index = med_call_callee(call);
	if (callee_index < 0 || !med_proc_param_valid(param, callee_index + 1)) return -1;
	Instr ins = instrs[(sz)call];
	Proc callee = procs[(sz)callee_index];
	int position = param - callee.first_param;
	CallArg actual = call_args[ins.b + position];
	if (actual.kind != ProcParamKind.MEDIATOR || actual.med < 0 ||
			actual.med >= (int)meds.len()) return -1;
	if (med_is_formal(actual.med)) {
		int caller_param = med_formal_param(actual.med);
		if (!med_proc_param_valid(caller_param, ins.func)) return -1;
	}
	return actual.med;
}

fn bool med_alias_context_valid(int left, int right, int call) {
	if (left < 0 || left >= (int)meds.len() || right < 0 ||
			right >= (int)meds.len()) return false;
	if (call == -1) return true;
	if (med_call_callee(call) < 0) return false;
	int[2] query = { left, right };
	for (int i = 0; i < 2; i++) {
		int mi = query[i];
		if (meds[(sz)mi].root_kind != MedRootKind.FORMAL) continue;
		int param = med_formal_param(mi);
		if (param < 0 || med_call_actual(call, param) < 0) return false;
	}
	return true;
}

fn ByteRegion med_view_region(int mi, ByteRegion parent) {
	if (!parent.known || parent.end < parent.start) return {};
	Med view = meds[(sz)mi];
	if (view.view_offset.operand_kind != OperandKind.IMMEDIATE ||
			view.view_length.operand_kind != OperandKind.IMMEDIATE) return {};
	long offset = immediate_i64(view.view_offset.immediate);
	long length = immediate_i64(view.view_length.immediate);
	int layout = med_layout(mi);
	if (offset < 0 || length < 0 || layout < -1 || layout >= (int)layouts.len()) return {};
	uint128 stride = 1;
	if (layout >= 0) {
		if (layouts[(sz)layout].size_bytes <= 0) return {};
		stride = (uint128)layouts[(sz)layout].size_bytes;
	}
	uint128 byte_offset, byte_length, start, end;
	if (!region_mul((uint128)offset, stride, &byte_offset) ||
			!region_mul((uint128)length, stride, &byte_length) ||
			!region_add(parent.start, byte_offset, &start) ||
			!region_add(start, byte_length, &end)) return {};
	if (start > parent.end || end > parent.end) return {};
	return { .start = start, .end = end, .known = true };
}

fn MedAliasPath med_alias_path(int mi, int call) {
	if (mi < 0 || mi >= (int)meds.len() || call < -1) return {};
	Med med = meds[(sz)mi];
	if (med.view_source >= 0) {
		if (med.view_source >= mi) return {};
		MedAliasPath parent = med_alias_path(med.view_source, call);
		if (!parent.valid) return {};
		parent.region = med_view_region(mi, parent.region);
		return parent;
	}
	if (med.view_source < -1) return {};
	if (med.root_kind == MedRootKind.CELL) {
		if (med.root < 0 || med.root >= (int)cells.len() || med.cell != med.root ||
				cells[(sz)med.root].size <= 0) return {};
		return { .root_kind = MedRootKind.CELL, .root = med.root,
			.region = { .end = (uint128)cells[(sz)med.root].size, .known = true },
			.valid = true };
	}
	if (med.root_kind != MedRootKind.FORMAL || med_formal_param(mi) < 0) return {};
	if (call == -1) {
		return { .root_kind = MedRootKind.FORMAL, .root = med.root, .valid = true };
	}
	int actual = med_call_actual(call, med_formal_param(mi));
	if (actual < 0) return {};
	return med_alias_path(actual, -1);
}

fn AliasRelation med_alias_relation(int left, int right, int call, bool* valid) {
	*valid = false;
	if (!med_alias_context_valid(left, right, call)) return AliasRelation.MAY_ALIAS;
	MedAliasPath a = med_alias_path(left, call);
	MedAliasPath b = med_alias_path(right, call);
	if (!a.valid || !b.valid) return AliasRelation.MAY_ALIAS;
	*valid = true;
	if (a.root_kind == MedRootKind.CELL && b.root_kind == MedRootKind.CELL &&
			a.root != b.root) return AliasRelation.NO_ALIAS;
	if (a.root_kind != b.root_kind || a.root != b.root) return AliasRelation.MAY_ALIAS;
	if (!a.region.known || !b.region.known) return AliasRelation.MAY_ALIAS;
	if (a.region.start == a.region.end || b.region.start == b.region.end) {
		return AliasRelation.MAY_ALIAS;
	}
	if (a.region.start == b.region.start && a.region.end == b.region.end) {
		return AliasRelation.MUST_ALIAS;
	}
	if (a.region.end <= b.region.start || b.region.end <= a.region.start) {
		return AliasRelation.NO_ALIAS;
	}
	return AliasRelation.MAY_ALIAS;
}

fn AliasProof med_alias_proof(int left, int right, int call) {
	bool valid;
	AliasRelation relation = med_alias_relation(left, right, call, &valid);
	return { .relation = relation, .left = left, .right = right, .call = call };
}

fn bool med_alias_proof_valid(AliasProof proof, int left, int right, int call) {
	bool valid;
	AliasRelation expected = med_alias_relation(left, right, call, &valid);
	return valid && proof.relation == expected && proof.left == left &&
		proof.right == right && proof.call == call;
}
