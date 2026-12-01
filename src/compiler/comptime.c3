module rez3asm;

const int COMPTIME_DEPTH_MAX = 64;

struct ComptimeNumber {
    ScalarType type;
    Immediate immediate;
}

struct ComptimeParser {
    String text;
    usz pos;
    int line;
    int depth;
    ScalarType declaration_type;
}

fn bool comptime_integer_type(ScalarType type) {
    TypeDesc* desc = scalar_type_desc(type);
    return desc != null && desc.kind == TypeKind.INTEGER;
}

fn bool comptime_error(ComptimeParser* parser, String message) {
    viol(parser.line, "STRUCT", message);
    return false;
}

fn void comptime_space(ComptimeParser* parser) {
    while (parser.pos < parser.text.len) {
        char c = parser.text[parser.pos];
        if (c != ' ' && c != '\t' && c != '\r' && c != '\n') return;
        parser.pos++;
    }
}

fn bool comptime_take(ComptimeParser* parser, String token) {
    comptime_space(parser);
    if (!parser.text[parser.pos..].starts_with(token)) return false;
    parser.pos += token.len;
    return true;
}

fn bool comptime_require(ComptimeParser* parser, String token) {
    if (comptime_take(parser, token)) return true;
    return comptime_error(parser, "invalid comptime expression");
}

fn bool comptime_expect_type(ComptimeParser* parser, ScalarType want, ScalarType got) {
    if (want == got) return true;
    TypeDesc* wanted = scalar_type_desc(want);
    TypeDesc* actual = scalar_type_desc(got);
    assert(wanted != null && actual != null);
    viol(parser.line, "STRUCT", cat({
        "comptime type mismatch: want ", wanted.source_name, ", got ", actual.source_name
    }));
    return false;
}

fn Immediate comptime_make(ScalarType type, ulong bits) {
    Immediate result = immediate_from_i64(0);
    result.bits = bits & typed_max_bits(type);
    TypeDesc* desc = scalar_type_desc(type);
    if (desc.signedness == Signedness.SIGNED &&
            (result.bits & (1UL << (desc.bit_width - 1))) != 0) {
        result.has_negative_sign = true;
    }
    return result;
}

fn long comptime_signed(ScalarType type, Immediate value) {
    TypeDesc* desc = scalar_type_desc(type);
    assert(desc != null && desc.signedness == Signedness.SIGNED);
    ulong mask = typed_max_bits(type);
    ulong bits = value.bits & mask;
    if (desc.bit_width < 64 && (bits & (1UL << (desc.bit_width - 1))) != 0) {
        bits |= ~mask;
    }
    return immediate_i64({ .bits = bits });
}

fn Immediate comptime_convert(ScalarType from, ScalarType to, Immediate value) {
    ulong bits = value.bits & typed_max_bits(from);
    TypeDesc* source = scalar_type_desc(from);
    TypeDesc* destination = scalar_type_desc(to);
    if (source.signedness == Signedness.SIGNED &&
            destination.bit_width > source.bit_width) {
        bits = immediate_bits_from_i64(comptime_signed(from, value));
    }
    return comptime_make(to, bits);
}

fn ulong comptime_wrap_signed(ScalarType type, int128 value) {
    TypeDesc* desc = scalar_type_desc(type);
    int128 modulus = (int128)1 << desc.bit_width;
    int128 remainder = value % modulus;
    if (remainder < 0) remainder += modulus;
    return (ulong)remainder;
}

fn int128 comptime_signed_math(AluOp op, long left, long right) {
    switch (op) {
        case AluOp.ADD: case AluOp.CADD: return (int128)left + (int128)right;
        case AluOp.SUB: case AluOp.CSUB: return (int128)left - (int128)right;
        case AluOp.MUL: case AluOp.CMUL: return (int128)left * (int128)right;
        default: unreachable("expected comptime arithmetic");
    }
}

fn uint128 comptime_unsigned_math(AluOp op, ulong left, ulong right) {
    switch (op) {
        case AluOp.ADD: case AluOp.CADD: return (uint128)left + (uint128)right;
        case AluOp.SUB: case AluOp.CSUB: return (uint128)left - (uint128)right;
        case AluOp.MUL: case AluOp.CMUL: return (uint128)left * (uint128)right;
        default: unreachable("expected comptime arithmetic");
    }
}

