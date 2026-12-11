local test = require "core.test"
local core = require "core"
local common = require "core.common"
local config = require "core.config"
local style = require "core.style"
local Doc = require "core.doc"
local DocView = require "core.docview"
local RootView = require "core.rootview"
local MarkdownView = require "core.markdownview"
local View = require "core.view"
local lsp = require "plugins.lsp"
local listbox = require "plugins.lsp.listbox"
local protocol = require "plugins.lsp.protocol"

local content = "[Documentation](https://example.invalid/docs)\n\n" ..
  ("A paragraph of documentation that makes the popup scrollable.\n\n"):rep(40)

local function resume_task(context, task)
  local ok, delay = coroutine.resume(task.co)
  assert(ok, delay)
  task.wake = context.time + (delay or 0)
end

local function advance(context, seconds)
  context.time = context.time + seconds
  for _ = 1, 100 do
    local ran = false
    for _, task in ipairs(context.tasks) do
      if coroutine.status(task.co) ~= "dead" and task.wake <= context.time then
        resume_task(context, task)
        ran = true
      end
    end
    if not ran then return end
  end
  error("test tasks did not settle")
end

local function move(context, x, y)
  context.root:on_mouse_moved(x, y, x - context.root.mouse.x, y - context.root.mouse.y)
end

local function word(context, col)
  local x, y = context.view:get_line_screen_position(1, col or 2)
  move(context, x + 1, y + context.view:get_line_height() / 2)
  test.ok(lsp.hover_position.triggered, "moving over the word did not queue a hover")
end

local function respond(context, request, kind)
  request.callback(context.server, {
    result = { contents = { kind = kind or "markdown", value = content } }
  })
end

local function markdown(context)
  for _, view in ipairs(context.root.floating_views) do
    if view:extends(MarkdownView) then return view end
  end
end

