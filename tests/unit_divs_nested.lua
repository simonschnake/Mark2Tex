-- Div fences inside list items and blockquotes.

local core = require("mark2tex.core")
local parse = require("mark2tex.parse")
local write = require("mark2tex.write")
local lecture = require("mark2tex.lecture")
local helpers = require("tests.helpers")

local function tex(markdown, overrides)
	local config = assert(core.resolve_config(overrides or {}))
	local ast = parse(markdown, config, "notes.md")
	if config.profile then ast = lecture.structure(ast, config) end
	return helpers.strip_newlines_at_start_and_end(write(ast, config))
end

local INSTRUCTOR = { audience = "instructor" }

return function(luaunit)
	-- An item of nothing but a hidden div goes, bullet and all.
	function test_an_instructor_only_list_item_disappears_for_students()
		local markdown = "- For everyone\n- ::: instructor\n  Instructor only\n  :::\n- Also for everyone\n"
		luaunit.assertEquals(tex(markdown),
			"\\begin{itemize}\n\\item For everyone\n\\item Also for everyone\n\\end{itemize}")
		luaunit.assertEquals(tex(markdown, INSTRUCTOR),
			"\\begin{itemize}\n\\item For everyone\n\\item Instructor only\n\\item Also for everyone\n\\end{itemize}")
	end

	function test_divs_select_content_inside_items_and_quotes()
		local markdown = "- Exercise\n\n  ::: instructor\n  The answer is 42.\n  :::\n\n> Quote\n>\n> ::: instructor\n> Hint\n> :::\n"
		local student, instructor = tex(markdown), tex(markdown, INSTRUCTOR)
		luaunit.assertEquals(student:find("Exercise", 1, true) ~= nil, true)
		luaunit.assertEquals(student:find("42", 1, true), nil)
		luaunit.assertEquals(student:find("Hint", 1, true), nil)
		luaunit.assertEquals(instructor:find("The answer is 42.", 1, true) ~= nil, true)
		luaunit.assertEquals(instructor:find("Hint", 1, true) ~= nil, true)
		-- An item that has text besides the hidden div stays.
		luaunit.assertEquals(student:find("\\item Exercise", 1, true) ~= nil, true)
	end

	function test_divs_hide_items_of_nested_lists()
		local markdown = "- Point\n  - Shared detail\n  ::: instructor\n  - Instructor detail\n  :::\n  - Another shared detail\n"
		local student = tex(markdown)
		luaunit.assertEquals(student:find("Instructor detail", 1, true), nil)
		-- The nested list stays one list around the hidden part.
		local _, nested = student:gsub("\\begin{itemize}", "")
		luaunit.assertEquals(nested, 2)
		luaunit.assertEquals(tex(markdown, INSTRUCTOR):find("\\item Instructor detail", 1, true) ~= nil, true)
	end

	-- A list whose items are all hidden leaves nothing.
	function test_a_list_of_hidden_items_disappears()
		local output = tex("Before\n\n- ::: instructor\n  Secret\n  :::\n\nAfter\n")
		luaunit.assertEquals((output:gsub("\n+", "\n")), "Before\nAfter")
	end

	-- A fence that only looks right inside a quote is checked as at the top.
	function test_nested_fence_errors_name_their_source_line()
		local ok, err = pcall(parse, "Intro\n\n> Quote\n>\n> :::\n", core.resolve_config({}), "notes.md")
		luaunit.assertEquals(ok, false)
		luaunit.assertEquals(err, "notes.md:5: unexpected div closing fence")
		ok, err = pcall(parse, "- Item\n\n  ::: instructor\n  never closed\n", core.resolve_config({}), "notes.md")
		luaunit.assertEquals(ok, false)
		luaunit.assertEquals(err, "notes.md:3: unclosed div fence (instructor)")
	end

	-- Notes and footers belong to a slide, so lectures reject them in lists.
	function test_notes_inside_a_list_are_an_error_in_lectures()
		local markdown = "## Slide\n\n- Item\n\n  ::: notes\n  Say this\n  :::\n"
		local ok, err = pcall(tex, markdown, { profile = "slides" })
		luaunit.assertEquals(ok, false)
		luaunit.assertEquals(tostring(err):find("notes.md:5: notes divs belong at the top level", 1, true) ~= nil, true)
		-- Outside lectures they are hidden, as at the top level.
		luaunit.assertEquals(tex(markdown):find("Say this", 1, true), nil)
	end
end
