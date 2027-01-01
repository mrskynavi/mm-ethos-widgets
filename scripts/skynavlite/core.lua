-- @widget  SkyNav Lite
-- @version 2.1.0
-- SkyNav Lite: GPS-Triangle-Training fuer Ethos mit nur einem GPS-Sensor. Gleicher Umfang wie
-- SkyNav Lite fuer Jeti (mm-suite jeti-apps/skynav-lite): Dreieck mit Position und kurzer Spur,
-- Piep bei Start, Wende und Runde, Strafe mit Einflughoehe/-speed, Auswertung der Runden, IGC.
-- Der Einstieg fuer Piloten, die noch nicht mit dem grossen SkyNavigator fliegen.
--
-- Ohne PC nutzbar: In der Konfiguration legt man die Aufgabe auf dem Platz an (Klasse, Startpunkt =
-- Position des Modells oder von Hand, Richtung zu TP1 von Hand oder als Peilung zum Modell).
-- Gibt es scripts/skynav/aufgaben.lua (MM Flight Analyzer, Tab SkyNavigator), stehen diese Aufgaben
-- ebenfalls zur Wahl. Eigene Aufgaben und die aktive Aufgabe: scripts/skynavlite/aufgaben.lua.
-- Fluege als IGC nach scripts/skynav/fluege/ (holt die App ab), ohne diesen Ordner nach scripts/skynavlite/.
--
-- Sensoren: GPS, GPS-Hoehe und GPS-Geschwindigkeit, automatisch gesucht (S.Port-AppID, sonst Name),
-- einzeln von Hand waehlbar. Ohne Geschwindigkeits-Sensor rechnet das Widget sie aus den Positionen.
-- Bedienung ueber Schaltflaechen im Bild (2.1, Christoph 1.1.2027), keine Schalter in der Konfiguration:
--   FLUG: AUSWERTUNG, NEUER FLUG. AUSWERTUNG: FLUG, Pfeile zum Blaettern (nur wenn noetig), NEUER FLUG.
--   Laeuft ein Flug oder gibt es gewertete Runden, braucht NEUER FLUG ein zweites Tippen innert 4 s.
--   Beruehrungen auf einer Schaltflaeche faengt das Widget bis zum Loslassen ab (system.killEvents, sonst oeffnet
--   Ethos das Widget-Menue); daneben tippen oeffnet wie bisher das Widget-Menue mit der Konfiguration.
--   Der Flug beginnt auch ohne Tippen beim ersten Ueberfliegen der Startlinie.
-- Koordinaten wie im SkyNavigator: GPS-Position in Grad (Breite/Laenge erst als Fix, wenn beide neu sind),
-- Aufgaben mit lat/lon in Grad und lat6/lon6 als ganze Millionstel (wie feld.lua des Systemtools).
-- 2.0 (Zweig v2): gemeinsame Bausteine wie SkyNavigator 2.0 (nur das aktive Widget rechnet, Hoehe
-- absolut/relativ, IGC-Datum/UTC aus der GPS-Zeit).
-- Varioton: SkyNav Lite macht keinen eigenen, der Varioton kommt von Ethos (Sonderfunktion Vario abspielen).
-- Damit er nicht stockt, haelt das Widget die Last klein (Bild 1x pro s, wenige lcd-Aufrufe) und piept nur
-- bei Start, Wende und Runde kurz.
-- Liest nur Telemetrie, steuert nichts am Modell.

local VERSION = "2.1.0"
-- Gemeinsame Bausteine der 2.0-Widgets (wie SkyNavigator 2.0, Zweig v2): nur das aktive Widget rechnet,
-- Hoehe absolut/relativ (GAlt), IGC-Datum und GPS-Zeit
local MM = (function()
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
-- >>> BEGIN shared/igctime.lua
-- Shared Module: igctime.lua
-- Prio-1-Bugfix: Falsches IGC-Datum beheben.
-- Parst vollstaendige Datums-/Zeit-Strings (YYYY-MM-DD HH:MM:SS, DD.MM.YYYY HH:MM:SS)
-- aus Ethos GPS-Zeit (stringValue) rein mathematisch nach UTC-Epoch (ohne os.time()-Tücken),
-- und verhindert ungültige 1970-Daten im IGC-Header (HFDTEDATE).
local MM_IGCTIME = {}

MM_IGCTIME.MIN_VALID_UTC = 1577836800 -- 2020-01-01T00:00:00Z

-- Howard Hinnant civil-to-days: exakte UTC-Sekunden ab 1970-01-01 fuer beliebige Kalenderdaten
function MM_IGCTIME.utcFromParts(y, mo, d, h, mi, se)
  y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
  h, mi, se = tonumber(h) or 0, tonumber(mi) or 0, tonumber(se) or 0
  if not (y and mo and d) then return nil end
  if y < 100 then y = 2000 + y end
  if y < 2000 or y > 2099 or mo < 1 or mo > 12 or d < 1 or d > 31 then return nil end
  if h < 0 or h > 23 or mi < 0 or mi > 59 or se < 0 or se > 60 then return nil end
  local yr = y - (mo <= 2 and 1 or 0)
  local era = math.floor(yr / 400)
  local yoe = yr - era * 400
  local mp = mo + (mo > 2 and -3 or 9)
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  return days * 86400 + h * 3600 + mi * 60 + se
end

-- Howard Hinnant days-to-civil: exaktes (y, mo, d) aus UTC-Sekunden (unabhaengig von os.date)
function MM_IGCTIME.ymdFromUtc(utc)
  local z = math.floor(math.floor(utc) / 86400) + 719468
  local era = math.floor((z >= 0 and z or (z - 146096)) / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local y = yoe + era * 400
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local d = doy - math.floor((153 * mp + 2) / 5) + 1
  local mo = mp + (mp < 10 and 3 or -9)
  y = y + (mo <= 2 and 1 or 0)
  return y, mo, d
end

-- Parst einen GPS-Zeit-String (z. B. "2026-11-24 16:35:04" oder "24.11.2026 16:35:04" oder "16:35:04").
-- Liefert (value, isFullUtc): bei vollstaendigem Datum isFullUtc=true, sonst Sekunden des Tages.
function MM_IGCTIME.parseString(s)
  if type(s) ~= "string" then return nil, false end
  -- ISO: YYYY-MM-DD[ T]HH:MM[:SS] oder YYYY/MM/DD
  local y, mo, d, h, mi, se = s:match("(%d%d%d%d)[%-/](%d%d?)[%-/](%d%d?)[%sT]+(%d%d?):(%d%d?):?(%d*)")
  if y then
    local utc = MM_IGCTIME.utcFromParts(y, mo, d, h, mi, se ~= "" and se or 0)
    if utc then return utc, true end
  end
  -- Deutsch/EU: DD.MM.YYYY HH:MM[:SS]
  d, mo, y, h, mi, se = s:match("(%d%d?)%.(%d%d?)%.(%d%d%d%d)[%s]+(%d%d?):(%d%d?):?(%d*)")
  if y then
    local utc = MM_IGCTIME.utcFromParts(y, mo, d, h, mi, se ~= "" and se or 0)
    if utc then return utc, true end
  end
  -- Nur Uhrzeit: HH:MM[:SS]
  h, mi, se = s:match("(%d%d?):(%d%d?):?(%d*)")
  if h then
    return tonumber(h) * 3600 + tonumber(mi) * 60 + (tonumber(se) or 0), false
  end
  return nil, false
end

-- Liest Ethos GPS-Zeit-Quelle: probiert ZUERST stringValue (damit volles Datum wie "2026-11-24 16:35:04"
-- nicht durch numerische Tagessekunden verloren geht!), sonst numerisches value().
function MM_IGCTIME.readSource(src, gpsSrc)
  if src then
    if src.stringValue then
      local ok, s = pcall(src.stringValue, src)
      if ok and type(s) == "string" then
        local v, full = MM_IGCTIME.parseString(s)
        if v then return v, full end
      end
    end
    if src.value then
      local ok, v = pcall(src.value, src)
      if ok and type(v) == "number" and v > 0 then
        if v >= MM_IGCTIME.MIN_VALID_UTC then return v, true end
        if v < 86400 then return v, false end
      end
    end
  end
  if gpsSrc and gpsSrc.value then
    for _, name in ipairs({"OPTION_DATE_TIME", "OPTION_TIME", "OPTION_GPS_TIME"}) do
      local opt = rawget(_G, name)
      if opt then
        local ok, r = pcall(gpsSrc.value, gpsSrc, {options = opt})
        if ok and type(r) == "number" and r > 0 then
          return r, r >= MM_IGCTIME.MIN_VALID_UTC
        end
      end
    end
  end
  return nil, false
end

-- Formatiert das IGC-Datum HFDTEDATE:DDMMYY,NR
function MM_IGCTIME.igcDateHeader(utc, flightNr)
  local y, mo, d = MM_IGCTIME.ymdFromUtc(utc)
  return string.format("HFDTEDATE:%02d%02d%02d,%02d", d, mo, y % 100, flightNr or 1)
end
-- <<< END shared/igctime.lua
-- >>> BEGIN shared/altitude.lua
-- Shared Module: altitude.lua
-- Prio-1-Bugfix: Falsche Hoehe bei genullter/relativer GAlt (z. B. SM GPS-Logger 3 / Ethos Reset).
-- Erkennt automatisch, ob GAlt absolut (MSL) oder relativ (AGL, z. B. -46..+420 m bei Platzhoehe 410 m) ist,
-- liefert verlaessliche AGL- und MSL-Hoehen und formatiert IGC-B-Record-Hoehen streng normkonform (5 Zeichen).
local MM_ALT = {}

-- Entscheidet fuer einen Fix die konsistente (agl, msl, pmsl) in Metern.
-- state: pro Widget gespeichert (haelt gAlt0 / gAltIsRel fuer den aktuellen Flug)
-- altMode: 1 = Auto/GPS, 2 = Baro AGL (Flughoehe), 3 = GPS strikt MSL
function MM_ALT.resolve(state, gAlt, relAlt, taskElev, altMode, gsMs)
  local elev = tonumber(taskElev) or 0
  local mode = altMode or 1

  -- Boden-Referenz beim Start erfassen (solange Modell noch am Boden: gs < 3 m/s)
  if state and gAlt ~= nil and state.gAlt0 == nil then
    if (gsMs or 0) < 3.0 then
      state.gAlt0 = gAlt
      -- 1) Platzhoehe bekannt (> 80 m) und GAlt am Boden liegt weit darunter -> GAlt ist relativ/genullt!
      -- 2) Keine Platzhoehe (elev == 0), aber GAlt am Boden ist deutlich negativ (z. B. -46 m) -> GAlt hat Offset!
      if (elev > 80 and math.abs(gAlt - elev) > 100 and math.abs(gAlt) < 120)
         or (elev == 0 and gAlt < -15 and (relAlt == nil or math.abs(relAlt) < 25)) then
        state.gAltIsRel = true
      else
        state.gAltIsRel = false
      end
    end
  end

  local isRel = state and state.gAltIsRel == true
  local gAlt0 = (state and state.gAlt0) or 0
  local agl, msl, pmsl

  if mode == 2 and relAlt ~= nil then
    agl = relAlt
    msl = elev + agl
    pmsl = elev + relAlt
  elseif mode == 3 and gAlt ~= nil then
    msl = gAlt
    agl = gAlt - elev
    pmsl = relAlt ~= nil and (elev + relAlt) or msl
  else
    -- Modus 1 (Auto): schuetzt vor -410 m Fehler, wenn GAlt relativ/genullt ist
    if isRel then
      if relAlt ~= nil then
        agl = relAlt
      elseif gAlt ~= nil then
        agl = gAlt - gAlt0
      else
        agl = 0
      end
      msl = elev + agl
      pmsl = relAlt ~= nil and (elev + relAlt) or msl
    elseif gAlt ~= nil then
      msl = gAlt
      agl = gAlt - elev
      pmsl = relAlt ~= nil and (elev + relAlt) or msl
    else
      agl = relAlt or 0
      msl = elev + agl
      pmsl = msl
    end
  end

  return agl, msl, pmsl, isRel
