-- @widget  Klappentrimm
-- @version 1.2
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
--   Ein Geber ("Speed-Regler") laeuft linear ueber die Fahrt: -100 % = vMin, +100 % = vMax. Die Klappen- und die
--   Hoehenkurve ueber diesem Geber stellt der Pilot in Ethos selbst ein (Werte aus dem Plane-Analyzer). Lua ist nie
--   im Steuerweg.
--   Im Testflug fliegt man Punkt fuer Punkt (Vorgabe alle 10 km/h) und trimmt mit der normalen Hoehentrimmung. Das
--   Widget merkt sich pro Punkt die Trimmstellung, sobald das Modell eingetrimmt ist (Geber auf dem Punkt, Knueppel
--   neutral, Fahrt 5 s innerhalb +-2 km/h der Soll-Fahrt). Es gilt immer der zuletzt geflogene Wert. Am Boden
--   schreibt UEBERNEHMEN (Konfiguration) die Trimmung in die gewaehlte Hoehenkurve, in den Kurvenpunkt mit dem
--   gleichen Geberweg (x); danach Trimmung auf Mitte stellen.
-- 1.2 (Christoph 14.12.): keine Klappenschar mehr im Widget, die Kurven stellt der Pilot selbst ein.
-- Reglement: Die Klappe folgt nur dem Geber des Piloten, die Fahrt stellt nie eine Klappe (keine Automatik).
-- Trimmung: Lua kann die Trimmung nur lesen. Gespeichert wird sie in % des Trimmwegs; in Kurven-% wird sie
--   ueber die Eichung umgerechnet (Trimmung verstellen, Ausgang Hoehenruder-Kanal) und den Mischer-Anteil.
-- Fahrt: SM GPS-Logger 3 (automatisch gesucht) oder Quelle von Hand; mit scripts/tekkal/korrektur_<Modell>.txt
--   wird die rohe Logger-Fahrt mit airK korrigiert (shared/tek.lua, gleich wie SkyNavigator und Polarflug).
-- Dateien (scripts/klappentrimm/): korr_<Modell>.txt = erflogene Trimmung pro Punkt,
--   alt_<Modell>.txt = Hoehenkurve vor dem letzten Schreiben (RUECKGAENGIG).
-- Am Sender ungetestet (Curve:point, Trimm-Quelle, Kurven-Einheit).

local KMH = 3.6
local STORE_VER = 1
local DIRS = {"/scripts/klappentrimm/", "scripts/klappentrimm/", "../klappentrimm/", ""}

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
  {key = "x1",      def = 0},    -- 1.0/1.1 (Klappenschar), frei
  {key = "x2",      def = 0},
  {key = "x3",      def = 0},
  {key = "x4",      def = 0},
  {key = "x5",      def = 0},
  {key = "x6",      def = 0},
  {key = "hW",      def = 100},  -- Mischer-Anteil der Hoehenkurve auf den Hoehen-Kanal (%), negativ = umgekehrt
  {key = "trimG",   def = 0},    -- Eichung: Kanal-% pro Trimm-% x 1000 (0 = nicht geeicht)
  {key = "cUnit",   def = 1},    -- Kurvenwerte in Lua: 1 Prozent, 2 Zehntelprozent, 3 1024 = 100 %
  {key = "tones",   def = 1},    -- 1 Toene/Ansage ein, 2 aus
  {key = "hCurve",  def = -1},   -- 1.2: Hoehenkurve (Ethos-Index ab 0), -1 = keine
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

-- erflogene Trimmung: Zeilen "v=45;c=-1.25;n=3" (c in % Trimmweg, zuletzt geflogener Wert)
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

