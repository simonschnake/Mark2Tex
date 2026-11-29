-- Paragraphs are blocks of their own: inline constructs end with them.

local helpers = require("tests.helpers")
local parse_blocks = require("mark2tex.parse_blocks")

local function tex(markdown)
	return helpers.strip_newlines_at_start_and_end(helpers.transform(markdown))
end

return function(luaunit)
	function test_paragraphs_are_separate_blocks()
		local blocks = parse_blocks("\nFirst line\nsecond line\n\nNext paragraph\n\n\nLast\n")
		local kinds = {}
		for _, block in ipairs(blocks) do kinds[#kinds + 1] = block.type end
		luaunit.assertEquals(table.concat(kinds, " "), "paragraph paragraph paragraph")
		luaunit.assertEquals(blocks[1].content, "\nFirst line\nsecond line\n")
		-- Together they are the text again, so the output keeps its spacing.
		local text = {}
		for _, block in ipairs(blocks) do text[#text + 1] = block.content end
		luaunit.assertEquals(table.concat(text), "\nFirst line\nsecond line\n\nNext paragraph\n\n\nLast\n")
	end

	function test_inline_constructs_end_with_their_paragraph()
		luaunit.assertEquals(tex("*one\n\ntwo*"), "*one\n\ntwo*")
		luaunit.assertEquals(tex("**one\n\ntwo**"), "**one\n\ntwo**")
		luaunit.assertEquals(tex("~~one\n\ntwo~~"), "~~one\n\ntwo~~")
		-- Within a paragraph, they still span lines.
		luaunit.assertEquals(tex("*one\ntwo*"), "\\emph{one\ntwo}")
	end

	-- A backslash ending a paragraph stays TeX's control space, as before.
	function test_a_backslash_at_the_end_of_a_paragraph_stays_tex()
		luaunit.assertEquals(tex("Text\\\n\nNext"), "Text\\\n\nNext")
	end
end
