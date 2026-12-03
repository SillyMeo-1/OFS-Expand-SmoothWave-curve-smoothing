--[[
    SmoothWave
    OpenFunscripter 3.x Lua extension

    Rounds the curve between actions instead of moving existing ones: for every
    pair of adjacent selected actions a smooth curve is inserted between them.
    Four schemes are available:

        A (cosine S)      points spread evenly, position eased by
                          a.pos + (b.pos - a.pos) * (1 - cos(pi * s)) / 2
        B (quadratic)     points sampled at 20% / 80% of the segment and eased by
                          the quadratic ease-in-out (0.2 -> 8%, 0.8 -> 92%),
                          which matches a plain 4 point stroke.
        C (ease-in)       a single point at 20% of the segment (quadratic 8%),
                          the rest runs straight to the end: rounded start,
                          sharp arrival.
        D (through-points) monotone cubic (Fritsch-Carlson) across the whole
                          selected chain: the curve passes through every original
                          action with a continuous slope, so only real peaks and
                          troughs (and the run edges) come to rest.

    The direction buttons (slow up / fast down, fast up / slow down) reuse the
    quadratic easing on one direction only; they are not part of the scheme list.

    The original actions keep their time and position; only new points are added,
    so the script never loses amplitude.

    Max speed guard (positions per second) is measured on the RESULT of the
    smoothing, not on the straight line before it: the candidate points are built
    first, their real interval speeds are calculated (including the integer
    position rounding), and if any of them exceeds the limit the whole segment is
    left untouched - unless "Adaptive" is enabled.

    Adaptive mode (optional, off by default): when the full S-curve would exceed
    the limit, the inserted points are laid out freely to stay as round as the
    limit allows - zero speed at both ends (rounded corners) and a cruise in the
    middle at the limit (sine ramp up, flat top, sine ramp down). This works for
    any number of inserted points. Segments whose straight line is already faster
    than the limit cannot be helped and are still skipped.

    Segments where both endpoints have the same position (speed 0) are skipped as
    well - there is nothing to round.

    Works on the selection only: at least two adjacent selected actions are needed.

    Undo: the change is committed through script:commit(), so Ctrl+Z can revert it.

    UI language: English by default, Chinese selectable in the window. Chinese
    labels only render when the active OFS translation file registers their glyphs;
    all labels below are covered by the Moze_cn.csv translation used on this machine.
]]

SmoothWave = {
    maxSpeed = 600,    -- position units per second, measured after smoothing
    points = 2,        -- inserted points per segment
    scheme = 1,        -- 1 = cosine S, 2 = quadratic at 20%/80%, 3 = ease-in at 20%, 4 = through-points
    adaptive = false,  -- soften the curve when the full S-curve would exceed the limit
    language = 1,      -- 1 = English, 2 = Chinese
}

local state = {
    status = "",
    lastMax = nil,
}

local STR = {
    en = {
        title = "Curve smoothing",
        maxSpeed = "Max speed (after smoothing)",
        points = "Points per segment",
        pointsHint = "Note: more than 3 points per segment is not recommended.",
        scheme = "Scheme",
        schemeA = "A: Cosine S",
        schemeB = "B: Quadratic 20/80",
        schemeC = "C: Ease-in 20%",
        schemeD = "D: Through-points",
        slowUpFastDown = "Slow up / fast down",
        fastUpSlowDown = "Fast up / slow down",
        adaptive = "Adaptive (as smooth as the limit allows)",
        smooth = "Smooth",
        measure = "Measure smoothed speed",
        status = "Status",
        ready = "Ready.",
        noScript = "No script loaded.",
        tooFew = "Too few actions.",
        needSelection = "Select at least two adjacent actions first.",
        done = "Inserted %d points in %d segments (fast %d, flat %d, softened %d).",
        measured = "Smoothed max speed %.1f positions/s.",
        hint = "Inserts a smooth curve between each pair of adjacent selected actions.",
        lastMax = "Last measured smoothed max speed: ",
        language = "Language",
    },
    zh = {
        title = "波形平滑",
        maxSpeed = "最大速度(平滑后)",
        points = "每段加点",
        pointsHint = "提示: 每段加点不建议超过 3",
        scheme = "方案",
        schemeA = "A: 余弦 S",
        schemeB = "B: 二次 20/80",
        schemeC = "C: 单端缓入",
        schemeD = "D: 贯穿式单调三次",
        slowUpFastDown = "缓上快下",
        fastUpSlowDown = "快上缓下",
        adaptive = "自适应(限速内尽量平滑)",
        smooth = "平滑",
        measure = "测平滑后速度",
        status = "状态",
        ready = "就绪",
        noScript = "没有加载脚本",
        tooFew = "动作太少",
        needSelection = "请先选中至少两个相邻的点",
        done = "已插入 %d 个点,处理 %d 段 (超速 %d,静止 %d,自适应 %d)",
        measured = "平滑后最大速度 %.1f 位置/秒",
        hint = "在每对相邻的选中点之间插入一段平滑曲线",
        lastMax = "上次测得平滑后最大速度: ",
        language = "语言",
    },
}

