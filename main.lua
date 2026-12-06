--[[
    SmoothWave 1.0.2
    OpenFunscripter 3.x Lua extension

    Rounds the curve between actions instead of moving existing ones: for every
    pair of adjacent selected actions a smooth curve is inserted between them.
    Three selectable schemes and two directional shortcuts are available:

        A (cosine S)      points spread evenly, position eased by
                          a.pos + (b.pos - a.pos) * (1 - cos(pi * s)) / 2
        B (quadratic)     points sampled at 20% / 80% of the segment and eased by
                          the quadratic ease-in-out (0.2 -> 8%, 0.8 -> 92%),
                          which matches a plain 4 point stroke.
        C (ease-in)       a single point at 20% of the segment (quadratic 8%),
                          the rest runs straight to the end: rounded start,
                          sharp arrival.
        D (slow up)       eases upward segments like B; downward segments stay
                          straight (fast).
        E (slow down)     the opposite of D: downward segments eased, upward
                          segments straight.

    The original actions keep their time and position; only new points are added,
    so the script never loses amplitude.

    Max speed guard (positions per second) is measured on the RESULT of the
    smoothing, not on the straight line before it: the candidate points are built
    first, their real interval speeds are calculated (including the integer
    position rounding), and if any of them exceeds the limit the whole segment is
    left untouched - unless "Adaptive" is enabled.

    Adaptive mode (optional, off by default): when the full curve would exceed
    the limit, the curve is softened to stay as round as the limit allows:
      - Scheme A uses a symmetric clipped-sine velocity profile (sine ramp up,
        capped cruise in the middle, sine ramp down).
      - Schemes B / C / D / E keep their own sampling layout and blend toward
        the straight line until every interval fits within the limit.
    Segments whose straight line is already faster than the limit cannot be
    helped and are still skipped.

    Segments where both endpoints have the same position (speed 0) are skipped as
    well - there is nothing to round.

    Works on the selection only: at least two adjacent selected actions are needed.

    Undo: the change is committed through script:commit(), so Ctrl+Z can revert it.

    Keybindings: exposes binding.smooth, binding.measure, binding.slowUpFastDown,
    and binding.fastUpSlowDown for OFS (Options -> Keys).

    Persistence: settings are saved to settings.ini inside ofs.ExtensionDir()
    when available, so language and parameters persist across OFS restarts.

    UI language: English by default, Chinese selectable in the window. Chinese
    labels only render when the active OFS translation file registers their glyphs;
    all labels below use common glyphs covered by the Moze_cn.csv translation.
]]

