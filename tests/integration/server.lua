local test = require "core.test"
local core = require "core"
local common = require "core.common"
local lsp = require "plugins.lsp"
local diagnostics = require "plugins.lsp.diagnostics"
local util = require "plugins.lsp.util"

local SERVER_NAME = "fake-server"

-- The client waits three seconds after `initialized` before it calls a
-- server ready, so the limit leaves room for that and a slow machine.
local STARTUP_LIMIT_SECONDS = 15

local FAKE_SERVER_SCRIPT = table.concat({
  debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]tests[/\\]"),
  "tests", "support", "fake_server.lua",
}, PATHSEP)

-- The fake server runs in an empty user folder of its own, made fresh for
-- each test, so that no configuration can print into its replies.
local server_folder
local watched_file


---@param condition fun(): any
---@param what string Names the awaited state in the failure message.
---@return any
local function wait_until(condition, what)
  local deadline = system.get_time() + STARTUP_LIMIT_SECONDS
  while system.get_time() < deadline do
    local value = condition()
    if value then return value end
    coroutine.yield(0.05)
  end
  test.fail(("gave up after %ds waiting until %s"):format(
    STARTUP_LIMIT_SECONDS, what
  ), 2)
end


local function register_fake_server()
  server_folder = os.tmpname()
  os.remove(server_folder)
  assert(system.mkdir(server_folder))
  watched_file = server_folder .. PATHSEP .. "watched.fake"

  lsp.add_server({
    name = SERVER_NAME,
    language = "fake",
    file_patterns = { "%.fake$" },
    command = { EXEFILE, "run", FAKE_SERVER_SCRIPT },
    env = { PRAGTICAL_USERDIR = server_folder },
    init_options = { diagnose_uri = util.touri(watched_file) },
    quit_timeout = 2,
  })
end


local function stop_fake_server()
  lsp.stop_servers()
  lsp.servers[SERVER_NAME] = nil
  diagnostics.clear(core.normalize_to_project_dir(watched_file))
  common.rm(server_folder, true)
end


test.describe("lsp server over stdio", function()
  test.before_each(register_fake_server)
  test.after_each(stop_fake_server)

  test.it("connects and learns the server's name and capabilities", function()
    lsp.start_server(watched_file, server_folder)

    local server = wait_until(function()
      local running = lsp.servers_running[SERVER_NAME]
      return running and running.initialized and running
    end, "the server is initialized")

    test.equal(server.info.name, SERVER_NAME)
    test.not_nil(server.capabilities, "capabilities from the initialize answer")
  end)

  test.it("stores the diagnostics the server publishes", function()
    lsp.start_server(watched_file, server_folder)

    local reports = wait_until(function()
      return diagnostics.get(core.normalize_to_project_dir(watched_file))
    end, "the published diagnostic is stored")

    test.equal(#reports, 1)
    test.equal(reports[1].message, "fake-server found a problem")
  end)
end)
