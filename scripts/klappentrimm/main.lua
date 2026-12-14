-- @widget  Klappentrimm
-- @version 1.0
-- Klappentrimm fuer Ethos -- Vollbild-Widget: Hoehenruder-Kompensation einer Woelbklappen-Schar im Testflug erfliegen.
-- >>> BEGIN shared/active.lua
-- Shared Module: active.lua
-- Verbindlicher Sender-Grundsatz: „Nur das aktive Widget rechnet“
-- Verhindert CPU-Last und Varioton-Stottern durch inaktive Widgets auf anderen Ethos-Screens.
local MM_ACTIVE = {}

function MM_ACTIVE.isVisible()
  if not (lcd and lcd.isVisible) then return true end
  local ok, v = pcall(lcd.isVisible)
  return not ok or v ~= false
end

-- Entscheidet, ob ein Widget in diesem wakeup voll rechnen darf.
-- allowBackground: true nur fuer eng begrenzte Minimal-Pfade (z. B. laufender IGC-Mitschnitt / Dateispeicherung).
function MM_ACTIVE.shouldCompute(allowBackground)
  if MM_ACTIVE.isVisible() then return true end
  return allowBackground == true
end
-- <<< END shared/active.lua
-- >>> BEGIN shared/units.lua
-- Shared Module: units.lua
-- Einheitliche Geschwindigkeits-Einheitenerkennung (inkl. UNIT_KPH-Fix fuer Ethos)
-- und SM-GPS-Logger-3-Filter (schliesst 0522 "Flugrichtung" als Kurs konsequent aus).
local MM_UNITS = {}

MM_UNITS.KMH = 3.6
MM_UNITS.KN_TO_MS = 0.514444
MM_UNITS.MPH_TO_MS = 0.44704

-- Erkennt, ob eine Ethos-Einheitskonstante km/h bedeutet (inkl. UNIT_KPH / UNIT_KMH / _G-Scan).
local kmhCache
function MM_UNITS.isKmh(un)
  if un == nil then return false end
  if un == "km/h" or un == "kmh" or un == "kph" then return true end
  if not kmhCache then
    kmhCache = {}
    for _, nm in ipairs({"UNIT_KMH", "UNIT_KPH", "UNIT_KILOMETER_PER_HOUR", "UNIT_KM_PER_HOUR"}) do
      local c = rawget(_G, nm)
      if c ~= nil then kmhCache[c] = true end
    end
    for k, v in pairs(_G) do
      if type(k) == "string" and k:sub(1, 5) == "UNIT_" and type(v) == "number" then
        local ku = k:upper()
        if ku:find("KMH", 1, true) or ku:find("KPH", 1, true) or ku:find("KILOMETER", 1, true) then
          kmhCache[v] = true
        end
      end
    end
  end
  return kmhCache[un] == true
end

-- Wandelt einen Fahrt-Rohwert gemaess Quelle/Einheit sicher in m/s um.
-- airUnit: 1=auto, 2=km/h, 3=kn, 4=m/s, 5=mph
function MM_UNITS.speedToMs(v, src, airUnit)
  if type(v) ~= "number" then return nil end
  local u = airUnit or 1
  if u == 1 and src and src.unit then
    local ok, un = pcall(src.unit, src)
    if ok and un ~= nil then
      local function isC(name, txt)
        local c = rawget(_G, name)
        return (c ~= nil and un == c) or un == txt
      end
      if isC("UNIT_METER_PER_SECOND", "m/s") then u = 4
      elseif MM_UNITS.isKmh(un) then u = 2
      elseif isC("UNIT_MPH", "mph") then u = 5
      elseif isC("UNIT_KNOT", "kn") or isC("UNIT_KNOTS", "kt") or un == "kts" then u = 3
      else u = 2 end -- Ethos/SM-Logger Standard bei unbekanntem Einheits-Enum: km/h statt Knoten!
    else
      u = 2
    end
  elseif u == 1 then
    u = 2
  end
  if u == 2 then return v / MM_UNITS.KMH end
  if u == 3 then return v * MM_UNITS.KN_TO_MS end
  if u == 5 then return v * MM_UNITS.MPH_TO_MS end
  return v
end

-- Prueft, ob ein Sensorname der fehlerhafte SM-GPS-Logger-3 DIY-Wert 0522 ("Flugrichtung") ist.
function MM_UNITS.isInvalidSmCourseName(name)
  if type(name) ~= "string" then return false end
  local lo = name:lower()
  return lo:find("0522", 1, true) ~= nil or lo:find("flugrichtung", 1, true) ~= nil
end
-- <<< END shared/units.lua
-- >>> BEGIN shared/tek.lua
-- Shared Module: tek.lua
-- Einheitliches Lesen von scripts/tekkal/korrektur_<Modell>.txt und die TEK-/Fahrt-Korrektur daraus.
-- Die Datei schreibt die TEK-Kalibrierung: Zeilen key=Wert, tekX in Promille, tekLag in 0.1-s-Schritten, airK in
-- Promille (alt: erste Zeile "tekX;tekLag"), dazu der gelernte Vario-Faktor pro Modell (varioFactor, Standard 1.0).
-- SkyNavigator und Polarflug korrigieren damit die rohen Logger-Sensoren selbst (gleich wie die Quellen
-- "TEK korr." und "Fahrt korr." der TEK-Kalibrierung):
--   TEK korr.  = Logger-TEK + tekX/1000 * d(TAS^2/2g)/dt (0.1-s-Raster, lpf 0.25 s, um tekLag Schritte verzoegert)
--   Fahrt korr. = Logger-Fahrt * airK/1000
local MM_TEK = {}

MM_TEK.DIRS = {"/scripts/tekkal/", "scripts/tekkal/", "../tekkal/"}

function MM_TEK.clamp(x, lo, hi) if x < lo then return lo elseif x > hi then return hi end return x end

function MM_TEK.fileName(model)
  return "korrektur_" .. tostring(model or "Modell"):gsub("[^%w%-_]", "_") .. ".txt"
end

-- Rohwerte (Texte) der Datei: {tekX = "...", airK = "...", air = "Sensorname", ...}
function MM_TEK.parseRaw(text)
  text = tostring(text or "")
  local r = {}
  local a, b = text:match("^(%-?%d+);(%d+)")
  if a then r.tekX, r.tekLag = a, b end
  for k, v in text:gmatch("([%w]+)=([^\r\n]*)") do r[k] = v end
  return r
end

-- Korrekturwerte, begrenzt: tekX -500..500 Promille, tekLag 0..15 Schritte, airK 500..2000 Promille, varioFactor 0.5..1.8
function MM_TEK.values(r)
  r = r or {}
  return {tekX = MM_TEK.clamp(tonumber(r.tekX) or 0, -500, 500), tekLag = MM_TEK.clamp(tonumber(r.tekLag) or 0, 0, 15),
    airK = MM_TEK.clamp(tonumber(r.airK) or 1000, 500, 2000), varioFactor = MM_TEK.clamp(tonumber(r.varioFactor) or 1, 0.5, 1.8)}
end

