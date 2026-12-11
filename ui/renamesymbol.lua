--
-- RenameSymbol Widget/View.
-- @copyright Jefferson Gonzalez
-- @license MIT
--

local core = require "core"
local common = require "core.common"
local command = require "core.command"
local keymap = require "core.keymap"
local style = require "core.style"
local util = require "plugins.lsp.util"
local workspaceedit = require "plugins.lsp.workspaceedit"
local Widget = require "widget"
local Button = require "widget.button"
local Label = require "widget.label"
local Line = require "widget.line"
local ListBox = require "widget.listbox"
local MessageBox = require "widget.messagebox"
local SearchReplaceList = require "widget.searchreplacelist"

---@class lsp.ui.renamesymbol : widget
---@field public calculating boolean
---@field private title widget.label
---@field private line widget.line
---@field private list widget.searchreplacelist
---@field private resource_list widget.listbox?
---@overload fun(workspace_edit:lsp.protocol.WorkspaceEdit):lsp.ui.renamesymbol
local RenameSymbol = Widget:extend()

---Indicates if a rename procedure is taking place.
---@type boolean
RenameSymbol.renaming = false

local function tofilename(uri)
  return common.home_expand(util.tofilename(uri))
end

local function relative_path(path)
  return common.relative_path(core.root_project().path, path)
end

local function operation_label(operation)
  if operation.kind == "create" then
    return "Create", relative_path(tofilename(operation.uri)), ""
  elseif operation.kind == "rename" then
    return "Rename",
      relative_path(tofilename(operation.oldUri)),
      relative_path(tofilename(operation.newUri))
  elseif operation.kind == "delete" then
    return "Delete", relative_path(tofilename(operation.uri)), ""
  end
  return operation.kind or "", "", ""
end

local function operation_color(operation)
  if operation.kind == "create" then
    return style.good or style.syntax.string
  elseif operation.kind == "rename" then
    return style.accent or style.syntax.keyword
  elseif operation.kind == "delete" then
    return style.error or style.syntax.keyword2
  end
  return style.text
end

local function operation_status_color(status)
  if status == "Applied" then
    return style.good or style.syntax.string
  elseif status == "Failed" then
    return style.error or style.syntax.keyword2
  elseif status == "Skipped" then
    return style.dim
  end
  return style.syntax.literal or style.accent
end

local function operation_count_suffix(count)
  if count <= 0 then return "" end
  return ", " .. tostring(count) .. " file operation(s)"
end

local function has_checked_positions(file)
  for _, line in ipairs(file.lines) do
    for _, position in ipairs(line.positions) do
      if position.checked or type(position.checked) == "nil" then
        return true
      end
    end
  end
  return false
end

---@class lsp.ui.renamesymbol.position : widget.searchreplacelist.lineposition
---@field replacement string The new text the server sent for this location

---@class lsp.ui.renamesymbol.documentsource
---@field doc core.doc
---@field change_id integer The document's change id when the preview was built

