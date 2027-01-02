-- ===== KEY JOB =====
-- The probed data of one half of a piano, and its shaping toolpath.
--
-- KeyJob.makeToolpath works out the toolpath from the data as it is now and writes the
-- half's .tap file. The Key Cutting tab (KeyCutting.lua) does this as soon as the keys are
-- trimmed, and Final Keytop Shaping (M211) does it again right before it cuts, so an
-- outdated toolpath is never used. Before the trim it makes a preview, in a file of its own
-- that is only looked at and never cut.
--
-- Loaded with dofile by both. Needs ProbeScripts.mcs.

local KeyJob = {}

local ROOT = "C:\\Mach4Hobby\\Profiles\\BLP\\"
local LOGS = ROOT .. "Logs\\"

local KeyToolpaths = dofile(ROOT .. "Scripts\\KeyToolpaths.lua")

local inst = mc.mcGetInstance()

-- Pound variables set in the Keytop Settings window (ScreenLoad.lua)
local LOWEST_HEIGHT_VAR, HIGHEST_HEIGHT_VAR = 542, 543
local EDGE_CHAMFER_VAR, LIP_FILLET_VAR = 566, 567
local FRONT_TRIM_VAR = 568
local REMOVAL_DEPTH_VAR = 544

-- Every pound variable the toolpath depends on
local TOOLPATH_SETTINGS = {LOWEST_HEIGHT_VAR, HIGHEST_HEIGHT_VAR, EDGE_CHAMFER_VAR, LIP_FILLET_VAR,
    FRONT_TRIM_VAR, REMOVAL_DEPTH_VAR}
for _, setting in pairs(KeyToolpaths.SETTINGS) do table.insert(TOOLPATH_SETTINGS, setting.var) end

local PREVIEW = "_Preview"         -- added to a half's name for its preview file

local PART_FILE = ROOT .. "Temp\\PartShaping.tap"   -- the shaping file when only one key or some passes are cut

local BAND_SPLIT_Y = 1.0            -- side probes: front of the key below, tail above
local LIP_Y = -0.5                  -- side probes below this touch the rounded lip


-- ---------- Reading files ----------

