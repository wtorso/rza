#include <stdint.h>
#include "rez3ext.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

_Alignas(REZ_ALIGNMENT) static char field_arena[64];
_Alignas(REZ_ALIGNMENT) static char proc_arena[64];
_Alignas(REZ_ALIGNMENT) static char slot_arena[64];
_Alignas(REZ_ALIGNMENT) static char exhausted_arena[64];
_Alignas(16) static char misaligned_storage[65];

static int32_t check_context_isolation(void) {
    RezContext first = { .next_generation = 1, .crc32c_hw = -1 };
    RezContext second = { .next_generation = 1, .crc32c_hw = -1 };
    RezCavity a = {0}, b = {0};

    CHECK(rez_frame_reset(&first, &a, NULL, field_arena, 64));
    CHECK(first.next_generation == 2 && second.next_generation == 1);
    CHECK(rez_frame_reset(&second, &b, NULL, proc_arena, 64));
    CHECK(a.generation == 1 && b.generation == 1);
    rez_decay(&first, &a);
    CHECK(a.generation == 2 && first.next_generation == 2);
    CHECK(b.alive && second.next_generation == 2);
    CHECK(rez_frame_reset(&first, &a, NULL, field_arena, 64));
    CHECK(a.generation == 2 && b.generation == 1);
    rez_decay(&first, &a);
    rez_decay(&second, &b);
    return 0;
}

static int32_t check_generation_exhaustion(void) {
    RezContext runtime = { .next_generation = 1, .crc32c_hw = -1 };
    RezCavity exhausted = {0};
    RezCavity before;
    RezCellMed mediator;
    void *cell;

    CHECK(rez_frame_reset(&runtime, &exhausted, NULL, exhausted_arena, 64));
    cell = rez_cell_z(&exhausted, 8);
    CHECK(cell != NULL);
    mediator = rez_issue_cell(&exhausted, &exhausted, cell, 8);

    runtime.next_generation = 0;
    rez_decay(&runtime, &exhausted);
    CHECK(runtime.next_generation == 0 && exhausted.generation == 0);
    CHECK(rez_deref_cell(mediator) == NULL);
    before = exhausted;
    CHECK(!rez_frame_reset(&runtime, &exhausted, NULL, exhausted_arena, 64));
    CHECK(memcmp(&before, &exhausted, sizeof(exhausted)) == 0);

    runtime.next_generation = UINT32_MAX - 1;
    CHECK(rez_cav_enter(&runtime, &exhausted, NULL, exhausted_arena, 64) == &exhausted);
    CHECK(exhausted.alive && exhausted.generation == UINT32_MAX - 1);
    CHECK(runtime.next_generation == UINT32_MAX);
    before = exhausted;
    CHECK(!rez_frame_reset(&runtime, &exhausted, NULL, exhausted_arena, 64));
    CHECK(memcmp(&before, &exhausted, sizeof(exhausted)) == 0);
    CHECK(rez_deref_cell(mediator) == NULL);

    rez_decay(&runtime, &exhausted);
    CHECK(runtime.next_generation == UINT32_MAX);
    CHECK(!exhausted.alive && exhausted.generation == UINT32_MAX);
    CHECK(exhausted.arena.base == NULL && exhausted.arena.used == 0);
    CHECK(exhausted.arena.cap == 0);
    before = exhausted;
    CHECK(rez_cav_enter(&runtime, &exhausted, NULL, exhausted_arena, 64) == NULL);
    CHECK(memcmp(&before, &exhausted, sizeof(exhausted)) == 0);
    return 0;
}

static RzaResult async_succeed(void *context) {
    (*(int *)context)++;
    return (RzaResult){ .code = RZA_OK };
}

static RzaResult async_abort(void *context) {
    (void)context;
    return (RzaResult){ .code = RZA_ABORT };
}

static RzaResult async_fault(void *context) {
    (void)context;
    return (RzaResult){ .code = RZA_FAULT_DIVISION };
}

typedef struct {
    RezAsyncQueue queue;
    int trace[3];
    int count;
    uint32_t during_count;
    bool third_pending;
} AsyncFifoState;

static void async_fifo_record(AsyncFifoState *state, int value) {
    state->trace[state->count++] = value;
}

static RzaResult async_fifo_third(void *opaque) {
    AsyncFifoState *state = opaque;
    async_fifo_record(state, 3);
    return (RzaResult){ .code = RZA_OK };
}