fn bool comptime_checked_signed(ComptimeParser* parser, ScalarType type, int128 value) {
    TypeDesc* desc = scalar_type_desc(type);
    int128 minimum = -((int128)1 << (desc.bit_width - 1));
    int128 maximum = ((int128)1 << (desc.bit_width - 1)) - 1;
    if (value >= minimum && value <= maximum) return true;
    return comptime_error(parser, "comptime arithmetic overflow");
}

fn bool comptime_checked_unsigned(ComptimeParser* parser, ScalarType type, uint128 value) {
    if (value <= typed_max_bits(type)) return true;
    return comptime_error(parser, "comptime arithmetic overflow");
}

fn bool comptime_arithmetic(ComptimeParser* parser, AluOp op,
        ComptimeNumber left, ComptimeNumber right, ComptimeNumber* result) {
    ScalarType type = left.type;
    if (op == AluOp.AND || op == AluOp.OR || op == AluOp.XOR) {
        ulong bits = left.immediate.bits;
        if (op == AluOp.AND) bits &= right.immediate.bits;
        if (op == AluOp.OR) bits |= right.immediate.bits;
        if (op == AluOp.XOR) bits ^= right.immediate.bits;
        *result = { .type = type, .immediate = comptime_make(type, bits) };
        return true;
    }
    bool checked = op == AluOp.CADD || op == AluOp.CSUB || op == AluOp.CMUL;
    TypeDesc* desc = scalar_type_desc(type);
    if (desc.signedness == Signedness.SIGNED) {
        long a = comptime_signed(type, left.immediate);
        long b = comptime_signed(type, right.immediate);
        int128 value = comptime_signed_math(op, a, b);
        if (checked && !comptime_checked_signed(parser, type, value)) return false;
        *result = { .type = type, .immediate = comptime_make(type,
            comptime_wrap_signed(type, value)) };
        return true;
    }
    ulong a = left.immediate.bits & typed_max_bits(type);
    ulong b = right.immediate.bits & typed_max_bits(type);
    uint128 value = comptime_unsigned_math(op, a, b);
    if (checked && !comptime_checked_unsigned(parser, type, value)) return false;
    *result = { .type = type, .immediate = comptime_make(type, (ulong)value) };
    return true;
}

fn bool comptime_divide(ComptimeParser* parser, AluOp op,
        ComptimeNumber left, ComptimeNumber right, ComptimeNumber* result) {
    ScalarType type = left.type;
    TypeDesc* desc = scalar_type_desc(type);
    ulong bits;
    if (desc.signedness == Signedness.SIGNED) {
        long a = comptime_signed(type, left.immediate);
        long b = comptime_signed(type, right.immediate);
        long minimum = desc.bit_width == 64
            ? -9223372036854775807 - 1 : -(1L << (desc.bit_width - 1));
        if (b == 0 || a == minimum && b == -1) {
            return comptime_error(parser, "invalid comptime division");
        }
        int128 value = op == AluOp.DIV ? (int128)a / b : (int128)a % b;
        bits = comptime_wrap_signed(type, value);
    } else {
        ulong a = left.immediate.bits & typed_max_bits(type);
        ulong b = right.immediate.bits & typed_max_bits(type);
        if (b == 0) return comptime_error(parser, "invalid comptime division");
        uint128 value = op == AluOp.DIV ? (uint128)a / b : (uint128)a % b;
        bits = (ulong)value;
    }
    *result = { .type = type, .immediate = comptime_make(type, bits) };
    return true;
}

fn bool comptime_shift(ComptimeParser* parser, AluOp op,
        ComptimeNumber left, ComptimeNumber right, ComptimeNumber* result) {
    ScalarType type = left.type;
    TypeDesc* desc = scalar_type_desc(type);
    long count = immediate_i64(right.immediate);
    if (count < 0 || count >= desc.bit_width ||
            op == AluOp.SHR && desc.signedness != Signedness.SIGNED) {
        return comptime_error(parser, "invalid comptime shift");
    }
    uint amount = (uint)count;
    ulong bits = left.immediate.bits & typed_max_bits(type);
    if (op == AluOp.SHL) bits <<= amount;
    if (op == AluOp.USHR) bits >>= amount;
    if (op == AluOp.SHR && amount > 0) {
        ulong shifted = bits >> amount;
        if ((bits & (1UL << (desc.bit_width - 1))) != 0) {
            shifted |= ~0UL << (desc.bit_width - amount);
        }
        bits = shifted;
    }
    *result = { .type = type, .immediate = comptime_make(type, bits) };
    return true;
}

