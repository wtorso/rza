module rez3asm;

fn bool med_is_formal(int mi) {
	if (mi < 0 || mi >= (int)meds.len()) return false;
	return meds[mi].root_kind == MedRootKind.FORMAL;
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
