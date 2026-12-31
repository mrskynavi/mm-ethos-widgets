-- @widget  SkyNav Aufgabe
-- @version 1.1.9
-- STARTER, erzeugt von tools/starter.py -- nicht von Hand aendern. Der Code des Widgets steht in core.lua.
-- Ethos laedt beim Start jedes main.lua, auch von Widgets, die auf keinem Bildschirm liegen. Dieser Starter
-- registriert nur und laedt core.lua erst, wenn das Widget angelegt wird (oder eine Quelle es braucht).
-- core.lua wird einmal zu core.luac uebersetzt (Kennung in core_ver.lua), so wie Ethos main.lua uebersetzt.
-- Gemeinsamer Code in starter_lib.lua. Ausserdem: Einstellungen pro Modell zusaetzlich in einst_<Modell>.lua (zurueckholen, wenn sie leer sind),
-- Speicher-Protokoll in speicher_start.txt.
local DIR, BUILD, LIBV = "skynavtool", "af009eec1019s", "ce216ac6"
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
  if lcd and lcd.loadMask then
    local ok, m = pcall(lcd.loadMask, "icon.png")
    if ok then ICON = m end
  end
  system.registerSystemTool({name = "SkyNav Aufgabe", create = W("create"), event = W("event"), paint = W("paint"), wakeup = W("wakeup"), icon = ICON})
end

return {init = init, _starter = K.L, _load = K.load}
