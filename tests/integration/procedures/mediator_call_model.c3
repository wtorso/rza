module rza_tests;

import std::core::dstring;
import std::io;

const int MED_MODEL_NODE_MAX = 24;
const int MED_MODEL_CALL_MAX = 6;
const int MED_MODEL_PARAM_MAX = 4;

enum MedModelAlias : char { MAY_ALIAS, MUST_ALIAS, NO_ALIAS }

enum MedModelDirectCase : char {
    NONE,
    RING,
    ORDERED_ALIAS,
    DEAD_FORMALS,
    SHORT_ACCESS,
    EMPTY_ACCESS,
    SHORT_VIEW,
    EMPTY_VIEW,
    DEAD_BEFORE_BOUNDS,
    PARTIAL_WRITE,
    SYNC_DEAD_ENTRY,
    SYNC_FIRST_DEAD,
    SYNC_ALIAS,
    ASYNC_FORWARD,
    ASYNC_VIEW,
    ASYNC_ENQUEUE_DEAD,
    ASYNC_EXECUTION_DEAD,
    ASYNC_STALE,
    ASYNC_FIFO,
    ASYNC_CANCEL,
}

const int MED_MODEL_ASYNC_MAX = 4;

enum MedModelAsyncResult : char { SUCCESS, ABORTED, FAILED }

struct MedModelAsyncSnapshot {
    int source;
    uint generation;
    bool alive;
}

struct MedModelAsyncTask {
    int cascade;
    int input;
    MedModelAsyncSnapshot snapshot;
    long effect;
    bool fails;
}

struct MedModelAsyncMachine {
    MedModelAsyncTask[MED_MODEL_ASYNC_MAX] tasks;
    int head;
    int count;
    uint out_generation;
    long[MED_MODEL_ASYNC_MAX] trace;
    int trace_count;
    long completed;
    bool cancelled;
}

struct MedModelExpectation {
    bool valid;
    int status;
    String output;
    String error;
    bool body_entered;
    bool out_published;
}

struct MedModelRing {
    long read_pos;
    long count;
    long[2] values;
}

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
    MedModelDirectCase direct_case;
    int direct_line;
    String direct_name;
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

