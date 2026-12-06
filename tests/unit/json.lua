local test = require "core.test"
local json = require "plugins.lsp.json"

test.describe("lsp json", function()
  test.it("decodes a server message into nested tables", function()
    local message = json.decode(
      '{"jsonrpc":"2.0","id":3,"result":{"items":[{"label":"caf\\u00e9"}]}}'
    )

    test.equal(message.id, 3)
    test.equal(message.result.items[1].label, "café")
  end)

  test.it("encodes json.null as null", function()
    test.equal(json.encode({ result = json.null }), '{"result":null}')
  end)

  test.it("encodes a table marked as an array as [] when empty", function()
    test.equal(json.encode({ items = json.array() }), '{"items":[]}')
  end)

  test.it("keeps a message's text through an encode and a decode", function()
    local text = 'line one\n"quoted"\ttab \\ backslash'

    test.equal(json.decode(json.encode({ text = text })).text, text)
  end)

  test.it("refuses input with trailing garbage and says why", function()
    test.equal(json.decode('{"a":1} x'), false)
    test.match(json.last_error(), "trailing garbage", nil, true)
  end)
end)
