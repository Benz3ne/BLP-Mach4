-- ===== MACHINE LOG =====
-- Records what the machine does to Logs\Machine\MachineLog_<date>.csv, one
-- line per change. It only records: it never stops the machine.
--
-- Loaded twice, because Mach4 keeps screen scripts and macros separate:
--   ScreenLoad.lua     signals, Mach4 events, buttons, watched values, heartbeat
--   ProbeScripts.mcs   spindle and tool change macros, macro messages
--
-- To quiet a harmless, frequent event, add its name to IGNORED_EVENTS.

MachineLog = {}

local LOG_DIR = "C:\\Mach4Hobby\\Profiles\\BLP\\Logs\\Machine\\"
local KEEP_DAYS = 90
local HEARTBEAT_SECONDS = 300
local LOW_BUFFER_LEVEL = 50         -- controller motion buffer; about 177 when idle
local FREEZE_SECONDS = 2            -- the screen's timer runs every 0.1 s, so a longer gap is a freeze
local DUST_BOOT_SECONDS = 3         -- time for the boot to reach its sensor
local MAX_REPEATS_PER_SECOND = 10   -- per event; the rest are counted, not written
local MAX_WAITING_LINES = 5000      -- held in memory while the file is locked (open in Excel)
local MAX_ERRORS = 20               -- the logger switches itself off after this many
local SESSION_VAR = 498             -- pound variable that shares the session number with macros

local HEADER = "Time,Clock,Session,Source,Event,Old,New,State,Tool,SpindleDir,SpindleRPM," ..
    "MachX,MachY,MachZ,Program,Line,Message\n"

local IGNORED_EVENTS = {
    MSG_GCODE_LINE = true,          -- every G-code line
    MSG_SIG_CHANGED = true,         -- already logged as a Signal
    MSG_IO_CHANGED = true,          -- already logged as a Signal
    MSG_REG_CHANGED = true,         -- constant plugin traffic
    MSG_GCODE_VAR_CHANGED = true,   -- constant while running
    MSG_GCODE_MESSAGE = true,       -- the text is already logged as a Message
    OSIG_MOVING_X = true,           -- every move; the position is on every line
    OSIG_MOVING_Y = true,
    OSIG_MOVING_Z = true,
    OSIG_GCODE_DECEL = true,        -- every move
    OSIG_FH_NOT_ALLOWED = true,     -- every move
    OSIG_MACHINE_IDLE = true,       -- already logged as Machine state
    OSIG_MACHINE_PROBING = true,    -- already logged as Machine state
    OSIG_JOG_ENABLED = true,        -- already logged as Machine state
}

-- Machine wiring, from the input and output mapping in Machine.ini
local SIGNAL_LABELS = {
    ISIG_PROBE = "Tool height setter",
    ISIG_PROBE1 = "Touch probe",
    ISIG_INPUT6 = "Air pressure",
    ISIG_INPUT7 = "Dust boot up",
    ISIG_INPUT8 = "Spindle button",
    ISIG_INPUT13 = "Spindle at RPM",
    ISIG_INPUT14 = "Spindle RPM 0",
    ISIG_INPUT15 = "Spindle error",
    ISIG_INPUT16 = "Spindle port open",
    ISIG_INPUT17 = "Tool in spindle",
    OSIG_OUTPUT1 = "Laser down",
    OSIG_OUTPUT2 = "Spindle release tool",
    OSIG_OUTPUT3 = "Dust boot down",
    OSIG_OUTPUT4 = "Dust collector",
    OSIG_OUTPUT5 = "Vacuum pump 1",
    OSIG_OUTPUT6 = "Vacuum pump 2",
    OSIG_OUTPUT7 = "Air nozzle down",
    OSIG_OUTPUT8 = "Height probe clean",
    OSIG_OUTPUT9 = "Laser on",
}

local inst = mc.mcGetInstance()
local waitingLines = {}
local repeats = {}
local signalStates = {}
local watchedValues = {}
local lastHeartbeat = 0
local lastPoll = nil
local bootSwitchedAt = nil
local programRun = nil              -- start time, lowest buffer and last line of the running program
local longestLoopTime = 0
local errorCount = 0
local noteDialog = nil