local function T()
    if SmoothWave.language == 2 then
        return STR.zh
    end
    return STR.en
end

local function getScript()
    return ofs.Script(ofs.ActiveIdx())
end

-- cosine ease, 0 -> 0, 1 -> 1, zero slope at both ends (scheme A)
local function ease(s)
    return (1 - math.cos(math.pi * s)) / 2
end

-- quadratic ease-in-out (scheme B)
local function quadEase(s)
    if s < 0.5 then
        return 2 * s * s
    end
    return 1 - 2 * (1 - s) * (1 - s)
end

-- time fractions of the inserted points for each scheme.
-- scheme B (and the eased direction of D/E) samples at 20% and 80%,
-- scheme C only eases the start (one point at 20%),
-- scheme A spreads the points evenly.
local function schemeFractions(addCount, scheme)
    local fractions = {}
    if scheme == 3 then
        fractions[1] = 0.2
        return fractions
    end
    if scheme == 2 or scheme == 5 or scheme == 6 then
        if addCount == 1 then
            fractions[1] = 0.5
        else
            for k = 1, addCount do
                fractions[k] = 0.2 + 0.6 * (k - 1) / (addCount - 1)
            end
        end
    else
        for k = 1, addCount do
            fractions[k] = k / (addCount + 1)
        end
    end
    return fractions
end

-- direction filter: slow-up eases only upward segments, slow-down only downward ones
local function schemeApplies(scheme, a, b)
    if scheme == 5 then
        return b.pos > a.pos
    end
    if scheme == 6 then
        return b.pos < a.pos
    end
    return true
end

-- candidate points for one segment, positions rounded like Action.new does.
local function buildPoints(a, b, addCount, scheme)
    local dt = b.at - a.at
    local dpos = b.pos - a.pos
    local fractions = schemeFractions(addCount, scheme)
    local points = {}
    for k = 1, #fractions do
        local s = fractions[k]
        local f = s
        if scheme == 2 or scheme == 3 or scheme == 5 or scheme == 6 then
            f = quadEase(s)
        else
            f = ease(s)
        end
        points[k] = {
            at = a.at + dt * s,
            pos = math.floor(a.pos + dpos * f + 0.5),
        }
    end
    return points
end

-- scheme D: cubic Hermite between a and b with slopes mA / mB in positions per second
local function buildHermitePoints(a, b, addCount, mA, mB)
    local dt = b.at - a.at
    local y0, y1 = a.pos, b.pos
    local points = {}
    for k = 1, addCount do
        local s = k / (addCount + 1)
        local s2, s3 = s * s, s * s * s
        local h00 = 2 * s3 - 3 * s2 + 1
        local h10 = s3 - 2 * s2 + s
        local h01 = -2 * s3 + 3 * s2
        local h11 = s3 - s2
        local pos = h00 * y0 + h10 * mA * dt + h01 * y1 + h11 * mB * dt
        points[k] = { at = a.at + dt * s, pos = math.floor(pos + 0.5) }
    end
    return points
end

-- Fritsch-Carlson slopes (positions per second) for every point of each maximal
-- run of consecutive selected actions. Run edges get slope 0 so the curve joins
-- the untouched neighbours smoothly; local peaks and troughs get slope 0 too.
local function monotoneSlopes(list, n, selected)
    local slopes = {}
    local i = 1
    while i <= n do
        if selected[i] then
            local runStart = i
            local runEnd = i
            while runEnd < n and selected[runEnd + 1] and list[runEnd + 1].at > list[runEnd].at do
                runEnd = runEnd + 1
            end
            local count = runEnd - runStart + 1
            if count >= 2 then
                local d = {}
                for t = runStart, runEnd - 1 do
                    d[t] = (list[t + 1].pos - list[t].pos) / (list[t + 1].at - list[t].at)
                end
                slopes[runStart] = 0
                slopes[runEnd] = 0
                for t = runStart + 1, runEnd - 1 do
                    local d1, d2 = d[t - 1], d[t]
                    if d1 * d2 <= 0 then
                        slopes[t] = 0
                    else
                        local m = (d1 + d2) / 2
                        local lim = 3 * math.min(math.abs(d1), math.abs(d2))
                        slopes[t] = math.max(-lim, math.min(lim, m))
                    end
                end
            end
            i = runEnd + 1
        else
            i = i + 1
        end
    end
    return slopes
