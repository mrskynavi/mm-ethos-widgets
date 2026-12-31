-- @widget  Klappentrimm
-- @version 1.7.12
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
--   Ein Geber ("Speed-Regler") waehlt die Fahrt. 1.4 (Christoph 30.12.): 13 frei gewaehlte Fahrten, gleichmaessig
--   ueber den Geber verteilt (Punkt 1 = -100 %, Punkt 7 = 0 %, Punkt 13 = +100 %, alle 16.7 %), dazwischen linear.
--   So passen die Punkte zu einer Ethos-Kurve mit 13 Punkten. Die Klappen- und die
--   Hoehenkurve ueber diesem Geber stellt der Pilot in Ethos selbst ein (Werte aus dem Plane-Analyzer). Lua ist nie
--   im Steuerweg.
--   Im Testflug fliegt man Punkt fuer Punkt (Vorgabe alle 10 km/h) und trimmt mit der normalen Hoehentrimmung. Das
--   Widget merkt sich pro Punkt die Trimmstellung, sobald das Modell eingetrimmt ist (Geber auf dem Punkt, Knueppel
--   neutral, Fahrt 5 s innerhalb +-2 km/h der Soll-Fahrt). Es gilt immer der zuletzt geflogene Wert. Am Boden
--   schreibt UEBERNEHMEN (Konfiguration) die Trimmung in die gewaehlte Hoehenkurve, in den Kurvenpunkt mit dem
--   gleichen Geberweg (x); danach Trimmung auf Mitte stellen.
-- 1.2 (Christoph 14.12.): keine Klappenschar mehr im Widget, die Kurven stellt der Pilot selbst ein.
-- Reglement: Die Klappe folgt nur dem Geber des Piloten, die Fahrt stellt nie eine Klappe (keine Automatik).
-- Trimmung: Lua kann die Trimmung nur lesen. Der Trimmwert in % wird 1:1 in den Kurvenpunkt geschrieben (1.3,
--   Christoph); "Trimmwert in Kurve" (Vorgabe 100 %) nur, falls der Test am Sender eine Abweichung zeigt.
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
  {key = "vMin",    def = 45},   -- bis 1.3 (Bereich), frei
  {key = "vMax",    def = 155},  -- bis 1.3, frei
  {key = "step",    def = 10},   -- Abstand der Punkte von KT Hoehe (km/h)
  {key = "cap",     def = 20},   -- Fangbereich um die Punktmitte (0.1 % Schieberweg)
  {key = "stabS",   def = 5},    -- so lange ruhig = eingetrimmt (s)
  {key = "stabV",   def = 2},    -- erlaubte Abweichung von der Soll-Fahrt (km/h)
  -- 1.6: ehemals x1..x6 (Klappenschar 1.0/1.1), gleicher Speicherplatz
  {key = "trimM",   def = 0},    -- Hoehentrimmung: 0 automatisch, 1..6 Trimmung T1..T6, 9 Quelle von Hand
  {key = "gapV",    def = 4},    -- Stuetzpunkte: Mindestabstand der Fahrten (km/h), 0 = 4
  {key = "dir",     def = 0},    -- Plan-Zeile 1 liegt bei Geber: 0 -100 %, 1 +100 %
  {key = "usePlan", def = 0},    -- 0 Plane-Analyzer-Datei verwenden (falls vorhanden), 1 Fahrten aus der Konfiguration
  {key = "avgS",    def = 12},   -- Mittelung, solange keine Phygoide erkannt ist (s), 0 = 12
  {key = "x6",      def = 0},
  {key = "hW",      def = 100},  -- Mischer-Anteil der Hoehenkurve auf den Hoehen-Kanal (%), negativ = umgekehrt
  {key = "trimG",   def = 0},    -- 1.0-1.2 Eichung, frei
  {key = "cUnit",   def = 1},    -- Kurvenwerte in Lua: 1 Prozent, 2 Zehntelprozent, 3 1024 = 100 %
  {key = "tones",   def = 1},    -- 1 Toene/Ansage ein, 2 aus
  {key = "hCurve",  def = -1},   -- 1.2: Hoehenkurve (Ethos-Index ab 0), -1 = keine
  {key = "trimF",   def = 100},  -- 1.3: Trimmwert -> Kurvenpunkt in % (100 = 1:1)
}
-- 1.4: 13 Fahrten (km/h), Punkt i liegt bei Geberweg -100 + 200 * (i - 1) / 12
local NPTS = 13
local V_DEF = {45, 50, 55, 60, 65, 70, 75, 80, 90, 100, 115, 135, 155}
for i = 1, NPTS do NUM_DEFS[#NUM_DEFS + 1] = {key = "v" .. i, def = V_DEF[i]} end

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

-- erflogene Trimmung pro Punkt: Zeilen "i=7;v=52.3;c=-1.25;n=3" (c in % Trimmweg, zuletzt geflogener Wert).
-- 1.6: Schluessel ist die Punktnummer (Fahrten koennen 1 km/h auseinander liegen); alte Zeilen "v=..;c=.." werden
-- dem Punkt mit der naechsten Fahrt zugeordnet.
local function loadKorr(m, P)
  local text = readText("korr_" .. fileTag(m) .. ".txt")
  local r = {}
  if not text then return r end
  for ln in text:gmatch("[^\n]+") do
    local i = tonumber(ln:match("i=(%d+)"))
    local v = tonumber(ln:match("v=([%-%d%.]+)"))
    local c, n = tonumber(ln:match("c=([%-%d%.]+)")), tonumber(ln:match("n=(%d+)"))
    if not i and v and P then
      local best = 1e9
      for k, q in ipairs(P) do if math.abs(q.v - v) < best then best, i = math.abs(q.v - v), k end end
      if best > 0.6 then i = nil end
    end
    if i and c and n and i >= 1 and i <= NPTS then r[i] = {c = c, n = n} end
  end
  return r
end

local function saveKorr(m, K, P)
  local t = {"# Klappentrimm: erflogene Hoehentrimmung pro Punkt (i Punkt, v km/h, c in % Trimmweg, n Messungen)"}
  for i = 1, NPTS do
    local e = K[i]
    if e and e.n and e.n > 0 then t[#t + 1] = string.format("i=%d;v=%.1f;c=%.2f;n=%d", i, P and P[i] and P[i].v or 0, e.c, e.n) end
  end
  writeText("korr_" .. fileTag(m) .. ".txt", table.concat(t, "\n") .. "\n")
end

-- Klappenplan aus dem Plane-Analyzer (mm-suite): scripts/klappentrimm/klappenplan_<Modell-ID>.lua
--   return {model = "ASW 17", v = {133.3, ...}, flap = {-1.0, ...}, elev = {1.4, ...}, best = 7}
-- Zeile 1..13 wie in der Tabelle "13 Punkte (Mischer)". Modell-ID wie in allen Apps (slugifyModelId):
-- Umlaute ae/oe/ue, ss; alles ausser A-Z a-z 0-9 . - wird "-", doppelte "-" einfach, Rand ohne "-"/".".
local function modelSlug(n)
  local t = tostring(n or "modell")
  t = t:gsub("^%s+", ""):gsub("%s+$", "")
  t = t:gsub("\195\164", "ae"):gsub("\195\132", "Ae"):gsub("\195\182", "oe"):gsub("\195\150", "Oe")
  t = t:gsub("\195\188", "ue"):gsub("\195\156", "Ue"):gsub("\195\159", "ss")
  t = t:gsub("[^%w%.%-]+", "-"):gsub("%-%-+", "-"):gsub("^[%-%.]+", ""):gsub("[%-%.]+$", "")
  if t == "" then return "modell" end
  return t
end

local function loadPlan(m)
  local tried = {modelSlug(m or currentModelName()), fileTag(m)}
  for _, tag in ipairs(tried) do
    local text, path = readText("klappenplan_" .. tag .. ".lua")
    if text and load then
      local okL, chunk = pcall(load, text, "klappenplan", "t", {})
      local ok, t = false, nil
      if okL and chunk then ok, t = pcall(chunk) end
      if ok and type(t) == "table" and type(t.v) == "table" and #t.v == NPTS then
        local good = true
        for i = 1, NPTS do if type(t.v[i]) ~= "number" then good = false end end
        if good then
          t.file = path
          if type(t.elev) ~= "table" or #t.elev ~= NPTS then t.elev = nil end
          if type(t.flap) ~= "table" or #t.flap ~= NPTS then t.flap = nil end
          t.best = tonumber(t.best) or 7
          return t
        end
      end
    end
  end
  return nil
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
local MEM = {lines = {}, pin = {}, jumps = {}, flushT = -99, peak = 0, n = {}, rateT = 0}
local function memFlush(now)
  MEM.flushT = now
  if not MEM.kept then
    -- 1.7.8: Protokoll des letzten Laufs (Absturz) beim Neustart aufheben statt ueberschreiben
    MEM.kept = true
    local old = readText("speicher.txt")
    if old and #old > 0 then writeText("speicher_vorher.txt", old) end
  end
  local t = {string.format("# Klappentrimm Speicher-Protokoll, Spitze %.0f KB", MEM.peak)}
  for _, l in ipairs(MEM.pin) do t[#t + 1] = l end
  if #MEM.jumps > 0 then t[#t + 1] = "# Spruenge (bleiben stehen):" end
  for _, l in ipairs(MEM.jumps) do t[#t + 1] = l end
  t[#t + 1] = "# Verlauf:"
  for _, l in ipairs(MEM.lines) do t[#t + 1] = l end
  writeText("speicher.txt", table.concat(t, "\n") .. "\n")
end
-- Sprung festhalten (1.7.7): Abschnitt, KB, welche Widget-Kerne geladen sind
local function memJump(tag, a, b)
  local cores = {}
  for d, l in pairs(rawget(_G, "MM_STARTER") or {}) do
    if type(l) == "table" and l.core ~= nil and type(d) == "string" then cores[#cores + 1] = d .. "=" .. tostring(l.core) end
  end
  table.sort(cores)
  local reg = -1
  if debug and debug.getregistry then
    pcall(function() reg = 0; for _ in pairs(debug.getregistry()) do reg = reg + 1 end end)
  end
  MEM.jumps[#MEM.jumps + 1] = string.format("t=%.1f %s %.0f->%.0f KB (+%.0f) Registry %d Kerne: %s", os.clock(), tag, a, b,
    b - a, reg, table.concat(cores, " "))
  while #MEM.jumps > 40 do table.remove(MEM.jumps, 1) end
  if b > MEM.peak then MEM.peak = b end
  memFlush(os.clock())
end
-- 1.7.7/1.7.9: jeden Abschnitt einzeln messen (Christoph 31.12.: +321 KB in einem wakeup, ohne Bedienung)
local function part(tag, f, ...)
  local a = collectgarbage("count")
  local r = f(...)
  local d = collectgarbage("count") - a
  if d > 20 then memJump("wakeup/" .. tag, a, a + d) end
  return r
end
local SRC = {cfg = {say = 1}}   -- Quelle "Soll-Fahrt" (laeuft auch ohne Widget auf dem Bildschirm)
local LASTW = nil                -- zuletzt benutzte Widget-Konfiguration (fuer die Quelle)

-- Stuetzpunkte (1.6, Christoph 30.12.): vom besten Gleiten (Rastpunkt) aus nach beiden Seiten nur Punkte, deren
-- Fahrt mindestens gapV vom letzten Stuetzpunkt entfernt ist; der aeusserste Punkt ist immer dabei (ist er zu nahe,
-- ersetzt er den vorherigen). Die uebrigen Punkte rechnet das Widget (Hoehenruder-Form aus dem Plan).
local function supportOf(P, best, gap)
  local sup = {}
  best = clamp(math.floor(best or 7), 1, #P)
  sup[best] = true
  for _, d in ipairs({-1, 1}) do
    local last, lastI = P[best].v, best
    local i = best + d
    while i >= 1 and i <= #P do
      local edge = (i == 1 or i == #P)
      if math.abs(P[i].v - last) >= gap then
        sup[i], last, lastI = true, P[i].v, i
      elseif edge then
        if lastI ~= best then sup[lastI] = nil end
        sup[i] = true
      end
      i = i + d
    end
  end
  return sup
end

-- 13 Punkte: Fahrt v, Geberweg x, Hoehenruder h (Grad, nur aus dem Plan); plan darf nil sein
local function makeGrid(w, plan)
  local P = {}
  local usePlan = plan and (w.usePlan or 0) == 0
  for i = 1, NPTS do
    local r = i
    if usePlan and (w.dir or 0) == 1 then r = NPTS + 1 - i end
    local v = usePlan and plan.v[r] or (w["v" .. i] or V_DEF[i])
    P[i] = {v = v, x = -100 + 200 * (i - 1) / (NPTS - 1), h = usePlan and plan.elev and plan.elev[r] or nil,
      f = usePlan and plan.flap and plan.flap[r] or nil}
  end
  local best = 7
  if usePlan then best = (w.dir or 0) == 1 and (NPTS + 1 - plan.best) or plan.best end
  local gap = (w.gapV or 0) > 0 and w.gapV or 4
  return P, supportOf(P, best, gap), best
end

local function gridKey(w)
  local t = {tostring(w.usePlan), tostring(w.dir), tostring(w.gapV)}
  for i = 1, NPTS do t[#t + 1] = tostring(w["v" .. i]) end
  return table.concat(t, "/")
end

local function newState(w)
  local m = currentModelName()
  local plan = loadPlan(m)
  local P, sup, best = makeGrid(w, plan)
  S = {model = m, plan = plan, P = P, sup = sup, best = best, K = loadKorr(m, P), lockI = nil, ok = false,
    sample = nil, flying = false, lowT = 0, iasF = nil, slope = 0, lastT = nil, msg = nil, saveT = 0,
    gridKey = gridKey(w), planT = os.clock(), bt = {}, bv = {}, b0 = 1}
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

-- Soll-Fahrt am Geberweg x: linear zwischen den 13 Punkten
local function sollAt(w, x)
  local P = S.P
  x = clamp(x, -100, 100)
  for i = 2, #P do
    if x <= P[i].x then return P[i - 1].v + (x - P[i - 1].x) / (P[i].x - P[i - 1].x) * (P[i].v - P[i - 1].v) end
  end
  return P[#P].v
end

-- Trimm-% -> Kurven-% (1.3, Christoph 14.12.: 1:1, Faktor nur falls der Test am Sender eine Abweichung zeigt)
local function trimToCurve(w, c) return c * (w.trimF or 100) / 100 end
-- Hoehenkurve fuer die Anzeige (alle 3 s neu gelesen)
local function hPoints(w, now)
  if S.hcT and now - S.hcT < 3 then return S.hc end
  S.hcT, S.hc = now, curveRead(w, hCurve(w))
  return S.hc
end

local function korrOf(i) return S and S.K[i] end

-- Neue Hoehenkurve (1.6): an erflogenen Punkten Kurve + Trimmung. Mit Plan (Hoehenruder-Grad h) dient die berechnete
-- Spalte als Form: Ziel = a + b * h, a/b aus den erflogenen Punkten (kleinste Quadrate, b lernt die Umrechnung
-- Grad -> Kurven-%), die Abweichung der erflogenen Punkte wird ueber den Geberweg dazwischen verteilt.
-- Ohne Plan: Trimmung zwischen erflogenen Punkten linear ueber den Geberweg. Gerechnet werden nur Nicht-Stuetzpunkte
-- zwischen zwei erflogenen Punkten; noch nicht erflogene Stuetzpunkte und Punkte ausserhalb bleiben unveraendert.
-- Liefert je Punkt {y = neu, d = Aenderung, src = "flown"|"calc"} oder nil.
local function newCurve(w, pts)
  if not (S and pts) then return nil end
  local P, out, M = S.P, {}, {}
  for i, g in ipairs(P) do
    local k = pointAt(pts, g.x)
    local e = S.K[i]
    if k then
      out[i] = {k = k, y0 = pts[k][2]}
      if e and e.n > 0 then
        out[i].y, out[i].src = pts[k][2] + trimToCurve(w, e.c), "flown"
        M[#M + 1] = i
      end
    end
  end
  if #M == 0 then return out, 0 end
  -- Form aus dem Plan
  local a, b = nil, nil
  local hs = {}
  for _, i in ipairs(M) do if P[i].h then hs[#hs + 1] = i end end
  if #hs >= 1 and #hs == #M then
    local sh, sy, n = 0, 0, #hs
    for _, i in ipairs(hs) do sh, sy = sh + P[i].h, sy + out[i].y end
    local mh, my = sh / n, sy / n
    local sxx, sxy = 0, 0
    for _, i in ipairs(hs) do sxx, sxy = sxx + (P[i].h - mh) ^ 2, sxy + (P[i].h - mh) * (out[i].y - my) end
    b = (n >= 2 and sxx > 0.09 * n) and sxy / sxx or 0
    a = my - b * mh
  end
  local function resid(i) return out[i].y - (a and (a + b * P[i].h) or 0) end
  for i = 1, #P do
    local o = out[i]
    -- nur gerechnete Punkte (keine Stuetzpunkte) zwischen zwei erflogenen Punkten; nie nach aussen verlaengern
    if o and not o.src and not (S.sup and S.sup[i]) then
      local lo, hi = nil, nil
      for _, j in ipairs(M) do
        if j < i then lo = j end
        if j > i and not hi then hi = j end
      end
      local r
      if lo and hi then
        local t = (P[i].x - P[lo].x) / (P[hi].x - P[lo].x)
        if a then r = resid(lo) + t * (resid(hi) - resid(lo))
        else r = out[lo].y - out[lo].y0 + t * ((out[hi].y - out[hi].y0) - (out[lo].y - out[lo].y0)) end
      end
      if r then
        if a then o.y = a + b * P[i].h + r else o.y = o.y0 + r end
        o.src = "calc"
      end
    end
  end
  for i = 1, #P do local o = out[i]; if o and o.y then o.y = clamp(o.y, -100, 100); o.d = o.y - o.y0 end end
  return out, #M, a and b
end

-- ---------------------------------------------------------------- Hoehentrimmung

-- 1.6 (Christoph 30.12.): das Quellenfeld bot die Trimmtasten als Schalter (Zustand) an. Jetzt direkt der Trimmwert
-- ueber die Ethos-Kategorie Trimmung (member 0..5); automatisch = Trimmung mit Namen Hoehe/Elevator, sonst T2.
local TRIM_NAMES = {"h\195\182h", "hoeh", "hoh", "ele", "elv", "tiefe", "pitch"}
local function trimSource(member)
  local cat = rawget(_G, "CATEGORY_TRIM")
  if not (cat and system and system.getSource) then return nil end
  local ok, s = pcall(system.getSource, {category = cat, member = member})
  if ok and isSet(s) then return s end
  return nil
end
local function trimList()
  local out = {}
  for m = 0, 5 do local s = trimSource(m); if s then out[#out + 1] = {srcName(s), m + 1} end end
  return out
end
local function autoTrim()
  for m = 0, 5 do
    local s = trimSource(m)
    local n = s and srcName(s):lower() or ""
    for _, k in ipairs(TRIM_NAMES) do if n:find(k, 1, true) then return s end end
  end
  return trimSource(1)
end
-- 1.7.11: Quelle einmal holen und behalten, den Wert nur so oft lesen wie noetig (weniger Rechenzeit).
local function trimSrc(w, now)
  local m = w.trimM or 0
  local md = S and S.model
  if w.trM ~= m or w.trModel ~= md or (m == 9 and w.trSel ~= w.tr) or (not w.trS and now - (w.trT or -99) > 10) then
    w.trT, w.trM, w.trModel, w.trSel, w.trRead, w.trVal, w.trMax = now, m, md, w.tr, nil, nil, nil
    if m == 9 then w.trS = w.tr elseif m == 0 then w.trS = autoTrim() else w.trS = trimSource(m - 1) end
    if w.trS and not isSet(w.trS) then w.trS = nil end
    if w.trS then w.trMax = part("step/trimm-maximum", srcCall, w.trS, "maximum") end
  end
  return w.trS
end
-- Messen (im Flug, am Punkt, Knueppel neutral) 4x/s, sonst alle 2 s fuer die Anzeige
local function trimValue(w, now, s)
  local src = trimSrc(w, now)
  if not src then return nil end
  local measuring = s.flying and s.lockI and (s.stick == nil or math.abs(s.stick) <= 5)
  if w.trRead and now >= w.trRead and now - w.trRead < (measuring and 0.25 or 2) then return w.trVal end
  w.trRead = now
  local v = part("step/trimm-wert", srcCall, src, "value")
  if type(v) ~= "number" then w.trVal = nil; return nil end
  local mx = w.trMax
  if type(mx) == "number" and mx > 0 then
    if mx > 150 then v = v / mx * 100 end
  elseif math.abs(v) > 101 then v = v / 10.24 end
  w.trVal = v
  return v
end

-- ---------------------------------------------------------------- Messung (jedes wakeup)

-- Phygoide (1.6, Christoph 30.12.): Fahrt hands-off nicht mehr 5 s im Band, sondern ueber eine ganze Schwingung
-- gemittelt. Schwingungsdauer aus den Fahrt-Spitzen (gefiltert, 0.8 km/h Huerde), sonst avgS (12 s).
local SAMPLE_DT = 0.25
local function bufReset(s, now)
  s.bt, s.bv, s.b0, s.bStart, s.bTrim = {}, {}, 1, now, s.trim
  if s.lockI ~= s.pkI then s.pk, s.pkI = nil, s.lockI end  -- neuer Punkt: Sprung der Fahrt ist keine Schwingung
  s.ok, s.sample, s.mean = false, nil, nil
end
local function bufAdd(s, now, v)
  local n = #s.bt
  if n >= s.b0 and now - s.bt[n] < SAMPLE_DT then return end
  s.bt[n + 1], s.bv[n + 1] = now, v
  while s.b0 < n and now - s.bt[s.b0] > 45 do s.b0 = s.b0 + 1 end
  if s.b0 > 150 then
    local t, v2 = {}, {}
    for k = s.b0, #s.bt do t[#t + 1], v2[#v2 + 1] = s.bt[k], s.bv[k] end
    s.bt, s.bv, s.b0 = t, v2, 1
  end
end
local function bufMean(s, now, win)
  local sum, n = 0, 0
  for k = #s.bt, s.b0, -1 do
    if now - s.bt[k] > win then break end
    sum, n = sum + s.bv[k], n + 1
  end
  if n == 0 then return nil end
  return sum / n
end
local function phugoid(s, now)
  local f = s.iasF
  if not f then return end
  local pk = s.pk
  if not pk then s.pk = {up = true, ext = f, extT = now}; return end
  if pk.up then
    if f > pk.ext then pk.ext, pk.extT = f, now
    elseif f < pk.ext - 0.8 then
      if pk.maxT and pk.n then
        local per = pk.extT - pk.maxT
        if per >= 5 and per <= 40 then s.period = s.period and (0.6 * s.period + 0.4 * per) or per; s.perT = now end
      end
      if pk.maxT then pk.n = true end                       -- erste ganze Schwingung nach dem Einrasten verwerfen
      pk.maxT, pk.up, pk.ext, pk.extT = pk.extT, false, f, now
    end
  else
    if f < pk.ext then pk.ext, pk.extT = f, now
    elseif f > pk.ext + 0.8 then pk.up, pk.ext, pk.extT = true, f, now end
  end
  if s.perT and now - s.perT > 90 then s.period = nil end
end
local function avgWindow(w, s)
  local base = s.period or ((w.avgS or 0) > 0 and w.avgS or 12)
  return clamp(base, 8, 30)
end

local function step(w, now)
  if not S or S.model ~= currentModelName() then newState(w) end
  local s = S
  -- Plan-Datei jede Minute neu (App kopiert sie beim Sync; 1.7.7 vorher 30 s); 1.7.3 nur am Boden (Lesen kostet ~50 KB auf einmal)
  if not s.flying and now - (s.planT or 0) > 60 then
    s.planT = now
    local a0 = collectgarbage("count")
    local plan = loadPlan(s.model)
    local d0 = collectgarbage("count") - a0
    if d0 > 20 then memJump("wakeup/plan", a0, a0 + d0) end
    if (plan and plan.file) ~= (s.plan and s.plan.file) or (plan and table.concat(plan.v, "/")) ~= (s.plan and table.concat(s.plan.v, "/")) then
      s.plan, s.gridKey = plan, nil
    end
  end
  local key = gridKey(w)
  if s.gridKey ~= key then s.P, s.sup, s.best = makeGrid(w, s.plan); s.gridKey = key end
  local dt = s.lastT and clamp(now - s.lastT, 0, 1) or 0
  s.lastT = now

  -- 1.7.9: Quellen einzeln gemessen (Christoph 31.12.: Sprünge in step verdoppeln sich -> wachsende Tabelle)
  s.x = part("step/geber", pct, w.sl)
  s.stick = part("step/knueppel", pct, w.st)
  s.trim = trimValue(w, now, s)
  s.ias = part("step/fahrt", readIas, w)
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
    phugoid(s, now)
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
    s.lockI = bi
    bufReset(s, now)
    if (w.tones or 1) == 1 then
      haptic(); tone(1200, 60)
      -- Ansage macht die Quelle "Soll-Fahrt", wenn sie laeuft
      if s.flying and not (SRC.activeT and now - SRC.activeT < 2) then sayKmh(P[bi].v) end
    end
  elseif not lock and s.lockI then
    s.lockI, s.ok, s.sample = nil, false, nil
  end
  if not lock then s.state = "frei"; return end

  local neutral = s.stick == nil or math.abs(s.stick) <= 5
  if not s.flying or not s.ias then s.state = (s.ias and "boden" or "nofahrt"); bufReset(s, now); return end
  if not neutral then s.state = "kn"; bufReset(s, now); return end
  -- neue Trimmung = neue Messung
  if s.trim and s.bTrim and math.abs(s.trim - s.bTrim) > 0.6 then bufReset(s, now) end
  if s.trim and not s.bTrim then s.bTrim = s.trim end
  bufAdd(s, now, s.ias)
  local win = avgWindow(w, s)
  s.win, s.fill = win, now - (s.bStart or now)
  if s.fill < win then
    s.mean = nil
    s.state = "mitteln"
    return
  end
  s.mean = bufMean(s, now, win)
  local dv = s.mean and (s.mean - P[bi].v) or nil
  if dv and math.abs(dv) <= (w.stabV or 2) and s.trim then
    -- im Mittel eingetrimmt: Trimmstellung fuer diesen Punkt merken (laufend nachfuehren)
    local e = s.K[bi] or {c = 0, n = 0}
    -- 1.1 (Christoph 14.12.): es gilt immer der zuletzt geflogene Wert; falsch -> Punkt nochmals fliegen
    if not s.sample then
      s.sample = true
      e.n = e.n + 1
      if (w.tones or 1) == 1 then tone(1500, 80); tone(1900, 80); haptic() end
    end
    e.c = s.trim
    s.K[bi] = e
    s.ok = true
    s.state = "ok"
    if now - s.saveT >= 2 then s.saveT = now; saveKorr(s.model, s.K, P) end
  else
    s.ok, s.sample = false, nil
    -- im Mittel zu langsam = zu viel Hoehe getrimmt -> mehr Tiefe
    s.state = (dv and dv < 0) and "tiefe" or "hoehe"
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
  local c = hCurve(w)
  local pts = curveRead(w, c)
  if not pts then return "Hoehenkurve waehlen (Konfiguration HOEHENKURVE)" end
  local new, miss = {}, {}
  for i, p in ipairs(pts) do new[i] = {p[1], p[2]} end
  for i, g in ipairs(S.P) do
    local e = S.K[i]
    if e and e.n > 0 and not pointAt(pts, g.x) then miss[#miss + 1] = string.format("%.0f", g.v) end
  end
  if #miss > 0 then return "Kein Kurvenpunkt fuer " .. table.concat(miss, ", ") .. " km/h: Punkte der Kurve pruefen" end
  local nc, nm = newCurve(w, pts)
  if not nc or nm == 0 then return "Noch kein Punkt erflogen" end
  local n, nCalc = 0, 0
  for _, o in pairs(nc) do
    if o.y then new[o.k][2] = o.y; n = n + 1; if o.src == "calc" then nCalc = nCalc + 1 end end
  end
  backupH(w, pts)
  if not curveWrite(w, c, new) then return "Schreiben NICHT bestaetigt: Kurve in Ethos pruefen, Messungen bleiben" end
  S.K, S.hcT = {}, nil
  saveKorr(S.model, S.K, S.P)
  return string.format("%d Punkte in Kurve H (%d gerechnet). Trimmung auf MITTE!", n, nCalc)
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
  LASTW = w
  if not MM_ACTIVE.shouldCompute(false) then return end
  local now = os.clock()
  w.t0 = w.t0 or now
  -- Fahrt-Sensor suchen: ohne Treffer in der ersten Minute alle 10 s, danach jede Minute (1.7.7, vorher immer 10 s)
  local findIv = w.found and 30 or ((now - w.t0 < 60) and 10 or 60)
  if (w.dev or 1) == 1 and (not w.found or now - (w.findT or -99) > findIv) then
    w.findT = now
    w.found = part("findAir", findAir)
  end
  -- Korrekturdatei aendert sich nur nach einer Kalibrierung: alle 2 Minuten (vorher 30 s)
  if not w.korrT or now - w.korrT > 120 then
    w.korrT = now
    w.korr = part("korrektur", MM_TEK.read, currentModelName())
  end
  part("step", step, w, now)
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

local function vTxt(v) return (math.abs(v - math.floor(v + 0.5)) < 0.05) and string.format("%.0f", v) or string.format("%.1f", v) end

local function cellLabel(w, i)
  local e = korrOf(i)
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
    local lab = cellLabel(w, i)
    local fill = cur and C.BL or (lab and C.OKC or C.CELL)
    lcd.color(fill)
    lcd.drawFilledRectangle(math.floor(x + 1), y0, math.floor(cw - 2), hh)
    if near then lcd.color(C.BL); lcd.drawRectangle(math.floor(x + 1), y0, math.floor(cw - 2), hh, 2) end
    txt(x + cw / 2, y0 + 2, vTxt(p.v), FONT_S, s.sup[i] and C.TXT or C.DIM, "c")
    local sub = cur and "jetzt" or (near and "fangen" or (lab or (s.sup[i] and "-" or "ber.")))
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
  mitteln = {"MITTELN", "hands-off fliegen lassen, Phygoide wird gemittelt", "DG"},
  tiefe   = {"MEHR TIEFE", "im Mittel zu langsam: Tiefe nachtrimmen", "YE"},
  hoehe   = {"MEHR HOEHE", "im Mittel zu schnell: Hoehe nachtrimmen", "YE"},
  ok      = {"STABIL", "im Mittel auf Soll, Trimmung fuer diesen Punkt gespeichert", "GN"},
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
  txt(10, yL, string.format("Punkt %d: %s km/h%s", pi, vTxt(P[pi].v), s.sup[pi] and "" or " (gerechnet)"), FONT_S, C.TXT)
  txt(10, yL + fS, hi and string.format("Kurve H %+.1f %%", hp[hi][2]) or "Kurve H --", FONT_S, hi and C.TXT or C.DIM)
  -- Mitte: Fahrt ist + Abweichung
  local cx = Wd / 2
  -- 1.6: gross die ueber die Phygoide gemittelte Fahrt (bis das Fenster voll ist: gefilterte Fahrt, grau)
  local shown = s.mean or s.iasF or s.ias
  local ref = s.lockI and P[s.lockI].v or s.soll
  txt(cx, y1, s.mean and "FAHRT IM MITTEL" or "FAHRT", FONT_XS, C.DIM, "c")
  local dv = (shown and ref) and (shown - ref) or nil
  local col = C.DIM
  if dv and s.mean then col = math.abs(dv) <= (w.stabV or 2) and C.GN or (math.abs(dv) <= 5 and C.YE or C.RD) end
  txt(cx, y1 + fXS, shown and string.format("%.0f", shown) or "--", fBig, col, "c")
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
  local info = s.period and string.format("Phygoide %.0f s", s.period) or "Phygoide --"
  if s.state == "mitteln" and s.win then info = string.format("%s, mitteln %.0f/%.0f s", info, s.fill or 0, s.win)
  elseif s.ias then info = string.format("%s, jetzt %.0f", info, s.ias) end
  txt(cx, by + 17 + fXS, info, FONT_XS, C.DIM, "c")
  -- rechts: Korrektur des Punkts
  local rx = Wd - 10
  local p = P[pi]
  txt(rx, y1, "TRIMM PUNKT " .. tostring(pi), FONT_XS, C.DIM, "r")
  local e = korrOf(pi)
  local nowT = s.trim and string.format("%+.0f %%", s.trim) or "--"
  txt(rx, y1 + fXS, nowT, FONT_XL, C.TXT, "r")
  local yR = y1 + fXS + fh(FONT_XL)
  txt(rx, yR, e and e.n > 0 and string.format("gespeichert %s  (%dx)", cellLabel(w, pi), e.n) or "noch nicht erflogen", FONT_XS, C.DIM, "r")
  local neutral = s.stick == nil or math.abs(s.stick) <= 5
  txt(rx, yR + fXS + 2, neutral and "Knueppel neutral" or "Knueppel nicht neutral", FONT_XS, neutral and C.GN or C.YE, "r")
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
    if lock then lab = "auf Punkt " .. vTxt(P[s.lockI].v)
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
  local nc = hp and newCurve(w, hp)
  local pts = {}
  for i, p in ipairs(P) do
    local y = top + 2 + i * rowH
    local e = korrOf(i)
    local has = e and e.n > 0
    if has then done = done + 1 end
    local cc = has and C.TXT or C.DIM
    txt(cols[1], y, vTxt(p.v) .. (s.sup[i] and "" or " ~"), font, cc)
    local hi = hp and pointAt(hp, p.x)
    txt(cols[2], y, hi and string.format("%+.1f %%", hp[hi][2]) or "kein Pkt", font, hi and cc or C.YE)
    txt(cols[3], y, has and cellLabel(w, i) or "-", font, has and C.GN or C.DIM)
    local o = nc and nc[i]
    if o and o.y then
      txt(cols[4], y, string.format("%+.1f %%%s", o.y, o.src == "calc" and " ber." or ""), font, o.src == "calc" and C.CY or C.TXT)
      pts[#pts + 1] = {p.v, o.d, o.src == "calc"}
    else
      txt(cols[4], y, s.sup[i] and "offen" or "-", font, s.sup[i] and C.YE or C.DIM)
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
    local v0, v1 = math.min(P[1].v, P[#P].v), math.max(P[1].v, P[#P].v)
    local X = function(v) return gx0 + 10 + (v - v0) / math.max(v1 - v0, 1) * (gx1 - gx0 - 20) end
    local Y = function(d) return mid - d / mx * (gy1 - gy0) * 0.4 end
    txt(gx0 + 4, Y(mx) - fXS / 2, string.format("%+.1f %%", mx), FONT_XS, C.DIM)
    for i, q in ipairs(pts) do
      lcd.color(q[3] and C.CY or C.GN)
      lcd.drawFilledCircle(math.floor(X(q[1])), math.floor(Y(q[2])), 3)
      lcd.color(C.DIM)
      if i > 1 then lcd.drawLine(math.floor(X(pts[i - 1][1])), math.floor(Y(pts[i - 1][2])), math.floor(X(q[1])), math.floor(Y(q[2]))) end
    end
  end
  lcd.color(C.HEAD); lcd.drawFilledRectangle(0, Hd - 2 * fS - 10, Wd, 2 * fS + 10)
  local nSup = 0
  for i = 1, rows do if s.sup[i] then nSup = nSup + 1 end end
  txt(10, Hd - 2 * fS - 6, string.format("%d erflogen, %d Stuetzp. (~ ber.)%s", done, nSup,
    s.plan and "" or ", ohne Plan"), FONT_S, C.TXT)
  -- 1.7: Knoepfe direkt im Bild (Christoph 31.12.). Schreibt die Kurve erst beim zweiten Tippen innert 4 s.
  local now = os.clock()
  if w.arm and now - w.arm.t > 4 then w.arm = nil end
  local bh = 2 * fS + 2
  local bw = math.floor(math.min(170, (Wd - 20) / 4))
  local by = Hd - bh - 4
  w.btns = {}
  for k, b in ipairs({{"take", "UEBERNEHMEN"}, {"undo", "RUECKGAENGIG"}}) do
    local bx = Wd - 8 - (3 - k) * (bw + 8)
    local armed = w.arm and w.arm.id == b[1]
    lcd.color(armed and C.YE or (b[1] == "take" and C.BL or C.DG))
    lcd.drawFilledRectangle(bx, by, bw, bh)
    txt(bx + bw / 2, by + 2, armed and "NOCHMAL TIPPEN" or b[2], FONT_S, armed and C.BG or C.TXT, "c")
    txt(bx + bw / 2, by + 2 + fS, armed and "zum Bestaetigen" or (b[1] == "take" and "in Kurve H" or "letzte Uebernahme"), FONT_XS, armed and C.BG or C.DIM, "c")
    w.btns[#w.btns + 1] = {id = b[1], x = bx, y = by, w = bw, h = bh}
  end
  local msg = (w.msgT and now - w.msgT < 8) and w.msg or nil
  local line2 = msg or "Knopf 2x tippen, daneben = Konfiguration"
  local maxW = Wd - 2 * (bw + 8) - 24
  lcd.font(FONT_XS)
  while #line2 > 8 and lcd.getTextSize(line2) > maxW do line2 = line2:sub(1, -6) .. ".." end
  txt(10, Hd - fS - 4, line2, FONT_XS, msg and C.YE or C.DIM)
end

-- 1.7: Beruehrung auf einem Knopf bis und mit Loslassen abfangen (sonst oeffnet Ethos das Konfig-Menue, Hinweis aus
-- dem TilePanel-Skript); Beruehrungen daneben gehen an Ethos (Konfiguration erreichbar wie bisher). Am Sender zu testen.
local function killEv(value)
  if system and system.killEvents then pcall(system.killEvents, value) end
end

local function event(w, category, value, x, y)
  local EVT_T = rawget(_G, "EVT_TOUCH")
  if EVT_T == nil or category ~= EVT_T then return false end
  local START, FIN = rawget(_G, "TOUCH_START"), rawget(_G, "TOUCH_END")
  if value == START then
    w.tOwn = false
    for _, b in ipairs(w.btns or {}) do
      if x and y and x >= b.x and x <= b.x + b.w and y >= b.y and y <= b.y + b.h then
        w.tOwn = true
        local now = os.clock()
        if w.arm and w.arm.id == b.id and now - w.arm.t <= 4 then
          w.arm = nil
          w.msg = (b.id == "take") and takeOver(w) or undoH(w)
          w.msgT = now
          haptic()
        else
          w.arm = {id = b.id, t = now}
          tone(1000, 40)
        end
        lcd.invalidate()
        killEv(value)
        return true
      end
    end
    return false
  end
  if w.tOwn then
    if value == FIN then w.tOwn = false end
    killEv(value)
    return true
  end
  return false
end

local function paint(w)
  local Wd, Hd = lcd.getWindowSize()
  w.memKB = collectgarbage("count")
  colors()
  lcd.color(C.BG); lcd.drawFilledRectangle(0, 0, Wd, Hd)
  if not S then step(w, os.clock()) end
  -- 1.7.2: Speicher je Abschnitt der ersten 3 Bilder ins Protokoll (am Sender sprang das erste Bild um 76 KB)
  local ph = (w.nPaint or 0) < 3 and {w.memKB} or nil
  w.nPaint = (w.nPaint or 0) + 1
  if ph then ph[#ph + 1] = collectgarbage("count") end
  local s = S
  local hh = fh(FONT_S) + 6
  lcd.color(C.HEAD); lcd.drawFilledRectangle(0, 0, Wd, hh)
  txt(6, 3, "TEST", FONT_S, C.YE)
  txt(70, 3, string.format("KLAPPENTRIMM  %s  Lua %.0f KB", tostring(s.model or ""), w.memKB or 0), FONT_S, C.CY)
  local right = s.flying and string.format("Punkt %d / %d", s.lockI or s.near or 0, #s.P) or "AM BODEN"
  if ph then ph[#ph + 1] = collectgarbage("count") end
  local hc = hCurve(w)
  if not hc then right = "KURVE H FEHLT" end
  txt(Wd - 6, 3, right, FONT_S, hc and C.DIM or C.YE, "r")
  if ph then ph[#ph + 1] = collectgarbage("count") end
  -- 1.7.3: am Boden immer die Bodenansicht mit Knoepfen, auch ohne Fahrtwert (Logger aus, Test am Tisch)
  if s.flying then w.btns = nil; paintFlight(w, Wd, Hd, hh) else paintGround(w, Wd, Hd, hh) end
  if ph then
    ph[#ph + 1] = collectgarbage("count")
    MEM.pin[#MEM.pin + 1] = string.format("Bild %d (%s): Start %.0f, Zustand %+.0f, Kopf %+.0f, Kurve %+.0f, Inhalt %+.0f KB",
      w.nPaint, s.flying and "Flug" or "Boden", ph[1], ph[2] - ph[1], ph[3] - ph[2], ph[4] - ph[3], ph[5] - ph[4])
    memFlush(os.clock())
  end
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
  local tl = trimList()
  table.insert(tl, 1, {"Automatisch (Hoehe)", 0})
  tl[#tl + 1] = {"Quelle von Hand", 9}
  addCh(w, "Hoehentrimmung", "trimM", tl)
  if (w.trimM or 0) == 9 then addSrc(w, "  Trimm-Quelle", "tr") end
  local ts = trimSrc(w, os.clock())
  local tv = pct(ts)
  line("  gelesen", ts and string.format("%s = %s", srcName(ts), tv and string.format("%+.1f %%", tv) or "--") or "keine Trimmung gefunden")

  local s = S
  form.addLine("FAHRTEN (13 Punkte)")
  if s and s.plan then
    line("  Klappenplan", (s.plan.file or ""):match("[^/]*$") .. " (Plane-Analyzer)")
    addCh(w, "  Fahrten aus", "usePlan", {{"Klappenplan", 0}, {"Konfiguration", 1}})
    if (w.usePlan or 0) == 0 then addCh(w, "  Plan-Zeile 1 liegt bei", "dir", {{"Geber -100 %", 0}, {"Geber +100 %", 1}}) end
  else
    line("  Klappenplan", "keiner (klappenplan_" .. modelSlug(currentModelName()) .. ".lua aus dem Plane-Analyzer)")
  end
  addNum(w, "Stuetzpunkte: Abstand mind. km/h", "gapV", 1, 30)
  if s then
    for i, g in ipairs(s.P) do
      local t = string.format("%s km/h", vTxt(g.v))
      if g.f then t = t .. string.format(", Klappe %+.1f", g.f) end
      if g.h then t = t .. string.format(", Hoehe %+.1f", g.h) end
      t = t .. (s.sup[i] and (i == s.best and ", Stuetzpunkt (bestes Gleiten)" or ", Stuetzpunkt") or ", gerechnet")
      if s.plan and (w.usePlan or 0) == 0 then line(string.format("  %d (Geber %+.0f %%)", i, g.x), t)
      else addNum(w, string.format("Fahrt %d (Geber %+.0f %%) km/h", i, g.x), "v" .. i, 10, 400) end
    end
    local up, dn = true, true
    for i = 2, NPTS do
      if s.P[i].v <= s.P[i - 1].v then up = false end
      if s.P[i].v >= s.P[i - 1].v then dn = false end
    end
    if not (up or dn) then line("  ACHTUNG", "Fahrten muessen von 1 bis 13 stetig zu- oder abnehmen") end
  end
  addNum(w, "Fangbereich +- (0.1 %)", "cap", 5, 100)
  addNum(w, "Mittelung ohne Phygoide (s)", "avgS", 8, 30)
  addNum(w, "Im Mittel innerhalb +- km/h", "stabV", 1, 10)

  form.addLine("HOEHENKURVE")
  local cl = curveList()
  cl[#cl + 1] = {"---", -1}
  addCh(w, "Hoehenkurve (Speed-Regler)", "hCurve", cl)
  addCh(w, "Kurvenwerte in Lua", "cUnit", {{"Prozent", 1}, {"Zehntelprozent", 2}, {"1024 = 100 %", 3}})
  local hp = curveRead(w, hCurve(w))
  if hp and s then
    local miss = {}
    for _, g in ipairs(s.P) do if not pointAt(hp, g.x) then miss[#miss + 1] = vTxt(g.v) end end
    line("  Punkte", string.format("%d, erster %+.0f/%+.1f %%", #hp, hp[1][1], hp[1][2]))
    line("  Passend", #miss == 0 and string.format("alle %d Fahrten haben einen Kurvenpunkt", #s.P) or
      ("kein Kurvenpunkt fuer " .. table.concat(miss, ", ") .. " km/h"))
  elseif w.hCurve and w.hCurve >= 0 then
    line("  Punkte", "nicht lesbar (Lua-Zugriff am Sender pruefen)")
  end

  form.addLine("ERFLOGEN")
  local done = 0
  if s then for i = 1, NPTS do local e = s.K[i]; if e and e.n > 0 then done = done + 1 end end end
  line("  Punkte", string.format("%d von %d erflogen", done, s and #s.P or 0))
  local nc, b = nil, nil
  if hp then nc, _, b = newCurve(w, hp) end
  if nc and s and s.plan then
    line("  Form", b and b ~= 0 and string.format("Hoehenruder-Spalte, %.1f %% Kurve pro Grad", b) or "Hoehenruder-Spalte (noch 2 Punkte noetig)")
  end
  addNum(w, "Trimmwert in Kurve (%, 100 = 1:1)", "trimF", -200, 200)
  l = form.addLine("Trimmung in Hoehenkurve")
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

-- ---------------------------------------------------------------- Quelle "Soll-Fahrt"

-- 1.6 (Christoph 30.12.): Soll-Fahrt am Speed-Regler auch ohne Widget auf dem Bildschirm. Einschalten unter
-- Modell -> Lua; anzeigen mit einem normalen Wert-Widget. Ansage, sobald der Regler 0.6 s auf einem neuen Punkt
-- steht; am Punkt mit dem besten Gleiten zusaetzlich ein Doppelton. Nur Anzeige/Ansage, nie im Steuerweg.
local function srcState(now)
  local Q = SRC
  local m = currentModelName()
  if Q.model ~= m or not Q.P or now - (Q.planT or -99) > 60 then
    Q.model, Q.planT = m, now
    local w = LASTW or create()
    Q.P, Q.sup, Q.best = makeGrid(w, loadPlan(m))
  end
  return Q
end

local function srcInit(source)
  source:value(0)
  pcall(source.decimals, source, 1)
  local u = rawget(_G, "UNIT_KPH") or rawget(_G, "UNIT_KMH") or rawget(_G, "UNIT_KILOMETER_PER_HOUR")
  if u then pcall(source.unit, source, u) end
end

local function srcWakeup(source)
  local now = os.clock()
  -- Ethos ruft Quellen in jedem Durchlauf auf: hoechstens 20x pro Sekunde rechnen (1.7.1, weniger Speicher-Muell)
  if SRC.runT and now - SRC.runT < 0.05 and now >= SRC.runT then return end
  SRC.runT = now
  local Q = srcState(now)
  Q.activeT = (Q.cfg.say or 1) == 1 and now or nil
  local sl = validSource(Q.cfg.sl) or (LASTW and LASTW.sl)
  local x = pct(sl)
  if not x then return end
  local P = Q.P
  x = clamp(x, -100, 100)
  local v, bi, bd = P[#P].v, 1, 1e9
  for i = 2, #P do
    if x <= P[i].x then v = P[i - 1].v + (x - P[i - 1].x) / (P[i].x - P[i - 1].x) * (P[i].v - P[i - 1].v); break end
  end
  for i = 1, #P do local d = math.abs(x - P[i].x); if d < bd then bd, bi = d, i end end
  local r = math.floor(v * 10 + 0.5) / 10
  if r ~= Q.last then Q.last = r; source:value(r) end
  -- Ansage: nur eingerastet (Fangbereich wie im Widget, Vorgabe 2 %)
  local cap = ((LASTW and LASTW.cap) or 20) / 10
  if bd > cap then Q.candI = nil; return end
  if Q.saidI == nil then Q.saidI = bi; return end         -- nach dem Einschalten nichts ansagen
  if bi == Q.saidI then Q.candI = nil; return end
  if Q.candI ~= bi then Q.candI, Q.candT = bi, now; return end
  if now - Q.candT >= 0.6 then
    Q.saidI, Q.candI = bi, nil
    if (Q.cfg.say or 1) == 1 then
      if bi == Q.best then tone(1000, 70); tone(1400, 70) end
      sayKmh(P[bi].v)
    end
  end
end

local function srcConfigure(source)
  local Q = SRC
  local l = form.addLine("Speed-Regler")
  form.addSourceField(l, nil, function() return Q.cfg.sl end, function(v) Q.cfg.sl = v end)
  l = form.addLine("Ansage beim Wechsel")
  form.addChoiceField(l, nil, {{"Ein", 1}, {"Aus", 2}}, function() return Q.cfg.say or 1 end, function(v) Q.cfg.say = v end)
  local q = srcState(os.clock())
  local t = {}
  for i, g in ipairs(q.P) do t[#t + 1] = vTxt(g.v) .. (i == q.best and "*" or "") end
  line("Fahrten", table.concat(t, " "))
end

local function srcRead(source)
  SRC.cfg.sl = validSource(storage.read("sl"))
  local v = storage.read("say")
  SRC.cfg.say = (type(v) == "number") and v or 1
end

local function srcWrite(source)
  storage.write("sl", SRC.cfg.sl)
  storage.write("say", SRC.cfg.say or 1)
end

-- 1.7.1 Speicher-Protokoll (Christoph 31.12.: "Lua has used too much RAM" 2 s nach dem Anzeigen). Schreibt
-- scripts/klappentrimm/speicher.txt: Lua-Speicher (KB) vor/nach jedem Aufruf, jede Sekunde und sofort bei einem
-- Sprung > 30 KB; die letzten Zeilen zeigen nach dem Abbruch, welcher Aufruf wie viel brauchte.
local function memNote(tag, a, b)
  local now = os.clock()
  if b > MEM.peak then MEM.peak = b end
  MEM.n[tag] = (MEM.n[tag] or 0) + 1
  local jump = b - a > 30
  if jump then memJump(tag, a, b) end
  if jump or now - MEM.flushT >= 10 then
    local rate = {}
    for k, v in pairs(MEM.n) do rate[#rate + 1] = k .. "=" .. v end
    MEM.lines[#MEM.lines + 1] = string.format("t=%.1f %s %.0f->%.0f KB%s (Aufrufe %s)", now, tag, a, b,
      jump and " SPRUNG" or "", table.concat(rate, " "))
    while #MEM.lines > 25 do table.remove(MEM.lines, 1) end
    MEM.n = {}
    memFlush(now)
  end
end
-- 1.7.12: nur create gibt etwas zurueck. Vorher kamen aus jedem wakeup zwei Werte (nil, nil), die Ethos liegen liess:
-- dieses Protokoll war damit selbst die Ursache des langsamen Anstiegs seit 1.7.1.
local function memWrap(tag, f)
  if tag == "create" then
    return function(...)
      local a = collectgarbage("count")
      local r = f(...)
      memNote(tag, a, collectgarbage("count"))
      return r
    end
  end
  return function(...)
    local a = collectgarbage("count")
    f(...)
    memNote(tag, a, collectgarbage("count"))
  end
end

local function init()
  -- Speicher: Lua-Muellabfuhr frueher starten (Vorgabe 200 % liess den Speicher bis aufs Doppelte wachsen, Ethos beendete Lua)
  if not pcall(collectgarbage, "incremental", 120, 200) then pcall(collectgarbage, "setpause", 120) end
  system.registerWidget({
    key = "kltrim1",
    name = "Klappentrimm",
    create = memWrap("create", create),
    paint = memWrap("paint", paint),
    wakeup = memWrap("wakeup", wakeup),
    configure = memWrap("konfig", configure),
    event = event,
    read = read,
    write = write,
  })
  if system.registerSource then
    system.registerSource({key = "KTsoll", name = "Soll-Fahrt", init = srcInit, wakeup = memWrap("quelle", srcWakeup),
      configure = srcConfigure, read = srcRead, write = srcWrite})
  end
end

local M = {init = init}
M._test = {srcWakeup = srcWakeup, srcInit = srcInit, src = function() return SRC end, newCurve = newCurve,
  supportOf = supportOf, modelSlug = modelSlug, step = step, state = function() return S end, reset = function() S = nil end, create = create,
  paint = paint, wakeup = wakeup, event = event, configure = configure, takeOver = takeOver, undoH = undoH, curveRead = curveRead}
return M
