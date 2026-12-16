-- Class in charge of establishing communication with an LSP server and
-- managing requests, notifications and responses from both the server
-- and the client that is establishing the connection.
--
-- @copyright Jefferson Gonzalez
-- @license MIT
-- @inspiration: https://github.com/orbitalquark/textadept-lsp

local core = require "core"
local json = require "plugins.lsp.json"
local util = require "plugins.lsp.util"
local protocol = require "plugins.lsp.protocol"
local transport = require "plugins.lsp.transport"
local WorkProgress = require "plugins.lsp.workprogress"
local Object = require "core.object"

---@alias lsp.server.protocolparams lsp.protocol.LSPArray | lsp.protocol.LSPObject
---@alias lsp.server.protocolmessage lsp.protocol.RequestMessage | lsp.protocol.ResponseMessage | lsp.protocol.NotificationMessage
---@alias lsp.server.locationresult lsp.protocol.Location | lsp.protocol.LocationLink | lsp.protocol.Location[] | lsp.protocol.LocationLink[]
---@alias lsp.server.callback fun(server: lsp.server, ...)
---@alias lsp.server.timeoutcb fun(server: lsp.server, ...)
---@alias lsp.server.requestcb fun(server: lsp.server, request: lsp.protocol.RequestMessage)
---@alias lsp.server.notificationcb fun(server: lsp.server, params: lsp.protocol.LSPAny)
---@alias lsp.server.responsecb fun(server: lsp.server, response: lsp.protocol.ResponseMessage, request?: lsp.server.request)

---@class lsp.server.languagematch
---@field id string
---@field pattern string

---@class lsp.server.request
---@field id integer
---@field method string
---@field data lsp.protocol.LSPAny
---Notifications may defer parameter construction until the sender starts.
---@field params lsp.server.protocolparams | fun(): lsp.server.protocolparams
---Optional notification coalescing key, matched together with the method.
---@field overwrite_key? string
---@field callback? lsp.server.responsecb
---@field on_expired? lsp.server.callback
---@field overwritten boolean
---@field overwritten_callback lsp.server.responsecb | nil
---@field sending boolean
---@field raw_data string | fun(): string
---@field timeout number
---@field timeout_callback lsp.server.timeoutcb | nil
---@field timestamp number
---@field times_sent integer

---LSP Server communication library.
---@class lsp.server : core.object
---@field public name string
---@field public language string | lsp.server.languagematch[]
---@field public file_patterns table<integer, string>
---@field public current_request integer
---@field public init_options lsp.protocol.LSPObject
---@field public settings lsp.protocol.LSPObject | nil
---@field public event_listeners table<string, lsp.server.callback[]>
---@field public message_listeners table<string, lsp.server.notificationcb[]>
---@field public request_listeners table<string, lsp.server.requestcb[]>
---@field public request_list lsp.server.request[]
---@field public response_list lsp.protocol.ResponseMessage[]
---@field public notification_list lsp.server.request[]
---@field public raw_list lsp.server.request[]
---@field public work_progress lsp.workprogress
---@field public pending_message_requests integer Number of server questions awaiting a user response.
---@field public command table<integer, string>? 
---@field public write_fails integer
---@field public write_fails_before_shutdown integer
---@field public verbose boolean
---@field public initialized boolean
---@field public hitrate_list table<string, { count: integer, timestamp: integer }>
---@field public requests_per_second integer
---@field public transport lsp.transport | nil
---@field public quit_timeout number
---@field public exit_timer lsp.timer | nil
---@field public capabilities lsp.protocol.server.ServerCapabilities | nil
---@field public custom_capabilities lsp.protocol.client.ClientCapabilities | lsp.protocol.LSPObject | nil
---@field public yield_on_reads boolean
---@field public running boolean
---@field public writing? boolean A frame is being sent, possibly suspended on a partial write.
---@field public stopped? boolean
---@field public fatal_error boolean
---@field public incremental_changes boolean
---@field public shutdown_reason string | nil
---@field public restarts_count integer
---@field public max_restarts integer
---@field public transport_kind lsp.transport.kind
---@field public host string | nil
---@field public port integer | nil
local Server = Object:extend()

---LSP Server constructor options
---@class lsp.server.options
---Name of the server
---@field name string
---Programming language identifier
---Can be a string or a table.
---If the table is empty, the file extension will be used instead.
---The table should be an array of tables containing `id` and `pattern`.
---The `pattern` will be matched with the file path.
---Will use the `id` of the first `pattern` that matches.
---If no pattern matches, the file extension will be used instead.
---@field language string | lsp.server.languagematch[]
---Lua patterns to match the language files
---@field file_patterns table<integer, string>
---Command to launch LSP server and optional arguments
---@field command? table<integer, string>
---Communication backend to use (default: "stdio")
---@field transport? lsp.transport.kind
---Host name or address to connect to on tcp mode
---@field host? string
---TCP port to connect to on tcp mode
---@field port? integer
---On Windows, avoid running the LSP server with cmd.exe (default: false)
---@field windows_skip_cmd boolean
---Enviroment variables to set for the server command.
---@field env table<string, string>
---Seconds before closing the server when not needed anymore (default: 60)
---@field quit_timeout number
---Optional table of settings to pass into the lsp
---Note that also having a settings.json or settings.lua in
---your workspace directory is supported
---@field settings lsp.protocol.LSPObject
---Optional table of initializationOptions for the LSP
---@field init_options lsp.protocol.LSPObject
---Optional table of capabilities that will be merged with our default one
---@field custom_capabilities lsp.protocol.client.ClientCapabilities | lsp.protocol.LSPObject
---Called when the server is started allowing subscription of listeners, etc...
---@field on_start? fun(server: lsp.server)
---Set by default to 16 should only be modified if having issues with a server
---@field requests_per_second number
---Some servers like bash language server support incremental changes
---which are more performant but don't advertise it, set to true to force
---incremental changes even if server doesn't advertise them
---@field incremental_changes boolean
---On some servers the language extension is not the proper language identifier
---to send, set to true to always send 'language' property as identifier
---@field id_not_extension boolean
---Tell the server if we want to enable snippets
---@field snippets boolean
---Tell the server we support snippets even if snippet plugins not installed
---@field fake_snippets boolean
---Set to true to generate debugging messages
---@field verbose boolean

