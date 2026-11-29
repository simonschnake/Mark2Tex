-- End-to-end tests for the texlua CLI (mark2tex-cli.lua).
--
--   texlua tests/cli_texlua.lua [--group NAME] [COMMAND]
--
-- COMMAND is the CLI to test, such as an installed mark2tex; by default the
-- checkout's mark2tex-cli.lua. Needs latexmk, LuaLaTeX and Poppler
-- (pdftotext, pdfinfo, pdfimages), and a POSIX shell for the process checks.
--
-- The tests form groups that run in parallel, each in its own process with a
-- fresh temporary directory, build cache and TMPDIR, so the user's cache is
-- never touched. Tests within a group run in order and may build on each
-- other. --group runs just one group.

local GROUPS = {
	"basics", "layout", "images", "variants", "bibliography", "no-bibliography",
	"templates", "template-watch", "build-directories", "updates", "processes", "front-matter", "variants-at-once", "standard-templates",
}

local root = arg[0]:match("^(.*)/tests/[^/]+$")
if not root or root == "." then
	root = lfs.currentdir()
elseif root:sub(1, 1) ~= "/" then
	root = lfs.currentdir() .. "/" .. root
end
local only, cli
do
	local i = 1
	while arg[i] do
		if arg[i] == "--group" then
			only, i = arg[i + 1], i + 2
		else
			cli, i = arg[i], i + 1
		end
	end
end
cli = cli or root .. "/mark2tex-cli.lua"
if cli:sub(1, 1) ~= "/" then cli = lfs.currentdir() .. "/" .. cli end

-- A personal default bibliography must not change what the tests see.
os.setenv("MARK2TEX_BIBLIOGRAPHY", nil)

local function quote(value)
	return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function sh(script)
	local pipe = assert(io.popen("sh -c " .. quote(script) .. " 2>&1"))
	local output = pipe:read("a")
	local _, _, status = pipe:close()
	return status, output
end

