-- Compile a Markdown file to PDF with Mark2TeX, LuaLaTeX and latexmk.
--
-- This is the texlua replacement for the Python CLI in cli/mark2tex_cli. It
-- covers the built-in layouts and --watch; see TEXLUA_CLI_PLAN.md for what is
-- still missing.
--
-- Each source and option set gets a persistent build directory, so latexmk
-- decides what is out of date. The Markdown is converted inside the LuaLaTeX
-- run, which records the source in the .fls file; that is how latexmk -pvc
-- notices changes to it in --watch mode.

local lfs = require("lfs")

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

local SLIDE_FOOTER = [[\setbeamertemplate{footline}{%
  \leavevmode\hbox to \paperwidth{\hskip10mm\sffamily\scriptsize
    \MarkTwoTeXFooter\hfil\insertframenumber\hskip10mm}\vskip3mm}
]]

-- Loaded by the generated content file inside the LuaLaTeX run. It converts
-- the source with the same settings the CLI passes and inputs the result.
local CONTENT_LOADER = [[
local settings = dofile("mark2tex-settings.lua")
local path = kpse.find_file("mark2tex.lua", "lua") or kpse.find_file("mark2tex.lua")
if not path then
  tex.error("mark2tex.lua not found", { "Install the Mark2TeX Lua files where Kpathsea can find them." })
  return
end
local mark2tex = dofile(path)
local output, err = mark2tex.convert(settings.source, settings.config)
if not output then
  tex.error("Mark2TeX failed to convert " .. settings.source, { err or "unknown error" })
  return
end
tex.sprint("\\input{" .. output:gsub("\\", "/") .. "}")
]]

local record Options
	source: string
	output: string
	format: string
	title: string
	author: string
	date: string
	instructor: boolean
	watch: boolean
	verbose: boolean
	clean: boolean
	clean_all: boolean
end

