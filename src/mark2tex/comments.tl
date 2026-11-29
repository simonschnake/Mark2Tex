-- Hide HTML comments from Markdown parsing, then restore them as TeX comments.
local spans = require("mark2tex.spans")
local record CommentToken
	token: string
	content: string
	source_end: integer
	protected_position: integer
end

local record comments
	type Token = CommentToken
end

function comments.protect(source: string): string, {CommentToken}, string
	local prefix = "MARKTWOTEXCOMMENT"
	while source:find(prefix, 1, true) do
		prefix = prefix .. "X"
	end
	local output, masked: {string}, {string} = {}, {}
	local tokens: {CommentToken} = {}
	local position, protected_position = 1, 1
	while position <= #source do
		-- Comments inside fenced code and code spans stay literal (see spans).
		local at_line_start = position == 1 or source:sub(position - 1, position - 1) == "\n"
		local code_end = at_line_start and spans.line_fence_end(source, position) or nil
		if not code_end and source:sub(position, position) == "`" then
			code_end = spans.code_or_run_end(source, position)
		end
		if code_end then
			local ending = code_end
			local code = source:sub(position, ending)
			output[#output + 1], masked[#masked + 1] = code, code
			position = ending + 1
		elseif source:sub(position, position + 3) == "<!--" then
			local closing = source:find("-->", position + 4, true)
			local ending = closing and closing + 2 or #source
			local original = source:sub(position, ending)
			local content = source:sub(position + 4, closing and closing - 1 or #source)
			local token = prefix .. tostring(#tokens + 1) .. "END"
			tokens[#tokens + 1] = {
				token = token,
				content = content,
				source_end = ending + 1,
				protected_position = protected_position,
			}
			output[#output + 1] = token
			-- Preserve locations for diagnostics in the remaining source.
			masked[#masked + 1] = original:gsub("[^\r\n]", " ")
			position = ending + 1
		else
			local character = source:sub(position, position)
			output[#output + 1], masked[#masked + 1] = character, character
			position = position + 1
		end
		protected_position = protected_position + #output[#output]
	end
	return table.concat(output), tokens, table.concat(masked)
end

-- The source line of every line of the protected text: entry i is the
-- number of newlines in source before the start of protected line i, so
-- the line after the leading newline of "\n" .. body is body line 1. A
-- comment spanning lines shifts every line after it.
function comments.line_numbers(source: string, protected: string, tokens: {CommentToken}): {integer}
	local numbers: {integer} = {}
	local token_index, offset = 1, 0
	local source_line, scanned = 0, 1
	local line_start = 1
	while line_start do
		while tokens[token_index] and tokens[token_index].protected_position < line_start do
			local comment = tokens[token_index]
			offset = comment.source_end - comment.protected_position - #comment.token
			token_index = token_index + 1
		end
		local position = line_start + offset
		local newline = source:find("\n", scanned, true)
		while newline and newline < position do
			source_line = source_line + 1
			newline = source:find("\n", newline + 1, true)
		end
		scanned = position
		numbers[#numbers + 1] = source_line
		local next_newline = protected:find("\n", line_start, true)
		line_start = next_newline and next_newline + 1
	end
	return numbers
end

-- Whether text is blank once its comment placeholders are left out.
function comments.blank(text: string): boolean
	return not text:gsub("MARKTWOTEXCOMMENTX*%d+END", ""):find("%S")
end

-- Whether a line of protected source starts with a comment placeholder.
-- Such a line starts a block, as an HTML comment does in CommonMark.
function comments.starts_line(line: string): boolean
	return line:match("^[ \t]*MARKTWOTEXCOMMENTX*%d+END") ~= nil
end

function comments.restore(output: string, tokens?: {CommentToken}): string
	for _, comment in ipairs(tokens or {}) do
		output = output:gsub(comment.token .. "([ \t]*)(\r?\n?)", function(spaces: string, newline: string): string
			local content = comment.content:gsub("\r\n", "\n"):gsub("\r", "\n")
			-- Terminate every comment before any following text or generated brace.
			-- Move following spaces before the comment: TeX ignores line-leading spaces.
			return spaces .. "%" .. content:gsub("\n", "\n%%") .. (newline ~= "" and newline or "\n")
		end)
	end
	return output
end

return comments