---Default timeout when sending a request to lsp server.
---@type integer Time in seconds
Server.DEFAULT_TIMEOUT = 10

---The maximum amount of data to retrieve when reading from server.
---@type integer Amount of bytes
Server.BUFFER_SIZE = 1024 * 10

---@class lsp.server.requestoptions
---Parameters to send. Notifications may use a function evaluated once on send.
---@field params lsp.server.protocolparams | fun(): lsp.server.protocolparams
---Optional data appended to request.
---@field data lsp.protocol.LSPAny
---Default callback executed when a response is received.
---@field callback lsp.server.responsecb
---Default callback executed when the request expires before receiving a response.
---@field on_expired lsp.server.callback
---Substitute same previous request with new one if not sent.
---@field overwrite boolean
---Only overwrite notifications with the same method and key (default: nil).
---@field overwrite_key? string
---Executed in place of original response callback if the request should have been overwritten but was already sent.
---@field overwritten_callback lsp.server.responsecb
---Request body, or a function evaluated once when the sender starts the request.
---@field raw_data string | fun(): string
---Timeout in seconds to consider the request unanswered.
---@field timeout? number
---Callback executed when the request times out.
---@field timeout_callback? lsp.server.timeoutcb

---Get a completion kind label from its id or empty string if not found.
---@param id lsp.protocol.CompletionItemKind
---@return string
function Server.get_completion_item_kind(id)
  return protocol.CompletionItemKindString[id] or ""
end

---Get list of supported completion kinds.
---@return lsp.protocol.CompletionItemKind[]
function Server.get_completion_items_kind_list()
  local list = {}
  for i = 1, #protocol.CompletionItemKindString do
    if i ~= 15 then --Disable snippets
      table.insert(list, i)
    end
  end
  return list
end

---Get a symbol kind label from its id or empty string if not found.
---@param id lsp.protocol.SymbolKind
---@return string
function Server.get_symbol_kind(id)
  return protocol.SymbolKindString[id] or ""
end

---Get list of symbol kinds.
---@return table<integer,integer>
function Server.get_symbols_kind_list()
  local list = {}
  for i = 1, #protocol.SymbolKindString do
    list[i] = i
  end
  return list
end

---Given a ServerCapabilities object, return a "normalized" version
---that simplifies capabilities checks.
---@param capabilities lsp.protocol.server.ServerCapabilities
---@return lsp.protocol.server.ServerCapabilities
function Server.normalize_server_capabilities(capabilities)
  local cap = util.deep_merge({ }, capabilities)
  local tds = {
    openClose = false,
    change = false,
    willSave = false,
    willSaveWaitUntil = false,
    save = false
  }
  if cap.textDocumentSync then
    if type(cap.textDocumentSync) ~= "table" then
      -- Convert TextDocumentSyncKind into TextDocumentSyncOptions
      tds = util.deep_merge(tds, {
        openClose = true,
        change = cap.textDocumentSync,
        save = {
          includeText = false
        }
      })
      cap.textDocumentSync = nil
    else
      tds = util.deep_merge(tds, cap.textDocumentSync)
      if type(tds.save) ~= "table" and tds.save then
        tds.save = {
          includeText = false
        }
      end
    end
  end
  cap.textDocumentSync = util.deep_merge(cap.textDocumentSync, tds)
  return cap
end

---Instantiates a new LSP server.
---@param options lsp.server.options
function Server:new(options)
  Server.super.new(self)

  self.name = options.name
  self.language = options.language
  self.file_patterns = options.file_patterns
  self.current_request = 0
  self.init_options = options.init_options or {}
  self.settings = options.settings or nil
  self.event_listeners = {}
  self.message_listeners = {}
  self.request_listeners = {}
  self.request_list = {}
  self.response_list = {}
  self.notification_list = {}
  self.raw_list = {}
  self.work_progress = WorkProgress()
  self.pending_message_requests = 0
  self.command = options.command
  self.transport_kind = options.transport or "stdio"
  self.host = options.host
  self.port = options.port
  self.write_fails = 0
  self.fatal_error = false
  self.snippets = options.snippets
  self.fake_snippets = options.fake_snippets or false
  -- TODO: We may need to lower this but tests so far show that some servers
  -- may actually fail to write many of the request sent to it if it is
  -- indexing the workspace source code or other heavy tasks.
  self.write_fails_before_shutdown = 60
  self.verbose = options.verbose or false
  self.last_restart = system.get_time()
  self.initialized = false
  self.shutdown_reason = nil
  self.restarts_count = 0
  self.max_restarts = -1
  self.hitrate_list = {}
  self.requests_per_second = options.requests_per_second or 16

  if self.transport_kind == "tcp" and not rawget(_G, "net") then
    self.fatal_error = true
    self.shutdown_reason = "tcp transport requires the Pragtical net module, but it is disabled or unavailable"
    return
  end

  self.transport = transport.new(options)
  self.quit_timeout = options.quit_timeout or 60
  self.exit_timer = nil
  self.capabilities = nil
  self.custom_capabilities = options.custom_capabilities
  self.yield_on_reads = false
  self.incremental_changes = options.incremental_changes or false

  self.read_responses_coroutine = nil

  if self.transport.startup_error then
    self.fatal_error = true
    self.shutdown_reason = self.transport.startup_error
  end

  if options.on_start then options.on_start(self) end
