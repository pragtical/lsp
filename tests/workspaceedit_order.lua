local test = require "core.test"
local core = require "core"
local config = require "core.config"
local Doc = require "core.doc"
local lsp = require "plugins.lsp"
local Server = require "plugins.lsp.server"
local json = require "plugins.lsp.json"
local workspaceedit = require "plugins.lsp.workspaceedit"

local function edit(line1, col1, line2, col2, text)
  return {
    range = {
      start = { line = line1, character = col1 },
      ["end"] = { line = line2, character = col2 }
    },
    newText = text
  }
end

local function document(text)
  local doc = Doc()
  doc:insert(1, 1, text)
  doc:clear_undo_redo()
  return doc
end

test.describe("LSP text edit ordering", function()
  local server = { capabilities = {} }
  for _, order in ipairs({ { 1, 2, 3 }, { 1, 3, 2 }, { 2, 1, 3 },
    { 2, 3, 1 }, { 3, 1, 2 }, { 3, 2, 1 } }) do
    test.test("original positions survive edit order " .. table.concat(order), function()
      local doc = document("a--b--c")
      local source = { edit(0, 0, 0, 1, "AA"), edit(0, 3, 0, 4, "CCC"), edit(0, 6, 0, 7, "Z") }
      local edits = { source[order[1]], source[order[2]], source[order[3]] }
      local before = json.encode(edits)
      test.ok(workspaceedit.apply_text_edits(server, doc, edits))
      test.equal(table.concat(doc.lines), "AA--CCC--Z\n")
      test.equal(json.encode(edits), before, "sorting must not mutate the server payload")
    end)
  end

  test.test("inserts at one position retain their original array order", function()
    local doc = document("ab")
    test.ok(workspaceedit.apply_text_edits(server, doc, {
      edit(0, 1, 0, 1, "first"), edit(0, 1, 0, 1, "second"), edit(0, 1, 0, 1, "third")
    }))
    test.equal(table.concat(doc.lines), "afirstsecondthirdb\n")
  end)

  test.test("same-position inserts precede a replacement", function()
    local doc = document("abcd")
    test.ok(workspaceedit.apply_text_edits(server, doc, {
      edit(0, 1, 0, 1, "X"), edit(0, 1, 0, 1, "Y"), edit(0, 1, 0, 3, "Z")
    }))
    test.equal(table.concat(doc.lines), "aXYZd\n")
  end)

  test.test("multiline inserts sharing a start retain array order", function()
    local doc = document("ab")
    test.ok(workspaceedit.apply_text_edits(server, doc, {
      edit(0, 1, 0, 1, "X\n"), edit(0, 1, 0, 1, "Y\n")
    }))
    test.equal(table.concat(doc.lines), "aX\nY\nb\n")
  end)

  test.test("mixed multiline replacements and deletions use original ranges", function()
    local doc = document("aa\nbb\ncc\ndd")
    test.ok(workspaceedit.apply_text_edits(server, doc, {
      edit(2, 0, 3, 0, ""), edit(0, 0, 1, 2, "HEAD"), edit(3, 0, 3, 2, "TAIL")
    }))
    test.equal(table.concat(doc.lines), "HEAD\nTAIL\n")
  end)

  test.test("unsorted UTF-16 edits preserve multibyte prefixes and suffixes", function()
    local emoji, accent = string.char(240, 159, 153, 130), string.char(195, 169)
    local doc = document(emoji .. "foo " .. accent .. "bar")
    test.ok(workspaceedit.apply_text_edits(server, doc, {
      edit(0, 7, 0, 10, "Y"), edit(0, 2, 0, 5, "X")
    }))
    test.equal(table.concat(doc.lines), emoji .. "X " .. accent .. "Y\n")
  end)

  test.test("annotated and insert-replace edits use the same ordering", function()
    local doc = document("foo(bar, baz)")
    local first = edit(0, 0, 0, 3, "x")
    first.annotationId = "rename"
    test.ok(workspaceedit.apply_text_edits(server, doc, {
      { insert = edit(0, 9, 0, 12, "").range, replace = edit(0, 9, 0, 12, "").range, newText = "zap" },
      first
    }))
    test.equal(table.concat(doc.lines), "x(bar, zap)\n")
  end)

  test.test("empty edits do not change the document state", function()
    local doc = document("unchanged")
    local change_id = doc:get_change_id()
    test.ok(workspaceedit.apply_text_edits(server, doc, {}))
    test.equal(doc:get_change_id(), change_id)
  end)

  test.test("shared ordering preserves repeated edit references and the source array", function()
    local first, second = edit(0, 0, 0, 0, "A"), edit(0, 0, 0, 0, "B")
    local edits = { first, second, first }
    local sorted = workspaceedit.sort_text_edits(edits)
    test.ok(sorted ~= edits)
    test.equal(sorted[1], first)
    test.equal(sorted[2], second)
    test.equal(sorted[3], first)
    test.equal(edits[2], second)
  end)

  test.test("missing edit ranges still report failure", function()
    local doc = document("unchanged")
    test.not_ok(workspaceedit.apply_text_edits(server, doc, { { newText = "missing range" } }))
    test.equal(table.concat(doc.lines), "unchanged\n")
  end)
end)

