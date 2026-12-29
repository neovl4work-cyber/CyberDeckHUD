-- CyberDeck HUD v3.1 - controller (ASCII only)
-- No HWiNFO: Rainmeter built-in measures, UsageMonitor, PingPlugin, nvidia-smi, Intel Arc IGCL helper.
-- Tiles are highlighted (fill + border) by their load zone.
-- v2.4: 500 ms tick, async results applied immediately on FinishAction (Kick),
--       redraw only when something changed, ActionTimer pulse on zone change.
-- v3.1: Intel Arc telemetry (arcgpu.exe), stable WDDM GPU load, 1..6 dynamic CORES bars,
--       fast topproc.exe per group + prefetch/10s cache for instant hover tooltip.
-- v3.2: anti-flicker tile zones: EMA-smoothed values + hysteresis (deadband) + short dwell;
--       tile text still shows raw readings.

local DEG = string.char(176)
-- Dark graphite default palette; overridden in Initialize from skin variables (cyberpunk theme).
local DEFAULT_ZCOL = {
  {138,180,248},  -- 1 soft blue
  {111,199,193},  -- 2 soft teal
  {143,209,139},  -- 3 soft green
  {229,181,103},  -- 4 soft amber
  {224,123,123},  -- 5 soft red
}
local DEFAULT_COL = {"138,180,248", "111,199,193", "143,209,139", "229,181,103", "224,123,123"}
local DEFAULT_PAL = {
  base = {47,50,56},
  neutralFill = "43,46,51,238",
  neutralStroke = "60,64,71,255",
  neutralBar = "112,118,128",
  track = "62,66,74",
  driveTrack = "62,66,74",
  value = "230,232,236",
  alarmValue = "240,168,168",
  inactiveValue = "140,146,156",
  subActive = "176,182,191",
  subInactive = "126,132,142",
  alarmZone = 5,
  mix = 0,
  alarmMix = 0,
  flat = false,
}
local ZCOL = {}
local COL = {}
local PAL = {}
local function resetPalette()
  for i = 1, 5 do
    ZCOL[i] = { DEFAULT_ZCOL[i][1], DEFAULT_ZCOL[i][2], DEFAULT_ZCOL[i][3] }
    COL[i] = DEFAULT_COL[i]
  end
  for k, v in pairs(DEFAULT_PAL) do
    if type(v) == "table" then PAL[k] = { v[1], v[2], v[3] } else PAL[k] = v end
  end
end
resetPalette()
local T_LOAD = {20,45,70,90}
local T_TEMP = {40,60,75,90}
local T_PING = {20,50,100,150}
local T_CALM = {20,45}
-- Anti-flicker for tile zones: EMA smoothing + hysteresis (deadband) + short dwell.
local HYST_LOAD = 2.5        -- percent points around 20/45/70/90
local HYST_TEMP = 2.0        -- degrees C around 40/60/75/90
local HYST_PING = 6          -- ms around 20/50/100/150
local HYST_CALM = 2.5        -- percent points around 20/45 (clocks)
local ZONE_ALPHA = 0.4       -- EMA weight of a new sample (1 = no smoothing)
local ZONE_DWELL = 2         -- ticks (500 ms each) a new zone must hold before the color switches
local MAX_CORES = 6
local CORE_GAP = 3
local FALLBACK_START_TICK = 3  -- let nvidia-smi answer before launching WDDM/Arc helpers

-- geometry (must match CyberDeck.ini): square tiles 72x72, panel 320x462
local TW, TH = 72, 72
local BARW = 56

local LETTERS = {"C","D","E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z"}
local MAXSLOTS = 8
local SLOT_X0, SLOT_W, SLOT_GAP = 17, 286, 4

-- tile grid geometry (must match CyberDeck.ini) for the zone-change pulse and hover hotspots
local COLS = {10, 86, 162, 238}
local ROWS = {36, 112, 188, 264}
local TILE_POS = {
  CPU = {1, 1}, FRQ = {2, 1}, CORES = {3, 1}, IO = {4, 1},
  GPU = {1, 2}, GTMP = {2, 2}, GCLK = {3, 2}, GMEM = {4, 2},
  FAN = {1, 3}, PWR = {2, 3}, RAM = {3, 3}, SWAP = {4, 3},
  NDOWN = {1, 4}, NUP = {2, 4}, PING = {3, 4}, UP = {4, 4},
}

local CFG = {}
local oc = {}
local tick = 0
local dirty = false
local lastZone = {}
local lastVal = {}
local zoneState = {}
local pendingPulse = nil
local lastPulseTick = -100
local smi = nil
local lastRaw = nil
local pwrAvg = nil
local lastPwrRaw = nil
-- Windows GPU counters fallback (Intel/AMD iGPU when nvidia-smi is absent)
local winGpu = nil
local winNaCount = 0
-- Intel Arc telemetry (IGCL helper arcgpu.exe) when nvidia-smi is absent
local arc = nil
local lastArcRaw = nil
-- all timers are in 500 ms ticks (Update=500)
local smiNextTick, smiEveryTicks, smiTries = 1, 6, 0      -- nvidia-smi query: 3 s
local pwrNextTick, pwrEveryTicks, pwrTries = 1, 16, 0     -- GPU power: 8 s
local winNextTick, winEveryTicks, winTries = 1, 20, 0     -- WDDM fallback: 10 s
local arcNextTick, arcEveryTicks, arcTries = 1, 6, 0      -- Intel Arc IGCL telemetry: 3 s
local histNextTick = 1                                     -- history sample: 2 s

local HIST_N = 14
local HIST_H = 16
-- hover tooltip: top process per resource (topproc.exe; topproc.ps1 is fallback)
local HOVER_META = {
  CPU  = { tag = "TOP CPU" },
  GPU  = { tag = "TOP GPU LOAD" },
  GMEM = { tag = "TOP GPU VRAM" },
  RAM  = { tag = "TOP RAM" },
  IO   = { tag = "TOP DISK IO" },
  NET  = { tag = "TOP NET / TCP CONN" },
}
-- tile -> resource metric: adjacent tiles reuse the same top process
local TILE_TOP = {
  CPU = "CPU", FRQ = "CPU", CORES = "CPU",
  GPU = "GPU", GTMP = "GPU", GCLK = "GPU", FAN = "GPU", PWR = "GPU",
  GMEM = "GMEM",
  RAM = "RAM", SWAP = "RAM",
  IO = "IO",
  NDOWN = "NET", NUP = "NET", PING = "NET",
}
local TOP_GROUPS = { "cpu", "gpu", "net" }
local TOP_GROUP = { CPU = "cpu", GPU = "gpu", GMEM = "gpu", RAM = "cpu", IO = "cpu", NET = "net" }
local TOP_MEASURE = { cpu = "mTopProcCPU", gpu = "mTopProcGPU", net = "mTopProcNET" }
local TOP_GROUP_METRICS = { cpu = {"CPU", "RAM", "IO"}, gpu = {"GPU", "GMEM"}, net = {"NET"} }
local hoverId = nil
local topData = {}
local topFetched = { cpu = -1000, gpu = -1000, net = -1000 }
local topPrefetchPending = true
local topRaw = nil
local topBusy = {}
local topDone = {}
local topStart = {}
local topFetchedTick = -1000
local lastWinRaw = nil
local fxNoiseFlip = false
local fxNextGlitchTick = 8
local HIST_ORDER = {"CPU", "GPU", "RAM", "NET"}
local hist = {
  CPU = { buf = {}, meter = "hsCPU", val = "hvCPU" },
  GPU = { buf = {}, meter = "hsGPU", val = "hvGPU" },
  RAM = { buf = {}, meter = "hsRAM", val = "hvRAM" },
  NET = { buf = {}, meter = "hsNET", val = "hvNET" },
}

local function trim(s)
  if s == nil then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clamp(x, a, b)
  if x < a then return a elseif x > b then return b end
  return x
end

local function f0(v) return string.format("%d", math.floor(v + 0.5)) end
local function pad2(n) return string.format("%02d", n) end

local function zoneOf(v, thr)
  local n = 1
  for i, t in ipairs(thr) do
    if v >= t then n = i + 1 end
  end
  return n
