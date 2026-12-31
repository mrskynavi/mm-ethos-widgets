-- @widget  SkyNavigator
-- @version 2.0.3
-- STARTER, erzeugt von tools/starter.py -- nicht von Hand aendern. Der Code des Widgets steht in core.lua.
-- Ethos laedt beim Start jedes main.lua, auch von Widgets, die auf keinem Bildschirm liegen. Dieser Starter
-- registriert nur und laedt core.lua erst, wenn das Widget angelegt wird (oder eine Quelle es braucht).
-- core.lua wird einmal zu core.luac uebersetzt (Kennung in core.ver), so wie Ethos main.lua uebersetzt.
local DIR, BUILD = "skynav", "e7a5369f47f2"
local L = {w = {}, s = {}}  -- core: nil = nicht geladen, true = geladen, false = Fehler (L.err)

-- Ethos: io.open kann bei fehlender Datei einen Fehler werfen, darum alles in pcall (wie in den Widgets)
local function open(p, mode)
  local ok, h = pcall(io.open, p, mode)
  if ok then return h end
end
local function readAll(p)
  local h = open(p, "r"); if not h then return nil end
  local ok, t = pcall(h.read, h, "*a")
  pcall(h.close, h)
  if ok and type(t) == "string" then return t end
end
local function path(f)
  for _, p in ipairs({"/scripts/" .. DIR .. "/" .. f, "scripts/" .. DIR .. "/" .. f, f}) do
    local h = open(p, "r")
    if h then pcall(h.close, h); return p end
  end
end

local function verOk()
  local p = path("core.ver"); if not p then return false end
  local v = readAll(p)
  return v ~= nil and v:match("^%s*(.-)%s*$") == BUILD
end

local function sim()
  local ok, v = pcall(system.getVersion)
  return ok and type(v) == "table" and v.simulation
end

local function note(t)
  -- letzte Meldung des Starters in starter.txt (zum Nachschauen am Sender)
  local p = path("core.lua"); if not p then return end
  local h = open((p:gsub("core%.lua$", "starter.txt")), "w")
  if h then pcall(h.write, h, tostring(t)); pcall(h.close, h) end
end

-- core.lua -> core.luac (nur wenn core.ver nicht zu diesem Starter passt)
local function compile()
  if sim() or not string.dump or verOk() then return end
  local src = path("core.lua"); if not src then return end
  local chunk = loadfile(src, "t"); if not chunk then return end
  local ok, bin = pcall(string.dump, chunk)
  chunk = nil
  if ok and type(bin) == "string" then
    local out = open(src .. "c", "wb") or open(src .. "c", "w")
    if out then
      local okW = pcall(out.write, out, bin); pcall(out.close, out)
      local vf = okW and open((src:gsub("core%.lua$", "core.ver")), "w")
      if vf then pcall(vf.write, vf, BUILD); pcall(vf.close, vf) end
    end
  end
  bin = nil
  collectgarbage("collect")
end

-- Registrierung des Kerns abfangen: seine Funktionen kommen in L.w / L.s
local FAKE = {
  registerWidget = function(t) L.w = t end,
  registerSystemTool = function(t) L.w = t end,
  registerSource = function(t) L.s[t.key or t.name or "?"] = t end,
  registerSensor = function() end,
}

local function run(chunk)
  local M = chunk()
  if type(M) == "table" and M.init then M.init() end
  if not next(L.w) then error("Kern hat sich nicht registriert") end
end

local function tryLoad(p, mode)
  -- Weg 1: Felder von system kurz ersetzen (geht, wenn system eine normale Tabelle ist)
  local keep, hooked = {}, pcall(function()
    for k, f in pairs(FAKE) do keep[k] = system[k]; system[k] = f end
  end)
  hooked = hooked and system.registerWidget == FAKE.registerWidget
  if hooked then
    local chunk, err = loadfile(p, mode)
    local ok, e = false, err
    if chunk then ok, e = pcall(run, chunk) end
    pcall(function() for k, f in pairs(keep) do system[k] = f end end)
    return ok, e
  end
  pcall(function() for k, f in pairs(keep) do system[k] = f end end)
  -- Weg 2: system ist schreibgeschuetzt -> Kern mit eigener Umgebung laden, nur system ist ein Stellvertreter
  local env = setmetatable({system = setmetatable(FAKE, {__index = system})}, {__index = _G, __newindex = _G})
  local chunk, err = loadfile(p, mode, env)
  if not chunk then return false, err end
  return pcall(run, chunk)
end

local function loadCore()
  if L.core ~= nil then return L.core end
  L.core = false
  local ok, e = pcall(function()
    local why = {}
    if verOk() then
      local bp = path("core.luac")
      if bp then
        local okB, eB = tryLoad(bp, "b")
        if okB then L.mode = "luac"; return true end
        why[#why + 1] = "luac: " .. tostring(eB)
        L.w, L.s = {}, {}
      end
    end
    local p = path("core.lua")
    if not p then error(DIR .. "/core.lua fehlt " .. table.concat(why, "; ")) end
    local okT, eT = tryLoad(p, "t")
    if not okT then error(tostring(eT) .. (#why > 0 and (" / " .. table.concat(why, "; ")) or "")) end
    L.mode = "lua"
    if #why > 0 then note(table.concat(why, "; ")) end
    return true
  end)
  collectgarbage("collect")
  if not ok then L.err = tostring(e); pcall(note, "Fehler: " .. L.err); return false end
  L.core = true
  return true
end
MM_STARTER = MM_STARTER or {}
MM_STARTER[DIR] = L

-- Widget-Felder: erst beim ersten Aufruf laden
local function W(name)
  return function(w, ...)
    if not loadCore() then
      if name == "create" then return {} end
      if name == "paint" and lcd then
        pcall(lcd.color, lcd.RGB and lcd.RGB(255, 80, 80) or 0)
        pcall(lcd.drawText, 4, 4, "Fehler " .. DIR .. ": " .. tostring(L.err))
      end
      return name == "event" and false or nil
    end
    local f = L.w[name]
    if f then return f(w, ...) end
  end
end
-- Quellen: laden den Kern beim ersten Aufruf
local function S(key, name)
  return function(...)
    if not loadCore() then return end
    local f = L.s[key] and L.s[key][name]
    if f then return f(...) end
  end
end
-- Quellen, die ohne geladenen Kern selbst etwas Einfaches tun
local function I(key, name, idle)
  return function(...)
    if L.core then
      local f = L.s[key] and L.s[key][name]
      if f then return f(...) end
      return
    end
    return idle(...)
  end
end

local function init()
  if not pcall(collectgarbage, "incremental", 120, 200) then pcall(collectgarbage, "setpause", 120) end
  pcall(compile)
  system.registerWidget({key = "skynav1", name = "SkyNavigator", configure = W("configure"), create = W("create"), event = W("event"), paint = W("paint"), read = W("read"), wakeup = W("wakeup"), write = W("write")})
  if system.registerSource then
    system.registerSource({key = "SNVario", name = "SkyNav Vario", init = I("SNVario", "init", function(source)
      source:value(0); source:decimals(2)
      if UNIT_METER_PER_SECOND then pcall(source.unit, source, UNIT_METER_PER_SECOND) end
    end), wakeup = I("SNVario", "wakeup", function(source)
      source:value(0)
    end)})
  end
  if system.registerSensor then
    pcall(system.registerSensor, {appIdStart = 0x5FF0, name = "SkyNav Vario",
      unit = UNIT_METER_PER_SECOND, decimals = 2, min = -20, max = 20})
  end
end

return {init = init, _starter = L, _load = loadCore}
