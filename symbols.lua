local symbols = {}

---@class lsp.symbols.kind
---@field name string
---@field icon string
---@field color? string Syntax color name; nil uses the normal text color

-- UI-only kind; zero is reserved for the All filter.
local UNKNOWN_KIND = -1
local kinds = {
  [UNKNOWN_KIND] = { name = "Unknown", icon = '' }, -- U+F128
  { name = "File",          color = "string",   icon = '' }, -- U+F718
  { name = "Module",        color = "literal",  icon = '' }, -- U+F487
  { name = "Namespace",     color = "literal",  icon = '' }, -- U+EA8B
  { name = "Package",       color = "literal",  icon = '' }, -- U+F487
  { name = "Class",         color = "literal",  icon = 'ﴯ' }, -- U+FD2F
  { name = "Method",        color = "function", icon = '' }, -- U+F6A6
  { name = "Property",      color = "keyword2", icon = 'ﰠ' }, -- U+FC20
  { name = "Field",         color = "keyword2", icon = 'ﰠ' }, -- U+FC20
  { name = "Constructor",   color = "literal",  icon = '' }, -- U+F423
  { name = "Enum",          color = "keyword2", icon = '' }, -- U+F15D
  { name = "Interface",     color = "literal",  icon = '' }, -- U+F0E8
  { name = "Function",      color = "function", icon = '' }, -- U+F794
  { name = "Variable",      color = "keyword2", icon = '' }, -- U+F52A
  { name = "Constant",      color = "number",   icon = '' }, -- U+F8FE
  { name = "String",        color = "string",   icon = '' }, -- U+F77E
  { name = "Number",        color = "number",   icon = '' }, -- U+F89F
  { name = "Boolean",       color = "number",   icon = '' }, -- U+F694
  { name = "Array",         color = "keyword2", icon = 'פּ' }, -- U+FB44
  { name = "Object",        color = "keyword2", icon = '' }, -- U+F0E8
  { name = "Key",           color = "string",   icon = '' }, -- U+F80A
  { name = "Null",          color = "number",   icon = '' }, -- U+EB66
  { name = "EnumMember",    color = "number",   icon = '' }, -- U+F15D
  { name = "Struct",        color = "keyword2", icon = 'פּ' }, -- U+FB44
  { name = "Event",         color = "keyword",  icon = '' }, -- U+F0E7
  { name = "Operator",      color = "operator", icon = '' }, -- U+F694
  { name = "TypeParameter", color = "literal",  icon = '' }  -- U+EA92
}

---Resolve a server kind to the shared presentation and a safe UI kind.
---@param kind any
---@return lsp.symbols.kind
---@return lsp.protocol.SymbolKind | -1
function symbols.get_kind(kind)
  return kinds[kind] or kinds[UNKNOWN_KIND], kinds[kind] and kind or UNKNOWN_KIND
end

---Navigation data shared by symbol tree rows and picker results.
---@class lsp.symbols.itemdata
---@field range lsp.protocol.Range
---@field type lsp.protocol.SymbolKind | -1
---@field uri? lsp.protocol.DocumentUri

---Independent UI records: sorting and filtering never modify protocol responses.
---@class lsp.symbols.item : widget.treelist.item
---@field data lsp.symbols.itemdata
---@field source lsp.protocol.DocumentSymbol | lsp.protocol.SymbolInformation
---@field childs? lsp.symbols.item[]
---@field path string Qualified display name
---@field search_text string Qualified name and kind
---@field ordinal integer Original response traversal order, used to break ties
---@field matched boolean Whether the symbol itself matches the current filter
---@field score? number Best match in this symbol's branch

---@param items lsp.symbols.item[]
---@param target lsp.symbols.item
---@return boolean
local function remove_item(items, target)
  for index, item in ipairs(items) do
    if item == target then table.remove(items, index); return true end
    if item.childs and remove_item(item.childs, target) then return true end
  end
  return false
end

