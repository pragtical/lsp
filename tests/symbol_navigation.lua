local test = require "core.test"
local core = require "core"
local config = require "core.config"
local command = require "core.command"
local keymap = require "core.keymap"
local Doc = require "core.doc"
local RootView = require "core.rootview"
local CommandView = require "core.commandview"
local StatusView = require "core.statusview"
local autocomplete = require "plugins.autocomplete"
local lsp = require "plugins.lsp"
local SymbolsTree = require "plugins.lsp.ui.symbolstree"
local symbols = require "plugins.lsp.symbols"
local protocol = require "plugins.lsp.protocol"

local function symbol(name, line, children, kind)
  local range = { start = { line = line, character = 0 }, ["end"] = { line = line, character = 1 } }
  return { name = name, kind = kind or 12, range = range, selectionRange = range, children = children }
end

local function results()
  return { symbol("zeta", 20), symbol("Parent", 0, {
    symbol("late", 5, { symbol("deep", 6) }), symbol("early", 2, nil, 8)
  }, 5), symbol("middle", 10, nil, 0) }
end

local function press(key, shift)
  local previous = keymap.modkeys.shift
  keymap.modkeys.shift = shift or false
  local handled = keymap.on_key_pressed(key)
  keymap.modkeys.shift = previous
  return handled
end

local function tasks(context)
  for _ = 1, 10 do
    local running = false
    for _, task in ipairs(context.tasks) do
      if coroutine.status(task) ~= "dead" then
        local ok, err = coroutine.resume(task)
        assert(ok, err)
        running = true
      end
    end
    if not running then return end
  end
  error("symbol tasks did not settle")
end