end

---Starts the LSP server process, any listeners should be registered before
---calling this method and this method should be called before any pushes.
---@param workspace string
---@param editor_name? string
---@param editor_version? string
function Server:initialize(workspace, editor_name, editor_version)
  local root_uri = util.touri(workspace);

  self.running = false
  self.path = workspace or ""
  self.editor_name = editor_name or "unknown"
  self.editor_version = editor_version or "0.1"

  self:push_request('initialize', {
    timeout = 10,
    params = {
      processId = system["get_process_id"] and system.get_process_id() or nil,
      clientInfo = {
        name = editor_name or "unknown",
        version = editor_version or "0.1"
      },
      -- TODO: locale
      rootPath = workspace,
      rootUri = root_uri,
      workspaceFolders = {
        {uri = root_uri, name = util.getpathname(workspace)}
      },
      initializationOptions = self.init_options,
      capabilities = util.deep_merge({
        workspace = {
          configuration = true, -- 'workspace/configuration' requests
          applyEdit = true,
          workspaceEdit = {
            documentChanges = true,
            resourceOperations = {"create", "rename", "delete"},
            failureHandling = "abort"
          },
          executeCommand = {}
        },
        textDocument = {
          synchronization = {
            -- willSave = true,
            -- willSaveWaitUntil = true,
            didSave = true,
            -- dynamicRegistration = false -- not supported
          },
          completion = {
            -- dynamicRegistration = false, -- not supported
            completionItem = {
              -- Snippets are required by css-languageserver
              snippetSupport = self.snippets or self.fake_snippets,
              -- commitCharactersSupport = true,
              documentationFormat = {'markdown', 'plaintext'},
              -- deprecatedSupport = false, -- simple autocompletion list
              -- preselectSupport = true
              -- tagSupport = {valueSet = {}},
              insertReplaceSupport = true,
              resolveSupport = {properties = {'documentation', 'detail'}},
              -- insertTextModeSupport = {valueSet = {}}
            },
            completionItemKind = {
              valueSet = Server.get_completion_items_kind_list()
            }
            -- contextSupport = true
          },
          hover = {
            -- dynamicRegistration = false, -- not supported
            contentFormat = {'markdown', 'plaintext'}
          },
          signatureHelp = {
            -- dynamicRegistration = false, -- not supported
            signatureInformation = {
              documentationFormat = {'plaintext'}
              -- parameterInformation = {labelOffsetSupport = true},
              -- activeParameterSupport = true
            }
            -- contextSupport = true
          },
          -- references = {dynamicRegistration = false}, -- not supported
          -- documentHighlight = {dynamicRegistration = false}, -- not supported
          documentSymbol = {
            -- dynamicRegistration = false, -- not supported
            symbolKind = {valueSet = Server.get_symbols_kind_list()},
            hierarchicalDocumentSymbolSupport = true
            -- tagSupport = {valueSet = {}},
            -- labelSupport = true
          },
          -- diagnostic = {
          --   dynamicRegistration = true,
          --   relatedDocumentSupport = false
          -- },
          -- formatting = {dynamicRegistration = false},-- not supported
          -- rangeFormatting = {dynamicRegistration = false}, -- not supported
          -- onTypeFormatting = {dynamicRegistration = false}, -- not supported
          -- declaration = {
          --  dynamicRegistration = false, -- not supported
          --  linkSupport = true
          -- }
          -- definition = {
          --  dynamicRegistration = false, -- not supported
          --  linkSupport = true
          -- },
          -- typeDefinition = {
          --  dynamicRegistration = false, -- not supported
          --  linkSupport = true
          -- },
          -- implementation = {
          --  dynamicRegistration = false, -- not supported
          --  linkSupport = true
          -- },
          codeAction = {
           -- dynamicRegistration = false, -- not supported
           codeActionLiteralSupport = {
             codeActionKind = {
               valueSet = {
                 protocol.CodeActionKind.Empty,
                 protocol.CodeActionKind.QuickFix,
                 protocol.CodeActionKind.Refactor,
                 protocol.CodeActionKind.RefactorExtract,
                 protocol.CodeActionKind.RefactorInline,
                 protocol.CodeActionKind.RefactorRewrite,
                 protocol.CodeActionKind.Source,
                 protocol.CodeActionKind.SourceOrganizeImports,
                 protocol.CodeActionKind.SourceFixAll
               }
             }
           },
           isPreferredSupport = true,
           disabledSupport = true,
           dataSupport = true,
           resolveSupport = {properties = {"edit", "command"}},
           honorsChangeAnnotations = false
          },
          -- codeLens = {dynamicRegistration = false}, -- not supported
          -- documentLink = {
          --  dynamicRegistration = false, -- not supported
          --  tooltipSupport = true
          -- },
          -- colorProvider = {dynamicRegistration = false}, -- not supported
          -- rename = {
          --  dynamicRegistration = false, -- not supported
          --  prepareSupport = false
          -- },
          publishDiagnostics = {
            relatedInformation = true,
            tagSupport = {
              valueSet = {
                protocol.DiagnosticTag.Unnecessary,
                protocol.DiagnosticTag.Deprecated
              }
            },
            versionSupport = true,
            codeDescriptionSupport = true,
            dataSupport = false
          },
          -- foldingRange = {
          --  dynamicRegistration = false, -- not supported
          --  rangeLimit = ?,
          --  lineFoldingOnly = true
          -- },
          -- selectionRange = {dynamicRegistration = false}, -- not supported
          -- linkedEditingRange = {dynamicRegistration = false}, -- not supported
          -- callHierarchy = {dynamicRegistration = false}, -- not supported
          -- semanticTokens = {
          --  dynamicRegistration = false, -- not supported
          --  requests = {},
          --  tokenTypes = {},
          --  tokenModifiers = {},
          --  formats = {},
          --  overlappingTokenSupport = true,
          --  multilineTokenSupport = true
          -- },
          -- moniker = {dynamicRegistration = false} -- not supported
        },
        window = {
          workDoneProgress = true,
          showMessage = {
            messageActionItem = { additionalPropertiesSupport = true }
          },
          showDocument = { support = true }
        },
        general = {
          -- regularExpressions = {},
          -- markdown = {},
          positionEncodings = {
            protocol.PositionEncodingKind.UTF16
          }
        },
        -- experimental = nil
      }, self.custom_capabilities)
    },
    callback = function(server, response)
      if server.verbose then
        server:log(
          "Processing initialization response:\n%s",
          util.jsonprettify(json.encode(response))
        )
      end
      local result = response.result
      if result then
        server.capabilities = Server.normalize_server_capabilities(result.capabilities)
        server.info = result.serverInfo

        if server.info then
          server:log(
            'Connected to %s %s',
            server.info.name,
            server.info.version or '(unknown version)'
          )
        end

        if not server:notify('initialized') then
          server:shutdown_if_needed()
          return
        end

        -- We wait a few seconds to prevent initialization issues
        coroutine.yield(3)
        if server.stopped then return end
        server.initialized = true;
        server:send_event_signal("initialized", server, result)
      end
    end
  })
