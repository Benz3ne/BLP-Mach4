-- ===== KEY CUTTING TAB =====
-- The operator's page for one keytop job: what has been probed, which toolpaths
-- exist, whether they match the probed keys, and what to do next.
--
-- Runs in the Lua Panel "luaKeyCutting" on the Key Cutting tab of STM1325.set.
-- Lua Panels can't see ScreenLoad.lua's functions, so this file stands alone.
--
-- Probe, Trim, Check, Shape and Set G55 run macros (M208, M210, M219, M211, M218).
-- The toolpath is made here (KeyJob.lua) as soon as a half is trimmed, and again whenever its
-- data or the Keytop Settings change. M211 makes it once more right before it cuts.
-- Before the trim, a preview shows what the usual trim would lead to. It is never cut.
-- View toolpath in 3D opens ToolpathView.lua in its own window.

local KeyCutting = {}

local ROOT = "C:\\Mach4Hobby\\Profiles\\BLP\\"
local LOGS = ROOT .. "Logs\\"
local TRIM_SETUP_FILE = ROOT .. "Temp\\TrimSetup.txt"  -- names the half that can be trimmed now
local NO_PIANO = "No piano selected"               -- shows a blank job

dofile(ROOT .. "Macros\\ProbeScripts.mcs")          -- shared angle and shoulder math
local KeyJob = dofile(ROOT .. "Scripts\\KeyJob.lua")
local ToolpathView = dofile(ROOT .. "Scripts\\ToolpathView.lua")
local PianoPicker = dofile(ROOT .. "Scripts\\PianoPicker.lua")

local readFile, reportTime, noteName = KeyJob.readFile, KeyJob.reportTime, KeyJob.noteName

local inst = mc.mcGetInstance()


-- ---------- Settings ----------

local REFRESH_MS = 500
local HOVER_MS = 100                -- how often the cursor's place is checked
local TAP_MS = 50                   -- from a tap to its action
local FILE_CHECK_SECONDS = 2

-- Fixture and keytop geometry, in inches (G55)
local FIRST_KEY_X, KEY_SPACING, KEYS_PER_HALF =
    ToolpathView.FIRST_KEY_X, ToolpathView.KEY_SPACING, ToolpathView.KEYS_PER_HALF
local DATUM_Y = -1.25               -- shoulder length and key rotation start here
local FRONT_Y = -1.351              -- front edge of the finished keytop
local TAIL_Y = 5.2
local DEFAULT_CORNER_RADIUS = 0.085

-- The top finish pass runs around every key, so it shows where the toolpath puts each one
local CHECK_TOOL = 19
local CHECK_TOOL_RADIUS = 0.114
local CHECK_LIMIT = 0.003
local WALL_LENGTH = 0.5           -- an outline piece longer than this is a side of the key
local FRONT_END_Y = 0             -- sides starting below this are the front's, which other tools cut

local STEPS = {
    {title = "Probe keys",       button = "Probe", macro = "M208"},
    {title = "Trim old keytops", button = "Trim",  macro = "M210"},
    {title = "Check after trim", button = "Check", macro = "M219"},
    {title = "Shape keytops",    button = "Shape", macro = "M211"},
}

-- Pound variables the toolpath depends on, set in the Keytop Settings window (ScreenLoad.lua)
local TOOLPATH_SETTINGS = {542, 543, 544, 566, 567, 568}

local COLOR = {
    page = "#F0F0F0", card = "#FFFFFF", border = "#C4C8CC", text = "#1E2328", faint = "#69727B",
    blue = "#1F5FBF", green = "#1E8449", amber = "#B9770E", red = "#C0392B", gray = "#9AA3AB",
    button = "#DDE3E9",
    keyWaiting = "#E3E6E9", keyProbed = "#BBD3F2", keyGood = "#BFE5CB", keyBad = "#F5B7B1",
}

-- What each button color turns into while the cursor is over the button
local HOVER_FILL = {[COLOR.button] = "#C3D4EA", [COLOR.blue] = "#3F7DDB", [COLOR.card] = "#E6EEF8"}


-- ---------- Reading files ----------

local function fileTime(path)
    if not wx.wxFileExists(path) then return nil end
    return wx.wxFileModificationTime(path):GetTicks()
