--!nonstrict
-- Lightweight, zero-polling Noctalia-styled Agents Panel.
-- Renders on open and on snapshot updates while open; triggers stale-only sync on open.

local snapshot = noctalia.state.get("snapshot") or {
  agents = {},
  peak = -1,
  refreshing = false,
}
local showCloseButton = noctalia.getSetting("shell.show_close_buttons") ~= false
local isOpen = false
local lastSig = ""

local function isExpired(ep, now)
  return type(ep) == "number" and ep > 0 and ep <= now
end

local function fmtReset(ep, now)
  if type(ep) ~= "number" or ep <= now then return "" end
  local diff = math.floor(ep - now)
  if diff < 60 then return "<1m" end
  local d, h, m = math.floor(diff / 86400), math.floor((diff % 86400) / 3600), math.floor((diff % 3600) / 60)
  if d > 0 then return d .. "d " .. h .. "h" end
  if h > 0 then return h .. "h " .. m .. "m" end
  return m .. "m"
end

local function barColor(pct)
  if pct >= 90 then return "error" end
  if pct >= 75 then return "tertiary" end
  return "primary"
end

local function buildCard(rec, now, sigParts)
  local header = {
    ui.image({
      path = rec.icon or "assets/agy.svg",
      width = 18,
      height = 18,
      fit = "contain",
    }),
    ui.label({
      text = rec.name or rec.id or "Agent",
      fontSize = 14,
      fontWeight = "semibold",
      color = "on_surface",
    }),
  }

  if rec.tier and rec.tier ~= "" then
    table.insert(header, ui.row({
      fill = "primary_container",
      radius = 6,
      paddingH = 6,
      paddingV = 2,
      align = "center",
    }, {
      ui.label({
        text = rec.tier,
        fontSize = 10,
        fontWeight = "medium",
        color = "on_primary_container",
      }),
    }))
  end
  table.insert(header, ui.spacer({ flexGrow = 1 }))

  local children = {
    ui.row({ align = "center", gap = 8 }, header),
  }

  if rec.tokensText and rec.tokensText ~= "" then
    table.insert(children, ui.label({
      text = rec.tokensText,
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end

  local limits = type(rec.limits) == "table" and rec.limits or {}
  for idx, lim in ipairs(limits) do
    local expired = isExpired(lim.resetEpoch, now)
    local pct = expired and 0 or (lim.pct or 0)
    local resetLabel = expired and "Reset" or fmtReset(lim.resetEpoch, now)

    local hasMarker = (lim.markerPct or -1) >= 0
    local markerExpired = hasMarker and isExpired(lim.markerResetEpoch, now)
    local markerPct = markerExpired and 0 or (lim.markerPct or -1)
    local markerReset = hasMarker and (markerExpired and "Reset" or fmtReset(lim.markerResetEpoch, now)) or ""

    table.insert(sigParts, rec.id .. ":" .. pct .. ":" .. resetLabel .. ":" .. tostring(markerPct) .. ":" .. markerReset)

    local tip = lim.title .. " " .. pct .. "%"
    if hasMarker then
      tip = tip .. " · Claude/GPT " .. markerPct .. "%"
      if markerReset ~= "" then
        tip = tip .. " (" .. markerReset .. ")"
      end
    end

    local prog = {
      progress = pct / 100.0,
      fill = barColor(pct),
      track = "surface_container_highest",
      height = 6,
      radius = 3,
      flexGrow = 1,
    }
    if hasMarker then
      prog.marker = markerPct / 100.0
      prog.markerColor = "on_surface"
    end

    table.insert(children, ui.row({
      key = rec.id .. "-lim-" .. idx,
      align = "center",
      gap = 8,
      tooltip = tip,
    }, {
      ui.label({
        text = lim.title,
        fontSize = 12,
        color = "on_surface_variant",
        width = 58,
        maxLines = 1,
      }),
      ui.progress(prog),
      ui.label({
        text = resetLabel ~= "" and resetLabel or "—",
        fontSize = 11,
        color = "on_surface_variant",
        width = 50,
        textAlign = "end",
        maxLines = 1,
      }),
    }))
  end

  if (rec.creditsCount or 0) > 0 then
    local cnt = math.floor(rec.creditsCount)
    local exp = fmtReset(rec.creditsExpiresEpoch, now)
    local ctext = cnt .. " free " .. (cnt == 1 and "reset" or "resets") .. (exp ~= "" and (" · next expires in " .. exp) or "")
    table.insert(sigParts, ctext)
    table.insert(children, ui.label({
      text = ctext,
      fontSize = 10,
      color = "on_surface_variant",
    }))
  end

  if #limits == 0 and rec.statusText and rec.statusText ~= "" then
    table.insert(sigParts, rec.statusText)
    table.insert(children, ui.label({
      text = rec.statusText,
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end

  return ui.column({
    key = "card-" .. tostring(rec.id or "unknown"),
    fill = "surface_container",
    radius = 8,
    border = "outline_variant",
    borderWidth = 1,
    padding = 12,
    gap = 6,
  }, children)
end

local function render(force)
  local now = os.time()
  local agents = type(snapshot.agents) == "table" and snapshot.agents or {}
  local sigParts = {
    snapshot.refreshing and "R1" or "R0",
    showCloseButton and "C1" or "C0",
    tostring(#agents),
  }

  local body
  if #agents == 0 then
    body = ui.column({
      fill = "surface_container",
      radius = 8,
      border = "outline_variant",
      borderWidth = 1,
      padding = 24,
      align = "center",
      justify = "center",
    }, {
      ui.label({
        text = snapshot.refreshing and "Collecting agent usage…" or "No active agents detected",
        fontSize = 12,
        color = "on_surface_variant",
      }),
    })
  else
    local cards = {}
    for _, rec in ipairs(agents) do
      table.insert(cards, buildCard(rec, now, sigParts))
    end
    body = ui.scroll({ flexGrow = 1, gap = 8 }, cards)
  end

  local sig = table.concat(sigParts, "|")
  if not force and sig == lastSig then return end
  lastSig = sig

  local headerItems = {
    ui.image({
      path = "assets/agy.svg",
      width = 18,
      height = 18,
      fit = "contain",
      colorize = true,
    }),
    ui.label({
      text = "Agents",
      fontSize = 16,
      fontWeight = "bold",
      color = "on_surface",
      flexGrow = 1,
    }),
  }

  if snapshot.refreshing then
    table.insert(headerItems, ui.label({
      text = "Syncing…",
      fontSize = 11,
      color = "primary",
    }))
  end

  table.insert(headerItems, ui.button({
    glyph = "refresh",
    variant = "ghost",
    controlSize = "sm",
    tooltip = "Refresh agent usage",
    enabled = not snapshot.refreshing,
    onClick = "onRefreshClicked",
  }))

  if showCloseButton then
    table.insert(headerItems, ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Close",
      onClick = "onCloseClicked",
    }))
  end

  panel.render(ui.column({ flexGrow = 1, gap = 10 }, {
    ui.row({ align = "center", gap = 8 }, headerItems),
    body,
  }))
end

local function requestRefresh(mode)
  local prev = noctalia.state.get("refreshRequest")
  local nextRev = (type(prev) == "table" and tonumber(prev.rev) or 0) + 1
  noctalia.state.set("refreshRequest", { mode = mode, force = mode == "force", rev = nextRev })
end

noctalia.state.watch("snapshot", function(val)
  if type(val) == "table" then
    snapshot = val
    if isOpen then
      render(false)
    end
  end
end)

function onConfigChanged()
  showCloseButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  if isOpen then
    render(false)
  end
end

function onOpen(_context)
  isOpen = true
  render(false)
  requestRefresh("stale")
end

function onClose()
  isOpen = false
end

function onRefreshClicked()
  requestRefresh("limits")
end

function onCloseClicked()
  panel.close()
end

-- One initial render so the panel layout is ready on first open; zero timers.
render(true)
