local test = require "core.test"
local core = require "core"
local config = require "core.config"
local command = require "core.command"
local Doc = require "core.doc"
local RootView = require "core.rootview"
local MarkdownView = require "core.markdownview"
local autocomplete = require "plugins.autocomplete"
local lsp = require "plugins.lsp"
local Server = require "plugins.lsp.server"
local protocol = require "plugins.lsp.protocol"

local function description(context)
  for _, view in ipairs(context.root.floating_views) do
    if view:extends(MarkdownView) and view.floating_visible then return view end
  end
end

local function paint(context)
  renderer.begin_frame(core.window)
  core.clip_rect_stack = {{0, 0, 900, 600}}
  renderer.set_clip_rect(0, 0, 900, 600)
  local ok, err = xpcall(function() context.root:draw() end, debug.traceback)
  renderer.end_frame()
  assert(ok, err)
end

local function complete(context, with_docs)
  lsp.request_completion(context.doc, 1, 5, true)
  test.not_nil(context.completion)
  local items = {}
  for _, label in ipairs({"itemOne", "itemTwo"}) do
    items[#items + 1] = {
      label = label, kind = protocol.CompletionItemKind.Variable,
      data = {id = label},
      documentation = with_docs and label .. " documentation" or nil,
    }
  end
  context.completion.callback(context.server, {result = items})
  test.ok(autocomplete.is_open())
  context.root:update()
  paint(context)
end

local function resolve(context, request, result)
  local mouse = {x = context.root.mouse.x, y = context.root.mouse.y}
  core.redraw = false
  request.callback(context.server, {result = result})
  test.same(context.root.mouse, mouse)
end

test.describe("LSP completion documentation", function()
  test.before_each(function(context)
    context.saved = {
      root = core.root_view, active = core.active_view, last = core.last_active_view,
      next = core.next_active_view, docs = core.docs,
      servers = lsp.servers, running = lsp.servers_running,
      min_len = config.plugins.autocomplete.min_len,
      transitions = config.transitions, blink = config.disable_blink,
      in_trigger = lsp.in_trigger, user_typed = lsp.user_typed,
      map = autocomplete.map, manual_map = autocomplete.map_manually,
      clip = core.clip_rect_stack,
      window_size = {system.get_window_size(core.window)},
    }
    autocomplete.close()
    autocomplete.map, autocomplete.map_manually = {}, {}
    lsp.servers, lsp.servers_running = {}, {}
    lsp.in_trigger = false
    config.plugins.autocomplete.min_len = 1
    config.transitions, config.disable_blink = false, true
    system.set_window_size(core.window, 900, 600, 0, 0)
    context.root = RootView()
    core.root_view = context.root
    context.root.size.x, context.root.size.y = 900, 600
    context.root.root_node.is_primary_node = true
    local doc = Doc()
    doc.filename, doc.abs_filename = "/tmp/lsp-description.lua", "/tmp/lsp-description.lua"
    doc.lsp_open, doc.disable_symbols = true, true
    doc:insert(1, 1, "item")
    doc:set_selection(1, 5)
    context.doc, core.docs = doc, {doc}
    context.view = context.root:open_doc(doc)
    context.root:update()
    context.resolves = {}
    context.server = {
      name = "completion-description", initialized = true,
      file_patterns = {"%.lua$"},
      capabilities = {
        completionProvider = {triggerCharacters = {}, resolveProvider = true},
        textDocumentSync = {change = protocol.TextDocumentSyncKind.None},
      },
      get_completion_item_kind = Server.get_completion_item_kind,
      push_request = function(_, method, request)
        if method == "textDocument/completion" then context.completion = request
        elseif method == "completionItem/resolve" then
          context.resolves[#context.resolves + 1] = request
        else error("unexpected request: " .. method) end
        return true
      end,
    }
    lsp.servers = {completion_description_test = {file_patterns = {"%.lua$"}}}
    lsp.servers_running = {completion_description_test = context.server}
    autocomplete.open()
    autocomplete.close()
  end)

  test.after_each(function(context)
    autocomplete.close()
    local saved = context.saved
    core.root_view, core.active_view = saved.root, saved.active
    core.last_active_view, core.next_active_view, core.docs = saved.last, saved.next, saved.docs
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    lsp.in_trigger, lsp.user_typed = saved.in_trigger, saved.user_typed
    autocomplete.map, autocomplete.map_manually = saved.map, saved.manual_map
    config.plugins.autocomplete.min_len = saved.min_len
    config.transitions, config.disable_blink = saved.transitions, saved.blink
    core.clip_rect_stack = saved.clip
    system.set_window_size(core.window, table.unpack(saved.window_size))
  end)

  test.test("resolved documentation requests drawing without mouse input", function(context)
    complete(context)
    test.equal(#context.resolves, 1)
    test.is_nil(description(context))
    resolve(context, context.resolves[1], {
      documentation = {kind = "markdown", value = "Resolved documentation"},
    })
    test.ok(core.redraw, "completion resolution must invalidate the display")
    context.root:update()
    local view = description(context)
    test.not_nil(view)
    test.equal(view:get_text(), "Resolved documentation")
    test.equal(core.active_view, context.view)
  end)

  test.test("keyboard selection shows late documentation without another event", function(context)
    complete(context)
    resolve(context, context.resolves[1], {documentation = "First documentation"})
    context.root:update()
    test.not_nil(description(context))
    test.ok(command.perform("autocomplete:next"))
    context.root:update()
    paint(context)
    test.equal(#context.resolves, 2)
    test.is_nil(description(context))
    resolve(context, context.resolves[2], {documentation = "Second documentation"})
    test.ok(core.redraw, "the new selection's response must request drawing")
    context.root:update()
    test.equal(description(context):get_text(), "Second documentation")
    test.equal(core.active_view, context.view)
  end)

  test.test("already available descriptions follow keyboard selection", function(context)
    complete(context, true)
    local first = description(context)
    test.not_nil(first)
    local text = first:get_text()
    test.ok(command.perform("autocomplete:next"))
    context.root:update()
    test.not_nil(description(context))
    test.ok(description(context):get_text() ~= text)
    test.equal(#context.resolves, 0)
  end)

  test.test("unchanged empty resolution does not request another frame", function(context)
    complete(context)
    resolve(context, context.resolves[1], {})
    test.not_ok(core.redraw)
    test.is_nil(description(context))
  end)

  test.test("resolved detail without documentation also requests drawing", function(context)
    complete(context)
    resolve(context, context.resolves[1], {detail = "local item: string"})
    test.ok(core.redraw)
    context.root:update()
    test.equal(description(context):get_text(), "local item: string")
  end)
end)
