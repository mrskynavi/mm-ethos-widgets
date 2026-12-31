#!/usr/bin/env python3
"""Starter fuer Ethos-Widgets erzeugen (Speicher sparen).

Ethos laedt beim Start JEDES scripts/<ordner>/main.lua, auch Widgets, die auf keinem Bildschirm liegen.
Darum liegt der eigentliche Code in core.lua, und main.lua ist ein kleiner Starter, der:
  * beim Start nur registriert (gleicher Schluessel, Name, Quellen wie der Kern),
  * core.lua einmal zu core.luac uebersetzt (wie Ethos es mit main.lua macht; Schluessel in core_ver.lua),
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
    build = hashlib.sha1(src + TEMPLATE.encode("utf-8") + LIB.encode("utf-8")).hexdigest()[:12] + "s"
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

    out = TEMPLATE
    for k, v in (("@@NAME@@", name), ("@@VER@@", ver), ("@@DIR@@", dirname), ("@@BUILD@@", build), ("@@LIBV@@", LIBV), ("@@ICON@@", icon),
                 ("@@REG@@", "\n".join(reg))):
        out = out.replace(k, v)
    return out


LIB = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "starter_lib_template.lua"), encoding="utf-8").read()
LIBV = hashlib.sha1(LIB.encode("utf-8")).hexdigest()[:8]
TEMPLATE = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "starter_template.lua"), encoding="utf-8").read()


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
        with open(os.path.join(SCRIPTS, d, "starter_lib.lua"), "w", encoding="utf-8", newline="\n") as f:
            f.write(LIB)
        print(f"{d}: Starter geschrieben ({len(out)} Bytes)")


if __name__ == "__main__":
    main(sys.argv[1:])