end

-- Calm zones for "more is better" metrics (clocks): blue -> cyan -> green, never alarm colors.
local function zoneCalm(pct)
  return zoneOf(pct, T_CALM)
end

-- Zone with hysteresis: keep the current zone while the smoothed value stays within
-- +/-hyst of its bounds, so a reading jittering around a threshold does not recolor the tile.
local function zoneWithHyst(cur, v, thr, hyst)
  local n = #thr + 1
  if cur == nil or cur < 1 or cur > n then return zoneOf(v, thr) end
  if cur < n and v >= thr[cur] + hyst then return zoneOf(v, thr) end
  if cur > 1 and v <= thr[cur - 1] - hyst then return zoneOf(v, thr) end
  return cur
end

-- Stable tile zone: EMA-smoothed value + hysteresis + short dwell (ZONE_DWELL ticks).
-- The first sample after a reset (n/a, ping OFF, Initialize) snaps to the real zone.
local function stableZone(id, v, thr, hyst)
  local st = zoneState[id]
  if st == nil then
    st = { ema = v, zone = zoneOf(v, thr), target = nil, since = 0 }
    zoneState[id] = st
    return st.zone
  end
  st.ema = st.ema + ZONE_ALPHA * (v - st.ema)
  local target = zoneWithHyst(st.zone, st.ema, thr, hyst)
  if target == st.zone then
    st.target = nil
  elseif target ~= st.target then
    st.target = target
    st.since = tick
  elseif tick - st.since >= ZONE_DWELL - 1 then
    st.zone = target
    st.target = nil
  end
  return st.zone
end

local function setOpt(meter, opt, val)
  local k = meter .. "." .. opt
  if oc[k] == val then return end
  oc[k] = val
  dirty = true
  SKIN:Bang("!SetOption", meter, opt, val)
end

-- Remember each tile's zone. A pulse is scheduled only for an UPWARD zone move
-- of an active tile (n/a -> data, drops and recoveries never flash the tile).
-- Note: raw v > prevV is NOT required here: with EMA + hysteresis + dwell the zone
-- is committed 1-2 ticks after the rise, when the raw reading may already be flat.
local function checkZone(id, z, v)
  local prevZ = lastZone[id]
  lastZone[id] = z
  lastVal[id] = v
  if CFG.ZonePulse == 0 then return end
  if prevZ ~= nil and prevZ > 0 and z > prevZ and pendingPulse == nil then
    pendingPulse = { id = id, zone = z }
  end
end

-- Flashes the tile that just changed its zone (at most once per second).
local function applyPulse()
  if pendingPulse == nil then return end
  if tick - lastPulseTick < 2 then return end  -- keep pendingPulse until next tick
  local id, z = pendingPulse.id, pendingPulse.zone
  local p = TILE_POS[id]
  pendingPulse = nil
  if not p then return end
  lastPulseTick = tick
  SKIN:Bang("!SetVariable", "PulseX", tostring(COLS[p[1]]))
  SKIN:Bang("!SetVariable", "PulseY", tostring(ROWS[p[2]]))
  SKIN:Bang("!SetVariable", "PulseCol", COL[z])
  SKIN:Bang("!CommandMeasure", "mPulseAnim", "Execute 1")
end

-- Cyberpunk FX: random noise frames (not sine), subtle panel alpha noise, occasional VHS glitch bars.
local function updateFx()
  if not PAL.fx then return end
  fxNoiseFlip = not fxNoiseFlip
  setOpt("fxNoiseA", "Hidden", fxNoiseFlip and "1" or "0")
  setOpt("fxNoiseB", "Hidden", fxNoiseFlip and "0" or "1")
  setOpt("fxNoiseA", "ImageTint", "255,255,255," .. math.random(150, 245))
  setOpt("fxNoiseB", "ImageTint", "255,255,255," .. math.random(150, 245))
  SKIN:Bang("!SetVariable", "PanelFill", "0,0,0," .. (235 + math.random(0, 6)))
  if tick >= fxNextGlitchTick then
    local cols = { "44,201,255", "255,46,166", "255,255,255" }
    -- Randomized burst: 3..6 bars, optional wide tear line and bright white scan tear.
    local n = math.random(3, 6)
    local wide = math.random(1, 100) <= 65
    local white = math.random(1, 100) <= 60
    for i = 1, 6 do
      local key = (i == 1) and "Shape" or ("Shape" .. i)
      local shape
      if i > n then
        shape = "Rectangle 0,0,0,0,0 | StrokeWidth 0"
      elseif i == 1 and white then
        local w = math.random(120, 296)
        local h = math.random(1, 3)
        local x = math.random(4, 316 - w)
        local y = math.random(14, 448 - h)
        shape = "Rectangle " .. x .. "," .. y .. "," .. w .. "," .. h .. ",0 | Fill Color 255,255,255," .. math.random(90, 180) .. " | StrokeWidth 0"
      elseif i == 2 and wide then
        local w = math.random(280, 310)
        local x = math.random(2, 320 - w)
        local y = math.random(14, 446)
        local c = cols[math.random(1, 3)]
        shape = "Rectangle " .. x .. "," .. y .. "," .. w .. ",2,0 | Fill Color " .. c .. "," .. math.random(80, 150) .. " | StrokeWidth 0"
      else
        local w = math.random(24, 296)
        local h = math.random(1, 5)
        local x = math.random(4, 316 - w)
        local y = math.random(14, 448 - h)
        local c = cols[math.random(1, 3)]
        shape = "Rectangle " .. x .. "," .. y .. "," .. w .. "," .. h .. ",0 | Fill Color " .. c .. "," .. math.random(70, 185) .. " | StrokeWidth 0"
      end
      setOpt("fxGlitch", key, shape)
    end
    -- ActionTimer hides fxGlitch directly, bypassing setOpt's cache: clear the cached Hidden
    -- value so every new glitch actually re-shows the meter.
    oc["fxGlitch.Hidden"] = nil
    setOpt("fxGlitch", "Hidden", "0")
    SKIN:Bang("!CommandMeasure", "mFxAnim", "Execute " .. math.random(1, 4))
    fxNextGlitchTick = tick + math.random(3, 18)  -- scattered next burst in ~1.5..9 s
  end
end

local function num(name)
  local m = SKIN:GetMeasure(name)
  if not m then return nil end
  local v = m:GetValue()
  if type(v) ~= "number" then v = tonumber(v) end
  return v
end

local function getVar(name, default)
  local v = SKIN:GetVariable(name)
  if v == nil then return default end
  -- strip inline comments and surrounding spaces (defensive: comments belong on their own lines)
  v = v:gsub(";.*$", "")
  v = trim(v)
  if v == "" then return default end
  return v
end

local function getNumVar(name, default)
  local n = tonumber(getVar(name, tostring(default)))
  if n == nil then return default end
  return n
end

-- Mix zone color into the dark tile base for a tinted "glass" fill.
local function tint(n, t)
  local c = ZCOL[n] or ZCOL[1]
  local r = math.floor(PAL.base[1] * (1 - t) + c[1] * t + 0.5)
  local g = math.floor(PAL.base[2] * (1 - t) + c[2] * t + 0.5)
  local b = math.floor(PAL.base[3] * (1 - t) + c[3] * t + 0.5)
  return r .. "," .. g .. "," .. b .. ",236"
end

-- ---------------------------------------------------------------------------
-- Tile helpers
-- ---------------------------------------------------------------------------

-- Active tile fill: plain white in the flat light default theme, tinted base otherwise.
local function activeFill()
  if PAL.flat then
    return PAL.base[1] .. "," .. PAL.base[2] .. "," .. PAL.base[3] .. ",236"
  end
  return nil
end

-- Default theme uses rounded cards (radius 8); default old uses v3.0 radius 4; cyberpunk uses a chamfered Path shape.
local function tileShape(fill, stroke)
  if PAL.fx then
    return "Path TilePath | Fill Color " .. fill .. " | StrokeWidth 1 | Stroke Color " .. stroke
  end
  if PAL.old then
    return "Rectangle 0,0," .. TW .. "," .. TH .. ",4 | Fill Color " .. fill ..
      " | StrokeWidth 1 | Stroke Color " .. stroke
  end
  return "Rectangle 0,0," .. TW .. "," .. TH .. ",8 | Fill Color " .. fill ..
    " | StrokeWidth 1 | Stroke Color " .. stroke
