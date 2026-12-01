module rez3asm;

fn int parse_value(String token, int line) {
	if (token.len > 0 && token[0] == '%') return parse_removed_register(line);
	int id = token.len > 0 ? value_find(token, cur_block()) : -1;
	if (id >= 0 && values[id].kind == ValueKind.CONSTANT) {
		viol(line, "STRUCT", cat({ "comptime value ", token, " is not a runtime value" }));
		return -1;
	}
	if (!check_name(token, line)) return -1;
	if (id < 0) {
		int hidden = value_find_in_scope(token, cur_block());
		if (hidden >= 0 && blocks[values[hidden].block].kind == 2) {
			viol(line, "SCOPE", cat({
				"value ", token, " is not visible outside its cascade"
			}));
		} else {
			viol(line, "STRUCT", cat({ "unknown value ", token }));
		}
	}
	return id;
}

fn int parse_destination(String token, int line, ScalarType scalar_type) {
	if (token.len > 0 && token[0] == '%') return parse_removed_register(line);
	if (!check_name(token, line)) return -1;
	return value_define(token, cur_block(), scalar_type, line);
}

fn int parse_constant_value(String token, ScalarType scalar_type, bool typed, int line) {
    if (value_find(token, cur_block()) >= 0) return parse_value(token, line);
    Immediate immediate;
    int parsed = parse_immediate_operand(token, scalar_type, typed, line, &immediate);
    if (parsed == 0) return parse_value(token, line);
    if (parsed < 0) return -1;
    int id = value_new(ValueKind.CONSTANT, scalar_type, cur_block(), token);
    if (id < 0) {
        viol(line, "STRUCT", "too many values");
        return -1;
    }
    values[id].immediate = immediate;
    values[id].line = line;
    return id;
}

fn bool typed_immediate_error(String text, ScalarType type, int line) {
	TypeDesc* desc = scalar_type_desc(type);
	assert(desc != null);
	viol(line, "STRUCT", cat({
		"immediate out of ", desc.source_name, " range: ", text
	}));
	return false;
}

fn ulong typed_max_bits(ScalarType type) {
	TypeDesc* desc = scalar_type_desc(type);
	assert(desc != null && desc.bit_width > 0 && desc.bit_width <= 64);
	if (desc.bit_width == 64) return ulong::max;
	return (1UL << desc.bit_width) - 1;
}

fn bool parse_typed_hex(
	String text,
	String magnitude,
	Immediate* immediate,
	ScalarType type,
	int line
) {
	ulong? parsed = magnitude.to_ulong();
	if (catch parsed) return typed_immediate_error(text, type, line);
	if (parsed > typed_max_bits(type)) return typed_immediate_error(text, type, line);
	*immediate = {
		.bits = parsed,
		.literal_kind = LiteralKind.HEX_BITS,
		.has_negative_sign = false
	};
	return true;
}

fn bool parse_typed_decimal(
	String text,
	Immediate* immediate,
	ScalarType type,
	int line
) {
	TypeDesc* desc = scalar_type_desc(type);
	assert(desc != null && desc.bit_width > 0 && desc.bit_width <= 64);
	if (desc.bit_width == 64) {
		if (desc.signedness != Signedness.UNSIGNED || text[0] == '-') {
			return typed_immediate_error(text, type, line);
		}
		ulong? parsed = text.to_ulong();
		if (catch parsed) return typed_immediate_error(text, type, line);
		*immediate = { .bits = parsed, .literal_kind = LiteralKind.DECIMAL };
		return true;
	}
	long? parsed = text.to_long();
	if (catch parsed) return typed_immediate_error(text, type, line);
	long value = parsed;
	if (desc.signedness == Signedness.SIGNED) {
		long minimum = -(1L << (desc.bit_width - 1));
		long maximum = (1L << (desc.bit_width - 1)) - 1;
		if (value < minimum || value > maximum) return typed_immediate_error(text, type, line);
	} else if (desc.signedness == Signedness.UNSIGNED) {
		if (text[0] == '-' || value < 0 || (ulong)value > typed_max_bits(type)) {
			return typed_immediate_error(text, type, line);
		}
	} else {
		unreachable("typed decimal requires signed or unsigned integer");
	}
	*immediate = {
		.bits = immediate_bits_from_i64(value) & typed_max_bits(type),
		.literal_kind = LiteralKind.DECIMAL,
		.has_negative_sign = text[0] == '-'
	};
	return true;
}

fn bool parse_float_immediate(
	String text,
	Immediate* immediate,
	ScalarType type,
	int line
) {
	usz expected_len = type == ScalarType.F32 ? 10 : 18;
	bool prefix = text.len >= 2 && (text.starts_with("0x") || text.starts_with("0X"));
	if (text.len != expected_len || !prefix) return typed_immediate_error(text, type, line);
	return parse_typed_hex(text, text, immediate, type, line);
}

fn bool parse_typed_immediate(String text, ScalarType type, int line, Immediate* immediate) {
	if (type == ScalarType.F32 || type == ScalarType.F64) {
		return parse_float_immediate(text, immediate, type, line);
	}
	if (type == ScalarType.I64) return parse_i64(text, line, immediate);
	if (text.len == 0) return typed_immediate_error(text, type, line);
	bool negative = text[0] == '-';
	String magnitude = negative ? text[1..] : text;
	bool hex = magnitude.starts_with("0x") || magnitude.starts_with("0X");
	if (hex && negative) return typed_immediate_error(text, type, line);
	if (hex) return parse_typed_hex(text, magnitude, immediate, type, line);
	return parse_typed_decimal(text, immediate, type, line);
}
