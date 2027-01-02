-- ===== KEYTOP TOOLPATHS =====
-- Works out the shaping toolpaths for one half of the keyboard and writes the
-- .tap file that Final Keytop Shaping (M211) runs. This replaces Fusion 360.
--
-- Everything that sets how a pass cuts is in CUTS below. The numbers listed in SETTINGS come from
-- the Keytop Settings window and replace the ones in CUTS.
--
-- This file never moves the machine. It uses plain Lua only, so it can be tested
-- away from the machine.

local KeyToolpaths = {}


-- ---------- Settings (inches, inches per minute, RPM) ----------
--
-- Heights ("above") are measured up from the probed key height. A minus is below it.
-- "offset" is from the finished keytop edge to the center of the tool.

local PLASTIC = 0.070           -- thickness of the glued keytop plastic

local ROUGH_DIAMETER = 0.4724   -- T17, the upcut that does both roughing passes. Change it when a new size goes in.
local ROUGH_RADIUS = ROUGH_DIAMETER / 2

local CUTS = {
    topRough = {name = "TOP FACE ROUGH", tool = 17, diameter = ROUGH_DIAMETER, kind = "FLAT END MILL",
        rpm = 18000, feed = 80, rampFeed = 100, plungeFeed = 50,
        above = -0.040, stepover = 0.200, rampAngle = 4,
        cornerRadius = 0.063, joinLength = 0.400,
        backY = 4.98 - ROUGH_RADIUS, frontY = -1.52 + ROUGH_RADIUS,
        startX = 0.0245 + ROUGH_RADIUS, endX = 45.8955 - ROUGH_RADIUS,
        retract = 0.57, clearance = 0.97},

    topFinish = {name = "TOP FACE FINISH", tool = 19, diameter = 0.228, kind = "FLAT END MILL",
        rpm = 18000, feed = 50, plungeFeed = 13.33, coolant = true,
        above = -0.040, offset = 0.114, cornerRadius = 0.012,
        backY = 4.92, startX = 0.467, endX = 45.459,
        retract = 0.27, clearance = 0.97},

    -- Lightens the shoulder corners before the top finish goes around them. Same tool.
    cornerBites = {offset = 0.119, passRadii = {0.110, 0.045}, reach = 0.330, lead = 0.050},

    -- Takes most of the plastic out of the corners, so the small tool after it clogs less.
    -- The 1/16" tool stays 0.003" clear of the finished edges.
    cornerRough = {name = "SHOULDER CORNERS ROUGH", tool = 14, diameter = 0.0625, kind = "FLAT END MILL",
        rpm = 18000, feed = 40, plungeFeed = 40,
        above = -0.040, offset = 0.034, passRadii = {0.060, 0}, reach = 0.160, lead = 0.050,
        retract = 0.27, clearance = 0.67},

    corners = {name = "SHOULDER CORNERS", tool = 16, diameter = 0.03125, kind = "FLAT END MILL",
        rpm = 24000, feed = 40, plungeFeed = 40,
        above = -0.040, offset = 0.0157, passRadii = {0.040, 0}, reach = 0.144, lead = 0.050,
        retract = 0.27, clearance = 0.67},

    -- The chamfer stands clear of the shoulder, and a little clear of the tail beside it.
    -- extraOffsets: one pass for each, the last one at the finished size.
    chamfer = {name = "CHAMFER TRACE", tool = 13, diameter = 0.2362, kind = "CHAMFER MILL",
        rpm = 20000, feed = 90, plungeFeed = 50,
        tipBelowEdge = 0.016, offset = 0.015, shoulderClearance = 0.025, tailClearance = 0.011,
        extraOffsets = {0.005, 0}, cornerRadius = 0,
        backY = 4.9427, startX = 0.174, endX = 45.746, retract = 0.47, clearance = 0.87},

    frontRough = {name = "FRONT FACE ROUGH", tool = 17, diameter = ROUGH_DIAMETER, kind = "FLAT END MILL",
        rpm = 20000, feed = 40, returnFeed = 100, plungeFeed = 50,
        bottomZ = -0.5748, stockToLeave = 0.013, stepover = 0.025, turnRadius = 0.025, trimRadius = 0.010,
        startY = -1.4138 - ROUGH_RADIUS, firstY = -1.3138 - ROUGH_RADIUS, lastY = -1.0048 - ROUGH_RADIUS,
        startX = 0.4498 + ROUGH_RADIUS, endX = 45.5962 - ROUGH_RADIUS,
        retract = 0.27, clearance = 0.67},

    frontLeft = {name = "FRONT LEFT FINISH", tool = 11, diameter = 0.5, kind = "FLAT END MILL",
        rpm = 18000, reverse = true, feed = 35, plungeFeed = 150,
        firstDepth = 0.600, bottomZ = -0.575, offset = 0.250, startY = -1.500, endY = -1.050,
        lead = 0.050, retract = 0.27, clearance = 0.67},

    frontRight = {name = "FRONT RIGHT FINISH", tool = 12, diameter = 0.5, kind = "FLAT END MILL",
        rpm = 18000, feed = 35, plungeFeed = 150,
        firstDepth = 0.600, bottomZ = -0.575, offset = 0.250, startY = -1.500, endY = -1.050,
        lead = 0.050, retract = 0.27, clearance = 0.67},

    underpass = {name = "FRONT UNDERPASS", tool = 18, diameter = 0.9843, kind = "DOVETAIL MILL",
        rpm = 12000, feed = 100, plungeFeed = 50,
        bottomZ = -0.635, passY = {-1.6631, -1.6131}, startX = 0.1741, endX = 45.7461,
        lead = 0.0984, retract = 0.27, clearance = 0.67},
}