-- alle Kurven des Modells: {{Name, Index}, ...}
local function curveList()
  local out = {}
  if not (model and model.getCurve) then return out end
  for i = 0, 99 do
    local ok, c = pcall(model.getCurve, i)
    if not (ok and c) then break end
    local n = srcCall(c, "name")
    out[#out + 1] = {(type(n) == "string" and n ~= "") and n or ("Kurve " .. (i + 1)), i}
  end
  return out
end

local function hCurve(w)
  if not (w.hCurve and w.hCurve >= 0 and model and model.getCurve) then return nil end
  local ok, c = pcall(model.getCurve, w.hCurve)
  if ok and c then return c end
  return nil
end

-- Index der Kurvenpunkte: 0 (wie model.getCurve) oder 1; beim ersten Lesen bestimmt
local IB = nil
local function pointRead(c, i)
  local ok, x, y = pcall(c.point, c, i - 1 + (IB or 0))
  if ok and type(x) == "number" and type(y) == "number" then return x, y end
  return nil
end

-- Punkte {x, y} in % (-100..100)
local function curveRead(w, c)
  if not c then return nil end
  local n = srcCall(c, "pointsCount")
  if type(n) ~= "number" or n < 2 then return nil end
  if IB == nil then
    IB = 0
    if not pointRead(c, 1) then IB = 1 end
  end
  local pts, sc = {}, cScale(w)
  for i = 1, n do
    local x, y = pointRead(c, i)
    if y == nil then return nil end
    pts[i] = {x / sc, y / sc}
  end
  return pts
end

-- nur die y-Werte schreiben (x bleibt), danach zuruecklesen
local function curveWrite(w, c, pts)
  if not c then return false end
  local sc = cScale(w)
  for i, p in ipairs(pts) do pcall(c.point, c, i - 1 + (IB or 0), p[1] * sc, clamp(p[2], -100, 100) * sc) end
  local back = curveRead(w, c)
  if not back or #back ~= #pts then return false end
  for i = 1, #pts do if math.abs(back[i][2] - clamp(pts[i][2], -100, 100)) > 0.6 then return false end end
  return true
end

-- Kurvenpunkt mit Geberweg x (+-1 %)
local function pointAt(pts, x)
  if not pts then return nil end
  for i, p in ipairs(pts) do if math.abs(p[1] - x) <= 1 then return i end end
  return nil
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
-- Hoehenkurve fuer die Anzeige (alle 3 s neu gelesen)
local function hPoints(w, now)
  if S.hcT and now - S.hcT < 3 then return S.hc end
  S.hcT, S.hc = now, curveRead(w, hCurve(w))
  return S.hc
end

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
    -- 1.1 (Christoph 14.12.): es gilt immer der zuletzt geflogene Wert; falsch -> Punkt nochmals fliegen
    if not s.sample then
      s.sample = true
      e.n = e.n + 1
      if (w.tones or 1) == 1 then tone(1500, 80); tone(1900, 80); haptic() end
    end
    e.c = s.trim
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

local function backupH(w, pts)
  local t = {}
  for i, p in ipairs(pts) do t[i] = string.format("%.2f:%.2f", p[1], p[2]) end
  writeText("alt_" .. fileTag() .. ".txt", tostring(w.hCurve) .. "\n" .. table.concat(t, ";") .. "\n")
end

local function takeOver(w)
  if not S then return "Noch nichts gemessen" end
  if S.flying then return "Nur am Boden" end
  if not w.trimG or w.trimG == 0 then return "Zuerst Trimmung eichen" end
  local c = hCurve(w)
  local pts = curveRead(w, c)
  if not pts then return "Hoehenkurve waehlen (Konfiguration HOEHENKURVE)" end
  local new, n, miss = {}, 0, {}
  for i, p in ipairs(pts) do new[i] = {p[1], p[2]} end
  for _, g in ipairs(S.P) do
    local e = S.K[g.v]
    if e and e.n > 0 then
      local i = pointAt(pts, g.x)
      if i then new[i][2] = new[i][2] + (trimToCurve(w, e.c) or 0); n = n + 1
      else miss[#miss + 1] = tostring(g.v) end
    end
  end
  if #miss > 0 then return "Kein Kurvenpunkt fuer " .. table.concat(miss, ", ") .. " km/h: Punkte der Kurve pruefen" end
  if n == 0 then return "Noch kein Punkt erflogen" end
  backupH(w, pts)
  if not curveWrite(w, c, new) then return "Schreiben NICHT bestaetigt: Kurve in Ethos pruefen, Messungen bleiben" end
  S.K, S.hcT = {}, nil
  saveKorr(S.model, S.K)
  return string.format("%d Punkte uebernommen. Jetzt Hoehentrimmung auf MITTE stellen!", n)
end

local function undoH(w)
  local text = readText("alt_" .. fileTag() .. ".txt")
  if not text then return "Keine Sicherung vorhanden" end
  local idx = tonumber(text:match("^(%-?%d+)"))
  local pts = {}
  for x, y in text:gmatch("([%-%d%.]+):([%-%d%.]+)") do pts[#pts + 1] = {tonumber(x), tonumber(y)} end
  if #pts < 2 or not idx then return "Sicherung leer" end
  local ok, c = pcall(model.getCurve, idx)
  if not (ok and c) then return "Kurve der Sicherung fehlt" end
  if curveWrite(w, c, pts) then if S then S.hcT = nil end; return "Hoehenkurve zurueckgesetzt" end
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
  if y then return string.format("%+.1f%%", y) end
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
  local hp = hPoints(w, os.clock())
  local hi = hp and pointAt(hp, P[pi].x)
  txt(10, yL, string.format("Punkt %d km/h", P[pi].v), FONT_S, C.TXT)
  txt(10, yL + fS, hi and string.format("Kurve H %+.1f %%", hp[hi][2]) or "Kurve H --", FONT_S, hi and C.TXT or C.DIM)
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
  local cols = {10, 90, 190, 290}
  local heads = {"km/h", "Kurve H", "Korr.", "neu"}
  for i, h in ipairs(heads) do txt(cols[i], top + 2, h, font, C.DIM) end
  local done = 0
  local hp = hPoints(w, os.clock())
  local pts = {}
  for i, p in ipairs(P) do
    local y = top + 2 + i * rowH
    local e = korrOf(p.v)
    local has = e and e.n > 0
    if has then done = done + 1 end
    local cc = has and C.TXT or C.DIM
    txt(cols[1], y, tostring(p.v), font, cc)
    local hi = hp and pointAt(hp, p.x)
    txt(cols[2], y, hi and string.format("%+.1f %%", hp[hi][2]) or "kein Pkt", font, hi and cc or C.YE)
    if has then
      local yc = trimToCurve(w, e.c)
      txt(cols[3], y, cellLabel(w, p.v), font, C.GN)
      if yc then
        if hi then txt(cols[4], y, string.format("%+.1f %%", hp[hi][2] + yc), font, C.TXT) end
        pts[#pts + 1] = {p.v, yc}
      end
    else
      txt(cols[3], y, "-", font, C.DIM); txt(cols[4], y, "offen", font, C.YE)
    end
  end
  -- Grafik Korrektur ueber Fahrt
  local gx0, gx1, gy0, gy1 = 400, Wd - 10, top + 4, Hd - 2 * fS - 14
  if gx1 - gx0 > 120 then
    lcd.color(C.DG); lcd.drawRectangle(gx0, gy0, gx1 - gx0, gy1 - gy0)
    txt(gx0 + 6, gy0 + 3, "Korrektur Kurve H ueber Fahrt", FONT_XS, C.DIM)
    local mid = (gy0 + gy1) / 2
    lcd.drawLine(gx0, math.floor(mid), gx1, math.floor(mid))
    local mx = 0.5
    for _, q in ipairs(pts) do mx = math.max(mx, math.abs(q[2])) end
    local X = function(v) return gx0 + 10 + (v - w.vMin) / math.max(w.vMax - w.vMin, 1) * (gx1 - gx0 - 20) end
    local Y = function(d) return mid - d / mx * (gy1 - gy0) * 0.4 end
    txt(gx0 + 4, Y(mx) - fXS / 2, string.format("%+.1f %%", mx), FONT_XS, C.DIM)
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
  local hc = hCurve(w)
  if not hc then right = "KURVE H FEHLT" end
  txt(Wd - 6, 3, right, FONT_S, hc and C.DIM or C.YE, "r")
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

  form.addLine("HOEHENKURVE")
  local s = S
  local cl = curveList()
  cl[#cl + 1] = {"---", -1}
  addCh(w, "Hoehenkurve (Speed-Regler)", "hCurve", cl)
  addCh(w, "Kurvenwerte in Lua", "cUnit", {{"Prozent", 1}, {"Zehntelprozent", 2}, {"1024 = 100 %", 3}})
  local hp = curveRead(w, hCurve(w))
  if hp and s then
    local miss = {}
    for _, g in ipairs(s.P) do if not pointAt(hp, g.x) then miss[#miss + 1] = tostring(g.v) end end
    line("  Punkte", string.format("%d, erster %+.0f/%+.1f %%", #hp, hp[1][1], hp[1][2]))
    line("  Passend", #miss == 0 and string.format("alle %d Fahrten haben einen Kurvenpunkt", #s.P) or
      ("kein Kurvenpunkt fuer " .. table.concat(miss, ", ") .. " km/h"))
  elseif w.hCurve and w.hCurve >= 0 then
    line("  Punkte", "nicht lesbar (Lua-Zugriff am Sender pruefen)")
  end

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
  paint = paint, wakeup = wakeup, configure = configure, takeOver = takeOver, undoH = undoH, curveRead = curveRead}
return M
