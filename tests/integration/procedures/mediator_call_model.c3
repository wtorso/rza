module rza_tests;

const int MED_MODEL_NODE_MAX = 24;
const int MED_MODEL_CALL_MAX = 6;
const int MED_MODEL_PARAM_MAX = 4;

enum MedModelAlias : char { MAY_ALIAS, MUST_ALIAS, NO_ALIAS }

struct MedModelRegion {
    uint128 start;
    uint128 end;
    bool known;
}

struct MedModelNode {
    int root;
    int parent;
    bool concrete;
    MedModelRegion region;
    uint128 view_offset;
    uint128 view_length;
    uint128 stride;
    bool view_known;
}

struct MedModelCall {
    int callee;
    int count;
    int[MED_MODEL_PARAM_MAX] formals;
    int[MED_MODEL_PARAM_MAX] actuals;
}

struct MedModelWorld {
    MedModelNode[MED_MODEL_NODE_MAX] nodes;
    MedModelCall[MED_MODEL_CALL_MAX] calls;
}

struct MedModelResolved {
    int root;
    bool concrete;
    MedModelRegion region;
    bool valid;
}

fn void mediator_model_reset(MedModelWorld* world) {
    *world = {};
    for (int i = 0; i < MED_MODEL_NODE_MAX; i++) {
        world.nodes[i].root = -1;
        world.nodes[i].parent = -1;
    }
    for (int i = 0; i < MED_MODEL_CALL_MAX; i++) world.calls[i].callee = -1;
}

fn void mediator_model_root(MedModelWorld* world, int index, int root, bool concrete,
        uint128 start, uint128 end, bool known) {
    world.nodes[index] = {
        .root = root, .parent = -1, .concrete = concrete,
        .region = { .start = start, .end = end, .known = known }, .stride = 1,
    };
}

fn void mediator_model_view(MedModelWorld* world, int index, int parent,
        uint128 offset, uint128 length, uint128 stride, bool known) {
    world.nodes[index] = {
        .root = world.nodes[parent].root, .parent = parent,
        .concrete = world.nodes[parent].concrete, .view_offset = offset,
        .view_length = length, .stride = stride, .view_known = known,
    };
}

fn void mediator_model_pair_call(MedModelWorld* world, int call, int callee,
        int left_actual, int right_actual) {
    world.calls[call] = { .callee = callee, .count = 2 };
    world.calls[call].formals[0] = 1;
    world.calls[call].formals[1] = 2;
    world.calls[call].actuals[0] = left_actual;
    world.calls[call].actuals[1] = right_actual;
}

fn bool mediator_model_add(uint128 left, uint128 right, uint128* result) {
    uint128 maximum = ~((uint128)0);
    if (right > maximum - left) return false;
    *result = left + right;
    return true;
}

fn bool mediator_model_mul(uint128 left, uint128 right, uint128* result) {
    if (left == 0 || right == 0) {
        *result = 0;
        return true;
    }
    uint128 maximum = ~((uint128)0);
    if (left > maximum / right) return false;
    *result = left * right;
    return true;
}

fn MedModelRegion mediator_model_subregion(MedModelNode node, MedModelRegion parent) {
    if (!parent.known || !node.view_known) return {};
    uint128 offset, length, start, end;
    if (!mediator_model_mul(node.view_offset, node.stride, &offset) ||
            !mediator_model_mul(node.view_length, node.stride, &length) ||
            !mediator_model_add(parent.start, offset, &start) ||
            !mediator_model_add(start, length, &end)) return {};
    if (start > parent.end || end > parent.end) return {};
    return { .start = start, .end = end, .known = true };
}

fn int mediator_model_formal_position(MedModelCall call, int root) {
    if (call.callee < 0 || call.count < 0 || call.count > MED_MODEL_PARAM_MAX) return -1;
    for (int i = 0; i < call.count; i++) {
        if (call.formals[i] == root) return i;
    }
    return -1;
}

