local test = require "core.test"

-- The tests load the plugin from this checkout, whatever folder holds it,
-- rather than from the copy installed in the user's plugins folder.
local plugin_root = debug.getinfo(1, "S").source:sub(2)
  :match("^(.*)[/\\]tests[/\\][^/\\]+$")
table.insert(package.loaders or package.searchers, 2, function(name)
  local module = name:match("^plugins%.lsp%.(.+)$")
  if not module then return nil end
  local path = plugin_root .. PATHSEP .. module:gsub("%.", PATHSEP) .. ".lua"
  return loadfile(path) or ("\n\tno file '" .. path .. "'")
end)

local json = require "plugins.lsp.json"
local messagerequest = require "plugins.lsp.messagerequest"

local function find_marked(options, mark)
  for _, option in ipairs(options) do
    if option[mark] then return option end
  end
  return nil
end

local function wire_result(option)
  return json.encode({
    jsonrpc = "2.0", id = 4, result = messagerequest.reply(option),
  })
end

test.describe("lsp message request", function()
  test.it("makes one button per action, in order, then Dismiss", function()
    local options = messagerequest.options({
      { title = "Reload" }, { title = "Ignore" },
    })

    test.equal(#options, 3)
    test.equal(options[1].text, "Reload")
    test.equal(options[2].text, "Ignore")
    test.equal(options[3].text, "Dismiss")
  end)

  test.it("sends the chosen action back whole", function()
    local action = { title = "Open log", log_id = 12 }
    local options = messagerequest.options({ action })

    local reply = messagerequest.reply(options[1])
    test.ok(reply == action, "the server's own action table is returned")
    test.equal(reply.log_id, 12)
  end)

  test.it("dismisses on Escape and sends a null result", function()
    local options = messagerequest.options({ { title = "Reload" } })
    local escape_choice = find_marked(options, "default_no")

    test.equal(escape_choice.text, "Dismiss")
    test.is_nil(find_marked(options, "default_yes"), "no action is pre-chosen")
    test.match(wire_result(escape_choice), '"result":null')
  end)

  test.it("offers one OK button when there are no actions", function()
    local options = messagerequest.options(nil)

    test.equal(#options, 1)
    test.equal(options[1].text, "OK")
    test.ok(options[1].default_yes and options[1].default_no,
      "Enter, Y, N and Escape all choose it")
    test.match(wire_result(options[1]), '"result":null')
  end)

  test.it("leaves out an action without a title", function()
    test.equal(#messagerequest.options({ { label = "x" }, "y" }), 1)
  end)

  test.it("names the server and the message type in the title", function()
    test.equal(messagerequest.title("gopls", 2), "gopls: Warning")
    test.equal(messagerequest.title("gopls", nil), "gopls: Message")
  end)

  test.it("keeps questions in arrival order until taken", function()
    local waiting = messagerequest.WaitingQuestions()
    local server = { name = "gopls" }
    waiting:add(server, { id = 1 })
    waiting:add(server, { id = 2 })

    test.equal(waiting:count(), 2)
    test.equal(waiting:take_oldest().request.id, 1)
    test.equal(waiting:oldest().request.id, 2)
    test.equal(waiting:count(), 1)
  end)

  test.it("drops questions from a stopped server", function()
    local waiting = messagerequest.WaitingQuestions()
    local stopped, running = { name = "old" }, { name = "new" }
    waiting:add(stopped, { id = 1 })
    waiting:add(running, { id = 2 })
    waiting:add(stopped, { id = 3 })

    waiting:forget_stopped(function(server) return server == running end)

    test.equal(waiting:count(), 1)
    test.equal(waiting:oldest().request.id, 2)
  end)

  test.it("gives nothing when no question waits", function()
    local waiting = messagerequest.WaitingQuestions()

    test.is_nil(waiting:take_oldest())
    test.equal(waiting:count(), 0)
  end)
end)
