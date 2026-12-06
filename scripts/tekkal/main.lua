-- @widget  TEK-Kalibrierung
-- @version 2.0-dev
-- TEK-Kalibrierung fuer Ethos -- Vollbild-Widget fuer den SM GPS-Logger 3 (Airspeed ueber die TEK-Duese).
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
-- >>> BEGIN shared/density.lua
-- Shared Module: density.lua
-- Einheitliche ISA-Luftdichte-Korrektur (Normdichte rho0 = 1.225 kg/m^3 auf Meereshöhe).
-- Wird identisch in flight-core, aero-core und allen Ethos-Widgets verwendet.
local MM_DENSITY = {}

MM_DENSITY.RHO0 = 1.225

-- Dichteverhaeltnis sigma = rho(h) / rho0 nach ISA (h in Meter ueber Meer, begrenzt auf -500..8000 m)
function MM_DENSITY.sigma(altMsl)
  local h = tonumber(altMsl) or 0
  if h < -500 then h = -500 elseif h > 8000 then h = 8000 end
  return (1 - 2.25577e-5 * h) ^ 4.25588
end

function MM_DENSITY.rho(altMsl)
  return MM_DENSITY.RHO0 * MM_DENSITY.sigma(altMsl)
end

-- IAS (auf Normdichte kalibriert) -> TAS bei Hoehe altMsl (m MSL)
function MM_DENSITY.iasToTas(ias, altMsl)
  if type(ias) ~= "number" then return nil end
  return ias / math.sqrt(MM_DENSITY.sigma(altMsl))
end

-- TAS -> IAS (Normdichte) bei Hoehe altMsl (m MSL)
function MM_DENSITY.tasToIas(tas, altMsl)
  if type(tas) ~= "number" then return nil end
  return tas * math.sqrt(MM_DENSITY.sigma(altMsl))
end

-- Skaliert Polaren-Sinken von Normdichte auf lokale Dichte: v_tas = v_ias / sqrt(sigma), w_tas = w_ias / sqrt(sigma)
function MM_DENSITY.speedScale(altMsl)
  return 1 / math.sqrt(MM_DENSITY.sigma(altMsl))
end
-- <<< END shared/density.lua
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
-- Bestimmt in einem Flug:
--   1. den Airspeed-Faktor des Loggers (Einstellung 80..120 %) gegen das GPS, der Wind wird dabei
--      mitgeschaetzt (Kreise mit gleichbleibender Fahrt, dazu Geraden in verschiedene Richtungen),
--   2. wie gut die TEK-Duese kompensiert und welche elektronische Korrektur das TEK-Vario braucht
--      (Fahrtwechsel geradeaus: hochziehen, andruecken).
-- Am Flugende stehen beide Werte auf dem Schirm und in ergebnis_<Modell>.txt neben diesem Skript.
--
-- Physik (eine Duese misst beides):
--   Die TEK-Duese senkt den Druck um c * q (q = Staudruck, ideal c = 1). Der Logger rechnet daraus die
--   Fahrt v_mess = sqrt(c) * v und das TEK-Vario = Steigen + c * d(v^2/2g)/dt.
--   Fahrt:  k = v_wahr / v_mess. Neuer Logger-Faktor = alter Faktor * k.
--   TEK:    TE_wahr = TE_mess + x * d(v_mess^2/2g)/dt mit x = (1 - c)/c. Ist die Fahrt richtig gemessen
--           (statischer Druck im Rumpf stimmt), ist x = k^2 - 1. Das Widget misst x zusaetzlich direkt.
--   Elektronische Korrektur pro Modell statt Duese oder Logger aendern (1.2): dieses Skript registriert
--   zwei Quellen. "Fahrt korr." = Logger-Fahrt * airK (IAS in m/s, als "Fahrt Staudruck" in SkyNavigator,
--   Sollfahrt, Polarflug waehlen), "TEK korr." = TEK-Vario + x * d(v^2/2g)/dt aus der Logger-Fahrt (als
--   Vario mit Vario-Art TE oder im Ethos-Vario). Beide Werte stellt man in der Konfiguration ein oder
--   uebernimmt die Messung mit UEBERNEHMEN. Gemessen wird immer gegen die rohe Logger-Fahrt, eine schon
--   eingestellte Korrektur verfaelscht die neue Messung also nicht. Der Logger-Faktor muss dann so bleiben,
--   wie er beim Messen war (Vorgabe 100 %).
--   Die Korrekturen, die Fahrt-Einstellungen und die Sensornamen liegen in korrektur_<Modell>.txt. Damit
--   rechnen die Quellen auch, wenn das Widget nicht auf einem Bildschirm des Modells liegt (es muss nur
--   einmal konfiguriert worden sein).
--
-- Kurs (1.3): aus den GPS-Positionen (Peilung zwischen Fixes ab 3 m). Die "Flugrichtung" des SM-Loggers
--   (DIY 0522) ist KEIN Kurs ueber Grund (bleibt im Flug vor dem Piloten in einem Bereich von ~170 Grad),
--   damit wurden kaum Kreise erkannt. Eine Kurs-Quelle gilt nur ohne GPS-Position (FrSky-GPS).
-- Fahrt-Faktor (Kreise): gleitendes Fenster (Stuetzwert alle 0.5 s, hoechstens 120 s); ein Kreis ist fertig,
--   sobald sich der Kurs im Fenster um 360 Grad gedreht hat, egal wie langsam oder mit Geraden dazwischen.
--   Fit |Bodenvektor - Wind| = k * Fahrt_horizontal ueber Wind Ost/Nord und k (Kasa-Startwert, dann
--   Gauss-Newton, pro wakeup ein Schritt). Fahrt_horizontal = sqrt(TAS^2 - Vario^2), TAS aus der
--   Logger-Fahrt (IAS, Normatmosphaere wie SkyNavigator 1.27). Der Fit rechnet Punkt fuer Punkt, die Fahrt
--   darf also schwanken (bis 20 %). Ein Kreis zaehlt, wenn die Punkte auf dem Kreis liegen (Rest unter
--   2 m/s und 12 % der Fahrt) und der Wind kleiner als die Fahrt ist. Ergebnis = Median der Kreise.
--   Gepruefter Flug ASW-17 13.11.: 15 Kreise, 13 davon k 1.03..1.08, Rest 0.4..1.6 m/s.
-- Motor (1.3): Motor-Quelle (Gas/Schalter, laeuft ueber Schwelle) und/oder Vario am Anschlag (ab 8 m/s);
--   bis 15 s danach (Ausgleiten nach dem Steigflug) zaehlen keine Kreise, Geraden und TEK-Werte. Die
--   TEK-Werte laufen 2..4 s verzoegert in die Summen, damit der Motorbeginn vor dem Erkennen nicht mitzaehlt.
-- Bedienung (1.9, Christoph 04.12.2026): Uebernehmen nur in der Konfiguration (Knopf UEBERNEHMEN) und nur am
--   Boden, keine Schalter mehr (die Schalter von 1.3/1.4 und "nach der Landung automatisch" sind weg, ihre
--   Speicherplaetze bleiben). Neu begonnen wird von selbst bei jedem Start nach mind. 20 s am Boden (vorher
--   mind. 30 s Flug). Ohne Druck auf UEBERNEHMEN bleibt die bestehende Korrektur unveraendert.
-- Sensor (1.5): Vorgabe "SM GPS-Logger 3", das Widget sucht Airspeed, TEK-Vario, GPS, GPS-Geschw. und GPS-Hoehe
--   selbst (S.Port-AppID mit Instanz 0..15, sonst Ethos-Name; Vario von der hoechsten Instanz her, weil der
--   Logger eine andere Instanz bekommt, wenn der Empfaenger ein eigenes Vario hat). "Manuell" zeigt die
--   Quellen zum Selberwaehlen wie bis 1.4; die von Hand gewaehlten Quellen bleiben gespeichert.
-- Fahrt-Faktor (Geraden): nach einem Kreis gilt dessen Wind 3 min (+-150 m). Geradeaus (Drehrate unter
--   4 Grad/s seit 3 s) jede Sekunde k = |Boden - Wind| / Fahrt, getrennt nach Fahrtbereich (10 km/h)
--   und Himmelsrichtung (4 Viertel). Ein Bereich gilt, wenn zwei gegenueberliegende Viertel Werte haben
--   (Windfehler hebt sich auf). Zeigt, ob der Faktor von der Fahrt abhaengt.
-- TEK (geradeaus, Drehrate unter 15 Grad/s, Vario nicht am Anschlag): Raster 0.1 s, Energie E = v^2/2g, beide Reihen mit 0.25 s
--   geglaettet und hochpass-gefiltert (4 s), dann TE_hp gegen dE_hp regressiert, fuer Verzoegerungen
--   -0.5..+1.0 s; es gilt die Verzoegerung mit dem kleinsten Rest. x = -Sxy/Sxx.
--
-- Alle Zahlenfelder der Konfiguration sind ganzzahlig.

local KMH = 3.6
local G = 9.81
local STORE_VER = 1
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

-- ---------------------------------------------------------------- Einstellungen

local SOURCE_KEYS = {"air", "vario", "gpsSpd", "gpsCrs", "gps", "alt"}

-- Reihenfolge nur am Ende erweitern: Ethos-Storage arbeitet nach Aufrufreihenfolge.
local NUM_DEFS = {
  {key = "airUnit",   def = 1},    -- 1 automatisch (ohne Einheit: Knoten), 2 km/h, 3 Knoten, 4 m/s
  {key = "airKind",   def = 1},    -- 1 Logger liefert IAS (Normdichte), 2 TAS
  {key = "altKind",   def = 1},    -- 1 Hoehe ue. M. (GPS), 2 Hoehe ueber Start + Platzhoehe
  {key = "fieldAlt",  def = 400},  -- Platzhoehe ue. M. (m)
  {key = "curFactor", def = 100},  -- Airspeed-Faktor, der jetzt im Logger steht (%)
  {key = "tekX",      def = 0},    -- elektronische TEK-Korrektur fuer die Quelle "TEK korr." (0.1 %)
  {key = "tekLag",    def = 0},    -- Verzoegerung der Korrektur (0.1 s), mit UEBERNEHMEN gesetzt
  {key = "tones",     def = 1},    -- Toene bei Kreis gezaehlt / verworfen
  {key = "circles",   def = 3},    -- so viele Kreise braucht der Fahrt-Faktor
  {key = "manSec",    def = 30},   -- so viele Sekunden Fahrtwechsel braucht die TEK-Messung
  {key = "airK",      def = 1000}, -- Fahrt-Korrektur fuer die Quelle "Fahrt korr." (0.1 %, auf die Logger-Fahrt)
  {key = "motorThr",  def = -800}, -- Motor laeuft, wenn die Motor-Quelle darueber liegt (-1024..1024)
  {key = "motorAuto", def = 1},    -- 1 Motor auch am Vario erkennen (ab 8 m/s), 2 nur Motor-Quelle
}
-- 1.3: Quellen nach den Zahlen gespeichert (alte Konfigurationen bleiben gueltig)
local EXTRA_SRC = {"motor", "swTake", "swReset"}
-- 1.4: Zahlen nach den Quellen von 1.3
local EXTRA_NUM = {
  {key = "autoTake",  def = 2},    -- 1 nach der Landung automatisch uebernehmen, 2 nein
}

