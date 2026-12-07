module rez3asm;

fn void expect_value_cfg_error(String source, int line, String name, int definition_line) {
    start_invalid_layout(source);
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == line && lsp_diags[0].rule == "SCOPE");
    String message = string::tformat(
        "value %s is not defined on every path (definition at line %d)",
        name, definition_line);
    assert(lsp_diags[0].msg == message);
    free_checker();
}

fn void top_level_value_requires_definition_on_every_path() @test {
    expect_value_cfg_error("mov flag, 0\nbrnz flag, defined\njmp join\n"
        "defined:\nmov branch_local, 42\njoin:\nprint branch_local\nret\n",
        7, "branch_local", 5);
}

fn void procedure_value_requires_definition_on_every_path() @test {
    expect_value_cfg_error("proc work:\nmov flag, 0\nbrnz flag, defined\n"
        "jmp join\ndefined:\nmov local, 42\njoin:\nprint local\nret\ncall work\nret\n",
        8, "local", 6);
}

fn void cascade_value_requires_definition_on_every_path() @test {
    expect_value_cfg_error("res x, field, 8\nmed x_m, x, field\n"
        "casc c: x_m -> out[field]\nmov flag, 0\nbrnz flag, defined\n"
        "jmp join\ndefined:\nmov local, 42\njoin:\nprint local\nendc\nret\n",
        10, "local", 8);
}

fn void async_capture_requires_definition_at_enqueue() @test {
    expect_value_cfg_error("res x, field, 8\nmed x_m, x, field\n"
        "mov flag, 0\nbrnz flag, defined\njmp ready\ndefined:\nmov outer, 42\n"
        "ready:\nacasc c: x_m -> out\nprint outer\nendc\nawait done\nret\n",
        10, "outer", 7);
}

fn void block_parameter_cycles_remain_valid() @test {
    prepare_checker("mov first, 1\nmov second, 2\nmov third, 3\n"
        "jmp loop(first, second, third)\nloop(a, b, c):\n"
        "brnz a, loop(b, c, a)\nret\n");
    assert(block_edges[1].successor == block_edges[0].successor);
    assert(block_edges[1].arg_count == 3);
    free_checker();
}

fn void block_arguments_can_be_defined_on_distinct_predecessors() @test {
    prepare_checker("mov flag, 0\nmov left, 1\nbrnz flag, join(left)\n"
        "mov right, 2\njmp join(right)\njoin(value):\nprint value\nret\n");
    free_checker();
}

fn void unreachable_value_uses_keep_existing_acceptance() @test {
    prepare_checker("mov flag, 0\njmp done\ndefined:\nmov local, 42\n"
        "join:\nprint local\ndone:\nret\n");
    free_checker();
}

fn void conditional_mediator_construction_remains_a_runtime_rule() @test {
    prepare_checker("res x, field, 16\nmed x_m, x, field\n"
        "casc c: x_m -> out[field]\nmov zero, 0\nbrz zero, skip_view()\n"
        "view local_m, x_m, 0, 8\nskip_view():\nload result, [local_m + 0]\n"
        "endc\nret\n");
    free_checker();
}

fn void first_instruction_formal_use_is_an_entry_definition() @test {
    prepare_checker("proc id(a):\nret a\nmov input, 42\ncall result, id(input)\n"
        "print result\nret\n");
    assert(verify_definition[proc_params[0].value] == -1);
    assert(verify_param_entry[proc_params[0].value] == 1);
    free_checker();
}

fn void async_capture_of_a_formal_is_an_entry_read() @test {
    prepare_checker("res x, field, 8\nmed x_m, x, field\n"
        "proc capture(a):\nacasc c: x_m -> out\nprint a\nendc\nret\n"
        "mov input, 42\ncall capture(input)\nawait done\nret\n");
    assert(verify_param_entry[proc_params[0].value] == 1);
    free_checker();
}

fn void branch_only_call_actual_requires_definition_on_every_path() @test {
    expect_value_cfg_error("proc id(a):\nret a\nmov flag, 0\nbrnz flag, defined\n"
        "jmp join\ndefined:\nmov actual, 42\njoin:\ncall id(actual)\nret\n",
        9, "actual", 7);
}

