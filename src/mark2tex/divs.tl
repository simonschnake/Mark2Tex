local nodes = require("mark2tex.nodes")
local type diagnostics = require("mark2tex.diagnostics")
local type Config = require("mark2tex.default_config")

local type RawBlock = nodes.RawBlock
local type Issue = diagnostics.Issue

local record Warning is Issue
	category: string
	message: string
	line: integer
	column: integer
end

-- Types are exported as aliases: nested records would emit runtime tables.
local record divs
	type Warning = Warning
end

local enum AnnotationKind
	"slide_note"
	"slide_footer"
end

local record FenceAnnotation
	kind: AnnotationKind
	chunks: {string}
	owner: Fence
end

-- A DivFence from parse_blocks plus the state collected while selecting.
local record Fence
	type: string
	position: integer
	ending: integer
	length: integer
	attributes: string
	line: integer
	column: integer
	visible: boolean
	annotation: FenceAnnotation
	layout: string
	columns: {nodes.Latex}
	caption: boolean
	outer_hidden_level: integer
end

local annotations: {string: AnnotationKind} = { notes = "slide_note", footer = "slide_footer" }

local function append_block(output: {RawBlock}, node: RawBlock)
	local previous = output[#output]
	-- Items of one list split by div fences (or the blank lines around them)
	-- remain one list.
	if node is nodes.RawList then
		local before = previous
		if before and before is nodes.Blank then before = output[#output - 1] end
		if before and before is nodes.RawList and before.kind == node.kind then
			for _, item in ipairs(node.content) do before.content[#before.content + 1] = item end
			if before ~= previous then output[#output] = nil end
			return
		end
	end
	if previous and previous is nodes.RawParagraph and node is nodes.RawParagraph then
		local gap = previous.content:match("%s*$") .. node.content:match("^%s*")
		local _, newlines = gap:gsub("\n", "")
		if newlines < 2 then node.content = string.rep("\n", 2 - newlines) .. node.content end
	end
	output[#output + 1] = node
end

local function classes(attributes: string): {string}
	if attributes:sub(1, 1) ~= "{" then return { attributes } end
	local result: {string} = {}
	-- Ignore quoted attribute values, which may themselves contain dots.
	attributes = attributes:gsub('"[^"]*"', '""'):gsub("'[^']*'", "''")
	for class in attributes:sub(2, -2):gmatch("%S+") do
		if class:match("^%.[%w_-]+$") then result[#result + 1] = class:sub(2) end
	end
	return result
end

local function has_fence(blocks: {RawBlock}): boolean
	for _, block in ipairs(blocks) do
		if block is nodes.DivFence or (block is nodes.RawHeader and block.classes and #block.classes > 0) then return true end
	end
	return false
end

local function is_empty(blocks: {RawBlock}): boolean
	for _, block in ipairs(blocks) do
		if not (block is nodes.Blank) then return false end
	end
	return true
end

-- protected is the subject ast was read from: notes and footers take their
-- text from it, between the fences' positions. Fences carry their source
-- line and column (parse_blocks). Blockquotes and list items have their own
-- blocks, selected the same way (nested); a list item of nothing but hidden
-- divs goes, so an instructor-only item leaves no empty bullet behind.
function divs.select(
	ast: {RawBlock},
	protected: string,
	config: Config,
	source_id: string,
	warnings: {Issue},
	nested?: boolean
): {RawBlock}
	local slides = config and config.profile == "slides"
	local lecture = slides or (config and config.profile == "handout")
	local instructor = config and (config.audience == "instructor" or config.slide_audience == "dozent")
	local enabled: {string: boolean} = { slides = slides == true, script = not slides,
		instructor = instructor == true, student = not instructor }
	local output: {RawBlock} = {}
	local stack: {Fence} = {}
	local function tex(content: string): nodes.Latex
		local marker = nodes.latex(content)
		output[#output + 1] = marker
		return marker
	end
	local previous_fence_end: integer
	local hidden_level: integer

	local function warn(message: string, at_line: integer, at_column: integer)
		local warning: Warning = { category = "div-fence", message = message,
			line = at_line, column = at_column }
		warnings[#warnings + 1] = warning
	end

	local function fail(message: string, at_line: integer)
		error((source_id or "Markdown") .. ":" .. at_line .. ": " .. message, 0)
	end

	-- Select the blocks of a container; false when nothing of it is left.
	local function select_children(block: RawBlock): boolean
		if block is nodes.RawBlockquote and block.blocks then
			block.blocks = divs.select(block.blocks, "\n" .. block.content, config, source_id, warnings, true)
		elseif block is nodes.RawList then
			local items: {nodes.RawListItem} = {}
			for _, item in ipairs(block.content) do
				local keep = true
				if item.blocks then
					local fenced = has_fence(item.blocks)
					item.blocks = divs.select(item.blocks, "\n" .. item.content, config, source_id, warnings, true)
					keep = not (fenced and is_empty(item.blocks))
				end
				if keep then items[#items + 1] = item end
			end
			block.content = items
			return #items > 0
		end
		return true
	end

	for _, block in ipairs(ast) do
		local parent = stack[#stack]
		if block.type ~= "div_fence" then
			if block is nodes.RawHeader and (not hidden_level or block.level <= hidden_level) then
				hidden_level = nil
				for _, class in ipairs(block.classes or {}) do
					if enabled[class] == false then hidden_level = block.level end
				end
			end
			if not hidden_level and (not parent or (parent.visible and not parent.annotation)) and select_children(block) then
				append_block(output, block)
			end
		else
			local node = block as Fence
			if parent and parent.visible and parent.annotation then
				local chunks = parent.annotation.chunks
				chunks[#chunks + 1] = protected:sub(previous_fence_end, node.position - 1)
			end
			previous_fence_end = node.ending
			if node.attributes == "" then
				if not parent then fail("unexpected div closing fence", node.line) end
				if parent.length ~= node.length then
					warn("expected " .. parent.length .. " closing colons, found " .. node.length, node.line, node.column)
				end
				stack[#stack] = nil
				hidden_level = parent.outer_hidden_level
				if parent.visible and parent.layout == "columns" then
					if #parent.columns < 2 then fail("columns needs at least two visible column blocks", parent.line) end
					if slides then
						local count = #parent.columns
						for _, marker in ipairs(parent.columns) do
							marker.content = string.format("\\begin{column}{\\dimexpr(\\linewidth-%d\\columnsep)/%d\\relax}", count-1, count)
						end
						tex("\\end{columns}")
					end
				elseif parent.visible and parent.layout == "column" then
					tex(slides and "\\end{column}" or "\\par")
				elseif parent.visible and parent.layout == "figure" then
					if not parent.caption then tex("\\end{adjustbox}") end
					tex("\\par\\endgroup")
				end
				if lecture and parent.visible and parent.annotation and parent.annotation.owner == parent then
					local title = table.concat(parent.annotation.chunks):match("^%s*(.-)%s*$")
					if title ~= "" then
						if parent.annotation.kind == "slide_note" then
							local note: nodes.SlideNote = { type = "slide_note", title = title }
							output[#output + 1] = note
						else
							local footer: nodes.SlideFooter = { type = "slide_footer", title = title }
							output[#output + 1] = footer
						end
					end
				end
			else
				if parent and node.length <= parent.length then
					warn("inner div fence should be longer than its enclosing fence", node.line, node.column)
				end
				node.annotation = parent and parent.annotation
				node.outer_hidden_level = hidden_level
				node.visible = not hidden_level and (not parent or parent.visible)
				hidden_level = nil
				for _, class in ipairs(classes(node.attributes)) do
					if enabled[class] == false then node.visible = false end
					-- Notes and footers belong to a slide, which lists and quotes are inside.
					if nested and lecture and annotations[class] then
						fail(class .. " divs belong at the top level, not in a list or quote", node.line)
					end
					if annotations[class] and not node.annotation then
						node.annotation = { kind = annotations[class], chunks = {}, owner = node }
					end
				end
				if node.visible and not node.annotation then
					for _, class in ipairs(classes(node.attributes)) do
						if class == "columns" then
							node.layout, node.columns = class, {}
							if slides then tex("\\begin{columns}[T,onlytextwidth]") end
						elseif class == "column" then
							if not parent or not parent.columns then fail("column requires columns", node.line) end
							node.layout = class
							table.insert(parent.columns, tex("\\par"))
						elseif class == "figure" then
							node.layout = class
							local width = node.attributes:match("%swidth=([^%s}]+)")
							if width and not (width:match("^%d+em$") or width:match("^%d+%.%d+em$")) then
								fail("figure width must be expressed in em", node.line)
							end
							local size = width and ("width=" .. width .. ",") or ""
							tex("\\par\\begingroup\\centering\\noindent\\begin{adjustbox}{" .. size .. "max width=\\linewidth}")
						elseif class == "caption" then
							if not parent or parent.layout ~= "figure" or parent.caption then fail("expected one caption in figure", node.line) end
							parent.caption = true
							tex("\\end{adjustbox}\\par")
							node.visible = not slides
						end
					end
				end
				stack[#stack + 1] = node
			end
		end
	end
	local unclosed = stack[#stack]
	if unclosed then fail("unclosed div fence (" .. unclosed.attributes .. ")", unclosed.line) end
	return output
end

return divs
