-- A metadata block at the very start of a Markdown file, as in Pandoc:
--
--   ---
--   title: "Lecture 5: Heat"
--   bibliography: [refs.bib, extra.bib]
--   toc: true
--   ---
--
-- It reads a small YAML subset: "key: value" scalars, single- or
-- double-quoted strings, true/false/yes/no, [a, b] lists, "- item" lines
-- below a key without a value, and # comments. The block counts only when it
-- closes with --- or ... and its first entry is a key, so a leading thematic
-- break followed by prose stays what it was.

local type Value = string | boolean | {string}

local record front_matter
	type Value = Value
	-- Metadata (nil without a block) and the source with the block's lines
	-- blanked, so line numbers stay put. A malformed block gives nil, the
	-- source, an error message and its line.
	split: function(source: string): {string: Value}, string, string, integer
	-- The same entries in a file of their own (no --- fences), such as a
	-- template's template.yaml: metadata, or nil, an error and its line.
	read: function(text: string): {string: Value}, string, integer
end

local KEY = "^([%a_][%w_-]*):(.*)$"

local function trim(text: string): string
	return (text:match("^%s*(.-)%s*$"))
end

-- A scalar: quotes are removed, unquoted words may be booleans.
local function scalar(text: string): string | boolean
	text = trim(text)
	local quote = text:sub(1, 1)
	if (quote == '"' or quote == "'") and #text >= 2 and text:sub(-1) == quote then
		local inner = text:sub(2, -2)
		if quote == "'" then return (inner:gsub("''", "'")) end
		return (inner:gsub('\\(.)', { ['"'] = '"', ["\\"] = "\\", n = "\n", t = "\t" }))
	end
	text = text:gsub("%s+#.*$", "")
	local lower = text:lower()
	if lower == "true" or lower == "yes" then return true end
	if lower == "false" or lower == "no" then return false end
	return text
end

-- [a, "b, c", d] split at commas outside quotes.
local function flow_list(text: string): {string}
	local items: {string} = {}
	local current: {string} = {}
	local quote: string = nil
	for character in text:gmatch(".") do
		if quote then
			current[#current + 1] = character
			if character == quote then quote = nil end
		elseif character == '"' or character == "'" then
			quote = character
			current[#current + 1] = character
		elseif character == "," then
			items[#items + 1] = tostring(scalar(table.concat(current)))
			current = {}
		else
			current[#current + 1] = character
		end
	end
	local last = trim(table.concat(current))
	if last ~= "" or #items > 0 then items[#items + 1] = tostring(scalar(last)) end
	return items
end

local function is_fence(line: string, closing: boolean): boolean
	local text = line:gsub("%s+$", "")
	return text == "---" or (closing and text == "...")
end

-- The entries on lines first to last: metadata, or nil, an error and its line.
local function entries(lines: {string}, first: integer, last: integer): {string: Value}, string, integer
	local metadata: {string: Value} = {}
	local list_key: string
	for index = first, last do
		local line = lines[index]
		local text = trim(line)
		local function fail(message: string): {string: Value}, string, integer
			return nil, message, index
		end
		if text == "" or text:sub(1, 1) == "#" then
			-- blank lines and comments
		elseif line:match("^%s+%-%s") or line:match("^%-%s") then
			if not list_key then return fail("list item without a key above it") end
			local items = metadata[list_key] as {string}
			items[#items + 1] = tostring(scalar(text:match("^%-%s+(.*)$")))
		else
			local key, rest = line:match(KEY)
			if not key then return fail("expected key: value, got " .. text) end
			if metadata[key] ~= nil then return fail("duplicate key " .. key) end
			rest = trim(rest)
			list_key = nil
			if rest == "" then
				-- A list may follow; without items the value is empty.
				metadata[key] = {}
				list_key = key
			elseif rest:sub(1, 1) == "[" then
				if rest:sub(-1) ~= "]" then return fail("unclosed list for " .. key) end
				metadata[key] = flow_list(rest:sub(2, -2))
			else
				metadata[key] = scalar(rest)
			end
		end
	end
	for key, value in pairs(metadata) do
		if value is {string} and #value == 0 then metadata[key] = "" end
	end
	return metadata
end

local function split_lines(text: string): {string}
	local lines: {string} = {}
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
	return lines
end

function front_matter.read(text: string): {string: Value}, string, integer
	local lines = split_lines((text:gsub("\r\n", "\n")))
	return entries(lines, 1, #lines)
end

function front_matter.split(source: string): {string: Value}, string, string, integer
	local lines = split_lines(source)
	if not lines[1] or not is_fence(lines[1], false) then return nil, source end

	local closing: integer
	for index = 2, #lines do
		if is_fence(lines[index], true) then
			closing = index
			break
		end
	end
	if not closing then return nil, source end
	local first_entry: string
	for index = 2, closing - 1 do
		local text = trim(lines[index])
		if text ~= "" and text:sub(1, 1) ~= "#" then
			first_entry = lines[index]
			break
		end
	end
	if not first_entry or not first_entry:match(KEY) then return nil, source end

	local metadata, err, line = entries(lines, 2, closing - 1)
	if not metadata then return nil, source, err, line end

	local body: {string} = {}
	for index = 1, #lines do body[index] = index <= closing and "" or lines[index] end
	return metadata, table.concat(body, "\n")
end

return front_matter
