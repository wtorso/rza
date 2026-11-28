module rez3asm;

import std::core::dstring;

fn void block_loop_binds_parameters_and_edges() @test {
    prepare_checker("mov acc, 0\nmov index, 0\njmp loop(acc, index)\n"
        "loop(current, i):\nadd next, current, i\ninc following, i\n"
        "brnz next, loop(next, following)\njmp done\ndone:\nret\n");
    assert(labels.len() == 2);
    int successor = labels[0].param_block;
    assert(successor > 0);
    assert(blocks[successor].first_param == 0);
    assert(blocks[successor].param_count == 2);
    assert(block_params.len() == 2);
    assert(block_params[0].block == successor);
    assert(block_params[0].value == value_find("current", 0));
    assert(block_params[1].value == value_find("i", 0));
    assert(block_edge_count == 3);
    BlockEdge entry = block_edges[0];
    assert(entry.source == 0 && entry.successor == successor);
    assert(entry.arg_count == 2);
    assert(block_edge_args[entry.first_arg] == value_find("acc", 0));
    assert(block_edge_args[entry.first_arg + 1] == value_find("index", 0));
    free_checker();
}

fn void block_parameters_accept_mixed_integer_interpretations() @test {
    prepare_checker("mov.i8 signed, -1\nmov.u8 unsigned, 255\n"
        "brnz signed, join(unsigned)\njmp join(signed)\n"
        "join(bits):\nprint bits\nret\n");
    ValueId signed = value_find("signed", 0);
    ValueId unsigned = value_find("unsigned", 0);
    ValueId bits = value_find("bits", 0);
    assert(values[signed].scalar_type == ScalarType.I8);
    assert(values[unsigned].scalar_type == ScalarType.U8);
    assert(values[bits].scalar_type == ScalarType.NONE);
    assert(block_params.len() == 1);
    assert(block_edge_count == 2);
    assert(block_edges[0].successor == block_edges[1].successor);
    assert(block_edge_args[block_edges[0].first_arg] == unsigned);
    assert(block_edge_args[block_edges[1].first_arg] == signed);
    free_checker();
}

fn void block_duplicate_parameter_reports_definition_locations() @test {
    prepare_checker("mov current, 0\n");
    assert(!block_validate_params("current", 3));
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 3 && lsp_diags[0].rule == "DUP");
    assert(lsp_diags[0].msg == "duplicate value current; original definition at line 1");
    free_checker();
    prepare_checker("");
    assert(!block_validate_params("current, current", 7));
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 7 && lsp_diags[0].rule == "DUP");
    assert(lsp_diags[0].msg == "duplicate value current; original definition at line 7");
    free_checker();
}

fn void block_forward_edge_checks_argument_count() @test {
    start_invalid_layout("mov acc, 0\njmp loop()\nloop(current):\nprint current\nret\n");
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 2 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "block loop: got 0 arguments, want 1");
    free_checker();
}

fn void block_conditional_fallthrough_is_explicitly_rejected() @test {
    start_invalid_layout("mov flag, 0\nbrz flag, done\nloop(current):\n"
        "jmp done\ndone:\nret\n");
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 3 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "conditional fall-through into parameterized label loop");
    free_checker();
}

fn void block_ordinary_fallthrough_is_explicitly_rejected() @test {
    start_invalid_layout("mov flag, 0\nloop(current):\nret\n");
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 2 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "implicit fall-through into parameterized label loop");
    free_checker();
}

fn void cascade_local_values_cannot_escape() @test {
    start_invalid_layout("cav main, field\nres x, main, 8\nmed x_m, x, main\n"
        "casc c: x_m -> out[main]\nmov local, 41\nendc\nprint local\nret\n");
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 7 && lsp_diags[0].rule == "SCOPE");
    assert(lsp_diags[0].msg == "value local is not visible outside its cascade");
    free_checker();
}

fn void procedure_entry_has_fresh_name_resolution() @test {
    prepare_checker("mov shared, 1\nproc p:\nmov shared, 2\nprint shared\n"
        "ret\nprint shared\n");
    ValueId top = instrs[0].a;
    ValueId local = instrs[1].a;
    assert(top == 0 && local > top);
    assert(values[top].block == 0);
    assert(values[local].block == procs[0].block);
    assert(value_find("shared", 0) == top);
    assert(value_find("shared", procs[0].block) == local);
    free_checker();
}

fn void block_parallel_copy_preserves_a_swap_cycle() @test {
    prepare_checker("mov left, 1\nmov right, 2\nmov steps, 0\n"
        "jmp loop(left, right, steps)\nloop(a, b, n):\ninc next_n, n\n"
        "slt more, next_n, 3\nbrnz more, loop(b, a, next_n)\nret\n");
    int successor = labels[0].param_block;
    Instr* edge = &instrs[7];
    assert(edge.op == Op.BRNZ);
    block_emit_edge = edge.x;
    block_emit_indent = 0;
    Output out;
    out.init(512, 512);
    emit_block_arguments(&out, edge.block, successor);
    ValueId a = value_find("a", 0);
    ValueId b = value_find("b", 0);
    ValueId n = value_find("n", 0);
    ValueId next_n = value_find("next_n", 0);
    DString expected = dstring::new(workmem);
    defer expected.free();
    expected.appendf("{\n    int64_t b0 = %s;\n", value_cname(b));
    expected.appendf("    int64_t b1 = %s;\n", value_cname(a));
    expected.appendf("    %s = b0;\n    %s = b1;\n", value_cname(a), value_cname(b));
    expected.appendf("    %s = %s;\n}\n", value_cname(n), value_cname(next_n));
    assert(!out.overflow);
    assert(out.str_view() == expected.str_view());
    free_checker();
}