fn MedModelResolved mediator_model_resolve(MedModelWorld* world, int call, int index) {
    if (call < -1 || call >= MED_MODEL_CALL_MAX ||
            index < 0 || index >= MED_MODEL_NODE_MAX) return {};
    MedModelNode node = world.nodes[index];
    if (node.parent >= 0) {
        MedModelResolved parent = mediator_model_resolve(world, call, node.parent);
        if (!parent.valid) return {};
        parent.region = mediator_model_subregion(node, parent.region);
        return parent;
    }
    if (node.root < 0) return {};
    if (node.concrete) {
        return { .root = node.root, .concrete = true, .region = node.region, .valid = true };
    }
    if (call < 0) {
        return { .root = node.root, .region = {}, .valid = call == -1 };
    }
    if (call >= MED_MODEL_CALL_MAX) return {};
    int position = mediator_model_formal_position(world.calls[call], node.root);
    if (position < 0) return {};
    return mediator_model_resolve(world, -1, world.calls[call].actuals[position]);
}

fn MedModelAlias mediator_model_alias(MedModelWorld* world, int call, int left, int right) {
    MedModelResolved a = mediator_model_resolve(world, call, left);
    MedModelResolved b = mediator_model_resolve(world, call, right);
    if (!a.valid || !b.valid) return MedModelAlias.MAY_ALIAS;
    if (a.concrete && b.concrete && a.root != b.root) return MedModelAlias.NO_ALIAS;
    if (a.concrete != b.concrete || a.root != b.root) return MedModelAlias.MAY_ALIAS;
    if (!a.region.known || !b.region.known) return MedModelAlias.MAY_ALIAS;
    if (a.region.start == a.region.end || b.region.start == b.region.end) {
        return MedModelAlias.MAY_ALIAS;
    }
    if (a.region.start == b.region.start && a.region.end == b.region.end) {
        return MedModelAlias.MUST_ALIAS;
    }
    if (a.region.end <= b.region.start || b.region.end <= a.region.start) {
        return MedModelAlias.NO_ALIAS;
    }
    return MedModelAlias.MAY_ALIAS;
}

fn bool mediator_model_expect(MedModelWorld* world, int call, int left, int right,
        MedModelAlias want, String message) {
    return expect(mediator_model_alias(world, call, left, right) == want, message);
}

fn void mediator_model_region_fixture(MedModelWorld* world) {
    mediator_model_root(world, 0, 10, true, 0, 64, true);
    mediator_model_root(world, 1, 11, true, 0, 64, true);
    mediator_model_root(world, 2, 10, true, 0, 64, true);
    mediator_model_root(world, 3, 10, true, 32, 64, true);
    mediator_model_root(world, 4, 10, true, 0, 32, true);
    mediator_model_root(world, 5, 10, true, 24, 48, true);
    mediator_model_root(world, 6, 10, true, 8, 16, true);
    mediator_model_root(world, 7, 10, true, 16, 16, true);
    mediator_model_root(world, 8, 10, true, 16, 16, true);
    mediator_model_root(world, 9, 11, true, 16, 16, true);
    mediator_model_root(world, 10, 10, true, 0, 0, false);
    mediator_model_view(world, 11, 0, 0, 4, 8, true);
    mediator_model_view(world, 12, 11, 1, 1, 8, true);
    mediator_model_view(world, 13, 0, 4, 4, 8, true);
    mediator_model_view(world, 14, 0, 0, 4, 8, true);
    uint128 maximum = ~((uint128)0);
    mediator_model_root(world, 15, 10, true, maximum - 7, maximum, true);
    mediator_model_view(world, 16, 15, 8, 1, 1, true);
    mediator_model_root(world, 17, 10, true, 0, maximum, true);
    mediator_model_view(world, 18, 17, maximum, 1, 2, true);
}