end

-- Formatiert eine Hoehe normkonform als genau 5 Zeichen fuer IGC B-Records (z. B. "00420" oder "-0012").
function MM_ALT.formatIgcAlt(meters)
  local a = math.floor((tonumber(meters) or 0) + 0.5)
  if a < -9999 then a = -9999 elseif a > 99999 then a = 99999 end
  if a < 0 then
    return string.format("-%04d", -a)
  end
  return string.format("%05d", a)
end
-- <<< END shared/altitude.lua
  return {active = MM_ACTIVE, igctime = MM_IGCTIME, alt = MM_ALT}
end)()
local STORE_VER = 3      -- 3: ohne Schalter und Poti (2.1)
local KMH = 3.6
local M_PER_DEG = 111320
local SECT = {{-67.5, 22.5}, {45, 135}, {157.5, 247.5}}   -- Sektoren im Aufgaben-System (u Richtung TP1, v Richtung TP2)
local SECT_R = 1500
local CLS = { -- Werte laut Reglement (Light V2.2, Sport V1.9, Scale V11.0)
  {name = "Light", dist = 200, work = 20, maxH = 250, maxV = 70},
  {name = "Sport", dist = 350, work = 30, maxH = 400, maxV = 120},
  {name = "Scale", dist = 500, work = 30, maxH = 500, maxV = 120}}
local APP_PATHS = {"/scripts/skynav/aufgaben.lua", "scripts/skynav/aufgaben.lua"}
local OWN_PATHS = {"/scripts/skynavlite/aufgaben.lua", "scripts/skynavlite/aufgaben.lua", "aufgaben.lua"}
local IGC_DIRS = {"/scripts/skynav/fluege/", "/scripts/skynavlite/fluege/", "/scripts/skynavlite/", ""}
local TRAIL_N = 30
local ASK_S = 4                                          -- so lange gilt die Rueckfrage bei NEUER FLUG

----------------------------------------------------------------- Hilfen
local function validSource(s)
  if s and type(s) ~= "boolean" then return s end
  return nil
end

local function call(s, m)
  local okF, f = pcall(function() return s[m] end)
  if not (okF and type(f) == "function") then return nil end
  local ok, v = pcall(f, s)
  if ok then return v end
  return nil
end

local function isSet(s)
  if not validSource(s) then return false end
  local none = rawget(_G, "CATEGORY_NONE")
  if none ~= nil and call(s, "category") == none then return false end
  local n = call(s, "name")
  return n ~= "" and n ~= "---"
end

local function readNumber(s)
  if not validSource(s) then return nil end
  local ok, v = pcall(s.value, s)
  if ok and type(v) == "number" then return v end
  return nil
end

-- wie im SkyNavigator: der Leseweg, der zuletzt eine Position lieferte (1 Tabelle, 2 Breite/Laenge einzeln),
-- kommt zuerst; spart pro Aufruf eine Sensor-Lesung (~0.12 ms am Sender)
local optLa, optLo, gpsRd
local function readPosition(s)
  if not validSource(s) then return nil end
  local opt = OPTION_LATITUDE and OPTION_LONGITUDE
  if gpsRd ~= 2 or not opt then
    local ok, v = pcall(s.value, s)
    if ok and type(v) == "table" then
      local la, lo = v.lat or v.latitude or v[1], v.lon or v.lng or v.longitude or v[2]
      if type(la) == "number" and type(lo) == "number" then gpsRd = 1; return la, lo end
    end
  end
  if opt then
    optLa = optLa or {options = OPTION_LATITUDE}
    optLo = optLo or {options = OPTION_LONGITUDE}
    local ok1, la = pcall(s.value, s, optLa)
    local ok2, lo = pcall(s.value, s, optLo)
    if ok1 and ok2 and type(la) == "number" and type(lo) == "number" then gpsRd = 2; return la, lo end
    if gpsRd == 2 then gpsRd = nil end
  end
  return nil
end

local function speedKmh(s)
  local v = readNumber(s)
  if v == nil then return nil end
  local u = call(s, "unit")
  if u == "m/s" or (UNIT_METER_PER_SECOND and u == UNIT_METER_PER_SECOND) then return v * KMH end
  if u == "kn" or (UNIT_KNOT and u == UNIT_KNOT) then return v * 1.852 end
  if u == "mph" or (UNIT_MPH and u == UNIT_MPH) then return v * 1.609344 end
  return v
end

local function modelName()
  if model and model.name then
    local ok, n = pcall(model.name)
    if ok and type(n) == "string" then return n end
  end
  return ""
end

local function tone(f, ms, pause)
  if system and system.playTone then pcall(system.playTone, f, ms, pause or 0) end
