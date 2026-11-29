-- Mark2TeX 0.2.0: Markdown-like fragments for LuaLaTeX.
-- Generated from src/mark2tex/*.tl by Teal 0.24.1 and scripts/bundle.lua.
-- Do not edit; change the Teal sources and run 'make teal-gen'.

package.preload["mark2tex.autolinks"] = function(...)
	return assert(load([[

















local autolinks = {}





function autolinks.match(source, position)
   local last = source:find(">", position + 1, true)
   if not last then return nil end
   local value = source:sub(position + 1, last - 1)
   if value:find("[%z\1-\32\127<>]") then return nil end
   local scheme = value:match("^([%a][%w+.-]*):")
   if scheme and #scheme >= 2 and #scheme <= 32 then
      return { destination = value, label = value, kind = "autolink", finish = last, label_end = position }
   end
   local localpart, domain = value:match("^([%w.!#$%%&'*+/=?^_`{|}~-]+)@([%w.-]+)$")
   if localpart and domain then
      local valid = true
      for part in (domain .. "."):gmatch("(.-)%.") do
         if #part == 0 or #part > 63 or not part:match("^[%w].*[%w]$") and not part:match("^[%w]$") then valid = false end
      end
      if valid then return { destination = "mailto:" .. value, label = value, kind = "email", finish = last, label_end = position } end
   end
   return nil
end

return autolinks
]], "@src/mark2tex/autolinks.tl"))(...)
end

package.preload["mark2tex.comments"] = function(...)
	return assert(load([[

local spans = require("mark2tex.spans")







local comments = {}



function comments.protect(source)
   local prefix = "MARKTWOTEXCOMMENT"
   while source:find(prefix, 1, true) do
      prefix = prefix .. "X"
   end
   local output, masked = {}, {}
   local tokens = {}
   local position, protected_position = 1, 1
   while position <= #source do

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





function comments.line_numbers(source, protected, tokens)
   local numbers = {}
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


function comments.blank(text)
   return not text:gsub("MARKTWOTEXCOMMENTX*%d+END", ""):find("%S")
end



function comments.starts_line(line)
   return line:match("^[ \t]*MARKTWOTEXCOMMENTX*%d+END") ~= nil
end

function comments.restore(output, tokens)
   for _, comment in ipairs(tokens or {}) do
      output = output:gsub(comment.token .. "([ \t]*)(\r?\n?)", function(spaces, newline)
         local content = comment.content:gsub("\r\n", "\n"):gsub("\r", "\n")


         return spaces .. "%" .. content:gsub("\n", "\n%%") .. (newline ~= "" and newline or "\n")
      end)
   end
   return output
end

return comments
]], "@src/mark2tex/comments.tl"))(...)
end

package.preload["mark2tex.core"] = function(...)
	return assert(load([[
local default_config = require("mark2tex.default_config")













local parse = require("mark2tex.parse")
local write = require("mark2tex.write")
local lecture = require("mark2tex.lecture")
local fu = require("mark2tex.fileutils")
local md5 = require("md5")

local core = {}




local CACHE_VERSION = "v28"

local function copy_table(value)
   if type(value) ~= "table" then
      return value
   end

   local copy = {}
   for k, v in pairs(value) do
      copy[k] = copy_table(v)
   end
   return copy
end

local function resolve_config(cfg)
   local config = copy_table(default_config)

   if cfg then
      for k, v in pairs(cfg) do
         config[k] = copy_table(v)
      end
   end

   if config.profile ~= nil then
      if config.profile ~= "handout" and config.profile ~= "slides" then
         return nil, "profile must be handout or slides"
      end
      local level = config.slide_level == nil and 2 or tonumber(config.slide_level)
      if not level or level % 1 ~= 0 or level < 1 or level > 6 then
         return nil, "slide-level must be an integer from 1 to 6"
      end
      config.slide_level = math.floor(level)
   elseif config.slide_level ~= nil then
      return nil, "slide-level requires a handout or slides profile"
   end

   if config.slide_audience ~= nil then
      if config.profile ~= "slides" then
         return nil, "slide-audience requires the slides profile"
      end
      if config.slide_audience ~= "regular" and config.slide_audience ~= "dozent" then
         return nil, "slide-audience must be regular or dozent"
      end
      if config.slide_audience == "regular" then config.slide_audience = nil end
   end

   if config.h1 ~= nil then
      if config.profile ~= "slides" then return nil, "h1 requires the slides profile" end
      if config.h1 ~= "section" and config.h1 ~= "frame" and config.h1 ~= "hide" then
         return nil, "h1 must be section, frame or hide"
      end
      if config.h1 == "section" then config.h1 = nil end
   end
   if config.audience ~= nil and config.audience ~= "instructor" and config.audience ~= "student" then
      return nil, "audience must be student or instructor"
   end

   return config
end

core.resolve_config = resolve_config

function core.get_output_path(input_path, cfg)
   local config, err = resolve_config(cfg)
   if not config then return nil, err end
   local path = fu.get_output_filename(input_path, config.save_dir)
   local variant = config.audience == "instructor" or config.slide_audience == "dozent"
   local suffix = config.profile and ("-" .. config.profile .. "-" .. config.slide_level) or ""
   if variant then suffix = suffix .. "-dozent" end
   if config.h1 then suffix = suffix .. "-h1-" .. config.h1 end
   return (path:gsub("%.tex$", suffix .. ".tex"))
end

local function sort_keys(left, right)
   local left_type = type(left)
   local right_type = type(right)

   if left_type == right_type then
      if left_type == "number" then
         return (left) < (right)
      end
      return tostring(left) < tostring(right)
   end

   return left_type < right_type
end

local function serialize_value(value)
   local value_type = type(value)

   if value_type == "table" then
      local entries = value
      local keys = {}
      for key in pairs(entries) do
         keys[#keys + 1] = key
      end

      table.sort(keys, sort_keys)

      local parts = { "{" }
      for _, key in ipairs(keys) do
         parts[#parts + 1] = serialize_value(key)
         parts[#parts + 1] = "="
         parts[#parts + 1] = serialize_value(entries[key])
         parts[#parts + 1] = ";"
      end
      parts[#parts + 1] = "}"
      return table.concat(parts)
   elseif value_type == "string" then
      return string.format("%q", value)
   elseif value_type == "number" or value_type == "boolean" then
      return tostring(value)
   elseif value_type == "nil" then
      return "nil"
   end

   return string.format("%s:%s", value_type, tostring(value))
end

local function build_cache_key(content, config)
   local serialized = table.concat({
      CACHE_VERSION,
      serialize_value(content),
      serialize_value(config),
   }, "\n")

   return md5.sumhexa(serialized)
end


function core.convert(input_path, cfg)
   local config, config_error = resolve_config(cfg)
   if not config then return nil, config_error end


   local created, directory_error = fu.create_directory(config.save_dir)
   if not created then
      return nil, directory_error
   end


   local output_path = core.get_output_path(input_path, config)

   local content, read_error = fu.read_file(input_path)
   if not content then
      return nil, read_error
   end

   if kpse and kpse.record_input_file then
      kpse.record_input_file(input_path)
   end

   local cache_key = build_cache_key(content, config)


   local last_conversion = fu.getFirstLine(output_path)
   if last_conversion == "% cache:" .. cache_key then
      return output_path
   end

   local ok, ast = pcall(parse, content, config, input_path)
   if not ok then return nil, ast end
   for _, warning in ipairs(ast.warnings or {}) do
      local location = warning.line and (input_path .. ":" .. warning.line .. ":" .. warning.column .. ": ") or ""
      if warning.message then
         io.stderr:write("mark2tex warning [" .. warning.category .. "] " .. location .. warning.message .. "\n")
      else
         local subject = warning.identifier and ("footnote " .. warning.identifier) or
         warning.delimiter and ("delimiter " .. warning.delimiter) or ("environment " .. warning.environment)
         if warning.kind == "mismatched" then
            subject = subject .. " (expected \\end{" .. warning.expected_end .. "}, found \\end{" .. warning.actual_end .. "})"
         end
         local action = warning.kind == "duplicate" and "; first definition used" or "; kept literal"
         io.stderr:write("mark2tex warning [" .. warning.category .. "] " .. location .. warning.kind .. " " .. subject .. action .. "\n")
      end
   end
   if config.profile then ast = lecture.structure(ast, config) end
   local tex = write(ast, config)


   tex = "% cache:" .. cache_key .. "\n" .. tex

   local success, err = fu.save_file(output_path, tex)
   if not success then
      return nil, err
   elseif config.verbose then
      print("\nFile processed and saved to " .. output_path)
   end
   return output_path
end

return core
]], "@src/mark2tex/core.tl"))(...)
end

package.preload["mark2tex.default_config"] = function(...)
	return assert(load([[


local Config = {}





































Config.header = {
   "section",
   "subsection",
   "subsubsection",
   "paragraph",
   "subparagraph",
}

Config.paren_citation = "parencite"
Config.citation = "cite"

Config.save_dir = "mark2tex"

return Config
]], "@src/mark2tex/default_config.tl"))(...)
end

package.preload["mark2tex.delimiters"] = function(...)
	return assert(load([[
local delimiters = {}

function delimiters.is_escaped(input, position)
   local slashes = 0
   local index = position - 1
   while index >= 1 and input:sub(index, index) == "\\" do
      slashes = slashes + 1
      index = index - 1
   end
   return slashes % 2 == 1
end

function delimiters.find_unescaped(input, delimiter, start)
   local index = start
   while true do
      index = input:find(delimiter, index, true)
      if not index or not delimiters.is_escaped(input, index) then
         return index
      end
      index = index + #delimiter
   end
end

return delimiters
]], "@src/mark2tex/delimiters.tl"))(...)
end

package.preload["mark2tex.diagnostics"] = function(...)
	return assert(load([[

local delimiters = require("mark2tex.delimiters")
local spans = require("mark2tex.spans")
























local diagnostics = {}











local links = require("mark2tex.links")

local function source_position(source, position)
   local prefix = source:sub(1, position - 1)
   local _, newlines = prefix:gsub("\n", "")
   local last_newline = (prefix:match(".*()\n")) or 0
   return newlines + 1, position - last_newline
end

local function warning(source, position, fields)
   fields.line, fields.column = source_position(source, position)
   return fields
end



local function mask_code(source)
   local output = {}
   local position = 1
   while position <= #source do
      local at_line_start = position == 1 or source:sub(position - 1, position - 1) == "\n"
      local indent = at_line_start and #source:match("^[ \t]*", position) or 0
      local fence = at_line_start and spans.fence_end(source, position + indent) or nil
      local code = not fence and source:sub(position, position) == "`" and spans.code_end(source, position) or nil
      local ending = fence or code
      if ending then
         output[#output + 1] = (source:sub(position, ending):gsub("[^\n]", " "))
         position = ending + 1
      else
         local run = math.max(spans.run_length(source, position), 1)
         output[#output + 1] = source:sub(position, position + run - 1)
         position = position + run
      end
   end
   return table.concat(output)
end

local function display_warnings(scanned, source, warnings)
   local position = 1
   while position <= #scanned do
      local dollar = delimiters.find_unescaped(scanned, "$$", position)
      local bracket = delimiters.find_unescaped(scanned, "\\[", position)
      local opening
      local closing_delimiter
      if dollar and (not bracket or dollar < bracket) then
         opening, closing_delimiter = dollar, "$$"
      elseif bracket then
         opening, closing_delimiter = bracket, "\\]"
      else
         break
      end

      local closing = delimiters.find_unescaped(scanned, closing_delimiter, opening + 2)
      if not closing then
         warnings[#warnings + 1] = warning(source, opening, {
            category = "math-delimiter",
            kind = "unclosed",
            delimiter = source:sub(opening, opening + 1),
         })
         break
      end
      position = closing + 2
   end
end


local find_environment = string.find

local function environment_warnings(scanned, source, warnings)
   local stack = {}
   local position = 1
   while true do
      local first, last, command, name = find_environment(scanned, "\\(begin)%s*{([^}]+)}", position)
      local end_first, end_last, end_command, end_name = find_environment(scanned, "\\(end)%s*{([^}]+)}", position)
      if end_first and (not first or end_first < first) then
         first, last, command, name = end_first, end_last, end_command, end_name
      end
      if not first then
         break
      end

      if command == "begin" then
         stack[#stack + 1] = { name = name, position = first }
      elseif #stack == 0 then
         warnings[#warnings + 1] = warning(source, first, {
            category = "latex-environment",
            kind = "unexpected-end",
            environment = name,
         })
      elseif stack[#stack].name == name then
         table.remove(stack)
      else
         local opened = table.remove(stack)
         warnings[#warnings + 1] = warning(source, opened.position, {
            category = "latex-environment",
            kind = "mismatched",
            environment = opened.name,
            expected_end = opened.name,
            actual_end = name,
         })
      end
      position = last + 1
   end

   for _, opened in ipairs(stack) do
      warnings[#warnings + 1] = warning(source, opened.position, {
         category = "latex-environment",
         kind = "unclosed",
         environment = opened.name,
      })
   end
end

function diagnostics.collect(source)
   local warnings = {}
   local scanned = links.mask_destinations(mask_code(source))
   display_warnings(scanned, source, warnings)
   environment_warnings(scanned, source, warnings)
   return warnings
end

return diagnostics
]], "@src/mark2tex/diagnostics.tl"))(...)
end

package.preload["mark2tex.divs"] = function(...)
	return assert(load([[
local nodes = require("mark2tex.nodes")














local divs = {}































local annotations = { notes = "slide_note", footer = "slide_footer" }

local function append_block(output, node)
   local previous = output[#output]


   if node.type == "list" then
      local before = previous
      if before and before.type == "blank" then before = output[#output - 1] end
      if before and before.type == "list" and before.kind == node.kind then
         for _, item in ipairs(node.content) do before.content[#before.content + 1] = item end
         if before ~= previous then output[#output] = nil end
         return
      end
   end
   if previous and previous.type == "paragraph" and node.type == "paragraph" then
      local gap = previous.content:match("%s*$") .. node.content:match("^%s*")
      local _, newlines = gap:gsub("\n", "")
      if newlines < 2 then node.content = string.rep("\n", 2 - newlines) .. node.content end
   end
   output[#output + 1] = node
end

local function classes(attributes)
   if attributes:sub(1, 1) ~= "{" then return { attributes } end
   local result = {}

   attributes = attributes:gsub('"[^"]*"', '""'):gsub("'[^']*'", "''")
   for class in attributes:sub(2, -2):gmatch("%S+") do
      if class:match("^%.[%w_-]+$") then result[#result + 1] = class:sub(2) end
   end
   return result
end

local function has_fence(blocks)
   for _, block in ipairs(blocks) do
      if block.type == "div_fence" or (block.type == "header" and block.classes and #block.classes > 0) then return true end
   end
   return false
end

local function is_empty(blocks)
   for _, block in ipairs(blocks) do
      if not (block.type == "blank") then return false end
   end
   return true
end






function divs.select(
   ast,
   protected,
   config,
   source_id,
   warnings,
   nested)

   local slides = config and config.profile == "slides"
   local lecture = slides or (config and config.profile == "handout")
   local instructor = config and (config.audience == "instructor" or config.slide_audience == "dozent")
   local enabled = { slides = slides == true, script = not slides,
instructor = instructor == true, student = not instructor, }
   local output = {}
   local stack = {}
   local function tex(content)
      local marker = nodes.latex(content)
      output[#output + 1] = marker
      return marker
   end
   local previous_fence_end
   local hidden_level

   local function warn(message, at_line, at_column)
      local warning = { category = "div-fence", message = message,
line = at_line, column = at_column, }
      warnings[#warnings + 1] = warning
   end

   local function fail(message, at_line)
      error((source_id or "Markdown") .. ":" .. at_line .. ": " .. message, 0)
   end


   local function select_children(block)
      if block.type == "blockquote" and block.blocks then
         block.blocks = divs.select(block.blocks, "\n" .. block.content, config, source_id, warnings, true)
      elseif block.type == "list" then
         local items = {}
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
         if block.type == "header" and (not hidden_level or block.level <= hidden_level) then
            hidden_level = nil
            for _, class in ipairs(block.classes or {}) do
               if enabled[class] == false then hidden_level = block.level end
            end
         end
         if not hidden_level and (not parent or (parent.visible and not parent.annotation)) and select_children(block) then
            append_block(output, block)
         end
      else
         local node = block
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
                     marker.content = string.format("\\begin{column}{\\dimexpr(\\linewidth-%d\\columnsep)/%d\\relax}", count - 1, count)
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
                     local note = { type = "slide_note", title = title }
                     output[#output + 1] = note
                  else
                     local footer = { type = "slide_footer", title = title }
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
]], "@src/mark2tex/divs.tl"))(...)
end

package.preload["mark2tex.fileutils"] = function(...)
	return assert(load([[
local lfs = require("lfs")
local md5 = require("md5")

local fileutils = {}

local path_separator = package.config:sub(1, 1)

local function is_windows_absolute_path(path)
   return path:match("^%a:[/\\]") ~= nil
end

local function is_absolute_path(path)
   return path:sub(1, 1) == "/" or is_windows_absolute_path(path)
end

local function join_path(base, part)
   if base == "" then
      return part
   end
   return base .. path_separator .. part
end


function fileutils.read_file(path)
   local file = io.open(path, "r")
   if not file then
      return nil, "Unable to open file: " .. path
   end
   local content = file:read("*a")
   file:close()
   return content
end



function fileutils.save_file(path, content)
   local file = io.open(path, "w")
   if not file then
      return nil, "Unable to write file: " .. path
   end
   file:write(content)
   file:close()
   return true
end


function fileutils.create_directory(path)
   if path == nil or path == "" then
      return nil, "Unable to create directory: empty path"
   end

   local current = ""
   if is_absolute_path(path) then
      current = path:sub(1, 1)
   end

   for part in path:gmatch("[^/\\]+") do
      current = join_path(current, part)

      local mode = lfs.attributes(current, "mode")
      if mode == nil then
         local ok, err = lfs.mkdir(current)
         if not ok and lfs.attributes(current, "mode") ~= "directory" then
            return nil, "Unable to create directory '" .. current .. "': " .. tostring(err)
         end
      elseif mode ~= "directory" then
         return nil, "Unable to create directory '" .. current .. "': path exists and is not a directory"
      end
   end

   return true
end


function fileutils.get_output_filename(input_path, out_dir)
   local _, name_with_ext = string.match(input_path, "(.-)([^\\/]-%.?([^%.\\/]*))$")
   local name = name_with_ext:match("(.+)%..+$")
   local md5_hash = md5.sumhexa(input_path)
   return out_dir .. "/" .. (name or name_with_ext) .. "_" .. md5_hash .. ".tex"
end


function fileutils.getFirstLine(filePath)
   local file = io.open(filePath, "r")
   if file then
      local firstLine = file:read("*l")
      file:close()
      return firstLine
   end
   return nil
end

return fileutils
]], "@src/mark2tex/fileutils.tl"))(...)
end

package.preload["mark2tex.footnotes"] = function(...)
	return assert(load([[

local nodes = require("mark2tex.nodes")
local links = require("mark2tex.links")
local placeholders = require("mark2tex.tokens")




















local footnotes = {}




local function literal(source)
   local result = {}
   for character in source:gmatch(".") do
      result[#result + 1] = nodes.literal(character)
   end
   return result
end

local function footnote_warning(kind, identifier)
   return { category = "footnote", kind = kind, identifier = identifier }
end


function footnotes.protect(
   source,
   resolve,
   parse_content,
   disabled)

   local prefix = placeholders.prefix(source, "F")
   local output = {}
   local tokens = {}
   local warnings = {}
   local function add(node)
      local token = placeholders.make(prefix, #tokens + 1)
      tokens[#tokens + 1] = { token = token, node = node }
      output[#output + 1] = token
   end
   local index = 1
   while index <= #source do
      local last = links.protected_end(source, index)
      local link = not last and links.match(source, index)
      local identifier, content
      local finish
      if not last and not link then
         identifier = source:match("^%[%^([^%[%]%s]+)%]", index)
         if identifier then finish = index + #identifier + 2 end
         if source:sub(index, index + 1) == "^[" then
            local cursor, depth = index + 2, 1
            while cursor <= #source do
               local protected = links.protected_end(source, cursor)
               local character = source:sub(cursor, cursor)
               if protected then cursor = protected + 1
               else
                  if character == "[" then depth = depth + 1 end
                  if character == "]" then depth = depth - 1 end
                  if depth == 0 then finish = cursor; break end
                  cursor = cursor + 1
               end
            end
            if finish then content = source:sub(index + 2, finish - 1) end
         end
      end
      if finish then
         local node
         local kind
         if disabled then kind = "nested-or-restricted"
         elseif identifier then
            node = resolve and resolve(identifier)
            if not node then kind = "undefined" end
         else
            local parsed, inner_warnings = parse_content(content)
            for _, warning in ipairs(inner_warnings) do warnings[#warnings + 1] = warning end
            local footnote = nodes.footnote(parsed)
            footnote.inline = true
            node = footnote
         end
         if not node then
            node = nodes.other(literal(source:sub(index, finish)))
            warnings[#warnings + 1] = footnote_warning(kind, identifier or "inline")
         end
         add(node)
         index = finish + 1
      elseif last or link then
         local ending = last or link.finish
         output[#output + 1], index = source:sub(index, ending), ending + 1
      elseif source:sub(index, index + 1) == "^[" then

         add(nodes.literal("^"))
         warnings[#warnings + 1] = footnote_warning("unclosed", "inline")
         index = index + 1
      elseif source:sub(index, index + 1) == "[^" then
         output[#output + 1] = "["
         add(nodes.literal("^"))
         warnings[#warnings + 1] = footnote_warning("unclosed", "reference")
         index = index + 2
      else
         output[#output + 1], index = source:sub(index, index), index + 1
      end
   end
   return table.concat(output), tokens, warnings
end

return footnotes
]], "@src/mark2tex/footnotes.tl"))(...)
end

package.preload["mark2tex.front_matter"] = function(...)
	return assert(load([[
















local front_matter = {}










local KEY = "^([%a_][%w_-]*):(.*)$"

local function trim(text)
   return (text:match("^%s*(.-)%s*$"))
end


local function scalar(text)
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


local function flow_list(text)
   local items = {}
   local current = {}
   local quote = nil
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

local function is_fence(line, closing)
   local text = line:gsub("%s+$", "")
   return text == "---" or (closing and text == "...")
end


local function entries(lines, first, last)
   local metadata = {}
   local list_key
   for index = first, last do
      local line = lines[index]
      local text = trim(line)
      local function fail(message)
         return nil, message, index
      end
      if text == "" or text:sub(1, 1) == "#" then

      elseif line:match("^%s+%-%s") or line:match("^%-%s") then
         if not list_key then return fail("list item without a key above it") end
         local items = metadata[list_key]
         items[#items + 1] = tostring(scalar(text:match("^%-%s+(.*)$")))
      else
         local key, rest = line:match(KEY)
         if not key then return fail("expected key: value, got " .. text) end
         if metadata[key] ~= nil then return fail("duplicate key " .. key) end
         rest = trim(rest)
         list_key = nil
         if rest == "" then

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
      if type(value) == "table" and #value == 0 then metadata[key] = "" end
   end
   return metadata
end

local function split_lines(text)
   local lines = {}
   for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
   return lines
end

function front_matter.read(text)
   local lines = split_lines((text:gsub("\r\n", "\n")))
   return entries(lines, 1, #lines)
end

function front_matter.split(source)
   local lines = split_lines(source)
   if not lines[1] or not is_fence(lines[1], false) then return nil, source end

   local closing
   for index = 2, #lines do
      if is_fence(lines[index], true) then
         closing = index
         break
      end
   end
   if not closing then return nil, source end
   local first_entry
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

   local body = {}
   for index = 1, #lines do body[index] = index <= closing and "" or lines[index] end
   return metadata, table.concat(body, "\n")
end

return front_matter
]], "@src/mark2tex/front_matter.tl"))(...)
end

package.preload["mark2tex.lecture"] = function(...)
	return assert(load([[

local comments = require("mark2tex.comments")






local lecture = {}

local function slide_paragraph()
   return { type = "slide_paragraph" }
end

local function slide_pause()
   return { type = "slide_pause" }
end



local function is_whitespace(node)
   if node.type == "blank" then return true end
   if node.type == "paragraph" then
      for _, inline in ipairs(node.content) do
         if not (inline.type == "text") or not comments.blank(inline.content) then return false end
      end
      return true
   end
   return false
end

function lecture.structure(ast, config)
   local output = { comments = ast.comments }
   local body = {}
   local title_id
   local title = nil
   local has_content, pending_pause = false, false

   local footer = nil
   local notes = {}
   local section_only = false
   local handout = config.profile == "handout"
   local function finish()
      if handout then
         if (title or has_content) and (footer or #notes > 0) then
            local annotations = { type = "lecture_annotations", footer = footer, notes = notes }
            output[#output + 1] = annotations
         end
      elseif title or has_content then
         local frame = { type = "slide_frame", content = body, title = title, id = title_id,
footer = footer, notes = notes, }
         output[#output + 1] = frame
      end
      body, title, title_id, footer, notes = {}, nil, nil, nil, {}
      has_content, pending_pause, section_only = false, false, false
   end

   for _, node in ipairs(ast) do
      local h1 = false
      if not handout and node.type == "header" then
         h1 = not node.indented and node.level == 1
      end
      if h1 and config.h1 == "hide" then goto continue end
      if section_only and node.type ~= "slide_footer" and node.type ~= "slide_note" and
         not is_whitespace(node) then          finish() end
      if node.type == "slide_footer" then
         footer = footer or node.title
      elseif node.type == "slide_note" then
         notes[#notes + 1] = node.title
      elseif node.type == "header" and not node.indented and node.level <= config.slide_level then
         finish()
         title, title_id = node.content, node.id
         if handout then output[#output + 1] = node end
         section_only = node.level < config.slide_level and not (h1 and config.h1 == "frame")
      elseif node.type == "slide_break" then
         finish()
         if handout then output[#output + 1] = slide_paragraph() end
      elseif node.type == "slide_pause" then
         if handout then
            output[#output + 1] = slide_paragraph()
         else
            pending_pause = has_content
         end
      elseif not handout and config.standalone_learning_blocks and node.type == "latex" and
         node.content:match("^%s*\\begin%s*{Lernblock}") then
         finish()
         output[#output + 1] = node
      elseif handout then
         output[#output + 1] = node
         has_content = has_content or not is_whitespace(node)
      else
         if not is_whitespace(node) then
            if pending_pause then body[#body + 1] = slide_pause() end
            pending_pause, has_content = false, true
         end
         local block = node
         if node.type == "header" then
            local subheading = { type = "slide_subheading", id = node.id, content = node.content }
            block = subheading
         end
         body[#body + 1] = block
      end
      ::continue::
   end

   finish()
   return output
end

return lecture
]], "@src/mark2tex/lecture.tl"))(...)
end

package.preload["mark2tex.links"] = function(...)
	return assert(load([[

local autolinks = require("mark2tex.autolinks")
local delimiters = require("mark2tex.delimiters")
local placeholders = require("mark2tex.tokens")
local spans = require("mark2tex.spans")
local nodes = require("mark2tex.nodes")
























local links = {}





local punctuation = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"

local function unescape(value)
   return (value:gsub("\\(.)", function(character)
      return punctuation:find(character, 1, true) and character or "\\" .. character
   end))
end



local function protected_end(source, position)
   local character = source:sub(position, position)
   if character == "`" and not delimiters.is_escaped(source, position) then
      return spans.code_or_run_end(source, position)
   end
   local opening, closing = spans.math_span(source, position)
   if opening then

      return closing and closing + #spans.math_closer(opening) - 1 or position + #opening - 1
   end
   if character == "\\" then
      local command = spans.command_end(source, position)
      if command then return command end
      if punctuation:find(source:sub(position + 1, position + 1), 1, true) then
         return position + 1
      end
   end
   return nil
end

local function spaces(source, index)
   local start, lines = index, 0
   while source:sub(index, index):match("[ \t\r\n]") do
      if source:sub(index, index) == "\n" then lines = lines + 1 end
      index = index + 1
   end
   if lines > 1 then return nil end
   return index, index > start
end




local function malformed_end(source, position)
   if source:sub(position, position) ~= "[" then return nil end


   local depth, label_end = 1, position + 1
   while label_end <= #source do
      local character = source:sub(label_end, label_end)
      local protected = protected_end(source, label_end)
      if character == "\n" then return nil end
      if protected then
         label_end = protected + 1
      else
         if character == "[" then depth = depth + 1 end
         if character == "]" then depth = depth - 1 end
         if depth == 0 then break end
         label_end = label_end + 1
      end
   end
   if depth ~= 0 or source:sub(label_end + 1, label_end + 1) ~= "(" then return nil end
   local finish = source:find(")", label_end + 2, true)
   local newline = source:find("\n", label_end + 2, true)
   if finish and (not newline or finish < newline) then return finish, label_end end
   local space = source:find("[ \t\r\n]", label_end + 2)
   return space and space - 1 or #source, label_end
end



local function literal_suffix(source, first, last)
   local kept = {}
   local text = source:sub(first, last)
   local index = 1
   while index <= #text do
      local character = text:sub(index, index)
      local token_end = placeholders.markers:sub(1, 1) == character and text:find(placeholders.markers:sub(2, 2), index, true)
      if token_end then

         kept[#kept + 1] = nodes.text(text:sub(index, token_end))
         index = token_end + 1
      else
         kept[#kept + 1] = nodes.literal(character)
         index = index + 1
      end
   end
   return nodes.other(kept)
end

local function suffix(source, start)
   local index = spaces(source, start)
   if not index then return nil end
   local first, last = index, index - 1
   if source:sub(index, index) == "<" then
      first, index = index + 1, index + 1
      while index <= #source do
         local c = source:sub(index, index)
         if c == "\\" and punctuation:find(source:sub(index + 1, index + 1), 1, true) then
            index = index + 2
         elseif c == ">" then break
         elseif c == "<" or c == "\n" or c == "\r" then return nil
         else index = index + 1 end
      end
      if source:sub(index, index) ~= ">" then return nil end
      last, index = index - 1, index + 1
   else
      local depth = 0
      while index <= #source do
         local c = source:sub(index, index)
         if c == "\\" and punctuation:find(source:sub(index + 1, index + 1), 1, true) then
            index = index + 2
         elseif c == "(" then
            depth, index = depth + 1, index + 1
            if depth > 128 then return nil end
         elseif c == ")" and depth > 0 then depth, index = depth - 1, index + 1
         elseif c == ")" or c:match("[%z\1-\32\127]") then break
         elseif c == "<" or c == ">" then return nil
         else index = index + 1 end
      end
      if depth ~= 0 then return nil end
      last = index - 1
   end
   local destination = unescape(source:sub(first, last))
   local separated
   index, separated = spaces(source, index)
   if not index then return nil end
   local title
   local quote = source:sub(index, index)
   if separated and (quote == '"' or quote == "'" or quote == "(") then
      local finish = quote == "(" and ")" or quote
      local title_start = index + 1
      index = title_start
      while index <= #source do
         local c = source:sub(index, index)
         if c == "\\" and punctuation:find(source:sub(index + 1, index + 1), 1, true) then index = index + 2
         elseif c == finish then break
         elseif quote == "(" and c == "(" then return nil
         else index = index + 1 end
      end
      if source:sub(index, index) ~= finish then return nil end
      local raw = source:sub(title_start, index - 1)
      if raw:find("\n[ \t\r]*\n") then return nil end
      title = unescape(raw)
      index = spaces(source, index + 1)
   end
   if not index or source:sub(index, index) ~= ")" then return nil end
   return { destination = destination, title = title, finish = index }
end


function links.normalize_label(label)
   return (label:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""):lower())
end



function links.definition(line)
   local indent, rest = line:match("^( *)(%[.*)$")
   if not rest or #indent > 3 or rest:sub(2, 2) == "^" then return nil end
   local index = 2
   while index <= #rest do
      local c = rest:sub(index, index)
      if c == "\\" then index = index + 2
      elseif c == "[" then return nil
      elseif c == "]" then break
      else index = index + 1 end
   end
   if rest:sub(index, index + 1) ~= "]:" then return nil end
   local label = rest:sub(2, index - 1)
   if not label:find("%S") or #label > 999 then return nil end


   local destination_start = rest:find("%S", index + 2)
   if not destination_start then return nil end
   local closed = rest:gsub("%s+$", "") .. ")"
   local result = suffix(closed, index + 2)
   if not result or result.finish ~= #closed then return nil end
   if result.destination == "" and rest:sub(destination_start, destination_start + 1) ~= "<>" then return nil end
   return links.normalize_label(label), { destination = result.destination, title = result.title }
end



local function reference_suffix(source, position, label_end,
   resolve)
   local label = source:sub(position + 1, label_end - 1)
   local key, finish = label, label_end
   if source:sub(label_end + 1, label_end + 1) == "[" then
      local close = source:find("]", label_end + 2, true)
      local reference = close and source:sub(label_end + 2, close - 1)
      if reference and not reference:find("[%[\n]") then
         if reference:find("%S") then key = reference end
         finish = close
      end
   end
   if not key:find("%S") then return nil end
   local target = resolve(links.normalize_label(key))
   if not target then return nil end
   return { destination = target.destination, title = target.title, label = label,
kind = "inline", label_end = label_end, finish = finish, }
end

function links.match(source, position, resolve)
   if source:sub(position, position) == "<" then
      return autolinks.match(source, position)
   end
   if source:sub(position, position) ~= "[" then return nil end
   local index, depth = position + 1, 1
   while index <= #source do
      local c = source:sub(index, index)
      local last = protected_end(source, index)
      if last then index = last + 1
      elseif c == "[" then
         depth, index = depth + 1, index + 1
         if depth > 128 then return nil end
      elseif c == "]" then
         depth = depth - 1
         if depth == 0 then break end
         index = index + 1
      else index = index + 1 end
   end
   if depth ~= 0 then return nil end
   local result = source:sub(index + 1, index + 1) == "(" and suffix(source, index + 2)
   if not result then
      return resolve and reference_suffix(source, position, index, resolve) or nil
   end
   result.label, result.kind, result.label_end = source:sub(position + 1, index - 1), "inline", index
   return result
end



local function image_path(destination)
   return destination ~= "" and not destination:match("^[%a][%w+.-]*:") and
   not destination:find("[%%#{}\\%^~]")
end

local em_width = "^{width=(%d+%.?%d*em)}"



function links.protect(source, parse_label, options)
   options = options or {}
   local prefix = placeholders.prefix(source, "L")
   local tokens = {}
   local output = {}
   local warnings = {}
   local index = 1
   local function add(node)
      local token = placeholders.make(prefix, #tokens + 1)
      tokens[#tokens + 1] = { token = token, node = node }
      output[#output + 1] = token
   end



   local literal_until = {}
   while index <= #source do
      local literal_end = literal_until[index]
      local last = not literal_end and protected_end(source, index)
      local match = not literal_end and not last and links.match(source, index, options.resolve_reference)
      local malformed, malformed_label
      if not literal_end and not last and not match then malformed, malformed_label = malformed_end(source, index) end
      if literal_end then
         add(literal_suffix(source, index, literal_end))
         index = literal_end + 1
      elseif match then
         local image = index > 1 and source:sub(index - 1, index - 1) == "!" and not delimiters.is_escaped(source, index - 1) and
         output[#output] == "!" and match.kind == "inline"
         if image and image_path(match.destination) then

            output[#output] = nil
            local width = source:match(em_width, match.finish + 1)
            add(nodes.inline_image(match.destination, width))
            index = match.finish + 1 + (width and #"{width=}" + #width or 0)
         elseif image or options.disable_links then

            output[#output + 1] = source:sub(index, index)
            literal_until[match.label_end + 1] = match.finish
            index = index + 1
         else
            local content = { nodes.text(match.label) }
            if match.kind == "inline" then
               local label_warnings
               content, label_warnings = parse_label(match.label)
               for _, warning in ipairs(label_warnings) do warnings[#warnings + 1] = warning end
            end
            add(nodes.link(match.destination, content, match.title, match.kind))
            index = match.finish + 1
         end
      elseif malformed then

         output[#output + 1] = source:sub(index, index)
         literal_until[malformed_label + 1] = malformed
         index = index + 1
      elseif options.link_label and not (last and source:sub(index, index + 1) == "\\(") and source:sub(index, index) == "\\" and punctuation:find(source:sub(index + 1, index + 1), 1, true) then
         add(nodes.literal(source:sub(index + 1, index + 1)))
         index = index + 2
      elseif last then
         output[#output + 1] = source:sub(index, last)
         index = last + 1
      else
         output[#output + 1] = source:sub(index, index)
         index = index + 1
      end
   end
   return table.concat(output), tokens, warnings
end



function links.expand(ast, tokens)
   local result = {}
   for _, node in ipairs(ast) do
      if node.type == "text" then
         local content = node.content
         local position = 1
         while position <= #content do
            local first, last
            local replacement
            for _, token in ipairs(tokens) do
               local start, finish = content:find(token.token, position, true)
               if start and (not first or start < first) then first, last, replacement = start, finish, token.node end
            end
            if not first then result[#result + 1] = nodes.text(content:sub(position)); break end
            if first > position then result[#result + 1] = nodes.text(content:sub(position, first - 1)) end
            result[#result + 1], position = replacement, last + 1
         end
      else
         if node.type == "bold" or node.type == "italic" or node.type == "strikethrough" or
            node.type == "link" or node.type == "other" then
            node.content = links.expand(node.content, tokens)
         end
         result[#result + 1] = node
      end
   end
   return result
end


function links.mask_destinations(source)
   local output = {}
   local index = 1
   while index <= #source do
      local last = protected_end(source, index)
      local match = not last and links.match(source, index)
      if match then
         output[#output + 1] = source:sub(index, match.label_end)
         output[#output + 1] = source:sub(match.label_end + 1, match.finish):gsub("[^\r\n]", " ")
         index = match.finish + 1
      elseif last then output[#output + 1], index = source:sub(index, last), last + 1
      else output[#output + 1], index = source:sub(index, index), index + 1 end
   end
   return table.concat(output)
end



function links.tex_destination(value)
   local output = {}
   local start = 1
   for index = 1, #value do
      local c = value:sub(index, index)
      if c:find("[%%#{}\\%^]") then
         if index > start then output[#output + 1] = "\\detokenize{" .. value:sub(start, index - 1) .. "}" end
         output[#output + 1] = (c == "%" or c == "#") and "\\" .. c or "\\Uchar" .. c:byte() .. " "
         start = index + 1
      end
   end
   if start <= #value then output[#output + 1] = "\\detokenize{" .. value:sub(start) .. "}" end
   return table.concat(output)
end


links.protected_end = protected_end

return links
]], "@src/mark2tex/links.tl"))(...)
end

package.preload["mark2tex.math"] = function(...)
	return assert(load([[
local delimiters = require("mark2tex.delimiters")
local spans = require("mark2tex.spans")
local nodes = require("mark2tex.nodes")
local placeholders = require("mark2tex.tokens")
































local math_parser = {}









local TOKEN_END = string.char(31)

local function add_token(tokens, node)
   tokens.nodes[#tokens.nodes + 1] = node
   return placeholders.make(tokens.prefix, #tokens.nodes)
end

local function warn(warnings, kind, delimiter)
   warnings[#warnings + 1] = {
      category = "math-delimiter",
      kind = kind,
      delimiter = delimiter,
   }
end




function math_parser.protect_inlines(input, options)
   options = options or {}
   local allow_display = options.allow_display ~= false
   local tokens = { prefix = placeholders.prefix(input, "M"), nodes = {} }
   local warnings = {}
   local output = {}
   local index = 1

   while index <= #input do
      local character = input:sub(index, index)


      local opaque = (character == "`" and not delimiters.is_escaped(input, index) and
      spans.code_or_run_end(input, index)) or
      (character == "\\" and spans.command_end(input, index))


      local opening, closing = spans.math_span(input, index)

      if opaque then
         output[#output + 1] = input:sub(index, opaque)
         index = opaque + 1
      elseif opening == "\\(" then
         if closing and closing > index + 2 then
            output[#output + 1] = add_token(tokens, nodes.inline_math(input:sub(index, closing + 1)))
            index = closing + 2
         else
            warn(warnings, closing and "empty" or "unclosed", "\\(")
            local ending = closing and closing + 1 or index + 1
            output[#output + 1] = add_token(tokens, nodes.text(input:sub(index, ending)))
            index = ending + 1
         end
      elseif opening == "\\[" then
         if closing and closing > index + 2 and allow_display then
            output[#output + 1] = add_token(tokens, nodes.display_math(input:sub(index + 2, closing - 1)))
            index = closing + 2
         elseif closing and closing > index + 2 then
            warn(warnings, "display-in-table", "\\[")
            output[#output + 1] = add_token(tokens, nodes.text(input:sub(index, closing + 1)))
            index = closing + 2
         else
            warn(warnings, closing and "empty" or "unclosed", "\\[")
            local ending = closing and closing + 1 or index + 1
            output[#output + 1] = add_token(tokens, nodes.text(input:sub(index, ending)))
            index = ending + 1
         end
      elseif opening == "$$" then
         if closing and closing > index + 2 and allow_display then
            output[#output + 1] = add_token(tokens, nodes.display_math(input:sub(index + 2, closing - 1)))
            index = closing + 2
         elseif closing and closing > index + 2 then
            warn(warnings, "display-in-table", "$$")
            output[#output + 1] = add_token(tokens, nodes.text(input:sub(index, closing + 1)))
            index = closing + 2
         else
            warn(warnings, closing and "empty" or "unclosed", "$$")
            local ending = closing and closing + 1 or index + 1
            output[#output + 1] = add_token(tokens, nodes.text(input:sub(index, ending)))
            index = ending + 1
         end
      elseif opening == "$" then
         if closing and closing > index + 1 then
            output[#output + 1] = add_token(tokens, nodes.inline_math(input:sub(index, closing)))
            index = closing + 1
         else
            warn(warnings, closing and "empty" or "unclosed", "$")
            local ending = closing or index
            output[#output + 1] = add_token(tokens, nodes.text(input:sub(index, ending)))
            index = ending + 1
         end
      else
         output[#output + 1] = character
         index = index + 1
      end
   end

   return table.concat(output), tokens, warnings
end

local function copy_with_content(node, content)

   local copy = {}
   for key, value in pairs(node) do
      copy[key] = value
   end
   copy.content = content
   return copy
end



local function expand_node(node, tokens)
   local content = nodes.content(node)
   if type(content) == "string" then
      local result = {}
      local position = 1
      local pattern = tokens.prefix:gsub("%p", "%%%0") .. "(%d+)" .. TOKEN_END
      while true do
         local first, last, number = content:find(pattern, position)
         if not first then
            if position <= #content then
               result[#result + 1] = copy_with_content(node, content:sub(position))
            end
            break
         end
         if first > position then
            result[#result + 1] = copy_with_content(node, content:sub(position, first - 1))
         end
         result[#result + 1] = tokens.nodes[tonumber(number)]
         position = last + 1
      end
      return result
   end
   if node.type == "bold" or node.type == "italic" or node.type == "strikethrough" or
      node.type == "link" or node.type == "other" then
      node.content = math_parser.expand_tokens(node.content, tokens)
   end
   return { node }
end

function math_parser.expand_tokens(ast, tokens)
   local expanded = {}
   for _, node in ipairs(ast) do
      local replacement = expand_node(node, tokens)
      for _, value in ipairs(replacement) do
         expanded[#expanded + 1] = value
      end
   end
   return expanded
end

return math_parser
]], "@src/mark2tex/math.tl"))(...)
end

package.preload["mark2tex.nodes"] = function(...)
	return assert(load([[


































































































































































































































































































local nodes = {}



























































function nodes.content(node)
   if node.type == "footnote" and node.blocks then
      return node.blocks
   end
   return (node).content
end





function nodes.footnote(content, label, repeated)
   return { type = "footnote", content = content, label = label, repeated = repeated }
end


function nodes.footnote_blocks(blocks, label)
   return { type = "footnote", blocks = blocks, label = label }
end

function nodes.footnote_definition(identifier, content)
   return { type = "footnote_definition", identifier = identifier, content = content }
end

function nodes.link(destination, content, title, kind)
   return { type = "link", destination = destination, content = content, title = title, kind = kind or "inline" }
end

function nodes.header(level, content)
   local header = { type = "header", level = level, content = content }
   local title, attributes = content:match("^(.-)%s+{([^{}]+)}%s*$")
   if not title or not title:find("%S") then return header end
   local id
   local classes = {}
   for token in attributes:gmatch("%S+") do
      local prefix, name = token:match("^([#.])([%w][%w_:.-]*)$")
      if prefix == "#" and not id then
         id = name
      elseif prefix == "." then
         classes[#classes + 1] = name
      else
         return header
      end
   end
   if id or #classes > 0 then
      header.content, header.id, header.classes = title, id, classes
   end
   return header
end

function nodes.horizontal_rule()
   return { type = "horizontal_rule" }
end

function nodes.latex(content)
   return { type = "latex", content = content }
end

function nodes.raw_list(kind, start)
   return { type = "list", kind = kind, start = start, content = {} }
end

function nodes.raw_list_item(content)
   return { type = "list_item", content = content }
end

function nodes.code(code_type, content)
   return { type = "code", code_type = code_type, content = content }
end

function nodes.blockquote(content)
   return { type = "blockquote", content = content }
end

function nodes.table(headers, alignments, rows)
   return { type = "table", headers = headers, alignments = alignments, rows = rows }
end

function nodes.raw_paragraph(content)
   return { type = "paragraph", content = content }
end

function nodes.paragraph(content)
   return { type = "paragraph", content = content }
end

function nodes.blank(content)
   return { type = "blank", content = content }
end

function nodes.other(content)
   return { type = "other", content = content }
end

function nodes.paren_citation(content, locator)
   return { type = "paren_citation", content = content, locator = locator }
end

function nodes.citation(content)
   return { type = "citation", content = content }
end

function nodes.verbatim(content)
   return { type = "verbatim", content = content }
end

function nodes.inline_math(content)
   return { type = "inline_math", content = content }
end

function nodes.display_math(content)
   return { type = "display_math", content = content }
end

function nodes.latex_cmd(content)
   return { type = "latex_cmd", content = content }
end

function nodes.italic(content)
   return { type = "italic", content = content }
end

function nodes.bold(content)
   return { type = "bold", content = content }
end

function nodes.strikethrough(content)
   return { type = "strikethrough", content = content }
end

function nodes.text(content)
   return { type = "text", content = content }
end

function nodes.line_break()
   return { type = "line_break" }
end

function nodes.inline_image(path, width)
   return { type = "inline_image", path = path, width = width or "" }
end

function nodes.literal(content)
   return { type = "literal", content = content }
end

return nodes
]], "@src/mark2tex/nodes.tl"))(...)
end

package.preload["mark2tex.parse"] = function(...)
	return assert(load([[
local parse_blocks = require("mark2tex.parse_blocks")
local parse_inlines = require("mark2tex.parse_inlines")
local diagnostics = require("mark2tex.diagnostics")
local comments = require("mark2tex.comments")
local divs = require("mark2tex.divs")
local front_matter = require("mark2tex.front_matter")
local nodes = require("mark2tex.nodes")

local md5 = require("md5")































local function normalize_input(str)
   return "\n" .. str
end

local function same_warning(left, right)
   return left.category == right.category and
   left.kind == right.kind and
   left.delimiter == right.delimiter and
   left.environment == right.environment and
   left.identifier == right.identifier
end

local function append_warning(warnings, candidate)
   for _, existing in ipairs(warnings) do
      if same_warning(existing, candidate) then
         return
      end
   end
   warnings[#warnings + 1] = candidate
end

local add_inline_nodes


add_inline_nodes = function(ast, warnings, context, disabled)
   local function parse_content(content, allow_display, disable_footnotes)
      local parsed, content_warnings = parse_inlines(content, {
         allow_display = allow_display,
         resolve_footnote = context.resolve,
         resolve_reference = context.resolve_reference,
         disable_footnotes = disabled or disable_footnotes,
      })
      for _, warning in ipairs(content_warnings) do
         append_warning(warnings, warning)
      end
      return parsed
   end

   local result = {}
   for _, element in ipairs(ast) do
      local block
      if element.type == "code" and disabled then

         block = nodes.paragraph({ nodes.text("\n"), nodes.verbatim(element.content) })
      elseif element.type == "blockquote" then
         local parsed = { type = "blockquote", content = add_inline_nodes(element.blocks, warnings, context, disabled) }
         block = parsed
      elseif element.type == "table" then
         local headers = {}
         for index, cell in ipairs(element.headers) do
            headers[index] = parse_content(cell, false)
         end
         local rows = {}
         for row_index, row in ipairs(element.rows) do
            local cells = {}
            for index, cell in ipairs(row) do
               cells[index] = parse_content(cell, false)
            end
            rows[row_index] = cells
         end
         local parsed = { type = "table", headers = headers, alignments = element.alignments, rows = rows }
         block = parsed
      elseif element.type == "header" then
         local parsed = { type = "header", level = element.level, indented = element.indented, id = element.id,
content = parse_content(element.content, nil, true), }
         block = parsed
      elseif element.type == "list" then
         local items = {}
         for index, item in ipairs(element.content) do
            items[index] = { type = "list_item", content = add_inline_nodes(item.blocks, warnings, context, disabled) }
         end
         local parsed = { type = "list", kind = element.kind, start = element.start, content = items }
         block = parsed
      elseif element.type == "paragraph" then
         block = nodes.paragraph(parse_content(element.content))
      elseif element.type == "blank" or element.type == "horizontal_rule" or element.type == "latex" or element.type == "code" or element.type == "display_math" or element.type == "image" or element.type == "slide_break" or element.type == "slide_pause" or element.type == "slide_note" or element.type == "slide_footer" then


         block = element
      else

         error("unexpected " .. element.type .. " block")
      end
      result[#result + 1] = block
   end
   return result
end



local function collect_definitions(ast, context, warnings, disabled)
   local result = {}
   for _, element in ipairs(ast) do
      if element.type == "link_definition" then

         if not context.references[element.label] then
            local entry = { label = element.label,
target = { destination = element.destination, title = element.title }, }
            context.references[element.label] = entry
            context.reference_order[#context.reference_order + 1] = entry
         end
      elseif element.type == "footnote_definition" and not disabled then
         if context.definitions[element.identifier] then
            local duplicate = { category = "footnote", kind = "duplicate", identifier = element.identifier }
            append_warning(warnings, duplicate)
         else
            context.definitions[element.identifier] = element.content
         end
      else
         if element.type == "footnote_definition" then
            element = nodes.raw_paragraph("[^" .. element.identifier .. "]: " .. element.content)
         elseif element.type == "blockquote" then

            element.blocks = collect_definitions(element.blocks or parse_blocks(normalize_input(element.content), false, true),
            context, warnings, disabled)
         elseif element.type == "list" then
            for _, item in ipairs(element.content) do
               item.blocks = collect_definitions(item.blocks or parse_blocks(normalize_input(item.content), false, true),
               context, warnings, disabled)
            end
         end
         result[#result + 1] = element
      end
   end
   return result
end

local function parse(str, config, source_id)
   local lecture_profile = config and (config.profile == "slides" or config.profile == "handout")


   local _, body, metadata_error, metadata_line = front_matter.split((str:gsub("\r\n", "\n")))
   if metadata_error then
      error((source_id or "Markdown") .. ":" .. metadata_line .. ": front matter: " .. metadata_error, 0)
   end
   local source = normalize_input(body)
   local protected, comment_tokens, masked = comments.protect(source)
   local warnings = {}
   for _, warning in ipairs(diagnostics.collect(masked:sub(2))) do
      warnings[#warnings + 1] = warning
   end
   local lines = comments.line_numbers(source, protected, comment_tokens)
   local block_ast = divs.select(parse_blocks(protected, lecture_profile, false, lines), protected,
   config, source_id, warnings)
   local fingerprint
   if config and config.document_id then
      fingerprint = md5.sumhexa(config.document_id)
   else
      fingerprint = md5.sumhexa(source_id and (source_id .. "\0" .. str) or str)
   end
   local context = { definitions = {}, seen = {}, count = 0, references = {}, reference_order = {} }
   block_ast = collect_definitions(block_ast, context, warnings)
   context.resolve_reference = function(label)
      local entry = context.references[label]
      if not entry then return nil end
      entry.used = true
      return entry.target
   end
   context.resolve = function(identifier)
      local definition = context.definitions[identifier]
      if definition == nil then return nil end
      if context.seen[identifier] then return nodes.footnote(nil, context.seen[identifier], true) end
      context.count = context.count + 1
      local label = "mark2tex:footnote:" .. fingerprint .. ":" .. context.count
      context.seen[identifier] = label
      local blocks = collect_definitions(parse_blocks(normalize_input(definition), false, true), context, warnings, true)
      return nodes.footnote_blocks(add_inline_nodes(blocks, warnings, context, true), label)
   end
   local document = { comments = comment_tokens, warnings = warnings }
   for index, block in ipairs(add_inline_nodes(block_ast, warnings, context)) do document[index] = block end

   for _, entry in ipairs(context.reference_order) do
      if not entry.used then
         local unused = { category = "link", kind = "unused",
message = "unused link definition [" .. entry.label .. "]; omitted", }
         warnings[#warnings + 1] = unused
      end
   end
   return document
end

return parse
]], "@src/mark2tex/parse.tl"))(...)
end

package.preload["mark2tex.parse_blocks"] = function(...)
	return assert(load([[
local lpeg = require("lpeg")
local nodes = require("mark2tex.nodes")
local links = require("mark2tex.links")
local spans = require("mark2tex.spans")
local comments = require("mark2tex.comments")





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
local fence_body = horizontal_space * Cp() * C(colons) *
horizontal_space * (attributes + C(P(""))) * horizontal_space * line_end
local fence = newline * fence_body

local grammar = {}


local footnote_indent = P("    ") + P("\t")
local footnote_continuation = newline * (horizontal_space * newline) ^ 0 *
-fence_body * footnote_indent * (P(1) - newline) ^ 0
grammar.footnote_definition = newline * P(" ") ^ (-3) * P("[^") *
C((P(1) - S("[] \t\r\n")) ^ 1) * P("]:") *
C((P(1) - newline) ^ 0 * footnote_continuation ^ 0) /
function(identifier, content)
   content = content:gsub("\n    ", "\n"):gsub("\n\t", "\n")
   return nodes.footnote_definition(identifier, content:match("^%s*(.-)%s*$"))
end






local function atx_content(content)
   content = content:gsub("[ \t]+$", "")
   if content:match("^#+$") then return "" end
   return (content:gsub("[ \t]+#+$", ""))
end

grammar.header = newline *
space ^ 0 *
Ct(C(hash ^ 1) * space * C((P(1) - newline) ^ 1)) /
function(t)
   return nodes.header(#t[1], atx_content(t[2]))
end








local function rule_run(character)
   return P(character) * (S(" \t") ^ 0 * P(character)) ^ 2
end
local thematic_break = rule_run("-") + rule_run("*") + rule_run("_")

grammar.horizontal_rule = newline *
horizontal_space *
thematic_break *
horizontal_space *
line_end /
nodes.horizontal_rule





local begin_env = P("\\begin{") *
(P(1) - P("}")) ^ 1 *
P("}")

local end_env = P("\\end{") *
(P(1) - P("}")) ^ 1 *
P("}")

grammar.begin_end = begin_env * (V("begin_end_inner") + (1 - begin_env - end_env)) ^ 0 * end_env
grammar.begin_end_inner = V("begin_end") + (1 - (begin_env + end_env)) ^ 1

grammar.latex_env = newline *
space ^ 0 *
V("begin_end") /
function(t)
   return nodes.latex(t)
end





local standalone_display_environments = {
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

local function display_node(content)
   local environment, closing = content:match("^%s*\\begin{([^}]+)}.*\\end{([^}]+)}%s*$")
   if environment == closing and standalone_display_environments[environment] then
      return nodes.latex(content:match("^%s*(.-)%s*$"))
   end
   return nodes.display_math(content)
end

grammar.display_math_dollar = P("$$") *
C((P(1) - P("$$")) ^ 1) *
P("$$") /
display_node

grammar.display_math_bracket = P("\\[") *
C((P(1) - P("\\]")) ^ 1) *
P("\\]") /
display_node

grammar.display_math = newline *
space ^ 0 *
(V("display_math_dollar") + V("display_math_bracket"))

















local function indentation(line)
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


local function strip_columns(line, count)
   local columns, rest = indentation(line)
   if columns <= count then return rest end
   return (" "):rep(columns - count) .. rest
end











local MAX_COUNTER = 2147483647



local function list_marker(line)
   local indent, rest = indentation(line)
   local kind, marker, tail
   local start = 1
   local bullet, after_bullet = rest:match("^([-*+])(.*)$")
   if bullet then
      kind, marker, tail = "bullet", bullet, after_bullet
   else
      local digits, delimiter, after_digits = rest:match("^(%d+)([.)])(.*)$")
      if digits then

         local number = tonumber(digits)
         kind, marker, tail = "decimal", digits .. delimiter, after_digits
         start = (number <= MAX_COUNTER and number or 1)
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

      return { kind = kind, start = start, indent = indent, column = width + 1,
first = (" "):rep(spaces - 1) .. content, }
   end
   return { kind = kind, start = start, indent = indent, column = width + spaces, first = content }
end

local rule_line = horizontal_space * thematic_break * horizontal_space * -1

local function is_rule(line)
   return lpeg.match(rule_line, line) ~= nil
end



local function line_from(subject, start)
   local stop = subject:find("\n", start, true) or #subject + 1
   return subject:sub(start, stop - 1), stop
end

local function blank(line)
   return not line:find("%S")
end

local function count_lines(text)
   local _, count = text:gsub("\n", "")
   return count
end











local context = { probing = false }




local function content_lines(map, first, count)
   if not map then return nil end
   local slice = { (map[first] or 1) - 1 }
   for offset = 0, count - 1 do slice[#slice + 1] = map[first + offset] end
   return slice
end



local parse_content
local starts_block




local function ends_in_paragraph(text)
   if blank(text:match("([^\n]*)$")) then return false end
   local probing = context.probing
   context.probing = true
   local blocks = parse_content("\n" .. text, nil)
   context.probing = probing
   local last = blocks and blocks[#blocks]
   if last.type == "paragraph" then
      return true
   elseif last.type == "list" then
      local item = last.content[#last.content]
      return item ~= nil and ends_in_paragraph(item.content)
   elseif last.type == "blockquote" then
      return ends_in_paragraph(last.content)
   end
   return false
end



















local function keep_open(state, line)
   if state.open and line:match("^[ \t]*[%a\128-\255]") and not starts_block("\n" .. line, 1) then return end
   state.open = nil
end

local function lazy_continuation(subject, line_start, lines, state)
   local text = line_from(subject, line_start)
   if blank(text) or comments.starts_line(text) or starts_block(subject, line_start - 1) then return false end
   if state.open == nil then state.open = ends_in_paragraph(table.concat(lines, "\n")) end
   return state.open
end




local function scan_list(subject, line_start)
   local position = line_start - 1
   local line, stop = line_from(subject, line_start)
   if is_rule(line) then return false end
   local marker = list_marker(line)
   if not marker then return false end
   if marker.first == "" and position > 1 then

      local previous = subject:sub(1, position - 1):match("([^\n]*)$")
      if not blank(previous) then return false end
   end

   local list = nodes.raw_list(marker.kind, marker.start)
   local finish = stop

   local map, item_line, item_start = context.lines, context.first_line, line_start
   while marker do
      local lines = { marker.first }
      local column, marker_indent = marker.column, marker.indent
      local pending = 0
      local lazy = {}
      local next_start = stop + 1
      while next_start <= #subject do
         local text, text_stop = line_from(subject, next_start)
         local indent, rest = indentation(text)
         if rest == "" then

            if #lines == 1 and lines[1] == "" then break end
            pending = pending + 1
         elseif indent > marker_indent then


            local fence_end = spans.line_fence_end(subject, next_start)
            if fence_end then
               text_stop = subject:find("\n", fence_end, true) or #subject + 1
               local fenced_lines = {}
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

         elseif pending == 0 and not list_marker(text) and
            lazy_continuation(subject, next_start, lines, lazy) then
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


grammar.list = #(newline * horizontal_space * (S("-*+") + R("09") + R("az") * P(")"))) *
Cmt(newline, scan_list)









local function fenced(character)
   return newline * Cmt(Cp() * P(" ") ^ (-3) * P(character) ^ 3 * C(rest_of_line ^ (-1)) * newline * Cp(),
   function(subject, _, line_start, info, content_start)
      local finish, indent = spans.line_fence_end(subject, line_start)
      if not finish then return false end
      local closing = finish
      while subject:sub(closing - 1, closing - 1) == character do closing = closing - 1 end


      if closing < content_start then return false end
      local content = subject:sub(content_start, closing - 1)
      if indent > 0 then
         content = ("\n" .. content):gsub("\n" .. (" ?"):rep(indent), "\n"):sub(2)
      end

      return finish + 1, info, (content:gsub("\n +$", "\n"))
   end)
end

grammar.code = (fenced("`") + fenced("~")) /
function(code_type, content)
   if code_type == "tex" then
      return nodes.latex(content)
   end
   return nodes.code(code_type, content)
end







local quote_marker = P(" ") ^ (-3) * P(">") * P(" ") ^ (-1) * Cp()


local function scan_quote(subject, line_start)
   local lines = {}
   local lazy = {}
   local finish
   local next_start = line_start
   local map, first_line = context.lines, context.first_line
   while next_start <= #subject do
      local text, text_stop = line_from(subject, next_start)
      local content_start = lpeg.match(quote_marker, text)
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

grammar.blockquote = #(newline * P(" ") ^ (-3) * P(">")) * Cmt(newline, scan_quote)





local function trim(value)
   return value:match("^%s*(.-)%s*$")
end

local function split_table_row(line)
   line = trim(line)
   if line:sub(1, 1) == "|" then
      line = line:sub(2)
   end
   if line:sub(-1) == "|" then
      line = line:sub(1, -2)
   end

   local cells = {}
   local cell_start = 1
   local in_math = false
   local scanned = links.mask_destinations(line)
   local index = 1

   while index <= #line do
      local character = scanned:sub(index, index)
      local previous = index > 1 and line:sub(index - 1, index - 1) or ""

      if character == "`" and previous ~= "\\" and not in_math then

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

local function table_alignment(separator)
   if separator:match("^:.*:$") then
      return "c"
   elseif separator:match(":$") then
      return "r"
   end
   return "l"
end

local table_line = C(#((P(1) - newline - P("|")) ^ 0 * P("|")) * (P(1) - newline) ^ 1)
local separator_cell = horizontal_space * P(":") ^ (-1) * P("-") ^ 3 * P("-") ^ 0 * P(":") ^ (-1) * horizontal_space
local separator_line = C(horizontal_space * P("|") ^ (-1) * separator_cell * (P("|") * separator_cell) ^ 1 * P("|") ^ (-1) * horizontal_space)

grammar.table = newline *
table_line *
newline *
separator_line *
(newline * table_line) ^ 0 /
function(header_line, separator, ...)
   local rows = {}
   local alignments = {}
   for _, cell in ipairs(split_table_row(separator)) do
      table.insert(alignments, table_alignment(cell))
   end
   for index, row in ipairs({ ... }) do
      rows[index] = split_table_row(row)
   end
   return nodes.table(split_table_row(header_line), alignments, rows)
end







grammar.link_definition = Cmt(Cp() * newline * #(P(" ") ^ (-3) * P("[") * -P("^")) * C(rest_of_line),
function(subject, finish, start, line)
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





grammar.div_fence = (fence * Cp()) / function(position, delimiter, attributes_text, ending)
   return { type = "div_fence", position = position, ending = ending,
length = #delimiter, attributes = attributes_text, }
end


local image_path = C((P(1) - S("(){}%#\\\n")) ^ 1)
local em_width = R("09") ^ 1 * (P(".") * R("09") ^ 1) ^ (-1) * P("em")
grammar.image = newline * horizontal_space * P("![") * (P(1) - S("]\n")) ^ 0 *
P("](") * image_path * P(")") * (P("{width=") * C(em_width) * P("}") + C(P(""))) *
horizontal_space * line_end / function(path, width)
   return { type = "image", path = path, width = width }
end

local lecture = {}
for key, pattern in pairs(grammar) do
   lecture[key] = pattern
end

local end_of_paragraph = #(newline * horizontal_space * (newline + -P(1)) + fence + -P(1))
local function standalone(pattern)
   return Cmt(Cp() * newline * pattern * horizontal_space * end_of_paragraph,
   function(subject, ending, start, node)
      local previous = start - 1
      while previous > 0 and subject:sub(previous, previous):match("[ \t\r]") do
         previous = previous - 1
      end
      local before = subject:sub(1, start - 1):match("([^\n]*)$")
      if previous == 0 or subject:sub(previous, previous) == "\n" or
         lpeg.match(fence, "\n" .. before) then
         return ending, node
      end
   end)
end

lecture.header = newline * C(P(" ") ^ 0) * C(hash ^ 1) * space * C(rest_of_line) /
function(indent, hashes, content)
   local heading = nodes.header(#hashes, atx_content(content))
   heading.indented = indent ~= ""
   return heading
end
lecture.slide_break = standalone(thematic_break / function() return { type = "slide_break" } end)
lecture.slide_pause = standalone(P(". . .") / function() return { type = "slide_pause" } end)













local ORDER = { "image", "footnote_definition", "link_definition", "table", "horizontal_rule",
"header", "code", "display_math", "latex_env", "blockquote", "list", }


local function rule(rules, name)
   local single = {}
   for key, pattern in pairs(rules) do single[key] = pattern end
   single[1] = V(name) * Cp()
   return P(single)
end

local function rule_list(rules, first)
   local list = {}
   for _, name in ipairs(first) do list[#list + 1] = rule(rules, name) end
   for _, name in ipairs(ORDER) do list[#list + 1] = rule(rules, name) end
   return list
end

local NESTED_RULES = rule_list(grammar, { "div_fence" })
local CLASSIC_RULES = rule_list(grammar, { "div_fence" })
local LECTURE_RULES = rule_list(lecture, { "slide_break", "slide_pause", "div_fence" })


local function block_at(rules, subject, position)
   for _, block_rule in ipairs(rules) do
      local node, finish = block_rule:match(subject, position)
      if node and finish > position then return node, finish end
   end
   return nil
end











local setext_headings


local function piece(text)
   if text:find("%S") then return nodes.raw_paragraph(text) end
   return nodes.blank(text)
end

local function add_paragraphs(blocks, text)
   local piece_start, previous_blank = 1, true
   local segment = 1
   while segment <= #text do

      local next_segment = text:find("\n", segment + 1, true) or #text + 1
      local is_blank = not text:sub(segment, next_segment - 1):find("%S")



      if is_blank and not previous_blank then
         blocks[#blocks + 1] = piece(text:sub(piece_start, segment))
         piece_start = segment + 1
      end
      previous_blank = is_blank
      segment = next_segment
   end
   if piece_start <= #text then blocks[#blocks + 1] = piece(text:sub(piece_start)) end
end


local function add_text(blocks, text)
   local parts = {}
   setext_headings(nodes.raw_paragraph(text), parts)
   for _, part in ipairs(parts) do
      if part.type == "paragraph" then add_paragraphs(blocks, part.content) else blocks[#blocks + 1] = part end
   end
end




local function read_blocks(rules, subject, lines)
   local blocks = {}
   local paragraph_start
   local position = 1
   local line = 1
   while position <= #subject do
      local node, finish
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
         if node.type == "div_fence" then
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




setext_headings = function(block, result)
   local content = block.content
   local paragraph_start
   local consumed = 1
   local position = 1
   while position <= #content do
      local line_end_index = content:find("\n", position, true) or #content + 1
      local line = content:sub(position, line_end_index - 1)
      local indent = line:match("^( *)=+[ \t]*$")
      if indent and #indent <= 3 and paragraph_start then

         local before = content:sub(consumed, paragraph_start - 2)
         if before:find("%S") then result[#result + 1] = nodes.raw_paragraph(before) end
         local lines = {}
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

parse_content = function(text, lines)
   return read_blocks(NESTED_RULES, text, lines)
end
starts_block = function(subject, newline_position)
   local probing = context.probing
   context.probing = true
   local found = block_at(CLASSIC_RULES, subject, newline_position) ~= nil
   context.probing = probing
   return found
end



local function parse_blocks(str, lecture_profile, nested, lines)
   if nested then return parse_content(str, lines) end
   return read_blocks(lecture_profile and LECTURE_RULES or CLASSIC_RULES, str, lines)
end

return parse_blocks
]], "@src/mark2tex/parse_blocks.tl"))(...)
end

package.preload["mark2tex.parse_inlines"] = function(...)
	return assert(load([[
local lpeg = require("lpeg")
local nodes = require("mark2tex.nodes")
local math_parser = require("mark2tex.math")
local links = require("mark2tex.links")
local footnotes = require("mark2tex.footnotes")
local placeholders = require("mark2tex.tokens")
local spans = require("mark2tex.spans")














local P, S, C, Ct, V, Cp, Cmt = lpeg.P, lpeg.S, lpeg.C, lpeg.Ct, lpeg.V, lpeg.Cp, lpeg.Cmt

local newline = P("\n")

local marker = S(placeholders.markers)
local escape = S("@$`*\\") + P("[@") + P("_") + P("~~")

local grammar = {}






grammar.cite = C(P(P(1) - S("\n;,] `\\{}%#&") - marker) ^ 1)
grammar.cite2 = C(P(P(1) - S("\n;, .] `\\{}%#&") - marker) ^ 1)
grammar.citation_start = P("[@") + P("[\n@")
grammar.citation_break = ((S(",; ") ^ 0 * newline) + S(",; ") ^ 1) * newline ^ 0 * P("@")
grammar.citation_locator = P(",") * S(" ") ^ 0 * C((P(1) - S("\n]`") - marker) ^ 1)

grammar.paren_citation = V("citation_start") *
Ct(V("cite") * (V("citation_break") * V("cite")) ^ 0) *
V("citation_locator") ^ (-1) *
S(";, ") ^ 0 *
newline ^ 0 *
P("]") /
function(citations, locator)
   return nodes.paren_citation(citations, locator)
end

grammar.citation = P("@") * V("cite2") / function(t)
   return nodes.citation(t)
end






local command_only = {}
command_only.command = P("\\") * (1 - S("{[ `") - marker) ^ 1 * (V("brace") + V("bracket")) ^ 0 * -1
command_only.brace = P("{") * (V("brace") + V("bracket") + (P(1) - S("{}[]"))) ^ 0 * P("}")
command_only.bracket = P("[") * (V("brace") + V("bracket") + (P(1) - S("{}[]"))) ^ 0 * P("]")
command_only[1] = V("command")
local raw_command = P(command_only)



grammar.code_span = Cmt(Cp() * P("`"), function(subject, _, start)
   local finish = spans.code_end(subject, start)
   if not finish then return false end
   local run = spans.run_length(subject, start)
   return finish + 1, subject:sub(start + run, finish - run), run
end) / function(content, run)
   if run == 1 and raw_command:match(content) then
      return nodes.latex_cmd(content)
   end


   content = content:gsub("\n", " ")
   if content:match("^ .* $") and content:find("[^ ]") then
      content = content:sub(2, -2)
   end
   return nodes.verbatim(content)
end













local markdown_escapes = {
   ["*"] = true, ["+"] = true, ["<"] = true, [">"] = true, ["|"] = true, ["?"] = true,
}



grammar.latex_cmd = Cmt(Cp() * P("\\"), function(subject, _, start)
   local finish = spans.command_end(subject, start)
   if finish then return finish + 1, nodes.latex_cmd(subject:sub(start, finish)) end
   local symbol = subject:sub(start + 1, start + 1)


   if symbol == "" or placeholders.markers:find(symbol, 1, true) then
      return start + 1, nodes.literal("\\")
   end

   if markdown_escapes[symbol] or (symbol == "`" and subject:sub(start + 2, start + 2) ~= "{") then
      return start + 2, nodes.literal(symbol)
   end
   return start + 2, nodes.latex_cmd(subject:sub(start, start + 1))
end)



grammar.line_break = P("\\") * newline * #(S(" \t") ^ 0 * (P(1) - newline)) / function()
   return nodes.line_break()
end








local word = "[%w\128-\255]"

local function opener(delimiter, intraword)
   return Cmt(P(delimiter), function(subject, position)
      local following = subject:sub(position, position)
      if following == "" or following:match("%s") then return false end
      return intraword or not subject:sub(position - #delimiter - 1, position - #delimiter - 1):match(word)
   end)
end

local function closer(delimiter, intraword)
   return Cmt(P(delimiter), function(subject, position)
      local preceding = subject:sub(position - #delimiter - 1, position - #delimiter - 1)
      if preceding == "" or preceding:match("%s") then return false end
      return intraword or not subject:sub(position, position):match(word)
   end)
end

grammar.italic_star = opener("*", true) *
Ct((V("final_elements") + V("bold") + V("text")) ^ 1) *
closer("*", true) /
function(t)
   return nodes.italic(t)
end

grammar.italic_underline = opener("_", false) *
Ct((V("final_elements") + V("bold") + V("strikethrough") + V("text")) ^ 1) *
closer("_", false) /
function(t)
   return nodes.italic(t)
end

grammar.italic = V("italic_star") + V("italic_underline")

grammar.bold_star = opener("**", true) *
Ct((V("final_elements") + V("italic") + V("strikethrough") + V("text")) ^ 1) *
closer("**", true) /
function(t)
   return nodes.bold(t)
end

grammar.bold_underline = opener("__", false) *
Ct((V("final_elements") + V("italic") + V("text")) ^ 1) *
closer("__", false) /
function(t)
   return nodes.bold(t)
end

grammar.bold = V("bold_star") + V("bold_underline")

grammar.strikethrough = P("~~") *
Ct((V("final_elements") + V("italic") + V("bold") + V("text")) ^ 1) *
P("~~") /
function(t)
   return nodes.strikethrough(t)
end





grammar.text = C((P(1) - escape) ^ 1) / function(t)
   return nodes.text(t)
end





grammar.final_elements = V("paren_citation") + V("citation") + V("code_span") + V("line_break") + V("latex_cmd")
grammar.elements = V("final_elements") + V("italic") + V("bold") + V("strikethrough")



grammar.stray = C(P("[@") + P("`") ^ 1 + S("@$*\\_[~")) / function(t)
   return nodes.text(t)
end

grammar[1] = Ct((V("elements") + V("text") + V("stray")) ^ 0)
local inline_pattern = P(grammar) * -1


local function merge_text(list)
   local merged = {}
   for _, node in ipairs(list) do
      local previous = merged[#merged]
      if node.type == "text" and previous and previous.type == "text" then
         merged[#merged] = nodes.text(previous.content .. node.content)
      else
         merged[#merged + 1] = node
      end
   end
   return merged
end

local function parse_inlines(str, options)
   options = options or {}
   local footnote_protected, footnote_tokens, footnote_warnings = footnotes.protect(str, options.resolve_footnote, function(content)
      return parse_inlines(content, { disable_footnotes = true, resolve_reference = options.resolve_reference })
   end, options.disable_footnotes)
   local link_protected, link_tokens, link_warnings = links.protect(footnote_protected, function(label)
      return parse_inlines(label, { allow_display = false, disable_links = true, link_label = true, disable_footnotes = true })
   end, { disable_links = options.disable_links, link_label = options.link_label,
resolve_reference = options.resolve_reference, })
   local protected, tokens, math_warnings = math_parser.protect_inlines(link_protected, { allow_display = options.allow_display })
   local warnings = {}
   for _, warning in ipairs(math_warnings) do warnings[#warnings + 1] = warning end
   for _, warning in ipairs(link_warnings) do warnings[#warnings + 1] = warning end
   for _, warning in ipairs(footnote_warnings) do warnings[#warnings + 1] = warning end
   local parsed = inline_pattern:match(protected)
   if parsed == nil then
      parsed = { nodes.text(protected) }
   end
   local expanded = links.expand(links.expand(math_parser.expand_tokens(parsed, tokens), link_tokens), footnote_tokens)
   return merge_text(expanded), warnings
end

return parse_inlines
]], "@src/mark2tex/parse_inlines.tl"))(...)
end

package.preload["mark2tex.spans"] = function(...)
	return assert(load([[





local delimiters = require("mark2tex.delimiters")
local placeholders = require("mark2tex.tokens")

local spans = {}



local function paragraph_end(source, position)
   return (source:find("\n[ \t]*\n", position))
end


function spans.run_length(source, position)
   local run = source:match("^`+", position)
   return run and #run or 0
end





function spans.code_end(source, position)
   if source:sub(position, position) ~= "`" or delimiters.is_escaped(source, position) then
      return nil
   end
   local length = spans.run_length(source, position)
   local limit = paragraph_end(source, position + length) or #source + 1
   local index = position + length
   while true do
      local first, last = source:find("`+", index)
      if not first or first >= limit then return nil end
      if last - first + 1 == length then return last end
      index = last + 1
   end
end



function spans.code_or_run_end(source, position)
   return spans.code_end(source, position) or position + spans.run_length(source, position) - 1
end


function spans.find_closing(source, delimiter, start)
   local limit = paragraph_end(source, start) or #source + 1
   local found = delimiters.find_unescaped(source, delimiter, start)
   if found and found < limit then return found end
   return nil
end




function spans.math_span(source, position)
   local character = source:sub(position, position)
   local pair = source:sub(position, position + 1)
   if (pair == "\\(" or pair == "\\[") and not delimiters.is_escaped(source, position) then
      return pair, spans.find_closing(source, pair == "\\(" and "\\)" or "\\]", position + 2)
   end
   if character ~= "$" or delimiters.is_escaped(source, position) then return nil end
   if pair == "$$" then
      return "$$", spans.find_closing(source, "$$", position + 2)
   end
   local closing = spans.find_closing(source, "$", position + 1)
   while closing and source:sub(closing, closing + 1) == "$$" do
      closing = spans.find_closing(source, "$", closing + 2)
   end
   return "$", closing
end


function spans.math_closer(opening)
   if opening == "\\(" then return "\\)" end
   if opening == "\\[" then return "\\]" end
   return opening
end








local function argument_end(source, index)
   local optional = source:sub(index, index) == "["
   local braces, brackets = optional and 0 or 1, optional and 1 or 0
   local group = index + 1
   while group <= #source do
      local character = source:sub(group, group)
      if placeholders.markers:find(character, 1, true) then return nil, "placeholder" end
      if character == "\\" then
         local escaped = source:sub(group + 1, group + 1)
         if escaped ~= "" and placeholders.markers:find(escaped, 1, true) then return nil, "placeholder" end
         group = group + 1
      elseif character == "{" then
         braces = braces + 1
      elseif character == "%" and optional then
         return nil, "invalid"
      elseif character == "}" then
         if braces == 0 then return nil, "invalid" end
         braces = braces - 1
         if not optional and braces == 0 then return group end
      elseif optional and braces == 0 then
         if character == "[" then brackets = brackets + 1 end
         if character == "]" then
            brackets = brackets - 1
            if brackets == 0 then return group end
         end
      end
      group = group + 1
   end
   return nil, "unclosed"
end




function spans.command_end(source, position)
   local command = source:match("^\\[%a@]+%*?", position)
   if not command then return nil end
   local index = position + #command
   while source:sub(index, index) == "{" or source:sub(index, index) == "[" do
      local optional = source:sub(index, index) == "["
      local last, problem = argument_end(source, index)


      if problem == "unclosed" and not optional then return #source end
      if not last then break end



      local following = source:sub(last + 1, last + 1)
      if optional and following ~= "" and
         (following == "(" or placeholders.markers:find(following, 1, true)) then          break end
      index = last + 1
   end
   return index - 1
end





function spans.fence_end(source, position)
   local character = source:sub(position, position)
   if character ~= "`" and character ~= "~" then return nil end
   local pattern = character == "`" and "`+" or "~+"
   local run = source:match("^" .. pattern, position)
   if #run < 3 then return nil end
   local index = position + #run
   while true do
      local first, last = source:find(pattern, index)
      if not first then return nil end
      if last - first + 1 >= #run then return last end
      index = last + 1
   end
end




function spans.line_fence_end(source, position)
   local indent = #source:match("^ ? ? ?", position)
   local finish = spans.fence_end(source, position + indent)
   if finish then return finish, indent end
   return nil
end

return spans
]], "@src/mark2tex/spans.tl"))(...)
end

package.preload["mark2tex.tokens"] = function(...)
	return assert(load([[





local START = string.char(30)
local FINISH = string.char(31)

local tokens = {}




tokens.markers = START .. FINISH




function tokens.prefix(source, kind)
   local prefix = START .. kind
   while source:find(prefix, 1, true) do
      prefix = prefix .. "x"
   end
   return prefix
end


function tokens.make(prefix, index)
   return prefix .. tostring(index) .. FINISH
end

return tokens
]], "@src/mark2tex/tokens.tl"))(...)
end

package.preload["mark2tex.write"] = function(...)
	return assert(load([[



















local comments = require("mark2tex.comments")
local links = require("mark2tex.links")
local nodes = require("mark2tex.nodes")













local function emit(out, ...)
   for index = 1, select("#", ...) do
      out.parts[#out.parts + 1] = select(index, ...)
   end
end


local function remove_trailing_indent(out)
   local trimmed, removed = table.concat(out.parts):gsub("\n[ \t]+$", "\n")
   out.parts = { trimmed }
   return removed > 0
end




local function text_length(text)
   local _, count = text:gsub("[^\128-\191]", "")
   return count
end

local inline_length
local block_length

local function cell_length(list)
   local length = 0
   for _, node in ipairs(list) do length = length + inline_length(node) end
   return length
end

local function blocks_length(list)
   local length = 0
   for _, node in ipairs(list) do length = length + block_length(node) end
   return length
end

inline_length = function(node)
   if node.type == "text" then return text_length(node.content)
   elseif node.type == "verbatim" then return text_length(node.content)
   elseif node.type == "latex_cmd" then return text_length(node.content)
   elseif node.type == "citation" then return text_length(node.content)
   elseif node.type == "inline_math" then return text_length(node.content)
   elseif node.type == "display_math" then return text_length(node.content)
   elseif node.type == "literal" then return text_length(node.content)
   elseif node.type == "bold" then return cell_length(node.content)
   elseif node.type == "italic" then return cell_length(node.content)
   elseif node.type == "strikethrough" then return cell_length(node.content)
   elseif node.type == "link" then return cell_length(node.content)
   elseif node.type == "other" then return cell_length(node.content)
   elseif node.type == "paren_citation" then
      local length = 0
      for _, key in ipairs(node.content) do length = length + text_length(key) end
      return length
   elseif node.type == "footnote" then
      if node.blocks then return blocks_length(node.blocks) end
      return node.content and cell_length(node.content) or 0
   end

   return 0
end

block_length = function(node)
   if node.type == "paragraph" then return cell_length(node.content)
   elseif node.type == "header" then return cell_length(node.content)
   elseif node.type == "blank" then return text_length(node.content)
   elseif node.type == "latex" then return text_length(node.content)
   elseif node.type == "display_math" then return text_length(node.content)
   elseif node.type == "blockquote" then return blocks_length(node.content)
   elseif node.type == "list" then
      local length = 0
      for _, item in ipairs(node.content) do length = length + blocks_length(item.content) end
      return length
   end


   return 0
end

local function table_columns(ast)
   local count = #ast.alignments
   local lengths = {}
   local compact = {}
   local text_columns = 0
   for index = 1, count do
      local maximum = cell_length(ast.headers[index] or {})
      local total = maximum
      for _, row in ipairs(ast.rows) do
         local length = cell_length(row[index] or {})
         maximum = math.max(maximum, length)
         total = total + length
      end
      lengths[index] = maximum
      compact[index] = maximum <= 18 and total / (#ast.rows + 1) <= 10
      if not compact[index] then text_columns = text_columns + 1 end
   end

   local alignment = { l = "raggedright", c = "centering", r = "raggedleft" }
   local columns = {}
   for index, align in ipairs(ast.alignments) do
      local column = "X"
      if compact[index] and text_columns > 0 then


         local fraction = math.min(0.5 / count, 0.04 + lengths[index] * 0.008)
         column = string.format("p{\\dimexpr %.4f\\linewidth - %.4f\\tabcolsep\\relax}",
         fraction, fraction * 2 * (count - 1))
      end
      columns[index] = ">{\\" .. alignment[align] .. "\\arraybackslash}" .. column
   end
   return "@{}" .. table.concat(columns) .. "@{}"
end

local write_blocks






local function write_text(text)
   return (text:gsub("[&%%_#]", "\\%0"))
end



local INLINE_CODE_ESCAPES = {
   ["\\"] = "\\textbackslash{}",
   ["^"] = "\\textasciicircum{}",
   ["~"] = "\\textasciitilde{}",

   ["`"] = "\\textasciigrave{}",
}

local function write_inline_code(text)
   return (text:gsub("[\\%%{}#&_$^~`]", function(character)
      return INLINE_CODE_ESCAPES[character] or "\\" .. character
   end))
end


local function write_annotation(text)
   return write_inline_code((text:gsub("%s+", " ")))
end

local function has_verbatim(blocks)
   for _, node in ipairs(blocks) do
      if node.type == "code" or
         (node.type == "latex" and node.content:find("\\begin{verbatim", 1, true)) or
         (node.type == "blockquote" and has_verbatim(node.content)) or
         (node.type == "list_item" and has_verbatim(node.content)) then
         return true
      end
      if node.type == "list" then
         for _, item in ipairs(node.content) do
            if has_verbatim(item.content) then return true end
         end
      end
   end
   return false
end





local write_inline
local write_block

local function walk_nodes(list, out, config)
   for _, node in ipairs(list) do
      write_inline(node, out, config)
   end
end


local function wrap(command, content, out, config)
   emit(out, command, "{")
   walk_nodes(content, out, config)
   emit(out, "}")
end

local function write_header(ast, out, config)

   local level = math.min(ast.level, #config.header)
   emit(out, "\n\\", config.header[level], "{")
   walk_nodes(ast.content, out, config)
   emit(out, "}")
   if ast.id then emit(out, "\\label{", ast.id, "}") end
end

local function write_slide_frame(ast, out, config)
   local options = has_verbatim(ast.content) and "t,fragile" or "t"
   if ast.id then options = options .. ",label=" .. ast.id end
   emit(out, "\n\\begin{frame}[", options, "]\n")
   if ast.title then
      emit(out, "\\frametitle{")
      walk_nodes(ast.title, out, config)
      emit(out, "}\n")
   end
   if ast.footer then
      emit(out, "\\SlideFooter{", write_annotation(ast.footer), "}\n")
   end
   if ast.notes and #ast.notes > 0 then
      local notes = {}
      for _, note in ipairs(ast.notes) do
         notes[#notes + 1] = write_annotation(note)
      end
      emit(out, "\\note{", table.concat(notes, "\\par "), "}\n")
   end
   emit(out, write_blocks(ast.content, config, true), "\n\\end{frame}\n")
end

local function write_slide_subheading(ast, out, config)
   emit(out, "\n\\par\\medskip\\noindent\\textbf{")
   walk_nodes(ast.content, out, config)
   emit(out, "}")
   if ast.id then emit(out, "\\phantomsection\\label{", ast.id, "}") end
   emit(out, "\\par\n")
end

local function write_lecture_annotations(ast, out)
   if ast.footer then
      emit(out, "\n\\par\\noindent{\\small ", write_annotation(ast.footer), "}\\par\n")
   end
   for _, note in ipairs(ast.notes) do
      emit(out, "\n\\par\\noindent\\textbf{Vortragsnotiz:} ", write_annotation(note), "\\par\n")
   end
end

local function write_image(ast, out)
   local size = ast.width ~= "" and ("width=" .. ast.width .. ",") or ""
   emit(out, "\n\\adjustbox{", size, "max width=\\linewidth}{\\includegraphics{", ast.path, "}}")
end

local function write_inline_image(ast, out)
   local size = ast.width ~= "" and ("width=" .. ast.width .. ",") or ""
   emit(out, "\\adjustbox{", size, "max width=\\linewidth}{\\includegraphics{", ast.path, "}}")
end

local function write_list(ast, out, config)
   local environment = ast.kind == "bullet" and "itemize" or "enumerate"
   emit(out, "\n\\begin{", environment, "}")
   if ast.kind ~= "bullet" then
      local counter = "\\csname @enumctr\\endcsname"
      if ast.kind == "alpha" then

         emit(out, "\n\\expandafter\\edef\\csname the", counter, "\\endcsname{",
         "\\expandafter\\noexpand\\csname int_to_alph:n\\endcsname",
         "{\\noexpand\\value{", counter, "}}}",
         "\n\\expandafter\\def\\csname @itemlabel\\endcsname{",
         "\\csname the", counter, "\\endcsname)}")
      end
      if ast.start and ast.start ~= 1 then
         emit(out, "\n\\setcounter{", counter, "}{", tostring(ast.start - 1), "}")
      end
   end
   for _, item in ipairs(ast.content) do

      emit(out, "\n\\item ", (write_blocks(item.content, config, true):gsub("%s+$", "")))
   end
   emit(out, "\n\\end{", environment, "}")
end

local function write_blockquote(ast, out, config)
   emit(out, "\n\\begin{quote}\n", write_blocks(ast.content, config, true), "\n\\end{quote}")
end

local function write_table(ast, out, config)
   emit(out, "\n\\par\\addvspace{\\medskipamount}\n\\noindent\\begin{tabularx}{\\linewidth}{", table_columns(ast), "}\n\\toprule\n")
   for index = 1, #ast.alignments do
      if index > 1 then emit(out, " & ") end
      if ast.headers[index] then walk_nodes(ast.headers[index], out, config) end
   end
   emit(out, " \\\\\n\\midrule")

   for _, row in ipairs(ast.rows) do
      emit(out, "\n")
      for index = 1, #ast.alignments do
         if index > 1 then emit(out, " & ") end
         if row[index] then walk_nodes(row[index], out, config) end
      end
      emit(out, " \\\\")
   end

   emit(out, "\n\\bottomrule\n\\end{tabularx}\n\\par\\addvspace{\\medskipamount}")
end

local function write_paren_citation(ast, out, config)
   emit(out, "\\", config.paren_citation)
   if ast.locator then emit(out, "[", ast.locator, "]") end
   emit(out, "{", table.concat(ast.content, ", "), "}")
end

local function write_link(ast, out, config)
   local destination = ast.destination
   if destination:match("^[%a][%w+.-]*:") then
      destination = destination:gsub(" ", "%%20")
   end
   if ast.kind == "autolink" then
      emit(out, "\\url{", links.tex_destination(destination), "}")
      return
   end
   if destination:sub(1, 1) == "#" and #destination > 1 then
      emit(out, "\\hyperref[", links.tex_destination(destination:sub(2)), "]{")
   else
      emit(out, "\\href{", links.tex_destination(destination), "}{")
   end
   if ast.kind == "email" then
      emit(out, "\\nolinkurl{", links.tex_destination(ast.destination:sub(8)), "}")
   else
      walk_nodes(ast.content, out, config)
   end
   emit(out, "}")
end

local function write_footnote(ast, out, config)
   if ast.repeated then
      emit(out, "\\footref{", ast.label, "}")
      return
   end
   emit(out, "\\footnote{")
   if ast.label then emit(out, "\\label{", ast.label, "}") end
   if ast.inline then
      walk_nodes(ast.content, out, config)
   else
      emit(out, write_blocks(ast.blocks, config, true))
   end
   emit(out, "}")
end

local LITERAL_ESCAPES = {
   ["\\"] = "\\textbackslash{}", ["^"] = "\\textasciicircum{}", ["~"] = "\\textasciitilde{}",

   ["`"] = "\\textasciigrave{}",
}

local function write_literal(ast, out)
   emit(out, LITERAL_ESCAPES[ast.content] or (ast.content:gsub("[%%{}#&_$]", "\\%0")))
end

local function write_display_math(ast, out)

   if not remove_trailing_indent(out) then emit(out, "\n") end
   emit(out, "\\[", ast.content, "\\]")
end

write_inline = function(node, out, config)
   if node.type == "text" then emit(out, write_text(node.content))
   elseif node.type == "bold" then wrap("\\textbf", node.content, out, config)
   elseif node.type == "italic" then wrap("\\emph", node.content, out, config)
   elseif node.type == "strikethrough" then wrap("\\sout", node.content, out, config)
   elseif node.type == "verbatim" then emit(out, "\\texttt{", write_inline_code(node.content), "}")
   elseif node.type == "latex_cmd" then emit(out, node.content)
   elseif node.type == "inline_math" then emit(out, node.content)
   elseif node.type == "citation" then emit(out, "\\", config.citation, "{", node.content, "}")
   elseif node.type == "paren_citation" then write_paren_citation(node, out, config)
   elseif node.type == "display_math" then write_display_math(node, out)
   elseif node.type == "link" then write_link(node, out, config)
   elseif node.type == "footnote" then write_footnote(node, out, config)
   elseif node.type == "literal" then write_literal(node, out)
   elseif node.type == "other" then walk_nodes(node.content, out, config)
   elseif node.type == "line_break" then emit(out, "\\\\\n")
   elseif node.type == "inline_image" then write_inline_image(node, out)
   end
end



write_block = function(node, out, config)
   if node.type == "paragraph" then walk_nodes(node.content, out, config)
   elseif node.type == "blank" then emit(out, node.content)
   elseif node.type == "header" then write_header(node, out, config)
   elseif node.type == "list" then write_list(node, out, config)
   elseif node.type == "blockquote" then write_blockquote(node, out, config)
   elseif node.type == "table" then write_table(node, out, config)
   elseif node.type == "latex" then emit(out, "\n", node.content)
   elseif node.type == "code" then emit(out, "\n\\begin{verbatim}\n", node.content, "\\end{verbatim}")
   elseif node.type == "display_math" then write_display_math(node, out)
   elseif node.type == "image" then write_image(node, out)
   elseif node.type == "horizontal_rule" then
      emit(out, "\n\\par\\addvspace{\\medskipamount}\n\\noindent\\rule{\\linewidth}{0.4pt}\n\\par\\addvspace{\\medskipamount}")
   elseif node.type == "slide_frame" then write_slide_frame(node, out, config)
   elseif node.type == "slide_pause" then emit(out, "\n\\par\\pause\n")
   elseif node.type == "slide_paragraph" then emit(out, "\n\\par\n")
   elseif node.type == "slide_subheading" then write_slide_subheading(node, out, config)
   elseif node.type == "lecture_annotations" then write_lecture_annotations(node, out)
   else
      error("Unknown type: " .. node.type)
   end
end

local inline_links
local block_links

local function any_inline_links(list)
   for _, node in ipairs(list) do
      if inline_links(node) then return true end
   end
   return false
end

local function any_block_links(list)
   for _, node in ipairs(list) do
      if block_links(node) then return true end
   end
   return false
end

inline_links = function(node)
   if node.type == "link" then return true
   elseif node.type == "bold" then return any_inline_links(node.content)
   elseif node.type == "italic" then return any_inline_links(node.content)
   elseif node.type == "strikethrough" then return any_inline_links(node.content)
   elseif node.type == "other" then return any_inline_links(node.content)
   elseif node.type == "footnote" then
      if node.blocks then return any_block_links(node.blocks) end
      return node.content ~= nil and any_inline_links(node.content)
   end
   return false
end

block_links = function(node)
   if node.type == "paragraph" then return any_inline_links(node.content)
   elseif node.type == "header" then return any_inline_links(node.content)
   elseif node.type == "slide_subheading" then return any_inline_links(node.content)
   elseif node.type == "blockquote" then return any_block_links(node.content)
   elseif node.type == "list_item" then return any_block_links(node.content)
   elseif node.type == "list" then
      for _, item in ipairs(node.content) do
         if any_block_links(item.content) then return true end
      end
   elseif node.type == "slide_frame" then
      return any_block_links(node.content) or (node.title ~= nil and any_inline_links(node.title))
   elseif node.type == "table" then
      for _, cell in ipairs(node.headers) do if any_inline_links(cell) then return true end end
      for _, row in ipairs(node.rows) do
         for _, cell in ipairs(row) do if any_inline_links(cell) then return true end end
      end
   end
   return false
end

write_blocks = function(ast, config, nested, comment_tokens)
   local out = { parts = {} }
   for _, node in ipairs(ast) do
      write_block(node, out, config)
   end


   local result = comments.restore(table.concat(out.parts):sub(2), comment_tokens)
   if not nested and any_block_links(ast) then
      result = "\\ifcsname hyper@normalise\\endcsname\\else\\PackageError{mark2tex}{Markdown links require hyperref}{Load \\string\\usepackage{hyperref} in the document preamble.}\\fi\n" .. result
   end
   return result
end

local function write(ast, config, nested)
   return write_blocks(ast, config, nested, ast.comments)
end

return write
]], "@src/mark2tex/write.tl"))(...)
end

return require("mark2tex.core")
