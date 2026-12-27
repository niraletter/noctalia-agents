# noctalia-agents

Zero-polling AI agent quota and token usage widget + panel for [Noctalia](https://noctalia.dev). Tracks **Gemini (Antigravity / `agy`)** and **Codex (`codex`)** session/weekly limits and total tokens with no background timers or idle CPU wakeups.

<p>
  <img src="screenshots/bar.png" alt="Bar widget" />
</p>
<p>
  <img src="screenshots/panel.png" alt="Agents panel" width="360" />
</p>

## Features

- **Bar pill:** Shows current Gemini session usage `%` with a detailed hover tooltip.
- **Attached panel:** Session and weekly progress bars, reset countdowns, and lifetime token counts per agent.
- **Zero idle polling:** No background timers in `widget.luau` or `panel.luau`. Syncs only on panel open (stale agents only), right-click / Refresh button (`--force`), or via IPC.

## Requirements

- [Noctalia](https://noctalia.dev) (Plugin API `>= 50`)
- `python3`
- One or both supported CLIs signed in: `agy` (Antigravity) and/or `codex`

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
font_scale = 0.92 # optional
```

4. Reload Noctalia:

```bash
noctalia msg config-reload
```

### Optional: Auto-update bar after `agy` turns (zero polling)

Add a `Stop` hook in `~/.gemini/config/hooks.json` so the bar updates automatically after Antigravity turns (throttled to a 3-minute cooldown; skips `codex` and ignores probes):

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
- **Right click / panel refresh button:** Force full refresh (`--force`).
- **IPC events:**

```bash
noctalia msg plugin local/agents:agents all refresh   # full force sync
noctalia msg plugin local/agents:agents all sync-agy  # agy limits-only (3m cooldown)
noctalia msg plugin local/agents:agents all reload    # re-read cached JSON files
```

## Remove

```bash
noctalia msg plugins disable local/agents
rm -rf ~/.local/share/noctalia/plugins/agents
```

Remove `"agents"` and `[widget.agents]` from your Noctalia config, then run `noctalia msg config-reload`. Optionally remove cached state (`rm -rf ~/.local/state/agents ~/.cache/agents`) and the `noctalia-agents-refresh` entry from `~/.gemini/config/hooks.json`.

## License

[MIT](LICENSE)
