## OFS Expand 1.0.0 – curve smoothing for OpenFunscripter

Insert-only curve smoothing for OFS 3.x. Round the line between actions without moving,
deleting or retiming any existing action.

### What's inside

- `main.lua` – the extension
- `install.bat` – one-click install into `%APPDATA%\OFS\OFS3_data\extensions\SmoothWave\`
- `SmoothWave.zip` – packaged release (same files)

### Features

- Insert-only smoothing: existing actions keep their time and position.
- Max speed guard measured on the resulting curve (including integer rounding).
- Adaptive mode: when the full curve would be too fast, the points are arranged to stay as
  round as the limit allows (slow at both ends, cruising at the limit in the middle).
- Flat segments (no movement between two actions) are skipped.
- Selection only; `Ctrl+Z` undoes a whole run.
- English / Chinese UI.

### Schemes

- A: Cosine S – points spread evenly, cosine easing.
- B: Quadratic 20/80 – points at 20% / 80%, positions 8% / 92%.
- C: Ease-in 20% – one point, rounded start, straight to the end.

### Install

1. Extract `SmoothWave.zip`.
2. Run `install.bat`, or copy `main.lua` into `%APPDATA%\OFS\OFS3_data\extensions\SmoothWave\`.
3. In OFS: Extensions → SmoothWave → Enabled, then Show window.

Defaults: max speed 600 pos/s, 2 points per segment.