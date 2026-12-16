local test = require "core.test"
local config = require "core.config"
local Doc = require "core.doc"
local lsp = require "plugins.lsp"
local Server = require "plugins.lsp.server"
local json = require "plugins.lsp.json"
local protocol = require "plugins.lsp.protocol"
local util = require "plugins.lsp.util"

local function make_server(sync_kind, incremental)
  local writes = {}
  local server = setmetatable({
    initialized = true,
    capabilities = { textDocumentSync = { change = sync_kind } },
    incremental_changes = incremental,
    raw_list = {},
    notification_list = {},
    request_list = {},
    response_list = {},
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
  lsp.servers.test_sync = { file_patterns = { "%.md$" } }
  lsp.servers_running.test_sync = server
  return server, writes
end

local function make_doc(name, text)
  local doc = Doc()
  doc:insert(1, 1, text or "initial")
  doc.filename = "/tmp/lsp-sync-" .. name .. ".md"
  doc.abs_filename = doc.filename
  doc.lsp_open = true
  return doc
end

local function edit(doc, text, completion)
  doc:insert(1, 1, text)
  -- The input handler calls update_document again to request completion.
  lsp.update_document(doc, completion)
end

local function resume(co)
  local ok, err = coroutine.resume(co)
  assert(ok, err)
end

local function finish(co)
  while coroutine.status(co) ~= "dead" do resume(co) end
end

local function send(server)
  local co = coroutine.create(function() server:process_raw() end)
  finish(co)
end

local function send_notification(server)
  finish(coroutine.create(function() server:process_notifications() end))
end

local function messages(writes)
  local wire, result = table.concat(writes), {}
  while #wire > 0 do
    local size, body_start = wire:match("^Content%-Length: (%d+)\r\n\r\n()")
    assert(size, "invalid LSP frame")
    local body_end = body_start + tonumber(size) - 1
    assert(body_end <= #wire, "incomplete LSP frame")
    result[#result + 1] = assert(json.decode(wire:sub(body_start, body_end)))
    wire = wire:sub(body_end + 1)
  end
  return result
end

local function shadow_doc(doc)
  local shadow = Doc()
  shadow.lines = { unpack(doc.lines) }
  return shadow
end

local function replay(shadow, message)
  for _, change in ipairs(message.params.contentChanges) do
    if change.range then
      local start, stop = change.range.start, change.range["end"]
      local line1, line2 = start.line + 1, stop.line + 1
      local col1 = util.doc_utf16_to_utf8(shadow, line1, start.character + 1)
      local col2 = util.doc_utf16_to_utf8(shadow, line2, stop.character + 1)
      shadow:remove(line1, col1, line2, col2)
      shadow:insert(line1, col1, change.text)
    else
      shadow:remove(1, 1, #shadow.lines, #shadow.lines[#shadow.lines])
      shadow:insert(1, 1, change.text:sub(1, -2))
    end
  end
end

local function select_words(doc)
  doc.selections = {}
  for line, text in ipairs(doc.lines) do
    local from = 1
    while true do
      local first, last = text:find("core", from, true)
      if not first then break end
      for _, value in ipairs({ line, last + 1, line, first }) do
        doc.selections[#doc.selections + 1] = value
      end
      from = last + 1
    end
  end
  doc:clear_undo_redo()
end

test.describe("LSP document synchronization", function()
  local saved
  test.before_each(function()
    saved = {
      servers = lsp.servers,
      running = lsp.servers_running,
      signature = lsp.request_signature,
      to_utf16 = util.doc_utf8_to_utf16,
      get_time = system.get_time,
      merge_timeout = config.undo_merge_timeout
    }
    lsp.servers, lsp.servers_running = {}, {}
    config.undo_merge_timeout = 10
  end)
  test.after_each(function()
    lsp.servers = saved.servers
    lsp.servers_running = saved.running
    lsp.request_signature = saved.signature
    util.doc_utf8_to_utf16 = saved.to_utf16
    system.get_time = saved.get_time
    config.undo_merge_timeout = saved.merge_timeout
  end)

  test.test("unhandled files and stopped servers skip position conversion", function()
    for _, filename in ipairs { false, "/tmp/lsp-sync-inactive.md", "/tmp/lsp-sync-inactive.lua" } do
      for _, initialized in ipairs { false, true } do
        lsp.servers, lsp.servers_running = {}, {}
        local doc = Doc()
        if filename then doc.filename, doc.abs_filename = filename, filename end
        if initialized then
          lsp.servers.other = { file_patterns = { "%.c$" } }
          lsp.servers_running.other = { initialized = true, capabilities = {} }
        end
        doc.lsp_open = true
        util.doc_utf8_to_utf16 = function() error("unnecessary conversion") end
        doc:insert(1, 1, "some text")
        doc:remove(1, 1, 1, 3)
        test.equal(doc.lines[1], "me text\n")
        test.is_nil(doc.lsp_changes)
        doc.filename = nil
        doc:on_close()
      end
    end
  end)

  test.test("an initialized server retains edits while document opening is pending", function()
    local server = make_server(protocol.TextDocumentSyncKind.Incremental)
    local doc = make_doc("pending")
    doc.lsp_open = false
    doc:insert(1, 1, "new ")
    test.equal(#doc.lsp_changes[server], 1)
    test.equal(doc.lsp_changes[server][1].range.start.character, 0)
    test.equal(doc.lsp_changes[server][1].text, "new ")
  end)

  test.test("long-line incremental ranges use pre-edit UTF-16 positions", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Incremental)
    local doc = make_doc("long-unicode", ("a"):rep(6000) .. "\195\169\240\159\153\130tail")
    local shadow = shadow_doc(doc)
    util.doc_utf8_to_utf16(doc, 1, #doc.lines[1])
    doc:insert(1, 6007, "x\nnew ")
    send_notification(server)
    local first = messages(writes)[1]
    test.equal(first.params.contentChanges[1].range.start.character, 6003)
    replay(shadow, first)
    test.equal(table.concat(shadow.lines), table.concat(doc.lines))
    doc:remove(1, 6001, 2, 5)
    send_notification(server)
    local second = messages(writes)[2]
    test.equal(second.params.contentChanges[1].range.start.character, 6000)
    test.equal(second.params.contentChanges[1].range["end"].character, 4)
    replay(shadow, second)
    test.equal(table.concat(shadow.lines), table.concat(doc.lines))
  end)

  test.test("full sync serializes only the latest queued document snapshot", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Full)
    local doc = make_doc("latest")
    edit(doc, "first ")
    test.equal(#writes, 0)
    test.equal(type(server.raw_list[1].raw_data), "function")
    edit(doc, "second ")
    edit(doc, 'quotes " slash \\ tab\t newline\n control\1 ')
    test.equal(#server.raw_list, 1)
    local expected, version = table.concat(doc.lines), doc.lsp_version
    send(server)
    local sent = messages(writes)
    test.equal(#sent, 1)
    test.equal(sent[1].method, "textDocument/didChange")
    test.equal(sent[1].params.textDocument.uri, util.touri(doc.abs_filename))
    test.equal(sent[1].params.textDocument.version, version)
    test.equal(sent[1].params.contentChanges[1].text, expected)
    test.is_nil(doc.lsp_changes[server])
  end)

  test.test("full sync preserves and coalesces edits made during a send", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Full)
    local doc = make_doc("inflight", ("long document\n"):rep(2000))
    edit(doc, "first ")
    local first_text, first_version = table.concat(doc.lines), doc.lsp_version
    local co = coroutine.create(function() server:process_raw() end)
    resume(co)
    test.equal(coroutine.status(co), "suspended")
    test.is_nil(doc.lsp_changes[server])
    for index = 1, 5 do edit(doc, tostring(index)) end
    test.equal(#server.raw_list, 2)
    local next_changes = doc.lsp_changes[server]
    finish(co)
    test.equal(#server.raw_list, 1)
    test.equal(doc.lsp_changes[server], next_changes)
    local expected, version = table.concat(doc.lines), doc.lsp_version
    send(server)
    local sent = messages(writes)
    test.equal(#sent, 2)
    test.equal(sent[1].params.textDocument.version, first_version)
    test.equal(sent[1].params.contentChanges[1].text, first_text)
    test.equal(sent[2].params.textDocument.version, version)
    test.equal(sent[2].params.contentChanges[1].text, expected)
  end)

  test.test("full sync keeps pending snapshots for different documents", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Full)
    local first, second = make_doc("one"), make_doc("two")
    edit(first, "A")
    edit(second, "B")
    edit(first, "C")
    test.equal(#server.raw_list, 2)
    send(server)
    send(server)
    local sent = messages(writes)
    test.equal(#sent, 2)
    test.equal(sent[1].params.textDocument.uri, util.touri(first.abs_filename))
    test.equal(sent[1].params.contentChanges[1].text, table.concat(first.lines))
    test.equal(sent[2].params.textDocument.uri, util.touri(second.abs_filename))
    test.equal(sent[2].params.contentChanges[1].text, table.concat(second.lines))
  end)

  test.test("completion waits for the current full sync snapshot", function()
    local server = make_server(protocol.TextDocumentSyncKind.Full)
    local doc = make_doc("completion")
    local completions = 0
    lsp.request_signature = function() completions = completions + 1 end
    edit(doc, "A", true)
    local co = coroutine.create(function() server:process_raw() end)
    resume(co)
    test.equal(completions, 0)
    edit(doc, "B", true)
    finish(co)
    test.equal(completions, 0)
    send(server)
    test.equal(completions, 1)
  end)

  for _, incremental in ipairs({ false, true }) do
    test.test(incremental and "forced incremental sync retains its ranges"
      or "incremental sync retains its ranges", function()
      local kind = incremental and protocol.TextDocumentSyncKind.Full
        or protocol.TextDocumentSyncKind.Incremental
      local server, writes = make_server(kind, incremental)
      local doc = make_doc("incremental")
      edit(doc, "A")
      edit(doc, "B")
      test.equal(#server.raw_list, 0)
      test.equal(#server.notification_list, 1)
      test.equal(type(server.notification_list[1].params), "function")
      send_notification(server)
      local changes = messages(writes)[1].params.contentChanges
      test.equal(#changes, 2)
      test.equal(changes[1].text, "A")
      test.equal(changes[2].text, "B")
      test.equal(changes[1].range.start.character, 0)
      test.equal(changes[2].range.start.character, 0)
    end)
  end

  test.test("incremental sync coalesces by URI, not just method", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Incremental)
    local first, second = make_doc("one"), make_doc("two")
    local first_shadow, second_shadow = shadow_doc(first), shadow_doc(second)
    edit(first, "A")
    edit(second, "B")
    edit(first, "C")
    test.equal(#server.notification_list, 2)
    send_notification(server)
    send_notification(server)
    local sent = messages(writes)
    test.equal(sent[1].params.textDocument.uri, util.touri(first.abs_filename))
    test.equal(sent[2].params.textDocument.uri, util.touri(second.abs_filename))
    replay(first_shadow, sent[1])
    replay(second_shadow, sent[2])
    test.equal(table.concat(first_shadow.lines), table.concat(first.lines))
    test.equal(table.concat(second_shadow.lines), table.concat(second.lines))
  end)

  for _, kind in ipairs({ protocol.TextDocumentSyncKind.Full,
    protocol.TextDocumentSyncKind.Incremental }) do
    test.test("multicaret undo and redo bypass throttling, sync kind " .. kind, function()
      local server, writes = make_server(kind)
      -- Non-ASCII BMP and supplementary-plane characters before each range.
      local doc = make_doc("undo", "\195\169 \240\159\152\128 core core\ncore\n")
      local shadow = shadow_doc(doc)
      local original = table.concat(doc.lines)
      select_words(doc)
      local selections = json.encode(doc.selections)
      local pump = kind == protocol.TextDocumentSyncKind.Full and send or send_notification
      local version = 0
      local function sync()
        pump(server)
        local sent = messages(writes)
        local latest = sent[#sent]
        test.equal(latest.params.textDocument.version, doc.lsp_version)
        test.equal(doc.lsp_version > version, true)
        version = doc.lsp_version
        replay(shadow, latest)
        test.equal(table.concat(shadow.lines), table.concat(doc.lines))
        test.is_nil(doc.lsp_changes[server])
      end
      for _, action in ipairs({
        function() doc:text_input("\206\187\240\159\152\128\n") end,
        function() doc:undo() end,
        function() doc:redo() end,
        function() doc:undo() end
      }) do
        server.hitrate_list.request = {
          count = server.requests_per_second, timestamp = os.time() + 60
        }
        action()
        sync()
        test.equal(server:push_request("textDocument/completion", { params = {} }), false)
        test.equal(server:push_notification("optional", { params = {} }), false)
      end
      test.equal(table.concat(doc.lines), original)
      test.equal(json.encode(doc.selections), selections)
    end)
  end

  test.test("disabled sync invalidates stale results without keeping edits", function()
    local server = make_server(protocol.TextDocumentSyncKind.None, true)
    local doc = make_doc("disabled")
    edit(doc, "A")
    edit(doc, "B")
    test.equal(doc.lsp_version, 2)
    test.is_nil(doc.lsp_changes)
    test.equal(#server.notification_list + #server.raw_list, 0)
  end)

  test.test("bulk multiline changes replace only affected lines across undo and redo", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Incremental)
    local doc = make_doc("bulk", "prefix\n" .. ("\195\169 \240\159\152\128 core core\n"):rep(260) .. "suffix")
    local shadow = shadow_doc(doc)
    select_words(doc)
    for _, action in ipairs({
      function() doc:text_input("x\ny") end,
      function() doc:undo() end,
      function() doc:redo() end
    }) do
      action()
      test.equal(#server.notification_list, 1)
      send_notification(server)
      local sent = messages(writes)
      local message = sent[#sent]
      local changes = message.params.contentChanges
      test.equal(#changes, 1)
      test.equal(changes[1].range.start.line, 1)
      test.equal(changes[1].range["end"].line, #shadow.lines - 1)
      test.equal(message.params.textDocument.version, doc.lsp_version)
      replay(shadow, message)
      test.equal(table.concat(shadow.lines), table.concat(doc.lines))
    end
  end)

  test.test("forced incremental sync handles a bulk edit through the final newline", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Full, true)
    local doc = make_doc("last", "keep\nlast")
    for i = 1, 1024 do doc:insert(2, 1, "X") end
    send_notification(server)
    local changes = messages(writes)[1].params.contentChanges
    test.equal(#changes, 1)
    test.equal(changes[1].range.start.line, 1)
    test.equal(changes[1].range["end"].line, 2)
    test.equal(changes[1].range["end"].character, 0)
    test.equal(changes[1].text, doc.lines[2])
  end)

  test.test("undo during a partial incremental write preserves separate batches", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Incremental)
    local doc = make_doc("partial", "core core\ncore\n")
    local original = table.concat(doc.lines)
    local shadow = shadow_doc(doc)
    select_words(doc)
    doc:text_input("replacement")
    local first_changes = doc.lsp_changes[server]
    local first_version = doc.lsp_version
    local calls, blocked = 0, true
    server.transport.write = function(_, data)
      calls = calls + 1
      if calls > 1 and blocked then return 0 end
      local count = math.min(17, #data)
      writes[#writes + 1] = data:sub(1, count)
      return count
    end
    local co = coroutine.create(function() server:process_notifications() end)
    resume(co)
    test.equal(coroutine.status(co), "suspended")
    test.is_nil(doc.lsp_changes[server])
    doc:undo()
    local undo_changes = doc.lsp_changes[server]
    test.equal(#first_changes, 6)
    test.equal(#undo_changes, 6)
    test.equal(#server.notification_list, 2)
    for i = 1, 30 do resume(co) end
    test.equal(#writes, 1)
    test.equal(coroutine.status(co), "suspended")
    blocked = false
    finish(co)
    test.equal(doc.lsp_changes[server], undo_changes)
    send_notification(server)
    local sent = messages(writes)
    test.equal(#sent, 2)
    test.equal(#sent[1].params.contentChanges, 6)
    test.equal(#sent[2].params.contentChanges, 6)
    test.equal(sent[1].params.textDocument.version, first_version)
    test.equal(sent[2].params.textDocument.version, doc.lsp_version)
    replay(shadow, sent[1])
    replay(shadow, sent[2])
    test.equal(table.concat(shadow.lines), original)
    test.equal(table.concat(doc.lines), original)
    test.is_nil(doc.lsp_changes[server])
  end)

  for _, kind in ipairs({ "stdio", "tcp" }) do
    test.test(kind .. " resumes a blocked full snapshot without interleaving frames", function()
      local server, writes = make_server(protocol.TextDocumentSyncKind.Full)
      local blocked, completed = true, 0
      local endpoint = {
        running = function() return true end,
        get_status = function() return "success" end,
        write = function(_, data)
          if blocked and #writes > 0 then return 0 end
          local bytes = blocked and 17 or #data
          writes[#writes + 1] = data:sub(1, bytes)
          return bytes
        end
      }
      server.transport = setmetatable({
        startup_ok = true, [kind == "tcp" and "socket" or "proc"] = endpoint
      }, require("plugins.lsp.transport." .. kind))
      lsp.request_signature = function() completed = completed + 1 end
      local doc = make_doc("stream", ("a"):rep(131070) .. "\240\159\152\128\n\t\\\"\1")
      edit(doc, "A", true)
      local snapshot = table.concat(doc.lines)
      local co = coroutine.create(function() server:process_raw() end)
      resume(co)
      test.equal(#writes, 0)
      edit(doc, "B", true)
      for i = 1, 32 do resume(co) end
      test.equal(#writes, 1)
      test.equal(completed, 0)
      server:push_notification("other", { params = {} })
      send_notification(server)
      test.equal(#writes, 1)
      blocked = false
      finish(co)
      test.equal(completed, 0)
      send_notification(server)
      send(server)
      local sent = messages(writes)
      test.equal(#sent, 3)
      test.equal(sent[1].params.contentChanges[1].text, snapshot)
      test.equal(sent[2].method, "other")
      test.equal(sent[3].params.contentChanges[1].text, table.concat(doc.lines))
      test.equal(completed, 1)
    end)
  end

  test.test("a stalled writer shuts down once without replaying or completing", function()
    local server = make_server(protocol.TextDocumentSyncKind.Incremental)
    local now, writes, shutdowns = 0, 0, 0
    server.work_progress = {}
    server.transport.stop = function() end
    server.transport.write = function()
      writes = writes + 1
      return writes == 1 and 7 or 0
    end
    function server:on_shutdown() shutdowns = shutdowns + 1 end
    server:push_notification("test", {
      params = {}, callback = function() error("incomplete notification") end
    })
    system.get_time = function() return now end
    local co = coroutine.create(function() server:process_notifications() end)
    resume(co)
    test.ok(server.writing)
    now = 61
    resume(co)
    test.equal(coroutine.status(co), "dead")
    test.not_ok(server.writing)
    test.equal(#server.notification_list, 0)
    test.equal(server.shutdown_reason, "transport write timed out")
    server:process_notifications()
    test.equal(shutdowns, 1)
    test.equal(writes, 3)
  end)

  test.test("incremental completion ignores stale in-flight versions", function()
    local server = make_server(protocol.TextDocumentSyncKind.Incremental)
    local doc = make_doc("incremental-completion")
    local count, blocked = 0, true
    lsp.request_signature = function() count = count + 1 end
    server.transport.write = function(_, data) return blocked and 0 or #data end
    edit(doc, "A", true)
    local co = coroutine.create(function() server:process_notifications() end)
    resume(co)
    edit(doc, "B", true)
    blocked = false
    finish(co)
    test.equal(count, 0)
    send_notification(server)
    test.equal(count, 1)
  end)

  test.test("verbose deferred notifications evaluate params only at serialization", function()
    local server, writes = make_server(protocol.TextDocumentSyncKind.Incremental)
    local calls, blocked = 0, true
    server.verbose, server.log = true, function() end
    server.transport.write = function(_, data)
      if blocked then return 0 end
      writes[#writes + 1] = data
      return #data
    end
    local function params()
      calls = calls + 1
      return { value = calls }
    end
    server:push_notification("test", { params = params, overwrite = true })
    server:push_notification("test", { params = params, overwrite = true })
    test.equal(calls, 0)
    test.equal(#server.notification_list, 1)
    local co = coroutine.create(function() server:process_notifications() end)
    resume(co)
    resume(co)
    test.equal(calls, 1)
    blocked = false
    finish(co)
    test.equal(calls, 1)
    test.equal(messages(writes)[1].params.value, 1)
  end)
end)