local USAGE = [[
usage: mark2tex SOURCE [options]
       mark2tex --clean SOURCE [-o FILE | --format ... --instructor]
       mark2tex --clean-all

Compile a Markdown file to PDF with LuaLaTeX. Build files live in
$XDG_CACHE_HOME/mark2tex (default ~/.cache/mark2tex), one directory per
output PDF. Directories whose source is gone or that have not been used for
30 days are removed automatically.

options:
  -o, --output FILE   output PDF (default: beside the input)
  --format FORMAT     text, handout or slides (default: text)
  --title TEXT        document title as plain text
  --author TEXT       author as plain text
  --date TEXT         date as plain text
  --instructor        build the instructor edition
  --watch             rebuild whenever an input changes
  -v, --verbose       stream the LaTeX output
  --clean             remove the build directory for this output
  --clean-all         remove every build directory not in use
  --version           print the version
  -h, --help          print this help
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

-- Rewrite only on change, so unchanged files keep their timestamps.
local function update_file(path: string, content: string)
	if not is_file(path) or read_file(path) ~= content then
		write_file(path, content)
	end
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

local function parse_arguments(arguments: {string}): Options
	local options: Options = { format = "text", author = "", date = "" }
	local takes_value: {string: string} = {
		["-o"] = "output", ["--output"] = "output", ["--format"] = "format",
		["--title"] = "title", ["--author"] = "author", ["--date"] = "date",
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
			(options as {string: string})[field] = value
		elseif argument == "--instructor" or argument == "--dozent" then
			options.instructor = true
		elseif argument == "--watch" then
			options.watch = true
		elseif argument == "-v" or argument == "--verbose" then
			options.verbose = true
		elseif argument == "--clean" then
			options.clean = true
		elseif argument == "--clean-all" then
			options.clean_all = true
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
	if options.format ~= "text" and options.format ~= "handout" and options.format ~= "slides" then
		fail("--format expects text, handout or slides")
	end
	return options
end

local function validate(options: Options)
	local source = absolute(options.source)
	local extension = (source:match("%.([^./]+)$") or ""):lower()
	if extension ~= "md" and extension ~= "markdown" then fail("input must be a .md or .markdown file") end
	-- A deleted source can still have its build directory cleaned.
	if not is_file(source) and not options.clean then fail("source file not found: " .. source) end
	options.source = source

	if options.output then
		options.output = absolute(options.output)
	else
		local suffix = options.format == "text" and "" or "-" .. options.format
		if options.instructor then suffix = suffix .. "-dozent" end
		options.output = source:gsub("%.[^./]+$", "") .. suffix .. ".pdf"
	end
	if not options.output:lower():match("%.pdf$") or is_directory(options.output)
		or not is_directory(directory_of(options.output)) or options.output == source then
		fail("expected a separate .pdf file in an existing directory: " .. options.output)
	end

	if options.clean then return end
	for _, command in ipairs({ "latexmk", "lualatex" }) do
		local probe = io.popen("command -v " .. command .. " 2>/dev/null")
		local found = probe:read("a")
		probe:close()
		if found == "" then fail(command .. " is not on PATH") end
	end
end

-- The directory holding this script, mark2tex.sty and mark2tex.lua.
local function script_directory(): string
	return directory_of(absolute(arg[0]))
end

local function templates_directory(root: string): string
	for _, candidate in ipairs({ root .. "/templates", root .. "/cli/mark2tex_cli/templates" }) do
		if is_directory(candidate) then return candidate end
	end
	fail("built-in templates not found next to " .. root)
end

-- Build directories ---------------------------------------------------------
--
-- One directory per output PDF, so changing the title or another option only
-- rewrites document.tex and latexmk rebuilds in place. Each directory holds
--   mark2tex-build  the source and output paths; its mtime marks the last use
--   mark2tex-lock/  while a build or watch runs, with the owner's PID inside
-- Directories without the marker are never touched.

local MARKER = "mark2tex-build"
local LOCK = "mark2tex-lock"
local MAX_AGE = 30 * 24 * 60 * 60
-- A lock without a PID file is being created right now, unless it is older.
local LOCK_GRACE = 10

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
	if not is_file(pid_file) then
		local created = lfs.attributes(lock, "modification") as integer
		if created and os.time() - created < LOCK_GRACE then return "unknown" end
		return nil
	end
	local pid = read_file(pid_file):gsub("%s+$", "")
	if is_alive(pid) then return pid end
	return nil
end

local function acquire_lock(build: string, output: string)
	local lock = build .. "/" .. LOCK
	for _ = 1, 2 do
		if lfs.mkdir(lock) then
			write_file(lock .. "/pid", own_pid() .. "\n")
			return
		end
		local holder = lock_holder(build)
		if holder then
			fail(("another mark2tex process (PID %s) is building %s"):format(holder, output))
		end
		remove_tree(lock)
	end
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
local function stage(build: string, options: Options, templates: string)
	local slides = options.format == "slides"
	local common = render(read_file(templates .. "/common.tex"), { BODY = "\\fontsize{12.75bp}{19.125bp}\\selectfont" })
	update_file(build .. "/common.tex", common)

	local values: {string: string} = {
		PAPER = "a4", SIZE = "11", LANGUAGE = "ngerman",
		MARGINS = "textwidth=155mm,top=27mm,bottom=25mm",
		NUMBERING = "0", TOC = "",
		TITLE = latex_text(options.title or ""), AUTHOR = latex_text(options.author), DATE = latex_text(options.date),
		TITLEPAGE = options.title and (slides and "\\begin{frame}\\titlepage\\end{frame}" or "\\maketitle") or "",
		FRAGMENT = "mark2tex-content", FOOTER = slides and SLIDE_FOOTER or "", NOTES = "",
		-- Without biblatex, \parencite (Mark2TeX's [@key]) falls back to \cite.
		BIBLIOGRAPHY = "\\ProvideDocumentCommand{\\parencite}{o m}{\\IfValueTF{#1}{\\cite[#1]{#2}}{\\cite{#2}}}",
		PRINTBIBLIOGRAPHY = "",
	}
	local template = read_file(templates .. "/" .. (slides and "slides.tex" or "article.tex"))
	update_file(build .. "/document.tex", render(template, values))

	local config: {string: any} = { document_id = options.source }
	if options.format ~= "text" then
		config.profile = options.format
		config.slide_level = "2"
		config.standalone_learning_blocks = slides
	end
	if options.instructor then config.audience = "instructor" end
	update_file(build .. "/mark2tex-settings.lua",
		"return " .. lua_literal({ source = options.source, config = config } as {string: any}) .. "\n")
	update_file(build .. "/mark2tex-content-loader.lua", CONTENT_LOADER)
	update_file(build .. "/mark2tex-content.tex", "\\directlua{dofile('mark2tex-content-loader.lua')}\n")
end

local function set_search_paths(root: string, source: string)
	local source_directory = directory_of(source)
	for _, entry in ipairs({
		{ "TEXINPUTS", ".:" .. root .. ":" .. source_directory },
		{ "LUAINPUTS", root .. ":" .. source_directory },
	}) do
		local inherited = os.getenv(entry[1]) or ""
		texos.setenv(entry[1], entry[2] .. ":" .. inherited .. (inherited:sub(-1) == ":" and "" or ":"))
	end
end

local LATEXMK = {
	"latexmk", "-norc", "-lualatex", "-recorder", "-bibtex-",
	"-halt-on-error", "-file-line-error", "-no-shell-escape",
}

local function print_log_tail(build: string)
	local log = build .. "/document.log"
	if not is_file(log) then log = build .. "/build.log" end
	if not is_file(log) then return end
	local lines: {string} = {}
	for line in (read_file(log) .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
	for index = math.max(1, #lines - 40), #lines do io.stderr:write(lines[index], "\n") end
	io.stderr:write("Build files: ", build, "\n")
end

local function build_once(build: string, options: Options): integer
	io.stderr:write("Compiling ", options.source:match("[^/]+$"), "…\n")
	local command: {string} = {}
	for _, part in ipairs(LATEXMK) do command[#command + 1] = shell_quote(part) end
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

-- Replace this process with latexmk -pvc; the hooks below run after each pass.
local function watch(build: string, options: Options)
	local texlua = "texlua"
	local script = absolute(arg[0])
	local function hook(...: string): string
		local parts = { shell_quote(texlua), shell_quote(script) }
		for _, part in ipairs({ ... }) do parts[#parts + 1] = shell_quote(part) end
		return table.concat(parts, " ")
	end
	update_file(build .. "/mark2tex.latexmkrc", table.concat({
		"$success_cmd = " .. perl_string(hook("--hook-success", build, options.output)) .. ";",
		"$failure_cmd = " .. perl_string(hook("--hook-failure", build)) .. ";",
		"",
	}, "\n"))
	assert(lfs.chdir(build))
	local command: {string} = {}
	for _, part in ipairs(LATEXMK) do command[#command + 1] = part end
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
	-- Each pass counts as a use, so a long watch session does not age out.
	if arguments[2] then lfs.touch(arguments[2] .. "/" .. MARKER) end
	if arguments[1] == "--hook-success" and arguments[2] and arguments[3] then
		publish(arguments[2] .. "/document.pdf", arguments[3])
		print(arguments[3])
		return 0
	elseif arguments[1] == "--hook-failure" and arguments[2] then
		print_log_tail(arguments[2])
		io.stderr:write("mark2tex: LaTeX compilation failed; waiting for changes\n")
		return 0
	end
	fail("invalid hook call")
end

local function main(arguments: {string}): integer
	if arguments[1] and arguments[1]:match("^%-%-hook%-") then
		return run_hook(arguments)
	end
	math.randomseed(os.time())
	local options = parse_arguments(arguments)
	if options.clean_all then return clean_all() end
	validate(options)
	if options.clean then return clean(options) end
	local root = script_directory()
	local templates = templates_directory(root)
	local build = build_directory(options)
	make_directories(build)
	-- A lock left by a killed process names a dead PID and is taken over.
	acquire_lock(build, options.output)
	-- The watch lock passes to latexmk with the PID and is released when it exits.
	local ok, result = pcall(function(): integer
		mark_used(build, options)
		prune(build, options.verbose)
		stage(build, options, templates)
		set_search_paths(root, options.source)
		if options.watch then
			watch(build, options)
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