-- What can be changed in the Keytop Settings window (ScreenLoad.lua): the pound variable each one
-- is kept in and its name there. There are no limits, except that a step or feed of 0 can't be cut.
KeyToolpaths.SETTINGS = {
    topRoughDepth = {var = 573, label = "Top Rough Depth"},
    topFinishDepth = {var = 584, label = "Top Finish Depth"},
    cornerRoughDepth = {var = 585, label = "Corner Rough Depth"},
    cornerFinishDepth = {var = 586, label = "Corner Finish Depth"},
    topStock = {var = 574, label = "Top Rough Stock"},
    frontStock = {var = 575, label = "Front Rough Stock"},
    frontStep = {var = 576, label = "Front Rough Step", aboveZero = true},
    topRoughFeed = {var = 577, label = "Top Rough Feed", aboveZero = true},
    topFinishFeed = {var = 578, label = "Top Finish Feed", aboveZero = true},
    cornerFeed = {var = 579, label = "Corner Feed", aboveZero = true},
    chamferFeed = {var = 580, label = "Chamfer Feed", aboveZero = true},
    frontRoughFeed = {var = 581, label = "Front Rough Feed", aboveZero = true},
    frontFinishFeed = {var = 582, label = "Front Finish Feed", aboveZero = true},
    underpassFeed = {var = 583, label = "Underpass Feed", aboveZero = true},
}

-- Puts the chosen settings into CUTS
local function applySettings(settings)
    CUTS.topRough.above = -settings.topRoughDepth
    CUTS.topFinish.above = -settings.topFinishDepth
    CUTS.cornerRough.above = -settings.cornerRoughDepth
    CUTS.corners.above = -settings.cornerFinishDepth
    CUTS.topRough.offset = CUTS.topRough.diameter / 2 + settings.topStock
    CUTS.frontRough.stockToLeave = settings.frontStock
    CUTS.frontRough.stepover = settings.frontStep
    CUTS.topRough.feed = settings.topRoughFeed
    CUTS.topFinish.feed = settings.topFinishFeed
    CUTS.cornerRough.feed = settings.cornerFeed
    CUTS.corners.feed = settings.cornerFeed
    CUTS.chamfer.feed = settings.chamferFeed
    CUTS.frontRough.feed = settings.frontRoughFeed
    CUTS.frontLeft.feed = settings.frontFinishFeed
    CUTS.frontRight.feed = settings.frontFinishFeed
    CUTS.underpass.feed = settings.underpassFeed
end

-- What a real key measures. Anything outside means the probing went wrong,
-- and cutting it would reach into the next key.
local WIDTH_RANGE = {0.80, 0.95}
local STEP_RANGE = {0.06, 0.45}
local ANGLE_LIMIT = 1.5         -- degrees
local SMALLEST_GAP = 0.70       -- between two keys; the front finish tools need this much
local SHOULDER_RANGE = {1.0, 2.5}

-- When only one key is cut, how far every tool stays from the finished size of the keys beside it
local NEIGHBOR_CLEARANCE = 0.080

-- The finished keytop
local DATUM_Y = -1.25           -- shoulder length and key rotation start here
local LIP = 0.100               -- the keytop sticks out this far in front of the datum
local TAIL_LENGTH = 6.3         -- datum to past the back of the plastic
local WIDTH_Y = -0.35           -- where a key's width is measured: the middle of its front
local STEP_Y = 0.5              -- where each side's shoulder step is measured: just behind the shoulders
KeyToolpaths.DATUM_Y, KeyToolpaths.WIDTH_Y, KeyToolpaths.STEP_Y = DATUM_Y, WIDTH_Y, STEP_Y

-- The Y numbers in this file fit fronts trimmed at FRONT_TRIM_Y. When a half was trimmed
-- somewhere else, everything at the front moves with it by frontShift, which build() sets.
-- The shoulders stay where the wood has them, because the shoulder length starts at the front too.
local FRONT_TRIM_Y = -1.1893
local FRONT_TRIM_RANGE = {-1.24, -1.14}
local frontShift = 0
KeyToolpaths.FRONT_TRIM_Y = FRONT_TRIM_Y


-- ---------- Paths ----------
-- A path is a list of points {x, y, z, arc}. arc = {x, y, ccw} is the center of the
-- curve that leads to that point; without it the move is straight.

local function point(x, y, arc)
    return {x = x, y = y, arc = arc}
end