-- Datei des Modells lesen. Liefert Werte (MM_TEK.values), Rohwerte und Pfad, oder nil ohne Datei.
function MM_TEK.read(model, dirs)
  if not (io and io.open) then return nil end
  local name = MM_TEK.fileName(model)
  for _, d in ipairs(dirs or MM_TEK.DIRS) do
    local ok, f = pcall(io.open, d .. name, "r")
    if ok and f then
      local okR, text = pcall(f.read, f, "*a")
      pcall(f.close, f)
      local raw = MM_TEK.parseRaw(okR and text or "")
      return MM_TEK.values(raw), raw, d .. name
    end
  end
  return nil
end

-- TEK-Korrektur: Aenderung der Bewegungsenergie aus der rohen wahren Fahrt (m/s) mitfuehren. Zustand in holder.tk.
MM_TEK.A = 1 - math.exp(-0.1 / 0.25)          -- lpf 0.25 s im 0.1-s-Raster
function MM_TEK.step(holder, dt, tasRaw)
  local s = holder.tk
  if not s then s = {acc = 0, ri = 0, r = {}}; holder.tk = s end
  s.acc = s.acc + dt
  if s.acc >= 0.1 then
    s.acc = s.acc - 0.1
    if s.acc > 0.1 then s.acc = 0 end
    local Es0, e = s.Es, tasRaw * tasRaw / 19.62
    s.Es = Es0 and (Es0 + MM_TEK.A * (e - Es0)) or e
    s.ri = s.ri % 16 + 1
    s.r[s.ri] = Es0 and (s.Es - Es0) / 0.1 or 0
  end
end

-- Korrektur in m/s, die zum rohen TEK-Vario addiert wird (K = MM_TEK.values)
function MM_TEK.corr(holder, K)
  local s = holder.tk
  if not (s and K and s.ri > 0) then return 0 end
  return K.tekX / 1000 * (s.r[(s.ri - K.tekLag - 1) % 16 + 1] or 0)
end

-- Vario mit dem gelernten Vario-Faktor des Modells (nur Messung/Rechnung, der Vario-Ton bleibt roh)
function MM_TEK.applyVario(varioRaw, varioFactor, tekCorr)
  if type(varioRaw) ~= "number" then return nil end
  local vf = (type(varioFactor) == "number" and varioFactor >= 0.5 and varioFactor <= 1.8) and varioFactor or 1.0
  return varioRaw * vf + (tekCorr or 0)
end

-- Lernt den Vario-Faktor aus Baro-Hoehenaenderung (dh) vs. integriertem Vario (intVario), z.B. im Einflug-Steigflug.
-- Schuetzt vor Ausreissern durch Mindest-Hoehenaenderung (>= 30 m) und Plausibilitaetsgrenzen (0.7..1.4).
function MM_TEK.estimateVarioFactor(dhMeters, integratedVarioMeters)
  if type(dhMeters) ~= "number" or type(integratedVarioMeters) ~= "number" then return nil end
  if math.abs(dhMeters) < 30 or math.abs(integratedVarioMeters) < 20 then return nil end
  if dhMeters * integratedVarioMeters <= 0 then return nil end
  local f = dhMeters / integratedVarioMeters
  if f < 0.70 or f > 1.40 then return nil end
  return f
end
-- <<< END shared/tek.lua
--
-- Idee (Konzept 14.12.2026, Christoph):
--   Ein Geber ("Speed-Schieber") laeuft linear ueber die Fahrt: -100 % = vMin, +100 % = vMax.
--   Zwei Ethos-Kurven ueber diesem Geber machen die Mischung, ganz ohne Lua im Steuerweg:
--     "KT Klappe" (Woelbklappen, Punkte aus der Klappenschar des Plane-Analyzers)
--     "KT Hoehe"  (Hoehenruder, Punkte alle 10 km/h, Startwerte aus der Schar relativ zu vRef)
--   Die Mischer legt man in Ethos selbst an (Quelle = Schieber, Kurve = KT Klappe / KT Hoehe).
--   Im Testflug fliegt man Punkt fuer Punkt und trimmt mit der normalen Hoehentrimmung. Das Widget merkt sich
--   pro Punkt die Trimmstellung, sobald das Modell eingetrimmt ist (Schieber auf dem Punkt, Knueppel neutral,
--   Fahrt 5 s innerhalb +-2 km/h der Soll-Fahrt). Am Boden schreibt UEBERNEHMEN (Konfiguration) die
--   Trimmung in die Punkte von KT Hoehe; danach Trimmung auf Mitte stellen.
-- Reglement: Die Klappe folgt nur dem Schieber des Piloten, die Fahrt stellt nie eine Klappe (keine Automatik).
--   Im Wettbewerb tragen allein die beiden Ethos-Kurven die Schar, dieses Widget muss dann nicht laufen.
-- Trimmung: Lua kann die Trimmung nur lesen. Gespeichert wird sie in % des Trimmwegs; in Kurven-% wird sie erst
--   beim Uebernehmen umgerechnet (Eichung in der Konfiguration: Trimmung verstellen, Ausgang Hoehenruder-Kanal).
-- Fahrt: SM GPS-Logger 3 (automatisch gesucht) oder Quelle von Hand; mit scripts/tekkal/korrektur_<Modell>.txt
--   wird die rohe Logger-Fahrt mit airK korrigiert (shared/tek.lua, gleich wie SkyNavigator und Polarflug).
-- Dateien (scripts/klappentrimm/): schar_<Modell>.lua (sonst schar.lua) = Klappenschar,
--   korr_<Modell>.txt = erflogene Trimmung pro Punkt, alt_<Modell>.txt = Kurve KT Hoehe vor dem letzten Schreiben.
-- Am Sender ungetestet (Curve:point, Trimm-Quelle, Kurven-Einheit): siehe Konfiguration "Pruefen".

local KMH = 3.6
local STORE_VER = 1
local DIRS = {"/scripts/klappentrimm/", "scripts/klappentrimm/", "../klappentrimm/", ""}
local NAME_K, NAME_H = "KT Klappe", "KT Hoehe"

-- Reihenfolge nur am Ende erweitern: Ethos-Storage arbeitet nach Aufrufreihenfolge.
local SOURCE_KEYS = {"sl", "st", "tr", "ch", "air"}
local NUM_DEFS = {
  {key = "dev",     def = 1},    -- 1 SM GPS-Logger 3 (Fahrt automatisch), 0 Fahrt von Hand
  {key = "airUnit", def = 1},    -- Fahrt von Hand: 1 automatisch, 2 km/h, 3 kn, 4 m/s
  {key = "vMin",    def = 45},   -- Schieber -100 % (km/h)
  {key = "vMax",    def = 155},  -- Schieber +100 % (km/h)
  {key = "step",    def = 10},   -- Abstand der Punkte von KT Hoehe (km/h)
  {key = "cap",     def = 20},   -- Fangbereich um die Punktmitte (0.1 % Schieberweg)
  {key = "stabS",   def = 5},    -- so lange ruhig = eingetrimmt (s)
  {key = "stabV",   def = 2},    -- erlaubte Abweichung von der Soll-Fahrt (km/h)
  {key = "kDeg",    def = 200},  -- Klappe: Grad bei 100 % (0.1 Grad)
  {key = "hDeg",    def = 200},  -- Hoehenruder: Grad bei 100 % (0.1 Grad)
  {key = "kSign",   def = 1},    -- 1 Grad positiv = Kurve positiv, 2 umgekehrt
  {key = "hSign",   def = 1},
  {key = "vRef",    def = 90},   -- Bezugsfahrt: dort ist KT Hoehe 0 (km/h)
  {key = "kPts",    def = 21},   -- Punkte von KT Klappe
  {key = "hW",      def = 100},  -- Mischer-Anteil von KT Hoehe auf den Hoehen-Kanal (%), negativ = umgekehrt
  {key = "trimG",   def = 0},    -- Eichung: Kanal-% pro Trimm-% x 1000 (0 = nicht geeicht)
  {key = "cUnit",   def = 1},    -- Kurvenwerte in Lua: 1 Prozent, 2 Zehntelprozent, 3 1024 = 100 %
  {key = "tones",   def = 1},    -- 1 Toene/Ansage ein, 2 aus
}

