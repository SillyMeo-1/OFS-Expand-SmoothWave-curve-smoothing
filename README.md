# [OFS Expand] SmoothWave – curve smoothing

A **Lua extension plugin for OpenFunscripter 3.x** that rounds the curve between actions
by **inserting new points only**. Existing actions keep their time and position, so the
script never loses amplitude or timing - you can smooth a section without rewriting it.

![Schemes A, B and C](images/schemes.png)

## Features

- **Insert-only smoothing** – every pair of adjacent selected actions gets a short curve
  inserted between them; nothing is moved, deleted or retimed.
- **Max speed guard on the result** – the speed limit is checked on the curve you are about
  to create (including the inserted points and their integer rounding), not on the straight
  line before it. Segments that would exceed the limit are left untouched.
- **Adaptive mode** (optional) – when the full curve would be too fast, the inserted points
  are arranged to stay as round as the limit allows: slow at both ends, cruising at the
  limit in the middle. Straight-over-limit segments are still skipped, since adding points
  cannot make them slower.
- **Flat segments are skipped** – if two adjacent selected actions have the same position,
  nothing happens: there is no curve to round, and the script is not filled with useless
  points. The status line counts them as `flat`.
- **Selection driven** – only the selected actions are processed. Press `Ctrl+Z` to undo a
  whole smoothing run.
- **Bilingual UI** – English by default, Chinese selectable in the window.
- **No dependencies** – pure Lua, works offline inside OFS.

## Schemes

Four curve shapes are available:

- **A: Cosine S** – points spread evenly, position eased by a cosine. The roundest of the
  three.
- **B: Quadratic 20/80** – points at 20% and 80% of the segment, positions 8% and 92%.
  This matches a plain 4-point stroke.
- **C: Ease-in 20%** – a single point at 20%: rounded start, straight into the end. Good for
  a snappier feel.
- **D: Through-points** – monotone cubic (Fritsch-Carlson) through the whole selected chain.
  The curve passes through every original action with a continuous slope, so only real peaks
  and troughs (and the edges of the run) come to rest; it never overshoots past the
  neighbouring points.

Defaults: **2 points per segment** (3 is plenty - more points make the curve denser, not
automatically smoother), **max speed 600 pos/s**.

## Screenshots

English UI:

![English UI](images/ui-english.png)

Chinese UI:

![Chinese UI](images/ui-chinese.png)

## Install

OFS 3.x on Windows. No other dependencies.

**One-click:** download `SmoothWave.zip` from the [Releases](../../releases) page, extract
it, and run `install.bat`. It copies `main.lua` into:

```
%APPDATA%\OFS\OFS3_data\extensions\SmoothWave\
```

**Manual:** create that folder (`OFS3_data\extensions\SmoothWave`) and drop `main.lua`
into it.

Then in OFS open **Extensions → SmoothWave → Enabled**, and **Show window**. If you replace
`main.lua` later, restart OFS to pick it up.

## Usage

1. Select **at least two adjacent actions** in the timeline (a whole range is fine).
2. Pick a scheme (A / B / C / D).
3. Optionally press **Measure smoothed speed** - it shows the peak speed the curve would
   need.
4. Press **Smooth**. The status line reports how many points were inserted, how many
   segments were processed, and how many were over the limit / flat.
5. Press `Ctrl+Z` to undo the whole run.

## How it works

For every pair of adjacent selected actions `(a, b)`:

- If both endpoints have the same position, the segment is skipped (`flat`).
- Otherwise `N` points are inserted between them:
  - A: `s = k/(N+1)`, `position = a + (b-a) * (1 - cos(pi*s)) / 2`
  - B: `s` spread over 20%–80%, quadratic ease-in-out
  - C: a single point at `s = 0.2` (quadratic 8%)
  - D: monotone cubic Hermite between adjacent actions, using Fritsch-Carlson slopes at the
    original points (zero at local extrema and at the run edges)
- The chain `a → inserted points → b` is measured interval by interval
  (`|Δpos| / Δt`). If the peak exceeds the limit the segment is skipped, or - with
  **Adaptive** - replaced by a speed-capped curve that keeps both ends slow.
- The result is committed through `script:commit()`, which is why `Ctrl+Z` works.

Original actions are never modified: the extension only appends points.

## Tips

- Start with a small range, press **Measure smoothed speed**, then Smooth.
- Two points per segment is the sweet spot.
- If many segments get skipped, raise the max speed or enable **Adaptive**.
- The status line at the bottom of the window always shows what the last run did.

## Compatibility

- OpenFunscripter 3.x (extension API).
- Windows (the install script uses `%APPDATA%`; the extension itself is plain Lua).