end

local function setTile(id, text, sub, pct, zone, raw, thr, hyst)
  text = text or ""
  sub = sub or ""
  setOpt("v" .. id, "Text", text)
  setOpt("s" .. id, "Text", sub)

  local active = zone ~= nil and zone > 0
  -- Anti-flicker: the tile color follows the smoothed/hysteresis zone; the text stays raw.
  if active and raw ~= nil and thr ~= nil then
    zone = stableZone(id, raw, thr, hyst or 0)
  else
    zoneState[id] = nil
  end
  checkZone(id, active and zone or 0, pct or 0)
  local col, fill, stroke, w
  local alarm = active and zone >= PAL.alarmZone
  if active then
    col = COL[zone]
    if PAL.flat then
      -- simple neutral card: zone color only in the bottom bar / alarm value
      fill = activeFill()
      stroke = PAL.neutralStroke
    else
      -- slightly stronger tint/border for alarm zones, regular for normal zones
      fill = tint(zone, alarm and PAL.alarmMix or PAL.mix)
      stroke = col .. (alarm and ",255" or ",200")
    end
    w = math.floor(BARW * clamp(pct or 0, 0, 100) / 100 + 0.5)
    if w < 0 then w = 0 end
  else
    col = PAL.neutralBar
    fill = PAL.neutralFill
    stroke = PAL.neutralStroke
    w = 0
  end

  setOpt("b" .. id, "Shape", tileShape(fill, stroke))
  setOpt("f" .. id, "Shape", "Rectangle 0,0," .. w .. ",2,1 | Fill Color " .. col .. " | StrokeWidth 0")

  local vcol = PAL.value
  if not active then
    vcol = PAL.inactiveValue
  elseif alarm then
    vcol = PAL.alarmValue
  end
  setOpt("v" .. id, "FontColor", vcol)
  setOpt("s" .. id, "FontColor", active and PAL.subActive or PAL.subInactive)
end

local function updateCores()
  local avg = clamp(num("mCPU") or 0, 0, 100)
  local za = stableZone("CORES", avg, T_LOAD, HYST_LOAD)
  local alarm = za >= PAL.alarmZone
  checkZone("CORES", za, avg)
  if PAL.flat then
    setOpt("bCORES", "Shape", tileShape(activeFill(), PAL.neutralStroke))
  else
    setOpt("bCORES", "Shape", tileShape(tint(za, alarm and PAL.alarmMix or PAL.mix), COL[za] .. (alarm and ",255" or ",200")))
  end
  setOpt("vCORES", "FontColor", PAL.value)

  local n = CFG.CoreN or 4
  local p = TILE_POS.CORES
  local tx, ty = COLS[p[1]], ROWS[p[2]]
  local bw = math.floor((TW - 8 - (n - 1) * CORE_GAP) / n)  -- 64 px inner width
  if bw > 12 then bw = 12 end
  if bw < 4 then bw = 4 end
  local total = n * bw + (n - 1) * CORE_GAP
  local x0 = math.floor((TW - total) / 2)
  local fs = 5.5
  if n == 5 then fs = 5.0 elseif n >= 6 then fs = 4.5 end

  -- Track shapes live on one meter; unused ShapeN slots are collapsed to zero size.
  for k = 1, MAX_CORES do
    local key = (k == 1) and "Shape" or ("Shape" .. k)
    if k <= n then
      local rx = x0 + (k - 1) * (bw + CORE_GAP)
      setOpt("cTrk", key, "Rectangle " .. rx .. ",0," .. bw .. ",28,1 | Fill Color " .. PAL.track .. " | StrokeWidth 0")
    else
      setOpt("cTrk", key, "Rectangle 0,0,0,0,0 | StrokeWidth 0")
    end
  end

  for i = 0, MAX_CORES - 1 do
    local fil, val = "cFil" .. i, "cVal" .. i
    if i < n then
      local bx = tx + x0 + i * (bw + CORE_GAP)
      local v = clamp(num("mCPU" .. i) or 0, 0, 100)
      local z = stableZone("CORE" .. i, v, T_LOAD, HYST_LOAD)
      local h = math.floor(28 * v / 100 + 0.5)
      if h < 1 then h = 1 end
      setOpt(fil, "Hidden", "0")
      setOpt(fil, "X", tostring(bx))
      setOpt(fil, "Shape",
        "Rectangle 0," .. (28 - h) .. "," .. bw .. "," .. h .. ",1 | Fill Color " .. COL[z] .. " | StrokeWidth 0")
      setOpt(val, "Hidden", "0")
      setOpt(val, "X", tostring(bx + math.floor(bw / 2)))
      setOpt(val, "FontSize", tostring(fs))
      setOpt(val, "Text", f0(v))
      setOpt(val, "FontColor", COL[z])
    else
      zoneState["CORE" .. i] = nil
      setOpt(fil, "Hidden", "1")
      setOpt(val, "Hidden", "1")
    end
  end
end

-- ---------------------------------------------------------------------------
-- nvidia-smi (RunCommand) parsing
-- ---------------------------------------------------------------------------