end

-- plain value snapshot: actions[i] is a reference into the container, and
-- adding points may reallocate it, so copy the fields while they are valid.
local function snapshotActions(actions)
    local list = {}
    local n = #actions
    for i = 1, n do
        local a = actions[i]
        list[i] = { at = a.at, pos = a.pos }
    end
    return list, n
end

-- selection as a set of 1-based indices, returns count
local function selectedSet(script)
    local set = {}
    local count = 0
    if script:hasSelection() then
        local indices = script:selectedIndices()
        for i = 1, #indices do
            local idx = indices[i]
            if idx >= 1 and not set[idx] then
                set[idx] = true
                count = count + 1
            end
        end
    end
    return set, count
end

-- maximum interval speed of the chained points a -> points -> b
local function chainMaxSpeed(a, points, b)
    local maxSpeed = 0
    local prevAt = a.at
    local prevPos = a.pos

    for i = 1, #points do
        local dt = points[i].at - prevAt
        if dt > 0 then
            local speed = math.abs(points[i].pos - prevPos) / dt
            if speed > maxSpeed then
                maxSpeed = speed
            end
        end
        prevAt = points[i].at
        prevPos = points[i].pos
    end

    local dt = b.at - prevAt
    if dt > 0 then
        local speed = math.abs(b.pos - prevPos) / dt
        if speed > maxSpeed then
            maxSpeed = speed
        end
    end

    return maxSpeed
end

local function straightSpeed(a, b)
    local dt = b.at - a.at
    if dt <= 0 then
        return math.huge
    end
    return math.abs(b.pos - a.pos) / dt
end

-- full curve of one segment with the selected scheme
local function evaluateSegment(a, b, addCount, scheme)
    local points = buildPoints(a, b, addCount, scheme)
    return points, chainMaxSpeed(a, points, b)
end

local PI = math.pi

-- normalized area of a clipped sine velocity profile:
-- speed rises like a sine, is capped at c, and the total area must be 1.
local function clippedSineArea(B, c)
    local s0 = 0.5
    if c < B then
        s0 = math.asin(c / B) / PI
    end
    local sinePart = B / PI * (1 - math.cos(PI * s0))
    local plateau = c * (0.5 - s0)
    return 2 * (sinePart + plateau), s0
end

-- solves the sine amplitude B so the clipped profile covers the whole distance
local function solveAmplitude(c)
    local lo = c
    local hi = c * 2
    local guard = 0
    while clippedSineArea(hi, c) < 1 and guard < 80 do
        hi = hi * 2
        guard = guard + 1
    end
    if clippedSineArea(hi, c) < 1 then
        return nil
    end
    for _ = 1, 60 do
        local mid = (lo + hi) / 2
        if clippedSineArea(mid, c) < 1 then
            lo = mid
        else
            hi = mid
        end
    end
    return (lo + hi) / 2
end

-- curve with zero speed at both ends and a capped cruise in the middle:
-- as smooth as the speed limit allows, sampled at addCount points.
-- The action positions are free, the original script is not touched.
local function buildCappedPoints(a, b, addCount, maxSpeed)
    local dt = b.at - a.at
    local dpos = b.pos - a.pos
    if dt <= 0 then
        return nil
    end
    local straight = math.abs(dpos) / dt
    if straight <= 0 or straight > maxSpeed then
        return nil
    end

    local c = maxSpeed / straight -- the cap in units of the straight speed
    if c >= PI / 2 then
        return nil -- the plain cosine already fits
    end

    local B = solveAmplitude(c)
    if B == nil then
        return nil
    end
    local _, s0 = clippedSineArea(B, c)
    local f0 = B / PI * (1 - math.cos(PI * s0))

    local points = {}
    for k = 1, addCount do
        local s = k / (addCount + 1)
        local frac
        if s <= s0 then
            frac = B / PI * (1 - math.cos(PI * s))
        else
            frac = f0 + c * (s - s0)
        end
        points[k] = {
            at = a.at + dt * s,
            pos = math.floor(a.pos + dpos * frac + 0.5),
        }
    end
    return points
end