local function distance(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

local function append(path, more)
    for _, p in ipairs(more) do table.insert(path, p) end
end

local function reversed(path)
    local result = {}
    for i = #path, 1, -1 do
        local arc = path[i + 1] and path[i + 1].arc
        table.insert(result, point(path[i].x, path[i].y, arc and {x = arc.x, y = arc.y, ccw = not arc.ccw}))
    end
    return result
end

local function between(a, b, share)
    return point(a.x + (b.x - a.x) * share, a.y + (b.y - a.y) * share)
end

-- Cuts a path in two where a straight part of it first crosses this Y
local function splitAtY(path, y)
    for i = 2, #path do
        local a, b = path[i - 1], path[i]
        if not b.arc and (a.y - y) * (b.y - y) <= 0 and a.y ~= b.y then
            local cut = between(a, b, (y - a.y) / (b.y - a.y))
            local before, after = {}, {cut}
            for j = 1, i - 1 do before[j] = path[j] end
            table.insert(before, cut)
            for j = i, #path do table.insert(after, path[j]) end
            return before, after
        end
    end
    error(string.format("A toolpath does not reach Y%.3f", y))
end

-- Rounds every sharp corner between two straight moves, less where a move is too short for the radius
local function roundCorners(path, radius)
    local result = {path[1]}
    for i = 2, #path - 1 do
        local before, corner, after = path[i - 1], path[i], path[i + 1]
        local turn = 0
        if not corner.arc and not after.arc then
            local ux, uy = corner.x - before.x, corner.y - before.y
            local vx, vy = after.x - corner.x, after.y - corner.y
            turn = math.atan(ux * vy - uy * vx, ux * vx + uy * vy)
        end
        if radius == 0 or math.abs(turn) < math.rad(30) then
            table.insert(result, corner)
        else
            local trim = math.min(radius * math.tan(math.abs(turn) / 2),
                distance(before, corner), distance(corner, after))
            local from = between(corner, before, trim / distance(corner, before))
            local to = between(corner, after, trim / distance(corner, after))
            local middle = between(from, to, 0.5)
            local toCenter = trim / math.sin(math.abs(turn) / 2) / distance(corner, middle)
            local center = between(corner, middle, toCenter)
            table.insert(result, from)
            table.insert(result, point(to.x, to.y, {x = center.x, y = center.y, ccw = turn > 0}))
        end
    end
    table.insert(result, path[#path])
    return result
end


-- ---------- Keys ----------

-- From a key's own coordinates (X from its center line, Y from the datum) to the fixture's
local function place(size, path)
    local c, s = math.cos(math.rad(size.angle)), math.sin(math.rad(size.angle))
    local function move(x, y)
        return size.x + x * c - y * s, DATUM_Y + frontShift + x * s + y * c
    end
    local result = {}
    for i, p in ipairs(path) do
        local arc = p.arc
        if arc then
            local ax, ay = move(arc.x, arc.y)
            arc = {x = ax, y = ay, ccw = arc.ccw}
        end
        local x, y = move(p.x, p.y)
        result[i] = point(x, y, arc)
    end
    return result
end

local function mirrored(path)
    local result = {}
    for i, p in ipairs(path) do
        local arc = p.arc
        result[i] = point(-p.x, p.y, arc and {x = -arc.x, y = arc.y, ccw = not arc.ccw})
    end
    return result
end

-- How far one side of a key is inside a straight line along its width, at this Y of the fixture.
-- A side without a shoulder is that line. On the other sides, the front and the tail each have their
-- own angle: frontLean and tailLean are how far they go right per inch of Y.
function KeyToolpaths.inset(size, side, y, isTail)
    local step = side == "left" and size.leftStep or size.rightStep
    local toRight = side == "left" and 1 or -1
    if step == 0 then return 0 end
    if isTail then return step + toRight * size.tailLean * (y - STEP_Y) end
    return toRight * size.frontLean * (y - WIDTH_Y)
end

-- The same for a Y in the key's own coordinates, measured from the key's center line
local function halfWidth(size, side, y, isTail)
    return size.width / 2 - KeyToolpaths.inset(size, side, y + DATUM_Y + frontShift, isTail)
end

-- The tool's path down one side of a key, from the tail to the front, at "offset" from
-- the finished edge. side is "left" or "right". lipRadius rounds the front corner.
-- clearance (optional) = {shoulder, tail} holds the tool further out at the shoulder.
local function sidePath(key, side, offset, shoulderLength, lipRadius, clearance)
    local size = key.size
    local step = side == "left" and size.leftStep or size.rightStep
    local lean = side == "left" and size.tailLean or -size.tailLean
    local shoulder = shoulderLength + (clearance and clearance.shoulder or 0)
    local function tail(y) return -halfWidth(size, side, y, true) - offset * math.sqrt(1 + lean ^ 2) end
    local function front(y) return -halfWidth(size, side, y, false) end
    local edge = front(shoulder)

    -- Drawn for the left side, then mirrored for the right
    local path = {point(tail(TAIL_LENGTH), TAIL_LENGTH)}
    if step > 0 and tail(shoulder + offset) > edge then
        table.insert(path, point(tail(shoulder + offset) - (clearance and clearance.tail or 0), shoulder + offset))
        table.insert(path, point(edge, shoulder + offset))
        table.insert(path, point(edge - offset, shoulder, {x = edge, y = shoulder, ccw = true}))
    elseif step > 0 then
        -- The shoulder is narrower than the tool's offset: the tool only rolls around its corner
        local out = edge - tail(shoulder)
        local slant = 1 + lean ^ 2
        local rise = (out * lean + math.sqrt(slant * offset ^ 2 - out ^ 2)) / slant
        table.insert(path, point(tail(shoulder + rise), shoulder + rise))
        table.insert(path, point(edge - offset, shoulder, {x = edge, y = shoulder, ccw = true}))
    end
    local corner = front(-LIP + lipRadius)
    table.insert(path, point(corner - offset, -LIP + lipRadius))
    if lipRadius > 0 then
        table.insert(path, point(corner + lipRadius, -LIP - offset,
            {x = corner + lipRadius, y = -LIP + lipRadius, ccw = true}))
    end
    return place(size, side == "left" and path or mirrored(path))
end

-- Where a cut starts and ends in X: the ends of the fixture, or just short of the neighbors when
-- only one key is cut
local function cutEnds(job, cut)
    local reach = cut.diameter / 2 + NEIGHBOR_CLEARANCE
    return job.leftNeighborX and job.leftNeighborX + reach or cut.startX,
        job.rightNeighborX and job.rightNeighborX - reach or cut.endX
end

-- One line around every key, joined across the gaps at the back
local function snake(job, cut, offset, clearance)
    local startX, endX = cutEnds(job, cut)
    local path = {point(startX, cut.backY)}
    local function side(key, name)
        local whole = sidePath(key, name, offset, job.shoulderLength, job.lipFillet, clearance)
        local _, front = splitAtY(roundCorners(whole, cut.cornerRadius), cut.backY)
        return front
    end
    for _, key in ipairs(job.keys) do
        local left, right = side(key, "left"), side(key, "right")
        append(path, left)
        append(path, reversed(right))
    end
    table.insert(path, point(endX, cut.backY))
    return path
end


-- ---------- Writing G-code ----------

local function newProgram(job)
    local program = {lines = {}}
    local x, y, z
    local isFirstPass = true

    function program.add(format, ...)
        table.insert(program.lines, string.format(format, ...))
    end

    local function word(letter, value)
        return string.format(" %s%.4f", letter, value)
    end

    function program.rapid(newX, newY)
        program.add("G0%s%s", word("X", newX), word("Y", newY))
        x, y = newX, newY
    end

    function program.rapidZ(newZ)
        program.add("G0%s", word("Z", newZ))
        z = newZ
    end

    function program.feedZ(newZ, feed)
        program.add("G1%s F%g", word("Z", newZ), feed)
        z = newZ
    end

    -- Cuts along a path that starts at the current position
    function program.follow(path, feed)
        for _, p in ipairs(path) do
            local newZ = p.z or z
            if distance({x = x, y = y}, p) > 0.00005 or math.abs(newZ - z) > 0.00005 then
                local line = "G1" .. word("X", p.x) .. word("Y", p.y)
                if p.arc then
                    line = (p.arc.ccw and "G3" or "G2") .. word("X", p.x) .. word("Y", p.y)
                end
                if newZ ~= z then line = line .. word("Z", newZ) end
                if p.arc then line = line .. word("I", p.arc.x - x) .. word("J", p.arc.y - y) end
                program.add("%s F%g", line, feed)
                x, y, z = p.x, p.y, newZ
            end
        end
    end

    function program.start(cut, firstPoint)
        program.add("")
        program.add("(%s %s)", job.half:sub(1, 1), cut.name)
        if not isFirstPass then program.add("M1") end
        isFirstPass = false
        program.add("T%d M6", cut.tool)
        program.add("S%d %s", cut.rpm, cut.reverse and "M4" or "M3")
        program.add("G17 G90 G94")
        program.add("G55")
        if cut.coolant then program.add("M8") end
        program.rapid(firstPoint.x, firstPoint.y)
        program.add("G43 Z%.4f H%d", job.keyHeight + cut.clearance, cut.tool)
        z = job.keyHeight + cut.clearance
    end

    function program.finish(cut)
        if cut.coolant then program.add("M9") end
        program.add("M5")
        program.add("G53 G0 Z0.")
    end

    return program
end


-- ---------- The passes ----------

-- Clears the plastic between keys: loops from the middle of the gap out to the keys,
-- turning clockwise. The first loop ramps down into the plastic.
local function topRough(program, job)
    local cut = CUTS.topRough
    local startX, endX = cutEnds(job, cut)
    local cutZ = job.keyHeight + cut.above
    local rampZ = job.keyHeight + PLASTIC + 0.020
    local frontY = cut.frontY + frontShift

    -- The wall on one side of a gap, from back to front. The gaps at the two ends
    -- have a key on one side only.
    local function wall(key, side, offset, inset, endX, shoulderLength)
        if key then return sidePath(key, side, offset + inset, shoulderLength, 0) end
        return {point(endX, DATUM_Y + TAIL_LENGTH), point(endX, DATUM_Y + frontShift - LIP)}
    end

    local function loop(leftWall, rightWall, backY, frontY, startY)
        local _, left = splitAtY(leftWall, backY)
        left = splitAtY(left, frontY)
        local _, right = splitAtY(rightWall, backY)
        right = splitAtY(right, frontY)
        local lower, upper = splitAtY(reversed(left), startY)
        append(upper, right)
        append(upper, lower)
        return roundCorners(upper, cut.cornerRadius)
    end

    -- The first loop goes down along its first straight side, then around once and
    -- over the ramp again to level it
    local function ramped(path, rampLength)
        local share = rampLength / distance(path[1], path[2])
        local bottom = between(path[1], path[2], share)
        local result = {{x = path[1].x, y = path[1].y, z = rampZ}, {x = bottom.x, y = bottom.y, z = cutZ}}
        for i = 2, #path do table.insert(result, path[i]) end
        table.insert(result, bottom)
        return result
    end

    -- An S-curve out to the next loop, moving toward the back along the left wall
    local function stepOut(from, to)
        local radius = distance(from, to) ^ 2 / 4 / (from.x - to.x)
        local middle = between(from, to, 0.5)
        return {
            point(middle.x, middle.y, {x = from.x - radius, y = from.y, ccw = true}),
            point(to.x, to.y, {x = to.x + radius, y = to.y, ccw = false}),
        }
    end

    for gap = 0, #job.keys do
        local leftKey, rightKey = job.keys[gap], job.keys[gap + 1]
        local leftStep = leftKey and leftKey.size.rightStep or 0
        local rightStep = rightKey and rightKey.size.leftStep or 0
        local function walls(inset, shoulderLength)
            return wall(leftKey, "right", cut.offset, inset, startX + inset, shoulderLength),
                wall(rightKey, "left", cut.offset, inset, endX - inset, shoulderLength)
        end

        -- How many loops fit, and where the wide part of the gap begins
        local leftWall, rightWall = walls(0, job.shoulderLength)
        local gapWidth = rightWall[1].x - leftWall[1].x
        local innerLoops, inset = 0, 0
        if gapWidth > 2 * cut.stepover then
            innerLoops = math.ceil((gapWidth - cut.stepover) / 2 / cut.stepover)
            inset = (gapWidth - cut.stepover) / 2 / innerLoops
        end
        local wideFrontY = frontY
        if leftStep > 0 or rightStep > 0 then
            wideFrontY = DATUM_Y + frontShift + job.shoulderLength + cut.offset
        end
        local startY = wideFrontY + innerLoops * inset + 0.100
        -- A deep cut ramps down more steeply, so the ramp and the loops' starts still fit beside the key
        local room = cut.backY - innerLoops * inset - cut.cornerRadius - startY - innerLoops * cut.joinLength
        local rampLength = math.min((rampZ - cutZ) / math.tan(math.rad(cut.rampAngle)), room)

        local loops = {}
        for i = innerLoops, 1, -1 do
            -- Inner loops stay in the wide part, so they follow the tails straight past the shoulder
            local innerLeft, innerRight = walls(i * inset, job.shoulderLength - 0.500)
            table.insert(loops, loop(innerLeft, innerRight, cut.backY - i * inset, wideFrontY + i * inset, startY))
            -- The first loop ends at the bottom of its ramp, and each later one starts a step further on
            startY = startY + (i == innerLoops and rampLength or 0) + cut.joinLength
        end
        table.insert(loops, loop(leftWall, rightWall, cut.backY, frontY, startY))
        loops[1] = ramped(loops[1], rampLength)

        local first = loops[1][1]
        if gap == 0 then
            program.start(cut, first)
        else
            program.rapid(first.x, first.y)
        end
        program.rapidZ(job.keyHeight + 0.265)
        program.feedZ(rampZ, cut.plungeFeed)
        program.follow({table.remove(loops[1], 1), table.remove(loops[1], 1)}, cut.rampFeed)
        for i, path in ipairs(loops) do
            if i > 1 then program.follow(stepOut(loops[i - 1][#loops[i - 1]], path[1]), cut.feed) end
            program.follow(path, cut.feed)
        end
        program.rapidZ(job.keyHeight + cut.retract)
    end
    program.finish(cut)
end

-- Makes the function that takes a top tool to a point and down into the plastic.
-- The first time, it also changes to the tool.
local function plunger(program, job, cut)
    local started = false
    return function(first)
        if started then program.rapid(first.x, first.y) else program.start(cut, first) end
        started = true
        program.rapidZ(job.keyHeight + PLASTIC + 0.020)
        program.feedZ(job.keyHeight + cut.above, cut.plungeFeed)
    end
end

-- Goes into every inside corner where a tail meets the shoulder, once for each of the
-- cut's passRadii. moveTo(first) brings the tool to the start of each corner.
local function cornerPasses(program, job, cut, feed, moveTo, lift)
    for _, key in ipairs(job.keys) do
        for _, side in ipairs({"left", "right"}) do
            local size = key.size
            local step = side == "left" and size.leftStep or size.rightStep
            if step > 0 then
                local near, far = cut.offset, cut.reach
                local wallY, farY = job.shoulderLength + near, job.shoulderLength + far
                local function tail(y) return -halfWidth(size, side, y, true) end
                local wallX, farWallX = tail(wallY) - near, tail(farY) - near
                local farX = tail(wallY) - far
                -- Quarter circles lead on and off, so the tool meets and leaves the edges in line with them
                local path = {
                    point(farWallX - cut.lead, farY + cut.lead),
                    point(farWallX, farY, {x = farWallX - cut.lead, y = farY, ccw = false}),
                    point(wallX, wallY),
                    point(farX, wallY),
                    point(farX - cut.lead, wallY + cut.lead, {x = farX, y = wallY + cut.lead, ccw = false}),
                }
                -- One more quarter circle returns to the start for the next pass
                local back = {path[5], point(path[1].x, path[1].y, {x = path[1].x, y = path[5].y, ccw = false})}
                if side == "right" then
                    path, back = reversed(mirrored(path)), reversed(mirrored(back))
                end
                back = place(size, back)

                moveTo(place(size, path)[1])
                for pass, radius in ipairs(cut.passRadii) do
                    if pass > 1 then program.follow({back[2]}, feed) end
                    program.follow(place(size, roundCorners(path, radius)), feed)
                end
                lift()
            end
        end
    end
end

local function topFinish(program, job)
    local cut = CUTS.topFinish
    local goDown = plunger(program, job, cut)
    local function lift() program.rapidZ(job.keyHeight + cut.retract) end

    cornerPasses(program, job, CUTS.cornerBites, cut.feed, goDown, lift)
    local path = snake(job, cut, cut.offset)
    goDown(path[1])
    program.follow(path, cut.feed)
    lift()
    program.finish(cut)
end

-- Cleans the inside corner where the tail meets the shoulder, which the
-- top finish tool is too big to reach. cut is the 1/16" pass or the 1/32" pass after it.
local function corners(program, job, cut)
    local goDown = plunger(program, job, cut)
    cornerPasses(program, job, cut, cut.feed, goDown, function() program.rapidZ(job.keyHeight + cut.retract) end)
    program.finish(cut)
end

local function chamfer(program, job)
    local cut = CUTS.chamfer
    local tipZ = job.keyHeight + PLASTIC - job.edgeChamfer - cut.tipBelowEdge
    for pass, extra in ipairs(cut.extraOffsets) do
        local path = snake(job, cut, cut.offset + extra,
            {shoulder = cut.shoulderClearance, tail = cut.tailClearance})
        if pass == 1 then program.start(cut, path[1]) else program.rapid(path[1].x, path[1].y) end
        program.rapidZ(job.keyHeight + PLASTIC + 0.100)
        program.feedZ(tipZ, cut.plungeFeed)
        program.follow(path, cut.feed)
        program.rapidZ(job.keyHeight + cut.retract)
    end
    program.finish(cut)
end

-- The depths of the front finish: part way down first, then the bottom. On tall keys the rest is deeper
-- than the first cut, so it is cut in two equal steps to stay gentle on the glued fronts.
local function frontDepths(job, cut)
    local first = job.keyHeight + PLASTIC - cut.firstDepth
    if first - cut.bottomZ > cut.firstDepth then
        return {first, (first + cut.bottomZ) / 2, cut.bottomZ}
    end
    return {first, cut.bottomZ}
end

-- Removes the front plastic between keys, working back at full depth in thin cuts from right to
-- left, so the tool always climb mills. It returns through the space it has just cleared.
local function frontRough(program, job)
    local cut = CUTS.frontRough
    local startX, endX = cutEnds(job, cut)
    local reach = cut.diameter / 2 + cut.stockToLeave
    local startY, firstY, lastY = cut.startY + frontShift, cut.firstY + frontShift, cut.lastY + frontShift

    -- How near a key the tool's center may come on the row at Y, going around its rounded front corner
    local function limit(key, side, y)
        local lip = job.lipFillet
        local ahead = math.max(0, DATUM_Y + frontShift - LIP + lip - y)
        local keyY = y - DATUM_Y - frontShift
        local x = halfWidth(key.size, side, keyY, false) - lip + math.sqrt((reach + lip) ^ 2 - ahead ^ 2)
        return place(key.size, {point(side == "left" and -x or x, keyY)})[1].x
    end

    for gap = 0, #job.keys do
        local leftKey, rightKey = job.keys[gap], job.keys[gap + 1]
        local function rowEnds(y)
            return leftKey and limit(leftKey, "right", y) or startX,
                rightKey and limit(rightKey, "left", y) or endX
        end
        local rows = math.ceil((lastY - firstY) / cut.stepover)
        local _, firstRight = rowEnds(firstY)
        local firstX = firstRight - (firstY - startY) / 2

        if gap == 0 then
            program.start(cut, point(firstX, startY))
        else
            program.rapid(firstX, startY)
        end
        program.rapidZ(job.keyHeight + PLASTIC + 0.100)
        program.feedZ(cut.bottomZ, cut.plungeFeed)
        local turn = cut.turnRadius
        local returnY = startY
        local outline = {}
        for row = 0, rows do
            local y = firstY + (lastY - firstY) * row / rows
            local left, right = rowEnds(y)
            local entry = (y - returnY) / 2
            program.follow({point(right - entry, returnY)}, cut.returnFeed)
            program.follow({
                point(right - entry, y, {x = right - entry, y = y - entry, ccw = true}),
                point(left + turn, y),
                point(left + turn, y - 2 * turn, {x = left + turn, y = y - turn, ccw = true}),
            }, cut.feed)
            returnY = y - 2 * turn
            table.insert(outline, row + 1, point(right, y))
            table.insert(outline, row + 2, point(left, y))
        end
        -- The rounded turns leave a little beside the keys: follow both keys and the last row once
        table.insert(outline, 1, point(outline[1].x, startY))
        program.follow({outline[1]}, cut.returnFeed)
        program.follow(roundCorners(outline, cut.trimRadius), cut.feed)
        -- Come away from the plastic before lifting
        local left, right = rowEnds(lastY)
        program.follow({point((left + right) / 2, startY)}, cut.feed)
        program.rapidZ(job.keyHeight + cut.retract)
    end
    program.finish(cut)
end

-- Quarter-circle dip from "from" down to "to", so the tool enters and leaves gently
local function dip(from, to, topZ, bottomZ)
    local path = {}
    for i = 1, 6 do
        local a = math.rad(15 * i)
        local p = between(from, to, 1 - math.cos(a))
        p.z = topZ + (bottomZ - topZ) * math.sin(a)
        table.insert(path, p)
    end
    return path
end

-- Finishes one front edge of every key, cutting from the front toward the back
local function frontEdges(program, job, cut, side)
    local lead = cut.lead
    local started = false
    for _, key in ipairs(job.keys) do
        local y1, y2 = cut.startY - DATUM_Y, cut.endY - DATUM_Y
        local x1 = -halfWidth(key.size, side, y1, false) - cut.offset
        local x2 = -halfWidth(key.size, side, y2, false) - cut.offset
        local path = {
            point(x1 - 3 * lead, y1 - lead),    -- above the start
            point(x1 - 2 * lead, y1 - lead),    -- at depth
            point(x1 - lead, y1 - lead),
            point(x1, y1, {x = x1 - lead, y = y1, ccw = true}),
            point(x2, y2),
            point(x2 - lead, y2 + lead, {x = x2 - lead, y = y2, ccw = true}),
            point(x2 - 2 * lead, y2 + lead),
            point(x2 - 3 * lead, y2 + lead),    -- lifted
        }
        path = place(key.size, side == "left" and path or mirrored(path))

        for _, depth in ipairs(frontDepths(job, cut)) do
            if started then program.rapid(path[1].x, path[1].y) else program.start(cut, path[1]) end
            started = true
            program.rapidZ(job.keyHeight + cut.retract)
            program.feedZ(depth + lead, cut.plungeFeed)
            program.follow(dip(path[1], path[2], depth + lead, depth), cut.feed)
            program.follow({path[3], path[4], path[5], path[6], path[7]}, cut.feed)
            local out = dip(path[8], path[7], depth + lead, depth)
            for i = #out - 1, 1, -1 do program.follow({out[i]}, cut.feed) end
            program.follow({{x = path[8].x, y = path[8].y, z = depth + lead}}, cut.feed)
            program.rapidZ(job.keyHeight + cut.retract)
        end
    end
    program.finish(cut)
end

-- Undercuts the front along the whole keyboard
local function underpass(program, job)
    local cut = CUTS.underpass
    local startX, endX = cutEnds(job, cut)
    local lead, z = cut.lead, cut.bottomZ
    for i, passY in ipairs(cut.passY) do
        local y = passY + frontShift
        local top = point(startX, y - 3 * lead)
        if i == 1 then program.start(cut, top) else program.rapid(top.x, top.y) end
        program.rapidZ(job.keyHeight + cut.retract)
        program.feedZ(z + lead, cut.plungeFeed)
        program.follow(dip(top, point(startX, y - 2 * lead), z + lead, z), cut.feed)
        program.follow({
            point(startX, y - lead),
            point(startX + lead, y, {x = startX + lead, y = y - lead, ccw = false}),
            point(endX - lead, y),
            point(endX, y - lead, {x = endX - lead, y = y - lead, ccw = false}),
            point(endX, y - 3 * lead),
        }, cut.feed)
        program.rapidZ(job.keyHeight + cut.retract)
    end
    program.finish(cut)
end


-- ---------- Checks ----------

local function within(value, range)
    return value >= range[1] and value <= range[2]
end

-- Lists what is wrong with the measurements, in words for the operator. Empty means good to cut.
function KeyToolpaths.problems(job)
    local problems = {}
    local function check(good, format, ...)
        if not good then table.insert(problems, string.format(format, ...)) end
    end

    check(job.keyHeight >= job.lowestKeyHeight, "The key height is %.4f\", under the %.4f\" limit in " ..
        "Keytop Settings.", job.keyHeight, job.lowestKeyHeight)
    check(job.keyHeight <= job.highestKeyHeight, "The key height is %.4f\", over the %.4f\" limit in " ..
        "Keytop Settings. Check that the keys have been trimmed.", job.keyHeight, job.highestKeyHeight)
    check(within(job.shoulderLength, SHOULDER_RANGE), "The shoulder length is %.3f\"", job.shoulderLength)
    for i, key in ipairs(job.keys) do
        local size, last = key.size, job.keys[i - 1]
        check(within(size.width, WIDTH_RANGE), "Key %d measures %.3f\" wide", key.number, size.width)
        check(math.abs(size.angle) <= ANGLE_LIMIT, "Key %d is turned %.2f degrees", key.number, size.angle)
        local difference = math.deg(math.atan(size.tailLean - size.frontLean))
        check(math.abs(difference) <= ANGLE_LIMIT, "The tail of key %d is turned %.2f degrees from its front",
            key.number, difference)
        for _, step in ipairs({size.leftStep, size.rightStep}) do
            check(step == 0 or within(step, STEP_RANGE), "Key %d has a shoulder %.3f\" wide", key.number, step)
        end
        if last then
            local gap = size.x - last.size.x - (size.width + last.size.width) / 2
            check(gap >= SMALLEST_GAP, "Keys %d and %d are only %.3f\" apart", last.number, key.number, gap)
        end
    end
    return problems
end

-- Lists what is wrong with the chosen finish. Empty means good to cut.
function KeyToolpaths.finishProblems(job)
    local problems = {}
    if not within(job.frontTrimY, FRONT_TRIM_RANGE) then
        table.insert(problems, string.format("The front trim Y is set to %.4f\". It must be from %.3f\" to %.3f\".",
            job.frontTrimY, FRONT_TRIM_RANGE[1], FRONT_TRIM_RANGE[2]))
    end
    for name, setting in pairs(KeyToolpaths.SETTINGS) do
        if setting.aboveZero and job.settings[name] <= 0 then
            table.insert(problems, string.format("%s is set to %g. It must be above 0.",
                setting.label, job.settings[name]))
        end
    end
    return problems
end


-- ---------- The whole file ----------

-- Every pass in the order it is cut. Shape offers these when only some of them should run.
KeyToolpaths.PASSES = {
    {key = "topRough", label = "T17  Top rough", cut = topRough},
    {key = "frontRough", label = "T17  Front rough", cut = frontRough},     -- same tool, so no tool change in between
    {key = "topFinish", label = "T19  Top finish", cut = topFinish},
    {key = "cornerRough", label = "T14  Shoulder corners, rough",
        cut = function(program, job) corners(program, job, CUTS.cornerRough) end},
    {key = "corners", label = "T16  Shoulder corners, finish",
        cut = function(program, job) corners(program, job, CUTS.corners) end},
    {key = "chamfer", label = "T13  Chamfer", cut = chamfer},
    {key = "frontLeft", label = "T11  Front finish, left edges",
        cut = function(program, job) frontEdges(program, job, CUTS.frontLeft, "left") end},
    {key = "frontRight", label = "T12  Front finish, right edges",
        cut = function(program, job) frontEdges(program, job, CUTS.frontRight, "right") end},
    {key = "underpass", label = "T18  Underpass (dovetail)", cut = underpass},
}

-- The same job with only one key to cut, and how far the finished keys beside it reach
local function oneKeyJob(job)
    local result = setmetatable({}, {__index = job})
    for position, key in ipairs(job.keys) do
        if key.number == job.onlyKey then
            result.keys = {key}
            local left, right = job.keys[position - 1], job.keys[position + 1]
            for _, p in ipairs(left and sidePath(left, "right", 0, job.shoulderLength, 0) or {}) do
                result.leftNeighborX = math.max(result.leftNeighborX or p.x, p.x)
            end
            for _, p in ipairs(right and sidePath(right, "left", 0, job.shoulderLength, 0) or {}) do
                result.rightNeighborX = math.min(result.rightNeighborX or p.x, p.x)
            end
        end
    end
    return result
end

-- job = {
--     half = "Lower" or "Upper",
--     keys = the half's 26 white keys in order, each with number and
--         size = {x, angle, width, leftStep, rightStep, frontLean, tailLean} (see KeyToolpaths.inset),
--     keyHeight, lowestKeyHeight, highestKeyHeight, shoulderLength, edgeChamfer, lipFillet,
--     frontTrimY = where this half's fronts were trimmed,
--     settings = a value for each name in SETTINGS,
--     onlyKey = the number of the one key to cut, or nil for all of them,
--     onlyPasses = {[key of a pass] = true} for the passes to cut, or nil for all of them
-- }
-- Returns the G-code as text.
function KeyToolpaths.build(job)
    frontShift = job.frontTrimY - FRONT_TRIM_Y
    applySettings(job.settings)
    if job.onlyKey then job = oneKeyJob(job) end
    local program = newProgram(job)
    program.add("(%s SHAPING)", job.half:upper())
    program.add("(MADE ON THIS COMPUTER SHOULDER=%.4f KEYHEIGHT=%.4f CHAMFER=%.4f LIP=%.4f FRONT=%.4f)",
        job.shoulderLength, job.keyHeight, job.edgeChamfer, job.lipFillet, job.frontTrimY)
    for _, cut in ipairs({CUTS.frontLeft, CUTS.frontRight, CUTS.chamfer,
        CUTS.cornerRough, CUTS.corners, CUTS.frontRough, CUTS.underpass, CUTS.topFinish}) do
        program.add("(T%d D=%g - %s)", cut.tool, cut.diameter, cut.kind)
    end
    program.add("G90 G94 G91.1 G40 G49 G17")
    program.add("G20")
    program.add("G53 G0 Z0.")

    for _, pass in ipairs(KeyToolpaths.PASSES) do
        if not job.onlyPasses or job.onlyPasses[pass.key] then pass.cut(program, job) end
    end

    program.add("")
    program.add("M30")
    return table.concat(program.lines, "\n") .. "\n"
end

return KeyToolpaths
