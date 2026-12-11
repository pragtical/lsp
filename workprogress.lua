-- Each update takes a number from one counter that all servers share, so
-- the status bar can pick the job that moved last on any of them.

local Object = require "core.object"
local protocol = require "plugins.lsp.protocol"

---Status-bar data derived from work-done notifications, not a protocol payload.
---@class lsp.workprogress.job
---@field title string
---@field message string|nil
---@field percentage uinteger|nil
---@field update_order integer Higher means updated more recently, on any
---server.

local updates_seen = 0

---@return integer
local function take_update_order()
  updates_seen = updates_seen + 1
  return updates_seen
end

---@class lsp.workprogress : core.object
---@field jobs table<lsp.protocol.ProgressToken, lsp.workprogress.job>
local WorkProgress = Object:extend()

function WorkProgress:new()
  WorkProgress.super.new(self)
  self.jobs = {}
end

---@param token lsp.protocol.ProgressToken
---@param value lsp.protocol.WorkDoneProgressBegin
---@return boolean changed
function WorkProgress:begin_job(token, value)
  if type(value.title) ~= "string" then return false end
  self.jobs[token] = {
    title = value.title,
    message = value.message,
    percentage = value.percentage,
    update_order = take_update_order(),
  }
  return true
end

-- A report may update only the message or percentage; retain the other value.
---@param token lsp.protocol.ProgressToken
---@param value lsp.protocol.WorkDoneProgressReport
---@return boolean changed
function WorkProgress:report_job(token, value)
  local job = self.jobs[token]
  if not job then return false end
  self.jobs[token] = {
    title = job.title,
    message = value.message or job.message,
    percentage = value.percentage or job.percentage,
    update_order = take_update_order(),
  }
  return true
end

---Applies the value of one `$/progress` notification. A value that is not
---work done progress, such as a partial result, or that names a job never
---begun, is ignored.
---@param token lsp.protocol.ProgressToken
---@param value any
---@return boolean changed Whether what the status bar shows may differ.
function WorkProgress:apply(token, value)
  if token == nil or type(value) ~= "table" then return false end

  if value.kind == protocol.WorkDoneProgressKind.Begin then
    return self:begin_job(token, value)
  elseif value.kind == protocol.WorkDoneProgressKind.Report then
    return self:report_job(token, value)
  elseif value.kind == protocol.WorkDoneProgressKind.End then
    local was_open = self.jobs[token] ~= nil
    self.jobs[token] = nil
    return was_open
  end

  return false
end

---@return lsp.workprogress.job|nil latest The job updated most recently.
---@return integer open_count How many jobs are open.
function WorkProgress:latest()
  local latest, open_count = nil, 0
  for _, job in pairs(self.jobs) do
    open_count = open_count + 1
    if not latest or job.update_order > latest.update_order then
      latest = job
    end
  end
  return latest, open_count
end

---Writes a job as one line, such as "Indexing 12/40 (30%)".
---@param job lsp.workprogress.job
---@return string
function WorkProgress.describe(job)
  local line = job.title
  if type(job.message) == "string" and job.message ~= "" then
    line = line .. " " .. job.message
  end
  if type(job.percentage) == "number" then
    line = line .. string.format(" (%d%%)", job.percentage)
  end
  return line
end

return WorkProgress