fn void branch_only_call_result_requires_definition_on_every_path() @test {
    expect_value_cfg_error("proc answer():\nmov value, 42\nret value\n"
        "mov flag, 0\nbrnz flag, defined\njmp join\ndefined:\n"
        "call result, answer()\njoin:\nprint result\nret\n",
        10, "result", 8);
}

fn void branch_only_return_source_requires_definition_on_every_path() @test {
    expect_value_cfg_error("proc choose():\nmov flag, 0\nbrnz flag, defined\n"
        "jmp join\ndefined:\nmov result, 42\njoin:\nret result\ncall choose\nret\n",
        8, "result", 6);
}

fn void call_results_dominate_through_joins_cycles_and_repeated_calls() @test {
    prepare_checker("proc id(a):\nret a\nmov flag, 0\nmov left, 1\nmov right, 2\n"
        "brnz flag, join(right)\njmp join(left)\njoin(actual):\n"
        "call next, id(actual)\nprint next\nbrnz next, join(next)\n"
        "call last, id(next)\nprint last\nret\n");
    free_checker();
}

fn void call_result_use_before_its_definition_is_rejected() @test {
    prepare_checker("proc id(a):\nret a\nmov input, 7\ncall result, id(input)\n"
        "print result\nret\n");
    Instr call = instrs[2];
    instrs[2] = instrs[3];
    instrs[3] = call;
    verify_model();
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 5 && lsp_diags[0].rule == "SCOPE");
    assert(lsp_diags[0].msg ==
        "value result is not defined on every path (definition at line 4)");
    free_checker();
}

fn void verifier_rejects_invalid_cell_home() @test {
    prepare_checker("cav main, field\nres x, main, 8\nret\n");
    cells[0].home = (int)frames.len();
    verify_model();
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 2 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "cell x has invalid home frame");
    free_checker();
}

fn void verifier_rejects_view_lifetime_mismatch() @test {
    prepare_checker("res x, field, 8\nmed x_m, x, field\n"
        "view nested_m, x_m, 0, 4\nret\n");
    meds[1].gen++;
    verify_model();
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 3 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "view nested_m does not preserve source mediator metadata");
    free_checker();
}

fn void dynamic_views_do_not_bypass_cfg_verification() @test {
    expect_value_cfg_error("res raw, field, 16\nmed raw_m, raw, field\n"
        "mov length, 8\nview dynamic_m, raw_m, 0, length\n"
        "view nested_m, dynamic_m, 0, 4\nmov flag, 0\nbrnz flag, defined\n"
        "jmp join\ndefined:\nmov branch_local, 42\njoin:\nprint branch_local\nret\n",
        12, "branch_local", 10);
}

fn void verifier_rejects_invalid_view_extent() @test {
    prepare_checker("res raw, field, 16\nmed raw_m, raw, field\n"
        "mov length, 8\nview dynamic_m, raw_m, 0, length\nret\n");
    meds[1].extent = -2;
    verify_model();
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 4 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "view dynamic_m has invalid extent");
    free_checker();
}

fn void self_comparison_still_requires_defined_sources() @test {
    expect_value_cfg_error("mov flag, 0\nbrnz flag, defined\njmp join\n"
        "defined:\nmov branch_local, 42\njoin:\n"
        "slt zero, branch_local, branch_local\nprint zero\nret\n",
        7, "branch_local", 5);
}

fn void async_self_comparison_capture_requires_definition() @test {
    expect_value_cfg_error("res x, field, 8\nmed x_m, x, field\n"
        "mov flag, 0\nbrnz flag, defined\njmp ready\ndefined:\nmov outer, 42\n"
        "ready:\nacasc c: x_m -> out\nslt zero, outer, outer\nendc\nawait done\nret\n",
        10, "outer", 7);
}

fn void unreachable_sync_outer_read_keeps_existing_acceptance() @test {
    prepare_checker("res x, field, 8\nmed x_m, x, field\n"
        "mov flag, 0\nbrnz flag, defined\njmp ready\ndefined:\nmov outer, 42\n"
        "ready:\ncasc c: x_m -> out[field]\njmp skip\nprint outer\n"
        "skip:\nendc\nret\n");
    free_checker();
}

fn void unreachable_cascade_header_keeps_existing_acceptance() @test {
    prepare_checker("res x, field, 8\nmed x_m, x, field\n"
        "mov flag, 0\njmp done\ndefined:\nmov outer, 42\n"
        "casc c: x_m -> out[field]\nprint outer\nendc\ndone:\nret\n");
    free_checker();
}

