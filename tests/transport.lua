local test = require "core.test"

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

test.describe("LSP transport", function()
  test.test("config setup allows clearing a predefined command", function(context)
    local root = get_root(context)

    with_package_resets({
      "plugins.lsp",
      "plugins.lsp.config",
      "plugins.lsp.util"
    }, function()
      local added_options

      package.preload["plugins.lsp"] = function()
        return {
          add_server = function(options)
            added_options = options
          end
        }
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.config"] = function()
        return dofile(join_path(root, "config.lua"))
      end

      local lspconfig = require "plugins.lsp.config"
      lspconfig.clangd.setup {
        transport = "tcp",
        host = "127.0.0.1",
        port = 7658,
        command = false
      }

      test.not_nil(added_options)
      test.is_nil(added_options.command)
      test.equal(added_options.transport, "tcp")
      test.equal(added_options.host, "127.0.0.1")
      test.equal(added_options.port, 7658)
    end)
  end)

  test.test("tcp transport kills the owned process on stop", function(context)
    local root = get_root(context)
    local old_process = process
    local old_net = rawget(_G, "net")
    local fake_proc = {
      killed = false,
      running = function() return true end,
      read_stderr = function() return "" end,
      kill = function(self) self.killed = true end
    }
    local fake_socket = {
      closed = false,
      wait_until_connected = function() return "success" end,
      get_status = function() return "success" end,
      write = function(_, data) return #data end,
      read = function() return "" end,
      close = function(self) self.closed = true end
    }

    local ok, err = pcall(function()
      with_package_resets({
        "plugins.lsp.transport.tcp"
      }, function()
        process = {
          REDIRECT_PIPE = 1,
          start = function()
            return fake_proc
          end
        }

        rawset(_G, "net", {
          resolve_address = function(host)
            return {
              get_hostname = function() return host end,
              wait_until_resolved = function() return "success" end
            }
          end,
          open_tcp = function()
            return fake_socket
          end
        })

        package.preload["plugins.lsp.transport.tcp"] = function()
          return dofile(join_path(root, "transport", "tcp.lua"))
        end

        local TcpTransport = require "plugins.lsp.transport.tcp"
        local transport = TcpTransport({
          transport = "tcp",
          command = { "dummy-lsp" },
          host = "127.0.0.1",
          port = 7658
        })

        transport:update()
        test.ok(transport.startup_ok)
        transport:stop()
        test.ok(fake_socket.closed)
        test.ok(fake_proc.killed)
      end)
    end)

    process = old_process
    rawset(_G, "net", old_net)
    if not ok then
      error(err)
    end
  end)

  test.test("tcp transport returns partial and pending write counts", function(context)
    local root = get_root(context)
    local old_net = rawget(_G, "net")
    local writes = { 2, 0, 3 }

    local ok, err = pcall(function()
      with_package_resets({
        "plugins.lsp.transport.tcp"
      }, function()
        local fake_socket = {
          wait_until_connected = function() return "success" end,
          get_status = function() return "success" end,
          write = function()
            return table.remove(writes, 1)
          end,
          read = function() return "" end,
          close = function() end
        }

        rawset(_G, "net", {
          resolve_address = function(host)
            return {
              get_hostname = function() return host end,
              wait_until_resolved = function() return "success" end
            }
          end,
          open_tcp = function()
            return fake_socket
          end
        })

        package.preload["plugins.lsp.transport.tcp"] = function()
          return dofile(join_path(root, "transport", "tcp.lua"))
        end

        local TcpTransport = require "plugins.lsp.transport.tcp"
        local transport = TcpTransport({
          transport = "tcp",
          host = "127.0.0.1",
          port = 7658
        })

        transport:update()
        test.ok(transport.startup_ok)
        test.equal(({ transport:write("hello") })[1], 2)
        test.equal(({ transport:write("llo") })[1], 0)
        test.equal(({ transport:write("llo") })[1], 3)
      end)
    end)

    rawset(_G, "net", old_net)
    if not ok then
      error(err)
    end
  end)

  test.test("tcp transport retries until the spawned server accepts connections", function(context)
    local root = get_root(context)
    local old_process = process
    local old_system = system
    local old_net = rawget(_G, "net")
    local open_attempts = 0
    local fake_proc = {
      running = function() return true end,
      read_stderr = function() return "" end,
      kill = function() end
    }

    local ok, err = pcall(function()
      with_package_resets({
        "plugins.lsp.transport.tcp"
      }, function()
        process = {
          REDIRECT_PIPE = 1,
          start = function()
            return fake_proc
          end
        }

        system = {
          get_time = function()
            return open_attempts * 0.05
          end,
          sleep = function() end
        }

        rawset(_G, "net", {
          resolve_address = function(host)
            return {
              get_hostname = function() return host end,
              wait_until_resolved = function() return "success" end
            }
          end,
          open_tcp = function()
            open_attempts = open_attempts + 1
            return {
              wait_until_connected = function()
                if open_attempts < 3 then
                  return "failure", "Socket failed to connect: Connection refused"
                end
                return "success"
              end,
              get_status = function() return "success" end,
              write = function(_, data) return #data end,
              read = function() return "" end,
              close = function() end
            }
          end
        })

        package.preload["plugins.lsp.transport.tcp"] = function()
          return dofile(join_path(root, "transport", "tcp.lua"))
        end

        local TcpTransport = require "plugins.lsp.transport.tcp"
        local transport = TcpTransport({
          transport = "tcp",
          command = { "dummy-lsp" },
          host = "127.0.0.1",
          port = 7658
        })

        test.not_ok(transport.startup_ok)
        transport:update()
        transport:update()
        transport:update()
        test.ok(transport.startup_ok)
        test.equal(open_attempts, 3)
      end)
    end)

    process = old_process
    system = old_system
    rawset(_G, "net", old_net)
    if not ok then
      error(err)
    end
  end)

  test.test("tcp transport reports helper exit before binding", function(context)
    local root = get_root(context)
    local old_process = process
    local old_system = system
    local old_net = rawget(_G, "net")
    local open_attempts = 0
    local fake_proc = {
      running_checks = 0,
      stderr_reads = 0,
      running = function(self)
        self.running_checks = self.running_checks + 1
        return self.running_checks < 2
      end,
      read_stderr = function(self)
        self.stderr_reads = self.stderr_reads + 1
        if self.stderr_reads == 1 then
          return "socket bind failed"
        end
        return ""
      end,
      kill = function() end
    }

    local ok, err = pcall(function()
      with_package_resets({
        "plugins.lsp.transport.tcp"
      }, function()
        process = {
          REDIRECT_PIPE = 1,
          start = function()
            return fake_proc
          end
        }

        system = {
          get_time = function()
            return open_attempts * 0.05
          end,
          sleep = function() end
        }

        rawset(_G, "net", {
          resolve_address = function(host)
            return {
              get_hostname = function() return host end,
              wait_until_resolved = function() return "success" end
            }
          end,
          open_tcp = function()
            open_attempts = open_attempts + 1
            return nil, "Socket failed to connect: Connection refused"
          end
        })

        package.preload["plugins.lsp.transport.tcp"] = function()
          return dofile(join_path(root, "transport", "tcp.lua"))
        end

        local TcpTransport = require "plugins.lsp.transport.tcp"
        local transport = TcpTransport({
          transport = "tcp",
          command = { "dummy-lsp" },
          host = "127.0.0.1",
          port = 7658
        })

        transport:update()
        transport:update()
        test.not_ok(transport.startup_ok)
        test.not_nil(transport.startup_error)
        test.ok(transport.startup_error:find("exited before accepting connections", 1, true) ~= nil)
        test.ok(transport.startup_error:find("socket bind failed", 1, true) ~= nil)
      end)
    end)

    process = old_process
    system = old_system
    rawset(_G, "net", old_net)
    if not ok then
      error(err)
    end
  end)

  test.test("server disables tcp transport when net is unavailable", function(context)
    local root = get_root(context)
    local old_net = rawget(_G, "net")

    local ok, err = pcall(function()
      with_package_resets({
        "plugins.lsp.server",
        "plugins.lsp.transport",
        "plugins.lsp.json",
        "plugins.lsp.util",
        "plugins.lsp.protocol"
      }, function()
        local transport_constructed = false
        rawset(_G, "net", nil)

        package.preload["plugins.lsp.transport"] = function()
          return {
            new = function()
              transport_constructed = true
              error("tcp transport should not be constructed without net")
            end
          }
        end

        package.preload["plugins.lsp.json"] = function()
          return dofile(join_path(root, "json.lua"))
        end
        package.preload["plugins.lsp.util"] = function()
          return dofile(join_path(root, "util.lua"))
        end
        package.preload["plugins.lsp.protocol"] = function()
          return dofile(join_path(root, "protocol.lua"))
        end
        package.preload["plugins.lsp.server"] = function()
          return dofile(join_path(root, "server.lua"))
        end

        local Server = require "plugins.lsp.server"
        local server = Server({
          name = "dummy",
          language = "php",
          file_patterns = { "%.php$" },
          command = { "dummy-lsp" },
          transport = "tcp",
          host = "127.0.0.1",
          port = 9000
        })

        test.not_ok(transport_constructed)
        test.ok(server.fatal_error)
        test.equal(
          server.shutdown_reason,
          "tcp transport requires the Pragtical net module, but it is disabled or unavailable"
        )
      end)
    end)

    rawset(_G, "net", old_net)
    if not ok then
      error(err)
    end
  end)

  test.test("server loop shuts down on async transport startup failure", function(context)
    local root = get_root(context)
    local old_net = rawget(_G, "net")

    with_package_resets({
      "plugins.lsp.server",
      "plugins.lsp.transport",
      "plugins.lsp.json",
      "plugins.lsp.util",
      "plugins.lsp.protocol"
    }, function()
      local fake_transport
      rawset(_G, "net", {})

      package.preload["plugins.lsp.transport"] = function()
        return {
          new = function(options)
            fake_transport = {
              kind = options.transport or "tcp",
              startup_ok = false,
              startup_error = nil,
              updates = 0,
              stopped = false,
              update = function(self)
                self.updates = self.updates + 1
                if self.updates >= 2 then
                  self.startup_error = "tcp lsp helper process exited before accepting connections"
                end
              end,
              is_starting = function(self)
                return self.startup_error == nil
              end,
              write = function()
                return nil, "transport not ready"
              end,
              read = function()
                return nil
              end,
              read_stderr = function()
                return ""
              end,
              is_running = function()
                return false
              end,
              stop = function(self)
                self.stopped = true
              end
            }
            return fake_transport
          end
        }
      end

      package.preload["plugins.lsp.json"] = function()
        return dofile(join_path(root, "json.lua"))
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.protocol"] = function()
        return dofile(join_path(root, "protocol.lua"))
      end
      package.preload["plugins.lsp.server"] = function()
        return dofile(join_path(root, "server.lua"))
      end

      local Server = require "plugins.lsp.server"
      local server = Server({
        name = "dummy",
        language = "php",
        file_patterns = { "%.php$" },
        command = { "dummy-lsp" },
        transport = "tcp",
        host = "127.0.0.1",
        port = 9000
      })
      local shutdown_called = false

      function server:on_shutdown()
        shutdown_called = true
      end

      server:initialize("/tmp", "Pragtical", "test")
      test.not_ok(shutdown_called)
      server:process_requests()
      test.not_ok(shutdown_called)
      server:process_requests()
      test.ok(shutdown_called)
      test.equal(server.shutdown_reason, "tcp lsp helper process exited before accepting connections")
      test.ok(fake_transport.stopped)
    end)

    rawset(_G, "net", old_net)
  end)

  test.test("server shuts down when initialize never receives a response", function(context)
    local root = get_root(context)
    local old_os_time = os.time

    with_package_resets({
      "plugins.lsp.server",
      "plugins.lsp.transport",
      "plugins.lsp.json",
      "plugins.lsp.util",
      "plugins.lsp.protocol"
    }, function()
      local fake_transport
      local now = 100

      os.time = function()
        return now
      end

      package.preload["plugins.lsp.transport"] = function()
        return {
          new = function(options)
            fake_transport = {
              kind = options.transport or "stdio",
              startup_ok = true,
              startup_error = nil,
              running = true,
              update = function() end,
              is_starting = function() return false end,
              write = function(_, data)
                return #data
              end,
              read = function()
                return ""
              end,
              read_stderr = function()
                return ""
              end,
              is_running = function(self)
                return self.running
              end,
              stop = function(self)
                self.running = false
              end
            }
            return fake_transport
          end
        }
      end

      package.preload["plugins.lsp.json"] = function()
        return dofile(join_path(root, "json.lua"))
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.protocol"] = function()
        return dofile(join_path(root, "protocol.lua"))
      end
      package.preload["plugins.lsp.server"] = function()
        return dofile(join_path(root, "server.lua"))
      end

      local Server = require "plugins.lsp.server"
      local server = Server({
        name = "dummy",
        language = "php",
        file_patterns = { "%.php$" },
        command = { "dummy-lsp" }
      })
      local shutdown_called = false

      function server:on_shutdown()
        shutdown_called = true
      end

      server:initialize("/tmp", "Pragtical", "test")
      server:process_requests()
      test.not_ok(shutdown_called)
      now = 111
      server:process_requests()
      test.ok(shutdown_called)
      test.equal(server.shutdown_reason, "could not initialize")
      test.equal(server.max_restarts, 1)
      test.not_ok(fake_transport.running)
    end)

    os.time = old_os_time
  end)

  test.test("server shuts down when stdio process exits before initialize completes", function(context)
    local root = get_root(context)

    with_package_resets({
      "plugins.lsp.server",
      "plugins.lsp.transport",
      "plugins.lsp.json",
      "plugins.lsp.util",
      "plugins.lsp.protocol"
    }, function()
      local fake_transport

      package.preload["plugins.lsp.transport"] = function()
        return {
          new = function(options)
            fake_transport = {
              kind = options.transport or "stdio",
              startup_ok = true,
              startup_error = nil,
              running = true,
              writes = 0,
              update = function() end,
              is_starting = function() return false end,
              write = function(self, data)
                self.writes = self.writes + 1
                return #data
              end,
              read = function()
                return ""
              end,
              read_stderr = function()
                return ""
              end,
              is_running = function(self)
                return self.running
              end,
              stop = function(self)
                self.running = false
              end
            }
            return fake_transport
          end
        }
      end

      package.preload["plugins.lsp.json"] = function()
        return dofile(join_path(root, "json.lua"))
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.protocol"] = function()
        return dofile(join_path(root, "protocol.lua"))
      end
      package.preload["plugins.lsp.server"] = function()
        return dofile(join_path(root, "server.lua"))
      end

      local Server = require "plugins.lsp.server"
      local server = Server({
        name = "dummy",
        language = "php",
        file_patterns = { "%.php$" },
        command = { "dummy-lsp" }
      })
      local shutdown_called = false

      function server:on_shutdown()
        shutdown_called = true
      end

      server:initialize("/tmp", "Pragtical", "test")
      server:process_requests()
      test.equal(fake_transport.writes, 1)
      test.not_ok(shutdown_called)

      fake_transport.running = false
      server:process_requests()
      test.ok(shutdown_called)
      test.equal(server.shutdown_reason, "transport stopped")
      test.equal(server.max_restarts, 1)
      test.not_ok(fake_transport.running)
    end)
  end)

  test.test("server defaults to stdio transport and delegates io to the transport", function(context)
    local root = get_root(context)

    with_package_resets({
      "plugins.lsp.server",
      "plugins.lsp.transport",
      "plugins.lsp.json",
      "plugins.lsp.util",
      "plugins.lsp.protocol"
    }, function()
      local fake_transport

      package.preload["plugins.lsp.transport"] = function()
        return {
              new = function(options)
            fake_transport = {
              kind = options.transport or "stdio",
              startup_ok = true,
              buffer = "",
              stopped = false,
              write = function(self, data)
                self.buffer = self.buffer .. data
                return #data
              end,
              read = function() return nil end,
              read_stderr = function() return "" end,
              is_running = function() return true end,
              stop = function(self) self.stopped = true end
            }
            return fake_transport
          end
        }
      end

      package.preload["plugins.lsp.json"] = function()
        return dofile(join_path(root, "json.lua"))
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.protocol"] = function()
        return dofile(join_path(root, "protocol.lua"))
      end
      package.preload["plugins.lsp.server"] = function()
        return dofile(join_path(root, "server.lua"))
      end

      local Server = require "plugins.lsp.server"
      local server = Server({
        name = "dummy",
        language = "lua",
        file_patterns = { "%.lua$" },
        command = { "dummy-lsp" }
      })

      test.equal(server.transport_kind, "stdio")
      test.equal(server.transport.kind, "stdio")
      test.ok(server:send_data("hello"))
      test.equal(fake_transport.buffer, "hello")
      server:stop()
      test.ok(fake_transport.stopped)
    end)
  end)

  test.test("server advertises hierarchical document symbol support", function(context)
    local root = get_root(context)

    with_package_resets({
      "plugins.lsp.server",
      "plugins.lsp.transport",
      "plugins.lsp.json",
      "plugins.lsp.util",
      "plugins.lsp.protocol"
    }, function()
      local fake_transport

      package.preload["plugins.lsp.transport"] = function()
        return {
          new = function(options)
            fake_transport = {
              kind = options.transport or "stdio",
              startup_ok = true,
              buffer = "",
              update = function() end,
              is_starting = function() return false end,
              write = function(self, data)
                self.buffer = self.buffer .. data
                return #data
              end,
              read = function() return nil end,
              read_stderr = function() return "" end,
              is_running = function() return true end,
              stop = function() end
            }
            return fake_transport
          end
        }
      end

      package.preload["plugins.lsp.json"] = function()
        return dofile(join_path(root, "json.lua"))
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.protocol"] = function()
        return dofile(join_path(root, "protocol.lua"))
      end
      package.preload["plugins.lsp.server"] = function()
        return dofile(join_path(root, "server.lua"))
      end

      local json = require "plugins.lsp.json"
      local Server = require "plugins.lsp.server"
      local server = Server({
        name = "dummy",
        language = "json",
        file_patterns = { "%.json$" },
        command = { "dummy-lsp" }
      })

      server:initialize("/tmp", "Pragtical", "test")
      server:process_requests()

      local payload = fake_transport.buffer:match("\r\n\r\n(.*)")
      local message = json.decode(payload)
      test.ok(
        message.params.capabilities.textDocument.documentSymbol
          .hierarchicalDocumentSymbolSupport
      )
    end)
  end)

  test.test("server send_data retries partial and pending writes", function(context)
    local root = get_root(context)
    local old_net = rawget(_G, "net")

    with_package_resets({
      "plugins.lsp.server",
      "plugins.lsp.transport",
      "plugins.lsp.json",
      "plugins.lsp.util",
      "plugins.lsp.protocol"
    }, function()
      local fake_transport
      rawset(_G, "net", {})

      package.preload["plugins.lsp.transport"] = function()
        return {
          new = function(options)
            fake_transport = {
              kind = options.transport or "tcp",
              startup_ok = true,
              chunks = { 2, 0, 3 },
              writes = {},
              write = function(self, data)
                table.insert(self.writes, data)
                return table.remove(self.chunks, 1)
              end,
              read = function() return nil end,
              read_stderr = function() return "" end,
              is_running = function() return true end,
              stop = function() end
            }
            return fake_transport
          end
        }
      end

      package.preload["plugins.lsp.json"] = function()
        return dofile(join_path(root, "json.lua"))
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.protocol"] = function()
        return dofile(join_path(root, "protocol.lua"))
      end
      package.preload["plugins.lsp.server"] = function()
        return dofile(join_path(root, "server.lua"))
      end

      local Server = require "plugins.lsp.server"
      local server = Server({
        name = "dummy",
        language = "lua",
        file_patterns = { "%.lua$" },
        transport = "tcp",
        host = "127.0.0.1",
        port = 7658
      })

      local sent, errmsg = server:send_data("hello")
      test.ok(sent)
      test.is_nil(errmsg)
      test.equal(fake_transport.writes[1], "hello")
      test.equal(fake_transport.writes[2], "llo")
      test.equal(fake_transport.writes[3], "llo")
    end)

    rawset(_G, "net", old_net)
  end)

  test.test("server process_raw writes large payloads in 10kb chunks", function(context)
    local root = get_root(context)

    with_package_resets({
      "plugins.lsp.server",
      "plugins.lsp.transport",
      "plugins.lsp.json",
      "plugins.lsp.util",
      "plugins.lsp.protocol"
    }, function()
      local fake_transport

      package.preload["plugins.lsp.transport"] = function()
        return {
          new = function()
            fake_transport = {
              kind = "stdio",
              startup_ok = true,
              writes = {},
              update = function() end,
              is_starting = function() return false end,
              write = function(self, data)
                table.insert(self.writes, data)
                return #data
              end,
              read = function() return nil end,
              read_stderr = function() return "" end,
              is_running = function() return true end,
              stop = function() end
            }
            return fake_transport
          end
        }
      end

      package.preload["plugins.lsp.json"] = function()
        return dofile(join_path(root, "json.lua"))
      end
      package.preload["plugins.lsp.util"] = function()
        return dofile(join_path(root, "util.lua"))
      end
      package.preload["plugins.lsp.protocol"] = function()
        return dofile(join_path(root, "protocol.lua"))
      end
      package.preload["plugins.lsp.server"] = function()
        return dofile(join_path(root, "server.lua"))
      end

      local Server = require "plugins.lsp.server"
      local server = Server({
        name = "dummy",
        language = "markdown",
        file_patterns = { "%.md$" },
        command = { "dummy-lsp" }
      })
      server.initialized = true
      local chunk_size = 10 * 1024
      local payload = ("x"):rep(chunk_size * 2 + 10)

      server:push_raw("textDocument/didOpen", {
        raw_data = payload
      })

      local co = coroutine.create(function()
        server:process_raw()
      end)
      while coroutine.status(co) ~= "dead" do
        local ok, err = coroutine.resume(co)
        if not ok then error(err) end
      end

      local max_write = 0
      for index, data in ipairs(fake_transport.writes) do
        if index > 1 then
          max_write = math.max(max_write, #data)
        end
      end
      test.equal(max_write, chunk_size)
      test.equal(#server.raw_list, 0)
    end)
  end)
end)
