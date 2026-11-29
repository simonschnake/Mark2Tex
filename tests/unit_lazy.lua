-- Lazy continuation lines in blockquotes and list items, as in CommonMark:
-- a line without the container's > marker or indentation continues the
-- paragraph the container ends in, unless it starts a block of its own.

local helpers = require("tests.helpers")

local function tex(markdown)
	return helpers.strip_newlines_at_start_and_end(helpers.transform(markdown))
end

return function(luaunit)
	function test_lazy_lines_continue_quotes_and_list_items()
		luaunit.assertEquals(tex("> quoted\nlazy\n\nAfter."),
			"\\begin{quote}\nquoted\nlazy\n\\end{quote}\n\nAfter.")
		luaunit.assertEquals(tex("- one\nlazy one\n- two\n"),
			"\\begin{itemize}\n\\item one\nlazy one\n\\item two\n\\end{itemize}")
		luaunit.assertEquals(tex("1. one\n   still one\nlazy one\n"),
			"\\begin{enumerate}\n\\item one\nstill one\nlazy one\n\\end{enumerate}")
	end

	-- The innermost open paragraph gets the line, however the containers nest.
	function test_lazy_lines_reach_the_innermost_paragraph()
		luaunit.assertEquals(tex("- outer\n  - inner\nlazy\n"),
			"\\begin{itemize}\n\\item outer\n\\begin{itemize}\n\\item inner\nlazy\n\\end{itemize}\n\\end{itemize}")
		luaunit.assertEquals(tex("> - in a quote\nlazy\n"),
			"\\begin{quote}\n\\begin{itemize}\n\\item in a quote\nlazy\n\\end{itemize}\n\\end{quote}")
		luaunit.assertEquals(tex("- > quote in an item\nlazy\n"),
			"\\begin{itemize}\n\\item \\begin{quote}\nquote in an item\nlazy\n\\end{quote}\n\\end{itemize}")
		luaunit.assertEquals(tex("> > nested quote\nlazy\n"),
			"\\begin{quote}\n\\begin{quote}\nnested quote\nlazy\n\\end{quote}\n\\end{quote}")
	end

	-- A line that starts a block ends the container, as before.
	function test_block_starts_are_never_lazy()
		for _, case in ipairs({
			{ "- item\n# Heading\n", "\\section{Heading}" },
			{ "- item\n\\begin{equation}\nx\n\\end{equation}\n", "\\end{itemize}\n\n\\begin{equation}" },
			{ "- item\n$$\nx\n$$\n", "\\end{itemize}\n\\[" },
			{ "- item\n```\ncode\n```\n", "\\end{itemize}\n\\begin{verbatim}" },
			{ "> quote\n---\n", "\\end{quote}\n\\par\\addvspace" },
			{ "> quote\n<!-- note -->\nAfter\n", "\\end{quote}\n% note" },
			{ "- item\n> quote\n", "\\end{itemize}\n\\begin{quote}" },
			{ "> quote\n- item\n", "\\end{quote}\n\\begin{itemize}" },
			{ "- item\n::: notes\nx\n:::\n", "\\end{itemize}" },
		}) do
			local output = tex(case[1])
			luaunit.assertEquals(output:find(case[2], 1, true) ~= nil, true, case[1] .. "\n" .. output)
		end
	end

	-- Only a paragraph continues: not a heading, a fence or a blank line.
	function test_lazy_lines_need_an_open_paragraph()
		luaunit.assertEquals(tex("> # Heading\nafter\n"), "\\begin{quote}\n\\section{Heading}\n\\end{quote}\nafter")
		luaunit.assertEquals(tex("> quote\n\nafter\n"), "\\begin{quote}\nquote\n\\end{quote}\n\nafter")
		luaunit.assertEquals(tex("- item\n\nafter\n"), "\\begin{itemize}\n\\item item\n\\end{itemize}\n\nafter")
		luaunit.assertEquals(tex("- ```\n  code\n  ```\nafter\n"):find("\\end{itemize}\nafter", 1, true) ~= nil, true)
		-- Marker lines are items of their own, even empty ones.
		luaunit.assertEquals(tex("- one\n-\n- three\n"),
			"\\begin{itemize}\n\\item one\n\\item \n\\item three\n\\end{itemize}")
	end
end
