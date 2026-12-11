local test = require "core.test"
local Doc = require "core.doc"
local lsp = require "plugins.lsp"
local Server = require "plugins.lsp.server"
local diagnostics = require "plugins.lsp.diagnostics"
local json = require "plugins.lsp.json"
local protocol = require "plugins.lsp.protocol"
local util = require "plugins.lsp.util"

test.describe("LSP JSON array encoding", function()
  test.test("distinguishes empty arrays from empty objects", function()
    test.equal(json.encode({}), "{}")
    test.equal(json.encode(json.array()), "[]")
    test.equal(json.encode({ diagnostics = json.array() }), '{"diagnostics":[]}')
    test.equal(json.encode(json.array({ {} })), "[{}]")
  end)

  test.test("preserves populated arrays", function()
    test.equal(json.encode(json.array({ 1, "two", json.null })), '[1,"two",null]')
    test.equal(json.encode({ 1, "two", json.null }), '[1,"two",null]')
  end)

  test.test("retains array encoding when a list becomes empty", function()
    local items = json.array()
    items[1] = true
    test.equal(json.encode(items), "[true]")
    table.remove(items)
    test.equal(json.encode(items), "[]")
  end)

  test.test("rejects invalid and circular arrays", function()
    test.error(function()
      json.encode(json.array({ [1] = true, named = true }))
    end, "invalid table: mixed or invalid key types")
    test.error(function()
      json.encode(json.array({ [2] = true }))
    end, "invalid table: sparse array")
    local items = json.array()
    items[1] = items
    test.error(function() json.encode(items) end, "circular reference")
  end)
end)

local function diagnostic(line, message)
  return {
    range = {
      start = { line = line, character = 0 },
      ["end"] = { line = line, character = 4 }
    },
    message = message,
    severity = protocol.DiagnosticSeverity.Warning,
    code = "test-diagnostic",
    data = { token = "preserve-server-data" }
  }
end

test.describe("LSP code action request serialization", function()
  local saved, server, doc, writes
  test.before_each(function()
    saved = {
      servers = lsp.servers, running = lsp.servers_running,
      diagnostic_list = diagnostics.list, diagnostic_count = diagnostics.count
    }
    doc = Doc()
    doc:insert(1, 1, "void first() {}\nvoid second() {}\n")
    doc.filename = "/tmp/lsp-code-action.dart"
    doc.abs_filename, doc.lsp_open = doc.filename, true
    writes = {}
    server = setmetatable({
      name = "dart-test",
      initialized = true,
      capabilities = { codeActionProvider = true },
      current_request = 1,
      request_list = {},
      hitrate_list = {},
      requests_per_second = 1000,
      transport = {
        update = function() end,
        is_starting = function() return false end,
        is_running = function() return true end,
        write = function(_, data)
          writes[#writes + 1] = data
          return #data
        end
      }
    }, Server)
    lsp.servers = { dart_test = { file_patterns = { "%.dart$" } } }
    lsp.servers_running = { dart_test = server }
    diagnostics.list, diagnostics.count = {}, 0
  end)
  test.after_each(function()
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    diagnostics.list, diagnostics.count = saved.diagnostic_list, saved.diagnostic_count
  end)

  local function request()
    lsp.request_code_actions(doc, 1, 1, 1, 5)
    test.equal(#server.request_list, 1)
    local co = coroutine.create(function() server:process_requests() end)
    while coroutine.status(co) ~= "dead" do
      local ok, err = coroutine.resume(co)
      assert(ok, err)
    end
    local wire = table.concat(writes)
    local length, body_start = wire:match("^Content%-Length: (%d+)\r\n\r\n()")
    test.ok(body_start, "missing LSP frame")
    local body = wire:sub(body_start)
    test.equal(#body, tonumber(length))
    local message = assert(json.decode(body))
    test.equal(message.method, "textDocument/codeAction")
    test.equal(message.params.textDocument.uri, util.touri(doc.abs_filename))
    test.equal(message.params.context.triggerKind, protocol.CodeActionTriggerKind.Invoked)
    return body, message.params.context.diagnostics
  end

  test.test("sends a JSON list when the document has no diagnostics", function()
    local body, items = request()
    test.equal(body:match('"diagnostics":(%b[])'), "[]")
    test.equal(#items, 0)
  end)

  test.test("sends an empty JSON list when diagnostics do not overlap", function()
    diagnostics.add(doc.filename, { diagnostic(1, "other line") })
    local body, items = request()
    test.equal(body:match('"diagnostics":(%b[])'), "[]")
    test.equal(#items, 0)
  end)

  test.test("preserves overlapping diagnostics and their server data", function()
    local expected = diagnostic(0, "current line")
    diagnostics.add(doc.filename, { expected, diagnostic(1, "other line") })
    local body, items = request()
    test.ok(body:match('"diagnostics":%['))
    test.same(items, { expected })
  end)
end)
