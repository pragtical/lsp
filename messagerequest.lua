-- Escape picks the `default_no` option, so Dismiss carries that mark and
-- replies null: the server waits for an answer to every question.

local Object = require "core.object"
local json = require "plugins.lsp.json"
local protocol = require "plugins.lsp.protocol"

local messagerequest = {}

---@class lsp.messagerequest.action
---@field title string

---@class lsp.messagerequest.question
---@field server lsp.server
---@field request lsp.protocol.RequestMessage

-- A question waits here instead of opening the dialog at once, so a server
-- never takes focus while the user is typing.
---@class lsp.messagerequest.waitingquestions : core.object
---@field questions lsp.messagerequest.question[]
local WaitingQuestions = Object:extend()

function WaitingQuestions:new()
  WaitingQuestions.super.new(self)
  self.questions = {}
end

---@param server lsp.server
---@param request lsp.protocol.RequestMessage
function WaitingQuestions:add(server, request)
  table.insert(self.questions, { server = server, request = request })
end

-- A stopped server cannot read a reply, so its questions are dropped.
---@param is_running fun(server: lsp.server): boolean
function WaitingQuestions:forget_stopped(is_running)
  for index = #self.questions, 1, -1 do
    if not is_running(self.questions[index].server) then
      table.remove(self.questions, index)
    end
  end
end

---@return lsp.messagerequest.question|nil
function WaitingQuestions:take_oldest()
  return table.remove(self.questions, 1)
end

---@return lsp.messagerequest.question|nil
function WaitingQuestions:oldest()
  return self.questions[1]
end

---@return integer
function WaitingQuestions:count()
  return #self.questions
end

messagerequest.WaitingQuestions = WaitingQuestions

---@class lsp.messagerequest.option : core.nagview.option
---@field default_no? boolean
---@field action lsp.messagerequest.action|nil

local TYPE_NAMES = {
  [protocol.MessageType.Error] = "Error",
  [protocol.MessageType.Warning] = "Warning",
  [protocol.MessageType.Info] = "Information",
  [protocol.MessageType.Log] = "Log",
  [protocol.MessageType.Debug] = "Debug",
}

---@param server_name string
---@param message_type integer|nil
---@return string
function messagerequest.title(server_name, message_type)
  local type_name = TYPE_NAMES[message_type] or "Message"
  return string.format("%s: %s", server_name, type_name)
end

---Lists one option per action, in the server's order, then the dismiss
---option. With no actions the dismiss option is the only way out, so Enter
---and Y choose it as well.
---@param actions lsp.messagerequest.action[]|nil
---@return lsp.messagerequest.option[]
function messagerequest.options(actions)
  local options = {}
  for _, action in ipairs(actions or {}) do
    if type(action) == "table" and type(action.title) == "string" then
      table.insert(options, { text = action.title, action = action })
    end
  end

  local has_actions = #options > 0
  table.insert(options, {
    text = has_actions and "Dismiss" or "OK",
    default_no = true,
    default_yes = not has_actions,
  })
  return options
end

---The result to send back for the chosen option. The action goes back
---whole, so properties the server added beyond its title return with it.
---@param option lsp.messagerequest.option
---@return lsp.messagerequest.action|string
function messagerequest.reply(option)
  return option.action or json.null
end

return messagerequest
