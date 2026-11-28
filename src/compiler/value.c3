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
	int next_name;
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
	assert(current.kind == 2);
	int cascade_index = current.aux - 1;
	assert(cascade_index >= 0 && cascade_index < (int)cascades.len());
	Cascade owner = cascades[cascade_index];
	assert(owner.seq == current.aux);
	assert(owner.block == block || blocks[owner.block].aux == current.aux);
	return owner.scope;
}

fn int value_new(ValueKind kind, ScalarType scalar_type, int block, String source_name) {
	assert(block >= 0 && block < (int)blocks.len());
	if (values.len() >= NODE_MAX) return -1;
	int id = (int)values.len();
	values.push({
		.kind = kind,
		.scalar_type = scalar_type,
		.block = block,
		.next_name = -1,
		.source_name = source_name
	});
	return id;
}

fn int value_find_in_scope(String name, int block) {
	assert(name.len > 0);
	assert(block >= 0 && block < (int)blocks.len());
	int? found = value_names.get(name);
	if (catch found) return -1;
	int id = found;
	int scope = value_scope(block);
	while (id >= 0) {
		assert(id < (int)values.len());
		if (value_scope(values[id].block) == scope) return id;
		id = values[id].next_name;
	}
	return -1;
}

fn int value_find(String name, int block) {
	int id = value_find_in_scope(name, block);
	while (id >= 0) {
		int defining_block = values[id].block;
		bool same_cascade = blocks[block].kind == 2 &&
			blocks[block].aux == blocks[defining_block].aux;
		if (blocks[defining_block].kind != 2 || same_cascade) return id;
		id = values[id].next_name;
		while (id >= 0 && value_scope(values[id].block) != value_scope(block)) {
			id = values[id].next_name;
		}
	}
	return -1;
}

fn int value_define(String name, int block, ScalarType scalar_type, int line) {
	if (value_find_in_scope(name, block) >= 0) {
		viol(line, "DUP", cat({ "duplicate value ", name }));
		return -1;
	}
	int id = value_new(ValueKind.RUNTIME, scalar_type, block, name);
	if (id < 0) {
		viol(line, "STRUCT", "too many values");
		return -1;
	}
	int previous = value_names.get(name) ?? -1;
	values[id].next_name = previous;
	value_names.set(name, id);
	return id;
}

fn bool value_as_immediate(int value_id, ScalarType expected, Immediate* result) {
	if (value_id < 0 || value_id >= (int)values.len()) return false;
	if (values[value_id].kind != ValueKind.CONSTANT) return false;
	if (values[value_id].scalar_type != expected) return false;
	*result = values[value_id].immediate;
	return true;
}

fn int value_parse_immediate(String token, ScalarType expected, int line, Immediate* result) {
	if (token.len == 0) return 0;
	int id = value_find(token, cur_block());
	if (id < 0 || values[id].kind != ValueKind.CONSTANT) return 0;
	if (!value_as_immediate(id, expected, result)) {
		TypeDesc* wanted = scalar_type_desc(expected);
		TypeDesc* actual = scalar_type_desc(values[id].scalar_type);
		assert(wanted != null && actual != null);
		viol(line, "STRUCT", cat({
			"coptime type mismatch: want ", wanted.source_name, ", got ", actual.source_name
		}));
		return -1;
	}
	return 1;
}

fn void reset_values() {
	values.clear();
	value_names.clear();
	for (int i = 0; i < 16; i++) {
		int id = value_define(LEGACY_VALUE_NAMES[i], 0, ScalarType.NONE, 0);
		assert(id == i);
	}
}
