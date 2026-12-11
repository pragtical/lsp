local test = require "core.test"
local style = require "core.style"
local ListBox = require "widget.listbox"

local function get_root(context)
  return context.file:match("^(.*)" .. PATHSEP:gsub("%p", "%%%0") .. "tests" .. PATHSEP)
end

local function join_path(...)
  return table.concat({ ... }, PATHSEP)
end

local function with_package_resets(modules, fn)
  local loaded = {}
  local preload = {}
  for _, name in ipairs(modules) do
    loaded[name] = package.loaded[name]
    preload[name] = package.preload[name]
    package.loaded[name] = nil
    package.preload[name] = nil
  end

  local ok, err = pcall(fn)

  for _, name in ipairs(modules) do
    package.loaded[name] = loaded[name]
    package.preload[name] = preload[name]
  end

  if not ok then
    error(err)
  end
end

local function make_doc(filename)
  return {
    filename = filename,
    abs_filename = filename,
    operations = {},
    remove = function(self, line1, col1, line2, col2)
      table.insert(self.operations, {
        "remove", line1, col1, line2, col2
      })
    end,
    insert = function(self, line, col, text)
      table.insert(self.operations, {
        "insert", line, col, text
      })
    end,
    save = function(self)
      self.saved = true
    end
  }
end

local function make_rename_filter_subject(root, files)
  package.loaded["plugins.lsp.util"] = nil
  package.loaded["plugins.lsp.workspaceedit"] = nil
  package.loaded["plugins.lsp.ui.renamesymbol"] = nil

  package.preload["plugins.lsp.util"] = function()
    return {
      tofilename = function(uri)
        return uri:gsub("^file://", "")
      end
    }
  end
  package.preload["plugins.lsp.workspaceedit"] = function()
    return dofile(join_path(root, "workspaceedit.lua"))
  end
  package.preload["plugins.lsp.ui.renamesymbol"] = function()
    return dofile(join_path(root, "ui", "renamesymbol.lua"))
  end

  local RenameSymbol = require "plugins.lsp.ui.renamesymbol"
  return RenameSymbol, setmetatable({
    list = {
      items = files
    },
    resource_operations = {},
    resource_operation_rows = {},
    skipped_resource_operations = {},
    applied_resource_operations = {},
    failed_resource_operation = nil
  }, { __index = RenameSymbol })
end