local function parseSmi(raw)
  if raw == nil then return nil end
  raw = raw:gsub("[\r\n]+", " ")
  if trim(raw) == "" then return nil end
  local f = {}
  for part in (raw .. ","):gmatch("(.-),") do
    f[#f + 1] = trim(part)
  end
  if #f < 10 then return nil end
  local function n(s)
    if s == nil or s == "" or s:sub(1, 1) == "[" then return nil end
    return tonumber(s)
  end
  local name = f[1]:gsub("^NVIDIA%s+", ""):gsub("^GeForce%s+", "")
  return {
    name = name,
    temp = n(f[2]),
    util = n(f[3]),
    memUsed = n(f[4]),
    memTotal = n(f[5]),
    clkCur = n(f[6]),
    clkMax = n(f[7]),
    pwr = n(f[8]),
    pwrLimit = n(f[9]),
    fan = n(f[10]),
  }
end

-- Schedules nvidia-smi runs (async RunCommand) and parses whatever output has arrived.
-- noSched == true is used by Kick() when a process just finished: parse/redraw now,
-- but do not start new processes or advance timers.
local function pollSmi(noSched)
  local ms = SKIN:GetMeasure("mSmi")
  if not ms then return end
  if not noSched and tick >= smiNextTick then
    smiNextTick = tick + smiEveryTicks
    smiTries = smiTries + 1
    SKIN:Bang("!CommandMeasure", "mSmi", "Run")
  end
  local raw = ms:GetStringValue() or ""
  if raw ~= lastRaw then
    lastRaw = raw
    if raw ~= "" then
      local p = parseSmi(raw)
      if p then
        smi = p
        smiEveryTicks = 6
      else
        smi = nil
      end
    end
  end
  if smi == nil and smiTries >= 4 then
    smiEveryTicks = 120
  end
end

-- GPU power: query API gives [N/A] on some cards (GTX 1050 Ti), but the detailed
-- "-q -d POWER" output has "Power Samples ... Avg : 39.99 W". Runs every 8 s.
local function parsePwrAvg(raw)
  if raw == nil or raw == "" then return nil end
  local v = raw:match("Power Samples.-Avg%s*:%s*([%d%.]+)")
  return tonumber(v)
end

local function pollSmiPwr(noSched)
  local ms = SKIN:GetMeasure("mSmiPwr")
  if not ms then return end
  if smi == nil then return end
  if not noSched and tick >= pwrNextTick then
    pwrNextTick = tick + pwrEveryTicks
    pwrTries = pwrTries + 1
    SKIN:Bang("!CommandMeasure", "mSmiPwr", "Run")
  end
  local raw = ms:GetStringValue() or ""
  if raw ~= lastPwrRaw then
    lastPwrRaw = raw
    if raw ~= "" then
      local v = parsePwrAvg(raw)
      if v then
        pwrAvg = v
        pwrEveryTicks = 16
      else
        pwrAvg = nil
      end
    end
  end
  if pwrAvg == nil and pwrTries >= 3 then
    pwrEveryTicks = 120
  end
end

-- Windows GPU counters fallback for Intel/AMD iGPU (used only when nvidia-smi gave nothing).
-- mGpuWin runs @Resources\gpuwin.ps1, which sums GPU Engine utilization per engine type
-- and returns the maximum (the same idea as Task Manager's GPU utilization).
local function pollWinGpu(noSched)
  local ms = SKIN:GetMeasure("mGpuWin")
  if not ms then return end
  if smi ~= nil then return end
  -- Give nvidia-smi a moment to answer first: do not launch PowerShell fallback on NVIDIA GPUs.
  if not noSched and tick >= FALLBACK_START_TICK and tick >= winNextTick then
    winNextTick = tick + winEveryTicks
    winTries = winTries + 1
    SKIN:Bang("!CommandMeasure", "mGpuWin", "Run")
  end
  local raw = ms:GetStringValue() or ""
  if raw ~= lastWinRaw then
    lastWinRaw = raw
    local s = trim(raw)
    if s ~= "" then
      local v = tonumber((s:gsub(",", ".")))
      if v ~= nil then
        winGpu = clamp(v, 0, 100)
        winNaCount = 0
        winEveryTicks = 20
        winTries = 0
      elseif s:upper() == "NA" then
        -- gpuwin.ps1 retries 3 times per run; repeated NA means the counter set is unavailable.
        -- Count consecutive samples even when the output text stays "NA", then slow down.
        winNaCount = winNaCount + 1
        if winNaCount >= 3 then
          winGpu = nil
          winEveryTicks = 120
          winNextTick = tick + winEveryTicks
        else
          lastWinRaw = nil
        end
      end
    end
  end
  if winGpu == nil and winTries >= 3 then
    winEveryTicks = 120
  end
end

-- Intel Arc telemetry (IGCL helper @Resources\arcgpu.exe):
-- temp|clkCur|clkMax|pwr|pwrLimit|fanPct|fanRpm|vramMB|name
local function parseArc(raw)
  if raw == nil then return nil end
  raw = raw:gsub("[\r\n]+", "")
  if trim(raw) == "" then return nil end
  local f = {}
  for part in (raw .. "|"):gmatch("(.-)|") do f[#f + 1] = trim(part) end
  if #f < 7 then return nil end
  local function n(s)
    if s == nil or s == "" then return nil end
    return tonumber((s:gsub(",", ".")))
  end
  local name = f[9] or ""
  if #f > 9 then
    for i = 10, #f do name = name .. "|" .. f[i] end
  end
  local t = {
    temp = n(f[1]), clkCur = n(f[2]), clkMax = n(f[3]),
    pwr = n(f[4]), pwrLimit = n(f[5]), fan = n(f[6]), fanRpm = n(f[7]),
    vramMB = n(f[8]), name = trim(name),
  }
  if t.temp == nil and t.clkCur == nil and t.pwr == nil then return nil end
  return t
end

local function pollArc(noSched)
  local ms = SKIN:GetMeasure("mArcGpu")
  if not ms then return end
  if smi ~= nil then return end
  if not noSched and tick >= FALLBACK_START_TICK and tick >= arcNextTick then
    arcNextTick = tick + arcEveryTicks
    arcTries = arcTries + 1
    SKIN:Bang("!CommandMeasure", "mArcGpu", "Run")
  end
  local raw = ms:GetStringValue() or ""
  if raw ~= lastArcRaw then
    lastArcRaw = raw
    local prevPeak = (arc ~= nil and arc.peakClk) or 0
    local parsed = parseArc(raw)
    if parsed ~= nil then parsed.peakClk = prevPeak end
    arc = parsed
    if arc ~= nil then
      arcTries = 0
      arcEveryTicks = 6
    end
  end
  if arc == nil and arcTries >= 3 then
    arcEveryTicks = 60
  end
end

-- Short adapter label: override (arcgpu.exe) or registry DriverDesc (...\0000\DriverDesc).
local function gpuNameLabel(override)
  local s = ""
  if override ~= nil and trim(override) ~= "" then
    s = trim(override)
  else
    local m = SKIN:GetMeasure("mGpuName")
    if m then s = trim(m:GetStringValue() or "") end
  end
  s = s:gsub("%(R%)", ""):gsub("%(TM%)", ""):gsub("%s+", " ")
  s = trim(s)
  s = s:gsub("^Intel%s+", "Intel "):gsub("%s+Graphics$", "")
  s = trim(s)
  if s == "" then return "WINDOWS GPU" end
  if s:match("Intel") or s:match("Arc") then
    local model = s:gsub("^Intel%s*", "")
    model = model:gsub("^Arc%s*", "Arc "):gsub("^UHD%s+Graphics%s*", "UHD "):gsub("^HD%s+Graphics%s*", "HD "):gsub("^Graphics%s*", "")
    model = trim(model)
    if model == "" or model == "Graphics" then return "INTEL IGPU" end
    local lbl = "INTEL " .. model
    if #lbl > 18 then lbl = lbl:sub(1, 18) end
    return lbl:upper()
  end
  if s:match("AMD") or s:match("Radeon") then return "AMD GPU" end
  if s:match("NVIDIA") then return "NVIDIA GPU" end
  local lbl = s:upper()
  if #lbl > 16 then lbl = lbl:sub(1, 16) end
  return lbl
end

-- ---------------------------------------------------------------------------
-- History sparklines (14 bars x 16 px, one sample per 2 s = 28 s window)
-- ---------------------------------------------------------------------------

local function fmtMbit(mb)
  if mb >= 100 then return string.format("%.0fM", mb) end
  if mb >= 10 then return string.format("%.1fM", mb) end
  if mb >= 1 then return string.format("%.2fM", mb) end
  return string.format("%.0fK", mb * 1000)
end

local function pushHist(name, v)
  local b = hist[name].buf
  b[#b + 1] = v
  while #b > HIST_N do table.remove(b, 1) end
end

local function netHistMax()
  local m = 10
  for _, v in ipairs(hist.NET.buf) do
    if v > m then m = v end
  end
  return m
end

local function redrawHist()
  local netMax = netHistMax()
  for _, name in ipairs(HIST_ORDER) do
    local h = hist[name]
    local buf = h.buf
    local n = #buf
    for p = 1, HIST_N do
      local idx = n - (HIST_N - p)
      local v = 0
      if idx >= 1 then v = buf[idx] end
      local pct
      if name == "NET" then pct = clamp(v / netMax * 100, 0, 100)
      else pct = clamp(v, 0, 100) end
      local x = (p - 1) * 4
      local shape
      if pct <= 0 then
        shape = "Rectangle " .. x .. "," .. (HIST_H - 1) .. ",3,1,0 | Fill Color " .. PAL.track .. " | StrokeWidth 0"
      else
        local hp = math.floor(HIST_H * pct / 100 + 0.5)
        if hp < 1 then hp = 1 end
        local z = zoneOf(pct, T_LOAD)
        shape = "Rectangle " .. x .. "," .. (HIST_H - hp) .. ",3," .. hp .. ",0 | Fill Color " .. COL[z] .. " | StrokeWidth 0"
      end
      setOpt(h.meter, "Shape" .. p, shape)
    end
  end
end

-- ---------------------------------------------------------------------------
-- Drives strip
-- ---------------------------------------------------------------------------

local function updateDrives()
  local list = {}
  local totalFree = 0
  for _, L in ipairs(LETTERS) do
    local total = num("mDrv" .. L .. "Total") or 0
    if total > 0 then
      local free = clamp(num("mDrv" .. L .. "Free") or 0, 0, total)
      local used = total - free
      local pct = used / total * 100
      local freeG = free / 1073741824
      totalFree = totalFree + freeG
      list[#list + 1] = { L = L, pct = pct, freeG = freeG, zone = zoneOf(pct, T_LOAD) }
    end
  end
  local n = #list
  if n > MAXSLOTS then n = MAXSLOTS end
  local sw = 56
  if n > 0 then
    sw = math.floor((SLOT_W - (n - 1) * SLOT_GAP) / n)
    if sw > 56 then sw = 56 end
  end
  local used = 0
  if n > 0 then used = n * sw + (n - 1) * SLOT_GAP end
  local x0 = SLOT_X0 + math.floor((SLOT_W - used) / 2)
  for i = 1, MAXSLOTS do
    local ltr, pct, free, trk, fil = "dLtr" .. i, "dPct" .. i, "dFree" .. i, "dTrk" .. i, "dFil" .. i
    if i <= n then
      local d = list[i]
      local sx = x0 + (i - 1) * (sw + SLOT_GAP)
      setOpt(ltr, "Hidden", "0"); setOpt(pct, "Hidden", "0"); setOpt(free, "Hidden", "0")
      setOpt(trk, "Hidden", "0"); setOpt(fil, "Hidden", "0")
      setOpt(ltr, "X", tostring(sx + 1))
      setOpt(ltr, "Text", d.L)
      setOpt(pct, "X", tostring(sx + sw))
      setOpt(pct, "Text", f0(d.pct) .. "%")
      setOpt(pct, "FontColor", COL[d.zone])
      setOpt(free, "X", tostring(sx + 1))
      if d.freeG >= 1000 then
        setOpt(free, "Text", string.format("%.2fT", d.freeG / 1024))
      else
        setOpt(free, "Text", string.format("%.1fG", d.freeG))
      end
      local bw = sw - 2
      if bw < 2 then bw = 2 end
      setOpt(trk, "X", tostring(sx + 1))
      setOpt(trk, "Shape", "Rectangle 0,0," .. bw .. ",2,1 | Fill Color " .. PAL.driveTrack .. " | StrokeWidth 0")
      local fw = math.floor(bw * clamp(d.pct, 0, 100) / 100 + 0.5)
      if fw < 1 then fw = 1 end
      setOpt(fil, "X", tostring(sx + 1))
      setOpt(fil, "Shape", "Rectangle 0,0," .. fw .. ",2,1 | Fill Color " .. COL[d.zone] .. " | StrokeWidth 0")
    else
      setOpt(ltr, "Hidden", "1"); setOpt(pct, "Hidden", "1"); setOpt(free, "Hidden", "1")
      setOpt(trk, "Hidden", "1"); setOpt(fil, "Hidden", "1")
    end
  end
  setOpt("dInfo", "Text", string.format("FREE %.1fG", totalFree))
end

local function fmtMBs(b)
  b = b or 0
  if b < 0 then b = 0 end
  if b >= 1073741824 then return string.format("%.1fG", b / 1073741824) end
  if b >= 1048576 then return string.format("%.1fM", b / 1048576) end
  if b >= 1024 then return string.format("%.0fK", b / 1024) end
  return "0"
end

local function fmtRate(bytes)
  bytes = bytes or 0
  if bytes < 0 then bytes = 0 end
  local mb = bytes * 8 / 1048576
  if mb >= 100 then return string.format("%.0fM", mb) end
  if mb >= 1 then return string.format("%.1fM", mb) end
  local kb = bytes * 8 / 1024
  if kb >= 1 then return string.format("%.0fK", kb) end
  return "0"
end

-- ---------------------------------------------------------------------------
-- Hover tooltip: top process per resource (topproc.exe groups cpu/gpu/net, prefetched)
-- ---------------------------------------------------------------------------

local function flush()
  if dirty then
    SKIN:Bang("!UpdateMeter", "*")
    SKIN:Bang("!Redraw")
    dirty = false
  end
end

local function fmtBytes(b)
  b = b or 0
  if b >= 1073741824 then return string.format("%.1fG", b / 1073741824) end
  if b >= 1048576 then return string.format("%.0fM", b / 1048576) end
  if b >= 1024 then return string.format("%.0fK", b / 1024) end
  return string.format("%.0fB", b)
end

local function fmtByteRate(b)
  b = b or 0
  if b >= 1073741824 then return string.format("%.1fG/s", b / 1073741824) end
  if b >= 1048576 then return string.format("%.1fM/s", b / 1048576) end
  if b >= 1024 then return string.format("%.0fK/s", b / 1024) end
  return string.format("%.0fB/s", b)
end

local function topValueText(metric, val)
  if metric == "RAM" or metric == "GMEM" then return fmtBytes(val) end
  if metric == "IO" then return fmtByteRate(val) end
  if metric == "NET" then return f0(val) .. " conn" end
  return f0(val) .. "%"
end

local function parseTop(raw)
  local parsed = {}
  raw = (raw or ""):gsub("\r", "")
  for line in (raw .. "\n"):gmatch("(.-)\n") do
    line = trim(line)
    local m, name, val = line:match("^([A-Z]+)|([^|]*)|([^|]*)$")
    if m ~= nil and HOVER_META[m] ~= nil then
      local n = tonumber(val)
      if n ~= nil and name ~= nil and name ~= "" then
        parsed[m] = { name = name, val = n }
      end
    end
  end
  return parsed
end

-- Persistent last-good top-process cache: shown instantly after a Rainmeter/skin
-- restart while fresh values are being scanned in the background.
local TOP_CACHE_ORDER = { "CPU", "RAM", "IO", "GPU", "GMEM", "NET" }
local function topCachePath()
  local appdata = os.getenv("APPDATA")
  if appdata == nil or appdata == "" then return nil end
  return appdata .. "\\Rainmeter\\CyberDeckHUD-topcache.txt"
end

local function saveTopCache()
  local path = topCachePath()
  if path == nil then return end
  local f = io.open(path, "w")
  if f == nil then return end
  for _, m in ipairs(TOP_CACHE_ORDER) do
    local d = topData[m]
    if d ~= nil and d.name ~= nil then
      local nm = tostring(d.name):gsub("[|\r\n]", " ")
      f:write(m, "|", nm, "|", string.format("%.0f", d.val or 0), "\n")
    end
  end
  f:close()
end

local function loadTopCache()
  local path = topCachePath()
  if path == nil then return {} end
  local f = io.open(path, "r")
  if f == nil then return {} end
  local raw = f:read("*a")
  f:close()
  if raw == nil then return {} end
  return parseTop(raw)
end

local function hideHover()
  setOpt("tipBox", "Hidden", "1")
  setOpt("tipTag", "Hidden", "1")
  setOpt("tipName", "Hidden", "1")
  setOpt("tipVal", "Hidden", "1")
  flush()
end

local function refreshHover()
  if hoverId == nil then return end
  local metric = TILE_TOP[hoverId]
  if metric == nil then return end
  local meta = HOVER_META[metric]
  if meta == nil then return end
  local grp = TOP_GROUP[metric]
  local d = topData[metric]
  local name, val
  if d ~= nil then
    name = d.name
    val = topValueText(metric, d.val)
  elseif grp ~= nil and topBusy[grp] then
    name = "scanning..."
    val = "..."
  else
    name = "no data"
    val = ""
  end
  setOpt("tipTag", "Text", meta.tag)
  setOpt("tipName", "Text", name)
  setOpt("tipVal", "Text", val)
  setOpt("tipBox", "Hidden", "0")
  setOpt("tipTag", "Hidden", "0")
  setOpt("tipName", "Hidden", "0")
  setOpt("tipVal", "Hidden", "0")
  flush()
end

local function startTopGroup(group)
  if group == nil or TOP_MEASURE[group] == nil then return end
  if topBusy[group] then return end
  topBusy[group] = true
  topStart[group] = tick
  SKIN:Bang("!CommandMeasure", TOP_MEASURE[group], "Run")
end

-- Called from the invisible tile hotspots: [!CommandMeasure mScript "Hover('CPU')"]
function Hover(tile)
  if TILE_TOP[tile] == nil then return end
  hoverId = tile
  local metric = TILE_TOP[tile]
  local group = TOP_GROUP[metric]
  -- Cached result is shown immediately; a stale group refreshes in the background.
  if group ~= nil and tick - (topFetched[group] or -1000) >= 20 then
    startTopGroup(group)
  end
  refreshHover()
end

function Unhover(tile)
  if hoverId == tile then
    hoverId = nil
    hideHover()
  end
end

-- ---------------------------------------------------------------------------
-- Main
-- ---------------------------------------------------------------------------

function Initialize()
  CFG.NetMaxMbit    = getNumVar("NetMaxMbit", 1000)
  CFG.CpuBaseMHz    = getNumVar("CpuBaseMHz", 0)
  CFG.CpuBaseAuto   = (CFG.CpuBaseMHz <= 0)   -- 0 = auto from HKLM\HARDWARE\...\~MHz (mCpuBaseReg)
  if CFG.CpuBaseAuto then CFG.CpuBaseMHz = 3100 end
  CFG.CpuMaxMHz     = getNumVar("CpuMaxMHz", 3500)
  CFG.Cores         = getNumVar("Cores", 6)
  CFG.CoreN         = math.floor(CFG.Cores + 0.5)
  -- Auto-limit drawn bars to the real logical CPU count (Windows env), so Cores=6 is safe on a 4-core CPU.
  local sysCores = tonumber((os.getenv and os.getenv("NUMBER_OF_PROCESSORS")) or "")
  if sysCores and sysCores > 0 and CFG.CoreN > sysCores then CFG.CoreN = sysCores end
  if CFG.CoreN < 1 then CFG.CoreN = 1 end
  if CFG.CoreN > MAX_CORES then CFG.CoreN = MAX_CORES end
  CFG.GpuClkMax     = getNumVar("GpuClkMax", 2000)
  CFG.GpuMemTotalGB = getNumVar("GpuMemTotalGB", 4)
  CFG.PwrMax        = getNumVar("PwrMax", 75)
  CFG.GpuTempMax    = getNumVar("GpuTempMax", 100)
  CFG.FanMaxRPM     = getNumVar("FanMaxRPM", 3000)
  CFG.PingHost      = getVar("PingHost", "1.1.1.1")
  CFG.ZonePulse     = getNumVar("ZonePulse", 1)
  -- Theme palette (default / cyberpunk) comes from [Variables] of the active variant INI.
  resetPalette()
  local function parseRGB(s)
    local r, g, b = tostring(s or ""):match("(%d+)%s*,%s*(%d+)%s*,%s*(%d+)")
    if not r then return nil end
    return { tonumber(r), tonumber(g), tonumber(b) }, r .. "," .. g .. "," .. b
  end
  for i = 1, 5 do
    local c, s = parseRGB(getVar("ZoneCol" .. i, ""))
    if c then ZCOL[i] = c; COL[i] = s end
  end
  local base = parseRGB(getVar("TileBase", ""))
  if base then PAL.base = base end
  local function setPalStr(var, key)
    local v = getVar(var, "")
    if v ~= "" then PAL[key] = v end
  end
  setPalStr("TileNeutralFill", "neutralFill")
  setPalStr("TileNeutralStroke", "neutralStroke")
  setPalStr("TileNeutralBar", "neutralBar")
  setPalStr("TileTrack", "track")
  setPalStr("TileValue", "value")
  setPalStr("TileAlarmValue", "alarmValue")
  setPalStr("TileInactiveValue", "inactiveValue")
  setPalStr("TileSubActive", "subActive")
  setPalStr("TileSubInactive", "subInactive")
  setPalStr("DriveTrack", "driveTrack")
  PAL.alarmZone = math.floor(tonumber(getVar("AlarmZone", tostring(PAL.alarmZone))) or PAL.alarmZone)
  PAL.mix = tonumber(getVar("TileTintMix", tostring(PAL.mix))) or PAL.mix
  PAL.alarmMix = tonumber(getVar("TileAlarmMix", tostring(PAL.alarmMix))) or PAL.alarmMix
  PAL.fx = (getVar("UiTheme", "default") == "cyberpunk")
  PAL.old = (getVar("UiTheme", "default") == "old")
  PAL.flat = getVar("TileFlat", "0") == "1"
  if PAL.fx then math.randomseed(os.time()) end
  fxNoiseFlip = false
  fxNextGlitchTick = math.random(3, 12)
  oc = {}
  tick = 0
  dirty = false
  lastZone = {}
  lastVal = {}
  zoneState = {}
  pendingPulse = nil
  lastPulseTick = -100
  smi = nil
  lastRaw = nil
  pwrAvg = nil
  lastPwrRaw = nil
  winGpu = nil
  winNaCount = 0
  arc = nil
  lastArcRaw = nil
  smiNextTick, smiEveryTicks, smiTries = 1, 6, 0
  pwrNextTick, pwrEveryTicks, pwrTries = 1, 16, 0
  winNextTick, winEveryTicks, winTries = 1, 20, 0
  arcNextTick, arcEveryTicks, arcTries = 1, 6, 0
  histNextTick = 1
  hoverId = nil
  topData = loadTopCache()
  topRaw = nil
  topBusy = {}
  topDone = {}
  topStart = {}
  topFetched = { cpu = -1000, gpu = -1000, net = -1000 }
  topPrefetchPending = true
  topFetchedTick = -1000
  lastWinRaw = nil
  for _, name in ipairs(HIST_ORDER) do hist[name].buf = {} end
end

-- noSched == true: called from Kick() right after an async process finished.
-- Parses the fresh output and redraws immediately without touching timers.
function Update(noSched)
  noSched = noSched == true
  if not noSched then tick = tick + 1 end
  pollSmi(noSched)
  pollSmiPwr(noSched)
  pollWinGpu(noSched)
  pollArc(noSched)

  -- CPU base frequency auto-detection (CpuBaseMHz=0): read HKLM\HARDWARE\...\0\~MHz once available.
  if CFG.CpuBaseAuto then
    local b = num("mCpuBaseReg") or 0
    if b > 100 then
      CFG.CpuBaseMHz = b
      CFG.CpuBaseAuto = false
      -- Config was tuned for a slower CPU (e.g. CpuMaxMHz=3500): scale MAX up for this CPU
      -- (Arc A380 PC with 3600 MHz 6-core CPU -> ~4600 MHz); an explicit larger value is kept.
      if CFG.CpuMaxMHz < b * 1.1 then CFG.CpuMaxMHz = math.floor(b * 1.28 + 0.5) end
    end
  end

  -- Top-process tooltip data (see TopDone(group) and measures mTopProcCPU/GPU/NET).
  -- Each group is tracked independently so cpu/gpu/net can be scanned in parallel.
  for _, g in ipairs(TOP_GROUPS) do
    if topDone[g] then
      topDone[g] = nil
      topBusy[g] = false
      local mtop = SKIN:GetMeasure(TOP_MEASURE[g])
      local raw = ""
      if mtop ~= nil then raw = mtop:GetStringValue() or "" end
      topRaw = raw
      local parsed = parseTop(raw)
      if next(parsed) ~= nil then
        -- Replace only this group's metrics, and only with a non-empty result:
        -- an empty/failed scan keeps the last good values instead of wiping the cache.
        local groupMetrics = TOP_GROUP_METRICS[g]
        if groupMetrics ~= nil then
          for _, m in ipairs(groupMetrics) do topData[m] = nil end
        end
        for m, d in pairs(parsed) do topData[m] = d end
        saveTopCache()
      end
      topFetched[g] = tick
      topFetchedTick = tick
      if hoverId ~= nil then
        local metric = TILE_TOP[hoverId]
        local need = metric ~= nil and TOP_GROUP[metric] or nil
        if need == g then refreshHover() end
      end
    end
    if topBusy[g] and tick - (topStart[g] or -1000) > 50 then topBusy[g] = false end
  end
  -- Prefetch cpu, gpu and net in parallel once after load so the first hover is instant.
  if not noSched and topPrefetchPending then
    topPrefetchPending = false
    for _, g in ipairs(TOP_GROUPS) do
      if tick - (topFetched[g] or -1000) >= 20 then startTopGroup(g) end
    end
  end

  -- CPU
  local curCpu = clamp(num("mCPU") or 0, 0, 100)
  setTile("CPU", f0(curCpu) .. "%", (CFG.CoreN or 4) .. " CORES", curCpu, zoneOf(curCpu, T_LOAD),
    curCpu, T_LOAD, HYST_LOAD)

  -- CPU frequency: % Processor Performance * nominal (UsageMonitor Name=0,0 -> one core)
  local perf = num("mCpuPerf") or 0
  local mhz = perf > 0 and (perf / 100 * CFG.CpuBaseMHz) or 0
  local cpuMaxTxt = string.format("MAX %.2fG", CFG.CpuMaxMHz / 1000)
  if mhz > 0 then
    local pct = clamp(mhz / CFG.CpuMaxMHz * 100, 0, 100)
    setTile("FRQ", string.format("%.2fG", mhz / 1000), cpuMaxTxt, pct, zoneCalm(pct),
      pct, T_CALM, HYST_CALM)
  else
    setTile("FRQ", "n/a", cpuMaxTxt, 0, 0)
  end

  updateCores()

  -- Disk I/O tile (UsageMonitor PhysicalDisk _Total)
  local busy = clamp(num("mDiskBusy") or 0, 0, 100)
  local rd, wr = num("mDiskRead") or 0, num("mDiskWrite") or 0
  setTile("IO", f0(busy) .. "%", "R" .. fmtMBs(rd) .. " W" .. fmtMBs(wr),
    busy, zoneOf(busy, T_LOAD), busy, T_LOAD, HYST_LOAD)

  -- GPU via nvidia-smi only
  local curGpu = nil
  if smi ~= nil then
    local gpuUse = smi.util
    if gpuUse ~= nil then
      gpuUse = clamp(gpuUse, 0, 100)
      curGpu = gpuUse
      local nm = (smi.name ~= nil and smi.name ~= "" and smi.name) or "NVIDIA GPU"
      setTile("GPU", f0(gpuUse) .. "%", nm, gpuUse, zoneOf(gpuUse, T_LOAD),
        gpuUse, T_LOAD, HYST_LOAD)
    else
      setTile("GPU", "n/a", "NO GPU DATA", 0, 0)
    end

    if smi.temp ~= nil and smi.temp > 0 then
      setTile("GTMP", f0(smi.temp) .. DEG .. "C", "CORE",
        clamp(smi.temp / CFG.GpuTempMax * 100, 0, 100), zoneOf(smi.temp, T_TEMP),
        smi.temp, T_TEMP, HYST_TEMP)
    else
      setTile("GTMP", "n/a", "CORE", 0, 0)
    end

    if smi.clkCur ~= nil and smi.clkCur > 0 then
      local cm = smi.clkMax or CFG.GpuClkMax
      local pc = clamp(smi.clkCur / cm * 100, 0, 100)
      setTile("GCLK", f0(smi.clkCur) .. "M", "MAX " .. f0(cm) .. "M", pc, zoneCalm(pc),
        pc, T_CALM, HYST_CALM)
    else
      setTile("GCLK", "n/a", "NO DATA", 0, 0)
    end

    if smi.memUsed ~= nil and smi.memTotal ~= nil and smi.memTotal > 0 then
      local pct = clamp(smi.memUsed / smi.memTotal * 100, 0, 100)
      local usedTxt, totTxt
      if smi.memUsed >= 1024 then usedTxt = string.format("%.1fG", smi.memUsed / 1024)
      else usedTxt = f0(smi.memUsed) .. "M" end
      if smi.memTotal >= 1024 then totTxt = string.format("%.1fG", smi.memTotal / 1024)
      else totTxt = f0(smi.memTotal) .. "M" end
      setTile("GMEM", usedTxt, totTxt .. " / " .. f0(pct) .. "%", pct, zoneOf(pct, T_LOAD),
        pct, T_LOAD, HYST_LOAD)
    else
      setTile("GMEM", "n/a", "NO DATA", 0, 0)
    end

    if smi.fan ~= nil then
      local fp = clamp(smi.fan, 0, 100)
      setTile("FAN", f0(fp) .. "%", "SPEED", fp, zoneOf(fp, T_LOAD), fp, T_LOAD, HYST_LOAD)
    else
      setTile("FAN", "n/a", "SPEED", 0, 0)
    end

    local plim = smi.pwrLimit or CFG.PwrMax
    if not plim or plim <= 0 then plim = CFG.PwrMax end
    if not plim or plim <= 0 then plim = 1 end
    local pwr = smi.pwr
    if pwr == nil then pwr = pwrAvg end  -- Power Samples Avg (power.draw is [N/A] on GTX 1050 Ti)
    if pwr ~= nil and pwr > 0 then
      local pp = clamp(pwr / plim * 100, 0, 100)
      setTile("PWR", f0(pwr) .. "W", f0(plim) .. "W / " .. f0(pp) .. "%", pp, zoneOf(pp, T_LOAD),
        pp, T_LOAD, HYST_LOAD)
    else
      setTile("PWR", "n/a", "LIMIT " .. f0(plim) .. "W", 0, 0)
    end
  else
    -- Fallback: Windows GPU performance counters (Intel/AMD iGPU or Intel Arc, no nvidia-smi)
    local arcLabel = nil
    if arc ~= nil and arc.name ~= nil and arc.name ~= "" then arcLabel = arc.name end
    local label = gpuNameLabel(arcLabel)
    if winGpu ~= nil then
      curGpu = winGpu
      setTile("GPU", f0(winGpu) .. "%", label, winGpu, zoneOf(winGpu, T_LOAD),
        winGpu, T_LOAD, HYST_LOAD)
    else
      setTile("GPU", "n/a", label, 0, 0)
    end

    local rt0 = num("mRamTotal") or 0
    local memUsed, memLimit = nil, nil
    if arc ~= nil then
      -- Intel Arc (A380 = 6 GB): dedicated VRAM budget from arcgpu.exe (registry qwMemorySize),
      -- usage from GPU Adapter Memory\Dedicated Usage (mGpuMemDed). Text stays raw.
      local ded = num("mGpuMemDed")
      if ded == nil then ded = 0 end
      local vramMB = arc.vramMB or 0
      if vramMB > 0 then memLimit = vramMB * 1048576
      elseif CFG.GpuMemTotalGB and CFG.GpuMemTotalGB > 0 then memLimit = CFG.GpuMemTotalGB * 1073741824 end
      memUsed = ded
    end
    if memUsed == nil or memLimit == nil or memLimit <= 0 then
      -- shared-memory fallback for iGPU / unknown adapter (~half of RAM)
      memUsed = num("mGpuMemWin") or 0
      memLimit = rt0 > 0 and rt0 / 2 or 0
    end
    if memLimit > 0 then
      local pct = clamp(memUsed / memLimit * 100, 0, 100)
      setTile("GMEM", string.format("%.1fG", memUsed / 1073741824),
        string.format("%.1fG / %s%%", memLimit / 1073741824, f0(pct)), pct, zoneOf(pct, T_LOAD),
        pct, T_LOAD, HYST_LOAD)
    else
      setTile("GMEM", "n/a", label, 0, 0)
    end

    if arc ~= nil then
      if arc.temp ~= nil and arc.temp > 0 then
        setTile("GTMP", f0(arc.temp) .. DEG .. "C", "CORE",
          clamp(arc.temp / CFG.GpuTempMax * 100, 0, 100), zoneOf(arc.temp, T_TEMP),
          arc.temp, T_TEMP, HYST_TEMP)
      else
        setTile("GTMP", "n/a", "CORE", 0, 0)
      end
      if arc.clkCur ~= nil and arc.clkCur > (arc.peakClk or 0) then arc.peakClk = arc.clkCur end
      if arc.clkCur ~= nil and arc.clkCur > 0 then
        -- A380 may boost above device-properties frequency: keep MAX at least the observed peak.
        local cm = arc.clkMax or 0
        if cm <= 0 then cm = CFG.GpuClkMax or 0 end
        if (arc.peakClk or 0) > cm then cm = arc.peakClk end
        if cm <= 0 then cm = 1 end
        local pc = clamp(arc.clkCur / cm * 100, 0, 100)
        setTile("GCLK", f0(arc.clkCur) .. "M", "MAX " .. f0(cm) .. "M", pc, zoneCalm(pc),
          pc, T_CALM, HYST_CALM)
      else
        setTile("GCLK", "n/a", "NO DATA", 0, 0)
      end
      if arc.fan ~= nil then
        local fp = clamp(arc.fan, 0, 100)
        setTile("FAN", f0(fp) .. "%", "SPEED", fp, zoneOf(fp, T_LOAD), fp, T_LOAD, HYST_LOAD)
      elseif arc.fanRpm ~= nil then
        local fmax = CFG.FanMaxRPM
        if not fmax or fmax <= 0 then fmax = 3000 end
        local fp = clamp(arc.fanRpm / fmax * 100, 0, 100)
        setTile("FAN", f0(arc.fanRpm) .. "R", "RPM", fp, zoneOf(fp, T_LOAD), fp, T_LOAD, HYST_LOAD)
      else
        setTile("FAN", "n/a", "NO SENSOR", 0, 0)
      end
      local plim = arc.pwrLimit or CFG.PwrMax
      if not plim or plim <= 0 then plim = CFG.PwrMax end
      if not plim or plim <= 0 then plim = 1 end
      local pwr = arc.pwr
      if pwr ~= nil and pwr > 0 then
        local pp = clamp(pwr / plim * 100, 0, 100)
        setTile("PWR", f0(pwr) .. "W", f0(plim) .. "W / " .. f0(pp) .. "%", pp, zoneOf(pp, T_LOAD),
          pp, T_LOAD, HYST_LOAD)
      else
        setTile("PWR", "n/a", "LIMIT " .. f0(plim) .. "W", 0, 0)
      end
    else
      setTile("GTMP", "n/a", "NO SENSOR", 0, 0)
      setTile("GCLK", "n/a", "NO SENSOR", 0, 0)
      setTile("FAN", "n/a", "NO SENSOR", 0, 0)
      setTile("PWR", "n/a", "NO SENSOR", 0, 0)
    end
  end

  -- RAM / SWAP
  -- Rainmeter PhysicalMemory / SwapMemory without Total=1 return USED bytes
  -- (same numbers as Task Manager "В памяти: используется" and "Выделено").
  local curRamPct = 0
  local rt, ru = num("mRamTotal") or 0, num("mRamUsed") or 0
  if rt > 0 then
    local pct = clamp(ru / rt * 100, 0, 100)
    curRamPct = pct
    setTile("RAM", string.format("%.1fG", ru / 1073741824),
      string.format("%.1fG / %s%%", rt / 1073741824, f0(pct)), pct, zoneOf(pct, T_LOAD),
      pct, T_LOAD, HYST_LOAD)
  else
    setTile("RAM", "n/a", "NO DATA", 0, 0)
  end

  local st, su = num("mSwapTotal") or 0, num("mSwapUsed") or 0
  if st > 0 then
    local pct = clamp(su / st * 100, 0, 100)
    -- same "used GB / total / %" layout as RAM and GPU VRAM
    setTile("SWAP", string.format("%.1fG", su / 1073741824),
      string.format("%.1fG / %s%%", st / 1073741824, f0(pct)), pct, zoneOf(pct, T_LOAD),
      pct, T_LOAD, HYST_LOAD)
  else
    setTile("SWAP", "n/a", "NO PAGEFILE", 0, 0)
  end

  -- Network
  local ni, no = num("mNetIn") or 0, num("mNetOut") or 0
  local nm = CFG.NetMaxMbit
  local nip = clamp(ni * 8 / 1048576 / nm * 100, 0, 100)
  local nop = clamp(no * 8 / 1048576 / nm * 100, 0, 100)
  local curNetMbit = (ni + no) * 8 / 1048576
  setTile("NDOWN", fmtRate(ni), "MBIT/S", nip, zoneOf(nip, T_LOAD), nip, T_LOAD, HYST_LOAD)
  setTile("NUP", fmtRate(no), "MBIT/S", nop, zoneOf(nop, T_LOAD), nop, T_LOAD, HYST_LOAD)

  -- Ping (PingPlugin: round-trip ms; 30000 = timeout/failure)
  local ping = num("mPing") or 0
  if ping > 0 and ping < 30000 then
    local pp = clamp(ping / 150 * 100, 0, 100)
    setTile("PING", f0(ping) .. " ms", CFG.PingHost, pp, zoneOf(ping, T_PING),
      ping, T_PING, HYST_PING)
  else
    setTile("PING", "OFF", CFG.PingHost .. " LOST", 100, 5)
  end

  -- Uptime
  local up = num("mUptime") or 0
  local d = math.floor(up / 86400)
  local h = math.floor((up % 86400) / 3600)
  local mi = math.floor((up % 3600) / 60)
  local upTxt
  if d > 0 then upTxt = d .. "d" .. h .. "h"
  else upTxt = h .. "h" .. pad2(mi) .. "m" end
  setTile("UP", upTxt, os.date("%d.%m %H:%M", os.time() - up), 0, 2)

  -- History sparklines: sample every 2 s (4 ticks), redraw bars; labels update on change
  if not noSched and tick >= histNextTick then
    histNextTick = tick + 4
    pushHist("CPU", curCpu)
    pushHist("GPU", curGpu or 0)
    pushHist("RAM", curRamPct)
    pushHist("NET", curNetMbit)
    redrawHist()
  end
  local cz = zoneOf(curCpu, T_LOAD)
  setOpt("hvCPU", "Text", f0(curCpu) .. "%")
  setOpt("hvCPU", "FontColor", COL[cz])
  if curGpu ~= nil then
    setOpt("hvGPU", "Text", f0(curGpu) .. "%")
    setOpt("hvGPU", "FontColor", COL[zoneOf(curGpu, T_LOAD)])
  else
    setOpt("hvGPU", "Text", "--")
    setOpt("hvGPU", "FontColor", "110,130,146")
  end
  setOpt("hvRAM", "Text", f0(curRamPct) .. "%")
  setOpt("hvRAM", "FontColor", COL[zoneOf(curRamPct, T_LOAD)])
  local netMax = netHistMax()
  local netZone = zoneOf(clamp(curNetMbit / netMax * 100, 0, 100), T_LOAD)
  setOpt("hvNET", "Text", fmtMbit(curNetMbit))
  setOpt("hvNET", "FontColor", COL[netZone])

  -- Drives strip
  updateDrives()

  -- Footer: data source status (plain labels in light default, compact SRC line in cyberpunk)
  local statusText
  if PAL.flat then
    if smi ~= nil then statusText = "GPU: NVIDIA"
    elseif arc ~= nil then statusText = "GPU: Intel Arc"
    elseif winGpu ~= nil then statusText = "GPU: Windows"
    else statusText = "GPU: n/a" end
  else
    local gpuSrc
    if smi ~= nil then gpuSrc = "GPU SMI OK"
    elseif arc ~= nil then gpuSrc = "GPU IGCL OK"
    elseif winGpu ~= nil then gpuSrc = "GPU WDDM OK"
    else gpuSrc = "GPU --" end
    statusText = "SRC: RAINMETER | " .. gpuSrc
  end
  setOpt("tStatus", "Text", statusText)

  -- ActionTimer pulse for a tile whose zone just changed
  applyPulse()

  -- Cyberpunk: noise flicker + occasional VHS glitch (once per normal tick, not on async Kick)
  if not noSched then updateFx() end

  -- Redraw only when Lua actually changed something (native meters like the clock
  -- are repainted by Rainmeter itself).
  if dirty then
    SKIN:Bang("!UpdateMeter", "*")
    SKIN:Bang("!Redraw")
    dirty = false
  end
  return 0
end

-- Called from RunCommand FinishAction of mSmi / mSmiPwr / mGpuWin:
-- apply the fresh async result and repaint right away instead of waiting for the next tick.
function Kick()
  Update(true)
end

-- Called from RunCommand FinishAction of mTopProcCPU/GPU/NET (top-process helper).
-- Separate callback with the explicit group so parallel scans never mix up results.
function TopDone(group)
  if group == nil or TOP_MEASURE[group] == nil then return end
  topDone[group] = true
  Update(true)
end
