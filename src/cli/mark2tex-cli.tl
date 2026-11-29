-- Compile a Markdown file to PDF with Mark2TeX, LuaLaTeX and latexmk.
--
-- It replaced an earlier Python CLI.
--
-- Each output PDF gets a persistent build directory, so latexmk decides what
-- is out of date. The Markdown is converted inside the LuaLaTeX run, which
-- records the source in the .fls file. A custom template, title image and
-- bibliography files are symlinked into the build directory under fixed
-- names. TeX never sees the user's paths, and latexmk -pvc in --watch mode
-- notices changes to every input.

local lfs = require("lfs")
local type FrontMatter = require("mark2tex.front_matter")

local VERSION = "0.2.0"

-- LuaTeX additions to the Lua standard library.
local record TexOs
	exec: function({string}): boolean, string
	setenv: function(string, string)
end
local texos = os as any as TexOs

local record Sha2
	digest256: function(string): string
end
global sha2: Sha2

local record Kpse
	set_program_name: function(string)
	find_file: function(string, string): string
end
global kpse: Kpse

local SLIDE_FOOTER = [[\setbeamertemplate{footline}{%
  \leavevmode\hbox to \paperwidth{\hskip10mm\sffamily\scriptsize
    \MarkTwoTeXFooter\hfil\insertframenumber\hskip10mm}\vskip3mm}
]]

-- Loaded by the generated content file inside the LuaLaTeX run. It converts
-- the source with the same settings the CLI passes and inputs the result.
-- \MarkTwoTeXHasCitations tells the end of the document whether to print the
-- bibliography: Mark2TeX's \cite and \parencite or any raw biblatex command.
local CONTENT_LOADER = [[
local settings = dofile("mark2tex-settings.lua")
local path = kpse.find_file("mark2tex.lua", "lua") or kpse.find_file("mark2tex.lua")
if not path then
  tex.error("mark2tex.lua not found", { "Install the Mark2TeX Lua files where Kpathsea can find them." })
  return
end
local mark2tex = dofile(path)
-- Record the fragment as written before anything reads it. latexmk then treats
-- it as generated and does not run LuaLaTeX again just because it changed.
if kpse.record_output_file then
  kpse.record_output_file(mark2tex.get_output_path(settings.source, settings.config))
end
local output, err = mark2tex.convert(settings.source, settings.config)
if not output then
  tex.error("Mark2TeX failed to convert " .. settings.source, { err or "unknown error" })
  return
end
local file = io.open(output, "rb")
local fragment = file and file:read("a") or ""
if file then file:close() end
if fragment:find("\\%a*cite%a*%*?%s*[%[{]") then
  tex.sprint("\\gdef\\MarkTwoTeXHasCitations{}")
end
tex.sprint("\\input{" .. output:gsub("\\", "/") .. "}")
]]

-- The end of a built-in document prints the bibliography only after a citation.
local PRINT_BIBLIOGRAPHY = "\\ifdefined\\MarkTwoTeXHasCitations\\printbibliography\\fi"
local PRINT_SLIDE_BIBLIOGRAPHY = "\\ifdefined\\MarkTwoTeXHasCitations{\\setbeamertemplate{frametitle continuation}{}"
	.. "\\begin{frame}[t,allowframebreaks]{\\refname}\\printbibliography[heading=none]\\end{frame}}\\fi"

local record Options
	source: string
	output: string
	-- The formats and audiences to build; one PDF per combination. A build
	-- of several runs one child per combination with --variant FORMAT:AUDIENCE.
	formats: {string}
	audiences: {string}
	variant: string
	variants: {string}
	-- The single build's format and audience.
	format: string
	title: string
	author: string
	date: string
	instructor: boolean
	watch: boolean
	verbose: boolean
	clean: boolean
	clean_all: boolean
	-- Layout
	paper: string
	language: string
	font_size: string
	template: string
	title_image: string
	toc: boolean
	numbered: boolean
	writing_margin: boolean
	no_footer: boolean
	-- Slides
	slide_level: string
	h1: string
	speaker_notes: boolean
	-- Bibliography: $MARK2TEX_BIBLIOGRAPHY, the front matter, then --bibliography.
	bibliography: {string}
	document_bibliography: {string}
	no_bibliography: boolean
	citation_style: string
	log_file: string
	-- A standard template (see apply_template): its name and directory, its
	-- LaTeX file for each format, and its TeX and font search directories.
	template_name: string
	template_dir: string
	template_files: {string: string}
	template_paths: {string}
	template_fonts: {string}
	-- Resolved by validate().
	custom_template: string
	bibliography_files: {string}
end

local BIBLIOGRAPHY_VARIABLE = "MARK2TEX_BIBLIOGRAPHY"

local USAGE = [[
usage: mark2tex SOURCE [options]
       mark2tex --clean SOURCE [-o FILE | --format ... --instructor]
       mark2tex --clean-all

Compile a Markdown file to PDF with LuaLaTeX. Build files live in
$XDG_CACHE_HOME/mark2tex (default ~/.cache/mark2tex), one directory per
output PDF. Directories whose source is gone or that have not been used for
30 days are removed automatically.

Settings can also come from a block at the very top of SOURCE; options on
the command line take precedence. Paths there are relative to SOURCE.

  ---
  title: "Lecture 5: Heat"
  author: Jane Doe
  format: [handout, slides]
  audience: [student, instructor]
  bibliography: [refs.bib]
  toc: true
  ---

Several formats or audiences build one PDF for each combination, in
parallel; settings that do not apply to a format, such as toc for slides,
are left out there.

Keys: title, author, date, format, audience, paper, language, font-size, template,
title-image, toc, numbered, writing-margin, no-footer, slide-level, h1,
bibliography, no-bibliography, citation-style.

A standard template is a folder with a template.yaml in
$MARK2TEX_TEMPLATES or ~/.config/mark2tex/templates. It names a LaTeX file
per format (text, handout, slides), TeX and font search folders (texinputs,
fonts; $NAME and ${NAME} come from the environment, and a folder under an
unset variable is left out) and defaults for the keys above:

  description: Lectures in the house style
  slides: slides.tex
  handout: handout.tex
  texinputs: [~/latex/house-style]
  author: Jane Doe

extends: NAME (or a folder) builds on another template: its own entries come
first, the other one fills in the rest.

options:
  -o, --output FILE        output PDF (default: beside the input)
  --format FORMAT[,...]    text, handout or slides (default: text)
  --audience WHO[,...]     student or instructor (default: student)
  --title TEXT             document title as plain text
  --author TEXT            author as plain text
  --date TEXT              date as plain text
  --paper a4|letter        paper size (default: a4)
  --language NAME          Babel language (default: ngerman)
  --font-size 10|11|12     body size in points
  --template NAME|FILE     stix (built-in), a standard template or a LaTeX file
  --title-image FILE       title image for a custom template (PNG, JPEG, PDF)
  --toc                    insert a table of contents
  --numbered               number section headings
  --writing-margin         reserve a 72 mm right margin
  --no-footer              hide the footer and page numbers
  --slide-level 1-6        slide heading level (default: 2)
  --h1 section|frame|hide  H1 handling on slides (default: section)
  --instructor             build the instructor edition (--audience instructor)
  --speaker-notes          show presenter notes on a second screen
  --bibliography FILE      cite from this .bib file; repeatable, added to
                           the files in $MARK2TEX_BIBLIOGRAPHY
  --no-bibliography        ignore $MARK2TEX_BIBLIOGRAPHY
  --citation-style STYLE   biblatex style (default: numeric)
  --log-file FILE          copy the LaTeX log to a .log file
  --watch                  rebuild whenever an input changes
  -v, --verbose            stream the LaTeX output
  --clean                  remove the build directory for this output
  --clean-all              remove every build directory not in use
  --templates              list the standard templates
  --version                print the version
  -h, --help               print this help
]]