end

---Register an event listener.
---@param event_name string
---@param callback lsp.server.callback
function Server:add_event_listener(event_name, callback)
  if self.verbose then
    self:log(
      "Listening for event '%s'",
      event_name
    )
  end

  if not self.event_listeners[event_name] then
    self.event_listeners[event_name] = {}
  end
  table.insert(self.event_listeners[event_name], callback)
end

function Server:send_event_signal(event_name, ...)
  if self.event_listeners[event_name] then
    for _, l in ipairs(self.event_listeners[event_name]) do
      l(self, ...)
    end
  else
    self:on_event(event_name)
  end
end

function Server:on_event(event_name)
  if self.verbose then
    self:log("Received event '%s'", event_name)
  end
end

---Send a message to the server that doesn't needs a response.
---@param method string
---@param params? lsp.server.protocolparams
---@return boolean sent
function Server:notify(method, params)
  local message = {
    jsonrpc = '2.0',
    method = method,
    params = params or {}
  }

  local data = json.encode(message, false, true)

  if self.verbose then
    self:log("Sending notification:\n%s", util.jsonprettify(data))
  end

  local sent, errmsg = self:write_request(data)

  if not sent and self.verbose then
    self:log(
      "Could not send '%s' notification with error: %s",
      method,
      errmsg or "unknown"
    )
  end

  return sent
end

---Reply to a server request.
---@param id integer
---@param result lsp.protocol.LSPAny
---@return boolean sent
function Server:respond(id, result)
  local message = {
    jsonrpc = '2.0',
    id = id,
    result = result
  }

  local data = json.encode(message)

  if self.verbose then
    self:log("Responding to '%d':\n%s", id, util.jsonprettify(data))
  end

  local sent, errmsg = self:write_request(data)

  if not sent and self.verbose then
    self:log("Could not send response with error: %s", errmsg or "unknown")
  end

  return sent
end

---Respond to a an unknown server request with a method not found error code.
---@param id integer
---@param error_message? string
---@param error_code? lsp.protocol.ErrorCodes
---@return boolean sent
function Server:respond_error(id, error_message, error_code)
  local message = {
    jsonrpc = '2.0',
    id = id,
    error = {
      code = error_code or protocol.ErrorCodes.MethodNotFound,
      message = error_message or "method not found"
    }
  }

  local data = json.encode(message)

  if self.verbose then
    self:log("Responding error to '%d':\n%s", id, util.jsonprettify(data))
  end

  local sent, errmsg = self:write_request(data)

  if not sent and self.verbose then
    self:log("Could not send response with error: %s", errmsg or "unknown")
  end

  return sent
end

---Sends one of the queued notifications.
function Server:process_notifications()
  if not self.initialized or self.writing then return end
  if not self:update_transport() then return end
  local request = self.notification_list[1]
  if not request or request.sending then return end

  request.sending = true
  local params = request.params
  if type(params) == "function" then params = params() end
  if not self:notify(request.method, params) then
    self:shutdown_if_needed()
    return
  end
  table.remove(self.notification_list, 1)
  self.write_fails = 0
  if request.callback then request.callback(self) end
  return request
end

---Sends one of the queued client requests and expires timed out ones.
function Server:process_requests()
  if self.writing then return end
  local ready, pending = self:update_transport()
  if pending or not ready then return nil end
  local remove_request = nil
  for index, request in ipairs(self.request_list) do
    -- Initialization may wait for the user to answer a server question.
    if request.id == 1 and self.pending_message_requests > 0 then
      request.timestamp = os.time() + (request.timeout or Server.DEFAULT_TIMEOUT)
    end
    if request.times_sent > 0 and request.timestamp < os.time() then
      if request.id ~= 1 then -- Initialize request may take some time
        remove_request = index
      else
        self.shutdown_reason = "could not initialize"
        self.max_restarts = 1
        self.fatal_error = true
        self:shutdown_if_needed()
        return nil
      end
      break
    end

    if request.times_sent == 0 then
      -- only process when initialized or the initialize request
      -- which should be the first one.
      if not self.initialized and request.id ~= 1 then
        return nil
      end

      local message = {
        jsonrpc = '2.0',
        id = request.id,
        method = request.method,
        params = request.params or {}
      }

      local data = json.encode(message)

      request.sending = true
      local written, errmsg = self:write_request(data)
      request.sending = false

      if self.verbose then
        if written then
          self:log(
            "Sent request '%s':\n%s",
            request.method,
            util.jsonprettify(data)
          )
        else
          self:log(
            "Failed sending request '%s' with error: %s\n%s",
            request.method,
            errmsg or "unknown",
            util.jsonprettify(data)
          )
        end
      end

      if written then
        request.timestamp = os.time() + (request.timeout or Server.DEFAULT_TIMEOUT)
        request.times_sent = 1
        self.write_fails = 0
        return request
      else
        request.timestamp = os.time() + 1
        self:shutdown_if_needed()
        return nil
      end
    end
  end

  if remove_request then
    local request = table.remove(self.request_list, remove_request)
    if request.on_expired then request.on_expired(self) end
    if self.verbose then
      self:log("Request '%s' expired without response", remove_request)
    end
    if request.timeout_callback then
      request.timeout_callback(self)
    end
  end

  return nil