fn bool comptime_compare(ComptimeParser* parser, String op,
        ComptimeNumber left, ComptimeNumber right, ComptimeNumber* result) {
    ScalarType type = left.type;
    TypeDesc* desc = scalar_type_desc(type);
    bool value = false;
    if (desc.signedness == Signedness.SIGNED) {
        long a = comptime_signed(type, left.immediate);
        long b = comptime_signed(type, right.immediate);
        if (op == "<") value = a < b;
        if (op == "<=") value = a <= b;
        if (op == ">") value = a > b;
        if (op == ">=") value = a >= b;
    } else {
        ulong a = left.immediate.bits & typed_max_bits(type);
        ulong b = right.immediate.bits & typed_max_bits(type);
        if (op == "<") value = a < b;
        if (op == "<=") value = a <= b;
        if (op == ">") value = a > b;
        if (op == ">=") value = a >= b;
    }
    if (op == "==") value = left.immediate.bits == right.immediate.bits;
    if (op == "!=") value = left.immediate.bits != right.immediate.bits;
    *result = { .type = ScalarType.I64, .immediate = immediate_from_i64(value ? 1 : 0) };
    return true;
}

fn String comptime_token(ComptimeParser* parser) {
    comptime_space(parser);
    usz start = parser.pos;
    if (parser.pos < parser.text.len && parser.text[parser.pos] == '-') parser.pos++;
    while (parser.pos < parser.text.len) {
        char c = parser.text[parser.pos];
        bool letter = c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z';
        bool digit = c >= '0' && c <= '9';
        if (!letter && !digit && c != '_') break;
        parser.pos++;
    }
    return parser.text[start..parser.pos - 1];
}

fn bool comptime_parse_conversion(ComptimeParser* parser, ComptimeNumber* result) {
    parser.pos += 3;
    sz? close = parser.text[parser.pos..].index_of_char('>');
    if (catch close) return comptime_error(parser, "invalid comptime conversion");
    String type_name = parser.text[parser.pos..parser.pos + (usz)close - 1];
    parser.pos += (usz)close + 1;
    ScalarType target = find_scalar_type(type_name) ?? ScalarType.NONE;
    if (!comptime_integer_type(target)) {
        return comptime_error(parser, cat({ "unsupported comptime type ", type_name }));
    }
    if (!comptime_require(parser, "(")) return false;
    if (!comptime_parse_expression(parser, result)) return false;
    if (!comptime_require(parser, ")")) return false;
    result.immediate = comptime_convert(result.type, target, result.immediate);
    result.type = target;
    return true;
}

fn bool comptime_parse_primary(ComptimeParser* parser, ComptimeNumber* result) {
    comptime_space(parser);
    if (comptime_take(parser, "(")) {
        if (!comptime_parse_expression(parser, result)) return false;
        return comptime_require(parser, ")");
    }
    if (parser.text[parser.pos..].starts_with("as<")) {
        return comptime_parse_conversion(parser, result);
    }
    String token = comptime_token(parser);
    if (token.len == 0) return comptime_error(parser, "invalid comptime expression");
    if (is_int(token)) {
        result.type = parser.declaration_type;
        return parse_typed_immediate(token, result.type, parser.line, &result.immediate);
    }
    int id = value_find(token, cur_block());
    if (id < 0) return comptime_error(parser, cat({ "unknown comptime value ", token }));
    if (values[id].kind != ValueKind.CONSTANT) {
        return comptime_error(parser, cat({ "comptime runtime reference ", token }));
    }
    *result = { .type = values[id].scalar_type, .immediate = values[id].immediate };
    return true;
}