local function fail(message: string)
	io.stderr:write("mark2tex: ", message, "\n")
	os.exit(2)
end

local function shell_quote(value: string): string
	return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function hex(data: string): string
	return (data:gsub(".", function(char: string): string return ("%02x"):format(char:byte()) end))
end

local function directory_of(path: string): string
	return path:match("^(.*)/[^/]*$") or "."
end

local function absolute(path: string): string
	if path:sub(1, 2) == "~/" then
		path = (os.getenv("HOME") or "") .. path:sub(2)
	end
	if path:sub(1, 1) ~= "/" then
		path = lfs.currentdir() .. "/" .. path
	end
	local parts: {string} = {}
	for part in path:gmatch("[^/]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			parts[#parts + 1] = part
		end
	end
	return "/" .. table.concat(parts, "/")
end

local function is_file(path: string): boolean
	return lfs.attributes(path, "mode") == "file"
end

local function is_directory(path: string): boolean
	return lfs.attributes(path, "mode") == "directory"
end

local function read_file(path: string): string
	local file, err = io.open(path, "rb")
	if not file then error(err, 0) end
	local content = file:read("a")
	file:close()
	return content
end

local function write_file(path: string, content: string)
	local file, err = io.open(path, "wb")
	if not file then error(err, 0) end
	file:write(content)
	file:close()
end

-- Rewrite only on change, so unchanged files keep their timestamps. A symlink
-- left by an earlier build with other options is replaced, never written through.
local function update_file(path: string, content: string)
	if lfs.symlinkattributes(path, "mode") == "link" then os.remove(path) end
	if not is_file(path) or read_file(path) ~= content then
		write_file(path, content)
	end
end

-- Point a fixed name in the build directory at a user's file.
local function link_file(target: string, path: string)
	-- latexmk compares contents, so a fresh link to the same file costs nothing.
	if lfs.symlinkattributes(path, "mode") then os.remove(path) end
	local ok, err = lfs.link(target, path, true)
	if not ok then error(err, 0) end
end

-- Remove a file this tool wrote, if the current options no longer need it.
local function remove_file(path: string)
	if lfs.symlinkattributes(path, "mode") then os.remove(path) end
end

local function make_directories(path: string)
	local current = ""
	for part in path:gmatch("[^/]+") do
		current = current .. "/" .. part
		if not is_directory(current) then
			local ok, err = lfs.mkdir(current)
			if not ok and not is_directory(current) then error(err, 0) end
		end
	end
end

-- Copy beside the destination, then rename, so readers never see half a PDF.
local function publish(source: string, destination: string)
	local temporary = ("%s/.mark2tex-%d-%s.tmp"):format(directory_of(destination), math.random(1 << 30), hex(sha2.digest256(destination)):sub(1, 8))
	write_file(temporary, read_file(source))
	local ok, err = os.rename(temporary, destination)
	if not ok then
		os.remove(temporary)
		error(err, 0)
	end
end

local function latex_text(value: string): string
	local escapes: {string: string} = {
		["\\"] = "\\textbackslash{}", ["{"] = "\\{", ["}"] = "\\}", ["$"] = "\\$", ["&"] = "\\&",
		["#"] = "\\#", ["%"] = "\\%", ["_"] = "\\_", ["~"] = "\\textasciitilde{}", ["^"] = "\\textasciicircum{}",
	}
	return (value:gsub("%s", " "):gsub("[\\{}$&#%%_~^]", escapes))
end

local function render(template: string, values: {string: string}): string
	return (template:gsub("@([A-Z]+)@", function(name: string): string
		local value = values[name]
		if value == nil then error("template placeholder without a value: " .. name, 0) end
		return value
	end))
end

-- A Lua literal for settings the LuaLaTeX run reads back.
local function lua_literal(value: any): string
	if value is string then
		return ("%q"):format(value)
	elseif value is {string: any} then
		local keys: {string} = {}
		for key in pairs(value) do keys[#keys + 1] = key end
		table.sort(keys)
		local items: {string} = {}
		for _, key in ipairs(keys) do
			items[#items + 1] = ("[%q] = %s"):format(key, lua_literal(value[key]))
		end
		return "{" .. table.concat(items, ", ") .. "}"
	end
	return tostring(value)
end

-- Options with a fixed set of values: the field, its flag, the values.
local CHOICES: {{string}} = {
	{ "format", "--format", "text", "handout", "slides" },
	{ "paper", "--paper", "a4", "letter" },
	{ "font_size", "--font-size", "10", "11", "12" },
	{ "slide_level", "--slide-level", "1", "2", "3", "4", "5", "6" },
	{ "h1", "--h1", "section", "frame", "hide" },
	{ "audience", "--audience", "student", "instructor" },
}

-- The allowed values of a field as a message, or nil when value is one.
local function choice_error(field: string, value: string): string
	for _, choice in ipairs(CHOICES) do
		if choice[1] == field then
			for position = 3, #choice do
				if value == choice[position] then return nil end
			end
			return "one of " .. table.concat(choice, ", ", 3)
		end
	end
	return nil
end

-- Defaults apply after the command line and the front matter.
local DEFAULTS: {string: string} = {
	author = "", date = "", paper = "a4", language = "ngerman",
	template = "stix", citation_style = "numeric",
}

local function parse_arguments(arguments: {string}): Options
	local options: Options = { bibliography = {}, document_bibliography = {} }
	local takes_value: {string: string} = {
		["-o"] = "output", ["--output"] = "output", ["--format"] = "formats",
		["--audience"] = "audiences", ["--variant"] = "variant",
		["--title"] = "title", ["--author"] = "author", ["--date"] = "date",
		["--paper"] = "paper", ["--language"] = "language", ["--font-size"] = "font_size",
		["--template"] = "template", ["--title-image"] = "title_image",
		["--slide-level"] = "slide_level", ["--h1"] = "h1",
		["--citation-style"] = "citation_style", ["--log-file"] = "log_file",
		["--bibliography"] = "bibliography",
	}
	local flags: {string: string} = {
		["--instructor"] = "instructor", ["--dozent"] = "instructor", ["--watch"] = "watch",
		["-v"] = "verbose", ["--verbose"] = "verbose", ["--clean"] = "clean", ["--clean-all"] = "clean_all",
		["--toc"] = "toc", ["--numbered"] = "numbered", ["--writing-margin"] = "writing_margin",
		["--no-footer"] = "no_footer", ["--speaker-notes"] = "speaker_notes",
		["--no-bibliography"] = "no_bibliography",
	}
	local index = 1
	while index <= #arguments do
		local argument = arguments[index]
		local name, inline = argument:match("^(%-%-[%w-]+)=(.*)$")
		name = name or argument
		local field = takes_value[name]
		if field then
			local value = inline
			if value == nil then
				index = index + 1
				value = arguments[index]
				if value == nil then fail(name .. " expects a value") end
			end
			if field == "bibliography" then
				table.insert(options.bibliography, value)
			elseif field == "formats" or field == "audiences" then
				-- Repeatable, and a value may list several: --format handout,slides.
				local list = (options as {string: {string}})[field] or {}
				for item in value:gmatch("[^,%s]+") do list[#list + 1] = item end
				(options as {string: {string}})[field] = list
			else
				(options as {string: string})[field] = value
			end
		elseif flags[argument] then
			(options as {string: boolean})[flags[argument]] = true
		elseif argument == "--version" then
			print("mark2tex " .. VERSION)
			os.exit(0)
		elseif argument == "-h" or argument == "--help" then
			io.write(USAGE)
			os.exit(0)
		elseif argument:sub(1, 1) == "-" and argument ~= "-" then
			fail("unknown option " .. argument .. "\n" .. USAGE)
		elseif options.source then
			fail("expected one source file, got " .. options.source .. " and " .. argument)
		else
			options.source = argument
		end
		index = index + 1
	end
	if options.clean_all then
		if options.source or options.clean or options.watch then fail("--clean-all takes no source or other mode") end
		return options
	end
	if options.clean and options.watch then fail("--clean and --watch exclude each other") end
	if not options.source then fail("expected a source file\n" .. USAGE) end
	-- --instructor is short for --audience instructor.
	if options.instructor then
		options.audiences = options.audiences or {}
		table.insert(options.audiences, "instructor")
		options.instructor = nil
	end
	for _, choice in ipairs(CHOICES) do
		local value = (options as {string: string})[choice[1]]
		local expected = value ~= nil and choice_error(choice[1], value)
		if expected then fail(("%s expects %s"):format(choice[2], expected)) end
	end
	local function check_list(name: string, list: {string})
		if not list then return end
		if #list == 0 then fail(("--%s expects a value"):format(name)) end
		for _, item in ipairs(list) do
			local expected = choice_error(name, item)
			if expected then fail(("--%s expects %s"):format(name, expected)) end
		end
	end
	check_list("format", options.formats)
	check_list("audience", options.audiences)
	return options
end

local function extension_of(path: string): string
	return (path:match("%.([^./]+)$") or ""):lower()
end

-- The .bib files for this build: $MARK2TEX_BIBLIOGRAPHY, then --bibliography.
local function bibliography_files(options: Options): {string}
	local entries: {string} = {}
	if not options.no_bibliography then
		for entry in (os.getenv(BIBLIOGRAPHY_VARIABLE) or ""):gmatch("[^:]+") do entries[#entries + 1] = entry end
	end
	for _, entry in ipairs(options.document_bibliography) do entries[#entries + 1] = entry end
	for _, entry in ipairs(options.bibliography) do entries[#entries + 1] = entry end
	local files: {string} = {}
	local seen: {string: boolean} = {}
	for _, entry in ipairs(entries) do
		local path = absolute(entry)
		if extension_of(path) ~= "bib" then fail("bibliography must be a .bib file: " .. path) end
		if not is_file(path) then fail("bibliography file not found: " .. path) end
		if not seen[path] then
			seen[path] = true
			files[#files + 1] = path
		end
	end
	return files
end

local function validate(options: Options)
	local source = absolute(options.source)
	local extension = extension_of(source)
	if extension ~= "md" and extension ~= "markdown" then fail("input must be a .md or .markdown file") end
	-- A deleted source can still have its build directory cleaned.
	if not is_file(source) and not options.clean then fail("source file not found: " .. source) end
	options.source = source

	if options.output then
		options.output = absolute(options.output)
	else
		local suffix = options.format == "text" and "" or "-" .. options.format
		if options.instructor then suffix = suffix .. "-dozent" end
		if options.speaker_notes then suffix = suffix .. "-speaker-notes" end
		options.output = source:gsub("%.[^./]+$", "") .. suffix .. ".pdf"
	end
	if not options.output:lower():match("%.pdf$") or is_directory(options.output)
		or not is_directory(directory_of(options.output)) or options.output == source then
		fail("expected a separate .pdf file in an existing directory: " .. options.output)
	end
	if options.clean then return end

	local template = options.template
	if options.template_files then
		template = options.template_files[options.format]
		if not template then
			fail(("template %s has no %s layout; add %s: FILE.tex to %s/template.yaml"):format(
				options.template_name, options.format, options.format, options.template_dir))
		end
	end
	if template ~= "stix" then
		options.custom_template = absolute(template)
		if extension_of(options.custom_template) ~= "tex" then fail("--template expects stix, a .tex file or a standard template") end
		if not is_file(options.custom_template) then fail("template not found: " .. options.custom_template) end
	end
	if options.title_image then
		options.title_image = absolute(options.title_image)
		if not options.custom_template then fail("--title-image requires a custom LaTeX template") end
		local image = extension_of(options.title_image)
		if image ~= "png" and image ~= "jpg" and image ~= "jpeg" and image ~= "pdf" then
			fail("--title-image expects a PNG, JPEG or PDF file")
		end
		if not is_file(options.title_image) then fail("title image not found: " .. options.title_image) end
	end
	for _, input in ipairs({ options.custom_template, options.title_image }) do
		if input == options.output then fail("output PDF must be separate from template inputs") end
	end
	local slides = options.format == "slides"
	if slides and not options.custom_template
		and (options.paper ~= "a4" or options.writing_margin or options.numbered or options.toc) then
		fail("--paper letter, --writing-margin, --numbered and --toc apply to text and handout")
	end
	if options.speaker_notes and not slides then fail("--speaker-notes requires --format slides") end
	if options.h1 and not slides then fail("--h1 requires --format slides") end
	if options.slide_level and options.format == "text" then fail("--slide-level requires --format handout or slides") end
	if not options.language:match("^%a[%w-]*$") then fail("--language must be one Babel language name") end
	if not options.citation_style:match("^%a[%w-]*$") then fail("--citation-style must be one biblatex style name") end
	if options.no_bibliography and #options.bibliography > 0 then
		fail("--no-bibliography only turns off $" .. BIBLIOGRAPHY_VARIABLE .. "; drop one of them")
	end
	options.bibliography_files = bibliography_files(options)
	if options.log_file then
		options.log_file = absolute(options.log_file)
		if extension_of(options.log_file) ~= "log" or is_directory(options.log_file)
			or not is_directory(directory_of(options.log_file)) or options.log_file == source then
			fail("expected a separate .log file in an existing directory: " .. options.log_file)
		end
	end

	local commands = { "latexmk", "lualatex" }
	if #options.bibliography_files > 0 then commands[#commands + 1] = "biber" end
	for _, command in ipairs(commands) do
		local probe = io.popen("command -v " .. command .. " 2>/dev/null")
		local found = probe:read("a")
		probe:close()
		if found == "" then fail(command .. " is not on PATH") end
	end
end

-- Follow symlinks, so a link such as ~/.local/bin/mark2tex finds the files
-- installed next to the script it points to.
local function resolve_links(path: string): string
	for _ = 1, 32 do
		if lfs.symlinkattributes(path, "mode") ~= "link" then return path end
		local pipe = io.popen("readlink " .. shell_quote(path))
		local target = pipe:read("l")
		pipe:close()
		if not target or target == "" then return path end
		if target:sub(1, 1) ~= "/" then target = directory_of(path) .. "/" .. target end
		path = absolute(target)
	end
	fail("too many symbolic links: " .. path)
end

-- The directory holding this script. In a checkout it also holds mark2tex.sty,
-- mark2tex.lua and templates/; installed, Kpathsea finds those.
local function script_directory(): string
	return directory_of(resolve_links(absolute(arg[0])))
end

-- A built-in template: templates/ beside the script in a checkout, else the
-- TeX tree, where an installation puts the files.
local function template_file(root: string, name: string): string
	local local_copy = root .. "/templates/" .. name
	if is_file(local_copy) then return local_copy end
	kpse.set_program_name("luatex")
	local found = kpse.find_file(name, "tex")
	if found then return found end
	fail("built-in template not found: " .. name)
end

local QUIET_VARIABLE = "MARK2TEX_VARIANT_CHILD"

-- The settings a front matter block may give: the option field and its kind
-- (and, for lists, the name their values are checked under).
local FRONT_MATTER: {string: {string}} = {
	title = { "title", "text" }, author = { "author", "text" }, date = { "date", "text" },
	format = { "formats", "list", "format" }, audience = { "audiences", "list", "audience" },
	paper = { "paper", "text" }, language = { "language", "text" },
	["font-size"] = { "font_size", "text" }, ["slide-level"] = { "slide_level", "text" },
	h1 = { "h1", "text" }, ["citation-style"] = { "citation_style", "text" },
	template = { "template", "path" }, ["title-image"] = { "title_image", "path" },
	toc = { "toc", "flag" }, numbered = { "numbered", "flag" },
	["writing-margin"] = { "writing_margin", "flag" }, ["no-footer"] = { "no_footer", "flag" },
	["no-bibliography"] = { "no_bibliography", "flag" }, bibliography = { "document_bibliography", "paths" },
}

-- The parser's front matter module, from the Mark2TeX bundle beside the
-- script or in the TeX tree, so the CLI reads blocks exactly as \mdinput does.
local function front_matter_module(root: string): FrontMatter
	local bundle = root .. "/mark2tex.lua"
	if not is_file(bundle) then
		kpse.set_program_name("luatex")
		bundle = kpse.find_file("mark2tex.lua", "lua")
		if not bundle then fail("mark2tex.lua not found beside the CLI or in the TeX tree") end
	end
	dofile(bundle)
	return require("mark2tex.front_matter")
end

-- A --template value that names a standard template, not a file or folder.
local function is_template_name(value: string): boolean
	return value ~= "stix" and not value:find("/", 1, true) and not value:match("%.tex$")
		and value:sub(1, 1) ~= "~" and value:sub(1, 1) ~= "."
end

-- Fill the options still open from settings read in where (the front matter
-- of a source or a template's template.yaml), with paths relative to base.
local function apply_settings(options: Options, metadata: {string: FrontMatter.Value}, base: string, where: string)
	local function path_of(value: string): string
		if value:sub(1, 1) == "/" or value:sub(1, 1) == "~" then return absolute(value) end
		return absolute(base .. "/" .. value)
	end
	local keys: {string} = {}
	for key in pairs(metadata) do keys[#keys + 1] = key end
	table.sort(keys)
	local fields = options as {string: any}
	for _, key in ipairs(keys) do
		local value = metadata[key]
		local entry = FRONT_MATTER[(key:gsub("_", "-"))]
		local function wrong(expected: string)
			fail(("%s: key %s expects %s"):format(where, key, expected))
		end
		if not entry then
			-- The children of a build of several variants leave this to the parent.
			if not os.getenv(QUIET_VARIABLE) then
				io.stderr:write(("mark2tex: %s: key %s is not used\n"):format(where, key))
			end
		elseif entry[2] == "flag" then
			if not value is boolean then wrong("true or false") end
			if fields[entry[1]] == nil then fields[entry[1]] = value end
		elseif entry[2] == "list" then
			if value is boolean then wrong("a value or a list of values") end
			local list: {string} = value is string and { value } or value as {string}
			for _, item in ipairs(list) do
				local expected = choice_error(entry[3], item)
				if expected then wrong(expected) end
			end
			if #list > 0 and fields[entry[1]] == nil then fields[entry[1]] = list end
		elseif entry[2] == "paths" then
			if value is boolean then wrong("a file or a list of files") end
			local list: {string} = value is string and { value } or value as {string}
			for _, path in ipairs(list) do
				if path ~= "" then table.insert(options.document_bibliography, path_of(path)) end
			end
		else
			if value is {string} then wrong("a single value") end
			local setting = tostring(value)
			local expected = choice_error(entry[1], setting)
			if expected then wrong(expected) end
			if entry[2] == "path" and not (entry[1] == "template" and (setting == "stix" or is_template_name(setting))) then
				setting = path_of(setting)
			end
			if fields[entry[1]] == nil then fields[entry[1]] = setting end
		end
	end
end

-- Fill the options the command line left open from the source's front matter.
local function apply_front_matter(options: Options, root: string)
	local source = absolute(options.source)
	if not is_file(source) then return end
	local text = read_file(source)
	if not text:match("^%-%-%-") then return end
	local metadata, _, err, line = front_matter_module(root).split((text:gsub("\r\n", "\n")))
	if err then fail(("%s:%d: front matter: %s"):format(source, line, err)) end
	if not metadata then return end
	apply_settings(options, metadata, directory_of(source), source .. ": front matter")
end

local TEMPLATES_VARIABLE = "MARK2TEX_TEMPLATES"

-- Where standard templates live: the folders in $MARK2TEX_TEMPLATES, then
-- ${XDG_CONFIG_HOME:-~/.config}/mark2tex/templates. Each template is a
-- folder with a template.yaml.
local function template_directories(): {string}
	local directories: {string} = {}
	for entry in (os.getenv(TEMPLATES_VARIABLE) or ""):gmatch("[^:]+") do directories[#directories + 1] = absolute(entry) end
	local config = os.getenv("XDG_CONFIG_HOME") or ((os.getenv("HOME") or "") .. "/.config")
	directories[#directories + 1] = absolute(config) .. "/mark2tex/templates"
	return directories
end

-- $NAME and ${NAME} in a template.yaml path, from the environment; nil when
-- one of them is unset or empty, so an optional search folder drops out.
local function expand_variables(path: string): string
	local missing = false
	local function value(name: string): string
		local found = os.getenv(name)
		if not found or found == "" then
			missing = true
			return ""
		end
		return found
	end
	local expanded = path:gsub("%${([%w_]+)}", value):gsub("%$([%a_][%w_]*)", value)
	if missing then return nil end
	return expanded
end

-- A directory, keeping a trailing // (search below it, as kpathsea does).
local function search_directory(path: string, base: string): string
	local recursive = path:match("//$") ~= nil
	path = path:gsub("/+$", "")
	if path:sub(1, 1) ~= "/" and path:sub(1, 1) ~= "~" then path = base .. "/" .. path end
	return absolute(path) .. (recursive and "//" or "")
end

-- The keys of a template.yaml beyond the document settings: a LaTeX file for
-- each format (or stix for the built-in layout), TeX and font search
-- directories, and a description for --templates.
local TEMPLATE_KEYS: {string: string} = {
	text = "file", handout = "file", slides = "file",
	texinputs = "directories", fonts = "directories", description = "text",
}

local template_folder: function(value: string, base?: string): string

-- One template.yaml: entries not set yet by the templates extending it, and
-- the folder of the template it extends, if any.
local apply_template_file: function(options: Options, root: string, directory: string): string
apply_template_file = function(options: Options, root: string, directory: string): string
	local file = directory .. "/template.yaml"
	local metadata, err, line = front_matter_module(root).read(read_file(file))
	if not metadata then fail(("%s:%d: %s"):format(file, line, err)) end
	local settings: {string: FrontMatter.Value} = {}
	local parent: string
	local keys: {string} = {}
	for key in pairs(metadata) do keys[#keys + 1] = key end
	table.sort(keys)
	for _, key in ipairs(keys) do
		local setting = metadata[key]
		local kind = TEMPLATE_KEYS[key]
		if key == "extends" then
			if not setting is string or setting == "" then fail(file .. ": key extends expects a template name or folder") end
			parent = template_folder(setting as string, directory)
		elseif kind == "file" then
			if not setting is string then fail(("%s: key %s expects a .tex file or stix"):format(file, key)) end
			local path = expand_variables(setting as string)
			if not path then fail(("%s: key %s uses an unset environment variable: %s"):format(file, key, setting as string)) end
			if not options.template_files[key] then
				options.template_files[key] = path == "stix" and "stix" or search_directory(path, directory)
			end
		elseif kind == "directories" then
			if setting is boolean then fail(("%s: key %s expects a folder or a list of folders"):format(file, key)) end
			local list: {string} = setting is string and { setting } or setting as {string}
			local target = key == "fonts" and options.template_fonts or options.template_paths
			for _, entry in ipairs(list) do
				-- A folder under an unset variable is left out: TeX may find the
				-- files elsewhere, e.g. in an installed tree.
				local path = expand_variables(entry)
				if path then target[#target + 1] = search_directory(path, directory) end
			end
		elseif key == "template" then
			fail(file .. ": a template cannot name another template; use extends")
		elseif kind ~= "text" then
			settings[key] = setting
		end
	end
	apply_settings(options, settings, directory, file)
	return parent
end

-- The folder of the standard template value names: a name in the template
-- directories, or a folder, relative to base when given.
template_folder = function(value: string, base?: string): string
	if is_template_name(value) then
		for _, candidate in ipairs(template_directories()) do
			if is_file(candidate .. "/" .. value .. "/template.yaml") then return candidate .. "/" .. value end
		end
		fail(("template %s not found; looked for %s/template.yaml in %s"):format(value, value,
			table.concat(template_directories(), ", ")))
	end
	local directory = search_directory(value, base or lfs.currentdir())
	if not is_file(directory .. "/template.yaml") then
		fail("expected stix, a .tex file or a template folder with a template.yaml: " .. directory)
	end
	return directory
end

-- Read the standard template options.template names, if it names one: its
-- files and search directories, and its settings for whatever the command
-- line and the front matter left open. A template may extend another
-- (extends: NAME or a folder, relative to its own): its own entries come
-- first, and the other one fills in the rest.
local function apply_template(options: Options, root: string)
	local value = options.template
	if not value or value == "stix" or value:match("%.tex$") then return end
	local directory = template_folder(value)
	options.template_name, options.template_dir = value, directory
	options.template_files, options.template_paths, options.template_fonts = {}, {}, {}
	local read: {string: boolean} = {}
	while directory do
		if read[directory] then fail("templates extend each other in a circle: " .. directory) end
		read[directory] = true
		directory = apply_template_file(options, root, directory)
	end
end

-- The standard templates there are, for --templates.
local function list_templates(root: string): integer
	local found = 0
	for _, directory in ipairs(template_directories()) do
		if is_directory(directory) then
			local names: {string} = {}
			for name in lfs.dir(directory) do
				if is_file(directory .. "/" .. name .. "/template.yaml") then names[#names + 1] = name end
			end
			table.sort(names)
			for _, name in ipairs(names) do
				local metadata = front_matter_module(root).read(read_file(directory .. "/" .. name .. "/template.yaml"))
				local description = metadata and metadata.description
				print(("%-20s %s"):format(name, description is string and description or ""))
				found = found + 1
			end
		end
	end
	if found == 0 then
		io.stderr:write("No standard templates; add a folder with a template.yaml to " ..
			table.concat(template_directories(), " or ") .. "\n")
	end
	return 0
end

local function unique(list: {string}): {string}
	local result: {string} = {}
	local seen: {string: boolean} = {}
	for _, item in ipairs(list) do
		if not seen[item] then
			seen[item] = true
			result[#result + 1] = item
		end
	end
	return result
end

-- In a build of several variants, settings that do not apply to a variant's
-- format are left out there, instead of failing as they do for a single PDF.
local function drop_inapplicable(options: Options)
	if options.format == "slides" and options.template == "stix" then
		options.paper, options.writing_margin, options.numbered, options.toc = "a4", nil, nil, nil
	end
	if options.format ~= "slides" then options.h1, options.speaker_notes = nil, nil end
	if options.format == "text" then options.slide_level = nil end
end

-- The options of one invocation: command line, front matter, defaults. With
-- several formats or audiences and no --variant, options.variants lists the
-- combinations and nothing else is validated yet.
local function prepare(arguments: {string}, root: string): Options
	local options = parse_arguments(arguments)
	if options.clean_all then return options end
	apply_front_matter(options, root)
	apply_template(options, root)
	local fields = options as {string: any}
	for field, value in pairs(DEFAULTS) do
		if fields[field] == nil then fields[field] = value end
	end
	local formats = unique(options.formats or { "text" })
	local audiences = unique(options.audiences or { "student" })
	if options.variant then
		local format, audience = options.variant:match("^(%a+):(%a+)$")
		if not format then fail("--variant expects FORMAT:AUDIENCE") end
		options.format, options.instructor = format, audience == "instructor"
		drop_inapplicable(options)
	elseif #formats * #audiences > 1 then
		if options.output then fail("-o names one PDF; leave it out to build several formats or audiences") end
		if options.log_file then fail("--log-file names one log; leave it out to build several formats or audiences") end
		options.variants = {}
		for _, format in ipairs(formats) do
			for _, audience in ipairs(audiences) do
				options.variants[#options.variants + 1] = format .. ":" .. audience
			end
		end
		return options
	else
		options.format, options.instructor = formats[1], audiences[1] == "instructor"
	end
	validate(options)
	return options
end

-- Build directories ---------------------------------------------------------
--
-- One directory per output PDF, so changing the title or another option only
-- rewrites document.tex and latexmk rebuilds in place. Each directory holds
--   mark2tex-build  the source and output paths; its mtime marks the last use
--   mark2tex-lock/  while a build or watch runs, with the owner's PID inside;
--                   it appears by rename, so it never lacks the PID file
-- Directories without the marker are never touched.

local MARKER = "mark2tex-build"
local LOCK = "mark2tex-lock"
local MAX_AGE = 30 * 24 * 60 * 60

local function builds_directory(): string
	local base = os.getenv("XDG_CACHE_HOME")
	if not base or base == "" then base = (os.getenv("HOME") or "/tmp") .. "/.cache" end
	return absolute(base) .. "/mark2tex/builds"
end

local function build_directory(options: Options): string
	return builds_directory() .. "/" .. hex(sha2.digest256(options.output)):sub(1, 32)
end

local function shell_output(command: string): string
	local pipe = io.popen(command)
	local output = pipe:read("a")
	pipe:close()
	return (output:gsub("%s+$", ""))
end

-- The shell started by io.popen is our child, so its $PPID is our PID. After
-- os.exec in watch mode, latexmk keeps that PID.
local function own_pid(): string
	return shell_output("echo $PPID")
end

local function is_alive(pid: string): boolean
	return pid:match("^%d+$") ~= nil and shell_output("kill -0 " .. pid .. " 2>/dev/null && echo alive") == "alive"
end

local function remove_tree(path: string)
	local mode = lfs.symlinkattributes(path, "mode")
	if mode == "directory" then
		for name in lfs.dir(path) do
			if name ~= "." and name ~= ".." then remove_tree(path .. "/" .. name) end
		end
		local ok, err = lfs.rmdir(path)
		if not ok then error(err, 0) end
	elseif mode then
		local ok, err = os.remove(path)
		if not ok then error(err, 0) end
	end
end

-- The PID holding the lock on a build directory, or nil if it is free or stale.
local function lock_holder(build: string): string
	local lock = build .. "/" .. LOCK
	if not is_directory(lock) then return nil end
	local pid_file = lock .. "/pid"
	-- Only an interrupted removal leaves a lock without its PID file.
	if not is_file(pid_file) then return nil end
	local pid = read_file(pid_file):gsub("%s+$", "")
	if is_alive(pid) then return pid end
	return nil
end

-- The lock is prepared under a private name with its PID file and renamed
-- into place. Renaming a directory onto one that holds a file fails, so of
-- two processes only one gets the lock, and a kill at any point leaves either
-- no lock or a complete one.
local function acquire_lock(build: string, output: string)
	local lock = build .. "/" .. LOCK
	local pid = own_pid()
	local staging = ("%s.%s"):format(lock, pid)
	pcall(remove_tree, staging)
	local ok, err = lfs.mkdir(staging)
	if not ok then error(err, 0) end
	write_file(staging .. "/pid", pid .. "\n")
	for _ = 1, 2 do
		if os.rename(staging, lock) then return end
		local holder = lock_holder(build)
		if holder then
			pcall(remove_tree, staging)
			fail(("another mark2tex process (PID %s) is building %s"):format(holder, output))
		end
		remove_tree(lock)
	end
	pcall(remove_tree, staging)
	fail("could not lock the build directory " .. build)
end

local function release_lock(build: string)
	pcall(remove_tree, build .. "/" .. LOCK)
end

local function mark_used(build: string, options: Options)
	update_file(build .. "/" .. MARKER, options.source .. "\n" .. options.output .. "\n")
	lfs.touch(build .. "/" .. MARKER)
end

-- Build directories created by this tool, with the source each one builds.
local function known_builds(): {{string}}
	local found: {{string}} = {}
	local builds = builds_directory()
	if not is_directory(builds) then return found end
	for name in lfs.dir(builds) do
		local path = builds .. "/" .. name
		local marker = path .. "/" .. MARKER
		if #name == 32 and name:match("^%x+$") and lfs.symlinkattributes(path, "mode") == "directory"
			and is_file(marker) then
			found[#found + 1] = { path, read_file(marker):match("^([^\n]*)") }
		end
	end
	return found
end

-- Remove directories whose source is gone or that were unused for MAX_AGE.
-- Pruning must never stop a build, so every failure is ignored.
local function prune(keep: string, verbose: boolean)
	local ok, builds = pcall(known_builds)
	if not ok then return end
	for _, entry in ipairs(builds as {{string}}) do
		local path, source = entry[1], entry[2]
		local used = lfs.attributes(path .. "/" .. MARKER, "modification") as integer
		local stale = not is_file(source) or (used and os.time() - used > MAX_AGE)
		if path ~= keep and stale and not lock_holder(path) then
			if pcall(remove_tree, path) and verbose then
				io.stderr:write("Removed unused build files for ", source, "\n")
			end
		end
	end
end

local function clean(options: Options): integer
	local build = build_directory(options)
	if not is_directory(build) then
		io.stderr:write("No build files for ", options.output, "\n")
		return 0
	end
	local holder = lock_holder(build)
	if holder then fail(("build files for %s are in use by PID %s"):format(options.output, holder)) end
	remove_tree(build)
	io.stderr:write("Removed ", build, "\n")
	return 0
end

local function clean_all(): integer
	local removed, busy = 0, 0
	for _, entry in ipairs(known_builds()) do
		if lock_holder(entry[1]) then
			busy = busy + 1
		else
			remove_tree(entry[1])
			removed = removed + 1
		end
	end
	io.stderr:write(("Removed %d build directories"):format(removed))
	io.stderr:write(busy > 0 and ("; %d in use were kept.\n"):format(busy) or ".\n")
	return 0
end

-- Write document.tex and its inputs; unchanged files are left alone.
local function bibliography_setup(options: Options, resources: {string}): string
	local lines = {
		"\\usepackage[autostyle]{csquotes}",
		"\\usepackage[backend=biber,style=" .. options.citation_style .. "]{biblatex}",
	}
	for _, name in ipairs(resources) do lines[#lines + 1] = "\\addbibresource{" .. name .. "}" end
	return table.concat(lines, "\n")
end

-- Link the bibliography files under fixed names and drop links from earlier builds.
local function stage_bibliography(build: string, options: Options): {string}
	local resources: {string} = {}
	for index, path in ipairs(options.bibliography_files) do
		resources[index] = ("mark2tex-bibliography-%d.bib"):format(index)
		link_file(path, build .. "/" .. resources[index])
	end
	for name in lfs.dir(build) do
		local index = tonumber(name:match("^mark2tex%-bibliography%-(%d+)%.bib$"))
		if index and index > #resources then remove_file(build .. "/" .. name) end
	end
	return resources
end

local function stage_builtin(build: string, options: Options, root: string, resources: {string})
	local slides = options.format == "slides"
	local body = "\\fontsize{12.75bp}{19.125bp}\\selectfont"
	if options.font_size then
		local size = tonumber(options.font_size)
		body = ("\\fontsize{%dpt}{%gpt}\\selectfont"):format(size, size * 1.5)
	end
	update_file(build .. "/common.tex", render(read_file(template_file(root, "mark2tex-common.tex")), { BODY = body }))

	local footer = slides and SLIDE_FOOTER or ""
	if options.no_footer then
		footer = slides and "\\setbeamertemplate{footline}{}" or "\\pagestyle{empty}"
	end
	local values: {string: string} = {
		PAPER = options.paper, SIZE = options.font_size or "11", LANGUAGE = options.language,
		MARGINS = options.writing_margin and "left=18mm,right=72mm,top=20mm,bottom=20mm"
			or "textwidth=155mm,top=27mm,bottom=25mm",
		NUMBERING = options.numbered and "3" or "0",
		TOC = options.toc and "\\tableofcontents\\clearpage" or "",
		TITLE = latex_text(options.title or ""), AUTHOR = latex_text(options.author), DATE = latex_text(options.date),
		TITLEPAGE = options.title and (slides and "\\begin{frame}\\titlepage\\end{frame}" or "\\maketitle") or "",
		FRAGMENT = "mark2tex-content", FOOTER = footer,
		NOTES = options.speaker_notes and "\\setbeameroption{show notes on second screen=right}" or "",
		-- Without biblatex, \parencite (Mark2TeX's [@key]) falls back to \cite, so
		-- the document still compiles and shows the citation as unresolved.
		BIBLIOGRAPHY = #resources > 0 and bibliography_setup(options, resources)
			or "\\ProvideDocumentCommand{\\parencite}{o m}{\\IfValueTF{#1}{\\cite[#1]{#2}}{\\cite{#2}}}",
		PRINTBIBLIOGRAPHY = #resources == 0 and "" or (slides and PRINT_SLIDE_BIBLIOGRAPHY or PRINT_BIBLIOGRAPHY),
	}
	local template = read_file(template_file(root, slides and "mark2tex-slides.tex" or "mark2tex-article.tex"))
	update_file(build .. "/document.tex", render(template, values))
	remove_file(build .. "/mark2tex-template.tex")
end

-- The template becomes document.tex through a symlink; mark2tex-template.tex
-- carries the CLI settings as \MarkTwoTeX... macros and \ifMarkTwoTeX... switches.
local function stage_custom(build: string, options: Options, resources: {string})
	local image_name = ""
	for _, extension in ipairs({ "png", "jpg", "jpeg", "pdf" }) do
		remove_file(build .. "/mark2tex-title-image." .. extension)
	end
	if options.title_image then
		image_name = "mark2tex-title-image." .. extension_of(options.title_image)
		link_file(options.title_image, build .. "/" .. image_name)
	end
	local values: {{string}} = {
		{ "Title", latex_text(options.title or "") }, { "Author", latex_text(options.author) },
		{ "Date", latex_text(options.date) }, { "Format", options.format }, { "Paper", options.paper },
		{ "Language", options.language }, { "FontSize", options.font_size or "" },
		{ "SlideLevel", options.slide_level or "2" }, { "TitleImage", image_name },
		{ "Content", "\\input{mark2tex-content}" }, { "CitationStyle", options.citation_style },
		{ "BibliographySetup", #resources > 0 and bibliography_setup(options, resources) or "" },
	}
	local switches: {{string | boolean}} = {
		{ "HasTitle", options.title ~= nil }, { "HasTitleImage", image_name ~= "" },
		{ "Dozent", options.instructor or false }, { "SpeakerNotes", options.speaker_notes or false },
		{ "NoFooter", options.no_footer or false }, { "WritingMargin", options.writing_margin or false },
		{ "Numbered", options.numbered or false }, { "TOC", options.toc or false },
		{ "HasBibliography", #resources > 0 },
	}
	local lines: {string} = {}
	for _, entry in ipairs(values) do
		lines[#lines + 1] = ("\\newcommand{\\MarkTwoTeX%s}{%s}"):format(entry[1], entry[2])
	end
	for _, entry in ipairs(switches) do
		local name = entry[1] as string
		lines[#lines + 1] = "\\newif\\ifMarkTwoTeX" .. name
		if entry[2] then lines[#lines + 1] = "\\MarkTwoTeX" .. name .. "true" end
	end
	lines[#lines + 1] = "\\newcommand{\\MarkTwoTeXHideDozent}{}"
	update_file(build .. "/mark2tex-template.tex", table.concat(lines, "\n") .. "\n")
	link_file(options.custom_template, build .. "/document.tex")
	remove_file(build .. "/common.tex")
end

-- Write document.tex and its inputs; unchanged files are left alone.
local function stage(build: string, options: Options, root: string)
	local resources = stage_bibliography(build, options)
	if options.custom_template then
		stage_custom(build, options, resources)
	else
		stage_builtin(build, options, root, resources)
	end

	local config: {string: any} = { document_id = options.source }
	if options.format ~= "text" then
		config.profile = options.format
		config.slide_level = options.slide_level or "2"
		config.standalone_learning_blocks = options.format == "slides"
	end
	if options.instructor then config.audience = "instructor" end
	if options.h1 then config.h1 = options.h1 end
	update_file(build .. "/mark2tex-settings.lua",
		"return " .. lua_literal({ source = options.source, config = config } as {string: any}) .. "\n")
	update_file(build .. "/mark2tex-content-loader.lua", CONTENT_LOADER)
	update_file(build .. "/mark2tex-content.tex", "\\directlua{dofile('mark2tex-content-loader.lua')}\n")
end

-- latexmk runs in the build directory, so inherited relative entries are made
-- absolute. The source and template directories hold relative inputs such as
-- images and a template's own include files.
local function set_search_paths(root: string, options: Options)
	local local_directories = { directory_of(options.source) }
	if options.custom_template and directory_of(options.custom_template) ~= local_directories[1] then
		local_directories[2] = directory_of(options.custom_template)
	end
	-- A standard template's directories follow the source and template ones.
	for _, directory in ipairs(options.template_paths or {}) do local_directories[#local_directories + 1] = directory end
	local locals = table.concat(local_directories, ":")
	local fonts = table.concat(options.template_fonts or {}, ":")
	for _, entry in ipairs({
		{ "TEXINPUTS", ".:" .. root .. ":" .. locals },
		{ "LUAINPUTS", root .. ":" .. locals },
		{ "OPENTYPEFONTS", fonts },
		{ "TTFONTS", fonts },
	}) do
		local parts: {string} = {}
		if entry[2] ~= "" then parts[1] = entry[2] end
		for part in ((os.getenv(entry[1]) or "") .. ":"):gmatch("([^:]*):") do
			if part ~= "" then parts[#parts + 1] = part:sub(1, 1) == "/" and part or absolute(part) end
		end
		-- The trailing colon keeps the default TeX search path.
		texos.setenv(entry[1], table.concat(parts, ":") .. ":")
	end
end

-- Biber runs only with a bibliography; latexmk then decides when it is needed.
local function latexmk_command(options: Options): {string}
	return {
		"latexmk", "-norc", "-lualatex", "-recorder",
		#options.bibliography_files > 0 and "-bibtex" or "-bibtex-",
		"-halt-on-error", "-file-line-error", "-no-shell-escape",
	}
end

-- The LaTeX log, or latexmk's transcript when LaTeX never started.
local function log_of(build: string): string
	for _, name in ipairs({ "document.log", "build.log" }) do
		if is_file(build .. "/" .. name) then return build .. "/" .. name end
	end
end

local function copy_log(build: string, log_file: string)
	local log = log_of(build)
	if log_file and log then publish(log, log_file) end
end

local function print_log_tail(build: string)
	local log = log_of(build)
	if not log then return end
	local lines: {string} = {}
	for line in (read_file(log) .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
	for index = math.max(1, #lines - 40), #lines do io.stderr:write(lines[index], "\n") end
	io.stderr:write("Build files: ", build, "\n")
end

-- latexmk only rebuilds when a recorded input changes. A first run cut short
-- before the conversion never recorded the Markdown, so later edits would go
-- unnoticed and latexmk would only repeat the old failure. Start afresh then.
local function forget_incomplete_run(build: string, source: string)
	local database = build .. "/document.fdb_latexmk"
	if is_file(database) and not read_file(database):find('"' .. source .. '"', 1, true) then
		os.remove(database)
	end
end

local function build_once(build: string, options: Options): integer
	local variant = options.variant and (" (" .. options.variant:gsub(":", ", ") .. ")") or ""
	io.stderr:write("Compiling ", options.source:match("[^/]+$"), variant, "…\n")
	local command: {string} = {}
	for _, part in ipairs(latexmk_command(options)) do command[#command + 1] = shell_quote(part) end
	command[#command + 1] = "-interaction=nonstopmode"
	command[#command + 1] = "document.tex"
	-- No new session: Ctrl-C reaches latexmk and LuaLaTeX with the CLI.
	local pipe = io.popen("cd " .. shell_quote(build) .. " && exec " .. table.concat(command, " ") .. " 2>&1")
	local log = assert(io.open(build .. "/build.log", "wb"))
	for line in pipe:lines() do
		log:write(line, "\n")
		if options.verbose then io.stderr:write(line, "\n") end
	end
	log:close()
	local _, _, status = pipe:close()
	copy_log(build, options.log_file)
	if status ~= 0 or not is_file(build .. "/document.pdf") then
		if not options.verbose then print_log_tail(build) end
		io.stderr:write("mark2tex: LaTeX compilation failed\n")
		return 1
	end
	publish(build .. "/document.pdf", options.output)
	print(options.output)
	return 0
end

local function perl_string(value: string): string
	return "'" .. value:gsub("\\", "\\\\"):gsub("'", "\\'") .. "'"
end

-- What --hook-stage needs to prepare a watched build again.
local record Invocation
	cwd: string
	arguments: {string}
	output: string
	template: string
end
local INVOCATION = "mark2tex-invocation.lua"

-- Replace this process with latexmk -pvc; the hooks below run after each pass.
-- Before every LaTeX run, --hook-stage reads the front matter again, so a new
-- title or layout setting shows up without a restart.
local function watch(build: string, options: Options, arguments: {string})
	local texlua = "texlua"
	local script = resolve_links(absolute(arg[0]))
	local function hook(...: string): string
		local parts = { shell_quote(texlua), shell_quote(script) }
		for _, part in ipairs({ ... }) do parts[#parts + 1] = shell_quote(part) end
		return table.concat(parts, " ")
	end
	update_file(build .. "/" .. INVOCATION, "return " .. lua_literal({
		cwd = lfs.currentdir(), arguments = arguments, output = options.output,
		template = options.custom_template or "",
	} as {string: any}) .. "\n")
	update_file(build .. "/mark2tex.latexmkrc", table.concat({
		"$lualatex = " .. perl_string(hook("--hook-stage", build) .. " && lualatex %O %S") .. ";",
		"$success_cmd = " .. perl_string(hook("--hook-success", build, options.output, options.log_file)) .. ";",
		"$failure_cmd = " .. perl_string(hook("--hook-failure", build, options.log_file)) .. ";",
		"$sleep_time = 0.3;", -- latexmk polls every 2 s by default
		"",
	}, "\n"))
	assert(lfs.chdir(build))
	local command: {string} = {}
	for _, part in ipairs(latexmk_command(options)) do command[#command + 1] = part end
	for _, part in ipairs({ "-r", "mark2tex.latexmkrc", "-pvc", "-view=none" }) do command[#command + 1] = part end
	if not options.verbose then command[#command + 1] = "-silent" end
	command[#command + 1] = "-interaction=nonstopmode"
	command[#command + 1] = "document.tex"
	io.stderr:write("Watching ", options.source, " (Ctrl-C to stop).\n")
	io.stderr:flush()
	local _, err = texos.exec(command)
	fail("could not start latexmk: " .. tostring(err))
end

local function run_hook(arguments: {string}): integer
	if arguments[1] == "--hook-stage" and arguments[2] then
		local build = arguments[2]
		local saved = dofile(build .. "/" .. INVOCATION) as Invocation
		assert(lfs.chdir(saved.cwd))
		local root = script_directory()
		local options = prepare(saved.arguments, root)
		-- The output names the build directory, and the template's directory is
		-- on the search path latexmk started with.
		if options.output ~= saved.output or (options.custom_template or "") ~= saved.template then
			fail("the output PDF or the template changed; restart mark2tex --watch to use it")
		end
		stage(build, options, root)
		return 0
	end
	-- Each pass counts as a use, so a long watch session does not age out.
	if arguments[2] then lfs.touch(arguments[2] .. "/" .. MARKER) end
	if arguments[1] == "--hook-success" and arguments[2] and arguments[3] then
		copy_log(arguments[2], arguments[4])
		publish(arguments[2] .. "/document.pdf", arguments[3])
		print(arguments[3])
		return 0
	elseif arguments[1] == "--hook-failure" and arguments[2] then
		copy_log(arguments[2], arguments[3])
		print_log_tail(arguments[2])
		io.stderr:write("mark2tex: LaTeX compilation failed; waiting for changes\n")
		return 0
	end
	fail("invalid hook call")
end

-- Build, watch or clean every variant, each in a child process of its own
-- (with its own build directory and lock), all at once.
local function run_variants(arguments: {string}, options: Options, root: string): integer
	local runs: {{string}} = {}
	local any_slides = false
	for _, variant in ipairs(options.variants) do
		local child: {string} = {}
		for _, argument in ipairs(arguments) do child[#child + 1] = argument end
		child[#child + 1] = "--variant"
		child[#child + 1] = variant
		-- Check every variant here, so an error is reported once and before
		-- any build starts.
		texos.setenv(QUIET_VARIABLE, "1")
		prepare(child, root)
		any_slides = any_slides or variant:match("^slides:") ~= nil
		runs[#runs + 1] = child
	end
	if options.speaker_notes and not any_slides then fail("--speaker-notes requires a slides format") end
	if options.h1 and not any_slides then fail("--h1 requires a slides format") end

	local script = resolve_links(absolute(arg[0]))
	local commands: {string} = {}
	for index, child in ipairs(runs) do
		local parts = { "texlua", shell_quote(script) }
		for _, argument in ipairs(child) do parts[#parts + 1] = shell_quote(argument) end
		commands[index] = table.concat(parts, " ")
	end

	if options.watch then
		-- A shell runs the watches and stops them all on Ctrl-C or SIGTERM. Its
		-- background jobs ignore SIGINT, so the trap sends them SIGTERM, by PID:
		-- kill 0 could reach whoever started mark2tex.
		local script_lines = { "pids=", "trap 'trap - INT TERM; kill $pids 2>/dev/null' INT TERM" }
		for _, command in ipairs(commands) do
			script_lines[#script_lines + 1] = command .. " </dev/null & pids=\"$pids $!\""
		end
		script_lines[#script_lines + 1] = "wait"
		io.stderr:write(("Watching %d variants of %s (Ctrl-C to stop).\n"):format(#commands, options.source))
		io.stderr:flush()
		local _, err = texos.exec({ "sh", "-c", table.concat(script_lines, "\n") })
		fail("could not start the watches: " .. tostring(err))
	end

	-- Each child's messages go to a file of their own and are shown in order,
	-- so the log tails of two failing builds do not interleave.
	local pipes: {FILE} = {}
	local messages: {string} = {}
	for index, command in ipairs(commands) do
		messages[index] = os.tmpname()
		pipes[index] = assert(io.popen(command .. " 2>" .. shell_quote(messages[index])))
	end
	local status = 0
	for index, pipe in ipairs(pipes) do
		local output = pipe:read("a")
		local _, _, code = pipe:close()
		io.stderr:write(read_file(messages[index]) or "")
		os.remove(messages[index])
		io.write(output)
		io.stdout:flush()
		if code == 2 or (code ~= 0 and status == 0) then status = code as integer end
	end
	return status
end

local function main(arguments: {string}): integer
	if arguments[1] and arguments[1]:match("^%-%-hook%-") then
		return run_hook(arguments)
	end
	math.randomseed(os.time())
	local root = script_directory()
	if arguments[1] == "--templates" and #arguments == 1 then return list_templates(root) end
	local options = prepare(arguments, root)
	if options.clean_all then return clean_all() end
	if options.variants then return run_variants(arguments, options, root) end
	if options.clean then return clean(options) end
	local build = build_directory(options)
	make_directories(build)
	-- A lock left by a killed process names a dead PID and is taken over.
	acquire_lock(build, options.output)
	-- The watch lock passes to latexmk with the PID and is released when it exits.
	local ok, result = pcall(function(): integer
		mark_used(build, options)
		prune(build, options.verbose)
		stage(build, options, root)
		set_search_paths(root, options)
		forget_incomplete_run(build, options.source)
		if options.watch then
			watch(build, options, arguments)
		end
		return build_once(build, options)
	end)
	release_lock(build)
	if not ok then error(result, 0) end
	return result as integer
end

local ok, result = pcall(main, arg as {string})
if not ok then
	io.stderr:write("mark2tex: ", tostring(result), "\n")
	os.exit(1)
end
os.exit(result as integer)