end

---Read the lsp server stdout, parse any responses, requests or
---notifications and properly dispatch signals to any listeners.
function Server:process_responses()
  local ready, pending = self:update_transport()
  if pending or not ready then return end
  local responses = self:read_responses(0)

  if type(responses) == "table" then
    for _, response in pairs(responses) do
      if self.verbose then
        self:log(
          "Processing Response:\n%s",
          util.jsonprettify(json.encode(response))
        )
      end
      if not response.id then
        -- A notification, event or generic message was received
        self:send_message_signal(response)
      elseif
        response.result
        or
        (not response.params and not response.method)
      then
        -- An actual request response was received
        self:send_response_signal(response)
      else
        -- The server is making a request
        self:send_request_signal(response)
      end
    end
  end

  return responses
end

---Sends all queued client responses to server.
function Server:process_client_responses()
  if self.writing then return end
  -- Servers can ask window/showMessageRequest before initialize completes.
  local ready, pending = self:update_transport()
  if pending or not ready then return end

  ::send_responses::
  for index, response in ipairs(self.response_list) do
    local message = {
      jsonrpc = '2.0',
      id = response.id
    }

    if response.result then
      message.result = response.result
    else
      message.error = response.error
    end

    local data = json.encode(message)

    if self.verbose then
        self:log("Sending client response:\n%s", util.jsonprettify(data))
    end

    local written, errmsg = self:write_request(data)

    if self.verbose then
      if not written then
        self:log(
          "Failed sending client response '%s' with error: %s",
          response.id,
          errmsg or "unknown"
        )
      end
    end

    if written then
      self.write_fails = 0
      table.remove(self.response_list, index)
      -- restart loop after removing from table to prevent issues
      goto send_responses
    else
      self:shutdown_if_needed()
      return
    end
  end
end

---Should be called periodically to prevent the server from stalling
---because of not flushing the stderr (especially true of clangd).
---@param log_errors boolean
function Server:process_errors(log_errors)
  if not self:update_transport() then return end
  local errors = self:read_errors(0)

  if #errors > 0 and log_errors then
    self:log("Error: \n'%s'", errors)
  end

  return errors
end

local write_chunk_size = 64 * 1024
local write_timeout = 60

---Keep the frame and offset on the writer coroutine until every byte is
---accepted. Restarting a partially written frame corrupts the JSON-RPC stream.
---@param data string
---@param chunk_size? integer
---@return boolean sent
---@return string? errmsg
function Server:send_data(data, chunk_size)
  if self.writing or self.stopped then return false, "writer unavailable" end
  self.writing = true
  chunk_size = chunk_size or write_chunk_size
  local offset, retries = 0, 0
  local chunk
  local yieldable = coroutine.isyieldable()
  local last_progress = system.get_time()
  local deadline = last_progress + 0.002
  while offset < #data do
    chunk = chunk or data:sub(offset + 1, offset + chunk_size)
    local written, err = self.transport:write(chunk)
    local now = system.get_time()
    if written and written > 0 then
      offset = offset + written
      chunk = nil
      last_progress, retries = now, 0
    else
      retries = retries + 1
      -- The editor's writer can always yield. Synchronous callers (e.g.
      -- exit) must not spin on a blocked pipe while shutting down.
      if err or now - last_progress >= write_timeout or (not yieldable and retries > 1) then
        self.writing = false
        self.fatal_error = true
        if not self.initialized then self.max_restarts = 1 end
        self.shutdown_reason = err or "transport write timed out"
        return false, self.shutdown_reason
      end
    end
    if yieldable and offset < #data and (retries > 0 or now >= deadline) then
      coroutine.yield(math.min(retries + 1, 10) / 1000)
      if self.stopped then return false, "transport stopped" end
      deadline = system.get_time() + 0.002
    end
  end
  self.writing = false
  return true
end

---Send one queued raw message using bounded writes.
function Server:process_raw()
  if not self.initialized or self.writing then return end
  if not self:update_transport() then return end
  -- Wait for initialization traffic before sending large messages.
  if #self.notification_list > 0 or #self.request_list > 0
    or #self.response_list > 0 then return end

  local raw = self.raw_list[1]
  if not raw or raw.sending then return end
  raw.sending = true
  local data = raw.raw_data
  if type(data) == "function" then data = data() end
  if not self:write_request(data, 10 * 1024) then
    self:shutdown_if_needed()
    return
  end

  self.write_fails = 0
  coroutine.yield(0.001)
  if self.stopped then return end
  table.remove(self.raw_list, 1)
  if raw.callback then raw.callback(self, raw) end
end