-- Mach4 constant names by number, e.g. signalNames[14] = "ISIG_INPUT13"
local signalNames = {}
local messageNames = {}
for name, value in pairs(mc) do
    if type(name) == "string" and type(value) == "number" then
        if name:match("^[IO]SIG_") then
            signalNames[value] = name
        elseif name:match("^MSG_") then
            messageNames[value] = name
        end
    end
end


-- ---------- Writing lines ----------

local function csvField(value)
    local text = tostring(value == nil and "" or value):gsub("[\r\n]+", " ")
    if text:find('[,"]') then
        text = '"' .. text:gsub('"', '""') .. '"'
    end
    return text
end

local function flushLines()
    local path = LOG_DIR .. "MachineLog_" .. os.date("%Y-%m-%d") .. ".csv"
    local file = io.open(path, "a")
    if not file then
        -- Locked by another program: keep the newest lines and try again later
        if #waitingLines > MAX_WAITING_LINES then
            table.remove(waitingLines, 1)
        end
        return
    end
    if file:seek("end") == 0 then
        file:write(HEADER)
    end
    file:write(table.concat(waitingLines))
    file:close()
    waitingLines = {}
end

local function writeLine(source, event, old, new, message)
    local direction = mc.mcSpindleGetDirection(inst)
    local rpm = mc.mcSpindleGetCommandRPM(inst)
    local x = mc.mcAxisGetMachinePos(inst, mc.X_AXIS)
    local y = mc.mcAxisGetMachinePos(inst, mc.Y_AXIS)
    local z = mc.mcAxisGetMachinePos(inst, mc.Z_AXIS)
    local program = mc.mcCntlGetGcodeFileName(inst) or ""
    local fields = {
        os.date("%Y-%m-%d %H:%M:%S"),
        string.format("%.3f", os.clock()),
        string.format("%.0f", (mc.mcCntlGetPoundVar(inst, SESSION_VAR))),
        source, event, old or "", new or "",
        (mc.mcCntlGetState(inst)),
        (mc.mcToolGetCurrent(inst)),
        direction, rpm,
        string.format("%.4f", x), string.format("%.4f", y), string.format("%.4f", z),
        program:match("[^\\/]*$"),
        (mc.mcCntlGetGcodeLineNbr(inst)),
        message or "",
    }
    for i, value in ipairs(fields) do
        fields[i] = csvField(value)
    end
    table.insert(waitingLines, table.concat(fields, ",") .. "\n")
    flushLines()
end

-- Limits a chattering event to MAX_REPEATS_PER_SECOND lines
local function logEvent(source, event, old, new, message)
    local key = source .. event
    local now = os.time()
    local entry = repeats[key]
    if not entry or entry.second ~= now then
        if entry and entry.skipped > 0 then
            writeLine(source, event, "", "", entry.skipped .. " repeats not written")
        end
        entry = {second = now, count = 0, skipped = 0}
        repeats[key] = entry
    end
    entry.count = entry.count + 1
    if entry.count > MAX_REPEATS_PER_SECOND then
        entry.skipped = entry.skipped + 1
        return
    end
    writeLine(source, event, old, new, message)
end

-- Everything Mach4 calls goes through here, so a logger fault can never
-- interrupt a macro or the screen.
local function safely(func)
    return function(...)
        if errorCount >= MAX_ERRORS then return end
        local ok, err = pcall(func, ...)
        if not ok then
            errorCount = errorCount + 1
            pcall(writeLine, "Logger", "Logger error", "", "", err)
        end
    end
end


-- ---------- Sources ----------

MachineLog.Write = safely(logEvent)

-- Called by the screen's Signal Script for every signal change
MachineLog.Signal = safely(function(signal, state)
    local name = signalNames[signal] or ("Signal " .. tostring(signal))
    if IGNORED_EVENTS[name] then return end
    logEvent("Signal", name, signalStates[signal], state, SIGNAL_LABELS[name])
    signalStates[signal] = state
    if signal == mc.OSIG_OUTPUT3 then bootSwitchedAt = os.clock() end
end)

-- Called by the screen's Message Script for every Mach4 event
MachineLog.Message = safely(function(message, param1, param2)
    local name = messageNames[message] or ("Message " .. tostring(message))
    if IGNORED_EVENTS[name] then return end
    logEvent("Mach4", name, "", "", string.format("param1=%s param2=%s", tostring(param1), tostring(param2)))
end)