local function clamp(x, lo, hi) if x < lo then return lo elseif x > hi then return hi end return x end

local function validSource(s)
  if s and type(s) ~= "boolean" then return s end
  return nil
end

local function srcCall(s, m, ...)
  if not validSource(s) then return nil end
  local okF, f = pcall(function() return s[m] end)
  if not (okF and type(f) == "function") then return nil end
  local ok, v = pcall(f, s, ...)
  if ok then return v end
  return nil
end

local function isSet(s)
  if not validSource(s) then return false end
  local none = rawget(_G, "CATEGORY_NONE")
  if none ~= nil and srcCall(s, "category") == none then return false end
  local n = srcCall(s, "name")
  return not (n == "" or n == "---")
end

local function srcName(s)
  local n = isSet(s) and srcCall(s, "name")
  if type(n) == "string" then return (n:gsub("[\r\n]", " ")) end
  return ""
end

local function num(s)
  local v = isSet(s) and srcCall(s, "value")
  if type(v) == "number" then return v end
  return nil
end

-- Geber, Knueppel, Trimmung, Kanal in % (-100..100). Ethos liefert je nach Quelle -1024..1024 oder %.
local function pct(s)
  local v = num(s)
  if not v then return nil end
  local mx = srcCall(s, "maximum")
  if type(mx) == "number" and mx > 0 then
    if mx > 150 then return v / mx * 100 end
    return v
  end
  if math.abs(v) > 101 then return v / 10.24 end
  return v
end

local function currentModelName()
  if model and model.name then
    local ok, n = pcall(model.name)
    if ok and type(n) == "string" then return n end
  end
  return nil
end

local function fileTag(m) return tostring(m or currentModelName() or "Modell"):gsub("[^%w%-_]", "_") end

local function tone(f, ms)
  if system and system.playTone then pcall(system.playTone, math.floor(f), math.floor(ms), 0) end
end
local function haptic()
  if not (system and system.playHaptic) then return end
  if not pcall(system.playHaptic, 60, 0) then pcall(system.playHaptic, "-") end
end
local function sayKmh(v)
  if not (system and system.playNumber) then return end
  local u = rawget(_G, "UNIT_KPH") or rawget(_G, "UNIT_KMH") or rawget(_G, "UNIT_KILOMETER_PER_HOUR")
  if not pcall(system.playNumber, math.floor(v + 0.5), u, 0) then pcall(system.playNumber, math.floor(v + 0.5)) end
end

-- ---------------------------------------------------------------- Dateien

local function readText(name)
  if not (io and io.open) then return nil end
  for _, d in ipairs(DIRS) do
    local ok, f = pcall(io.open, d .. name, "r")
    if ok and f then
      local okR, t = pcall(f.read, f, "*a")
      pcall(f.close, f)
      return okR and tostring(t or "") or "", d .. name
    end
  end
  return nil
end

local function writeText(name, text)
  if not (io and io.open) then return false end
  for _, d in ipairs(DIRS) do
    local ok, f = pcall(io.open, d .. name, "w")
    if ok and f then
      pcall(f.write, f, text)
      pcall(f.close, f)
      return true
    end
  end
  return false
end