---Help controls the amount of requests sent to the lsp server per second
---which prevents overloading it and causing a pipe hang.
---@param type string
---@return boolean true if max hitrate was reached
function Server:hitrate_reached(type)
  if not self.hitrate_list[type] then
    self.hitrate_list[type] = {
      count = 1,
      timestamp = os.time() + 1
    }
  elseif self.hitrate_list[type].timestamp > os.time() then
    if self.hitrate_list[type].count >= self.requests_per_second then
      return true
    end
    self.hitrate_list[type].count = self.hitrate_list[type].count + 1
  else
    self.hitrate_list[type].timestamp = os.time() + 1
    self.hitrate_list[type].count = 1
  end
  return false
end

---Check if it is possible to queue a new request of any kind except
---raw ones. This is useful to delay a request and not loose it in case
---the lsp reached maximum amount of hit rate per second.
function Server:can_push()
  local type = "request"
  if not self.hitrate_list[type] then
    return self.initialized
  elseif self.hitrate_list[type].timestamp > os.time() then
    if self.hitrate_list[type].count >= self.requests_per_second then
      return false
    end
  end
  return self.initialized
end

-- Notifications that should bypass the hitrate limit
local notifications_whitelist = {
  "textDocument/didOpen",
  "textDocument/didChange",
  "textDocument/didSave",
  "textDocument/didClose"
}

---Queue a new notification but ignores new ones if the hit rate was reached.
---@param method string
---@param options lsp.server.requestoptions
---@return boolean queued
function Server:push_notification(method, options)
  assert(options.params, "please provide the parameters for the notification")

  if options.overwrite then
    for _, notification in ipairs(self.notification_list) do
      if notification.method == method
        and notification.overwrite_key == options.overwrite_key
        and not notification.sending
      then
        if self.verbose then
          self:log("Overwriting notification %s", tostring(method))
        end
        notification.params = options.params
        notification.callback = options.callback
        notification.data = options.data
        return true
      end
    end
  end

  if
    not util.intable(method, notifications_whitelist)
    and
    self:hitrate_reached("request")
  then
    return false
  end

  if self.verbose then
    self:log(
      "Pushing notification '%s':\n%s",
      method,
      type(options.params) == "function" and "(deferred)"
        or util.jsonprettify(json.encode(options.params))
    )
  end

  -- Store the notification for later processing
  table.insert(self.notification_list, {
    method = method,
    overwrite_key = options.overwrite_key,
    params = options.params,
    callback = options.callback,
    data = options.data,
  })

  return true
end

-- Requests that should bypass the hitrate limit
local requests_whitelist = {
  "completionItem/resolve"
}

---Queue a new request but ignores new ones if the hit rate was reached.
---@param method string
---@param options lsp.server.requestoptions
---@return boolean queued
function Server:push_request(method, options)
  if not self.initialized and method ~= "initialize" then
    return false
  end

  assert(options.params, "please provide the parameters for the request")

  if options.overwrite then
    for _, request in ipairs(self.request_list) do
      if request.method == method then
        if request.sending or request.times_sent > 0 then
          request.overwritten = true
          break
        else
          request.params = options.params
          request.callback = options.callback
          request.on_expired = options.on_expired
          request.overwritten_callback = options.overwritten_callback
          request.data = options.data
          request.timeout = options.timeout
          request.timeout_callback = options.timeout_callback
          request.timestamp = 0
          if self.verbose then
            self:log("Overwriting request %s", tostring(method))
          end
          return true
        end
      end
    end
  end

  if
    method ~= "initialize"
    and
    self:hitrate_reached("request")
    and
    not util.intable(method, requests_whitelist)
  then
    return false
  end

  if self.verbose then
    self:log("Adding request %s", tostring(method))
  end

  -- Set the request id
  self.current_request = self.current_request + 1

  -- Store the request for later processing on responses_loop
  table.insert(self.request_list, {
    id = self.current_request,
    method = method,
    params = options.params,
    callback = options.callback,
    on_expired = options.on_expired,
    overwritten_callback = options.overwritten_callback,
    data = options.data,
    timeout = options.timeout,
    timeout_callback = options.timeout_callback,
    timestamp = 0,
    times_sent = 0
  })

  return true
end

---Queue a response to a server request. Replies are not subject to the
---outgoing request limit: dropping one can leave the server waiting forever.
---@param method string
---@param id integer | string
---@param result lsp.protocol.LSPAny
---@param error lsp.protocol.ResponseError|nil
function Server:push_response(method, id, result, error)
  if self.verbose then
    self:log("Adding response %s to %s", tostring(id), tostring(method))
  end

  -- Store the response for later processing on loop
  local response = {
    id = id
  }
  if result then
    response.result = result
  else
    response.error = error
  end

  table.insert(self.response_list, response)
end

---Queue a raw JSON message for chunked background sending. A body producer
---defers serialization until sending starts, so overwritten updates do no work.
---@param name string A name to identify the request when overwriting.
---@param options lsp.server.requestoptions
function Server:push_raw(name, options)
  assert(options.raw_data, "please provide the raw_data for request")

  if options.overwrite then
    for _, request in ipairs(self.raw_list) do
      if request.method == name and not request.sending then
        request.raw_data = options.raw_data
        request.callback = options.callback
        request.data = options.data
        if self.verbose then
          self:log("Overwriting raw request %s", tostring(name))
        end
        return
      end
    end
  end

  if self.verbose then
    self:log("Adding raw request %s", name)
  end

  -- Store the request for later processing on responses_loop
  table.insert(self.raw_list, {
    method = name,
    raw_data = options.raw_data,
    callback = options.callback,
    data = options.data,
  })
end