fn bool comptime_parse_unary(ComptimeParser* parser, ComptimeNumber* result) {
    comptime_space(parser);
    bool negative_literal = parser.pos + 1 < parser.text.len &&
        parser.text[parser.pos] == '-' &&
        parser.text[parser.pos + 1] >= '0' && parser.text[parser.pos + 1] <= '9';
    if (negative_literal) return comptime_parse_primary(parser, result);
    String op;
    if (comptime_take(parser, "+")) op = "+";
    if (op.len == 0 && comptime_take(parser, "-")) op = "-";
    if (op.len == 0 && comptime_take(parser, "~")) op = "~";
    if (op.len == 0) return comptime_parse_primary(parser, result);
    if (parser.depth >= COMPTIME_DEPTH_MAX) {
        return comptime_error(parser, "comptime expression nesting too deep");
    }
    parser.depth++;
    bool valid = comptime_parse_unary(parser, result);
    parser.depth--;
    if (!valid || op == "+") return valid;
    if (op == "~") {
        result.immediate = comptime_make(result.type, ~result.immediate.bits);
        return true;
    }
    ComptimeNumber zero = { .type = result.type,
        .immediate = comptime_make(result.type, 0) };
    return comptime_arithmetic(parser, AluOp.SUB, zero, *result, result);
}

fn bool comptime_parse_mul(ComptimeParser* parser, ComptimeNumber* result) {
    if (!comptime_parse_unary(parser, result)) return false;
    while (true) {
        AluOp op = AluOp.NONE;
        if (comptime_take(parser, "c*")) op = AluOp.CMUL;
        if (op == AluOp.NONE && comptime_take(parser, "*")) op = AluOp.MUL;
        if (op == AluOp.NONE && comptime_take(parser, "/")) op = AluOp.DIV;
        if (op == AluOp.NONE && comptime_take(parser, "%")) op = AluOp.MOD;
        if (op == AluOp.NONE) return true;
        ComptimeNumber right;
        if (!comptime_parse_unary(parser, &right)) return false;
        if (!comptime_expect_type(parser, result.type, right.type)) return false;
        bool valid = op == AluOp.DIV || op == AluOp.MOD
            ? comptime_divide(parser, op, *result, right, result)
            : comptime_arithmetic(parser, op, *result, right, result);
        if (!valid) return false;
    }
}

fn bool comptime_parse_add(ComptimeParser* parser, ComptimeNumber* result) {
    if (!comptime_parse_mul(parser, result)) return false;
    while (true) {
        AluOp op = AluOp.NONE;
        if (comptime_take(parser, "c+")) op = AluOp.CADD;
        if (op == AluOp.NONE && comptime_take(parser, "c-")) op = AluOp.CSUB;
        if (op == AluOp.NONE && comptime_take(parser, "+")) op = AluOp.ADD;
        if (op == AluOp.NONE && comptime_take(parser, "-")) op = AluOp.SUB;
        if (op == AluOp.NONE) return true;
        ComptimeNumber right;
        if (!comptime_parse_mul(parser, &right)) return false;
        if (!comptime_expect_type(parser, result.type, right.type)) return false;
        if (!comptime_arithmetic(parser, op, *result, right, result)) return false;
    }
}

fn bool comptime_parse_shift(ComptimeParser* parser, ComptimeNumber* result) {
    if (!comptime_parse_add(parser, result)) return false;
    while (true) {
        AluOp op = AluOp.NONE;
        if (comptime_take(parser, "<<")) op = AluOp.SHL;
        if (op == AluOp.NONE && comptime_take(parser, ">>>")) op = AluOp.USHR;
        if (op == AluOp.NONE && comptime_take(parser, ">>")) op = AluOp.SHR;
        if (op == AluOp.NONE) return true;
        ComptimeNumber right;
        if (!comptime_parse_add(parser, &right)) return false;
        if (!comptime_expect_type(parser, ScalarType.I64, right.type)) return false;
        if (!comptime_shift(parser, op, *result, right, result)) return false;
    }
}

fn bool comptime_parse_and(ComptimeParser* parser, ComptimeNumber* result) {
    if (!comptime_parse_shift(parser, result)) return false;
    while (comptime_take(parser, "&")) {
        ComptimeNumber right;
        if (!comptime_parse_shift(parser, &right)) return false;
        if (!comptime_expect_type(parser, result.type, right.type)) return false;
        if (!comptime_arithmetic(parser, AluOp.AND, *result, right, result)) return false;
    }
    return true;
}

fn bool comptime_parse_xor(ComptimeParser* parser, ComptimeNumber* result) {
    if (!comptime_parse_and(parser, result)) return false;
    while (comptime_take(parser, "^")) {
        ComptimeNumber right;
        if (!comptime_parse_and(parser, &right)) return false;
        if (!comptime_expect_type(parser, result.type, right.type)) return false;
        if (!comptime_arithmetic(parser, AluOp.XOR, *result, right, result)) return false;
    }
    return true;
}