fn void unreachable_async_body_capture_is_still_an_enqueue_read() @test {
    expect_value_cfg_error("res x, field, 8\nmed x_m, x, field\n"
        "mov flag, 0\nbrnz flag, defined\njmp ready\ndefined:\nmov outer, 42\n"
        "ready:\nacasc c: x_m -> out\njmp skip\nprint outer\nskip:\n"
        "endc\nawait done\nret\n",
        11, "outer", 7);
}

fn void expect_verify_matrix_error(String message) {
    verify_model();
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].rule == "STRUCT" && lsp_diags[0].msg == message);
    free_checker();
}

fn void verifier_rejects_formal_root_in_concrete_cell_inventory() @test {
    prepare_checker("res raw, field, 8\nmed raw_m, raw, field\n"
        "proc consume(med input_m:ro):\nret\ncall consume(raw_m)\nret\n");
    int formal = find_med("input_m", 1);
    assert(formal >= 0 && meds[formal].cell == -1);
    assert(cells[0].med_count == 1 && cells[0].med_idxs[0] == 0);
    cells[0].med_idxs[0] = formal;
    expect_verify_matrix_error("cell raw has invalid mediator inventory");
}

fn void verifier_rejects_overlapping_mixed_call_argument_ranges() @test {
    prepare_checker("layout Entry: value:i64\nres entries, field, Entry[8]\n"
        "med entries_m, entries, field\nview head_m, entries_m, 0, 4\n"
        "view tail_m, entries_m, 4, 4\n"
        "proc consume(tag, med left_m:ro:Entry, med right_m:ro:Entry):\nret\n"
        "mov tag, 1\ncall consume(tag, head_m, tail_m)\n"
        "call consume(tag, tail_m, head_m)\nret\n");
    int first = -1;
    int second = -1;
    for (sz i = 0; i < instrs.len(); i++) {
        if (instrs[i].op != Op.CALL || instrs[i].func != 0) continue;
        if (first < 0) {
            first = (int)i;
        } else {
            second = (int)i;
        }
    }
    assert(first >= 0 && second >= 0 && call_arg_count == 6);
    assert(instrs[first].b == 0 && instrs[second].b == 3);
    instrs[second].b = instrs[first].b;
    expect_verify_matrix_error("invalid call argument range");
}

fn void prepare_proc_capability_matrix() {
    prepare_checker("res a, field, 8\nres b, field, 8\n"
        "med a_m, a, field\nmed b_m, b, field\n"
        "casc local: a_m -> local_out[field]\nview local_view_m, a_m, 0, 1\nendc\n"
        "proc leaf(tag)(a_m:ro, b_m:rw):\nret\n"
        "proc caller(tag)(a_m:rw, b_m:rw):\ncall leaf(tag)\nret\n"
        "mov tag, 1\ncall caller(tag)\nret\n");
    assert(procs.len() == 2 && procs[0].med_count == 2);
}

fn void verifier_rejects_duplicate_global_capabilities_on_forwarding_call() @test {
    prepare_proc_capability_matrix();
    procs[0].med_idxs[1] = procs[0].med_idxs[0];
    expect_verify_matrix_error("invalid procedure capability");
}

fn void verifier_rejects_cascade_local_view_as_global_capability() @test {
    prepare_proc_capability_matrix();
    int local = find_med("local_view_m", 0);
    assert(local >= 0 && meds[local].scope == 0 && meds[local].cascade >= 0);
    procs[0].med_idxs[1] = local;
    procs[0].med_write[1] = false;
    expect_verify_matrix_error("invalid procedure capability");
}

fn void verifier_rejects_duplicate_formal_and_global_cascade_inputs() @test {
    prepare_checker("res a, field, 8\nres b, field, 8\n"
        "med a_m, a, field\nmed b_m, b, field\n"
        "proc consume(med input_m:rw)(a_m:ro, b_m:ro):\n"
        "casc combine: input_m, a_m, b_m -> out[field]\nendc\nret\n"
        "call consume(a_m)\nret\n");
    assert(cascades.len() == 1 && cascades[0].med_count == 3);
    int duplicate = cascades[0].med_idxs[1];
    cascades[0].med_idxs[2] = duplicate;
    cascades[0].med_names[2] = meds[duplicate].name;
    expect_verify_matrix_error("invalid cascade input mediator");
}