---@return boolean ready
---@return boolean pending
function Server:update_transport()
  if self.stopped then return false, false end
  self.transport:update()

  if self.transport.startup_error then
    self.fatal_error = true
    self.shutdown_reason = self.shutdown_reason or self.transport.startup_error
    self:shutdown_if_needed()
    return false, false
  end

  if self.transport:is_starting() then
    return false, true
  end

  if not self.transport:is_running() then
    self.fatal_error = true
    self.shutdown_reason = self.shutdown_reason or "transport stopped"
    if not self.initialized then
      self.max_restarts = 1
    end
    self:shutdown_if_needed()
    return false, false
  end

  return true, false
end

---Retrieve a request and removes it from the internal requests list
---@param id integer
---@return lsp.server.request | nil
function Server:pop_request(id)
  for index, request in ipairs(self.request_list) do
    if request.id == id then
      table.remove(self.request_list, index)
      return request
    end
  end
  return nil
end

---Try to fetch a server responses, notifications or requests
---in a specific amount of time.
---@param timeout integer Time in seconds, set to 0 to not wait
---@return lsp.server.protocolmessage[]|boolean Responses list or false if failed
function Server:read_responses(timeout)
  local current_transport = self.transport -- save current transport to avoid it changing
  if not current_transport or not current_transport:is_running() then
    return false
  end

  if not self.read_responses_coroutine then
    self.read_responses_coroutine = coroutine.create(function()
      local buffer = ""
      while true do
        -- Read out all the headers
        local output = buffer .. (current_transport:read(Server.BUFFER_SIZE) or "")
        local content_start = output:match("\r\n\r\n()")
        local buf = output
        while not content_start do
          if #output > 1024 then
            -- After a kilobyte, still no end in sight for headers. Error out.
            return error(string.format("Can't find headers delimiter after %d bytes. "..
                                       "Something wrong with the server configuration?\nGot:\n%s", #output, output))
          end
          coroutine.yield(#buf > 0)
          buf = current_transport:read(Server.BUFFER_SIZE)
          if not buf then
            -- If we stopped in the middle of a read, error out
            if #output > 0 then
              return error(string.format("Can't continue reading stdout:\n%s", output))
            end
            return
          end
          if #buf > 0 then
            output = output .. buf
            content_start = output:match("\r\n\r\n()")
          end
        end

        -- Parse headers
        local headers_data = output:sub(1, content_start - 4 - 1)
        local content_length = 0
        local headers = util.split(headers_data, "\r\n")
        for _, header in ipairs(headers) do
          -- We only care for Content-Length for now
          local length = header:match("^Content%-Length: (%d+)$")
          if length then
            content_length = tonumber(length)
            break
          end
        end
        if not content_length then
          return error(string.format("Bad header content:\n%s\n", headers_data))
        end

        -- Read all the expected content data
        local content_data_t = { output:sub(content_start) }
        buf = content_data_t[1]
        local content_read_length = #buf
        while content_read_length < content_length do
          coroutine.yield(#buf > 0)
          buf = current_transport:read(Server.BUFFER_SIZE)
          if not buf then
            return error(string.format("Can't continue reading stdout. Stopped at %d/%d.\n%s",
                                       content_read_length, content_length, table.concat(content_data_t)))
          end
          content_read_length = content_read_length + #buf
          table.insert(content_data_t, buf)
        end
        local content_data = table.concat(content_data_t)
        -- We only need content_length bytes, so queue the rest for the next loop
        buffer = content_data:sub(content_length + 1)
        content_data = content_data:sub(1, content_length)

        if self.verbose then
          self:log("Got data.\nHeaders:\n%s\n\nContent:\n%s", headers_data, content_data)
        end

        coroutine.yield(#buffer > 0, content_data)
      end
    end)
  end

  if coroutine.status(self.read_responses_coroutine) == "dead" then
    self.fatal_error = true
    self:shutdown_if_needed()
    return false
  end

  timeout = timeout or Server.DEFAULT_TIMEOUT
  local max_time = timeout == 0 and math.huge or system.get_time() + timeout

  local responses = {}
  repeat
    local status, has_more_data, response = coroutine.resume(self.read_responses_coroutine)
    if response then table.insert(responses, response) end
    if not status then
      local error_msg = has_more_data
      self:log("Disconnecting from server:\n%s", error_msg)
      self.fatal_error = true
      self:shutdown_if_needed()
      return false
    end
  until not has_more_data or (timeout > 0 and system.get_time() >= max_time)

  if #responses > 0 then
    for index, data in ipairs(responses) do
      local json_data = json.decode(data, true)
      if self.stopped then return false end
      if json_data ~= false then
        responses[index] = json_data
      else
        responses[index] = nil
        self:log(
          "JSON Parser Error: %s\n%s\n%s",
          json.last_error(),
          "-----",
          data
        )
        return false
      end
    end

    if #responses > 0 then
      -- Reset write fails since server is sending responses
      self.write_fails = 0

      return responses
    end
  elseif self.verbose and timeout > 0 then
    self:log("Could not read a response in %d seconds", timeout)
  end

  return false
end

---Get messages thrown by the stderr pipe of the server.
---@param timeout integer Time in seconds, set to 0 to not wait
---@return string|nil
function Server:read_errors(timeout)
  timeout = timeout or Server.DEFAULT_TIMEOUT
  local co, is_main = coroutine.running()
  local co_running = (not is_main and co) and true or false
  local inside_coroutine = self.yield_on_reads and co_running or false

  local max_time = os.time() + timeout
  if timeout == 0 then max_time = max_time + 1 end
  local output = ""
  while max_time > os.time() and output == "" do
    output = self.transport:read_stderr(Server.BUFFER_SIZE) or ""
    if timeout == 0 then break end
    if output == "" and inside_coroutine then
      coroutine.yield()
    end
  end

  if timeout == 0 and output ~= "" then
    local new_output = nil
    while new_output ~= "" do
      new_output = self.transport:read_stderr(Server.BUFFER_SIZE) or ""
      if new_output ~= "" then
        if new_output == nil then
          break
        end
        output = output .. new_output
        if inside_coroutine then
          coroutine.yield()
        end
      end
    end
  end

  return output or ""
end

---Try to send a request to a server in a specific amount of time.
---@param data lsp.server.protocolmessage | string Table or string with the json request
---@param chunk_size? integer
---@return boolean written
---@return string? errmsg
function Server:write_request(data, chunk_size)
  if not self.transport:is_running() then
    return false
  end

  if type(data) == "table" then
    data = json.encode(data)
  end

  local header = string.format('Content-Length: %d\r\n\r\n', #data)
  -- Avoid another document-sized copy for messages that span writes.
  if #data > (chunk_size or write_chunk_size) then
    local sent, err = self:send_data(header)
    if not sent then return false, err end
    return self:send_data(data, chunk_size)
  end
  return self:send_data(header .. data, chunk_size)
end

function Server:log(message, ...)
  print (string.format("%s: " .. message .. "\n", self.name, ...))
end

---Call an apropriate signal handler for a given response.
---@param response lsp.protocol.ResponseMessage
function Server:send_response_signal(response)
  local request = self:pop_request(response.id)
  if request then
    if not request.overwritten and request.callback then
      request.callback(self, response, request)
    elseif request.overwritten and request.overwritten_callback then
      request.overwritten_callback(self, response, request)
    end
    return
  end
  self:on_response(response, request)
end

---Called for each response that doesn't has a signal handler.
---@param response lsp.protocol.ResponseMessage
---@param request lsp.server.request | nil
function Server:on_response(response, request)
  if self.verbose then
    self:log(
      "Received response '%s' with result:\n%s",
      response.id,
      util.jsonprettify(json.encode(response))
    )
  end
end

---Register a request handler.
---@param method string
---@param callback lsp.server.requestcb
function Server:add_request_listener(method, callback)
  if self.verbose then
    self:log(
      "Registering listener for '%s' requests",
      method
    )
  end

  if not self.request_listeners[method] then
    self.request_listeners[method] = {}
  end
  table.insert(self.request_listeners[method], callback)
end

---Call an apropriate signal handler for a given request.
---@param request lsp.protocol.RequestMessage
function Server:send_request_signal(request)
  if not request.method then
    if self.verbose and request.id then
      self:log(
        "Received empty response for previous request '%s'",
        request.id
      )
    end
    return
  end

  if self.request_listeners[request.method] then
    for _, l in ipairs(self.request_listeners[request.method]) do
      l(self, request)
    end
  else
    self:on_request(request)
  end
end

---Called for each request that doesn't has a signal handler.
---@param request lsp.protocol.RequestMessage
function Server:on_request(request)
  if self.verbose then
    self:log(
      "Received request '%s' with data:\n%s",
      request.method,
      util.jsonprettify(json.encode(request))
    )
  end

  self:push_response(
    request.method,
    request.id,
    nil,
    {
      code = protocol.ErrorCodes.MethodNotFound,
      message = "Method not found"
    }
  )
end

---Register a specialized message or notification listener.
---Notice that if no specialized listener is registered the
---on_notification() method will be called instead.
---@param method string
---@param callback lsp.server.notificationcb
function Server:add_message_listener(method, callback)
  if self.verbose then
    self:log(
      "Registering listener for '%s' messages",
      method
    )
  end

  if not self.message_listeners[method] then
    self.message_listeners[method] = {}
  end
  table.insert(self.message_listeners[method], callback)
end

---Call an apropriate signal handler for a given message or notification.
---@param message lsp.protocol.NotificationMessage
function Server:send_message_signal(message)
  if self.message_listeners[message.method] then
    for _, l in ipairs(self.message_listeners[message.method]) do
      l(self, message.params)
    end
  else
    self:on_message(message.method, message.params)
  end
end

---Called for every message or notification without a signal handler.
---@param method string
---@Param params table
function Server:on_message(method, params)
  if self.verbose then
    self:log(
      "Received notification '%s' with params:\n%s",
      method,
      util.jsonprettify(json.encode(params))
    )
  end
end

---Return the languageId for the specified doc.
---@param doc core.doc
---@return string
function Server:get_language_id(doc)
  if type(self.language) == "string" then
    return self.language
  else
    for _, l in ipairs(self.language) do
      if string.match(doc.abs_filename, l.pattern) then
        return l.id
      end
    end
  end
  return util.file_extension(doc.filename)
end

---Kills the server process and deinitialize the server object state.
function Server:stop()
  self.stopped = true
  self.writing = false
  self.read_responses_coroutine = nil
  self.initialized = false
  if self.transport then
    self.transport:stop()
  end

  self.request_list = {}
  self.response_list = {}
  self.notification_list = {}
  self.raw_list = {}
  self.running = false
  self.work_progress.jobs = {}
  self.pending_message_requests = 0
end

---Shutdown the server if not running or amount of write fails
---reached the maximum allowed.
function Server:shutdown_if_needed()
  if self.stopped then return end
  if self.fatal_error or not self.transport:is_running()
    or self.write_fails >= self.write_fails_before_shutdown
  then
    self:stop()
    self:on_shutdown()
    return
  end
  self.write_fails = self.write_fails + 1
end

---Can be overwritten to handle server shutdowns.
function Server:on_shutdown()
  self:log("The server was shutdown.")
end

---Sends a shutdown notification to lsp and then stop it.
function Server:exit()
  if self.stopped then return end
  if self.writing then return self:stop() end
  self.initialized = false

  -- Send shutdown request
  local message = {
    jsonrpc = '2.0',
    id = self.current_request + 1,
    method = "shutdown",
    params = {}
  }

  if self:write_request(message) then
    self:notify('exit')
  end

  self:stop()
end


return Server
