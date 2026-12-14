# MM Ethos Widgets

Ethos-Lua-Widgets von Mächler Modelle. Der MM Flight Analyzer holt sie von hier und kopiert sie beim Anschliessen des Senders nach `scripts/<Name>/` auf den Sender.

- Aufbau wie am Sender: `scripts/<Name>/main.lua` (weitere Dateien des Widgets im selben Ordner).
- Version als Kommentar ganz oben in `main.lua`:

```lua
-- @widget  Sollfahrt
-- @version 1.0
```

`scripts/maccready/polaren.lua` gehört nicht hierher, die schreibt die App selbst.

`scripts/skynav/aufgaben.lua` schreibt ebenfalls die App (Tab SkyNavigator), die Flüge legt das Widget in `scripts/skynav/fluege/` ab, die gelernten Wenderadien in `scripts/skynav/radien.lua`.

SkyNavigator ab 1.30: In der Konfiguration wählt man das angeschlossene Sensor-Gerät (SM GPS-Logger 3 oder FrSky Vario mit FrSky-GPS) und ob zusätzlich ein Stabi-Empfänger dran ist. Das Widget sucht GPS, Höhe, Vario, Fahrt, Kurs, Satelliten, Querlage, Nickwinkel und Beschleunigung selbst (S.Port-AppID, sonst Ethos-Name). Gibt es `scripts/tekkal/korrektur_<Modell>.txt`, korrigiert es ab 1.50 TEK-Vario und Fahrt des Loggers selbst mit diesen Werten (gleich wie die Quellen „TEK korr.“ und „Fahrt korr.“); das Widget TEK-Kalibrierung braucht es nur noch für Kalibrierflüge. Einzelne Quellen von Hand gehen vor (Schalter „Einzelne Quellen von Hand“).

`scripts/skynav/audio/links.wav` und `rechts.wav` sind die Sprachdateien für die Kurs-Ansage „xx links/rechts“ (16 kHz, 16 Bit, mono).

`scripts/skynavtool/` ist kein Widget, sondern das Systemtool „SkyNav Aufgabe“ (am Sender unter System, Werkzeuge). Damit tippt man den Buchstaben-Code einer Aufgabe ab, den die App nach dem Scan des QR-Codes zeigt, und stellt vor jedem Durchgang das Startfenster ein. Es schreibt `scripts/skynav/feld.lua`; das Widget SkyNavigator liest diese Datei zusätzlich zu `aufgaben.lua`.

`scripts/tekkal/` ist das Widget „TEK-Kalibrierung“ für den SM GPS-Logger 3 (Airspeed über die TEK-Düse). Es bestimmt im Flug die Fahrt-Korrektur (aus Kreisen, Wind wird mitgeschätzt) und wie gut die TEK-Düse kompensiert (aus Fahrtwechseln geradeaus). Es registriert zwei Quellen, die pro Modell korrigieren, ohne Logger oder Düse zu ändern: „Fahrt korr.“ (Logger-Fahrt × Faktor, in SkyNavigator, Sollfahrt und Polarflug als „Fahrt Staudruck“ wählen) und „TEK korr.“ (TEK-Vario + Korrektur × d(v²/2g)/dt, als Vario mit Vario-Art TE). Korrekturen und Sensornamen liegen in `scripts/tekkal/korrektur_<Modell>.txt`, damit laufen die Quellen auch ohne das Widget auf dem Bildschirm. Ergebnisse in `ergebnis_<Modell>.txt`. Ab 1.3: Kurs aus der GPS-Position (die „Flugrichtung“ des SM-Loggers ist kein Kurs), Kreise beliebig langsam und mit wechselnder Fahrt, Motorsteigflug wird ausgeschlossen (Motor-Quelle und/oder Vario ab 8 m/s, bis 15 s danach), Übernehmen und Neu beginnen über Schalter (ein Tippen ins Widget öffnet bei Ethos das Widget-Menü), Anweisung groß oben. Ab 1.4: wahlweise nach der Landung automatisch übernehmen (ohne Schalter, auch im Simulator am Logende); TEK nur, wenn die Messung sicher ist (r² ab 0,3, ±5 %). Ab 1.5: In der Konfiguration ist als Sensor „SM GPS-Logger 3“ vorgewählt, das Widget sucht Airspeed, TEK-Vario, GPS, GPS-Geschwindigkeit und GPS-Höhe selbst. „Manuell“ zeigt wieder die Quellen zum Selberwählen; die von Hand gewählten Quellen bleiben gespeichert.

`scripts/klappentrimm/` ist das Widget „Klappentrimm“ (ab v2). Ein Geber („Speed-Regler“) läuft linear über die Fahrt (Vorgabe −100 % = 45 km/h, +100 % = 155 km/h). Zwei Ethos-Kurven über diesem Geber machen die Mischung: „KT Klappe“ (Wölbklappen aus der Klappenschar des Plane-Analyzers) und „KT Hoehe“ (Höhenruder, ein Punkt alle 10 km/h). Die Mischer legt man in Ethos selbst an (Quelle = Geber, Kurve = KT Klappe bzw. KT Hoehe). Im Testflug trimmt man pro Punkt mit der normalen Höhentrimmung; das Widget merkt sich die Trimmung, sobald der Geber auf dem Punkt eingerastet ist (±2 %), der Knüppel neutral ist und die Fahrt 5 s innerhalb ±2 km/h der Soll-Fahrt liegt. In der Konfiguration: Fahrt-Sensor (SM GPS-Logger 3 automatisch, Fahrt mit `scripts/tekkal/korrektur_<Modell>.txt` korrigiert, oder von Hand), Geber, Höhenknüppel, Höhentrimmung, Höhenruder-Kanal; Kurven aus der Schar anlegen, Trimmung eichen (zwei Trimmstellungen gegen den Kanalausgang), am Boden „IN KURVE H ÜBERNEHMEN“ und „RÜCKGÄNGIG“; pro Punkt gilt immer der zuletzt geflogene Trimmwert (ab 1.1). Klappenschar in `schar_<Modell>.lua` (sonst `schar.lua`, Beispieltabelle vom 14.12.2026), erflogene Trimmung in `korr_<Modell>.txt`, Sicherung der Kurve vor dem Schreiben in `alt_<Modell>.txt`. Die Fahrt stellt nie eine Klappe (Reglement); im Wettbewerb tragen allein die beiden Kurven die Schar. Am Sender ungetestet.
