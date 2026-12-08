#include <stdint.h>
#include "rez3ext.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

_Alignas(16) static char field_arena[64];
_Alignas(16) static char home_arena[64];
_Alignas(16) static char misaligned_storage[65];

static_assert(REZ3EXT_ABI == 6);
static_assert(sizeof(RzaResult) == 8);
static_assert(offsetof(RzaResult, code) == 0);
static_assert(offsetof(RzaResult, line) == 4);
static_assert(sizeof(RzaAwaitResult) == 16);
static_assert(offsetof(RzaAwaitResult, completed) == 0);
static_assert(offsetof(RzaAwaitResult, result) == 8);
static_assert(sizeof(RzaDiagnostic) == 24);
static_assert(offsetof(RzaDiagnostic, operation) == 8);
static_assert(offsetof(RzaDiagnostic, subject) == 16);
static_assert(sizeof(RezCellMed) == 56);
static_assert(offsetof(RezCellMed, allocation) == 40);
static_assert(offsetof(RezCellMed, allocation_gen) == 48);
static_assert(sizeof(RzaMediator) == 88);
static_assert(_Alignof(RzaMediator) == 8);
static_assert(offsetof(RzaMediator, context) == 0);
static_assert(offsetof(RzaMediator, snapshot) == 8);
static_assert(offsetof(RzaMediator, epoch) == 64);
static_assert(offsetof(RzaMediator, export_id) == 72);
static_assert(offsetof(RzaMediator, layout_id) == 76);
static_assert(offsetof(RzaMediator, capability) == 80);
static_assert(offsetof(RzaMediator, reserved) == 84);
static_assert(RZA_MEDIATOR_RO == 1u && RZA_MEDIATOR_RW == 2u);
static_assert(RZA_FAULT_MEDIATOR_CONTRACT == 13);
static_assert(RZA_FAULT_CONTEXT_EXHAUSTED == 14);

static uint64_t mediator_by_value(RzaMediator mediator) {
    return mediator.epoch ^ (uint64_t)mediator.capability;
}

int main(void) {
    RezContext runtime = { .next_generation = 1, .crc32c_hw = -1 };
    RezCavity field = {0};
    RezCavity home = {0};
    RezCavity invalid = {0};
    RezCellMed med = {0};
    RzaMediator typed = { .epoch = UINT64_C(0x1234), .capability = RZA_MEDIATOR_RW };
    RezCellMed stale;

    CHECK(mediator_by_value(typed) == UINT64_C(0x1236));
    RezArena misaligned = { .base = misaligned_storage + 1, .cap = 64 };
    void *cell;

    CHECK(rez_deref_cell(med) == NULL);
    CHECK(rez_frame_reset(&runtime, &field, NULL, field_arena, 64));
    CHECK(rez_frame_reset(&runtime, &home, NULL, home_arena, 64));
    cell = rez_cell_z(&field, 8);
    CHECK(cell != NULL);
    med = rez_issue_cell(&field, &home, cell, 8);
    CHECK(rez_issue_cell(&field, &home, cell, 8).cell == cell);
    CHECK(rez_deref_cell(med) == cell);
    CHECK(rez_cell_bounds(med, 0, 8));

    med.owner = NULL;
    CHECK(rez_deref_cell(med) == NULL);
    med = rez_issue_cell(&field, &home, cell, 8);
    med.home = NULL;
    CHECK(rez_deref_cell(med) == NULL);
    med = rez_issue_cell(&field, &home, cell, 8);
    med.cell = NULL;
    CHECK(rez_deref_cell(med) == NULL);

    med = rez_issue_cell(&field, &home, cell, 8);
    med.gen++;
    CHECK(rez_deref_cell(med) == NULL);
    med = rez_issue_cell(&field, &home, cell, 8);
    med.home_gen++;
    CHECK(rez_deref_cell(med) == NULL);
    med = rez_issue_cell(&field, &home, cell, 8);

    CHECK(!rez_cell_bounds(med, UINT64_MAX, 1));
    CHECK(!rez_cell_bounds(med, 0, UINT64_MAX));
    CHECK(rez_arena_alloc_z(&misaligned, 1) == NULL);
    CHECK(!rez_frame_reset(&runtime, &invalid, NULL, misaligned_storage + 1, 64));

    stale = med;
    rez_decay(&runtime, &home);
    CHECK(field.alive);
    CHECK(rez_deref_cell(med) == NULL);
    CHECK(rez_frame_reset(&runtime, &home, NULL, home_arena, 64));
    CHECK(rez_deref_cell(stale) == NULL);
    med = rez_issue_cell(&field, &home, cell, 8);
    stale = med;
    rez_decay(&runtime, &field);
    CHECK(home.alive);
    CHECK(rez_deref_cell(med) == NULL);
    CHECK(rez_frame_reset(&runtime, &field, NULL, field_arena, 64));
    CHECK(rez_deref_cell(stale) == NULL);
    return 0;
}
