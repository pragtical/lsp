--
-- SymbolsTree Widget/View.
-- @copyright Jefferson Gonzalez
-- @license MIT
--

local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local keymap = require "core.keymap"
local style = require "core.style"
local util = require "plugins.lsp.util"
local symbols = require "plugins.lsp.symbols"
local DocView = require "core.docview"
local Widget = require "widget"
local TextBox = require "widget.textbox"
local TreeList = require "widget.treelist"
local SelectBox = require "widget.selectbox"

local Lsp = nil

---Panel state stored on its document alongside the protocol symbol cache.
---@class lsp.ui.symbolstree.state
---@field filter_text string
---@field filter_kind integer
---@field selected? lsp.protocol.DocumentSymbol | lsp.protocol.SymbolInformation

---@class lsp.ui.symbolstree : widget
---@field current_doc? core.doc
---@field current_docview? core.docview
---@field source_results? lsp.protocol.DocumentSymbol[] | lsp.protocol.SymbolInformation[]
---@field last_change_id? integer
---@field kinds table<string, integer>
---@field filter_kind integer
---@field filter_text string
---@field tree widget.treelist
---@field textbox widget.textbox
---@field selectbox widget.selectbox
---@field order "document" | "name" | "fuzzy"
---@field expand_all boolean
---@overload fun():lsp.ui.symbolstree
local SymbolsTree = Widget:extend()

---Constructor
function SymbolsTree:new()
  SymbolsTree.super.new(self, nil, false)

  self.current_docview = nil
  self.current_doc = nil
  self.fetching_docs = {}
  self.last_change_id = nil
  self.auto_hide = false
  self.symbols_loaded = false

  self.name = "Document Symbols"
  self.kinds = {}
  self.filter_kind = 0
  self.filter_text = ""
  self.order = config.plugins.lsp.symbols_order or "document"
  self.expand_all = config.plugins.lsp.symbolstree_expand_all == true

  self.border.width = 0
  self:set_size(200)
  self:show()

  local that = self

  self.tree = TreeList(self)
  self.tree.border.width = 0
  self.tree:set_icon_font(
    renderer.font.load(
      USERDIR .. "/plugins/lsp/fonts/symbols.ttf",
      style.icon_font:get_size()
    )
  )

  ---@param item widget.treelist.item
  ---@param active boolean
  ---@param hovered boolean
  function self.tree:get_item_icon(item, active, hovered)
    local character = item.icon
    local font = self.icon_font or style.icon_font
    local kind = symbols.get_kind(item.data and item.data.type)
    local color = style.syntax[kind.color] or style.text
    if active or hovered then
      color = common.lighten_color(color, 40)
    end
    return character, font, color
  end

  function self.tree:on_item_click(item, button, x, y, clicks)
    if clicks == 1 then
      that:goto_symbol(item)
    end
  end

  self.textbox = TextBox(self, "", "filter")
  function self.textbox:on_change(value)
    that:set_name_filter(value)
  end

  self.selectbox = SelectBox(self, "Types")
  function self.selectbox:on_selected(item_idx, item_data)
    that:set_filter(item_data or 0)
  end
end

---@param self lsp.ui.symbolstree
local function apply_filter(self)
  local filter_text = self.filter_text
  local filter_kind = self.filter_kind
  if self.tree.items[1] and not self.tree.items[1].data then return end
  symbols.order(self.tree.items, self.order, filter_text, filter_kind)
  if filter_kind == 0 and filter_text == "" then
    self.tree:filter()
  else
    self.tree:filter(function(_, item) return item.matched end)
  end
  -- The iterator updates the line count needed for keyboard scrolling.
  for _ in self.tree:each_item() do end
end

---Get currently selected view if it is a docview with a valid file.
---@return core.doc? doc
---@return core.view view
function SymbolsTree:get_active_doc()
  local av = core.active_view
  if getmetatable(av) == DocView and av.doc and av.doc.abs_filename then
    return av.doc, av
  end
  if self:focused_control() and self.current_doc
    and #core.get_views_referencing_doc(self.current_doc) > 0
  then return self.current_doc, self.current_docview end
  return nil, av
end

---@param results? lsp.protocol.DocumentSymbol[] | lsp.protocol.SymbolInformation[]
local function reset_selectbox(self, results)
  self.selectbox.list:clear()
  self.selectbox:set_label("Types")
  if results and #results > 0 then
    self.selectbox:add_option("All", 0)
  end
  self.selectbox:set_selected(0)