static RzaResult async_fifo_second(void *opaque) {
    AsyncFifoState *state = opaque;
    async_fifo_record(state, 2);
    return (RzaResult){ .code = RZA_OK };
}

static RzaResult async_fifo_first(void *opaque) {
    AsyncFifoState *state = opaque;
    async_fifo_record(state, 1);
    if (!rez_async_enqueue(&state->queue, async_fifo_third, state,
            &state->third_pending)) {
        return (RzaResult){ .code = RZA_FAULT_ASYNC_QUEUE };
    }
    state->during_count = state->queue.count;
    return (RzaResult){ .code = RZA_OK };
}

static int check_async_enqueue_during_drain(void) {
    AsyncFifoState state = {0};
    bool first_pending = false;
    bool second_pending = false;
    CHECK(rez_async_enqueue(&state.queue, async_fifo_first, &state, &first_pending));
    CHECK(rez_async_enqueue(&state.queue, async_fifo_second, &state, &second_pending));
    CHECK(state.queue.count == 2 && state.queue.head == 0);
    CHECK(state.queue.tasks[0].run == async_fifo_first);
    CHECK(state.queue.tasks[1].run == async_fifo_second);
    RzaAwaitResult drained = rez_async_drain(&state.queue);
    CHECK(drained.result.code == RZA_OK && drained.completed == 3);
    CHECK(state.count == 3 && state.trace[0] == 1 && state.trace[1] == 2 &&
        state.trace[2] == 3);
    CHECK(state.during_count == 2 && state.third_pending);
    CHECK(state.queue.count == 0 && state.queue.head == 0);
    for (uint32_t i = 0; i < REZ_ASYNC_MAX; i++) {
        CHECK(state.queue.tasks[i].run == NULL && state.queue.tasks[i].context == NULL);
    }
    return 0;
}

static int check_async_queue(void) {
    RezAsyncQueue queue = {0};
    RzaAwaitResult drained;
    int completed = 0;
    bool pending = false;
    bool other_pending = false;
    CHECK(rez_async_enqueue(&queue, async_succeed, &completed, &pending));
    CHECK(rez_async_enqueue(&queue, async_abort, &completed, &other_pending));
    CHECK(queue.count == 2);
    drained = rez_async_drain(&queue);
    CHECK(drained.completed == 1 && drained.result.code == RZA_OK);
    CHECK(completed == 1 && queue.count == 0);
    drained = rez_async_drain(&queue);
    CHECK(drained.completed == 0 && drained.result.code == RZA_OK);
    for (uint32_t i = 0; i < REZ_ASYNC_MAX; i++) {
        bool slot_pending = false;
        CHECK(rez_async_enqueue(&queue, async_succeed, &completed, &slot_pending));
    }
    CHECK(!rez_async_enqueue(&queue, async_succeed, &completed, &pending));
    drained = rez_async_drain(&queue);
    CHECK(drained.completed == REZ_ASYNC_MAX && drained.result.code == RZA_OK);

    completed = 0;
    pending = false;
    other_pending = false;
    bool last_pending = false;
    CHECK(rez_async_enqueue(&queue, async_succeed, &completed, &pending));
    CHECK(rez_async_enqueue(&queue, async_fault, &completed, &other_pending));
    CHECK(rez_async_enqueue(&queue, async_succeed, &completed, &last_pending));
    drained = rez_async_drain(&queue);
    CHECK(drained.completed == 1 && drained.result.code == RZA_FAULT_DIVISION);
    CHECK(completed == 1 && queue.count == 0 && queue.head == 0);
    for (uint32_t i = 0; i < REZ_ASYNC_MAX; i++) CHECK(queue.tasks[i].run == NULL);
    return 0;
}

static int32_t check_checked_arithmetic(void) {
    int64_t checked;
    CHECK(!rez_i64_cadd(INT64_MAX, 0, &checked) && checked == INT64_MAX);
    CHECK(rez_i64_cadd(INT64_MAX, 1, &checked));
    CHECK(rez_i64_cadd(INT64_MIN, -1, &checked));
    CHECK(!rez_i64_csub(INT64_MIN, 0, &checked) && checked == INT64_MIN);
    CHECK(rez_i64_csub(INT64_MIN, 1, &checked));
    CHECK(rez_i64_csub(INT64_MAX, -1, &checked));
    CHECK(!rez_i64_cmul(INT64_MIN, 1, &checked) && checked == INT64_MIN);
    CHECK(!rez_i64_cmul(-1, -1, &checked) && checked == 1);
    CHECK(rez_i64_cmul(INT64_MIN, -1, &checked));
    CHECK(rez_i64_cmul(INT64_MAX, 2, &checked));
    return 0;
}

