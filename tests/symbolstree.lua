local test = require "core.test"
local common = require "core.common"
local config = require "core.config"
local style = require "core.style"
local Widget = require "widget"
local TreeList = require "widget.treelist"
local SelectBox = require "widget.selectbox"
local protocol = require "plugins.lsp.protocol"

local function get_root(context)
  return context.file:match("^(.*)" .. PATHSEP:gsub("%p", "%%%0") .. "tests" .. PATHSEP)
end

local function join_path(...)
  return table.concat({ ... }, PATHSEP)
end

local function load_symbolstree(context)
  local root = get_root(context)
  local names = { "plugins.lsp.util", "plugins.lsp.ui.symbolstree" }
  local previous = {}
  for _, name in ipairs(names) do
    previous[name] = { loaded = package.loaded[name], preload = package.preload[name] }
  end

  package.loaded["plugins.lsp.util"] = nil
  package.loaded["plugins.lsp.ui.symbolstree"] = nil

  package.preload["plugins.lsp.util"] = function()
    return dofile(join_path(root, "util.lua"))
  end

  package.preload["plugins.lsp.ui.symbolstree"] = function()
    return dofile(join_path(root, "ui", "symbolstree.lua"))
  end

  local ok, result = pcall(require, "plugins.lsp.ui.symbolstree")
  for _, name in ipairs(names) do
    package.loaded[name], package.preload[name] = previous[name].loaded, previous[name].preload
  end
  if not ok then error(result, 0) end
  return result
end

local function make_range(line)
  return {
    start = { line = line, character = 0 },
    ["end"] = { line = line, character = 1 }
  }
end

local function make_location(line)
  return {
    uri = "file:///tmp/manifest.json",
    range = make_range(line)
  }
end

local function make_results()
  return {
    {
      name = "MyClass",
      kind = 5,
      selectionRange = make_range(0),
      children = {
        {
          name = "field_one",
          kind = 8,
          selectionRange = make_range(1)
        },
        {
          name = "method_one",
          kind = 6,
          selectionRange = make_range(2)
        }
      }
    },
    {
      name = "standalone",
      kind = 12,
      selectionRange = make_range(3)
    }
  }
end

local function collect_visible_names(tree)
  local names = {}
  for item in tree:each_item() do
    table.insert(names, item.name)
  end
  return names
end