end

---@param self lsp.ui.symbolstree
local function sync_selectbox_selection(self)
  local selected = 0
  for idx = 2, #self.selectbox.list.rows do
    if self.selectbox.list:get_row_data(idx) == self.filter_kind then
      selected = idx - 1
      break
    end
  end
  if self.filter_kind ~= 0 and selected == 0 then
    self.filter_kind = 0
  end
  self.selectbox:set_selected(selected)
end

---@param self lsp.ui.symbolstree
local function add_select_kinds(self)
  if #self.tree.items == 0 then
    reset_selectbox(self)
    return
  end

  reset_selectbox(self, self.tree.items)
  local kinds = {}
  for kind in pairs(self.kinds) do
    table.insert(kinds, kind)
  end
  table.sort(kinds)
  for _, kind in ipairs(kinds) do
    self.selectbox:add_option(kind, self.kinds[kind])
  end
  sync_selectbox_selection(self)
end

---Build tree items from document symbols.
---@param results lsp.protocol.DocumentSymbol[] | lsp.protocol.SymbolInformation[]
---@param top_level? boolean
---@return lsp.symbols.item[]
function SymbolsTree:add_results(results, top_level)
  local items = symbols.build(results)
  for _, item in ipairs(symbols.flatten(items)) do
    self.kinds[item.tooltip] = item.data.type
    if self.expand_all then item.expanded = true end
  end
  if top_level and #results <= 2 then
    for _, item in ipairs(items) do item.expanded = true end
  end
  return items
end

---@param items lsp.symbols.item[]
---@param source lsp.protocol.DocumentSymbol | lsp.protocol.SymbolInformation
---@return lsp.symbols.item?
local function restore_selection(items, source)
  for _, item in ipairs(items) do
    if item.source == source then return item end
    local selected = item.childs and restore_selection(item.childs, source)
    if selected then item.expanded = true; return selected end
  end
end

---@param results? lsp.protocol.DocumentSymbol[] | lsp.protocol.SymbolInformation[]
function SymbolsTree:set_results(results)
  local selected = self.tree.selected_item and self.tree.selected_item.source
  if not selected and self.current_doc and self.current_doc.lsp_symbols_state then
    selected = self.current_doc.lsp_symbols_state.selected
  end
  self.source_results = results
  self.order = config.plugins.lsp.symbols_order or "document"
  self.expand_all = config.plugins.lsp.symbolstree_expand_all == true
  self.kinds = {}

  if not results or #results == 0 then
    self.tree:clear()
    add_select_kinds(self)
    self.symbols_loaded = false
    return
  end

  self.tree.items = self:add_results(results, true)
  self.tree.selected_item = selected and restore_selection(self.tree.items, selected) or nil
  add_select_kinds(self)
  self:set_filter(self.filter_kind)
  self.symbols_loaded = #self.tree.items > 0
  if self.tree.selected_item or self:focused_control() == 1 then
    self:select_symbol(0, true)
  end
end

---Apply changed ordering/expansion settings without changing the active control.
function SymbolsTree:refresh_settings()
  self:set_results(self.source_results)
  core.redraw = true
end

---@param kind integer?
function SymbolsTree:set_filter(kind)
  self.filter_kind = kind or 0
  apply_filter(self)
  sync_selectbox_selection(self)
end

---@param text string?
function SymbolsTree:set_name_filter(text)
  self.filter_text = text or ""
  apply_filter(self)
end

---Save document-local filters and selection before changing the panel's owner.
function SymbolsTree:save_state()
  if not self.current_doc then return end
  ---@type lsp.ui.symbolstree.state
  local state = self.current_doc.lsp_symbols_state or {}
  state.filter_text, state.filter_kind = self.filter_text, self.filter_kind
  -- Loading placeholders must not overwrite a selection awaiting fresh symbols.
  if self.source_results then
    state.selected = self.tree.selected_item and self.tree.selected_item.source
  end
  self.current_doc.lsp_symbols_state = state
end

---Clear the panel's document, optionally only if it still owns the request.
---@param doc_check? core.doc
function SymbolsTree:clear_current_doc(doc_check)
  if doc_check and doc_check ~= self.current_doc then return end
  self:save_state()
  self.current_doc = nil
  self.current_docview = nil
  self.source_results = nil
  self.last_change_id = nil
