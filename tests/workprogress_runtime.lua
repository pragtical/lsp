local test = require "core.test"
local core = require "core"
local lsp = require "plugins.lsp"
local util = require "plugins.lsp.util"
local json = require "plugins.lsp.json"
local transport = require "plugins.lsp.transport"
local StatusView = require "core.statusview"
local style = require "core.style"

local function notify(server, token, value)
  server:send_message_signal({ method = "$/progress", params = { token = token, value = value } })
end

test.describe("LSP work progress integration", function()
  test.before_each(function(context)
    context.saved = {
      servers = lsp.servers, running = lsp.servers_running,
      transport = transport.new, background = core.add_background_thread,
      command_exists = util.command_exists, redraw = core.redraw,
      window = { system.get_window_size(core.window) }, clip = core.clip_rect_stack
    }
    lsp.servers, lsp.servers_running = {}, {}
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
    function context:start(name)
      test.ok(lsp.add_server({
        name = name, language = "lua", file_patterns = { "%.lua$" },
        command = { "progress-test" }
      }))
      lsp.start_server("/tmp/progress-test.lua", "/tmp")
      local server = assert(lsp.servers_running[name])
      server.initialized = true
      self.instances[#self.instances + 1] = server
      return server
    end
    context.server = context:start("progress-test")
    context.item = assert(core.status_view:get_item("lsp:progress"))
  end)

  test.after_each(function(context)
    for _, server in ipairs(context.instances) do server:stop() end
    local saved = context.saved
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    transport.new, core.add_background_thread = saved.transport, saved.background
    util.command_exists, core.redraw = saved.command_exists, saved.redraw
    system.set_window_size(core.window, table.unpack(saved.window))
    core.clip_rect_stack = saved.clip
  end)

  test.test("advertises progress support and gives each server independent state", function(context)
    test.ok(context.server.request_list[1].params.capabilities.window.workDoneProgress)
    local second = context:start("second-test")
    test.ok(second.work_progress ~= context.server.work_progress)
  end)

  test.test("create acknowledges numeric and string request IDs with JSON null", function(context)
    for _, id in ipairs({ 0, "create-job" }) do
      context.server:send_request_signal({
        id = id, method = "window/workDoneProgress/create", params = { token = "job" }
      })
    end
    context.server:process_client_responses()
    test.equal(#context.writes, 2)
    for index, id in ipairs({ 0, "create-job" }) do
      local body = assert(context.writes[index]:match("\r\n\r\n(.*)$"))
      local message = assert(json.decode(body))
      test.equal(message.id, id)
      test.ok(body:find('"result":null', 1, true))
      test.is_nil(message.error)
    end
    test.not_ok(context.item:predicate())
  end)

  test.test("progress creates are acknowledged even when outgoing requests are throttled", function(context)
    local server = context.server
    server.hitrate_list.request = { count = server.requests_per_second, timestamp = os.time() + 60 }
    for id = 1, 40 do
      server:send_request_signal({
        id = id, method = "window/workDoneProgress/create", params = { token = id }
      })
    end
    test.equal(#server.response_list, 40)
    server:process_client_responses()
    test.equal(#context.writes, 40)
    test.not_ok(server:push_request("test/throttled", { params = {} }))
  end)

  test.test("responses to other server requests also survive outgoing throttling", function(context)
    local server = context.server
    server.hitrate_list.request = { count = server.requests_per_second, timestamp = os.time() + 60 }
    server:push_response("workspace/configuration", 42, { {} })
    test.equal(#server.response_list, 1)
    test.not_ok(server:push_request("test/throttled", { params = {} }))
  end)

  test.test("begin report and end refresh the status without changing focus", function(context)
    local active = core.active_view
    core.redraw = false
    notify(context.server, 0, { kind = "begin", title = "Indexing", message = "1/4", percentage = 0 })
    test.ok(core.redraw)
    test.ok(context.item:predicate())
    test.equal(context.item:get_item()[2], "progress-test: Indexing 1/4 (0%)")
    core.redraw = false
    notify(context.server, 0, { kind = "report", percentage = 50 })
    test.ok(core.redraw)
    test.equal(context.item:get_item()[2], "progress-test: Indexing 1/4 (50%)")
    core.redraw = false
    notify(context.server, 0, { kind = "end" })
    test.ok(core.redraw)
    test.not_ok(context.item:predicate())
    test.same(context.item:get_item(), {})
    test.equal(core.active_view, active)
  end)

  test.test("status selects the latest job across servers and counts remaining jobs", function(context)
    local second = context:start("second-test")
    notify(context.server, "index", { kind = "begin", title = "Indexing" })
    notify(second, "index", { kind = "begin", title = "Building" })
    test.equal(context.item:get_item()[2], "second-test: Building (+1 more)")
    notify(context.server, "index", { kind = "report", message = "current" })
    test.equal(context.item:get_item()[2], "progress-test: Indexing current (+1 more)")
    notify(context.server, "index", { kind = "end" })
    test.equal(context.item:get_item()[2], "second-test: Building")
    lsp.servers_running["second-test"] = nil
    test.not_ok(context.item:predicate())
  end)

  test.test("stop clears all progress state", function(context)
    notify(context.server, "index", { kind = "begin", title = "Indexing" })
    test.ok(context.item:predicate())
    context.server:stop()
    local latest, count = context.server.work_progress:latest()
    test.is_nil(latest)
    test.equal(count, 0)
    test.not_ok(context.item:predicate())
  end)

  test.test("explicit stop requests a redraw to remove displayed progress", function(context)
    notify(context.server, "index", { kind = "begin", title = "Indexing" })
    core.redraw = false
    lsp.stop_servers()
    test.ok(core.redraw)
    test.not_ok(context.item:predicate())
  end)

  test.test("unexpected shutdown requests a redraw to remove displayed progress", function(context)
    notify(context.server, "index", { kind = "begin", title = "Indexing" })
    context.server.max_restarts = 0
    core.redraw = false
    context.server:stop()
    context.server:on_shutdown()
    test.ok(core.redraw)
    test.not_ok(context.item:predicate())
  end)

  test.test("partial results and unknown reports do not create jobs", function(context)
    notify(context.server, "partial", { { name = "result" } })
    notify(context.server, "unknown", { kind = "report", message = "ignored" })
    context.server:send_message_signal({ method = "$/progress", params = false })
    test.not_ok(context.item:predicate())
  end)

  for _, width in ipairs({ 1280, 480 }) do
    test.test("native status rendering stays within a " .. width .. " pixel viewport", function(context)
      system.set_window_size(core.window, width, 200, 0, 0)
      local status = StatusView()
      status.items = { context.item }
      status.size.x = width
      status.size.y = style.font:get_height() + style.padding.y * 2
      local message = width < 600 and ("path/to/project/representative_file.lua "):rep(20) or "12/40"
      notify(context.server, "index", { kind = "begin", title = "Indexing", message = message, percentage = 30 })
      status:update()
      test.ok(context.item.active)
      test.ok(context.item.cached_item[2]:find("Indexing", 1, true))
      renderer.begin_frame(core.window)
      core.clip_rect_stack = { { 0, 0, width, 200 } }
      renderer.set_clip_rect(0, 0, width, 200)
      renderer.draw_rect(0, 0, width, 200, style.background)
      status:draw()
      renderer.end_frame()
      local canvas = renderer.to_canvas(core.window, 0, 0, width, math.ceil(status.size.y))
      test.ok(canvas:save_image("/tmp/lsp-progress-" .. width .. ".png"))
      local item_x = context.item.x + style.padding.x
      local x = math.max(0, item_x, width - status.right_width - style.padding.x)
      local visible = math.min(width, item_x + context.item.w) - x
      test.ok(visible > 0 and x >= 0 and x + visible <= width)
      local pixels = canvas:copy(math.ceil(x), 0, math.floor(visible), math.ceil(status.size.y)):get_pixels()
      local base, ink = pixels:sub(1, 4), false
      for index = 1, #pixels, 4 do
        if pixels:sub(index, index + 3) ~= base then ink = true; break end
      end
      test.ok(ink, "progress item rendered blank")
    end)
  end
end)