fn bool mediator_model_expect_alias(MedModelWorld* world, int call, int left, int right,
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
    bool ok = mediator_model_expect_alias(world, -1, 0, 1, MedModelAlias.NO_ALIAS,
        "different concrete roots do not alias");
    ok = mediator_model_expect_alias(world, -1, 0, 0, MedModelAlias.MUST_ALIAS,
        "same concrete path must alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 0, 2, MedModelAlias.MUST_ALIAS,
        "identical non-empty regions must alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 3, 4, MedModelAlias.NO_ALIAS,
        "disjoint non-empty regions do not alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 4, 5, MedModelAlias.MAY_ALIAS,
        "partial overlap is may alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 4, 6, MedModelAlias.MAY_ALIAS,
        "subset is may alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 7, 8, MedModelAlias.MAY_ALIAS,
        "equal empty regions prove no non-empty access") && ok;
    ok = mediator_model_expect_alias(world, -1, 7, 9, MedModelAlias.NO_ALIAS,
        "empty views of different roots retain root identity") && ok;
    ok = mediator_model_expect_alias(world, -1, 0, 10, MedModelAlias.MAY_ALIAS,
        "dynamic region is may alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 11, 13, MedModelAlias.NO_ALIAS,
        "typed views use byte strides") && ok;
    ok = mediator_model_expect_alias(world, -1, 11, 14, MedModelAlias.MUST_ALIAS,
        "identical typed views must alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 4, 12, MedModelAlias.MAY_ALIAS,
        "nested view subset is may alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 15, 16, MedModelAlias.MAY_ALIAS,
        "region addition overflow falls back to may alias") && ok;
    return mediator_model_expect_alias(world, -1, 17, 18, MedModelAlias.MAY_ALIAS,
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
    bool ok = mediator_model_expect_alias(world, -1, 19, 20, MedModelAlias.MAY_ALIAS,
        "generic formals are may alias");
    ok = mediator_model_expect_alias(world, -1, 19, 0, MedModelAlias.MAY_ALIAS,
        "generic formal and global are may alias") && ok;
    ok = mediator_model_expect_alias(world, -1, 21, 22, MedModelAlias.MAY_ALIAS,
        "generic formal-derived views are may alias") && ok;
    ok = mediator_model_expect_alias(world, 0, 19, 20, MedModelAlias.MUST_ALIAS,
        "pair(a,a) must alias only at its call") && ok;
    ok = mediator_model_expect_alias(world, 1, 19, 20, MedModelAlias.NO_ALIAS,
        "pair(a,b) does not alias at its call") && ok;
    ok = mediator_model_expect_alias(world, 0, 21, 22, MedModelAlias.MUST_ALIAS,
        "formal views compose at pair(a,a)") && ok;
    ok = mediator_model_expect_alias(world, 2, 21, 22, MedModelAlias.NO_ALIAS,
        "formal views compose through disjoint actuals") && ok;
    ok = mediator_model_expect_alias(world, 3, 19, 20, MedModelAlias.MAY_ALIAS,
        "forwarded caller formal remains symbolic after one substitution") && ok;
    ok = mediator_model_expect_alias(world, 4, 19, 20, MedModelAlias.MAY_ALIAS,
        "distinct symbolic forwarding roots remain may alias") && ok;
    ok = mediator_model_expect_alias(world, 5, 19, 20, MedModelAlias.MAY_ALIAS,
        "wrong callee context has no formal substitution") && ok;
    return mediator_model_expect_alias(world, -2, 0, 1, MedModelAlias.MAY_ALIAS,
        "invalid call context is may alias") && ok;
}

fn void mediator_model_direct_fixture(MedModelWorld* world, MedModelDirectCase kind,
        int line, String name) {
    mediator_model_reset(world);
    world.direct_case = kind;
    world.direct_line = line;
    world.direct_name = name;
}

fn void mediator_model_print(MedModelExpectation* expected, DString* output, long value) {
    if (output.len() > 0) output.append_string("\n");
    output.appendf("%d", value);
    expected.output = output.str_view();
}

fn long mediator_model_ring_push(MedModelRing* ring, long value) {
    if (ring.count == 2) return -1;
    long write_index = (ring.read_pos + ring.count) % 2;
    ring.values[write_index] = value;
    ring.count++;
    return ring.count;
}

fn long mediator_model_ring_pop(MedModelRing* ring) {
    if (ring.count == 0) return -1;
    long value = ring.values[ring.read_pos];
    ring.read_pos = (ring.read_pos + 1) % 2;
    ring.count--;
    return value;
}

fn MedModelExpectation mediator_model_ring_expect() {
    MedModelExpectation expected = { .valid = true };
    DString output = dstring::temp();
    MedModelRing a;
    MedModelRing b;
    (void)mediator_model_ring_push(&a, 10);
    mediator_model_print(&expected, &output, mediator_model_ring_push(&a, 20));
    mediator_model_print(&expected, &output, mediator_model_ring_push(&b, 70));
    mediator_model_print(&expected, &output, mediator_model_ring_pop(&a));
    long peeked = 100 + a.values[a.read_pos] + 1;
    mediator_model_print(&expected, &output, peeked);
    (void)mediator_model_ring_push(&a, 30);
    mediator_model_print(&expected, &output, mediator_model_ring_pop(&a));
    mediator_model_print(&expected, &output, mediator_model_ring_pop(&a));
    mediator_model_print(&expected, &output, mediator_model_ring_pop(&b));
    mediator_model_print(&expected, &output, mediator_model_ring_pop(&a));
    mediator_model_print(&expected, &output, a.count);
    mediator_model_print(&expected, &output, b.count);
    return expected;
}

fn MedModelExpectation mediator_model_ordered_expect() {
    MedModelExpectation expected = { .valid = true };
    DString output = dstring::temp();
    long[2] cells;
    long* left = &cells[0];
    long* right = left;
    *left = 1;
    *right = 2;
    long first = *left;
    *left = 3;
    long second = *right;
    mediator_model_print(&expected, &output, first + second);
    mediator_model_print(&expected, &output, cells[0]);
    cells[1] = 73;
    mediator_model_print(&expected, &output, cells[1]);
    mediator_model_print(&expected, &output, cells[1]);
    return expected;
}

fn MedModelExpectation mediator_model_access_expect(MedModelWorld* world,
        bool alive, int size, int offset, int width) {
    String reason = "out of bounds";
    if (!alive) {
        reason = "dead mediator";
    } else if (offset > size || width > size - offset) {
        reason = "out of bounds";
    } else {
        return { .valid = true };
    }
    MedModelExpectation expected = { .valid = true, .status = 1 };
    expected.error = string::tformat("FAULT line %d: %s %s",
        world.direct_line, reason, world.direct_name);
    return expected;
}

fn MedModelExpectation mediator_model_view_expect(MedModelWorld* world,
        int size, int length) {
    int elements = size / 8;
    if (size % 8 == 0 && length <= elements) return { .valid = true };
    MedModelExpectation expected = { .valid = true, .status = 1 };
    expected.error = string::tformat("FAULT line %d: invalid view %s",
        world.direct_line, world.direct_name);
    return expected;
}

fn MedModelExpectation mediator_model_partial_expect(MedModelWorld* world) {
    MedModelExpectation expected = { .valid = true, .status = 1 };
    DString output = dstring::temp();
    long caller_cell = 91;
    mediator_model_print(&expected, &output, caller_cell);
    expected.error = string::tformat("FAULT line %d: out of bounds %s",
        world.direct_line, world.direct_name);
    return expected;
}

fn bool mediator_model_sync_enter(MedModelExpectation* expected, int line,
        String cascade, String[2] names, bool[2] alive) {
    for (int i = 0; i < 2; i++) {
        if (alive[i]) continue;
        expected.error = string::tformat("ABORT line %d: cascade %s: dead mediator %s",
            line, cascade, names[i]);
        return false;
    }
    expected.body_entered = true;
    expected.out_published = true;
    return true;
}

fn MedModelExpectation mediator_model_sync_dead_expect(MedModelWorld* world) {
    MedModelExpectation expected = { .valid = true };
    DString output = dstring::temp();
    long caller_cell = 91;
    mediator_model_print(&expected, &output, caller_cell);
    String[2] names = { "output_m", "input_m" };
    bool[2] alive = { true, false };
    if (mediator_model_sync_enter(&expected, world.direct_line, "blocked", names, alive)) {
        caller_cell = 7;
        mediator_model_print(&expected, &output, caller_cell);
    }
    output.append_string(expected.out_published ? "\nALIVE" : "\nDEAD");
    expected.output = output.str_view();
    mediator_model_print(&expected, &output, caller_cell);
    return expected;
}

fn MedModelExpectation mediator_model_sync_first_expect(MedModelWorld* world) {
    MedModelExpectation expected = { .valid = true };
    String[2] names = { "first_m", "second_m" };
    bool[2] alive = { false, false };
    (void)mediator_model_sync_enter(&expected, world.direct_line, "ordered", names, alive);
    return expected;
}

fn MedModelExpectation mediator_model_sync_alias_expect(MedModelWorld* world) {
    MedModelExpectation expected = { .valid = true };
    DString output = dstring::temp();
    String[2] names = { "left_m", "right_m" };
    bool[2] alive = { true, true };
    if (!mediator_model_sync_enter(&expected, world.direct_line, "alias", names, alive)) {
        return expected;
    }
    long cell = 1;
    cell = 2;
    long first = cell;
    cell = 3;
    long second = cell;
    mediator_model_print(&expected, &output, first + second);
    mediator_model_print(&expected, &output, cell);
    output.append_string(expected.out_published ? "\nALIVE" : "\nDEAD");
    expected.output = output.str_view();
    return expected;
}

fn void mediator_model_async_reset(MedModelAsyncMachine* machine) {
    *machine = { .out_generation = 1 };
}

fn bool mediator_model_async_live(MedModelAsyncMachine* machine,
        MedModelAsyncSnapshot snapshot) {
    if (!snapshot.alive) return false;
    return snapshot.source != 1 || snapshot.generation == machine.out_generation;
}

fn MedModelAsyncResult mediator_model_async_enqueue(MedModelAsyncMachine* machine,
        int cascade, int input, MedModelAsyncSnapshot snapshot, long effect, bool fails) {
    if (!mediator_model_async_live(machine, snapshot)) return MedModelAsyncResult.ABORTED;
    if (machine.count < 0 || machine.count >= MED_MODEL_ASYNC_MAX) {
        return MedModelAsyncResult.FAILED;
    }
    int index = (machine.head + machine.count) % MED_MODEL_ASYNC_MAX;
    machine.tasks[index] = {
        .cascade = cascade, .input = input, .snapshot = snapshot,
        .effect = effect, .fails = fails,
    };
    machine.count++;
    return MedModelAsyncResult.SUCCESS;
}

fn MedModelAsyncResult mediator_model_async_execute(MedModelAsyncMachine* machine,
        MedModelAsyncTask task) {
    if (!mediator_model_async_live(machine, task.snapshot)) return MedModelAsyncResult.ABORTED;
    if (task.fails) {
        machine.head = 0;
        machine.count = 0;
        machine.cancelled = true;
        return MedModelAsyncResult.FAILED;
    }
    machine.trace[machine.trace_count++] = task.effect;
    machine.completed++;
    return MedModelAsyncResult.SUCCESS;
}

fn MedModelAsyncResult mediator_model_async_drain(MedModelAsyncMachine* machine) {
    while (machine.count > 0) {
        MedModelAsyncTask task = machine.tasks[machine.head];
        machine.tasks[machine.head] = {};
        machine.head = (machine.head + 1) % MED_MODEL_ASYNC_MAX;
        machine.count--;
        if (mediator_model_async_execute(machine, task) == MedModelAsyncResult.FAILED) {
            return MedModelAsyncResult.FAILED;
        }
    }
    machine.head = 0;
    return MedModelAsyncResult.SUCCESS;
}

fn MedModelExpectation mediator_model_async_forward_expect() {
    MedModelExpectation expected = { .valid = true, .body_entered = true,
        .out_published = true };
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    long cell = 7;
    long total = cell + cell;
    MedModelAsyncSnapshot snapshot = { .source = 0, .alive = true };
    MedModelAsyncResult enqueued = mediator_model_async_enqueue(&machine,
        0, 0, snapshot, total, false);
    MedModelAsyncResult drained = mediator_model_async_drain(&machine);
    expected.valid = enqueued == MedModelAsyncResult.SUCCESS &&
        drained == MedModelAsyncResult.SUCCESS && machine.completed == 1;
    DString output = dstring::temp();
    output.append_string("DEAD");
    mediator_model_print(&expected, &output, machine.trace[0]);
    mediator_model_print(&expected, &output, machine.completed);
    return expected;
}

fn MedModelExpectation mediator_model_async_view_expect() {
    MedModelExpectation expected = { .valid = true, .body_entered = true,
        .out_published = true };
    long[2] cells = { 11, 73 };
    MedModelAsyncSnapshot snapshot = { .source = 0, .alive = true };
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    (void)mediator_model_async_enqueue(&machine, 0, 0, snapshot, cells[1], false);
    (void)mediator_model_async_drain(&machine);
    DString output = dstring::temp();
    output.append_string("DEAD");
    mediator_model_print(&expected, &output, machine.trace[0]);
    expected.output = output.str_view();
    return expected;
}

fn MedModelExpectation mediator_model_async_enqueue_dead_expect(MedModelWorld* world) {
    MedModelExpectation expected = { .valid = true };
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    MedModelAsyncSnapshot live = { .source = 0, .alive = true };
    MedModelAsyncSnapshot dead = { .source = 1, .generation = 1, .alive = false };
    (void)mediator_model_async_enqueue(&machine, 0, 0, live, 1, false);
    MedModelAsyncResult blocked = mediator_model_async_enqueue(&machine,
        1, 0, dead, 99, false);
    (void)mediator_model_async_drain(&machine);
    expected.valid = blocked == MedModelAsyncResult.ABORTED && machine.completed == 1 &&
        machine.trace_count == 1;
    expected.error = string::tformat("ABORT line %d: cascade blocked: dead mediator %s",
        world.direct_line, world.direct_name);
    DString output = dstring::temp();
    mediator_model_print(&expected, &output, 42);
    mediator_model_print(&expected, &output, machine.trace[0]);
    mediator_model_print(&expected, &output, machine.completed);
    output.append_string("\nDEAD");
    expected.output = output.str_view();
    return expected;
}

fn MedModelExpectation mediator_model_async_execution_dead_expect(MedModelWorld* world) {
    MedModelExpectation expected = { .valid = true };
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    MedModelAsyncSnapshot saved = { .source = 1, .generation = 1, .alive = true };
    (void)mediator_model_async_enqueue(&machine, 1, 0, saved, 99, false);
    machine.out_generation++;
    (void)mediator_model_async_drain(&machine);
    expected.error = string::tformat("ABORT line %d: cascade job: dead mediator %s",
        world.direct_line, world.direct_name);
    expected.output = "ALIVE\nDEAD\nDEAD";
    expected.valid = machine.completed == 0 && machine.trace_count == 0;
    return expected;
}

fn MedModelExpectation mediator_model_async_stale_expect() {
    MedModelExpectation expected = { .valid = true };
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    MedModelAsyncSnapshot saved_formal = { .source = 1, .generation = 1, .alive = true };
    MedModelAsyncSnapshot saved_view = saved_formal;
    machine.out_generation++;
    bool old_dead = !mediator_model_async_live(&machine, saved_formal) &&
        !mediator_model_async_live(&machine, saved_view);
    MedModelAsyncSnapshot current = { .source = 1,
        .generation = machine.out_generation, .alive = true };
    expected.valid = old_dead && saved_formal.generation == 1 && saved_view.generation == 1 &&
        mediator_model_async_live(&machine, current);
    expected.output = "DEAD\nDEAD\nALIVE";
    return expected;
}

fn MedModelExpectation mediator_model_async_fifo_expect() {
    MedModelExpectation expected = { .valid = true, .body_entered = true,
        .out_published = true };
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    MedModelAsyncSnapshot snapshot = { .source = 0, .alive = true };
    (void)mediator_model_async_enqueue(&machine, 0, 0, snapshot, 2, false);
    (void)mediator_model_async_enqueue(&machine, 1, 0, snapshot, 5, false);
    (void)mediator_model_async_drain(&machine);
    DString output = dstring::temp();
    mediator_model_print(&expected, &output, machine.completed);
    mediator_model_print(&expected, &output, machine.trace[0]);
    mediator_model_print(&expected, &output, machine.trace[1]);
    mediator_model_print(&expected, &output, 99);
    expected.valid = machine.trace_count == 2 && machine.completed == 2;
    return expected;
}

fn MedModelExpectation mediator_model_async_cancel_expect(MedModelWorld* world) {
    MedModelExpectation expected = { .valid = true, .status = 1 };
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    MedModelAsyncSnapshot snapshot = { .source = 0, .alive = true };
    (void)mediator_model_async_enqueue(&machine, 0, 0, snapshot, 11, false);
    (void)mediator_model_async_enqueue(&machine, 1, 0, snapshot, 0, true);
    (void)mediator_model_async_enqueue(&machine, 2, 0, snapshot, 99, false);
    MedModelAsyncResult drained = mediator_model_async_drain(&machine);
    expected.valid = drained == MedModelAsyncResult.FAILED && machine.cancelled &&
        machine.completed == 1 && machine.trace_count == 1 && machine.count == 0;
    expected.output = "42\n11";
    expected.error = string::tformat("FAULT line %d: arithmetic overflow", world.direct_line);
    return expected;
}

fn MedModelExpectation mediator_model_expect(MedModelWorld* world) {
    switch (world.direct_case) {
        case MedModelDirectCase.NONE:
            return { .status = 1, .error = "missing direct model case" };
        case MedModelDirectCase.RING:
            return mediator_model_ring_expect();
        case MedModelDirectCase.ORDERED_ALIAS:
            return mediator_model_ordered_expect();
        case MedModelDirectCase.DEAD_FORMALS:
            return { .valid = true, .output = "42\nDEAD" };
        case MedModelDirectCase.SHORT_ACCESS:
            return mediator_model_access_expect(world, true, 4, 0, 8);
        case MedModelDirectCase.EMPTY_ACCESS:
            return mediator_model_access_expect(world, true, 0, 0, 8);
        case MedModelDirectCase.SHORT_VIEW:
            return mediator_model_view_expect(world, 8, 2);
        case MedModelDirectCase.EMPTY_VIEW:
            return mediator_model_view_expect(world, 0, 1);
        case MedModelDirectCase.DEAD_BEFORE_BOUNDS:
            return mediator_model_access_expect(world, false, 0, 0, 8);
        case MedModelDirectCase.PARTIAL_WRITE:
            return mediator_model_partial_expect(world);
        case MedModelDirectCase.SYNC_DEAD_ENTRY:
            return mediator_model_sync_dead_expect(world);
        case MedModelDirectCase.SYNC_FIRST_DEAD:
            return mediator_model_sync_first_expect(world);
        case MedModelDirectCase.SYNC_ALIAS:
            return mediator_model_sync_alias_expect(world);
        case MedModelDirectCase.ASYNC_FORWARD:
            return mediator_model_async_forward_expect();
        case MedModelDirectCase.ASYNC_VIEW:
            return mediator_model_async_view_expect();
        case MedModelDirectCase.ASYNC_ENQUEUE_DEAD:
            return mediator_model_async_enqueue_dead_expect(world);
        case MedModelDirectCase.ASYNC_EXECUTION_DEAD:
            return mediator_model_async_execution_dead_expect(world);
        case MedModelDirectCase.ASYNC_STALE:
            return mediator_model_async_stale_expect();
        case MedModelDirectCase.ASYNC_FIFO:
            return mediator_model_async_fifo_expect();
        case MedModelDirectCase.ASYNC_CANCEL:
            return mediator_model_async_cancel_expect(world);
    }
}

fn bool mediator_model_async_known_answers() {
    MedModelWorld world;
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_FORWARD, 0, "");
    MedModelExpectation item = mediator_model_expect(&world);
    bool ok = expect(item.valid && item.status == 0 && item.output == "DEAD\n14\n1" &&
        item.error.len == 0 && item.body_entered && item.out_published,
        "async forwarding snapshots aliased formals and publishes once");
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_VIEW, 0, "");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.output == "DEAD\n73",
        "async view capture owns its bounded snapshot") && ok;
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_ENQUEUE_DEAD, 9, "input_m");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.output == "42\n1\n1\nDEAD" &&
        item.error == "ABORT line 9: cascade blocked: dead mediator input_m",
        "dead enqueue preserves prior work and skips the blocked task") && ok;
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_EXECUTION_DEAD, 18,
        "produced_m");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.output == "ALIVE\nDEAD\nDEAD" &&
        item.error == "ABORT line 18: cascade job: dead mediator produced_m",
        "re-enqueue makes an execution snapshot stale") && ok;
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_STALE, 0, "");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.output == "DEAD\nDEAD\nALIVE",
        "saved formal and view stay stale across later OUT publication") && ok;
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_FIFO, 0, "");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.output == "2\n2\n5\n99",
        "async completion count and writes follow FIFO") && ok;
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_CANCEL, 14, "");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.status == 1 && item.output == "42\n11" &&
        item.error == "FAULT line 14: arithmetic overflow",
        "first async fault preserves completed writes and cancels later work") && ok;
    MedModelAsyncMachine machine;
    mediator_model_async_reset(&machine);
    MedModelAsyncSnapshot source = { .source = 7, .generation = 3, .alive = true };
    (void)mediator_model_async_enqueue(&machine, 4, 2, source, 1, false);
    source.generation = 9;
    return expect(machine.tasks[0].cascade == 4 && machine.tasks[0].input == 2 &&
        machine.tasks[0].snapshot.source == 7 && machine.tasks[0].snapshot.generation == 3,
        "capture identity and snapshot storage are independent value records") && ok;
}

