module rez3asm;

const int COPTIME_DEPTH_MAX = 64;

struct CoptimeNumber {
    ScalarType type;
    Immediate immediate;
}

struct CoptimeParser {
    String text;
    usz pos;
    int line;
    int depth;
    ScalarType declaration_type;
}

fn bool coptime_integer_type(ScalarType type) {
    TypeDesc* desc = scalar_type_desc(type);
    return desc != null && desc.kind == TypeKind.INTEGER;
}

fn bool coptime_error(CoptimeParser* parser, String message) {
    viol(parser.line, "STRUCT", message);
    return false;
}

fn void coptime_space(CoptimeParser* parser) {
    while (parser.pos < parser.text.len) {
        char c = parser.text[parser.pos];
        if (c != ' ' && c != '\t' && c != '\r' && c != '\n') return;
        parser.pos++;
    }
}

fn bool coptime_take(CoptimeParser* parser, String token) {
    coptime_space(parser);
    if (!parser.text[parser.pos..].starts_with(token)) return false;
    parser.pos += token.len;
    return true;
}

fn bool coptime_require(CoptimeParser* parser, String token) {
    if (coptime_take(parser, token)) return true;
    return coptime_error(parser, "invalid coptime expression");
}

fn bool coptime_expect_type(CoptimeParser* parser, ScalarType want, ScalarType got) {
    if (want == got) return true;
    TypeDesc* wanted = scalar_type_desc(want);
    TypeDesc* actual = scalar_type_desc(got);
    assert(wanted != null && actual != null);
    viol(parser.line, "STRUCT", cat({
        "coptime type mismatch: want ", wanted.source_name, ", got ", actual.source_name
    }));
    return false;
}

fn Immediate coptime_make(ScalarType type, ulong bits) {
    Immediate result = immediate_from_i64(0);
    result.bits = bits & typed_max_bits(type);
    TypeDesc* desc = scalar_type_desc(type);
    if (desc.signedness == Signedness.SIGNED &&
            (result.bits & (1UL << (desc.bit_width - 1))) != 0) {
        result.has_negative_sign = true;
    }
    return result;
}

fn long coptime_signed(ScalarType type, Immediate value) {
    TypeDesc* desc = scalar_type_desc(type);
    assert(desc != null && desc.signedness == Signedness.SIGNED);
    ulong mask = typed_max_bits(type);
    ulong bits = value.bits & mask;
    if (desc.bit_width < 64 && (bits & (1UL << (desc.bit_width - 1))) != 0) {
        bits |= ~mask;
    }
    return immediate_i64({ .bits = bits });
}

fn Immediate coptime_convert(ScalarType from, ScalarType to, Immediate value) {
    ulong bits = value.bits & typed_max_bits(from);
    TypeDesc* source = scalar_type_desc(from);
    TypeDesc* destination = scalar_type_desc(to);
    if (source.signedness == Signedness.SIGNED &&
            destination.bit_width > source.bit_width) {
        bits = immediate_bits_from_i64(coptime_signed(from, value));
    }
    return coptime_make(to, bits);
}

fn ulong coptime_wrap_signed(ScalarType type, int128 value) {
    TypeDesc* desc = scalar_type_desc(type);
    int128 modulus = (int128)1 << desc.bit_width;
    int128 remainder = value % modulus;
    if (remainder < 0) remainder += modulus;
    return (ulong)remainder;
}

fn int128 coptime_signed_math(AluOp op, long left, long right) {
    switch (op) {
        case AluOp.ADD: case AluOp.CADD: return (int128)left + (int128)right;
        case AluOp.SUB: case AluOp.CSUB: return (int128)left - (int128)right;
        case AluOp.MUL: case AluOp.CMUL: return (int128)left * (int128)right;
        default: unreachable("expected coptime arithmetic");
    }
}