fn bool mediator_model_region_answers(MedModelWorld* world) {
    bool ok = mediator_model_expect(world, -1, 0, 1, MedModelAlias.NO_ALIAS,
        "different concrete roots do not alias");
    ok = mediator_model_expect(world, -1, 0, 0, MedModelAlias.MUST_ALIAS,
        "same concrete path must alias") && ok;
    ok = mediator_model_expect(world, -1, 0, 2, MedModelAlias.MUST_ALIAS,
        "identical non-empty regions must alias") && ok;
    ok = mediator_model_expect(world, -1, 3, 4, MedModelAlias.NO_ALIAS,
        "disjoint non-empty regions do not alias") && ok;
    ok = mediator_model_expect(world, -1, 4, 5, MedModelAlias.MAY_ALIAS,
        "partial overlap is may alias") && ok;
    ok = mediator_model_expect(world, -1, 4, 6, MedModelAlias.MAY_ALIAS,
        "subset is may alias") && ok;
    ok = mediator_model_expect(world, -1, 7, 8, MedModelAlias.MAY_ALIAS,
        "equal empty regions prove no non-empty access") && ok;
    ok = mediator_model_expect(world, -1, 7, 9, MedModelAlias.NO_ALIAS,
        "empty views of different roots retain root identity") && ok;
    ok = mediator_model_expect(world, -1, 0, 10, MedModelAlias.MAY_ALIAS,
        "dynamic region is may alias") && ok;
    ok = mediator_model_expect(world, -1, 11, 13, MedModelAlias.NO_ALIAS,
        "typed views use byte strides") && ok;
    ok = mediator_model_expect(world, -1, 11, 14, MedModelAlias.MUST_ALIAS,
        "identical typed views must alias") && ok;
    ok = mediator_model_expect(world, -1, 4, 12, MedModelAlias.MAY_ALIAS,
        "nested view subset is may alias") && ok;
    ok = mediator_model_expect(world, -1, 15, 16, MedModelAlias.MAY_ALIAS,
        "region addition overflow falls back to may alias") && ok;
    return mediator_model_expect(world, -1, 17, 18, MedModelAlias.MAY_ALIAS,
        "region multiplication overflow falls back to may alias") && ok;
}

fn void mediator_model_call_fixture(MedModelWorld* world) {
    mediator_model_root(world, 19, 1, false, 0, 0, false);
    mediator_model_root(world, 20, 2, false, 0, 0, false);
    mediator_model_view(world, 21, 19, 0, 1, 1, true);
    mediator_model_view(world, 22, 20, 0, 1, 1, true);
    mediator_model_root(world, 23, 3, false, 0, 0, false);
    mediator_model_pair_call(world, 0, 7, 0, 0);
    mediator_model_pair_call(world, 1, 7, 0, 1);
    mediator_model_pair_call(world, 2, 7, 4, 3);
    mediator_model_pair_call(world, 3, 7, 23, 23);
    mediator_model_pair_call(world, 4, 7, 23, 19);
    world.calls[5] = { .callee = 8, .count = 1 };
    world.calls[5].formals[0] = 9;
    world.calls[5].actuals[0] = 0;
}

fn bool mediator_model_call_answers(MedModelWorld* world) {
    bool ok = mediator_model_expect(world, -1, 19, 20, MedModelAlias.MAY_ALIAS,
        "generic formals are may alias");
    ok = mediator_model_expect(world, -1, 19, 0, MedModelAlias.MAY_ALIAS,
        "generic formal and global are may alias") && ok;
    ok = mediator_model_expect(world, -1, 21, 22, MedModelAlias.MAY_ALIAS,
        "generic formal-derived views are may alias") && ok;
    ok = mediator_model_expect(world, 0, 19, 20, MedModelAlias.MUST_ALIAS,
        "pair(a,a) must alias only at its call") && ok;
    ok = mediator_model_expect(world, 1, 19, 20, MedModelAlias.NO_ALIAS,
        "pair(a,b) does not alias at its call") && ok;
    ok = mediator_model_expect(world, 0, 21, 22, MedModelAlias.MUST_ALIAS,
        "formal views compose at pair(a,a)") && ok;
    ok = mediator_model_expect(world, 2, 21, 22, MedModelAlias.NO_ALIAS,
        "formal views compose through disjoint actuals") && ok;
    ok = mediator_model_expect(world, 3, 19, 20, MedModelAlias.MAY_ALIAS,
        "forwarded caller formal remains symbolic after one substitution") && ok;
    ok = mediator_model_expect(world, 4, 19, 20, MedModelAlias.MAY_ALIAS,
        "distinct symbolic forwarding roots remain may alias") && ok;
    ok = mediator_model_expect(world, 5, 19, 20, MedModelAlias.MAY_ALIAS,
        "wrong callee context has no formal substitution") && ok;
    return mediator_model_expect(world, -2, 0, 1, MedModelAlias.MAY_ALIAS,
        "invalid call context is may alias") && ok;
}

fn int mediator_model_known_answers() {
    MedModelWorld world;
    mediator_model_reset(&world);
    mediator_model_region_fixture(&world);
    mediator_model_call_fixture(&world);
    bool regions_ok = mediator_model_region_answers(&world);
    bool calls_ok = mediator_model_call_answers(&world);
    return regions_ok && calls_ok ? 0 : 1;
}