fn int mediator_model_known_answers() {
    MedModelWorld world;
    mediator_model_reset(&world);
    mediator_model_region_fixture(&world);
    mediator_model_call_fixture(&world);
    bool regions_ok = mediator_model_region_answers(&world);
    bool calls_ok = mediator_model_call_answers(&world);
    mediator_model_direct_fixture(&world, MedModelDirectCase.RING, 0, "");
    MedModelExpectation direct = mediator_model_expect(&world);
    bool direct_ok = expect(direct.valid && direct.status == 0 && direct.error.len == 0 &&
        direct.output == "2\n1\n10\n121\n20\n30\n70\n-1\n0\n0",
        "two independent Rings follow the direct-call model");
    mediator_model_direct_fixture(&world, MedModelDirectCase.SYNC_DEAD_ENTRY, 10, "");
    MedModelExpectation dead = mediator_model_expect(&world);
    bool sync_ok = expect(dead.valid && dead.status == 0 &&
        dead.output == "91\nDEAD\n91" &&
        dead.error == "ABORT line 10: cascade blocked: dead mediator input_m" &&
        !dead.body_entered && !dead.out_published,
        "dead sync entry preserves writes and skips body and OUT");
    mediator_model_direct_fixture(&world, MedModelDirectCase.SYNC_FIRST_DEAD, 8, "");
    MedModelExpectation first = mediator_model_expect(&world);
    sync_ok = expect(first.valid && first.status == 0 && first.output.len == 0 &&
        first.error == "ABORT line 8: cascade ordered: dead mediator first_m" &&
        !first.body_entered && !first.out_published,
        "sync entry reports the first dead input") && sync_ok;
    mediator_model_direct_fixture(&world, MedModelDirectCase.SYNC_ALIAS, 4, "");
    MedModelExpectation aliased = mediator_model_expect(&world);
    sync_ok = expect(aliased.valid && aliased.status == 0 && aliased.error.len == 0 &&
        aliased.output == "5\n3\nALIVE" && aliased.body_entered && aliased.out_published,
        "aliased sync inputs execute body accesses in source order") && sync_ok;
    bool async_ok = mediator_model_async_known_answers();
    return regions_ok && calls_ok && direct_ok && sync_ok && async_ok ? 0 : 1;
}

const int MED_FUZZ_CELL_COUNT = 2;
const int MED_FUZZ_CELL_BYTES = 32;
const int MED_FUZZ_PROC_COUNT = 3;
const int MED_FUZZ_OPERATION_COUNT = 5;