end

---Enable or disable auto hiding the tree when no symbols are available.
---@param enable boolean
function SymbolsTree:set_auto_hide(enable)
  if enable and self.auto_hide then return end
  self.auto_hide = enable
  if enable then
    core.add_thread(function()
      while self.auto_hide do
        if not self:is_visible() then
          self:clear_current_doc()
          self:update_symbols()
          if self.symbols_loaded then
            self:show()
          end
        end
        coroutine.yield(1)
      end
    end)
  end
end

---Identify keyboard focus within this panel, including its detached dropdown.
---@return integer? control 1: symbol rows, 2: text filter, 3: kind selector
function SymbolsTree:focused_control()
  local view = core.active_view
  if view == self or view == self.tree then return 1 end
  if view == self.textbox.textview then return 2 end
  if view == self.selectbox or view == self.selectbox.list
    or view == self.selectbox.list_container
  then return 3 end
end

---Move the selected row and keep it visible; zero reveals the current/first row.
---@param direction integer
---@param instant? boolean Cancel scroll animation and reveal the row immediately
function SymbolsTree:select_symbol(direction, instant)
  if instant then self.tree.scroll.to.y = self.tree.scroll.y end
  local item, _, y = self.tree:get_item(self.tree.selected_item, direction)
  if item and item.data then self.tree:set_selection(item, y, false, instant) end
  core.redraw = true
end

---Close the kind popup without applying its highlighted, uncommitted option.
function SymbolsTree:close_kinds()
  self.selectbox.list_container:hide()
  self.selectbox.list:set_selected(self.selectbox:get_selected() + 1)
end

---Focus one of this panel's controls without resetting its contents or selection.
---@param control integer
function SymbolsTree:focus_control(control)
  self:close_kinds()
  self:swap_active_child()
  if control == 1 then
    core.set_active_view(self)
    self:select_symbol(0)
  else
    self:swap_active_child(control == 2 and self.textbox or self.selectbox)
  end
  core.redraw = true
end

---Cycle through symbol rows, text filtering, and kind filtering.
---@param direction integer
function SymbolsTree:cycle_focus(direction)
  self:focus_control(((self:focused_control() or 1) - 1 + direction) % 3 + 1)
end

---Show and focus this panel while retaining the source editor document.
function SymbolsTree:focus()
  local doc, view = self:get_active_doc()
  if not doc or not doc.lsp_open then return end
  self.current_docview = view
  self:show()
  self:update_symbols()
  self:focus_control(1)
end

---Return to the source document without navigating or changing panel contents.
function SymbolsTree:unfocus()
  self:close_kinds()
  self:swap_active_child()
  if self.current_docview then
    local node = core.root_view.root_node:get_node_for_view(self.current_docview)
    if node then node:set_active_view(self.current_docview) end
  end
end

---Open the existing kind popup, or commit its currently highlighted option.
function SymbolsTree:choose_kind()
  local selector = self.selectbox
  if selector.list_container.visible then
    local row = selector.list:get_selected()
    if row and row > 1 then
      selector.list:on_row_click(row, selector.list:get_row_data(row))
    end
    core.set_active_view(selector)
  elseif #selector.list.rows > 1 then
    self:focus_control(3)
    selector:on_click("left", selector.position.x, selector.position.y)
    selector.list:set_selected(math.max(2, selector:get_selected() + 1))
  end
  core.redraw = true
end

