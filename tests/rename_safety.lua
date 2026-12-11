local test = require "core.test"
local core = require "core"
local common = require "core.common"
local config = require "core.config"
local Doc = require "core.doc"
local RenameSymbol = require "plugins.lsp.ui.renamesymbol"
local util = require "plugins.lsp.util"

local function edit(start, stop, text, line)
  return { range = {
    start = { line = line or 0, character = start },
    ["end"] = { line = line or 0, character = stop }
  }, newText = text }
end

test.describe("LSP rename safety", function()
  test.before_each(function(context)
    context.saved = {
      docs = core.docs, add_thread = core.add_thread, error = core.error,
      active = core.active_view, last = core.last_active_view, next = core.next_active_view,
      autostart = config.plugins.lsp.autostart_server,
      create = thread.create, get_channel = thread.get_channel
    }
    core.docs, context.errors, context.views, context.workers = {}, {}, {}, {}
    core.add_thread = function() end
    core.error = function(format, ...)
      context.errors[#context.errors + 1] = string.format(format, ...)
    end
    config.plugins.lsp.autostart_server = false
    context.root = core.temp_filename("-lsp-rename")
    test.ok(common.mkdirp(context.root))
    thread.create = function(...)
      local worker, err = context.saved.create(...)
      assert(worker, err)
      context.workers[#context.workers + 1] = worker
      return worker
    end
    thread.get_channel = function(name)
      local channel = assert(context.saved.get_channel(name))
      if not name:match("^lsp_symbol_rename_status") then return channel end
      return setmetatable({}, { __index = function(_, method)
        return function(_, ...)
          if method == "first" and context.before_status then
            local callback = context.before_status
            context.before_status = nil
            callback()
          end
          return channel[method](channel, ...)
        end
      end })
    end
    function context:write(name, text)
      local path = self.root .. "/" .. name
      local file = assert(io.open(path, "wb"))
      file:write(text)
      file:close()
      return path
    end
    function context:read(path)
      local file = assert(io.open(path, "rb"))
      local text = file:read("*a")
      file:close()
      return text
    end
    function context:open(path, text, dirty)
      local doc = Doc()
      doc:insert(1, 1, text)
      doc.filename, doc.abs_filename = path, path
      if not dirty then doc:clear_undo_redo() end
      core.docs[#core.docs + 1] = doc
      return doc
    end
    function context:run(callback)
      local co = coroutine.create(callback)
      local deadline = system.get_time() + 5
      repeat
        local ok, err = coroutine.resume(co)
        assert(ok, err)
        if coroutine.status(co) == "dead" then return end
        test.ok(system.get_time() < deadline, "rename operation did not finish")
        self.yields = (self.yields or 0) + 1
        coroutine.yield(0.001)
      until false
    end
    function context:preview(path, edits, operation)
      local workspace_edit = { changes = { [util.touri(path)] = edits } }
      if operation then workspace_edit.documentChanges = { operation } end
      local view = RenameSymbol(workspace_edit)
      self.views[#self.views + 1] = view
      self:run(function() view:build_preview(workspace_edit) end)
      test.equal(view.list.total_files, 1)
      return view, view.list.items[1].file
    end
    function context:apply(view)
      self:run(function() view:apply_rename() end)
      for _, worker in ipairs(self.workers) do test.equal(worker:wait(), 0) end
      self.workers = {}
      test.not_ok(RenameSymbol.renaming)
    end
  end)

  test.after_each(function(context)
    thread.create, thread.get_channel = context.saved.create, context.saved.get_channel
    for _, worker in ipairs(context.workers) do worker:wait() end
    for _, view in ipairs(context.views) do view:hide() end
    core.docs, core.add_thread, core.error = context.saved.docs, context.saved.add_thread, context.saved.error
    config.plugins.lsp.autostart_server = context.saved.autostart
    core.set_active_view(context.saved.active)
    core.last_active_view, core.next_active_view = context.saved.last, context.saved.next
    RenameSymbol.renaming = false
    common.rm(context.root, true)
  end)

  local examples = {
    { "caf" .. string.char(195, 169), 4, "bar" },
    { string.char(207, 128), 1, "pi" },
    { "x" .. string.char(240, 159, 153, 130), 3, "z" }
  }
  for _, example in ipairs(examples) do
    for _, opened in ipairs({ false, true }) do
      test.test("UTF-8 name ending survives " .. (opened and "document" or "worker") .. " rename " .. example[2], function(context)
        local text = example[1] .. " " .. example[1]
        local path = context:write("main.lua", text)
        local doc = opened and context:open(path, text)
        local view = context:preview(path, {
          edit(0, example[2], example[3]),
          edit(example[2] + 1, example[2] * 2 + 1, example[3])
        })
        context:apply(view)
        local expected = example[3] .. " " .. example[3]
        test.equal(doc and table.concat(doc.lines) or context:read(path), expected .. (doc and "\n" or ""))
        if doc then test.equal(context:read(path), text) end
      end)
    end
  end

  for _, opened in ipairs({ false, true }) do
    test.test("each " .. (opened and "document" or "worker") .. " location gets its own replacement", function(context)
      local path = context:write("main.lua", "foo foo")
      local doc = opened and context:open(path, "foo foo")
      local view, file = context:preview(path, { edit(0, 3, "foo: bar"), edit(4, 7, "bar") })
      context:apply(view)
      test.equal(doc and table.concat(doc.lines) or context:read(path), "foo: bar bar" .. (doc and "\n" or ""))
      test.equal(file.lines[1].text, "foo: bar bar" .. (doc and "\n" or ""))
    end)
  end

  test.test("unchecked locations retain their original text", function(context)
    local path = context:write("main.lua", "foo foo")
    local view, file = context:preview(path, { edit(0, 3, "first"), edit(4, 7, "second") })
    file.lines[1].positions[1].checked = false
    context:apply(view)
    test.equal(context:read(path), "foo second")
    test.equal(file.lines[1].text, "foo second")
  end)

  test.test("preview and apply use unsaved document text without writing the file", function(context)
    local path = context:write("main.lua", "foo")
    local doc = context:open(path, "prefix foo", true)
    local view, file = context:preview(path, { edit(7, 10, "bar") })
    test.equal(file.lines[1].text, "prefix foo\n")
    context:apply(view)
    test.equal(table.concat(doc.lines), "prefix bar\n")
    test.ok(doc:is_dirty())
    test.equal(context:read(path), "foo")
    test.equal(#context.workers, 0)
  end)

  test.test("changed documents are skipped after preview", function(context)
    local path = context:write("main.lua", "foo")
    local doc = context:open(path, "foo")
    local view = context:preview(path, { edit(0, 3, "bar") })
    doc:insert(1, 1, "new ")
    context:apply(view)
    test.equal(table.concat(doc.lines), "new foo\n")
    test.equal(context:read(path), "foo")
    test.equal(view.total_files_processed, 0)
    test.equal(#context.errors, 1)
  end)

  test.test("closed document snapshots are not applied to the disk file", function(context)
    local path = context:write("main.lua", "foo")
    context:open(path, "unsaved foo", true)
    local view = context:preview(path, { edit(8, 11, "bar") })
    core.docs = {}
    context:apply(view)
    test.equal(context:read(path), "foo")
    test.equal(view.total_files_processed, 0)
    test.equal(#context.errors, 1)
  end)

  test.test("files opened and edited after preview are skipped", function(context)
    local path = context:write("main.lua", "foo")
    local view = context:preview(path, { edit(0, 3, "bar") })
    local doc = context:open(path, "new foo", true)
    context:apply(view)
    test.equal(table.concat(doc.lines), "new foo\n")
    test.equal(context:read(path), "foo")
    test.equal(view.total_files_processed, 0)
  end)

  test.test("clean documents opened after preview are refreshed", function(context)
    local path = context:write("main.lua", "foo\n")
    local view = context:preview(path, { edit(0, 3, "bar") })
    local doc = context:open(path, "foo")
    context:apply(view)
    test.equal(table.concat(doc.lines), "bar\n")
    test.equal(context:read(path), "bar\n")
  end)

  test.test("edits made while a disk worker runs are never discarded by reload", function(context)
    local path = context:write("main.lua", "foo\n")
    local view = context:preview(path, { edit(0, 3, "bar") })
    local doc = context:open(path, "foo")
    context.before_status = function() doc:insert(1, 1, "new ") end
    context:apply(view)
    test.equal(table.concat(doc.lines), "new foo\n")
    test.equal(context:read(path), "bar\n")
    test.equal(#context.errors, 1)
  end)

  test.test("a document opened while a worker runs is refreshed on completion", function(context)
    local path = context:write("main.lua", "foo\n")
    local view = context:preview(path, { edit(0, 3, "bar") })
    local doc
    context.before_status = function() doc = context:open(path, "foo") end
    context:apply(view)
    test.equal(table.concat(doc.lines), "bar\n")
  end)

  test.test("a skipped text rename cannot still rename the file", function(context)
    local path = context:write("main.lua", "foo\n")
    local doc = context:open(path, "foo")
    local target = context.root .. "/renamed.lua"
    local operation = { kind = "rename", oldUri = util.touri(path), newUri = util.touri(target) }
    local view = context:preview(path, { edit(0, 3, "bar") }, operation)
    doc:insert(1, 1, "new ")
    context:apply(view)
    test.ok(system.get_file_info(path))
    test.is_nil(system.get_file_info(target))
    test.equal(view:resource_operation_status(operation), "Skipped")
  end)

  test.test("same-position inserts retain server ordering", function(context)
    local path = context:write("main.lua", "foo")
    local doc = context:open(path, "foo")
    local edits = {}
    local expected = ""
    for index = 1, 30 do
      local text = "[" .. index .. "]"
      edits[#edits + 1] = edit(0, 0, text)
      expected = expected .. text
    end
    local view = context:preview(path, edits)
    context:apply(view)
    test.equal(table.concat(doc.lines), expected .. "foo\n")
  end)

  for _, kind in ipairs({ "create", "delete" }) do
    test.test("a skipped text rename cannot still " .. kind .. " its file", function(context)
      local path = context:write("main.lua", "foo\n")
      local doc = context:open(path, "foo")
      local operation = { kind = kind, uri = util.touri(path), options = { overwrite = true } }
      local view = context:preview(path, { edit(0, 3, "bar") }, operation)
      doc:insert(1, 1, "new ")
      context:apply(view)
      test.equal(context:read(path), "foo\n")
      test.equal(view:resource_operation_status(operation), "Skipped")
    end)
  end

  test.test("empty replacement text is not replaced with another location's text", function(context)
    local path = context:write("main.lua", "foo foo")
    local view = context:preview(path, { edit(0, 3, ""), edit(4, 7, "longer") })
    context:apply(view)
    test.equal(context:read(path), " longer")
  end)

  test.test("large disk previews yield and preserve the final line without a newline", function(context)
    local path = context:write("main.lua", ("unchanged\n"):rep(250) .. "foo")
    local view, file = context:preview(path, { edit(0, 3, "bar", 250) })
    test.ok(context.yields >= 2)
    test.equal(file.lines[1].line, 251)
    context:apply(view)
    test.equal(context:read(path), ("unchanged\n"):rep(250) .. "bar")
  end)

  test.test("Apply Rename cannot schedule duplicate or completed operations", function(context)
    local path = context:write("main.lua", "foo")
    context:open(path, "foo")
    local view = context:preview(path, { edit(0, 3, "bar") })
    local scheduled = {}
    core.add_thread = function(callback) scheduled[#scheduled + 1] = callback end
    view:begin_replace()
    view:begin_replace()
    test.equal(#scheduled, 1)
    test.ok(RenameSymbol.renaming)
    view:update()
    test.is_nil(view.apply_button)
    context:run(scheduled[1])
    view:begin_replace()
    test.equal(#scheduled, 1)
  end)
end)
