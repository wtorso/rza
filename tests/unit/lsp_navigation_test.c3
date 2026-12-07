module rez3asm;

fn void test_nav_utf16_bmp_boundaries() @test {
	test::eq(nav_utf16_to_byte("A€B", 0)!!, 0);
	test::eq(nav_utf16_to_byte("A€B", 1)!!, 1);
	test::eq(nav_utf16_to_byte("A€B", 2)!!, 4);
	test::eq(nav_utf16_to_byte("A€B", 3)!!, 5);
	test::eq(@catch(nav_utf16_to_byte("A€B", 4)), NOT_FOUND);
	test::eq(nav_byte_to_utf16("A€B", 4)!!, 2);
	test::eq(nav_byte_to_utf16("A€B", 5)!!, 3);
	test::eq(@catch(nav_byte_to_utf16("A€B", 2)), NOT_FOUND);
}

fn void test_nav_utf16_non_bmp_boundaries() @test {
	test::eq(nav_utf16_to_byte("😀x", 0)!!, 0);
	test::eq(nav_utf16_to_byte("😀x", 2)!!, 4);
	test::eq(nav_utf16_to_byte("😀x", 3)!!, 5);
	test::eq(@catch(nav_utf16_to_byte("😀x", 1)), NOT_FOUND);
	test::eq(nav_byte_to_utf16("😀x", 4)!!, 2);
	test::eq(nav_byte_to_utf16("😀x", 5)!!, 3);
	test::eq(@catch(nav_byte_to_utf16("😀x", 2)), NOT_FOUND);
}

fn void test_nav_value_uses_checker_identity() @test {
	String source = "mov shared, 1\nadd sum, shared, 2\nprint sum\nret\n";
	prepare_checker(source);
	lsp_doc_write(0, "file:///navigation-unit.rza", source, 1);
	NavPosition pos = { .doc_index = 0, .line = 1 };
	assert(nav_line_bounds(source, pos.line, &pos.line_start, &pos.line_end));
	pos.word_start = pos.line_start + 9;
	pos.word_end = pos.word_start + 6;
	pos.cursor = pos.word_end;
	NavSymbol symbol = nav_resolve(&pos);
	test::eq(nav_symbol_name(symbol), "shared");
	test::eq(symbol.line, 1);
	test::eq(symbol.aux, 4);
	lsp_docs[0].used = false;
	free_checker();
}

fn void test_nav_procedure_value_model_locations() @test {
	String source = "mov a, 40\nmov b, 2\nproc add(a, b):\n"
		"    add sum, a, b\n    ret sum\ncall result, add(a, b)\nprint result\nret\n";
	prepare_checker(source);
	int formal = value_find("a", procs[0].block);
	int result = value_find("result", 0);
	test::eq(proc_value_param(formal, 1), 0);
	test::eq(nav_value_model_line(formal), 3);
	test::eq(nav_value_definition_column("proc add(a, b):", formal), 9);
	test::eq(nav_value_model_line(result), 6);
	test::eq(nav_value_definition_column("call result, add(a, b)", result), 5);
	NavSymbol symbol = { .kind = NavKind.VALUE, .index = formal, .line = 3 };
	test::eq(nav_value_hover(symbol).contains("procedure parameter"), true);
	free_checker();
}

fn NavPosition nav_unit_position(int line, int column) {
	NavPosition pos = { .doc_index = 0, .line = line };
	String text = lsp_doc_text(0);
	assert(nav_line_bounds(text, line, &pos.line_start, &pos.line_end));
	pos.word_start = pos.line_start + column;
	pos.word_end = pos.word_start;
	while (pos.word_end < pos.line_end && nav_word_char(text[pos.word_end])) pos.word_end++;
	pos.cursor = pos.word_end;
	return pos;
}

fn void test_nav_symbolic_formals_use_procedure_and_layout_identity() @test {
	String source = "layout Entry: value:i64\n"
		"proc first(med input_m:rw:Entry):\n"
		"    load vv0, [input_m + 0].value\n"
		"    ret\n"
		"proc second(med input_m:ro:Entry):\n"
		"    load vv1, [input_m + 0].value\n"
		"    ret\nret\n";
	prepare_checker(source);
	lsp_doc_write(0, "file:///symbolic-navigation-unit.rza", source, 1);
	int first = find_med("input_m", 1);
	int second = find_med("input_m", 2);
	assert(first >= 0 && second >= 0 && first != second);
	NavPosition pos = nav_unit_position(1, 15);
	NavSymbol symbol = nav_resolve(&pos);
	test::eq(symbol.kind, NavKind.MED);
	test::eq(symbol.index, first);
	test::eq(symbol.line, 2);
	test::eq(nav_hover_text(symbol).contains("procedure parameter"), true);
	pos = nav_unit_position(2, 15);
	test::eq(nav_resolve(&pos).index, first);
	pos = nav_unit_position(5, 15);
	test::eq(nav_resolve(&pos).index, second);
	pos = nav_unit_position(2, 28);
	symbol = nav_resolve(&pos);
	test::eq(symbol.kind, NavKind.FIELD);
	test::eq(symbol.index, find_layout_field(0, "value"));
	test::eq(symbol.aux, 0);
	test::eq(nav_hover_text(symbol).contains("i64 field of `Entry`"), true);
	lsp_docs[0].used = false;
	free_checker();
}
