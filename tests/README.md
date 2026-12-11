# LSP Tests

Run the suite from the repository root with a compatible Pragtical installation:

```sh
SDL_VIDEO_DRIVER=dummy pragtical test tests
```

The LSP plugin and Widget library must be installed in the editor's Lua module
paths. Link the installed `plugins/lsp` directory to this checkout so integration
tests exercise the code being changed. These tests use the editor runtime and
cannot be run with standalone Lua alone.

The message-request integration tests also need a `lua` executable on `PATH`.
They start the synthetic server in `fixtures/messagerequest_server.lua.txt`;
the `.txt` suffix keeps it out of automatic test discovery. No external language
server installation is needed.

For installations that cannot initialize the default renderer headlessly, add
`PRAGTICAL_RENDERER=surface` to the command's environment.

Tests use synthetic data, temporary files, mocked transports, and native worker
threads. Rendering checks also generate screenshots under `/tmp`; generated
captures and diagnostic logs are not part of the suite's source files.
