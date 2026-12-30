# MCP and AI

[← README](../README.md) · Next: [Shortcuts](shortcuts.md)

There are two separate ways to use AI:

| | Who drives | Can edit the circuit |
| --- | --- | --- |
| [MCP server](#mcp-server) | Your external assistant | Yes |
| [AI sidebar](#ai-sidebar) | A chat inside the app | No, it advises |

## MCP server

`BreadboardStudioMCP` is a stdio server that drives the running app. [Bundling](getting-started.md#bundle-the-app) places it at:

```text
build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP
```

Use the absolute path in your client's configuration.

### Claude Code

```sh
claude mcp add breadboard-studio -- "$PWD/build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
```

### Claude Desktop, Antigravity and other JSON clients

```json
{
  "mcpServers": {
    "breadboard-studio": {
      "command": "/path/to/build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
    }
  }
}
```

### Codex

Codex uses TOML, in `~/.codex/config.toml`:

```toml
[mcp_servers.breadboard-studio]
command = "/path/to/build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
```

### Tools

| Tool | Does |
| --- | --- |
| `get_circuit_state` | Parts, pins, wires, readings, diagnostics, BOM and SPICE netlist |
| `get_circuit_screenshot` | PNG of the open circuit |
| `list_catalog` | Search parts for type IDs, pins and properties |
| `add_breadboard` | Add a board, including custom sizes |
| `add_component` | Place a part |
| `update_component` | Move, rotate, relabel or set properties |
| `remove_items` | Delete parts, boards and wires as one undo step |
| `connect_wire` | Join pins, holes or grid junctions |
| `set_simulate_mode` | Start or stop simulating and return readings |
| `run_erc_lint` | Simulate and run the rules check |
| `load_template` | Open a template, or list them |
| `import_spice` | Build a circuit from a netlist |

`list_catalog` works on its own. Every other tool needs the app running; `open -g "build/Breadboard Studio.app"` starts it in the background. Tools act on the front tab, and replacing unsaved work requires `discardUnsavedChanges: true`.

> [!NOTE]
> The app listens on `127.0.0.1:47892`, and any program on your Mac can use that port. To change it, set `BREADBOARD_STUDIO_MCP_PORT` for both the app and the server.

## AI sidebar

Open the **AI Assistant** tab in the right sidebar and pick a provider in **Settings → AI**. It uses the command-line tools you are already signed in to, so it needs no API keys.

| Provider | Runs | Sign in with |
| --- | --- | --- |
| Claude Code (default) | `claude` | `claude auth login` |
| Codex | `codex` | `codex login` |
| Antigravity | `agy` | `agy login` |
| Ollama (local) | HTTP, default `http://localhost:11434/v1` | No account; run `ollama serve` |

- The CLIs are found automatically. You can set a custom path for each.
- A blank model uses the CLI's own default; you can also type any model ID. Each provider keeps its own model.
- `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `CODEX_API_KEY` and `GEMINI_API_KEY` are removed from the CLI's environment, so requests use your subscription.
- The Ollama option also works with other OpenAI-compatible servers. A key is only needed if that server asks for one.
- **Include live circuit context** (on by default) sends a summary of the open circuit with each message.
- <kbd>Return</kbd> sends; <kbd>⇧Return</kbd> adds a line.

### Attachments

Drop several files onto the panel, or use **Attach**. Images and text are sent, PDFs as extracted text, and unreadable files by name and size only. Large images are scaled down and long text is truncated.

Chats and attachments are **ephemeral**: they are never saved in the `.breadboard` file, and **Clear Chat** discards them. Their contents do go to the provider you chose.
