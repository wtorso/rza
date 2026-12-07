module rez3asm;

import libc;
import std::core::dstring;
import std::io::file;
import std::os;

excuse LIBRARY_PAIR_WRITE_ERROR;
excuse LIBRARY_PAIR_ROLLBACK_ERROR;

extern fn CInt _wrename(WString old_name, WString new_name) @feat(WIN32);

ulong library_test_save_calls @feat(TESTING);
ulong library_test_move_calls @feat(TESTING);
ulong library_test_remove_calls @feat(TESTING);
ulong library_test_save_failures @feat(TESTING);
ulong library_test_move_failures @feat(TESTING);
ulong library_test_remove_failures @feat(TESTING);

fn void library_test_fs_reset() @feat(TESTING) {
    library_test_save_calls = 0;
    library_test_move_calls = 0;
    library_test_remove_calls = 0;
    library_test_save_failures = 0;
    library_test_move_failures = 0;
    library_test_remove_failures = 0;
}

fn void library_test_fs_fail_saves(ulong mask) @feat(TESTING) {
    library_test_save_failures = mask;
}

fn void library_test_fs_fail_moves(ulong mask) @feat(TESTING) {
    library_test_move_failures = mask;
}

fn void library_test_fs_fail_removes(ulong mask) @feat(TESTING) {
    library_test_remove_failures = mask;
}

fn String library_header_path(String c_path) {
    assert(c_path.len > 0);
    if (c_path.ends_with(".c")) {
        return string::tformat("%s.h", c_path[:c_path.len - 2]);
    }
    return string::tformat("%s.h", c_path);
}

fn String library_header_basename(String c_path) {
    String header = library_header_path(c_path);
    sz start = 0;
    for (sz i = 0; i < header.len; i++) {
        if (header[i] == '/' || header[i] == '\\') start = i + 1;
    }
    return header[start..];
}

fn uint library_process_id() {
    $if env::WIN32:
        return win32::getCurrentProcessId();
    $else
        return (uint)posix::getpid();
    $endif
}

fn String library_sibling_path(String path, String role) {
    return string::tformat("%s.rza-%d.%s", path, library_process_id(), role);
}

fn void? library_fs_save(String path, String contents) {
    $if env::TESTING:
        library_test_save_calls++;
        if (library_test_save_failures & ((ulong)1 << (library_test_save_calls - 1))) {
            return LIBRARY_PAIR_WRITE_ERROR~;
        }
    $endif
    if (catch err = file::save(path, contents)) return LIBRARY_PAIR_WRITE_ERROR~;
}

fn void? library_fs_move(String from, String to) {
    $if env::TESTING:
        library_test_move_calls++;
        if (library_test_move_failures & ((ulong)1 << (library_test_move_calls - 1))) {
            return LIBRARY_PAIR_WRITE_ERROR~;
        }
    $endif
    $if env::WIN32:
        CInt result = _wrename(from.to_temp_wstring()!, to.to_temp_wstring()!);
    $else
        CInt result = libc::rename(from.zstr_tcopy(), to.zstr_tcopy());
    $endif
    if (result != 0) return LIBRARY_PAIR_WRITE_ERROR~;
}

fn void? library_fs_remove(String path) {
    $if env::TESTING:
        library_test_remove_calls++;
        if (library_test_remove_failures & ((ulong)1 << (library_test_remove_calls - 1))) {
            return LIBRARY_PAIR_WRITE_ERROR~;
        }
    $endif
    if (catch err = file::delete(path)) return LIBRARY_PAIR_WRITE_ERROR~;
}

struct LibraryPairTransaction {
    String c_path;
    String h_path;
    String c_temp;
    String h_temp;
    String c_backup;
    String h_backup;
    bool c_backed_up;
    bool h_backed_up;
    bool c_installed;
}

fn void library_pair_cleanup_file(String path) {
    if (!file::exists(path)) return;
    (void)library_fs_remove(path);
}

