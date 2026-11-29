-- Line coverage for the Teal sources, without dependencies.
--
--   texlua tests/coverage.lua run SCRIPT [ARGS...]   run a script, record lines
--   texlua tests/coverage.lua report [MINIMUM]       the modules in src/mark2tex/
--   texlua tests/coverage.lua report-cli [MINIMUM]   the CLI in src/cli/
--
-- A report prints the lines never run, writes annotated listings and fails
-- below MINIMUM percent.
--
-- The bundle compiles every module under the chunk name of its Teal source,
-- and Teal keeps line numbers, so a line hook sees src/mark2tex/<module>.tl
-- lines directly. mark2tex-cli.lua is the generated CLI plus a shebang line,
-- so its lines are one further down than in src/cli/mark2tex-cli.tl.
-- Executable lines come from texluac's listing of the generated Lua in
-- build/teal/ (make teal-check writes it), which includes functions that
-- never ran.
--
-- Hits accumulate in tests/tmp/coverage.hits until the file is removed. With
-- MARK2TEX_COVERAGE_DIR set, every process writes a file of its own there
-- instead, for the CLI's parallel and nested processes (see make coverage-cli).

local HITS = "tests/tmp/coverage.hits"
local CLI_HITS = "tests/tmp/coverage-cli"
local LISTINGS = "tests/tmp/coverage"
local PREFIX = "src/mark2tex/"

local mode = arg[1]