local function clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

local function lpf(prev, x, dt, tau)
  if prev == nil then return x end
  if tau <= 0.05 then return x end
  return prev + (1 - math.exp(-dt / tau)) * (x - prev)
end

local function validSource(source)
  if source and type(source) ~= "boolean" then return source end
  return nil
end

local function readNumber(source)
  if not validSource(source) then return nil end
  local ok, v = pcall(source.value, source)
  if ok and type(v) == "number" then return v end
  return nil
end

local function unitIs(src, name, txt)
  local ok, u = pcall(src.unit, src)
  if not ok then return false end
  local c = rawget(_G, name)
  return (c ~= nil and u == c) or u == txt
end

-- km/h-Einheit von Ethos: der Name der Konstante ist nicht fest (UNIT_KPH, UNIT_KMH ...), darum _G durchsuchen
-- (wie SkyNavigator 1.41; vorher wurde km/h ohne passende Konstante als Knoten gelesen, x1.85)
local kmhU = nil
local function isKmh(src)
  local ok, u = pcall(src.unit, src)
  if not ok or u == nil then return false end
  if u == "km/h" then return true end
  if kmhU == nil then
    kmhU = false
    for k, v in pairs(_G) do
      if type(k) == "string" and k:sub(1, 5) == "UNIT_" and (k:find("KPH") or k:find("KMH") or k:find("KM_PER")
        or k:find("KILOMETER_PER") or k:find("KMPH")) then kmhU = v; break end
    end
  end
  return kmhU ~= false and u == kmhU
end

-- Geschwindigkeit eines Sensors in m/s. unitSel: 1 automatisch (fallback), 2 km/h, 3 kn, 4 m/s
local function speedMs(src, unitSel, fallback)
  local v = readNumber(src)
  if v == nil then return nil end
  local u = unitSel or 1
  if u == 1 then
    if unitIs(src, "UNIT_METER_PER_SECOND", "m/s") then u = 4
    elseif unitIs(src, "UNIT_KPH", "km/h") or unitIs(src, "UNIT_KMH", "km/h") or unitIs(src, "UNIT_KILOMETER_PER_HOUR", "km/h")
      or isKmh(src) then u = 2
    elseif unitIs(src, "UNIT_KNOT", "kn") or unitIs(src, "UNIT_KNOTS", "kn") then u = 3
    elseif unitIs(src, "UNIT_MPH", "mph") then u = 5
    else u = fallback end
  end
  if u == 2 then return v / KMH end
  if u == 3 then return v * 0.514444 end
  if u == 5 then return v * 0.44704 end
  return v
end

local function extractLatLon(v)
  if type(v) ~= "table" then return nil end
  local lat = v.lat or v.latitude or v.Lat or v.Latitude or v[1]
  local lon = v.lon or v.lng or v.long or v.longitude or v.Lon or v.Longitude or v[2]
  if type(lat) == "number" and type(lon) == "number" then return lat, lon end
  return nil
end

local function readPosition(src)
  if not validSource(src) then return nil end
  local ok, v = pcall(src.value, src)
  if ok then
    local la, lo = extractLatLon(v)
    if la then return la, lo end
  end
  if OPTION_LATITUDE and OPTION_LONGITUDE then
    local ok1, la = pcall(src.value, src, {options = OPTION_LATITUDE})
    local ok2, lo = pcall(src.value, src, {options = OPTION_LONGITUDE})
    if ok1 and ok2 and type(la) == "number" and type(lo) == "number" then return la, lo end
  end
  return nil
end

local R_EARTH = 6371000
local function distM(la1, lo1, la2, lo2)
  local dLat = math.rad(la2 - la1)
  local dLon = math.rad(lo2 - lo1) * math.cos(math.rad((la1 + la2) / 2))
  return math.sqrt(dLat * dLat + dLon * dLon) * R_EARTH
end
local function bearingDeg(la1, lo1, la2, lo2)
  local p1, p2, dl = math.rad(la1), math.rad(la2), math.rad(lo2 - lo1)
  local y = math.sin(dl) * math.cos(p2)
  local x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl)
  return math.deg(atan2(y, x)) % 360
end

-- vorzeichenbehaftete Kursaenderung a -> b in Grad (-180..180)
local function angDiff(a, b) return ((b - a + 540) % 360) - 180 end

local function playToneSafe(freq, len)
  if not (system and system.playTone) then return end
  pcall(system.playTone, math.floor(freq + 0.5), math.floor(len + 0.5), 0)
end

local function currentModelName()
  if model and model.name then
    local ok, name = pcall(model.name)
    if ok and type(name) == "string" then return name end
  end
  return nil
end

-- ---------------------------------------------------------------- Zustand (einmal pro Skript)
-- Widget und Quellen ("TEK korr.", "Fahrt korr.") teilen sich Messung und Einstellungen. Die Einstellungen
-- kommen vom Widget; liegt es nicht auf einem Bildschirm des aktiven Modells, aus korrektur_<Modell>.txt.

local CFG = nil          -- Einstellungen des (letzten) Widgets, CFG.model = sein Modell
local S = nil            -- Messzustand
local WAKE_T = nil        -- 1.6.1: Zeit des letzten Widget-wakeup
local FC = nil           -- Einstellungen aus der Datei (ohne Widget), {model, t, cfg}

local CIRCLE_DT = 0.5    -- Abstand der Kreis-Stuetzwerte (s)
local CIRCLE_MAX = 240   -- Fenster fuer einen Kreis: hoechstens so viele Stuetzwerte (120 s)
local CIRCLE_MIN = 10    -- ein Kreis braucht mindestens so viele Stuetzwerte (5 s)
local MOTOR_HOLD = 15    -- so lange nach dem Motor (s) wird nicht gemessen
local MOTOR_VARIO = 8    -- Vario ab hier gilt als Motorsteigflug (m/s)
local GRID = 0.1         -- Raster der TEK-Messung (s)
local LAG_MIN, LAG_MAX = -5, 10   -- Verzoegerungen in Rasterschritten
local RING = 16

-- ---------------------------------------------------------------- Korrekturen pro Modell
-- korrektur_<Modell>.txt neben diesem Skript, Zeilen key=wert: Korrekturen (tekX, tekLag, airK), Einstellungen der
-- Fahrt und die Namen der Sensoren (air, vario, alt). Damit rechnen die Quellen auch ohne das Widget auf dem
-- Bildschirm. UEBERNEHMEN kann den Widget-Speicher nicht schreiben (das macht Ethos nur beim Schliessen der
-- Konfiguration), deshalb gilt die Datei: read() liest sie, UEBERNEHMEN und write() schreiben sie.
local KORR_NUM = {"tekX", "tekLag", "airK", "airUnit", "airKind", "altKind", "fieldAlt"}
local KORR_SRC = {"air", "vario", "alt", "gps", "motor", "swTake", "swReset"}

local function korrName(mname)
  return "korrektur_" .. tostring(mname or currentModelName() or "Modell"):gsub("[^%w%-_]", "_") .. ".txt"
end

local function srcName(src)
  if not validSource(src) then return "" end
  local ok, n = pcall(src.name, src)
  if ok and type(n) == "string" then return (n:gsub("[\r\n]", " ")) end
  return ""
end

local function readKorr(mname)
  if not (io and io.open) then return nil end
  local ok, f = pcall(io.open, korrName(mname), "r")
  if not (ok and f) then return nil end
  local okR, text = pcall(f.read, f, "*a")
  pcall(f.close, f)
  return MM_TEK.parseRaw(okR and text or "")                 -- V2: gemeinsames Format (shared/tek.lua)
end

