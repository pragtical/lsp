local test = require "core.test"
local core = require "core"
local Doc = require "core.doc"
local util = require "plugins.lsp.util"

local accent = string.char(195, 169)
local cjk = string.char(231, 149, 140)
local emoji = string.char(240, 159, 153, 130)

-- Reference the original character-by-character conversions independently of
-- the index under test, including rounding within a UTF-8/UTF-16 character.
local function reference(text, column, to_utf16)
  column = math.max(1, math.min(column, math.max(#text, 1)))
  if #text == utf8extra.len(text) or column == 1 then return column end
  local units, last = 1, 1
  for pos, code in utf8extra.next, text do
    if (to_utf16 and pos or units) >= column then
      return to_utf16 and units or pos
    end
    units = units + (code < 0x10000 and 1 or 2)
    last = pos
  end
  return to_utf16 and units or last
end

local function check_line(doc, line)
  local text = doc.lines[line]
  local positions = { -5, 0, 1, 2, #text - 1, #text, #text + 10 }
  for _, boundary in ipairs { 2048, 4096, 6144, 8192 } do
    if boundary < #text then
      for offset = -5, 5 do positions[#positions + 1] = boundary + offset end
    end
  end
  local seed = 12345
  for _ = 1, 30 do
    seed = (seed * 1664525 + 1013904223) % 4294967296
    positions[#positions + 1] = seed % math.max(#text, 1) + 1
  end
  for _, column in ipairs(positions) do
    test.equal(util.doc_utf8_to_utf16(doc, line, column), reference(text, column, true), "UTF-8 column " .. column)
    test.equal(util.doc_utf16_to_utf8(doc, line, column), reference(text, column, false), "UTF-16 column " .. column)
  end
end

test.describe("LSP position conversion", function()
  test.before_each(function(context)
    context.docs = {}
    context.files = {}
    context.len = utf8extra.len
  end)

  test.after_each(function(context)
    utf8extra.len = context.len
    for _, doc in ipairs(context.docs) do doc:on_close() end
    for _, filename in ipairs(context.files) do os.remove(filename) end
  end)

  local function make_doc(context, text)
    local doc = Doc()
    context.docs[#context.docs + 1] = doc
    doc:insert(1, 1, text)
    return doc
  end

  test.test("both directions preserve ASCII, Unicode and surrogate rounding", function(context)
    for _, text in ipairs { "", "ascii", accent .. cjk .. emoji,
      ("a"):rep(2046) .. emoji .. ("b"):rep(2045) .. accent .. cjk .. ("c"):rep(2300),
      (accent .. cjk .. emoji):rep(1200), ("a"):rep(9000) } do
      local doc = make_doc(context, text)
      check_line(doc, 1)
      test.equal(util.doc_utf8_to_utf16(doc, 2, 100), 1)
      test.equal(util.doc_utf16_to_utf8(doc, 2, 100), 1)
    end
  end)

  test.test("warm long-line queries do not rescan the full text", function(context)
    local doc = make_doc(context, ("prefix"):rep(1500) .. accent .. emoji .. "tail")
    util.doc_utf8_to_utf16(doc, 1, #doc.lines[1])
    local scanned = 0
    utf8extra.len = function(text, ...)
      scanned = scanned + #text
      return context.len(text, ...)
    end
    for column = 8000, 9000, 20 do
      util.doc_utf8_to_utf16(doc, 1, column)
      util.doc_utf16_to_utf8(doc, 1, column)
    end
    test.equal(scanned, 0)
  end)

  test.test("edits preserve indexed prefixes and rebuild only a bounded suffix", function(context)
    local doc = make_doc(context, ("a"):rep(100000) .. accent .. emoji)
    util.doc_utf8_to_utf16(doc, 1, #doc.lines[1])
    local scanned, largest = 0, 0
    utf8extra.len = function(text, ...)
      scanned, largest = scanned + #text, math.max(largest, #text)
      return context.len(text, ...)
    end
    for _ = 1, 10 do
      doc:insert(1, 99000, "x")
      util.doc_utf8_to_utf16(doc, 1, 99001)
      doc:remove(1, 99000, 1, 99001)
      util.doc_utf8_to_utf16(doc, 1, 99000)
    end
    test.ok(largest <= 2048, "conversion rescanned " .. largest .. " bytes")
    test.ok(scanned <= 2048 * 20)
    utf8extra.len = context.len
    check_line(doc, 1)
  end)

  test.test("splits, joins, undo and redo keep line indexes aligned", function(context)
    local doc = make_doc(context, ("a"):rep(5000) .. accent .. "\n"
      .. (cjk .. "b"):rep(1500) .. emoji .. "\n" .. ("c"):rep(6000))
    for line = 1, #doc.lines do check_line(doc, line) end
    doc:insert(1, 4000, emoji .. "\n" .. accent)
    for line = 1, #doc.lines do check_line(doc, line) end
    doc:remove(1, 3000, 3, 2000)
    for line = 1, #doc.lines do check_line(doc, line) end
    doc:undo()
    for line = 1, #doc.lines do check_line(doc, line) end
    doc:redo()
    for line = 1, #doc.lines do check_line(doc, line) end
  end)

  test.test("reset and replaced text cannot reuse stale checkpoints", function(context)
    local doc = make_doc(context, ("a"):rep(6000))
    check_line(doc, 1)
    doc.lines[1] = emoji:rep(1600) .. "\n"
    check_line(doc, 1)
    doc:reset()
    doc:insert(1, 1, (accent .. "a"):rep(2000))
    check_line(doc, 1)
  end)

  test.test("malformed long lines retain the original conversion behavior", function(context)
    local doc = make_doc(context, "")
    for _, text in ipairs {
      string.char(255) .. "\n",
      string.char(255) .. ("a"):rep(5000) .. "\n",
      "x" .. string.char(128):rep(5000) .. "\n",
      ("a"):rep(5000) .. string.char(255) .. "\n",
      ("a"):rep(5000) .. string.char(237, 160, 128) .. "\n"
    } do
      doc.lines = { text }
      for _, column in ipairs { 1, 2048, #text } do
        for _, to_utf16 in ipairs { false, true } do
          local converter = to_utf16 and util.doc_utf8_to_utf16 or util.doc_utf16_to_utf8
          local expected_ok, expected = pcall(reference, text, column, to_utf16)
          local ok, value = pcall(converter, doc, 1, column)
          test.equal(ok, expected_ok)
          if ok then test.equal(value, expected) end
        end
      end
    end
  end)

  test.test("loading new file contents clears previously built indexes", function(context)
    local filename = core.temp_filename("-lsp-position.txt")
    context.files[#context.files + 1] = filename
    local file = assert(io.open(filename, "wb"))
    file:write(("a"):rep(7000) .. accent .. "\n"); file:close()
    local doc = make_doc(context, "")
    doc:load(filename)
    check_line(doc, 1)
    file = assert(io.open(filename, "wb"))
    file:write(emoji:rep(2000) .. cjk .. "\n"); file:close()
    doc:load(filename)
    check_line(doc, 1)
  end)
end)