---Find the byte where the character at a zero-based UTF-16 offset starts.
---An offset at or past the end of the text gives the byte after the text.
---@param text string
---@param character integer
---@return integer byte
local function utf16_offset_to_byte(text, character)
  if utf8extra.len(text) == #text then
    return math.min(character + 1, #text + 1)
  end
  local units = 0
  for byte, code in utf8extra.next, text do
    if units >= character then return byte end
    units = units + (code < 0x10000 and 1 or 2)
  end
  return #text + 1
end

---@param file_path string
---@return core.doc?
local function find_open_doc(file_path)
  local abs_filename = common.normalize_path(file_path) or file_path
  for _, doc in ipairs(core.docs) do
    if doc.abs_filename == abs_filename then return doc end
  end
  return nil
end

---@param file_path string
---@return string[]? lines Each line keeps its line ending
local function read_file_lines(file_path)
  local file = io.open(file_path, "r")
  if not file then return nil end
  local lines = {}
  for text in file:lines("L") do
    lines[#lines + 1] = text
    if #lines % 100 == 0 then coroutine.yield() end
  end
  file:close()
  return lines
end

---Locate the edits that start on one line, as byte columns in its text.
---Takes those edits off the front of `changes`, which is sorted by start.
---@param text string
---@param line integer
---@param changes lsp.protocol.TextEdit[]
---@return lsp.ui.renamesymbol.position[]
local function take_line_positions(text, line, changes)
  local positions = {}
  while changes[1] and changes[1].range.start.line + 1 == line do
    local change = table.remove(changes, 1)
    local range = change.range
    table.insert(positions, {
      col1 = utf16_offset_to_byte(text, range.start.character),
      col2 = utf16_offset_to_byte(text, range["end"].character) - 1,
      replacement = change.newText,
    })
  end
  return positions
end

---Constructor
---@param workspace_edit lsp.protocol.WorkspaceEdit
function RenameSymbol:new(workspace_edit)
  RenameSymbol.super.new(self)

  self.name = "Symbol Rename"
  self.defer_draw = false

  self.calculating = true
  self.renamed = false
  self.total_files_processed = 0
  self.resource_operations_processed = 0
  self.resource_operations_failed = false
  self.resource_operation_rows = {}
  self.skipped_resource_operations = {}
  self.applied_resource_operations = {}
  self.failed_resource_operation = nil
  self.replacement = nil
  ---@type table<string,lsp.ui.renamesymbol.documentsource>
  self.document_sources = {}
  self.title = Label(self, "")
  self.line = Line(self, 2, style.padding.x)
  self.resource_operations = workspaceedit.get_resource_operations(workspace_edit)

  if #self.resource_operations > 0 then
    self.resource_list = ListBox(self)
    self.resource_list.border.width = 0
    self.resource_list:add_column("Operation", style.font:get_width("Operation"))
    self.resource_list:add_column("Path", nil, true)
    self.resource_list:add_column("Target", nil, true)
    self.resource_list:add_column("Status", style.font:get_width("Skipped"))

    for _, operation in ipairs(self.resource_operations) do
      self.resource_list:add_row(self:resource_operation_row(operation), operation)
      self.resource_operation_rows[operation] = #self.resource_list.rows
    end

    ---@param operation lsp.protocol.WorkspaceEditDocumentChange
    local function activate_operation(_, _, operation)
      if operation.kind == "delete" then
        self.skipped_resource_operations[operation] =
          not self.skipped_resource_operations[operation] or nil
        self:update_resource_operation_rows()
      end
    end

    if ListBox.on_row_activate then
      self.resource_list.on_row_activate = activate_operation
    else
      -- Older Widget versions expose double-clicks only through mouse events.
      local on_mouse_pressed = self.resource_list.on_mouse_pressed
      self.resource_list.on_mouse_pressed = function(this, button, x, y, clicks)
        local result = on_mouse_pressed(this, button, x, y, clicks)
        if result and not this.is_scrolling and button == "left" and clicks > 1 then
          local index = this:get_row_at_position(x, y)
          if index then
            this:set_selected(index)
            activate_operation(this, index, this:get_row_data(index))
          end
        end
        return result
      end
    end
  end

  self.list = SearchReplaceList(self, "")
  self.list.base_dir = core.root_project().path
  self.list.border.width = 0
  self.list.on_item_click = function(this, item, clicks)
    self:open_selected()
  end
  local list_on_mouse_pressed = self.list.on_mouse_pressed
  self.list.on_mouse_pressed = function(this, button, x, y, clicks)
    local result = list_on_mouse_pressed(this, button, x, y, clicks)
    self:update_resource_operation_rows()
    return result
  end

  self.apply_button = Button(self, "Apply Rename")
  self.apply_button:hide()
  self.apply_button.on_click = function(this, button, x, y)
    local resource_count = #self.resource_operations
    local resource_text = resource_count > 0
      and ("\nThe process will also apply "
        .. tostring(resource_count)
        .. " file operation(s).\n")
      or "\n"
    MessageBox.warning(
      "Apply Rename",
      {
        "This process will modify all selected file locations.\n"
        .. "Open documents are changed in the editor and left unsaved.\n"
        .. resource_text
        .. "For safety do not edit any files until renaming finishes.\n\n"
        .. "Do you still want to proceed?"
      },
      function(dialog, button_id, button)
        if button_id == 1 then
          self:begin_replace()
        end
      end,
      MessageBox.BUTTONS_YES_NO
    )
  end

  self.border.width = 0
  self:set_size(200, 200)
  self:show()

  if not workspace_edit then return end

  core.add_thread(function()
    self:build_preview(workspace_edit)
  end)
end

---List every location the rename will change, reading open documents
---rather than their files. Yields, so run it inside a thread.
---@param workspace_edit lsp.protocol.WorkspaceEdit
function RenameSymbol:build_preview(workspace_edit)
  for file_uri, changes in pairs(workspaceedit.get_text_document_changes(workspace_edit)) do
    changes = workspaceedit.sort_text_edits(changes)
    local file_path = util.tofilename(file_uri)
    -- An open document may hold edits not yet saved, and the server
    -- computed its positions against those, not against the file on disk.
    local doc = find_open_doc(file_path)
    local source_lines = doc and doc.lines or read_file_lines(file_path)
    if source_lines then
      if doc then
        self.document_sources[file_path] = {
          doc = doc, change_id = doc:get_change_id()
        }
      end
      if not self.replacement and changes[1] then
        self.replacement = changes[1].newText
        self.list.replacement = self.replacement
      end
      ---@type widget.searchreplacelist.line[]
      local lines = {}
      for line, text in ipairs(source_lines) do
        if not changes[1] then break end
        if line == changes[1].range.start.line + 1 then
          table.insert(lines, {
            line = line,
            text = text,
            positions = take_line_positions(text, line, changes)
          })
        end
        if line % 100 == 0 then coroutine.yield() end
      end
      self.list:add_file(file_path, lines)
      core.redraw = true
    end
  end
  self:update_resource_operation_rows()
  self.calculating = false
end

---Symbols rename wordker thread function.
---@param id integer
---@param replacement string
local function symbols_rename_thread(id, replacement)
  local file_channel = thread.get_channel("lsp_symbol_rename"..id)
  local status_channel = thread.get_channel("lsp_symbol_rename_status"..id)

  if not file_channel or not status_channel then
    error("could not retrieve channels for symbols rename thread")
    return
  end

  local replace_substring = function(str, s, e, rep)
    local head = s <= 1 and "" or string.sub(str, 1, s - 1)
    local tail = e >= #str and "" or string.sub(str, e + 1)
    return head .. rep .. tail
  end

  local file_data = file_channel:wait()

  while file_data ~= "{{stop}}" do
    local file_path = file_data[2].path
    local file = io.open(file_path, "r")

    if file then
      local ln = 0
      local lines = {}

      ---@type widget.searchreplacelist.file
      local results = file_data[2]

      for line in file:lines("L") do
        ln = ln + 1
        local current_line = line

        if results.lines[1] and results.lines[1].line == ln then
          local offset = 0

          for _, pos in ipairs(results.lines[1].positions) do
            local col1 = pos.col1 + offset
            local col2 = pos.col2 + offset

            if pos.checked or type(pos.checked) == "nil" then
              local new_text = pos.replacement or replacement
              local replacement_len = #new_text
              current_line = replace_substring(current_line, col1, col2, new_text)
              local current_len = col2 - col1 + 1
              if current_len > replacement_len then
                offset = offset - (current_len - replacement_len)
              elseif current_len < replacement_len then
                offset = offset + (replacement_len - current_len)
              end
            end
          end

          table.remove(results.lines, 1)
        end

        table.insert(lines, current_line)
      end

      file:close()

      file = io.open(file_path, "w")
      if file then
        for _, line in ipairs(lines) do
          file:write(line)
        end
        file:close()
      end
    end

    file_channel:pop()
    status_channel:push(file_data[1])
    file_data = file_channel:wait()
  end

  file_channel:clear()
  status_channel:push("{{done}}")
end

---Get text edit files separated by files with any checked edit and all files.
---@return table<string,boolean> checked_files
---@return table<string,boolean> all_files
function RenameSymbol:get_text_edit_file_sets()
  local checked_files, all_files = {}, {}
  if not self.list then return checked_files, all_files end
  for _, item in ipairs(self.list.items) do
    if item.file then
      all_files[item.file.path] = true
      if has_checked_positions(item.file) then
        checked_files[item.file.path] = true
      end
    end
  end
  return checked_files, all_files
end

---Get if the resource operation should apply with current selections.
---@param operation lsp.protocol.WorkspaceEditDocumentChange
---@return boolean
function RenameSymbol:resource_operation_will_apply(operation)
  if self.skipped_resource_operations[operation] then return false end

  local checked_files, all_files = self:get_text_edit_file_sets()
  if operation.kind == "rename" then
    local old_filename = tofilename(operation.oldUri)
    local new_filename = tofilename(operation.newUri)
    local has_related_edits = all_files[old_filename] or all_files[new_filename]
    return
      not has_related_edits
      or checked_files[old_filename]
      or checked_files[new_filename]
  elseif operation.kind == "create" then
    local filename = tofilename(operation.uri)
    return not all_files[filename] or checked_files[filename]
  end

  return true
end

---Get the current display status for a resource operation.
---@param operation lsp.protocol.WorkspaceEditDocumentChange
---@return string
function RenameSymbol:resource_operation_status(operation)
  if self.failed_resource_operation == operation then
    return "Failed"
  elseif self.applied_resource_operations[operation] then
    return "Applied"
  elseif not self:resource_operation_will_apply(operation) then
    return "Skipped"
  end
  return "Pending"
end

---Build a listbox row for a resource operation.
---@param operation lsp.protocol.WorkspaceEditDocumentChange
---@return table
function RenameSymbol:resource_operation_row(operation)
  local kind, path, target = operation_label(operation)
  local status = self:resource_operation_status(operation)
  return {
    operation_color(operation),
    kind,
    ListBox.COLEND,
    style.text,
    path,
    ListBox.COLEND,
    target ~= "" and style.syntax.literal or style.dim,
    target,
    ListBox.COLEND,
    operation_status_color(status),
    status
  }
end

---Refresh resource operation preview rows.
function RenameSymbol:update_resource_operation_rows()
  if not self.resource_list then return end
  for _, operation in ipairs(self.resource_operations) do
    local row = self.resource_operation_rows[operation]
    if row then
      self.resource_list:set_row(row, self:resource_operation_row(operation))
    end
  end
  core.redraw = true
end

---Filter resource operations based on checked text edits.
---@param operations lsp.protocol.WorkspaceEditDocumentChange[]
---@return lsp.protocol.WorkspaceEditDocumentChange[]
function RenameSymbol:filter_resource_operations(operations)
  local filtered = {}

  for _, operation in ipairs(operations) do
    if self:resource_operation_will_apply(operation) then
      table.insert(filtered, operation)
    end
  end

  return filtered
end

---@param file widget.searchreplacelist.file
function RenameSymbol:show_renamed_lines(file)
  for _, line in ipairs(file.lines) do
    local offset = 0
    for _, pos in ipairs(line.positions) do
      ---@cast pos lsp.ui.renamesymbol.position
      local col1, col2 = pos.col1 + offset, pos.col2 + offset
      if pos.checked or type(pos.checked) == "nil" then
        local new_text = pos.replacement or self.replacement
        line.text = line.text:sub(1, col1 - 1)
          .. new_text
          .. line.text:sub(col2 + 1)
        local length_change = #new_text - (col2 - col1 + 1)
        offset = offset + length_change
        col2 = col2 + length_change
      end
      pos.col1, pos.col2 = col1, col2
    end
  end
end

---Skip resource operations involving a file whose text rename could not finish.
---@param file_path string
function RenameSymbol:skip_file_operations(file_path)
  for _, operation in ipairs(self.resource_operations) do
    if (operation.uri and tofilename(operation.uri) == file_path)
      or (operation.oldUri and tofilename(operation.oldUri) == file_path)
      or (operation.newUri and tofilename(operation.newUri) == file_path)
    then
      self.skipped_resource_operations[operation] = true
    end
  end
  self:update_resource_operation_rows()
end

---Rename the checked locations inside an open document, from the last to
---the first so earlier columns stay valid. The document is left unsaved.
---@param file widget.searchreplacelist.file
---@param source lsp.ui.renamesymbol.documentsource
---@return boolean renamed False when the document closed or changed since
---the preview was built.
function RenameSymbol:rename_in_document(file, source)
  local doc = source.doc
  if find_open_doc(file.path) ~= doc or doc:get_change_id() ~= source.change_id then
    core.error(
      "[LSP] Skipped rename in %s: the document was changed or closed after "
        .. "the preview was built. Run the rename again.",
      relative_path(file.path)
    )
    return false
  end
  for line_index = #file.lines, 1, -1 do
    local line = file.lines[line_index]
    for pos_index = #line.positions, 1, -1 do
      local pos = line.positions[pos_index]
      ---@cast pos lsp.ui.renamesymbol.position
      if pos.checked or type(pos.checked) == "nil" then
        doc:remove(line.line, pos.col1, line.line, pos.col2 + 1)
        doc:insert(line.line, pos.col1, pos.replacement or self.replacement)
      end
    end
  end
  return true
end

---Starts the replacement procedure and worker threads using
---previously matched results.
function RenameSymbol:begin_replace()
  if self.renamed or RenameSymbol.renaming then return end
  RenameSymbol.renaming = true
  core.add_thread(function()
    self:apply_rename()
  end)
end

---Rename every checked location: open documents in the editor, others
---on disk through worker threads. Yields, so run it inside a thread.
function RenameSymbol:apply_rename()
  RenameSymbol.renaming = true
  self.total_files_processed = 0
  self.resource_operations_processed = 0
  self.resource_operations_failed = false
  self.applied_resource_operations = {}
  self.failed_resource_operation = nil
  self:update_resource_operation_rows()

  ---@type { index: integer, file: widget.searchreplacelist.file }[]
  local disk_files = {}
  for i, file in self.list:each_file() do
    local source = self.document_sources[file.path]
    local doc = not source and find_open_doc(file.path)
    if source then
      if self:rename_in_document(file, source) then
        self.total_files_processed = self.total_files_processed + 1
        self:show_renamed_lines(file)
      else
        self:skip_file_operations(file.path)
      end
    elseif doc and doc:is_dirty() then
      core.error(
        "[LSP] Skipped rename in %s: it was opened and edited after the "
          .. "preview was built. Run the rename again.",
        relative_path(file.path)
      )
      self:skip_file_operations(file.path)
    else
      table.insert(disk_files, { index = i, file = file })
    end
    if i % 100 == 0 then
      coroutine.yield()
      core.redraw = true
    end
  end

  local workers = #disk_files > 0
    and math.min(math.ceil(thread.get_cpu_count() / 2) + 1, #disk_files)
    or 0

  ---@type thread.Thread[]
  local threads = {}
  ---@type thread.Channel[]
  local file_channels = {}
  ---@type thread.Channel[]
  local status_channels = {}

  if workers > 0 then
    -- create all threads and channels
    for id=1, workers, 1 do
      table.insert(
        file_channels,
        thread.get_channel("lsp_symbol_rename"..id)
      )
      table.insert(
        status_channels,
        thread.get_channel("lsp_symbol_rename_status"..id)
      )
      table.insert(
        threads,
        thread.create(
          "lspsrpool"..id, symbols_rename_thread, id, self.replacement
        )
      )
    end

    -- populate all replace channels by distributing the load
    local next_file_channel = 1
    for i, disk_file in ipairs(disk_files) do
      file_channels[next_file_channel]:push({disk_file.index, disk_file.file})
      next_file_channel = next_file_channel + 1
      if next_file_channel > workers then
        next_file_channel = 1
      end
      if i % 100 == 0 then
        coroutine.yield()
        core.redraw = true
      end
    end

    -- send stop command to all threads
    for _, chan in ipairs(file_channels) do
      chan:push("{{stop}}")
    end

    -- wait for all worker threads to finish
    local c = 0
    while #status_channels > 0 do
      for i=1, #status_channels do
        local value
        repeat
          value = status_channels[i]:first()
          if value == "{{done}}" then
            status_channels[i]:clear()
            table.remove(status_channels, i)
            goto outside
          elseif type(value) == "number" then
            self.total_files_processed = self.total_files_processed + 1
            status_channels[i]:pop()
            local item = self.list.items[value]
            self:show_renamed_lines(item.file)
            local doc = find_open_doc(item.file.path)
            if doc then
              if doc:is_dirty() then
                core.error(
                  "[LSP] Renamed %s on disk, but its open document changed "
                    .. "while renaming. Unsaved edits were kept.",
                  relative_path(item.file.path)
                )
                self:skip_file_operations(item.file.path)
              else
                doc:reload()
              end
            end
            core.redraw = true
          end
          if c % 100 == 0 then coroutine.yield() end
          c = c + 1
        until not value
        core.redraw = true
      end
      ::outside::
      c = c + 1
      core.redraw = true
      if c % 100 == 0 then coroutine.yield() end
    end
  end

  if #self.resource_operations > 0 then
    for index, operation in ipairs(self.resource_operations) do
      if not self:resource_operation_will_apply(operation) then
        goto continue
      end
      if not workspaceedit.apply_resource_operation(operation) then
        self.resource_operations_failed = true
        self.failed_resource_operation = operation
        self:update_resource_operation_rows()
        core.error("[LSP] Could not apply rename file operation.")
        break
      end
      self.resource_operations_processed = self.resource_operations_processed + 1
      self.applied_resource_operations[operation] = true
      self:update_resource_operation_rows()
      ::continue::
      if index % 10 == 0 then coroutine.yield() end
    end
  end

  self.renamed = true
  self.list.replacement = nil
  RenameSymbol.renaming = false
end

---Opens a DocView of the user selected match.
function RenameSymbol:open_selected()
  local item = self.list:get_selected()
  if not item or not item.position then return end
  core.try(function()
    local dv = core.root_view:open_doc(core.open_doc(item.parent.file.path))
    core.root_view.root_node:update_layout()
    local l, c1, c2 = item.line.line, item.position.col1, item.position.col2+1
    dv.doc:set_selection(l, c2, l, c1)
    dv:scroll_to_line(l, false, true)
  end)
  return true
end

function RenameSymbol:update()
  if not RenameSymbol.super.update(self) then return end
  -- update the positions and sizes
  self.background_color = style.background
  self.title:set_position(style.padding.x, style.padding.y)
  if self.calculating then
    self.title:set_label(
      "Calculating renames: "
      .. self.list.total_files
      .. " file(s)"
      .. operation_count_suffix(#self.resource_operations)
    )
  elseif RenameSymbol.renaming then
    local label = "Performing rename: "
      .. self.total_files_processed
      .. " of "
      .. self.list.total_files
      .. " file(s)"
    if #self.resource_operations > 0 then
      label = label
        .. ", "
        .. self.resource_operations_processed
        .. " of "
        .. tostring(#self.resource_operations)
        .. " file operation(s)"
    end
    self.title:set_label(label)
  elseif self.renamed then
    local label = "Renamed in "
      .. self.total_files_processed
      .. " of "
      .. self.list.total_files
      .. " file(s)"
    if #self.resource_operations > 0 then
      label = label
        .. ", "
        .. self.resource_operations_processed
        .. " of "
        .. tostring(#self.resource_operations)
        .. " file operation(s)"
    end
    self.title:set_label(label)
  else
    self.title:set_label(
      "Found "
      .. self.list.total_results
      .. " candidates in "
      .. self.list.total_files
      .. " file(s)"
      .. operation_count_suffix(#self.resource_operations)
    )
  end
  self.line:set_position(0, self.title:get_bottom() + 10)
  local list_top = self.line:get_bottom() + 10
  if self.resource_list then
    local resource_height = math.min(
      self.resource_list:get_scrollable_size() * SCALE,
      130 * SCALE
    )
    self.resource_list:set_position(0, list_top)
    self.resource_list:set_size(self:get_width(), resource_height)
    list_top = self.resource_list:get_bottom() + 10
  end
  self.list:set_position(0, list_top)
  self.list:set_size(
    self:get_width(),
    math.max(0, self:get_height() - list_top)
  )

  if self.apply_button and (RenameSymbol.renaming or self.renamed) then
    self:remove_child(self.apply_button)
    self.apply_button = nil
  elseif self.apply_button and not self.calculating then
    self.apply_button:show()
    self.apply_button:set_position(
      self.list:get_right() - self.apply_button:get_width() - style.padding.x,
      self.list:get_position().y
    )
  end
end

--
-- Register commands and Key bindings for the RenameSymbol widget view
--
command.add(function()
  local view = core.active_view
  if not view or not view:extends(RenameSymbol) then return false end
  local focused = Widget.get_focused and Widget.get_focused()
  return not focused or focused == view or focused == view.list, view
end, {
  ["lsp-symbol-rename:select-previous"] = function(view)
    view.list:select_prev()
  end,

  ["lsp-symbol-rename:select-next"] = function(view)
    view.list:select_next()
  end,

  ["lsp-symbol-rename:toggle-expand"] = function(view)
    view.list:toggle_expand(view.list.selected)
  end,

  ["lsp-symbol-rename:toggle-checkbox"] = function(view)
    view.list:toggle_check(view.list.selected)
    view:update_resource_operation_rows()
  end,

  ["lsp-symbol-rename:open-selected"] = function(view)
    view:open_selected()
  end,

  ["lsp-symbol-rename:move-to-previous-page"] = function(view)
    view.list.scroll.to.y = view.list.scroll.to.y - view.list.size.y
  end,

  ["lsp-symbol-rename:move-to-next-page"] = function(view)
    view.list.scroll.to.y = view.list.scroll.to.y + view.list.size.y
  end,

  ["lsp-symbol-rename:move-to-start-of-doc"] = function(view)
    view.list.scroll.to.y = 0
  end,

  ["lsp-symbol-rename:move-to-end-of-doc"] = function(view)
    view.list.scroll.to.y = view.list:get_scrollable_size()
  end
})

keymap.add {
  ["up"]                 = "lsp-symbol-rename:select-previous",
  ["down"]               = "lsp-symbol-rename:select-next",
  ["left"]               = "lsp-symbol-rename:toggle-expand",
  ["right"]              = "lsp-symbol-rename:toggle-expand",
  ["space"]              = "lsp-symbol-rename:toggle-checkbox",
  ["return"]             = "lsp-symbol-rename:open-selected",
  ["pageup"]             = "lsp-symbol-rename:move-to-previous-page",
  ["pagedown"]           = "lsp-symbol-rename:move-to-next-page",
  ["ctrl+home"]          = "lsp-symbol-rename:move-to-start-of-doc",
  ["ctrl+end"]           = "lsp-symbol-rename:move-to-end-of-doc",
  ["home"]               = "lsp-symbol-rename:move-to-start-of-doc",
  ["end"]                = "lsp-symbol-rename:move-to-end-of-doc"
}


return RenameSymbol
