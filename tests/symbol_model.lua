local test = require "core.test"
local symbols = require "plugins.lsp.symbols"
local json = require "plugins.lsp.json"

local function symbol(name, line, children, kind)
  local range = { start = { line = line, character = 0 }, ["end"] = { line = line, character = 1 } }
  return { name = name, kind = kind or 12, range = range, selectionRange = range, children = children }
end

local function names(items, filtered)
  local result = {}
  for _, item in ipairs(symbols.flatten(items, filtered)) do result[#result + 1] = item.path end
  return result
end

test.describe("Shared document symbols", function()
  test.test("document ordering uses source positions at every depth", function()
    local items = symbols.build({
      symbol("zeta", 20), symbol("parent", 1, { symbol("late", 8), symbol("early", 2) }),
      symbol("middle", 10)
    })
    symbols.order(items, "document")
    test.same(names(items), { "parent", "parent/early", "parent/late", "middle", "zeta" })
  end)

  test.test("name ordering sorts siblings without separating their children", function()
    local items = symbols.build({
      symbol("zeta", 0), symbol("Beta", 1, { symbol("z", 2), symbol("A", 3) }), symbol("alpha", 4)
    })
    symbols.order(items, "name")
    test.same(names(items), { "alpha", "Beta", "Beta/A", "Beta/z", "zeta" })
  end)

  test.test("position and response order break identical-name ties", function()
    local first, second, third = symbol("same", 2), symbol("same", 1), symbol("same", 1)
    local items = symbols.build({ first, second, third })
    for _, mode in ipairs({ "document", "name", "fuzzy" }) do
      symbols.order(items, mode, "same")
      test.equal(items[1].source, second)
      test.equal(items[2].source, third)
      test.equal(items[3].source, first)
    end
  end)

  test.test("fuzzy mode starts in document order", function()
    local items = symbols.build({ symbol("alpha", 9), symbol("zeta", 0) })
    symbols.order(items, "fuzzy", "")
    test.same(names(items), { "zeta", "alpha" })
  end)

  test.test("fuzzy ordering scores complete branches and retains ancestors", function()
    local items = symbols.build({
      symbol("first", 0, { symbol("n_e_e_d_l_e", 1) }),
      symbol("second", 2, { symbol("needle", 3) }), symbol("irrelevant", 4)
    })
    symbols.order(items, "fuzzy", "needle")
    local flat = symbols.flatten(items, true)
    test.equal(#flat, 4)
    test.ok(items[1].score >= items[2].score)
    test.equal(items[1].score, items[1].childs[1].score)
    test.not_ok(items[1].matched)
    test.equal(flat[1], items[1])
    test.equal(flat[2], items[1].childs[1])
    test.equal(items[3].score, nil)
  end)

  test.test("filtering does not change document or name ordering", function()
    local items = symbols.build({ symbol("zzmatch", 1), symbol("match", 8) })
    symbols.order(items, "document", "match")
    test.same(names(items, true), { "zzmatch", "match" })
    symbols.order(items, "name", "match")
    test.same(names(items, true), { "match", "zzmatch" })
  end)

  test.test("qualified paths and kinds remain searchable", function()
    local items = symbols.build({ symbol("Container", 0, { symbol("entry", 1, nil, 8) }, 5) })
    symbols.order(items, "document", "Container/entry")
    test.same(names(items, true), { "Container", "Container/entry" })
    symbols.order(items, "document", "Field")
    test.same(names(items, true), { "Container", "Container/entry" })
  end)

  test.test("kind filtering retains a nonmatching ancestor", function()
    local items = symbols.build({ symbol("parent", 0, { symbol("entry", 1, nil, 8) }, 5) })
    symbols.order(items, "document", "", 8)
    test.not_ok(items[1].matched)
    test.same(names(items, true), { "parent", "parent/entry" })
    symbols.order(items, "document", "", 6)
    test.same(names(items, true), {})
  end)

  test.test("duplicate names retain distinct navigation locations", function()
    local items = symbols.build({ symbol("overload", 10), symbol("overload", 2) })
    symbols.order(items, "document")
    local flat = symbols.flatten(items)
    test.equal(#flat, 2)
    test.equal(flat[1].data.range.start.line, 2)
    test.equal(flat[2].data.range.start.line, 10)
  end)

  test.test("flat symbols share the same grouping and ordering", function()
    local child, parent = symbol("child", 4), symbol("parent", 0)
    child.location = { uri = "file:///tmp/example.lua", range = child.range }
    parent.location = { uri = "file:///tmp/example.lua", range = parent.range }
    child.range, child.selectionRange, parent.range, parent.selectionRange = nil, nil, nil, nil
    child.containerName = "parent"
    local items = symbols.build({ child, parent })
    symbols.order(items, "document")
    test.same(names(items), { "parent", "parent/child" })
    test.equal(items[1].childs[1].data.uri, child.location.uri)
  end)

  test.test("ambiguous containers and cyclic names do not lose symbols", function()
    local a, b = symbol("a", 0), symbol("b", 1)
    a.containerName, b.containerName = "b", "a"
    test.equal(#symbols.flatten(symbols.build({ a, b })), 2)
    local child = symbol("child", 0)
    child.containerName = "parent"
    local items = symbols.build({ child, symbol("parent", 1), symbol("parent", 2) })
    test.equal(#items, 3)
  end)

  test.test("unknown kinds keep children and never mutate protocol data", function()
    local raw = { symbol("unknown", 0, { symbol("nested", 1) }, 0), symbol("last", 2) }
    local before = json.encode(raw)
    local items = symbols.build(raw)
    for _, mode in ipairs({ "document", "name", "fuzzy" }) do symbols.order(items, mode, "nested") end
    test.equal(json.encode(raw), before)
    local flat = symbols.flatten(items, true)
    test.equal(flat[1].tooltip, "Unknown")
    test.equal(flat[1].data.type, -1)
    test.equal(flat[1].icon, utf8extra.char(0xF128))
    test.equal(flat[2].name, "nested")
  end)
end)
