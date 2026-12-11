local test = require "core.test"
local core = require "core"
local config = require "core.config"
local command = require "core.command"
local keymap = require "core.keymap"
local Doc = require "core.doc"
local RootView = require "core.rootview"
local CommandView = require "core.commandview"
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

local function open_picker(context, query)
  lsp.request_document_symbols(context.doc)
  respond(context)
  if query then context.picker:set_text(query); context.picker:update_suggestions() end
  context.picker:update()
  return context.picker
end

local function visual_picker_items(picker)
  local rows = {}
  for index, item in ipairs(picker.suggestions) do
    rows[#rows + 1] = { row = picker:get_suggestion_row(index), name = item.text }
  end
  table.sort(rows, function(a, b) return a.row < b.row end)
  local names = {}
  for _, row in ipairs(rows) do names[#names + 1] = row.name end
  return names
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

test.describe("Document symbol keyboard and picker integration", function()
  test.before_each(function(context)
    context.saved = {
      root = core.root_view, active = core.active_view, last = core.last_active_view,
      next = core.next_active_view, docs = core.docs, picker = core.command_view,
      tree = lsp.symbols_tree, servers = lsp.servers, running = lsp.servers_running,
      order = config.plugins.lsp.symbols_order, expand = config.plugins.lsp.symbolstree_expand_all,
      visibility = config.plugins.lsp.symbolstree_visibility,
      transitions = config.transitions, position = config.commandview_position,
      thread = core.add_thread, cwd = system.getcwd(),
      clip = core.clip_rect_stack,
      window = { system.get_window_size(core.window) }
    }
    autocomplete.close()
    lsp.servers, lsp.servers_running = {}, {}
    config.plugins.lsp.symbols_order = "document"
    config.plugins.lsp.symbolstree_expand_all = false
    config.plugins.lsp.symbolstree_visibility = "show"
    config.transitions, config.commandview_position = false, "bottom"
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
    config.transitions, config.commandview_position = saved.transitions, saved.position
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
    local selected = context.tree.tree.selected_item
    test.ok(press("tab"))
    test.equal(core.active_view, context.tree.textbox.textview)
    context.tree.textbox:set_text("early")
    test.ok(press("tab"))
    test.equal(core.active_view, context.tree.selectbox)
    test.ok(press("tab"))
    test.equal(core.active_view, context.tree)
    test.equal(context.tree.textbox:get_text(), "early")
    test.equal(context.tree.tree.selected_item, selected)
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
    press("return")
    test.equal(core.active_view, context.view)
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
    local selected = context.tree.tree.items[1].source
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

  for _, position in ipairs({ "bottom", "top", "center" }) do
    test.test("picker visual document order in " .. position .. " placement", function(context)
      config.commandview_position = position
      local picker = open_picker(context)
      test.same(visual_picker_items(picker), {
        "Parent", "Parent/early", "Parent/late", "Parent/late/deep", "middle", "zeta"
      })
      test.equal(picker.suggestions[picker.suggestion_idx].text, "Parent")
      test.ok(picker.state.draw_text)
    end)

    test.test("native picker rendering includes kind glyphs in " .. position, function(context)
      config.commandview_position = position
      config.plugins.lsp.symbolstree_expand_all = true
      context.tree:focus()
      core.set_active_view(context.view)
      local picker = open_picker(context)
      local draw = picker.state.draw_text
      local glyphs = {}
      picker.state.draw_text = function(item, font, color, x, y, w, h)
        draw(item, font, color, x, y, w, h)
        local icon_font = context.tree.tree.icon_font
        glyphs[#glyphs + 1] = {
          x = math.floor(x), y = math.floor(y + (h - icon_font:get_height()) / 2),
          w = math.ceil(icon_font:get_width(item.symbol.icon)), h = icon_font:get_height(),
          name = item.symbol.tooltip
        }
      end
      for _ = 1, 3 do
        context.root:update()
        glyphs = {}
        renderer.begin_frame(core.window)
        core.clip_rect_stack = { { 0, 0, 900, 600 } }
        renderer.set_clip_rect(0, 0, 900, 600)
        context.root:draw()
        renderer.end_frame()
      end
      local capture = renderer.to_canvas(core.window, 0, 0, 900, 600)
      test.ok(capture:save_image("/tmp/lsp-symbols-" .. position .. ".png"))
      test.equal(#glyphs, #picker.suggestions)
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
  end

  test.test("picker and tree share hierarchical fuzzy ordering and ancestor context", function(context)
    config.plugins.lsp.symbols_order = "fuzzy"
    context.tree:focus()
    context.tree.textbox:set_text("deep")
    core.set_active_view(context.view)
    local picker = open_picker(context, "deep")
    test.same(visual_picker_items(picker), { "Parent", "Parent/late", "Parent/late/deep" })
    test.same(visible(context.tree.tree), { "Parent", "late", "deep" })
  end)

  test.test("picker and tree share alphabetical sibling ordering", function(context)
    config.plugins.lsp.symbols_order = "name"
    config.plugins.lsp.symbolstree_expand_all = true
    context.root:update()
    context.tree:focus()
    core.set_active_view(context.view)
    local picker = open_picker(context)
    test.same(visual_picker_items(picker), {
      "middle", "Parent", "Parent/early", "Parent/late", "Parent/late/deep", "zeta"
    })
    test.same(visible(context.tree.tree), { "middle", "Parent", "early", "late", "deep", "zeta" })
  end)

  test.test("bottom picker reveals the first symbol in a long list", function(context)
    context.results = {}
    for index = 1, 50 do context.results[index] = symbol("symbol_" .. index, index) end
    local picker = open_picker(context)
    context.root:update()
    context.root:update()
    test.equal(picker.suggestions[picker.suggestion_idx].text, "symbol_1")
    local _, _, _, height = picker:get_suggestions_bounds()
    local row = picker:get_suggestion_row(picker.suggestion_idx)
    local top = picker.suggestions_view.scroll.y
    test.ok(row >= top and row + picker:get_suggestion_line_height() <= top + height)
    press("down")
    test.equal(picker.suggestions[picker.suggestion_idx].text, "symbol_2")
    picker:set_text("symbol_5")
    picker:update()
    test.equal(picker.suggestions[picker.suggestion_idx].text, "symbol_5")
  end)

  test.test("picker duplicates keep separate navigation targets", function(context)
    context.results = { symbol("same", 3), symbol("same", 9) }
    local picker = open_picker(context)
    local suggestions = picker.suggestions
    test.equal(#suggestions, 2)
    local chosen = suggestions[1]
    picker.state.submit("", chosen)
    test.equal(select(1, context.doc:get_selection()), chosen.symbol.data.range.start.line + 1)
  end)
end)
