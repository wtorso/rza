module rez3asm;

bool[NODE_MAX] value_read_marks;
bool[NODE_MAX] value_write_marks;

const String[16] LEGACY_C_VALUE_NAMES = {
	"r0", "r1", "r2", "r3", "r4", "r5", "r6", "r7",
	"r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15"
};

fn String value_cname(int value_id) {
	assert(value_id >= 0 && value_id < (int)values.len());
	assert(values[value_id].kind == ValueKind.RUNTIME);
	if (value_id < 16) return LEGACY_C_VALUE_NAMES[value_id];
	DString out = dstring::new_with_capacity(workmem, 16);
	defer out.free();
	out.appendf(value_id < 16 ? "r%d" : "v%d", value_id);
	return out.copy_str(workmem);
}

fn void emit_value_decl(Output* out, int indent, int value_id) {
	assert(value_id >= 16 && value_id < (int)values.len());
	assert(values[value_id].kind == ValueKind.RUNTIME);
	pad(out, indent);
	out.appendf("int64_t %s = 0;\n", value_cname(value_id));
}

fn uint legacy_value_mask(int value_id) {
	if (value_id < 0) return 0;
	assert(value_id < (int)values.len());
	if (value_id >= 16) return 0;
	return 1u << value_id;
}

fn void clear_value_marks() {
	for (int id = 16; id < (int)values.len(); id++) {
		value_read_marks[id] = false;
		value_write_marks[id] = false;
	}
}

fn uint mark_value_read(int value_id, uint mask) {
	if (value_id >= 16) value_read_marks[value_id] = true;
	return mask | legacy_value_mask(value_id);
}

fn uint mark_value_write(int value_id, uint mask) {
	if (value_id >= 16) value_write_marks[value_id] = true;
	return mask | legacy_value_mask(value_id);
}

fn void emit_marked_value_decls(Output* out, int indent) {
	for (int id = 16; id < (int)values.len(); id++) {
		if (value_read_marks[id] || value_write_marks[id]) {
			emit_value_decl(out, indent, id);
		}
	}
}

fn void emit_marked_value_writeonly(Output* out, int indent) {
	for (int id = 16; id < (int)values.len(); id++) {
		if (value_write_marks[id] && !value_read_marks[id]) {
			pad(out, indent);
			out.appendf("(void)%s;\n", value_cname(id));
		}
	}
}
