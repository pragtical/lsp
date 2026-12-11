local test = require "core.test"
local core = require "core"
local command = require "core.command"
local keymap = require "core.keymap"
local NagView = require "core.nagview"
local lsp = require "plugins.lsp"
local json = require "plugins.lsp.json"
local util = require "plugins.lsp.util"
local transport = require "plugins.lsp.transport"

test.describe("LSP message request integration", function()
  test.before_each(function(context)
    context.saved = {
      servers = lsp.servers, running = lsp.servers_running,
      transport = transport.new, background = core.add_background_thread,
      command_exists = util.command_exists, redraw = core.redraw,
      nag = core.nag_view, active = core.active_view, last = core.last_active_view,
      next = core.next_active_view
    }
    lsp.servers, lsp.servers_running = {}, {}
    core.nag_view = NagView()
    context.instances, context.writes = {}, {}
    core.add_background_thread = function() end
    util.command_exists = function() return true end
    transport.new = function()
      local stopped = false
      return {
        update = function() end,
        is_starting = function() return false end,
        is_running = function() return not stopped end,
        stop = function() stopped = true end,
        write = function(_, data)
          context.writes[#context.writes + 1] = data
          return #data
        end
      }
    end
    function context:start(name, command_line)
      test.ok(lsp.add_server({
        name = name, language = "lua", file_patterns = { "%.lua$" },
        command = command_line or { "message-request-test" }
      }))
      lsp.start_server("/tmp/message-request-test.lua", "/tmp")
      local server = assert(lsp.servers_running[name])
      server.initialized = true
      self.instances[#self.instances + 1] = server
      return server
    end
    function context:ask(id, actions, server)
      (server or self.server):send_request_signal({
        jsonrpc = "2.0", id = id, method = "window/showMessageRequest",
        params = { type = 2, message = "Reload configuration?", actions = actions }
      })
    end
    function context:open()
      test.ok(command.perform("lsp:answer-server-question"))
      test.equal(core.active_view, core.nag_view)
    end
    function context:reply(index)
      core.nag_view:change_hovered(index)
      test.ok(command.perform("dialog:select"))
    end
    context.server = context:start("message-test")
    context.item = assert(core.status_view:get_item("lsp:question"))
    test.not_ok(context.item:predicate())
  end)

  test.after_each(function(context)
    for _, server in ipairs(context.instances) do server:stop() end
    lsp.servers_running = {}
    context.item:predicate()
    core.nag_view.overlay:hide_floating()
    core.nag_view:hide_floating()
    local saved = context.saved
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    transport.new, core.add_background_thread = saved.transport, saved.background
    util.command_exists = saved.command_exists
    core.nag_view = saved.nag
    core.set_active_view(saved.active)
    core.last_active_view, core.next_active_view = saved.last, saved.next
    core.redraw = saved.redraw
  end)

  test.test("advertises action properties without removing progress support", function(context)
    local window = context.server.request_list[1].params.capabilities.window
    test.ok(window.showMessage.messageActionItem.additionalPropertiesSupport)
    test.ok(window.workDoneProgress)
  end)

  test.test("arrival shows the status without taking focus", function(context)
    local active = core.active_view
    core.redraw = false
    context:ask(1, { { title = "Reload" } })
    test.ok(core.redraw)
    test.equal(core.active_view, active)
    test.not_ok(core.nag_view.visible)
    test.ok(context.item:predicate())
    test.equal(context.item:get_item()[2], "message-test asks a question")
  end)

  test.test("native dialog returns complete actions for numeric and string IDs", function(context)
    local action = { title = "Reload", custom = { key = "value", enabled = false } }
    for _, id in ipairs({ 0, "question" }) do
      context:ask(id, { action })
      context:open()
      test.equal(core.nag_view.title, "message-test: Warning")
      test.equal(core.nag_view.message, "Reload configuration?\n")
      test.equal(core.nag_view.options[1].action, action)
      context:reply(1)
      context.server:process_client_responses()
      local body = assert(context.writes[#context.writes]:match("\r\n\r\n(.*)$"))
      local response = assert(json.decode(body))
      test.equal(response.id, id)
      test.equal(response.result.custom.key, "value")
      test.equal(response.result.custom.enabled, false)
      test.not_ok(context.item:predicate())
    end
  end)

  test.test("Escape dismisses a native dialog with JSON null", function(context)
    context:ask(42, { { title = "Reload" } })
    context:open()
    test.ok(keymap.on_key_pressed("escape"))
    test.not_ok(core.nag_view.visible)
    context.server:process_client_responses()
    test.match(context.writes[1], '"result":null')
  end)

  test.test("an actionless request offers one default OK button", function(context)
    context:ask(42)
    context:open()
    test.equal(#core.nag_view.options, 1)
    test.equal(core.nag_view.options[1].text, "OK")
    test.ok(command.perform("dialog:select"))
    test.equal(context.server.response_list[1].result, json.null)
  end)

  test.test("questions retain arrival order across servers", function(context)
    local second = context:start("second-message-test")
    context:ask(1)
    context:ask(2, nil, second)
    test.match(context.item:get_item()[2], "%(%+1 more%)")
    context:open()
    test.equal(core.nag_view.title, "message-test: Warning")
    context:reply(1)
    context:open()
    test.equal(core.nag_view.title, "second-message-test: Warning")
    context:reply(1)
    test.equal(context.server.response_list[1].id, 1)
    test.equal(second.response_list[1].id, 2)
  end)

  test.test("queued questions disappear after server removal", function(context)
    context:ask(1)
    context.server:stop()
    lsp.servers_running[context.server.name] = nil
    test.not_ok(context.item:predicate())
    test.not_ok(command.is_valid("lsp:answer-server-question"))
  end)

  test.test("queued questions disappear when the transport stops", function(context)
    context:ask(1)
    context.server:stop()
    test.not_ok(context.item:predicate())
  end)

  test.test("answering an open dialog cannot reply to a stopped server", function(context)
    context:ask(1, { { title = "Reload" } })
    context:open()
    context.server:stop()
    lsp.servers_running[context.server.name] = nil
    context:reply(1)
    test.equal(#context.server.response_list, 0)
  end)

  test.test("answers cannot reach an obsolete server instance after restart", function(context)
    context:ask(1, { { title = "Reload" } })
    context:open()
    lsp.servers_running[context.server.name] = nil
    local replacement = context:start(context.server.name)
    context:reply(1)
    test.equal(#context.server.response_list, 0)
    test.equal(#replacement.response_list, 0)
  end)

  test.test("answers can be sent before initialize completes", function(context)
    context.server.initialized = false
    context:ask("startup", { { title = "Continue" } })
    context:open()
    context:reply(1)
    context.server:process_client_responses()
    test.equal(#context.writes, 1)
    test.equal(#context.server.response_list, 0)
  end)

  test.test("initialize timeout waits for all queued and displayed questions", function(context)
    local server = context.server
    server.initialized = false
    server.restarts_count = 1
    server:process_requests()
    local initialize = server.request_list[1]
    context:ask(11)
    context:ask(12)
    for _ = 1, 2 do
      initialize.timestamp = os.time() - 1
      server:process_requests()
      test.is_nil(server.shutdown_reason)
      context:open()
      initialize.timestamp = os.time() - 1
      server:process_requests()
      test.is_nil(server.shutdown_reason)
      context:reply(1)
    end
    server:process_client_responses()
    test.equal(#server.response_list, 0)
    initialize.timestamp = os.time() - 1
    server:process_requests()
    test.equal(server.shutdown_reason, "could not initialize")
  end)

  test.test("ordinary outgoing requests still wait for initialization", function(context)
    local server = context.server
    server.initialized = false
    server:push_request("textDocument/hover", { params = {} })
    server:process_requests()
    server:process_requests()
    test.equal(#context.writes, 1)
    test.match(context.writes[1], '"method":"initialize"')
  end)

  test.test("waiting for an answer does not hide a failed transport", function(context)
    local server = context.server
    server.initialized = false
    server.restarts_count = 1
    context:ask(1)
    server.transport:stop()
    server:process_requests()
    test.equal(server.shutdown_reason, "transport stopped")
    test.equal(server.pending_message_requests, 0)
    test.not_ok(context.item:predicate())
  end)

  for _, dismiss in ipairs({ false, true }) do
    test.test("real stdio server initializes after " .. (dismiss and "Escape" or "an action"), function(context)
      local root = context.file:match("^(.*)[/\\]tests[/\\][^/\\]+$")
      transport.new = context.saved.transport
      local server = context:start("stdio-message-test", {
        "lua", root .. "/tests/fixtures/messagerequest_server.lua.txt", root
      })
      server.initialized = false
      server.restarts_count = 1
      local deadline = system.get_time() + 8
      while not context.item:predicate() and system.get_time() < deadline do
        server:process_requests()
        server:process_responses()
        coroutine.yield(0.01)
      end
      test.ok(context.item:predicate(), "the real child must ask during initialization")
      test.not_ok(server.initialized)
      server.request_list[1].timestamp = os.time() - 1
      server:process_requests()
      test.is_nil(server.shutdown_reason, "waiting for the user must not time out")
      context:open()
      if dismiss then
        test.ok(keymap.on_key_pressed("escape"))
      else
        context:reply(1)
      end
      server:process_client_responses()
      while not server.initialized and system.get_time() < deadline do
        server:process_requests()
        server:process_responses()
        coroutine.yield(0.01)
      end
      test.ok(server.initialized, "the child must receive the answer before replying to initialize")
      test.equal(server.info.version, dismiss and "dismissed" or "chosen:12")
      test.equal(server.pending_message_requests, 0)
    end)
  end
end)
