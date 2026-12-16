local test = require "core.test"
local Server = require "plugins.lsp.server"

test.describe("LSP request timeout", function()
  local server, now, real_time, expired

  test.before_each(function()
    real_time = os.time
    now = real_time()
    os.time = function() return now end
    expired = false
    server = setmetatable({
      name = "timeout-test",
      initialized = true,
      verbose = false,
      current_request = 1,
      request_list = {},
      hitrate_list = {},
      requests_per_second = 1000,
      pending_message_requests = 0,
      write_fails = 0,
      transport = {
        update = function() end,
        is_starting = function() return false end,
        is_running = function() return true end,
        write = function(_, data) return #data end
      }
    }, Server)
    server:push_request("textDocument/references", {
      params = {},
      timeout_callback = function() expired = true end
    })
    server:process_requests()
  end)

  test.after_each(function()
    os.time = real_time
  end)

  test.test("waits for a slow answer past the old one-second limit", function()
    now = now + 3
    server:process_requests()
    test.equal(#server.request_list, 1)
    test.ok(not expired, "the request expired after 3 seconds")
  end)

  test.test("expires once the default timeout has passed", function()
    now = now + Server.DEFAULT_TIMEOUT + 1
    server:process_requests()
    test.equal(#server.request_list, 0)
    test.ok(expired, "the timeout callback did not run")
  end)
end)
