module rez3asm;

import std::collections::list;

struct BlockParam {
	int block;
	int value;
	int line;
}

struct BlockEdge {
	int source;
	int successor;
	int first_arg;
	int arg_count;
	int line;
	String target;
	bool is_fallthrough;
	bool conditional;
}

List{BlockParam} block_params;
BlockEdge[NODE_MAX] block_edges;
ValueId[NODE_MAX] block_edge_args;
int block_edge_count;
int block_edge_arg_count;
NameMap block_param_names;
int block_emit_edge = -1;
int block_emit_indent = 1;

fn void reset_block_edges() {
	block_edge_count = 0;
	block_edge_arg_count = 0;
	block_emit_edge = -1;
	block_emit_indent = 1;
}

fn int block_argument_count(String arguments) {
	String text = arguments.trim();
	if (text.len == 0) return 0;
	String[1] ignored;
	return split_ops(text, &ignored);
}

fn String block_next_argument(String* rest) {
	String text = *rest;
	sz? comma = text.index_of_char(',');
	if (catch comma) {
		*rest = "";
		return text.trim();
	}
	*rest = text[comma + 1..];
	return text[:comma].trim();
}

fn bool block_call_syntax(String text, String* name, String* arguments) {
	*name = "";
	*arguments = "";
	if (is_name(text)) {
		*name = text;
		return true;
	}
	sz? opening = text.index_of_char('(');
	if (catch opening) return false;
	if (text.len < 3 || text[text.len - 1] != ')') return false;
	String candidate = text[:opening].trim();
	if (!is_name(candidate)) return false;
	*name = candidate;
	*arguments = text[opening + 1..text.len - 2].trim();
	return true;
}

fn int block_parse_label(String line, String* name, String* arguments) {
	if (line.len < 2 || line[line.len - 1] != ':') return 0;
	if (line.starts_with("proc ") || line.starts_with("proc\t")) return 0;
	String header = line[:line.len - 1].trim();
	if (block_call_syntax(header, name, arguments)) return 1;
	if (@catch(header.index_of_char('(')) == NOT_FOUND) return 0;
	return -1;
}

fn bool block_parse_target(String text, String* name, String* arguments) {
	return block_call_syntax(text.trim(), name, arguments);
}

fn bool block_validate_params(String arguments, int line) {
	block_param_names.clear();
	String rest = arguments;
	int count = block_argument_count(arguments);
	for (int i = 0; i < count; i++) {
		String name = block_next_argument(&rest);
		if (!check_name(name, line)) return false;
		int existing = value_find_in_scope(name, cur_block());
		int original_line = block_param_names.get(name) ?? line;
		if (existing >= 0) original_line = values[existing].line;
		if (existing >= 0 || block_param_names.has_key(name)) {
			value_duplicate(name, original_line, line);
			return false;
		}
		block_param_names.set(name, line);
	}
	return true;
}

fn bool block_define_params(String name, String arguments, int line) {
	int? found = label_map.get(label_key(cur_block(), name));
	if (catch found) {
		viol(line, "STRUCT", cat({ "parameters for unknown label ", name }));
		return false;
	}
	LabelDef label = labels[found];
	if (label.param_block < 0 || !block_validate_params(arguments, line)) return false;
	int count = block_argument_count(arguments);
	if (count > NODE_MAX - (int)values.len()) {
		viol(line, "STRUCT", "too many values");
		return false;
	}
	if (count > NODE_MAX - (int)block_params.len()) {
		viol(line, "STRUCT", "too many block parameters");
		return false;
	}
	Block* successor = &blocks[label.param_block];
	successor.first_param = (int)block_params.len();
	successor.param_count = count;
	String rest = arguments;
	for (int i = 0; i < count; i++) {
		String param = block_next_argument(&rest);
		int id = value_define(param, label.block, ScalarType.NONE, line);
		if (id < 0) return false;
		block_params.push({ .block = label.param_block, .value = id, .line = line });
	}
	return true;
}

fn bool block_previous_conditional(int source) {
	if (instrs.len() == 0) return false;
	Instr previous = instrs[instrs.len() - 1];
	if (previous.block != source) return false;
	return previous.op == Op.BRZ || previous.op == Op.BRNZ;
}

