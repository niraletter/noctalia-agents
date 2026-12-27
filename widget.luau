--!nonstrict
-- Lightweight, zero-polling Noctalia bar widget + direct collector runner.
-- Reads ~/.local/state/agents/usage/*.json natively, drives the bar pill/tooltip,
-- spawns Python collectors only on demand (panel open, right-click, or agy Stop hook),
-- and publishes compact state to panel.luau. Zero background timers or idle CPU wakeups.

local pluginDir = noctalia.pluginDir() or noctalia.expandPath("~/.local/share/noctalia/plugins/agents")
local xdgState = noctalia.getenv("XDG_STATE_HOME")
local usageDir = (xdgState and xdgState ~= "" and (xdgState .. "/agents/usage"))
  or noctalia.expandPath("~/.local/state/agents/usage")

local SKIP_IDS = { ["opencode"] = true, ["opencode-go"] = true, ["opencode-zen"] = true, ["pi"] = true }
local ORDER = { ["agy"] = 0, ["codex"] = 1, ["claude"] = 2 }
local DEFAULT_BAR_AGENT = "agy"
local STALE_SECONDS = 300
local AGY_HOOK_COOLDOWN = 180

local UTC_OFFSET = (function()
  local now = os.time()
  local u = os.date("!*t", now)
  return os.difftime(now, os.time({
    year = u.year, month = u.month, day = u.day,
    hour = u.hour, min = u.min, sec = u.sec, isdst = false,
  }))
end)()

local iconCache = {}
local function resolveIcon(agentId)
  if type(agentId) ~= "string" or agentId == "" then
    return "assets/agy.svg"
  end
  local dark = noctalia.isDarkMode()
  local key = agentId .. (dark and ":d" or ":l")
  if iconCache[key] ~= nil then
    return iconCache[key]
  end
  local candidates = dark
    and { "assets/" .. agentId .. ".svg", "assets/agy.svg" }
    or { "assets/" .. agentId .. "-light.svg", "assets/" .. agentId .. ".svg", "assets/agy-light.svg" }
  local chosen = "assets/agy.svg"
  for _, p in ipairs(candidates) do
    if noctalia.fileExists(p) then
      chosen = p
      break
    end
  end
  iconCache[key] = chosen
  return chosen
end

local function parseIso(iso)
  if type(iso) ~= "string" or iso == "" then return nil end
  local y, mo, d, h, mi, s = string.match(iso, "^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)")
  if not y then return nil end
  local sign, th, tm = string.match(iso, "([%+%-])(%d%d):?(%d%d)$")
  local tz = sign and ((tonumber(th) * 3600 + tonumber(tm) * 60) * (sign == "+" and 1 or -1)) or 0
  local t = os.time({
    year = tonumber(y), month = tonumber(mo), day = tonumber(d),
    hour = tonumber(h), min = tonumber(mi), sec = tonumber(s), isdst = false,
  })
  return t and (t + UTC_OFFSET - tz) or nil
end

local function isExpired(ep, now)
  return type(ep) == "number" and ep > 0 and ep <= now
end

local function effectivePct(pct, ep, now)
  if isExpired(ep, now) then return 0 end
  return pct or 0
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

local function shortName(lim)
  local raw = noctalia.string.trim(tostring(lim.title or lim.label or "Limit"))
  local low = string.lower(raw)
  if string.find(low, "weekly", 1, true) then return "Weekly" end
  if string.find(low, "session", 1, true) or string.find(low, "5h", 1, true) or string.find(low, "5-hour", 1, true) then return "Session" end
  return raw
end

local function isSecondaryWeekly(lim)
  local low = string.lower(tostring(lim.title or lim.label or ""))
  return string.find(low, "claude", 1, true) ~= nil and string.find(low, "gpt", 1, true) ~= nil
end

local function clampPct(frac)
  return math.clamp(math.floor(((tonumber(frac) or 0) * 100) + 0.5), 0, 100)
end

local function totalTokens(rec)
  local sum = 0
  if type(rec.modelUsage) == "table" then
    for _, e in pairs(rec.modelUsage) do
      if type(e) == "table" then
        sum = sum
          + (tonumber(e.inputTokens) or 0)
          + (tonumber(e.outputTokens) or 0)
          + (tonumber(e.cacheReadInputTokens) or 0)
          + (tonumber(e.cacheCreationInputTokens) or 0)
      end
    end
  end
  if sum > 0 then return sum end
  if type(rec.recentDays) == "table" then
    for _, d in ipairs(rec.recentDays) do
      if type(d) == "table" then sum = sum + (tonumber(d.messageCount) or 0) end
    end
  end
  if sum > 0 then return sum end
  return tonumber(rec.todayTotalTokens) or 0
end

local function fmtTokens(n)
  local v = tonumber(n) or 0
  if v >= 1e9 then return string.format("%.1fB", v / 1e9) end
  if v >= 1e6 then return string.format("%.1fM", v / 1e6) end
  if v >= 1e3 then return string.format("%.1fK", v / 1e3) end
  return tostring(math.floor(v + 0.5))
end

-- Discover Python collectors once at startup (no repeated directory scans).
local collectors = (function()
  local out = {}
  for _, fname in ipairs(noctalia.listDir(pluginDir .. "/bin") or {}) do
    local agent = string.match(fname, "^agent%-usage%-(.+)$")
    if agent and agent ~= "update" and not SKIP_IDS[agent] then
      table.insert(out, { agent = agent, path = pluginDir .. "/bin/" .. fname })
    end
  end
  table.sort(out, function(a, b) return a.agent < b.agent end)
  return out
end)()

local pendingJobs = 0
local lastAgySync = 0
local lastRefreshRev = 0
local lastBarText, lastBarColor, lastBarIcon, lastTipKey, lastPubKey = "", "", "", "", ""
local cached = { agents = {}, byId = {}, peak = -1, oldest = 0 }

local function buildCompactAgent(rec, updatedAt)
  local id = tostring(rec.id or "")
  local name = tostring(rec.name or id)
  local tier = tostring(rec.tierLabel or "")
  if id == "agy" and tier == "" then tier = "Pro" end

  local rawLimits = type(rec.limits) == "table" and rec.limits or {}
  local secondaryWeekly = nil
  local visibleRaw = {}
  for _, lim in ipairs(rawLimits) do
    if type(lim) == "table" then
      if isSecondaryWeekly(lim) then secondaryWeekly = lim else table.insert(visibleRaw, lim) end
    end
  end

  local secPct = secondaryWeekly and clampPct(secondaryWeekly.percent) or -1
  local secEpoch = secondaryWeekly and (parseIso(secondaryWeekly.resetsAt) or 0) or 0

  local limitsOut = {}
  local agentPeak, agentPeakEpoch = -1, 0

  for _, lim in ipairs(visibleRaw) do
    local pct = clampPct(lim.percent)
    local title = shortName(lim)
    local resetEpoch = parseIso(lim.resetsAt) or 0
    local hasMarker = (secondaryWeekly ~= nil) and (title == "Weekly")

    if pct > agentPeak then
      agentPeak = pct
      agentPeakEpoch = resetEpoch
    end

    table.insert(limitsOut, {
      title = title,
      pct = pct,
      resetEpoch = resetEpoch,
      markerPct = hasMarker and secPct or -1,
      markerResetEpoch = hasMarker and secEpoch or 0,
    })
  end

  if secondaryWeekly ~= nil and secPct > agentPeak then
    agentPeak = secPct
    agentPeakEpoch = secEpoch
  end

  local tokens = totalTokens(rec)
  local tokensText = (#limitsOut > 0 or tokens > 0) and ("Total tokens: " .. fmtTokens(tokens)) or ""

  local creditsCount, creditsExpiresEpoch = 0, 0
  if type(rec.resetCredits) == "table" then
    creditsCount = tonumber(rec.resetCredits.available) or 0
    creditsExpiresEpoch = parseIso(rec.resetCredits.nextExpiresAt) or 0
  end

  local statusText = ""
  if #limitsOut == 0 then
    local rawStatus = tostring(rec.usageStatusText or "")
    local prompts = tonumber(rec.totalPrompts) or 0
    local sessions = tonumber(rec.totalSessions) or 0
    if rawStatus ~= "" then
      statusText = rawStatus
    elseif prompts > 0 then
      statusText = tostring(prompts) .. " prompts · " .. tostring(sessions) .. " sessions"
    end
  end

  return {
    id = id,
    name = name,
    icon = resolveIcon(id),
    tier = tier,
    tokensText = tokensText,
    limits = limitsOut,
    peak = agentPeak,
    peakResetEpoch = agentPeakEpoch,
    creditsCount = creditsCount,
    creditsExpiresEpoch = creditsExpiresEpoch,
    statusText = statusText,
    updatedAt = updatedAt or 0,
  }
end

local function publishAndDraw()
  local refreshing = pendingJobs > 0
  local payload = {
    agents = cached.agents,
    peak = cached.peak,
    refreshing = refreshing,
  }
  local pubKey = noctalia.json.encode(payload) or ""
  if pubKey ~= lastPubKey then
    lastPubKey = pubKey
    noctalia.state.set("snapshot", payload)
  end

  local now = os.time()
  local barPct = -1
  for _, a in ipairs(cached.agents) do
    if a.id == DEFAULT_BAR_AGENT then
      for _, l in ipairs(a.limits or {}) do
        if l.title == "Session" then
          barPct = effectivePct(l.pct, l.resetEpoch, now)
          break
        end
      end
      if barPct < 0 and a.limits and #a.limits > 0 then
        barPct = effectivePct(a.limits[1].pct, a.limits[1].resetEpoch, now)
      end
      break
    end
  end
  if barPct < 0 then
    barPct = cached.peak or -1
  end

  local text = barPct >= 0 and (tostring(barPct) .. "%") or (refreshing and "…" or "Agents")
  local color = barPct >= 90 and "error" or (barPct >= 75 and "tertiary" or "on_surface")
  local barIcon = resolveIcon(DEFAULT_BAR_AGENT)

  if barIcon ~= lastBarIcon then
    lastBarIcon = barIcon
    barWidget.setImage(barIcon, false, 14, 14)
  end
  if text ~= lastBarText then
    lastBarText = text
    barWidget.setText(text)
  end
  if color ~= lastBarColor then
    lastBarColor = color
    barWidget.setColor(color)
  end

  local rows, sig = {}, {}
  for _, a in ipairs(cached.agents) do
    local head = a.tier ~= "" and (a.name .. " (" .. a.tier .. ")") or a.name
    for i, l in ipairs(a.limits or {}) do
      local expired = isExpired(l.resetEpoch, now)
      local pct = expired and 0 or l.pct
      local r = expired and "Reset" or fmtReset(l.resetEpoch, now)
      local val = l.title .. " " .. pct .. "%" .. (r ~= "" and (" (" .. r .. ")") or "")
      local k = i == 1 and head or ""
      table.insert(rows, { k, val })
      table.insert(sig, k .. "=" .. val)
    end
    if (a.creditsCount or 0) > 0 then
      local r = fmtReset(a.creditsExpiresEpoch, now)
      local cnt = math.floor(a.creditsCount)
      local val = cnt .. " free reset" .. (cnt == 1 and "" or "s") .. (r ~= "" and (" (" .. r .. ")") or "")
      table.insert(rows, { "", val })
      table.insert(sig, val)
    end
  end
  if #rows == 0 then
    rows = refreshing and "Syncing AI agent usage…" or "No active agents detected"
  end
  local tipKey = type(rows) == "string" and rows or table.concat(sig, "|")
  if tipKey ~= lastTipKey then
    lastTipKey = tipKey
    barWidget.setTooltip(rows)
  end
end

local function loadFiles()
  local list, byId, peak = {}, {}, -1
  local oldest = 0
  for _, fname in ipairs(noctalia.listDir(usageDir) or {}) do
    if string.sub(fname, -5) == ".json" and string.sub(fname, 1, 1) ~= "_" and string.sub(fname, 1, 1) ~= "." then
      local raw = noctalia.readFile(usageDir .. "/" .. fname)
      local rec = raw and raw ~= "" and noctalia.json.decode(raw) or nil
      if type(rec) == "table" then
        local id = tostring(rec.id or "")
        local hasLimits = type(rec.limits) == "table" and #rec.limits > 0
        if not SKIP_IDS[id] and (rec.ready == true or hasLimits) then
          local upd = parseIso(rec.updatedAt) or 0
          if oldest == 0 or (upd > 0 and upd < oldest) then
            oldest = upd
          end
          local compact = buildCompactAgent(rec, upd)
          if compact.peak > peak then peak = compact.peak end
          byId[id] = compact
          table.insert(list, compact)
        end
      end
    end
  end
  table.sort(list, function(a, b)
    local oa, ob = ORDER[a.id] or 99, ORDER[b.id] or 99
    return oa ~= ob and oa < ob or a.name < b.name
  end)
  cached = { agents = list, byId = byId, peak = peak, oldest = oldest }
  if byId["agy"] and (byId["agy"].updatedAt or 0) > lastAgySync then
    lastAgySync = byId["agy"].updatedAt
  end
  publishAndDraw()
end

local function agentNeedsSync(agentId, now, maxAge)
  local rec = cached.byId[agentId]
  if not rec or (rec.updatedAt or 0) == 0 then
    return true
  end
  if (now - rec.updatedAt) >= maxAge then
    return true
  end
  for _, l in ipairs(rec.limits or {}) do
    if isExpired(l.resetEpoch, now) then
      return true
    end
  end
  return false
end

local function sync(opts)
  if pendingJobs > 0 then return end
  if #collectors == 0 then
    loadFiles()
    return
  end

  opts = opts or {}
  local force = opts.force == true
  local onlyAgent = opts.onlyAgent
  local onlyStale = opts.onlyStale == true
  local now = os.time()

  if onlyAgent == "agy" and not force then
    if (now - lastAgySync) < AGY_HOOK_COOLDOWN then
      return
    end
  end

  local targets = {}
  for _, item in ipairs(collectors) do
    if onlyAgent then
      if item.agent == onlyAgent then
        table.insert(targets, item)
      end
    elseif onlyStale and not force then
      if agentNeedsSync(item.agent, now, STALE_SECONDS) then
        table.insert(targets, item)
      end
    else
      table.insert(targets, item)
    end
  end

  if #targets == 0 then
    publishAndDraw()
    return
  end

  noctalia.mkdirAll(usageDir)
  for _, item in ipairs(targets) do
    if item.agent == "agy" then
      lastAgySync = now
    end
  end
  pendingJobs = #targets
  publishAndDraw()

  for _, item in ipairs(targets) do
    local argv = { "env", "AGENTS_PLUGIN_DIR=" .. pluginDir, "NOCTALIA_AGY_PROBE=1", item.path }
    if force then
      table.insert(argv, "--force")
    else
      table.insert(argv, "--limits-only")
    end

    local ok = noctalia.runAsync(argv, function(res)
      local updated = false
      if res and res.exitCode == 0 and type(res.stdout) == "string" and res.stdout ~= "" then
        local decoded = noctalia.json.decode(res.stdout)
        if type(decoded) == "table" then
          noctalia.writeFile(usageDir .. "/" .. item.agent .. ".json", res.stdout)
          updated = true
        end
      elseif res and res.stderr and res.stderr ~= "" then
        noctalia.log("collector " .. item.agent .. ": " .. res.stderr)
      end
      pendingJobs = math.max(0, pendingJobs - 1)
      if updated or pendingJobs == 0 then
        loadFiles()
      end
    end, 60000)

    if not ok then
      pendingJobs = math.max(0, pendingJobs - 1)
    end
  end

  if pendingJobs == 0 then
    loadFiles()
  end
end

noctalia.state.watch("refreshRequest", function(req)
  if type(req) == "table" then
    local rev = tonumber(req.rev) or 0
    if rev > lastRefreshRev then
      lastRefreshRev = rev
      if req.force == true or req.mode == "force" then
        sync({ force = true })
      elseif req.mode == "limits" then
        sync({ force = false, onlyStale = false })
      else
        sync({ force = false, onlyStale = true })
      end
    end
  end
end)

function onClick()
  noctalia.togglePanel("local/agents:panel")
end

function onRightClick()
  sync({ force = true })
end

function onIpc(ev)
  if ev == "refresh" then
    sync({ force = true })
  elseif ev == "sync-agy" then
    sync({ force = false, onlyAgent = "agy" })
  elseif ev == "reload" then
    loadFiles()
  end
end

-- Event-driven only: load cached JSON on startup with zero background timers.
loadFiles()