end

local function shortDate(seconds)
    return os.date("%b %d, %I:%M %p", seconds)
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

local function rotate(x, y, degrees, cx, cy)
    local c, s = math.cos(math.rad(degrees)), math.sin(math.rad(degrees))
    return (x - cx) * c - (y - cy) * s + cx, (x - cx) * s + (y - cy) * c + cy
end

-- The finished keytop shape as a closed list of {x, y}. frontShift: how far its front moved with the trim.
local function keyOutline(size, shoulderLength, cornerRadius, frontShift)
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
        outline[i] = {x + size.x, y + frontShift}
    end
    return outline
end


-- ---------- Toolpaths ----------

local function distanceToLine(x, y, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local length = dx * dx + dy * dy
    local along = length > 0 and ((x - ax) * dx + (y - ay) * dy) / length or 0
    along = math.max(0, math.min(1, along))
    return math.sqrt((ax + along * dx - x) ^ 2 + (ay + along * dy - y) ^ 2)
end

-- The top finish cuts of one key, without the straight plunges
local function finishMoves(key, toolpath)
    local moves = {}
    for _, operation in ipairs(toolpath.operations) do
        if operation.tool == CHECK_TOOL then
            for _, move in ipairs(operation.moves[key.position] or {}) do
                local x, y = move[4], move[5]
                local isPlunge = x == move[1] and y == move[2]
                if not isPlunge and math.abs(x - key.size.x) < key.size.width / 2 + 0.17 then
                    table.insert(moves, move)
                end
            end
        end
    end
    return moves
end

-- How far the top finish pass strays from this key's outline: the deepest it cuts into the key, or
-- the most it leaves on a side of the tail. The bites that clear the shoulder corners first stay clear of both.
local function toolpathError(key, toolpath)
    local moves = finishMoves(key, toolpath)
    if #moves == 0 then return nil end

    local worst = 0
    for _, move in ipairs(moves) do
        local nearest = math.huge
        for i = 1, #key.outline - 1 do
            local a, b = key.outline[i], key.outline[i + 1]
            nearest = math.min(nearest, distanceToLine(move[4], move[5], a[1], a[2], b[1], b[2]))
        end
        worst = math.max(worst, CHECK_TOOL_RADIUS - nearest)
    end

    for i = 1, #key.outline - 1 do
        local a, b = key.outline[i], key.outline[i + 1]
        local isTailSide = math.min(a[2], b[2]) > FRONT_END_Y and math.abs(b[2] - a[2]) > WALL_LENGTH
        if isTailSide then
            for _, share in ipairs({0.25, 0.5, 0.75}) do
                local x, y = a[1] + (b[1] - a[1]) * share, a[2] + (b[2] - a[2]) * share
                local nearest = math.huge
                for _, move in ipairs(moves) do
                    nearest = math.min(nearest, distanceToLine(x, y, move[1], move[2], move[4], move[5]))
                end
                worst = math.max(worst, nearest - CHECK_TOOL_RADIUS)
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
        cached = {time = time, toolpath = ToolpathView.read(path)}
        toolpathCache[path] = cached
    end
    return cached.toolpath
end

-- State of the toolpath file: none, old or ready. Probing and trimming both change the key data.
local function toolpathState(half)
    if not half.tapTime then return "none" end
    if half.tapTime < math.max(half.probedTime or 0, half.csvTime or 0) then return "old" end
    return "ready"
end

local function readHalf(piano, name)
    local folder = piano .. "_" .. name
    local base = LOGS .. folder .. "\\" .. folder
    local half = {name = name, folder = folder, problems = {}, badKeys = {}, probedCount = 0}

    -- Only the latest probing session in the report counts
    local session = KeyJob.readSession(folder)
    half.probedTime, half.trimTime, half.shapedTime = session.probedTime, session.trimTime, session.shapedTime
    half.fixture = session.text:match("Fixture ID: (%d+)")

    -- The check after the trim has its own report. One from before the latest trim doesn't count.
    local checkStamp = (readFile(base .. "_AfterTrim_Report.txt") or ""):match(
        "%[([%d%-: ]+)%] ===== ProbeKeys %a+ Half Completed")
    local checkTime = checkStamp and reportTime(checkStamp)
    half.checkTime = checkTime and half.trimTime and checkTime > half.trimTime and checkTime or nil

    half.csvTime = fileTime(base .. ".csv")
    half.tapTime = fileTime(base .. ".tap")
    half.toolpathState = toolpathState(half)
    -- Between probing and trimming there is only a preview
    half.isPreview = half.probedTime and not half.trimTime and not half.shapedTime and half.toolpathState ~= "ready"
    local tapPath = base .. (half.isPreview and KeyJob.PREVIEW or "") .. ".tap"
    local tapTime = fileTime(tapPath)
    half.toolpath = tapTime and cachedToolpath(tapPath, tapTime)

    -- Draw the keys with the shoulder length and corner the toolpath was made with.
    -- Without a toolpath, use this half's own measured shoulder.
    local usedShoulder, cornerRadius, frontTrimY
    if half.isPreview or half.toolpathState == "ready" then
        usedShoulder, cornerRadius, frontTrimY = KeyJob.usedShoulder(folder, half.isPreview)
    end
    half.frontShift = (frontTrimY or KeyJob.frontTrimY(session)) - KeyJob.FRONT_TRIM_Y
    half.shoulder = usedShoulder or ProbeScripts.ShoulderFromCSV(base .. ".csv")
    half.shoulderY = half.shoulder and DATUM_Y + half.frontShift + half.shoulder
    half.keyHeight = KeyJob.keyHeight(folder, half.isPreview)

    half.keys = KeyJob.readKeys(folder)
    for position, key in ipairs(half.keys) do
        key.position = position
        key.x = FIRST_KEY_X + (position - 1) * KEY_SPACING
        if key.size then
            half.probedCount = half.probedCount + 1
            if half.shoulder then
                key.outline = keyOutline(key.size, half.shoulder, cornerRadius or DEFAULT_CORNER_RADIUS, half.frontShift)
            end
        end
        if key.outline and usedShoulder and half.toolpath then
            key.error = toolpathError(key, half.toolpath)
            if key.error and key.error > CHECK_LIMIT then
                key.bad = true
                table.insert(half.badKeys, key.number)
            end
        end
    end

    local validation = readFile(base .. "_ValidationReport.txt")
    if validation then half.fullReport = base .. "_ValidationReport.txt" end
    for line in (validation or ""):gmatch("[^\r\n]+") do
        -- Reports from before 2026-12-30 mark a warning with !! instead of a dash
        local problem = line:match("^%s*%- (.+)") or line:match("^%s*!!%s*(.+)")
        if problem then table.insert(half.problems, (problem:gsub("%s+", " "))) end
    end
    return half
end


-- ---------- What to do next ----------

local function joinKeys(keys)
    if #keys == 1 then return "key " .. keys[1] end
    if #keys <= 4 then return "keys " .. table.concat(keys, ", ") end
    return "keys " .. table.concat(keys, ", ", 1, 3) .. " and " .. (#keys - 3) .. " more"
end

-- Both halves are probed before either is shaped, because they share one shoulder length at
-- middle C. Returns the step number, the half, and the instruction.
local function nextStep(halves, trimFolder)
    for _, name in ipairs({"Lower", "Upper"}) do
        local half = halves[name]
        if not half.probedTime then
            if half.probedCount > 0 then
                return 1, name, "Probe the " .. name .. " half again. It stopped early."
            end
            return 1, name, "Probe the " .. name .. " keys, before trimming them."
        end
        if not half.trimTime and not half.shapedTime and trimFolder == half.folder then
            return 2, name, "Trim the old " .. name .. " keytops."
        end
    end
    for _, name in ipairs({"Lower", "Upper"}) do
        local half = halves[name]
        if not half.shapedTime then
            if half.toolpathProblem and not half.isPreview then
                return 4, name, "The " .. name .. " toolpath can't be made. Press Shape to see why."
            end
            if not half.trimTime then
                return 4, name, "No " .. name .. " trim recorded. Already trimmed? Shape it. If not, probe again."
            end
            if #half.badKeys > 0 then
                return 4, name, "Look at the red " .. name .. " keys before shaping."
            end
            return 4, name, "Glue the new keytops, then shape the " .. name .. " half."
        end
    end
    return nil, nil, "Both halves have been shaped. Press Select piano to start the next one."
end

-- Text, color and done flag for each step card of one half
local function stepStatus(half, trimFolder)
    local status = {}

    if half.probedTime then
        status[1] = {text = "Probed " .. shortDate(half.probedTime), color = COLOR.green, done = true}
    elseif half.probedCount > 0 then
        status[1] = {text = string.format("Not finished: %d of %d keys", half.probedCount, KEYS_PER_HALF),
            color = COLOR.amber}
    else
        status[1] = {text = "Not probed yet", color = COLOR.faint}
    end

    if half.trimTime then
        status[2] = {text = "Trimmed " .. shortDate(half.trimTime), color = COLOR.green, done = true}
    elseif trimFolder == half.folder then
        status[2] = {text = "Ready to trim", color = COLOR.blue}
    elseif half.probedTime then
        status[2] = {text = "No trim recorded", color = COLOR.amber}
    else
        status[2] = {text = "Probe the keys first", color = COLOR.faint}
    end

    if half.checkTime then
        status[3] = {text = "Checked " .. shortDate(half.checkTime), color = COLOR.green, done = true}
    else
        status[3] = {text = "Optional: probes the keys again", color = COLOR.faint}
    end

    if half.shapedTime then
        status[4] = {text = "Last started " .. shortDate(half.shapedTime), color = COLOR.green, done = true}
    elseif half.toolpathProblem and not half.isPreview then
        status[4] = {text = "The toolpath can't be made", color = COLOR.red}
    elseif #half.badKeys > 0 then
        status[4] = {text = "Doesn't match " .. joinKeys(half.badKeys), color = COLOR.red}
    elseif half.trimTime and half.toolpathState == "ready" then
        status[4] = {text = "Toolpath ready", color = COLOR.green}
    elseif half.trimTime then
        status[4] = {text = "Working out the toolpath", color = COLOR.faint}
    elseif half.probedTime then
        status[4] = {text = "Preview only. Remade after the trim", color = COLOR.faint}
    else
        status[4] = {text = "Probe the keys first", color = COLOR.faint}
    end
    return status
end


-- The half that can be trimmed now, or nil
local function readTrimFolder()
    local setup = readFile(TRIM_SETUP_FILE)
    return setup and setup:match("piano=([^\n]+)")
end


-- ---------- The page ----------

function KeyCutting.Panel(parent)
    -- Laid out for the 1006 x 462 page of the 1024 x 768 screen, then scaled to fit
    local DESIGN_W, DESIGN_H = 1006, 462
    local OVERVIEW = {x = 326, y = 36, w = 676, h = 182}
    local INFO = {x = 326, y = 224, w = 334, h = 234}
    local PROBLEMS = {x = 668, y = 224, w = 334, h = 164}
    local VIEW_BUTTON = {x = 668, y = 394, w = 334, h = 64}

    local pianos, piano, halves, halfName = {}, NO_PIANO, {}, "Lower"
    local running = nil
    local selected = 1                      -- key position 1-26
    local viewer = nil                      -- the 3D window, once it has been opened
    local buttons = {}                      -- tap areas of the last painted page
    local cursorX, cursorY = -1, -1
    local lastFileCheck, seenActivity, seenFiles = 0, 0, {}
    local madeFrom, toolpathProblems = {}, {}   -- by half: the data the toolpath was last made from
    local reportMadeFrom = {}               -- by half: the data and limits its probe report was last made from
    local trimFolder = nil                  -- the half that can be trimmed now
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

    -- The color of a button, a little different while the cursor is over it
    local function buttonFill(x, y, w, h, fill)
        local isOver = cursorX >= x and cursorX < x + w and cursorY >= y and cursorY < y + h
        return isOver and HOVER_FILL[fill] or fill
    end

    local function tapArea(x, y, w, h, action)
        table.insert(buttons, {x = x, y = y, w = w, h = h, action = action})
    end

    -- ----- Choosing what to show -----

    local function showHalf(name)
        halfName = name
        local bad = halves[name].badKeys[1]
        selected = 1
        for i, key in ipairs(halves[name].keys) do
            if key.number == bad then selected = i end
        end
    end

    -- Everything that changes when a half is probed, generated or shaped
    local function fileStamp(name)
        local folder = piano .. "_" .. name
        local base = LOGS .. folder .. "\\" .. folder
        return string.format("%s %s %s %s %s %s", fileTime(base .. ".csv"), fileTime(base .. "_Report.txt"),
            fileTime(base .. "_ValidationReport.txt"), fileTime(base .. "_AfterTrim_Report.txt"),
            fileTime(base .. ".tap"), fileTime(base .. KeyJob.PREVIEW .. ".tap"))
    end

    -- Reads each half whose files changed. Returns true if one did.
    local function loadChangedHalves()
        local changed = false
        for _, name in ipairs({"Lower", "Upper"}) do
            local stamp = piano .. " " .. fileStamp(name)
            if stamp ~= seenFiles[name] then
                seenFiles[name] = stamp
                halves[name] = readHalf(piano, name)
                halves[name].toolpathProblem = toolpathProblems[halves[name].folder]
                changed = true
                if viewer and viewer.isOpen() then viewer.update(halves[name]) end
            end
        end
        return changed
    end

    local function settingValues(vars)
        local values = ""
        for _, var in ipairs(vars) do values = values .. " " .. mc.mcCntlGetPoundVar(inst, var) end
        return values
    end

    -- Makes the toolpath of each trimmed half, or the preview of one that isn't trimmed yet, again when
    -- anything it depends on has changed. A half that has been shaped keeps the file it was cut with.
    -- Returns true if one was made.
    local function updateToolpaths()
        local made = false
        for name, half in pairs(halves) do
            if half.isPreview or (half.probedTime and half.trimTime and not half.shapedTime) then
                local other = halves[name == "Lower" and "Upper" or "Lower"]
                local source = string.format("%s %s %s %s %s", half.folder, half.csvTime, half.trimTime,
                    other.csvTime, other.shapedTime) .. settingValues(TOOLPATH_SETTINGS)
                if source ~= madeFrom[name] then
                    madeFrom[name] = source
                    toolpathProblems[half.folder] = KeyJob.makeToolpath(half.folder, half.isPreview)
                    seenFiles[name] = nil
                    made = true
                end
            end
        end
        if made then seenActivity = os.time() end       -- not something the machine did, so don't follow it
        return made and loadChangedHalves()
    end

    -- Makes the probe report of each half that isn't trimmed yet again when its data or the limits in
    -- Keytop Settings have changed. The trim changes the data, so a trimmed half keeps its report.
    -- Returns true if one was made.
    local function updateReports()
        local made = false
        for name, half in pairs(halves) do
            if half.probedTime and not half.trimTime then
                local source = half.folder .. " " .. half.csvTime .. settingValues(ProbeScripts.REPORT_SETTINGS)
                if source ~= reportMadeFrom[name] then
                    reportMadeFrom[name] = source
                    ProbeScripts.RemakeReport(half.folder)
                    seenFiles[name] = nil
                    made = true
                end
            end
        end
        return made and loadChangedHalves()
    end

    local function choosePiano(name, half)
        piano = name
        loadChangedHalves()
        showHalf(half)
    end

    local function openViewer()
        if viewer and viewer.isOpen() then
            viewer.show(halves[halfName], selected)
        else
            viewer = ToolpathView.open(page, halves[halfName], selected)
        end
    end

    -- Rereads whatever changed on disk. Returns true if the page needs redrawing.
    local function checkFiles()
        pianos = listPianos()
        local lastTrimFolder = trimFolder
        trimFolder = readTrimFolder()
        local newest = pianos[1]
        if newest and newest.newest > seenActivity then
            -- Follow the machine: show the half that was just probed, generated or shaped
            seenActivity = newest.newest
            if piano ~= newest.name or halfName ~= newest.newestHalf then
                choosePiano(newest.name, newest.newestHalf)
                return true
            end
        end
        return loadChangedHalves() or trimFolder ~= lastTrimFolder
    end

    -- ----- Machine state -----

    -- While shaping, the queued file has the same line numbers as this half's .tap
    local function runningText(state)
        if state >= 100 and state < 200 then
            local toolpath, line = halves[halfName].toolpath, ToolpathView.runningLine()
            if line and toolpath then
                if line > toolpath.lineCount then return "Shaping: blow-off and park" end
                local operation = ToolpathView.operationAt(toolpath, line)
                local name = operation and string.format("%s (T%d)", operation.name, operation.tool) or "Starting"
                return string.format("Shaping: %s, %d%% through the file", name, 100 * line // toolpath.lineCount)
            end
            return "Running " .. (mc.mcCntlGetGcodeFileName(inst):match("[^\\]+$") or "")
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
        return changed
    end

    -- ----- Painting -----

    local function drawPiano(dc)
        text(dc, PianoPicker.title(piano), 8, 9, 14, COLOR.text, true, 200)
        box(dc, 214, 4, 104, 26, running and COLOR.page or buttonFill(214, 4, 104, 26, COLOR.button),
            running and COLOR.border or COLOR.blue)
        centered(dc, "Select piano", 214, 4, 104, 26, 13, running and COLOR.gray or COLOR.text, true)
        tapArea(214, 4, 104, 26, function()
            if running then return end
            local name, half = PianoPicker.choose(page, pianos)
            if name then choosePiano(name, half) end
        end)
    end

    -- Probe and Check ask for the make and serial number. This fills in the piano on show.
    local function fillProbeWindow()
        local make, serial = piano:match("^(.*)_([^_]*)$")
        if make then
            mc.mcProfileWriteString(inst, "ProbeKeys", "make", make)
            mc.mcProfileWriteString(inst, "ProbeKeys", "serial", serial)
        end
    end

    local function drawHeader(dc)
        for i, name in ipairs({"Lower", "Upper"}) do
            local x = 326 + (i - 1) * 122
            local chosen = halfName == name
            box(dc, x, 4, 118, 26, buttonFill(x, 4, 118, 26, chosen and COLOR.blue or COLOR.card), chosen and COLOR.blue or COLOR.border)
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
        return py(OVERVIEW.y + 8 + (TAIL_Y - y) * 144 / (TAIL_Y - FRONT_Y))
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
            centered(dc, tostring(key.number), x, area.y + 158, perKey, 18, 13,
                key.bad and COLOR.red or COLOR.text, key.bad or position == selected)
            tapArea(x, area.y, perKey, area.h, function()
                selected = position
                if viewer and viewer.isOpen() then openViewer() end
            end)
        end
    end

    local function drawInfo(dc)
        local area, half = INFO, halves[halfName]
        local key = half.keys[selected]
        box(dc, area.x, area.y, area.w, area.h, COLOR.card, COLOR.border)
        local x, y = area.x + 10, area.y + 8
        text(dc, string.format("Key %d  (%s)", key.number, noteName(key.number)), x, y, 17, COLOR.text, true)
        y = y + 28

        if key.size then
            local rows = {
                {"Width", string.format("%.4f\"", key.size.width)},
                {"Angle", string.format("%.2f\194\176", key.size.angle)},
                {"Left step", string.format("%.4f\"", key.size.leftStep)},
                {"Right step", string.format("%.4f\"", key.size.rightStep)},
            }
            for _, row in ipairs(rows) do
                text(dc, row[1], x, y, 14, COLOR.faint)
                text(dc, row[2], x + 100, y, 14, COLOR.text)
                y = y + 20
            end
        end
        y = y + 6
        if key.bad then
            wrapped(dc, string.format("Toolpath is up to %.3f\" away from the probed key. " ..
                "Check it before shaping.", key.error), x, y, area.w - 20, 14, COLOR.red)
        elseif key.error then
            wrapped(dc, string.format("Toolpath matches the probed key within %.4f\".", key.error),
                x, y, area.w - 20, 14, COLOR.green)
        elseif not key.points then
            wrapped(dc, "Not probed yet.", x, y, area.w - 20, 14, COLOR.faint)
        elseif half.toolpathState == "ready" then
            wrapped(dc, "This toolpath can't be checked: it doesn't say which shoulder length it used.",
                x, y, area.w - 20, 14, COLOR.faint)
        else
            wrapped(dc, "No current toolpath to compare.", x, y, area.w - 20, 14, COLOR.faint)
        end
    end

    local function drawProblems(dc)
        local area, problems = PROBLEMS, halves[halfName].problems
        local fullReport = halves[halfName].fullReport
        box(dc, area.x, area.y, area.w, area.h, COLOR.card, COLOR.border)
        if fullReport then
            local buttonX, buttonY = area.x + area.w - 126, area.y + 5
            box(dc, buttonX, buttonY, 120, 24, buttonFill(buttonX, buttonY, 120, 24, COLOR.button), COLOR.blue)
            centered(dc, "View full report", buttonX, buttonY, 120, 24, 12, COLOR.text, true)
            tapArea(buttonX, buttonY, 120, 24, function()
                wx.wxExecute('notepad.exe "' .. fullReport .. '"')
            end)
        end
        local x, y = area.x + 10, area.y + 8
        if #problems == 0 then
            text(dc, "No probe check warnings", x, y, 13, COLOR.faint)
            return
        end
        text(dc, "Probe check warnings", x, y, 14, COLOR.amber, true)
        y = y + 26
        for i = 1, math.min(3, #problems) do
            y = wrapped(dc, problems[i], x, y, area.w - 20, 11, COLOR.text) + 4
        end
        if #problems > 3 then
            text(dc, (#problems - 3) .. " more in the report", x, y, 11, COLOR.faint)
        end
    end

    local function drawViewButton(dc)
        local area = VIEW_BUTTON
        local half = halves[halfName]
        local ready3D = half.toolpath or half.toolpathProblem
        local fill = buttonFill(area.x, area.y, area.w, area.h, ready3D and COLOR.button or COLOR.page)
        box(dc, area.x, area.y, area.w, area.h, fill, ready3D and COLOR.blue or COLOR.border)
        centered(dc, half.isPreview and "Preview toolpath in 3D" or "View toolpath in 3D", area.x, area.y, area.w, area.h, 17,
            ready3D and COLOR.text or COLOR.gray, true)
        if ready3D then
            tapArea(area.x, area.y, area.w, area.h, function()
                if half.toolpathProblem then
                    wx.wxMessageBox("The " .. halfName .. " toolpath can't be made:\n\n" .. half.toolpathProblem,
                        "View toolpath in 3D", wx.wxOK + wx.wxICON_ERROR, page)
                else
                    openViewer()
                end
            end)
        end
    end

    local function drawSteps(dc)
        local number, stepHalf, instruction = nextStep(halves, trimFolder)
        local bannerColor = running and COLOR.amber or COLOR.blue
        box(dc, 4, 36, 314, 50, bannerColor)
        text(dc, running and "NOW" or "NEXT", 12, 40, 11, "#FFFFFF", true)
        wrapped(dc, running or instruction, 12, 54, 298, 13, "#FFFFFF")
        if not running and stepHalf and stepHalf ~= halfName then
            tapArea(4, 36, 314, 50, function() showHalf(stepHalf) end)
        end

        local status = stepStatus(halves[halfName], trimFolder)
        for i, step in ipairs(STEPS) do
            local y = 92 + (i - 1) * 84
            local isNext = i == number and halfName == stepHalf and not running
            box(dc, 4, y, 314, 78, COLOR.card, isNext and COLOR.blue or COLOR.border)
            dc:SetPen(pen(status[i].done and COLOR.green or isNext and COLOR.blue or COLOR.gray))
            dc:SetBrush(brush(status[i].done and COLOR.green or isNext and COLOR.blue or COLOR.gray))
            dc:DrawCircle(px(24), py(y + 39), px(12))
            centered(dc, tostring(i), 11, y + 26, 26, 26, 14, "#FFFFFF", true)
            text(dc, step.title, 46, y + 22, 15, COLOR.text, true)
            text(dc, status[i].text, 46, y + 43, 11, status[i].color, false, 188)

            local fill = running and COLOR.page or isNext and COLOR.blue or COLOR.button
            box(dc, 240, y + 12, 70, 54, buttonFill(240, y + 12, 70, 54, fill), running and COLOR.border or COLOR.blue)
            centered(dc, step.button, 240, y + 12, 70, 54, 14,
                running and COLOR.gray or isNext and "#FFFFFF" or COLOR.text, true)
            tapArea(240, y + 12, 70, 54, function()
                if running then return end
                local half = halves[halfName]
                local problem = step.macro == "M211" and not half.isPreview and half.toolpathProblem
                if problem then
                    wx.wxMessageBox("The " .. halfName .. " toolpath can't be made:\n\n" .. problem,
                        "Shape keytops", wx.wxOK + wx.wxICON_ERROR, page)
                else
                    fillProbeWindow()
                    mc.mcCntlMdiExecute(inst, step.macro)
                end
            end)
        end
    end

    local function drawFixtureButton(dc)
        box(dc, 4, 428, 314, 28, running and COLOR.card or buttonFill(4, 428, 314, 28, COLOR.card), COLOR.border)
        centered(dc, "Probe the fixture and set G55", 4, 428, 314, 28, 12, running and COLOR.gray or COLOR.text)
        tapArea(4, 428, 314, 28, function()
            if not running then mc.mcCntlMdiExecute(inst, "M218") end
        end)
    end

    local function paintPage(dc)
        buttons = {}
        dc:SetBackground(brush(COLOR.page))
        dc:Clear()
        drawPiano(dc)
        drawHeader(dc)
        drawSteps(dc)
        drawFixtureButton(dc)
        drawOverview(dc)
        drawInfo(dc)
        drawProblems(dc)
        drawViewButton(dc)
    end

    -- ----- Events -----

    local function layout()
        local size = page:GetClientSize()
        sx, sy = size:GetWidth() / DESIGN_W, size:GetHeight() / DESIGN_H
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
        dc:delete()
        memory:SelectObject(wx.wxNullBitmap)
        memory:delete()
    end)

    page:Connect(wx.wxEVT_SIZE, function(event)
        layout()
        redraw()
        event:Skip()
    end)

    local function buttonAt(x, y)
        for _, b in ipairs(buttons) do
            if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then return b end
        end
    end

    -- Mach4 keeps the button release to itself, so taps are taken on the press. The action waits
    -- until the press is over, because opening a window in the middle of it loses later taps.
    local timer = wx.wxTimer(page, wx.wxNewId())
    local tapped = nil
    local function onPress(event)
        local button = buttonAt(event:GetX() / sx, event:GetY() / sy)
        if button then tapped = button.action end
        if tapped then timer:Start(TAP_MS, wx.wxTIMER_ONE_SHOT) end
    end
    page:Connect(wx.wxEVT_LEFT_DOWN, onPress)
    page:Connect(wx.wxEVT_LEFT_DCLICK, onPress)     -- the second of two quick taps

    -- Nothing is read or drawn while another tab is showing. The timer is started again each
    -- time, so work never piles up, and because this function uses it Lua keeps it alive.
    local function refresh()
        timer:Start(REFRESH_MS, wx.wxTIMER_ONE_SHOT)
        if tapped then
            local action = tapped
            tapped = nil
            action()
            redraw()
        end
        if not page:IsShownOnScreen() then return end
        local filesChanged = false
        if os.time() - lastFileCheck >= FILE_CHECK_SECONDS then
            lastFileCheck = os.time()
            filesChanged = checkFiles()
            if mc.mcCntlGetState(inst) == 0 then
                local remadeReports, remadeToolpaths = updateReports(), updateToolpaths()
                filesChanged = filesChanged or remadeReports or remadeToolpaths
            end
        end
        local machineChanged = checkMachine()
        if filesChanged or machineChanged then redraw() end
    end
    page:Connect(timer:GetId(), wx.wxEVT_TIMER, refresh)

    -- Redraws when the cursor moves on or off a button
    local hoverTimer = wx.wxTimer(page, wx.wxNewId())
    local function followCursor()
        hoverTimer:Start(HOVER_MS, wx.wxTIMER_ONE_SHOT)
        if not page:IsShownOnScreen() then return end
        local place = page:ScreenToClient(wx.wxGetMousePosition())
        local before = buttonAt(cursorX, cursorY)
        cursorX, cursorY = place:GetX() / sx, place:GetY() / sy
        if buttonAt(cursorX, cursorY) ~= before then redraw() end
    end
    page:Connect(hoverTimer:GetId(), wx.wxEVT_TIMER, followCursor)

    choosePiano(NO_PIANO, "Lower")
    layout()
    refresh()
    followCursor()
end

return KeyCutting