fn uint128 coptime_unsigned_math(AluOp op, ulong left, ulong right) {
    switch (op) {
        case AluOp.ADD: case AluOp.CADD: return (uint128)left + (uint128)right;
        case AluOp.SUB: case AluOp.CSUB: return (uint128)left - (uint128)right;
        case AluOp.MUL: case AluOp.CMUL: return (uint128)left * (uint128)right;
        default: unreachable("expected coptime arithmetic");
    }
}

fn bool coptime_checked_signed(CoptimeParser* parser, ScalarType type, int128 value) {
    TypeDesc* desc = scalar_type_desc(type);
    int128 minimum = -((int128)1 << (desc.bit_width - 1));
    int128 maximum = ((int128)1 << (desc.bit_width - 1)) - 1;
    if (value >= minimum && value <= maximum) return true;
    return coptime_error(parser, "coptime arithmetic overflow");
}

fn bool coptime_checked_unsigned(CoptimeParser* parser, ScalarType type, uint128 value) {
    if (value <= typed_max_bits(type)) return true;
    return coptime_error(parser, "coptime arithmetic overflow");
}

fn bool coptime_arithmetic(CoptimeParser* parser, AluOp op,
        CoptimeNumber left, CoptimeNumber right, CoptimeNumber* result) {
    ScalarType type = left.type;
    if (op == AluOp.AND || op == AluOp.OR || op == AluOp.XOR) {
        ulong bits = left.immediate.bits;
        if (op == AluOp.AND) bits &= right.immediate.bits;
        if (op == AluOp.OR) bits |= right.immediate.bits;
        if (op == AluOp.XOR) bits ^= right.immediate.bits;
        *result = { .type = type, .immediate = coptime_make(type, bits) };
        return true;
    }
    bool checked = op == AluOp.CADD || op == AluOp.CSUB || op == AluOp.CMUL;
    TypeDesc* desc = scalar_type_desc(type);
    if (desc.signedness == Signedness.SIGNED) {
        long a = coptime_signed(type, left.immediate);
        long b = coptime_signed(type, right.immediate);
        int128 value = coptime_signed_math(op, a, b);
        if (checked && !coptime_checked_signed(parser, type, value)) return false;
        *result = { .type = type, .immediate = coptime_make(type,
            coptime_wrap_signed(type, value)) };
        return true;
    }
    ulong a = left.immediate.bits & typed_max_bits(type);
    ulong b = right.immediate.bits & typed_max_bits(type);
    uint128 value = coptime_unsigned_math(op, a, b);
    if (checked && !coptime_checked_unsigned(parser, type, value)) return false;
    *result = { .type = type, .immediate = coptime_make(type, (ulong)value) };
    return true;
}

fn bool coptime_divide(CoptimeParser* parser, AluOp op,
        CoptimeNumber left, CoptimeNumber right, CoptimeNumber* result) {
    ScalarType type = left.type;
    TypeDesc* desc = scalar_type_desc(type);
    ulong bits;
    if (desc.signedness == Signedness.SIGNED) {
        long a = coptime_signed(type, left.immediate);
        long b = coptime_signed(type, right.immediate);
        long minimum = desc.bit_width == 64
            ? -9223372036854775807 - 1 : -(1L << (desc.bit_width - 1));
        if (b == 0 || a == minimum && b == -1) {
            return coptime_error(parser, "invalid coptime division");
        }
        int128 value = op == AluOp.DIV ? (int128)a / b : (int128)a % b;
        bits = coptime_wrap_signed(type, value);
    } else {
        ulong a = left.immediate.bits & typed_max_bits(type);
        ulong b = right.immediate.bits & typed_max_bits(type);
        if (b == 0) return coptime_error(parser, "invalid coptime division");
        uint128 value = op == AluOp.DIV ? (uint128)a / b : (uint128)a % b;
        bits = (ulong)value;
    }
    *result = { .type = type, .immediate = coptime_make(type, bits) };
    return true;
}

