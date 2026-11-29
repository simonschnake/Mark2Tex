local lpeg = require("lpeg")
local nodes = require("mark2tex.nodes")
local links = require("mark2tex.links")
local spans = require("mark2tex.spans")
local comments = require("mark2tex.comments")

local type RawBlock = nodes.RawBlock
local type Pattern = lpeg.Pattern
local type Grammar = {string | integer: Pattern}

local P, S, R, C, Ct, V = lpeg.P, lpeg.S, lpeg.R, lpeg.C, lpeg.Ct, lpeg.V

local space = P(" ") ^ 1
local hash = P("#")
local newline = P("\n")
local rest_of_line = (P(1) - newline) ^ 1
local horizontal_space = S(" \t") ^ 0
local line_end = #newline + -P(1)

local Cp, Cmt = lpeg.Cp, lpeg.Cmt
local colons = P(":") ^ 3
local name = (R("az", "AZ", "09") + S("_-")) ^ 1
local attributes = C(P("{") * (P(1) - S("}\n")) ^ 1 * P("}") + name)
local fence_body = horizontal_space * Cp() * C(colons)
	* horizontal_space * (attributes + C(P(""))) * horizontal_space * line_end
local fence = newline * fence_body

local grammar: Grammar = {}

-- Definitions are blocks, so fenced code and raw LaTeX remain untouched.
local footnote_indent = P("    ") + P("\t")
local footnote_continuation = newline * (horizontal_space * newline) ^ 0
	* -fence_body * footnote_indent * (P(1) - newline) ^ 0
grammar.footnote_definition = newline * P(" ") ^ -3 * P("[^")
	* C((P(1) - S("[] \t\r\n")) ^ 1) * P("]:")
	* C((P(1) - newline) ^ 0 * footnote_continuation ^ 0)
	/ function(identifier: string, content: string): RawBlock
		content = content:gsub("\n    ", "\n"):gsub("\n\t", "\n")
		return nodes.footnote_definition(identifier, content:match("^%s*(.-)%s*$"))
	end

--------------------
-- Header
--------------------

-- An optional closing sequence of #s after a space is not part of the text.
local function atx_content(content: string): string
	content = content:gsub("[ \t]+$", "")
	if content:match("^#+$") then return "" end
	return (content:gsub("[ \t]+#+$", ""))
end