SmoothWave = {
    version = "1.0.2",
    maxSpeed = 600,    -- position units per second, measured after smoothing
    points = 2,        -- inserted points per segment
    scheme = 1,        -- 1 = cosine S, 2 = quadratic 20/80, 3 = ease-in 20% (4/5 = directional)
    adaptive = false,  -- soften the curve when the full curve would exceed the limit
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
        noMoving = "No movable segments in selection.",
        done = "Inserted %d points in %d segments (fast %d, flat %d, softened %d).",
        doneCrowded = "Inserted %d points in %d segments (fast %d, flat %d, softened %d, too short %d).",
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
        noMoving = "选区没有可平滑的移动段",
        done = "已插入 %d 个点,处理 %d 段 (超速 %d,静止 %d,自适应 %d)",
        doneCrowded = "已插入 %d 个点,处理 %d 段 (超速 %d,静止 %d,自适应 %d,太短 %d)",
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

local function clampInt(v, lo, hi, fallback)
    local n = tonumber(v)
    if n == nil or n ~= n then
        return fallback
    end
    n = math.floor(n)
    if n < lo then return lo end
    if n > hi then return hi end
    return n
end

local function roundPos(v, aPos, bPos)
    local r = math.floor(v + 0.5)
    local aInt = math.floor(aPos + 0.5)
    local bInt = math.floor(bPos + 0.5)
    local lo = math.min(aInt, bInt)
    local hi = math.max(aInt, bInt)
    if r < lo then r = lo end
    if r > hi then r = hi end
    if r < 0 then r = 0 end
    if r > 100 then r = 100 end
    return r
end

local function settingsPath()
    if not (ofs and type(ofs.ExtensionDir) == "function") then
        return nil
    end
    local ok, dir = pcall(ofs.ExtensionDir)
    if not ok or type(dir) ~= "string" or dir == "" then
        return nil
    end
    dir = dir:gsub("[/\\]+$", "")
    return dir .. "/settings.ini"
end

local function loadSettings()
    local path = settingsPath()
    if not path or not (io and type(io.open) == "function") then
        return false
    end
    local f = io.open(path, "r")
    if not f then
        return false
    end
    for line in f:lines() do
        local key, val = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if key == "maxSpeed" then
            SmoothWave.maxSpeed = clampInt(val, 1, 100000, SmoothWave.maxSpeed)
        elseif key == "points" then
            SmoothWave.points = clampInt(val, 1, 64, SmoothWave.points)
        elseif key == "scheme" then
            SmoothWave.scheme = clampInt(val, 1, 3, SmoothWave.scheme)
        elseif key == "adaptive" then
            if val == "true" or val == "1" then
                SmoothWave.adaptive = true
            elseif val == "false" or val == "0" then
                SmoothWave.adaptive = false
            end
        elseif key == "language" then
            local lang = tonumber(val)
            if lang == 1 or lang == 2 then
                SmoothWave.language = lang
            end
        end
    end
    f:close()
    return true
end

local function saveSettings()
    local path = settingsPath()
    if not path or not (io and type(io.open) == "function") then
        return false
    end
    local f = io.open(path, "w")
    if not f then
        return false
    end
    f:write("maxSpeed=" .. tostring(clampInt(SmoothWave.maxSpeed, 1, 100000, 600)) .. "\n")
    f:write("points=" .. tostring(clampInt(SmoothWave.points, 1, 64, 2)) .. "\n")
    f:write("scheme=" .. tostring(clampInt(SmoothWave.scheme, 1, 3, 1)) .. "\n")
    f:write("adaptive=" .. (SmoothWave.adaptive and "true" or "false") .. "\n")
    f:write("language=" .. tostring(SmoothWave.language == 2 and 2 or 1) .. "\n")
    f:close()
    return true
end

local function getScript()
    return ofs.Script(ofs.ActiveIdx())
end

-- cosine ease, 0 -> 0, 1 -> 1, zero slope at both ends (scheme A)
local function ease(s)
    return (1 - math.cos(math.pi * s)) / 2
end

-- quadratic ease-in-out (scheme B / C / D / E)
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
    if scheme == 2 or scheme == 4 or scheme == 5 then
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

-- direction filter: D eases only upward segments, E only downward ones
local function schemeApplies(scheme, a, b)
    if scheme == 4 then
        return b.pos > a.pos
    end
    if scheme == 5 then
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
        local f
        if scheme == 2 or scheme == 3 or scheme == 4 or scheme == 5 then
            f = quadEase(s)
        else
            f = ease(s)
        end
        points[k] = {
            at = a.at + dt * s,
            pos = roundPos(a.pos + dpos * f, a.pos, b.pos),
        }
    end
    return points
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

-- full curve of one segment with the selected scheme
local function evaluateSegment(a, b, addCount, scheme)
    local points = buildPoints(a, b, addCount, scheme)
    return points, chainMaxSpeed(a, points, b)
end

local PI = math.pi
local SPEED_EPS = 1e-6

-- normalized area of a clipped sine velocity profile:
-- speed rises like a sine, is capped at c, and falls symmetrically back to 0.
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

-- symmetric curve with zero speed at both ends and a capped cruise in the middle:
-- as smooth as the speed limit allows, sampled at addCount points.
local function buildCappedPoints(a, b, addCount, maxSpeed)
    local dt = b.at - a.at
    local dpos = b.pos - a.pos
    if dt <= 0 then
        return nil
    end
    local straight = math.abs(dpos) / dt
    if straight <= 0 or straight > maxSpeed + SPEED_EPS then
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
        elseif s >= 1 - s0 then
            frac = 1 - B / PI * (1 - math.cos(PI * (1 - s)))
        else
            frac = f0 + c * (s - s0)
        end
        points[k] = {
            at = a.at + dt * s,
            pos = roundPos(a.pos + dpos * frac, a.pos, b.pos),
        }
    end
    return points
end

-- checks whether any inserted point deviates from the straight line (rounded).
local function hasCurveDeviation(a, b, points)
    local dt = b.at - a.at
    if dt <= 0 then
        return false
    end
    local dpos = b.pos - a.pos
    for k = 1, #points do
        local s = (points[k].at - a.at) / dt
        local linInt = roundPos(a.pos + dpos * s, a.pos, b.pos)
        if points[k].pos ~= linInt then
            return true
        end
    end
    return false
end

-- integer rounding or non-cosine schemes can push one interval over the cap:
-- blend towards the straight line (at each point's actual timestamp) until it fits.
local function fitIntoSpeedLimit(a, b, points, maxSpeed)
    local dt = b.at - a.at
    if dt <= 0 or #points == 0 then
        return nil
    end
    if chainMaxSpeed(a, points, b) <= maxSpeed + SPEED_EPS then
        return points
    end

    local dpos = b.pos - a.pos
    if math.abs(dpos) / dt > maxSpeed + SPEED_EPS then
        return nil
    end

    local count = #points
    local function blended(f)
        local out = {}
        for k = 1, count do
            local s = (points[k].at - a.at) / dt
            local lin = a.pos + dpos * s
            out[k] = {
                at = points[k].at,
                pos = roundPos(lin + f * (points[k].pos - lin), a.pos, b.pos),
            }
        end
        return out
    end

    local lo, hi = 0, 1
    for _ = 1, 24 do
        local mid = (lo + hi) / 2
        if chainMaxSpeed(a, blended(mid), b) <= maxSpeed + SPEED_EPS then
            lo = mid
        else
            hi = mid
        end
    end

    local result = blended(lo)
    if chainMaxSpeed(a, result, b) > maxSpeed + SPEED_EPS then
        return nil
    end
    if not hasCurveDeviation(a, b, result) then
        return nil
    end
    return result
end

-- decides what to do with one selected pair.
-- returns kind ("ok" / "flat" / "none" / "skip"), points, adaptive flag, resulting speed
local function planSegment(a, b, addCount, maxSpeed, adaptive, scheme)
    if math.floor(a.pos + 0.5) == math.floor(b.pos + 0.5) then
        return "flat"
    end

    if not schemeApplies(scheme, a, b) then
        return "none"
    end

    local points, speed = evaluateSegment(a, b, addCount, scheme)
    if speed <= maxSpeed + SPEED_EPS then
        return "ok", points, false, speed
    end

    if not adaptive then
        return "skip", nil, false, speed
    end

    if scheme == 1 then
        local capped = buildCappedPoints(a, b, addCount, maxSpeed)
        if capped ~= nil then
            local fitted = fitIntoSpeedLimit(a, b, capped, maxSpeed)
            if fitted ~= nil and hasCurveDeviation(a, b, fitted) then
                return "ok", fitted, true, chainMaxSpeed(a, fitted, b)
            end
        end
    end

    -- Schemes B/C/D/E keep their own time layout; Scheme A falls back here when
    -- only integer rounding pushed the plain cosine slightly over the limit.
    local fittedCurve = fitIntoSpeedLimit(a, b, points, maxSpeed)
    if fittedCurve ~= nil then
        return "ok", fittedCurve, true, chainMaxSpeed(a, fittedCurve, b)
    end

    return "skip", nil, false, speed
end

local function forEachSelectedPair(list, n, selected, fn)
    local pairCount = 0
    for i = 1, n - 1 do
        if selected[i] and selected[i + 1] then
            local a = list[i]
            local b = list[i + 1]
            if b.at > a.at then
                pairCount = pairCount + 1
                fn(a, b)
            end
        end
    end
    return pairCount
end

local function resolveScheme(schemeOverride)
    if schemeOverride ~= nil then
        return clampInt(schemeOverride, 1, 5, 1)
    end
    return clampInt(SmoothWave.scheme, 1, 3, 1)
end

function SmoothWave.measure(schemeOverride)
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

    local addCount = clampInt(SmoothWave.points, 1, 64, 2)
    local scheme = resolveScheme(schemeOverride)
    local maxSpeed = 0
    local movablePairs = 0
    local adjacentPairs = forEachSelectedPair(list, n, selected, function(a, b)
        if math.floor(a.pos + 0.5) ~= math.floor(b.pos + 0.5) and schemeApplies(scheme, a, b) then
            local _, speed = evaluateSegment(a, b, addCount, scheme)
            movablePairs = movablePairs + 1
            if speed > maxSpeed then
                maxSpeed = speed
            end
        end
    end)

    if adjacentPairs == 0 then
        state.status = t.needSelection
        return nil
    end

    if movablePairs == 0 then
        state.status = t.noMoving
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

    local addCount = clampInt(SmoothWave.points, 1, 64, 2)
    local maxSpeed = clampInt(SmoothWave.maxSpeed, 1, 100000, 600)
    local adaptive = SmoothWave.adaptive and true or false
    local scheme = resolveScheme(schemeOverride)

    local usedMs = {}
    for i = 1, n do
        usedMs[math.floor(list[i].at * 1000 + 0.5)] = true
    end

    local inserted = 0
    local segments = 0
    local fastSkipped = 0
    local flatSkipped = 0
    local softened = 0
    local crowdedSkipped = 0

    local adjacentPairs = forEachSelectedPair(list, n, selected, function(a, b)
        local kind, points, adapted = planSegment(a, b, addCount, maxSpeed, adaptive, scheme)
        if kind == "flat" then
            flatSkipped = flatSkipped + 1
        elseif kind == "skip" then
            fastSkipped = fastSkipped + 1
        elseif kind == "ok" then
            local collide = false
            local segMs = {}
            for k = 1, #points do
                local ms = math.floor(points[k].at * 1000 + 0.5)
                if usedMs[ms] or segMs[ms] then
                    collide = true
                    break
                end
                segMs[ms] = true
            end

            if collide then
                crowdedSkipped = crowdedSkipped + 1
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
    end)

    if adjacentPairs == 0 then
        state.status = t.needSelection
        return
    end

    if inserted > 0 then
        script:commit()
    end

    if crowdedSkipped > 0 then
        state.status = string.format(
            t.doneCrowded, inserted, segments, fastSkipped, flatSkipped, softened, crowdedSkipped)
    else
        state.status = string.format(
            t.done, inserted, segments, fastSkipped, flatSkipped, softened)
    end

    if schemeOverride ~= nil then
        print("SmoothWave: " .. state.status)
    end
end

-- Accessors for tests / logging / persistence
function SmoothWave.getStatus() return state.status end
function SmoothWave.getLastMax() return state.lastMax end
function SmoothWave.setLanguage(v)
    SmoothWave.language = (v == 2) and 2 or 1
    saveSettings()
end
function SmoothWave.loadSettings() return loadSettings() end
function SmoothWave.saveSettings() return saveSettings() end

-- OFS keybindings (bindable under Options -> Keys)
binding = binding or {}

function binding.smooth()
    SmoothWave.run()
    print("SmoothWave: " .. state.status)
end

function binding.measure()
    SmoothWave.measure()
    print("SmoothWave: " .. state.status)
end

function binding.slowUpFastDown()
    SmoothWave.run(4)
end

function binding.fastUpSlowDown()
    SmoothWave.run(5)
end

function init()
    loadSettings()
    state.status = T().ready
    print("SmoothWave " .. SmoothWave.version .. ": ready.")
end

function update(delta)
end

function gui()
    local t = T()
    local prevMaxSpeed = SmoothWave.maxSpeed
    local prevPoints = SmoothWave.points
    local prevScheme = SmoothWave.scheme
    local prevAdaptive = SmoothWave.adaptive
    local prevLanguage = SmoothWave.language

    ofs.Text(t.title)
    ofs.Separator()

    local speed = ofs.DragInt(t.maxSpeed .. "##speed", SmoothWave.maxSpeed, 10)
    SmoothWave.maxSpeed = clampInt(speed, 1, 100000, SmoothWave.maxSpeed)

    local scheme = ofs.Combo(t.scheme .. "##scheme", SmoothWave.scheme,
        { t.schemeA, t.schemeB, t.schemeC })
    SmoothWave.scheme = clampInt(scheme, 1, 3, SmoothWave.scheme)

    ofs.BeginDisabled(SmoothWave.scheme == 3)
    local points = ofs.DragInt(t.points .. "##points", SmoothWave.points, 1)
    SmoothWave.points = clampInt(points, 1, 64, SmoothWave.points)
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
        SmoothWave.run(4)
    end
    ofs.SameLine()
    if ofs.Button(t.fastUpSlowDown .. "##dirDown") then
        SmoothWave.run(5)
    end

    ofs.Separator()
    ofs.Text(t.hint)

    local language = ofs.Combo(t.language .. "##language", SmoothWave.language, { "English", "中文" })
    SmoothWave.language = (language == 2) and 2 or 1

    if SmoothWave.maxSpeed ~= prevMaxSpeed
        or SmoothWave.points ~= prevPoints
        or SmoothWave.scheme ~= prevScheme
        or SmoothWave.adaptive ~= prevAdaptive
        or SmoothWave.language ~= prevLanguage then
        saveSettings()
    end

    if state.lastMax ~= nil then
        ofs.Text(t.lastMax .. string.format("%.1f", state.lastMax))
    end

    ofs.Separator()
    ofs.Text(t.status .. ": " .. state.status)
end
