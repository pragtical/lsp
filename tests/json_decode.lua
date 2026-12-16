local test = require "core.test"
local core = require "core"
local common = require "core.common"
local json = require "plugins.lsp.json"
local lsp = require "plugins.lsp"
local Server = require "plugins.lsp.server"

test.describe("LSP JSON decode errors", function()
  for _, example in ipairs({
    { "[1,2", "expected ']' or ','" },
    { '{"a":1', "expected '}' or ','" },
    { '{"a" 1}', "expected ':' after key" },
    { '{a:1}', "expected string for key" },
    { '{"a":}', "unexpected character '}'" },
    { '[true false]', "expected ']' or ','" },
    { '"unterminated', "expected closing quote for string" },
    { '"bad\\q"', "invalid escape char 'q' in string" },
    { '"bad\\u12"', "invalid unicode escape in string" },
    { '"bad\ntext"', "control character in string" },
    { 'true garbage', "trailing garbage" },
    { 'tru', "invalid literal 'tru'" },
    { '-', "invalid number '-'" },
    { '', "unexpected character ''" },
    { ' \n\t ', "unexpected character ''" },
    { '[1, {"a": [2,', "unexpected character ''" }
  }) do
    test.test("rejects " .. string.format("%q", example[1]), function()
      test.equal(json.decode(example[1]), false)
      local message = json.last_error()
      test.ok(message:find(example[2], 1, true), message)
      test.match(message, " at line %d+ col %d+$")
    end)
  end

  test.test("reports the first error with its line and column", function()
    test.equal(json.decode('{\n  "a" 1,\n  "b":\n}'), false)
    test.equal(json.last_error(), "expected ':' after key at line 2 col 7")
  end)

  test.test("retains valid values and resets earlier errors", function()
    test.equal(json.decode("["), false)
    test.equal(json.decode("false"), false)
    test.equal(json.last_error(), "")
    test.is_nil(json.decode("null"))
    test.equal(json.last_error(), "")
    test.equal(json.decode("true"), true)
    test.equal(json.decode("42"), 42)
    test.equal(json.decode('"hello"'), "hello")
    local value = json.decode(' {"nested":[1,{"ok":false}],"text":"\\u00e9\\ud83d\\ude42"} ')
    test.equal(value.nested[1], 1)
    test.equal(value.nested[2].ok, false)
    test.equal(value.text, string.char(195, 169, 240, 159, 153, 130))
    test.equal(json.last_error(), "")
    test.equal(json.decode("123456789012345"), json.number_flag .. "123456789012345")
  end)

  test.test("non-string arguments remain programming errors", function()
    test.error(function() json.decode({}) end, "expected argument of type string, got table")
  end)

  test.test("large responses resume parsing after another decoder reports an error", function()
    local data = '{"result":[' .. ('{"name":"symbol"},'):rep(5000) .. '{"name":"end"}]}'
    local result
    local reader = coroutine.create(function() result = json.decode(data, true) end)
    assert(coroutine.resume(reader))
    test.equal(coroutine.status(reader), "suspended")
    test.equal(json.decode("["), false)
    while coroutine.status(reader) ~= "dead" do assert(coroutine.resume(reader)) end
    test.equal(#result.result, 5001)
    test.equal(result.result[5001].name, "end")
    test.equal(json.last_error(), "")
  end)

  test.test("unrelated implementation errors are not swallowed", function()
    local original = tonumber
    _G.tonumber = function() error("implementation fault", 0) end
    local ok, message = pcall(json.decode, "1")
    _G.tonumber = original
    test.not_ok(ok)
    test.equal(message, "implementation fault")
  end)

  test.test("malformed LSP frames fail without blocking later messages", function()
    local data = '[1,2'
    local pending = "Content-Length: " .. #data .. "\r\n\r\n" .. data
    local server = setmetatable({
      transport = {
        is_running = function() return true end,
        read = function()
          local bytes = pending
          pending = ""
          return bytes
        end
      },
      write_fails = 1,
      log = function(_, format, message)
        test.equal(format, "JSON Parser Error: %s\n%s\n%s")
        test.ok(message:find("expected ']' or ','", 1, true))
      end
    }, Server)
    test.equal(server:read_responses(0), false)
    data = '{"jsonrpc":"2.0","method":"window/logMessage","params":{"type":3,"message":"ok"}}'
    pending = "Content-Length: " .. #data .. "\r\n\r\n" .. data
    local responses = server:read_responses(0)
    test.equal(responses[1].params.message, "ok")
    test.equal(server.write_fails, 0)
  end)
end)

test.describe("LSP workspace JSON settings errors", function()
  test.before_each(function(context)
    context.root = core.temp_filename("-lsp-json-settings")
    test.ok(common.mkdirp(context.root .. "/user"))
    test.ok(common.mkdirp(context.root .. "/workspace"))
    context.userdir, context.warn = USERDIR, core.warn
    USERDIR = context.root .. "/user"
    context.warnings = {}
    core.warn = function(format, ...)
      context.warnings[#context.warnings + 1] = string.format(format, ...)
    end
    context.server = { path = context.root .. "/workspace", settings = { fallback = true } }
    function context:write(text, user)
      local path = user and USERDIR or self.server.path
      local file = assert(io.open(path .. "/.pragtical_lsp.json", "w"))
      file:write(text)
      file:close()
    end
  end)

  test.after_each(function(context)
    USERDIR, core.warn = context.userdir, context.warn
    common.rm(context.root, true)
  end)

  for _, user in ipairs({ false, true }) do
    test.test("warns and retains defaults for broken " .. (user and "user" or "workspace") .. " settings", function(context)
      context:write('{"broken": [1,2', user)
      local settings = lsp.get_workspace_settings(context.server)
      test.equal(settings.fallback, true)
      test.equal(#context.warnings, 1)
      test.ok(context.warnings[1]:find(".pragtical_lsp.json:", 1, true))
      test.ok(context.warnings[1]:find("expected ']' or ','", 1, true))
      lsp.get_workspace_settings(context.server)
      test.equal(#context.warnings, 1, "cached failures should not repeat the warning")
    end)
  end

  test.test("keeps precedence for valid settings without warning", function(context)
    context:write('{"fallback":false,"global":true}', true)
    context:write('{"project":true}')
    local settings = lsp.get_workspace_settings(context.server)
    test.equal(settings.fallback, true)
    test.equal(settings.global, true)
    test.equal(settings.project, true)
    test.equal(#context.warnings, 0)
  end)

  test.test("valid JSON false is not reported as a syntax error", function(context)
    context:write("false")
    test.equal(lsp.get_workspace_settings(context.server).fallback, true)
    test.equal(#context.warnings, 0)
  end)
end)
