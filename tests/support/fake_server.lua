-- Run by `pragtical run` in an empty user folder, where the plugin cannot
-- be required, so json.lua is loaded from beside this script.

local plugin_folder = debug.getinfo(1, "S").source:sub(2)
  :match("^(.*)[/\\]tests[/\\]support[/\\][^/\\]+$")
local json = dofile(plugin_folder .. PATHSEP .. "json.lua")

local SERVER_NAME = "fake-server"
local DIAGNOSTIC_MESSAGE = "fake-server found a problem"

io.stdout:setvbuf("no")


---@return table? message Nothing once the client closes the pipe.
local function read_message()
  local content_length
  while true do
    local header = io.stdin:read("*l")
    if not header then return nil end
    header = header:gsub("\r$", "")
    if header == "" then break end
    content_length = tonumber(header:match("^Content%-Length:%s*(%d+)$"))
      or content_length
  end
  if not content_length then return nil end
  return json.decode(io.stdin:read(content_length))
end


---@param message table
local function send_message(message)
  message.jsonrpc = "2.0"
  local body = json.encode(message)
  io.stdout:write(("Content-Length: %d\r\n\r\n%s"):format(#body, body))
end


---@param request table
---@param result any
local function answer(request, result)
  send_message({ id = request.id, result = result or json.null })
end


local function publish_one_diagnostic(uri)
  send_message({
    method = "textDocument/publishDiagnostics",
    params = {
      uri = uri,
      diagnostics = {
        {
          range = {
            start = { line = 0, character = 0 },
            ["end"] = { line = 0, character = 1 },
          },
          severity = 1,
          message = DIAGNOSTIC_MESSAGE,
        },
      },
    },
  })
end


local diagnose_uri
while true do
  local message = read_message()
  if not message or message.method == "exit" then break end

  if message.method == "initialize" then
    diagnose_uri = (message.params.initializationOptions or {}).diagnose_uri
    answer(message, {
      capabilities = { textDocumentSync = 1 },
      serverInfo = { name = SERVER_NAME, version = "1" },
    })
  elseif message.method == "initialized" then
    if diagnose_uri then publish_one_diagnostic(diagnose_uri) end
  elseif message.id ~= nil then
    -- Covers shutdown, and any request the client adds later: an answer of
    -- null keeps the client from waiting out its timeout.
    answer(message, nil)
  end
end

os.exit(0)
