-- ===== KEY CUTTING TAB =====
-- The operator's page for one keytop job: what has been probed, which toolpaths
-- exist, whether they match the probed keys, and what to do next.
--
-- Runs in the Lua Panel "luaKeyCutting" on the Key Cutting tab of STM1325.set.
-- Lua Panels can't see ScreenLoad.lua's functions, so this file stands alone.
--
-- Trim, Probe, Shape and Set G55 run the same macros as before (M210, M208, M211, M218).
-- Make works out the toolpaths here with KeyToolpaths.lua and writes the half's .tap file.

local KeyCutting = {}

local ROOT = "C:\\Mach4Hobby\\Profiles\\BLP\\"
local LOGS = ROOT .. "Logs\\"
local NEW_PIANO = "New piano"                      -- picker entry that shows a blank job
local QUEUED_FILE = "FinalShapingWithBlowOff.tap"   -- what M211 queues: the .tap plus blow-off

dofile(ROOT .. "Macros\\ProbeScripts.mcs")          -- shared angle and shoulder math
local KeyToolpaths = dofile(ROOT .. "Scripts\\KeyToolpaths.lua")

local inst = mc.mcGetInstance()


-- ---------- Settings ----------

local REFRESH_MS = 500
local FILE_CHECK_SECONDS = 2

-- Fixture and keytop geometry, in inches (G55)
local FIRST_KEY_X, KEY_SPACING, KEYS_PER_HALF = 1.75, 1.7, 26
local DATUM_Y = -1.25               -- shoulder length and key rotation start here
local FRONT_Y = -1.351              -- front edge of the finished keytop
local TAIL_Y = 5.2
local BAND_SPLIT_Y = 1.0            -- side probes: front of the key below, tail above
local LIP_Y = -0.5                  -- side probes below this touch the rounded lip
local DEFAULT_CORNER_RADIUS = 0.085

-- The top finish pass runs around every key, so it shows where the toolpath puts each one
local CHECK_TOOL = 19
local CHECK_TOOL_RADIUS = 0.114
local CHECK_LIMIT = 0.003

local STEPS = {
    {title = "Trim old keytops", button = "Trim",  macro = "M210"},
    {title = "Probe keys",       button = "Probe", macro = "M208"},
    {title = "Make toolpath",    button = "Make"},
    {title = "Shape keytops",    button = "Shape", macro = "M211"},
}

-- How far the edges are taken down
local FINISHES = {
    {name = "Light",  edgeChamfer = 0.0075, lipFillet = 0.050},
    {name = "Medium", edgeChamfer = 0.0135, lipFillet = 0.085},
    {name = "Heavy",  edgeChamfer = 0.0175, lipFillet = 0.110},
}
local USUAL_FINISH = 2

local COLOR = {
    page = "#F0F0F0", card = "#FFFFFF", border = "#C4C8CC", text = "#1E2328", faint = "#69727B",
    blue = "#1F5FBF", green = "#1E8449", amber = "#B9770E", red = "#C0392B", gray = "#9AA3AB",
    keyWaiting = "#E3E6E9", keyProbed = "#BBD3F2", keyGood = "#BFE5CB", keyBad = "#F5B7B1",
    outline = "#3B4651", probe = "#D35400",
}

local TOOL_COLOR = {
    [15] = "#8E9AA6", [19] = "#1F5FBF", [16] = "#7D3C98", [13] = "#C0392B",
    [17] = "#A6ACAF", [11] = "#148F77", [12] = "#B7950B", [18] = "#6E2C00",
}

local TOOL_LABEL = {
    [15] = "Top rough", [19] = "Top finish", [16] = "Corners", [13] = "Chamfer",
    [17] = "Front rough", [11] = "Front left", [12] = "Front right", [18] = "Underpass",
}


-- ---------- Reading files ----------