static int32_t check_forged_view_metadata(RezCellMed med) {
    RezCellMed view = {0};
    RezCellMed forged = med;
    forged.owner = (RezCavity *)(uintptr_t)1;
    CHECK(!rez_view_cell(forged, 0, 1, 1, &view));
    forged = med;
    forged.home = (RezCavity *)(uintptr_t)3;
    CHECK(!rez_view_cell(forged, 0, 1, 1, &view));
    forged = med;
    forged.allocation = (uint32_t *)(uintptr_t)1;
    forged.allocation_gen = 1;
    CHECK(!rez_view_cell(forged, 0, 1, 1, &view));
    forged = med;
    forged.allocation_gen = 1;
    CHECK(!rez_view_cell(forged, 0, 1, 1, &view));
    forged = med;
    forged.cell = (void *)UINTPTR_MAX;
    CHECK(!rez_view_cell(forged, 1, 1, 1, &view));
    return 0;
}

static int32_t check_allocation_generation(RezCavity *field, void *cell) {
    uint32_t generation = 1;
    RezCellMed view = {0};
    RezCellMed current = rez_issue_cell_versioned(field, field, cell, 8, &generation);
    RezCellMed stale = current;
    CHECK(current.allocation == &generation && current.allocation_gen == 1);
    CHECK(rez_deref_cell(current) == cell);
    generation++;
    CHECK(rez_deref_cell(stale) == NULL);
    CHECK(!rez_view_cell(stale, 0, 1, 1, &view));
    CHECK(view.cell == NULL && view.size == 0);
    current = rez_issue_cell_versioned(field, field, cell, 8, &generation);
    CHECK(rez_deref_cell(current) == cell);
    CHECK(rez_view_cell(current, 0, 8, 1, &view));
    CHECK(view.allocation == &generation && view.allocation_gen == generation);
    return 0;
}

static int32_t check_view_ranges(RezCellMed med) {
    RezCellMed view = {0};
    RezCellMed nested = {0};
    RezCellMed invalid = { .size = 77 };
    char *base = med.cell;

    CHECK(rez_view_cell(med, 1, 6, 1, &view));
    CHECK(view.cell == base + 1 && view.size == 6);
    CHECK(view.owner == med.owner && view.home == med.home);
    CHECK(view.gen == med.gen && view.home_gen == med.home_gen);
    CHECK(rez_view_cell(view, 2, 3, 1, &nested));
    CHECK(nested.cell == base + 3 && nested.size == 3);
    CHECK(rez_view_cell(med, 8, 0, 1, &view));
    CHECK(view.cell == base + 8 && view.size == 0);
    CHECK(rez_deref_cell(view) == base + 8);
    CHECK(rez_cell_bounds(view, 0, 0));
    CHECK(!rez_cell_bounds(view, 0, 1));
    CHECK(!rez_cell_bounds(view, UINT64_MAX, 1));
    CHECK(rez_view_cell(med, 0, 1, 8, &view));
    CHECK(view.cell == base && view.size == 8);
    CHECK(rez_view_cell(med, 1, 0, 8, &view));
    CHECK(view.cell == base + 8 && view.size == 0);

    CHECK(!rez_view_cell(med, 9, 0, 1, &invalid));
    CHECK(invalid.cell == NULL && invalid.size == 0);
    invalid = (RezCellMed){ .size = 77 };
    CHECK(!rez_view_cell(med, 0, 9, 1, &invalid));
    CHECK(invalid.cell == NULL && invalid.size == 0);
    CHECK(!rez_view_cell(med, 1, UINT64_MAX, 1, &invalid));
    CHECK(!rez_view_cell(med, UINT64_MAX, 1, 1, &invalid));
    CHECK(!rez_view_cell(med, INT64_MAX, 1, 1, &invalid));
    CHECK(!rez_view_cell(med, 0, 1, 0, &invalid));
    CHECK(!rez_view_cell(med, 0, 1, UINT64_MAX, &invalid));
    CHECK(!rez_view_cell(med, 0, 1, 1, NULL));
    CHECK(!rez_view_cell((RezCellMed){0}, 0, 1, 1, &invalid));
    CHECK(invalid.cell == NULL && invalid.size == 0);

    CHECK(rez_view_cell(med, 1, 6, 1, &view));
    CHECK(!rez_view_cell(view, 0, 1, 4, &invalid));
    CHECK(invalid.cell == NULL && invalid.size == 0);
    return 0;
}

