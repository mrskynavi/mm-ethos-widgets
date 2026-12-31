-- @widget  SkyNavigator
-- @version 2.0.10
-- STARTER, erzeugt von tools/starter.py -- nicht von Hand aendern. Der Code des Widgets steht in core.lua.
-- Ethos laedt beim Start jedes main.lua, auch von Widgets, die auf keinem Bildschirm liegen. Dieser Starter
-- registriert nur und laedt core.lua erst, wenn das Widget angelegt wird (oder eine Quelle es braucht).
-- core.lua wird einmal zu core.luac uebersetzt (Kennung in core_ver.lua), so wie Ethos main.lua uebersetzt.
-- Gemeinsamer Code in starter_lib.lua. Ausserdem: Einstellungen pro Modell zusaetzlich in einst_<Modell>.lua (zurueckholen, wenn sie leer sind),
-- Speicher-Protokoll in speicher_start.txt.
local DIR, BUILD, LIBV = "skynav", "2b5ff099520cs", "ce216ac6"
local ICON
local function lib()
  local g = "MM_STARTER_LIB_" .. LIBV
  if not _G[g] then
    for _, p in ipairs({"/scripts/" .. DIR .. "/starter_lib.lua", "scripts/" .. DIR .. "/starter_lib.lua", "starter_lib.lua"}) do
      local ok, f = pcall(loadfile, p, "t")
      if ok and f then _G[g] = f(); break end
    end
  end
  return _G[g]
end
local K = lib()(DIR, BUILD)
local W, S, I = K.W, K.S, K.I

local function init()
  K.boot()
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

return {init = init, _starter = K.L, _load = K.load}