enum MedFuzzScenario : char {
    REPEATED_ACTUALS,
    SAME_FORMAL_FORWARDING,
    DIFFERENT_EXTENTS,
    EMPTY_VIEW,
    SHORT_VIEW,
    DISJOINT_RW_ALIAS,
    OVERLAPPING_RW_ALIAS,
    UNUSED_DEAD_FORMAL,
    SYNC_ABORT,
    ASYNC_FORWARDING,
    ASYNC_SNAPSHOT_STALENESS,
    PARTIAL_WRITE,
    EXACT_FIRST_FAULT,
    ASYNC_FIFO,
    ASYNC_CANCELLATION,
    SYNC_ALIAS,
}

enum MedFuzzMutation : char {
    NONE,
    VALUE_FOR_MEDIATOR,
    MEDIATOR_FOR_VALUE,
    LAYOUT_MISMATCH,
    CAPABILITY_MISMATCH,
    NONDOMINATING_VALUE,
    ARITY_FEW,
    ARITY_MANY,
    ASYNC_ROOT,
}

struct MedFuzzView {
    int cell;
    int offset;
    int length;
}

struct MedFuzzWorld {
    ulong seed;
    MedFuzzScenario scenario;
    MedFuzzMutation mutation;
    MedFuzzView[2] views;
    int[2] extents;
    bool[2] field_roots;
    bool[2] alive;
    long amount;
    long other;
    bool[3] calls;
    bool[2] view_enabled;
    bool[MED_FUZZ_OPERATION_COUNT] operations;
    int[MED_FUZZ_PROC_COUNT] params;
    int emit_line;
    int diagnostic_line;
    int definition_line;
    int fault_line;
    int abort_line;
}

struct MedFuzzCell {
    char[MED_FUZZ_CELL_BYTES] bytes;
}

struct MedFuzzExpectation {
    bool valid;
    MedFuzzMutation mutation;
    int status;
    String output;
    String error;
    MedFuzzCell[MED_FUZZ_CELL_COUNT] cells;
    int completed_writes;
}

struct MedFuzzCoverage {
    ulong valid_mask;
    ulong invalid_mask;
    int valid;
    int invalid;
}

const ulong MED_FUZZ_VALID_MASK_ALL = ((ulong)1 << 16) - 1;
const ulong MED_FUZZ_INVALID_MASK_ALL = ((ulong)1 << 9) - 2;

MedFuzzCoverage mediator_fuzz_coverage;

fn MedFuzzWorld mediator_fuzz_empty_world(ulong seed) {
    MedFuzzWorld world = {
        .seed = seed, .amount = 5 + (long)(seed % 7),
        .other = 20 + (long)(seed % 11), .extents = { 3, 2 },
        .field_roots = { true, true }, .alive = { true, true },
        .calls = { true, true, true }, .view_enabled = { true, true },
        .params = { 4, 3, 3 },
    };
    world.views[0] = { .cell = 0, .offset = 0, .length = 1 };
    world.views[1] = { .cell = 1, .offset = 0, .length = 1 };
    return world;
}

fn MedFuzzWorld mediator_fuzz_valid_world(ulong seed) {
    MedFuzzWorld world = mediator_fuzz_empty_world(seed);
    world.scenario = (MedFuzzScenario)(seed % 16);
    mediator_fuzz_configure(&world);
    return world;
}

fn MedFuzzWorld mediator_fuzz_invalid_world(ulong seed) {
    MedFuzzWorld world = mediator_fuzz_empty_world(seed);
    world.mutation = (MedFuzzMutation)(seed % 8 + 1);
    world.scenario = world.mutation == MedFuzzMutation.ASYNC_ROOT ?
        MedFuzzScenario.ASYNC_FORWARDING : MedFuzzScenario.SAME_FORMAL_FORWARDING;
    mediator_fuzz_configure(&world);
    if (world.mutation == MedFuzzMutation.ASYNC_ROOT) world.field_roots[1] = false;
    return world;
}

fn String mediator_fuzz_source(MedFuzzWorld* world) {
    DString source = dstring::temp();
    world.emit_line = 0;
    world.diagnostic_line = 0;
    world.definition_line = 0;
    world.fault_line = 0;
    world.abort_line = 0;
    mediator_fuzz_emit_declarations(world, &source);
    for (int proc = 0; proc < MED_FUZZ_PROC_COUNT; proc++) {
        mediator_fuzz_emit_procedure(world, &source, proc);
    }
    mediator_fuzz_emit_top(world, &source);
    return source.str_view();
}

fn MedFuzzExpectation mediator_fuzz_expectation(MedFuzzWorld* world) {
    assert(world.emit_line > 0);
    if (world.mutation != MedFuzzMutation.NONE) return mediator_fuzz_invalid_expect(world);
    return mediator_fuzz_execute(world);
}

fn void mediator_fuzz_configure(MedFuzzWorld* world) {
    switch (world.scenario) {
        case MedFuzzScenario.REPEATED_ACTUALS:
            world.views[1] = world.views[0];
            world.operations[0] = true;
            world.operations[1] = true;
        case MedFuzzScenario.SAME_FORMAL_FORWARDING:
            world.operations[0] = true;
            world.operations[1] = true;
        case MedFuzzScenario.DIFFERENT_EXTENTS:
            world.extents = { 4, 1 };
            world.views[0].length = 2;
            world.operations[0] = true;
            world.operations[1] = true;
        case MedFuzzScenario.EMPTY_VIEW:
            world.views[1].length = 0;
            world.operations[1] = true;
        case MedFuzzScenario.SHORT_VIEW:
            world.operations[0] = true;
            world.operations[1] = true;
            world.operations[2] = true;
        case MedFuzzScenario.DISJOINT_RW_ALIAS:
            world.views[0] = { .cell = 0, .offset = 0, .length = 1 };
            world.views[1] = { .cell = 0, .offset = 1, .length = 1 };
            world.operations[0] = true;
            world.operations[1] = true;
        case MedFuzzScenario.OVERLAPPING_RW_ALIAS:
            world.views[0] = { .cell = 0, .offset = 0, .length = 2 };
            world.views[1] = { .cell = 0, .offset = 0, .length = 1 };
            world.operations[0] = true;
            world.operations[1] = true;
        case MedFuzzScenario.UNUSED_DEAD_FORMAL:
            world.alive[1] = false;
            world.operations[0] = true;
        case MedFuzzScenario.SYNC_ABORT:
            world.alive[1] = false;
            world.operations[0] = true;
            world.operations[3] = true;
        case MedFuzzScenario.ASYNC_FORWARDING:
        case MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS:
        case MedFuzzScenario.ASYNC_FIFO:
        case MedFuzzScenario.ASYNC_CANCELLATION:
            world.operations[4] = true;
        case MedFuzzScenario.PARTIAL_WRITE:
            world.views[1].length = 0;
            world.operations[0] = true;
            world.operations[1] = true;
        case MedFuzzScenario.EXACT_FIRST_FAULT:
            world.views[1].length = 0;
            world.alive[1] = false;
            world.operations[0] = true;
            world.operations[1] = true;
        case MedFuzzScenario.SYNC_ALIAS:
            world.views[1] = world.views[0];
            world.operations[3] = true;
    }
}

fn void mediator_fuzz_line(MedFuzzWorld* world, DString* source, String text) {
    world.emit_line++;
    source.append(text);
    source.append("\n");
}

fn void mediator_fuzz_marked_line(MedFuzzWorld* world, DString* source,
        String text, int* marked) {
    *marked = world.emit_line + 1;
    mediator_fuzz_line(world, source, text);
}

fn String mediator_fuzz_actual_name(MedFuzzWorld* world, int index) {
    if (world.view_enabled[index]) return string::tformat("actual%d_m", index);
    return string::tformat("root%d_m", world.views[index].cell);
}

fn void mediator_fuzz_emit_declarations(MedFuzzWorld* world, DString* source) {
    mediator_fuzz_line(world, source, "layout Entry: value:i64");
    if (world.mutation == MedFuzzMutation.LAYOUT_MISMATCH) {
        mediator_fuzz_line(world, source, "layout Other: value:i64");
    }
    bool temporary = !world.alive[1] || !world.field_roots[1];
    if (temporary) mediator_fuzz_line(world, source, "cav auxiliary, field");
    mediator_fuzz_line(world, source,
        string::tformat("res cell0, field, Entry[%d]", world.extents[0]));
    mediator_fuzz_line(world, source, "med root0_m, cell0, field");
    String layout = world.mutation == MedFuzzMutation.LAYOUT_MISMATCH ? "Other" : "Entry";
    String home = temporary ? "auxiliary" : "field";
    mediator_fuzz_line(world, source,
        string::tformat("res cell1, %s, %s[%d]", home, layout, world.extents[1]));
    mediator_fuzz_line(world, source,
        string::tformat("med root1_m, cell1, %s", home));
    for (int i = 0; i < 2; i++) {
        if (!world.view_enabled[i]) continue;
        MedFuzzView view = world.views[i];
        mediator_fuzz_line(world, source, string::tformat(
            "view actual%d_m, root%d_m, %d, %d", i, view.cell, view.offset, view.length));
    }
}