static int32_t check_crc32c(void) {
    static const uint64_t words[] = {
        0,
        1,
        UINT64_MAX,
        UINT64_C(0x8000000000000000),
        UINT64_C(0x3837363534333231)
    };
    RezContext runtime = { .next_generation = 1, .crc32c_hw = -1 };
    uint64_t word = words[4];
    uint64_t expected = UINT64_C(1619493018) ^ UINT32_MAX;
    CHECK(rez_crc32c_u64_fallback(UINT32_MAX, word) == expected);
    CHECK(rez_crc32c_u64(&runtime, UINT32_MAX, word) == expected);
#if defined(_MSC_VER) && defined(_M_X64)
    static_assert(REZ_CRC32C_X86 == 1);
#endif
#if REZ_CRC32C_X86
    RezContext software = { .next_generation = 1, .crc32c_hw = 0 };
    RezContext hardware = { .next_generation = 1, .crc32c_hw = 1 };
    CHECK(!rez_crc32c_hardware(&software));
    CHECK(rez_crc32c_hardware(&hardware));
    CHECK(software.crc32c_hw == 0 && hardware.crc32c_hw == 1);
    if (rez_crc32c_hardware(&runtime)) {
        for (uint32_t i = 0; i < sizeof(words) / sizeof(words[0]); i++) {
            uint32_t state = i * UINT32_C(0x9e3779b9);
            uint64_t fallback = rez_crc32c_u64_fallback(state, words[i]);
            CHECK(rez_crc32c_u64_x86(state, words[i]) == fallback);
            CHECK(rez_crc32c_u64(&runtime, state, words[i]) == fallback);
        }
    }
#endif
    return 0;
}

static int32_t check_dead_issue_cannot_revive(bool dead_home, bool versioned) {
    RezContext runtime = { .next_generation = 1, .crc32c_hw = -1 };
    RezCavity owner = {0}, home = {0};
    RezCavity *dead = dead_home ? &home : &owner;
    char *dead_arena = dead_home ? proc_arena : field_arena;
    RezCellMed issued, live;
    uint32_t allocation = 1;
    void *cell;

    CHECK(rez_frame_reset(&runtime, &owner, NULL, field_arena, 64));
    CHECK(rez_frame_reset(&runtime, &home, NULL, proc_arena, 64));
    cell = rez_cell_z(&owner, 8);
    CHECK(cell != NULL);
    rez_decay(&runtime, dead);
    if (versioned) {
        issued = rez_issue_cell_versioned(&owner, &home, cell, 8, &allocation);
    } else {
        issued = rez_issue_cell(&owner, &home, cell, 8);
    }
    CHECK(rez_deref_cell(issued) == NULL);
    CHECK(rez_frame_reset(&runtime, dead, NULL, dead_arena, 64));
    if (!dead_home) CHECK(rez_cell_z(&owner, 8) == cell);
    CHECK(rez_deref_cell(issued) == NULL);
    CHECK(issued.cell == NULL && issued.owner == NULL && issued.home == NULL);
    CHECK(issued.gen == 0 && issued.home_gen == 0 && issued.size == 0);
    CHECK(issued.allocation == NULL && issued.allocation_gen == 0);
    if (versioned) {
        live = rez_issue_cell_versioned(&owner, &home, cell, 8, &allocation);
    } else {
        live = rez_issue_cell(&owner, &home, cell, 8);
    }
    CHECK(rez_deref_cell(live) == cell);
    rez_decay(&runtime, &owner);
    rez_decay(&runtime, &home);
    return 0;
}

static int32_t check_dead_issue_matrix(void) {
    for (uint32_t dead_home = 0; dead_home < 2; dead_home++) {
        for (uint32_t versioned = 0; versioned < 2; versioned++) {
            CHECK(check_dead_issue_cannot_revive(dead_home != 0, versioned != 0) == 0);
        }
    }
    return 0;
}

