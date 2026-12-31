-- Gemeinsamer Teil der Starter (erzeugt von tools/starter.py, in jedem Widget-Ordner gleich).
-- Wird nur einmal geladen; jeder Starter holt sich damit seine Funktionen.
return function(DIR, BUILD)
local L = {w = {}, s = {}}  -- core: nil = nicht geladen, true = geladen, false = Fehler (L.err)
MM_STARTER = MM_STARTER or {}
MM_STARTER[DIR] = L

-- Dateien ----------------------------------------------------------------------------------------------
-- Ethos: io.open kann bei fehlender Datei einen Fehler werfen, darum alles in pcall (wie in den Widgets)
local function open(p, mode)
  local ok, h = pcall(io.open, p, mode)
  if ok then return h end
end
-- Ganze Datei lesen. Am Sender lieferte read bei core.ver nichts (Protokoll 31.12.), der Grund ist unklar.
-- Darum mehrere Formate, jedes mit frisch geoeffneter Datei; welches klappt, steht im Protokoll (readFmt).
local function chunks(h, arg)
  local out = {}
  for _ = 1, 20000 do
    local r = h:read(arg)
    if type(r) ~= "string" or #r == 0 and arg ~= "l" then break end
    out[#out + 1] = r
  end
  if #out == 0 then return nil end
  return table.concat(out, arg == "l" and "\n" or "")
end
local READERS = {
  {"*a", function(h) return h:read("*a") end},
  {"a", function(h) return h:read("a") end},
  {"512", function(h) return chunks(h, 512) end},
  {"l", function(h) return chunks(h, "l") end},
}
local function readAll(p)
  local why
  local first = MM_STARTER.readFmt
  for i = 0, #READERS do
    local r = READERS[i == 0 and (first or 1) or i]
    if i == 0 or r ~= READERS[first or 1] then
      local h = open(p, "r"); if not h then return nil, "nicht zu oeffnen" end
      local ok, t = pcall(r[2], h)
      pcall(h.close, h)
      if ok and type(t) == "string" and #t > 0 then
        MM_STARTER.readFmt = MM_STARTER.readFmt or (i == 0 and (first or 1) or i)
        return t
      end
      why = (why and why .. ", " or "") .. r[1] .. "=" .. (ok and type(t) or tostring(t))
    end
  end
  return nil, why
end
local function writeAll(p, t)
  local h = open(p, "w"); if not h then return false end
  local ok = pcall(h.write, h, t)
  pcall(h.close, h)
  return ok
end
-- Eigene Dateien als Lua-Text (return "..."): loadfile funktioniert am Sender sicher, read vielleicht nicht
local function writeLua(p, t) return writeAll(p, "return " .. string.format("%q", t) .. "\n") end
local function readLua(p)
  local ok, f = pcall(loadfile, p, "t", {})
  if not (ok and f) then return nil end
  local okR, t = pcall(f)
  if okR and type(t) == "string" then return t end
end
local function path(f)
  for _, p in ipairs({"/scripts/" .. DIR .. "/" .. f, "scripts/" .. DIR .. "/" .. f, f}) do
    local h = open(p, "r")
    if h then pcall(h.close, h); return p end
  end
end
local BASE   -- Ordner des Widgets ("/scripts/x/"), aus dem Pfad von core.lua
local function base()
  if BASE == nil then
    local p = path("core.lua")
    BASE = p and p:gsub("core%.lua$", "") or false
  end
  return BASE or nil
end

-- Speicher-Protokoll (alle Starter gemeinsam, eine Datei im Ordner des ersten Starters) --------------------
local LOG = MM_STARTER.log or {}
MM_STARTER.log = LOG
local function kb() return collectgarbage("count") end
local function live() collectgarbage("collect"); collectgarbage("collect"); return collectgarbage("count") end
local function now() return os.clock() end
local function log(s)
  LOG[#LOG + 1] = string.format("%7.1f s  %s %s", now(), DIR, s)
  if #LOG > 200 then table.remove(LOG, 1) end
  if not MM_STARTER.logPath then
    -- immer im Ordner klappentrimm, wenn es ihn gibt (sonst im Ordner dieses Widgets)
    local kt = "/scripts/klappentrimm/"
    local h = open(kt .. "main.lua", "r")
    if h then pcall(h.close, h) else kt = base() end
    if kt then
      MM_STARTER.logPath = kt .. "speicher_start.txt"
      -- Protokoll des letzten Laufs (z. B. mit Absturz) nicht ueberschreiben, sondern aufheben
      local prev = kt .. "speicher_start_vorher.txt"
      if os.remove then pcall(os.remove, prev) end
      local okR, r = pcall(function() return os.rename(MM_STARTER.logPath, prev) end)
      if not (okR and r) then
        local old = readAll(MM_STARTER.logPath)
        if old then writeAll(prev, old) end
      end
    end
  end
  if MM_STARTER.logPath then writeAll(MM_STARTER.logPath, table.concat(LOG, "\n") .. "\n") end
end

local function verOk()
  local p = path("core_ver.lua"); if not p then L.verWhy = "core_ver.lua fehlt"; return false end
  local v = readLua(p)
  if v ~= BUILD then L.verWhy = "core_ver.lua passt nicht (" .. tostring(v) .. ")" end
  return v == BUILD
end

local function sim()
  local ok, v = pcall(system.getVersion)
  return ok and type(v) == "table" and v.simulation
end

-- core.lua -> core.luac (nur wenn core_ver.lua nicht zu diesem Starter passt). Ohne Zeilennummern (strip):
-- spart rund ein Viertel Speicher; Fehlermeldungen zeigen dann keine Zeile. Fuer Fehlersuche: Datei
-- debug.txt in den Ordner legen, dann laedt der Starter core.lua mit Zeilennummern.
local function compile()
  if sim() or not string.dump or verOk() then return end
  local src = path("core.lua"); if not src then return end
  local chunk = loadfile(src, "t"); if not chunk then return end
  local ok, bin = pcall(string.dump, chunk, true)
  chunk = nil
  if ok and type(bin) == "string" then
    local out = open(src .. "c", "wb") or open(src .. "c", "w")
    if out then
      local okW = pcall(out.write, out, bin); pcall(out.close, out)
      if okW then writeLua((src:gsub("core%.lua$", "core_ver.lua")), BUILD) end
    end
  end
  bin = nil
  collectgarbage("collect")
  log("core.luac erzeugt")
end

-- Einstellungen sichern ----------------------------------------------------------------------------------
-- Der Kern liest/schreibt ueber einen Stellvertreter fuer storage. Jedes write wird zusaetzlich in
-- einst_<Modell>[_<Quelle>].lua festgehalten. Liefert ein read nur leere Werte und gibt es die Datei,
-- liest der Kern ein zweites Mal aus der Datei. Kann der Kern nicht laden, schreibt write die Datei-Werte.
local ST = {}
local function realStorage() return storage end
local function stRead(k)
  local v
  if ST.play then
    ST.i = ST.i + 1
    local e = ST.play[ST.i]
    if e and e.k == tostring(k) then v = e.v else v = ST.byKey[tostring(k)] end
  else
    v = realStorage().read(k)
  end
  if ST.rec then ST.rec[#ST.rec + 1] = {k = tostring(k), v = v} end
  return v
end
local function stWrite(k, v)
  if ST.rec then ST.rec[#ST.rec + 1] = {k = tostring(k), v = v} end
  return realStorage().write(k, v)
end

local function slug(s) return (tostring(s or "modell"):gsub("[^%w%-]", "_")) end
local function backupPath(tag)
  local b = base(); if not b then return nil end
  local ok, m = pcall(model.name)
  return b .. "einst_" .. slug(ok and m or nil) .. (tag and ("_" .. slug(tag)) or "") .. ".lua"
end
local function esc(s) return (s:gsub("[%c\\]", function(c) return string.format("\\%03d", c:byte()) end)) end
local function unesc(s) return (s:gsub("\\(%d%d%d)", function(d) return string.char(tonumber(d)) end)) end
local function enc(v)
  local t = type(v)
  if v == nil then return "n" end
  if t == "boolean" then return v and "b1" or "b0" end
  if t == "number" then
    if math.type and math.type(v) == "integer" then return "i" .. string.format("%d", v) end
    return "d" .. string.format("%.17g", v)
  end
  if t == "string" then return "s" .. esc(v) end
  -- Quelle/Schalter: Kategorie, Mitglied, Optionen
  local okC, c = pcall(function() return v:category() end)
  local okM, m = pcall(function() return v:member() end)
  local okO, o = pcall(function() return v:options() end)
  if okC and okM and type(c) == "number" and type(m) == "number" then
    return string.format("q%d,%d,%d", c, m, (okO and type(o) == "number") and o or 0)
  end
  return "x"
end
local function dec(s)
  local c, r = s:sub(1, 1), s:sub(2)
  if c == "b" then return r == "1" end
  if c == "i" then return math.tointeger and math.tointeger(tonumber(r)) or tonumber(r) end
  if c == "d" then return tonumber(r) end
  if c == "s" then return unesc(r) end
  if c == "q" then
    local ca, me, op = r:match("^(%-?%d+),(%-?%d+),(%-?%d+)$")
    if ca then
      local ok, src = pcall(system.getSource, {category = tonumber(ca), member = tonumber(me), options = tonumber(op)})
      if ok then return src end
    end
  end
  return nil
end
local function saveBackup(tag, rec)
  local p = backupPath(tag); if not p or #rec == 0 then return end
  local out = {}
  for i, e in ipairs(rec) do out[i] = esc(e.k) .. "\t" .. enc(e.v) end
  local txt = table.concat(out, "\n") .. "\n"
  ST.last = ST.last or {}
  if ST.last[p] == txt then return end
  if writeLua(p, txt) then ST.last[p] = txt end
end
local function loadBackup(tag)
  local p = backupPath(tag); if not p then return nil end
  local txt = readLua(p) or readAll((p:gsub("%.lua$", ".txt")))   -- .txt: bis 31.12. (Starter vor 2.0.9)
  if not txt then return nil end
  local list, byKey = {}, {}
  for line in txt:gmatch("[^\n]+") do
    local k, v = line:match("^(.-)\t(.*)$")
    if k then
      k = unesc(k)
      local e = {k = k, v = dec(v)}
      list[#list + 1] = e
      if byKey[k] == nil then byKey[k] = e.v end
    end
  end
  if #list == 0 then return nil end
  return list, byKey
end

local function guardedRead(tag, fn, ...)
  ST.rec = {}
  local okR, r = pcall(fn, ...)
  local rec = ST.rec; ST.rec = nil
  if not okR then error(r, 0) end
  local empty = #rec > 0
  for _, e in ipairs(rec) do if e.v ~= nil then empty = false; break end end
  -- schon beim ersten erfolgreichen Lesen sichern, nicht erst wenn Ethos schreibt
  if not empty then saveBackup(tag, rec) end
  if empty then
    local list, byKey = loadBackup(tag)
    if list then
      ST.play, ST.i, ST.byKey = list, 0, byKey
      local ok2, e2 = pcall(fn, ...)
      ST.play = nil
      log(ok2 and ("Einstellungen aus Datei zurueckgeholt (" .. #list .. " Werte)") or ("Zurueckholen fehlgeschlagen: " .. tostring(e2)))
    end
  end
  return r
end
local function guardedWrite(tag, fn, ...)
  ST.rec = {}
  local okW, r = pcall(fn, ...)
  local rec = ST.rec; ST.rec = nil
  if not okW then error(r, 0) end
  saveBackup(tag, rec)
  return r
end
-- Kern nicht geladen: gespeicherte Werte nicht leeren, sondern die aus der Datei schreiben
local function keepWrite(tag)
  local list = loadBackup(tag)
  if not list then return end
  for _, e in ipairs(list) do pcall(realStorage().write, e.k, e.v) end
end

-- Kern laden -----------------------------------------------------------------------------------------------
local LIBS = {lcd = true, math = true, string = true, table = true, os = true, io = true, utf8 = true,
  model = true, form = true, coroutine = true, bit32 = true, debug = true}
-- Dateizugriffe der Kerne (Verdacht 31.12.: jedes io.open kostet am Sender viel Lua-Speicher, fehlende Dateien
-- werden von mehreren Widgets alle paar Sekunden unter mehreren Pfaden probiert). Der Stellvertreter merkt sich
-- fehlende Dateien 5 min lang (kein erneutes io.open) und haelt jedes Oeffnen fest, das mehr als 20 KB kostet.
local MISS = MM_STARTER.ioMiss or {}
MM_STARTER.ioMiss = MISS
local function jump(what, a, b)
  log(string.format("SPRUNG %s: %.0f -> %.0f KB (+%.0f)", what, a, b, b - a))
end
local function missing(key)
  local t = MISS[key]
  return t and now() >= t and now() - t < 300
end
local function ioOpen(p, mode)
  mode = mode or "r"
  local key, rd = tostring(p), mode:sub(1, 1) == "r"
  if rd and missing(key) then return nil, key .. ": fehlt" end
  local a = kb()
  local ok, h, e = pcall(io.open, p, mode)
  local b = kb()
  if b - a > 20 then jump("io.open " .. key .. " (" .. mode .. (ok and h and ", ok" or ", fehlt") .. ")", a, b) end
  if ok and h then
    MISS[key] = nil
    if mode ~= "r" then return h end
    -- "*a" der Kerne ueber readAll (mehrere Formate), alles andere direkt an die Datei
    local f = {}
    function f:read(fmt, ...)
      if fmt == "*a" or fmt == "a" then
        local t, why = readAll(p)
        if not t and why and not MM_STARTER.readWhy then MM_STARTER.readWhy = why; log("Lesen geht nicht: " .. key .. " " .. why) end
        return t or ""
      end
      return h:read(fmt or "l", ...)
    end
    function f:lines(...) return h:lines(...) end
    function f:seek(...) return h:seek(...) end
    function f:close() return h:close() end
    return f
  end
  if rd then MISS[key] = now() end
  return nil, ok and e or h
end
local function ioLoadfile(p, mode, env)
  local key = tostring(p)
  if missing(key) then return nil, key .. ": fehlt" end
  local a = kb()
  local f, e
  if env ~= nil then f, e = loadfile(p, mode, env) else f, e = loadfile(p, mode) end
  local b = kb()
  if b - a > 20 then jump("loadfile " .. key .. (f and " (ok)" or " (fehlt)"), a, b) end
  if not f and tostring(e):find("open") then MISS[key] = now() end
  return f, e
end

local function makeEnv()
  -- system: Registrierung abfangen, alles andere vom echten system
  local sp = {
    registerWidget = function(t) L.w = t end,
    registerSystemTool = function(t) L.w = t end,
    registerSource = function(t) L.s[t.key or t.name or "?"] = t end,
    registerSensor = function() end,
  }
  pcall(function() for k, v in pairs(system) do if sp[k] == nil then sp[k] = v end end end)
  setmetatable(sp, {__index = system})
  local stp = setmetatable({read = stRead, write = stWrite}, {__index = storage})
  local iop = setmetatable({open = ioOpen}, {__index = io})
  local env = {system = sp, storage = stp, io = iop, loadfile = ioLoadfile}
  -- haeufige Namen direkt in die Umgebung (schneller als der Umweg ueber __index)
  pcall(function()
    for k, v in pairs(_G) do
      local t = type(v)
      if env[k] == nil and (t == "function" or t == "number" or LIBS[k]) then env[k] = v end
    end
  end)
  return setmetatable(env, {__index = _G, __newindex = _G})
end

local function tryLoad(p, mode)
  local chunk, err = loadfile(p, mode, makeEnv())
  if not chunk then return false, err end
  return pcall(function()
    local M = chunk()
    if type(M) == "table" and M.init then M.init() end
    if not next(L.w) then error("Kern hat sich nicht registriert") end
  end)
end

local function loadCore()
  if L.core ~= nil then return L.core end
  L.core = false
  local before = live()
  local ok, e = pcall(function()
    local why = {}
    if not verOk() then why[#why + 1] = tostring(L.verWhy)
    elseif path("debug.txt") then why[#why + 1] = "debug.txt"
    else
      local bp = path("core.luac")
      if not bp then why[#why + 1] = "core.luac fehlt" end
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
    if #why > 0 then log(table.concat(why, "; ")) end
    return true
  end)
  local after = live()
  if not ok then
    L.err = tostring(e)
    if L.err:find("expected", 1, true) or L.err:find("near", 1, true) or L.err:find("unfinished", 1, true) then
      L.err = "core.lua ist beschaedigt, bitte neu kopieren. " .. L.err
    end
    log(string.format("FEHLER beim Laden: %s (vor %.0f KB)", L.err, before))
    if base() then writeAll(base() .. "starter.txt", L.err .. "\n") end
    return false
  end
  L.core = true
  L.loadT = now()
  log(string.format("Kern geladen (%s): vor %.0f KB, nach %.0f KB, Kern %.0f KB", L.mode, before, after, after - before))
  return true
end

-- Widget-Felder: erst beim ersten Aufruf laden
local function rawW(name)
  return function(w, ...)
    if not loadCore() then
      if name == "create" then return {} end
      if name == "write" then keepWrite(nil) end
      if name == "paint" and lcd then
        pcall(lcd.color, lcd.RGB and lcd.RGB(255, 80, 80) or 0)
        -- umbrechen, sonst ist der eigentliche Grund rechts abgeschnitten
        pcall(function()
          if FONT_S then lcd.font(FONT_S) end
          local wd = lcd.getWindowSize()
          local cw, ch = lcd.getTextSize("0")
          local n = math.max(20, math.floor((wd - 8) / math.max(1, cw)))
          local t, y = "Fehler " .. DIR .. ": " .. tostring(L.err):gsub("%c", " "), 4
          while #t > 0 do
            lcd.drawText(4, y, t:sub(1, n))
            t, y = t:sub(n + 1), y + ch + 2
          end
        end)
      end
      return name == "event" and false or nil
    end
    local f = L.w[name]
    if not f then return end
    if name == "read" then return guardedRead(nil, f, w, ...) end
    if name == "write" then return guardedWrite(nil, f, w, ...) end
    if name == "wakeup" then
      -- alle 10 s (fuer alle Starter gemeinsam): GC-Pause 120 erneut setzen (ein fremdes Skript koennte sie
      -- zurueckgestellt haben) und ab 1700 KB Rohwert einmal voll aufraeumen, bevor Ethos bei ~2 MB abbricht
      local t = now()
      if not MM_STARTER.gcT or t - MM_STARTER.gcT > 10 or t < MM_STARTER.gcT then
        MM_STARTER.gcT = t
        if not pcall(collectgarbage, "incremental", 120, 200) then pcall(collectgarbage, "setpause", 120) end
        local raw = kb()
        if raw > 1700 and raw > (MM_STARTER.lastLive or 0) * 1.1 then
          local lv = live()
          MM_STARTER.lastLive = lv
          log(string.format("Aufraeumen bei roh %.0f KB -> lebend %.0f KB", raw, lv))
        end
      end
    end
    if name == "wakeup" and L.loadT then
      -- Speicher nach 20 s und 60 s festhalten (lebend = nach vollem Aufraeumen)
      -- dann jede Minute (zeigt, ob der Speicher ohne Bedienung steigt)
      local t = now() - L.loadT
      L.nextM = L.nextM or 20
      if t > L.nextM then
        L.nextM = L.nextM < 60 and 60 or L.nextM + 60
        local raw = kb()
        -- Eintraege zaehlen: Registry (Ethos legt dort Verweise ab), _G
        local function count(t)
          local n = 0
          if type(t) == "table" then pcall(function() for _ in pairs(t) do n = n + 1 end end) end
          return n
        end
        local reg = (debug and debug.getregistry) and count(debug.getregistry()) or -1
        log(string.format("laufend %.0f s: roh %.0f KB, lebend %.0f KB, Registry %d, _G %d", t, raw, live(), reg, count(_G)))
      end
    end
    return f(w, ...)
  end
end
-- Quellen: laden den Kern beim ersten Aufruf
local function rawS(key, name)
  return function(...)
    if not loadCore() then
      if name == "write" then keepWrite(key) end
      return
    end
    local f = L.s[key] and L.s[key][name]
    if not f then return end
    if name == "read" then return guardedRead(key, f, ...) end
    if name == "write" then return guardedWrite(key, f, ...) end
    return f(...)
  end
end
-- Quellen, die ohne geladenen Kern selbst etwas Einfaches tun
local function rawI(key, name, idle)
  return function(...)
    if L.core then
      local f = L.s[key] and L.s[key][name]
      if f then return f(...) end
      return
    end
    return idle(...)
  end
end

-- Rueckgabewerte: Ethos raeumt sie bei wakeup offenbar nicht weg, jeder bleibt fuer immer auf dem Lua-Stapel liegen
-- (31.12.: 2 Werte pro wakeup -> +20/40/80/160/320 KB, Absturz). Darum gibt nur create (das Widget) und event
-- (verbraucht ja/nein) genau einen Wert zurueck, alles andere nichts -- egal was der Kern liefert.
local function W(name)
  local f = rawW(name)
  if name == "create" or name == "event" then
    return function(...) local r = f(...); return r end
  end
  return function(...) f(...) end
end
local function S(key, name)
  local f = rawS(key, name)
  return function(...) f(...) end
end
local function I(key, name, idle)
  local f = rawI(key, name, idle)
  return function(...) f(...) end
end

local function boot()
  if not pcall(collectgarbage, "incremental", 120, 200) then pcall(collectgarbage, "setpause", 120) end
  local raw = kb()
  log(string.format("Start: roh %.0f KB, lebend %.0f KB", raw, live()))
  pcall(compile)
  if not MM_STARTER.readTested and base() then
    MM_STARTER.readTested = true
    local t, why = readAll(base() .. "main.lua")
    log("Lesetest main.lua: " .. (t and ("Format " .. READERS[MM_STARTER.readFmt][1] .. ", " .. #t .. " Zeichen") or ("geht nicht, " .. tostring(why))))
  end
end
return {L = L, W = W, S = S, I = I, boot = boot, load = loadCore}
end