local function read_lines(path)
	local file = io.open(path, "rb")
	if not file then return nil end
	local lines = {}
	for line in (file:read("a") .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
	file:close()
	if lines[#lines] == "" then lines[#lines] = nil end
	return lines
end

local function load_hits(paths)
	local hits = {}
	for _, path in ipairs(paths) do
		for _, entry in ipairs(read_lines(path) or {}) do
			local module, line = entry:match("^(%S+)\t(%d+)$")
			if module then
				hits[module] = hits[module] or {}
				hits[module][tonumber(line)] = true
			end
		end
	end
	return hits
end

local function shell_lines(command)
	local pipe = assert(io.popen(command))
	local lines = {}
	for line in pipe:read("a"):gmatch("[^\n]+") do lines[#lines + 1] = line end
	pipe:close()
	return lines
end

if mode == "run" then
	local script = assert(arg[2], "usage: coverage.lua run SCRIPT [ARGS...]")
	local directory = os.getenv("MARK2TEX_COVERAGE_DIR")
	local hits = directory and {} or load_hits({ HITS })
	-- Cache per source string: debug.getinfo is the expensive part.
	local module_of, offset_of = {}, {}
	local function hook(_, line)
		local source = debug.getinfo(2, "S").source
		local module = module_of[source]
		if module == nil then
			module = source:match("^@.-" .. PREFIX:gsub("%p", "%%%0") .. "([%w_]+)%.tl$") or false
			offset_of[source] = 0
			if not module and (source:match("^@.-mark2tex%-cli%.lua$") or source:match("^@.-/mark2tex$")) then
				module, offset_of[source] = "cli", 1
			end
			module_of[source] = module
		end
		if module then
			local lines = hits[module]
			if not lines then
				lines = {}
				hits[module] = lines
			end
			lines[line - offset_of[source]] = true
		end
	end
	local function save()
		debug.sethook()
		local path = HITS
		if directory then
			local pid = shell_lines("echo $PPID")[1] or "0"
			path = ("%s/%s-%d-%d.hits"):format(directory, pid, os.time(), math.random(1, 1e9))
		else
			assert(os.execute("mkdir -p tests/tmp"))
		end
		local file = assert(io.open(path, "wb"))
		for module, lines in pairs(hits) do
			for line in pairs(lines) do file:write(module, "\t", line, "\n") end
		end
		file:close()
	end
	-- Hooks are per coroutine.
	local create, wrap = coroutine.create, coroutine.wrap
	coroutine.create = function(body)
		return create(function(...) debug.sethook(hook, "l"); return body(...) end)
	end
	coroutine.wrap = function(body)
		return wrap(function(...) debug.sethook(hook, "l"); return body(...) end)
	end
	local exit = os.exit
	os.exit = function(...)
		save()
		return exit(...)
	end
	-- texlua's os.exec replaces the process, as the CLI's watch mode does.
	local exec = os.exec
	if exec then
		os.exec = function(...)
			save()
			return exec(...)
		end
	end
	local script_args = { [0] = script }
	for index = 3, #arg do script_args[#script_args + 1] = arg[index] end
	arg = script_args
	debug.sethook(hook, "l")
	dofile(script)
	save()
	return
end

if mode ~= "report" and mode ~= "report-cli" then
	io.stderr:write("usage: texlua tests/coverage.lua run SCRIPT [ARGS...] | report [MINIMUM] | report-cli [MINIMUM]\n")
	os.exit(2)
end

-- Lines that carry instructions, minus the bare "end" of a block: its
-- implicit return only runs when a function falls off the end.
local function executable_lines(module)
	local generated = "build/teal/" .. module .. ".lua"
	local code = assert(read_lines(generated), generated .. " is missing; run make teal-check first")
	local pipe = assert(io.popen("texluac -l -l -p '" .. generated .. "' 2>&1"))
	local listing = pipe:read("a")
	pipe:close()
	local lines = {}
	for line in listing:gmatch("\n%s*%d+%s+%[(%d+)%]") do
		local number = tonumber(line)
		local text = code[number] or ""
		if not text:match("^%s*end[%s%),;]*$") and not text:match("^%s*else%s*$") then lines[number] = true end
	end
	return lines
end

local function ranges(numbers)
	table.sort(numbers)
	local parts, first, last = {}, nil, nil
	for _, number in ipairs(numbers) do
		if last and number == last + 1 then
			last = number
		else
			if first then parts[#parts + 1] = first == last and tostring(first) or first .. "-" .. last end
			first, last = number, number
		end
	end
	if first then parts[#parts + 1] = first == last and tostring(first) or first .. "-" .. last end
	return table.concat(parts, ", ")
end

-- Each module: its name in the hits, and its Teal source.
local modules = {}
local hits
if mode == "report-cli" then
	local files = shell_lines("ls " .. CLI_HITS .. "/*.hits 2>/dev/null")
	hits = load_hits(files)
	assert(next(hits), "no CLI data in " .. CLI_HITS .. "; run make coverage-cli")
	modules[1] = { name = "cli", source = "src/cli/mark2tex-cli.tl" }
else
	hits = load_hits({ HITS })
	assert(next(hits), HITS .. " has no data; run the tests through coverage.lua run first")
	for _, name in ipairs(shell_lines("ls " .. PREFIX)) do
		local module = name:match("^([%w_]+)%.tl$")
		if module then modules[#modules + 1] = { name = module, source = PREFIX .. module .. ".tl" } end
	end
	table.sort(modules, function(a, b) return a.name < b.name end)
end
assert(os.execute("mkdir -p " .. LISTINGS))

local total_lines, total_hit = 0, 0
local rows = {}
for _, entry in ipairs(modules) do
	local module = entry.name
	local executable = executable_lines(module)
	local seen = hits[module] or {}
	local count, hit, missed = 0, 0, {}
	for line in pairs(executable) do
		count = count + 1
		if seen[line] then hit = hit + 1 else missed[#missed + 1] = line end
	end
	total_lines, total_hit = total_lines + count, total_hit + hit
	if count > 0 then
		rows[#rows + 1] = { module = module, count = count, hit = hit, missed = missed }
		local source = read_lines(entry.source) or {}
		local out = assert(io.open(LISTINGS .. "/" .. module .. ".tl.txt", "wb"))
		for number, text in ipairs(source) do
			local mark = not executable[number] and "      " or seen[number] and "      " or "  >>> "
			out:write(("%s%4d  %s\n"):format(mark, number, text))
		end
		out:close()
	end
end

table.sort(rows, function(a, b) return a.hit / a.count < b.hit / b.count end)
print(("%-18s %6s %6s  %s"):format("module", "lines", "cover", "lines never run"))
for _, row in ipairs(rows) do
	local missed = ranges(row.missed)
	if #missed > 70 then missed = missed:sub(1, 67):gsub(",[^,]*$", "") .. ", …" end
	print(("%-18s %6d %5.1f%%  %s"):format(row.module, row.count, 100 * row.hit / row.count, missed))
end
print(("%-18s %6d %5.1f%%"):format("total", total_lines, 100 * total_hit / total_lines))
print("Annotated listings (>>> marks lines never run): " .. LISTINGS .. "/")

local minimum = tonumber(arg[2])
local percent = 100 * total_hit / total_lines
if minimum and percent < minimum then
	io.stderr:write(("Coverage %.1f%% is below the minimum of %.1f%%.\n"):format(percent, minimum))
	os.exit(1)
end