local function respond(context, index, data)
  context.requests[index or #context.requests].callback(context.server, { result = data or context.results })
end

local function visible(tree)
  local names = {}
  for item in tree:each_item() do names[#names + 1] = item.name end
  return names
end

local function show_floating(context)
  context.tree:set_visibility("floating")
  local alt = keymap.modkeys.alt
  keymap.modkeys.alt = true
  local ok, handled = pcall(press, "s")
  keymap.modkeys.alt = alt
  assert(ok, handled)
  test.ok(handled)
  context.root:update()
  return context.tree
end

local function click(root, x, y)
  root:on_mouse_moved(x, y, 0, 0)
  root:on_mouse_pressed("left", x, y, 1)
  root:on_mouse_released("left", x, y)
end

local function switch_document(context, doc)
  core.set_active_view(context.root:open_doc(doc))
  context.tree:update_symbols()
end

local function other_document(context, cached)
  local doc = Doc()
  doc.filename, doc.abs_filename = "/tmp/other.lua", "/tmp/other.lua"
  doc.lsp_open, doc.lsp_symbols = true, cached
  core.docs[#core.docs + 1] = doc
  return doc
end

local function select_deep(context)
  context.tree:focus()
  context.tree.textbox:set_text("deep")
  context.tree:set_name_filter("deep")
  context.tree:set_filter(12)
  context.tree:select_symbol(0)
  context.tree:select_symbol(1)
  context.tree:select_symbol(1)
  test.equal(context.tree.tree.selected_item.name, "deep")
  return context.tree.tree.selected_item.source
end

test.describe("Document symbol tree integration", function()
  test.before_each(function(context)
    context.saved = {
      root = core.root_view, active = core.active_view, last = core.last_active_view,
      next = core.next_active_view, docs = core.docs, picker = core.command_view,
      tree = lsp.symbols_tree, servers = lsp.servers, running = lsp.servers_running,
      order = config.plugins.lsp.symbols_order, expand = config.plugins.lsp.symbolstree_expand_all,
      visibility = config.plugins.lsp.symbolstree_visibility,
      transitions = config.transitions,
      thread = core.add_thread, cwd = system.getcwd(),
      clip = core.clip_rect_stack,
      window = { system.get_window_size(core.window) }
    }
    autocomplete.close()
    lsp.servers, lsp.servers_running = {}, {}
    config.plugins.lsp.symbols_order = "document"
    config.plugins.lsp.symbolstree_expand_all = false
    config.plugins.lsp.symbolstree_visibility = "show"
    config.transitions = false
    system.set_window_size(core.window, 900, 600, 0, 0)
    context.tasks, context.requests = {}, {}
    core.add_thread = function(fn)
      local task = coroutine.create(fn)
      context.tasks[#context.tasks + 1] = task
      return task
    end
    context.root = RootView()
    core.root_view = context.root
    context.root.size.x, context.root.size.y = 900, 600
    context.root.root_node.is_primary_node = true
    context.doc = Doc()
    context.doc:insert(1, 1, ("symbol source\n"):rep(80))
    context.doc.filename, context.doc.abs_filename = "/tmp/lsp-symbol-navigation.lua", "/tmp/lsp-symbol-navigation.lua"
    context.doc.lsp_open = true
    context.results = results()
    context.doc.lsp_symbols = context.results
    core.docs = { context.doc }
    context.view = context.root:open_doc(context.doc)
    context.tree = SymbolsTree()
    context.tree:set_size(260, 600)
    lsp.symbols_tree = context.tree
    context.root.root_node:split("right", context.tree, { x = true }, true)
    context.picker = CommandView()
    core.command_view = context.picker
    context.root.root_node:get_node_for_view(context.view):split("down", context.picker, { y = true })
    core.set_active_view(context.view)
    context.root:update()
    context.root:update()
    context.server = {
      name = "symbols-test",
      initialized = true,
      capabilities = {
        documentSymbolProvider = true,
        textDocumentSync = { change = protocol.TextDocumentSyncKind.None }
      },
      push_request = function(_, method, request)
        test.equal(method, "textDocument/documentSymbol")
        context.requests[#context.requests + 1] = request
        return true
      end
    }
    lsp.servers = { symbols_test = { file_patterns = { "%.lua$" } } }
    lsp.servers_running = { symbols_test = context.server }
  end)

  test.after_each(function(context)
    context.picker:exit(false)
    context.tree:destroy()
    local saved = context.saved
    core.add_thread = saved.thread
    core.root_view, core.active_view = saved.root, saved.active
    core.last_active_view, core.next_active_view, core.docs = saved.last, saved.next, saved.docs
    core.command_view, lsp.symbols_tree = saved.picker, saved.tree
    core.clip_rect_stack = saved.clip
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    config.plugins.lsp.symbols_order = saved.order
    config.plugins.lsp.symbolstree_expand_all = saved.expand
    config.plugins.lsp.symbolstree_visibility = saved.visibility
    config.transitions = saved.transitions
    system.set_window_size(core.window, table.unpack(saved.window))
    system.chdir(saved.cwd)
  end)

  test.test("focus command shows the panel and selects a symbol", function(context)
    context.tree:hide()
    test.ok(command.perform("lsp:focus-symbols-tree"))
    test.ok(context.tree:is_visible())
    test.equal(core.active_view, context.tree)
    test.equal(context.tree.tree.selected_item.name, "Parent")
    test.equal(context.tree.current_doc, context.doc)
  end)

  test.test("Ctrl+Alt+Shift+backslash focuses the tree and Escape returns", function(context)
    local ctrl, alt = keymap.modkeys.ctrl, keymap.modkeys.alt
    keymap.modkeys.ctrl, keymap.modkeys.alt = true, true
    local ok, handled = pcall(press, "\\", true)
    keymap.modkeys.ctrl, keymap.modkeys.alt = ctrl, alt
    assert(ok, handled)
    test.ok(handled)
    test.equal(core.active_view, context.tree)
    press("escape")
    test.equal(core.active_view, context.view)
  end)

  test.test("Tab cycles all controls and Shift+Tab reverses them", function(context)
    context.tree:focus()
    test.ok(press("tab"))
    test.equal(core.active_view, context.tree.textbox.textview)
    context.tree.textbox:set_text("early")
    test.ok(press("tab"))
    test.equal(core.active_view, context.tree.selectbox)
    test.ok(press("tab"))
    test.equal(core.active_view, context.tree)
    test.equal(context.tree.textbox:get_text(), "early")
    test.equal(context.tree.tree.selected_item.name, "early")
    press("tab", true)
    test.equal(core.active_view, context.tree.selectbox)
    press("tab", true)
    test.equal(core.active_view, context.tree.textbox.textview)
    press("tab", true)
    test.equal(core.active_view, context.tree)
  end)

  test.test("editor Tab is not intercepted by panel commands", function(context)
    test.not_ok(command.is_valid("lsp-symbols-tree:focus-next-control"))
    context.doc:set_selection(1, 1)
    local previous = context.doc.lines[1]
    press("tab")
    test.ok(context.doc.lines[1] ~= previous)
    test.equal(core.active_view, context.view)
  end)

  for control = 1, 3 do
    test.test("Escape returns to the source document from control " .. control, function(context)
      context.doc:set_selection(12, 3)
      context.tree:focus()
      context.tree.textbox:set_text("early")
      context.tree:set_filter(8)
      context.tree:focus_control(control)
      test.ok(command.is_valid("lsp-symbols-tree:unfocus"))
      test.ok(press("escape"))
      test.equal(core.active_view, context.view)
      test.equal(select(1, context.doc:get_selection()), 12)
      test.equal(select(2, context.doc:get_selection()), 3)
      test.equal(context.tree.filter_text, "early")
      test.equal(context.tree.filter_kind, 8)
      test.ok(context.tree:is_visible())
      test.not_ok(command.is_valid("lsp-symbols-tree:unfocus"))
    end)
  end

  test.test("dropdown opens, highlights options, and commits with Enter", function(context)
    context.tree:focus()
    context.tree:focus_control(3)
    press("space")
    test.ok(context.tree.selectbox.list_container.visible)
    local initial_kind = context.tree.filter_kind
    press("down")
    local row = context.tree.selectbox.list:get_selected()
    test.ok(row > 1)
    test.equal(context.tree.filter_kind, initial_kind)
    local expected = context.tree.selectbox.list:get_row_data(row)
    press("return")
    test.equal(context.tree.filter_kind, expected)
    test.equal(core.active_view, context.tree.selectbox)
  end)

  test.test("Escape cancels kind highlighting without changing the filter", function(context)
    context.tree:focus()
    context.tree:focus_control(3)
    press("return")
    press("down")
    press("escape")
    test.not_ok(context.tree.selectbox.list_container.visible)
    test.equal(context.tree.filter_kind, 0)
    test.equal(core.active_view, context.tree.selectbox)
    press("escape")
    test.equal(core.active_view, context.view)
  end)

  test.test("Tab closes a dropdown without applying the highlighted option", function(context)
    context.tree:focus()
    context.tree:focus_control(3)
    press("space")
    press("down")
    press("tab")
    test.equal(core.active_view, context.tree)
    test.equal(context.tree.filter_kind, 0)
    test.not_ok(context.tree.selectbox.list_container.visible)
  end)

  test.test("keyboard selection scrolls long symbol lists into view", function(context)
    local items = {}
    for index = 1, 50 do items[index] = symbol("symbol_" .. index, index) end
    context.tree:focus()
    context.tree:set_results(items)
    context.tree.tree.size.y = 120
    for _ = 1, 40 do press("down") end
    test.equal(context.tree.tree.selected_item.name, "symbol_41")
    test.ok(context.tree.tree.scroll.to.y > 0)
  end)

  test.test("Enter navigates to the selected symbol and returns editor focus", function(context)
    context.tree:focus()
    press("down")
    test.equal(context.tree.tree.selected_item.name, "middle")
    test.equal(context.doc:get_selection(), 11)
    test.ok(context.doc:has_selection())
    test.equal(core.active_view, context.tree)
    press("return")
    test.equal(core.active_view, context.view)
    test.not_ok(context.doc:has_selection())
    local line, col = context.doc:get_selection()
    test.equal(line, 11)
    test.equal(col, 1)
  end)

  test.test("recursive expansion is optional and manual collapsing still works", function(context)
    context.tree:focus()
    test.not_ok(context.tree.tree.items[1].expanded)
    config.plugins.lsp.symbolstree_expand_all = true
    context.tree:refresh_settings()
    for _, item in ipairs(symbols.flatten(context.tree.tree.items)) do
      if item.childs then test.ok(item.expanded) end
    end
    context.tree.tree.selected_item = context.tree.tree.items[1]
    press("left")
    test.not_ok(context.tree.tree.items[1].expanded)
    context.tree:refresh_settings()
    test.ok(context.tree.tree.items[1].expanded)
  end)

  test.test("configuration refresh keeps text, kind, selection and textbox focus", function(context)
    context.tree:focus()
    context.tree:focus_control(2)
    context.tree.textbox:set_text("early")
    context.tree:set_filter(8)
    local selected = context.tree.tree.selected_item.source
    test.equal(selected.name, "early")
    config.plugins.lsp.symbols_order = "name"
    context.tree:refresh_settings()
    test.equal(core.active_view, context.tree.textbox.textview)
    test.equal(context.tree.filter_text, "early")
    test.equal(context.tree.filter_kind, 8)
    test.equal(context.tree.tree.selected_item.source, selected)
  end)

  test.test("cached documents restore their own selection and filters", function(context)
    local selected = select_deep(context)
    local other = other_document(context, { symbol("other", 0, nil, 13) })
    switch_document(context, other)
    test.equal(context.doc.lsp_symbols_state.selected, selected)
    test.equal(context.doc.lsp_symbols_state.filter_text, "deep")
    test.equal(context.doc.lsp_symbols_state.filter_kind, 12)
    test.equal(context.tree.filter_text, "")
    test.equal(context.tree.textbox:get_text(), "")
    test.equal(context.tree.filter_kind, 0)
    test.is_nil(context.tree.tree.selected_item)
    context.tree.textbox:set_text("other")
    context.tree:set_name_filter("other")
    context.tree:set_filter(13)
    context.tree:select_symbol(0)
    switch_document(context, context.doc)
    test.equal(context.tree.filter_text, "deep")
    test.equal(context.tree.textbox:get_text(), "deep")
    test.equal(context.tree.filter_kind, 12)
    test.equal(context.tree.selectbox:get_selected_data(), 12)
    test.equal(context.tree.tree.selected_item.source, selected)
    test.same(visible(context.tree.tree), { "Parent", "late", "deep" })
    switch_document(context, other)
    test.equal(context.tree.filter_text, "other")
    test.equal(context.tree.textbox:get_text(), "other")
    test.equal(context.tree.filter_kind, 13)
    test.equal(context.tree.tree.selected_item.source, other.lsp_symbols[1])
    test.equal(#context.requests, 0)
  end)

  test.test("restored unfiltered selections expand their ancestors", function(context)
    local selected = select_deep(context)
    context.tree.textbox:set_text("")
    context.tree:set_name_filter("")
    context.tree:set_filter(0)
    local other = other_document(context, { symbol("other", 0) })
    switch_document(context, other)
    switch_document(context, context.doc)
    test.equal(context.tree.tree.selected_item.source, selected)
    test.ok(context.tree.tree.items[1].expanded)
    test.ok(context.tree.tree.items[1].childs[2].expanded)
    test.same(visible(context.tree.tree), { "Parent", "early", "late", "deep", "middle", "zeta" })
  end)

  test.test("cached selection restoration scrolls instantly", function(context)
    local cached = {}
    for index = 1, 50 do cached[index] = symbol("symbol_" .. index, index) end
    context.doc.lsp_symbols = cached
    context.tree:set_results(cached)
    context.tree:focus()
    context.tree.tree.size.y = 120
    for _ = 1, 40 do context.tree:select_symbol(1) end
    local selected = context.tree.tree.selected_item.source
    local other = other_document(context, { symbol("other", 0) })
    switch_document(context, other)
    context.tree.tree.scroll.y, context.tree.tree.scroll.to.y = 0, 0
    switch_document(context, context.doc)
    test.equal(context.tree.tree.selected_item.source, selected)
    test.ok(context.tree.tree.scroll.to.y > 0)
    test.equal(context.tree.tree.scroll.y, context.tree.tree.scroll.to.y)
  end)

  test.test("restoration cancels the previous document's unfinished scroll", function(context)
    context.tree:focus()
    local selected = context.tree.tree.selected_item.source
    local cached = {}
    for index = 1, 50 do cached[index] = symbol("symbol_" .. index, index) end
    switch_document(context, other_document(context, cached))
    context.tree.tree.size.y = 120
    for _ = 1, 40 do context.tree:select_symbol(1) end
    test.ok(context.tree.tree.scroll.to.y > context.tree.tree.scroll.y)
    switch_document(context, context.doc)
    test.equal(context.tree.tree.selected_item.source, selected)
    test.equal(context.tree.tree.scroll.y, context.tree.tree.scroll.to.y)
    test.equal(context.tree.tree.scroll.y, 0)
  end)

  for _, case in ipairs({
    { name = "short cached list", results = { symbol("other", 0) } },
    { name = "empty cached list", results = {} },
    { name = "loading placeholder" }
  }) do
    test.test("switching from a scrolled list to a " .. case.name .. " never animates", function(context)
      config.transitions = true
      local cached = {}
      for index = 1, 50 do cached[index] = symbol("symbol_" .. index, index) end
      context.doc.lsp_symbols = cached
      context.tree:set_results(cached)
      context.tree:focus()
      for _ = 1, 40 do context.tree:select_symbol(1) end
      local scroll = context.tree.tree.scroll
      scroll.y = scroll.to.y
      test.ok(scroll.y > 0)
      switch_document(context, other_document(context, case.results))
      test.is_nil(context.tree.tree.selected_item)
      test.equal(scroll.y, 0)
      test.equal(scroll.to.y, 0)
      for _ = 1, 3 do
        context.root:update()
        test.equal(scroll.y, 0)
        test.equal(scroll.to.y, 0)
      end
    end)
  end

  test.test("uncached documents do not inherit another document's filters", function(context)
    select_deep(context)
    local other = other_document(context)
    switch_document(context, other)
    test.equal(context.tree.filter_text, "")
    test.equal(context.tree.textbox:get_text(), "")
    test.equal(context.tree.filter_kind, 0)
    test.is_nil(context.tree.tree.selected_item)
    tasks(context)
    respond(context, nil, { symbol("other", 0, nil, 13) })
    test.same(visible(context.tree.tree), { "other" })
    switch_document(context, context.doc)
    test.equal(context.tree.filter_text, "deep")
    test.equal(context.tree.tree.selected_item.name, "deep")
  end)

  test.test("pending requests retain saved selection when switching repeatedly", function(context)
    local selected = select_deep(context)
    local other = other_document(context, { symbol("other", 0) })
    switch_document(context, other)
    context.doc.lsp_symbols = nil
    switch_document(context, context.doc)
    tasks(context)
    test.equal(context.tree.filter_text, "deep")
    test.equal(context.tree.filter_kind, 12)
    test.is_nil(context.tree.tree.selected_item)
    switch_document(context, other)
    switch_document(context, context.doc)
    test.equal(context.doc.lsp_symbols_state.selected, selected)
    respond(context)
    test.equal(context.tree.tree.selected_item.source, selected)
    test.equal(context.tree.filter_text, "deep")
    test.equal(context.tree.filter_kind, 12)
    test.equal(#context.requests, 1)
  end)

  test.test("a reply arriving before the tree switches cannot corrupt the outgoing state", function(context)
    select_deep(context)
    context.tree:unfocus()
    context.tree:clear_current_doc()
    context.doc.lsp_symbols = nil
    context.tree:update_symbols()
    tasks(context)
    local other = other_document(context, { symbol("other", 0, nil, 13) })
    switch_document(context, other)
    context.tree.textbox:set_text("other")
    context.tree:set_filter(13)
    context.tree:select_symbol(0)
    local selected = context.tree.tree.selected_item.source
    core.set_active_view(context.view)
    respond(context)
    test.equal(context.tree.source_results, other.lsp_symbols)
    context.tree:update_symbols()
    switch_document(context, other)
    test.equal(context.tree.filter_text, "other")
    test.equal(context.tree.filter_kind, 13)
    test.equal(context.tree.tree.selected_item.source, selected)
  end)

  test.test("visiting an unsupported document does not erase saved state", function(context)
    local selected = select_deep(context)
    local other = other_document(context)
    other.lsp_open = false
    switch_document(context, other)
    test.is_nil(context.tree.current_doc)
    switch_document(context, context.doc)
    test.equal(context.tree.filter_text, "deep")
    test.equal(context.tree.filter_kind, 12)
    test.equal(context.tree.tree.selected_item.source, selected)
  end)

  test.test("clearing the current document preserves its cached UI state", function(context)
    local selected = select_deep(context)
    context.tree:unfocus()
    context.tree:clear_current_doc()
    context.tree:update_symbols()
    test.equal(context.tree.filter_text, "deep")
    test.equal(context.tree.filter_kind, 12)
    test.equal(context.tree.tree.selected_item.source, selected)
  end)

  test.test("pending symbols populate while the filter textbox has focus", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:focus()
    context.tree:focus_control(2)
    tasks(context)
    test.equal(#context.requests, 1)
    respond(context)
    test.ok(context.tree.symbols_loaded)
    test.equal(core.active_view, context.tree.textbox.textview)
    test.equal(context.tree.tree.items[1].name, "Parent")
  end)

  test.test("always-visible tree loads symbols after the server initializes", function(context)
    context.doc.lsp_symbols, context.doc.lsp_open = nil, false
    context.server.initialized = false
    context.tree:clear_current_doc()
    context.root:update()
    test.equal(context.tree.tree.items[1].name, "no-symbols")
    test.equal(#context.requests, 0)
    context.server.initialized, context.doc.lsp_open = true, true
    context.root:update()
    test.equal(context.tree.tree.items[1].name, "loading")
    tasks(context)
    test.equal(#context.requests, 1)
    respond(context)
    test.ok(context.tree:is_visible())
    test.ok(context.tree.symbols_loaded)
    test.equal(context.tree.tree.items[1].name, "Parent")
  end)

  test.test("always-visible tree accepts its reply while another view has focus", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:update_symbols()
    tasks(context)
    core.set_active_view(context.picker)
    respond(context)
    test.equal(core.active_view, context.picker)
    test.equal(context.doc.lsp_symbols, context.results)
    core.set_active_view(context.view)
    context.root:update()
    test.ok(context.tree.symbols_loaded)
    test.equal(context.tree.tree.items[1].name, "Parent")
    test.equal(#context.requests, 1)
  end)

  test.test("unqueued startup requests retry after focus returns to the document", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:update_symbols()
    context.server.initialized = false
    core.set_active_view(context.picker)
    tasks(context)
    test.equal(#context.requests, 0)
    context.server.initialized = true
    core.set_active_view(context.view)
    context.root:update()
    tasks(context)
    test.equal(#context.requests, 1)
    respond(context)
    test.ok(context.tree.symbols_loaded)
  end)

  test.test("expired symbol requests retry after focus returns to the document", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:update_symbols()
    tasks(context)
    core.set_active_view(context.picker)
    context.requests[1].on_expired()
    core.set_active_view(context.view)
    context.root:update()
    tasks(context)
    test.equal(#context.requests, 2)
    respond(context)
    test.ok(context.tree.symbols_loaded)
  end)

  test.test("expiry for another document cannot clear the panel's current owner", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:update_symbols()
    tasks(context)
    local other = other_document(context, { symbol("other", 0) })
    switch_document(context, other)
    core.set_active_view(context.view)
    context.requests[1].on_expired()
    test.equal(context.tree.current_doc, other)
    test.equal(context.tree.source_results, other.lsp_symbols)
  end)

  test.test("refocusing a document retains its pending symbol request", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:focus()
    tasks(context)
    local other = Doc()
    other.filename, other.abs_filename = "/tmp/other.lua", "/tmp/other.lua"
    other.lsp_open, other.lsp_symbols = true, { symbol("other", 0) }
    core.docs[#core.docs + 1] = other
    local other_view = context.root:open_doc(other)
    core.set_active_view(other_view)
    context.tree:update_symbols()
    test.equal(context.tree.current_doc, other)
    core.set_active_view(context.view)
    context.tree:focus()
    context.tree:focus_control(3)
    test.equal(context.tree.current_doc, context.doc)
    respond(context)
    test.equal(context.tree.tree.items[1].name, "Parent")
    test.equal(core.active_view, context.tree.selectbox)
    test.equal(#context.requests, 1)
  end)

  test.test("settings cannot restore another document's symbols while loading", function(context)
    local other = Doc()
    other.filename, other.abs_filename = "/tmp/other.lua", "/tmp/other.lua"
    other.lsp_open = true
    core.docs[#core.docs + 1] = other
    core.set_active_view(context.root:open_doc(other))
    context.tree:update_symbols()
    config.plugins.lsp.symbols_order = "name"
    context.tree:refresh_settings()
    test.is_nil(context.tree.source_results)
    test.not_ok(context.tree.symbols_loaded)
  end)

  test.test("stale responses are ignored and a fresh request can follow", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:focus()
    tasks(context)
    test.equal(#context.requests, 1)
    context.doc:insert(1, 1, "changed")
    respond(context)
    test.not_ok(context.tree.symbols_loaded)
    context.tree:update_symbols()
    tasks(context)
    test.equal(#context.requests, 2)
    respond(context)
    test.ok(context.tree.symbols_loaded)
  end)

  test.test("closed documents cannot populate a focused tree", function(context)
    context.doc.lsp_symbols = nil
    context.tree:clear_current_doc()
    context.tree:focus()
    tasks(context)
    context.root.root_node:get_node_for_view(context.view):remove_view(context.root.root_node, context.view)
    respond(context)
    context.tree:update_symbols()
    test.not_ok(context.tree.symbols_loaded)
    test.is_nil(context.tree.current_doc)
  end)

  test.test("empty results allow focus cycling without opening an empty dropdown", function(context)
    context.tree:focus()
    context.tree:set_results({})
    press("tab")
    press("tab")
    press("return")
    test.not_ok(context.tree.selectbox.list_container.visible)
    press("tab")
    test.equal(core.active_view, context.tree)
  end)

  test.test("Alt+S focuses the floating filter and uses the document cache", function(context)
    config.plugins.lsp.symbolstree_expand_all = true
    local panel = show_floating(context)
    test.ok(panel.floating_visible)
    test.is_nil(context.root.root_node:get_node_for_view(panel))
    test.ok(panel.floating_options.owner == context.view)
    test.ok(core.active_view == panel.textbox.textview)
    test.not_ok(context.picker:is_open())
    test.equal(#context.requests, 0)
    test.same(visible(panel.tree), { "Parent", "early", "late", "deep", "middle", "zeta" })
    test.equal(panel.tree.selected_item.name, "Parent")
    test.equal(panel.textbox:get_bottom(), panel.selectbox:get_position().y)
    test.equal(panel.selectbox:get_bottom(), panel.size.y)
    local x, y, w, h = panel:get_floating_bounds()
    test.ok(math.abs(2 * x + w - context.root.size.x) <= 1)
    test.ok(math.abs(2 * y + h - context.root.size.y) <= 1)
    context.root:on_text_input("Parent/late/deep")
    test.equal(panel.tree.selected_item.name, "deep")
    test.equal(panel:get_height(), h)
    test.ok(press("return"))
    test.not_ok(panel:is_visible())
    test.ok(core.active_view == context.view)
    test.equal(context.doc:get_selection(), 7)
    test.ok(command.perform("lsp:view-document-symbols"))
    test.equal(panel.textbox:get_text(), "Parent/late/deep")
    context.root:on_text_input("unmatched")
    test.equal(panel.textbox:get_text(), "unmatched")
    test.ok(press("down"))
    test.is_nil(panel.tree.selected_item)
    test.ok(press("return"))
    test.ok(core.active_view == panel.textbox.textview)
    test.ok(press("escape"))
    test.not_ok(panel.floating_visible)
    test.ok(core.active_view == context.view)
    test.equal(context.doc:get_selection(), 7)
  end)

  test.test("floating symbols start at the top and wrap while typing", function(context)
    context.doc.lsp_symbols = {}
    for index = 1, 60 do context.doc.lsp_symbols[index] = symbol("symbol_" .. index, index) end
    context.doc:set_selection(80, 4)
    local panel = show_floating(context)
    local tree = panel.tree
    test.equal(tree.selected_item.name, "symbol_1")
    test.equal(context.doc:get_selection(), 80)
    test.equal(tree.scroll.y, 0)
    test.equal(tree.scroll.to.y, 0)
    test.ok(press("up"))
    test.equal(tree.selected_item.name, "symbol_60")
    test.equal(context.doc:get_selection(), 61)
    local _, y = context.view:get_line_screen_position(61, 1)
    local height = context.view:get_line_height()
    if panel.position.y - context.view.position.y >= height then
      test.ok(y >= context.view.position.y and y + height <= panel.position.y)
    end
    test.ok(tree.scroll.y > 0)
    test.ok(press("down"))
    test.equal(tree.selected_item.name, "symbol_1")
    test.equal(context.doc:get_selection(), 2)
    context.root:on_text_input("symbol_5")
    test.equal(context.doc:get_selection(), 80)
    test.equal(tree.scroll.y, 0)
    test.equal(tree.selected_item.name, "symbol_5")
    test.ok(press("down"))
    test.equal(tree.selected_item.name, "symbol_15")
    test.equal(context.doc:get_selection(), 16)
    test.ok(core.active_view == panel.textbox.textview)
    test.ok(press("escape"))
    test.equal(context.doc:get_selection(), 80)
    show_floating(context)
    test.equal(tree.selected_item.name, "symbol_5")
    test.equal(tree.scroll.to.y, 0)
  end)

  test.test("arrow previews use UTF-16 ranges and Escape restores all carets", function(context)
    local doc, view = context.doc, context.view
    local prefix = "\240\159\152\128 "
    doc:insert(2, 1, prefix)
    local entry = symbol("symbol", 1)
    entry.selectionRange = {
      start = { line = 1, character = 3 }, ["end"] = { line = 1, character = 9 }
    }
    doc.lsp_symbols = { symbol("first", 0), entry }
    doc:set_selection(12, 3, 12, 6)
    doc:add_selection(70, 4)
    local selections = doc.selections
    view:scroll_to_line(70, false, true)
    local panel = show_floating(context)
    local y = view.scroll.y
    test.ok(press("down"))
    local line, col = doc:get_selection()
    test.equal(line, 2)
    test.equal(col, #prefix + 1)
    test.equal(doc:get_selection_text(), "symbol")
    test.ok(view.scroll.y < y)
    local _, row_y = view:get_line_screen_position(line, col)
    test.ok(row_y >= view.position.y and row_y + view:get_line_height() <= panel.position.y)
    test.ok(core.active_view == panel.textbox.textview)
    test.ok(press("escape"))
    test.same(doc.selections, selections)
    test.equal(doc.last_selection, 2)
    test.equal(view.scroll.y, y)
  end)

  test.test("search skips context rows and waits for one in-flight request", function(context)
    context.doc.lsp_symbols = nil
    config.plugins.lsp.symbols_order = "fuzzy"
    local panel = show_floating(context)
    test.equal(#context.requests, 1)
    test.equal(panel.tree.items[1].name, "loading")
    context.root:on_text_input("deep")
    test.ok(press("return"))
    test.ok(panel.floating_visible)
    context.root:update()
    test.equal(#context.requests, 1)
    respond(context)
    test.same(visible(panel.tree), { "Parent", "late", "deep" })
    test.equal(panel.tree.selected_item.name, "deep")
    test.ok(press("up"))
    test.equal(panel.tree.selected_item.name, "deep")
    test.ok(press("down"))
    test.equal(panel.tree.selected_item.name, "deep")
    test.ok(press("keypad enter"))
    test.ok(core.active_view == context.view)
    test.equal(context.doc:get_selection(), 7)
  end)

  test.test("Alt+S in the right panel flushes pending edits without stale targets", function(context)
    context.doc:insert(1, 1, "changed")
    context.tree:update_symbols()
    test.equal(#context.requests, 0)
    test.ok(command.perform("lsp:view-document-symbols"))
    test.equal(#context.requests, 1)
    test.is_nil(context.tree.tree.selected_item)
    test.ok(press("return"))
    test.ok(core.active_view == context.tree.textbox.textview)
    respond(context, nil, { symbol("updated", 9) })
    tasks(context)
    test.equal(#context.requests, 1)
    test.equal(context.tree.tree.selected_item.name, "updated")
    test.ok(press("return"))
    test.equal(context.doc:get_selection(), 10)
  end)

  test.test("a stopped server cannot block requests when the popup reopens", function(context)
    context.doc.lsp_symbols = nil
    local panel = show_floating(context)
    test.equal(#context.requests, 1)
    test.ok(press("escape"))
    context.server.stopped = true
    lsp.servers_running.symbols_test = {
      initialized = true,
      capabilities = context.server.capabilities,
      push_request = context.server.push_request
    }
    show_floating(context)
    test.equal(#context.requests, 2)
    respond(context, 2)
    test.equal(panel.tree.selected_item.name, "Parent")
  end)

  test.test("auto mode waits for results before showing the right panel", function(context)
    context.doc.lsp_symbols = nil
    context.tree:set_visibility("auto")
    local poll = context.tasks[#context.tasks]
    assert(coroutine.resume(poll))
    local request = context.tasks[#context.tasks]
    assert(coroutine.resume(request))
    assert(coroutine.resume(poll))
    assert(coroutine.resume(request))
    test.equal(#context.requests, 1)
    test.not_ok(context.tree:is_visible())
    respond(context)
    assert(coroutine.resume(poll))
    test.ok(context.tree:is_visible())
    test.ok(core.active_view == context.view)
    context.tree:set_visibility("floating")
    tasks(context)
    test.not_ok(context.tree:is_visible())
  end)

  test.test("dismissed requests cache results without reopening the popup", function(context)
    context.doc.lsp_symbols = nil
    local panel = show_floating(context)
    local x, y = panel:get_floating_bounds()
    context.root:dismiss_floating_outside("press", "left", x - 2, y)
    test.not_ok(panel:is_visible())
    test.ok(core.active_view == context.view)
    respond(context)
    test.is_nil(panel.current_doc)
    test.not_ok(panel.floating_visible)
    show_floating(context)
    test.equal(#context.requests, 1)
    test.equal(panel.tree.selected_item.name, "Parent")
    test.ok(press("escape"))
    context.doc:insert(1, 1, "changed")
    show_floating(context)
    test.equal(#context.requests, 2)
    respond(context, nil, {})
    test.is_nil(panel.tree.selected_item)
    test.ok(press("return"))
    test.ok(panel.floating_visible)
  end)

  test.test("switching tabs cannot overwrite a pending request for another document", function(context)
    context.doc.lsp_symbols = nil
    local panel = show_floating(context)
    local other = other_document(context)
    local other_view = context.root:open_doc(other)
    context.root:update()
    test.not_ok(panel.floating_visible)
    test.is_nil(panel.current_doc)
    test.ok(core.active_view == other_view)
    show_floating(context)
    test.equal(#context.requests, 2)
    test.not_ok(context.requests[2].overwrite)
    respond(context, 1)
    test.ok(context.doc.lsp_symbols == context.results)
    test.equal(panel.tree.items[1].name, "loading")
    respond(context, 2, { symbol("other", 0) })
    test.equal(panel.tree.selected_item.name, "other")
    test.ok(press("escape"))
    test.ok(core.active_view == other_view)
  end)

  test.test("unsupported servers leave the document focused and the status icon hidden", function(context)
    context.doc.lsp_symbols = nil
    context.server.capabilities.documentSymbolProvider = false
    local panel = show_floating(context)
    test.not_ok(core.status_view:get_item("lsp:symbols"):predicate())
    test.not_ok(panel.floating_visible)
    test.ok(core.active_view == context.view)
    test.equal(#context.requests, 0)
  end)

  test.test("filter navigation preserves duplicate names and their separate targets", function(context)
    context.doc.lsp_symbols = { symbol("same", 3), symbol("same", 9) }
    local panel = show_floating(context)
    context.root:on_text_input("same")
    test.ok(press("down"))
    test.equal(panel.tree.selected_item.data.range.start.line, 9)
    test.ok(press("return"))
    test.equal(context.doc:get_selection(), 10)
  end)

  test.test("flat symbol locations restore focus and jump to the target", function(context)
    context.doc.lsp_symbols = {
      { name = "flat", kind = 12, location = {
        uri = "file://" .. context.doc.abs_filename, range = symbol("flat", 5).range
      } },
      { name = "other", kind = 12, location = {
        uri = "file:///tmp/other.lua", range = symbol("other", 9).range
      } }
    }
    context.doc:set_selection(3, 4)
    local panel = show_floating(context)
    test.ok(press("down"))
    test.equal(panel.tree.selected_item.name, "other")
    test.equal(context.doc:get_selection(), 3)
    test.ok(core.active_view == panel.textbox.textview)
    test.ok(press("up"))
    test.equal(context.doc:get_selection(), 6)
    test.ok(press("return"))
    test.not_ok(panel.floating_visible)
    test.ok(core.active_view == context.view)
    test.equal(context.doc:get_selection(), 6)
  end)

  test.test("the status icon tracks bindings and opens the floating tree by mouse", function(context)
    local item = core.status_view:get_item("lsp:symbols")
    test.not_ok(item:predicate())
    local panel = context.tree
    panel:set_visibility("floating")
    test.ok(item:predicate())
    test.equal(item.command, "lsp:view-document-symbols")
    local binding = keymap.get_binding(item.command)
    test.ok(#item:get_item() > 0)
    test.contains(item.tooltip, binding)
    keymap.unbind(binding, item.command)
    item:get_item()
    local unbound = item.tooltip
    keymap.add { ["shift+f9"] = item.command }
    item:get_item()
    local remapped = item.tooltip
    keymap.unbind("shift+f9", item.command)
    keymap.add { [binding] = item.command }
    test.equal(unbound, "Document Symbols")
    test.contains(remapped, "shift+f9")

    local bar = StatusView()
    bar.items = { item }
    context.root.root_node:get_node_for_view(context.view):split("down", bar, { y = true })
    core.set_active_view(context.view)
    context.root:update()
    context.root:update()
    bar:update_active_items()
    local x, width = bar:get_item_visible_area(item)
    test.ok(width > 0)
    click(context.root, x + width / 2, bar.position.y + bar.size.y / 2)
    test.ok(core.active_view == panel.textbox.textview)
    context.root:update()
    local kinds = panel.selectbox
    click(context.root, kinds.position.x + 10, kinds.position.y + 5)
    test.ok(kinds.list_container:is_visible())
    test.ok(press("escape"))
    test.not_ok(kinds.list_container:is_visible())
    test.ok(panel.floating_visible)
    for row, left, top, w, h in panel.tree:each_item() do
      if row.name == "middle" then
        click(context.root, left + w / 2, top + h / 2)
        break
      end
    end
    test.not_ok(panel:is_visible())
    test.ok(core.active_view == context.view)
    test.equal(context.doc:get_selection(), 11)
  end)

  test.test("floating and right panel settings switch without leaving extra splits", function(context)
    local panel = show_floating(context)
    local root = context.root.root_node
    panel:set_visibility("show")
    context.root:update()
    test.not_ok(panel.floating)
    test.ok(root:get_node_for_view(panel))
    test.ok(panel:is_visible())
    test.ok(core.active_view == context.view)
    test.equal(panel.size.x, config.plugins.lsp.symbolstree_width)
    panel:set_visibility("hide")
    test.not_ok(panel:is_visible())
    test.ok(command.perform("lsp:view-document-symbols"))
    test.ok(core.active_view == panel.textbox.textview)
    test.ok(press("escape"))
    test.ok(panel:is_visible())
    test.ok(command.perform("lsp:enable-symbols-tree-auto-hide"))
    test.ok(panel.auto_hide)
    panel:set_visibility("floating")
    tasks(context)
    test.not_ok(panel.auto_hide)
    test.is_nil(root:get_node_for_view(panel))
    test.not_ok(panel:is_visible())
    test.ok(command.perform("lsp:toggle-symbols-tree"))
    test.ok(panel.floating_visible)
    test.ok(command.perform("lsp:toggle-symbols-tree"))
    test.not_ok(panel:is_visible())
    test.ok(core.active_view == context.view)
  end)

  test.test("floating tree preserves alphabetical grouping and renders kind icons", function(context)
    config.plugins.lsp.symbols_order = "name"
    config.plugins.lsp.symbolstree_expand_all = true
    local panel = show_floating(context)
    test.same(visible(panel.tree), { "middle", "Parent", "early", "late", "deep", "zeta" })
    local glyphs = {}
    local draw = panel.tree.draw_item_icon
    function panel.tree:draw_item_icon(item, active, hovered, x, y, w, h)
      local font = self.icon_font
      glyphs[#glyphs + 1] = {
        x = math.floor(x), y = math.floor(y + (h - font:get_height()) / 2),
        w = math.ceil(font:get_width(item.icon)), h = font:get_height(),
        name = item.tooltip
      }
      return draw(self, item, active, hovered, x, y, w, h)
    end
    renderer.begin_frame(core.window)
    core.clip_rect_stack = { { 0, 0, 900, 600 } }
    renderer.set_clip_rect(0, 0, 900, 600)
    context.root:draw()
    renderer.end_frame()
    local capture = renderer.to_canvas(core.window, 0, 0, 900, 600)
    test.equal(#glyphs, 6)
    local unknown = false
    for _, glyph in ipairs(glyphs) do
      test.ok(glyph.w > 0 and glyph.h > 0)
      local pixels = capture:copy(glyph.x, glyph.y, glyph.w, glyph.h):get_pixels()
      local base, ink = pixels:sub(1, 4), false
      for index = 1, #pixels, 4 do
        if pixels:sub(index, index + 3) ~= base then ink = true; break end
      end
      test.ok(ink, glyph.name .. " icon rendered blank")
      unknown = unknown or glyph.name == "Unknown"
    end
    test.ok(unknown)
  end)
end)
