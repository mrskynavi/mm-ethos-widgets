-- @widget  SkyNavigator
-- @version 2.0.2
-- STARTER, erzeugt von tools/starter.py -- nicht von Hand aendern. Der Code des Widgets steht in core.lua.
-- Ethos laedt beim Start jedes main.lua, auch von Widgets, die auf keinem Bildschirm liegen. Dieser Starter
-- registriert nur und laedt core.lua erst, wenn das Widget angelegt wird (oder eine Quelle es braucht).
-- core.lua wird einmal zu core.luac uebersetzt (Kennung in core.ver), so wie Ethos main.lua uebersetzt.
local DIR, BUILD = "skynav", "f2c52367ee35"
local L = {w = {}, s = {}}  -- core: nil = nicht geladen, true = geladen, false = Fehler (L.err)

local function path(f)
  for _, p in ipairs({"/scripts/" .. DIR .. "/" .. f, "scripts/" .. DIR .. "/" .. f, f}) do
    local h = io.open(p, "r")
    if h then h:close(); return p end
  end
end

local function verOk()
  local p = path("core.ver"); if not p then return false end
  local h = io.open(p, "r"); if not h then return false end
  local v = h:read(); h:close()
  return v == BUILD
end

local function sim()
  local ok, v = pcall(system.getVersion)
  return ok and type(v) == "table" and v.simulation
end

-- core.lua -> core.luac (nur wenn core.ver nicht zu diesem Starter passt)
local function compile()
  if sim() or not string.dump or verOk() then return end
  local src = path("core.lua"); if not src then return end
  local chunk = loadfile(src, "t"); if not chunk then return end
  local ok, bin = pcall(string.dump, chunk)
  chunk = nil
  if ok and type(bin) == "string" then
    local out = io.open(src .. "c", "wb") or io.open(src .. "c", "w")
    if out then
      out:write(bin); out:close()
      local vf = io.open((src:gsub("core%.lua$", "core.ver")), "w")
      if vf then vf:write(BUILD); vf:close() end
    end
  end
  bin = nil
  collectgarbage("collect")
end

local function loadCore()
  if L.core ~= nil then return L.core end
  L.core = false
  local chunk, err
  local bp = verOk() and path("core.luac")
  if bp then chunk = loadfile(bp, "b"); L.mode = "luac" end
  if not chunk then
    local p = path("core.lua")
    if not p then L.err = DIR .. "/core.lua fehlt"; return false end
    chunk, err = loadfile(p, "t"); L.mode = "lua"
    if not chunk then L.err = tostring(err); return false end
  end
  -- Registrierung des Kerns abfangen: seine Funktionen kommen in L.w / L.s
  local sys, keep = system, {}
  local names = {"registerWidget", "registerSystemTool", "registerSource", "registerSensor"}
  for _, k in ipairs(names) do keep[k] = sys[k] end
  sys.registerWidget = function(t) L.w = t end
  sys.registerSystemTool = function(t) L.w = t end
  sys.registerSource = function(t) L.s[t.key or t.name or "?"] = t end
  sys.registerSensor = function() end
  local ok, e = pcall(function()
    local M = chunk()
    if type(M) == "table" and M.init then M.init() end
  end)
  for _, k in ipairs(names) do sys[k] = keep[k] end
  chunk = nil
  collectgarbage("collect")
  if not ok then L.err = tostring(e); return false end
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