fn String mediator_fuzz_formal(MedFuzzWorld* world, int proc, int index) {
    if (proc == 0) {
        String[4] names = {
            "med left_m:rw:Entry", "amount", "med right_m:rw:Entry", "other",
        };
        return names[index];
    }
    if (proc == 1) {
        String[3] names = { "med input_m:rw:Entry", "value", "med extra_m:rw:Entry" };
        return names[index];
    }
    if (index == 0) {
        if (world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS) {
            return "med outer_m:ro";
        }
        return world.mutation == MedFuzzMutation.CAPABILITY_MISMATCH ?
            "med outer_m:ro:Entry" : "med outer_m:rw:Entry";
    }
    String[2] names = { "value", "med second_m:rw:Entry" };
    return names[index - 1];
}

fn void mediator_fuzz_emit_signature(MedFuzzWorld* world, DString* source, int proc) {
    DString line = dstring::temp(string::tformat("proc p%d(", proc));
    for (int i = 0; i < world.params[proc]; i++) {
        if (i > 0) line.append(", ");
        line.append(mediator_fuzz_formal(world, proc, i));
    }
    line.append("):");
    mediator_fuzz_line(world, source, line.str_view());
}

fn String mediator_fuzz_call_text(MedFuzzWorld* world, int target, String[] args,
        bool top, int count) {
    DString line = dstring::temp(string::tformat("%scall p%d(", top ? "" : "    ", target));
    for (int i = 0; i < count; i++) {
        if (i > 0) line.append(", ");
        line.append(args[i]);
    }
    line.append(")");
    return line.str_view();
}

fn bool mediator_fuzz_forward_same(MedFuzzWorld* world) {
    return world.scenario == MedFuzzScenario.SAME_FORMAL_FORWARDING;
}

fn void mediator_fuzz_emit_sync(MedFuzzWorld* world, DString* source) {
    mediator_fuzz_marked_line(world, source,
        "    casc sync_case: left_m,right_m -> sync_out[field]", &world.abort_line);
    if (world.scenario == MedFuzzScenario.SYNC_ALIAS) {
        mediator_fuzz_line(world, source, "        mov one, 1");
        mediator_fuzz_line(world, source, "        store [left_m + 0].value, one");
        mediator_fuzz_line(world, source, "        mov two, 2");
        mediator_fuzz_line(world, source, "        store [right_m + 0].value, two");
        mediator_fuzz_line(world, source, "        load first, [left_m + 0].value");
        mediator_fuzz_line(world, source, "        mov three, 3");
        mediator_fuzz_line(world, source, "        store [left_m + 0].value, three");
        mediator_fuzz_line(world, source, "        load second, [right_m + 0].value");
        mediator_fuzz_line(world, source, "        add total, first, second");
        mediator_fuzz_line(world, source, "        print total");
    } else {
        mediator_fuzz_line(world, source, "        mov hidden, 7");
        mediator_fuzz_line(world, source, "        store [left_m + 0].value, hidden");
        mediator_fuzz_line(world, source, "        print hidden");
    }
    mediator_fuzz_line(world, source, "    endc");
}

fn void mediator_fuzz_emit_async_forward(MedFuzzWorld* world, DString* source) {
    mediator_fuzz_line(world, source, "    acasc capture: left_m,right_m -> capture_out");
    mediator_fuzz_line(world, source, "        load left, [left_m + 0].value");
    mediator_fuzz_line(world, source, "        load right, [right_m + 0].value");
    mediator_fuzz_line(world, source, "        add total, left, right");
    mediator_fuzz_line(world, source, "        print total");
    mediator_fuzz_line(world, source, "    endc");
}

fn void mediator_fuzz_emit_async_fifo(MedFuzzWorld* world, DString* source) {
    mediator_fuzz_line(world, source, "    acasc fifo_a: left_m -> fifo_a_out");
    mediator_fuzz_line(world, source, "        load value_a, [left_m + 0].value");
    mediator_fuzz_line(world, source, "        print value_a");
    mediator_fuzz_line(world, source, "    endc");
    mediator_fuzz_line(world, source, "    acasc fifo_b: right_m -> fifo_b_out");
    mediator_fuzz_line(world, source, "        load value_b, [right_m + 0].value");
    mediator_fuzz_line(world, source, "        print value_b");
    mediator_fuzz_line(world, source, "    endc");
}

fn void mediator_fuzz_emit_async_cancel(MedFuzzWorld* world, DString* source) {
    mediator_fuzz_line(world, source, "    acasc cancel_a: left_m -> cancel_a_out");
    mediator_fuzz_line(world, source, "        load value_a, [left_m + 0].value");
    mediator_fuzz_line(world, source, "        print value_a");
    mediator_fuzz_line(world, source, "    endc");
    mediator_fuzz_line(world, source, "    acasc cancel_b: right_m -> cancel_b_out");
    mediator_fuzz_line(world, source, "        mov maximum, 9223372036854775807");
    mediator_fuzz_marked_line(world, source, "        cadd overflow, maximum, 1",
        &world.fault_line);
    mediator_fuzz_line(world, source, "    endc");
    mediator_fuzz_line(world, source, "    acasc cancel_c: right_m -> cancel_c_out");
    mediator_fuzz_line(world, source, "        load value_c, [right_m + 0].value");
    mediator_fuzz_line(world, source, "        print value_c");
    mediator_fuzz_line(world, source, "    endc");
}

fn void mediator_fuzz_emit_async(MedFuzzWorld* world, DString* source) {
    switch (world.scenario) {
        case MedFuzzScenario.ASYNC_FORWARDING:
            mediator_fuzz_emit_async_forward(world, source);
        case MedFuzzScenario.ASYNC_FIFO:
            mediator_fuzz_emit_async_fifo(world, source);
        case MedFuzzScenario.ASYNC_CANCELLATION:
            mediator_fuzz_emit_async_cancel(world, source);
        case MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS:
            mediator_fuzz_line(world, source, "    acasc produce: left_m -> produced");
            mediator_fuzz_line(world, source, "        load value, [left_m + 0].value");
            mediator_fuzz_line(world, source, "    endc");
        default:
            return;
    }
}

fn void mediator_fuzz_emit_p0(MedFuzzWorld* world, DString* source) {
    if (world.operations[0]) {
        mediator_fuzz_line(world, source, "    mov written, amount");
        mediator_fuzz_line(world, source, "    store [left_m + 0].value, written");
        mediator_fuzz_line(world, source, "    load shown, [left_m + 0].value");
        mediator_fuzz_line(world, source, "    print shown");
    }
    if (world.operations[2]) {
        mediator_fuzz_marked_line(world, source, "    view local_m, right_m, 0, 2",
            &world.fault_line);
    }
    if (world.operations[1]) {
        String target = world.operations[2] ? "local_m" : "right_m";
        mediator_fuzz_line(world, source, "    mov other_value, other");
        String store = string::tformat("    store [%s + 0].value, other_value", target);
        if (world.operations[2]) {
            mediator_fuzz_line(world, source, store);
        } else {
            mediator_fuzz_marked_line(world, source, store, &world.fault_line);
        }
        mediator_fuzz_line(world, source, "    load after, [left_m + 0].value");
        mediator_fuzz_line(world, source, "    print after");
    }
    if (world.operations[3]) mediator_fuzz_emit_sync(world, source);
    if (world.operations[4]) mediator_fuzz_emit_async(world, source);
    mediator_fuzz_line(world, source, "    ret");
}

fn void mediator_fuzz_emit_p1(MedFuzzWorld* world, DString* source) {
    if (world.calls[0]) {
        mediator_fuzz_line(world, source, string::tformat("    mov other, %d", world.other));
        String right = mediator_fuzz_forward_same(world) ? "input_m" : "extra_m";
        String[4] args = { "input_m", "value", right, "other" };
        mediator_fuzz_line(world, source, mediator_fuzz_call_text(world, 0, args[..],
            false, world.params[0]));
    }
    mediator_fuzz_line(world, source, "    ret");
}

fn void mediator_fuzz_emit_p2(MedFuzzWorld* world, DString* source) {
    if (world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS) {
        mediator_fuzz_line(world, source, "    view saved_view_m, outer_m, 0, 1");
    }
    if (world.calls[1]) {
        String left = world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS ?
            "second_m" : "outer_m";
        String[3] args = { left, "value", "second_m" };
        String call = mediator_fuzz_call_text(world, 1, args[..], false, world.params[1]);
        if (world.mutation == MedFuzzMutation.CAPABILITY_MISMATCH) {
            mediator_fuzz_marked_line(world, source, call, &world.diagnostic_line);
        } else {
            mediator_fuzz_line(world, source, call);
        }
    }
    if (world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS) {
        mediator_fuzz_line(world, source, "    await nested_pending");
        mediator_fuzz_line(world, source, "    probe outer_m");
        mediator_fuzz_line(world, source, "    probe saved_view_m");
    }
    mediator_fuzz_line(world, source, "    ret");
}