local function show_hover(context, kind)
  word(context)
  advance(context, .31)
  test.equal(#context.requests, 1)
  respond(context, context.requests[1], kind)
  context.root:update()
  local view = markdown(context)
  if kind ~= "plaintext" then test.ok(view and view.floating_visible) end
  return view
end

test.describe("LSP hover popup interaction", function()
  test.before_each(function(context)
    context.saved = {
      root = core.root_view, active = core.active_view, last = core.last_active_view,
      next = core.next_active_view, docs = core.docs, cwd = system.getcwd(),
      servers = lsp.servers, running = lsp.servers_running,
      hover = config.plugins.lsp.mouse_hover, delay = config.plugins.lsp.mouse_hover_delay,
      transitions = config.transitions, clock = system.get_time, thread = core.add_thread,
      window_size = { system.get_window_size(core.window) }
    }
    context.time, context.tasks, context.requests = system.get_time(), {}, {}
    listbox.hide()
    config.plugins.lsp.mouse_hover, config.plugins.lsp.mouse_hover_delay = true, 300
    config.transitions = false
    system.set_window_size(core.window, 900, 600, 0, 0)
    context.root = RootView()
    core.root_view = context.root
    context.root.size.x, context.root.size.y = 900, 600
    context.root.root_node.is_primary_node = true
    local doc = Doc()
    doc:insert(1, 1, "alpha beta\n\n")
    doc.filename, doc.abs_filename = "/tmp/lsp-hover.lua", "/tmp/lsp-hover.lua"
    doc.lsp_open = true
    context.doc, core.docs = doc, { doc }
    context.view = context.root:open_doc(doc)
    context.root:update()
    doc:set_selection(1, 1)
    context.view.scroll.y, context.view.scroll.to.y = 0, 0
    context.root:update()
    context.server = {
      initialized = true,
      capabilities = {
        hoverProvider = true,
        textDocumentSync = { change = protocol.TextDocumentSyncKind.None }
      },
      push_request = function(_, method, request)
        test.equal(method, "textDocument/hover")
        context.requests[#context.requests + 1] = request
        return true
      end
    }
    lsp.servers = { hover_test = { file_patterns = { "%.lua$" } } }
    lsp.servers_running = { hover_test = context.server }
    system.get_time = function() return context.time end
    core.add_thread = function(fn, _, ...)
      local args = table.pack(...)
      local task = { co = coroutine.create(function() fn(table.unpack(args, 1, args.n)) end) }
      context.tasks[#context.tasks + 1] = task
      resume_task(context, task)
      return task
    end
  end)
  test.after_each(function(context)
    context.root:on_key_pressed("escape")
    listbox.hide()
    local saved = context.saved
    system.get_time, core.add_thread = saved.clock, saved.thread
    core.root_view, core.active_view = saved.root, saved.active
    core.last_active_view, core.next_active_view, core.docs = saved.last, saved.next, saved.docs
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    config.plugins.lsp.mouse_hover, config.plugins.lsp.mouse_hover_delay = saved.hover, saved.delay
    config.transitions = saved.transitions
    system.set_window_size(core.window, table.unpack(saved.window_size))
    system.chdir(saved.cwd)
  end)

  test.test("crossing the gap and entering documentation cancels dismissal", function(context)
    local view = show_hover(context)
    local x, y = context.view:get_line_screen_position(1, 2)
    move(context, x, y + context.view:get_line_height() + style.padding.y / 2)
    advance(context, .2)
    test.ok(view.floating_visible)
    move(context, view.position.x + 10, view.position.y + 10)
    advance(context, .5)
    test.ok(view.floating_visible)
    test.equal(#context.requests, 1)
  end)

  test.test("leaving starts one deadline that movement does not extend", function(context)
    local view = show_hover(context)
    move(context, 850, 550)
    advance(context, .2)
    move(context, 840, 540)
    advance(context, .11)
    test.not_ok(view.floating_visible)
    test.not_ok(lsp.hover_position.triggered)
  end)

  test.test("returning to the symbol cancels dismissal without another request", function(context)
    local view = show_hover(context)
    move(context, 850, 550)
    advance(context, .2)
    word(context)
    advance(context, .5)
    test.ok(view.floating_visible)
    test.equal(#context.requests, 1)
  end)

  test.test("wheel scrolls Markdown while preserving the editor and focus", function(context)
    local view = show_hover(context)
    move(context, view.position.x + 20, view.position.y + 20)
    local document_scroll = context.view.scroll.to.y
    context.root:on_mouse_wheel(-2, 0)
    test.ok(view.scroll.to.y > 0)
    test.equal(context.view.scroll.to.y, document_scroll)
    test.equal(core.active_view, context.view)
    advance(context, .5)
    test.ok(view.floating_visible)
  end)

  test.test("a rendered link opens once without moving the document caret", function(context)
    local view = show_hover(context)
    local link
    for _, command in ipairs(view:ensure_layout().commands) do
      if command.links then link = command.links[1]; break end
    end
    test.ok(link)
    local ox, oy = view:get_content_offset()
    local x, y = ox + style.padding.x + link.x + 2, oy + style.padding.y + link.y + 2
    local open, opened = common.open_in_system, {}
    common.open_in_system = function(url) opened[#opened + 1] = url end
    local ok, err = pcall(function()
      move(context, x, y)
      context.root:on_mouse_pressed("left", x, y, 1)
      context.root:on_mouse_released("left", x, y)
      test.equal(#opened, 1)
      test.equal(opened[1], "https://example.invalid/docs")
      test.equal(core.active_view, context.view)
      test.same({ context.doc:get_selection() }, { 1, 1, 1, 1 })
      test.ok(view.floating_visible)
    end)
    common.open_in_system = open
    assert(ok, err)
  end)

  test.test("captured scrollbar dragging survives movement outside", function(context)
    local view = show_hover(context)
    view:update_scrollbar()
    local x, y, w, h = view.v_scrollbar:get_thumb_rect()
    x, y = x + w / 2, y + h / 2
    move(context, x, y)
    context.root:on_mouse_pressed("left", x, y, 1)
    test.ok(view:scrollbar_dragging())
    test.ok(listbox.has_pointer_capture())
    move(context, 850, 550)
    advance(context, .5)
    test.ok(view.floating_visible)
    context.root:on_mouse_released("left", 850, 550)
    test.not_ok(listbox.has_pointer_capture())
    advance(context, .31)
    test.not_ok(view.floating_visible)
  end)

  test.test("entering the original popup cancels a pending replacement", function(context)
    local view = show_hover(context)
    word(context, 8)
    advance(context, .2)
    move(context, view.position.x + 15, view.position.y + 15)
    advance(context, .5)
    test.equal(#context.requests, 1)
    test.ok(view.floating_visible)
  end)

  test.test("a replacement can arrive after the original popup closes", function(context)
    local first = show_hover(context)
    word(context, 8)
    advance(context, .31)
    test.not_ok(first.floating_visible)
    test.equal(#context.requests, 2)
    respond(context, context.requests[2])
    test.ok(markdown(context).floating_visible)
  end)

  for _, reason in ipairs({ "escape", "edit", "caret", "view", "leave" }) do
    test.test("late responses stay hidden after " .. reason, function(context)
      word(context)
      advance(context, .31)
      local request = context.requests[1]
      test.ok(request)
      if reason == "escape" then context.root:on_key_pressed("escape")
      elseif reason == "edit" then context.doc:insert(2, 1, "changed")
      elseif reason == "caret" then context.doc:set_selection(1, 2)
      elseif reason == "view" then core.active_view = DocView(Doc())
      else move(context, 850, 550) end
      respond(context, request)
      test.is_nil(markdown(context))
    end)
  end

  test.test("editing closes a displayed hover through the popup lifecycle", function(context)
    local view = show_hover(context)
    context.doc:insert(2, 1, "changed")
    context.root:update()
    test.not_ok(view.floating_visible)
    test.not_ok(lsp.hover_position.triggered)
  end)

  test.test("outside clicks close the popup and still reach the document", function(context)
    local view = show_hover(context)
    local _, y = context.view:get_line_screen_position(2, 1)
    local x = context.view.position.x + context.view.size.x - 50
    local press, presses = context.view.on_mouse_pressed, 0
    context.view.on_mouse_pressed = function(self, ...)
      presses = presses + 1
      return press(self, ...)
    end
    context.root:on_mouse_pressed("left", x, y + 3, 1)
    context.root:on_mouse_released("left", x, y + 3)
    test.not_ok(view.floating_visible)
    test.equal(presses, 1)
  end)

  test.test("a late replacement cannot overwrite documentation being read", function(context)
    local first = show_hover(context)
    config.plugins.lsp.mouse_hover_delay = 100
    word(context, 8)
    advance(context, .11)
    test.equal(#context.requests, 2)
    move(context, first.position.x + 15, first.position.y + 15)
    respond(context, context.requests[2])
    advance(context, .5)
    test.equal(markdown(context), first)
    test.ok(first.floating_visible)
  end)

  test.test("manual hover remains independent of the mouse dismissal deadline", function(context)
    show_hover(context)
    lsp.request_hover(context.doc, 1, 1)
    respond(context, context.requests[2])
    local view = markdown(context)
    move(context, 850, 550)
    advance(context, .5)
    test.ok(view.floating_visible)
  end)

  test.test("hide callbacks run once for direct floating removal and replacement", function(context)
    local hides = 0
    listbox.show_markdown(content, { line = 1, col = 1 }, function() hides = hides + 1 end)
    markdown(context):hide_floating()
    context.root:update()
    test.equal(hides, 1)
    test.is_nil(markdown(context))
    listbox.show_markdown(content, nil, function() hides = hides + 1 end)
    listbox.show_text("replacement")
    listbox.clear()
    listbox.hide()
    test.equal(hides, 2)
  end)

  test.test("plain text hover uses the same grace period", function(context)
    show_hover(context, "plaintext")
    local popup = context.root.floating_views[1]
    local x, y, w, h = popup:get_floating_bounds()
    move(context, x + w / 2, y + math.min(h / 2, 10))
    advance(context, .5)
    test.ok(popup.floating_visible)
    move(context, 850, 550)
    advance(context, .31)
    test.not_ok(popup.floating_visible)
  end)

  test.test("completion replacement survives an earlier hover deadline", function(context)
    show_hover(context)
    move(context, 850, 550)
    advance(context, .1)
    local accepted = 0
    listbox.show_list({ { text = "completion" } }, function() accepted = accepted + 1 end)
    advance(context, .3)
    local popup = context.root.floating_views[1]
    test.ok(popup.floating_visible)
    local x, y, w = popup:get_floating_bounds()
    context.root:on_mouse_pressed("left", x + w / 2, y + style.padding.y + 2, 1)
    test.equal(accepted, 1)
    test.equal(core.active_view, context.view)
  end)

  test.test("signature replacement survives an earlier hover deadline", function(context)
    show_hover(context)
    move(context, 850, 550)
    listbox.show_signatures({
      activeSignature = 0, activeParameter = 0,
      signatures = { { label = "alpha(value)", parameters = { { label = "value" } } } }
    })
    advance(context, .4)
    test.ok(context.root.floating_views[1].floating_visible)
  end)

  test.test("Escape respects a newer modal popup", function(context)
    show_hover(context)
    local modal = View()
    modal:set_floating(true, { modal = true, dismiss_on_escape = true, focus = "none" })
    modal:set_floating_bounds(0, 0, 100, 100)
    modal:show_floating()
    context.root:on_key_pressed("escape")
    test.not_ok(modal.floating_visible)
  end)
end)