-- Klappenschar: return {punkte = {{v = km/h, k = Klappe Grad, h = Hoehe Grad}, ...}}
local function parseSchar(text)
  if type(text) ~= "string" then return nil end
  local ok, t = false, nil
  if load then
    local okL, fn = pcall(load, text, "schar", "t", {})
    if okL and fn then ok, t = pcall(fn) end
  end
  if not (ok and type(t) == "table") then return nil end
  local pts = {}
  for _, p in ipairs(t.punkte or t.points or t) do
    if type(p) == "table" then
      local v, k, h = tonumber(p.v or p[1]), tonumber(p.k or p[2]), tonumber(p.h or p[3])
      if v and k and h then pts[#pts + 1] = {v = v, k = k, h = h} end
    end
  end
  if #pts < 2 then return nil end
  table.sort(pts, function(a, b) return a.v < b.v end)
  return pts
end

local function loadSchar(m)
  local text, path = readText("schar_" .. fileTag(m) .. ".lua")
  if not text then text, path = readText("schar.lua") end
  local pts = parseSchar(text)
  if not pts then return nil, path end
  return pts, path
end

-- Wert der Schar bei Fahrt v (linear, an den Enden festgehalten); key "k" oder "h"
local function scharAt(pts, v, key)
  if v <= pts[1].v then return pts[1][key] end
  for i = 2, #pts do
    local a, b = pts[i - 1], pts[i]
    if v <= b.v then return a[key] + (v - a.v) / (b.v - a.v) * (b[key] - a[key]) end
  end
  return pts[#pts][key]
end

-- erflogene Trimmung: Zeilen "v=45;c=-1.25;n=3" (c in % Trimmweg, Mittel der letzten Messungen)
local function loadKorr(m)
  local text = readText("korr_" .. fileTag(m) .. ".txt")
  local r = {}
  if text then
    for v, c, n in text:gmatch("v=([%-%d%.]+);c=([%-%d%.]+);n=(%d+)") do
      r[math.floor(tonumber(v) + 0.5)] = {c = tonumber(c), n = tonumber(n)}
    end
  end
  return r
end

local function saveKorr(m, K)
  local keys = {}
  for v in pairs(K) do keys[#keys + 1] = v end
  table.sort(keys)
  local t = {"# Klappentrimm: erflogene Hoehentrimmung pro Punkt (c in % Trimmweg, n Messungen)"}
  for _, v in ipairs(keys) do
    local e = K[v]
    if e and e.n and e.n > 0 then t[#t + 1] = string.format("v=%d;c=%.2f;n=%d", v, e.c, e.n) end
  end
  writeText("korr_" .. fileTag(m) .. ".txt", table.concat(t, "\n") .. "\n")
end

-- ---------------------------------------------------------------- Kurven (Ethos)

local CU = {1, 10, 10.24}
local function cScale(w) return CU[w.cUnit or 1] or 1 end

local function curveGet(name, create)
  if not (model and model.getCurve) then return nil end
  local ok, c = pcall(model.getCurve, name)
  if ok and c then return c end
  if not (create and model.createCurve) then return nil end
  ok, c = pcall(model.createCurve)
  if not (ok and c) then return nil end
  pcall(c.name, c, name)
  return c
end

-- Index der Kurvenpunkte: 0 (wie model.getCurve) oder 1; beim ersten Lesen bestimmt
local IB = nil
local function pointRead(c, i)
  local ok, x, y = pcall(c.point, c, i - 1 + (IB or 0))
  if ok and type(x) == "number" and type(y) == "number" then return x, y end
  return nil
end

local function curveRead(w, c)
  if not c then return nil end
  local n = srcCall(c, "pointsCount")
  if type(n) ~= "number" or n < 2 then return nil end
  if IB == nil then
    IB = 0
    if not pointRead(c, 1) then IB = 1 end
  end
  local ys, sc = {}, cScale(w)
  for i = 1, n do
    local _, y = pointRead(c, i)
    if y == nil then return nil end
    ys[i] = y / sc
  end
  return ys
end

-- ys in % (-100..100), gleichmaessig ueber den Geber verteilt
local function curveWrite(w, c, ys)
  if not c then return false end
  local n = #ys
  if rawget(_G, "CURVE_TYPE_CUSTOM") then pcall(c.type, c, CURVE_TYPE_CUSTOM) end
  pcall(c.pointsCount, c, n)
  pcall(c.smooth, c, -1)
  local sc = cScale(w)
  if IB == nil then IB = 0 end
  for i = 1, n do
    local x = -100 + 200 * (i - 1) / (n - 1)
    pcall(c.point, c, i - 1 + IB, x * sc, clamp(ys[i], -100, 100) * sc)
  end
  local back = curveRead(w, c)
  if not back or #back ~= n then return false end
  for i = 1, n do if math.abs(back[i] - clamp(ys[i], -100, 100)) > 0.6 then return false end end
  return true
end

-- ---------------------------------------------------------------- Zustand

local S = nil

local function grid(w)
  local n = math.floor((w.vMax - w.vMin) / math.max(w.step, 1) + 0.5) + 1
  if n < 2 then n = 2 end
  local P = {}
  for i = 1, n do
    P[i] = {v = math.floor(w.vMin + (w.vMax - w.vMin) * (i - 1) / (n - 1) + 0.5), x = -100 + 200 * (i - 1) / (n - 1)}
  end
  return P
end

local function newState(w)
  local m = currentModelName()
  S = {model = m, P = grid(w), K = loadKorr(m), lockI = nil, stT = 0, ok = false, sample = nil,
    flying = false, lowT = 0, iasF = nil, slope = 0, trendT = 0, trend = 0, lastT = nil, msg = nil, saveT = 0,
    gridKey = w.vMin .. "/" .. w.vMax .. "/" .. w.step}
  S.schar, S.scharPath = loadSchar(m)
end

-- Sensor (nur Fahrt), wie TEK-Kalibrierung/Polarflug: AppID 0x0A00 mit Instanz 0..15, sonst Ethos-Name
local AIR_NAMES = {"Airspeed", "ASpd", "Fluggeschw.", "Fluggeschwindigkeit", "Air Speed"}
local function getTele(spec)
  if not (system and system.getSource) then return nil end
  local cat = rawget(_G, "CATEGORY_TELEMETRY_SENSOR") or rawget(_G, "CATEGORY_TELEMETRY")
  local ok, s
  if type(spec) == "number" then
    if not cat then return nil end
    ok, s = pcall(system.getSource, {category = cat, appId = spec})
  else
    if cat then ok, s = pcall(system.getSource, {category = cat, name = spec}) end
    if not (ok and isSet(s)) then ok, s = pcall(system.getSource, spec) end
  end
  if ok and isSet(s) then return s end
  return nil
end
local function findAir()
  for j = 0, 15 do local s = getTele(0x0A00 + j); if s then return s end end
  for _, n in ipairs(AIR_NAMES) do local s = getTele(n); if s then return s end end
  return nil
end

local function airSource(w)
  if (w.dev or 1) == 1 then return w.found end
  return w.air
end

-- Fahrt in km/h (IAS); Logger-Fahrt mit airK aus korrektur_<Modell>.txt (shared/tek.lua)
local function readIas(w)
  local s = airSource(w)
  local v = num(s)
  if not v then return nil end
  local ms = MM_UNITS.speedToMs(v, s, (w.dev or 1) == 1 and 1 or w.airUnit)
  if not ms then return nil end
  if (w.dev or 1) == 1 and w.korr then ms = ms * w.korr.airK / 1000 end
  return ms * KMH
end

local function sollAt(w, x) return w.vMin + (clamp(x, -100, 100) + 100) / 200 * (w.vMax - w.vMin) end

-- Trimm-% -> Kurven-% von KT Hoehe (nil ohne Eichung)
local function trimToCurve(w, c)
  if not w.trimG or w.trimG == 0 or not w.hW or w.hW == 0 then return nil end
  return c * w.trimG / 1000 * 100 / w.hW
end
-- Kurven-% -> Grad Hoehenruder
local function curveToDeg(w, y) return y / 100 * (w.hDeg / 10) * (w.hSign == 2 and -1 or 1) end

local function korrOf(v) return S and S.K[v] end

-- ---------------------------------------------------------------- Messung (jedes wakeup)

local function step(w, now)
  if not S or S.model ~= currentModelName() then newState(w) end
  local s = S
  local key = w.vMin .. "/" .. w.vMax .. "/" .. w.step
  if s.gridKey ~= key then s.P, s.gridKey = grid(w), key end
  local dt = s.lastT and clamp(now - s.lastT, 0, 1) or 0
  s.lastT = now

  s.x, s.stick, s.trim, s.ias = pct(w.sl), pct(w.st), pct(w.tr), readIas(w)
  s.hasAir = s.ias ~= nil

  -- am Boden / im Flug
  if s.ias then
    if s.ias > 25 then s.flying, s.lowT = true, 0
    elseif s.ias < 15 then
      s.lowT = s.lowT + dt
      if s.lowT >= 5 then s.flying = false end
    end
    if s.iasF then
      local prev = s.iasF
      s.iasF = prev + (1 - math.exp(-dt / 1.0)) * (s.ias - prev)
      if dt > 0 then s.slope = s.slope + (1 - math.exp(-dt / 1.5)) * ((s.iasF - prev) / dt - s.slope) end
    else s.iasF = s.ias end
  end

  -- Punkt am Schieber
  local P = s.P
  if not s.x then s.lockI, s.state = nil, "nosl"; return end
  local best, bi = 1e9, 1
  for i = 1, #P do local d = math.abs(s.x - P[i].x); if d < best then best, bi = d, i end end
  s.near, s.off = bi, s.x - P[bi].x
  s.soll = sollAt(w, s.x)
  local lock = math.abs(s.off) <= (w.cap or 20) / 10
  if lock and s.lockI ~= bi then
    s.lockI, s.stT, s.ok, s.sample, s.trendT = bi, 0, false, nil, 0
    if (w.tones or 1) == 1 then haptic(); tone(1200, 60); if s.flying then sayKmh(P[bi].v) end end
  elseif not lock and s.lockI then
    s.lockI, s.stT, s.ok, s.sample = nil, 0, false, nil
  end
  if not lock then s.state = "frei"; return end

  local neutral = s.stick == nil or math.abs(s.stick) <= 5
  local dv = s.ias and (s.ias - s.soll) or nil
  if not s.flying or not s.ias then s.state, s.stT = (s.ias and "boden" or "nofahrt"), 0; return end
  if not neutral then s.state, s.stT, s.trendT = "kn", 0, 0; return end
  if dv and math.abs(dv) <= (w.stabV or 2) and math.abs(s.slope) < 0.6 then
    s.stT = s.stT + dt
  else
    s.stT = 0
  end
  -- Richtung: Fahrt laeuft hands-off weg
  if math.abs(s.slope) >= 0.5 then
    if s.trend ~= (s.slope > 0 and 1 or -1) then s.trend, s.trendT = (s.slope > 0 and 1 or -1), 0 end
    s.trendT = s.trendT + dt
  else
    s.trend, s.trendT = 0, 0
  end

  if s.stT >= (w.stabS or 5) and s.trim then
    -- eingetrimmt: Trimmstellung fuer diesen Punkt merken (waehrend es ruhig bleibt, laufend nachfuehren)
    local v = P[bi].v
    local e = s.K[v] or {c = 0, n = 0}
    -- gleitendes Mittel ueber die letzten 5 Messungen; eine Messung = ein ruhiger Abschnitt
    if not s.sample then
      s.sample = {c0 = e.c, k = math.min(e.n, 4)}
      e.n = e.n + 1
      if (w.tones or 1) == 1 then tone(1500, 80); tone(1900, 80); haptic() end
    end
    e.c = (s.sample.c0 * s.sample.k + s.trim) / (s.sample.k + 1)
    s.K[v] = e
    s.ok = true
    s.state = "ok"
    if now - s.saveT >= 2 then s.saveT = now; saveKorr(s.model, s.K) end
  elseif s.ok and s.stT == 0 then
    s.ok, s.sample = false, nil
    s.state = "ein"
  elseif s.trendT >= 3 then
    s.state = s.trend < 0 and "tiefe" or "hoehe"
  else
    s.state = "ein"
  end
end

-- ---------------------------------------------------------------- Konfig-Aktionen

-- Startwerte der Kurven aus der Schar (Kurven-% je Punkt)
local function scharCurves(w, pts)
  local ks, hs = {}, {}
  local nk = clamp(w.kPts or 21, 2, 41)
  local ksg, hsg = (w.kSign == 2 and -1 or 1), (w.hSign == 2 and -1 or 1)
  for i = 1, nk do
    local v = w.vMin + (w.vMax - w.vMin) * (i - 1) / (nk - 1)
    ks[i] = ksg * scharAt(pts, v, "k") / (w.kDeg / 10) * 100
  end
  local h0 = scharAt(pts, w.vRef, "h")
  for i, p in ipairs(grid(w)) do hs[i] = hsg * (scharAt(pts, p.v, "h") - h0) / (w.hDeg / 10) * 100 end
  return ks, hs
end

local function backupH(w)
  local c = curveGet(NAME_H, false)
  local ys = curveRead(w, c)
  if not ys then return end
  local t = {}
  for i, y in ipairs(ys) do t[i] = string.format("%.2f", y) end
  writeText("alt_" .. fileTag() .. ".txt", table.concat(t, ";") .. "\n")
end

local function createCurves(w)
  local pts = S and S.schar
  if not pts then return "Keine Klappenschar (schar_" .. fileTag() .. ".lua oder schar.lua)" end
  local ks, hs = scharCurves(w, pts)
  backupH(w)
  local okK = curveWrite(w, curveGet(NAME_K, true), ks)
  local okH = curveWrite(w, curveGet(NAME_H, true), hs)
  if okK and okH then return string.format("Angelegt: %s %d Punkte, %s %d Punkte", NAME_K, #ks, NAME_H, #hs) end
  return "NICHT sicher geschrieben (" .. (okK and "" or NAME_K .. " ") .. (okH and "" or NAME_H) .. "): Kurven in Ethos pruefen"
end

local function takeOver(w)
  if not S then return "Noch nichts gemessen" end
  if S.flying then return "Nur am Boden" end
  if not w.trimG or w.trimG == 0 then return "Zuerst Trimmung eichen" end
  local c = curveGet(NAME_H, false)
  local ys = curveRead(w, c)
  if not ys then return "Kurve " .. NAME_H .. " nicht gefunden: zuerst KURVEN ANLEGEN" end
  local P = S.P
  if #ys ~= #P then return string.format("%s hat %d Punkte, Fahrtbereich %d: Kurven neu anlegen", NAME_H, #ys, #P) end
  backupH(w)
  local n = 0
  for i, p in ipairs(P) do
    local e = S.K[p.v]
    if e and e.n > 0 then ys[i] = ys[i] + (trimToCurve(w, e.c) or 0); n = n + 1 end
  end
  if n == 0 then return "Noch kein Punkt erflogen" end
  if not curveWrite(w, c, ys) then return "Schreiben NICHT bestaetigt: Kurve in Ethos pruefen, Messungen bleiben" end
  S.K = {}
  saveKorr(S.model, S.K)
  return string.format("%d Punkte in %s uebernommen. Jetzt Hoehentrimmung auf MITTE stellen!", n, NAME_H)
end

local function undoH(w)
  local text = readText("alt_" .. fileTag() .. ".txt")
  if not text then return "Keine Sicherung vorhanden" end
  local ys = {}
  for y in text:gmatch("([%-%d%.]+)") do ys[#ys + 1] = tonumber(y) end
  if #ys < 2 then return "Sicherung leer" end
  if curveWrite(w, curveGet(NAME_H, true), ys) then return "Kurve " .. NAME_H .. " zurueckgesetzt" end
  return "Zuruecksetzen NICHT bestaetigt"
end

-- ---------------------------------------------------------------- Widget

local function create()
  local w = {lastInv = 0}
  for _, d in ipairs(NUM_DEFS) do w[d.key] = d.def end
  return w
end

local function wakeup(w)
  if not MM_ACTIVE.shouldCompute(false) then return end
  local now = os.clock()
  if (w.dev or 1) == 1 and (not w.found or now - (w.findT or -99) > (w.found and 30 or 10)) then
    w.findT = now
    w.found = findAir()
  end
  if not w.korrT or now - w.korrT > 30 then
    w.korrT = now
    w.korr = MM_TEK.read(currentModelName())
  end
  step(w, now)
  if now - w.lastInv >= 0.3 then w.lastInv = now; lcd.invalidate() end
end

-- ---------------------------------------------------------------- Zeichnen

local C = {}
local function colors()
  local rgb = lcd.RGB
  C.BG, C.TXT, C.DIM, C.DG = rgb(0, 0, 0), rgb(235, 235, 235), rgb(150, 150, 150), rgb(60, 60, 60)
  C.GN, C.YE, C.RD, C.BL, C.CY = rgb(40, 200, 90), rgb(240, 190, 40), rgb(230, 70, 60), rgb(30, 110, 200), rgb(40, 170, 230)
  C.HEAD, C.CELL, C.OKC = rgb(25, 25, 25), rgb(30, 30, 30), rgb(20, 70, 40)
end

local function txt(x, y, s, font, col, align)
  lcd.font(font)
  lcd.color(col)
  local tw = 0
  if align then tw = lcd.getTextSize(s) end
  if align == "r" then x = x - tw elseif align == "c" then x = x - tw / 2 end
  lcd.drawText(math.floor(x), math.floor(y), s)
end

local function fh(font) lcd.font(font); local _, h = lcd.getTextSize("0"); return h end

local function bigFont(maxH)
  for _, f in ipairs({FONT_XXL, FONT_XL, FONT_L, FONT_STD}) do
    if f and fh(f) <= maxH then return f end
  end
  return FONT_STD
end

local function cellLabel(w, v)
  local e = korrOf(v)
  if not (e and e.n > 0) then return nil end
  local y = trimToCurve(w, e.c)
  if y then return string.format("%+.1f\194\176", curveToDeg(w, y)) end
  return string.format("%+.0fT", e.c)
end

local function strip(w, Wd, y0, hh)
  local s = S
  local P = s.P
  local cw = (Wd - 12) / #P
  local fS = fh(FONT_S)
  for i, p in ipairs(P) do
    local x = 6 + (i - 1) * cw
    local cur = (s.lockI == i)
    local near = (not s.lockI and s.near == i)
    local lab = cellLabel(w, p.v)
    local fill = cur and C.BL or (lab and C.OKC or C.CELL)
    lcd.color(fill)
    lcd.drawFilledRectangle(math.floor(x + 1), y0, math.floor(cw - 2), hh)
    if near then lcd.color(C.BL); lcd.drawRectangle(math.floor(x + 1), y0, math.floor(cw - 2), hh, 2) end
    txt(x + cw / 2, y0 + 2, tostring(p.v), FONT_S, C.TXT, "c")
    local sub = cur and "jetzt" or (near and "fangen" or (lab or "-"))
    if cur and lab then sub = lab end
    if hh >= 2 * fS + 2 then txt(x + cw / 2, y0 + 2 + fS, sub, FONT_XS, lab and C.GN or C.DIM, "c") end
  end
end

local STATE = {
  nosl    = {"GEBER FEHLT", "Konfiguration: Klappen-Schieber waehlen", "DG"},
  frei    = {"NICHT EINGERASTET", "Schieber zwischen zwei Punkten: Widget lernt nichts", "DG"},
  nofahrt = {"FAHRT FEHLT", "Konfiguration: Sensor pruefen", "YE"},
  boden   = {"AM BODEN", "Lernt erst im Flug (ueber 25 km/h)", "DG"},
  kn      = {"KNUEPPEL LOSLASSEN", "Hoehenknueppel nicht in der Mitte", "YE"},
  ein     = {"EINFLIEGEN", "Fahrt halten, hands-off", "DG"},
  tiefe   = {"MEHR TIEFE", "Fahrt faellt hands-off: zu viel Hoehe getrimmt", "YE"},
  hoehe   = {"MEHR HOEHE", "Fahrt steigt hands-off: zu viel Tiefe getrimmt", "YE"},
  ok      = {"STABIL", "eingetrimmt, Trimmung fuer diesen Punkt gespeichert", "GN"},
}

local function paintFlight(w, Wd, Hd, top)
  local s = S
  local fS, fXS = fh(FONT_S), fh(FONT_XS)
  local stripH = math.max(2 * fS + 6, math.floor(Hd * 0.15))
  local bandH = math.max(2 * fS + 10, math.floor(Hd * 0.19))
  local yStrip = Hd - stripH - 4
  local yBand = yStrip - bandH - 10
  local area = yBand - top - 4
  local fBig = bigFont(math.floor(area * 0.5))
  local bH = fh(fBig)
  local y1 = top + 4
  local P = s.P
  local pi = s.lockI or s.near or 1
  -- links: Soll
  txt(10, y1, "SOLL km/h", FONT_XS, C.DIM)
  txt(10, y1 + fXS, s.soll and string.format("%.0f", s.soll) or "--", fBig, C.TXT)
  local yL = y1 + fXS + bH + 2
  if s.schar and s.soll then
    local k = scharAt(s.schar, s.soll, "k")
    local h = scharAt(s.schar, s.soll, "h") - scharAt(s.schar, w.vRef, "h")
    txt(10, yL, string.format("Klappe %+.1f\194\176", k), FONT_S, C.TXT)
    txt(10, yL + fS, string.format("Hoehe ber. %+.1f\194\176", h), FONT_S, C.TXT)
  end
  -- Mitte: Fahrt ist + Abweichung
  local cx = Wd / 2
  txt(cx, y1, "FAHRT IST", FONT_XS, C.DIM, "c")
  local dv = (s.ias and s.soll) and (s.ias - s.soll) or nil
  local col = C.DIM
  if dv then col = math.abs(dv) <= (w.stabV or 2) and C.GN or (math.abs(dv) <= 5 and C.YE or C.RD) end
  txt(cx, y1 + fXS, s.ias and string.format("%.0f", s.ias) or "--", fBig, col, "c")
  local bw, by = math.floor(Wd * 0.32), y1 + fXS + bH + 6
  local bx0 = math.floor(cx - bw / 2)
  lcd.color(C.DG); lcd.drawRectangle(bx0, by, bw, 14)
  local sc = bw / 20
  lcd.color(C.OKC); lcd.drawFilledRectangle(math.floor(cx - (w.stabV or 2) * sc), by + 1, math.floor(2 * (w.stabV or 2) * sc), 12)
  lcd.color(C.DIM); lcd.drawLine(math.floor(cx), by - 3, math.floor(cx), by + 16)
  if dv then
    local px = math.floor(cx + clamp(dv, -10, 10) * sc)
    lcd.color(col); lcd.drawFilledRectangle(px - 3, by - 4, 7, 20)
    txt(cx, by + 17, string.format("%+.0f km/h", dv), FONT_XS, col, "c")
  end
  -- rechts: Korrektur des Punkts
  local rx = Wd - 10
  local p = P[pi]
  txt(rx, y1, "TRIMM PUNKT " .. tostring(p.v), FONT_XS, C.DIM, "r")
  local e = korrOf(p.v)
  local nowT = s.trim and string.format("%+.0f %%", s.trim) or "--"
  txt(rx, y1 + fXS, nowT, FONT_XL, C.TXT, "r")
  local yR = y1 + fXS + fh(FONT_XL)
  txt(rx, yR, e and e.n > 0 and string.format("gespeichert %s  (%dx)", cellLabel(w, p.v), e.n) or "noch nicht erflogen", FONT_XS, C.DIM, "r")
  local neutral = s.stick == nil or math.abs(s.stick) <= 5
  txt(rx, yR + fXS + 2, neutral and "Knueppel neutral" or "Knueppel nicht neutral", FONT_XS, neutral and C.GN or C.YE, "r")
  if not w.trimG or w.trimG == 0 then txt(rx, yR + 2 * fXS + 4, "Trimm nicht geeicht", FONT_XS, C.YE, "r") end
  -- Band: Zustand + Feinzeiger
  local st = STATE[s.state or "frei"] or STATE.frei
  local bc = C[st[3]]
  lcd.color(bc); lcd.drawFilledRectangle(6, yBand, Wd - 12, bandH)
  local tc = (st[3] == "DG") and C.TXT or C.BG
  local fBand = bigFont(math.floor(bandH * 0.55))
  txt(18, yBand + 3, st[1] .. (s.state == "ok" and "  \226\156\147" or ""), fBand, tc)
  txt(18, yBand + bandH - fXS - 4, st[2], FONT_XS, tc)
  if s.off then
    local sx1, sw = Wd - 20, math.floor(Wd * 0.26)
    local sx0, sy = sx1 - sw, yBand + 6
    local scx, ssc = sx0 + sw / 2, sw / 16
    local lock = s.lockI ~= nil
    lcd.color(C.BG); lcd.drawFilledRectangle(sx0, sy, sw, 16)
    lcd.color(lock and C.OKC or C.DG)
    local capW = (w.cap or 20) / 10 * ssc
    lcd.drawFilledRectangle(math.floor(scx - capW), sy + 1, math.floor(2 * capW), 14)
    lcd.color(C.TXT); lcd.drawLine(math.floor(scx), sy, math.floor(scx), sy + 15)
    local mx = math.floor(scx + clamp(s.off, -8, 8) * ssc)
    lcd.color(lock and C.GN or C.YE); lcd.drawFilledCircle(mx, sy + 8, 5)
    local lab
    if lock then lab = "auf Punkt " .. tostring(P[s.lockI].v)
    elseif s.off > 0 then lab = string.format("< %.0f %% Richtung langsam", s.off)
    else lab = string.format("%.0f %% Richtung schnell >", -s.off) end
    txt(sx1, sy + 20, lab, FONT_XS, tc, "r")
  end
  strip(w, Wd, yStrip, stripH)
end

local function paintGround(w, Wd, Hd, top)
  local s = S
  local fXS, fS = fh(FONT_XS), fh(FONT_S)
  local P = s.P
  local rows = #P
  local rowH = math.max(fXS, math.floor((Hd - top - 2 * fS - 16) / (rows + 1)))
  local font = rowH >= fS and FONT_S or FONT_XS
  local cols = {10, 70, 150, 230, 310}
  local heads = {"km/h", "Klappe", "H ber.", "Korr.", "H neu"}
  for i, h in ipairs(heads) do txt(cols[i], top + 2, h, font, C.DIM) end
  local done = 0
  local h0 = s.schar and scharAt(s.schar, w.vRef, "h") or 0
  local pts = {}
  for i, p in ipairs(P) do
    local y = top + 2 + i * rowH
    local e = korrOf(p.v)
    local has = e and e.n > 0
    if has then done = done + 1 end
    local cc = has and C.TXT or C.DIM
    txt(cols[1], y, tostring(p.v), font, cc)
    if s.schar then
      local hb = scharAt(s.schar, p.v, "h") - h0
      txt(cols[2], y, string.format("%+.1f\194\176", scharAt(s.schar, p.v, "k")), font, cc)
      txt(cols[3], y, string.format("%+.1f\194\176", hb), font, cc)
      if has then
        local yc = trimToCurve(w, e.c)
        local dd = yc and curveToDeg(w, yc)
        txt(cols[4], y, cellLabel(w, p.v), font, C.GN)
        if dd then txt(cols[5], y, string.format("%+.1f\194\176", hb + dd), font, C.TXT); pts[#pts + 1] = {p.v, dd} end
      else
        txt(cols[4], y, "-", font, C.DIM); txt(cols[5], y, "offen", font, C.YE)
      end
    elseif has then
      txt(cols[4], y, cellLabel(w, p.v), font, C.GN)
    end
  end
  -- Grafik Korrektur ueber Fahrt
  local gx0, gx1, gy0, gy1 = 400, Wd - 10, top + 4, Hd - 2 * fS - 14
  if gx1 - gx0 > 120 then
    lcd.color(C.DG); lcd.drawRectangle(gx0, gy0, gx1 - gx0, gy1 - gy0)
    txt(gx0 + 6, gy0 + 3, "Korrektur Hoehe ueber Fahrt", FONT_XS, C.DIM)
    local mid = (gy0 + gy1) / 2
    lcd.drawLine(gx0, math.floor(mid), gx1, math.floor(mid))
    local mx = 0.5
    for _, q in ipairs(pts) do mx = math.max(mx, math.abs(q[2])) end
    local X = function(v) return gx0 + 10 + (v - w.vMin) / math.max(w.vMax - w.vMin, 1) * (gx1 - gx0 - 20) end
    local Y = function(d) return mid - d / mx * (gy1 - gy0) * 0.4 end
    txt(gx0 + 4, Y(mx) - fXS / 2, string.format("%+.1f\194\176", mx), FONT_XS, C.DIM)
    lcd.color(C.GN)
    for i, q in ipairs(pts) do
      lcd.drawFilledCircle(math.floor(X(q[1])), math.floor(Y(q[2])), 3)
      if i > 1 then lcd.drawLine(math.floor(X(pts[i - 1][1])), math.floor(Y(pts[i - 1][2])), math.floor(X(q[1])), math.floor(Y(q[2]))) end
    end
  end
  lcd.color(C.HEAD); lcd.drawFilledRectangle(0, Hd - 2 * fS - 10, Wd, 2 * fS + 10)
  txt(10, Hd - 2 * fS - 6, string.format("%d von %d Punkten erflogen.", done, rows), FONT_S, C.TXT)
  txt(10, Hd - fS - 4, "Uebernehmen: Konfiguration oeffnen, IN KURVE H UEBERNEHMEN", FONT_XS, C.DIM)
end

local function paint(w)
  local Wd, Hd = lcd.getWindowSize()
  colors()
  lcd.color(C.BG); lcd.drawFilledRectangle(0, 0, Wd, Hd)
  if not S then step(w, os.clock()) end
  local s = S
  local hh = fh(FONT_S) + 6
  lcd.color(C.HEAD); lcd.drawFilledRectangle(0, 0, Wd, hh)
  txt(6, 3, "TEST", FONT_S, C.YE)
  txt(70, 3, "KLAPPENTRIMM  " .. tostring(s.model or ""), FONT_S, C.CY)
  local right = s.flying and string.format("Punkt %d / %d", s.lockI or s.near or 0, #s.P) or "AM BODEN"
  if not s.schar then right = "KEINE SCHAR" end
  txt(Wd - 6, 3, right, FONT_S, s.schar and C.DIM or C.YE, "r")
  if s.flying or not s.hasAir then paintFlight(w, Wd, Hd, hh) else paintGround(w, Wd, Hd, hh) end
end

-- ---------------------------------------------------------------- Konfiguration

local function line(label, text)
  local l = form.addLine(label)
  form.addStaticText(l, form.getFieldSlots and form.getFieldSlots(l)[0] or nil, text)
end

local function addNum(w, label, k, lo, hi, dec)
  local l = form.addLine(label)
  local f = form.addNumberField(l, nil, lo, hi, function() return w[k] end, function(v) w[k] = v; S = nil end)
  if dec and f and f.decimals then pcall(f.decimals, f, dec) end
  return f
end

local function addSrc(w, label, k)
  local l = form.addLine(label)
  return form.addSourceField(l, nil, function() return w[k] end, function(v) w[k] = v end)
end

local function addCh(w, label, k, list)
  local l = form.addLine(label)
  return form.addChoiceField(l, nil, list, function() return w[k] end, function(v) w[k] = v; S = nil end)
end

local function redraw(w, cfg)
  if form.clear then pcall(form.clear); cfg(w) end
end

local function configure(w)
  if not S then step(w, os.clock()) end
  local function again() redraw(w, configure) end
  w.msg = w.msg or ""

  form.addLine("SENSOREN")
  local l = form.addLine("Fahrt-Sensor")
  form.addChoiceField(l, nil, {{"SM GPS-Logger 3", 1}, {"Manuell", 0}}, function() return w.dev or 1 end,
    function(v) w.dev = v; w.found = (v == 1) and findAir() or nil; again() end)
  if (w.dev or 1) == 1 then
    w.found = w.found or findAir()
    line("  Airspeed", w.found and srcName(w.found) or "fehlt (Logger angeschlossen?)")
    w.korr = MM_TEK.read(currentModelName())
    line("  Korrektur", w.korr and string.format("Fahrt x%.3f (TEK-Kalibrierung)", w.korr.airK / 1000) or "keine (korrektur_<Modell>.txt)")
  else
    addSrc(w, "  Fahrt", "air")
    addCh(w, "  Fahrt: Einheit", "airUnit", {{"Automatisch", 1}, {"km/h", 2}, {"Knoten", 3}, {"m/s", 4}})
  end
  addSrc(w, "Klappen-Schieber (Speed-Regler)", "sl")
  addSrc(w, "Hoehenknueppel", "st")
  addSrc(w, "Hoehentrimmung", "tr")
  addSrc(w, "Hoehenruder-Kanal (Eichung)", "ch")

  form.addLine("FAHRTBEREICH")
  addNum(w, "Schieber -100 % = km/h", "vMin", 10, 300)
  addNum(w, "Schieber +100 % = km/h", "vMax", 20, 400)
  addNum(w, "Punkte KT Hoehe alle km/h", "step", 2, 50)
  addNum(w, "Fangbereich +- (0.1 %)", "cap", 5, 100)
  addNum(w, "Stabil nach (s)", "stabS", 2, 30)
  addNum(w, "Stabil innerhalb +- km/h", "stabV", 1, 10)

  form.addLine("KLAPPENSCHAR")
  local s = S
  if s and s.schar then
    line("  Datei", string.format("%s: %d Punkte, %d..%d km/h", tostring(s.scharPath or "?"), #s.schar,
      math.floor(s.schar[1].v + 0.5), math.floor(s.schar[#s.schar].v + 0.5)))
  else
    line("  Datei", "fehlt: scripts/klappentrimm/schar_" .. fileTag() .. ".lua oder schar.lua")
  end
  addNum(w, "Klappe: Grad bei 100 % (0.1)", "kDeg", 10, 900)
  addCh(w, "Klappe: Richtung", "kSign", {{"normal", 1}, {"umgekehrt", 2}})
  addNum(w, "Hoehe: Grad bei 100 % (0.1)", "hDeg", 10, 900)
  addCh(w, "Hoehe: Richtung", "hSign", {{"normal", 1}, {"umgekehrt", 2}})
  addNum(w, "Bezugsfahrt (KT Hoehe = 0)", "vRef", 10, 400)
  addNum(w, "Punkte KT Klappe", "kPts", 3, 41)
  addCh(w, "Kurvenwerte in Lua", "cUnit", {{"Prozent", 1}, {"Zehntelprozent", 2}, {"1024 = 100 %", 3}})
  if s and s.schar then
    local ks, hs = scharCurves(w, s.schar)
    line("  Pruefen in Ethos", string.format("%s P1 %+.1f %%, %s P1 %+.1f %%", NAME_K, ks[1], NAME_H, hs[1]))
    local over = 0
    for _, y in ipairs(ks) do over = math.max(over, math.abs(y)) end
    for _, y in ipairs(hs) do over = math.max(over, math.abs(y)) end
    if over > 100 then line("  ACHTUNG", string.format("bis %.0f %%: Grad bei 100 %% erhoehen, sonst abgeschnitten", over)) end
  end
  l = form.addLine("Kurven aus Schar anlegen")
  form.addTextButton(l, nil, w.armK and "WIRKLICH?" or "ANLEGEN", function()
    if not w.armK then w.armK = true
    else w.armK = false; w.msg = createCurves(w) end
    again()
  end)

  form.addLine("TRIMMUNG EICHEN (am Boden)")
  line("  jetzt", string.format("Trimm %s, Kanal %s", s and s.trim and string.format("%+.1f %%", s.trim) or "--",
    pct(w.ch) and string.format("%+.1f %%", pct(w.ch)) or "--"))
  line("  Eichung", (w.trimG and w.trimG ~= 0) and string.format("%.3f Kanal-%% pro Trimm-%%", w.trimG / 1000) or "nicht geeicht")
  l = form.addLine(w.calA and "2. Trimm mind. 10 Klicks verstellen" or "1. Knueppel und Schieber ruhig")
  form.addTextButton(l, nil, w.calA and "PUNKT B" or "PUNKT A", function()
    local t, c = pct(w.tr), pct(w.ch)
    if not (t and c) then w.msg = "Trimmung und Hoehenruder-Kanal waehlen"; w.calA = nil
    elseif not w.calA then w.calA = {t, c}; w.msg = "Punkt A gemerkt"
    else
      local dt = t - w.calA[1]
      if math.abs(dt) < 2 then w.msg = "Trimmung zu wenig verstellt"
      else w.trimG = math.floor((c - w.calA[2]) / dt * 1000 + 0.5); w.msg = "Geeicht" end
      w.calA = nil
    end
    again()
  end)

  form.addLine("ERFLOGEN")
  local done = 0
  if s then for _, p in ipairs(s.P) do local e = s.K[p.v]; if e and e.n > 0 then done = done + 1 end end end
  line("  Punkte", string.format("%d von %d erflogen", done, s and #s.P or 0))
  addNum(w, "Mischer-Anteil KT Hoehe (%)", "hW", -200, 200)
  l = form.addLine("Trimmung in KT Hoehe")
  form.addTextButton(l, nil, "UEBERNEHMEN", function() w.msg = takeOver(w); again() end)
  l = form.addLine("Letztes Uebernehmen")
  form.addTextButton(l, nil, "RUECKGAENGIG", function() w.msg = undoH(w); again() end)
  w.delV = w.delV or (s and s.P[1] and s.P[1].v) or 0
  local list = {}
  if s then for _, p in ipairs(s.P) do list[#list + 1] = {tostring(p.v) .. " km/h", p.v} end end
  l = form.addLine("Messung verwerfen")
  form.addChoiceField(l, nil, list, function() return w.delV end, function(v) w.delV = v end)
  l = form.addLine("")
  form.addTextButton(l, nil, "PUNKT LOESCHEN", function()
    if S then S.K[w.delV] = nil; saveKorr(S.model, S.K); w.msg = tostring(w.delV) .. " km/h geloescht" end
    again()
  end)
  addCh(w, "Toene und Ansage", "tones", {{"Ein", 1}, {"Aus", 2}})
  if w.msg ~= "" then line("MELDUNG", w.msg) end
end

local function read(w)
  if storage.read("ver") == STORE_VER then
    for _, k in ipairs(SOURCE_KEYS) do w[k] = validSource(storage.read(k)) end
    for _, d in ipairs(NUM_DEFS) do
      local v = storage.read(d.key)
      w[d.key] = (type(v) == "number") and v or d.def
    end
  end
  S = nil
end

local function write(w)
  storage.write("ver", STORE_VER)
  for _, k in ipairs(SOURCE_KEYS) do storage.write(k, w[k]) end
  for _, d in ipairs(NUM_DEFS) do storage.write(d.key, w[d.key]) end
end

local function init()
  system.registerWidget({
    key = "kltrim1",
    name = "Klappentrimm",
    create = create,
    paint = paint,
    wakeup = wakeup,
    configure = configure,
    read = read,
    write = write,
  })
end

local M = {init = init}
M._test = {step = step, state = function() return S end, reset = function() S = nil end, create = create,
  paint = paint, wakeup = wakeup, configure = configure, scharCurves = scharCurves, scharAt = scharAt,
  parseSchar = parseSchar, takeOver = takeOver, createCurves = createCurves, undoH = undoH}
return M