fn void mediator_fuzz_emit_procedure(MedFuzzWorld* world, DString* source, int proc) {
    mediator_fuzz_emit_signature(world, source, proc);
    switch (proc) {
        case 0: mediator_fuzz_emit_p0(world, source);
        case 1: mediator_fuzz_emit_p1(world, source);
        default: mediator_fuzz_emit_p2(world, source);
    }
}

fn void mediator_fuzz_emit_scope(MedFuzzWorld* world, DString* source) {
    mediator_fuzz_line(world, source, "mov flag, 0");
    mediator_fuzz_line(world, source, "brnz flag, actual_defined");
    mediator_fuzz_line(world, source, "jmp actual_join");
    mediator_fuzz_line(world, source, "actual_defined:");
    mediator_fuzz_marked_line(world, source, "mov hidden, 42", &world.definition_line);
    mediator_fuzz_line(world, source, "actual_join:");
}

fn void mediator_fuzz_emit_top_call(MedFuzzWorld* world, DString* source,
        String first, String second) {
    String mediator0 = world.mutation == MedFuzzMutation.VALUE_FOR_MEDIATOR ? "number" : first;
    String value = world.mutation == MedFuzzMutation.MEDIATOR_FOR_VALUE ? first : "number";
    if (world.mutation == MedFuzzMutation.NONDOMINATING_VALUE) value = "hidden";
    String[4] args = { mediator0, value, second, "number" };
    int count = world.params[2];
    if (world.mutation == MedFuzzMutation.ARITY_FEW) count--;
    if (world.mutation == MedFuzzMutation.ARITY_MANY) count++;
    String call = mediator_fuzz_call_text(world, 2, args[..], true, count);
    if (world.mutation != MedFuzzMutation.NONE &&
            world.mutation != MedFuzzMutation.CAPABILITY_MISMATCH) {
        mediator_fuzz_marked_line(world, source, call, &world.diagnostic_line);
    } else {
        mediator_fuzz_line(world, source, call);
    }
}

fn void mediator_fuzz_emit_post(MedFuzzWorld* world, DString* source) {
    if (world.operations[3]) {
        mediator_fuzz_line(world, source, "med sync_out_m, sync_out, field");
        mediator_fuzz_line(world, source, "probe sync_out_m");
        mediator_fuzz_line(world, source,
            string::tformat("load preserved, [%s + 0].value", mediator_fuzz_actual_name(world, 0)));
        mediator_fuzz_line(world, source, "print preserved");
    }
    if (world.scenario == MedFuzzScenario.ASYNC_FORWARDING && world.operations[4]) {
        mediator_fuzz_line(world, source, "med capture_out_m, capture_out, field");
        mediator_fuzz_line(world, source, "probe capture_out_m");
    }
    if ((world.scenario == MedFuzzScenario.ASYNC_FORWARDING ||
            world.scenario == MedFuzzScenario.ASYNC_FIFO) && world.operations[4]) {
        mediator_fuzz_line(world, source, "await pending");
        mediator_fuzz_line(world, source, "print pending");
    }
}

fn void mediator_fuzz_emit_top(MedFuzzWorld* world, DString* source) {
    mediator_fuzz_line(world, source, string::tformat("mov number, %d", world.amount));
    mediator_fuzz_line(world, source, string::tformat("mov initial_other, %d", world.other));
    mediator_fuzz_line(world, source, "store [root0_m + 0].value, number");
    mediator_fuzz_line(world, source, "store [root1_m + 0].value, initial_other");
    if (world.mutation == MedFuzzMutation.NONDOMINATING_VALUE) {
        mediator_fuzz_emit_scope(world, source);
    }
    if (!world.alive[1]) mediator_fuzz_line(world, source, "decay auxiliary");
    String first = mediator_fuzz_actual_name(world, 0);
    String second = mediator_fuzz_actual_name(world, 1);
    if (world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS) {
        String[3] produce_args = { first, "number", first };
        mediator_fuzz_line(world, source, mediator_fuzz_call_text(world, 1, produce_args[..],
            true, world.params[1]));
        mediator_fuzz_line(world, source, "med produced_m, produced, field");
        mediator_fuzz_line(world, source, "await initial_pending");
        if (world.calls[2]) mediator_fuzz_emit_top_call(world, source, "produced_m", first);
        mediator_fuzz_line(world, source, "probe produced_m");
    } else if (world.calls[2]) {
        mediator_fuzz_emit_top_call(world, source, first, second);
    }
    mediator_fuzz_emit_post(world, source);
    mediator_fuzz_line(world, source, "ret");
}

struct MedFuzzRef {
    int cell;
    int offset;
    int length;
    bool alive;
    bool field_root;
    bool out_snapshot;
    uint generation;
    String name;
}

enum MedFuzzTaskKind : char { SUM, LEFT, RIGHT, FAULT, PUBLISH }

struct MedFuzzTask {
    MedFuzzTaskKind kind;
    MedFuzzRef left;
    MedFuzzRef right;
    int line;
}

struct MedFuzzRuntime {
    MedFuzzWorld* world;
    MedFuzzExpectation expected;
    DString output;
    MedFuzzTask[4] tasks;
    int head;
    int count;
    uint publication_generation;
    int completed_async;
    bool sync_published;
    bool async_published;
    bool cancelled;
}

fn void mediator_fuzz_print_text(MedFuzzRuntime* runtime, String text) {
    if (runtime.output.len() > 0) runtime.output.append("\n");
    runtime.output.append(text);
}

fn void mediator_fuzz_print_long(MedFuzzRuntime* runtime, long value) {
    mediator_fuzz_print_text(runtime, string::tformat("%d", value));
}

fn bool mediator_fuzz_ref_alive(MedFuzzRuntime* runtime, MedFuzzRef ref) {
    if (!ref.alive) return false;
    return !ref.out_snapshot || ref.generation == runtime.publication_generation;
}

fn void mediator_fuzz_encode(MedFuzzCell* cell, int offset, long value) {
    ulong bits = (ulong)value;
    for (int i = 0; i < 8; i++) {
        cell.bytes[offset + i] = (char)(bits & 0xff);
        bits >>= 8;
    }
}

fn long mediator_fuzz_decode(MedFuzzCell* cell, int offset) {
    ulong bits;
    for (int i = 0; i < 8; i++) {
        bits |= ((ulong)cell.bytes[offset + i] & 0xff) << (i * 8);
    }
    return (long)bits;
}

fn bool mediator_fuzz_access(MedFuzzRuntime* runtime, MedFuzzRef ref) {
    if (!mediator_fuzz_ref_alive(runtime, ref)) {
        runtime.expected.status = 1;
        runtime.expected.error = string::tformat("FAULT line %d: dead mediator %s",
            runtime.world.fault_line, ref.name);
        return false;
    }
    if (ref.offset < 0 || ref.length < 8 || ref.offset > MED_FUZZ_CELL_BYTES - 8) {
        runtime.expected.status = 1;
        runtime.expected.error = string::tformat("FAULT line %d: out of bounds %s",
            runtime.world.fault_line, ref.name);
        return false;
    }
    return true;
}

fn bool mediator_fuzz_load(MedFuzzRuntime* runtime, MedFuzzRef ref, long* value) {
    if (!mediator_fuzz_access(runtime, ref)) return false;
    *value = mediator_fuzz_decode(&runtime.expected.cells[ref.cell], ref.offset);
    return true;
}

fn bool mediator_fuzz_store(MedFuzzRuntime* runtime, MedFuzzRef ref, long value) {
    if (!mediator_fuzz_access(runtime, ref)) return false;
    mediator_fuzz_encode(&runtime.expected.cells[ref.cell], ref.offset, value);
    runtime.expected.completed_writes++;
    return true;
}

fn MedFuzzRef mediator_fuzz_actual(MedFuzzWorld* world, int index) {
    MedFuzzView view = world.views[index];
    int length = world.extents[view.cell] * 8;
    int offset;
    if (world.view_enabled[index]) {
        length = view.length * 8;
        offset = view.offset * 8;
    }
    return {
        .cell = view.cell, .offset = offset, .length = length,
        .alive = world.alive[view.cell], .field_root = world.field_roots[view.cell],
        .name = string::tformat("actual%d_m", index),
    };
}

fn bool mediator_fuzz_local_view(MedFuzzRuntime* runtime, MedFuzzRef parent,
        MedFuzzRef* result) {
    *result = parent;
    result.length = 16;
    result.offset = parent.offset;
    result.name = "local_m";
    if (parent.length >= 16 && parent.offset <= MED_FUZZ_CELL_BYTES - 16) return true;
    runtime.expected.status = 1;
    runtime.expected.error = string::tformat("FAULT line %d: invalid view local_m",
        runtime.world.fault_line);
    return false;
}

fn void mediator_fuzz_enqueue(MedFuzzRuntime* runtime, MedFuzzTask task) {
    assert(runtime.count >= 0 && runtime.count < 4);
    int index = (runtime.head + runtime.count) % 4;
    runtime.tasks[index] = task;
    runtime.count++;
}

