## OFS Expand 1.0.1 – curve smoothing

### Fixes
- Smoothing a large selection could insert points far away from the intended segment, which
  looked like the original actions had moved. The curve is now computed from a value snapshot,
  so the action list growing during a run cannot affect it.
- Original actions are still never modified, and `Ctrl+Z` still undoes the whole pass.

### Install
Extract `SmoothWave.zip` and run `install.bat`, or copy `main.lua` into
`%APPDATA%\OFS\OFS3_data\extensions\SmoothWave\`.

OFS 3.x on Windows, no other dependencies.