---Highlight a kind option without applying it, skipping the heading row.
---@param direction integer
function SymbolsTree:move_kind(direction)
  local list = self.selectbox.list
  local row = common.clamp((list:get_selected() or 2) + direction, 2, #list.rows)
  list:set_selected(row)
  local bounds = list.rows[row]
  local top = list.scroll.to.y
  if bounds.y < top then top = bounds.y
  elseif bounds.y + bounds.h > top + list.size.y then top = bounds.y + bounds.h - list.size.y end
  list.scroll.to.y = common.clamp(top, 0, math.max(0, list:get_scrollable_size() - list.size.y))
  list.scroll.y = list.scroll.to.y
  list:set_visible_rows()
  core.redraw = true
end

---Jumps to the symbol associated to current or given item.
---@param item? widget.treelist.item
function SymbolsTree:goto_symbol(item)
  item = item or self.tree.selected_item
  if not item or not item.data then return end
  if item.data.uri then
    if not Lsp then Lsp = require "plugins.lsp" end
    Lsp.goto_location({ uri = item.data.uri, range = item.data.range })
    return
  end
  if not self.current_doc then return end
  local line1, col1 = util.toselection(item.data.range, self.current_doc)

  core.try(function()
    local dv = core.root_view:open_doc(
      core.open_doc(self.current_doc.abs_filename)
    )
    core.root_view.root_node:update_layout()
    dv.doc:set_selection(line1, col1, line1, col1)
    dv:scroll_to_line(line1, false, true)
  end)
end

---Update the tree items each time a different docview is focused or
---currently focused related doc is edited.
function SymbolsTree:update_symbols()
  local doc, view = self:get_active_doc()

  if not doc or not doc.lsp_open then
    -- prevent removing symbols for every focused view (eg: TreeView, SearchUI, etc...)
    if
      doc
      or
      (
        self.current_doc
        and
        #core.get_views_referencing_doc(self.current_doc) == 0
      )
    then
      if #self.tree.items < 1 or self.tree.items[1].name ~= "no-symbols" then
        self:clear_current_doc()
        self.tree.items = {
          {name = "no-symbols", label = "No Symbols Found"}
        }
        self.filter_kind = 0
        reset_selectbox(self)
        self.symbols_loaded = false
      end
      if self.auto_hide then
        self:hide()
      end
    end
    return
  end

  self.current_docview = view
  if doc ~= self.current_doc then
    self:save_state()
    self.current_doc = doc
    self.source_results = nil
    self.tree:clear()
    self.tree.scroll.x, self.tree.scroll.to.x = 0, 0
    self.tree.scroll.y, self.tree.scroll.to.y = 0, 0
    ---@type lsp.ui.symbolstree.state
    local state = doc.lsp_symbols_state or { filter_text = "", filter_kind = 0 }
    doc.lsp_symbols_state = state
    self.filter_text, self.filter_kind = state.filter_text, state.filter_kind
    self.textbox:set_text(self.filter_text)
    if doc.lsp_symbols then
      self.last_change_id = doc:get_change_id()
      self:set_results(doc.lsp_symbols)
      return
    end
    self.symbols_loaded = false
    self.tree.items = {
      {name = "loading", label = "Loading..."}
    }
    reset_selectbox(self)
    self.last_change_id = nil
  end
  if doc:get_change_id() == self.last_change_id then return end
  self.last_change_id = doc:get_change_id()

  if self.fetching_docs[doc.abs_filename] then return end

  if not Lsp then Lsp = require "plugins.lsp" end

  self.fetching_docs[doc.abs_filename] = true

  local last_change_id = self.last_change_id
  core.add_thread(function()
    coroutine.yield(1)
    while last_change_id ~= doc:get_change_id() do
      last_change_id = doc:get_change_id()
      coroutine.yield(1)
    end
    if self.current_doc ~= doc or #core.get_views_referencing_doc(doc) == 0 then
      self.fetching_docs[doc.abs_filename] = nil
      return
    end
    self.last_change_id = last_change_id
    local pushed = false
    for _, name in pairs(Lsp.get_active_servers(doc.filename, true)) do
      local server = Lsp.servers_running[name]
      if server.capabilities.documentSymbolProvider then
        pushed = server:push_request('textDocument/documentSymbol', {
          overwrite = true,
          params = {
            textDocument = {
              uri = util.touri(doc.abs_filename),
            }
          },
          callback = function(server, response)
            self.fetching_docs[doc.abs_filename] = nil
            if doc:get_change_id() ~= last_change_id then
              if self.current_doc == doc then self.last_change_id = nil end
              if core.request_update then core.request_update() end
              return
            end
            if #core.get_views_referencing_doc(doc) == 0 then return end
            local active = doc == self.current_doc
            if response.result and #response.result > 0 then
              if active then
                self:set_results(response.result)
              end
              doc.lsp_symbols = response.result
            elseif active then
              self.source_results = nil
              self.tree.items = {
                {name = "no-symbols", label = "No Symbols Found"}
              }
              self.filter_kind = 0
              reset_selectbox(self)
              self.symbols_loaded = false
            end
            if active then core.redraw = true end
          end,
          on_expired = function()
            -- retry if request expired without response
            self:clear_current_doc(doc)
            self.fetching_docs[doc.abs_filename] = nil
            if core.request_update then core.request_update() end
          end
        })
        break
      end
    end
    if not pushed then
      self:clear_current_doc(doc)
      self.fetching_docs[doc.abs_filename] = nil
      if core.request_update then core.request_update() end
    end
  end)
end

function SymbolsTree:update()
  if self.order ~= (config.plugins.lsp.symbols_order or "document")
    or self.expand_all ~= (config.plugins.lsp.symbolstree_expand_all == true)
  then self:refresh_settings() end
  self.selectbox.border.color = self:focused_control() == 3 and style.caret or nil
  self.textbox:set_size(self:get_width() - self.textbox.border.width * 2)
  self.selectbox:set_size(self:get_width() - self.selectbox.border.width * 2)
  self.textbox:update_size_position()
  self.selectbox:update_size_position()

  local textbox_height = self.textbox:get_height()
  local selectbox_height = self.selectbox:get_height()
  self.tree:set_position(0, 0)
  self.tree:set_size(
    self:get_width(),
    self:get_height() - textbox_height - selectbox_height
  )
  self.textbox:set_position(0, self:get_height() - selectbox_height - textbox_height)
  self.selectbox:set_position(0, self:get_height() - selectbox_height)
  if not SymbolsTree.super.update(self) then return false end
  if self:is_visible() then self:update_symbols() end
  return true
end

--
-- Register commands and Key bindings for the SymbolsTree widget
--
local function focused_panel()
  local view = core.active_view
  while view do
    if view:extends(SymbolsTree) then return true, view end
    view = view.parent or (view.floating_options and view.floating_options.owner)
  end
  return false
end

local function focused_rows()
  local found, view = focused_panel()
  return found and view:focused_control() == 1, view
end

local function focused_kinds()
  local found, view = focused_panel()
  return found and view:focused_control() == 3, view
end

local function open_kinds()
  local found, view = focused_kinds()
  return found and view.selectbox.list_container.visible, view
end

command.add(focused_rows, {
  ["lsp-symbols-tree:select-previous"] = function(view)
    view:select_symbol(-1)
  end,

  ["lsp-symbols-tree:select-next"] = function(view)
    view:select_symbol(1)
  end,

  ["lsp-symbols-tree:toggle-expand"] = function(view)
    view.tree:toggle_expand()
  end,

  ["lsp-symbols-tree:open-selected"] = function(view)
    view:goto_symbol()
  end
})

command.add(focused_panel, {
  ["lsp-symbols-tree:unfocus"] = function(view) view:unfocus() end,
  ["lsp-symbols-tree:focus-next-control"] = function(view) view:cycle_focus(1) end,
  ["lsp-symbols-tree:focus-previous-control"] = function(view) view:cycle_focus(-1) end
})

command.add(focused_kinds, {
  ["lsp-symbols-tree:choose-kind"] = function(view) view:choose_kind() end
})

command.add(open_kinds, {
  ["lsp-symbols-tree:next-kind"] = function(view) view:move_kind(1) end,
  ["lsp-symbols-tree:previous-kind"] = function(view) view:move_kind(-1) end,
  ["lsp-symbols-tree:cancel-kind"] = function(view)
    view:close_kinds()
    core.set_active_view(view.selectbox)
  end
})

keymap.add {
  ["tab"]                = "lsp-symbols-tree:focus-next-control",
  ["shift+tab"]          = "lsp-symbols-tree:focus-previous-control",
  ["up"]                 = { "lsp-symbols-tree:previous-kind", "lsp-symbols-tree:select-previous" },
  ["down"]               = { "lsp-symbols-tree:next-kind", "lsp-symbols-tree:select-next" },
  ["left"]               = "lsp-symbols-tree:toggle-expand",
  ["right"]              = "lsp-symbols-tree:toggle-expand",
  ["return"]             = { "lsp-symbols-tree:choose-kind", "lsp-symbols-tree:open-selected" },
  ["space"]              = "lsp-symbols-tree:choose-kind",
  ["escape"]             = { "lsp-symbols-tree:cancel-kind", "lsp-symbols-tree:unfocus" }
}


return SymbolsTree