grammar.header = newline
	* space ^ 0
	* Ct(C(hash ^ 1) * space * C((P(1) - newline) ^ 1))
	/ function(t: {string}): RawBlock
		return nodes.header(#t[1], atx_content(t[2]))
	end

--------------------
-- Horizontal Rule
--------------------

-- Keep the rule line-oriented so that hyphens inside ordinary paragraphs and
-- table separator rows are not interpreted as horizontal rules. Three or more
-- of -, * or _, optionally spaced; it takes precedence over a list item.
local function rule_run(character: string): Pattern
	return P(character) * (S(" \t") ^ 0 * P(character)) ^ 2
end
local thematic_break = rule_run("-") + rule_run("*") + rule_run("_")

grammar.horizontal_rule = newline
	* horizontal_space
	* thematic_break
	* horizontal_space
	* line_end
	/ nodes.horizontal_rule

--------------------
-- Latex Environment
--------------------

local begin_env = P("\\begin{")
	* (P(1) - P("}")) ^ 1
	* P("}")

local end_env = P("\\end{")
	* (P(1) - P("}")) ^ 1
	* P("}")

grammar.begin_end = begin_env * (V("begin_end_inner") + (1 - begin_env - end_env)) ^ 0 * end_env
grammar.begin_end_inner = V("begin_end") + (1 - (begin_env + end_env)) ^ 1

grammar.latex_env = newline
	* space ^ 0
	* V("begin_end")
	/ function(t: string): RawBlock
		return nodes.latex(t)
	end

--------------------
-- Display Math
--------------------

local standalone_display_environments: {string: boolean} = {
	align = true,
	["align*"] = true,
	alignat = true,
	["alignat*"] = true,
	displaymath = true,
	equation = true,
	["equation*"] = true,
	eqnarray = true,
	["eqnarray*"] = true,
	flalign = true,
	["flalign*"] = true,
	gather = true,
	["gather*"] = true,
	multline = true,
	["multline*"] = true,
}

local function display_node(content: string): RawBlock
	local environment, closing = content:match("^%s*\\begin{([^}]+)}.*\\end{([^}]+)}%s*$")
	if environment == closing and standalone_display_environments[environment] then
		return nodes.latex(content:match("^%s*(.-)%s*$"))
	end
	return nodes.display_math(content)
end

grammar.display_math_dollar = P("$$")
	* C((P(1) - P("$$")) ^ 1)
	* P("$$")
	/ display_node

grammar.display_math_bracket = P("\\[")
	* C((P(1) - P("\\]")) ^ 1)
	* P("\\]")
	/ display_node

grammar.display_math = newline
	* space ^ 0
	* (V("display_math_dollar") + V("display_math_bracket"))

--------------------
-- Lists
--------------------

-- Lists are container blocks and are read line by line: an item owns the
-- lines indented further than its marker and the blank lines between them.
-- Those lines, with the item's indentation removed (up to its content
-- column, as in CommonMark), are parsed as blocks of their own (by parse,
-- like blockquotes), so items hold paragraphs, code, quotes and nested
-- lists. A line without that indentation ends the item unless it is a lazy
-- continuation (see below). Unlike CommonMark, a marker indented further
-- than its item's marker always nests, even short of the content column
-- ("1. a" followed by "  - b"), and any marker interrupts a paragraph.

-- The width of a line's leading whitespace in columns (tabs stop every four
-- columns) and the rest of the line.
local function indentation(line: string): integer, string
	local columns, index = 0, 1
	while true do
		local character = line:sub(index, index)
		if character == " " then
			columns = columns + 1
		elseif character == "\t" then
			columns = columns + 4 - columns % 4
		else
			break
		end
		index = index + 1
	end
	return columns, line:sub(index)
end

-- Remove up to count columns of indentation; deeper indentation stays.
local function strip_columns(line: string, count: integer): string
	local columns, rest = indentation(line)
	if columns <= count then return rest end
	return (" "):rep(columns - count) .. rest
end

local record Marker
	kind: string
	start: integer
	indent: integer
	-- The column where the item's content starts; continuation lines are
	-- indented at least this far.
	column: integer
	first: string
end

local MAX_COUNTER = 2147483647

-- A list marker starting the line: -, * or + (bullet), 1. or 1) (decimal) or
-- a) (alpha), followed by whitespace or the end of the line.
local function list_marker(line: string): Marker
	local indent, rest = indentation(line)
	local kind, marker, tail: string, string, string
	local start = 1
	local bullet, after_bullet = rest:match("^([-*+])(.*)$")
	if bullet then
		kind, marker, tail = "bullet", bullet, after_bullet
	else
		local digits, delimiter, after_digits = rest:match("^(%d+)([.)])(.*)$")
		if digits then
			-- TeX counters are signed 32-bit integers.
			local number = tonumber(digits)
			kind, marker, tail = "decimal", digits .. delimiter, after_digits
			start = (number <= MAX_COUNTER and number or 1) as integer
		else
			local letter, after_letter = rest:match("^(%l)%)(.*)$")
			if not letter then return nil end
			kind, marker, tail = "alpha", letter .. ")", after_letter
			start = letter:byte() - string.byte("a") + 1
		end
	end
	if tail ~= "" and not tail:match("^[ \t]") then return nil end
	local spaces, content = indentation(tail)
	local width = indent + #marker
	if content == "" then
		return { kind = kind, start = start, indent = indent, column = width + 1, first = "" }
	elseif spaces >= 5 then
		-- Content indented this far keeps all but one space.
		return { kind = kind, start = start, indent = indent, column = width + 1,
			first = (" "):rep(spaces - 1) .. content }
	end
	return { kind = kind, start = start, indent = indent, column = width + spaces, first = content }