-- integer rounding can push one interval slightly over the cap:
-- blend towards the straight line until it fits again.
local function fitIntoSpeedLimit(a, b, points, maxSpeed)
    if chainMaxSpeed(a, points, b) <= maxSpeed then
        return points
    end

    local count = #points
    local function blended(f)
        local out = {}
        for k = 1, count do
            local s = k / (count + 1)
            local lin = a.pos + (b.pos - a.pos) * s
            out[k] = {
                at = points[k].at,
                pos = math.floor(lin + f * (points[k].pos - lin) + 0.5),
            }
        end
        return out
    end

    local lo, hi = 0, 1
    for _ = 1, 24 do
        local mid = (lo + hi) / 2
        if chainMaxSpeed(a, blended(mid), b) <= maxSpeed then
            lo = mid
        else
            hi = mid
        end
    end

    local result = blended(lo)
    if chainMaxSpeed(a, result, b) > maxSpeed then
        return nil
    end
    return result
end

-- decides what to do with one selected pair.
-- returns kind ("ok" / "flat" / "skip"), points, adaptive flag, resulting speed
local function planSegment(a, b, addCount, maxSpeed, adaptive, scheme, mA, mB)
    if math.floor(a.pos + 0.5) == math.floor(b.pos + 0.5) then
        return "flat"
    end

    if not schemeApplies(scheme, a, b) then
        return "none"
    end

    if scheme == 4 then
        local points = buildHermitePoints(a, b, addCount, mA or 0, mB or 0)
        local speed = chainMaxSpeed(a, points, b)
        if speed <= maxSpeed then
            return "ok", points, false, speed
        end
        if adaptive then
            local fitted = fitIntoSpeedLimit(a, b, points, maxSpeed)
            if fitted ~= nil then
                return "ok", fitted, false, chainMaxSpeed(a, fitted, b)
            end
        end
        return "skip", nil, false, speed
    end

    local points, speed = evaluateSegment(a, b, addCount, scheme)
    if speed <= maxSpeed then
        return "ok", points, false, speed
    end

    if not adaptive then
        return "skip", nil, false, speed
    end

    local capped = buildCappedPoints(a, b, addCount, maxSpeed)
    if capped ~= nil then
        local fitted = fitIntoSpeedLimit(a, b, capped, maxSpeed)
        if fitted ~= nil then
            return "ok", fitted, true, chainMaxSpeed(a, fitted, b)
        end
    end

    -- the plain curve almost fits (only rounding pushed it over)
    local fittedCurve = fitIntoSpeedLimit(a, b, buildPoints(a, b, addCount, scheme), maxSpeed)
    if fittedCurve ~= nil then
        return "ok", fittedCurve, false, chainMaxSpeed(a, fittedCurve, b)
    end

    return "skip", nil, false, speed
end

function SmoothWave.measure()
    local t = T()
    local script = getScript()
    if not script then
        state.status = t.noScript
        return nil
    end

    local list, n = snapshotActions(script.actions)
    if n < 2 then
        state.status = t.tooFew
        return nil
    end

    local selected, selCount = selectedSet(script)
    if selCount < 2 then
        state.status = t.needSelection
        return nil
    end

    local addCount = math.max(1, math.min(64, math.floor(SmoothWave.points)))
    local scheme = math.max(1, math.min(4, SmoothWave.scheme or 1))
    local slopes = nil
    if scheme == 4 then
        slopes = monotoneSlopes(list, n, selected)
    end
    local maxSpeed = 0
    local pairs = 0
    for i = 1, n - 1 do
        if selected[i] and selected[i + 1] then
            local a, b = list[i], list[i + 1]
            if b.at > a.at and math.floor(a.pos + 0.5) ~= math.floor(b.pos + 0.5) and schemeApplies(scheme, a, b) then
                local speed
                if scheme == 4 then
                    local points = buildHermitePoints(a, b, addCount, slopes[i] or 0, slopes[i + 1] or 0)
                    speed = chainMaxSpeed(a, points, b)
                else
                    local _, measured = evaluateSegment(a, b, addCount, scheme)
                    speed = measured
                end
                pairs = pairs + 1
                if speed > maxSpeed then
                    maxSpeed = speed
                end
            end
        end
    end

    if pairs == 0 then
        state.status = t.needSelection
        return nil
    end

    state.lastMax = maxSpeed
    state.status = string.format(t.measured, maxSpeed)
    return maxSpeed
end