fn bool comptime_parse_or(ComptimeParser* parser, ComptimeNumber* result) {
    if (!comptime_parse_xor(parser, result)) return false;
    while (comptime_take(parser, "|")) {
        ComptimeNumber right;
        if (!comptime_parse_xor(parser, &right)) return false;
        if (!comptime_expect_type(parser, result.type, right.type)) return false;
        if (!comptime_arithmetic(parser, AluOp.OR, *result, right, result)) return false;
    }
    return true;
}

fn bool comptime_parse_expression(ComptimeParser* parser, ComptimeNumber* result) {
    if (parser.depth >= COMPTIME_DEPTH_MAX) {
        return comptime_error(parser, "comptime expression nesting too deep");
    }
    parser.depth++;
    if (!comptime_parse_or(parser, result)) {
        parser.depth--;
        return false;
    }
    String op;
    if (comptime_take(parser, "==")) op = "==";
    if (op.len == 0 && comptime_take(parser, "!=")) op = "!=";
    if (op.len == 0 && comptime_take(parser, "<=")) op = "<=";
    if (op.len == 0 && comptime_take(parser, ">=")) op = ">=";
    if (op.len == 0 && comptime_take(parser, "<")) op = "<";
    if (op.len == 0 && comptime_take(parser, ">")) op = ">";
    if (op.len > 0) {
        ComptimeNumber right;
        if (!comptime_parse_or(parser, &right)) {
            parser.depth--;
            return false;
        }
        if (!comptime_expect_type(parser, result.type, right.type) ||
                !comptime_compare(parser, op, *result, right, result)) {
            parser.depth--;
            return false;
        }
    }
    parser.depth--;
    return true;
}

fn bool comptime_eval(ScalarType target, String expression, int line, Immediate* result) {
    TypeDesc* target_desc = scalar_type_desc(target);
    if (target_desc == null) {
        viol(line, "STRUCT", "unsupported comptime type");
        return false;
    }
    if (target_desc.kind != TypeKind.INTEGER) {
        viol(line, "STRUCT", cat({ "unsupported comptime type ", target_desc.source_name }));
        return false;
    }
    ComptimeParser parser = { .text = expression, .line = line, .declaration_type = target };
    ComptimeNumber value;
    if (!comptime_parse_expression(&parser, &value)) return false;
    comptime_space(&parser);
    if (parser.pos != expression.len) return comptime_error(&parser, "invalid comptime expression");
    if (!comptime_expect_type(&parser, target, value.type)) return false;
    *result = value.immediate;
    return true;
}

fn bool comptime_name(String name) {
    return is_name(name) || is_layout_name(name);
}

fn bool comptime_define(String declaration, int line) {
    sz? equal = declaration.index_of_char('=');
    if (catch equal) {
        viol(line, "STRUCT", "malformed comptime declaration");
        return false;
    }
    String binding = declaration[:equal].trim();
    String expression = declaration[equal + 1..].trim();
    sz? colon = binding.index_of_char(':');
    if (catch colon) {
        viol(line, "STRUCT", "malformed comptime declaration");
        return false;
    }
    if (colon > 0 && (binding[colon - 1] == ' ' || binding[colon - 1] == '\t' ||
            binding[colon - 1] == '\r' || binding[colon - 1] == '\n')) {
        viol(line, "STRUCT", "malformed comptime declaration");
        return false;
    }
    String name = binding[:colon].trim();
    String type_name = binding[colon + 1..].trim();
    if (!comptime_name(name)) {
        viol(line, "STRUCT", cat({ "bad comptime name ", name }));
        return false;
    }
    ScalarType target = find_scalar_type(type_name) ?? ScalarType.NONE;
    if (!comptime_integer_type(target)) {
        viol(line, "STRUCT", cat({ "unsupported comptime type ", type_name }));
        return false;
    }
    int existing = value_find_in_scope(name, cur_block());
    if (existing >= 0) {
        value_duplicate(name, values[existing].line, line);
        return false;
    }
    Immediate result;
    if (!comptime_eval(target, expression, line, &result)) return false;
    int id = value_new(ValueKind.CONSTANT, target, cur_block(), name);
    if (id < 0) {
        viol(line, "STRUCT", "too many values");
        return false;
    }
    values[id].immediate = result;
    values[id].line = line;
    values[id].next_name = value_names.get(name) ?? -1;
    value_names.set(name, id);
    return true;
}