-- Values with no event of their own, checked on the screen's 100 ms timer
local WATCHED = {
    {"Machine state", function() return (mc.mcCntlGetStateName(inst, (mc.mcCntlGetState(inst)))) end},
    {"Tool", function() return (mc.mcToolGetCurrent(inst)) end},
    {"Program", function() return (mc.mcCntlGetGcodeFileName(inst)) end},
    {"Status line", function() return (scr.GetProperty("lblLastError", "Label")) end},
    {"Feed override", function() return (mc.mcCntlGetFRO(inst)) end},
    {"Rapid override", function() return (mc.mcCntlGetRRO(inst)) end},
    {"Spindle override", function() return (mc.mcSpindleGetOverride(inst)) end},
    {"Work offset", function() return (mc.mcCntlGetPoundVar(inst, mc.SV_MOD_GROUP_14)) end},
    {"Motion buffer", function()
        local level = mc.mcRegGetValue(mc.mcRegGetHandle(inst, "ESS/Current_Buffer_Level"))
        local state = mc.mcCntlGetState(inst)
        local running = state >= 100 and state < 200    -- programs only: single moves always empty it
        return running and level < LOW_BUFFER_LEVEL and "LOW" or "OK"
    end},
}

-- ---------- Machine health, checked on the same timer ----------

local function checkFreeze()
    local now = os.clock()
    if lastPoll and now - lastPoll > FREEZE_SECONDS then
        logEvent("Health", "Screen froze", "", "", string.format("for %.1f s", now - lastPoll))
    end
    lastPoll = now
end

local function checkDustBoot()
    if not bootSwitchedAt or os.clock() - bootSwitchedAt < DUST_BOOT_SECONDS then return end
    bootSwitchedAt = nil
    local toldDown = mc.mcSignalGetState((mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT3))) == 1
    local isUp = mc.mcSignalGetState((mc.mcSignalGetHandle(inst, mc.ISIG_INPUT7))) == 1
    if toldDown == isUp then
        logEvent("Health", "Dust boot did not follow", "", "",
            string.format("told to go %s, sensor says %s", toldDown and "down" or "up", isUp and "up" or "down"))
    end
end

-- One line per program: how long it ran, how low the motion buffer got, and how it ended
local function checkProgram()
    local state = mc.mcCntlGetState(inst)
    if state >= 100 and state < 200 then
        programRun = programRun or {start = os.time(), lowestBuffer = math.huge, line = 0}
        programRun.line = math.max(programRun.line, (mc.mcCntlGetGcodeLineNbr(inst)))
        -- Tool changes (PV 499) and probing (PV 497) always empty the buffer
        if mc.mcCntlGetPoundVar(inst, 499) ~= 1 and mc.mcCntlGetPoundVar(inst, 497) ~= 1 then
            local level = mc.mcRegGetValue(mc.mcRegGetHandle(inst, "ESS/Current_Buffer_Level"))
            programRun.lowestBuffer = math.min(programRun.lowestBuffer, level)
        end
    elseif programRun then
        local isFinished = signalStates[mc.OSIG_GCODE_COMPLETE] == 1
        logEvent("Health", isFinished and "Program finished" or "Program stopped", "", "",
            string.format("ran %.1f min, lowest buffer %.0f, last line %.0f",
                (os.time() - programRun.start) / 60, programRun.lowestBuffer, programRun.line))
        programRun = nil
    end
end

-- The ESS keeps its own longest loop time. Logged when it grows by a tenth or more.
local function checkControllerTiming()
    local longest = mc.mcRegGetValue(mc.mcRegGetHandle(inst, "ESS/Timing/MainLoopCycleTimeHigh"))
    if longest > longestLoopTime * 1.1 then
        logEvent("Health", "Longest ESS loop time", longestLoopTime, longest)
        longestLoopTime = longest
    end
end

MachineLog.Poll = safely(function()
    checkFreeze()
    checkDustBoot()
    checkProgram()
    pcall(checkControllerTiming)    -- not every ESS plugin version has this register
    for _, watched in ipairs(WATCHED) do
        local name, getValue = watched[1], watched[2]
        local ok, value = pcall(getValue)
        if not ok then value = "unavailable" end
        if value ~= watchedValues[name] then
            logEvent("Watch", name, watchedValues[name], value)
            watchedValues[name] = value
        end
    end
    if os.time() - lastHeartbeat >= HEARTBEAT_SECONDS then
        lastHeartbeat = os.time()
        logEvent("Session", "Still running")
    end
    if #waitingLines > 0 then
        flushLines()
    end
end)