test.describe("SymbolsTree", function()
  test.before_each(function(context)
    context.order = config.plugins.lsp.symbols_order
    context.expand_all = config.plugins.lsp.symbolstree_expand_all
    config.plugins.lsp.symbols_order = "document"
    config.plugins.lsp.symbolstree_expand_all = false
  end)

  test.after_each(function(context)
    config.plugins.lsp.symbols_order = context.order
    config.plugins.lsp.symbolstree_expand_all = context.expand_all
  end)

  test.test("TreeList filters items while preserving matching ancestors", function()
    local tree = TreeList()
    tree.items = {
      {
        name = "parent",
        label = "parent",
        expanded = false,
        childs = {
          { name = "field", label = "field", data = { type = 8 } },
          { name = "method", label = "method", data = { type = 6 } }
        }
      },
      {
        name = "function",
        label = "function",
        data = { type = 12 }
      }
    }

    tree:filter(function(_, item)
      return item.data and item.data.type == 6
    end)

    test.same(collect_visible_names(tree), { "parent", "method" })
    test.ok(tree.items[1].expanded)
    test.not_ok(tree.items[2].visible)

    tree:filter()

    test.not_ok(tree.items[1].expanded)
    test.is_nil(tree.items[1].visible)
    test.is_nil(tree.items[1].childs[1].visible)
    test.is_nil(tree.items[1].childs[2].visible)
    test.is_nil(tree.items[2].visible)
  end)

  test.test("TreeList resolves clicked item inside offset parent coordinates", function()
    local parent = Widget()
    local tree = TreeList(parent)
    local clicked

    parent:set_position(80, 40)
    parent:set_size(240, 180)
    parent:show()

    tree:set_position(0, 20)
    tree:set_size(240, 160)
    tree.items = {
      {
        name = "parent",
        label = "parent",
        expanded = true,
        childs = {
          { name = "child", label = "child", data = { type = 6 } }
        }
      }
    }

    function tree:on_item_click(item)
      clicked = item
    end

    parent:update()

    local target
    local x, y
    for item, ix, iy, _, ih in tree:each_item() do
      if item.name == "child" then
        target = item
        x = ix + 5
        y = iy + math.floor(ih / 2)
        break
      end
    end

    test.not_nil(target)
    test.ok(tree:on_mouse_pressed("left", x, y, 1))
    test.equal(tree.selected_item, target)
    test.equal(clicked, target)
  end)

  test.test("nests flat symbol information after parents are created", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()

    tree:set_results({
      {
        name = "meta_colors",
        kind = 19,
        location = make_location(2),
        containerName = "addons"
      },
      {
        name = "addons",
        kind = 18,
        location = make_location(0)
      },
      {
        name = "remotes",
        kind = 18,
        location = make_location(20)
      }
    })

    test.equal(tree.tree.items[1].name, "addons")
    test.equal(tree.tree.items[2].name, "remotes")
    test.equal(#tree.tree.items, 2)
    test.not_nil(tree.tree.items[1].childs)
    test.equal(tree.tree.items[1].childs[1].name, "meta_colors")
  end)

  test.test("does not nest flat symbols under ambiguous containers", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()

    tree:set_results({
      {
        name = "child",
        kind = 20,
        location = make_location(4),
        containerName = "dependencies"
      },
      {
        name = "dependencies",
        kind = 19,
        location = make_location(1)
      },
      {
        name = "dependencies",
        kind = 19,
        location = make_location(8)
      }
    })

    test.equal(#tree.tree.items, 3)
    test.equal(tree.tree.items[1].name, "dependencies")
    test.equal(tree.tree.items[2].name, "child")
    test.is_nil(tree.tree.items[2].childs)
    test.is_nil(tree.tree.items[3].childs)
  end)

  test.test("populates the kind select box from document symbols", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()

    tree:set_results(make_results())

    test.equal(tree.selectbox.list:get_row_text(1), "- Types -")
    test.equal(tree.selectbox.list:get_row_text(2), "All")
    test.equal(tree.selectbox.list:get_row_text(3), "Class")
    test.equal(tree.selectbox.list:get_row_text(4), "Field")
    test.equal(tree.selectbox.list:get_row_text(5), "Function")
    test.equal(tree.selectbox.list:get_row_text(6), "Method")
  end)

  local invalid_kinds = {
    { name = "zero", value = 0 },
    { name = "negative one", value = -1 },
    { name = "negative number", value = -100 },
    { name = "above the upper bound", value = 27 },
    { name = "large number", value = 999 },
    { name = "missing" },
    { name = "string", value = "12" },
    { name = "fractional number", value = 12.5 },
    { name = "boolean", value = false },
    { name = "object", value = {} }
  }

  for _, invalid in ipairs(invalid_kinds) do
    test.test("preserves symbols with " .. invalid.name .. " kinds", function(context)
      local SymbolsTree = load_symbolstree(context)
      local tree = SymbolsTree()
      local result = {
        name = "original_name",
        kind = invalid.value,
        selectionRange = make_range(0),
        children = {
          { name = "valid_child", kind = 8, selectionRange = make_range(1) }
        }
      }

      tree:set_results({ result })

      test.equal(#tree.tree.items, 1)
      local item = tree.tree.items[1]
      test.equal(item.name, "original_name")
      test.equal(item.label, "original_name")
      test.equal(item.tooltip, "Unknown")
      test.equal(item.icon, utf8extra.char(0xF128))
      test.equal(item.data.type, -1)
      test.equal(item.data.range, result.selectionRange)
      test.equal(item.childs[1].name, "valid_child")
      test.equal(item.childs[1].data.type, 8)
      test.ok(tree.symbols_loaded)
      test.equal(result.kind, invalid.value)
      test.equal(result.children[1].kind, 8)

      local icon, font, color = tree.tree:get_item_icon(item, false, false)
      test.equal(icon, item.icon)
      test.equal(font, tree.tree.icon_font)
      test.same(color, style.text)
      local _, _, active = tree.tree:get_item_icon(item, true, false)
      local _, _, hovered = tree.tree:get_item_icon(item, false, true)
      test.same(active, common.lighten_color(style.text, 40))
      test.same(hovered, common.lighten_color(style.text, 40))
      local _, _, raw_color = tree.tree:get_item_icon({
        icon = item.icon, data = { type = invalid.value }
      }, false, false)
      test.same(raw_color, style.text)
    end)
  end

  test.test("keeps all supported symbol kinds unchanged", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()
    local results = {}
    for kind = 1, 26 do
      results[kind] = {
        name = "symbol_" .. kind, kind = kind, selectionRange = make_range(kind)
      }
    end

    tree:set_results(results)

    test.equal(#tree.tree.items, 26)
    for kind, item in ipairs(tree.tree.items) do
      test.equal(item.data.type, kind)
      test.equal(item.tooltip, protocol.SymbolKindString[kind])
      test.ok(item.icon ~= utf8extra.char(0xF128))
      tree.tree:get_item_icon(item, false, false)
    end
    test.is_nil(tree.kinds.Unknown)
  end)

  test.test("groups unknown kinds separately from All", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()
    local results = make_results()
    results[1].kind = 0
    results[#results + 1] = {
      name = "another_unknown", kind = 999, selectionRange = make_range(4)
    }

    tree:set_results(results)

    test.equal(tree.kinds.Unknown, -1)
    test.equal(tree.selectbox.list:get_row_data(2), 0)
    test.equal(#tree.selectbox.list.rows, 6)
    test.equal(tree.selectbox.list:get_row_text(6), "Unknown")
    test.equal(tree.selectbox.list:get_row_data(6), -1)
    tree.tree.items[1].expanded = true
    tree:set_filter(-1)
    test.same(collect_visible_names(tree.tree), { "MyClass", "another_unknown" })
    test.equal(tree.selectbox:get_selected_data(), -1)

    tree:set_filter(8)
    test.same(collect_visible_names(tree.tree), { "MyClass", "field_one" })
    tree:set_filter(0)
    test.same(collect_visible_names(tree.tree), {
      "MyClass", "field_one", "method_one", "standalone", "another_unknown"
    })
    test.equal(tree.selectbox:get_selected_data(), 0)
  end)

  test.test("preserves known ancestors when filtering unknown children", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()
    local results = make_results()
    results[1].children[1].kind = -100

    tree:set_results(results)
    tree:set_filter(-1)

    test.same(collect_visible_names(tree.tree), { "MyClass", "field_one" })
    test.equal(tree.tree.items[1].data.type, 5)
    tree:set_name_filter("field")
    test.same(collect_visible_names(tree.tree), { "MyClass", "field_one" })
    test.equal(results[1].children[1].kind, -100)
  end)

  test.test("preserves flat unknown symbols and their navigation data", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()
    local location = make_location(4)

    tree:set_results({
      { name = "child", kind = 27, location = location, containerName = "parent" },
      { name = "parent", kind = 0, location = make_location(1) }
    })

    test.equal(#tree.tree.items, 1)
    local parent = tree.tree.items[1]
    test.equal(parent.name, "parent")
    test.equal(parent.childs[1].name, "child")
    test.equal(parent.childs[1].data.range, location.range)
    test.equal(parent.childs[1].data.uri, location.uri)
    local selected
    tree.goto_symbol = function(_, item) selected = item end
    tree.tree:on_item_click(parent.childs[1], "left", 0, 0, 1)
    test.equal(selected, parent.childs[1])
  end)

  test.test("resets the Unknown filter when unknown symbols disappear", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()

    tree:set_results({ { name = "unknown", kind = 0, selectionRange = make_range(0) } })
    tree:set_filter(-1)
    test.equal(tree.filter_kind, -1)
    test.equal(tree.selectbox:get_selected_data(), -1)
    tree:set_results(make_results())

    test.equal(tree.filter_kind, 0)
    test.equal(tree.selectbox:get_selected_data(), 0)
    test.is_nil(tree.kinds.Unknown)
    test.same(collect_visible_names(tree.tree), {
      "MyClass", "field_one", "method_one", "standalone"
    })
  end)

  test.test("filters tree items by symbol kind while preserving parents", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()
    local original_root

    tree:set_results(make_results())
    original_root = tree.tree.items[1]
    tree:set_filter(6)

    test.equal(tree.tree.items[1], original_root)
    test.same(collect_visible_names(tree.tree), { "MyClass", "method_one" })
    test.equal(tree.selectbox:get_selected_data(), 6)
  end)

  test.test("filters tree items by name and combines it with kind filtering", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()

    tree:set_results(make_results())
    tree:set_name_filter("field")

    test.same(collect_visible_names(tree.tree), { "MyClass", "field_one" })

    tree:set_filter(6)
    test.same(collect_visible_names(tree.tree), {})

    tree:set_name_filter("method")
    test.same(collect_visible_names(tree.tree), { "MyClass", "method_one" })
    test.equal(tree.selectbox:get_selected_data(), 6)
  end)

  test.test("positions the textbox above the selectbox", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()

    tree:set_size(300, 240)
    tree:update()

    test.equal(tree.textbox.placeholder, "Filter symbols or kinds")
    test.near(
      tree.selectbox.position.y,
      tree:get_height() - tree.selectbox:get_height(),
      2.1
    )
    test.near(
      tree.textbox.position.y,
      tree.selectbox.position.y - tree.textbox:get_height(),
      2.1
    )
    test.equal(tree.tree:get_height(), 240 - tree.textbox:get_height() - tree.selectbox:get_height())
  end)

  test.test("SelectBox primes popup update state on first open", function()
    local parent = Widget()
    local selectbox = SelectBox(parent, "Types")

    parent:set_position(20, 20)
    parent:set_size(260, 120)
    parent:show()

    selectbox:set_position(0, 0)
    selectbox:add_option("All", 0)
    selectbox:add_option("Function", 12)
    parent:update()

    test.not_ok(selectbox.list_container.updated)
    selectbox:on_click("left", selectbox.position.x + 5, selectbox.position.y + 5)
    test.ok(selectbox.list_container.updated)
    test.ok(selectbox.list.updated)
  end)

  test.test("SelectBox refreshes popup rows when reopened after scroll", function()
    local parent = Widget()
    local selectbox = SelectBox(parent, "Types")

    parent:set_position(20, 20)
    parent:set_size(260, 120)
    parent:show()

    selectbox:set_position(0, 0)
    for i = 1, 12 do
      selectbox:add_option("Item " .. i, i)
    end
    parent:update()

    selectbox:on_click("left", selectbox.position.x + 5, selectbox.position.y + 5)
    selectbox.list.scroll.y = 60
    selectbox.list.scroll.to.y = 60
    selectbox.list:set_visible_rows()
    selectbox.list_container:hide()

    selectbox:on_click("left", selectbox.position.x + 5, selectbox.position.y + 5)

    test.ok(selectbox.list_container.visible)
    test.ok(#selectbox.list.visible_rows > 0)
  end)

  test.test("SelectBox opens below when there is space available", function()
    local parent = Widget()
    local selectbox = SelectBox(parent, "Types")

    parent:set_position(20, 20)
    parent:set_size(260, 120)
    parent:show()

    selectbox:set_position(0, 0)
    selectbox:add_option("All", 0)
    selectbox:add_option("Function", 12)
    parent:update()

    selectbox:update_size_position()
    selectbox:reposition_container()

    test.not_ok(selectbox.popup_opens_above)
    test.near(
      selectbox.list_container.position.y,
      selectbox.position.y + selectbox:get_height(),
      1.1
    )
  end)

  test.test("TreeList clears tooltip state when leaving for sibling widget", function()
    local parent = Widget()
    local tree = TreeList(parent)
    local sibling = Widget(parent)

    parent:set_position(0, 0)
    parent:set_size(300, 200)
    parent:show()

    tree:set_position(0, 0)
    tree:set_size(300, 140)
    tree.items = {
      {
        name = "item",
        label = "item",
        tooltip = "Function"
      }
    }

    sibling:set_position(0, 150)
    sibling:set_size(300, 40)

    parent:update()
    tree.hovered_item = tree.items[1]
    tree.tooltip.x, tree.tooltip.y = 10, 10
    tree.tooltip.alpha = 255

    test.not_nil(tree.hovered_item)
    test.not_nil(tree.tooltip.x)

    tree:on_mouse_leave(10, 160, 0, 0)

    test.is_nil(tree.hovered_item)
    test.is_nil(tree.tooltip.x)
    test.equal(tree.tooltip.alpha, 0)
  end)

  test.test("forwards mouse presses to the embedded tree", function(context)
    local SymbolsTree = load_symbolstree(context)
    local tree = SymbolsTree()
    local calls = {}

    tree:set_size(300, 240)
    tree:update()

    tree.tree.on_mouse_pressed = function(_, button, x, y, clicks)
      table.insert(calls, {
        button = button,
        x = x,
        y = y,
        clicks = clicks
      })
      return true
    end

    local x = tree.tree.position.x + 5
    local y = tree.tree.position.y + 5

    test.ok(tree:on_mouse_pressed("left", x, y, 1))
    test.equal(#calls, 1)
    test.equal(calls[1].button, "left")
  end)
end)