fn void mediator_fuzz_async_success(MedFuzzRuntime* runtime) {
    runtime.completed_async++;
    runtime.async_published = true;
}

fn void mediator_fuzz_execute_task(MedFuzzRuntime* runtime, MedFuzzTask task) {
    long left, right;
    switch (task.kind) {
        case MedFuzzTaskKind.SUM:
            if (!mediator_fuzz_load(runtime, task.left, &left) ||
                    !mediator_fuzz_load(runtime, task.right, &right)) return;
            mediator_fuzz_print_long(runtime, left + right);
            mediator_fuzz_async_success(runtime);
        case MedFuzzTaskKind.LEFT:
            if (!mediator_fuzz_load(runtime, task.left, &left)) return;
            mediator_fuzz_print_long(runtime, left);
            mediator_fuzz_async_success(runtime);
        case MedFuzzTaskKind.RIGHT:
            if (!mediator_fuzz_load(runtime, task.right, &right)) return;
            mediator_fuzz_print_long(runtime, right);
            mediator_fuzz_async_success(runtime);
        case MedFuzzTaskKind.FAULT:
            runtime.expected.status = 1;
            runtime.expected.error = string::tformat("FAULT line %d: arithmetic overflow",
                task.line);
            runtime.cancelled = true;
        case MedFuzzTaskKind.PUBLISH:
            if (!mediator_fuzz_load(runtime, task.left, &left)) return;
            runtime.publication_generation++;
            mediator_fuzz_async_success(runtime);
    }
}

fn void mediator_fuzz_drain(MedFuzzRuntime* runtime) {
    while (runtime.count > 0 && runtime.expected.status == 0) {
        MedFuzzTask task = runtime.tasks[runtime.head];
        runtime.tasks[runtime.head] = {};
        runtime.head = (runtime.head + 1) % 4;
        runtime.count--;
        mediator_fuzz_execute_task(runtime, task);
    }
    if (runtime.expected.status != 0) {
        runtime.head = 0;
        runtime.count = 0;
        runtime.cancelled = true;
    }
}

fn void mediator_fuzz_sync_body(MedFuzzRuntime* runtime, MedFuzzRef left,
        MedFuzzRef right) {
    if (runtime.world.scenario == MedFuzzScenario.SYNC_ALIAS) {
        long first, second;
        if (!mediator_fuzz_store(runtime, left, 1) ||
                !mediator_fuzz_store(runtime, right, 2) ||
                !mediator_fuzz_load(runtime, left, &first) ||
                !mediator_fuzz_store(runtime, left, 3) ||
                !mediator_fuzz_load(runtime, right, &second)) return;
        mediator_fuzz_print_long(runtime, first + second);
    } else {
        if (!mediator_fuzz_store(runtime, left, 7)) return;
        mediator_fuzz_print_long(runtime, 7);
    }
    runtime.sync_published = true;
}

fn void mediator_fuzz_sync(MedFuzzRuntime* runtime, MedFuzzRef left, MedFuzzRef right) {
    MedFuzzRef[2] inputs = { left, right };
    for (int i = 0; i < 2; i++) {
        if (mediator_fuzz_ref_alive(runtime, inputs[i])) continue;
        runtime.expected.error = string::tformat(
            "ABORT line %d: cascade sync_case: dead mediator %s",
            runtime.world.abort_line, inputs[i].name);
        return;
    }
    mediator_fuzz_sync_body(runtime, left, right);
}

fn void mediator_fuzz_async(MedFuzzRuntime* runtime, MedFuzzRef left, MedFuzzRef right) {
    switch (runtime.world.scenario) {
        case MedFuzzScenario.ASYNC_FORWARDING:
            mediator_fuzz_enqueue(runtime, { .kind = MedFuzzTaskKind.SUM,
                .left = left, .right = right });
        case MedFuzzScenario.ASYNC_FIFO:
            mediator_fuzz_enqueue(runtime, { .kind = MedFuzzTaskKind.LEFT, .left = left });
            mediator_fuzz_enqueue(runtime, { .kind = MedFuzzTaskKind.RIGHT, .right = right });
        case MedFuzzScenario.ASYNC_CANCELLATION:
            mediator_fuzz_enqueue(runtime, { .kind = MedFuzzTaskKind.LEFT, .left = left });
            mediator_fuzz_enqueue(runtime, { .kind = MedFuzzTaskKind.FAULT,
                .line = runtime.world.fault_line });
            mediator_fuzz_enqueue(runtime, { .kind = MedFuzzTaskKind.RIGHT, .right = right });
        case MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS:
            mediator_fuzz_enqueue(runtime, { .kind = MedFuzzTaskKind.PUBLISH, .left = left });
        default:
            return;
    }
}

fn void mediator_fuzz_p0(MedFuzzRuntime* runtime, MedFuzzRef left, MedFuzzRef right,
        long amount, long other) {
    long value;
    if (runtime.world.operations[0]) {
        if (!mediator_fuzz_store(runtime, left, amount) ||
                !mediator_fuzz_load(runtime, left, &value)) return;
        mediator_fuzz_print_long(runtime, value);
    }
    MedFuzzRef target = right;
    if (runtime.world.operations[2] &&
            !mediator_fuzz_local_view(runtime, right, &target)) return;
    if (runtime.world.operations[1]) {
        if (!mediator_fuzz_store(runtime, target, other) ||
                !mediator_fuzz_load(runtime, left, &value)) return;
        mediator_fuzz_print_long(runtime, value);
    }
    if (runtime.world.operations[3]) mediator_fuzz_sync(runtime, left, right);
    if (runtime.world.operations[4]) mediator_fuzz_async(runtime, left, right);
}

fn void mediator_fuzz_probe(MedFuzzRuntime* runtime, MedFuzzRef ref) {
    mediator_fuzz_print_text(runtime, mediator_fuzz_ref_alive(runtime, ref) ? "ALIVE" : "DEAD");
}

fn void mediator_fuzz_execute_proc(MedFuzzRuntime* runtime, int proc,
        MedFuzzRef[2] actuals, long[2] values) {
    actuals[0].name = proc == 0 ? "left_m" : (proc == 1 ? "input_m" : "outer_m");
    actuals[1].name = proc == 0 ? "right_m" : (proc == 1 ? "extra_m" : "second_m");
    if (proc == 0) {
        mediator_fuzz_p0(runtime, actuals[0], actuals[1], values[0], values[1]);
    } else if (proc == 1 && runtime.world.calls[0]) {
        MedFuzzRef[2] nested = { actuals[0], actuals[1] };
        if (mediator_fuzz_forward_same(runtime.world)) nested[1] = actuals[0];
        long[2] nested_values = { values[0], runtime.world.other };
        mediator_fuzz_execute_proc(runtime, 0, nested, nested_values);
    } else if (proc == 2 && runtime.world.calls[1]) {
        MedFuzzRef[2] nested = { actuals[0], actuals[1] };
        if (runtime.world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS) {
            nested[0] = actuals[1];
        }
        long[2] nested_values = { values[0], 0 };
        mediator_fuzz_execute_proc(runtime, 1, nested, nested_values);
    }
    if (proc == 2 && runtime.world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS) {
        mediator_fuzz_drain(runtime);
        mediator_fuzz_probe(runtime, actuals[0]);
        MedFuzzRef saved_view = actuals[0];
        mediator_fuzz_probe(runtime, saved_view);
    }
    if (runtime.expected.status != 0) {
        runtime.head = 0;
        runtime.count = 0;
        runtime.cancelled = true;
    }
}

fn void mediator_fuzz_runtime_init(MedFuzzRuntime* runtime, MedFuzzWorld* world) {
    *runtime = { .world = world, .output = dstring::temp(),
        .expected = { .valid = true } };
    mediator_fuzz_encode(&runtime.expected.cells[0], 0, world.amount);
    mediator_fuzz_encode(&runtime.expected.cells[1], 0, world.other);
}

fn void mediator_fuzz_execute_stale(MedFuzzRuntime* runtime) {
    MedFuzzRef[2] root = { mediator_fuzz_actual(runtime.world, 0),
        mediator_fuzz_actual(runtime.world, 0) };
    long[2] values = { runtime.world.amount, 0 };
    mediator_fuzz_execute_proc(runtime, 1, root, values);
    mediator_fuzz_drain(runtime);
    MedFuzzRef saved = root[0];
    saved.alive = runtime.publication_generation > 0;
    saved.out_snapshot = true;
    saved.generation = runtime.publication_generation;
    if (runtime.world.calls[2]) {
        MedFuzzRef[2] observe = { saved, root[0] };
        mediator_fuzz_execute_proc(runtime, 2, observe, values);
    }
    mediator_fuzz_print_text(runtime, runtime.publication_generation > 0 ? "ALIVE" : "DEAD");
}

