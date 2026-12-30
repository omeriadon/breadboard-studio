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

Open the **AI Assistant** tab in the right sidebar, then add a provider in **Settings → AI**.

| Provider | API key |
| --- | --- |
| Anthropic | Required |
| OpenAI | Required |
| Google Gemini | Required |
| Ollama or any OpenAI-compatible server | Optional (default `http://localhost:11434/v1`) |

- You can type any model ID. Each provider keeps its own model and key.
- **Include live circuit context** (on by default) sends a summary of the open circuit with each message.
- Keys are stored in the app's preferences on your Mac, not in circuit files.
- <kbd>Return</kbd> sends; <kbd>⇧Return</kbd> adds a line.

### Attachments

Drop several files onto the panel, or use **Attach**. Images and text are sent, PDFs as extracted text, and unreadable files by name and size only. Large images are scaled down and long text is truncated.

Chats and attachments are **ephemeral**: they are never saved in the `.breadboard` file, and **Clear Chat** discards them. Their contents do go to the provider you chose.