fn bool coptime_shift(CoptimeParser* parser, AluOp op,
        CoptimeNumber left, CoptimeNumber right, CoptimeNumber* result) {
    ScalarType type = left.type;
    TypeDesc* desc = scalar_type_desc(type);
    long count = immediate_i64(right.immediate);
    if (count < 0 || count >= desc.bit_width ||
            op == AluOp.SHR && desc.signedness != Signedness.SIGNED) {
        return coptime_error(parser, "invalid coptime shift");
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
    *result = { .type = type, .immediate = coptime_make(type, bits) };
    return true;
}

fn bool coptime_compare(CoptimeParser* parser, String op,
        CoptimeNumber left, CoptimeNumber right, CoptimeNumber* result) {
    ScalarType type = left.type;
    TypeDesc* desc = scalar_type_desc(type);
    bool value = false;
    if (desc.signedness == Signedness.SIGNED) {
        long a = coptime_signed(type, left.immediate);
        long b = coptime_signed(type, right.immediate);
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

fn String coptime_token(CoptimeParser* parser) {
    coptime_space(parser);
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

fn bool coptime_parse_conversion(CoptimeParser* parser, CoptimeNumber* result) {
    parser.pos += 3;
    sz? close = parser.text[parser.pos..].index_of_char('>');
    if (catch close) return coptime_error(parser, "invalid coptime conversion");
    String type_name = parser.text[parser.pos..parser.pos + (usz)close - 1];
    parser.pos += (usz)close + 1;
    ScalarType target = find_scalar_type(type_name) ?? ScalarType.NONE;
    if (!coptime_integer_type(target)) {
        return coptime_error(parser, cat({ "unsupported coptime type ", type_name }));
    }
    if (!coptime_require(parser, "(")) return false;
    if (!coptime_parse_expression(parser, result)) return false;
    if (!coptime_require(parser, ")")) return false;
    result.immediate = coptime_convert(result.type, target, result.immediate);
    result.type = target;
    return true;
}

fn bool coptime_parse_primary(CoptimeParser* parser, CoptimeNumber* result) {
    coptime_space(parser);
    if (coptime_take(parser, "(")) {
        if (!coptime_parse_expression(parser, result)) return false;
        return coptime_require(parser, ")");
    }
    if (parser.text[parser.pos..].starts_with("as<")) {
        return coptime_parse_conversion(parser, result);
    }
    String token = coptime_token(parser);
    if (token.len == 0) return coptime_error(parser, "invalid coptime expression");
    if (is_int(token)) {
        result.type = parser.declaration_type;
        return parse_typed_immediate(token, result.type, parser.line, &result.immediate);
    }
    int id = value_find(token, cur_block());
    if (id < 0) return coptime_error(parser, cat({ "unknown coptime value ", token }));
    if (values[id].kind != ValueKind.CONSTANT) {
        return coptime_error(parser, cat({ "coptime runtime reference ", token }));
    }
    *result = { .type = values[id].scalar_type, .immediate = values[id].immediate };
    return true;
}

fn bool coptime_parse_unary(CoptimeParser* parser, CoptimeNumber* result) {
    coptime_space(parser);
    bool negative_literal = parser.pos + 1 < parser.text.len &&
        parser.text[parser.pos] == '-' &&
        parser.text[parser.pos + 1] >= '0' && parser.text[parser.pos + 1] <= '9';
    if (negative_literal) return coptime_parse_primary(parser, result);
    String op;
    if (coptime_take(parser, "+")) op = "+";
    if (op.len == 0 && coptime_take(parser, "-")) op = "-";
    if (op.len == 0 && coptime_take(parser, "~")) op = "~";
    if (op.len == 0) return coptime_parse_primary(parser, result);
    if (parser.depth >= COPTIME_DEPTH_MAX) {
        return coptime_error(parser, "coptime expression nesting too deep");
    }
    parser.depth++;
    bool valid = coptime_parse_unary(parser, result);
    parser.depth--;
    if (!valid || op == "+") return valid;
    if (op == "~") {
        result.immediate = coptime_make(result.type, ~result.immediate.bits);
        return true;
    }
    CoptimeNumber zero = { .type = result.type,
        .immediate = coptime_make(result.type, 0) };
    return coptime_arithmetic(parser, AluOp.SUB, zero, *result, result);
}

fn bool coptime_parse_mul(CoptimeParser* parser, CoptimeNumber* result) {
    if (!coptime_parse_unary(parser, result)) return false;
    while (true) {
        AluOp op = AluOp.NONE;
        if (coptime_take(parser, "c*")) op = AluOp.CMUL;
        if (op == AluOp.NONE && coptime_take(parser, "*")) op = AluOp.MUL;
        if (op == AluOp.NONE && coptime_take(parser, "/")) op = AluOp.DIV;
        if (op == AluOp.NONE && coptime_take(parser, "%")) op = AluOp.MOD;
        if (op == AluOp.NONE) return true;
        CoptimeNumber right;
        if (!coptime_parse_unary(parser, &right)) return false;
        if (!coptime_expect_type(parser, result.type, right.type)) return false;
        bool valid = op == AluOp.DIV || op == AluOp.MOD
            ? coptime_divide(parser, op, *result, right, result)
            : coptime_arithmetic(parser, op, *result, right, result);
        if (!valid) return false;
    }
}

fn bool coptime_parse_add(CoptimeParser* parser, CoptimeNumber* result) {
    if (!coptime_parse_mul(parser, result)) return false;
    while (true) {
        AluOp op = AluOp.NONE;
        if (coptime_take(parser, "c+")) op = AluOp.CADD;
        if (op == AluOp.NONE && coptime_take(parser, "c-")) op = AluOp.CSUB;
        if (op == AluOp.NONE && coptime_take(parser, "+")) op = AluOp.ADD;
        if (op == AluOp.NONE && coptime_take(parser, "-")) op = AluOp.SUB;
        if (op == AluOp.NONE) return true;
        CoptimeNumber right;
        if (!coptime_parse_mul(parser, &right)) return false;
        if (!coptime_expect_type(parser, result.type, right.type)) return false;
        if (!coptime_arithmetic(parser, op, *result, right, result)) return false;
    }
}

fn bool coptime_parse_shift(CoptimeParser* parser, CoptimeNumber* result) {
    if (!coptime_parse_add(parser, result)) return false;
    while (true) {
        AluOp op = AluOp.NONE;
        if (coptime_take(parser, "<<")) op = AluOp.SHL;
        if (op == AluOp.NONE && coptime_take(parser, ">>>")) op = AluOp.USHR;
        if (op == AluOp.NONE && coptime_take(parser, ">>")) op = AluOp.SHR;
        if (op == AluOp.NONE) return true;
        CoptimeNumber right;
        if (!coptime_parse_add(parser, &right)) return false;
        if (!coptime_expect_type(parser, ScalarType.I64, right.type)) return false;
        if (!coptime_shift(parser, op, *result, right, result)) return false;
    }
}

fn bool coptime_parse_and(CoptimeParser* parser, CoptimeNumber* result) {
    if (!coptime_parse_shift(parser, result)) return false;
    while (coptime_take(parser, "&")) {
        CoptimeNumber right;
        if (!coptime_parse_shift(parser, &right)) return false;
        if (!coptime_expect_type(parser, result.type, right.type)) return false;
        if (!coptime_arithmetic(parser, AluOp.AND, *result, right, result)) return false;
    }
    return true;
}

fn bool coptime_parse_xor(CoptimeParser* parser, CoptimeNumber* result) {
    if (!coptime_parse_and(parser, result)) return false;
    while (coptime_take(parser, "^")) {
        CoptimeNumber right;
        if (!coptime_parse_and(parser, &right)) return false;
        if (!coptime_expect_type(parser, result.type, right.type)) return false;
        if (!coptime_arithmetic(parser, AluOp.XOR, *result, right, result)) return false;
    }
    return true;
}

fn bool coptime_parse_or(CoptimeParser* parser, CoptimeNumber* result) {
    if (!coptime_parse_xor(parser, result)) return false;
    while (coptime_take(parser, "|")) {
        CoptimeNumber right;
        if (!coptime_parse_xor(parser, &right)) return false;
        if (!coptime_expect_type(parser, result.type, right.type)) return false;
        if (!coptime_arithmetic(parser, AluOp.OR, *result, right, result)) return false;
    }
    return true;
}

fn bool coptime_parse_expression(CoptimeParser* parser, CoptimeNumber* result) {
    if (parser.depth >= COPTIME_DEPTH_MAX) {
        return coptime_error(parser, "coptime expression nesting too deep");
    }
    parser.depth++;
    if (!coptime_parse_or(parser, result)) {
        parser.depth--;
        return false;
    }
    String op;
    if (coptime_take(parser, "==")) op = "==";
    if (op.len == 0 && coptime_take(parser, "!=")) op = "!=";
    if (op.len == 0 && coptime_take(parser, "<=")) op = "<=";
    if (op.len == 0 && coptime_take(parser, ">=")) op = ">=";
    if (op.len == 0 && coptime_take(parser, "<")) op = "<";
    if (op.len == 0 && coptime_take(parser, ">")) op = ">";
    if (op.len > 0) {
        CoptimeNumber right;
        if (!coptime_parse_or(parser, &right)) {
            parser.depth--;
            return false;
        }
        if (!coptime_expect_type(parser, result.type, right.type) ||
                !coptime_compare(parser, op, *result, right, result)) {
            parser.depth--;
            return false;
        }
    }
    parser.depth--;
    return true;
}

fn bool coptime_eval(ScalarType target, String expression, int line, Immediate* result) {
    TypeDesc* target_desc = scalar_type_desc(target);
    if (target_desc == null) {
        viol(line, "STRUCT", "unsupported coptime type");
        return false;
    }
    if (target_desc.kind != TypeKind.INTEGER) {
        viol(line, "STRUCT", cat({ "unsupported coptime type ", target_desc.source_name }));
        return false;
    }
    CoptimeParser parser = { .text = expression, .line = line, .declaration_type = target };
    CoptimeNumber value;
    if (!coptime_parse_expression(&parser, &value)) return false;
    coptime_space(&parser);
    if (parser.pos != expression.len) return coptime_error(&parser, "invalid coptime expression");
    if (!coptime_expect_type(&parser, target, value.type)) return false;
    *result = value.immediate;
    return true;
}

fn bool coptime_name(String name) {
    return is_name(name) || is_layout_name(name);
}

fn bool coptime_define(String declaration, int line) {
    sz? equal = declaration.index_of_char('=');
    if (catch equal) {
        viol(line, "STRUCT", "malformed coptime declaration");
        return false;
    }
    String binding = declaration[:equal].trim();
    String expression = declaration[equal + 1..].trim();
    sz? colon = binding.index_of_char(':');
    if (catch colon) {
        viol(line, "STRUCT", "malformed coptime declaration");
        return false;
    }
    if (colon > 0 && (binding[colon - 1] == ' ' || binding[colon - 1] == '\t' ||
            binding[colon - 1] == '\r' || binding[colon - 1] == '\n')) {
        viol(line, "STRUCT", "malformed coptime declaration");
        return false;
    }
    String name = binding[:colon].trim();
    String type_name = binding[colon + 1..].trim();
    if (!coptime_name(name)) {
        viol(line, "STRUCT", cat({ "bad coptime name ", name }));
        return false;
    }
    ScalarType target = find_scalar_type(type_name) ?? ScalarType.NONE;
    if (!coptime_integer_type(target)) {
        viol(line, "STRUCT", cat({ "unsupported coptime type ", type_name }));
        return false;
    }
    int existing = value_find_in_scope(name, cur_block());
    if (existing >= 0) {
        value_duplicate(name, values[existing].line, line);
        return false;
    }
    Immediate result;
    if (!coptime_eval(target, expression, line, &result)) return false;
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
