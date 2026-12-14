-- Klappenschar fuer das Widget Klappentrimm (Beispiel: Plane-Analyzer "Klappenplan fuer den Mischer", 14.12.2026)
-- v = Fahrt km/h, k = Woelbklappe Grad, h = Hoehenruder Grad (wie im Plane-Analyzer, nur die Differenz zaehlt).
-- Pro Modell als schar_<Modellname>.lua ablegen; diese Datei gilt fuer Modelle ohne eigene Datei.
return {
  version = 1,
  punkte = {
    {v = 156, k = -2.0, h = -2.0},
    {v = 110, k = -1.0, h = -4.6},
    {v = 90,  k = 0.0,  h = -7.2},
    {v = 78,  k = 0.0,  h = -9.5},
    {v = 70,  k = 0.0,  h = -11.8},
    {v = 63,  k = 1.0,  h = -14.4},
    {v = 59,  k = 2.0,  h = -16.9},
    {v = 55,  k = 4.0,  h = -19.6},
    {v = 52,  k = 5.0,  h = -22.1},
    {v = 49,  k = 7.0,  h = -24.6},
    {v = 47,  k = 10.0, h = -27.1},
    {v = 45,  k = 12.0, h = -29.5},
    {v = 43,  k = 14.0, h = -31.8},
    {v = 42,  k = 15.0, h = -34.1},
  },
}
