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
    mediator_model_print(&expected, &output, machine.trace[0]);
    output.append_string("\nALIVE");
    mediator_model_print(&expected, &output, 0);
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
    mediator_model_print(&expected, &output, machine.trace[0]);
    output.append_string("\nALIVE");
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
    mediator_model_print(&expected, &output, machine.trace[0]);
    mediator_model_print(&expected, &output, 42);
    mediator_model_print(&expected, &output, 0);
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
    expected.output = "11";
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
    bool ok = expect(item.valid && item.status == 0 && item.output == "14\nALIVE\n0" &&
        item.error.len == 0 && item.body_entered && item.out_published,
        "async forwarding snapshots aliased formals and publishes once");
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_VIEW, 0, "");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.output == "73\nALIVE",
        "async view capture owns its bounded snapshot") && ok;
    mediator_model_direct_fixture(&world, MedModelDirectCase.ASYNC_ENQUEUE_DEAD, 9, "input_m");
    item = mediator_model_expect(&world);
    ok = expect(item.valid && item.output == "1\n42\n0\nDEAD" &&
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
    ok = expect(item.valid && item.status == 1 && item.output == "11" &&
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