fn void library_pair_cleanup_temps(LibraryPairTransaction* tx) {
    library_pair_cleanup_file(tx.c_temp);
    library_pair_cleanup_file(tx.h_temp);
}

fn bool library_pair_rollback(LibraryPairTransaction* tx) {
    bool restored = true;
    if (tx.c_installed) {
        if (catch err = library_fs_remove(tx.c_path)) {
            restored = false;
        } else {
            tx.c_installed = false;
        }
    }
    if (tx.c_backed_up) {
        if (catch err = library_fs_move(tx.c_backup, tx.c_path)) {
            restored = false;
        } else {
            tx.c_backed_up = false;
        }
    }
    if (tx.h_backed_up) {
        if (catch err = library_fs_move(tx.h_backup, tx.h_path)) {
            restored = false;
        } else {
            tx.h_backed_up = false;
        }
    }
    return restored;
}

fn void? library_pair_commit(LibraryPairTransaction* tx, String c_code, String header_code) {
    library_fs_save(tx.c_temp, c_code)!;
    library_fs_save(tx.h_temp, header_code)!;
    library_pair_cleanup_file(tx.c_backup);
    library_pair_cleanup_file(tx.h_backup);
    bool c_exists = file::exists(tx.c_path);
    bool h_exists = file::exists(tx.h_path);
    if (c_exists) {
        library_fs_move(tx.c_path, tx.c_backup)!;
        tx.c_backed_up = true;
    }
    if (h_exists) {
        library_fs_move(tx.h_path, tx.h_backup)!;
        tx.h_backed_up = true;
    }
    library_fs_move(tx.c_temp, tx.c_path)!;
    tx.c_installed = true;
    library_fs_move(tx.h_temp, tx.h_path)!;
    library_pair_cleanup_file(tx.c_backup);
    library_pair_cleanup_file(tx.h_backup);
}

fn void? save_library_pair(String c_path, String c_code, String header_code) {
    if (c_path.len == 0) return LIBRARY_PAIR_WRITE_ERROR~;
    String h_path = library_header_path(c_path);
    LibraryPairTransaction tx = {
        .c_path = c_path,
        .h_path = h_path,
        .c_temp = library_sibling_path(c_path, "tmp"),
        .h_temp = library_sibling_path(h_path, "tmp"),
        .c_backup = library_sibling_path(c_path, "bak"),
        .h_backup = library_sibling_path(h_path, "bak"),
    };
    defer library_pair_cleanup_temps(&tx);
    if (catch err = library_pair_commit(&tx, c_code, header_code)) {
        if (!library_pair_rollback(&tx)) return LIBRARY_PAIR_ROLLBACK_ERROR~;
        return LIBRARY_PAIR_WRITE_ERROR~;
    }
}

fn String library_header_guard() {
    String digits = "0123456789ABCDEF";
    DString guard = dstring::new(workmem);
    guard.append_string("RZA_GENERATED_");
    foreach (byte : source_hash) {
        guard.append(digits[(byte >> 4) & 0x0f]);
        guard.append(digits[byte & 0x0f]);
    }
    guard.append_string("_H");
    return guard.str_view();
}

fn String emit_library_header() {
    assert(g_lib_mode);
    Output out;
    out.init(4096, OUTPUT_BYTES_MAX);
    String guard = library_header_guard();
    out.append_string("/* Source-SHA256: ");
    foreach (byte : source_hash) out.appendf("%02x", (uint)byte);
    out.append_string(" */\n");
    out.append_string("/* Generated by rez3asm (C3) — REZ3-ASM -> C23 */\n");
    out.appendf("#ifndef %s\n#define %s\n\n", guard, guard);
    out.append_string("#include \"rez3ext.h\"\n\n");
    emit_context_definition(&out);
    emit_library_public_declarations(&out);
    out.appendf("\n#endif /* %s */\n", guard);
    if (out.overflow) {
        viol(0, "STRUCT", "generated header exceeds static budget");
        return "";
    }
    return out.str_view();
}
