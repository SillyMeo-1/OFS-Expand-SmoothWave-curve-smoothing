import bisect
import os
import tempfile
import unittest

import lupa

HERE = os.path.dirname(os.path.abspath(__file__))
MAIN = os.path.join(HERE, "main.lua")

MOCK = r"""
TEST = {
    actions = nil,
    selected = {},
    committed = 0,
    hasScript = true,
    extensionDir = nil,
}

Action = {}
function Action.new(at, pos, sel)
    return { at = at, pos = pos, selected = sel or false }
end

function makeActions()
    local t = {}
    function t:add(a) table.insert(t, a) end
    return t
end

ofs = {}
function ofs.ActiveIdx() return 1 end
function ofs.ExtensionDir() return TEST.extensionDir end
function ofs.Script(i)
    if not TEST.hasScript then return nil end
    local s = {}
    s.actions = TEST.actions
    function s:hasSelection() return #TEST.selected > 0 end
    function s:selectedIndices() return TEST.selected end
    function s:commit()
        TEST.committed = TEST.committed + 1
        table.sort(TEST.actions, function(x, y) return x.at < y.at end)
    end
    return s
end
function ofs.Text(s) end
function ofs.Button(s) return false end
function ofs.SameLine() end
function ofs.Separator() end
function ofs.DragInt(label, v, step) return v end
function ofs.Combo(label, cur, items) return cur end
function ofs.Checkbox(label, v) return v end
function ofs.BeginDisabled(v) end
function ofs.EndDisabled() end
"""


def new_lua(extension_dir=None):
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    with open(MAIN, encoding="utf-8") as f:
        lua.execute(f.read())
    lua.execute(MOCK)
    lua.execute("TEST.actions = makeActions()")
    if extension_dir is not None:
        lua.globals().TEST["extensionDir"] = extension_dir
    return lua


def set_actions(lua, pairs, selected=None):
    lua.execute("TEST.actions = makeActions()")
    for at, pos in pairs:
        lua.execute(
            "table.insert(TEST.actions, {at=%.12f, pos=%.12f, selected=false})"
            % (at, pos)
        )
    lua.execute("TEST.selected = {}")
    if selected:
        for idx in selected:
            lua.execute("table.insert(TEST.selected, %d)" % idx)


def get_actions(lua):
    n = lua.eval("#TEST.actions")
    out = []
    for i in range(1, n + 1):
        at = lua.eval("TEST.actions[%d].at" % i)
        pos = lua.eval("TEST.actions[%d].pos" % i)
        sel = lua.eval("TEST.actions[%d].selected" % i)
        out.append((at, pos, sel))
    return out


def interval_speeds(result):
    speeds = []
    for i in range(len(result) - 1):
        dt = result[i + 1][0] - result[i][0]
        speeds.append(abs(result[i + 1][1] - result[i][1]) / dt)
    return speeds


