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
