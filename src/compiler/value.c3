module rez3asm;

import std::collections::list;

enum ValueKind : char {
	CONSTANT,
	RUNTIME
}

struct Value {
	ValueKind kind;
	ScalarType scalar_type;
	Immediate immediate;
	int block;
	String source_name;
}

List{Value} values;
NameMap value_names;

const String[16] LEGACY_VALUE_NAMES = {
	"%r0", "%r1", "%r2", "%r3", "%r4", "%r5", "%r6", "%r7",
	"%r8", "%r9", "%r10", "%r11", "%r12", "%r13", "%r14", "%r15"
};

fn int value_scope(int block) {
	assert(block >= 0 && block < (int)blocks.len());
	Block current = blocks[block];
	if (current.kind == 0) return 0;
	if (current.kind == 1) return current.aux + 1;
	return cur_proc;
}

fn int value_new(ValueKind kind, ScalarType scalar_type, int block, String source_name) {
	assert(block >= 0 && block < (int)blocks.len());
	if (values.len() >= NODE_MAX) return -1;
	int id = (int)values.len();
	values.push({
		.kind = kind,
		.scalar_type = scalar_type,
		.block = block,
		.source_name = source_name
	});
	return id;
}

fn int value_find(String name, int block) {
	assert(name.len > 0);
	assert(block >= 0 && block < (int)blocks.len());
	int? found = value_names.get(name);
	if (catch found) return -1;
	int id = found;
	assert(id >= 0 && id < (int)values.len());
	return value_scope(values[id].block) == value_scope(block) ? id : -1;
}

fn int value_define(String name, int block, ScalarType scalar_type, int line) {
	if (value_find(name, block) >= 0) {
		viol(line, "DUP", cat({ "duplicate value ", name }));
		return -1;
	}
	int id = value_new(ValueKind.RUNTIME, scalar_type, block, name);
	if (id < 0) {
		viol(line, "STRUCT", "too many values");
		return -1;
	}
	value_names.set(name, id);
	return id;
}

fn void reset_values() {
	values.clear();
	value_names.clear();
	for (int i = 0; i < 16; i++) {
		int id = value_define(LEGACY_VALUE_NAMES[i], 0, ScalarType.NONE, 0);
		assert(id == i);
	}
}
