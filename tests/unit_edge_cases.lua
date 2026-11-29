-- Edge cases and error paths that make coverage (tests/coverage.lua) showed
-- no other test reaching.

local core = require("mark2tex.core")
local parse = require("mark2tex.parse")
local fileutils = require("mark2tex.fileutils")
local default_config = require("mark2tex.default_config")
local lfs = require("lfs")
local helpers = require("tests.helpers")

-- A directory that does not exist yet, so creating it runs every step.
local fresh_count = 0
local function fresh_path(name)
	fresh_count = fresh_count + 1
	local path
	repeat
		path = ("%s/%s-%d-%d-%d"):format(helpers.TMP_DIR, name, os.time(), math.random(1, 1e9), fresh_count)
	until not lfs.attributes(path)
	return path
end

-- Run body while io.stderr collects what it writes.
local function capture_stderr(body)
	local original = io.stderr
	local written = {}
	io.stderr = { write = function(self, ...)
		for _, part in ipairs({ ... }) do written[#written + 1] = tostring(part) end
		return self
	end }
	local ok, err = pcall(body)
	io.stderr = original
	if not ok then error(err, 0) end
	return table.concat(written)
end

local function convert_text(markdown, config)
	local input = fresh_path("edge") .. ".md"
	helpers.write_file(input, markdown)
	local output, err = core.convert(input, config)
	assert(output, err)
	return helpers.read_file(output), input
end

return function(luaunit)
	function test_config_rejects_invalid_values()
		local cases = {
			{ { profile = "poster" }, "profile must be handout or slides" },
			{ { slide_level = 2 }, "slide-level requires a handout or slides profile" },
			{ { profile = "slides", slide_audience = "everyone" }, "slide-audience must be regular or dozent" },
			{ { profile = "slides", h1 = "chapter" }, "h1 must be section, frame or hide" },
			{ { audience = "teacher" }, "audience must be student or instructor" },
		}
		for _, case in ipairs(cases) do
			local config, err = core.resolve_config(case[1])
			luaunit.assertEquals(config, nil)
			luaunit.assertEquals(err, case[2])
			local output, path_err = core.get_output_path("notes.md", case[1])
			luaunit.assertEquals(output, nil)
			luaunit.assertEquals(path_err, case[2])
		end
	end

	-- The cache key serialises the whole configuration, whatever it holds.
	function test_cache_key_covers_mixed_configuration_values()
		local input = fresh_path("mixed-config") .. ".md"
		local save_dir = fresh_path("mixed-config-output")
		helpers.write_file(input, "# Mixed\n")
		local function header(extra)
			local output = assert(core.convert(input, { save_dir = save_dir, extra = extra }))
			return helpers.read_file(output):match("^[^\n]*")
		end
		local first = header({ 1, "two", key = true, [false] = 3 })
		luaunit.assertEquals(header({ 1, "two", key = true, [false] = 3 }), first)
		luaunit.assertEquals(header({ 1, "two", key = true, [false] = 4 }) ~= first, true)
		luaunit.assertEquals(header({ callback = print }) ~= first, true)
	end

	function test_convert_reports_warnings_with_their_location()
		local text
		local stderr = capture_stderr(function()
			text = convert_text(table.concat({
				"Math $x",
				"",
				"Note[^n] and again[^n].",
				"",
				"[^n]: First.",
				"[^n]: Second.",
				"",
				"\\begin{itemize}",
				"\\item x",
				"\\end{enumerate}",
				"",
				"[unused]: https://example.org",
			}, "\n") .. "\n")
		end)
		luaunit.assertEquals(text ~= nil, true)
		luaunit.assertEquals(stderr:find("[math-delimiter] unclosed delimiter $; kept literal", 1, true) ~= nil, true)
		luaunit.assertEquals(stderr:find("unused link definition [unused]; omitted", 1, true) ~= nil, true)
		luaunit.assertEquals(stderr:find("duplicate footnote n; first definition used", 1, true) ~= nil, true)
		luaunit.assertEquals(stderr:find("(expected \\end{itemize}, found \\end{enumerate}); kept literal", 1, true) ~= nil, true)
		luaunit.assertEquals(stderr:find("%.md:%d+:%d+: ") ~= nil, true)
	end

	function test_convert_reports_unusable_output_locations()
		local blocker = fresh_path("file-not-directory")
		helpers.write_file(blocker, "")
		local input = fresh_path("unusable") .. ".md"
		helpers.write_file(input, "# Unusable\n")

		local output, err = core.convert(input, { save_dir = blocker .. "/inside" })
		luaunit.assertEquals(output, nil)
		luaunit.assertEquals(err:find("path exists and is not a directory", 1, true) ~= nil, true)

		-- A directory where the output file belongs cannot be written.
		local save_dir = fresh_path("unwritable-output")
		local target = assert(core.get_output_path(input, { save_dir = save_dir }))
		assert(fileutils.create_directory(target))
		output, err = core.convert(input, { save_dir = save_dir })
		luaunit.assertEquals(output, nil)
		luaunit.assertEquals(err, "Unable to write file: " .. target)
	end

	function test_convert_verbose_prints_the_output_path()
		local input = fresh_path("verbose") .. ".md"
		helpers.write_file(input, "# Verbose\n")
		local printed = {}
		local original = print
		print = function(...) printed[#printed + 1] = table.concat({ ... }, "\t") end
		local ok, output = pcall(core.convert, input, { save_dir = fresh_path("verbose-output"), verbose = true })
		print = original
		luaunit.assertEquals(ok, true)
		luaunit.assertEquals(printed[1], "\nFile processed and saved to " .. output)
	end

	function test_create_directory_handles_absolute_nested_and_empty_paths()
		local nested = lfs.currentdir() .. "/" .. fresh_path("absolute") .. "/one/two"
		luaunit.assertEquals(fileutils.create_directory(nested), true)
		luaunit.assertEquals(lfs.attributes(nested, "mode"), "directory")
		luaunit.assertEquals(fileutils.create_directory(nested), true)
		local ok, err = fileutils.create_directory("")
		luaunit.assertEquals(ok, nil)
		luaunit.assertEquals(err, "Unable to create directory: empty path")
		luaunit.assertEquals(fileutils.getFirstLine(fresh_path("missing")), nil)
	end

	-- Source that already contains a placeholder prefix gets a longer one.
	function test_placeholder_prefix_avoids_markers_in_the_source()
		-- Text shaped exactly like the first placeholder of the math (M), link (L)
		-- and footnote (F) passes must survive unchanged.
		for _, kind in ipairs({ "M", "L", "F" }) do
			local fake = string.char(30) .. kind .. "1" .. string.char(31)
			local text = helpers.transform("A " .. fake .. " B $x$, [link](https://example.org) and note[^n].\n\n[^n]: Note.\n")
			luaunit.assertEquals(text:find("A " .. fake .. " B", 1, true) ~= nil, true)
			luaunit.assertEquals(helpers.transform("Only " .. fake .. " here.\n"):find("Only " .. fake .. " here.", 1, true) ~= nil, true)
			luaunit.assertEquals(text:find("$x$", 1, true) ~= nil, true)
			luaunit.assertEquals(text:find("{https://example.org}}{link}", 1, true) ~= nil, true)
			luaunit.assertEquals(text:find("\\footnote{", 1, true) ~= nil, true)
		end
	end

	function test_escaped_delimiters_are_skipped_when_scanning_display_math()
		local ast = parse("Price \\$$x$ and $$y$$ here.\n", default_config)
		luaunit.assertEquals(#ast.warnings, 0)
		luaunit.assertEquals(helpers.transform("Price \\$$x$ and $$y$$ here.\n"):find("\\[y\\]", 1, true) ~= nil, true)
	end

	function test_display_math_inside_a_paragraph()
		local text = helpers.transform("Text $$x^2$$ and \\[y\\] mid.\n")
		luaunit.assertEquals(text:find("\\[x^2\\]", 1, true) ~= nil, true)
		luaunit.assertEquals(text:find("\\[y\\]", 1, true) ~= nil, true)
	end

	function test_bracket_display_math_in_a_table_cell_is_kept_with_a_warning()
		local ast = parse("| A | B |\n| --- | --- |\n| \\[x\\] | y |\n", default_config)
		helpers.assert_node(luaunit, ast[1], "table")
		luaunit.assertEquals(#ast.warnings, 1)
		luaunit.assertEquals(ast.warnings[1].kind, "display-in-table")
		luaunit.assertEquals(ast.warnings[1].delimiter, "\\[")
	end

	function test_inline_math_skips_a_double_dollar_closing()
		luaunit.assertEquals(helpers.transform("Cost $a$$b$ here\n"):find("Cost $a$$b$ here", 1, true) ~= nil, true)
	end

	function test_figure_width_must_be_in_em()
		local ok, err = pcall(parse, "::: {.figure width=3cm}\n![x](a.png)\n:::\n", default_config)
		luaunit.assertEquals(ok, false)
		luaunit.assertEquals(tostring(err):find("figure width must be expressed in em", 1, true) ~= nil, true)
	end

	function test_standalone_image_with_and_without_width()
		luaunit.assertEquals(helpers.transform("![alt](img.png){width=2em}\n"):find(
			"\\adjustbox{width=2em,max width=\\linewidth}{\\includegraphics{img.png}}", 1, true) ~= nil, true)
		luaunit.assertEquals(helpers.transform("![alt](img.png)\n"):find(
			"\\adjustbox{max width=\\linewidth}{\\includegraphics{img.png}}", 1, true) ~= nil, true)
	end

	-- A fence whose lines fall back to the marker column ends the item.
	function test_list_item_fence_with_a_dedented_line_ends_the_item()
		local text = helpers.transform("- item\n\n  ```\n  code\n```\n")
		luaunit.assertEquals(text:find("\\item item\n\\end{itemize}", 1, true) ~= nil, true)
		luaunit.assertEquals(text:find("\\begin{verbatim}\ncode\n\\end{verbatim}", 1, true) ~= nil, true)
	end

	function test_nested_footnote_definitions_stay_literal()
		local text = helpers.transform("See[^a].\n\n[^a]: Outer text.\n\n    [^b]: Nested definition.\n")
		luaunit.assertEquals(text:find("Outer text.\n[\\textasciicircum{}b]: Nested definition.}", 1, true) ~= nil, true)
	end

	function test_document_id_keeps_footnote_labels_across_edits()
		local config = assert(core.resolve_config({ document_id = "lecture-5" }))
		local first = helpers.transform("Text[^n]\n\n[^n]: Note\n", config)
		local edited = helpers.transform("Edited text[^n]\n\n[^n]: Note\n", config)
		luaunit.assertEquals(first:match("footnote:(%x+):"), edited:match("footnote:(%x+):"))
		luaunit.assertEquals(helpers.transform("Edited text[^n]\n\n[^n]: Note\n"):match("footnote:(%x+):") ~= first:match("footnote:(%x+):"), true)
	end

	-- Slide markers count only on a line of their own after a blank line.
	function test_slide_pause_needs_a_paragraph_break_before_it()
		local slides = { profile = "slides", save_dir = fresh_path("pause-output") }
		local joined = convert_text("## S\n\nA   \n. . .\nB\n", slides)
		luaunit.assertEquals(joined:find("\\pause", 1, true), nil)
		local separate = convert_text("## S\n\nA\n   \n. . .\n\nB\n", slides)
		luaunit.assertEquals(separate:find("\\pause", 1, true) ~= nil, true)
	end

	-- The CLI's slides keep raw learning blocks out of the automatic frames.
	function test_standalone_learning_blocks_stay_outside_frames()
		local markdown = "## Intro\n\nText\n\n\\begin{Lernblock}{Titel}\nInhalt\n\\end{Lernblock}\n\nMore\n"
		local text = convert_text(markdown, { profile = "slides", standalone_learning_blocks = true,
			save_dir = fresh_path("lernblock-output") })
		local block = text:find("\\begin{Lernblock}", 1, true)
		luaunit.assertEquals(block ~= nil, true)
		local before = text:sub(1, block)
		local _, opened = before:gsub("\\begin{frame}", "")
		local _, closed = before:gsub("\\end{frame}", "")
		luaunit.assertEquals(opened, closed)
		luaunit.assertEquals(text:find("More", block, true) ~= nil, true)
	end
end