---@param items lsp.symbols.item[]
---@param name string
---@param matches lsp.symbols.item[]
local function find_named(items, name, matches)
  for _, item in ipairs(items) do
    if item.name == name then matches[#matches + 1] = item end
    if item.childs then find_named(item.childs, name, matches) end
  end
end

---@param items lsp.symbols.item[]
---@param name string
---@return lsp.symbols.item?
local function find_container(items, name)
  if name:find(">", 1, true) then
    local found
    for part in name:gmatch("[^>]+") do
      found = nil
      for _, item in ipairs(items) do
        if item.name == part then found = item; break end
      end
      if not found then return end
      items = found.childs or {}
    end
    return found
  end
  local matches = {}
  find_named(items, name, matches)
  if #matches == 1 then return matches[1] end
end

---@param item lsp.symbols.item
---@param target lsp.symbols.item
---@return boolean
local function contains(item, target)
  if item == target then return true end
  for _, child in ipairs(item.childs or {}) do
    if contains(child, target) then return true end
  end
  return false
end

---Build a hierarchy, preserving the existing unambiguous flat-container grouping.
---@param results lsp.protocol.DocumentSymbol[] | lsp.protocol.SymbolInformation[]
---@return lsp.symbols.item[]
function symbols.build(results)
  local ordinal = 0
  local function build(list)
    local items, original = {}, {}
    for _, result in ipairs(list) do
      ordinal = ordinal + 1
      local kind, id = symbols.get_kind(result.kind)
      local item = {
        name = result.name, label = result.name, icon = kind.icon,
        tooltip = kind.name, source = result, ordinal = ordinal,
        data = {
          range = result.selectionRange or result.range or result.location.range,
          uri = result.uri or (result.location and result.location.uri),
          type = id
        }
      }
      if result.children and #result.children > 0 then item.childs = build(result.children) end
      items[#items + 1], original[#original + 1] = item, item
    end
    for _, item in ipairs(original) do
      if item.source.containerName then
        local container = find_container(items, item.source.containerName)
        if container and not contains(item, container) then
          remove_item(items, item)
          container.childs = container.childs or {}
          container.childs[#container.childs + 1] = item
        end
      end
    end
    return items
  end
  local items = build(results)
  local function qualify(list, parent)
    for _, item in ipairs(list) do
      item.path = parent == "" and item.name or parent .. "/" .. item.name
      item.search_text = item.path .. "||" .. item.tooltip
      if item.childs then qualify(item.childs, item.path) end
    end
  end
  qualify(items, "")
  return items
end

---@param a lsp.symbols.item
---@param b lsp.symbols.item
---@return boolean
local function document_order(a, b)
  local ap, bp = a.data.range.start, b.data.range.start
  if ap.line ~= bp.line then return ap.line < bp.line end
  if ap.character ~= bp.character then return ap.character < bp.character end
  return a.ordinal < b.ordinal
end

---Order sibling branches and mark matches, retaining ancestor context.
---@param items lsp.symbols.item[]
---@param mode "document" | "name" | "fuzzy"
---@param query? string
---@param kind? integer Zero or nil accepts all symbol kinds
function symbols.order(items, mode, query, kind)
  query = query or ""
  for _, item in ipairs(items) do
    local score = query == "" and 0 or system.fuzzy_match(item.search_text, query, false)
    item.matched = not not score and (not kind or kind == 0 or item.data.type == kind)
    item.score = item.matched and score or nil
    if item.childs then
      symbols.order(item.childs, mode, query, kind)
      for _, child in ipairs(item.childs) do
        if child.score and (not item.score or child.score > item.score) then
          item.score = child.score
        end
      end
    end
  end
  table.sort(items, function(a, b)
    if mode == "name" then
      local an, bn = utf8extra.lower(a.name), utf8extra.lower(b.name)
      if an ~= bn then return an < bn end
    elseif mode == "fuzzy" and query ~= "" then
      if a.score ~= b.score then
        if a.score == nil then return false end
        if b.score == nil then return true end
        return a.score > b.score
      end
    end
    return document_order(a, b)
  end)
end

---Flatten a hierarchy in display order, optionally excluding unmatched branches.
---@param items lsp.symbols.item[]
---@param filtered? boolean
---@return lsp.symbols.item[]
function symbols.flatten(items, filtered)
  local result = {}
  local function visit(list)
    for _, item in ipairs(list) do
      if not filtered or item.score ~= nil then
        result[#result + 1] = item
        if item.childs then visit(item.childs) end
      end
    end
  end
  visit(items)
  return result
end

return symbols