test.describe("LSP code actions", function()
  test.test("resource operation list rows use listbox column separators", function()
    local list = ListBox()
    list:add_column("Operation")
    list:add_column("Path")
    list:add_column("Target")
    list:add_column("Status")
    list:add_row({
      style.accent,
      "Rename",
      ListBox.COLEND,
      style.text,
      "old.php",
      ListBox.COLEND,
      style.syntax.literal,
      "new.php",
      ListBox.COLEND,
      style.syntax.literal,
      "Pending"
    })

    test.equal(#list.positions[1], 4)
  end)

  test.test("text edit supports insert replace edits and end offsets", function(context)
    local root = get_root(context)
    local doc = make_doc("/tmp/file.lua")

    with_package_resets({
      "core",
      "core.common",
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit"
    }, function()
      package.preload["core"] = function()
        return { error = function() end }
      end
      package.preload["core.common"] = function()
        return { home_expand = function(path) return path end }
      end
      package.preload["plugins.lsp.util"] = function()
        return {
          toselection = function(range)
            return range.start.line + 1,
              range.start.character + 1,
              range["end"].line + 1,
              range["end"].character + 1
          end
        }
      end
      package.preload["plugins.lsp.workspaceedit"] = function()
        return dofile(join_path(root, "workspaceedit.lua"))
      end

      local workspaceedit = require "plugins.lsp.workspaceedit"
      local ok = workspaceedit.apply_text_edit({
        capabilities = {}
      }, doc, {
        insert = {
          start = { line = 1, character = 2 },
          ["end"] = { line = 1, character = 4 }
        },
        replace = {
          start = { line = 1, character = 2 },
          ["end"] = { line = 1, character = 8 }
        },
        newText = "value"
      }, 3)

      test.ok(ok)
      test.same(doc.operations, {
        { "remove", 2, 3, 2, 8 },
        { "insert", 2, 3, "value" }
      })
    end)
  end)

  test.test("workspace edit applies changes in reverse edit order", function(context)
    local root = get_root(context)
    local doc = make_doc("/tmp/file.lua")
    local docs = { [doc.abs_filename] = doc }
    local open_docs = { [doc.abs_filename] = true }

    with_package_resets({
      "core",
      "core.common",
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit"
    }, function()
      package.preload["core"] = function()
        return {
          open_doc = function(filename)
            return docs[filename]
          end,
          error = function() end
        }
      end
      package.preload["core.common"] = function()
        return {
          home_expand = function(path) return path end
        }
      end
      package.preload["plugins.lsp.util"] = function()
        return {
          tofilename = function(uri)
            return uri:gsub("^file://", "")
          end,
          doc_is_open = function(filename)
            return open_docs[filename] == true
          end,
          toselection = function(range)
            return range.start.line + 1,
              range.start.character + 1,
              range["end"].line + 1,
              range["end"].character + 1
          end
        }
      end
      package.preload["plugins.lsp.workspaceedit"] = function()
        return dofile(join_path(root, "workspaceedit.lua"))
      end

      local workspaceedit = require "plugins.lsp.workspaceedit"
      local ok = workspaceedit.apply_workspace_edit({
        capabilities = {}
      }, {
        changes = {
          ["file:///tmp/file.lua"] = {
            {
              range = {
                start = { line = 0, character = 0 },
                ["end"] = { line = 0, character = 1 }
              },
              newText = "a"
            },
            {
              range = {
                start = { line = 0, character = 2 },
                ["end"] = { line = 0, character = 3 }
              },
              newText = "c"
            }
          }
        }
      })

      test.ok(ok)
      test.same(doc.operations, {
        { "remove", 1, 3, 1, 4 },
        { "insert", 1, 3, "c" },
        { "remove", 1, 1, 1, 2 },
        { "insert", 1, 1, "a" }
      })
      test.not_ok(doc.saved)
    end)
  end)

  test.test("workspace edit exposes text changes from documentChanges", function(context)
    local root = get_root(context)

    with_package_resets({
      "core",
      "core.common",
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit"
    }, function()
      package.preload["core"] = function()
        return { error = function() end }
      end
      package.preload["core.common"] = function()
        return { home_expand = function(path) return path end }
      end
      package.preload["plugins.lsp.util"] = function()
        return {}
      end
      package.preload["plugins.lsp.workspaceedit"] = function()
        return dofile(join_path(root, "workspaceedit.lua"))
      end

      local workspaceedit = require "plugins.lsp.workspaceedit"
      local edit = {
        documentChanges = {
          {
            textDocument = { uri = "file:///tmp/file.php" },
            edits = {
              {
                range = {
                  start = { line = 0, character = 1 },
                  ["end"] = { line = 0, character = 4 }
                },
                newText = "$renamed"
              }
            }
          }
        }
      }

      local changes = workspaceedit.get_text_document_changes(edit)
      test.ok(workspaceedit.has_text_document_changes(edit))
      test.equal(#changes["file:///tmp/file.php"], 1)
      test.equal(changes["file:///tmp/file.php"][1].newText, "$renamed")
    end)
  end)

  test.test("workspace edit exposes resource operations from documentChanges", function(context)
    local root = get_root(context)

    with_package_resets({
      "core",
      "core.common",
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit"
    }, function()
      package.preload["core"] = function()
        return { error = function() end }
      end
      package.preload["core.common"] = function()
        return { home_expand = function(path) return path end }
      end
      package.preload["plugins.lsp.util"] = function()
        return {}
      end
      package.preload["plugins.lsp.workspaceedit"] = function()
        return dofile(join_path(root, "workspaceedit.lua"))
      end

      local workspaceedit = require "plugins.lsp.workspaceedit"
      local operations = workspaceedit.get_resource_operations {
        documentChanges = {
          { kind = "create", uri = "file:///tmp/new.php" },
          {
            textDocument = { uri = "file:///tmp/file.php" },
            edits = {}
          },
          {
            kind = "rename",
            oldUri = "file:///tmp/old.php",
            newUri = "file:///tmp/new.php"
          },
          { kind = "delete", uri = "file:///tmp/old-generated.php" }
        }
      }

      test.equal(#operations, 3)
      test.equal(operations[1].kind, "create")
      test.equal(operations[2].kind, "rename")
      test.equal(operations[3].kind, "delete")
    end)
  end)

  test.test("resource rename operation updates opened documents", function(context)
    local root = get_root(context)
    local old_system = system
    local old_rename = os.rename
    local renamed
    local doc = {
      filename = "old.php",
      abs_filename = "/tmp/old.php",
      set_filename = function(self, filename, abs_filename)
        self.filename = filename
        self.abs_filename = abs_filename
      end,
      reset_syntax = function(self)
        self.syntax_reset = true
      end
    }

    local ok, err = pcall(function()
      with_package_resets({
        "core",
        "core.common",
        "plugins.lsp.util",
        "plugins.lsp.workspaceedit"
      }, function()
        system = {
          get_file_info = function(path)
            if path == "/tmp/old.php" then return { type = "file" } end
            return nil
          end
        }
        os.rename = function(old_filename, new_filename)
          renamed = { old_filename, new_filename }
          return true
        end

        package.preload["core"] = function()
          return {
            docs = { doc },
            error = function() end,
            normalize_to_project_dir = function(path)
              return path
            end
          }
        end
        package.preload["core.common"] = function()
          return {
            home_expand = function(path) return path end,
            mkdirp = function() return true end
          }
        end
        package.preload["plugins.lsp.util"] = function()
          return {
            tofilename = function(uri)
              return uri:gsub("^file://", "")
            end
          }
        end
        package.preload["plugins.lsp.workspaceedit"] = function()
          return dofile(join_path(root, "workspaceedit.lua"))
        end

        local workspaceedit = require "plugins.lsp.workspaceedit"
        local applied = workspaceedit.apply_resource_operation {
          kind = "rename",
          oldUri = "file:///tmp/old.php",
          newUri = "file:///tmp/new.php"
        }

        test.ok(applied)
        test.same(renamed, { "/tmp/old.php", "/tmp/new.php" })
        test.equal(doc.filename, "/tmp/new.php")
        test.equal(doc.abs_filename, "/tmp/new.php")
        test.ok(doc.syntax_reset)
      end)
    end)

    system = old_system
    os.rename = old_rename
    if not ok then error(err) end
  end)

  test.test("resource operations stop on first failure", function(context)
    local root = get_root(context)
    local old_system = system
    local operations_run = {}

    local ok, err = pcall(function()
      with_package_resets({
        "core",
        "core.common",
        "plugins.lsp.util",
        "plugins.lsp.workspaceedit"
      }, function()
        system = {
          get_file_info = function(path)
            operations_run[#operations_run + 1] = path
            return nil
          end
        }

        package.preload["core"] = function()
          return { error = function() end }
        end
        package.preload["core.common"] = function()
          return { home_expand = function(path) return path end }
        end
        package.preload["plugins.lsp.util"] = function()
          return {
            tofilename = function(uri)
              return uri:gsub("^file://", "")
            end
          }
        end
        package.preload["plugins.lsp.workspaceedit"] = function()
          return dofile(join_path(root, "workspaceedit.lua"))
        end

        local workspaceedit = require "plugins.lsp.workspaceedit"
        local applied = workspaceedit.apply_resource_operations {
          { kind = "rename", oldUri = "file:///tmp/missing.php", newUri = "file:///tmp/new.php" },
          { kind = "delete", uri = "file:///tmp/should-not-run.php" }
        }

        test.not_ok(applied)
        test.equal(#operations_run, 1)
        test.equal(operations_run[1], "/tmp/missing.php")
      end)
    end)

    system = old_system
    if not ok then error(err) end
  end)

  test.test("rename resource operation follows related checked edits", function(context)
    local root = get_root(context)
    with_package_resets({
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit",
      "plugins.lsp.ui.renamesymbol"
    }, function()
      local RenameSymbol, subject = make_rename_filter_subject(root, {
        {
          file = {
            path = "/tmp/old.php",
            lines = {
              {
                positions = {
                  { checked = false }
                }
              }
            }
          }
        }
      })

      local filtered = RenameSymbol.filter_resource_operations(subject, {
        {
          kind = "rename",
          oldUri = "file:///tmp/old.php",
          newUri = "file:///tmp/new.php"
        }
      })
      test.equal(#filtered, 0)

      subject.list.items[1].file.lines[1].positions[1].checked = true
      filtered = RenameSymbol.filter_resource_operations(subject, {
        {
          kind = "rename",
          oldUri = "file:///tmp/old.php",
          newUri = "file:///tmp/new.php"
        }
      })
      test.equal(#filtered, 1)
    end)
  end)

  test.test("create resource operation follows related checked edits", function(context)
    local root = get_root(context)
    with_package_resets({
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit",
      "plugins.lsp.ui.renamesymbol"
    }, function()
      local RenameSymbol, subject = make_rename_filter_subject(root, {
        {
          file = {
            path = "/tmp/new.php",
            lines = {
              {
                positions = {
                  { checked = false }
                }
              }
            }
          }
        }
      })

      local filtered = RenameSymbol.filter_resource_operations(subject, {
        {
          kind = "create",
          uri = "file:///tmp/new.php"
        }
      })
      test.equal(#filtered, 0)

      subject.list.items[1].file.lines[1].positions[1].checked = nil
      filtered = RenameSymbol.filter_resource_operations(subject, {
        {
          kind = "create",
          uri = "file:///tmp/new.php"
        }
      })
      test.equal(#filtered, 1)
    end)
  end)

  test.test("resource operations without related edits still apply except delete always applies", function(context)
    local root = get_root(context)
    with_package_resets({
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit",
      "plugins.lsp.ui.renamesymbol"
    }, function()
      local RenameSymbol, subject = make_rename_filter_subject(root, {
        {
          file = {
            path = "/tmp/unrelated.php",
            lines = {
              {
                positions = {
                  { checked = false }
                }
              }
            }
          }
        }
      })

      local filtered = RenameSymbol.filter_resource_operations(subject, {
        {
          kind = "rename",
          oldUri = "file:///tmp/old.php",
          newUri = "file:///tmp/new.php"
        },
        {
          kind = "create",
          uri = "file:///tmp/created.php"
        },
        {
          kind = "delete",
          uri = "file:///tmp/unrelated.php"
        }
      })

      test.equal(#filtered, 3)
      test.equal(filtered[1].kind, "rename")
      test.equal(filtered[2].kind, "create")
      test.equal(filtered[3].kind, "delete")
    end)
  end)

  test.test("delete resource operation can be skipped explicitly", function(context)
    local root = get_root(context)
    with_package_resets({
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit",
      "plugins.lsp.ui.renamesymbol"
    }, function()
      local RenameSymbol, subject = make_rename_filter_subject(root, {})
      local operation = {
        kind = "delete",
        uri = "file:///tmp/deleted.php"
      }

      local filtered = RenameSymbol.filter_resource_operations(subject, {
        operation
      })
      test.equal(#filtered, 1)

      subject.skipped_resource_operations[operation] = true
      filtered = RenameSymbol.filter_resource_operations(subject, {
        operation
      })
      test.equal(#filtered, 0)
      test.equal(
        RenameSymbol.resource_operation_status(subject, operation),
        "Skipped"
      )
    end)
  end)

  test.test("workspace edit saves documents opened only for the edit", function(context)
    local root = get_root(context)
    local doc = make_doc("/tmp/generated.lua")
    local docs = { [doc.abs_filename] = doc }

    with_package_resets({
      "core",
      "core.common",
      "plugins.lsp.util",
      "plugins.lsp.workspaceedit"
    }, function()
      package.preload["core"] = function()
        return {
          open_doc = function(filename)
            return docs[filename]
          end,
          error = function() end
        }
      end
      package.preload["core.common"] = function()
        return {
          home_expand = function(path) return path end
        }
      end
      package.preload["plugins.lsp.util"] = function()
        return {
          tofilename = function(uri)
            return uri:gsub("^file://", "")
          end,
          doc_is_open = function()
            return false
          end,
          toselection = function(range)
            return range.start.line + 1,
              range.start.character + 1,
              range["end"].line + 1,
              range["end"].character + 1
          end
        }
      end
      package.preload["plugins.lsp.workspaceedit"] = function()
        return dofile(join_path(root, "workspaceedit.lua"))
      end

      local workspaceedit = require "plugins.lsp.workspaceedit"
      local ok = workspaceedit.apply_workspace_edit({
        capabilities = {}
      }, {
        documentChanges = {
          {
            textDocument = { uri = "file:///tmp/generated.lua" },
            edits = {
              {
                range = {
                  start = { line = 0, character = 0 },
                  ["end"] = { line = 0, character = 0 }
                },
                newText = "local x = 1\n"
              }
            }
          }
        }
      })

      test.ok(ok)
      test.ok(doc.saved)
    end)
  end)
end)