static int32_t check_reused_cell(
    RezContext *runtime, RezCavity *field, char *arena, void *cell, RezCellMed med
) {
    RezCellMed stale = med;
    rez_decay(runtime, field);
    CHECK(rez_deref_cell(med) == NULL);
    CHECK(!rez_view_cell(med, 0, 1, 1, &med));
    CHECK(med.cell == NULL && med.size == 0);
    CHECK(rez_cell_z(field, 0) == NULL);
    CHECK(rez_frame_reset(runtime, field, NULL, arena, 64));
    CHECK(rez_cell_z(field, 8) == cell);
    CHECK(rez_deref_cell(stale) == NULL);
    rez_decay(runtime, field);
    return 0;
}

int main(void) {
    RezContext runtime = { .next_generation = 1, .crc32c_hw = -1 };
    RezCavity field = {0}, proc = {0}, slot = {0}, misaligned = {0};
    RezCavity before;
    RezArena empty = {0};
    RezArena misaligned_arena = { .base = misaligned_storage + 1, .cap = 64 };
    RezCellMed med;
    uint32_t gen, saved;
    void *cell;

    static_assert(REZ3EXT_ABI == 6);
    static_assert(sizeof(((RezContext *)NULL)->next_generation) == 4);
    static_assert(sizeof(((RezContext *)NULL)->crc32c_hw) == 4);
    CHECK(rez_arena_alloc_z(&misaligned_arena, 1) == NULL);
    CHECK(!rez_frame_reset(&runtime, &misaligned, NULL, misaligned_storage + 1, 64));
    CHECK(!misaligned.alive);
    CHECK(misaligned.generation == 0);
    CHECK(rez_frame_reset(&runtime, &field, NULL, field_arena, 64));
    CHECK(rez_frame_reset(&runtime, &proc, &field, proc_arena, 64));
    saved = runtime.next_generation;
    runtime.next_generation = 0;
    before = proc;
    CHECK(!rez_frame_reset(&runtime, &proc, &field, proc_arena, 64));
    CHECK(memcmp(&before, &proc, sizeof(proc)) == 0);
    runtime.next_generation = saved;

    CHECK(rez_cav_enter(&runtime, &slot, NULL, slot_arena, 64) == &slot);
    gen = slot.generation;
    CHECK(rez_cav_enter(&runtime, &slot, NULL, slot_arena, 64) == NULL);
    CHECK(slot.generation == gen);
    rez_decay(&runtime, &slot);
    CHECK(!slot.alive);
    CHECK(slot.arena.base == NULL);
    CHECK(rez_cav_enter(&runtime, &slot, NULL, slot_arena, 64) == &slot);
    CHECK(slot.generation != gen);
    CHECK(slot.arena.base == slot_arena);

    cell = rez_cell_z(&field, 8);
    CHECK(cell != NULL);
    med = rez_issue_cell(&field, &field, cell, 8);
    CHECK(rez_deref_cell(med) == cell);
    CHECK(rez_cell_bounds(med, 0, 8));
    CHECK(!rez_cell_bounds(med, 1, 8));
    CHECK(!rez_cell_bounds(med, UINT64_MAX, 1));
    CHECK(rez_arena_alloc_z(&empty, 0) == NULL);
    CHECK(rez_i64_add(INT64_MAX, 1) == INT64_MIN);
    CHECK(rez_i64_sub(INT64_MIN, 1) == INT64_MAX);
    CHECK(rez_i64_shr(-2, 1) == -1);
    CHECK(rez_i64_ushr(-1, 0) == -1);
    CHECK(rez_i64_ushr(-1, 1) == INT64_MAX);
    CHECK(rez_i64_ushr(INT64_MIN, 63) == 1);
    CHECK(rez_i64_shl(1, 63) == INT64_MIN);
    CHECK(rez_i64_div(8, 2) == 4);
    CHECK(rez_i64_mod(8, 3) == 2);
    CHECK(check_checked_arithmetic() == 0);
    CHECK(check_crc32c() == 0);
    CHECK(check_view_ranges(med) == 0);
    CHECK(check_allocation_generation(&field, cell) == 0);
    CHECK(check_forged_view_metadata(med) == 0);

    CHECK(check_reused_cell(&runtime, &field, field_arena, cell, med) == 0);
    CHECK(check_dead_issue_matrix() == 0);
    rez_decay(&runtime, &proc);
    rez_decay(&runtime, &slot);
    CHECK(check_async_queue() == 0);
    CHECK(check_async_enqueue_during_drain() == 0);
    CHECK(check_context_isolation() == 0);
    return check_generation_exhaustion();
}