end
local function haptic(ms)
  if system and system.playHaptic then
    if not pcall(system.playHaptic, ms, 0) then pcall(system.playHaptic, "-") end
  end
end

----------------------------------------------------------------- Sensoren suchen
local ROLE = {
  gps = {ids = {0x0800}, names = {"GPS"}},
  alt = {ids = {0x0820}, names = {"GAlt", "GPS-Höhe", "GPS Alt", "GPS Altitude"}},
  spd = {ids = {0x0830}, names = {"GPS-Geschw.", "GSpd", "GPS Speed"}},
  tim = {ids = {0x0850}, names = {"GPS-Zeit", "GPS Clock", "GPS Time"}},
}

local function getSrc(spec)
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

local function findRole(k)
  local R = ROLE[k]
  for _, id in ipairs(R.ids) do
    for j = 0, 15 do
      local s = getSrc(id + j)
      if s then return s end
    end
  end
  for _, n in ipairs(R.names) do
    local s = getSrc(n)
    if s then return s end
  end
  return nil
end

-- wirksame Quellen: von Hand gewaehlt geht vor, sonst automatisch gefunden
local function resolve(w, force)
  for k, _ in pairs(ROLE) do
    if isSet(w.man[k]) then w.src[k] = w.man[k]
    elseif force or not w.found[k] then
      w.found[k] = findRole(k)
      w.src[k] = w.found[k]
    else
      w.src[k] = w.found[k]
    end
  end
end

----------------------------------------------------------------- Dateien
local function loadLua(paths)
  for _, p in ipairs(paths) do
    local chunk
    if loadfile then
      local ok, c = pcall(loadfile, p, "t", {})
      if ok and type(c) == "function" then chunk = c end
    end
    if not chunk and io and io.open then
      local okO, f = pcall(io.open, p, "r")
      if okO and f then
        local okR, t = pcall(f.read, f, "*a")
        pcall(f.close, f)
        if okR and type(t) == "string" then
          local okL, c = pcall(load, t, "=" .. p, "t", {})
          if okL and type(c) == "function" then chunk = c end
        end
      end
    end
    if chunk then
      local ok, t = pcall(chunk)
      if ok and type(t) == "table" then return t, p end
    end
  end
  return nil
end

local function writeFile(p, mode, text)
  if not (io and io.open) then return false end
  local ok, f = pcall(io.open, p, mode)
  if not (ok and f) then return false end
  local okW = pcall(f.write, f, text)
  pcall(f.close, f)
  return okW
end

local function fileExists(p)
  if not (io and io.open) then return false end
  local ok, f = pcall(io.open, p, "r")
  if ok and f then pcall(f.close, f); return true end
  return false
end

