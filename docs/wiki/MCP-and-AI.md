# AI Assistant and MCP

| | AI Assistant sidebar | MCP server |
| --- | --- | --- |
| Where you type | Inside the app | In your own assistant |
| Can change the circuit | Yes | Yes |

## AI Assistant sidebar
Open the right sidebar (⌘2), choose the **AI** tab, and pick a provider in **Settings → AI**. No API key is needed: the app runs a command-line tool you are already signed in to, or talks to a local server.

| Provider | Runs | Sign in with |
| --- | --- | --- |
| Claude Code (default) | `claude` | `claude auth login` |
| Codex | `codex` | `codex login` |
| Antigravity | `agy` | `agy login` |
| Ollama | `http://localhost:11434/v1`, or any OpenAI-compatible server | `ollama serve` |

When you ask for a change, the reply is applied to the open circuit as one undo step and shown as an **Applied** chip. With Claude Code, the assistant can also use the app's MCP tools directly, except the two that replace the whole circuit (`load_template`, `import_spice`).

- The open circuit (parts, wiring, readings, diagnostics) is sent with your messages, to whichever provider you chose.
- Drop or attach files: images, PDFs (text is extracted), and text files.
- The command-line tools run in a temporary folder with writing and shell commands turned off. API key environment variables are removed, so requests use your subscription.
- The chat is kept in memory only, never in your document. **Clear Chat** discards it.
- Return sends, ⇧Return adds a line.

## MCP server
`BreadboardStudioMCP` is a stdio server that talks to the running app on `127.0.0.1:47892`. [Build the app](Getting-Started#build-the-app), then point your assistant at:

```text
build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP
```

Claude Code:
```sh
claude mcp add breadboard-studio -- "/path/to/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
```

JSON clients:
```json
{ "mcpServers": { "breadboard-studio": { "command": "/path/to/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP" } } }
```

Codex (`~/.codex/config.toml`):
```toml
[mcp_servers.breadboard-studio]
command = "/path/to/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
```

`list_catalog` works on its own. The other tools need the app running and act on the front tab. To change the port, set `BREADBOARD_STUDIO_MCP_PORT` for both.

| Tool | What it does |
| --- | --- |
| `get_circuit_state` | Parts, wires, readings, diagnostics, BOM and netlist |
| `get_circuit_screenshot` | A PNG of the circuit |
| `list_catalog` | Search parts by text or category |
| `add_breadboard` | Add a standard or custom board |
| `add_component` | Place a part |
| `update_component` | Move, rotate, relabel or change properties |
| `remove_items` | Delete parts, boards and wires in one undo step |
| `connect_wire` | Wire two pins, holes or grid points |
| `set_simulate_mode` | Start or stop the simulation and read it |
| `run_erc_lint` | Run the rules check |
| `load_template` | Open a starter template, or list them |
| `import_spice` | Replace the circuit from a netlist, or add custom ICs |