test.describe("LSP formatting response safety", function()
  test.before_each(function(context)
    context.saved = {
      servers = lsp.servers, running = lsp.servers_running,
      update = lsp.update_document, save = lsp.save_document,
      format_on_save = config.plugins.lsp.request_format_on_save,
      log = core.log_quiet, apply = workspaceedit.apply_text_edits
    }
    lsp.servers, lsp.servers_running = {}, {}
    lsp.update_document, lsp.save_document = function() end, function() end
    config.plugins.lsp.request_format_on_save = true
    context.logs = {}
    core.log_quiet = function(format, ...)
      context.logs[#context.logs + 1] = string.format(format, ...)
    end
    context.doc = document("foo(bar, baz)")
    context.filename = core.temp_filename("-lsp-format.lua")
    context.doc.filename, context.doc.abs_filename = context.filename, context.filename
    context.doc.lsp_open = true
    context.server = setmetatable({
      name = "format-test", initialized = true,
      capabilities = { documentFormattingProvider = true },
      current_request = 1, request_list = {}, notification_list = {}, raw_list = {},
      hitrate_list = {}, requests_per_second = 1000, pending_message_requests = 0,
      transport = {
        update = function() end, is_starting = function() return false end,
        is_running = function() return true end,
        write = function(_, data) return #data end
      }
    }, Server)
    lsp.servers.format = { file_patterns = { "%.lua$" } }
    lsp.servers_running.format = context.server
    function context:request(on_save)
      lsp.request_document_format(self.doc, on_save)
      return self.server.request_list[#self.server.request_list]
    end
    function context:reply(request, edits, err)
      self.server:send_response_signal({ id = request.id, result = edits, error = err })
    end
  end)

  test.after_each(function(context)
    local saved = context.saved
    lsp.servers, lsp.servers_running = saved.servers, saved.running
    lsp.update_document, lsp.save_document = saved.update, saved.save
    config.plugins.lsp.request_format_on_save = saved.format_on_save
    core.log_quiet, workspaceedit.apply_text_edits = saved.log, saved.apply
    os.remove(context.filename)
  end)

  test.test("unchanged documents receive unsorted formatting edits", function(context)
    local request = context:request(false)
    context:reply(request, { edit(0, 9, 0, 12, "zap"), edit(0, 0, 0, 3, "x") })
    test.equal(table.concat(context.doc.lines), "x(bar, zap)\n")
  end)

  test.test("typing while formatting is pending preserves the user's text", function(context)
    local request = context:request(false)
    context.doc:insert(1, 1, "new ")
    local text = table.concat(context.doc.lines)
    context:reply(request, { edit(0, 0, 0, 3, "x") })
    test.equal(table.concat(context.doc.lines), text)
  end)

  test.test("undoing an intervening edit restores a valid formatting snapshot", function(context)
    local request = context:request(false)
    context.doc:insert(1, 1, "new ")
    context.doc:undo()
    context:reply(request, { edit(0, 0, 0, 3, "x") })
    test.equal(table.concat(context.doc.lines), "x(bar, baz)\n")
  end)

  test.test("edits on a new undo branch cannot reuse an old formatting snapshot", function(context)
    context.doc:insert(1, 1, "first ")
    local request = context:request(false)
    context.doc:undo()
    context.doc:insert(1, 1, "second ")
    local text = table.concat(context.doc.lines)
    context:reply(request, { edit(0, 0, 0, 5, "x") })
    test.equal(table.concat(context.doc.lines), text)
  end)

  test.test("format on save writes once without recursively formatting again", function(context)
    local request = context:request(true)
    test.ok(context.doc.lsp_formatting)
    context:reply(request, { edit(0, 0, 0, 3, "x") })
    test.is_nil(context.doc.lsp_formatting)
    test.equal(#context.server.request_list, 0)
    local file = assert(io.open(context.filename, "r"))
    local text = file:read("*a")
    file:close()
    test.equal(text, "x(bar, baz)\n")
  end)

  test.test("stale format on save replies neither overwrite nor save new text", function(context)
    local request = context:request(true)
    context.doc:insert(1, 1, "new ")
    local text = table.concat(context.doc.lines)
    context:reply(request, { edit(0, 0, 0, 3, "x") })
    test.equal(table.concat(context.doc.lines), text)
    test.is_nil(context.doc.lsp_formatting)
    test.is_nil(system.get_file_info(context.filename))
  end)

  test.test("error responses release the format on save guard", function(context)
    local request = context:request(true)
    context:reply(request, nil, { message = "format failed" })
    test.is_nil(context.doc.lsp_formatting)
    test.equal(table.concat(context.doc.lines), "foo(bar, baz)\n")
  end)

  test.test("empty formatting responses release the format on save guard", function(context)
    local request = context:request(true)
    context:reply(request, {})
    test.is_nil(context.doc.lsp_formatting)
  end)

  test.test("rejected formatting requests release the format on save guard", function(context)
    context.server.hitrate_list.request = {
      count = context.server.requests_per_second, timestamp = os.time() + 60
    }
    context:request(true)
    test.equal(#context.server.request_list, 0)
    test.is_nil(context.doc.lsp_formatting)
  end)

  test.test("expired formatting requests release the format on save guard", function(context)
    local request = context:request(true)
    context.server:process_requests()
    request.timestamp = os.time() - 1
    context.server:process_requests()
    test.equal(#context.server.request_list, 0)
    test.is_nil(context.doc.lsp_formatting)
  end)

  test.test("failed text edits are not saved or reported as formatted", function(context)
    workspaceedit.apply_text_edits = function() return false end
    local request = context:request(true)
    context:reply(request, { edit(0, 0, 0, 3, "x") })
    test.is_nil(system.get_file_info(context.filename))
    test.is_nil(context.doc.lsp_formatting)
    test.not_ok(table.concat(context.logs, "\n"):find("Formatted document", 1, true))
  end)
end)