class TestSmoothWave(unittest.TestCase):
    def test_defaults(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        self.assertEqual(sw.version, "1.0.2")
        self.assertEqual(sw.maxSpeed, 600)
        self.assertEqual(sw.points, 2)
        self.assertEqual(sw.scheme, 1)
        self.assertIs(sw.adaptive, False)
        self.assertEqual(sw.language, 1)

    def test_cosine_insert(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.points = 4
        set_actions(lua, [(0.0, 0), (1.0, 100)], selected=[1, 2])

        sw.run()
        result = get_actions(lua)
        self.assertEqual(len(result), 6)
        self.assertAlmostEqual(result[0][1], 0)
        self.assertAlmostEqual(result[-1][1], 100)
        self.assertEqual([round(a[0], 3) for a in result], [0.0, 0.2, 0.4, 0.6, 0.8, 1.0])
        self.assertEqual([a[1] for a in result], [0, 10, 35, 65, 90, 100])
        self.assertTrue(all(a[2] is False for a in result[1:-1]))
        self.assertEqual(lua.eval("TEST.committed"), 1)
        self.assertIn("Inserted 4 points", sw.getStatus())

    def test_fast_segment_skipped(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        set_actions(lua, [(0.0, 0), (0.1, 100)], selected=[1, 2])
        before = get_actions(lua)

        sw.run()
        after = get_actions(lua)
        self.assertEqual(after, before)
        self.assertEqual(lua.eval("TEST.committed"), 0)
        self.assertIn("fast 1", sw.getStatus())

    def test_guard_uses_smoothed_speed(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        # straight speed is 500 (< 600) but the cosine curve peaks at 750
        set_actions(lua, [(0.0, 0), (0.2, 100)], selected=[1, 2])

        m = sw.measure()
        self.assertIsNotNone(m)
        self.assertAlmostEqual(m, 750.0, places=2)

        sw.run()
        self.assertEqual(len(get_actions(lua)), 2)
        self.assertIn("fast 1", sw.getStatus())

        sw.maxSpeed = 800
        sw.run()
        self.assertEqual(len(get_actions(lua)), 4)
        self.assertIn("Inserted 2 points", sw.getStatus())

    def test_flat_segment_skipped(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        set_actions(lua, [(0.0, 50), (1.0, 50)], selected=[1, 2])
        sw.run()
        self.assertEqual(len(get_actions(lua)), 2)
        self.assertEqual(lua.eval("TEST.committed"), 0)
        self.assertIn("flat 1", sw.getStatus())

    def test_adaptive_softens(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.maxSpeed = 600
        sw.adaptive = True
        set_actions(lua, [(0.0, 0), (0.2, 100)], selected=[1, 2])
        sw.run()
        result = get_actions(lua)
        self.assertEqual(len(result), 4)
        self.assertEqual(lua.eval("TEST.committed"), 1)
        self.assertIn("softened 1", sw.getStatus())

        peak = max(interval_speeds(result))
        self.assertLessEqual(peak, 600 + 1e-6)
        self.assertGreater(peak, 550)
        self.assertTrue(29 <= result[1][1] <= 32, result[1][1])

    def test_adaptive_cannot_help(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.adaptive = True
        set_actions(lua, [(0.0, 0), (0.1, 100)], selected=[1, 2])
        sw.run()
        self.assertEqual(len(get_actions(lua)), 2)
        self.assertIn("fast 1", sw.getStatus())

    def test_adaptive_point_counts(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.maxSpeed = 600
        sw.adaptive = True
        for count in (2, 3, 4):
            sw.points = count
            set_actions(lua, [(0.0, 0), (0.2, 100)], selected=[1, 2])
            sw.run()
            result = get_actions(lua)
            self.assertEqual(len(result), count + 2)
            speeds = interval_speeds(result)
            self.assertLessEqual(max(speeds), 600 + 1e-6)
            self.assertLess(speeds[0], 500)
            self.assertLess(speeds[-1], 500)

    def test_adaptive_symmetry_and_no_overshoot(self):
        # Regression test: previously buildCappedPoints omitted the s >= 1 - s0 branch,
        # causing overshoot (e.g. pos=102) and asymmetry for high c / more points.
        for max_speed in (620, 680, 720, 750, 770):
            for count in (2, 3, 4, 6, 8):
                for a_pos, b_pos in ((0, 100), (100, 0), (15, 85)):
                    lua = new_lua()
                    sw = lua.globals().SmoothWave
                    sw.scheme = 1
                    sw.points = count
                    sw.maxSpeed = max_speed
                    sw.adaptive = True
                    set_actions(lua, [(0.0, a_pos), (0.2, b_pos)], selected=[1, 2])
                    sw.run()
                    result = get_actions(lua)
                    positions = [p[1] for p in result]
                    lo, hi = min(a_pos, b_pos), max(a_pos, b_pos)
                    for pos in positions:
                        self.assertGreaterEqual(pos, lo)
                        self.assertLessEqual(pos, hi)
                        self.assertGreaterEqual(pos, 0)
                        self.assertLessEqual(pos, 100)
                    # Monotonicity
                    if b_pos > a_pos:
                        self.assertEqual(positions, sorted(positions))
                    else:
                        self.assertEqual(positions, sorted(positions, reverse=True))
                    # Anti-symmetry around endpoints
                    for k in range(len(positions)):
                        self.assertAlmostEqual(
                            positions[k] + positions[-1 - k],
                            a_pos + b_pos,
                            delta=1,
                            msg=f"asymmetry max_speed={max_speed} N={count} {positions}",
                        )
                    # Speed limit respected
                    if len(result) > 2:
                        self.assertLessEqual(max(interval_speeds(result)), max_speed + 1e-5)

    def test_scheme_b_matches_reference(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.scheme = 2
        sw.points = 2
        sw.maxSpeed = 100000
        set_actions(lua, [(0.0, 0), (1.5, 90)], selected=[1, 2])
        sw.run()
        result = get_actions(lua)
        self.assertEqual(len(result), 4)
        self.assertAlmostEqual(result[1][0], 0.3)
        self.assertAlmostEqual(result[2][0], 1.2)
        self.assertEqual(result[1][1], 7)
        self.assertEqual(result[2][1], 83)

        lua2 = new_lua()
        sw2 = lua2.globals().SmoothWave
        sw2.scheme = 2
        sw2.points = 2
        sw2.maxSpeed = 100000
        set_actions(lua2, [(0.0, 40), (0.15, 90)], selected=[1, 2])
        sw2.run()
        res2 = get_actions(lua2)
        self.assertEqual(res2[1][1], 44)
        self.assertEqual(res2[2][1], 86)

    def test_scheme_b_adaptive_preserves_20_80_timing(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.scheme = 2
        sw.points = 2
        # straight=500, full scheme B peak=700, cap at 600
        sw.maxSpeed = 600
        sw.adaptive = True
        set_actions(lua, [(0.0, 0), (0.2, 100)], selected=[1, 2])
        sw.run()
        result = get_actions(lua)
        self.assertEqual(len(result), 4)
        self.assertAlmostEqual(result[1][0], 0.04)
        self.assertAlmostEqual(result[2][0], 0.16)
        self.assertLessEqual(max(interval_speeds(result)), 600 + 1e-6)
        # Still softer than straight line (linear at 0.2/0.8 would be 20/80)
        self.assertLess(result[1][1], 20)
        self.assertGreater(result[2][1], 80)
        self.assertIn("softened 1", sw.getStatus())

    def test_scheme_c_ease_in(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.scheme = 3
        sw.points = 5  # ignored by scheme C
        sw.maxSpeed = 100000

        set_actions(lua, [(0.0, 0), (0.267, 80)], selected=[1, 2])
        sw.run()
        up = get_actions(lua)
        self.assertEqual(len(up), 3)
        self.assertAlmostEqual(up[1][0], 0.0534)
        self.assertEqual(up[1][1], 6)

        lua2 = new_lua()
        sw2 = lua2.globals().SmoothWave
        sw2.scheme = 3
        sw2.maxSpeed = 100000
        set_actions(lua2, [(0.0, 80), (0.2, 0)], selected=[1, 2])
        sw2.run()
        down = get_actions(lua2)
        self.assertEqual(len(down), 3)
        self.assertAlmostEqual(down[1][0], 0.04)
        self.assertEqual(down[1][1], 74)

    def test_scheme_c_adaptive_keeps_single_point_at_20_percent(self):
        # Regression test: previously scheme C + adaptive inserted `sw.points` points.
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.scheme = 3
        sw.points = 4  # disabled in UI for scheme C; must stay ignored
        # straight=500, full scheme C peak=575, cap at 550
        sw.maxSpeed = 550
        sw.adaptive = True
        set_actions(lua, [(0.0, 0), (0.2, 100)], selected=[1, 2])
        sw.run()
        result = get_actions(lua)
        self.assertEqual(len(result), 3)
        self.assertAlmostEqual(result[1][0], 0.04)
        self.assertLessEqual(max(interval_speeds(result)), 550 + 1e-6)
        self.assertGreater(result[1][1], 8)
        self.assertLess(result[1][1], 20)
        self.assertIn("softened 1", sw.getStatus())

    def test_direction_schemes(self):
        # slow up / fast down
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.points = 2
        sw.maxSpeed = 100000
        set_actions(lua, [(0.0, 0), (1.5, 90), (3.0, 0)], selected=[1, 2, 3])
        sw.run(4)
        up = get_actions(lua)
        self.assertEqual([a[1] for a in up], [0, 7, 83, 90, 0])

        # fast up / slow down
        lua2 = new_lua()
        sw2 = lua2.globals().SmoothWave
        sw2.points = 2
        sw2.maxSpeed = 100000
        set_actions(lua2, [(0.0, 0), (1.5, 90), (3.0, 0)], selected=[1, 2, 3])
        sw2.run(5)
        down = get_actions(lua2)
        self.assertEqual([a[1] for a in down], [0, 90, 83, 7, 0])

    def test_need_selection_and_non_adjacent(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        set_actions(lua, [(0.0, 0), (0.5, 50), (1.0, 100)])

        sw.run()
        self.assertEqual(lua.eval("TEST.committed"), 0)
        self.assertIn("Select at least two", sw.getStatus())

        set_actions(lua, [(0.0, 0), (0.5, 50), (1.0, 100)], selected=[2])
        sw.run()
        self.assertEqual(lua.eval("TEST.committed"), 0)
        self.assertIn("Select at least two", sw.getStatus())

        # Non-adjacent selection: 1 and 3 only
        set_actions(lua, [(0.0, 0), (0.5, 50), (1.0, 100)], selected=[1, 3])
        sw.run()
        self.assertEqual(lua.eval("TEST.committed"), 0)
        self.assertIn("Select at least two", sw.getStatus())

    def test_measure_flat_and_directional(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        set_actions(lua, [(0.0, 50), (1.0, 50)], selected=[1, 2])
        self.assertIsNone(sw.measure())
        self.assertIn("No movable segments", sw.getStatus())

        sw.setLanguage(2)
        self.assertIsNone(sw.measure())
        self.assertIn("没有可平滑的移动段", sw.getStatus())

        # Directional measure override (scheme 4 measures only upward segment)
        sw.setLanguage(1)
        set_actions(lua, [(0.0, 0), (1.0, 50), (1.1, 0)], selected=[1, 2, 3])
        m_up = sw.measure(4)
        m_down = sw.measure(5)
        self.assertIsNotNone(m_up)
        self.assertIsNotNone(m_down)
        self.assertGreater(m_down, m_up * 5)

    def test_millisecond_collision_intra_segment(self):
        # 2ms segment with 4 inserted points: inserted points collide on the same ms
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.points = 4
        sw.maxSpeed = 100000
        set_actions(lua, [(0.0, 0), (0.002, 10)], selected=[1, 2])
        sw.run()
        self.assertEqual(len(get_actions(lua)), 2)
        self.assertEqual(lua.eval("TEST.committed"), 0)
        self.assertIn("too short 1", sw.getStatus())
        self.assertIn("fast 0", sw.getStatus())

    def test_multiple_segments(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.points = 2
        set_actions(lua, [(0.0, 0), (0.5, 50), (1.0, 100)], selected=[1, 2, 3])

        sw.run()
        result = get_actions(lua)
        self.assertEqual(len(result), 7)
        self.assertEqual(lua.eval("TEST.committed"), 1)
        self.assertIn("Inserted 4 points in 2 segments", sw.getStatus())

    def test_measure_and_language(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        set_actions(lua, [(0.0, 0), (0.1, 100)], selected=[1, 2])

        m = sw.measure()
        self.assertIsNotNone(m)
        self.assertAlmostEqual(m, 1500.0, places=2)
        self.assertIn("Smoothed max speed", sw.getStatus())

        lua.globals().gui()
        lua.globals().gui()
        sw.setLanguage(2)
        sw.measure()
        self.assertIn("最大速度", sw.getStatus())
        lua.globals().gui()
        lua.globals().gui()

    def test_no_script(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        lua.execute("TEST.hasScript = false")
        sw.run()
        self.assertIn("No script loaded", sw.getStatus())
        sw.setLanguage(2)
        sw.run()
        self.assertIn("没有加载脚本", sw.getStatus())

    def test_keybindings(self):
        lua = new_lua()
        binding = lua.globals().binding
        sw = lua.globals().SmoothWave
        sw.maxSpeed = 100000
        set_actions(lua, [(0.0, 0), (1.0, 100), (2.0, 0)], selected=[1, 2, 3])

        binding.measure()
        self.assertIsNotNone(sw.getLastMax())

        binding.slowUpFastDown()
        result = get_actions(lua)
        # Only upward segment (0 -> 100) smoothed with 2 points
        self.assertEqual(len(result), 5)

        set_actions(lua, [(0.0, 0), (1.0, 100)], selected=[1, 2])
        binding.smooth()
        self.assertEqual(len(get_actions(lua)), 4)

    def test_settings_persistence(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            lua = new_lua(extension_dir=tmpdir)
            sw = lua.globals().SmoothWave
            sw.maxSpeed = 450
            sw.points = 3
            sw.scheme = 2
            sw.adaptive = True
            sw.language = 2
            self.assertTrue(sw.saveSettings())

            cfg_path = os.path.join(tmpdir, "settings.ini")
            self.assertTrue(os.path.exists(cfg_path))

            # Reload fresh runtime and verify settings are restored in init()
            lua2 = new_lua(extension_dir=tmpdir)
            lua2.globals().init()
            sw2 = lua2.globals().SmoothWave
            self.assertEqual(sw2.maxSpeed, 450)
            self.assertEqual(sw2.points, 3)
            self.assertEqual(sw2.scheme, 2)
            self.assertIs(sw2.adaptive, True)
            self.assertEqual(sw2.language, 2)

            # Corrupt values should safely clamp / fall back
            with open(cfg_path, "w", encoding="utf-8") as f:
                f.write("maxSpeed=9999999\npoints=-5\nscheme=99\nadaptive=invalid\nlanguage=9\n")
            lua3 = new_lua(extension_dir=tmpdir)
            lua3.globals().init()
            sw3 = lua3.globals().SmoothWave
            self.assertEqual(sw3.maxSpeed, 100000)
            self.assertEqual(sw3.points, 1)
            self.assertEqual(sw3.scheme, 3)
            self.assertIs(sw3.adaptive, False)
            self.assertEqual(sw3.language, 1)

    def test_large_selection_keeps_originals(self):
        lua = new_lua()
        sw = lua.globals().SmoothWave
        sw.points = 2
        sw.scheme = 1
        sw.maxSpeed = 100000
        sw.adaptive = False

        n = 200
        pairs = []
        at = 0.0
        for i in range(n):
            at += 0.05 + (i % 7) * 0.01
            pairs.append((at, (i * 37) % 101))
        for i in range(1, len(pairs) - 1):
            if pairs[i][1] == pairs[i - 1][1]:
                pairs[i] = (pairs[i][0], (pairs[i][1] + 1) % 101)

        set_actions(lua, pairs, selected=list(range(1, n + 1)))
        before = get_actions(lua)

        sw.run()
        after = get_actions(lua)

        originals = {(round(a, 6), p) for a, p, _ in before}
        got = {(round(a, 6), p) for a, p, _ in after}
        self.assertFalse(originals - got)

        inserted = [x for x in after if (round(x[0], 6), x[1]) not in originals]
        self.assertEqual(len(inserted), (n - 1) * 2)

        ordered = sorted(originals, key=lambda x: x[0])
        times = [o[0] for o in ordered]
        for at, pos, _ in inserted:
            idx = bisect.bisect_left(times, at)
            self.assertTrue(0 < idx < len(ordered))
            a, b = ordered[idx - 1], ordered[idx]
            self.assertTrue(min(a[1], b[1]) <= pos <= max(a[1], b[1]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
