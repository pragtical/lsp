local test = require "core.test"
local lsp = require "plugins.lsp"
local lspconfig = require "plugins.lsp.config"

test.describe("LuaLS question configuration", function()
  test.before_each(function(context)
    context.add_server = lsp.add_server
    lsp.add_server = function(options) context.options = options end
  end)

  test.after_each(function(context)
    lsp.add_server = context.add_server
  end)

  test.test("default setup asks before applying third-party libraries", function(context)
    lspconfig.sumneko_lua.setup()
    test.equal(context.options.settings.Lua.workspace.checkThirdParty, "Ask")
  end)

  test.test("users can disable third-party questions", function(context)
    lspconfig.sumneko_lua.setup({
      settings = { Lua = { workspace = { checkThirdParty = "Disable" } } }
    })
    test.equal(context.options.settings.Lua.workspace.checkThirdParty, "Disable")
    test.equal(lspconfig.sumneko_lua.get_options().settings.Lua.workspace.checkThirdParty, "Ask")
  end)
end)