fn bool block_bind_edge(String target, String arguments, int line, bool is_fallthrough) {
	if (!check_name(target, line)) return false;
	if (at_capacity((sz)block_edge_count, line, "block edges")) return false;
	int count = block_argument_count(arguments);
	if (count > NODE_MAX - block_edge_arg_count) {
		viol(line, "STRUCT", "too many block arguments");
		return false;
	}
	int first = block_edge_arg_count;
	String rest = arguments;
	for (int i = 0; i < count; i++) {
		int id = parse_value(block_next_argument(&rest), line);
		if (id < 0) {
			block_edge_arg_count = first;
			return false;
		}
		block_edge_args[block_edge_arg_count++] = id;
	}
	block_edges[block_edge_count++] = {
		.source = cur_block(), .successor = -1, .first_arg = first,
		.arg_count = count, .line = line, .target = target,
		.is_fallthrough = is_fallthrough,
		.conditional = is_fallthrough && block_previous_conditional(cur_block())
	};
	return true;
}

fn void block_resolve_edge(BlockEdge* edge) {
	int? found = label_map.get(label_key(edge.source, edge.target));
	if (catch found) {
		if (label_names.has_key(edge.target)) {
			viol(edge.line, "STRUCT", cat({ "jump to label ", edge.target,
				" of another lexical block (cross-block jumps are forbidden)" }));
		} else {
			viol(edge.line, "STRUCT", cat({ "jump to unknown label ", edge.target }));
		}
		return;
	}
	LabelDef* label = &labels[found];
	if (!edge.is_fallthrough) label.referenced = true;
	edge.successor = label.param_block;
	int expected = edge.successor < 0 ? 0 : blocks[edge.successor].param_count;
	if (edge.arg_count == expected) return;
	if (edge.is_fallthrough && expected > 0) {
		String kind = edge.conditional ? "conditional" : "implicit";
		viol(edge.line, "STRUCT", cat({ kind,
			" fall-through into parameterized label ", edge.target }));
		return;
	}
	DString message = dstring::new(workmem);
	defer message.free();
	message.appendf("block %s: got %d arguments, want %d",
		edge.target, edge.arg_count, expected);
	viol(edge.line, "STRUCT", message.str_view());
}

fn void block_resolve_edges() {
	for (int i = 0; i < block_edge_count; i++) block_resolve_edge(&block_edges[i]);
}

fn bool block_value_is_param(int value) {
	for (sz i = 0; i < block_params.len(); i++) {
		if (block_params[i].value == value) return true;
	}
	return false;
}

fn bool block_copy_needs_temp(int param, int argument) {
	return param != argument && block_value_is_param(argument);
}

fn void emit_block_arguments(Output* out, int block, int successor) {
	if (successor < 0) return;
	assert(block_emit_edge >= 0 && block_emit_edge < block_edge_count);
	BlockEdge edge = block_edges[block_emit_edge];
	assert(edge.source == block && edge.successor == successor);
	Block target = blocks[successor];
	assert(edge.arg_count == target.param_count);
	pad(out, block_emit_indent);
	out.append_string("{\n");
	for (int i = 0; i < edge.arg_count; i++) {
		int param = block_params[(sz)(target.first_param + i)].value;
		int argument = block_edge_args[edge.first_arg + i];
		if (!block_copy_needs_temp(param, argument)) continue;
		pad(out, block_emit_indent + 1);
		out.appendf("int64_t b%d = %s;\n", i, value_cname(argument));
	}
	for (int i = 0; i < edge.arg_count; i++) {
		int param = block_params[(sz)(target.first_param + i)].value;
		int argument = block_edge_args[edge.first_arg + i];
		if (param == argument) continue;
		pad(out, block_emit_indent + 1);
		if (block_copy_needs_temp(param, argument)) {
			out.appendf("%s = b%d;\n", value_cname(param), i);
		} else {
			out.appendf("%s = %s;\n", value_cname(param), value_cname(argument));
		}
	}
	pad(out, block_emit_indent);
	out.append_string("}\n");
}