function SmoothWave.run(schemeOverride)
    local t = T()
    local script = getScript()
    if not script then
        state.status = t.noScript
        return
    end

    local list, n = snapshotActions(script.actions)
    if n < 2 then
        state.status = t.tooFew
        return
    end

    local selected, selCount = selectedSet(script)
    if selCount < 2 then
        state.status = t.needSelection
        return
    end

    local addCount = math.max(1, math.min(64, math.floor(SmoothWave.points)))
    local maxSpeed = SmoothWave.maxSpeed
    local adaptive = SmoothWave.adaptive and true or false
    local scheme = schemeOverride or math.max(1, math.min(4, SmoothWave.scheme or 1))
    local slopes = nil
    if scheme == 4 then
        slopes = monotoneSlopes(list, n, selected)
    end

    local usedMs = {}
    for i = 1, n do
        usedMs[math.floor(list[i].at * 1000 + 0.5)] = true
    end

    local inserted = 0
    local segments = 0
    local fastSkipped = 0
    local flatSkipped = 0
    local softened = 0

    for i = 1, n - 1 do
        if selected[i] and selected[i + 1] then
            local a = list[i]
            local b = list[i + 1]
            if b.at > a.at then
                local kind, points, adapted = planSegment(a, b, addCount, maxSpeed, adaptive, scheme,
                    slopes and slopes[i], slopes and slopes[i + 1])
                if kind == "flat" then
                    flatSkipped = flatSkipped + 1
                elseif kind == "skip" then
                    fastSkipped = fastSkipped + 1
                elseif kind == "ok" then
                    local collide = false
                    for k = 1, #points do
                        if usedMs[math.floor(points[k].at * 1000 + 0.5)] then
                            collide = true
                            break
                        end
                    end

                    if collide then
                        fastSkipped = fastSkipped + 1
                    else
                        segments = segments + 1
                        if adapted then
                            softened = softened + 1
                        end
                        for k = 1, #points do
                            usedMs[math.floor(points[k].at * 1000 + 0.5)] = true
                            script.actions:add(Action.new(points[k].at, points[k].pos, false))
                            inserted = inserted + 1
                        end
                    end
                end
            end
        end
    end

    if inserted > 0 then
        script:commit()
    end

    state.status = string.format(t.done, inserted, segments, fastSkipped, flatSkipped, softened)

    if schemeOverride ~= nil then
        print("SmoothWave: " .. state.status)
    end
end

-- Accessors for tests / logging
function SmoothWave.getStatus() return state.status end
function SmoothWave.getLastMax() return state.lastMax end
function SmoothWave.setLanguage(v) SmoothWave.language = (v == 2) and 2 or 1 end


function init()
    state.status = T().ready
    print("SmoothWave: ready.")
end

function update(delta)
end

function gui()
    local t = T()
    ofs.Text(t.title)
    ofs.Separator()

    local speed = ofs.DragInt(t.maxSpeed .. "##speed", SmoothWave.maxSpeed, 10)
    SmoothWave.maxSpeed = math.max(1, math.min(100000, speed))

    local scheme = ofs.Combo(t.scheme .. "##scheme", SmoothWave.scheme,
        { t.schemeA, t.schemeB, t.schemeC, t.schemeD })
    SmoothWave.scheme = math.max(1, math.min(4, scheme or 1))

    ofs.BeginDisabled(SmoothWave.scheme == 3)
    local points = ofs.DragInt(t.points .. "##points", SmoothWave.points, 1)
    SmoothWave.points = math.max(1, math.min(64, points))
    ofs.EndDisabled()
    ofs.Text(t.pointsHint)

    SmoothWave.adaptive = ofs.Checkbox(t.adaptive .. "##adaptive", SmoothWave.adaptive)

    ofs.Separator()
    if ofs.Button(t.smooth .. "##smooth") then
        SmoothWave.run()
    end
    ofs.SameLine()
    if ofs.Button(t.measure .. "##measure") then
        SmoothWave.measure()
    end

    ofs.Separator()
    if ofs.Button(t.slowUpFastDown .. "##dirUp") then
        SmoothWave.run(5)
    end
    ofs.SameLine()
    if ofs.Button(t.fastUpSlowDown .. "##dirDown") then
        SmoothWave.run(6)
    end

    ofs.Separator()
    ofs.Text(t.hint)

    local language = ofs.Combo(t.language .. "##language", SmoothWave.language, { "English", "中文" })
    SmoothWave.language = (language == 2) and 2 or 1

    if state.lastMax ~= nil then
        ofs.Text(t.lastMax .. string.format("%.1f", state.lastMax))
    end

    ofs.Separator()
    ofs.Text(t.status .. ": " .. state.status)
end