fn void mediator_fuzz_execute_post(MedFuzzRuntime* runtime, MedFuzzRef first) {
    if (runtime.expected.status != 0) return;
    if (runtime.world.operations[3]) {
        mediator_fuzz_print_text(runtime, runtime.sync_published ? "ALIVE" : "DEAD");
        long preserved;
        if (mediator_fuzz_load(runtime, first, &preserved)) {
            mediator_fuzz_print_long(runtime, preserved);
        }
    }
    if (runtime.world.scenario == MedFuzzScenario.ASYNC_FORWARDING &&
            runtime.world.operations[4]) {
        mediator_fuzz_print_text(runtime, runtime.async_published ? "ALIVE" : "DEAD");
        mediator_fuzz_drain(runtime);
        mediator_fuzz_print_long(runtime, runtime.completed_async);
    }
    if (runtime.world.scenario == MedFuzzScenario.ASYNC_FIFO && runtime.world.operations[4]) {
        mediator_fuzz_drain(runtime);
        mediator_fuzz_print_long(runtime, runtime.completed_async);
    }
}

fn MedFuzzExpectation mediator_fuzz_execute(MedFuzzWorld* world) {
    MedFuzzRuntime runtime;
    mediator_fuzz_runtime_init(&runtime, world);
    MedFuzzRef[2] actuals = { mediator_fuzz_actual(world, 0), mediator_fuzz_actual(world, 1) };
    long[2] values = { world.amount, 0 };
    if (world.scenario == MedFuzzScenario.ASYNC_SNAPSHOT_STALENESS) {
        mediator_fuzz_execute_stale(&runtime);
    } else if (world.calls[2]) {
        mediator_fuzz_execute_proc(&runtime, 2, actuals, values);
    }
    mediator_fuzz_execute_post(&runtime, actuals[0]);
    if (runtime.expected.status == 0) mediator_fuzz_drain(&runtime);
    runtime.expected.output = runtime.output.str_view();
    return runtime.expected;
}

fn MedFuzzExpectation mediator_fuzz_invalid_expect(MedFuzzWorld* world) {
    MedFuzzExpectation expected = { .valid = false, .mutation = world.mutation, .status = 1 };
    String rule = "STRUCT";
    String message;
    String first = mediator_fuzz_actual_name(world, 0);
    String second = mediator_fuzz_actual_name(world, 1);
    switch (world.mutation) {
        case MedFuzzMutation.VALUE_FOR_MEDIATOR:
            message = "call p2: value number is not a mediator actual";
        case MedFuzzMutation.MEDIATOR_FOR_VALUE:
            message = string::tformat("call p2: mediator %s is not a value actual", first);
        case MedFuzzMutation.LAYOUT_MISMATCH:
            message = string::tformat("call p2: mediator layout mismatch for %s", second);
        case MedFuzzMutation.CAPABILITY_MISMATCH:
            message = "proc p2: call requires rw access to outer_m (callee p1)";
        case MedFuzzMutation.NONDOMINATING_VALUE:
            rule = "SCOPE";
            message = string::tformat(
                "value hidden is not defined on every path (definition at line %d)",
                world.definition_line);
        case MedFuzzMutation.ARITY_FEW:
            message = "call p2: got 2 arguments, want 3";
        case MedFuzzMutation.ARITY_MANY:
            message = "call p2: got 4 arguments, want 3";
        case MedFuzzMutation.ASYNC_ROOT:
            rule = "I3";
            message = string::tformat(
                "call p2: async mediator %s requires field-owned owner and home", second);
        default:
            unreachable();
    }
    expected.error = string::tformat("VIOLATION line %d [%s]: %s",
        world.diagnostic_line, rule, message);
    return expected;
}

fn void mediator_fuzz_coverage_reset() {
    mediator_fuzz_coverage = {};
}

fn void mediator_fuzz_coverage_record(MedFuzzWorld* world) {
    if (world.mutation == MedFuzzMutation.NONE) {
        mediator_fuzz_coverage.valid++;
        mediator_fuzz_coverage.valid_mask |= (ulong)1 << (int)world.scenario;
        return;
    }
    mediator_fuzz_coverage.invalid++;
    mediator_fuzz_coverage.invalid_mask |= (ulong)1 << (int)world.mutation;
}

fn bool mediator_fuzz_coverage_ok() {
    bool counts = expect(mediator_fuzz_coverage.valid == 64 &&
        mediator_fuzz_coverage.invalid == 64,
        "mediator fuzz needs exactly 64 valid and 64 invalid programs");
    bool valid = expect(mediator_fuzz_coverage.valid_mask == MED_FUZZ_VALID_MASK_ALL,
        "mediator valid coverage mask is not closed");
    bool invalid = expect(mediator_fuzz_coverage.invalid_mask == MED_FUZZ_INVALID_MASK_ALL,
        "mediator invalid coverage mask is not closed");
    if (!valid || !invalid) {
        io::eprintfn("mediator masks valid=%x/%x invalid=%x/%x",
            mediator_fuzz_coverage.valid_mask, MED_FUZZ_VALID_MASK_ALL,
            mediator_fuzz_coverage.invalid_mask, MED_FUZZ_INVALID_MASK_ALL);
    }
    return counts && valid && invalid;
}

fn void mediator_fuzz_coverage_print() {
    io::printfn("MEDIATOR_COVERAGE valid=%d invalid=%d valid_mask=%x invalid_mask=%x",
        mediator_fuzz_coverage.valid, mediator_fuzz_coverage.invalid,
        mediator_fuzz_coverage.valid_mask, mediator_fuzz_coverage.invalid_mask);
}

fn bool mediator_fuzz_check_answer(ulong seed, String output, int status, String error) {
    MedFuzzWorld world = mediator_fuzz_valid_world(seed);
    String source = mediator_fuzz_source(&world);
    MedFuzzExpectation expected = mediator_fuzz_expectation(&world);
    bool procedures = source.contains("proc p0(") && source.contains("proc p1(") &&
        source.contains("proc p2(") && source.contains("res cell0") &&
        source.contains("res cell1");
    bool errors = error.len == 0 ? expected.error.len == 0 : expected.error.contains(error);
    return expect(procedures && expected.valid && expected.status == status &&
        expected.output == output && errors,
        string::tformat("mediator model known answer seed=%d scenario=%d", seed,
            (int)world.scenario));
}

fn int mediator_fuzz_model_selftest() {
    bool ok = mediator_fuzz_check_answer(0, "5\n20", 0, "");
    ok = mediator_fuzz_check_answer(1, "6\n21", 0, "") && ok;
    ok = mediator_fuzz_check_answer(2, "7\n7", 0, "") && ok;
    ok = mediator_fuzz_check_answer(3, "", 1, "out of bounds right_m") && ok;
    ok = mediator_fuzz_check_answer(4, "9", 1, "invalid view local_m") && ok;
    ok = mediator_fuzz_check_answer(5, "10\n10", 0, "") && ok;
    ok = mediator_fuzz_check_answer(6, "11\n26", 0, "") && ok;
    ok = mediator_fuzz_check_answer(7, "5", 0, "") && ok;
    ok = mediator_fuzz_check_answer(8, "6\nDEAD\n6", 0, "ABORT line") && ok;
    ok = mediator_fuzz_check_answer(9, "DEAD\n36\n1", 0, "") && ok;
    ok = mediator_fuzz_check_answer(10, "DEAD\nDEAD\nALIVE", 0, "") && ok;
    ok = mediator_fuzz_check_answer(11, "9", 1, "out of bounds right_m") && ok;
    ok = mediator_fuzz_check_answer(12, "10", 1, "dead mediator right_m") && ok;
    ok = mediator_fuzz_check_answer(13, "11\n22\n2", 0, "") && ok;
    ok = mediator_fuzz_check_answer(14, "5", 1, "arithmetic overflow") && ok;
    ok = mediator_fuzz_check_answer(15, "5\nALIVE\n3", 0, "") && ok;
    MedFuzzWorld repeated = mediator_fuzz_valid_world(0);
    (void)mediator_fuzz_source(&repeated);
    MedFuzzExpectation expected = mediator_fuzz_expectation(&repeated);
    ok = expect(mediator_fuzz_decode(&expected.cells[0], 0) == 20 &&
        expected.completed_writes == 2, "repeated actual updates the same owned bytes") && ok;
    MedFuzzWorld disjoint = mediator_fuzz_valid_world(5);
    (void)mediator_fuzz_source(&disjoint);
    expected = mediator_fuzz_expectation(&disjoint);
    ok = expect(mediator_fuzz_decode(&expected.cells[0], 0) == 10 &&
        mediator_fuzz_decode(&expected.cells[0], 8) == 25,
        "disjoint rw views preserve independent bytes") && ok;
    for (ulong seed = 0; seed < 8; seed++) {
        MedFuzzWorld invalid = mediator_fuzz_invalid_world(seed);
        (void)mediator_fuzz_source(&invalid);
        expected = mediator_fuzz_expectation(&invalid);
        ok = expect(!expected.valid && expected.status == 1 && expected.output.len == 0 &&
            expected.error.contains("VIOLATION line ") && invalid.diagnostic_line > 0,
            "mediator invalid known answer") && ok;
    }
    return ok ? 0 : 1;
}