-- Without --group, run every group in its own process and report them in order.
if not only then
	local texlua = arg[-1] or "texlua"
	-- Biber unpacks itself below TMPDIR on its first run, which takes seconds.
	-- Do it once here, so the groups share a warm copy of their own.
	local _, made = sh("mktemp -d " .. quote((os.getenv("TMPDIR") or "/tmp"):gsub("/$", "") .. "/mark2tex-cli-biber.XXXXXX"))
	local biber_tmp = made:gsub("%s+$", "")
	sh("TMPDIR=" .. quote(biber_tmp) .. " biber --version >/dev/null 2>&1")
	-- Open pipes rather than "&" jobs: a shell starts those with SIGINT
	-- ignored, which the Ctrl-C test would inherit.
	local pipes = {}
	for _, name in ipairs(GROUPS) do
		pipes[name] = assert(io.popen(("MARK2TEX_TEST_BIBER_TMP=%s %s %s --group %s %s 2>&1"):format(
			quote(biber_tmp), quote(texlua), quote(arg[0]), name, quote(cli))))
	end
	local passed, total, failed_groups = 0, 0, {}
	for _, name in ipairs(GROUPS) do
		local text = pipes[name]:read("a")
		pipes[name]:close()
		local good, all = text:match("(%d+) of (%d+) CLI tests passed%s*$")
		io.write((text:gsub("%d+ of %d+ CLI tests passed%s*$", "")))
		if good then
			passed, total = passed + tonumber(good), total + tonumber(all)
			if good ~= all then failed_groups[#failed_groups + 1] = name end
		else
			io.write(("FAIL group %s did not finish:\n%s\n"):format(name, text:sub(-1500)))
			failed_groups[#failed_groups + 1] = name
		end
	end
	sh("rm -rf " .. quote(biber_tmp))
	print(("%d of %d CLI tests passed"):format(passed, total))
	if #failed_groups > 0 then print("Rerun a group with --group " .. table.concat(failed_groups, ", --group ")) end
	os.exit(#failed_groups == 0 and 0 or 1)
end

local function write(path, content)
	local file = assert(io.open(path, "wb"))
	file:write(content)
	file:close()
end

local function pdf_text(path)
	local _, output = sh("pdftotext " .. quote(path) .. " - 2>/dev/null")
	return output
end

local function exists(path)
	return lfs.attributes(path, "mode") ~= nil
end

local work = os.getenv("TMPDIR") or "/tmp"
local status, output = sh("mktemp -d " .. quote(work:gsub("/$", "") .. "/mark2tex-cli-test.XXXXXX"))
assert(status == 0, output)
work = output:gsub("%s+$", "")
-- XDG_CACHE_HOME also marks this group's processes for tex_processes().
-- Biber unpacks itself below TMPDIR; a test TMPDIR keeps interrupted runs away
-- from the user's copy. The group runner passes one it has already warmed.
local tmp = os.getenv("MARK2TEX_TEST_BIBER_TMP")
if not tmp then
	tmp = work .. "/tmp"
	assert(lfs.mkdir(tmp))
end
local marker = "XDG_CACHE_HOME=" .. work .. "/cache"
local env = "cd " .. quote(work) .. " && XDG_CACHE_HOME=" .. quote(work .. "/cache")
	.. " TMPDIR=" .. quote(tmp) .. " "

local function mark2tex(arguments)
	return sh(env .. quote(cli) .. " " .. arguments)
end

-- Poll until check() is true.
local function wait_for(check, seconds)
	for _ = 1, seconds * 4 do
		if check() then return true end
		sh("sleep 0.25")
	end
	return false
end

-- Whether latexmk or LuaLaTeX runs for this group. ps shows the environment
-- with E on macOS and e on Linux; other groups' processes carry other markers.
local function tex_running()
	local _, listing = sh("ps axwwE -o command= 2>/dev/null || ps axwwe -o command=")
	for line in listing:gmatch("[^\n]+") do
		local program = line:match("^%s*(%S+)") or ""
		local script = line:match("^%s*%S+%s+(%S+)") or ""
		local tex = program:find("lualatex", 1, true) or program:find("luahbtex", 1, true)
			or (program .. " " .. script):find("latexmk", 1, true)
		if tex and line:find(marker, 1, true) then return true end
	end
	return false
end

local function no_tex_processes()
	return not tex_running()
end

local current_group
local function group(name)
	current_group = name
end

local failures, count = 0, 0
local function test(name, body)
	assert(current_group, "test outside a group: " .. name)
	if current_group ~= only then return end
	count = count + 1
	local ok, err = pcall(body)
	if ok then
		print("ok   " .. name)
	else
		failures = failures + 1
		print("FAIL " .. name .. "\n     " .. tostring(err):gsub("\n", "\n     "))
	end
end

local source = work .. "/notes.md"
local pdf = work .. "/notes.pdf"

group("basics")

test("builds a PDF beside the source", function()
	write(source, "# Notes\n\nFirst version with $x^2$.\n")
	local code, out = mark2tex("notes.md --title 'Notes & more'")
	assert(code == 0, out)
	assert(out:find(pdf, 1, true), "PDF path missing from output:\n" .. out)
	local text = pdf_text(pdf)
	assert(text:find("First version", 1, true), text)
	assert(text:find("Notes & more", 1, true), "title missing:\n" .. text)
end)

test("reuses an up-to-date build", function()
	local code, out = mark2tex("notes.md --title 'Notes & more' --verbose")
	assert(code == 0, out)
	assert(not out:find("Run number", 1, true), "LuaLaTeX ran again:\n" .. out)
end)

test("rebuilds after the source changes", function()
	write(source, "# Notes\n\nSecond version.\n")
	local code, out = mark2tex("notes.md --title 'Notes & more' --verbose")
	assert(code == 0, out)
	assert(pdf_text(pdf):find("Second version", 1, true))
	-- The regenerated fragment must not count as a changed input.
	assert(out:find("Run number 1 of rule 'lualatex'", 1, true), "LuaLaTeX did not run:\n" .. out)
	assert(not out:find("Run number 2 of rule 'lualatex'", 1, true), "LuaLaTeX ran twice:\n" .. out)
end)

test("builds slides into their own file", function()
	local code, out = mark2tex("notes.md --format slides --instructor")
	assert(code == 0, out)
	assert(pdf_text(work .. "/notes-slides-dozent.pdf"):find("Second version", 1, true))
end)

test("keeps the previous PDF when LaTeX fails", function()
	local before = pdf_text(pdf)
	write(source, "# Notes\n\n$\\undefinedmacro$\n")
	local code, out = mark2tex("notes.md --title 'Notes & more'")
	assert(code == 1, "expected exit code 1, got " .. tostring(code))
	assert(out:find(":4: Undefined control seq", 1, true), "error with line number missing:\n" .. out)
	assert(pdf_text(pdf) == before, "PDF changed after a failed build")
end)

test("rejects invalid arguments", function()
	write(work .. "/layout.tex", "\\documentclass{article}\n")
	write(work .. "/cover.png", "")
	for _, arguments in ipairs({
		"", "notes.txt", "notes.md --format poster", "missing.md", "notes.md -o notes.md",
		"notes.md --paper a5", "notes.md --font-size 9", "notes.md --format slides --slide-level 7",
		"notes.md --format slides --h1 chapter", "notes.md --h1 frame", "notes.md --slide-level 3",
		"notes.md --speaker-notes", "notes.md --format slides --paper letter", "notes.md --format slides --toc",
		"notes.md --title-image cover.png", "notes.md --template layout.txt", "notes.md --template missing.tex",
		"notes.md --template layout.tex --title-image layout.tex", "notes.md --language 'en gb'",
		"notes.md --citation-style 'a b'", "notes.md --bibliography missing.bib", "notes.md --bibliography notes.md",
		"notes.md --bibliography refs.bib --no-bibliography", "notes.md --log-file notes.txt",
		"notes.md --unknown", "notes.md other.md", "--hook-unknown",
	}) do
		local code, out = mark2tex(arguments)
		assert(code == 2, arguments .. ": expected exit code 2, got " .. tostring(code) .. "\n" .. out)
	end
end)

test("prints its version and usage", function()
	local code, out = mark2tex("--version")
	assert(code == 0 and out:match("^mark2tex %d+%.%d+%.%d+\n$"), out)
	code, out = mark2tex("--help")
	assert(code == 0 and out:find("usage: mark2tex SOURCE", 1, true), out)
end)

test("expands ~ and .. in paths", function()
	write(source, "# Notes\n\nTilde path.\n")
	local code, out = sh(env .. "HOME=" .. quote(work) .. " " .. quote(cli) .. " '~/missing/../notes.md' -o '~/tilde.pdf'")
	assert(code == 0, out)
	assert(pdf_text(work .. "/tilde.pdf"):find("Tilde path", 1, true))
end)

-- make install-cli links the script, and a link may point to another link.
test("runs through a chain of symbolic links", function()
	assert(lfs.mkdir(work .. "/bin"))
	assert(sh("ln -s " .. quote(cli) .. " " .. quote(work .. "/bin/first") .. " && ln -s first "
		.. quote(work .. "/bin/mark2tex")) == 0)
	local code, out = sh(env .. quote(work .. "/bin/mark2tex") .. " notes.md -o linked.pdf")
	assert(code == 0, out)
	assert(pdf_text(work .. "/linked.pdf"):find("Tilde path", 1, true))
end)

-- Installed from the TeX Live archive, the templates are not beside the script.
test("finds the built-in templates through kpathsea", function()
	local lonely = work .. "/lonely"
	assert(lfs.mkdir(lonely))
	assert(sh("cp " .. quote(root .. "/mark2tex-cli.lua") .. " " .. quote(lonely)) == 0)
	local lonely_cli = quote(lonely .. "/mark2tex-cli.lua")
	local search = "TEXINPUTS=" .. quote(root .. "/templates:" .. root .. ":") .. " LUAINPUTS=" .. quote(root .. ":") .. " "
	local code, out = sh(env .. search .. lonely_cli .. " notes.md -o lonely.pdf")
	assert(code == 0, out)
	assert(pdf_text(work .. "/lonely.pdf"):find("Tilde path", 1, true))
	-- Reading front matter loads mark2tex.lua through kpathsea as well.
	write(work .. "/lonely.md", "---\ntitle: Found the bundle\n---\n\nText.\n")
	code, out = sh(env .. search .. lonely_cli .. " lonely.md -o lonely-front.pdf")
	assert(code == 0, out)
	assert(pdf_text(work .. "/lonely-front.pdf"):find("Found the bundle", 1, true))
	-- Without them on the search path the build stops before LaTeX, unless a
	-- TeX installation provides the package.
	if sh("kpsewhich mark2tex-article.tex >/dev/null") ~= 0 then
		code, out = sh(env .. "TEXINPUTS= " .. lonely_cli .. " notes.md -o lonely.pdf")
		assert(code == 2 and out:find("built-in template not found: mark2tex-", 1, true), out)
	end
end)

test("keeps the previous PDF when it cannot be replaced", function()
	local locked = work .. "/locked output"
	assert(lfs.mkdir(locked))
	local output = locked .. "/notes.pdf"
	assert(mark2tex("notes.md -o " .. quote(output)) == 0)
	write(source, "# Notes\n\nUnpublished.\n")
	assert(sh("chmod 555 " .. quote(locked)) == 0)
	local writable = sh("test -w " .. quote(locked)) == 0 -- as root, chmod does not stop us
	local code, out = mark2tex("notes.md -o " .. quote(output))
	sh("chmod 755 " .. quote(locked))
	if not writable then
		assert(code == 1 and out:find("mark2tex: ", 1, true), "expected a failed publish:\n" .. out)
		assert(pdf_text(output):find("Tilde path", 1, true), "the previous PDF was lost")
	end
	code, out = mark2tex("notes.md -o " .. quote(output))
	assert(code == 0, out)
	assert(pdf_text(output):find("Unpublished", 1, true))
end)

-- Options --------------------------------------------------------------------

local function from_hex(text)
	return (text:gsub("%x%x", function(byte) return string.char(tonumber(byte, 16)) end))
end

-- 2x2 PNG images, red and green.
local RED = from_hex("89504e470d0a1a0a0000000d4948445200000002000000020802000000fdd49a730000001049444154"
	.. "789c63f8cfc000440c100a001fee03fd8b5f14d40000000049454e44ae426082")
local GREEN = from_hex("89504e470d0a1a0a0000000d4948445200000002000000020802000000fdd49a730000000f494441"
	.. "54789c6360f8cf0042100a001bf203fd6d54b8c70000000049454e44ae426082")

-- A lecture document (taken over from the former Python CLI tests): variants for every
-- audience and format, a footnote, a slide break, an image beside the source
-- and a raw TeX learning block.
local LECTURE = [[
# Measurement

## Calibration

Public measurement. See [reference](https://example.org).[^instrument]

\includegraphics[width=8mm]{images/sample.png}

. . .

Updated reading.

::: script

ScriptVariant

:::: instructor

InstructorScriptVariant

::::

:::

::: slides

SlidesVariant

:::

::: student

StudentVariant

:::

::: instructor

InstructorOnly

:::

::: notes
PresenterOnly
:::

::: slides
## Continuation
:::

Response to the calibration.

[^instrument]: Instrument reference.

\begin{Lernblock}{Worked Example}
Manual example.
\end{Lernblock}
]]

local BIBLIOGRAPHY = [[
@article{turing1950,
  author = {Turing, Alan M.},
  title = {Computing Machinery and Intelligence},
  journal = {Mind},
  year = {1950},
}
]]

local function pdf_info(path)
	local _, output = sh("pdfinfo " .. quote(path))
	return output
end

-- Distinct images: beamer repeats an image on every overlay page.
local function image_count(path)
	local _, output = sh("pdfimages -list " .. quote(path) .. " | tail -n +3 | awk '{print $11}' | sort -u | wc -l")
	return tonumber(output:match("%d+"))
end

-- Sources live in a directory with a space, as do the inputs below.
local lecture_dir = work .. "/source files"
assert(lfs.mkdir(lecture_dir) and lfs.mkdir(lecture_dir .. "/images"))
local lecture = lecture_dir .. "/lecture.md"
write(lecture, LECTURE)
write(lecture_dir .. "/images/sample.png", RED)

local function lecture_build(arguments)
	return mark2tex(quote(lecture) .. " --language english " .. arguments)
end

group("layout")

test("applies the built-in layout options", function()
	local code, out = lecture_build("--format handout --paper letter --writing-margin --toc --numbered --font-size 12")
	assert(code == 0, out)
	local output = lecture_dir .. "/lecture-handout.pdf"
	assert(pdf_info(output):find("letter", 1, true), pdf_info(output))
	local text = pdf_text(output)
	assert(text:find("Contents", 1, true) and text:find("1 Measurement", 1, true), text)
	assert(image_count(output) == 1, "the source-relative image is missing")
	-- The footnote mark is a line "1" too; the page number adds one more.
	local function ones(path)
		local count = 0
		for line in (pdf_text(path) .. "\n"):gmatch("([^\n]*)\n") do
			if line == "1" then count = count + 1 end
		end
		return count
	end
	code, out = lecture_build("-o " .. quote(work .. "/footer.pdf"))
	assert(code == 0, out)
	code, out = lecture_build("--no-footer -o " .. quote(work .. "/plain.pdf"))
	assert(code == 0, out)
	assert(ones(work .. "/plain.pdf") == ones(work .. "/footer.pdf") - 1, "page number shown despite --no-footer")
end)

group("variants")

test("builds every format and audience variant", function()
	for _, case in ipairs({
		{ "", "" },
		{ "-handout", "--format handout --paper letter --writing-margin --toc" },
		{ "-handout-dozent", "--format handout --instructor" },
		{ "-slides", "--format slides --h1 hide" },
		{ "-slides-dozent", "--format slides --dozent" },
		{ "-slides-speaker-notes", "--format slides --speaker-notes" },
	}) do
		local suffix = case[1]
		local code, out = lecture_build("--title 'Calibration & results' " .. case[2])
		assert(code == 0, suffix .. ":\n" .. out)
		local output = lecture_dir .. "/lecture" .. suffix .. ".pdf"
		local text = pdf_text(output)
		local function has(phrase) return text:find(phrase, 1, true) ~= nil end
		local function check(condition, what) assert(condition, ("%s: %s\n%s"):format(suffix, what, text)) end
		local slides = suffix:find("^%-slides") ~= nil
		local instructor = suffix:find("%-dozent$") ~= nil
		check(has("Calibration & results") and has("Worked Example"), "title or learning block missing")
		check(has("Instrument reference"), "footnote missing")
		local without_nested = (text:gsub("InstructorScriptVariant", ""))
		check((without_nested:find("ScriptVariant", 1, true) ~= nil) == not slides, "script variant")
		check(has("InstructorScriptVariant") == (instructor and not slides), "nested instructor variant")
		check(has("SlidesVariant") == slides, "slides variant")
		check(has("StudentVariant") == not instructor, "student variant")
		if suffix == "-slides" then check(not has("Measurement"), "--h1 hide kept the H1") end
		if slides then
			check(has("Continuation"), "continuation slide missing")
			check(has("InstructorOnly") == instructor, "instructor block")
			check(has("PresenterOnly") == (suffix == "-slides-speaker-notes"), "presenter notes")
		end
		check(image_count(output) >= 1, "image missing")
	end
end)

group("layout")

test("builds slide variants with their own file names", function()
	local code, out = lecture_build("--format slides --instructor --speaker-notes --title Slides")
	assert(code == 0, out)
	local output = lecture_dir .. "/lecture-slides-dozent-speaker-notes.pdf"
	local text = pdf_text(output)
	assert(text:find("InstructorOnly", 1, true) and text:find("PresenterOnly", 1, true), text)
	assert(text:find("SlidesVariant", 1, true) and not text:find("StudentVariant", 1, true), text)
	code, out = lecture_build("--format slides --h1 hide --slide-level 2")
	assert(code == 0, out)
	text = pdf_text(lecture_dir .. "/lecture-slides.pdf")
	assert(text:find("StudentVariant", 1, true) and not text:find("InstructorOnly", 1, true), text)
	assert(not text:find("Measurement", 1, true), "--h1 hide kept the H1:\n" .. text)
end)

group("images")

test("rebuilds after an image beside the source changes", function()
	local output = work .. "/image.pdf"
	local function first_image()
		local _, listing = sh("cd " .. quote(work) .. " && pdfimages -png " .. quote(output) .. " image-check"
			.. " && (md5 -q image-check-000.png 2>/dev/null || md5sum image-check-000.png)")
		return listing:match("%x+")
	end
	local code, out = lecture_build("-o " .. quote(output))
	assert(code == 0, out)
	local before = first_image()
	code, out = lecture_build("-o " .. quote(output) .. " --verbose")
	assert(code == 0 and not out:find("Run number", 1, true), "unchanged build ran LuaLaTeX:\n" .. out)
	write(lecture_dir .. "/images/sample.png", GREEN)
	code, out = lecture_build("-o " .. quote(output))
	write(lecture_dir .. "/images/sample.png", RED)
	assert(code == 0, out)
	assert(first_image() ~= before, "the PDF still shows the old image")
end)

test("writes --log-file when LaTeX fails", function()
	local broken = lecture_dir .. "/broken.md"
	local log = work .. "/failure.log"
	write(broken, LECTURE .. "\n\\UnknownCalibrationCommand\n")
	local code, out = mark2tex(quote(broken) .. " --log-file " .. quote(log))
	assert(code == 1, out)
	assert(out:find("Build files:", 1, true), out)
	local file = assert(io.open(log, "rb"))
	local content = file:read("a")
	file:close()
	assert(content:find("UnknownCalibrationCommand", 1, true), "the log misses the error")
end)

local COMMONMARK = [[
CommonMark for C#
=================

Use the [reference link][docs] and the linked inline image
[![sample](images/sample.png){width=2em}][image].

First line\
Second line.

- First item

- Second item

* * *

# C#

[docs]: https://example.org/docs
[image]: https://example.org/image
]]

test("renders a CommonMark document with links and a linked image", function()
	local commonmark = lecture_dir .. "/commonmark.md"
	write(commonmark, COMMONMARK)
	local code, out = mark2tex(quote(commonmark) .. " --language english")
	assert(code == 0, out)
	local output = lecture_dir .. "/commonmark.pdf"
	local text = pdf_text(output)
	for _, phrase in ipairs({ "CommonMark for C#", "reference link", "First line\nSecond line.", "First item", "Second item" }) do
		assert(text:find(phrase, 1, true), phrase .. " missing:\n" .. text)
	end
	assert(("\n" .. text .. "\n"):find("\nC#\n", 1, true), "the C# heading is missing:\n" .. text)
	assert(image_count(output) == 1, "linked image missing")
	local _, links = sh("pdfinfo -url " .. quote(output))
	assert(links:find("https://example.org/docs", 1, true) and links:find("https://example.org/image", 1, true), links)
end)

local library = work .. "/library files"
assert(lfs.mkdir(library))
local bib = library .. "/refs.bib"
write(bib, BIBLIOGRAPHY)
write(lecture_dir .. "/cited.md", "# Sources\n\nAs @turing1950 asked [@turing1950, p. 433].\n")
write(lecture_dir .. "/plain.md", "# Plain\n\nNo citation here.\n")

local function cited_build(file, arguments, environment)
	local prefix = environment and ("MARK2TEX_BIBLIOGRAPHY=" .. quote(environment) .. " ") or ""
	return sh(env .. prefix .. quote(cli) .. " " .. quote(lecture_dir .. "/" .. file)
		.. " --language english " .. arguments)
end

group("bibliography")

test("resolves citations from a bibliography", function()
	local code, out = cited_build("cited.md", "--bibliography " .. quote(bib) .. " --citation-style authoryear")
	assert(code == 0, out)
	local text = pdf_text(lecture_dir .. "/cited.pdf")
	assert(text:find("Turing 1950", 1, true) and text:find("References", 1, true)
		and text:find("Computing Machinery", 1, true), text)
	code, out = cited_build("cited.md", "--format slides", bib)
	assert(code == 0, out)
	text = pdf_text(lecture_dir .. "/cited-slides.pdf")
	assert(text:find("[1]", 1, true) and text:find("Computing Machinery", 1, true), text)
end)

group("no-bibliography")

test("prints no bibliography without citations", function()
	for _, format in ipairs({ "text", "slides" }) do
		local code, out = cited_build("plain.md", "--format " .. format, bib)
		assert(code == 0, out)
		local output = lecture_dir .. (format == "text" and "/plain.pdf" or "/plain-slides.pdf")
		assert(not pdf_text(output):find("References", 1, true), format .. " printed an empty bibliography")
	end
	local code, out = cited_build("cited.md", "--no-bibliography -o " .. quote(work .. "/unresolved.pdf"), bib)
	assert(code == 0, out)
	assert(not pdf_text(work .. "/unresolved.pdf"):find("Computing Machinery", 1, true))
end)

group("bibliography")

test("rebuilds after the bibliography changes", function()
	write(bib, BIBLIOGRAPHY:gsub("Computing Machinery", "Thinking Machinery"))
	local code, out = cited_build("cited.md", "--bibliography " .. quote(bib))
	assert(code == 0, out)
	assert(pdf_text(lecture_dir .. "/cited.pdf"):find("Thinking Machinery", 1, true))
	write(bib, BIBLIOGRAPHY)
end)

local layout_dir = work .. "/custom layout"
assert(lfs.mkdir(layout_dir))
local layout = layout_dir .. "/layout.tex"
local LAYOUT = [[
\documentclass[aspectratio=169]{beamer}
\input{mark2tex-template.tex}
\input{header.tex}
\usepackage{mark2tex}
\MarkTwoTeXBibliographySetup
\MarkTwoTeXHideDozent
\ifMarkTwoTeXSpeakerNotes
  \setbeameroption{show notes on second screen=right}
\fi
\NewDocumentEnvironment{Lernblock}{s m +b}{\begin{frame}{#2}#3\end{frame}}{}
\begin{document}
\begin{frame}{\CustomHeader}
  \MarkTwoTeXTitle\par
  Format \MarkTwoTeXFormat, level \MarkTwoTeXSlideLevel
  \ifMarkTwoTeXHasTitleImage
    \includegraphics[width=8mm]{\MarkTwoTeXTitleImage}
  \fi
\end{frame}
\MarkTwoTeXContent
\ifMarkTwoTeXHasBibliography
  \begin{frame}{Sources}\printbibliography\end{frame}
\fi
\end{document}
]]
write(layout, LAYOUT)
write(layout_dir .. "/header.tex", "\\newcommand{\\CustomHeader}{Custom layout}\n")
local cover = work .. "/cover picture.png"
write(cover, RED)
local custom_pdf = work .. "/custom.pdf"
local custom = "--format slides --template " .. quote(layout) .. " --title 'Built & supplied' --title-image "
	.. quote(cover) .. " -o " .. quote(custom_pdf)

group("templates")

test("fills a custom template", function()
	local code, out = lecture_build(custom)
	assert(code == 0, out)
	local text = pdf_text(custom_pdf)
	assert(text:find("Custom layout", 1, true) and text:find("Built & supplied", 1, true), text)
	assert(text:find("Format slides, level 2", 1, true), text)
	assert(not text:find("InstructorOnly", 1, true), text)
	assert(image_count(custom_pdf) == 2, "title image or source image missing")
	code, out = lecture_build(custom .. " --instructor --speaker-notes")
	assert(code == 0, out)
	text = pdf_text(custom_pdf)
	assert(text:find("InstructorOnly", 1, true) and text:find("PresenterOnly", 1, true), text)
end)

test("switches an output between a custom and the built-in layout", function()
	local code, out = lecture_build("--format slides -o " .. quote(custom_pdf))
	assert(code == 0, out)
	assert(not pdf_text(custom_pdf):find("Custom layout", 1, true), "custom layout still in use")
	local file = assert(io.open(layout, "rb"))
	local content = file:read("a")
	file:close()
	assert(content == LAYOUT, "the template was overwritten")
	code, out = lecture_build(custom)
	assert(code == 0, out)
	assert(pdf_text(custom_pdf):find("Custom layout", 1, true))
end)

test("copies the LaTeX log with --log-file", function()
	local log = work .. "/build output.log"
	local code, out = lecture_build("--log-file " .. quote(log))
	assert(code == 0, out)
	local file = assert(io.open(log, "rb"))
	local content = file:read("a")
	file:close()
	assert(content:find("^This is Lua"), content:sub(1, 200))
end)

group("template-watch")

test("watch follows the template, its inputs, the image and the bibliography", function()
	local output = work .. "/watched.pdf"
	write(lecture_dir .. "/watched.md", "# Watched\n\nAs @turing1950 said.\n")
	local code, out = sh("(" .. env .. "exec " .. quote(cli) .. " " .. quote(lecture_dir .. "/watched.md")
		.. " --format slides --template " .. quote(layout) .. " --title-image " .. quote(cover)
		.. " --bibliography " .. quote(bib) .. " -o " .. quote(output) .. " --watch) </dev/null >"
		.. quote(work .. "/watch2.out") .. " 2>" .. quote(work .. "/watch2.err") .. " & echo $!")
	assert(code == 0, out)
	local pid = out:match("(%d+)%s*$")
	local function shows(text)
		return function() return pdf_text(output):find(text, 1, true) end
	end
	local function first_image()
		local _, listing = sh("pdfimages -f 1 -l 1 -png " .. quote(output) .. " " .. quote(work .. "/frame")
			.. " && md5 -q " .. quote(work .. "/frame-000.png") .. " 2>/dev/null || md5sum "
			.. quote(work .. "/frame-000.png"))
		return listing:match("%x+")
	end
	local ok, err = pcall(function()
		assert(wait_for(shows("Custom layout"), 60), "first build missing")
		write(layout_dir .. "/header.tex", "\\newcommand{\\CustomHeader}{Edited header}\n")
		assert(wait_for(shows("Edited header"), 30), "template include change missed")
		write(layout, LAYOUT:gsub("Format ", "Edited template, format "))
		assert(wait_for(shows("Edited template"), 30), "template change missed")
		write(bib, BIBLIOGRAPHY:gsub("Computing Machinery", "Watched Machinery"))
		assert(wait_for(shows("Watched Machinery"), 30), "bibliography change missed")
		local before = first_image()
		write(cover, GREEN)
		assert(wait_for(function() return first_image() ~= before end, 30), "title image change missed")
	end)
	sh("kill -TERM " .. pid)
	if not ok then
		local file = io.open(work .. "/watch2.err")
		err = tostring(err) .. "\n" .. (file and file:read("a"):sub(-1500) or "")
		if file then file:close() end
	end
	write(layout, LAYOUT)
	write(layout_dir .. "/header.tex", "\\newcommand{\\CustomHeader}{Custom layout}\n")
	write(bib, BIBLIOGRAPHY)
	write(cover, RED)
	assert(ok, err)
	assert(wait_for(no_tex_processes, 3), "latexmk -pvc survived kill")
end)

-- Build directories ----------------------------------------------------------

local builds = work .. "/cache/mark2tex/builds"

local function build_dirs()
	local found = {}
	for name in lfs.dir(builds) do
		if name:match("^%x+$") then found[#found + 1] = builds .. "/" .. name end
	end
	table.sort(found)
	return found
end

-- The build directory whose marker names this output PDF.
local function build_dir_for(output)
	for _, path in ipairs(build_dirs()) do
		local file = io.open(path .. "/mark2tex-build")
		local marker = file and file:read("a") or ""
		if file then file:close() end
		if marker:find(output, 1, true) then return path end
	end
end

group("build-directories")

test("keeps one build directory per output PDF", function()
	write(source, "# Notes\n\nKeyed by output.\n")
	assert(mark2tex("notes.md --title A") == 0)
	local before = #build_dirs()
	local code, out = mark2tex("notes.md --title B --verbose")
	assert(code == 0, out)
	assert(#build_dirs() == before, "a title change created another build directory")
	assert(pdf_text(pdf):find("B", 1, true))
end)

test("takes over the lock of a dead process", function()
	local lock = build_dir_for(pdf) .. "/mark2tex-lock"
	assert(lfs.mkdir(lock))
	write(lock .. "/pid", "999999\n")
	local code, out = mark2tex("notes.md")
	assert(code == 0, out)
	assert(not exists(lock), "lock left behind after a build")
	-- A removal cut short leaves the directory without its PID file.
	assert(lfs.mkdir(lock))
	code, out = mark2tex("notes.md")
	assert(code == 0, out)
	assert(not exists(lock), "lock left behind after a build")
end)

test("removes build directories whose source is gone", function()
	write(work .. "/gone.md", "# Gone\n")
	assert(mark2tex("gone.md") == 0)
	local gone = assert(build_dir_for(work .. "/gone.pdf"))
	os.remove(work .. "/gone.md")
	local code, out = mark2tex("notes.md --verbose")
	assert(code == 0, out)
	assert(out:find("Removed unused build files for [^\n]*/gone%.md\n"), out)
	assert(not exists(gone), "build directory of a deleted source survived")
end)

test("removes build directories unused for 30 days", function()
	write(work .. "/old.md", "# Old\n")
	assert(mark2tex("old.md") == 0)
	local old = assert(build_dir_for(work .. "/old.pdf"))
	assert(sh("touch -t 202001010000 " .. quote(old .. "/mark2tex-build")) == 0)
	assert(mark2tex("notes.md") == 0)
	assert(not exists(old), "old build directory survived")
end)

test("keeps build directories locked by a running process", function()
	write(work .. "/busy.md", "# Busy\n")
	assert(mark2tex("busy.md") == 0)
	local busy = assert(build_dir_for(work .. "/busy.pdf"))
	os.remove(work .. "/busy.md")
	local _, pid = sh("sleep 60 >/dev/null 2>&1 & echo $!")
	pid = pid:match("(%d+)%s*$")
	assert(lfs.mkdir(busy .. "/mark2tex-lock"))
	write(busy .. "/mark2tex-lock/pid", pid .. "\n")
	local ok, err = pcall(function()
		assert(mark2tex("notes.md") == 0)
		assert(exists(busy), "pruned a locked build directory")
		local code, out = mark2tex("--clean-all")
		assert(code == 0, out)
		assert(out:find("1 in use were kept", 1, true), out)
		assert(exists(busy), "--clean-all removed a locked build directory")
	end)
	sh("kill " .. pid)
	assert(ok, err)
	assert(wait_for(function() return sh("kill -0 " .. pid) ~= 0 end, 3), "helper process " .. pid .. " survived")
end)

test("--clean removes the build directory of one output", function()
	assert(mark2tex("notes.md") == 0)
	local notes = assert(build_dir_for(pdf))
	local code, out = mark2tex("--clean notes.md")
	assert(code == 0, out)
	assert(not exists(notes), "--clean left the build directory")
	assert(exists(pdf), "--clean removed the PDF")
	code, out = mark2tex("--clean notes.md")
	assert(code == 0 and out:find("No build files", 1, true), out)
end)

test("--clean-all removes every unused build directory", function()
	local code, out = mark2tex("--clean-all")
	assert(code == 0, out)
	assert(#build_dirs() == 0, "build directories left: " .. table.concat(build_dirs(), ", "))
end)

group("updates")

test("rebuilds after Mark2TeX itself changes", function()
	-- A copy of the checkout, so the test never edits the real files.
	local checkout = work .. "/checkout"
	assert(lfs.mkdir(checkout) and lfs.mkdir(checkout .. "/templates"))
	local code, out = sh("cp -p " .. quote(root .. "/mark2tex-cli.lua") .. " " .. quote(root .. "/mark2tex.lua")
		.. " " .. quote(root .. "/mark2tex.sty") .. " " .. quote(checkout) .. " && cp "
		.. quote(root) .. "/templates/*.tex " .. quote(checkout .. "/templates"))
	assert(code == 0, out)
	write(source, "# Notes\n\nUpdated tool.\n")
	local function build()
		return sh(env .. quote(checkout .. "/mark2tex-cli.lua") .. " notes.md -o copy.pdf --verbose")
	end
	code, out = build()
	assert(code == 0, out)
	code, out = build()
	assert(code == 0 and not out:find("Run number", 1, true), "unchanged build ran LuaLaTeX:\n" .. out)
	for _, file in ipairs({ "/mark2tex.lua", "/templates/mark2tex-common.tex" }) do
		local handle = assert(io.open(checkout .. file, "ab"))
		handle:write(file:find("%.lua$") and "\n-- changed\n" or "\n% changed\n")
		handle:close()
		code, out = build()
		assert(code == 0, out)
		assert(out:find("Run number", 1, true), "no rebuild after changing " .. file .. ":\n" .. out)
	end
end)

test("watch recovers when started on a broken source", function()
	local output = work .. "/recovered.pdf"
	write(source, "# Notes\n\n$\\undefinedmacro$\n")
	local code, out = sh("(" .. env .. "exec " .. quote(cli) .. " notes.md -o recovered.pdf --watch) </dev/null >"
		.. quote(work .. "/watch3.out") .. " 2>" .. quote(work .. "/watch3.err") .. " & echo $!")
	assert(code == 0, out)
	local pid = out:match("(%d+)%s*$")
	local ok, err = pcall(function()
		assert(wait_for(function()
			local file = io.open(work .. "/watch3.err")
			local text = file and file:read("a") or ""
			if file then file:close() end
			return text:find("waiting for changes", 1, true)
		end, 60), "the first, failing pass was not reported")
		assert(not exists(output), "a PDF appeared for a broken source")
		write(source, "# Notes\n\nRecovered.\n")
		assert(wait_for(function() return pdf_text(output):find("Recovered", 1, true) end, 30), "no PDF after the fix")
	end)
	sh("kill -TERM " .. pid)
	assert(ok, err)
	assert(wait_for(no_tex_processes, 3), "latexmk -pvc survived kill")
end)

group("processes")

test("Ctrl-C stops the whole build", function()
	write(source, "# Notes\n\nInterrupted.\n")
	os.remove(pdf)
	-- Like a foreground job in a terminal: its own process group, and SIGINT
	-- at its default, which a shell's background job would otherwise ignore.
	-- perl does both on macOS and Linux (dash has no job control in sh -c).
	local code, out = sh("(" .. env .. "exec perl -e " .. quote("setpgrp(0, 0); $SIG{INT} = 'DEFAULT'; exec @ARGV")
		.. " " .. quote(cli) .. " notes.md) </dev/null >/dev/null 2>&1 & echo $!")
	assert(code == 0, out)
	local pid = assert(out:match("(%d+)%s*$"), out)
	assert(tonumber(pid) > 1, out)
	local started = wait_for(tex_running, 10)
	sh("kill -INT -" .. pid)
	assert(started, "LuaLaTeX never started")
	assert(wait_for(function() return sh("kill -0 " .. pid) ~= 0 end, 5), "the CLI survived Ctrl-C")
	assert(wait_for(no_tex_processes, 3), "LaTeX processes survived Ctrl-C")
	assert(not exists(pdf), "a PDF was published after Ctrl-C")
	-- The interrupted run may not have recorded the source yet.
	write(source, "# Notes\n\nAfter the interruption.\n")
	local after_code, after_out = mark2tex("notes.md")
	assert(after_code == 0, "the build after Ctrl-C failed:\n" .. after_out)
	assert(pdf_text(pdf):find("After the interruption", 1, true))
end)

test("watch rebuilds on changes and survives errors", function()
	write(source, "# Notes\n\nWatch one.\n")
	-- Redirect the whole background job, or it keeps this pipe open.
	local code, out = sh("(" .. env .. "exec " .. quote(cli) .. " notes.md --watch) </dev/null >"
		.. quote(work .. "/watch.out") .. " 2>" .. quote(work .. "/watch.err") .. " & echo $!")
	assert(code == 0, out)
	local pid = out:match("(%d+)%s*$")
	local ok, err = pcall(function()
		assert(wait_for(function() return pdf_text(pdf):find("Watch one", 1, true) end, 60), "first build missing")
		local busy_code, busy_out = mark2tex("notes.md")
		assert(busy_code == 2 and busy_out:find("another mark2tex process", 1, true),
			"second build of a watched output was not refused:\n" .. busy_out)
		local clean_code, clean_out = mark2tex("--clean notes.md")
		assert(clean_code == 2 and clean_out:find("in use by PID", 1, true), "--clean removed a watched build:\n" .. clean_out)
		write(source, "# Notes\n\nWatch two.\n")
		assert(wait_for(function() return pdf_text(pdf):find("Watch two", 1, true) end, 30), "change not picked up")
		write(source, "# Notes\n\n$\\undefinedmacro$\n")
		assert(wait_for(function()
			local file = io.open(work .. "/watch.err")
			local text = file and file:read("a") or ""
			if file then file:close() end
			return text:find("waiting for changes", 1, true)
		end, 30), "failure hook did not run")
		assert(pdf_text(pdf):find("Watch two", 1, true), "failed pass replaced the PDF")
		write(source, "# Notes\n\nWatch three.\n")
		assert(wait_for(function() return pdf_text(pdf):find("Watch three", 1, true) end, 30), "no rebuild after the fix")
	end)
	sh("kill -TERM " .. pid)
	if not ok then
		for _, name in ipairs({ "/watch.out", "/watch.err" }) do
			local file = io.open(work .. name)
			err = tostring(err) .. "\n--- " .. name .. "\n" .. (file and file:read("a"):sub(-1500) or "")
			if file then file:close() end
		end
	end
	assert(ok, err)
	assert(wait_for(no_tex_processes, 3), "latexmk -pvc survived kill")
end)

-- Front matter ---------------------------------------------------------------

group("front-matter")

local paper_dir = work .. "/paper"
assert(lfs.mkdir(paper_dir) and lfs.mkdir(paper_dir .. "/sources"))
write(paper_dir .. "/sources/refs.bib", BIBLIOGRAPHY)
local paper = paper_dir .. "/paper.md"
local PAPER = [[
---
title: "Heat: a lecture"
author: Ada Lovelace
date: Winter 2026
format: handout
toc: true
bibliography: [sources/refs.bib]
---

# Conduction

As @turing1950 asked.
]]

test("takes title, format, layout and bibliography from the front matter", function()
	write(paper, PAPER)
	-- Run elsewhere: the bibliography path is relative to the Markdown file.
	local code, out = sh(env .. quote(cli) .. " " .. quote(paper) .. " --language english")
	assert(code == 0, out)
	local text = pdf_text(paper_dir .. "/paper-handout.pdf")
	for _, phrase in ipairs({ "Heat: a lecture", "Ada Lovelace", "Winter 2026", "Contents", "Computing Machinery" }) do
		assert(text:find(phrase, 1, true), phrase .. " missing:\n" .. text)
	end
	assert(not text:find("title:", 1, true), "the front matter was typeset:\n" .. text)
end)

test("lets the command line override the front matter", function()
	local code, out = sh(env .. quote(cli) .. " " .. quote(paper) .. " --language english --format text --title Override")
	assert(code == 0, out)
	local text = pdf_text(paper_dir .. "/paper.pdf")
	assert(text:find("Override", 1, true) and not text:find("Heat: a lecture", 1, true), text)
	assert(text:find("Computing Machinery", 1, true), "the front matter bibliography was dropped:\n" .. text)
end)

test("cleans the build the front matter names", function()
	local code, out = sh(env .. quote(cli) .. " --clean " .. quote(paper))
	assert(code == 0 and out:find("Removed", 1, true), out)
	assert(exists(paper_dir .. "/paper-handout.pdf"))
end)

test("reports bad front matter and unused keys", function()
	local bad = paper_dir .. "/bad.md"
	for _, case in ipairs({
		{ "---\ntitle: A\noops\n---\n", "bad.md:3: front matter: expected key: value, got oops" },
		{ "---\nformat: poster\n---\n", "front matter: key format expects one of text, handout, slides" },
		{ "---\ntoc: maybe\n---\n", "front matter: key toc expects true or false" },
		{ "---\nbibliography: missing.bib\n---\n", "bibliography file not found: " },
		{ "---\ntemplate: missing.tex\n---\n", "template not found: " .. paper_dir .. "/missing.tex" },
	}) do
		write(bad, case[1] .. "\nText.\n")
		local code, out = mark2tex(quote(bad))
		assert(code == 2 and out:find(case[2], 1, true), case[1] .. ":\n" .. out)
	end
	write(bad, "---\ntitle: Fine\ntitel: typo\n---\n\nText.\n")
	local code, out = mark2tex(quote(bad))
	assert(code == 0 and out:find("front matter: key titel is not used", 1, true), out)
end)

test("watch follows the front matter", function()
	local watched = paper_dir .. "/watched.md"
	local output = paper_dir .. "/watched.pdf"
	write(watched, "---\ntitle: First title\n---\n\nBody.\n")
	local code, out = sh("(" .. env .. "exec " .. quote(cli) .. " " .. quote(watched) .. " --watch) </dev/null >"
		.. quote(work .. "/watch4.out") .. " 2>" .. quote(work .. "/watch4.err") .. " & echo $!")
	assert(code == 0, out)
	local pid = out:match("(%d+)%s*$")
	local function shows(text)
		return function() return pdf_text(output):find(text, 1, true) end
	end
	local ok, err = pcall(function()
		assert(wait_for(shows("First title"), 60), "first build missing")
		write(watched, "---\ntitle: Second title\n---\n\nBody.\n")
		assert(wait_for(shows("Second title"), 30), "title change missed")
		-- A new format names another PDF, which needs a new watch.
		write(watched, "---\ntitle: Second title\nformat: handout\n---\n\nBody.\n")
		assert(wait_for(function()
			local file = io.open(work .. "/watch4.err")
			local text = file and file:read("a") or ""
			if file then file:close() end
			return text:find("restart mark2tex --watch", 1, true)
		end, 30), "no request to restart")
	end)
	sh("kill -TERM " .. pid)
	if not ok then
		local file = io.open(work .. "/watch4.err")
		err = tostring(err) .. "\n" .. (file and file:read("a"):sub(-1500) or "")
		if file then file:close() end
	end
	assert(ok, err)
	assert(wait_for(no_tex_processes, 3), "latexmk -pvc survived kill")
end)


-- Several variants at once ---------------------------------------------------

group("variants-at-once")

local course_dir = work .. "/course"
assert(lfs.mkdir(course_dir))
local course = course_dir .. "/course.md"
local COURSE = [[
---
title: Several variants
format: [handout, slides]
audience: [student, instructor]
toc: true
---

# Part

## Slide

For everyone.

::: instructor
Instructor only.
:::
]]
local VARIANTS = { "-handout", "-handout-dozent", "-slides", "-slides-dozent" }

test("builds every combination of formats and audiences", function()
	write(course, COURSE)
	local code, out = mark2tex(quote(course) .. " --language english")
	assert(code == 0, out)
	for _, suffix in ipairs(VARIANTS) do
		local text = pdf_text(course_dir .. "/course" .. suffix .. ".pdf")
		assert(text:find("For everyone", 1, true), suffix .. ":\n" .. text)
		assert((text:find("Instructor only", 1, true) ~= nil) == (suffix:find("dozent") ~= nil), suffix .. ":\n" .. text)
		-- toc applies to the handouts, and is left out of the slides.
		assert((text:find("Contents", 1, true) ~= nil) == (suffix:find("handout") ~= nil), suffix .. ":\n" .. text)
		assert(out:find(course_dir .. "/course" .. suffix .. ".pdf", 1, true), out)
	end
	assert(out:find("(slides, instructor)", 1, true), out)
end)

test("takes formats and audiences from the command line", function()
	local code, out = mark2tex(quote(course) .. " --language english --format text --format slides --audience student")
	assert(code == 0, out)
	assert(exists(course_dir .. "/course.pdf") and out:find("(text, student)", 1, true), out)
	code, out = mark2tex(quote(course) .. " --language english --format text,handout --instructor")
	assert(code == 0 and out:find("(handout, instructor)", 1, true), out)
	assert(pdf_text(course_dir .. "/course-dozent.pdf"):find("Instructor only", 1, true))
	-- One format and audience is a single build, with its strict checks.
	code, out = mark2tex(quote(course) .. " --format slides --audience student --toc")
	assert(code == 2 and out:find("apply to text and handout", 1, true), out)
	for _, case in ipairs({
		{ "-o " .. quote(work .. "/one.pdf"), "-o names one PDF" },
		{ "--log-file " .. quote(work .. "/one.log"), "--log-file names one log" },
		{ "--format text,handout --speaker-notes", "--speaker-notes requires a slides format" },
		{ "--audience teacher", "--audience expects one of student, instructor" },
		{ "--format handout,poster", "--format expects one of text, handout, slides" },
	}) do
		code, out = mark2tex(quote(course) .. " " .. case[1])
		assert(code == 2 and out:find(case[2], 1, true), case[1] .. ":\n" .. out)
	end
end)

test("reports a failing variant and builds the others", function()
	local broken = course_dir .. "/broken.md"
	-- \pause exists in Beamer only, so the handout fails.
	write(broken, "---\nformat: [handout, slides]\n---\n\n## Slide\n\nFirst \\pause second.\n")
	local code, out = mark2tex(quote(broken) .. " --language english")
	assert(code == 1, out)
	assert(out:find("(handout, student)", 1, true) and out:find("LaTeX compilation failed", 1, true), out)
	assert(exists(course_dir .. "/broken-slides.pdf"), out)
	assert(not exists(course_dir .. "/broken-handout.pdf"), out)
end)

test("cleans every variant", function()
	local code, out = mark2tex("--clean " .. quote(course))
	assert(code == 0, out)
	local _, removed = out:gsub("Removed ", "")
	assert(removed == 4, out)
end)

test("watches every variant and stops them together", function()
	local watched = course_dir .. "/watched.md"
	write(watched, "---\nformat: [handout, slides]\n---\n\n## Slide\n\nWatch one.\n")
	local code, out = sh("(" .. env .. "exec " .. quote(cli) .. " " .. quote(watched) .. " --watch) </dev/null >"
		.. quote(work .. "/watch5.out") .. " 2>" .. quote(work .. "/watch5.err") .. " & echo $!")
	assert(code == 0, out)
	local pid = out:match("(%d+)%s*$")
	local function both(text)
		return function()
			return pdf_text(course_dir .. "/watched-handout.pdf"):find(text, 1, true)
				and pdf_text(course_dir .. "/watched-slides.pdf"):find(text, 1, true)
		end
	end
	local ok, err = pcall(function()
		assert(wait_for(both("Watch one"), 60), "first builds missing")
		write(watched, "---\nformat: [handout, slides]\n---\n\n## Slide\n\nWatch two.\n")
		assert(wait_for(both("Watch two"), 30), "change not picked up by both")
	end)
	sh("kill -TERM " .. pid)
	if not ok then
		local file = io.open(work .. "/watch5.err")
		err = tostring(err) .. "\n" .. (file and file:read("a"):sub(-1500) or "")
		if file then file:close() end
	end
	assert(ok, err)
	assert(wait_for(function() return sh("kill -0 " .. pid) ~= 0 end, 5), "the watch survived SIGTERM")
	assert(wait_for(no_tex_processes, 5), "latexmk -pvc survived SIGTERM")
end)


-- Standard templates ---------------------------------------------------------

group("standard-templates")

local templates = work .. "/my templates"
local house = templates .. "/house"
local style_dir = work .. "/house style"
assert(lfs.mkdir(templates) and lfs.mkdir(house) and lfs.mkdir(style_dir))
-- The layout finds its include file only through the template's texinputs.
write(style_dir .. "/house-header.tex", "\\newcommand{\\HouseMark}{House layout}\n")
write(house .. "/article.tex", [[
\documentclass{article}
\input{mark2tex-template.tex}
\input{house-header.tex}
\usepackage{mark2tex}
\begin{document}
\HouseMark: \MarkTwoTeXTitle\ by \MarkTwoTeXAuthor.
\MarkTwoTeXContent
\end{document}
]])
write(house .. "/template.yaml", table.concat({
	"# A house style",
	"description: House style for tests",
	"text: article.tex",
	"handout: stix",
	-- The style folder comes from the environment; an unset variable drops out.
	"texinputs: [${HOUSE_STYLE}, $UNSET_HOUSE_VARIABLE/x]",
	"author: House Author",
	"title: House Title",
}, "\n") .. "\n")
local with_templates = env .. "MARK2TEX_TEMPLATES=" .. quote(templates) .. " HOUSE_STYLE=" .. quote(style_dir) .. " "
local function templated(arguments)
	return sh(with_templates .. quote(cli) .. " " .. arguments)
end

test("builds with a standard template named in the front matter", function()
	write(work .. "/housed.md", "---\ntemplate: house\nauthor: Front Author\n---\n\nHoused text.\n")
	local code, out = templated("housed.md")
	assert(code == 0, out)
	local text = pdf_text(work .. "/housed.pdf")
	-- The template's title fills in, the front matter's author wins over it.
	assert(text:find("House layout: House Title by Front Author.", 1, true), text)
	assert(text:find("Housed text", 1, true), text)
	-- The command line wins over both, and stix gives the built-in handout.
	code, out = templated("housed.md --title 'Line Title' --format handout")
	assert(code == 0, out)
	text = pdf_text(work .. "/housed-handout.pdf")
	assert(text:find("Line Title", 1, true) and not text:find("House layout", 1, true), text)
end)

test("takes a standard template by name or folder on the command line", function()
	write(work .. "/plain-housed.md", "Plain text.\n")
	local code, out = templated("plain-housed.md --template house")
	assert(code == 0 and pdf_text(work .. "/plain-housed.pdf"):find("House layout", 1, true), out)
	code, out = templated("plain-housed.md --template " .. quote(house) .. " -o folder.pdf")
	assert(code == 0 and pdf_text(work .. "/folder.pdf"):find("House layout", 1, true), out)
end)

test("reports missing and incomplete standard templates", function()
	write(work .. "/plain-housed.md", "Plain text.\n")
	local code, out = templated("plain-housed.md --template nowhere")
	assert(code == 2 and out:find("template nowhere not found", 1, true) and out:find(templates, 1, true), out)
	code, out = templated("plain-housed.md --template house --format slides")
	assert(code == 2 and out:find("template house has no slides layout", 1, true), out)
	code, out = mark2tex("plain-housed.md --template " .. quote(style_dir))
	assert(code == 2 and out:find("template folder with a template.yaml", 1, true), out)
	local broken = templates .. "/broken"
	assert(lfs.mkdir(broken))
	write(broken .. "/template.yaml", "text: a.tex\noops\n")
	code, out = templated("plain-housed.md --template broken")
	assert(code == 2 and out:find("template.yaml:2: expected key: value, got oops", 1, true), out)
	write(broken .. "/template.yaml", "template: house\n")
	code, out = templated("plain-housed.md --template broken")
	assert(code == 2 and out:find("a template cannot name another template", 1, true), out)
	write(broken .. "/template.yaml", "text: ${UNSET_HOUSE_VARIABLE}/a.tex\n")
	code, out = templated("plain-housed.md --template broken")
	assert(code == 2 and out:find("key text uses an unset environment variable", 1, true), out)
end)

test("extends another standard template", function()
	-- A wider variant replaces the text layout and keeps the rest of house.
	local wide = templates .. "/wide"
	assert(lfs.mkdir(wide))
	write(wide .. "/article.tex", "\\documentclass{article}\n\\input{mark2tex-template.tex}\n\\input{house-header.tex}\n"
		.. "\\usepackage{mark2tex}\n\\begin{document}\nWide layout with \\HouseMark: \\MarkTwoTeXTitle\\ by \\MarkTwoTeXAuthor.\n"
		.. "\\MarkTwoTeXContent\n\\end{document}\n")
	write(wide .. "/template.yaml", "extends: house\ntext: article.tex\n")
	write(work .. "/wide.md", "Wide text.\n")
	local code, out = templated("wide.md --template wide")
	assert(code == 0, out)
	-- The include file comes from house's texinputs, title and author too.
	local text = pdf_text(work .. "/wide.pdf")
	assert(text:find("Wide layout with House layout: House Title by House Author.", 1, true), text)
	-- A folder relative to the extending template works as well.
	local local_variant = work .. "/local variant"
	assert(lfs.mkdir(local_variant))
	write(local_variant .. "/template.yaml", "extends: ../my templates/house\nauthor: Local Author\n")
	code, out = templated("wide.md --template " .. quote(local_variant) .. " -o local.pdf")
	assert(code == 0 and pdf_text(work .. "/local.pdf"):find("House layout: House Title by Local Author.", 1, true), out)
	-- Templates must not extend each other in a circle.
	local first, second = templates .. "/first", templates .. "/second"
	assert(lfs.mkdir(first) and lfs.mkdir(second))
	write(first .. "/template.yaml", "extends: second\n")
	write(second .. "/template.yaml", "extends: first\n")
	code, out = templated("wide.md --template first")
	assert(code == 2 and out:find("templates extend each other in a circle", 1, true), out)
end)

test("lists the standard templates", function()
	local code, out = templated("--templates")
	assert(code == 0 and out:find("house%s+House style for tests"), out)
	code, out = sh(env .. "MARK2TEX_TEMPLATES=" .. quote(work .. "/none") .. " XDG_CONFIG_HOME=" .. quote(work .. "/none")
		.. " " .. quote(cli) .. " --templates")
	assert(code == 0 and out:find("No standard templates", 1, true), out)
end)


sh("rm -rf " .. quote(work))
print(("%d of %d CLI tests passed"):format(count - failures, count))
os.exit(failures == 0 and 0 or 1)