local function readFile(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local content = file:read("*a")
    file:close()
    return content
end

local function lastMatch(text, pattern)
    local found = nil
    for value in text:gmatch(pattern) do found = value end
    return found
end

local function reportTime(stamp)
    local y, mo, d, h, mi, s = stamp:match("(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)")
    return os.time({year = y, month = mo, day = d, hour = h, min = mi, sec = s})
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

-- Size and position of one key from its probed points. The angle is the key's front; the tail
-- gets its own, because tails often aren't straight with their fronts.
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

    -- Outermost reading on the flat front of the key, and the readings on the tail.
    -- sign is -1 for the left wall and 1 for the right wall.
    local function wall(side, sign)
        local flat, anyFront, tail = nil, nil, {}
        for _, p in ipairs(side) do
            local x, y = rotate(p.x, p.y, angle, cx, cy)
            if p.y > BAND_SPLIT_Y then
                table.insert(tail, {x = x, y = p.y})
            else
                if not anyFront or x * sign > anyFront * sign then anyFront = x end
                if y >= LIP_Y and (not flat or x * sign > flat * sign) then flat = x end
            end
        end
        return flat or anyFront, tail
    end
    local leftFront, leftTail = wall(left, -1)
    local rightFront, rightTail = wall(right, 1)
    if not (leftFront and rightFront and #leftTail > 0 and #rightTail > 0) then return nil end

    -- The middle of a side's tail readings, as {y, inset}, and the sums that fit a line through it.
    -- Without a shoulder the line starts at the side of the front.
    local function tailSide(tail, frontX, sign, hasShoulder)
        local side = {y = KeyToolpaths.STEP_Y, inset = 0, product = 0, square = 0}
        if hasShoulder then
            local sumY, sumInset = 0, 0
            for _, p in ipairs(tail) do sumY, sumInset = sumY + p.y, sumInset + (frontX - p.x) * sign end
            side.y, side.inset = sumY / #tail, sumInset / #tail
        end
        for _, p in ipairs(tail) do
            side.product = side.product + (p.y - side.y) * ((frontX - p.x) * sign - side.inset)
            side.square = side.square + (p.y - side.y) ^ 2
        end
        return side
    end

    local frontYs = {}
    for _, p in ipairs(front) do
        local _, y = rotate(p.x, p.y, angle, cx, cy)
        table.insert(frontYs, y)
    end
    local frontY = ProbeScripts.Median(frontYs)
    local x1 = rotate(leftFront, frontY, -angle, cx, cy)
    local x2 = rotate(rightFront, frontY, -angle, cx, cy)

    local hasLeft, hasRight = shoulders(key)
    local left = tailSide(leftTail, leftFront, -1, hasLeft)
    local right = tailSide(rightTail, rightFront, 1, hasRight)
    local tailLean = (left.product - right.product) / (left.square + right.square)
    return {
        x = (x1 + x2) / 2,
        angle = -angle,
        width = rightFront - leftFront,
        leftStep = left.inset + tailLean * (KeyToolpaths.STEP_Y - left.y),
        rightStep = right.inset - tailLean * (KeyToolpaths.STEP_Y - right.y),
        tailLean = tailLean,
    }
end


-- ---------- Probed data ----------

local function readProbedPoints(path)
    local points = {}
    for line in io.lines(path) do
        local key, direction, x, y = line:match("^[%d.]+,(%d+),(%d),([^,]+),([^,]+)")
        if key then
            key, direction = tonumber(key), tonumber(direction)
            points[key] = points[key] or {{}, {}, {}, {}, {}, lines = ""}
            table.insert(points[key][direction], {x = tonumber(x), y = tonumber(y)})
            points[key].lines = points[key].lines .. line
        end
    end
    return points
end

local sizeCache = {}        -- finding a key's angle is slow, so it is done once per set of probed points

local function cachedSize(number, points)
    local id = number .. points.lines
    sizeCache[id] = sizeCache[id] or measureKey(number, points)
    return sizeCache[id]
end

-- The latest probing session in a half's report, and when each step last happened
local function readSession(folder)
    local base = LOGS .. folder .. "\\" .. folder
    local report = readFile(base .. "_Report.txt") or ""
    local session = {text = report:match(".*(===== ProbeKeys %a+ %- .*)$") or ""}
    local function timeOf(line)
        local stamp = lastMatch(session.text, "%[([%d%-: ]+)%] ===== " .. line)
        return stamp and reportTime(stamp)
    end
    session.probedTime = timeOf("ProbeKeys %a+ Half Completed")
    session.trimTime = timeOf("Initial Trim Started")
    session.shapedTime = timeOf("Final Shaping Started")
    session.probeAgain = session.text:find("Operator will fix the keys and probe again", 1, true) ~= nil
    session.frontTrimY = tonumber(lastMatch(session.text, "fronts cut to Y(%-[%d.]+)"))
    session.lockedFrontY = ProbeScripts.LockedFrontY(folder)
    return session
end

-- Position and size of every key of a half: {number, points, size}. A key that isn't
-- completely probed has no size.
local function readKeys(folder)
    local csv = LOGS .. folder .. "\\" .. folder .. ".csv"
    local points = wx.wxFileExists(csv) and readProbedPoints(csv) or {}
    local keys = {}
    for position, number in ipairs(whiteKeys(folder:match("%a+$"))) do
        keys[position] = {number = number, points = points[number],
            size = points[number] and cachedSize(number, points[number])}
    end
    return keys
end


-- ---------- Making the toolpath ----------

-- Where a half's fronts were trimmed, or will be when no front trim is recorded yet. Both halves
-- of a piano are trimmed to the same line, so the half that is trimmed first sets it.
local function frontTrimY(session)
    return session.frontTrimY or session.lockedFrontY or mc.mcCntlGetPoundVar(inst, FRONT_TRIM_VAR)
end

-- The shoulder length, front corner radius and front trim Y a half's .tap was made with. Files
-- made by Fusion don't say, but Fusion's log has the first two.
local function usedShoulder(folder, isPreview)
    local tap = readFile(LOGS .. folder .. "\\" .. folder .. (isPreview and PREVIEW or "") .. ".tap") or ""
    local shoulder, lipFillet = tap:match("SHOULDER=([%d.]+).- LIP=([%d.]+)")
    if shoulder then
        return tonumber(shoulder), tonumber(lipFillet),
            tonumber(tap:match("FRONT=(%-[%d.]+)")) or KeyToolpaths.FRONT_TRIM_Y
    end

    local log = readFile(LOGS .. folder .. "\\DEBUG_" .. folder .. ".txt") or ""
    return tonumber(lastMatch(log, "ShoulderLength = ([%d.]+) in")
            or lastMatch(log, "ShoulderLength" .. folder:match("%a+$") .. " = ([%d.]+) in")),
        tonumber(lastMatch(log, "LipFillet = ([%d.]+) in")), KeyToolpaths.FRONT_TRIM_Y
end

local function otherHalf(folder)
    local otherName = folder:match("%a+$") == "Lower" and "Upper" or "Lower"
    return (folder:gsub("%a+$", otherName)), otherName
end

-- A shoulder length starts at the trimmed front. In a half whose fronts aren't trimmed yet it
-- starts at the old front, so what the trim will take off comes off the length.
local function lengthAfterTrim(folder, session, length)
    if session.frontTrimY then return length end
    local fronts = {}
    for _, key in ipairs(readKeys(folder)) do
        for _, point in ipairs(key.points and key.points[3] or {}) do table.insert(fronts, point.y) end
    end
    return length - math.max(0, frontTrimY(session) - ProbeScripts.Median(fronts))
end

-- Both halves share one shoulder position, so they meet at middle C. Once a half has been cut,
-- its position stays. Before that it is the average of both halves near middle C.
-- Returns it as a length from this half's trimmed front.
local function sharedShoulder(folder)
    local mine = ProbeScripts.ReadShoulderInfo(folder)
    local otherFolder = otherHalf(folder)
    local other = ProbeScripts.ReadShoulderInfo(otherFolder)
    local mySession = readSession(folder)
    local frontY = frontTrimY(mySession)

    local length, _, usedFrontY
    if mine.shaped then length, _, usedFrontY = usedShoulder(folder) end
    if not length and other and other.shaped then length, _, usedFrontY = usedShoulder(otherFolder) end
    if length then return length + usedFrontY - frontY end

    local myLength = mine.junction and lengthAfterTrim(folder, mySession, mine.junction)
    if myLength and other and other.junction then
        local session = readSession(otherFolder)
        local otherLength = lengthAfterTrim(otherFolder, session, other.junction)
        return (myLength + otherLength + frontTrimY(session) - frontY) / 2
    end
    return myLength
end

-- What the operator has to confirm before this half is shaped, as a list of sentences
local function questions(folder)
    local session = readSession(folder)
    local otherFolder, otherName = otherHalf(folder)
    local list = {}
    if session.shapedTime then
        table.insert(list, "This half has already been shaped once.")
    end
    if not session.trimTime then
        table.insert(list, "No trim is recorded since these keys were probed. Continue only if they were " ..
            "already trimmed then. Otherwise the cut will be too high.")
    end
    if not ProbeScripts.ReadShoulderInfo(otherFolder) then
        table.insert(list, "The " .. otherName .. " half isn't probed yet, so the two halves may not line up " ..
            "at middle C.")
    end
    return list
end

-- Height of a half's keys. For a preview, the height the usual trim will leave.
local function keyHeight(folder, isPreview)
    local csv = LOGS .. folder .. "\\" .. folder .. ".csv"
    if not isPreview then return ProbeScripts.KeyHeightFromCSV(csv) end
    local topHeight = ProbeScripts.TopHeightForTrim(csv)
    return topHeight and topHeight - mc.mcCntlGetPoundVar(inst, REMOVAL_DEPTH_VAR)
end

-- Writes the half's shaping file from its data as it is now, or its preview file. Nothing moves.
-- With onlyKey, a key number, or onlyPasses (see KeyToolpaths.build), it writes PART_FILE instead,
-- which cuts just that.
-- Returns nil, or why the file could not be made.
local function makeToolpath(folder, isPreview, onlyKey, onlyPasses)
    local base = LOGS .. folder .. "\\" .. folder
    local keys = readKeys(folder)
    local missing = {}
    local hasOnlyKey = false
    for _, key in ipairs(keys) do
        if not key.size then table.insert(missing, key.number) end
        if key.number == onlyKey then hasOnlyKey = true end
    end
    if onlyKey and not hasOnlyKey then
        return string.format("Key %s is not a white key of the %s half.", onlyKey, folder:match("%a+$"))
    end
    if #missing > 0 then
        return "There is no complete probe data for key " .. table.concat(missing, ", ") .. "."
    end

    local settings = {}
    for name, setting in pairs(KeyToolpaths.SETTINGS) do
        settings[name] = mc.mcCntlGetPoundVar(inst, setting.var)
    end
    local job = {half = folder:match("%a+$"), keys = keys, shoulderLength = sharedShoulder(folder),
        keyHeight = keyHeight(folder, isPreview),
        lowestKeyHeight = mc.mcCntlGetPoundVar(inst, LOWEST_HEIGHT_VAR),
        highestKeyHeight = mc.mcCntlGetPoundVar(inst, HIGHEST_HEIGHT_VAR),
        edgeChamfer = mc.mcCntlGetPoundVar(inst, EDGE_CHAMFER_VAR),
        lipFillet = mc.mcCntlGetPoundVar(inst, LIP_FILLET_VAR),
        frontTrimY = frontTrimY(readSession(folder)), settings = settings, onlyKey = onlyKey,
        onlyPasses = onlyPasses}

    if not job.shoulderLength or not job.keyHeight then
        return "The probe data has no shoulder length or key height. Probe the " .. job.half .. " half again."
    end
    local problems = KeyToolpaths.problems(job)
    if #problems > 0 then
        return table.concat(problems, "\n") .. "\n\nIf a measurement is wrong, probe the " .. job.half ..
            " half again."
    end
    problems = KeyToolpaths.finishProblems(job)
    if #problems > 0 then
        return table.concat(problems, "\n") .. "\n\nChange it in Keytop Settings."
    end

    local built, gcode = pcall(KeyToolpaths.build, job)
    if not built then return gcode end
    local path = (onlyKey or onlyPasses) and PART_FILE or base .. (isPreview and PREVIEW or "") .. ".tap"
    local file = io.open(path, "w")
    if not file then return "The toolpath file could not be written:\n" .. path end
    file:write(gcode)
    file:close()
    return nil
end


KeyJob.readFile = readFile
KeyJob.reportTime = reportTime
KeyJob.noteName = noteName
KeyJob.readSession = readSession
KeyJob.readKeys = readKeys
KeyJob.usedShoulder = usedShoulder
KeyJob.frontTrimY = frontTrimY
KeyJob.keyHeight = keyHeight
KeyJob.PREVIEW = PREVIEW
KeyJob.PART_FILE = PART_FILE
KeyJob.tailInset = KeyToolpaths.tailInset
KeyJob.PASSES = KeyToolpaths.PASSES
KeyJob.TOOLPATH_SETTINGS = TOOLPATH_SETTINGS
KeyJob.FRONT_TRIM_Y = KeyToolpaths.FRONT_TRIM_Y
KeyJob.questions = questions
KeyJob.makeToolpath = makeToolpath

return KeyJob
