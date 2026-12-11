local test = require "core.test"

-- The tests load the plugin from this checkout, whatever folder holds it,
-- rather than from the copy installed in the user's plugins folder.
local plugin_root = debug.getinfo(1, "S").source:sub(2)
  :match("^(.*)[/\\]tests[/\\][^/\\]+$")
table.insert(package.loaders or package.searchers, 2, function(name)
  local module = name:match("^plugins%.lsp%.(.+)$")
  if not module then return nil end
  local path = plugin_root .. PATHSEP .. module:gsub("%.", PATHSEP) .. ".lua"
  return loadfile(path) or ("\n\tno file '" .. path .. "'")
end)

local WorkProgress = require "plugins.lsp.workprogress"

test.describe("lsp work progress", function()
  test.it("shows a begun job with its title, message and percentage", function()
    local progress = WorkProgress()
    local changed = progress:apply("index", {
      kind = "begin", title = "Indexing", message = "12/40", percentage = 30,
    })

    local job, open_count = progress:latest()
    test.ok(changed, "a begin changes what is shown")
    test.equal(open_count, 1)
    test.equal(WorkProgress.describe(job), "Indexing 12/40 (30%)")
  end)

  test.it("keeps the earlier message when a report has none", function()
    local progress = WorkProgress()
    progress:apply(7, { kind = "begin", title = "Indexing", message = "crate a" })
    progress:apply(7, { kind = "report", percentage = 50 })

    test.equal(WorkProgress.describe(progress:latest()), "Indexing crate a (50%)")
  end)

  test.it("closes the job on end, leaving nothing to show", function()
    local progress = WorkProgress()
    progress:apply("index", { kind = "begin", title = "Indexing" })
    local changed = progress:apply("index", { kind = "end", message = "done" })

    local job, open_count = progress:latest()
    test.ok(changed, "an end changes what is shown")
    test.is_nil(job)
    test.equal(open_count, 0)
  end)

  test.it("shows the job updated last when several are open", function()
    local progress = WorkProgress()
    progress:apply("a", { kind = "begin", title = "Indexing" })
    progress:apply("b", { kind = "begin", title = "Linking" })
    progress:apply("a", { kind = "report", message = "half way" })

    local job, open_count = progress:latest()
    test.equal(job.title, "Indexing")
    test.equal(open_count, 2)
  end)

  test.it("orders updates across two servers", function()
    local first_server, second_server = WorkProgress(), WorkProgress()
    first_server:apply("a", { kind = "begin", title = "Indexing" })
    second_server:apply("a", { kind = "begin", title = "Linking" })

    test.ok(
      second_server:latest().update_order > first_server:latest().update_order,
      "the later update has the higher order"
    )
  end)

  test.it("ignores a report for a job that never began", function()
    local progress = WorkProgress()

    test.not_ok(progress:apply("ghost", { kind = "report", message = "x" }))
    test.is_nil(progress:latest())
  end)

  test.it("ignores an untitled begin, a partial result and a missing token", function()
    local progress = WorkProgress()

    test.not_ok(progress:apply("a", { kind = "begin" }))
    test.not_ok(progress:apply("b", { { name = "symbol" } }))
    test.not_ok(progress:apply(nil, { kind = "begin", title = "x" }))
    test.is_nil(progress:latest())
  end)

  test.it("keeps an omitted percentage and allows clearing a message", function()
    local progress = WorkProgress()
    progress:apply("a", { kind = "begin", title = "Indexing", message = "old", percentage = 50 })
    progress:apply("a", { kind = "report", message = "" })
    test.equal(WorkProgress.describe(progress:latest()), "Indexing (50%)")
  end)

  test.it("numeric and string tokens remain independent and zero is valid", function()
    local progress = WorkProgress()
    progress:apply(0, { kind = "begin", title = "Numeric", percentage = 0 })
    progress:apply("0", { kind = "begin", title = "String", percentage = 100 })
    test.equal(select(2, progress:latest()), 2)
    progress:apply("0", { kind = "end" })
    test.equal(WorkProgress.describe(progress:latest()), "Numeric (0%)")
  end)
end)