local function readFile(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local content = file:read("*a")
    file:close()
    return content
end

local function fileTime(path)
    if not wx.wxFileExists(path) then return nil end
    return wx.wxFileModificationTime(path):GetTicks()
end

local function lastMatch(text, pattern)
    local found = nil
    for value in text:gmatch(pattern) do found = value end
    return found
end

local function shortDate(seconds)
    return os.date("%b %d, %I:%M %p", seconds)
end

local function reportTime(stamp)
    local y, mo, d, h, mi, s = stamp:match("(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)")
    return os.time({year = y, month = mo, day = d, hour = h, min = mi, sec = s})
end

-- Every Logs folder named <Make>_<Serial>_<Lower|Upper>, grouped by piano, newest first
local function listPianos()
    local byName, pianos = {}, {}
    local dir = wx.wxDir(LOGS)
    local found, folder = dir:GetFirst("", wx.wxDIR_DIRS)
    while found do
        local piano, half = folder:match("^(.*)_(%a+)$")
        if half == "Lower" or half == "Upper" then
            local base = LOGS .. folder .. "\\" .. folder
            local newest = math.max(fileTime(base .. ".csv") or 0, fileTime(base .. "_Report.txt") or 0,
                fileTime(base .. ".tap") or 0)
            if newest > 0 then
                if not byName[piano] then
                    byName[piano] = {name = piano, newest = 0}
                    table.insert(pianos, byName[piano])
                end
                byName[piano][half] = newest
                if newest > byName[piano].newest then
                    byName[piano].newest = newest
                    byName[piano].newestHalf = half
                end
            end
        end
        found, folder = dir:GetNext()
    end
    table.sort(pianos, function(a, b) return a.newest > b.newest end)
    return pianos
end


-- ---------- Keys ----------

local NOTES = {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"}

local function noteName(key)
    return NOTES[(key + 20) % 12 + 1]
end

local function whiteKeys(half)
    local keys = {}
    local first, last = 1, 44
    if half == "Upper" then first, last = 45, 88 end
    for key = first, last do
        if #noteName(key) == 1 then table.insert(keys, key) end
    end
    return keys
end

-- Which sides of the key are cut away for its black keys
local function shoulders(key)
    if key == 1 then return false, true end
    if key == 88 then return false, false end
    local note = noteName(key)
    local left = note == "B" or note == "E" or note == "D" or note == "G" or note == "A"
    local right = note == "F" or note == "C" or note == "D" or note == "G" or note == "A"
    return left, right
end

local function rotate(x, y, degrees, cx, cy)
    local c, s = math.cos(math.rad(degrees)), math.sin(math.rad(degrees))
    return (x - cx) * c - (y - cy) * s + cx, (x - cx) * s + (y - cy) * c + cy
end

-- Size and position of one key from its probed points.
-- Keep in sync with calculate_key_params() in KeytopParametricUpdate.py.
local function measureKey(key, points)
    local left, right, front = points[1], points[2], points[3]
    if #left == 0 or #right == 0 then return nil end

    if #front == 0 then
        local leftX, rightX = math.huge, -math.huge
        for _, p in ipairs(left) do leftX = math.min(leftX, p.x) end
        for _, p in ipairs(right) do rightX = math.max(rightX, p.x) end
        front = {{x = leftX, y = -1.2}, {x = rightX, y = -1.2}}
    end

    local cx, cy, count = 0, 0, 0
    for _, side in ipairs({left, right, front}) do
        for _, p in ipairs(side) do cx, cy, count = cx + p.x, cy + p.y, count + 1 end
    end
    cx, cy = cx / count, cy / count
    local angle = ProbeScripts.OptimizeKeyAngle(left, right, front)

    -- Outermost reading on the flat front of the key, and the first reading on the tail.
    -- sign is -1 for the left wall and 1 for the right wall.
    local function wall(side, sign)
        local flat, anyFront, tail, tailY = nil, nil, nil, math.huge
        for _, p in ipairs(side) do
            local x, y = rotate(p.x, p.y, angle, cx, cy)
            if p.y > BAND_SPLIT_Y then
                if y < tailY then tail, tailY = x, y end
            else
                if not anyFront or x * sign > anyFront * sign then anyFront = x end
                if y >= LIP_Y and (not flat or x * sign > flat * sign) then flat = x end
            end
        end
        return flat or anyFront, tail
    end
    local leftFront, leftTail = wall(left, -1)
    local rightFront, rightTail = wall(right, 1)
    if not (leftFront and rightFront and leftTail and rightTail) then return nil end

    local frontYs = {}
    for _, p in ipairs(front) do
        local _, y = rotate(p.x, p.y, angle, cx, cy)
        table.insert(frontYs, y)
    end
    local frontY = ProbeScripts.Median(frontYs)
    local x1 = rotate(leftFront, frontY, -angle, cx, cy)
    local x2 = rotate(rightFront, frontY, -angle, cx, cy)

    local hasLeft, hasRight = shoulders(key)
    return {
        x = (x1 + x2) / 2,
        angle = -angle,
        width = rightFront - leftFront,
        leftStep = hasLeft and leftTail - leftFront or 0,
        rightStep = hasRight and rightFront - rightTail or 0,
    }
end

-- The finished keytop shape as a closed list of {x, y}
local function keyOutline(size, shoulderLength, cornerRadius)
    local half, r = size.width / 2, cornerRadius
    local shoulderY = DATUM_Y + shoulderLength
    local shape = {}
    for step = 0, 6 do      -- front left corner
        local a = math.rad(180 + step * 15)
        table.insert(shape, {-half + r + r * math.cos(a), FRONT_Y + r + r * math.sin(a)})
    end
    for step = 0, 6 do      -- front right corner
        local a = math.rad(270 + step * 15)
        table.insert(shape, {half - r + r * math.cos(a), FRONT_Y + r + r * math.sin(a)})
    end
    table.insert(shape, {half, shoulderY})
    table.insert(shape, {half - size.rightStep, shoulderY})
    table.insert(shape, {half - size.rightStep, TAIL_Y})
    table.insert(shape, {-half + size.leftStep, TAIL_Y})
    table.insert(shape, {-half + size.leftStep, shoulderY})
    table.insert(shape, {-half, shoulderY})
    table.insert(shape, shape[1])

    local outline = {}
    for i, p in ipairs(shape) do
        local x, y = rotate(p[1], p[2], size.angle, 0, DATUM_Y)
        outline[i] = {x + size.x, y}
    end
    return outline
end


-- ---------- Toolpaths ----------

local function titleCase(text)
    return text:lower():gsub("^%l", string.upper)
end

-- Reads a posted .tap into operations. Each cutting move is {x1, y1, x2, y2} and is
-- filed under the key position(s) it passes, so the drawing only visits what is visible.
local function readToolpath(path)
    local operations, current = {}, nil
    local shoulder, lipFillet       -- only in files made by KeyToolpaths.lua
    local x, y, motion, lineNumber = 0, 0, 0, 0

    local function addMove(x1, y1, x2, y2)
        local first = math.floor((math.min(x1, x2) - FIRST_KEY_X) / KEY_SPACING + 0.5) + 1
        local last = math.floor((math.max(x1, x2) - FIRST_KEY_X) / KEY_SPACING + 0.5) + 1
        for position = first, last do
            current.moves[position] = current.moves[position] or {}
            table.insert(current.moves[position], {x1, y1, x2, y2})
        end
    end

    for line in io.lines(path) do
        lineNumber = lineNumber + 1
        local comment = line:match("^%(([^()]*)%)")
        if comment then
            -- "(L TOP FACE FINISH)" starts an operation; "(T19 D=0.228 ...)" describes a tool
            shoulder = shoulder or tonumber(comment:match("SHOULDER=([%d.]+)"))
            lipFillet = lipFillet or tonumber(comment:match("LIP=([%d.]+)"))
            local name = comment:match("^[LU] (.+)")
            if name then
                current = {name = titleCase(name), firstLine = lineNumber, moves = {}}
                table.insert(operations, current)
            end
        elseif current and not line:find("G53") then
            current.tool = current.tool or tonumber(line:match("T(%d+) M6"))
            for code in line:gmatch("G(%d+)") do
                if tonumber(code) <= 3 then motion = tonumber(code) end
            end
            local newX = tonumber(line:match("X(%-?[%d.]+)")) or x
            local newY = tonumber(line:match("Y(%-?[%d.]+)")) or y
            local i, j = line:match("I(%-?[%d.]+)"), line:match("J(%-?[%d.]+)")
            if motion == 1 and (newX ~= x or newY ~= y) then
                addMove(x, y, newX, newY)
            elseif motion >= 2 and i and j then
                local cx, cy = x + tonumber(i), y + tonumber(j)
                local radius = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2)
                local from, to = math.atan(y - cy, x - cx), math.atan(newY - cy, newX - cx)
                if motion == 2 and to >= from then to = to - 2 * math.pi end
                if motion == 3 and to <= from then to = to + 2 * math.pi end
                local pieces = math.ceil(math.abs(to - from) / math.rad(20))
                local px, py = x, y
                for piece = 1, pieces do
                    local a = from + (to - from) * piece / pieces
                    local qx, qy = cx + radius * math.cos(a), cy + radius * math.sin(a)
                    addMove(px, py, qx, qy)
                    px, py = qx, qy
                end
            end
            x, y = newX, newY
        end
    end
    return {operations = operations, lineCount = lineNumber, shoulder = shoulder, lipFillet = lipFillet}
end

local function distanceToOutline(x, y, outline)
    local best = math.huge
    for i = 1, #outline - 1 do
        local ax, ay, bx, by = outline[i][1], outline[i][2], outline[i + 1][1], outline[i + 1][2]
        local dx, dy = bx - ax, by - ay
        local along = ((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy)
        along = math.max(0, math.min(1, along))
        best = math.min(best, (ax + along * dx - x) ^ 2 + (ay + along * dy - y) ^ 2)
    end
    return math.sqrt(best)
end

-- How far the top finish pass strays from where this key's outline says it should run
local function toolpathError(key, toolpath)
    local worst = nil
    for _, operation in ipairs(toolpath.operations) do
        if operation.tool == CHECK_TOOL then
            for _, move in ipairs(operation.moves[key.position] or {}) do
                local x, y = move[3], move[4]
                if math.abs(x - key.size.x) < key.size.width / 2 + 0.17 and y < 4.7 then
                    local off = math.abs(distanceToOutline(x, y, key.outline) - CHECK_TOOL_RADIUS)
                    worst = math.max(worst or 0, off)
                end
            end
        end
    end
    return worst
end


-- ---------- One half of a piano ----------

local toolpathCache = {}    -- .tap files are about 1 MB, so each is read once per version

local function cachedToolpath(path, time)
    local cached = toolpathCache[path]
    if not cached or cached.time ~= time then
        cached = {time = time, toolpath = readToolpath(path)}
        toolpathCache[path] = cached
    end
    return cached.toolpath
end

local function readProbedPoints(path)
    local points = {}
    for line in io.lines(path) do
        local key, direction, x, y = line:match("^[%d.]+,(%d+),(%d),([^,]+),([^,]+)")
        if key then
            key, direction = tonumber(key), tonumber(direction)
            points[key] = points[key] or {{}, {}, {}, {}, {}}
            table.insert(points[key][direction], {x = tonumber(x), y = tonumber(y)})
        end
    end
    return points
end

-- State of the toolpath file: none, old or ready
local function toolpathState(half)
    if not half.tapTime then return "none" end
    if half.probedTime and half.tapTime < half.probedTime then return "old" end
    return "ready"
end

-- Files made by Fusion don't say which shoulder length and corner they used; Fusion's log does
local function readFusionLog(folder, name)
    local log = readFile(LOGS .. folder .. "\\DEBUG_" .. folder .. ".txt") or ""
    return tonumber(lastMatch(log, "ShoulderLength = ([%d.]+) in")
            or lastMatch(log, "ShoulderLength" .. name .. " = ([%d.]+) in")),
        tonumber(lastMatch(log, "LipFillet = ([%d.]+) in"))
end

local function readHalf(piano, name)
    local folder = piano .. "_" .. name
    local base = LOGS .. folder .. "\\" .. folder
    local half = {name = name, folder = folder, keys = {}, problems = {}, badKeys = {}, probedCount = 0}

    local points = {}
    if wx.wxFileExists(base .. ".csv") then
        points = readProbedPoints(base .. ".csv")
    end

    -- Only the latest probing session in the report counts
    local report = readFile(base .. "_Report.txt") or ""
    local session = report:match(".*(===== ProbeKeys %a+ %- .*)$") or ""
    local probedStamp = session:match("%[([%d%-: ]+)%] ===== ProbeKeys %a+ Half Completed")
    half.probedTime = probedStamp and reportTime(probedStamp)
    half.fixture = session:match("Fixture ID: (%d+)")
    local shapedStamp = lastMatch(session, "%[([%d%-: ]+)%] ===== Final Shaping Started")
    half.shapedTime = shapedStamp and reportTime(shapedStamp)

    half.tapTime = fileTime(base .. ".tap")
    half.toolpathState = toolpathState(half)
    half.toolpath = half.tapTime and cachedToolpath(base .. ".tap", half.tapTime)

    -- Draw the keys with the shoulder length and corner the toolpath was made with.
    -- Without a toolpath, use this half's own measured shoulder.
    local usedShoulder, cornerRadius
    if half.toolpathState == "ready" then
        usedShoulder, cornerRadius = half.toolpath.shoulder, half.toolpath.lipFillet
        if not usedShoulder then usedShoulder, cornerRadius = readFusionLog(folder, name) end
    end
    half.shoulder = usedShoulder or ProbeScripts.ShoulderFromCSV(base .. ".csv")

    for position, number in ipairs(whiteKeys(name)) do
        local key = {number = number, position = position, points = points[number],
            x = FIRST_KEY_X + (position - 1) * KEY_SPACING}
        key.size = key.points and measureKey(number, key.points)
        if key.size then
            half.probedCount = half.probedCount + 1
            if half.shoulder then
                key.outline = keyOutline(key.size, half.shoulder, cornerRadius or DEFAULT_CORNER_RADIUS)
            end
        end
        if key.outline and usedShoulder and half.toolpath then
            key.error = toolpathError(key, half.toolpath)
            if key.error and key.error > CHECK_LIMIT then
                key.bad = true
                table.insert(half.badKeys, number)
            end
        end
        half.keys[position] = key
    end

    local validation = readFile(base .. "_ValidationReport.txt") or ""
    for problem in validation:gmatch("!!%s*([^\r\n]+)") do
        table.insert(half.problems, (problem:gsub("%s+", " ")))
    end
    return half
end


-- ---------- What to do next ----------

local function joinKeys(keys)
    if #keys == 1 then return "key " .. keys[1] end
    if #keys <= 4 then return "keys " .. table.concat(keys, ", ") end
    return "keys " .. table.concat(keys, ", ", 1, 3) .. " and " .. (#keys - 3) .. " more"
end

-- Both halves are probed before either toolpath is made, because they share one shoulder
-- length at middle C. Returns the step number, the half, and the instruction.
local function nextStep(halves)
    for _, name in ipairs({"Lower", "Upper"}) do
        if not halves[name].probedTime then
            if halves[name].probedCount > 0 then
                return 2, name, "Probe the " .. name .. " half again. It stopped early."
            end
            return 1, name, "Trim, then probe the " .. name .. " half."
        end
    end
    for _, name in ipairs({"Lower", "Upper"}) do
        if halves[name].toolpathState ~= "ready" and not halves[name].shapedTime then
            return 3, name, "Make the " .. name .. " toolpath."
        end
    end
    for _, name in ipairs({"Lower", "Upper"}) do
        if not halves[name].shapedTime then
            if #halves[name].badKeys > 0 then
                return 4, name, "Look at the red " .. name .. " keys before shaping."
            end
            return 4, name, "Glue the new keytops, then shape the " .. name .. " half."
        end
    end
    return nil, nil, "Both halves have been shaped. Press Trim to start the next piano."
end

-- Text, color and done flag for each step card of one half
local function stepStatus(half, lastTrim)
    local status = {}

    status[1] = {text = lastTrim and "Last trim on this machine: " .. lastTrim or "No trim recorded",
        color = COLOR.faint, done = half.probedCount > 0}

    if half.probedTime then
        status[2] = {text = "Probed " .. shortDate(half.probedTime), color = COLOR.green, done = true}
    elseif half.probedCount > 0 then
        status[2] = {text = string.format("Not finished: %d of %d keys", half.probedCount, KEYS_PER_HALF),
            color = COLOR.amber}
    else
        status[2] = {text = "Not probed yet", color = COLOR.faint}
    end

    local state = half.toolpathState
    if state == "old" then
        status[3] = {text = "Older than the last probing. Make it again", color = COLOR.red}
    elseif state == "ready" and #half.badKeys > 0 then
        status[3] = {text = "Doesn't match " .. joinKeys(half.badKeys), color = COLOR.red, done = true}
    elseif state == "ready" then
        status[3] = {text = "Made " .. shortDate(half.tapTime), color = COLOR.green, done = true}
    else
        status[3] = {text = "Not made yet", color = COLOR.faint}
    end

    if half.shapedTime then
        status[4] = {text = "Last started " .. shortDate(half.shapedTime), color = COLOR.green, done = true}
    else
        status[4] = {text = "Glue the new keytops on first", color = COLOR.faint}
    end
    return status
end


-- ---------- Making the toolpath ----------

local function say(parent, message, icon)
    wx.wxMessageBox(message, "Make toolpath", wx.wxOK + icon, parent)
end

-- Both halves share one shoulder length, taken near middle C, so they meet there.
-- Returns the length and a note for the operator.
local function sharedShoulder(half)
    local otherName = half.name == "Lower" and "Upper" or "Lower"
    local mine = ProbeScripts.ReadShoulderInfo(half.folder)
    local other = ProbeScripts.ReadShoulderInfo((half.folder:gsub("%a+$", otherName)))
    if not other or not other.junction then
        return mine.junction, "The " .. otherName .. " half isn't probed yet, so this uses the " ..
            half.name .. " half's own shoulder. Probe both halves first if you can."
    end
    local note = "Shared with the " .. otherName .. " half."
    if other.shaped then
        note = "CAREFUL: the " .. otherName .. " half is already cut. If it was cut with a different " ..
            "shoulder, the two halves won't line up at middle C."
    end
    return (mine.junction + other.junction) / 2, note
end

-- Asks for the finish, then writes the half's shaping file. Nothing moves.
local function makeToolpath(parent, half)
    local missing = {}
    for _, key in ipairs(half.keys) do
        if not key.size then table.insert(missing, key.number) end
    end
    if #missing > 0 then
        say(parent, "Probe the " .. half.name .. " half first. There is no complete probe data for " ..
            joinKeys(missing) .. ".", wx.wxICON_WARNING)
        return
    end

    local base = LOGS .. half.folder .. "\\" .. half.folder
    local shoulder, shoulderNote = sharedShoulder(half)
    local job = {half = half.name, keys = half.keys, shoulderLength = shoulder,
        keyHeight = ProbeScripts.KeyHeightFromCSV(base .. ".csv")}

    local problems = KeyToolpaths.problems(job)
    if #problems > 0 then
        say(parent, "These measurements can't be right, so no toolpath was made:\n\n" ..
            table.concat(problems, "\n") .. "\n\nProbe the " .. half.name .. " half again.", wx.wxICON_ERROR)
        return
    end

    local choices = {}
    for i, finish in ipairs(FINISHES) do
        choices[i] = string.format("%s:  edge chamfer %.4f\",  front corners %.3f\"",
            finish.name, finish.edgeChamfer, finish.lipFillet)
    end
    local warning = half.shapedTime and "CAREFUL: this half has already been shaped once.\n\n" or ""
    local dialog = wx.wxSingleChoiceDialog(parent, string.format(
        "%s%s\n\nKey height %.4f\"    Shoulder %.4f\"\n%s\n\nChoose the finish:",
        warning, half.folder, job.keyHeight, shoulder, shoulderNote), "Make toolpath", choices)
    dialog:SetSelection(USUAL_FINISH - 1)
    local answer, chosen = dialog:ShowModal(), dialog:GetSelection()
    dialog:Destroy()
    if answer ~= wx.wxID_OK then return end

    job.edgeChamfer = FINISHES[chosen + 1].edgeChamfer
    job.lipFillet = FINISHES[chosen + 1].lipFillet
    local gcode = KeyToolpaths.build(job)
    local file = assert(io.open(base .. ".tap", "w"))
    file:write(gcode)
    file:close()
    mc.mcCntlSetLastError(inst, string.format("Toolpath made for %s: %s, shoulder %.4f",
        half.folder, FINISHES[chosen + 1].name, shoulder))
end


-- ---------- Machine readiness ----------

local function signalOn(signal)
    return mc.mcSignalGetState((mc.mcSignalGetHandle(inst, signal))) == 1
end

local function toggleSignal(signal)
    local handle = mc.mcSignalGetHandle(inst, signal)
    mc.mcSignalSetState(handle, 1 - mc.mcSignalGetState(handle))
end

local function allHomed()
    for axis = 0, 2 do
        if mc.mcAxisIsHomed(inst, axis) ~= 1 then return false end
    end
    return true
end

-- What the key macros check before they start. Tapping one turns it on or off.
local READY = {
    {label = "Homed", isOn = allHomed},
    {label = "Probe in spindle",
        isOn = function() return mc.mcToolGetCurrent(inst) == 1 end,
        tap = function(on) mc.mcCntlMdiExecute(inst, on and "M6 T0" or "M6 T1") end},
    {label = "Front vacuum",
        isOn = function() return signalOn(mc.OSIG_OUTPUT6) end,
        tap = function() toggleSignal(mc.OSIG_OUTPUT6) end},
    {label = "Dust auto",
        isOn = function() return signalOn(mc.OSIG_OUTPUT50) end,
        tap = function() toggleSignal(mc.OSIG_OUTPUT50) end},
    {label = "Boot auto",
        isOn = function() return signalOn(mc.OSIG_OUTPUT52) end,
        tap = function() toggleSignal(mc.OSIG_OUTPUT52) end},
}

local function lastTrimTime()
    local log = readFile(LOGS .. "FixtureOriginLog.csv") or ""
    local stamp = lastMatch(log, "([%d%-]+ [%d:]+),InitialKeytopTrim")
    return stamp and shortDate(reportTime(stamp))
end


-- ---------- The page ----------

function KeyCutting.Panel(parent)
    -- Laid out for the 1006 x 462 page of the 1024 x 768 screen, then scaled to fit
    local DESIGN_W, DESIGN_H = 1006, 462
    local OVERVIEW = {x = 326, y = 68, w = 676, h = 118}
    local DETAIL = {x = 326, y = 190, w = 500, h = 268}
    local INFO = {x = 832, y = 190, w = 170, h = 268}

    local pianos, piano, halves, halfName = {}, NEW_PIANO, nil, "Lower"
    local ready, running = {}, nil
    local selected = 1                      -- key position 1-26
    local view = {x = 0, y = 0, scale = 1}  -- center of the close-up, pixels per inch
    local layers = {probe = true, outline = true, [13] = true, [19] = true}
    local buttons = {}                      -- tap areas of the last painted page
    local drag = nil
    local lastFileCheck, seenActivity, seenFiles = 0, 0, nil
    local lastTrim = nil
    local sx, sy = 1, 1

    local fonts = {}
    local function font(size, bold)
        local pixels = math.max(6, math.floor(size * math.min(sx, sy) + 0.5))
        local id = pixels .. (bold and "b" or "")
        if not fonts[id] then
            fonts[id] = wx.wxFont(wx.wxSize(0, pixels), wx.wxFONTFAMILY_SWISS, wx.wxFONTSTYLE_NORMAL,
                bold and wx.wxFONTWEIGHT_BOLD or wx.wxFONTWEIGHT_NORMAL, false, "Arial")
        end
        return fonts[id]
    end

    local pens, brushes = {}, {}
    local function pen(color, width)
        local id = color .. (width or 1)
        pens[id] = pens[id] or wx.wxPen(wx.wxColour(color), width or 1, wx.wxSOLID)
        return pens[id]
    end
    local function brush(color)
        brushes[color] = brushes[color] or wx.wxBrush(wx.wxColour(color), wx.wxSOLID)
        return brushes[color]
    end

    local page = wx.wxPanel(parent, wx.wxID_ANY)
    local sizer = wx.wxBoxSizer(wx.wxVERTICAL)
    sizer:Add(page, 1, wx.wxEXPAND)
    parent:SetSizer(sizer)
    local picker = wx.wxChoice(page, wx.wxID_ANY)

    -- The page is drawn into a picture and only redrawn when something changed
    local picture, pictureIsOld = nil, true
    local function redraw()
        pictureIsOld = true
        page:Refresh(false)
    end

    -- ----- Drawing helpers (design coordinates) -----

    local function px(v) return math.floor(v * sx + 0.5) end
    local function py(v) return math.floor(v * sy + 0.5) end

    local function box(dc, x, y, w, h, fill, border)
        dc:SetPen(pen(border or fill))
        dc:SetBrush(brush(fill))
        dc:DrawRectangle(px(x), py(y), px(x + w) - px(x), py(y + h) - py(y))
    end

    local function text(dc, value, x, y, size, color, bold, maxWidth)
        dc:SetFont(font(size, bold))
        dc:SetTextForeground(wx.wxColour(color))
        if maxWidth and dc:GetTextExtent(value) > px(maxWidth) then
            while #value > 1 and dc:GetTextExtent(value .. "...") > px(maxWidth) do
                value = value:sub(1, -2)
            end
            value = value .. "..."
        end
        dc:DrawText(value, px(x), py(y))
    end

    local function centered(dc, value, x, y, w, h, size, color, bold)
        dc:SetFont(font(size, bold))
        dc:SetTextForeground(wx.wxColour(color))
        local textW, textH = dc:GetTextExtent(value)
        dc:DrawText(value, px(x + w / 2) - math.floor(textW / 2), py(y + h / 2) - math.floor(textH / 2))
    end

    local function wrapped(dc, value, x, y, w, size, color)
        dc:SetFont(font(size))
        local line = ""
        for word in value:gmatch("%S+") do
            local longer = line == "" and word or line .. " " .. word
            if line ~= "" and dc:GetTextExtent(longer) > px(w) then
                text(dc, line, x, y, size, color)
                y, line = y + size + 2, word
            else
                line = longer
            end
        end
        text(dc, line, x, y, size, color)
        return y + size + 2
    end

    local function tapArea(x, y, w, h, action)
        table.insert(buttons, {x = x, y = y, w = w, h = h, action = action})
    end

    -- ----- Choosing what to show -----

    local function zoom(factor)
        local wholeHalf = DETAIL.w * sx / (KEYS_PER_HALF * KEY_SPACING)
        view.scale = math.max(wholeHalf, math.min(3000, view.scale * factor))
    end

    local function showKey(position)
        selected = position
        local key = halves[halfName].keys[position]
        view.x, view.y = key.x, (FRONT_Y + TAIL_Y) / 2
        view.scale = DETAIL.h * sy / (TAIL_Y - FRONT_Y + 0.7)
    end

    local function showHalf(name)
        halfName = name
        local bad = halves[name].badKeys[1]
        local position = 1
        for i, key in ipairs(halves[name].keys) do
            if key.number == bad then position = i end
        end
        showKey(position)
    end

    local function loadPiano()
        halves = {Lower = readHalf(piano, "Lower"), Upper = readHalf(piano, "Upper")}
        lastTrim = lastTrimTime()
    end

    -- Everything that changes when either half is probed, generated or shaped
    local function fileStamp()
        local stamp = {}
        for _, name in ipairs({"Lower", "Upper"}) do
            local folder = piano .. "_" .. name
            local base = LOGS .. folder .. "\\" .. folder
            for _, path in ipairs({base .. ".csv", base .. "_Report.txt", base .. ".tap"}) do
                table.insert(stamp, tostring(fileTime(path)))
            end
        end
        return table.concat(stamp, " ")
    end

    local function choosePiano(name, half)
        piano = name
        picker:SetStringSelection(name)
        seenFiles = fileStamp()
        loadPiano()
        showHalf(half)
    end

    -- Rereads whatever changed on disk. Returns true if the page needs redrawing.
    local function checkFiles()
        pianos = listPianos()
        if #pianos + 1 ~= picker:GetCount() then
            picker:Clear()
            picker:Append(NEW_PIANO)
            for _, item in ipairs(pianos) do picker:Append(item.name) end
            picker:SetStringSelection(piano)
        end
        local newest = pianos[1]
        if newest and newest.newest > seenActivity then
            -- Follow the machine: show the half that was just probed, generated or shaped
            seenActivity = newest.newest
            if piano ~= newest.name or halfName ~= newest.newestHalf then
                choosePiano(newest.name, newest.newestHalf)
                return true
            end
        end
        if fileStamp() ~= seenFiles then
            seenFiles = fileStamp()
            loadPiano()
            return true
        end
        return false
    end

    -- ----- Machine state -----

    -- While shaping, the queued file has the same line numbers as this half's .tap
    local function runningText(state)
        if state >= 100 and state < 200 then
            local file = mc.mcCntlGetGcodeFileName(inst):match("[^\\]+$") or ""
            local toolpath = halves[halfName].toolpath
            if file == QUEUED_FILE and toolpath then
                local line = mc.mcCntlGetGcodeLineNbr(inst)
                local name = "Starting"
                for _, operation in ipairs(toolpath.operations) do
                    if line >= operation.firstLine then
                        name = string.format("%s (T%d)", operation.name, operation.tool)
                    end
                end
                if line > toolpath.lineCount then return "Shaping: blow-off and park" end
                return string.format("Shaping: %s, %d%% through the file", name, math.min(100, 100 * line // toolpath.lineCount))
            end
            return "Running " .. file
        end
        local half = halves[halfName]
        if half.probedCount > 0 and not half.probedTime then
            return string.format("Probing the %s half: %d of %d keys done", halfName, half.probedCount, KEYS_PER_HALF)
        end
        return "Machine is busy. Follow any message on screen."
    end

    -- Returns true if the page needs redrawing
    local function checkMachine()
        local state = mc.mcCntlGetState(inst)
        local text = state ~= 0 and runningText(state) or nil
        local changed = text ~= running
        running = text
        for i, item in ipairs(READY) do
            local on = item.isOn()
            changed = changed or on ~= ready[i]
            ready[i] = on
        end
        return changed
    end

    -- ----- Painting -----

    local function drawHeader(dc)
        for i, name in ipairs({"Lower", "Upper"}) do
            local x = 326 + (i - 1) * 122
            local chosen = halfName == name
            box(dc, x, 4, 118, 26, chosen and COLOR.blue or COLOR.card, chosen and COLOR.blue or COLOR.border)
            centered(dc, name == "Lower" and "Lower  1-44" or "Upper  45-88", x, 4, 118, 26, 13,
                chosen and "#FFFFFF" or COLOR.text, true)
            tapArea(x, 4, 118, 26, function() showHalf(name) end)
        end

        local half = halves[halfName]
        local summary = string.format("%d of %d keys probed", half.probedCount, KEYS_PER_HALF)
        if half.fixture then summary = summary .. "   Fixture " .. half.fixture end
        if half.shoulder then summary = summary .. string.format("   Shoulder %.4f\"", half.shoulder) end
        text(dc, summary, 578, 9, 12, COLOR.text, false, 420)
    end

    local function drawLayers(dc)
        local x = 326
        local function chip(id, title, label, color)
            local on = layers[id]
            box(dc, x, 34, 65, 30, on and COLOR.card or COLOR.page, on and color or COLOR.border)
            box(dc, x + 5, 39, 7, 7, on and color or COLOR.gray)
            text(dc, title, x + 16, 36, 10, on and COLOR.text or COLOR.faint, true)
            text(dc, label, x + 5, 49, 10, on and COLOR.text or COLOR.faint, false, 59)
            tapArea(x, 34, 65, 30, function() layers[id] = not layers[id] end)
            x = x + 68
        end
        chip("probe", "Probe", "Points", COLOR.probe)
        chip("outline", "Keytop", "Outline", COLOR.outline)
        local toolpath = halves[halfName].toolpath
        for _, operation in ipairs(toolpath and toolpath.operations or {}) do
            chip(operation.tool, "T" .. operation.tool, TOOL_LABEL[operation.tool] or operation.name,
                TOOL_COLOR[operation.tool] or COLOR.gray)
        end
    end

    local function keyColor(key)
        if key.bad then return COLOR.keyBad end
        if key.error then return COLOR.keyGood end
        return key.size and COLOR.keyProbed or COLOR.keyWaiting
    end

    -- Draws one key with toX/toY turning inches into pixels
    local function drawKeyShape(dc, key, toX, toY)
        dc:SetPen(pen(COLOR.border))
        dc:SetBrush(brush(keyColor(key)))
        if key.outline then
            local shape = {}
            for i, p in ipairs(key.outline) do shape[i] = {toX(p[1]), toY(p[2])} end
            dc:DrawPolygon(shape)
        else
            local left, top = toX(key.x - 0.44), toY(TAIL_Y)
            dc:DrawRectangle(left, top, toX(key.x + 0.44) - left, toY(FRONT_Y) - top)
        end
    end

    -- Inches to pixels in the row of all 26 keys
    local perKey = (OVERVIEW.w - 8) / KEYS_PER_HALF
    local function overviewX(x)
        return px(OVERVIEW.x + 4 + perKey / 2 + (x - FIRST_KEY_X) * perKey / KEY_SPACING)
    end
    local function overviewY(y)
        return py(OVERVIEW.y + 6 + (TAIL_Y - y) * 84 / (TAIL_Y - FRONT_Y))
    end

    -- Inches to pixels in the close-up
    local function detailX(x)
        return math.floor(px(DETAIL.x + DETAIL.w / 2) + (x - view.x) * view.scale + 0.5)
    end
    local function detailY(y)
        return math.floor(py(DETAIL.y + DETAIL.h / 2) - (y - view.y) * view.scale + 0.5)
    end

    local function clipTo(dc, area)
        dc:SetClippingRegion(px(area.x) + 1, py(area.y) + 1, px(area.w) - 2, py(area.h) - 2)
    end

    -- Red cross where the tool is now, while the machine is busy in G55
    local function drawToolPosition(dc)
        if not running or mc.mcCntlGetPoundVar(inst, mc.SV_MOD_GROUP_14) ~= 55 then return end
        local machineX, machineY = mc.mcAxisGetPos(inst, 0), mc.mcAxisGetPos(inst, 1)
        dc:SetPen(pen(COLOR.red, 2))
        for _, place in ipairs({
            {OVERVIEW, overviewX(machineX), overviewY(machineY)},
            {DETAIL, detailX(machineX), detailY(machineY)},
        }) do
            local area, x, y = place[1], place[2], place[3]
            clipTo(dc, area)
            dc:DrawLine(x - 8, y, x + 8, y)
            dc:DrawLine(x, y - 8, x, y + 8)
            dc:DestroyClippingRegion()
        end
    end

    local function drawOverview(dc)
        local area, half = OVERVIEW, halves[halfName]
        box(dc, area.x, area.y, area.w, area.h, COLOR.card, COLOR.border)

        for position, key in ipairs(half.keys) do
            local x = area.x + 4 + (position - 1) * perKey
            if position == selected then
                box(dc, x, area.y + 2, perKey, area.h - 4, "#DCE8FA", COLOR.blue)
            end
            drawKeyShape(dc, key, overviewX, overviewY)
            centered(dc, tostring(key.number), x, area.y + 96, perKey, 16, 11,
                key.bad and COLOR.red or COLOR.text, key.bad or position == selected)
            tapArea(x, area.y, perKey, area.h, function() showKey(position) end)
        end
    end

    local function drawDetail(dc)
        local area, half = DETAIL, halves[halfName]
        box(dc, area.x, area.y, area.w, area.h, COLOR.card, COLOR.border)
        clipTo(dc, area)

        local toX, toY = detailX, detailY
        local reach = area.w * sx / 2 / view.scale + KEY_SPACING / 2
        local visible = {}
        for _, key in ipairs(half.keys) do
            if math.abs(key.x - view.x) < reach then table.insert(visible, key) end
        end

        for _, key in ipairs(visible) do drawKeyShape(dc, key, toX, toY) end
        for _, operation in ipairs(half.toolpath and half.toolpath.operations or {}) do
            if layers[operation.tool] then
                dc:SetPen(pen(TOOL_COLOR[operation.tool] or COLOR.gray))
                for _, key in ipairs(visible) do
                    for _, move in ipairs(operation.moves[key.position] or {}) do
                        dc:DrawLine(toX(move[1]), toY(move[2]), toX(move[3]), toY(move[4]))
                    end
                end
            end
        end
        for _, key in ipairs(visible) do
            if layers.outline and key.outline then
                dc:SetPen(pen(COLOR.outline, 2))
                for i = 1, #key.outline - 1 do
                    local a, b = key.outline[i], key.outline[i + 1]
                    dc:DrawLine(toX(a[1]), toY(a[2]), toX(b[1]), toY(b[2]))
                end
            end
            if layers.probe and key.points then
                dc:SetPen(pen(COLOR.probe))
                dc:SetBrush(brush(COLOR.probe))
                for direction = 1, 5 do
                    for _, p in ipairs(key.points[direction]) do
                        dc:DrawCircle(toX(p.x), toY(p.y), px(2.5))
                    end
                end
            end
            centered(dc, tostring(key.number), toX(key.x) / sx - 20, toY(3.2) / sy - 8, 40, 16, 15,
                key.bad and COLOR.red or COLOR.text, true)
        end
        dc:DestroyClippingRegion()

        local function zoomButton(label, x, action)
            box(dc, x, area.y + 5, 28, 24, COLOR.page, COLOR.border)
            centered(dc, label, x, area.y + 5, 28, 24, 13, COLOR.text, true)
            tapArea(x, area.y + 5, 28, 24, action)
        end
        zoomButton("+", area.x + 5, function() zoom(1.5) end)
        zoomButton("-", area.x + 36, function() zoom(1 / 1.5) end)
        zoomButton("Fit", area.x + 67, function() showKey(selected) end)
    end

    local function drawInfo(dc)
        local area, half = INFO, halves[halfName]
        local key = half.keys[selected]
        box(dc, area.x, area.y, area.w, area.h, COLOR.card, COLOR.border)
        local x, y = area.x + 8, area.y + 6
        text(dc, string.format("Key %d  (%s)", key.number, noteName(key.number)), x, y, 15, COLOR.text, true)
        y = y + 22

        if key.size then
            local rows = {
                {"Width", string.format("%.4f\"", key.size.width)},
                {"Angle", string.format("%.2f\194\176", key.size.angle)},
                {"Left step", string.format("%.4f\"", key.size.leftStep)},
                {"Right step", string.format("%.4f\"", key.size.rightStep)},
            }
            for _, row in ipairs(rows) do
                text(dc, row[1], x, y, 12, COLOR.faint)
                text(dc, row[2], x + 78, y, 12, COLOR.text)
                y = y + 15
            end
        end
        y = y + 4
        if key.bad then
            y = wrapped(dc, string.format("Toolpath is up to %.3f\" away from the probed key. " ..
                "Check it before shaping.", key.error), x, y, area.w - 16, 12, COLOR.red)
        elseif key.error then
            y = wrapped(dc, string.format("Toolpath matches the probed key within %.4f\".", key.error),
                x, y, area.w - 16, 12, COLOR.green)
        elseif not key.points then
            y = wrapped(dc, "Not probed yet.", x, y, area.w - 16, 12, COLOR.faint)
        elseif half.toolpathState == "ready" then
            y = wrapped(dc, "This toolpath can't be checked: it doesn't say which shoulder length it used.",
                x, y, area.w - 16, 12, COLOR.faint)
        else
            y = wrapped(dc, "No current toolpath to compare.", x, y, area.w - 16, 12, COLOR.faint)
        end

        if #half.problems > 0 then
            y = y + 6
            text(dc, "Probe check warnings", x, y, 12, COLOR.amber, true)
            y = y + 16
            for i = 1, math.min(2, #half.problems) do
                y = wrapped(dc, half.problems[i], x, y, area.w - 16, 11, COLOR.text) + 2
            end
            if #half.problems > 2 then
                text(dc, (#half.problems - 2) .. " more in the report", x, y, 11, COLOR.faint)
            end
        end
    end

    local function drawSteps(dc)
        local number, stepHalf, instruction = nextStep(halves)
        local bannerColor = running and COLOR.amber or COLOR.blue
        box(dc, 4, 36, 314, 50, bannerColor)
        text(dc, running and "NOW" or "NEXT", 12, 40, 11, "#FFFFFF", true)
        wrapped(dc, running or instruction, 12, 54, 298, 13, "#FFFFFF")
        if not running and stepHalf and stepHalf ~= halfName then
            tapArea(4, 36, 314, 50, function() showHalf(stepHalf) end)
        end

        local status = stepStatus(halves[halfName], lastTrim)
        for i, step in ipairs(STEPS) do
            local y = 92 + (i - 1) * 66
            local isNext = i == number and halfName == stepHalf and not running
            box(dc, 4, y, 314, 61, COLOR.card, isNext and COLOR.blue or COLOR.border)
            dc:SetPen(pen(status[i].done and COLOR.green or isNext and COLOR.blue or COLOR.gray))
            dc:SetBrush(brush(status[i].done and COLOR.green or isNext and COLOR.blue or COLOR.gray))
            dc:DrawCircle(px(24), py(y + 30), px(13))
            centered(dc, tostring(i), 11, y + 17, 26, 26, 14, "#FFFFFF", true)
            text(dc, step.title, 46, y + 12, 15, COLOR.text, true)
            text(dc, status[i].text, 46, y + 34, 11, status[i].color, false, 188)

            local fill = running and COLOR.page or isNext and COLOR.blue or "#DDE3E9"
            box(dc, 240, y + 9, 70, 43, fill, running and COLOR.border or COLOR.blue)
            centered(dc, step.button, 240, y + 9, 70, 43, 14,
                running and COLOR.gray or isNext and "#FFFFFF" or COLOR.text, true)
            tapArea(240, y + 9, 70, 43, function()
                if running then return end
                if step.macro then
                    mc.mcCntlMdiExecute(inst, step.macro)
                else
                    makeToolpath(page, halves[halfName])
                end
            end)
        end
    end

    local function drawReady(dc)
        for i, item in ipairs(READY) do
            local x = 4 + (i - 1) % 3 * 106
            local y = 360 + math.floor((i - 1) / 3) * 33
            box(dc, x, y, 102, 29, COLOR.card, ready[i] and COLOR.green or COLOR.red)
            box(dc, x + 6, y + 10, 9, 9, ready[i] and COLOR.green or COLOR.red)
            text(dc, item.label, x + 20, y + 8, 11, COLOR.text, false, 80)
            if item.tap then
                tapArea(x, y, 102, 29, function()
                    if not running then item.tap(ready[i]) end
                end)
            end
        end
        box(dc, 4, 428, 314, 28, COLOR.card, COLOR.border)
        centered(dc, "Probe the fixture and set G55", 4, 428, 314, 28, 12, running and COLOR.gray or COLOR.text)
        tapArea(4, 428, 314, 28, function()
            if not running then mc.mcCntlMdiExecute(inst, "M218") end
        end)
    end

    local function paintPage(dc)
        buttons = {}
        dc:SetBackground(brush(COLOR.page))
        dc:Clear()
        drawHeader(dc)
        drawLayers(dc)
        drawSteps(dc)
        drawReady(dc)
        drawOverview(dc)
        drawDetail(dc)
        drawInfo(dc)
    end

    -- ----- Events -----

    local function layout()
        local size = page:GetClientSize()
        sx, sy = size:GetWidth() / DESIGN_W, size:GetHeight() / DESIGN_H
        picker:SetSize(px(4), py(5), px(314), py(26))
        picker:SetFont(font(14))
        showKey(selected)
    end

    page:Connect(wx.wxEVT_ERASE_BACKGROUND, function() end)   -- the whole page is repainted: no flicker

    page:Connect(wx.wxEVT_PAINT, function()
        local size = page:GetClientSize()
        local w, h = math.max(1, size:GetWidth()), math.max(1, size:GetHeight())
        if not picture or picture:GetWidth() ~= w or picture:GetHeight() ~= h then
            picture = wx.wxBitmap(w, h)
            pictureIsOld = true
        end
        local memory = wx.wxMemoryDC()
        memory:SelectObject(picture)
        if pictureIsOld then
            paintPage(memory)
            pictureIsOld = false
        end
        local dc = wx.wxPaintDC(page)
        dc:Blit(0, 0, w, h, memory, 0, 0)
        drawToolPosition(dc)
        dc:delete()
        memory:SelectObject(wx.wxNullBitmap)
        memory:delete()
    end)

    page:Connect(wx.wxEVT_SIZE, function(event)
        layout()
        redraw()
        event:Skip()
    end)

    page:Connect(wx.wxEVT_LEFT_DOWN, function(event)
        local x, y = event:GetX() / sx, event:GetY() / sy
        for i = #buttons, 1, -1 do      -- topmost first
            local b = buttons[i]
            if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then
                b.action()
                redraw()
                return
            end
        end
        if x >= DETAIL.x and x < DETAIL.x + DETAIL.w and y >= DETAIL.y then
            drag = {x = event:GetX(), y = event:GetY()}
        end
    end)

    page:Connect(wx.wxEVT_MOTION, function(event)
        if not drag then return end
        if not event:LeftIsDown() then
            drag = nil
            return
        end
        view.x = view.x - (event:GetX() - drag.x) / view.scale
        view.y = view.y + (event:GetY() - drag.y) / view.scale
        drag = {x = event:GetX(), y = event:GetY()}
        redraw()
    end)

    page:Connect(wx.wxEVT_MOUSEWHEEL, function(event)
        zoom(event:GetWheelRotation() > 0 and 1.25 or 0.8)
        redraw()
    end)

    page:Connect(picker:GetId(), wx.wxEVT_COMMAND_CHOICE_SELECTED, function()
        local chosen = pianos[picker:GetSelection()]    -- entry 0 is "New piano"
        choosePiano(chosen and chosen.name or NEW_PIANO, chosen and chosen.newestHalf or "Lower")
        redraw()
    end)

    local function refresh()
        local filesChanged = false
        if os.time() - lastFileCheck >= FILE_CHECK_SECONDS then
            lastFileCheck = os.time()
            filesChanged = checkFiles()
        end
        local machineChanged = checkMachine()
        if filesChanged or machineChanged then
            redraw()
        elseif running then
            page:Refresh(false)     -- only the tool position moves
        end
    end

    KeyCutting.timer = wx.wxTimer(page)
    page:Connect(wx.wxEVT_TIMER, refresh)

    choosePiano(NEW_PIANO, "Lower")
    layout()
    refresh()
    KeyCutting.timer:Start(REFRESH_MS)
end

return KeyCutting
