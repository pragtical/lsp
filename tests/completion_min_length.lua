local test = require "core.test"
local core = require "core"
local command = require "core.command"
local config = require "core.config"
local Doc = require "core.doc"
local RootView = require "core.rootview"
local autocomplete = require "plugins.autocomplete"
local lsp = require "plugins.lsp"
local Server = require "plugins.lsp.server"
local listbox = require "plugins.lsp.listbox"
local protocol = require "plugins.lsp.protocol"

local function set_text(context, text)
  local doc = context.doc
  doc:remove(1, 1, #doc.lines, #doc.lines[#doc.lines])
  doc:insert(1, 1, text)
  doc:set_selection(1, #text + 1)
end

local function prime_cache()
  autocomplete.open()
  autocomplete.close()
end

local function request(context, forced, opts)
  local line, col = context.doc:get_selection()
  lsp.request_completion(context.doc, line, col, forced, opts)
end

local function respond(context, label)
  context.requests[1].callback(context.server, {
    result = {
      { label = label or autocomplete.get_partial_symbol() .. "Candidate",
        kind = protocol.CompletionItemKind.Variable }
    }
  })
end

test.describe("LSP completion triggers", function()
  test.before_each(function(context)
    context.saved = {
      root = core.root_view, active = core.active_view, last = core.last_active_view,
      next = core.next_active_view, docs = core.docs, cwd = system.getcwd(),
      servers = lsp.servers, running = lsp.servers_running,
      update_document = lsp.update_document,
      min_len = config.plugins.autocomplete.min_len,
      transitions = config.transitions, in_trigger = lsp.in_trigger,
      user_typed = lsp.user_typed, map = autocomplete.map,
      manual_map = autocomplete.map_manually,
      window_size = { system.get_window_size(core.window) }
    }
    autocomplete.close()
    listbox.hide()
    autocomplete.map, autocomplete.map_manually = {}, {}
    lsp.servers, lsp.servers_running = {}, {}
    lsp.in_trigger = false
    config.plugins.autocomplete.min_len = 3
    config.transitions = false
    system.set_window_size(core.window, 900, 600, 0, 0)
    context.root = RootView()
    core.root_view = context.root
    context.root.size.x, context.root.size.y = 900, 600
    context.root.root_node.is_primary_node = true
    local doc = Doc()
    doc.filename, doc.abs_filename = "/tmp/lsp-completion.lua", "/tmp/lsp-completion.lua"
    doc.lsp_open = true
    doc.disable_symbols = true
    context.doc, core.docs = doc, { doc }
    context.view = context.root:open_doc(doc)
    context.root:update()
    context.requests = {}
    context.server = {
      name = "completion-min-length",
      file_patterns = { "%.lua$" },
      initialized = true,
      capabilities = {
        completionProvider = { triggerCharacters = { ".", ":" } },
        textDocumentSync = { change = protocol.TextDocumentSyncKind.None }
      },
      get_completion_item_kind = Server.get_completion_item_kind,
      push_request = function(_, method, item)
        test.equal(method, "textDocument/completion")
        context.requests[#context.requests + 1] = item
        return true
      end
    }
    lsp.servers = { completion_test = { file_patterns = { "%.lua$" } } }
    lsp.servers_running = { completion_test = context.server }
    prime_cache()
  end)

  test.after_each(function(context)
    autocomplete.close()
    listbox.hide()
    local saved = context.saved
    core.root_view, core.active_view = saved.root, saved.active
    core.last_active_view, core.next_active_view, core.docs = saved.last, saved.next, saved.docs
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    lsp.update_document = saved.update_document
    lsp.in_trigger, lsp.user_typed = saved.in_trigger, saved.user_typed
    autocomplete.map, autocomplete.map_manually = saved.map, saved.manual_map
    config.plugins.autocomplete.min_len = saved.min_len
    config.transitions = saved.transitions
    system.set_window_size(core.window, table.unpack(saved.window_size))
    system.chdir(saved.cwd)
  end)

  for _, case in ipairs({
    { min_len = 1, text = "a", expected = 1 },
    { min_len = 3, text = "ab", expected = 0 },
    { min_len = 3, text = "abc", expected = 1 },
    { min_len = 10, text = "abcdefghi", expected = 0 },
    { min_len = 10, text = "abcdefghij", expected = 1 }
  }) do
    test.test("checks prefix " .. case.text .. " against minimum " .. case.min_len, function(context)
      config.plugins.autocomplete.min_len = case.min_len
      set_text(context, case.text)
      prime_cache()

      request(context)

      test.equal(#context.requests, case.expected)
      if case.expected == 1 then respond(context) end
      test.equal(autocomplete.is_open(), case.expected == 1)
    end)
  end

  for _, text in ipairs({ "object.", "object:" }) do
    test.test("automatic trigger " .. text .. " bypasses the minimum", function(context)
      config.plugins.autocomplete.min_len = 10
      set_text(context, text)
      prime_cache()

      request(context)

      test.equal(#context.requests, 1)
      test.equal(context.requests[1].params.context.triggerKind,
        protocol.CompletionTriggerKind.TriggerCharacter)
      test.equal(context.requests[1].params.context.triggerCharacter, text:sub(-1))
      config.plugins.autocomplete.min_len = 20
      respond(context, "member")
      test.ok(autocomplete.is_open())
    end)
  end

  test.test("trigger characters retain their context with a cached long prefix", function(context)
    set_text(context, "longprefix")
    prime_cache()
    set_text(context, "object.")
    test.ok(autocomplete.can_complete())

    request(context)

    test.equal(#context.requests, 1)
    test.equal(context.requests[1].params.context.triggerKind,
      protocol.CompletionTriggerKind.TriggerCharacter)
    test.equal(context.requests[1].params.context.triggerCharacter, ".")
  end)

  test.test("moving the caret discards a pending automatic response", function(context)
    set_text(context, "object.")
    prime_cache()
    request(context)
    test.equal(#context.requests, 1)

    context.doc:set_selection(1, 3)
    respond(context, "member")

    test.not_ok(autocomplete.is_open())
    test.not_ok(lsp.in_trigger)
  end)

  test.test("new server trigger characters take effect without restarting", function(context)
    set_text(context, "object/")
    prime_cache()
    request(context)
    test.equal(#context.requests, 0)

    context.server.capabilities.completionProvider.triggerCharacters = { "/" }
    request(context)
    test.equal(#context.requests, 1)
    respond(context, "member")

    test.ok(autocomplete.is_open())
  end)

  test.test("unregistered punctuation does not bypass the minimum", function(context)
    set_text(context, "object/")
    prime_cache()

    request(context)

    test.equal(#context.requests, 0)
    test.not_ok(autocomplete.is_open())
  end)

  for _, name in ipairs({ "lsp:complete", "autocomplete:open" }) do
    test.test("manual command " .. name .. " bypasses the minimum", function(context)
      set_text(context, "a")
      prime_cache()

      test.ok(command.perform(name))

      test.equal(#context.requests, 1)
      respond(context)
      test.ok(autocomplete.is_open())
    end)
    test.test("manual command " .. name .. " works after unregistered punctuation", function(context)
      set_text(context, "object/")
      prime_cache()

      test.ok(command.perform(name))

      test.equal(#context.requests, 1)
      respond(context, "member")
      test.ok(autocomplete.is_open())
    end)
  end

  test.test("manual member completion retains its trigger context", function(context)
    set_text(context, "object.")
    prime_cache()

    request(context, true)

    test.equal(#context.requests, 1)
    test.equal(context.requests[1].params.context.triggerKind,
      protocol.CompletionTriggerKind.TriggerCharacter)
    test.equal(context.requests[1].params.context.triggerCharacter, ".")
    respond(context, "member")
    test.ok(autocomplete.is_open())
    test.ok(lsp.in_trigger)
    autocomplete.close()
    test.not_ok(lsp.in_trigger)
  end)

  test.test("completion selection retriggers member completion", function(context)
    set_text(context, "obj")
    prime_cache()
    request(context, true)
    test.equal(#context.requests, 1)
    context.requests[1].callback(context.server, {
      result = { {
        label = "object.",
        kind = protocol.CompletionItemKind.Variable,
        textEdit = {
          range = {
            start = { line = 0, character = 0 },
            ["end"] = { line = 0, character = 3 }
          },
          newText = "object."
        }
      } }
    })
    local retriggered = false
    local original = lsp.update_document
    lsp.update_document = function(doc, complete)
      if complete then retriggered = true; return end
      return original(doc, complete)
    end
    local item = autocomplete.map_manually[context.server.name].items[1]

    item.onselect(1, item)

    test.equal(context.doc.lines[1], "object.\n")
    test.ok(retriggered)
  end)

  test.test("does not show a response in a different document", function(context)
    set_text(context, "abc")
    prime_cache()
    request(context)
    test.equal(#context.requests, 1)

    local other = Doc()
    other:insert(1, 1, "xyz")
    other:set_selection(1, 4)
    context.root:open_doc(other)
    respond(context, "xyzCandidate")

    test.not_ok(autocomplete.is_open())
  end)

  test.test("manual completion works in an empty document", function(context)
    request(context, true)
    test.equal(#context.requests, 1)

    respond(context, "candidate")

    test.ok(autocomplete.is_open())
  end)

  test.test("manual completion keeps the empty-result fallback", function(context)
    local empty = 0
    request(context, true, { on_empty = function() empty = empty + 1 end })
    test.equal(#context.requests, 1)

    context.requests[1].callback(context.server, { result = {} })

    test.equal(empty, 1)
    test.not_ok(autocomplete.is_open())
  end)
end)