local function ser(v)
  local t = type(v)
  if t == "number" then
    if v == math.floor(v) and math.abs(v) < 1e12 then return string.format("%d", math.floor(v)) end
    return string.format("%.7f", v)
  end
  if t == "string" then return string.format("%q", v) end
  if t == "boolean" then return v and "true" or "false" end
  if t == "table" then
    local o = {}
    for k, x in pairs(v) do o[#o + 1] = k .. "=" .. ser(x) end
    table.sort(o)
    return "{" .. table.concat(o, ", ") .. "}"
  end
  return "nil"
end

-- Eigene Aufgaben (auf dem Platz angelegt) und die aktive Aufgabe
local function saveOwn(w)
  local lines = {"-- SkyNav Lite: auf dem Platz angelegte Aufgaben (schreibt das Widget)", "return {", "  active = " .. ser(w.active or "") .. ",", "  tasks = {"}
  for _, t in ipairs(w.own) do lines[#lines + 1] = "    " .. ser(t) .. "," end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "}"
  local text = table.concat(lines, "\n") .. "\n"
  for _, p in ipairs(OWN_PATHS) do
    if writeFile(p, "w", text) then return true end
  end
  return false
end

local function num(v, d)
  v = tonumber(v)
  if v == nil then return d end
  return v
end

-- Aufgabe in Geometrie umrechnen: lokales System in m, u Richtung TP1, v Richtung TP2 (links davon)
local function buildTask(t)
  if type(t) ~= "table" then return nil end
  local c = CLS[2]
  for _, k in ipairs(CLS) do if k.name == t.cls then c = k end end
  local T = {id = tostring(t.id or t.name or "?"), name = tostring(t.name or "Aufgabe"), cls = tostring(t.cls or c.name),
    lat = num(t.lat), lon = num(t.lon), elev = num(t.elev, 0), gnd = num(t.gnd), dir = num(t.dir, 0) % 360,
    dist = num(t.dist, c.dist), maxH = num(t.maxH, c.maxH), maxV = num(t.maxV, c.maxV), work = num(t.work, c.work),
    platz = t.platz == true}
  if not (T.lat and T.lon) or T.dist <= 0 then return nil end
  local d = T.dist
  T.lap = 2 * d + 2 * d * math.sqrt(2)
  T.kx = M_PER_DEG * math.cos(math.rad(T.lat))
  local a = math.rad(T.dir)
  T.s, T.c = math.sin(a), math.cos(a)
  T.tp = {{d, 0}, {0, d}, {-d, 0}}
  return T
end

local function loadTasks(w)
  local own = loadLua(OWN_PATHS)
  local app = loadLua(APP_PATHS)
  w.own = {}
  w.tasks = {}
  if own and type(own.tasks) == "table" then
    for _, t in ipairs(own.tasks) do
      if type(t) == "table" then w.own[#w.own + 1] = t; t.platz = true; w.tasks[#w.tasks + 1] = t end
    end
  end
  w.appFound = app ~= nil
  w.appOff = app and tonumber(app.utcOffsetMin) or nil
  if w.appOff then w.utcOff = w.appOff end
  if app and type(app.tasks) == "table" then
    for _, t in ipairs(app.tasks) do if type(t) == "table" then w.tasks[#w.tasks + 1] = t end end
  end
  w.active = (own and type(own.active) == "string" and own.active ~= "" and own.active) or (app and app.active) or nil
  local sel
  for _, t in ipairs(w.tasks) do if tostring(t.id) == tostring(w.active) then sel = t end end
  sel = sel or w.tasks[1]
  w.task = buildTask(sel)
  if w.task then w.active = w.task.id end
end

----------------------------------------------------------------- Flug
local function newFlight(w)
  w.F = {state = "BEREIT", laps = {}, next = 0, pen = 0, trail = {}, tn = 0, lastTrail = -1, dist = 0,
    u = nil, v = nil, pu = nil, pv = nil, hdg = 0, tStart = nil, lapStart = nil, startTime = nil, entry = nil}
  w.evalScroll = nil                                   -- nil = ans Ende (neueste Runden sichtbar)
  w.armedBy = false
  w.dirty = true
end

local function inSector(T, k, u, v)
  local t = T.tp[k]
  local du, dv = u - t[1], v - t[2]
  if du * du + dv * dv > SECT_R * SECT_R then return false end
  local a = math.deg(math.atan(dv, du))
  local lo, hi = SECT[k][1], SECT[k][2]
  if a < lo then a = a + 360 end
  return a >= lo and a <= hi
end

local function penalty(T, h, v)
  local p = 0
  if T.maxH and h and h > T.maxH then p = 2 * (h - T.maxH) end
  if T.maxV and v and v > T.maxV then p = p + 2 * (v - T.maxV) end
  if p > 0 then p = 50 + p end
  return math.floor(p + 0.5)
end

-- Bezugshoehe: auf dem Platz gemessene Bodenhoehe, sonst Platzhoehe der Aufgabe (GPS ue. M.) oder 0 (relativ)
-- Hoehe ueber Platz und ue. M.: Platz-Aufgabe = GPS minus auf dem Platz gemessene Bodenhoehe (gleicher Sensor);
-- sonst wie SkyNavigator 2.0 (shared/altitude.lua): Auto erkennt relative GAlt (SM-Logger), 2 = GPS ue. M.;
-- 3 = GAlt relativ ab Einschalten (Lite-Wahl, Hoehe = GAlt)
local function heights(w, alt)
  if not alt then return nil, nil end
  local T = w.task
  local elev = T and T.elev or 0
  if T and T.gnd then local h = alt - T.gnd; return h, elev + h end
  local mode = w.altMode or 1
  if mode == 3 then return alt, elev + alt end
  local a, m = MM.alt.resolve(w.altSt, alt, nil, elev, mode == 2 and 3 or 1, (w.spd or 0) / KMH)
  return a, m
end
local function agl(w, alt) local a = heights(w, alt); return a end

local function beep(kind)
  if kind == "start" then tone(1000, 400)
  elseif kind == "strafe" then tone(500, 150, 100); tone(500, 150, 100); tone(500, 150)
  elseif kind == "tp" then tone(1800, 150); haptic(150)
  elseif kind == "runde" then tone(1400, 120, 80); tone(1400, 120)
  end
end

----------------------------------------------------------------- IGC
local function igcDM(x, w, pos, neg)
  local h = x < 0 and neg or pos
  x = math.abs(x)
  local d = math.floor(x)
  local m = math.floor((x - d) * 60000 + 0.5)
  if m >= 60000 then d, m = d + 1, m - 60000 end
  return string.format("%0" .. w .. "d%05d%s", d, m, h)
end

-- Zeit wie im SkyNavigator 2.0: UTC aus der GPS-Zeit (shared/igctime.lua), gemerkt als Versatz zur Senderuhr;
-- ohne GPS-Zeit Senderuhr minus Versatz (aus aufgaben.lua der App, sonst aus der letzten GPS-Zeit, sonst 0).
local radioBase
local function radioTime()
  local ok, t = pcall(os.time)                            -- ohne gueltige Senderuhr wirft os.time einen Fehler
  if ok and type(t) == "number" then radioBase = t - os.clock(); return t end
  return math.floor((radioBase or 0) + os.clock())
end

local function updateClock(w, now)
  local v, full = MM.igctime.readSource(validSource(w.src.tim), validSource(w.src.gps))
  if not v or v <= 0 then return end
  local radio = radioTime()
  local guess = radio - (w.utcOff or 0) * 60
  local utc
  if full or v >= MM.igctime.MIN_VALID_UTC then
    utc = v
    if not w.appOff then w.utcOff = math.floor((radio - utc) / 900 + 0.5) * 15 end   -- Zeitzone der Senderuhr
  elseif v < 86400 then
    utc = guess - guess % 86400 + v
    if utc - guess > 43200 then utc = utc - 86400 elseif guess - utc > 43200 then utc = utc + 86400 end
  else return end
  w.gpsDelta, w.gpsClockT = utc - radio, now
end

local function utcNow(w)
  local t = radioTime()
  if w.gpsDelta and w.gpsClockT and os.clock() - w.gpsClockT < 120 then return t + w.gpsDelta end
  return t - (w.utcOff or 0) * 60
end

local function parts(e)
  local y, mo, d = MM.igctime.ymdFromUtc(e)
  local s = math.floor(e) % 86400
  return {year = y, month = mo, day = d, hour = s // 3600, min = s // 60 % 60, sec = s % 60}
end
-- Ortszeit (Anzeige, Namen) und UTC (IGC)
local function dateNow() return parts(radioTime()) end   -- Senderuhr = Ortszeit (Ethos: os.time liefert Ortszeit)
local function utcParts(w) return parts(utcNow(w)) end

local function igcOpen(w)
  local T, t = w.task, utcParts(w)
  local base = string.format("%04d-%02d-%02d-XSN-LITE-", t.year, t.month, t.day)
  if os and os.mkdir then pcall(os.mkdir, "/scripts/skynavlite/fluege") end
  local head = string.format("AXSNSKYNAVLITE%s\r\nHFDTEDATE:%02d%02d%02d,01\r\nHFGTYGLIDERTYPE:%s\r\nHFRFWFIRMWAREVERSION:ETHOS-LITE-%s\r\nLTSK%s,%.6f,%.6f,%d,%.1f,%d\r\n",
    VERSION, t.day, t.month, t.year % 100, modelName(), VERSION, T.name, T.lat, T.lon, math.floor(T.elev), T.dir, math.floor(T.dist))
  for _, dir in ipairs(IGC_DIRS) do
    for n = 1, 99 do
      local p = string.format("%s%s%02d.IGC", dir, base, n)
      if not fileExists(p) then
        if writeFile(p, "w", head) then w.igc = {path = p, buf = {}, t = os.clock()}; return end
        break                                            -- Ordner fehlt: naechster Ordner
      end
    end
  end
  w.igcErr = "IGC: kein Ordner beschreibbar"
end

local function igcFlush(w)
  local L = w.igc
  if not L or #L.buf == 0 then return end
  if writeFile(L.path, "a", table.concat(L.buf)) then L.buf = {}; w.igcErr = nil else w.igcErr = "IGC: Schreiben fehlgeschlagen" end
  L.t = os.clock()
end

local function igcClose(w)
  if w.igc then igcFlush(w); w.igc = nil end
end

local function igcB(w, la, lo, alt)
  local L = w.igc
  if not L then return end
  local t = utcParts(w)
  local _, msl = heights(w, alt)
  local a = MM.alt.formatIgcAlt(msl or (w.task.elev or 0))
  L.buf[#L.buf + 1] = string.format("B%02d%02d%02d%s%sA%s%s\r\n", t.hour, t.min, t.sec,
    igcDM(la, 2, "N", "S"), igcDM(lo, 3, "E", "W"), a, a)
end

----------------------------------------------------------------- Wertung pro GPS-Punkt
local function step(w, now, la, lo)
  local T, F = w.task, w.F
  local dy = (la - T.lat) * M_PER_DEG
  local dx = (lo - T.lon) * T.kx
  local u = dx * T.s + dy * T.c
  local v = -dx * T.c + dy * T.s
  if F.u then
    local du, dv = u - F.u, v - F.v
    local m = math.sqrt(du * du + dv * dv)
    if m > 1 then F.hdg = math.atan(dv, du) end
    if F.state == "FLUG" then F.dist = F.dist + m end
    -- ohne Speed-Sensor: Speed aus den Positionen (geglaettet)
    if not w.spdSens and w.fixT and now > w.fixT then
      local s = m / (now - w.fixT) * KMH
      w.spd = w.spd and (w.spd * 0.6 + s * 0.4) or s
    end
  end
  w.fixT = now
  F.pu, F.pv, F.u, F.v = F.u, F.v, u, v

  if now - F.lastTrail >= 1 or F.lastTrail < 0 then
    F.lastTrail = now
    F.tn = F.tn % TRAIL_N + 1
    F.trail[F.tn] = {u, v}
    if F.state == "FLUG" then igcB(w, la, lo, w.alt) end
  end

  if F.state == "ENDE" or not F.pu then return end
  local crossed = F.pu < 0 and u >= 0 and v < T.dist * 0.5

  if F.state == "BEREIT" and crossed then
    local h = agl(w, w.alt)
    F.state, F.tStart, F.lapStart = "FLUG", now, now
    F.startTime = dateNow()
    F.pen = penalty(T, h, w.spd)
    F.entry = {h = h, v = w.spd}
    F.next, F.dist = 1, 0
    igcOpen(w)
    igcB(w, la, lo, w.alt)
    beep(F.pen > 0 and "strafe" or "start")
    w.dirty = true
    return
  end
  if F.state ~= "FLUG" then return end
  if now - F.tStart > T.work * 60 then
    F.state = "ENDE"; igcClose(w); w.dirty = true; return
  end
  if F.next <= 3 and inSector(T, F.next, u, v) then
    F.next = F.next + 1
    beep("tp")
    w.dirty = true
  end
  if crossed and F.next == 4 then
    local dt = now - F.lapStart
    F.laps[#F.laps + 1] = {t = dt, idx = 100 * F.dist / T.lap, kmh = T.lap / dt * KMH}
    F.lapStart, F.dist, F.next = now, 0, 1
    beep("runde")
    w.dirty = true
  end
end

----------------------------------------------------------------- Widget
local function create()
  local w = {man = {}, src = {}, found = {}, altMode = 1, page = 1, pCls = 2, pDir = 0, pLat6 = 0, pLon6 = 0,
    pName = "", msg = "", lastInv = 0, findT = -100, clockT = -100, altSt = {}}
  loadTasks(w)
  newFlight(w)
  return w
end

local function wakeup(w)
  local now = os.clock()
  -- Sensoren: fehlt einer, alle 5 s neu suchen
  if now - w.findT > 5 and w.F.state ~= "FLUG" and MM.active.isVisible() and not (w.src.gps and w.src.alt and w.src.spd) then w.findT = now; resolve(w, true) end
  if w.ask and now - w.ask > ASK_S then w.ask = nil; w.dirty = true end
  if w.note and now - (w.noteT or 0) > 3 then w.note = nil; w.dirty = true end
  -- Grundsatz der 2.0-Widgets: nur das sichtbare Widget rechnet; im Hintergrund nur ein laufender Flug
  -- (Wertung, Pieps, IGC) oder ein mit NEUER FLUG bereit gemachter
  local F0 = w.F
  if not MM.active.shouldCompute(F0.state == "FLUG" or w.igc ~= nil or w.armedBy == true) then return end
  if now - w.clockT > 5 then w.clockT = now; updateClock(w, now) end

  local alt = readNumber(w.src.alt)
  if alt and not w.altSt.gAlt0 then heights(w, alt) end   -- Bodenhoehe am Boden erfassen (shared/altitude.lua)
  w.alt = alt
  local s = speedKmh(w.src.spd)
  w.spdSens = s ~= nil
  if s then w.spd = s end
  -- Wie im SkyNavigator: Ethos liefert Breite und Laenge als zwei Werte, die oft nicht gleichzeitig neu sind.
  -- Ein Fix gilt erst, wenn beide neu sind, oder 0.8 s nach der ersten Aenderung (genau Nord/Sued).
  local la, lo = readPosition(w.src.gps)
  if la and lo and not (la == 0 and lo == 0) then
    w.gpsT = now
    if la ~= w.rawLa then w.newLa = true end
    if lo ~= w.rawLo then w.newLo = true end
    if (w.newLa or w.newLo) and w.pendT == nil then w.pendT = now end
    w.rawLa, w.rawLo = la, lo
    if w.pendT and ((w.newLa and w.newLo) or now - w.pendT >= 0.8) then
      w.newLa, w.newLo, w.pendT = false, false, nil
      w.lastLa, w.lastLo = la, lo
      if w.task then step(w, now, la, lo) end
    end
  end
  -- Arbeitszeit um, auch ohne neuen GPS-Punkt (Modell gelandet, GPS steht)
  local F = w.F
  if F.state == "FLUG" and w.task and now - F.tStart > w.task.work * 60 then F.state = "ENDE"; igcClose(w); w.dirty = true end
  if w.igc and now - w.igc.t > 10 then igcFlush(w) end
  -- Bild einmal pro Sekunde (Restzeit, Position); bei Ereignissen (Start, Wende, Runde, Seite) frueher.
  -- Wenig Last, damit der Varioton von Ethos (Vario abspielen) nicht stockt: am Sender zaehlt die mittlere
  -- Last des Widgets (SkyNavigator-Messung 20.11.2026: 10 ms pro Aufruf sauber, 20 ms hackt).
  if (w.dirty and now - w.lastInv > 0.3) or now - w.lastInv >= 1 then
    w.dirty, w.lastInv = false, now
    lcd.invalidate()
  end
end

----------------------------------------------------------------- Zeichnen
-- Zeichnen sparsam: jeder lcd-Aufruf kostet am Sender ~0.19 ms. Farben einmal rechnen, Farbe und Schrift
-- nur setzen, wenn sie wechseln, Schrifthoehen merken.
local C = {}
local D = {c = nil, f = nil, h = {}}
local function rgb(r, g, b) return lcd.RGB(r, g, b) end
local function colors()
  if C.bg then return end
  C.bg, C.map, C.grid = rgb(18, 22, 28), rgb(30, 36, 44), rgb(70, 78, 90)
  C.dim, C.white, C.tri = rgb(150, 158, 168), rgb(255, 255, 255), rgb(175, 182, 190)
  C.green, C.sect, C.red = rgb(40, 200, 90), rgb(30, 90, 50), rgb(235, 60, 50)
  C.blue, C.yellow = rgb(60, 160, 255), rgb(235, 200, 0)
  C.btn, C.btnB = rgb(62, 72, 86), rgb(25, 95, 180)
end
local function fl(v) return math.floor(v + 0.5) end
local function col(c) if c ~= D.c then D.c = c; lcd.color(c) end end
local function font(f) if f ~= D.f then D.f = f; lcd.font(f) end end
local function txt(x, y, s, f, c, align)
  font(f)
  if c then col(c) end
  local fl2 = (align == "r" and RIGHT) or (align == "c" and CENTERED) or LEFT
  lcd.drawText(fl(x), fl(y), s, fl2)
end
local function th(f)
  local h = D.h[f]
  if not h then font(f); local _; _, h = lcd.getTextSize("0"); D.h[f] = h end
  return h
end
local function mmss(s)
  if s < 0 then s = 0 end
  s = math.floor(s + 0.5)
  return string.format("%d:%02d", s // 60, s % 60)
end

local function drawMap(w, mw, H)
  local T, F = w.task, w.F
  local MX, MY = mw / 2, H * 0.71
  local sc = math.min(mw * 0.38, H * 0.50) / T.dist
  local function P(u, v) return MX + u * sc, MY - v * sc end
  col(C.map); lcd.drawFilledRectangle(0, 0, mw, H)
  local r = math.max(12, fl(T.dist * sc * 0.28))
  local fly = F.state == "FLUG"
  -- Sektoren: der naechste gruen gefuellt
  for k = 1, 3 do
    local x0, y0 = P(T.tp[k][1], T.tp[k][2])
    local a1, a2 = math.rad(SECT[k][1]), math.rad(SECT[k][2])
    if fly and F.next == k then
      col(C.sect)
      local px, py = x0 + r * math.cos(a1), y0 - r * math.sin(a1)
      for i = 1, 3 do
        local a = a1 + (a2 - a1) * i / 3
        local qx, qy = x0 + r * math.cos(a), y0 - r * math.sin(a)
        lcd.drawFilledTriangle(fl(x0), fl(y0), fl(px), fl(py), fl(qx), fl(qy))
        px, py = qx, qy
      end
      col(C.green)
    else
      col(C.grid)
    end
    lcd.drawLine(fl(x0), fl(y0), fl(x0 + r * math.cos(a1)), fl(y0 - r * math.sin(a1)))
    lcd.drawLine(fl(x0), fl(y0), fl(x0 + r * math.cos(a2)), fl(y0 - r * math.sin(a2)))
  end
  -- Startlinie (gestrichelt)
  col(C.yellow)
  local dotted = lcd.pen and DOTTED and pcall(lcd.pen, DOTTED)
  if dotted then
    lcd.drawLine(fl(MX), 2, fl(MX), H - 3)
    pcall(lcd.pen, SOLID)
  else
    for y = 2, H - 4, 8 do lcd.drawLine(fl(MX), y, fl(MX), y + 3) end
  end
  -- Dreieck
  col(C.tri)
  local ax, ay = P(T.dist, 0); local bx, by = P(0, T.dist); local cx, cy = P(-T.dist, 0)
  lcd.drawLine(fl(ax), fl(ay), fl(bx), fl(by)); lcd.drawLine(fl(bx), fl(by), fl(cx), fl(cy)); lcd.drawLine(fl(cx), fl(cy), fl(ax), fl(ay))
  local fXS = FONT_XS or FONT_S
  for k = 1, 3 do
    local x, y = P(T.tp[k][1], T.tp[k][2])
    local c = (fly and F.next == k) and C.green or C.dim
    col(c); lcd.drawFilledRectangle(fl(x) - 2, fl(y) - 2, 5, 5)
    txt(x + (k == 3 and -12 or 5), y + (k == 2 and -th(fXS) - 2 or 2), tostring(k), fXS, c)
  end
  -- Spur (alt -> neu), nur innerhalb der Karte
  local n = #F.trail
  if n > 1 then
    col(C.blue)
    local qx, qy
    local function seg(x, y)
      local inn = x >= 1 and x <= mw - 2 and y >= 1 and y <= H - 2
      if inn and qx then
        lcd.drawLine(fl(qx), fl(qy), fl(x), fl(y))
      end
      if inn then qx, qy = x, y else qx = nil end
    end
    for i = 1, n do
      local p = F.trail[(F.tn + i - 1) % n + 1]
      seg(P(p[1], p[2]))
    end
    if F.u then seg(P(F.u, F.v)) end
  end
  -- Modell ausserhalb der Karte: Pfeil am Rand mit Distanz zum Ursprung (falsche Aufgabe, anderer Platz)
  if F.u then
    local x, y = P(F.u, F.v)
    local m = 6
    if x < m or x > mw - m or y < m or y > H - m then
      local dx, dy = x - MX, y - MY
      local kx = dx > 0 and (mw - 12 - MX) / dx or (dx < 0 and (12 - MX) / dx or 1e9)
      local ky = dy > 0 and (H - 12 - MY) / dy or (dy < 0 and (12 - MY) / dy or 1e9)
      local k = math.min(kx, ky)
      local ex, ey = MX + dx * k, MY + dy * k
      local h = math.atan(dy, dx)
      local cs, sn = math.cos(h), math.sin(h)
      local function R(px, py) return fl(ex + px * cs - py * sn), fl(ey + px * sn + py * cs) end
      col(C.red)
      local x1, y1 = R(10, 0); local x2, y2 = R(-6, -7); local x3, y3 = R(-6, 7)
      lcd.drawFilledTriangle(x1, y1, x2, y2, x3, y3)
      local d = math.sqrt(F.u * F.u + F.v * F.v)
      txt(4, H - th(FONT_S) - 4, d >= 1000 and string.format("Modell %.1f km weg", d / 1000) or string.format("Modell %d m weg", math.floor(d)), FONT_S, C.red)
    else
      -- Flugzeug
      local h = F.hdg
      local k = math.max(1, H / 220)
      local cs, sn = math.cos(h), -math.sin(h)
      local function R(px, py) return fl(x + (px * cs - py * sn) * k), fl(y + (px * sn + py * cs) * k) end
      col(C.white)
      local nx, ny = R(9, 0); local lx, ly = R(-6, -6); local mx, my = R(-2, 0); local rx, ry = R(-6, 6)
      lcd.drawFilledTriangle(nx, ny, lx, ly, mx, my)
      lcd.drawFilledTriangle(nx, ny, mx, my, rx, ry)
    end
  end
  txt(4, 2, T.cls .. " " .. math.floor(T.dist) .. (T.platz and "  Platz" or ""), fXS, C.dim)
end

-- Schaltflaechen: gezeichnet und gleichzeitig fuer event() gemerkt (w.btns, pro Bild neu)
local function barH(H) return math.max(30, math.min(60, fl(H * 0.14))) end

local function button(w, id, x, y, bw, bh, labels, bg, fg)
  x, y, bw = fl(x), fl(y), fl(bw)
  col(bg); lcd.drawFilledRectangle(x, y, bw, bh)
  w.btns[#w.btns + 1] = {id = id, x = x, y = y, w = bw, h = bh}
  if id == "up" or id == "down" then
    local mx, my, k = x + bw // 2, y + bh // 2, id == "up" and -1 or 1
    col(fg); lcd.drawFilledTriangle(mx - 9, my - 5 * k, mx + 9, my - 5 * k, mx, my + 7 * k)
    return
  end
  -- erste Beschriftung, die passt; sonst die kuerzeste in kleiner Schrift
  local f, s = FONT_XS or FONT_S, labels[#labels]
  font(FONT_S)
  for _, l in ipairs(labels) do
    if lcd.getTextSize(l) <= bw - 8 then f, s = FONT_S, l; break end
  end
  txt(x + bw / 2, y + (bh - th(f)) / 2, s, f, fg, "c")
end

local function newButton(w, x, y, bw, bh)
  if w.ask then button(w, "new", x, y, bw, bh, {"NOCHMAL TIPPEN", "NOCHMAL", "2x"}, C.yellow, C.bg)
  else button(w, "new", x, y, bw, bh, {"NEUER FLUG", "NEU"}, C.btn, C.white) end
end

local function askNote(w) return w.ask and "Wertung löschen?" or w.note end

local function cell(x, y, label, val, c, fv)
  local fXS = FONT_XS or FONT_S
  txt(x, y + 2, label, fXS, C.dim)
  txt(x, y + 2 + th(fXS), val, fv, c or C.white)
end

local function fonts(H)
  if H >= 400 then return FONT_XXL, FONT_XL, FONT_L end
  if H >= 260 then return FONT_XL, FONT_L, FONT_STD end
  return FONT_L, FONT_STD, FONT_S
end

local function drawFlight(w, W, H)
  local T, F = w.task, w.F
  local now = os.clock()
  -- Karte so breit wie moeglich (Christoph 21.12.), Werte-Spalte mindestens 170 px
  local mw = math.floor(math.max(W * 0.5, math.min(W * 0.64, W - 170)))
  drawMap(w, mw, H)
  local fXS = FONT_XS or FONT_S
  local fHuge, fBig, fMid = fonts(H)
  -- ohne GPS-Werte (falscher Sensor, kein Fix) deutlich melden
  if not w.gpsT or now - w.gpsT > 3 then
    local bh = th(FONT_S) + 6
    col(C.red); lcd.drawFilledRectangle(4, H - bh - 4, mw - 8, bh)
    txt(mw / 2, H - bh - 1, w.src.gps and "KEIN GPS: Sensor/Fix prüfen" or "KEIN GPS-SENSOR gefunden", FONT_S, C.white, "c")
  end
  local x0, rx = mw + 8, W - 4
  local cw = (W - x0) / 2
  -- unten in der Werte-Spalte die Schaltflaechen, darueber (bis B) die Werte
  local bh = barH(H)
  local B = H - bh - 4
  local bw = (W - 4 - (x0 - 4) - 6) / 2
  button(w, "page", x0 - 4, B, bw, bh, {"AUSWERTUNG", "RUNDEN", "AUSW."}, C.btnB, C.white)
  newButton(w, x0 - 4 + bw + 6, B, bw, bh)
  local r1 = math.floor(B * 0.34)
  local rh = math.floor((B - r1) * 0.42)
  -- Werte so gross, wie die Zelle erlaubt (Beschriftung + Wert)
  local fVal = fBig
  if th(fXS) + th(fHuge) + 4 <= rh and (W - x0) / 2 > 125 then fVal = fHuge end
  -- Restzeit
  local work = T.work * 60
  local rest = F.tStart and (work - (now - F.tStart)) or work
  txt(x0, 2, "REST", fXS, C.dim)
  txt(x0, 2 + th(fXS), mmss(rest), fHuge, F.state == "ENDE" and C.red or C.white)
  if F.state == "FLUG" then
    txt(rx, 2, "RUNDE " .. (#F.laps + 1), fXS, C.green, "r")
    local tn = F.next <= 3 and ("TP" .. F.next) or "ZIEL"
    txt(rx, 2 + th(fXS), tn, fBig, C.green, "r")
    local t = F.next <= 3 and T.tp[F.next] or {0, 0}
    local du, dv = (F.u or 0) - t[1], (F.v or 0) - t[2]
    txt(rx, 2 + th(fXS) + th(fBig), string.format("%d m", math.floor(math.sqrt(du * du + dv * dv))), fMid, C.white, "r")
  else
    txt(rx, 2, F.state == "ENDE" and "ENDE" or "BEREIT", fXS, C.blue, "r")
    txt(rx, 2 + th(fXS) + th(fBig), F.state == "ENDE" and "Zeit um" or "Start frei", fMid, C.white, "r")
  end
  local fy = B - th(FONT_S) - 2
  col(C.grid)
  lcd.drawLine(x0 - 4, r1, W, r1); lcd.drawLine(x0 - 4, r1 + rh, W, r1 + rh); lcd.drawLine(fl(x0 + cw - 4), r1 + 2, fl(x0 + cw - 4), fy - 2)
  local h = agl(w, w.alt)
  local short = cw < 125                                    -- schmale Spalte: kurze Beschriftungen
  cell(x0, r1 + 2, short and "HÖHE m" or "HÖHE GPS m", h and string.format("%d", fl(h)) or "--", nil, fVal)
  cell(x0 + cw, r1 + 2, short and "SPEED" or (w.spdSens and "SPEED km/h" or "SPEED km/h (Pos.)"), w.spd and string.format("%d", fl(w.spd)) or "--", nil, fVal)
  local lt = (F.lapStart and F.state == "FLUG") and mmss(now - F.lapStart) or "--"
  cell(x0, r1 + rh + 2, short and "RUNDE" or "RUNDE LÄUFT", lt, nil, fVal)
  cell(x0 + cw, r1 + rh + 2, "STRAFE", tostring(F.pen), F.pen == 0 and C.green or C.red, fVal)
  -- Einflug (Hoehe/Speed beim Start) rechts im Feld Strafe, rot ueber dem Limit
  if F.entry then
    local eh, ev = F.entry.h, F.entry.v
    local y = r1 + rh + 4 + th(fXS)
    txt(rx, y, eh and string.format("%d m", fl(eh)) or "-- m", FONT_S, (eh and eh > T.maxH) and C.red or C.dim, "r")
    if y + 2 * th(FONT_S) <= fy + 2 then txt(rx, y + th(FONT_S), ev and string.format("%d km/h", fl(ev)) or "-- km/h", FONT_S, (ev and ev > T.maxV) and C.red or C.dim, "r") end
  end
  local l = F.laps[#F.laps]
  local note = askNote(w)
  if note then
    txt(x0, fy, note, FONT_S, C.yellow)
  elseif l then
    txt(x0, fy, string.format("R%d  %s  %.1f %%", #F.laps, mmss(l.t), l.idx), FONT_S, C.dim)
  elseif w.igcErr then
    txt(x0, fy, w.igcErr, FONT_S, C.red)
  end
end

local function drawEval(w, W, H)
  local T, F = w.task, w.F
  local fXS = FONT_XS or FONT_S
  local _, fBig, fMid = fonts(H)
  local n, tot = #F.laps, 0
  for _, l in ipairs(F.laps) do tot = tot + l.t end
  local y = 2
  txt(6, y, "AUSWERTUNG  " .. T.name, fXS, C.dim)
  y = y + th(fXS)
  txt(6, y, string.format("%d Dreiecke", n), fBig, C.white)
  txt(W * 0.40, y, "Zeit " .. mmss(tot), fBig, C.white)
  txt(W - 6, y, "Strafe " .. F.pen, fBig, F.pen == 0 and C.green or C.red, "r")
  y = y + th(fBig) + 2
  if F.startTime then
    local e = F.entry or {}
    txt(6, y, string.format("Start %02d:%02d:%02d   Einflug %s m / %s km/h   %s", F.startTime.hour, F.startTime.min, F.startTime.sec,
      e.h and tostring(fl(e.h)) or "--", e.v and tostring(fl(e.v)) or "--", F.pen == 0 and "OK" or "STRAFE"), FONT_S, C.dim)
  else
    txt(6, y, "Noch kein Start", FONT_S, C.dim)
  end
  y = y + th(FONT_S) + 4
  col(C.grid); lcd.drawLine(0, y, W, y)
  y = y + 3
  local cx = {6, W * 0.20, W * 0.45, W * 0.70}
  local hd = {"RUNDE", "ZEIT", "Ø km/h", "INDEX"}
  for i = 1, 4 do txt(cx[i], y, hd[i], fXS, C.dim) end
  y = y + th(fXS) + 2
  local rh = th(fMid) + 4
  local footH = th(FONT_S) + 10
  local bh = barH(H)
  local B = H - bh - 4                                      -- Schaltflaechen unten, Runden darueber
  local rows = math.max(1, math.floor((B - y - footH) / rh))
  local best
  for i, l in ipairs(F.laps) do if not best or l.t < F.laps[best].t then best = i end end
  local maxS = math.max(0, n + (F.state == "FLUG" and 1 or 0) - rows)
  w.evalMax, w.evalRows = maxS, rows
  local s = math.max(0, math.min(w.evalScroll or maxS, maxS))   -- nil = immer die neuesten Runden
  for i = 1 + s, math.min(n, s + rows) do
    local l = F.laps[i]
    if (i - s) % 2 == 1 then col(C.map); lcd.drawFilledRectangle(0, y, W, rh) end
    local c = i == best and C.blue or C.white
    txt(cx[1], y + 2, tostring(i), fMid, c)
    txt(cx[2], y + 2, mmss(l.t), fMid, c)
    txt(cx[3], y + 2, string.format("%.1f", l.kmh), fMid, c)
    txt(cx[4], y + 2, string.format("%.1f %%", l.idx), fMid, c)
    y = y + rh
  end
  if F.state == "FLUG" and n < s + rows then
    txt(cx[1], y + 2, tostring(n + 1), fMid, C.dim)
    txt(cx[2], y + 2, mmss(os.clock() - F.lapStart) .. " läuft", fMid, C.dim)
  end
  -- Fusszeile: schnellste Runde
  local by = B - footH
  local note = askNote(w)
  if note then
    txt(6, by + 5, note, FONT_S, C.yellow)
  elseif best then
    txt(6, by + 5, string.format("Schnellste Runde %d:  %s · %.1f %%", best, mmss(F.laps[best].t), F.laps[best].idx), FONT_S, C.blue)
  end
  -- Schaltflaechen: FLUG, Blaettern (nur wenn nicht alle Runden Platz haben), NEUER FLUG
  local bw = math.min(190, (W - 8 - 18) * 0.3)
  button(w, "page", 4, B, bw, bh, {"FLUG"}, C.btnB, C.white)
  newButton(w, W - 4 - bw, B, bw, bh)
  if maxS > 0 then
    local aw = (W - 8 - 2 * bw - 18) / 2
    button(w, "up", 4 + bw + 6, B, aw, bh, nil, C.btn, s > 0 and C.white or C.grid)
    button(w, "down", 4 + bw + 12 + aw, B, aw, bh, nil, C.btn, s < maxS and C.white or C.grid)
  end
end

local function paint(w)
  D.c, D.f = nil, nil                       -- Zustand von Ethos zwischen den Bildern unbekannt
  colors()
  w.btns = {}
  local W, H = lcd.getWindowSize()
  col(C.bg); lcd.drawFilledRectangle(0, 0, W, H)
  if not w.task then
    local _, fBig = fonts(H)
    txt(10, 8, "SkyNav Lite: keine Aufgabe", fBig, C.white)
    local y = 14 + th(fBig)
    txt(10, y, "Widget antippen, Konfigurieren:", FONT_STD, C.dim)
    txt(10, y + th(FONT_STD), "Neue Aufgabe auf dem Platz anlegen", FONT_STD, C.dim)
    return
  end
  if w.page == 2 then drawEval(w, W, H) else drawFlight(w, W, H) end
end

----------------------------------------------------------------- Beruehrungen
local function press(w, id)
  local now, F = os.clock(), w.F
  if id == "new" then
    if (F.state == "FLUG" or #F.laps > 0) and not (w.ask and now - w.ask <= ASK_S) then
      w.ask = now                                        -- Rueckfrage: erst das zweite Tippen loescht den Flug
    else
      w.ask = nil
      igcClose(w); newFlight(w)
      w.armedBy = true
      w.note, w.noteT = "Neuer Flug: bereit", now
    end
  else
    w.ask = nil
    if id == "page" then
      w.page = w.page == 2 and 1 or 2
      w.evalScroll = nil
    else
      local m = w.evalMax or 0
      local s = (w.evalScroll or m) + math.max(1, (w.evalRows or 1) - 1) * (id == "up" and -1 or 1)
      if s >= m then w.evalScroll = nil else w.evalScroll = math.max(0, s) end
    end
  end
  haptic(30)
  w.dirty, w.lastInv = false, now
  lcd.invalidate()
end

-- Wie Klappentrimm 1.7 (am Sender bestaetigt): beginnt die Beruehrung auf einer Schaltflaeche, gehoert sie bis und
-- mit Loslassen dem Widget, sonst oeffnet Ethos das Menue. Beruehrungen daneben gehen an Ethos.
local function event(w, category, value, x, y)
  local TOUCH = rawget(_G, "EVT_TOUCH")
  if TOUCH == nil or category ~= TOUCH then return false end
  local function kill() if system.killEvents then pcall(system.killEvents, value) end end
  if value == rawget(_G, "TOUCH_START") then
    w.tOwn = false
    for _, b in ipairs(w.btns or {}) do
      if x and y and x >= b.x and x <= b.x + b.w and y >= b.y and y <= b.y + b.h then
        w.tOwn = true
        press(w, b.id)
        kill()
        return true
      end
    end
    return false
  end
  if not w.tOwn then return false end
  if value == rawget(_G, "TOUCH_END") then w.tOwn = false end
  kill()
  return true
end


----------------------------------------------------------------- Konfiguration
-- Aufgabe auf dem Platz: Startpunkt und Richtung aus der aktuellen Modellposition
local function takePos(w)
  if not w.lastLa then w.msg = "Kein GPS-Signal"; return end
  w.pLat6, w.pLon6 = math.floor(w.lastLa * 1e6 + 0.5), math.floor(w.lastLo * 1e6 + 0.5)
  w.pGnd = w.alt
  w.pGot = true
  w.msg = "Startpunkt übernommen" .. (w.alt and string.format(", Boden %d m", fl(w.alt)) or "")
end

local function takeDir(w)
  if not (w.lastLa and w.pLat6 ~= 0) then w.msg = "Zuerst Startpunkt übernehmen"; return end
  local la0, lo0 = w.pLat6 / 1e6, w.pLon6 / 1e6
  local dy = (w.lastLa - la0) * M_PER_DEG
  local dx = (w.lastLo - lo0) * M_PER_DEG * math.cos(math.rad(la0))
  if dx * dx + dy * dy < 30 * 30 then w.msg = "Modell mind. 30 m Richtung TP1 tragen"; return end
  w.pDir = math.floor(math.deg(math.atan(dx, dy)) + 360.5) % 360
  w.msg = string.format("Richtung %d° übernommen", w.pDir)
end

local function savePlatz(w)
  if w.pLat6 == 0 and w.pLon6 == 0 then w.msg = "Startpunkt fehlt"; return end
  local c = CLS[w.pCls] or CLS[2]
  local t = dateNow()
  local id = string.format("PLATZ-%04d%02d%02d-%02d%02d%02d", t.year, t.month, t.day, t.hour, t.min, t.sec)
  local name = (w.pName ~= "" and w.pName) or string.format("Platz %d.%d. %02d:%02d", t.day, t.month, t.hour, t.min)
  w.own[#w.own + 1] = {id = id, name = name, cls = c.name, lat = w.pLat6 / 1e6, lon = w.pLon6 / 1e6, lat6 = w.pLat6, lon6 = w.pLon6, elev = 0,
    gnd = w.pGot and w.pGnd or nil, dir = w.pDir, dist = c.dist, maxH = c.maxH, maxV = c.maxV, work = c.work, platz = true}
  w.active = id
  if saveOwn(w) then
    loadTasks(w); igcClose(w); newFlight(w)
    w.msg = "Gespeichert und aktiv: " .. name
    w.pLat6, w.pLon6, w.pDir, w.pName, w.pGot, w.pGnd = 0, 0, 0, "", false, nil
  else
    w.own[#w.own] = nil
    w.msg = "Speichern fehlgeschlagen"
  end
end

local function line(label) return form.addLine(label) end
local function static(l, s) form.addStaticText(l, nil, s) end

local function configure(w)
  local function rebuild() if form.clear then pcall(form.clear); configure(w) end end
  resolve(w, true)
  -- Aufgabe
  local l = line("Aufgabe")
  if #w.tasks == 0 then
    static(l, "keine: unten auf dem Platz anlegen")
  else
    local ch, sel = {}, 1
    for i, t in ipairs(w.tasks) do
      ch[i] = {string.format("%s%s (%s %dm)", t.platz and "* " or "", tostring(t.name or t.id), tostring(t.cls or ""), math.floor(num(t.dist, 0))), i}
      if tostring(t.id) == tostring(w.active) then sel = i end
    end
    form.addChoiceField(l, nil, ch, function() return sel end, function(v)
      sel = v
      local t = w.tasks[v]
      if t then w.active = tostring(t.id); saveOwn(w); loadTasks(w); igcClose(w); newFlight(w) end
    end)
  end
  l = line("Neuer Flug (Wertung zurücksetzen)")
  form.addTextButton(l, nil, "Zurücksetzen", function() igcClose(w); newFlight(w); w.msg = "Neuer Flug bereit"; rebuild(); return true end)
  -- Sensoren
  local function srcName(s) return s and tostring(call(s, "name") or "?") or "nicht gefunden" end
  l = line("GPS gefunden")
  static(l, string.format("%s / Höhe %s / Speed %s", srcName(w.src.gps), srcName(w.src.alt), w.src.spd and srcName(w.src.spd) or "aus Positionen"))
  local function man(label, k)
    local ln = line(label)
    form.addSourceField(ln, nil, function() return w.man[k] end, function(v) w.man[k] = v; resolve(w, true) end)
  end
  man("GPS von Hand (leer = automatisch)", "gps")
  man("GPS-Höhe von Hand", "alt")
  man("GPS-Speed von Hand", "spd")
  l = line("Höhe für Strafe")
  form.addChoiceField(l, nil, {{"Automatisch", 1}, {"GPS minus Platzhöhe", 2}, {"GPS-Höhe relativ (ab Einschalten)", 3}},
    function() return w.altMode end, function(v) w.altMode = v end)
  -- Aufgabe auf dem Platz
  l = line("NEUE AUFGABE AUF DEM PLATZ")
  local c = CLS[w.pCls] or CLS[2]
  l = line("Klasse")
  form.addChoiceField(l, nil, {{"Light", 1}, {"Sport", 2}, {"Scale", 3}}, function() return w.pCls end, function(v) w.pCls = v; rebuild() end)
  l = line("")
  static(l, string.format("dTP %d m, %d min, Einflug max. %d m / %d km/h", c.dist, c.work, c.maxH, c.maxV))
  l = line("Startpunkt (Modell in den Ursprung)")
  form.addTextButton(l, nil, "Position Modell", function() takePos(w); rebuild(); return true end)
  -- von Hand: ganze Grad und Millionstel Grad (ganze Zahlen wie lat6/lon6, keine Dezimalen im Zahlenfeld)
  local function coord(label, key, maxDeg)
    local function deg() return w[key] < 0 and -((-w[key]) // 1000000) or w[key] // 1000000 end
    local function frac() return math.abs(w[key]) % 1000000 end
    local function set(d, m) local v = math.abs(d) * 1000000 + m; w[key] = (d < 0) and -v or v; w.pGot = false end
    local ln = line(label .. " Grad")
    form.addNumberField(ln, nil, -maxDeg, maxDeg, deg, function(v) set(v, frac()) end)
    ln = line(label .. " Millionstel")
    form.addNumberField(ln, nil, 0, 999999, frac, function(v) set(deg(), v) end)
  end
  coord("Breite", "pLat6", 90)
  coord("Länge", "pLon6", 180)
  if w.pLat6 ~= 0 then l = line(""); static(l, string.format("Ursprung %.6f / %.6f", w.pLat6 / 1e6, w.pLon6 / 1e6)) end
  l = line("Richtung zu TP1")
  local f = form.addNumberField(l, nil, 0, 359, function() return w.pDir end, function(v) w.pDir = v end)
  if f then pcall(f.suffix, f, "°") end
  l = line("Richtung (Modell mind. 30 m Richtung TP1)")
  form.addTextButton(l, nil, "Peilung zum Modell", function() takeDir(w); rebuild(); return true end)
  if form.addTextField then
    l = line("Name (leer = Platz Datum Zeit)")
    form.addTextField(l, nil, function() return w.pName end, function(v) w.pName = v end)
  end
  l = line("Aufgabe speichern und aktivieren")
  form.addTextButton(l, nil, "Speichern", function() savePlatz(w); rebuild(); return true end)
  if w.msg ~= "" then l = line("Meldung"); static(l, w.msg) end
  l = line("Version")
  static(l, "SkyNav Lite " .. VERSION)
end

local KEYS = {"gps", "alt", "spd"}
local function read(w)
  w.findT = -100
  local ver = storage.read("ver")
  if ver ~= STORE_VER and ver ~= 2 then return end
  for _, k in ipairs(KEYS) do w.man[k] = validSource(storage.read(k)) end
  -- Einstellungen von 2.0: Schalter und Poti in der alten Reihenfolge ueberlesen
  if ver == 2 then for _, k in ipairs({"armSw", "pageSw", "scrollSrc"}) do storage.read(k) end end
  local v = storage.read("altMode")
  w.altMode = (v == 2 or v == 3) and v or 1
  resolve(w, true)
end

local function write(w)
  storage.write("ver", STORE_VER)
  for _, k in ipairs(KEYS) do storage.write(k, w.man[k]) end
  storage.write("altMode", w.altMode or 1)
  storage.write("pad", 0)          -- Platzhalter: am Sender ging schon der zuletzt geschriebene Wert verloren
end

local function init()
  system.registerWidget({key = "snlite", name = "SkyNav Lite", create = create, paint = paint, wakeup = wakeup, event = event,
    configure = configure, read = read, write = write})
end

local M = {init = init}
M._test = {buildTask = buildTask, inSector = inSector, penalty = penalty, step = step, create = create, newFlight = newFlight, agl = agl}
return M
