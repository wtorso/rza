module rez3asm;

import std::io::file;
import std::io::path;

const String LIBRARY_TEST_DIR = "build/library-artifact-test";
const String LIBRARY_TEST_C = "build/library-artifact-test/name.c";
const String LIBRARY_TEST_H = "build/library-artifact-test/name.h";
const String LIBRARY_TEST_SOURCE = "res x, field, 8\nmed x_m, x, field\n"
    "proc add(a, b):\n    add result, a, b\n    ret result\n"
    "acasc work: x_m -> out\n    load value, [x_m + 0]\nendc\n"
    "med out_m, out, field\nret\n";

fn String library_test_read(String name) {
    return (String)file::load_temp(name)!!;
}

fn void library_test_remove_tree() {
    Path directory = path::tnew(LIBRARY_TEST_DIR)!!;
    if (path::exists(directory)) path::rmtree(directory)!!;
}

fn void library_test_begin() {
    init_workmem();
    library_test_fs_reset();
    library_test_remove_tree();
    path::mkdir(path::tnew(LIBRARY_TEST_DIR)!!, true)!!;
}

fn void library_test_end() {
    library_test_fs_reset();
    library_test_remove_tree();
}

fn void library_test_sentinels() {
    file::save(LIBRARY_TEST_C, "old C\n")!!;
    file::save(LIBRARY_TEST_H, "old header\n")!!;
}

fn void library_test_assert_sentinels() {
    assert(library_test_read(LIBRARY_TEST_C) == "old C\n");
    assert(library_test_read(LIBRARY_TEST_H) == "old header\n");
}

fn ulong library_test_bit(int call) {
    assert(call > 0 && call <= 64);
    return (ulong)1 << (call - 1);
}

fn void library_header_path_replaces_only_final_c() @test {
    init_workmem();
    assert(library_header_path("name.c") == "name.h");
    assert(library_header_path("name.rza.c") == "name.rza.h");
    assert(library_header_path("dir/name") == "dir/name.h");
    assert(library_header_path("dir.c/name") == "dir.c/name.h");
}

fn void library_header_contains_complete_public_contract() @test {
    prepare_checker(LIBRARY_TEST_SOURCE);
    g_lib_mode = true;
    String header = emit_library_header();
    String generated = emit("name.rza.h");
    assert(header.starts_with("/* Source-SHA256: "));
    assert(header.contains("#ifndef RZA_GENERATED_"));
    assert(header.contains("#include \"rez3ext.h\""));
    assert(header.contains("typedef struct { RezCellMed meds[1]; } AcState_1;"));
    assert(header.contains("typedef struct RzaContext {"));
    assert(header.contains("    RezContext g_runtime;"));
    assert(header.contains("    void *c_x;"));
    assert(header.contains("    AcState_1 ac_state_1;"));
    assert(header.contains("    RezAsyncQueue g_async;"));
    assert(header.contains("RzaResult rza_add(RzaContext *ctx, int64_t v0,"));
    assert(header.contains("int64_t v1, int64_t *rza_result);"));
    assert(header.contains("void rza_context_init(RzaContext *ctx);"));
    assert(header.contains("RzaResult rza_context_reset(RzaContext *ctx);"));
    assert(header.contains("RzaResult rza_boot(RzaContext *ctx);"));
    assert(header.contains("RzaMediator rza_med_x_m(RzaContext *ctx);"));
    assert(header.contains("RzaMediator rza_med_ro(RzaMediator mediator);"));
    assert(header.contains("RzaAwaitResult rza_await(RzaContext *ctx);"));
    assert(header.contains("void *rza_deref_cell(RzaContext *ctx, RzaMediator mediator);"));
    assert(generated.contains("#include \"name.rza.h\""));
    assert(!generated.contains("#include \"rez3ext.h\""));
    assert(!generated.contains("typedef struct RzaContext {"));
    free_checker();
}

fn void library_pair_save_replaces_both_outputs() @test {
    library_test_begin();
    defer library_test_end();
    library_test_sentinels();
    save_library_pair(LIBRARY_TEST_C, "new C\n", "new header\n")!!;
    assert(library_test_read(LIBRARY_TEST_C) == "new C\n");
    assert(library_test_read(LIBRARY_TEST_H) == "new header\n");
}

fn void library_pair_c_save_failure_preserves_outputs() @test {
    library_test_begin();
    defer library_test_end();
    library_test_sentinels();
    library_test_fs_fail_saves(library_test_bit(1));
    test::@error(save_library_pair(LIBRARY_TEST_C, "new C\n", "new header\n"),
        LIBRARY_PAIR_WRITE_ERROR);
    library_test_assert_sentinels();
}

fn void library_pair_header_save_failure_preserves_outputs() @test {
    library_test_begin();
    defer library_test_end();
    library_test_sentinels();
    library_test_fs_fail_saves(library_test_bit(2));
    test::@error(save_library_pair(LIBRARY_TEST_C, "new C\n", "new header\n"),
        LIBRARY_PAIR_WRITE_ERROR);
    library_test_assert_sentinels();
}

fn void library_pair_backup_failure_restores_outputs() @test {
    library_test_begin();
    defer library_test_end();
    library_test_sentinels();
    library_test_fs_fail_moves(library_test_bit(2));
    test::@error(save_library_pair(LIBRARY_TEST_C, "new C\n", "new header\n"),
        LIBRARY_PAIR_WRITE_ERROR);
    library_test_assert_sentinels();
}

fn void library_pair_install_failure_rolls_back_outputs() @test {
    library_test_begin();
    defer library_test_end();
    library_test_sentinels();
    library_test_fs_fail_moves(library_test_bit(4));
    test::@error(save_library_pair(LIBRARY_TEST_C, "new C\n", "new header\n"),
        LIBRARY_PAIR_WRITE_ERROR);
    library_test_assert_sentinels();
}

fn void library_pair_rollback_move_failure_is_distinct() @test {
    library_test_begin();
    defer library_test_end();
    library_test_sentinels();
    library_test_fs_fail_moves(library_test_bit(4) | library_test_bit(5));
    test::@error(save_library_pair(LIBRARY_TEST_C, "new C\n", "new header\n"),
        LIBRARY_PAIR_ROLLBACK_ERROR);
    assert(library_test_read(LIBRARY_TEST_H) == "old header\n");
    assert(!file::exists(LIBRARY_TEST_C) || library_test_read(LIBRARY_TEST_C) != "new C\n");
}

fn void library_pair_rollback_remove_failure_is_distinct() @test {
    library_test_begin();
    defer library_test_end();
    library_test_sentinels();
    library_test_fs_fail_moves(library_test_bit(4));
    library_test_fs_fail_removes(library_test_bit(1));
    test::@error(save_library_pair(LIBRARY_TEST_C, "new C\n", "new header\n"),
        LIBRARY_PAIR_ROLLBACK_ERROR);
    assert(library_test_read(LIBRARY_TEST_H) == "old header\n");
}
