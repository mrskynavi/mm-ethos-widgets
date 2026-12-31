#!/usr/bin/env python3
"""Starter fuer Ethos-Widgets erzeugen (Speicher sparen).

Ethos laedt beim Start JEDES scripts/<ordner>/main.lua, auch Widgets, die auf keinem Bildschirm liegen.
Darum liegt der eigentliche Code in core.lua, und main.lua ist ein kleiner Starter, der:
  * beim Start nur registriert (gleicher Schluessel, Name, Quellen wie der Kern),
  * core.lua einmal zu core.luac uebersetzt (wie Ethos es mit main.lua macht; Schluessel in core.ver),
  * den Kern erst laedt, wenn Ethos das Widget anlegt (create) oder eine Quelle ihn braucht.

Aufruf (im Repo-Ordner):
    python3 tools/starter.py              # alle Ordner mit core.lua neu erzeugen
    python3 tools/starter.py skynav ...   # nur diese
    python3 tools/starter.py --convert x  # main.lua -> core.lua umbenennen (git mv) und Starter erzeugen

Nach JEDER Aenderung an core.lua dieses Skript laufen lassen (BUILD-Kennung aendert sich, sonst laedt der
Sender das alte core.luac). Braucht lupa (pip install lupa).
"""
import hashlib
import os
import re
import subprocess
import sys

import lupa.lua54 as lupa

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPTS = os.path.join(ROOT, "scripts")

# Besonderheiten pro Widget ------------------------------------------------------------------------------
# idle: Quellen, die ohne geladenen Kern selbst etwas Einfaches tun (sonst wuerde die Quelle den Kern laden)
# boot: Lua-Code, der beim Start im Starter laufen muss
# icon: Bild fuer das Systemtool (relativer Pfad geht nur beim Start)
EXTRA = {
    "skynav": {
        "idle": {
            "SNVario": {
                "init": "source:value(0); source:decimals(2)\n"
                        "      if UNIT_METER_PER_SECOND then pcall(source.unit, source, UNIT_METER_PER_SECOND) end",
                "wakeup": "source:value(0)",   # Widget laeuft nicht: still (wie BAL.VO.wakeup)
            },
        },
        "boot": "if system.registerSensor then\n"
                "    pcall(system.registerSensor, {appIdStart = 0x5FF0, name = \"SkyNav Vario\",\n"
                "      unit = UNIT_METER_PER_SECOND, decimals = 2, min = -20, max = 20})\n"
                "  end",
    },
    "skynavtool": {"icon": "icon.png"},
}

MOCK = r"""
local function any() return setmetatable({}, {__index = function() return function() end end, __call = function() end}) end
system = {getVersion = function() return {board = "X20PRO", version = "1.6.8", major = 1, minor = 6} end,
  getLocale = function() return "de" end, getSource = function() return nil end}
lcd = setmetatable({getWindowSize = function() return 784, 316 end, getTextSize = function(s) return 8 * #tostring(s), 16 end,
  RGB = function() return 0 end, loadMask = function() return "ICON" end}, {__index = function() return function() end end})
model = setmetatable({name = function() return "X" end}, {__index = function() return function() end end})
storage = {read = function() return nil end, write = function() end}
form = setmetatable({}, {__index = function() return function() return any() end end})
UNIT_METER_PER_SECOND, UNIT_KPH = 5, 4
FONT_XS, FONT_S, FONT_STD, FONT_L, FONT_XL, FONT_XXL = 1, 2, 3, 4, 5, 6
REG = {w = nil, kind = nil, s = {}}
system.registerWidget = function(t) REG.w = t; REG.kind = "widget" end
system.registerSystemTool = function(t) REG.w = t; REG.kind = "tool" end
system.registerSource = function(t) REG.s[#REG.s + 1] = t end
system.registerSensor = function() end
"""


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def capture(core_path):
    rt = lupa.LuaRuntime()
    rt.execute(MOCK)
    src = open(core_path, encoding="utf-8").read()
    rt.globals().CORE = src
    rt.execute('local f = assert(load(CORE, "@core.lua")); local M = f(); if type(M) == "table" and M.init then M.init() end')
    reg = rt.globals().REG
    if reg.w is None:
        raise SystemExit(core_path + ": registriert kein Widget/Systemtool")

    def fields(t):
        fn, st = [], []
        for k, v in t.items():
            if lupa.lua_type(v) == "function":
                fn.append(str(k))
            elif k != "icon" and isinstance(v, (str, int, float, bool)):
                st.append((str(k), v))
            # andere Werte (z. B. icon) behandelt EXTRA
        return sorted(fn), sorted(st)

    w = fields(reg.w)
    srcs = []
    for i in range(1, len(reg.s) + 1):
        t = reg.s[i]
        fn, st = fields(t)
        srcs.append({"key": str(t["key"]), "fn": fn, "st": st})
    return reg.kind, w, srcs


