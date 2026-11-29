local front_matter = require("mark2tex.front_matter")
local parse = require("mark2tex.parse")
local default_config = require("mark2tex.default_config")
local helpers = require("tests.helpers")

return function(luaunit)
	function test_front_matter_reads_scalars_lists_and_booleans()
		local metadata, body = front_matter.split(table.concat({
			"---",
			"title: \"Lecture 5: Heat\"",
			"author: 'O''Brien'",
			"date: Winter 2026 # a comment",
			"# a comment line",
			"",
			"bibliography: [refs.bib, \"more, files.bib\"]",
			"extra:",
			"  - one.bib",
			"  - 'two.bib'",
			"toc: true",
			"numbered: no",
			"slide-level: 3",
			"empty:",
			"---",
			"# Body",
		}, "\n") .. "\n")
		luaunit.assertEquals(metadata, {
			title = "Lecture 5: Heat", author = "O'Brien", date = "Winter 2026",
			bibliography = { "refs.bib", "more, files.bib" }, extra = { "one.bib", "two.bib" },
			toc = true, numbered = false, ["slide-level"] = "3", empty = "",
		})
		-- The block's fifteen lines stay as blank lines.
		luaunit.assertEquals(body, ("\n"):rep(15) .. "# Body\n")
	end

	function test_front_matter_accepts_a_dotted_closing_and_no_final_newline()
		local metadata, body = front_matter.split("---\ntitle: T\n...\nText")
		luaunit.assertEquals(metadata, { title = "T" })
		luaunit.assertEquals(body, "\n\n\nText")
	end

	function test_front_matter_needs_a_key_and_a_closing_fence()
		for _, source in ipairs({
			"# No block\n",
			"---\nJust a thematic break and prose.\n\n---\n",
			"---\n\n---\n",
			"---\ntitle: never closed\n",
			" ---\ntitle: indented\n---\n",
		}) do
			local metadata, body, err = front_matter.split(source)
			luaunit.assertEquals(metadata, nil)
			luaunit.assertEquals(body, source)
			luaunit.assertEquals(err, nil)
		end
	end

	function test_front_matter_reports_malformed_lines()
		for _, case in ipairs({
			{ "---\ntitle: A\nnot a key\n---\n", 3, "expected key: value, got not a key" },
			{ "---\ntitle: A\ntitle: B\n---\n", 3, "duplicate key title" },
			{ "---\n# comment\n- item\ntitle: A\n---\n", nil, nil },
			{ "---\ntitle: A\n- item\n---\n", 3, "list item without a key above it" },
			{ "---\nfiles: [a.bib, b.bib\n---\n", 2, "unclosed list for files" },
		}) do
			local metadata, _, err, line = front_matter.split(case[1])
			if case[3] then
				luaunit.assertEquals(metadata, nil)
				luaunit.assertEquals(err, case[3])
				luaunit.assertEquals(line, case[2])
			else
				-- The first entry is a list item, so this is not a block at all.
				luaunit.assertEquals(metadata, nil)
				luaunit.assertEquals(err, nil)
			end
		end
	end

	function test_parse_skips_front_matter_and_keeps_line_numbers()
		local text = helpers.transform("---\ntitle: Hidden\n---\n# Visible\n")
		luaunit.assertEquals(text:find("Hidden", 1, true), nil)
		luaunit.assertEquals(text:find("\\section{Visible}", 1, true) ~= nil, true)
		local ast = parse("---\ntitle: T\n---\n\n\\begin{itemize}\n\\item x\n\\end{enumerate}\n", default_config, "notes.md")
		luaunit.assertEquals(ast.warnings[1].kind, "mismatched")
		luaunit.assertEquals(ast.warnings[1].line, 5)
	end

	function test_front_matter_reads_a_file_of_entries()
		local metadata = front_matter.read("# A template\r\ntext: a.tex\r\ntexinputs:\r\n  - x\r\n  - y\r\n")
		luaunit.assertEquals(metadata, { text = "a.tex", texinputs = { "x", "y" } })
		local none, err, line = front_matter.read("text: a.tex\nnot an entry\n")
		luaunit.assertEquals(none, nil)
		luaunit.assertEquals(err, "expected key: value, got not an entry")
		luaunit.assertEquals(line, 2)
		luaunit.assertEquals(front_matter.read(""), {})
	end

	function test_parse_rejects_malformed_front_matter_with_its_location()
		local ok, err = pcall(parse, "---\ntitle: A\noops\n---\n", default_config, "notes.md")
		luaunit.assertEquals(ok, false)
		luaunit.assertEquals(err, "notes.md:3: front matter: expected key: value, got oops")
	end
end
