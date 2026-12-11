local test = require "core.test"
local common = require "core.common"
local lsp = require "plugins.lsp"

test.describe("LSP active server lookup", function()
  local saved, matched
  test.before_each(function()
    saved = { lsp.servers, lsp.servers_running, common.match_pattern }
    lsp.servers, lsp.servers_running, matched = {}, {}, {}
    common.match_pattern = function(filename, patterns)
      matched[#matched + 1] = patterns
      return saved[3](filename, patterns)
    end
  end)
  test.after_each(function()
    lsp.servers, lsp.servers_running, common.match_pattern = unpack(saved)
  end)

  test.test("inactive and initialization-ineligible definitions skip matching", function()
    test.equal(#lsp.get_active_servers("a.lua", true), 0)
    lsp.servers.inactive = { file_patterns = "%.lua$" }
    lsp.servers.starting = { file_patterns = "%.lua$" }
    lsp.servers.no_capabilities = { file_patterns = "%.lua$" }
    lsp.servers_running.starting = { capabilities = {} }
    lsp.servers_running.no_capabilities = { initialized = true }
    test.equal(#lsp.get_active_servers("a.lua", true), 0)
    test.equal(#matched, 0)
    for _, argument in ipairs({ false, "truthy" }) do
      local result = lsp.get_active_servers("a.lua", argument)
      test.equal(#result, argument and 0 or 2)
    end
    test.equal(#lsp.get_active_servers("a.lua"), 2)
    test.equal(#matched, 4)
  end)

  test.test("matches configured string and list patterns with no order dependence", function()
    lsp.servers = {
      lua = { file_patterns = "%.lua$" },
      mixed = { file_patterns = { "%.c$", "%.lua$" } },
      other = { file_patterns = "%.md$" }
    }
    for name in pairs(lsp.servers) do
      lsp.servers_running[name] = {
        initialized = true, capabilities = {}, file_patterns = "never matches"
      }
    end
    local result = lsp.get_active_servers("a.lua", true)
    table.sort(result)
    test.equal(table.concat(result, ","), "lua,mixed")
    -- List matching also recursively checks each individual pattern.
    test.equal(#matched, 5)
  end)

  test.test("observes start, initialize, pattern changes and stop immediately", function()
    lsp.servers.lua = { file_patterns = "%.lua$" }
    test.equal(#lsp.get_active_servers("a.lua"), 0)
    local server = {}
    lsp.servers_running.lua = server
    test.equal(#lsp.get_active_servers("a.lua", false), 1)
    test.equal(#lsp.get_active_servers("a.lua", true), 0)
    server.initialized, server.capabilities = true, {}
    test.equal(#lsp.get_active_servers("a.lua", "truthy"), 1)
    lsp.servers.lua.file_patterns = { "%.md$" }
    test.equal(#lsp.get_active_servers("a.lua", true), 0)
    test.equal(#lsp.get_active_servers("a.md", true), 1)
    lsp.servers_running.lua = nil
    test.equal(#lsp.get_active_servers("a.md"), 0)
  end)
end)
