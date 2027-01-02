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

local BAND_SPLIT_Y = 0.6            -- side probes: front of the key below, tail above
local WEAR = 0.020                  -- a front reading this far inside the outermost one is on worn wood
local SMALLEST_SPREAD = 0.15        -- readings need about 0.5" between them to show an angle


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

-- Parallel straight lines through lists of readings, one for each list. Returns functions that give
-- each line's X at a Y, and the slope they share (X per inch of Y). usualSlope is for readings that
-- are too close together to show a slope.
local function parallelLines(lists, usualSlope)
    local middles, product, spread = {}, 0, 0
    for i, list in ipairs(lists) do
        local x, y = 0, 0
        for _, p in ipairs(list) do x, y = x + p.x / #list, y + p.y / #list end
        for _, p in ipairs(list) do
            product = product + (p.x - x) * (p.y - y)
            spread = spread + (p.y - y) ^ 2
        end
        middles[i] = {x = x, y = y}
    end
    local slope = spread >= SMALLEST_SPREAD and product / spread or usualSlope
    local lines = {}
    for i, middle in ipairs(middles) do
        lines[i] = function(y) return middle.x + slope * (y - middle.y) end
    end
    return lines, slope
end

local function splitSide(side)
    local front, tail = {}, {}
    for _, p in ipairs(side) do table.insert(p.y > BAND_SPLIT_Y and tail or front, p) end
    return front, tail
end

-- The front readings without those on worn wood, which are well inside the outermost one along the
-- tail's slope. sign is -1 for the left side and 1 for the right.
local function withoutWear(front, tailSlope, sign)
    local function out(p) return (p.x - tailSlope * p.y) * sign end
    local outermost = -math.huge
    for _, p in ipairs(front) do outermost = math.max(outermost, out(p)) end
    local good = {}
    for _, p in ipairs(front) do
        if out(p) >= outermost - WEAR then table.insert(good, p) end
    end
    return good
end

local function joined(a, b)
    return table.move(b, 1, #b, #a + 1, table.move(a, 1, #a, 1, {}))
end

-- Size and position of one key from its probed points.
-- Two shoulders: the front and the tail each have their own angle, and each has parallel sides.
-- One shoulder: the side without it is one straight line, the tail's other side is parallel to that,
-- and the front edge below the shoulder has its own angle. Key 88 has two straight parallel sides.
local function measureKey(key, points)
    local leftFront, leftTail = splitSide(points[1])
    local rightFront, rightTail = splitSide(points[2])
    if #leftFront == 0 or #rightFront == 0 or #leftTail < 2 or #rightTail < 2 then return nil end

    local tails, tailSlope = parallelLines({leftTail, rightTail})
    leftFront = withoutWear(leftFront, tailSlope, -1)
    rightFront = withoutWear(rightFront, tailSlope, 1)

    local hasLeft, hasRight = shoulders(key)
    local fronts, frontSlope, slope     -- slope is the key's own: the front's with two shoulders, else the straight side's
    if hasLeft and hasRight then
        fronts, frontSlope = parallelLines({leftFront, rightFront}, tailSlope)
        slope = frontSlope
    else
        tails, tailSlope = parallelLines({
            hasLeft and leftTail or joined(leftFront, leftTail),
            hasRight and rightTail or joined(rightFront, rightTail),
        })
        slope = tailSlope
        fronts, frontSlope = {tails[1], tails[2]}, tailSlope
        local edge
        if hasLeft then
            edge, frontSlope = parallelLines({leftFront}, tailSlope)
            fronts[1] = edge[1]
        elseif hasRight then
            edge, frontSlope = parallelLines({rightFront}, tailSlope)
            fronts[2] = edge[1]
        end
    end

    local square = math.cos(math.atan(slope))       -- from a width along X to one square to the key
    local widthY, stepY = KeyToolpaths.WIDTH_Y, KeyToolpaths.STEP_Y
    local left, right = fronts[1](widthY), fronts[2](widthY)
    local toStep = slope * (stepY - widthY)         -- how far X moves along the key between those Ys
    return {
        x = (left + right) / 2 + slope * (KeyToolpaths.DATUM_Y - widthY),
        angle = -math.deg(math.atan(slope)),
        width = (right - left) * square,
        leftStep = hasLeft and (tails[1](stepY) - left - toStep) * square or 0,
        rightStep = hasRight and (right + toStep - tails[2](stepY)) * square or 0,
        frontLean = frontSlope - slope,
        tailLean = tailSlope - slope,
    }
end


-- ---------- Probed data ----------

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
            size = points[number] and measureKey(number, points[number])}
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
KeyJob.inset = KeyToolpaths.inset
KeyJob.PASSES = KeyToolpaths.PASSES
KeyJob.TOOLPATH_SETTINGS = TOOLPATH_SETTINGS
KeyJob.FRONT_TRIM_Y = KeyToolpaths.FRONT_TRIM_Y
KeyJob.questions = questions
KeyJob.makeToolpath = makeToolpath

return KeyJob
