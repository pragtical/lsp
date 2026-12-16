local test = require "core.test"
local common = require "core.common"
local json = require "plugins.lsp.json"
local Server = require "plugins.lsp.server"
local lspconfig = require "plugins.lsp.config"

local function language_id(name, filename)
  local server = setmetatable({ language = lspconfig[name].get_options().language }, Server)
  return server:get_language_id({ filename = filename, abs_filename = "/tmp/" .. filename })
end

local function handles(name, filename)
  return common.match_pattern(filename, lspconfig[name].get_options().file_patterns)
end

test.describe("LSP server definitions", function()
  test.test("C and C++ servers handle .c++ and .h++ files", function()
    for _, name in ipairs({ "clangd", "ccls" }) do
      test.ok(handles(name, "main.c++"), name .. " skips main.c++")
      test.ok(handles(name, "main.h++"), name .. " skips main.h++")
      test.equal(language_id(name, "main.c++"), "cpp")
    end
  end)

  test.test("the CSS server names each stylesheet language", function()
    test.equal(language_id("cssls", "site.css"), "css")
    test.equal(language_id("cssls", "site.scss"), "scss")
    test.equal(language_id("cssls", "site.less"), "less")
    test.ok(handles("cssls", "site.scss"), "the CSS server skips .scss")
  end)

  test.test("CSS validation gets settings objects instead of null", function()
    local settings = lspconfig.cssls.get_options().settings or {}
    for _, language in ipairs({ "css", "scss", "less" }) do
      test.equal(json.encode(settings[language]), "{}", language)
    end
  end)

  test.test("the JSON server sends JSON with comments as jsonc", function()
    test.ok(handles("jsonls", "settings.jsonc"), "the JSON server skips .jsonc")
    test.equal(language_id("jsonls", "settings.jsonc"), "jsonc")
    test.equal(language_id("jsonls", "package.json"), "json")
  end)

  test.test("texlab gets bibliographies as bibtex", function()
    test.equal(language_id("texlab", "refs.bib"), "bibtex")
    test.equal(language_id("texlab", "paper.tex"), "latex")
  end)

  test.test("the Erlang servers run their real commands", function()
    test.equal(lspconfig.erlangls.get_options().command[1], "erlang_ls")
    test.equal(table.concat(lspconfig.elp.get_options().command, " "), "elp server")
  end)
end)
