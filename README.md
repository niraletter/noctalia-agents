# noctalia-agents

Lightweight AI agent quota and token usage widget + panel for [Noctalia](https://noctalia.dev). Ships with **Gemini (`agy`)** and **Codex (`codex`)** collectors by default, and auto-discovers any custom collector you add without background timers.

<p>
  <img src="screenshots/bar.png" alt="Bar widget" />
</p>
<p>
  <img src="screenshots/panel.png" alt="Agents panel" width="360" />
</p>

## Features

- **Bar pill:** Displays your default agent's session usage `%` and icon with a full hover tooltip across all agents.
- **Attached panel:** Session and weekly progress bars, reset countdowns, and total token counts per agent.
- **On-demand refresh:** Syncs stale agents when opening the panel, forces a full refresh on right-click or Refresh button, and supports IPC triggers.

## Requirements

- [Noctalia](https://noctalia.dev) (Plugin API `>= 50`)
- `python3`
- Any supported agent CLI signed in (bundled by default: `agy`, `codex`)

## Setup

1. Clone into Noctalia's local plugins directory:

```bash
git clone https://github.com/niraletter/noctalia-agents ~/.local/share/noctalia/plugins/agents
```

2. Enable the plugin:

```bash
noctalia msg plugins enable local/agents
```

3. Add the widget to your bar in `~/.config/noctalia/config.toml` (or `~/.local/state/noctalia/settings.toml`):

```toml
[bar.main]
end = ["tray", "agents", "network", "bluetooth", "volume", "battery"]

[widget.agents]
type = "local/agents:agents"
font_scale = 0.99 # optional
```

4. Reload Noctalia:

```bash
noctalia msg config-reload
```

### Optional: Auto-update bar after `agy` turns

Add a `Stop` hook in `~/.gemini/config/hooks.json` so the bar refreshes automatically after Antigravity turns (3-minute cooldown; skips other collectors and ignores probes):

```json
{
  "noctalia-agents-refresh": {
    "Stop": [
      {
        "type": "command",
        "command": "if [ -z \"$NOCTALIA_AGY_PROBE\" ]; then setsid -f noctalia msg plugin local/agents:agents all sync-agy </dev/null >/dev/null 2>&1; fi; printf '%s\\n' '{\"decision\":\"allow\"}'",
        "timeout": 5
      }
    ]
  }
}
```

### Optional: Niri keybind

```kdl
Mod+A hotkey-overlay-title="Agents Usage Panel" { spawn-sh "noctalia msg panel-toggle local/agents:panel"; }
```

## Controls & IPC

- **Left click:** Toggle the Agents panel (syncs stale agents only).
- **Panel refresh button:** Refresh limits for all agents (`--limits-only`).
- **Right click (bar widget):** Force full refresh including token rescan (`--force`).
- **IPC events:**

```bash
noctalia msg plugin local/agents:agents all refresh   # full force sync
noctalia msg plugin local/agents:agents all sync-agy  # agy limits-only (3m cooldown)
noctalia msg plugin local/agents:agents all reload    # re-read cached JSON files
```

## Adding a New Agent

`widget.luau` auto-discovers every executable in `bin/` matching `agent-usage-<id>`:

1. **Add a collector script** at `bin/agent-usage-<id>` (`chmod +x`) that accepts `--limits-only` and `--force`, and prints one JSON object to stdout:

```json
{
  "id": "claude",
  "name": "Claude",
  "updatedAt": "2026-12-27T05:00:00+00:00",
  "ready": true,
  "tierLabel": "Pro",
  "todayTotalTokens": 125000,
  "limits": [
    { "title": "Session", "percent": 0.25, "resetsAt": "2026-12-27T09:00:00+00:00" },
    { "title": "Weekly", "percent": 0.40, "resetsAt": "2027-01-03T05:00:00+00:00" }
  ]
}
```

Shared helpers (caching, stats, JSONL/SQLite scanners) are available in `shell/plugins/agents/collectors.py` via `$AGENTS_PLUGIN_DIR`.

2. **Add an icon** (optional): place `assets/<id>.svg` (and `assets/<id>-light.svg` for light mode). Many provider SVGs are already bundled in `assets/`.
3. **Set card order** (optional): add `["<id>"] = <index>` to `ORDER` in `widget.luau`.
4. **Set as default on the main bar** (optional): change `DEFAULT_BAR_AGENT` near the top of `widget.luau`:

```lua
local DEFAULT_BAR_AGENT = "claude" -- default: "agy"
```

This sets both the bar icon and the session `%` shown on the main bar pill (falls back to peak usage across agents if the default agent has no limits).

5. **Reload Noctalia:** `noctalia msg config-reload`.

## Remove

```bash
noctalia msg plugins disable local/agents
rm -rf ~/.local/share/noctalia/plugins/agents
```

Remove `"agents"` and `[widget.agents]` from your Noctalia config, then run `noctalia msg config-reload`. Optionally remove cached state (`rm -rf ~/.local/state/agents ~/.cache/agents`) and the `noctalia-agents-refresh` entry from `~/.gemini/config/hooks.json`.

## License

Licensed under the [MIT License](LICENSE).
