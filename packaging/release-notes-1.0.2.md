## OFS Expand 1.0.2 – curve smoothing

### Fixes
- **Adaptive curve symmetry & overshoot fix**: added the missing symmetric ramp-down
  branch (`s >= 1 - s0`) in `buildCappedPoints` and clamped rounded positions within
  endpoint bounds and `[0, 100]`, eliminating asymmetry and out-of-range overshoot (e.g.
  `pos > 100`) at higher point counts or speed-cap ratios.
- **Adaptive accuracy for Schemes B / C / D / E**: `fitIntoSpeedLimit` now computes linear
  reference positions from each point's actual timestamp rather than assuming uniform
  spacing; Scheme C stays strictly single-point at 20% even when Adaptive is enabled, and
  Schemes B / D / E keep their 20%–80% layout.
- **Floating-point tolerance**: added a `1e-6` epsilon on speed checks so IEEE 754 noise
  no longer misclassifies exact-limit segments as over-speed.
- **Millisecond collision detection**: now detects intra-segment millisecond collisions in
  ultra-short segments and reports them separately (`too short`) instead of counting them
  as over-speed (`fast`).
- **Selection & measurement consistency**: selecting non-adjacent actions now reports the
  same selection hint in both `run()` and `measure()`, and measuring flat-only selections
  shows a clear "no movable segments" status.

### Improvements
- **OFS Keybindings**: exposed `binding.smooth`, `binding.measure`,
  `binding.slowUpFastDown`, and `binding.fastUpSlowDown` under **Options → Keys**.
- **Settings persistence**: parameters and UI language are automatically saved to
  `settings.ini` inside the extension directory and restored on startup.
- **Automated testing & CI**: added an expanded 23-test `unittest` suite (`test_smoothwave.py`)
  and GitHub Actions workflow, plus bilingual README documentation and MIT license.

### Install
Extract `SmoothWave.zip` and run `install.bat`, or copy `main.lua` into
`%APPDATA%\OFS\OFS3_data\extensions\SmoothWave\`.

OFS 3.x on Windows, no other dependencies.