end

local rule_line = horizontal_space * thematic_break * horizontal_space * -1

local function is_rule(line: string): boolean
	return lpeg.match(rule_line, line) ~= nil
end

-- The line starting at start and the index of the newline ending it (or one
-- past the end of the subject).
local function line_from(subject: string, start: integer): string, integer
	local stop = subject:find("\n", start, true) or #subject + 1
	return subject:sub(start, stop - 1), stop
end

local function blank(line: string): boolean
	return not line:find("%S")
end

local function count_lines(text: string): integer
	local _, count = text:gsub("\n", "")
	return count
end

-- While a block rule runs: the line map of the subject (entry i is the
-- source line number of subject line i, or nil without one) and the index of
-- the line the block starts on. Container rules build the line maps of their
-- content from it. While probing (starts_block, ends_in_paragraph), rules
-- only tell whether a block is there and do not parse container content.
local record Context
	lines: {integer}
	first_line: integer
	probing: boolean
end
local context: Context = { probing = false }

-- The line map of a container's content: its lines are consecutive subject
-- lines from first on, and the content is parsed as "\n" .. content, whose
-- line 2 is the first of them.
local function content_lines(map: {integer}, first: integer, count: integer): {integer}
	if not map then return nil end
	local slice: {integer} = { (map[first] or 1) - 1 }
	for offset = 0, count - 1 do slice[#slice + 1] = map[first + offset] end
	return slice
end

-- Set below, once the grammars exist: the block parse of a container's
-- content, and whether a block element starts at a newline of a subject.
local parse_content: function(string, {integer}): {RawBlock}
local starts_block: function(string, integer): boolean

-- Whether text, a container's content so far, ends in a paragraph that one
-- more line would continue: directly, or in the last item of a list or the
-- content of a blockquote at its end, however deeply nested.
local function ends_in_paragraph(text: string): boolean
	if blank(text:match("([^\n]*)$")) then return false end
	local probing = context.probing
	context.probing = true
	local blocks = parse_content("\n" .. text, nil)
	context.probing = probing
	local last = blocks and blocks[#blocks]
	if last is nodes.RawParagraph then
		return true
	elseif last is nodes.RawList then
		local item = last.content[#last.content]
		return item ~= nil and ends_in_paragraph(item.content)
	elseif last is nodes.RawBlockquote then
		return ends_in_paragraph(last.content)
	end
	return false
end

-- A lazy continuation line, as in CommonMark: the line at line_start lacks
-- a container's indentation or > marker, but continues the paragraph the
-- container's content ends in. A line that starts a block of its own (a
-- marker, a heading, a fence, raw LaTeX, display math, ...) never is one;
-- that is decided on the whole subject, as a fence or an environment spans
-- several lines.
--
-- A lazy line is paragraph text itself, so once one is taken the container
-- still ends in a paragraph: open caches that, so lazy lines do not parse
-- the content again and again. A regular line keeps it only when it plainly
-- continues the paragraph (see keep_open).
local record LazyState
	open: boolean
end

-- Whether a regular line appended to an open paragraph keeps it open: it
-- starts with a letter and does not start a block. Anything else, which
-- might open a fence, an environment or a table, is decided afresh.
local function keep_open(state: LazyState, line: string)
	if state.open and line:match("^[ \t]*[%a\128-\255]") and not starts_block("\n" .. line, 1) then return end
	state.open = nil
end

local function lazy_continuation(subject: string, line_start: integer, lines: {string}, state: LazyState): boolean
	local text = line_from(subject, line_start)
	if blank(text) or comments.starts_line(text) or starts_block(subject, line_start - 1) then return false end
	if state.open == nil then state.open = ends_in_paragraph(table.concat(lines, "\n")) end
	return state.open
end

-- line_start is the first line of the list, after a newline. Returns the
-- newline after its last non-blank line; trailing blank lines are not part
-- of the list.
local function scan_list(subject: string, line_start: integer): integer | boolean, RawBlock
	local position = line_start - 1
	local line, stop = line_from(subject, line_start)
	if is_rule(line) then return false end
	local marker = list_marker(line)
	if not marker then return false end
	if marker.first == "" and position > 1 then
		-- An empty item cannot interrupt a paragraph.
		local previous = subject:sub(1, position - 1):match("([^\n]*)$")
		if not blank(previous) then return false end
	end

	local list = nodes.raw_list(marker.kind, marker.start)
	local finish = stop
	-- The line each item starts on, for the line map of its content.
	local map, item_line, item_start = context.lines, context.first_line, line_start
	while marker do
		local lines = { marker.first }
		local column, marker_indent = marker.column, marker.indent
		local pending = 0
		local lazy: LazyState = {}
		local next_start = stop + 1
		while next_start <= #subject do
			local text, text_stop = line_from(subject, next_start)
			local indent, rest = indentation(text)
			if rest == "" then
				-- An item that starts with a blank line ends at a second one.
				if #lines == 1 and lines[1] == "" then break end
				pending = pending + 1
			elseif indent > marker_indent then
				-- A code fence, as every pass reads it (spans), belongs to the
				-- item only as a whole; otherwise it ends the item.
				local fence_end = spans.line_fence_end(subject, next_start)
				if fence_end then
					text_stop = subject:find("\n", fence_end, true) or #subject + 1
					local fenced_lines: {string} = {}
					for fenced_line in subject:sub(next_start, text_stop - 1):gmatch("[^\n]*") do
						local fenced_indent, fenced_rest = indentation(fenced_line)
						if fenced_rest ~= "" and fenced_indent <= marker_indent then
							fenced_lines = nil
							break
						end
						fenced_lines[#fenced_lines + 1] = strip_columns(fenced_line, column)
					end
					if not fenced_lines then break end
					for _ = 1, pending do lines[#lines + 1] = "" end
					for _, fenced_line in ipairs(fenced_lines) do lines[#lines + 1] = fenced_line end
				else
					for _ = 1, pending do lines[#lines + 1] = "" end
					lines[#lines + 1] = strip_columns(text, column)
				end
				pending = 0
				keep_open(lazy, lines[#lines])
				finish = text_stop
			-- A marker line, even an empty item's, is a new item, never lazy.
			elseif pending == 0 and not list_marker(text)
				and lazy_continuation(subject, next_start, lines, lazy) then
				lines[#lines + 1] = rest
				finish = text_stop
			else
				break
			end
			next_start = text_stop + 1
		end
		local item = nodes.raw_list_item(table.concat(lines, "\n"))
		if not context.probing then
			item.blocks = parse_content("\n" .. item.content, content_lines(map, item_line, #lines))
		end
		list.content[#list.content + 1] = item

		-- The next item of the same kind, possibly after blank lines.
		marker = nil
		while next_start <= #subject do
			local text, text_stop = line_from(subject, next_start)
			if not blank(text) then
				local sibling = not is_rule(text) and list_marker(text)
				if sibling and sibling.kind == list.kind then
					marker, stop, finish = sibling, text_stop, text_stop
					item_line = item_line and item_line + count_lines(subject:sub(item_start, next_start - 1))
					item_start = next_start
				end
				break
			end
			next_start = text_stop + 1
		end
	end
	return finish, list
end

-- Only lines that look like a marker are scanned.
grammar.list = #(newline * horizontal_space * (S("-*+") + R("09") + R("az") * P(")")))
	* Cmt(newline, scan_list)

--------------------
-- Code
--------------------

-- A fence of three or more backticks or tildes, indented by up to three
-- spaces and closed by a run of the same character at least as long
-- (spans.line_fence_end, shared with every pass). As in CommonMark, the
-- opening fence's indentation is removed from each content line.
local function fenced(character: string): Pattern
	return newline * Cmt(Cp() * P(" ") ^ -3 * P(character) ^ 3 * C(rest_of_line ^ -1) * newline * Cp(),
		function(subject: string, _: integer, line_start: integer, info: string, content_start: integer): integer | boolean, string, string
			local finish, indent = spans.line_fence_end(subject, line_start)
			if not finish then return false end
			local closing = finish
			while subject:sub(closing - 1, closing - 1) == character do closing = closing - 1 end
			-- The closing run must follow the opening line; the block may be
			-- empty, as in CommonMark (a run on the opening line is no fence).
			if closing < content_start then return false end
			local content = subject:sub(content_start, closing - 1)
			if indent > 0 then
				content = ("\n" .. content):gsub("\n" .. (" ?"):rep(indent), "\n"):sub(2)
			end
			-- The closing fence's own indentation is not content.
			return finish + 1, info, (content:gsub("\n +$", "\n"))
		end)
end

grammar.code = (fenced("`") + fenced("~"))
	/ function(code_type: string, content: string): RawBlock
		if code_type == "tex" then
			return nodes.latex(content)
		end
		return nodes.code(code_type, content)
	end

--------------------
-- Blockquote
--------------------

-- Up to three spaces may precede the marker, as in CommonMark; the content
-- starts after one optional space.
local quote_marker = P(" ") ^ -3 * P(">") * P(" ") ^ -1 * Cp()

-- Quote lines, and lazy continuation lines of the paragraph a quote ends in.
local function scan_quote(subject: string, line_start: integer): integer | boolean, RawBlock
	local lines: {string} = {}
	local lazy: LazyState = {}
	local finish: integer
	local next_start = line_start
	local map, first_line = context.lines, context.first_line
	while next_start <= #subject do
		local text, text_stop = line_from(subject, next_start)
		local content_start = lpeg.match(quote_marker, text) as integer
		if content_start then
			lines[#lines + 1] = text:sub(content_start)
			keep_open(lazy, lines[#lines])
		elseif #lines > 0 and lazy_continuation(subject, next_start, lines, lazy) then
			lines[#lines + 1] = (text:gsub("^[ \t]+", ""))
		else
			break
		end
		finish = text_stop
		next_start = text_stop + 1
	end
	if #lines == 0 then return false end
	local quote = nodes.blockquote(table.concat(lines, "\n"))
	if not context.probing then
		quote.blocks = parse_content("\n" .. quote.content, content_lines(map, first_line, #lines))
	end
	return finish, quote
end

grammar.blockquote = #(newline * P(" ") ^ -3 * P(">")) * Cmt(newline, scan_quote)

--------------------
-- Table
--------------------

local function trim(value: string): string
	return value:match("^%s*(.-)%s*$")
end

local function split_table_row(line: string): {string}
	line = trim(line)
	if line:sub(1, 1) == "|" then
		line = line:sub(2)
	end
	if line:sub(-1) == "|" then
		line = line:sub(1, -2)
	end

	local cells: {string} = {}
	local cell_start = 1
	local in_math = false
	local scanned = links.mask_destinations(line)
	local index = 1

	while index <= #line do
		local character = scanned:sub(index, index)
		local previous = index > 1 and line:sub(index - 1, index - 1) or ""

		if character == "`" and previous ~= "\\" and not in_math then
			-- Pipes inside a code span do not split cells (see spans).
			index = spans.code_or_run_end(scanned, index)
		elseif character == "$" and previous ~= "\\" then
			in_math = not in_math
		elseif character == "|" and previous ~= "\\" and not in_math then
			table.insert(cells, trim(line:sub(cell_start, index - 1)))
			cell_start = index + 1
		end
		index = index + 1
	end

	table.insert(cells, trim(line:sub(cell_start)))
	return cells
end

local function table_alignment(separator: string): string
	if separator:match("^:.*:$") then
		return "c"
	elseif separator:match(":$") then
		return "r"
	end
	return "l"
end

local table_line = C(#((P(1) - newline - P("|")) ^ 0 * P("|")) * (P(1) - newline) ^ 1)
local separator_cell = horizontal_space * P(":") ^ -1 * P("-") ^ 3 * P("-") ^ 0 * P(":") ^ -1 * horizontal_space
local separator_line = C(horizontal_space * P("|") ^ -1 * separator_cell * (P("|") * separator_cell) ^ 1 * P("|") ^ -1 * horizontal_space)

grammar.table = newline
	* table_line
	* newline
	* separator_line
	* (newline * table_line) ^ 0
	/ function(header_line: string, separator: string, ...: string): RawBlock
		local rows: {{string}} = {}
		local alignments: {string} = {}
		for _, cell in ipairs(split_table_row(separator)) do
			table.insert(alignments, table_alignment(cell))
		end
		for index, row in ipairs({ ... }) do
			rows[index] = split_table_row(row)
		end
		return nodes.table(split_table_row(header_line), alignments, rows)
	end

--------------------
-- Link reference definition
--------------------

-- A definition cannot interrupt a paragraph: the line before it is blank or
-- another definition. Definitions take a single line.
grammar.link_definition = Cmt(Cp() * newline * #(P(" ") ^ -3 * P("[") * -P("^")) * C(rest_of_line),
	function(subject: string, finish: integer, start: integer, line: string): integer | boolean, RawBlock
		local label, target = links.definition(line)
		if not label then return false end
		local previous_start = start - 1
		while previous_start > 0 and subject:sub(previous_start, previous_start) ~= "\n" do
			previous_start = previous_start - 1
		end
		local previous = subject:sub(previous_start + 1, start - 1)
		if previous:find("%S") and not links.definition(previous) then return false end
		return finish, { type = "link_definition", label = label, destination = target.destination, title = target.title }
	end)

--------------------
-- Other
--------------------

grammar.div_fence = (fence * Cp()) / function(position: integer, delimiter: string, attributes_text: string, ending: integer): RawBlock
	return { type = "div_fence", position = position, ending = ending,
		length = #delimiter, attributes = attributes_text }
end

-- A standalone image can carry a width or inherit its figure's width.
local image_path = C((P(1) - S("(){}%#\\\n")) ^ 1)
local em_width = R("09") ^ 1 * (P(".") * R("09") ^ 1) ^ -1 * P("em")
grammar.image = newline * horizontal_space * P("![") * (P(1) - S("]\n")) ^ 0
	* P("](") * image_path * P(")") * (P("{width=") * C(em_width) * P("}") + C(P("")))
	* horizontal_space * line_end / function(path: string, width: string): RawBlock
		return { type = "image", path = path, width = width }
	end

local lecture: Grammar = {}
for key, pattern in pairs(grammar) do
	lecture[key] = pattern
end

local end_of_paragraph = #(newline * horizontal_space * (newline + -P(1)) + fence + -P(1))
local function standalone(pattern: Pattern): Pattern
	return Cmt(Cp() * newline * pattern * horizontal_space * end_of_paragraph,
		function(subject: string, ending: integer, start: integer, node: RawBlock): integer, RawBlock
			local previous = start - 1
			while previous > 0 and subject:sub(previous, previous):match("[ \t\r]") do
				previous = previous - 1
			end
			local before = subject:sub(1, start - 1):match("([^\n]*)$")
			if previous == 0 or subject:sub(previous, previous) == "\n"
				or lpeg.match(fence, "\n" .. before) then
				return ending, node
			end
		end)
end

lecture.header = newline * C(P(" ") ^ 0) * C(hash ^ 1) * space * C(rest_of_line)
	/ function(indent: string, hashes: string, content: string): RawBlock
		local heading = nodes.header(#hashes, atx_content(content))
		heading.indented = indent ~= ""
		return heading
	end
lecture.slide_break = standalone(thematic_break / function(): RawBlock return { type = "slide_break" } end)
lecture.slide_pause = standalone(P(". . .") / function(): RawBlock return { type = "slide_pause" } end)
--------------------
-- Reading lines
--------------------

-- Every block starts at the beginning of a line (after the newline that
-- ends the previous one). At each line start, the block rules are tried in
-- order and the first that matches makes the block. Lines where none does
-- are paragraph text, gathered into one RawOther up to the next block.
--
-- Display math must be tried before a generic raw LaTeX environment.
-- Otherwise an environment such as `aligned` consumes its surrounding
-- delimiters and is emitted outside math mode. Slide breaks and pauses are
-- only read at the top of a lecture.
local ORDER = { "image", "footnote_definition", "link_definition", "table", "horizontal_rule",
	"header", "code", "display_math", "latex_env", "blockquote", "list" }

-- One rule of rules, returning its block and the position after it.
local function rule(rules: Grammar, name: string): Pattern
	local single: Grammar = {}
	for key, pattern in pairs(rules) do single[key] = pattern end
	single[1] = V(name) * Cp()
	return P(single)
end

local function rule_list(rules: Grammar, first: {string}): {Pattern}
	local list: {Pattern} = {}
	for _, name in ipairs(first) do list[#list + 1] = rule(rules, name) end
	for _, name in ipairs(ORDER) do list[#list + 1] = rule(rules, name) end
	return list
end

local NESTED_RULES = rule_list(grammar, { "div_fence" })
local CLASSIC_RULES = rule_list(grammar, { "div_fence" })
local LECTURE_RULES = rule_list(lecture, { "slide_break", "slide_pause", "div_fence" })

-- The block starting at the newline at position, and the position after it.
local function block_at(rules: {Pattern}, subject: string, position: integer): RawBlock, integer
	for _, block_rule in ipairs(rules) do
		local node, finish = block_rule:match(subject, position) as (RawBlock, integer)
		if node and finish > position then return node, finish end
	end
	return nil
end

-- subject starts with a newline, so that its first line is a line start. A
-- block can also end inside a line (display math, an environment); the rest
-- of that line is paragraph text.
-- Paragraph text up to the next block, as paragraphs: runs of non-blank
-- lines, each with the blank lines before it, and blank lines at the end on
-- their own. Together the pieces are the text again, so the output keeps its
-- spacing (and a paragraph takes its leading blank lines into a slide, as
-- before), but inline constructs end with their paragraph, as in CommonMark.
-- Set below: setext headings split paragraph text (before it is split into
-- paragraphs, so they see the text as one).
local setext_headings: function(nodes.RawParagraph, {RawBlock})

-- A piece of paragraph text: a paragraph, or blank lines only.
local function piece(text: string): RawBlock
	if text:find("%S") then return nodes.raw_paragraph(text) end
	return nodes.blank(text)
end

local function add_paragraphs(blocks: {RawBlock}, text: string)
	local piece_start, previous_blank = 1, true
	local segment = 1
	while segment <= #text do
		-- Each segment is a newline and its line; the first may lack the newline.
		local next_segment = text:find("\n", segment + 1, true) or #text + 1
		local is_blank = not text:sub(segment, next_segment - 1):find("%S")
		-- A blank line after text ends the paragraph. The paragraph keeps the
		-- newline after its last line, so a backslash there stays a TeX control
		-- space, as when paragraphs were one text.
		if is_blank and not previous_blank then
			blocks[#blocks + 1] = piece(text:sub(piece_start, segment))
			piece_start = segment + 1
		end
		previous_blank = is_blank
		segment = next_segment
	end
	if piece_start <= #text then blocks[#blocks + 1] = piece(text:sub(piece_start)) end
end

-- Paragraph text up to the next block: setext headings, then paragraphs.
local function add_text(blocks: {RawBlock}, text: string)
	local parts: {RawBlock} = {}
	setext_headings(nodes.raw_paragraph(text), parts)
	for _, part in ipairs(parts) do
		if part is nodes.RawParagraph then add_paragraphs(blocks, part.content) else blocks[#blocks + 1] = part end
	end
end

--
-- lines is the subject's line map (see Context); div fences get their source
-- line and column from it.
local function read_blocks(rules: {Pattern}, subject: string, lines: {integer}): {RawBlock}
	local blocks: {RawBlock} = {}
	local paragraph_start: integer
	local position = 1
	local line = 1 -- the subject line holding position
	while position <= #subject do
		local node, finish: RawBlock, integer
		if subject:byte(position) == 10 then
			local saved_lines, saved_first = context.lines, context.first_line
			context.lines, context.first_line = lines, line + 1
			node, finish = block_at(rules, subject, position)
			context.lines, context.first_line = saved_lines, saved_first
		end
		if node then
			if paragraph_start then
				add_text(blocks, subject:sub(paragraph_start, position - 1))
				paragraph_start = nil
			end
			if node is nodes.DivFence then
				node.line = lines and lines[line + 1] or line
				node.column = node.position - position
			end
			blocks[#blocks + 1] = node
		else
			paragraph_start = paragraph_start or position
			finish = subject:find("\n", position + 1, true) or #subject + 1
		end
		line = line + count_lines(subject:sub(position, finish - 1))
		position = finish
	end
	if paragraph_start then add_text(blocks, subject:sub(paragraph_start)) end
	return blocks
end

-- A setext heading: paragraph lines underlined by a line of = signs (up to
-- three spaces indented). The --- underline stays a horizontal rule, and a
-- slide break in lecture profiles. Splits the paragraph text around it.
setext_headings = function(block: nodes.RawParagraph, result: {RawBlock})
	local content = block.content
	local paragraph_start: integer -- first character of the current paragraph line run
	local consumed = 1 -- content before this index has been emitted
	local position = 1
	while position <= #content do
		local line_end_index = content:find("\n", position, true) or #content + 1
		local line = content:sub(position, line_end_index - 1)
		local indent = line:match("^( *)=+[ \t]*$")
		if indent and #indent <= 3 and paragraph_start then
			-- Like an ATX heading, the heading owns the newline before it.
			local before = content:sub(consumed, paragraph_start - 2)
			if before:find("%S") then result[#result + 1] = nodes.raw_paragraph(before) end
			local lines: {string} = {}
			for text in content:sub(paragraph_start, position - 2):gmatch("[^\n]+") do
				lines[#lines + 1] = text:match("^%s*(.-)%s*$")
			end
			result[#result + 1] = nodes.header(1, table.concat(lines, "\n"))
			consumed, paragraph_start = line_end_index, nil
		elseif line:find("%S") then
			paragraph_start = paragraph_start or position
		else
			paragraph_start = nil
		end
		position = line_end_index + 1
	end
	if consumed == 1 then
		result[#result + 1] = block
	elseif consumed <= #content then
		result[#result + 1] = nodes.raw_paragraph(content:sub(consumed))
	end
end

parse_content = function(text: string, lines: {integer}): {RawBlock}
	return read_blocks(NESTED_RULES, text, lines)
end
starts_block = function(subject: string, newline_position: integer): boolean
	local probing = context.probing
	context.probing = true
	local found = block_at(CLASSIC_RULES, subject, newline_position) ~= nil
	context.probing = probing
	return found
end

-- lines maps the lines of str to source lines (see Context); without it, a
-- line's number is its index minus one, as str starts with a newline.
local function parse_blocks(str: string, lecture_profile?: boolean, nested?: boolean, lines?: {integer}): {RawBlock}
	if nested then return parse_content(str, lines) end
	return read_blocks(lecture_profile and LECTURE_RULES or CLASSIC_RULES, str, lines)
end

return parse_blocks