local function saveKorr(w)
  if not (io and io.open) then return end
  local t = {}
  for _, k in ipairs(KORR_NUM) do t[#t + 1] = string.format("%s=%d", k, math.floor((w[k] or 0) + 0.5)) end
  local old = readKorr()
  for _, k in ipairs(KORR_SRC) do
    local n = srcName(w[k])
    if n == "" and old and old[k] then n = old[k] end      -- Sensor (noch) nicht gewaehlt: alten Namen behalten
    t[#t + 1] = k .. "=" .. n
  end
  -- V2: gelernter Vario-Faktor pro Modell (schreibt nicht dieses Widget) bleibt beim Uebernehmen erhalten
  if old and tonumber(old.varioFactor) then t[#t + 1] = "varioFactor=" .. old.varioFactor end
  local ok, f = pcall(io.open, korrName(), "w")
  if ok and f then
    pcall(f.write, f, table.concat(t, "\n") .. "\n")
    pcall(f.close, f)
  end
  FC = nil
end

local function applyKorrNums(w, r)
  if not r then return end
  local v = tonumber(r.tekX); if v then w.tekX = clamp(v, -500, 500) end
  v = tonumber(r.tekLag); if v then w.tekLag = clamp(v, 0, RING - 1) end
  v = tonumber(r.airK); if v then w.airK = clamp(v, 500, 2000) end
end

local function loadKorr(w) applyKorrNums(w, readKorr()) end

-- Einstellungen aus der Datei, wenn kein Widget des aktiven Modells laeuft (alle 10 s neu gelesen)
local FIND = nil          -- 1.7: devFind (weiter unten definiert)
local function fileCfg(now, mname)
  if FC and FC.model == mname and now - FC.t < 60 then return FC.cfg end      -- 1.6: 60 s statt 10 s (Datei + Quellensuche)
  local r = readKorr(mname)
  local cfg = nil
  if r then
    cfg = {tones = 2, model = mname, fromFile = true}
    for _, d in ipairs(NUM_DEFS) do cfg[d.key] = d.def end
    for _, k in ipairs(KORR_NUM) do local v = tonumber(r[k]); if v then cfg[k] = v end end
    applyKorrNums(cfg, r)
    for _, k in ipairs(KORR_SRC) do
      local n = r[k]
      if n and n ~= "" and system and system.getSource then
        local ok, src = pcall(system.getSource, n)
        if ok then cfg[k] = validSource(src) end
      end
    end
    -- 1.7: Logger-Sensoren, die per Namen nicht gefunden wurden (oder in der Datei fehlen), ueber die AppID suchen
    if FIND then
      for _, k in ipairs({"air", "vario", "gpsSpd", "gps", "alt"}) do
        if not validSource(cfg[k]) then cfg[k] = FIND(k) end
      end
    end
  end
  FC = {model = mname, t = now, cfg = cfg}
  return cfg
end

-- TEK-Summen eines Abschnitts (2 s), erst nach 2..4 s ohne Motor gezaehlt
local function newSums()
  local p = {sxy = {}, sxx = {}, syy = {}, n = 0, man = 0, used = false}
  for L = LAG_MIN, LAG_MAX do p.sxy[L], p.sxx[L], p.syy[L] = 0, 0, 0 end
  return p
end

local function newState()
  local s = {
    t0 = nil, lastT = nil, flyT = 0,
    buf = {}, cum = 0, bufT = nil, bufCrs = nil, turnNow = 0, motor = false, motorT = nil,
    circles = {}, rejects = 0, fit = nil, lastCircle = nil, lastReject = nil,
    straightT = 0, stLastT = nil, cls = {},
    gridAcc = 0, gridN = 0, okRun = 0,
    rDe = {}, rTe = {}, rDeS = {}, ri = 0,
    sxy = {}, sxx = {}, syy = {}, sn = 0, manSec = 0, pend = nil, wait = nil, pendN = 0,
    model = nil, savedSig = nil, saveT = nil,
  }
  for L = LAG_MIN, LAG_MAX do s.sxy[L], s.sxx[L], s.syy[L] = 0, 0, 0 end
  s.pend = newSums()
  return s
end

local function resetAll()
  S = newState()
end

-- ---------------------------------------------------------------- Kreis-Fit

-- Kasa-Kreis durch die Bodenvektoren: Startwert fuer den Wind.
local function kasa(seg)
  local n = #seg
  local mx, my = 0, 0
  for i = 1, n do local p = seg[i]; mx, my = mx + p[1], my + p[2] end
  mx, my = mx / n, my / n
  local Suu, Svv, Suv, Suuu, Svvv, Suvv, Svuu = 0, 0, 0, 0, 0, 0, 0
  for i = 1, n do
    local p = seg[i]
    local u, v = p[1] - mx, p[2] - my
    local uu, vv = u * u, v * v
    Suu, Svv, Suv = Suu + uu, Svv + vv, Suv + u * v
    Suuu, Svvv, Suvv, Svuu = Suuu + uu * u, Svvv + vv * v, Suvv + u * vv, Svuu + v * uu
  end
  local det = Suu * Svv - Suv * Suv
  local sc = Suu + Svv
  if sc <= 0 or math.abs(det) < 1e-6 * sc * sc then return nil end
  local b1, b2 = 0.5 * (Suuu + Suvv), 0.5 * (Svvv + Svuu)
  return mx + (b1 * Svv - b2 * Suv) / det, my + (b2 * Suu - b1 * Suv) / det
end

-- Ein Gauss-Newton-Schritt fuer (Wx, Wy, k): Rest r_i = |g_i - W| - k * a_i
local function gnStep(seg, f)
  local Wx, Wy, k = f.wx, f.wy, f.k
  local a11, a12, a13, a22, a23, a33, b1, b2, b3 = 0, 0, 0, 0, 0, 0, 0, 0, 0
  for i = 1, #seg do
    local p = seg[i]
    local dx, dy = p[1] - Wx, p[2] - Wy
    local d = math.sqrt(dx * dx + dy * dy)
    if d > 0.1 then
      local j1, j2, j3 = -dx / d, -dy / d, -p[3]
      local r = d - k * p[3]
      a11, a12, a13 = a11 + j1 * j1, a12 + j1 * j2, a13 + j1 * j3
      a22, a23, a33 = a22 + j2 * j2, a23 + j2 * j3, a33 + j3 * j3
      b1, b2, b3 = b1 - j1 * r, b2 - j2 * r, b3 - j3 * r
    end
  end
  -- 3x3 mit Cramer
  local det = a11 * (a22 * a33 - a23 * a23) - a12 * (a12 * a33 - a23 * a13) + a13 * (a12 * a23 - a22 * a13)
  if math.abs(det) < 1e-9 then return false end
  local d1 = b1 * (a22 * a33 - a23 * a23) - a12 * (b2 * a33 - a23 * b3) + a13 * (b2 * a23 - a22 * b3)
  local d2 = a11 * (b2 * a33 - a23 * b3) - b1 * (a12 * a33 - a23 * a13) + a13 * (a12 * b3 - b2 * a13)
  local d3 = a11 * (a22 * b3 - b2 * a23) - a12 * (a12 * b3 - b2 * a13) + b1 * (a12 * a23 - a22 * a13)
  f.wx, f.wy, f.k = Wx + d1 / det, Wy + d2 / det, k + d3 / det
  return true
end

-- Fit eines vollen Kreises in Stuecken (pro wakeup ein Schritt, Ethos bricht lange Aufrufe ab).
local function fitStep(s, now)
  local f = s.fit
  local seg = f.seg
  if f.step == 0 then
    local wx, wy = kasa(seg)
    if not wx then s.fit = nil; s.rejects = s.rejects + 1; s.lastReject = {t = now, why = "Kreis entartet"}; return end
    local sda, saa, sa, sa2 = 0, 0, 0, 0
    for i = 1, #seg do
      local p = seg[i]
      local d = math.sqrt((p[1] - wx) ^ 2 + (p[2] - wy) ^ 2)
      sda, saa, sa, sa2 = sda + d * p[3], saa + p[3] * p[3], sa + p[3], sa2 + p[3] * p[3]
    end
    f.wx, f.wy, f.k = wx, wy, sda / saa
    local n = #seg
    f.am = sa / n
    f.asd = math.sqrt(math.max(sa2 / n - f.am * f.am, 0))
    f.step = 1
    return
  end
  if f.step <= 4 then
    if not gnStep(seg, f) then f.step = 9 else f.step = f.step + 1 end
    return
  end
  -- bewerten
  local res, n = 0, #seg
  for i = 1, n do
    local p = seg[i]
    local d = math.sqrt((p[1] - f.wx) ^ 2 + (p[2] - f.wy) ^ 2) - f.k * p[3]
    res = res + d * d
  end
  local rms = math.sqrt(res / n)
  local wind = math.sqrt(f.wx * f.wx + f.wy * f.wy)
  local tas = f.k * f.am
  local why
  if f.step == 9 then why = "Fit unloesbar"
  elseif f.asd > 0.20 * f.am then why = string.format("Fahrt schwankt %.0f %%", 100 * f.asd / f.am)
  elseif rms > 2.0 or rms > 0.12 * tas then why = string.format("Kreis unruhig (%.1f m/s)", rms)
  elseif wind > 0.8 * tas then why = "Wind zu stark"
  elseif f.k < 0.6 or f.k > 1.6 then why = string.format("Faktor %.2f unplausibel", f.k) end
  s.fit = nil
  if why then
    s.rejects = s.rejects + 1
    s.lastReject = {t = now, why = why}
    if s.tones == 1 then playToneSafe(400, 300) end
    return
  end
  local c = {k = f.k, wx = f.wx, wy = f.wy, wind = wind, from = (math.deg(atan2(f.wx, f.wy)) + 180) % 360,
    v = f.am * f.k, ias = f.ias, alt = f.alt, t = now, rms = rms}
  local cs = s.circles
  cs[#cs + 1] = c
  if #cs > 30 then table.remove(cs, 1) end
  s.lastCircle = c
  if s.tones == 1 then
    playToneSafe(1200, 80)
    playToneSafe(1600, 120)
  end
end

local function median(t)
  local a = {}
  for i = 1, #t do a[i] = t[i] end
  table.sort(a)
  local n = #a
  if n == 0 then return nil end
  if n % 2 == 1 then return a[(n + 1) // 2] end
  return 0.5 * (a[n // 2] + a[n // 2 + 1])
end

-- Ergebnis Fahrt: Median der Kreise, Streuung (halbe Spannweite der mittleren Haelfte)
local function airResult(s)
  local ks = {}
  for i, c in ipairs(s.circles) do ks[i] = c.k end
  local k = median(ks)
  if not k then return nil end
  table.sort(ks)
  local n = #ks
  local spread = 0
  if n >= 2 then
    local lo, hi = ks[math.max(1, math.floor(n * 0.25 + 0.5))], ks[math.min(n, math.ceil(n * 0.75))]
    spread = math.max((hi - lo) / 2, 0)
  end
  return k, spread, n
end

-- Fahrtbereich der Geraden: Mittel der Viertel; gilt, wenn zwei gegenueberliegende Viertel Werte haben
local function classResult(c)
  local sum, n, have = 0, 0, {}
  for q = 0, 3 do
    local e = c[q]
    if e and e.n >= 3 then sum, n, have[q] = sum + e.s / e.n, n + 1, true end
  end
  if n == 0 then return nil end
  local opp = (have[0] and have[2]) or (have[1] and have[3])
  return sum / n, opp, n
end

-- Ergebnis TEK: beste Verzoegerung, x, Bestimmtheit, ungefaehre Unsicherheit
local TEK_SE = 0.05      -- 1.9.1: TEK-Korrektur gilt ab Unsicherheit +-5 %

local function tekResult(s)
  if s.sn < 50 then return nil end
  local best, bestV = nil, -1
  for L = LAG_MIN, LAG_MAX do
    local sxx = s.sxx[L]
    if sxx > 1e-6 then
      local v = s.sxy[L] ^ 2 / sxx
      if v > bestV then best, bestV = L, v end
    end
  end
  if not best then return nil end
  local sxx, sxy, syy = s.sxx[best], s.sxy[best], s.syy[best]
  local x = -sxy / sxx
  local r2 = (syy > 1e-9) and (sxy * sxy / (sxx * syy)) or 0
  local nEff = math.max(s.sn / 10, 3)                      -- Werte im 0.1-s-Raster sind ueber ~1 s verbunden
  local se = math.sqrt(math.max(syy - sxy * sxy / sxx, 0) / (nEff - 2) / (sxx / s.sn * nEff))
  return x, r2, best * GRID, se
end

-- ---------------------------------------------------------------- Messung

-- GPS-Position suchen, wenn keine gewaehlt ist (alle 10 s)
local GPS_FIND = {t = nil, src = nil}
local function findGps(now)
  if GPS_FIND.t and now - GPS_FIND.t < 10 then return GPS_FIND.src end
  GPS_FIND.t, GPS_FIND.src = now, nil
  if not (system and system.getSource) then return nil end
  local cat = rawget(_G, "CATEGORY_TELEMETRY_SENSOR") or rawget(_G, "CATEGORY_TELEMETRY")
  local ok, src
  if cat then ok, src = pcall(system.getSource, {category = cat, appId = 0x0800}) end
  if not (ok and validSource(src)) then ok, src = pcall(system.getSource, "GPS") end
  if ok and validSource(src) and readPosition(src) then GPS_FIND.src = src end
  return GPS_FIND.src
end

-- ---------------------------------------------------------------- Sensor-Wahl (1.5)
-- dev 1 = SM GPS-Logger 3 (Quellen automatisch), 0 = Manuell (Quellen von Hand). w.man haelt die Hand-Werte
-- (gespeichert), w[k] die wirksamen Quellen, mit denen die Messung rechnet.
local DEV_KEYS = {"air", "vario", "gpsSpd", "gps", "alt"}
local DEV_ROLE = {
  air    = {lbl = "Airspeed",    ids = {0x0A00}, names = {"Airspeed", "ASpd", "Fluggeschw.", "Fluggeschwindigkeit", "Air Speed"}},
  vario  = {lbl = "Vario",       ids = {0x0110}, desc = true, names = {"Steigr. Vario", "VSpeed", "Vario"}},
  gpsSpd = {lbl = "GPS-Geschw.", ids = {0x0830}, names = {"GPS-Geschw.", "GSpd", "GPS Speed"}},
  gps    = {lbl = "GPS",         ids = {0x0800}, names = {"GPS"}},
  alt    = {lbl = "GPS-Hoehe",   ids = {0x0820}, names = {"GAlt", "GPS-H\195\182he", "GPS Alt"}},
}
local MAN_NUM = {"airUnit", "airKind", "altKind"}

local function srcCall(s, m)
  local okF, f = pcall(function() return s[m] end)
  if not (okF and type(f) == "function") then return nil end
  local ok, v = pcall(f, s)
  if ok then return v end
  return nil
end

-- echte Quelle? (Ethos liefert fuer ein leeres Feld je nach Version nil, false oder eine Quelle "---")
local function isSet(s)
  if not validSource(s) then return false end
  local none = rawget(_G, "CATEGORY_NONE")
  if none ~= nil and srcCall(s, "category") == none then return false end
  local n = srcCall(s, "name")
  if n == "" or n == "---" then return false end
  return true
end

-- Telemetrie-Quelle ueber AppID (Zahl) oder Namen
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
  if not (ok and isSet(s)) then return nil end
  if cat then
    local c = srcCall(s, "category")
    if c ~= nil and c ~= cat and c ~= rawget(_G, "CATEGORY_TELEMETRY") then return nil end  -- z.B. "TEK korr."
  end
  return s
end

local function devFind(k)
  local R = DEV_ROLE[k]
  for _, id in ipairs(R.ids) do
    for j = 0, 15 do
      local s = getTele(id + (R.desc and 15 - j or j))
      if s then return s end
    end
  end
  for _, n in ipairs(R.names) do
    local s = getTele(n)
    if s then return s end
  end
  return nil
end

FIND = devFind

-- 1.7 Telemetrie-Sensoren "TEK korr." und "Fahrt korr." (DIY, m/s), damit die korrigierten Werte ueberall am Sender
-- waehlbar sind (Telemetrie-Seite, Vario abspielen, andere Widgets), auch ohne SkyNavigator und ohne dieses Widget
-- auf dem Bildschirm (Christoph 20.11.2026). Angelegt beim ersten Mal (gesucht ueber die AppID), Modul wie der
-- Logger, Wert ganzzahlig in 0.01 m/s (unter Ethos 26 ueber value, wie bei SkyNavigator am Sender bestaetigt).
local KS = {}
local KS_DEF = {tek = {name = "TEK korr.", appId = 0x5FF1, dec = 2, lo = -20, hi = 20},
  air = {name = "Fahrt korr.", appId = 0x5FF2, dec = 1, lo = 0, hi = 500}}
local function ksGet(now, key, ref)
  local e = KS[key]
  if e and e.s then return e.s end
  if e and now - e.t < 10 then return nil end
  e = {t = now}
  KS[key] = e
  local D = KS_DEF[key]
  local cat = rawget(_G, "CATEGORY_TELEMETRY_SENSOR") or rawget(_G, "CATEGORY_TELEMETRY")
  local sn
  if cat and system and system.getSource then
    local ok, x = pcall(system.getSource, {category = cat, appId = D.appId})
    if ok and isSet(x) then
      local id = srcCall(x, "appId")
      if id == nil or id == D.appId then sn = x end
    end
  end
  if not sn and model and model.createSensor and rawget(_G, "SENSOR_TYPE_DIY") then
    local ok, x = pcall(model.createSensor, {type = SENSOR_TYPE_DIY})
    if ok and x then
      sn = x
      pcall(sn.name, sn, D.name)
      pcall(sn.appId, sn, D.appId)
      pcall(sn.physId, sn, 0)
    end
  end
  if not sn then return nil end
  local m = ref and srcCall(ref, "module")
  if type(m) == "number" and srcCall(sn, "module") ~= m then pcall(sn.module, sn, m) end
  -- 1.7.2: "Fahrt korr." in km/h (Christoph 20.11.2026), sofern Ethos eine km/h-Konstante hat; sonst m/s
  local un, fac = UNIT_METER_PER_SECOND, 1
  if key == "air" then
    if kmhU == nil then
      kmhU = false
      for k, v in pairs(_G) do
        if type(k) == "string" and k:sub(1, 5) == "UNIT_" and (k:find("KPH") or k:find("KMH") or k:find("KM_PER")
          or k:find("KILOMETER_PER") or k:find("KMPH")) then kmhU = v; break end
      end
    end
    if kmhU then un, fac = kmhU, 3.6 end
  end
  e.fac = fac
  if un then pcall(sn.unit, sn, un); pcall(sn.protocolUnit, sn, un) end
  pcall(sn.protocolDecimals, sn, 2)
  pcall(sn.decimals, sn, D.dec)
  -- 1.7.1: Ein neuer DIY-Sensor hat den Bereich 0..10000, negative Werte kamen als 0 an (Christoph 20.11.2026)
  -- 1.7.3: Ethos nimmt Minimum/Maximum in Schritten der Anzeige-Dezimalen (500 wurde 50.0 km/h, Christoph
  -- 21.11.2026), darum mit 10^Dezimalen; ist es doch in ganzen Einheiten, ist der Bereich nur breiter
  local sc = 10 ^ D.dec
  pcall(sn.minimum, sn, math.floor(D.lo * sc))
  pcall(sn.maximum, sn, math.floor(D.hi * sc))
  e.s = sn
  return sn
end
local function ksWrite(sn, v)
  if KS.raw == nil then
    local ok, ver = pcall(system.getVersion)
    local mj = ok and type(ver) == "table" and tonumber(ver.major) or 0
    KS.raw = mj >= 26 and type(sn.rawValue) == "function"
  end
  local iv = math.floor(v * 100 + 0.5)
  if KS.raw then pcall(sn.rawValue, sn, iv) else pcall(sn.value, sn, iv) end
end
local function ksStep(now)
  local st = S
  if not st or KS.lt == now then return end
  KS.lt = now
  if st.teKorr then local sn = ksGet(now, "tek", st.refSrc); if sn then ksWrite(sn, st.teKorr) end end
  if st.airKorr then local sn = ksGet(now, "air", st.refSrc); if sn then ksWrite(sn, st.airKorr * (KS.air.fac or 1)) end end
end

-- wirksame Quellen und Einstellungen setzen
local function devApply(w)
  local man = w.man or {}
  if (w.dev or 1) == 1 then
    w.found = w.found or {}
    for _, k in ipairs(SOURCE_KEYS) do w[k] = w.found[k] end      -- gpsCrs bleibt leer: Kurs aus der Position
    w.airUnit, w.airKind, w.altKind = 1, 1, 1                      -- Logger: Airspeed IAS, GPS-Hoehe ue. M.
  else
    for _, k in ipairs(SOURCE_KEYS) do w[k] = man[k] end
    for _, k in ipairs(MAN_NUM) do w[k] = man[k] or 1 end
  end
end

local function devResolve(w, k)
  w.found = w.found or {}
  w.found[k] = devFind(k)
end

local function devResolveAll(w)
  if (w.dev or 1) == 1 then
    for _, k in ipairs(DEV_KEYS) do devResolve(w, k) end
  end
  devApply(w)
end

-- Hand-Werte aus den (gelesenen) Feldern merken
local function devLoad(w)
  local man = {}
  for _, k in ipairs(SOURCE_KEYS) do man[k] = w[k] end
  for _, k in ipairs(MAN_NUM) do man[k] = w[k] end
  w.man = man
end

-- Konfiguration: gefunden / fehlt
local function devSummary(w)
  local fr, mi = {}, {}
  for _, k in ipairs(DEV_KEYS) do
    local s = w.found and w.found[k]
    if s then fr[#fr + 1] = DEV_ROLE[k].lbl .. ": " .. tostring(srcCall(s, "name") or "?")
    else mi[#mi + 1] = DEV_ROLE[k].lbl end
  end
  return fr, mi
end

-- Ein Schritt der Messung. Laeuft aus dem Widget und aus der Quelle "TEK korr.", rechnet aber nur einmal
-- pro Zeitpunkt.
local function measure(now)
  local mname = currentModelName()
  local w = CFG
  -- 1.6.1: Widget vom Bildschirm genommen (seit 3 s kein wakeup): wie ohne Widget nur die Quellen aus der Datei
  if w and not (WAKE_T and now - WAKE_T < 3) then w = nil end
  if not w or w.model ~= mname then w = fileCfg(now, mname) end
  if not w then return end
  if not S then resetAll() end
  local s = S
  if s.lastT == now then return end
  s.tones = w.tones
  local dt = s.lastT and (now - s.lastT) or 0
  s.lastT = now
  if dt > 0.5 then dt = 0.5 end

  -- Modellwechsel: neu beginnen
  if s.model == nil then s.model = mname
  elseif mname ~= s.model then resetAll(); S.model = mname; return end

  -- Hoehe (fuer die Luftdichte und den Wind der Geraden)
  local alt = readNumber(w.alt)
  local msl = alt and ((w.altKind == 2) and (alt + w.fieldAlt) or alt) or w.fieldAlt
  s.msl = msl

  -- Fahrt
  local ias = speedMs(w.air, w.airUnit, 3)
  local tas = nil
  if ias then
    if w.airKind == 2 then tas = ias
    else
      local sigma = (1 - 2.2558e-5 * clamp(msl, -500, 6000)) ^ 4.2559
      tas = ias / math.sqrt(sigma)
    end
  end
  s.ias, s.tas = ias, tas
  s.airKorr = ias and ias * (w.airK or 1000) / 1000     -- Quelle "Fahrt korr." (IAS wie der Logger, in m/s)
  local vario = readNumber(w.vario)
  s.vario = vario
  s.refSrc = w.vario or w.air
  local gs = speedMs(w.gpsSpd, 1, 2)                 -- GPS-Geschw.: ohne Einheit km/h
  s.gs = gs

  -- 1.6 (Christoph 20.11.2026): Ohne Kalibrier-Widget auf einem Bildschirm laufen nur die Quellen "TEK korr." und
  -- "Fahrt korr." (Werte aus korrektur_<Modell>.txt). Dann nur das Noetige rechnen: die volle Kalibrierung in jedem
  -- Takt der Quellen kostete am Sender so viel Lua-Zeit, dass der Sinkton des Ethos-Varios hackte.
  if w.fromFile then
    s.gridAcc = s.gridAcc + dt
    if s.gridAcc >= GRID then
      s.gridAcc = s.gridAcc - GRID
      if s.gridAcc > GRID then s.gridAcc = 0 end
      if tas and vario then
        local Es0 = s.Es
        s.Es = lpf(s.Es, tas * tas / (2 * G), GRID, 0.25)
        s.ri = s.ri % RING + 1
        s.rDeS[s.ri] = Es0 and (s.Es - Es0) / GRID or 0
      end
    end
    if vario then
      local lag = clamp(w.tekLag or 0, 0, RING - 1)
      local d = (s.ri > 0) and s.rDeS[(s.ri - lag - 1) % RING + 1] or nil
      s.teKorr = vario + (w.tekX or 0) / 1000 * (d or 0)
    else
      s.teKorr = nil
    end
    return
  end

  -- Kurs: aus den GPS-Positionen (ab 3 m Abstand). Eine Kurs-Quelle nur ohne Position (FrSky-GPS); die
  -- "Flugrichtung" des SM-Loggers ist kein Kurs ueber Grund.
  local crs = nil
  local gpsSrc = w.gps
  if not validSource(gpsSrc) and not validSource(w.gpsCrs) then gpsSrc = findGps(now) end
  if validSource(gpsSrc) then
    local lat, lon = readPosition(gpsSrc)
    if lat and (lat ~= s.pLat or lon ~= s.pLon) then
      s.pLat, s.pLon = lat, lon
      if s.aLat == nil then s.aLat, s.aLon = lat, lon
      elseif distM(s.aLat, s.aLon, lat, lon) >= 3 then
        s.crsP = bearingDeg(s.aLat, s.aLon, lat, lon)
        s.aLat, s.aLon = lat, lon
      end
    end
    crs = s.crsP
  elseif validSource(w.gpsCrs) then
    local c = readNumber(w.gpsCrs)
    if c and c > 360.5 and c <= 3600.5 then c = c / 10 end      -- roh in 0.1 Grad
    if c and gs and gs >= 3 then
      -- einzelne Ausreisser (Sprung ueber 50 Grad) erst gelten lassen, wenn der naechste Wert dazu passt
      if c ~= s.crsRaw then
        s.crsRaw = c
        if s.crsOk == nil or math.abs(angDiff(s.crsOk, c)) <= 50 then s.crsOk, s.crsCand = c % 360, nil
        elseif s.crsCand and math.abs(angDiff(s.crsCand, c)) <= 30 then s.crsOk, s.crsCand = c % 360, nil
        else s.crsCand = c end
      end
      crs = s.crsOk
    end
  end
  -- Drehrate aus Kursaenderungen (Grad/s, geglaettet)
  if crs and s.crsPrev and dt > 0 then
    local r = angDiff(s.crsPrev, crs) / dt
    if math.abs(r) < 120 then s.rate = lpf(s.rate, r, dt, 1.0) end
  end
  s.crsPrev = crs
  s.crs = crs

  local flying = tas and gs and tas > 6 and gs > 3
  if flying then s.flyT = s.flyT + dt end
  s.flying = flying
  local rate = s.rate or 0

  -- ---- Motor: Motor-Quelle ueber der Schwelle oder Vario am Anschlag, gilt noch 15 s nach
  local mv = readNumber(w.motor)
  if mv and mv > (w.motorThr or -800) then s.motorT = now end
  if (w.motorAuto or 1) ~= 2 and vario and vario >= MOTOR_VARIO then s.motorT = now end
  local motor = s.motorT ~= nil and now - s.motorT < MOTOR_HOLD
  if motor and not s.motor then s.pend, s.wait = newSums(), nil end   -- TEK der letzten 2..4 s verwerfen
  s.motor = motor

  -- ---- Kreise: gleitendes Fenster, fertig bei 360 Grad Kursaenderung
  if s.fit then fitStep(s, now) end
  if flying and crs and not motor then
    if s.bufT == nil or now - s.bufT >= CIRCLE_DT then
      s.bufT = now
      local cum = s.cum + (s.bufCrs and angDiff(s.bufCrs, crs) or 0)
      s.cum, s.bufCrs = cum, crs
      local vz = clamp(vario or 0, -MOTOR_VARIO, MOTOR_VARIO)
      local ah = math.sqrt(math.max(tas * tas - vz * vz, 1))
      local c = math.rad(crs)
      local buf = s.buf
      buf[#buf + 1] = {gs * math.sin(c), gs * math.cos(c), ah, ias, cum}
      if #buf > CIRCLE_MAX then table.remove(buf, 1) end
      -- kuerzestes Fenster bis jetzt mit 360 Grad
      local j, turn = nil, 0
      for i = #buf - 1, 1, -1 do
        local d = math.abs(cum - buf[i][5])
        if d > turn then turn = d end
        if d >= 360 then j = i; break end
      end
      s.turnNow = math.min(turn, 360)
      if j and #buf - j + 1 >= CIRCLE_MIN and not s.fit then
        local seg, si = {}, 0
        for i = j, #buf do seg[#seg + 1] = buf[i]; si = si + buf[i][4] end
        s.fit = {seg = seg, step = 0, ias = si / #seg, alt = msl}
        s.buf = {buf[#buf]}                                  -- naechster Kreis beginnt hier
        s.turnNow = 0
      end
    end
  elseif not flying or motor then
    s.buf, s.bufCrs, s.bufT, s.turnNow = {}, nil, nil, 0
  end

  -- ---- Geraden mit dem Wind des letzten Kreises
  if flying and crs and not motor and math.abs(rate) < 4 then s.straightT = s.straightT + dt else s.straightT = 0 end
  local lc = s.lastCircle
  if lc and s.straightT >= 3 and now - lc.t <= 180 and math.abs(msl - lc.alt) <= 150
    and (s.stLastT == nil or now - s.stLastT >= 1) then
    s.stLastT = now
    local c = math.rad(crs)
    local ax, ay = gs * math.sin(c) - lc.wx, gs * math.cos(c) - lc.wy
    local vz = vario or 0
    local ah = math.sqrt(math.max(tas * tas - vz * vz, 1))
    local k = math.sqrt(ax * ax + ay * ay) / ah
    if k > 0.6 and k < 1.6 then
      local ci = math.floor(ias * lc.k * KMH / 10)            -- Bereich nach wahrer IAS (10 km/h)
      local cl = s.cls[ci]
      if not cl then cl = {}; s.cls[ci] = cl end
      local q = math.floor(((crs + 45) % 360) / 90)          -- 0 N, 1 O, 2 S, 3 W
      local e = cl[q]
      if not e then e = {s = 0, n = 0}; cl[q] = e end
      e.s, e.n = e.s + k, e.n + 1
    end
  end

  -- ---- TEK im 0.1-s-Raster
  s.gridAcc = s.gridAcc + dt
  if s.gridAcc >= GRID then
    s.gridAcc = s.gridAcc - GRID
    if s.gridAcc > GRID then s.gridAcc = 0 end
    if tas and vario then
      local E = tas * tas / (2 * G)
      local Es0 = s.Es
      s.Es = lpf(s.Es, E, GRID, 0.25)
      local dE = Es0 and (s.Es - Es0) / GRID or 0
      s.dEs = lpf(s.dEs, dE, GRID, 0.25)
      s.TEs = lpf(s.TEs, vario, GRID, 0.25)
      s.dEl = lpf(s.dEl, s.dEs, GRID, 4)
      s.TEl = lpf(s.TEl, s.TEs, GRID, 4)
      local dEh, TEh = s.dEs - s.dEl, s.TEs - s.TEl
      s.ri = s.ri % RING + 1
      -- rDeS: dE/dt einmal geglaettet (Quelle "TEK korr."). Die Regression vergleicht lpf(TEK) mit lpf(dE), die
      -- gefundene Verzoegerung gilt also zwischen dem rohen TEK und diesem dE.
      s.rDe[s.ri], s.rTe[s.ri], s.rDeS[s.ri] = dEh, TEh, dE
      local ok = flying and not motor and math.abs(rate) < 15 and s.flyT > 20 and math.abs(vario) < 9.5
      s.okRun = ok and s.okRun + 1 or 0
      local p = s.pend
      if s.okRun > 40 then                                  -- 4 s ruhig: Hochpass eingeschwungen
        p.n, p.used = p.n + 1, true
        if math.abs(dEh) > 0.4 then p.man = p.man + GRID end
        local rDe, rTe, ri = s.rDe, s.rTe, s.ri
        for L = LAG_MIN, LAG_MAX do
          local x = rDe[(ri - (L > 0 and L or 0) - 1) % RING + 1]
          local y = rTe[(ri - (L < 0 and -L or 0) - 1) % RING + 1]
          p.sxy[L] = p.sxy[L] + x * y
          p.sxx[L] = p.sxx[L] + x * x
          p.syy[L] = p.syy[L] + y * y
        end
      end
      -- alle 2 s: wartender Abschnitt zaehlt, offener wartet (Motor erst spaet erkannt -> beide verworfen)
      s.pendN = s.pendN + 1
      if s.pendN >= 20 then
        s.pendN = 0
        local wt = s.wait
        if wt and wt.used then
          for L = LAG_MIN, LAG_MAX do
            s.sxy[L], s.sxx[L], s.syy[L] = s.sxy[L] + wt.sxy[L], s.sxx[L] + wt.sxx[L], s.syy[L] + wt.syy[L]
          end
          s.sn, s.manSec = s.sn + wt.n, s.manSec + wt.man
        end
        if p.used then s.wait, s.pend = p, newSums() else s.wait = nil end
      end
    end
  end

  -- Korrigiertes TEK fuer die Quelle "TEK korr." (Korrektur um die eingestellte Verzoegerung versetzt)
  if vario then
    local lag = clamp(w.tekLag or 0, 0, RING - 1)
    local d = (s.ri > 0) and s.rDeS[(s.ri - lag - 1) % RING + 1] or nil
    s.teKorr = vario + (w.tekX or 0) / 1000 * (d or 0)
  else
    s.teKorr = nil
  end
end

-- ---------------------------------------------------------------- Ergebnisdatei

local function fileName()
  local n = tostring(S and S.model or "Modell"):gsub("[^%w%-_]", "_")
  return "ergebnis_" .. n .. ".txt"
end

local function resultText(w)
  local s = S
  local lines = {"TEK-Kalibrierung " .. tostring(s.model or "")}
  if os and os.date then lines[#lines + 1] = os.date("%Y-%m-%d %H:%M") end
  local k, sp, n = airResult(s)
  if k then
    lines[#lines + 1] = string.format("Fahrt: Korrektur %.1f %% +-%.1f aus %d Kreisen (Quelle Fahrt korr.: %.1f %%), oder Logger-Faktor %d %% -> %d %%",
      100 * k, 100 * sp, n, (w.airK or 1000) / 10, w.curFactor, math.floor(w.curFactor * k + 0.5))
  else
    lines[#lines + 1] = "Fahrt: noch kein Kreis"
  end
  for _, c in ipairs(s.circles) do
    lines[#lines + 1] = string.format("  Kreis: IAS %.0f km/h, k %.3f, Wind %.0f km/h aus %03d, Rest %.2f m/s, %.0f m",
      c.ias * KMH, c.k, c.wind * KMH, math.floor(c.from + 0.5) % 360, c.rms, c.alt)
  end
  local keys = {}
  for ci in pairs(s.cls) do keys[#keys + 1] = ci end
  table.sort(keys)
  for _, ci in ipairs(keys) do
    local kc, opp, nq = classResult(s.cls[ci])
    if kc then
      lines[#lines + 1] = string.format("  Gerade %d-%d km/h: k %.3f (%d Richtungen%s)", ci * 10, ci * 10 + 10, kc, nq,
        opp and "" or ", Gegenrichtung fehlt")
    end
  end
  local x, r2, lag, se = tekResult(s)
  if x then
    lines[#lines + 1] = string.format("TEK: Korrektur %+.1f %% +-%.1f (r2 %.2f, Verzoegerung %.1f s, %.0f s Fahrtwechsel)",
      100 * x, 100 * se, r2, lag, s.manSec)
  else
    lines[#lines + 1] = "TEK: noch keine Messung"
  end
  if k then lines[#lines + 1] = string.format("TEK aus Fahrt-Faktor erwartet: %+.1f %%", 100 * (k * k - 1)) end
  return table.concat(lines, "\n") .. "\n"
end

local function saveResult(w, now)
  local s = S
  local sig = string.format("%d/%d/%d", #s.circles, s.rejects, math.floor(s.sn / 600))
  if sig == s.savedSig or (s.saveT and now - s.saveT < 30) then return end
  if #s.circles == 0 and s.sn < 600 then return end
  s.savedSig, s.saveT = sig, now
  if not (io and io.open) then return end
  local ok, f = pcall(io.open, fileName(), "w")
  if ok and f then
    pcall(f.write, f, resultText(w))
    pcall(f.close, f)
  end
end

-- ---------------------------------------------------------------- Ansagen

-- Zahl ansagen: Systemdateien des Senders /audio/<sprache>/.../system/<n>.wav (wie SkyNavigator),
-- sonst system.playNumber. Nur ganze Zahlen 0..999.
local numDir = nil
local function findNumDir()
  if numDir ~= nil then return numDir or nil end
  numDir = false
  if not (io and io.open) then return nil end
  local langs, seen = {}, {}
  local function addLang(l)
    if type(l) == "string" and l ~= "" then
      l = l:lower():sub(1, 2)
      if not seen[l] then seen[l] = true; langs[#langs + 1] = l end
    end
  end
  if system and system.getLocale then local ok, l = pcall(system.getLocale); if ok then addLang(l) end end
  addLang("de"); addLang("en")
  for _, l in ipairs(langs) do
    for _, d in ipairs({"/audio/" .. l .. "/default/system/", "/audio/" .. l .. "/system/",
                        "/audio/" .. l .. "/us/system/", "/audio/" .. l .. "/gb/system/"}) do
      local ok, f = pcall(io.open, d .. "5.wav", "r")
      if ok and f then pcall(f.close, f); numDir = d; return d end
    end
  end
  return nil
end

local function sayNumber(v)
  if not system then return end
  local n = math.floor((tonumber(v) or 0) + 0.5)
  if n < 0 or n > 999 then return end
  local d = system.playFile and findNumDir()
  if d then
    if n > 100 then
      local h, r = math.floor(n / 100) * 100, n % 100
      pcall(system.playFile, d .. string.format("%d.wav", h))
      if r > 0 then pcall(system.playFile, d .. string.format("%d.wav", r)) end
    else
      pcall(system.playFile, d .. string.format("%d.wav", n))
    end
  elseif system.playNumber then
    pcall(system.playNumber, n, rawget(_G, "UNIT_PERCENT") or 0, 0)
  end
end

-- ---------------------------------------------------------------- Widget

local function create()
  local w = {lastInvalidate = 0, model = currentModelName(), dev = 1}
  for _, d in ipairs(NUM_DEFS) do w[d.key] = d.def end
  for _, d in ipairs(EXTRA_NUM) do w[d.key] = d.def end
  devLoad(w)
  CFG = w
  return w
end

-- Messung uebernehmen: Fahrt-Faktor (ab 1 Kreis) und TEK-Korrektur (ab 5 s Fahrtwechsel, Unsicherheit bis +-5 %)
local function takeOver(w, now)
  local s = S
  if s.flying then
    s.taken = {t = now, ground = true, txt = "Uebernehmen geht nur am Boden"}
    playToneSafe(400, 400)
    return
  end
  local parts = {}
  local k, _, n = airResult(s)
  local airPct, tekPct = nil, nil
  if k then
    w.airK = clamp(math.floor(1000 * k + 0.5), 500, 2000)
    airPct = w.airK / 10
    parts[#parts + 1] = string.format("Fahrt %.1f %% (%d Kreise)", airPct, n)
  end
  local xv, r2, lag, se = tekResult(s)
  -- 1.9.1: nur die Genauigkeit (se) zaehlt; ein kleines r2 heisst bei passender Duese nur "kaum Einfluss"
  if xv and s.manSec >= 5 and se > TEK_SE then
    parts[#parts + 1] = string.format("TEK unsicher (+-%.0f %%), nicht uebernommen", 100 * se)
  elseif xv and s.manSec >= 5 then
    w.tekX = clamp(math.floor(1000 * xv + 0.5), -500, 500)
    w.tekLag = clamp(math.floor(lag / GRID + 0.5), 0, RING - 1)
    tekPct = w.tekX / 10
    parts[#parts + 1] = string.format("TEK %+.1f %%", tekPct)
  end
  if not airPct and not tekPct then
    s.taken = {t = now, txt = #parts > 0 and parts[1] or "Noch nichts gemessen", fail = true}
    playToneSafe(400, 400)
    return
  end
  saveKorr(w)
  s.taken = {t = now, txt = table.concat(parts, ", ")}
  playToneSafe(800, 100)
  playToneSafe(1200, 100)
  playToneSafe(1600, 200)
  if airPct then sayNumber(airPct) end
end

-- Logger-Quellen im Betrieb nachsuchen: eine pro Aufruf, dann Pause (10 s, wenn etwas fehlt, sonst 30 s;
-- im Flug nur fehlende, alle 60 s)
local function devStep(w, now)
  if (w.dev or 1) ~= 1 or not w.man then return end
  if w.devNext and now < w.devNext then return end
  local fly = S and S.flying
  local i = (w.devI or 0) + 1
  if fly then
    while DEV_KEYS[i] and w.found and w.found[DEV_KEYS[i]] do i = i + 1 end
  end
  local k = DEV_KEYS[i]
  if not k then
    w.devI = 0
    local miss = false
    for _, kk in ipairs(DEV_KEYS) do if not (w.found and w.found[kk]) then miss = true end end
    w.devNext = now + (fly and 60 or (miss and 10 or 30))
    return
  end
  local had = w.found and w.found[k]
  devResolve(w, k)
  devApply(w)
  if w.found[k] and srcName(w.found[k]) ~= srcName(had) then w.devSave = true end
  if i == #DEV_KEYS and w.devSave then w.devSave = nil; saveKorr(w) end   -- Sensornamen fuer die Quellen ohne Widget
  w.devI = i
end

local function wakeup(w)
  -- Grundsatz: Nur das aktive Widget rechnet (Hintergrund-Quellen laufen ueber fileCfg sparsam weiter)
  if not MM_ACTIVE.isVisible() then return end
  w.model = currentModelName()
  CFG = w
  local now = os.clock()
  WAKE_T = now                -- 1.6.1: Widget lebt (vom Bildschirm genommen: kein wakeup mehr)
  devStep(w, now)
  measure(now)
  if S then
    -- 1.9: neuer Start (nach mind. 30 s Flug und 20 s am Boden) beginnt die Messung neu
    local s = S
    if s.flying then
      if s.groundT and now - s.groundT >= 20 and s.flyT >= 30 then
        local mn = s.model
        resetAll()
        S.model = mn
        S.taken = {t = now, reset = true, txt = "Neuer Start: Messung neu begonnen, Korrektur unveraendert"}
      else
        s.groundT = nil
      end
    elseif s.flyT > 0 then
      s.groundT = s.groundT or now
    end
    saveResult(w, now)
  end
  if now - w.lastInvalidate >= 0.3 then
    w.lastInvalidate = now
    lcd.invalidate()
  end
end

-- ---------------------------------------------------------------- Zeichnen

local function rgb(r, g, b) return lcd.RGB(r, g, b) end
local C = {}
local function colors()
  C.BG, C.DIM, C.BOX, C.TXT = rgb(0, 0, 0), rgb(150, 150, 150), rgb(35, 35, 45), rgb(255, 255, 255)
  C.GREEN, C.ORANGE, C.RED, C.BLUE = rgb(0, 200, 80), rgb(255, 170, 0), rgb(255, 60, 50), rgb(0, 170, 255)
end

local function drawT(x, y, boxW, str, font, color, align)
  lcd.font(font)
  lcd.color(color)
  local tw, th = lcd.getTextSize(str)
  local px = x
  if align == "c" then px = x + math.floor((boxW - tw) / 2)
  elseif align == "r" then px = x + boxW - tw end
  lcd.drawText(px, y, str)
  return th, tw
end

local function textHeight(font)
  lcd.font(font)
  local _, th = lcd.getTextSize("0")
  return th
end

local function swName(w, key, none)
  local n = srcName(w[key])
  if n == "" then return none end
  return n
end

-- Was jetzt fliegen? Befehl (gross), Erklaerung, Farbe
local function advice(w, s, now)
  if s.taken and now - s.taken.t < 8 then
    if s.taken.reset then return "NEU BEGONNEN", s.taken.txt, C.BLUE end
    if s.taken.ground then return "NUR AM BODEN", s.taken.txt, C.ORANGE end
    return s.taken.fail and "NICHTS ZU UEBERNEHMEN" or "UEBERNOMMEN", s.taken.txt, s.taken.fail and C.ORANGE or C.GREEN
  end
  local auto = (w.dev or 1) == 1
  if not s.tas then return "FAHRT-QUELLE FEHLT", auto and "SM-Logger: Sensor Airspeed nicht gefunden (Sensoren suchen)" or
    "Konfiguration: Airspeed des Loggers waehlen", C.ORANGE end
  if not s.vario then return "VARIO-QUELLE FEHLT", auto and "SM-Logger: Sensor Vario nicht gefunden (Sensoren suchen)" or
    "Konfiguration: TEK-Vario des Loggers waehlen", C.ORANGE end
  if not s.gs then return "GPS-GESCHW. FEHLT", auto and "SM-Logger: Sensor GPS-Geschw. nicht gefunden (Sensoren suchen)" or
    "Konfiguration: GPS-Geschwindigkeit waehlen", C.ORANGE end
  if not s.crs and s.flying then return "GPS-POSITION FEHLT", auto and "SM-Logger: Sensor GPS nicht gefunden (Sensoren suchen)" or
    "Konfiguration: GPS-Position waehlen (fuer den Kurs)", C.ORANGE end
  if s.motor then
    local rest = MOTOR_HOLD - (now - s.motorT)
    if rest > MOTOR_HOLD - 1 then return "MOTOR - PAUSE", "Messung startet 15 s nach Motor aus", C.BLUE end
    return "MOTOR - PAUSE", string.format("Messung startet in %.0f s", math.max(rest, 0)), C.BLUE
  end
  local takeHow = "Konfiguration oeffnen, UEBERNEHMEN druecken"
  if not s.flying then
    local hasAir = airResult(s)
    local hasTek = s.manSec >= 5 and tekResult(s)
    if hasAir or hasTek then
      return "GELANDET - UEBERNEHMEN", takeHow, C.GREEN
    end
    return "BEREIT", "Nach dem Start: ganze Kreise fliegen", C.DIM
  end
  local n = #s.circles
  if s.fit then return "KREIS GEZAEHLT ...", "wird gerechnet", C.BLUE end
  if n < w.circles then
    return string.format("KREISEN  %d/%d", n + 1, w.circles),
      string.format("Ganze Kreise, eine Richtung, Fahrt ruhig - Kreis %d Grad von 360", math.floor(s.turnNow or 0)), C.TXT
  end
  local _, _, _, tse = tekResult(s)
  if s.manSec >= w.manSec and (not tse or tse > TEK_SE) then
    return "WEITER FAHRT WECHSELN", tse and string.format("TEK noch ungenau (+-%.0f %%, gut ab +-%.0f %%)", 100 * tse, 100 * TEK_SE) or
      "noch zu wenig TEK-Werte", C.ORANGE
  end
  if s.manSec < w.manSec then
    return "FAHRT WECHSELN", string.format("Geradeaus hochziehen und andruecken - %.0f von %d s", s.manSec, w.manSec), C.TXT
  end
  return "FERTIG - LANDEN", "Nach der Landung: " .. takeHow, C.GREEN
end

local function paint(w)
  local W, H = lcd.getWindowSize()
  local now = os.clock()
  colors()
  lcd.color(C.BG)
  lcd.drawFilledRectangle(0, 0, W, H)
  if not S then resetAll() end
  local s = S
  local m = 6
  local sH, xsH = textHeight(FONT_S), textHeight(FONT_XS)
  local xlH = textHeight(FONT_XL)

  -- Kopf: Live-Werte in Zellen, Wert gross (1.8: Christoph, eine Zeile in FONT_S war zu klein)
  local big = H >= 300
  local vF, rF = big and FONT_XL or FONT_L, big and FONT_XL or FONT_L
  local vH = textHeight(vF)
  local cells = {
    {"Fahrt km/h", s.ias and string.format("%.0f", s.ias * KMH) or "--"},
    {"GPS km/h", s.gs and string.format("%.0f", s.gs * KMH) or "--"},
    {"TAS km/h", s.tas and string.format("%.0f", s.tas * KMH) or "--"},
    {"TEK m/s", s.vario and string.format("%+.1f", s.vario) or "--"},
    {"TEK korr. m/s", s.teKorr and string.format("%+.1f", s.teKorr) or "--"}}
  local cw = math.floor((W - 2 * m) / #cells)
  for i, c in ipairs(cells) do
    local cx = m + (i - 1) * cw
    drawT(cx, 2, cw - 4, c[1], FONT_XS, C.DIM, "l")
    drawT(cx, 2 + xsH, cw - 4, c[2], vF, C.TXT, "l")
  end
  local y = 2 + xsH + vH + 6

  -- Befehl gross
  local cmd, det, acol = advice(w, s, now)
  local bandH = xlH + sH + 14
  lcd.color(C.BOX)
  lcd.drawFilledRectangle(0, y, W, bandH)
  drawT(m, y + 4, W - 2 * m, cmd, FONT_XL, acol, "l")
  drawT(m, y + 8 + xlH, W - 2 * m, det, FONT_S, C.TXT, "l")
  local top = y + bandH + 6

  -- zwei Spalten
  local colW = math.floor((W - 3 * m) / 2)
  local xL, xR = m, 2 * m + colW
  local foot = H - xsH - 4

  -- ---- links: Fahrt
  y = top
  drawT(xL, y, colW, "FAHRT-KORREKTUR", FONT_XS, C.DIM, "l")
  y = y + xsH + 2
  local lH = textHeight(rF)
  local k, sp, n = airResult(s)
  if k then
    local col = (n >= w.circles and sp < 0.02) and C.GREEN or C.ORANGE
    if k < 0.8 or k > 1.25 then col = C.RED end
    local _, tw = drawT(xL, y, colW, string.format("%.1f %%", 100 * k), rF, col, "l")
    drawT(xL + tw + 8, y, colW - tw - 8, string.format("+-%.1f %%, %d Kreise", 100 * sp, n), FONT_S, C.TXT, "l")
    drawT(xL + tw + 8, y + sH, colW - tw - 8, string.format("oder im Logger %d %%", math.floor(w.curFactor * k + 0.5)),
      FONT_S, C.DIM, "l")
  else
    drawT(xL, y, colW, "--", rF, C.DIM, "l")
  end
  y = y + lH + 2
  drawT(xL, y, colW, string.format("eingestellt (Fahrt korr.): %.1f %%", (w.airK or 1000) / 10), FONT_S, C.DIM, "l")
  y = y + sH
  if s.lastReject and now - s.lastReject.t < 15 then
    drawT(xL, y, colW, "verworfen: " .. s.lastReject.why, FONT_S, C.ORANGE, "l")
    y = y + sH
  end
  local cs = s.circles
  for i = #cs, 1, -1 do
    if y + sH > foot then break end
    local c = cs[i]
    drawT(xL, y, colW, string.format("%.0f km/h  k %.3f  Wind %.0f/%03d", c.ias * KMH, c.k, c.wind * KMH,
      math.floor(c.from + 0.5) % 360), FONT_S, C.TXT, "l")
    y = y + sH
  end
  local keys = {}
  for ci in pairs(s.cls) do keys[#keys + 1] = ci end
  table.sort(keys)
  for _, ci in ipairs(keys) do
    if y + sH > foot then break end
    local kc, opp = classResult(s.cls[ci])
    if kc then
      drawT(xL, y, colW, string.format("Gerade %d-%d: k %.3f %s", ci * 10, ci * 10 + 10, kc,
        opp and "" or "(Gegenrichtung fehlt)"), FONT_S, opp and C.TXT or C.DIM, "l")
      y = y + sH
    end
  end

  -- ---- rechts: TEK
  y = top
  drawT(xR, y, colW, "TEK-KORREKTUR", FONT_XS, C.DIM, "l")
  y = y + xsH + 2
  local x, r2, lag, se = tekResult(s)
  if x and s.manSec >= 5 then
    local col = (s.manSec >= w.manSec and se < 0.04) and C.GREEN or C.ORANGE
    local _, tw = drawT(xR, y, colW, string.format("%+.0f %%", 100 * x), rF, col, "l")
    drawT(xR + tw + 8, y, colW - tw - 8, string.format("+-%.0f %%, r2 %.2f", 100 * se, r2), FONT_S, C.TXT, "l")
    drawT(xR + tw + 8, y + sH, colW - tw - 8, string.format("Verz. %.1f s, %.0f s Wechsel", lag, s.manSec), FONT_S, C.TXT, "l")
    y = y + lH + 2
    local txt = x > 0.02 and "Duese kompensiert zu wenig" or x < -0.02 and "Duese kompensiert zu stark" or "Duese passt"
    drawT(xR, y, colW, txt, FONT_S, C.TXT, "l")
    y = y + sH
  else
    drawT(xR, y, colW, "--", rF, C.DIM, "l")
    y = y + lH + 2
    drawT(xR, y, colW, string.format("Fahrtwechsel %.0f s", s.manSec), FONT_S, C.DIM, "l")
    y = y + sH
  end
  if k then
    drawT(xR, y, colW, string.format("aus Fahrt-Korrektur erwartet %+.0f %%", 100 * (k * k - 1)), FONT_S, C.DIM, "l")
    y = y + sH
  end
  drawT(xR, y, colW, string.format("eingestellt (TEK korr.): %+.1f %%, %.1f s", (w.tekX or 0) / 10, (w.tekLag or 0) * GRID),
    FONT_S, C.DIM, "l")

  -- Fuss: Schalter
  local hint = string.format("Uebernehmen: in der Konfiguration (am Boden)    Motor: %s",
    validSource(w.motor) and (srcName(w.motor) .. ((w.motorAuto or 1) ~= 2 and " + Vario" or "")) or
      ((w.motorAuto or 1) ~= 2 and "am Vario" or "aus"))
  local hcol = C.DIM
  drawT(m, foot, W - 2 * m, hint, FONT_XS, hcol, "l")
end

-- ---------------------------------------------------------------- Konfiguration

-- Was UEBERNEHMEN jetzt nehmen wuerde (gleiche Regeln wie takeOver)
local function measText(s)
  local t = {}
  local k, _, n = airResult(s)
  if k then t[#t + 1] = string.format("Fahrt %.1f %% (%d Kreise)", 100 * k, n) end
  local xv, r2, _, se = tekResult(s)
  if xv and s.manSec >= 5 then
    if se > TEK_SE then t[#t + 1] = string.format("TEK unsicher (+-%.0f %%)", 100 * se)
    else t[#t + 1] = string.format("TEK %+.1f %%", math.floor(1000 * xv + 0.5) / 10) end
  end
  if s.flying then t[#t + 1] = "(im Flug)" end
  return #t > 0 and table.concat(t, ", ") or "noch nichts gemessen"
end

local function addSource(w, label, prop)
  local line = form.addLine(label)
  return form.addSourceField(line, nil, function() return w[prop] end, function(v) w[prop] = v end)
end

local function addNumber(w, label, prop, lo, hi)
  local line = form.addLine(label)
  return form.addNumberField(line, nil, lo, hi, function() return w[prop] end, function(v) w[prop] = v end)
end

local function addChoice(w, label, prop, list)
  local line = form.addLine(label)
  return form.addChoiceField(line, nil, list, function() return w[prop] end, function(v) w[prop] = v end)
end

local function configure(w)
  if not w.man then devLoad(w) end
  devResolveAll(w)
  -- Sensor: SM-Logger (Quellen automatisch) oder Manuell (Quellen von Hand wie bis 1.4)
  local line = form.addLine("Sensor")
  form.addChoiceField(line, nil, {{"SM GPS-Logger 3", 1}, {"Manuell", 0}}, function() return w.dev or 1 end, function(v)
    w.dev = v
    devResolveAll(w)
    if form.clear then pcall(form.clear); configure(w) end
  end)
  local hand = (w.dev or 1) ~= 1
  if not hand then
    local fr, mi = devSummary(w)
    for i, t in ipairs(fr) do local l = form.addLine(i == 1 and "  gefunden" or ""); form.addStaticText(l, form.getFieldSlots(l)[0], t) end
    for i, t in ipairs(mi) do local l = form.addLine(i == 1 and "  fehlt" or ""); form.addStaticText(l, form.getFieldSlots(l)[0], t) end
  end
  -- 1.9: Uebernehmen per Knopf (nur am Boden), statt Schalter
  do
    local sm = S and measText(S) or "noch nichts gemessen"
    local tl = form.addLine("Messung")
    form.addStaticText(tl, form.getFieldSlots(tl)[0], sm)
    if S and S.taken and S.taken.cfg then
      local rl = form.addLine("")
      form.addStaticText(rl, form.getFieldSlots(rl)[0], (S.taken.fail and "NICHT: " or "") .. S.taken.txt)
    end
    local bl = form.addLine("Messung als Korrektur")
    form.addTextButton(bl, nil, "UEBERNEHMEN", function()
      if not S then return end
      takeOver(w, os.clock())
      if S.taken then S.taken.cfg = true end
      if form.clear then pcall(form.clear); configure(w) end
    end)
  end
  addNumber(w, "Airspeed-Faktor im Logger (%)", "curFactor", 50, 200)
  -- ohne form.clear (Seite laesst sich nicht neu aufbauen) die Hand-Felder immer zeigen
  if hand or not form.clear then
    local function man(label, k)
      local ln = form.addLine(label)
      return form.addSourceField(ln, nil, function() return w.man[k] end, function(v) w.man[k] = v; devApply(w) end)
    end
    local function manCh(label, k, list)
      local ln = form.addLine(label)
      return form.addChoiceField(ln, nil, list, function() return w.man[k] or 1 end, function(v) w.man[k] = v; devApply(w) end)
    end
    if not hand then form.addLine("  Quellen fuer Manuell:") end
    man("Fahrt (Airspeed des Loggers, nicht Fahrt korr.)", "air")
    manCh("Fahrt: Einheit", "airUnit", {{"Automatisch (ohne: Knoten)", 1}, {"km/h", 2}, {"Knoten", 3}, {"m/s", 4}})
    manCh("Fahrt: Logger liefert", "airKind", {{"IAS (Normdichte)", 1}, {"TAS", 2}})
    man("TEK-Vario des Loggers (nicht TEK korr.)", "vario")
    man("GPS-Geschwindigkeit", "gpsSpd")
    man("GPS-Position (fuer den Kurs)", "gps")
    man("GPS-Kurs (nur ohne Position, nicht SM-Flugrichtung)", "gpsCrs")
    man("Hoehe (Luftdichte)", "alt")
    manCh("Hoehe ist", "altKind", {{"ueber Meer (GPS)", 1}, {"ueber Start + Platzhoehe", 2}})
  end
  addNumber(w, "Platzhoehe ue. M. (m, ohne Hoehe)", "fieldAlt", -400, 5000)
  addSource(w, "Motor (Gas oder Schalter)", "motor")
  addNumber(w, "Motor laeuft ueber", "motorThr", -1024, 1024)
  addChoice(w, "Motor am Vario erkennen (ab 8 m/s)", "motorAuto", {{"Ja", 1}, {"Nein", 2}})
  addNumber(w, "Quelle Fahrt korr.: Faktor (0.1 %)", "airK", 500, 2000)
  addNumber(w, "Quelle TEK korr.: Korrektur (0.1 %)", "tekX", -500, 500)
  addNumber(w, "Quelle TEK korr.: Verzoegerung (0.1 s)", "tekLag", 0, RING - 1)
  addChoice(w, "Toene bei Kreis", "tones", {{"Ein", 1}, {"Aus", 2}})
  addNumber(w, "Kreise fuer den Faktor", "circles", 1, 20)
  addNumber(w, "Sekunden Fahrtwechsel fuer TEK", "manSec", 5, 300)
end

local function setDefaults(w)
  for _, k in ipairs(SOURCE_KEYS) do w[k] = nil end
  for _, k in ipairs(EXTRA_SRC) do w[k] = nil end
  for _, d in ipairs(NUM_DEFS) do w[d.key] = d.def end
  for _, d in ipairs(EXTRA_NUM) do w[d.key] = d.def end
  w.dev = 1
end

-- 1.5: Sensor-Wahl im Feld "tones" mitgespeichert (tones + 10 * (dev + 1)), nicht am Speicherende: dort
-- gingen bei SkyNavigator am Sender Werte verloren. Fehlt sie (bis 1.4), gilt SM GPS-Logger 3.
local function tonesIn(w, v)
  if type(v) == "number" and v >= 10 and v < 40 then
    w.dev = (math.floor(v / 10) - 1 == 0) and 0 or 1
    v = v % 10
  else
    w.dev = 1
  end
  w.tones = (v == 1 or v == 2) and v or 1
end

local function read(w)
  if storage.read("ver") ~= STORE_VER then
    setDefaults(w)
  else
    for _, k in ipairs(SOURCE_KEYS) do w[k] = validSource(storage.read(k)) end
    for _, d in ipairs(NUM_DEFS) do
      local v = storage.read(d.key)
      if d.key == "tones" then tonesIn(w, v)
      else w[d.key] = (type(v) == "number") and v or d.def end
    end
    for _, k in ipairs(EXTRA_SRC) do w[k] = validSource(storage.read(k)) end
    for _, d in ipairs(EXTRA_NUM) do
      local v = storage.read(d.key)
      w[d.key] = (type(v) == "number") and v or d.def
    end
  end
  -- Schalter und Motor fehlen (aeltere Konfiguration oder Speicher verloren): aus der Datei nach Namen
  local r = readKorr()
  if r and system and system.getSource then
    for _, k in ipairs(EXTRA_SRC) do
      if not w[k] and r[k] and r[k] ~= "" then
        local ok, src = pcall(system.getSource, r[k])
        if ok then w[k] = validSource(src) end
      end
    end
  end
  devLoad(w)
  w.found, w.devI, w.devNext = {}, 0, nil
  devResolveAll(w)
  loadKorr(w)
  w.model = currentModelName()
  CFG = w
  saveKorr(w)                 -- Sensornamen fuer die Quellen ohne Widget
end

local function write(w)
  storage.write("ver", STORE_VER)
  local man = w.man or {}
  for _, k in ipairs(SOURCE_KEYS) do storage.write(k, man[k]) end          -- Hand-Quellen (auch beim Logger behalten)
  for _, d in ipairs(NUM_DEFS) do
    local v = w[d.key]
    if d.key == "tones" then v = (v or 1) + 10 * (((w.dev or 1) == 1 and 1 or 0) + 1)
    elseif d.key == "airUnit" or d.key == "airKind" or d.key == "altKind" then v = man[d.key] or d.def end
    storage.write(d.key, v)
  end
  for _, k in ipairs(EXTRA_SRC) do storage.write(k, w[k]) end
  for _, d in ipairs(EXTRA_NUM) do storage.write(d.key, w[d.key]) end
  saveKorr(w)
end

-- ---------------------------------------------------------------- Quelle "TEK korr."

local function srcInit(source)
  source:value(0)
  source:decimals(2)
  if UNIT_METER_PER_SECOND then pcall(source.unit, source, UNIT_METER_PER_SECOND) end
end

local function srcWakeup(source)
  local now = os.clock()
  measure(now)
  ksStep(now)
  local v = S and S.teKorr
  source:value(v or 0)
end

local function airInit(source)
  source:value(0)
  source:decimals(1)
  if UNIT_METER_PER_SECOND then pcall(source.unit, source, UNIT_METER_PER_SECOND) end
end

local function airWakeup(source)
  local now = os.clock()
  measure(now)
  ksStep(now)
  local v = S and S.airKorr
  source:value(v or 0)
end

local function init()
  -- Ethos akzeptiert Schluessel nur mit weniger als 8 Zeichen.
  system.registerWidget({
    key = "tekkal1",
    name = "TEK-Kalibrierung",
    create = create,
    paint = paint,
    wakeup = wakeup,
    configure = configure,
    read = read,
    write = write,
  })
  if system.registerSource then
    system.registerSource({key = "TEKkorr", name = "TEK korr.", init = srcInit, wakeup = srcWakeup})
    system.registerSource({key = "AIRkorr", name = "Fahrt korr.", init = airInit, wakeup = airWakeup})
  end
end

local M = {init = init}
M._test = {
  measure = measure, state = function() return S end, setCfg = function(w) CFG = w end, reset = resetAll,
  airResult = airResult, tekResult = tekResult, classResult = classResult, resultText = resultText,
  create = create, wakeup = wakeup, paint = paint, read = read, write = write, takeOver = takeOver,
}
return M
