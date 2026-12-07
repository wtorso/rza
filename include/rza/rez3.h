/*
 * RZA fixed-storage runtime core.
 * C23: no heap allocation; every arena belongs to its caller.
 */
#ifndef REZ3_H
#define REZ3_H

#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define REZ_ALIGNMENT 16ULL

typedef struct {
    char *base;
    uint64_t used;
    uint64_t cap;
} RezArena;

typedef struct RezCavity {
    struct RezCavity *parent;
    uint32_t generation;
    bool alive;
    RezArena arena;
} RezCavity;

typedef struct {
    uint32_t next_generation;
    int32_t crc32c_hw;
} RezContext;

static_assert(REZ_ALIGNMENT == 16);
static_assert(sizeof(uint32_t) == 4);
static_assert(sizeof(uint64_t) == 8);

[[maybe_unused]] static void rez_decay(RezContext *runtime, RezCavity *cavity) {
    if (cavity == NULL) return;
    assert(runtime != NULL);
    assert(cavity->arena.used <= cavity->arena.cap);
    cavity->alive = false;
    cavity->generation = runtime->next_generation;
    cavity->arena.base = NULL;
    cavity->arena.used = 0;
    cavity->arena.cap = 0;
    assert(!cavity->alive);
    assert(cavity->arena.base == NULL);
}

[[maybe_unused]] static bool rez_frame_reset(
    RezContext *runtime,
    RezCavity *cavity,
    RezCavity *parent,
    char *base,
    uint64_t cap
) {
    if (runtime == NULL) return false;
    if (cavity == NULL) return false;
    if (base == NULL) return false;
    if ((uintptr_t)base % REZ_ALIGNMENT != 0) return false;
    if (cap == 0) return false;
    if (runtime->next_generation == 0) return false;
    if (runtime->next_generation == UINT32_MAX) return false;
    assert(cavity != parent);
    cavity->parent = parent;
    cavity->generation = runtime->next_generation++;
    cavity->alive = true;
    cavity->arena.base = base;
    cavity->arena.used = 0;
    cavity->arena.cap = cap;
    assert(cavity->generation != 0);
    assert(cavity->generation != UINT32_MAX);
    assert(cavity->arena.used == 0);
    return true;
}

[[maybe_unused]] static RezCavity *rez_cav_enter(
    RezContext *runtime,
    RezCavity *cavity,
    RezCavity *parent,
    char *base,
    uint64_t cap
) {
    if (cavity == NULL) return NULL;
    if (cavity->alive) return NULL;
    if (!rez_frame_reset(runtime, cavity, parent, base, cap)) return NULL;
    assert(cavity->alive);
    assert(cavity->arena.base == base);
    return cavity;
}

[[maybe_unused]] static void *rez_arena_alloc_z(RezArena *arena, uint64_t size) {
    uint64_t start;
    if (arena == NULL) return NULL;
    if (arena->base == NULL) return NULL;
    if ((uintptr_t)arena->base % REZ_ALIGNMENT != 0) return NULL;
    assert(arena->used <= arena->cap);
    if (arena->used > UINT64_MAX - (REZ_ALIGNMENT - 1)) return NULL;
    start = (arena->used + REZ_ALIGNMENT - 1) & ~(REZ_ALIGNMENT - 1);
    if (start > arena->cap) return NULL;
    if (size > arena->cap - start) return NULL;
    arena->used = start + size;
    assert(arena->used <= arena->cap);
    return arena->base + start;
}

[[maybe_unused]] static void *rez_cell_z(RezCavity *cavity, uint64_t size) {
    void *cell;
    if (cavity == NULL) return NULL;
    if (!cavity->alive) return NULL;
    if (size > SIZE_MAX) return NULL;
    cell = rez_arena_alloc_z(&cavity->arena, size);
    if (cell != NULL) memset(cell, 0, (size_t)size);
    if (cell != NULL) assert(cavity->alive);
    return cell;
}

#endif