def lua_val(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    return lua_str(v)


def stub(dirname, core_path):
    src = open(core_path, "rb").read()
    build = hashlib.sha1(src).hexdigest()[:12]
    head = src.decode("utf-8").splitlines()
    name = next((l.split(None, 2)[2] for l in head[:30] if l.startswith("-- @widget")), dirname)
    ver = next((l.split(None, 2)[2] for l in head[:30] if l.startswith("-- @version")), "0")
    kind, (wfn, wst), srcs = capture(core_path)
    ex = EXTRA.get(dirname, {})

    def table(items):
        return "{" + ", ".join(items) + "}"

    witems = [f"{k} = {lua_val(v)}" for k, v in wst]
    for k in wfn:
        witems.append(f"{k} = W({lua_str(k)})")
    if ex.get("icon"):
        witems.append("icon = ICON")

    reg = []
    if kind == "tool":
        reg.append(f"  system.registerSystemTool({table(witems)})")
    else:
        reg.append(f"  system.registerWidget({table(witems)})")
    if srcs:
        reg.append("  if system.registerSource then")
        for s in srcs:
            items = [f"{k} = {lua_val(v)}" for k, v in s["st"]]
            idle = ex.get("idle", {}).get(s["key"], {})
            for f in s["fn"]:
                if f in idle:
                    items.append(f"{f} = I({lua_str(s['key'])}, {lua_str(f)}, function(source)\n      {idle[f]}\n    end)")
                else:
                    items.append(f"{f} = S({lua_str(s['key'])}, {lua_str(f)})")
            reg.append(f"    system.registerSource({table(items)})")
        reg.append("  end")
    if ex.get("boot"):
        reg.append("  " + ex["boot"])
    icon = ""
    if ex.get("icon"):
        icon = (f"  if lcd and lcd.loadMask then\n"
                f"    local ok, m = pcall(lcd.loadMask, {lua_str(ex['icon'])})\n"
                f"    if ok then ICON = m end\n  end\n")

    return TEMPLATE.format(name=name, ver=ver, dir=lua_str(dirname), build=lua_str(build),
                           icon=icon, reg="\n".join(reg), iconvar="local ICON\n" if ex.get("icon") else "")


TEMPLATE = """-- @widget  {name}
-- @version {ver}
-- STARTER, erzeugt von tools/starter.py -- nicht von Hand aendern. Der Code des Widgets steht in core.lua.
-- Ethos laedt beim Start jedes main.lua, auch von Widgets, die auf keinem Bildschirm liegen. Dieser Starter
-- registriert nur und laedt core.lua erst, wenn das Widget angelegt wird (oder eine Quelle es braucht).
-- core.lua wird einmal zu core.luac uebersetzt (Kennung in core.ver), so wie Ethos main.lua uebersetzt.
local DIR, BUILD = {dir}, {build}
local L = {{w = {{}}, s = {{}}}}  -- core: nil = nicht geladen, true = geladen, false = Fehler (L.err)
{iconvar}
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
  for _, p in ipairs({{"/scripts/" .. DIR .. "/" .. f, "scripts/" .. DIR .. "/" .. f, f}}) do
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
local FAKE = {{
  registerWidget = function(t) L.w = t end,
  registerSystemTool = function(t) L.w = t end,
  registerSource = function(t) L.s[t.key or t.name or "?"] = t end,
  registerSensor = function() end,
}}

local function run(chunk)
  local M = chunk()
  if type(M) == "table" and M.init then M.init() end
  if not next(L.w) then error("Kern hat sich nicht registriert") end
end

local function tryLoad(p, mode)
  -- Weg 1: Felder von system kurz ersetzen (geht, wenn system eine normale Tabelle ist)
  local keep, hooked = {{}}, pcall(function()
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
  local env = setmetatable({{system = setmetatable(FAKE, {{__index = system}})}}, {{__index = _G, __newindex = _G}})
  local chunk, err = loadfile(p, mode, env)
  if not chunk then return false, err end
  return pcall(run, chunk)
end

local function loadCore()
  if L.core ~= nil then return L.core end
  L.core = false
  local ok, e = pcall(function()
    local why = {{}}
    if verOk() then
      local bp = path("core.luac")
      if bp then
        local okB, eB = tryLoad(bp, "b")
        if okB then L.mode = "luac"; return true end
        why[#why + 1] = "luac: " .. tostring(eB)
        L.w, L.s = {{}}, {{}}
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
MM_STARTER = MM_STARTER or {{}}
MM_STARTER[DIR] = L

-- Widget-Felder: erst beim ersten Aufruf laden
local function W(name)
  return function(w, ...)
    if not loadCore() then
      if name == "create" then return {{}} end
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
{icon}{reg}
end

return {{init = init, _starter = L, _load = loadCore}}
"""


def is_starter(p):
    try:
        with open(p, encoding="utf-8") as f:
            return "STARTER, erzeugt von tools/starter.py" in f.read(600)
    except FileNotFoundError:
        return False


def main(argv):
    convert = "--convert" in argv
    names = [a for a in argv if not a.startswith("--")]
    if not names:
        names = sorted(d for d in os.listdir(SCRIPTS) if os.path.isfile(os.path.join(SCRIPTS, d, "core.lua")))
    for d in names:
        main_p = os.path.join(SCRIPTS, d, "main.lua")
        core_p = os.path.join(SCRIPTS, d, "core.lua")
        if not os.path.exists(core_p):
            if not convert:
                print(f"{d}: kein core.lua (mit --convert umbauen)")
                continue
            if is_starter(main_p):
                raise SystemExit(f"{d}: main.lua ist schon ein Starter, core.lua fehlt")
            subprocess.check_call(["git", "mv", main_p, core_p], cwd=ROOT)
        elif os.path.exists(main_p) and not is_starter(main_p):
            raise SystemExit(f"{d}: main.lua ist kein Starter, wuerde ueberschrieben -- abgebrochen")
        out = stub(d, core_p)
        with open(main_p, "w", encoding="utf-8", newline="\n") as f:
            f.write(out)
        print(f"{d}: Starter geschrieben ({len(out)} Bytes)")


if __name__ == "__main__":
    main(sys.argv[1:])