-- Logs each call to the named global functions, which the screen buttons use
function MachineLog.TrackActions(functionNames)
    for _, name in ipairs(functionNames) do
        local original = _G[name]
        _G[name] = function(...)
            MachineLog.Write("Action", name, "", "", tostring((...) or ""))
            return original(...)
        end
    end
end

-- Logs every message our scripts send to the status line. The original is kept
-- on mc so that reloading this file doesn't wrap it twice.
mc.originalSetLastError = mc.originalSetLastError or mc.mcCntlSetLastError
mc.mcCntlSetLastError = function(instance, text)
    MachineLog.Write("Script", "Message", "", "", text)
    return mc.originalSetLastError(instance, text)
end


-- ---------- Session ----------

local function deleteOldLogs()
    local oldest = "MachineLog_" .. os.date("%Y-%m-%d", os.time() - KEEP_DAYS * 86400) .. ".csv"
    local expired = {}
    local dir = wx.wxDir(LOG_DIR)
    local found, filename = dir:GetFirst("MachineLog_*.csv")
    while found do
        if filename < oldest then
            table.insert(expired, filename)
        end
        found, filename = dir:GetNext()
    end
    for _, name in ipairs(expired) do
        os.remove(LOG_DIR .. name)
    end
end

-- Called once by ScreenLoad.lua
MachineLog.Start = safely(function()
    if not wx.wxDirExists(LOG_DIR) then
        wx.wxMkdir(LOG_DIR)
    end
    mc.mcCntlSetPoundVar(inst, SESSION_VAR, tonumber(os.date("%Y%m%d%H%M%S")))
    lastHeartbeat = os.time()
    logEvent("Session", "Screen loaded")
    deleteOldLogs()
end)


-- ---------- "Something went wrong?" button ----------

local function activeSignals()
    local active = {}
    for signal, name in pairs(signalNames) do
        local state = mc.mcSignalGetState((mc.mcSignalGetHandle(inst, signal)))
        if state == 1 then
            local label = SIGNAL_LABELS[name]
            table.insert(active, label and (name .. " (" .. label .. ")") or name)
        end
    end
    table.sort(active)
    return table.concat(active, "; ")
end

-- The snapshot is written first, so it is saved even if no note is typed.
-- The window is not modal: the Stop button keeps working while it is open.
MachineLog.ReportProblem = safely(function()
    logEvent("PROBLEM", "Something went wrong", "", "", "Signals on: " .. activeSignals())
    if noteDialog then
        noteDialog:Raise()
        return
    end

    -- Arrow and Page keys jog the machine while keyboard jogging is on
    KeyboardInputsToggle("disable")

    noteDialog = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Something went wrong?", wx.wxDefaultPosition,
        wx.wxSize(420, 230), wx.wxDEFAULT_DIALOG_STYLE + wx.wxSTAY_ON_TOP)
    local panel = wx.wxPanel(noteDialog, wx.wxID_ANY)
    local sizer = wx.wxBoxSizer(wx.wxVERTICAL)
    local prompt = wx.wxStaticText(panel, wx.wxID_ANY,
        "The machine's signals have been saved.\nWhat happened? (for example: spindle didn't start)")
    local note = wx.wxTextCtrl(panel, wx.wxID_ANY, "", wx.wxDefaultPosition, wx.wxDefaultSize, wx.wxTE_MULTILINE)
    local saveButton = wx.wxButton(panel, wx.wxID_ANY, "Save note")
    sizer:Add(prompt, 0, wx.wxALL, 10)
    sizer:Add(note, 1, wx.wxEXPAND + wx.wxLEFT + wx.wxRIGHT, 10)
    sizer:Add(saveButton, 0, wx.wxALIGN_CENTER + wx.wxALL, 10)
    panel:SetSizer(sizer)

    local function closeDialog()
        noteDialog:Destroy()
        noteDialog = nil
    end
    noteDialog:Connect(saveButton:GetId(), wx.wxEVT_COMMAND_BUTTON_CLICKED, safely(function()
        logEvent("PROBLEM", "Operator note", "", "", note:GetValue())
        closeDialog()
    end))
    noteDialog:Connect(wx.wxEVT_CLOSE_WINDOW, safely(closeDialog))

    noteDialog:Centre()
    noteDialog:Show(true)
end)
