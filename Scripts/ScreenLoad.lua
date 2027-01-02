pageId = 0
screenId = 0
testcount = 0
machState = 0
machStateOld = -1
MachineEnabledTime = 0
machEnabled = 0
machWasEnabled = 0
inst = mc.mcGetInstance()

if UIUpdateTimer then
    UIUpdateTimer:Stop()
    UIUpdateTimer = nil
    mc.mcCntlSetLastError(inst, "Reset UI Timer")
end

--mobdebug = require('mobdebug')
--mobdebug.onexit = mobdebug.done
--mobdebug.start() -- This line is to start the debug Process Comment out for no debuging

local machDir = mc.mcCntlGetMachDir(inst)
local profile = mc.mcProfileGetName(inst)
_G.ROOT = _G.ROOT or (machDir .. "\\Profiles\\" .. profile .. "\\Scripts")
_G.SYS = _G.SYS or (_G.ROOT .. "\\System")
local DEPS = _G.ROOT .. "\\Dependencies"
package.path = DEPS .. "\\?.txt;" .. DEPS .. "\\?.lua;" .. package.path
dofile(_G.ROOT .. "\\ButtonScripts.lua")

-- Machine log. pcall: the screen must still load if the logger can't.
pcall(dofile, _G.ROOT .. "\\MachineLog.lua")



state = {}  -- Used by SyncMPG() for axis_rates and mpg0_inc tracking

-- Maintenance tracking configuration
-- hours = interval between reminders (168 = weekly, 720 = monthly), tip = shown on hover
MaintenanceConfig = {
    {id = "ProbeCalibration", name = "Calibrate Probe XY Offset", hours = 720,
     tip = "Run Probe > Calibrate Probe XY Offset to update T1 tool offsets"},
    {id = "AirSeparator", name = "Drain Air-Water Separator", hours = 168,
     tip = "Open drain valve on air-water separator, drain any accumulated water"},
    {id = "DesiccantBeads", name = "Check Desiccant Beads", hours = 168,
     tip = "Check color - blue=good, pink=saturated (needs replacement or regeneration)"},
    {id = "SpindleTaper", name = "Clean Spindle Taper", hours = 168,
     tip = "Remove tool, wipe taper with lint-free cloth, check for debris or damage"}
}

-- Signal Library
SigLib = {
[mc.OSIG_MACHINE_ENABLED] = function(state)
    machEnabled = state

    if state == 0 then
        SafeRetractVirtual()
    else
        MachineEnabledTime = os.clock()  -- Record enable time
        ToggleSoftLimits("enable")
        KeyboardInputsToggle("disable")
        CheckAirPressure()
        SpindleToolDialog()
        InitializeJog()
        MaintenanceStatusMessage()
    end
end,

[mc.OSIG_RUNNING_GCODE] = function(state)
    DustAutomation()
end,

[mc.OSIG_SPINDLEON] = function(state)
    CountToolHours(state)
end,

[mc.ISIG_INPUT6] = function(state)
    CheckAirPressure()
end,

[mc.ISIG_INPUT8] = function(state)
    if machEnabled == 1 and (os.clock() - MachineEnabledTime) > 2 then
        SpindleToolDialog()
    end
end,

[mc.ISIG_INPUT17] = function(state)
    SpindleToolPresenceChanged(state)
end,

[mc.ISIG_INPUT15] = function(state)
    -- Spindle error signal - stop if it goes high during a run
    if state == 1 then
        local machState = mc.mcCntlGetState(inst)
        -- States 100-199 = File Run, 200-299 = MDI Run
        if machState >= 100 and machState < 300 then
            mc.mcCntlSetLastError(inst, "SPINDLE ERROR - Cycle Stopped")
            CycleStop()
        end
    end
end,

[mc.OSIG_OUTPUT6] = function(state)
    -- Front vacuum off: the fixture can move, so the trim must find it again from its bores
    if state == 0 then ClearTrimSetup() end
end,

[mc.OSIG_JOG_CONT] = function (state)
    if( state == 1) then 
       scr.SetProperty('labJogMode', 'Label', 'Continuous');
       scr.SetProperty('txtJogInc', 'Bg Color', '#C0C0C0');
       scr.SetProperty('txtJogInc', 'Fg Color', '#808080');
    end
end,

[mc.OSIG_JOG_INC] = function (state)
    if( state == 1) then
        scr.SetProperty('labJogMode', 'Label', 'Incremental');
        scr.SetProperty('txtJogInc', 'Bg Color', '#FFFFFF'); 
        scr.SetProperty('txtJogInc', 'Fg Color', '#000000');
   end
end,

[mc.OSIG_JOG_MPG] = function (state)
    if( state == 1) then
        scr.SetProperty('labJogMode', 'Label', '');
        scr.SetProperty('txtJogInc', 'Bg Color', '#C0C0C0');
        scr.SetProperty('txtJogInc', 'Fg Color', '#808080');
    end
end,

[mc.ISIG_EMERGENCY] = function(state)
    -- E-stop activated - always require re-homing for safety
    if state == 1 then
        mc.mcAxisDerefAll(inst)
        mc.mcCntlSetLastError(inst, "E-STOP - RE-HOME REQUIRED")
    end
end
}

-- Message Library
MsgLib = {
	[mc.MSG_REG_CHANGED] = function (param1, param2)
	end
}

function DebugExecute()
    local inst = mc.mcGetInstance()
    local profile = mc.mcProfileGetName(inst)
    local path = mc.mcCntlGetMachDir(inst) .. "\\Profiles\\" .. profile .. "\\Scripts\\DebugExecute.lua"
    dofile(path)
end

-- Initialize jog parameters
function InitializeJog()
    local rate = 10
    mc.mcJogSetRate(inst, 0, rate)
    mc.mcJogSetAccel(inst, 0, 15)    
    mc.mcJogSetRate(inst, 1, rate)
    mc.mcJogSetAccel(inst, 1, 15)
    mc.mcJogSetRate(inst, 2, rate)
    mc.mcJogSetAccel(inst, 2, 10)
end

-- Remember Position function.
function RememberPosition()
    local x = mc.mcAxisGetMachinePos(inst, 0)
    local y = mc.mcAxisGetMachinePos(inst, 1) 
    local z = mc.mcAxisGetMachinePos(inst, 2)
    mc.mcProfileWriteString(inst, "SavedPositions.default", "MachineX", tostring(x))
    mc.mcProfileWriteString(inst, "SavedPositions.default", "MachineY", tostring(y))
    mc.mcProfileWriteString(inst, "SavedPositions.default", "MachineZ", tostring(z))
    mc.mcProfileWriteString(inst, "SavedPositions.default", "Timestamp", tostring(os.time()))
end

function ReturnToPosition()
    local x = tonumber((mc.mcProfileGetString(inst, "SavedPositions.default", "MachineX", "")))
    local y = tonumber((mc.mcProfileGetString(inst, "SavedPositions.default", "MachineY", "")))
    local z = tonumber((mc.mcProfileGetString(inst, "SavedPositions.default", "MachineZ", "")))
    if not x or not y or not z then
        wx.wxMessageBox("Position not found.\n\nSave a position first.", "Position Not Found", wx.wxOK + wx.wxICON_WARNING)
        return false
    end
    -- Move to safe Z first, then XY, then Z
    mc.mcCntlGcodeExecuteWait(inst, string.format("G90 G53 G0 Z0"))
    mc.mcCntlGcodeExecuteWait(inst, string.format("G90 G53 G0 X%.4f Y%.4f", x, y))
    mc.mcCntlGcodeExecuteWait(inst, string.format("G90 G53 G0 Z%.4f", z))
end

-- Probe safety check function
function ProbeCrashCheck()
    local hsig = mc.mcSignalGetHandle(inst, mc.ISIG_PROBE1)
    local probeState = mc.mcSignalGetState(hsig)
    local currentTool = mc.mcToolGetCurrent(inst)

    -- Only check for probe crash if current tool is T1 (probe tool) and probe signal is high
    if probeState == 1 and currentTool == 1 then
        mc.mcCntlEStop(inst)
        mc.mcCntlSetLastError(inst, "PROBE CRASH - Emergency Stop activated")
    end
end

-- Spin CW function.
function SpinCW()
    local sigh = mc.mcSignalGetHandle(inst, mc.OSIG_SPINDLEON);
    local sigState = mc.mcSignalGetState(sigh);
    
    if (sigState == 1) then 
        mc.mcSpindleSetDirection(inst, 0);
    else 
        mc.mcSpindleSetDirection(inst, 1);
    end
end

-- Spin CCW function.
function SpinCCW()
    local sigh = mc.mcSignalGetHandle(inst, mc.OSIG_SPINDLEON);
    local sigState = mc.mcSignalGetState(sigh);
    
    if (sigState == 1) then 
        mc.mcSpindleSetDirection(inst, 0);
    else 
        mc.mcSpindleSetDirection(inst, -1);
    end
end

-- Toggle Spindle function with RPM dialog
function ToggleSpindle()
    local sigh = mc.mcSignalGetHandle(inst, mc.OSIG_SPINDLEON)
    local spindleOn = mc.mcSignalGetState(sigh)

    if spindleOn == 1 then
        mc.mcSpindleSetDirection(inst, 0)
        return
    end

    local dialog = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Spindle Control", 
                               wx.wxDefaultPosition, wx.wxSize(250, 160))
    local panel = wx.wxPanel(dialog, wx.wxID_ANY)
    local sizer = wx.wxBoxSizer(wx.wxVERTICAL)

    sizer:Add(wx.wxStaticText(panel, wx.wxID_ANY, "RPM (0-24000):"), 0, wx.wxALL, 5)
    local rpmInput = wx.wxSpinCtrl(panel, wx.wxID_ANY, "1000",
                                   wx.wxDefaultPosition, wx.wxDefaultSize,
                                   wx.wxSP_ARROW_KEYS, 0, 24000, 1000)
    sizer:Add(rpmInput, 0, wx.wxEXPAND + wx.wxALL, 5)

    local reverseCheckbox = wx.wxCheckBox(panel, wx.wxID_ANY, "Reverse")
    sizer:Add(reverseCheckbox, 0, wx.wxALL, 5)

    local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    local okButton = wx.wxButton(panel, wx.wxID_OK, "OK")
    local cancelButton = wx.wxButton(panel, wx.wxID_CANCEL, "Cancel")
    okButton:SetDefault()
    btnSizer:Add(okButton, 0, wx.wxALL, 5)
    btnSizer:Add(cancelButton, 0, wx.wxALL, 5)
    sizer:Add(btnSizer, 0, wx.wxALIGN_CENTER + wx.wxALL, 5)
    
    panel:SetSizer(sizer)
    dialog:Centre()
    
    if dialog:ShowModal() == wx.wxID_OK then
        local rpm = rpmInput:GetValue()
        local direction = reverseCheckbox:GetValue() and -1 or 1
        mc.mcSpindleSetCommandRPM(inst, rpm)
        mc.mcSpindleSetDirection(inst, direction)
    end

    dialog:Destroy()
end

-- Open Docs function.
function OpenDocs()
    local major, minor = wx.wxGetOsVersion()
    local dir = mc.mcCntlGetMachDir(inst);
    local cmd = "explorer.exe /open," .. dir .. "\\Docs\\"
    if(minor <= 5) then -- Xp we don't need the /open
        cmd = "explorer.exe ," .. dir .. "\\Docs\\"
    end
	os.execute(cmd) -- another way to execute a program.
    --wx.wxExecute(cmd);
	scr.RefreshScreen(250); -- Windows 7 and 8 seem to require the screen to be refreshed.  
end

function CheckAirPressure()
    local hAir = mc.mcSignalGetHandle(inst, mc.ISIG_INPUT6)
    local airState = mc.mcSignalGetState(hAir)

    if airState == 0 then
        mc.mcCntlEStop(inst)
        mc.mcCntlSetLastError(inst, "No air pressure - E-Stop")
    end
end

-- ========== MAINTENANCE ==========
-- No automatic pop-ups: overdue items get one status-bar line at machine
-- enable, and the btnMaintenance screen button turns amber. Clicking the
-- button (its Left Up script: MaintenanceDialog()) opens the checklist.
-- "Last done" times are kept in the profile under [Maintenance].

local maintCache = {time = -1000, due = {}}

-- Overdue items, each {item = cfg, hoursSince = n}. Cached for 60 s so the
-- PLC can poll it for the button colour without re-reading the profile.
function MaintenanceDue(force)
    local clock = os.clock()
    if not force and clock - maintCache.time < 60 then
        return maintCache.due
    end
    local due, now = {}, os.time()
    for _, item in ipairs(MaintenanceConfig) do
        local lastDone = tonumber((mc.mcProfileGetString(inst, "Maintenance", item.id, "0"))) or 0
        local hoursSince = (now - lastDone) / 3600
        if hoursSince >= item.hours then
            table.insert(due, {item = item, hoursSince = hoursSince})
        end
    end
    maintCache = {time = clock, due = due}
    return due
end

-- One status-bar line listing what's overdue (nothing when all is current)
function MaintenanceStatusMessage()
    local ok, err = pcall(function()
        local due = MaintenanceDue(true)
        if #due == 0 then return end
        local names = {}
        for _, d in ipairs(due) do table.insert(names, d.item.name) end
        mc.mcCntlSetLastError(inst, "Maintenance due: " .. table.concat(names, ", ") ..
            " -- click Maintenance to check off")
    end)
    if not ok then
        mc.mcCntlSetLastError(inst, "Maintenance check error: " .. tostring(err))
    end
end

local function describeInterval(hours)
    if hours % 720 == 0 then return hours / 720 == 1 and "monthly" or string.format("every %d months", hours / 720) end
    if hours % 168 == 0 then return hours / 168 == 1 and "weekly" or string.format("every %d weeks", hours / 168) end
    if hours % 24 == 0 then return hours / 24 == 1 and "daily" or string.format("every %d days", hours / 24) end
    return string.format("every %d h", hours)
end

local function describeAge(hours)
    if hours < 48 then return string.format("%.0f h", hours) end
    return string.format("%.0f days", hours / 24)
end

-- ---------- Tool hours ----------
-- Spindle-on time of each tool since it was replaced, kept in the profile under [ToolHours]:
-- T12 = hours, T12Replaced = when the Maintenance window last recorded a new one.

local spinningTool = nil  -- {number, startTime} while the spindle is on

local function getToolHours(tool)
    return tonumber((mc.mcProfileGetString(inst, "ToolHours", "T" .. tool, "0")))
end

local function setToolHours(tool, hours)
    mc.mcProfileWriteString(inst, "ToolHours", "T" .. tool, string.format("%.4f", hours))
end

-- Called when the spindle turns on or off. A tool can't be changed while it is on.
function CountToolHours(spindleOn)
    if spindleOn == 1 then
        spinningTool = {number = math.floor(mc.mcToolGetCurrent(inst)), startTime = os.time()}
    elseif spinningTool then
        local hours = (os.time() - spinningTool.startTime) / 3600
        setToolHours(spinningTool.number, getToolHours(spinningTool.number) + hours)
        mc.mcProfileFlush(inst)
        spinningTool = nil
    end
end

local function describeToolHours(tool)
    local replaced = tonumber((mc.mcProfileGetString(inst, "ToolHours", "T" .. tool .. "Replaced", "0")))
    if replaced == 0 then
        return string.format("%.1f h counted, no replacement recorded", getToolHours(tool))
    end
    return string.format("%.1f h since replaced %s", getToolHours(tool), os.date("%b %d, %Y", replaced))
end

-- Checklist opened from the Maintenance button: every item, its interval
-- and when it was last done, then the hours of every cutting tool. Tick what
-- you've just done and Save.
function MaintenanceDialog()
    local ok, err = pcall(function()
        local now = os.time()
        local dialog = wx.wxDialog(wx.wxGetApp():GetTopWindow(), wx.wxID_ANY, "Maintenance",
                                   wx.wxDefaultPosition, wx.wxDefaultSize, wx.wxDEFAULT_DIALOG_STYLE)
        local panel = wx.wxPanel(dialog, wx.wxID_ANY)
        local sizer = wx.wxBoxSizer(wx.wxVERTICAL)
        sizer:Add(wx.wxStaticText(panel, wx.wxID_ANY, "Tick the items you have just done, then Save."),
                  0, wx.wxALL, 10)

        local rows = {}
        for _, item in ipairs(MaintenanceConfig) do
            local lastDone = tonumber((mc.mcProfileGetString(inst, "Maintenance", item.id, "0"))) or 0
            local hoursSince = (now - lastDone) / 3600
            local status
            if lastDone == 0 then
                status = "never recorded -- DUE"
            elseif hoursSince >= item.hours then
                status = string.format("last done %s (%s ago) -- OVERDUE by %s",
                    os.date("%b %d", lastDone), describeAge(hoursSince), describeAge(hoursSince - item.hours))
            else
                status = string.format("last done %s -- next due in %s",
                    os.date("%b %d", lastDone), describeAge(item.hours - hoursSince))
            end
            local checkbox = wx.wxCheckBox(panel, wx.wxID_ANY,
                string.format("%s  (%s)", item.name, describeInterval(item.hours)))
            checkbox:SetToolTip(item.tip)
            local statusText = wx.wxStaticText(panel, wx.wxID_ANY, "      " .. status)
            if hoursSince >= item.hours then
                statusText:SetForegroundColour(wx.wxColour(200, 90, 0))
            end
            sizer:Add(checkbox, 0, wx.wxLEFT + wx.wxRIGHT + wx.wxTOP, 10)
            sizer:Add(statusText, 0, wx.wxLEFT + wx.wxRIGHT, 10)
            table.insert(rows, {checkbox = checkbox, item = item})
        end

        sizer:Add(wx.wxStaticLine(panel, wx.wxID_ANY), 0, wx.wxEXPAND + wx.wxALL, 10)
        sizer:Add(wx.wxStaticText(panel, wx.wxID_ANY, "Tool hours (spindle on). Tick a tool when you have put in a new one."),
                  0, wx.wxLEFT + wx.wxRIGHT, 10)

        local toolRows = {}
        for tool = 2, 89 do  -- T1 is the touch probe
            local desc = mc.mcToolGetDesc(inst, tool)
            if desc and desc ~= "" and not desc:match("^Tool %d") then  -- "Tool 21" is an unused slot
                local checkbox = wx.wxCheckBox(panel, wx.wxID_ANY,
                    string.format("T%d  %s:  %s", tool, desc, describeToolHours(tool)))
                sizer:Add(checkbox, 0, wx.wxLEFT + wx.wxRIGHT + wx.wxTOP, 10)
                table.insert(toolRows, {checkbox = checkbox, tool = tool})
            end
        end

        local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
        btnSizer:Add(wx.wxButton(panel, wx.wxID_OK, "Save"), 0, wx.wxALL, 5)
        btnSizer:Add(wx.wxButton(panel, wx.wxID_CANCEL, "Cancel"), 0, wx.wxALL, 5)
        sizer:Add(btnSizer, 0, wx.wxALIGN_CENTER + wx.wxALL, 10)

        panel:SetSizer(sizer)
        sizer:Fit(dialog)
        dialog:Centre()

        if dialog:ShowModal() == wx.wxID_OK then
            local done = {}
            for _, row in ipairs(rows) do
                if row.checkbox:GetValue() then
                    mc.mcProfileWriteString(inst, "Maintenance", row.item.id, tostring(now))
                    table.insert(done, row.item.name)
                end
            end
            for _, row in ipairs(toolRows) do
                if row.checkbox:GetValue() then
                    setToolHours(row.tool, 0)
                    mc.mcProfileWriteString(inst, "ToolHours", "T" .. row.tool .. "Replaced", tostring(now))
                    table.insert(done, string.format("T%d replaced", row.tool))
                end
            end
            mc.mcProfileFlush(inst)
            local remaining = MaintenanceDue(true)
            if #done > 0 then
                mc.mcCntlSetLastError(inst, "Maintenance recorded: " .. table.concat(done, ", ") ..
                    (#remaining > 0 and string.format(" (%d still due)", #remaining) or " -- all current"))
            end
        end
        dialog:Destroy()
    end)
    if not ok then
        mc.mcCntlSetLastError(inst, "Maintenance dialog error: " .. tostring(err))
    end
end

-- Old name, in case a screen element still calls it
_G.MaintenanceItems = MaintenanceDialog

-- Surface Map Processing: Applies Z height compensation from probe data to G-code
-- automated: true = skip dialog, false/nil = show dialog
-- Returns: true to continue, false to cancel
function ApplySurfaceMap(automated)
    local profileDir = mc.mcCntlGetMachDir(inst) .. "\\Profiles\\" .. mc.mcProfileGetName(inst)
    local mapPath = profileDir .. "\\SurfaceMaps\\SurfaceMap.txt"

    -- Check for map file
    local mapFile = io.open(mapPath, "r")
    if not mapFile then return true end
    local mapContent = mapFile:read("*a")
    mapFile:close()

    -- Check for G-code file
    local gcodeFile = mc.mcCntlGetGcodeFileName(inst)
    if not gcodeFile or gcodeFile == "" then return true end

    -- Check if this is already a surface-mapped file
    local tempMappedPath = profileDir .. "\\TempSurfaceMapped.tap"
    if gcodeFile == tempMappedPath then
        if not automated then
            local dialog = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Surface Map",
                                       wx.wxDefaultPosition, wx.wxSize(380, -1))
            local panel = wx.wxPanel(dialog, wx.wxID_ANY)
            local sizer = wx.wxBoxSizer(wx.wxVERTICAL)
            sizer:Add(wx.wxStaticText(panel, wx.wxID_ANY,
                "This file already has surface map applied."),
                0, wx.wxALL, 15)
            local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
            local btnContinue = wx.wxButton(panel, 1001, "Continue")
            local btnRemap = wx.wxButton(panel, 1002, "Re-map and Continue")
            local btnCancel = wx.wxButton(panel, 1003, "Cancel")
            btnSizer:Add(btnContinue, 0, wx.wxRIGHT, 5)
            btnSizer:Add(btnRemap, 0, wx.wxRIGHT, 5)
            btnSizer:Add(btnCancel, 0)
            sizer:Add(btnSizer, 0, wx.wxALL + wx.wxALIGN_CENTER, 10)
            panel:SetSizer(sizer)
            sizer:Fit(dialog)
            dialog:Centre()

            local choice = "cancel"
            dialog:Connect(1001, wx.wxEVT_COMMAND_BUTTON_CLICKED, function() choice = "continue"; dialog:EndModal(0) end)
            dialog:Connect(1002, wx.wxEVT_COMMAND_BUTTON_CLICKED, function() choice = "remap"; dialog:EndModal(0) end)
            dialog:Connect(1003, wx.wxEVT_COMMAND_BUTTON_CLICKED, function() choice = "cancel"; dialog:EndModal(0) end)
            dialog:ShowModal()
            dialog:Destroy()

            if choice == "continue" then
                return true  -- Continue with already-mapped file
            elseif choice == "remap" then
                if not SurfaceMapOriginalFile then
                    wx.wxMessageBox("Original file path not available.\nPlease reload the original file manually.",
                                    "Surface Map Error", wx.wxOK + wx.wxICON_ERROR)
                    return false
                end
                -- Reload original and continue directly to processing (skip apply dialog)
                gcodeFile = SurfaceMapOriginalFile
            else
                return false  -- Cancel
            end
        else
            return true  -- Automated mode, just continue
        end
    else
        -- Store original file path for potential re-mapping
        SurfaceMapOriginalFile = gcodeFile

        -- Show dialog if interactive
        if not automated then
            local dialog = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Surface Map Available",
                                       wx.wxDefaultPosition, wx.wxSize(380, -1))
            local panel = wx.wxPanel(dialog, wx.wxID_ANY)
            local sizer = wx.wxBoxSizer(wx.wxVERTICAL)
            sizer:Add(wx.wxStaticText(panel, wx.wxID_ANY,
                "A surface map is available.\n\nApply Z compensation to this G-code?"),
                0, wx.wxALL, 15)

            local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
            local btnApply = wx.wxButton(panel, 1001, "Apply Map")
            local btnSkip = wx.wxButton(panel, 1002, "Skip")
            local btnCancel = wx.wxButton(panel, 1003, "Cancel")
            btnSizer:Add(btnApply, 0, wx.wxRIGHT, 5)
            btnSizer:Add(btnSkip, 0, wx.wxRIGHT, 5)
            btnSizer:Add(btnCancel, 0)
            sizer:Add(btnSizer, 0, wx.wxALL + wx.wxALIGN_CENTER, 10)
            panel:SetSizer(sizer)
            sizer:Fit(dialog)
            dialog:Centre()

            local choice = "cancel"
            dialog:Connect(1001, wx.wxEVT_COMMAND_BUTTON_CLICKED, function() choice = "apply"; dialog:EndModal(0) end)
            dialog:Connect(1002, wx.wxEVT_COMMAND_BUTTON_CLICKED, function() choice = "skip"; dialog:EndModal(0) end)
            dialog:Connect(1003, wx.wxEVT_COMMAND_BUTTON_CLICKED, function() choice = "cancel"; dialog:EndModal(0) end)
            dialog:ShowModal()
            dialog:Destroy()

            if choice == "skip" then return true end
            if choice == "cancel" then return false end
        end
    end

    -- Parse map file (format: XMIN=, XMAX=, XCOUNT=, YMIN=, YMAX=, YCOUNT=, Z=...)
    local xMin = tonumber(mapContent:match("XMIN=([%-%.%d]+)"))
    local xMax = tonumber(mapContent:match("XMAX=([%-%.%d]+)"))
    local xCount = tonumber(mapContent:match("XCOUNT=(%d+)"))
    local yMin = tonumber(mapContent:match("YMIN=([%-%.%d]+)"))
    local yMax = tonumber(mapContent:match("YMAX=([%-%.%d]+)"))
    local yCount = tonumber(mapContent:match("YCOUNT=(%d+)"))
    local zLine = mapContent:match("Z=([^\n]+)")

    local zValues = {}
    for z in zLine:gmatch("([%-%.%d]+)") do
        zValues[#zValues + 1] = tonumber(z)
    end

    -- Pre-calculate grid constants
    local xStep = (xMax - xMin) / (xCount - 1)
    local yStep = (yMax - yMin) / (yCount - 1)
    local xScale = 1 / xStep
    local yScale = 1 / yStep
    local poundVarX, poundVarY = GetFixOffsetVars()
    local workOffsetX = mc.mcCntlGetPoundVar(inst, poundVarX)
    local workOffsetY = mc.mcCntlGetPoundVar(inst, poundVarY)

    -- Calculate refZ at work origin (X0Y0) so that point has zero compensation
    local originMachX = math.max(xMin, math.min(xMax, workOffsetX))
    local originMachY = math.max(yMin, math.min(yMax, workOffsetY))
    local oxi = (originMachX - xMin) * xScale
    local oyi = (originMachY - yMin) * yScale
    local ox0, oy0 = math.floor(oxi), math.floor(oyi)
    local ox1 = math.min(ox0 + 1, xCount - 1)
    local oy1 = math.min(oy0 + 1, yCount - 1)
    ox0 = math.max(0, math.min(xCount - 1, ox0))
    oy0 = math.max(0, math.min(yCount - 1, oy0))
    local oxf, oyf = oxi - ox0, oyi - oy0
    local oz00 = zValues[oy0 * xCount + ox0 + 1]
    local oz10 = zValues[oy0 * xCount + ox1 + 1]
    local oz01 = zValues[oy1 * xCount + ox0 + 1]
    local oz11 = zValues[oy1 * xCount + ox1 + 1]
    local refZ = oz00 + (oz10 - oz00) * oxf + (oz01 - oz00) * oyf + (oz00 - oz10 - oz01 + oz11) * oxf * oyf

    -- Read entire G-code file
    local inFile, err = io.open(gcodeFile, "r")
    if not inFile then
        wx.wxMessageBox("Failed to read G-code file:\n" .. (err or gcodeFile),
                        "Surface Map Error", wx.wxOK + wx.wxICON_ERROR)
        return true
    end
    local content = inFile:read("*a")
    inFile:close()
    local lines = {}
    for line in content:gmatch("([^\n]*)\n?") do
        lines[#lines + 1] = line
    end

    -- Pre-scan for incompatible G-code features
    local issues = {}
    local arcCount, cycleCount, datumCount = 0, 0, 0
    for _, line in ipairs(lines) do
        local upper = line:upper()
        if upper:match("G[23][^0-9]") or upper:match("G[23]$") then arcCount = arcCount + 1 end
        if upper:match("G8[0-9]") then cycleCount = cycleCount + 1 end
        if upper:match("G5[4-9][^%d]") or upper:match("G5[4-9]$") or upper:match("G54%.1") then
            datumCount = datumCount + 1
        end
    end
    if arcCount > 0 then issues[#issues + 1] = arcCount .. " arc moves (G2/G3)" end
    if cycleCount > 0 then issues[#issues + 1] = cycleCount .. " canned cycles (G8x)" end
    if datumCount > 1 then issues[#issues + 1] = "work offset changes (G54-G59)" end

    if #issues > 0 then
        wx.wxMessageBox(
            "Cannot apply surface map - incompatible G-code:\n\n" ..
            "  - " .. table.concat(issues, "\n  - ") .. "\n\n" ..
            "Edit post processor to:\n" ..
            "  - Linearize arcs (set tolerance)\n" ..
            "  - Expand canned cycles\n" ..
            "  - Use single work offset",
            "Surface Map Error", wx.wxOK + wx.wxICON_ERROR)
        return true  -- Continue without surface map
    end

    -- Progress dialog
    local progress = wx.wxProgressDialog("Applying Surface Map", "Processing G-code...",
                                          #lines, wx.NULL,
                                          wx.wxPD_AUTO_HIDE + wx.wxPD_SMOOTH)

    -- Process G-code
    local output = {}
    local curX, curY, curZ = 0, 0, 0  -- Track programmed position
    local curAdjustedZ = 0  -- Track adjusted Z for G91 delta calculation
    local absolute = true
    local updateInterval = math.max(1, math.floor(#lines / 100))

    for i, line in ipairs(lines) do
        if i % updateInterval == 0 then
            progress:Update(i, string.format("Processing line %d / %d", i, #lines))
            wx.wxSafeYield()
        end

        local upper = line:upper()

        -- Track G90/G91
        if upper:match("G90") then absolute = true end
        if upper:match("G91") then absolute = false end

        -- Skip reference/machine coord moves (pass through unchanged)
        local skipLine = upper:match("G28") or upper:match("G30") or upper:match("G53")

        -- Quick check: skip if no X/Y/Z
        local hasCoord = upper:match("[XYZ]%-?%d")
        if skipLine or not hasCoord or upper:match("^%s*[%(;]") then
            output[#output + 1] = line
        else
            -- Parse coordinates
            local nx = line:match("[Xx]([%-]?%d*%.?%d+)")
            local ny = line:match("[Yy]([%-]?%d*%.?%d+)")
            local nz = line:match("[Zz]([%-]?%d*%.?%d+)")

            -- Calculate target position (absolute programmed position)
            local tx = absolute and (nx and tonumber(nx) or curX) or (curX + (tonumber(nx) or 0))
            local ty = absolute and (ny and tonumber(ny) or curY) or (curY + (tonumber(ny) or 0))
            local tz = absolute and (nz and tonumber(nz) or curZ) or (curZ + (tonumber(nz) or 0))

            -- Convert to machine coords and interpolate Z
            local mx = math.max(xMin, math.min(xMax, tx + workOffsetX))
            local my = math.max(yMin, math.min(yMax, ty + workOffsetY))

            local xi = (mx - xMin) * xScale
            local yi = (my - yMin) * yScale
            local x0, y0 = math.floor(xi), math.floor(yi)
            local x1 = math.min(x0 + 1, xCount - 1)
            local y1 = math.min(y0 + 1, yCount - 1)
            x0 = math.max(0, math.min(xCount - 1, x0))
            y0 = math.max(0, math.min(yCount - 1, y0))

            local xf, yf = xi - x0, yi - y0
            local z00 = zValues[y0 * xCount + x0 + 1]
            local z10 = zValues[y0 * xCount + x1 + 1]
            local z01 = zValues[y1 * xCount + x0 + 1]
            local z11 = zValues[y1 * xCount + x1 + 1]
            local surfaceZ = z00 + (z10 - z00) * xf + (z01 - z00) * yf + (z00 - z10 - z01 + z11) * xf * yf

            -- Calculate adjusted Z (absolute position with surface compensation)
            local adjustedZ = tz + (surfaceZ - refZ)

            -- Output Z: absolute in G90, delta in G91
            local outputZ = absolute and adjustedZ or (adjustedZ - curAdjustedZ)

            -- Update tracking
            curX, curY, curZ = tx, ty, tz
            curAdjustedZ = adjustedZ

            -- Modify line
            if nz then
                output[#output + 1] = line:gsub("([Zz])[%-]?%d*%.?%d+", "%1" .. string.format("%.4f", outputZ))
            elseif nx or ny then
                local cmt = line:find("[;(]")
                if cmt then
                    output[#output + 1] = line:sub(1, cmt - 1) .. string.format(" Z%.4f ", outputZ) .. line:sub(cmt)
                else
                    output[#output + 1] = line .. string.format(" Z%.4f", outputZ)
                end
            else
                output[#output + 1] = line
            end
        end
    end

    progress:Destroy()

    -- Write output file
    local outPath = profileDir .. "\\TempSurfaceMapped.tap"
    local outFile, err = io.open(outPath, "w")
    if not outFile then
        wx.wxMessageBox("Failed to write processed G-code:\n" .. (err or outPath),
                        "Surface Map Error", wx.wxOK + wx.wxICON_ERROR)
        return true  -- Continue with original file
    end
    outFile:write(table.concat(output, "\n"))
    outFile:close()

    -- Load processed file
    mc.mcCntlLoadGcodeFile(inst, outPath)
    mc.mcCntlSetLastError(inst, string.format("Surface map applied: %d lines processed", #lines))

    return true
end

function CycleStop()
    -- Check if machine was moving before stopping
    local notMovingStates = {
        [0] = true,    -- IDLE
        [1] = true,    -- HOLD
        [7] = true,    -- CONFIG
        [101] = true,  -- FRUN_FH (Feed Hold)
        [103] = true,  -- FRUN_PROBE_FH
        [105] = true,  -- FRUN_THREAD_FH
        [108] = true,  -- FRUN_MACROH (Macro Hold)
        [110] = true,  -- FRUN_SINGLE_BLOCK
        [113] = true,  -- FRUN_SINGLE_BLOCK_HOLD
        [199] = true,  -- FRUN_END
        [201] = true,  -- MRUN_FH (Feed Hold)
        [203] = true,  -- MRUN_PROBE_FH
        [205] = true,  -- MRUN_THREAD_FH
        [207] = true,  -- MRUN_MACROH (Macro Hold)
        [299] = true,  -- MRUN_END
    }

    local state = mc.mcCntlGetState(inst)
    local stillBefore = mc.mcCntlIsStill(inst)

    mc.mcCntlCycleStop(inst);
    mc.mcSpindleSetDirection(inst, 0);

    -- Save current line number before reset (reset rewinds to start)
    local currentLine = mc.mcCntlGetGcodeLineNbr(inst)

    -- Wait for cycle stop to take effect before reset
    wx.wxMilliSleep(50)
    -- A script can be running (e.g. waiting on a dialog) with the axes standing still
    local stayedStill = stillBefore == 1 and mc.mcCntlIsStill(inst) == 1
    local wasMoving = not notMovingStates[state] and not stayedStill
    mc.mcCntlMachineStateClear(inst)
    mc.mcCntlReset(inst)

    -- Restore line number so user can resume from where they stopped
    if currentLine > 0 then
        mc.mcCntlSetGcodeLineNbr(inst, currentLine)
    end

    -- If machine was moving when cycle stop was pressed, require re-homing
    if wasMoving then
        mc.mcAxisDerefAll(inst)
        mc.mcCntlSetLastError(inst, "Cycle Stop while moving - RE-HOME REQUIRED")
    else
        mc.mcCntlSetLastError(inst, "Cycle Stopped");
    end

    if(wait ~= nil) then
        wait = nil;
    end
end

-- Button Jog Mode Toggle() function
function ButtonJogModeToggle()
    local cont = mc.mcSignalGetHandle(inst, mc.OSIG_JOG_CONT)
    local inc = mc.mcSignalGetHandle(inst, mc.OSIG_JOG_INC)
    local mpg = mc.mcSignalGetHandle(inst, mc.OSIG_JOG_MPG)
    
    local isCont = mc.mcSignalGetState(cont) == 1
    
    mc.mcSignalSetState(cont, isCont and 0 or 1)
    mc.mcSignalSetState(inc, isCont and 1 or 0)
    mc.mcSignalSetState(mpg, 0)
end

-- Helper function for PLC-resumed coroutines
function RunWithPLC(func)
    wait = coroutine.create(func)
    coroutine.resume(wait)
end

function AllAxesHomed()
    return mc.mcAxisIsHomed(inst, mc.X_AXIS) == 1
       and mc.mcAxisIsHomed(inst, mc.Y_AXIS) == 1
       and mc.mcAxisIsHomed(inst, mc.Z_AXIS) == 1
end

-- Returns true if X, Y and Z are homed, otherwise tells the operator to press Home
function RequireHomed()
    if AllAxesHomed() then return true end

    local message = "Machine is not homed - press Home first"
    mc.mcCntlSetLastError(inst, message)
    wx.wxMessageBox(message, "Not Homed", wx.wxOK + wx.wxICON_WARNING)
    return false
end

-- Ref all axes: call with RunWithPLC(RefAllHome)
function RefAllHome()
    mc.mcAxisDerefAll(inst)  
    if mc.mcAxisHomeAll(inst) ~= mc.MERROR_NOERROR then
        mc.mcCntlSetLastError(inst, "Homing did not start - press Home again")
        return
    end

    -- The PLC resumes this only while Mach4 is idle, so normally once homing ends.
    -- Idle for 2 seconds without being homed means homing was stopped or failed.
    local startTime = os.clock()
    repeat
        coroutine.yield()
        local homed = AllAxesHomed()
        if not homed and os.clock() - startTime > 2 then
            mc.mcCntlSetLastError(inst, "Homing did not finish - press Home again")
            return
        end
    until homed

    mc.mcCntlGcodeExecuteWait(inst, "G53 G1 X0 Y0 Z0 F50")
    mc.mcCntlMachineStateClear(inst)
    mc.mcCntlReset(inst)
end

-- Go To Work Zero() function.
function GoToWorkZero()
    if not RequireHomed() then return end
    mc.mcCntlMdiExecute(inst, "G00 X0 Y0")--Without Z moves
    --mc.mcCntlMdiExecute(inst, "G00 G53 Z0\nG00 X0 Y0 A0\nG00 Z0")--With Z moves
end

-- Set Feed Rate Override
function SetFRO(value)
    mc.mcCntlSetFRO(inst, value)
    scr.SetProperty("slideFRO", "Value", tostring(value))
end

-- Set Rapid Rate Override
function SetRRO(value)
    mc.mcCntlSetRRO(inst, value)
    scr.SetProperty("slideRRO", "Value", tostring(value))
end

-- Set Spindle Rate Override
function SetSRO(value)
    mc.mcSpindleSetOverride(inst, value)
    scr.SetProperty("slideSRO", "Value", tostring(value))
end

-- Helper function for Run From Here functionality
function RunFromHere()
    local selectedLine = mc.mcCntlGetGcodeLineNbr(inst)

    -- If at beginning, no need for run-from-here
    if selectedLine <= 1 then
        return false  -- Continue with normal cycle start
    end

    -- Read file directly for fast line access
    local filePath = mc.mcCntlGetGcodeFileName(inst)
    local lines = {}
    local file = io.open(filePath, "r")
    if file then
        for line in file:lines() do
            lines[#lines + 1] = line
        end
        file:close()
    else
        -- Fallback to API if file can't be opened
        local totalLines = mc.mcCntlGetGcodeLineCount(inst)
        for i = 0, totalLines - 1 do
            lines[i + 1] = mc.mcCntlGetGcodeLine(inst, i) or ""
        end
    end

    -- Check if we're in a canned cycle and find safe line
    local safeLine = selectedLine  -- 1-indexed for our table
    local adjustmentWarning = nil

    -- Simple scan backwards for canned cycle
    for i = selectedLine - 1, 1, -1 do
        local line = lines[i]
        if line then
            local cleanLine = line:gsub("%(.*%)", ""):gsub(";.*", ""):upper()
            if cleanLine:match("G8[1-9]") then
                -- Found start of canned cycle, use this line
                safeLine = i
                adjustmentWarning = string.format("Starting from line %d (canned cycle start)", i)
                break
            elseif cleanLine:match("G80") then
                -- Found cycle cancel before finding start, we're safe
                break
            end
        end
    end

    -- An arc line without its own G2/G3 needs the earlier line that set it
    local function stripComments(line)
        return (line:gsub("%(.-%)", ""):gsub(";.*", ""):upper())
    end
    local startLine = safeLine + 1  -- 1-indexed for our table
    if stripComments(lines[startLine] or ""):match("[IJK]") then
        while startLine > 1 and not stripComments(lines[startLine]):match("G0*[0-3]%f[%D]") do
            startLine = startLine - 1
        end
        if startLine ~= safeLine + 1 then
            safeLine = startLine - 1
            adjustmentWarning = string.format("Starting from line %d instead (arc command)", startLine)
        end
    end

    -- Collect machine state from gcode
    local state = {
        x = nil, y = nil, z = nil,
        zAtMachineHeight = false,  -- true if the last Z move was G53 (tool is clear of the part)
        tool = nil,
        spindleSpeed = nil,
        spindleDir = nil,
        feedRate = nil,
        coolant = nil,
        workOffset = nil
    }

    -- Scan backwards to collect state
    for i = safeLine, 1, -1 do
        local line = lines[i]
        if line then
            local cleanLine = line:gsub("%(.*%)", ""):gsub(";.*", ""):upper()

            -- Tool change
            if not state.tool then
                local tool = cleanLine:match("T(%d+)")
                if tool then state.tool = tonumber(tool) end
            end

            -- Spindle
            if not state.spindleSpeed then
                local speed = cleanLine:match("S(%d+)")
                if speed then state.spindleSpeed = tonumber(speed) end
            end

            -- %f[%D] ends the number, so M30 is not read as M3
            if not state.spindleDir then
                local code = cleanLine:match("M0*([345])%f[%D]")
                if code then state.spindleDir = "M" .. code end
            end

            -- Coolant
            if not state.coolant then
                local code = cleanLine:match("M0*([789])%f[%D]")
                if code then state.coolant = "M" .. code end
            end

            -- Feed rate
            if not state.feedRate then
                local feed = cleanLine:match("F(%d+%.?%d*)")
                if feed then state.feedRate = tonumber(feed) end
            end

            -- Work offset
            if not state.workOffset and cleanLine:match("G5[4-9]") then
                state.workOffset = cleanLine:match("(G5[4-9])")
            end

            -- Positions
            local x = cleanLine:match("X(%-?%d+%.?%d*)")
            local y = cleanLine:match("Y(%-?%d+%.?%d*)")
            local z = cleanLine:match("Z(%-?%d+%.?%d*)")

            if x and not state.x then state.x = tonumber(x) end
            if y and not state.y then state.y = tonumber(y) end
            if z and not state.z and not state.zAtMachineHeight then
                if cleanLine:match("G53") then
                    state.zAtMachineHeight = true
                else
                    state.z = tonumber(z)
                end
            end

            -- Stop if we hit M30 or M2
            if cleanLine:match("M30") or cleanLine:match("M2%s") or cleanLine:match("M2$") then
                break
            end
        end
    end

    state.spindleDir = state.spindleDir or "M5"
    state.coolant = state.coolant or "M9"

    -- The program loads its own tool when starting on a tool change line
    if (lines[safeLine + 1] or ""):gsub("%(.*%)", ""):upper():match("M0*6%f[%D]") then
        state.tool = nil
    end

    -- Build preview message (use cached lines table, +1 for 0-indexed to 1-indexed)
    local selectedContent = lines[selectedLine + 1] or ""
    local message = string.format("Run from line %d?\n────────────────\nSelected: %s\n",
                                 selectedLine + 1, selectedContent)

    if adjustmentWarning then
        message = message .. "\n⚠ " .. adjustmentWarning .. "\n"
    end

    message = message .. "\nMachine will be prepared with:\n"

    if state.tool then
        message = message .. string.format("• Tool: T%d\n", state.tool)
    end

    if state.spindleDir ~= "M5" and state.spindleSpeed then
        message = message .. string.format("• Spindle: S%d %s\n", state.spindleSpeed, state.spindleDir)
    end

    if state.workOffset then
        message = message .. string.format("• Work Offset: %s\n", state.workOffset)
    end

    if state.zAtMachineHeight then
        message = message .. "• Position: Z stays at the top, the program moves it down\n"
    elseif state.x and state.y and state.z then
        message = message .. string.format("• Position: X%.4f Y%.4f Z%.4f\n", state.x, state.y, state.z)
    else
        message = message .. "• Position: ERROR - Missing coordinate data\n"
    end

    if state.coolant ~= "M9" then
        message = message .. string.format("• Coolant: %s\n", state.coolant)
    end

    -- Show first dialog
    local dialog = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Run From Here",
                              wx.wxDefaultPosition, wx.wxDefaultSize)

    local panel = wx.wxPanel(dialog, wx.wxID_ANY)
    local sizer = wx.wxBoxSizer(wx.wxVERTICAL)

    local text = wx.wxStaticText(panel, wx.wxID_ANY, message)
    sizer:Add(text, 0, wx.wxALL, 15)

    sizer:AddSpacer(10)  -- Add some space between text and buttons

    -- Button sizer
    local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    local runBtn = wx.wxButton(panel, wx.wxID_ANY, "Run From Here")
    local beginBtn = wx.wxButton(panel, wx.wxID_ANY, "Start from Beginning")
    local cancelBtn = wx.wxButton(panel, wx.wxID_CANCEL, "Cancel")

    -- Set up button handlers
    runBtn:Connect(wx.wxEVT_COMMAND_BUTTON_CLICKED, function(event)
        dialog:EndModal(1)  -- Return 1 for Run From Here
    end)

    beginBtn:Connect(wx.wxEVT_COMMAND_BUTTON_CLICKED, function(event)
        dialog:EndModal(2)  -- Return 2 for Start from Beginning
    end)

    runBtn:SetDefault()
    btnSizer:Add(runBtn, 0, wx.wxALL, 5)
    btnSizer:Add(beginBtn, 0, wx.wxALL, 5)
    btnSizer:Add(cancelBtn, 0, wx.wxALL, 5)

    sizer:Add(btnSizer, 0, wx.wxALIGN_CENTER + wx.wxALL, 15)

    panel:SetSizerAndFit(sizer)
    dialog:SetClientSize(panel:GetSize())
    dialog:Centre()

    local result = dialog:ShowModal()
    dialog:Destroy()

    if result == wx.wxID_CANCEL then
        return true  -- Cancel cycle start
    elseif result == 2 then
        -- Start from beginning
        mc.mcCntlSetGcodeLineNbr(inst, 0)
        return false  -- Continue with normal cycle start
    end

    -- Check for missing critical data
    if not state.zAtMachineHeight and not (state.x and state.y and state.z) then
        wx.wxMessageBox("Cannot run from here: Missing position data in gcode",
                       "Run From Here Error", wx.wxOK + wx.wxICON_ERROR)
        return true  -- Cancel
    end

    -- Start non-blocking execution via coroutine
    -- Coroutine will handle all moves and final cycle start
    RunWithPLC(function()
        RunFromHereExecute(state, safeLine)
    end)

    return true  -- Tell CycleStart to NOT proceed (coroutine handles cycle start)
end

-- Non-blocking Run From Here execution (runs via PLC coroutine)
-- Uses yield at start to return control to UI, then blocking calls after
function RunFromHereExecute(state, safeLine)
    local inst = mc.mcGetInstance()

    mc.mcCntlSetLastError(inst, "Preparing Run From Here...")

    -- Yield once to return control to UI before starting sequence
    mc.mcCntlGcodeExecute(inst, "G4 P0.01")  -- Tiny dwell to trigger state change
    coroutine.yield()

    -- Now execute the setup sequence (blocking calls OK after yield)
    -- 1. Move to safe Z
    mc.mcCntlGcodeExecuteWait(inst, "G53 G0 Z0")

    -- 2. Tool change if needed
    if state.tool and state.tool ~= mc.mcToolGetCurrent(inst) then
        local rc = mc.mcCntlGcodeExecuteWait(inst, string.format("T%d M6", state.tool))
        if rc ~= mc.MERROR_NOERROR or mc.mcToolGetCurrent(inst) ~= state.tool then
            mc.mcCntlSetLastError(inst, "Run From Here stopped - tool change failed")
            return
        end
    end
    if state.tool then
        mc.mcCntlGcodeExecuteWait(inst, string.format("G43 H%d", state.tool))
    end

    -- 3. Set work offset and modes
    local setupCmd = "G90 G94 G17"
    if state.workOffset then
        setupCmd = setupCmd .. " " .. state.workOffset
    end
    mc.mcCntlGcodeExecuteWait(inst, setupCmd)

    -- 4. Start spindle
    if state.spindleSpeed and state.spindleDir ~= "M5" then
        mc.mcCntlGcodeExecuteWait(inst, string.format("S%d %s", state.spindleSpeed, state.spindleDir))
        mc.mcCntlGcodeExecuteWait(inst, "G4 P2")  -- 2 second spindle ramp
        local hAtSpeed = mc.mcSignalGetHandle(inst, mc.ISIG_INPUT13)
        if mc.mcSignalGetState(hAtSpeed) ~= 1 then
            mc.mcSpindleSetDirection(inst, 0)
            mc.mcCntlSetLastError(inst, "Run From Here stopped - spindle not at speed")
            return
        end
    end

    -- 5. Start coolant
    if state.coolant ~= "M9" then
        mc.mcCntlGcodeExecuteWait(inst, state.coolant)
    end

    -- 6. Move to XY position
    if state.x and state.y then
        mc.mcCntlGcodeExecuteWait(inst, string.format("G0 X%.4f Y%.4f", state.x, state.y))
    end

    -- 7-8. Lower Z, unless the program does it
    if not state.zAtMachineHeight and not RunFromHerePlunge(state) then
        mc.mcCntlGcodeExecuteWait(inst, "M5 M9")
        mc.mcCntlSetLastError(inst, "Run From Here aborted")
        return
    end

    -- 9. Set feed mode and feed rate
    local feedCmd = "G1"
    if state.feedRate then
        feedCmd = string.format("G1 F%.1f", state.feedRate)
    end
    mc.mcCntlGcodeExecuteWait(inst, feedCmd)

    -- 10. Jump to line and start cycle
    mc.mcCntlSetGcodeLineNbr(inst, safeLine)
    mc.mcCntlSetLastError(inst, string.format("Starting from line %d", safeLine + 1))
    mc.mcCntlCycleStart(inst)
end

-- Ask how to lower Z to the program height. Returns false if the operator aborts
function RunFromHerePlunge(state)
    -- 7. Show plunge confirmation dialog
    local currentZ = mc.mcAxisGetPos(inst, mc.Z_AXIS)
    local plungeMsg = string.format(
        "Ready to Start Program\n────────────────────\n\n" ..
        "Machine positioned at:\n" ..
        "X%.4f Y%.4f\n" ..
        "Current Z: %.4f\n\n" ..
        "Program Z height: %.4f\n\n" ..
        "Choose how to proceed:",
        state.x, state.y, currentZ, state.z
    )

    local plungeDlg = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Ready to Start",
                                  wx.wxDefaultPosition, wx.wxDefaultSize)

    local plungePanel = wx.wxPanel(plungeDlg, wx.wxID_ANY)
    local plungeSizer = wx.wxBoxSizer(wx.wxVERTICAL)

    local plungeText = wx.wxStaticText(plungePanel, wx.wxID_ANY, plungeMsg)
    plungeSizer:Add(plungeText, 0, wx.wxALL, 15)
    plungeSizer:AddSpacer(10)

    local plungeBtnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    local plungeBtn = wx.wxButton(plungePanel, wx.wxID_ANY, "Plunge and Start")
    local currentBtn = wx.wxButton(plungePanel, wx.wxID_ANY, "Start at Current Z")
    local abortBtn = wx.wxButton(plungePanel, wx.wxID_CANCEL, "Abort")

    plungeBtn:Connect(wx.wxEVT_COMMAND_BUTTON_CLICKED, function(event)
        plungeDlg:EndModal(1)
    end)
    currentBtn:Connect(wx.wxEVT_COMMAND_BUTTON_CLICKED, function(event)
        plungeDlg:EndModal(2)
    end)

    plungeBtn:SetDefault()
    plungeBtnSizer:Add(plungeBtn, 0, wx.wxALL, 5)
    plungeBtnSizer:Add(currentBtn, 0, wx.wxALL, 5)
    plungeBtnSizer:Add(abortBtn, 0, wx.wxALL, 5)

    plungeSizer:Add(plungeBtnSizer, 0, wx.wxALIGN_CENTER + wx.wxALL, 15)

    plungePanel:SetSizerAndFit(plungeSizer)
    plungeDlg:SetClientSize(plungePanel:GetSize())
    plungeDlg:Centre()

    local plungeResult = plungeDlg:ShowModal()
    plungeDlg:Destroy()

    if plungeResult == wx.wxID_CANCEL then
        return false
    end

    -- 8. Move to Z position (only if user chose to plunge)
    if plungeResult == 1 then
        mc.mcCntlSetLastError(inst, string.format("Plunging to Z%.4f", state.z))
        mc.mcCntlGcodeExecuteWait(inst, string.format("G1 Z%.4f F30", state.z))
    else
        mc.mcCntlSetLastError(inst, "Starting at current Z height")
    end
    return true
end

function CycleStart()
    -- Add error handling wrapper
    local status, err = pcall(function()
        local tab = scr.GetProperty("MainTabs", "Current Tab") or ""
        local tabG_Mdione = scr.GetProperty("nbGCodeMDI1", "Current Tab") or ""
        local tabG_Mditwo = scr.GetProperty("nbGCodeMDI2", "Current Tab") or ""
        local state = mc.mcCntlGetState(inst)

        -- Skip all checks if already running (e.g., paused or single block mode)
        -- States 100-199 = File Run, 200-299 = MDI Run (probing, tool changes)
        if state >= 100 and state < 300 then
            mc.mcCntlCycleStart(inst)
            return
        end

        if not RequireHomed() then return end

        -- Check work offset mismatch (only for main tab, not MDI)
        local tabNum = tonumber(tab) or -1
        local tabG_MdioneNum = tonumber(tabG_Mdione) or -1
        local tabG_MditwoNum = tonumber(tabG_Mditwo) or -1

        -- Only check if we're about to run a gcode file (not MDI)
        if not (tabNum == 0 and tabG_MdioneNum == 1) and
           not (tabNum == 5 and tabG_MditwoNum == 1) then

            local filePath = mc.mcCntlGetGcodeFileName(inst)
            if filePath and filePath ~= "" then
                -- Check if G68 is active
                local g68Active = (mc.mcCntlGetPoundVar(inst, 4016) == 68)

                -- Get current machine work offset
                local currentOffset = mc.mcCntlGetPoundVar(inst, 4014)
                local currentOffsetString = ""
                if currentOffset >= 54 and currentOffset <= 59 then
                    currentOffsetString = string.format("G%.0f", currentOffset)
                elseif currentOffset == 54.1 then
                    local pval = mc.mcCntlGetPoundVar(inst, mc.SV_BUFP)
                    currentOffsetString = string.format("G54.1 P%.0f", pval)
                end

                local gcodeOffset = nil
                local usesG18orG19 = false

                -- Scan first 30 lines for work offset (use API for small scan)
                local totalLines = mc.mcCntlGetGcodeLineCount(inst)
                local linesToScan = math.min(30, totalLines)
                for i = 0, linesToScan - 1 do
                    local line = mc.mcCntlGetGcodeLine(inst, i)
                    if line and not gcodeOffset then
                        line = line:gsub("%(.*%)", ""):gsub(";.*", ""):upper()
                        -- Check for G54-G59
                        local g5x = line:match("G5[4-9]")
                        if g5x and not line:match("G5[4-9]%.") then
                            gcodeOffset = g5x
                        end
                        -- Check for G54.1 Pxx
                        local g54p = line:match("G54%.1%s*P(%d+)")
                        if g54p then
                            gcodeOffset = "G54.1 P" .. g54p
                        end
                    end
                end

                -- Only scan for G18/G19 if G68 is active (read file directly for speed)
                if g68Active then
                    local file = io.open(filePath, "r")
                    if file then
                        local content = file:read("*all")
                        file:close()
                        -- Remove comments and search for G18/G19
                        content = content:gsub("%(.-%)",""):gsub(";[^\n]*",""):upper()
                        if content:match("G18") or content:match("G19") then
                            usesG18orG19 = true
                        end
                    end
                end

                -- Check for G68 with G18/G19 incompatibility
                if usesG18orG19 then
                    local rotation = mc.mcCntlGetPoundVar(inst, mc.SV_ROTATION)
                    local message = string.format(
                        "⚠ G68 Rotation Incompatible!\n\n" ..
                        "G68 rotation (%.2f°) is currently active,\n" ..
                        "but this program uses G18 or G19 plane selection.\n\n" ..
                        "G68 only works with G17 (XY plane).\n\n" ..
                        "Please cancel G68 rotation before running this program.",
                        rotation
                    )

                    wx.wxMessageBox(message, "G68 Plane Error",
                                   wx.wxOK + wx.wxICON_ERROR)
                    return  -- Cancel cycle start
                end

                -- Check for mismatch
                if gcodeOffset and gcodeOffset ~= currentOffsetString then
                    local message = string.format(
                        "⚠ Work Offset Mismatch Detected!\n\n" ..
                        "GCode file uses: %s\n" ..
                        "Machine is set to: %s\n\n" ..
                        "This may cause the part to be machined in the wrong location.\n\n" ..
                        "Do you want to continue anyway?",
                        gcodeOffset, currentOffsetString
                    )

                    local result = wx.wxMessageBox(message, "Work Offset Warning",
                                                  wx.wxYES_NO + wx.wxICON_WARNING + wx.wxNO_DEFAULT)

                    if result == wx.wxNO then
                        return  -- Cancel cycle start
                    end
                    -- If YES, continue with the cycle start
                end
            end
        end

        -- Check override values
        local fro = mc.mcCntlGetFRO(inst) or 100
        local rro = mc.mcCntlGetRRO(inst) or 100
        local sro = (mc.mcSpindleGetOverride(inst) or 1) * 100

        -- Ensure values are valid numbers and round them
        fro = math.floor(tonumber(fro) or 100)
        rro = math.floor(tonumber(rro) or 100)
        sro = math.floor(tonumber(sro) or 100)

        -- If any override is not at 100%, show warning dialog
        if fro ~= 100 or rro ~= 100 or sro ~= 100 then
            local message = string.format(
                "Warning: Overrides are not at 100%%\n\n" ..
                "Feed Rate Override: %d%%\n" ..
                "Rapid Rate Override: %d%%\n" ..
                "Spindle Rate Override: %d%%\n\n" ..
                "Continue with current values?\n" ..
                "YES = Continue as-is\n" ..
                "NO = Set to 100%% and continue\n" ..
                "CANCEL = Abort",
                fro, rro, sro
            )

            local result = wx.wxMessageBox(message, "Override Warning", 
                                          wx.wxYES_NO + wx.wxCANCEL + wx.wxICON_WARNING)
            
            if result == wx.wxYES then
                -- Continue with current overrides
            elseif result == wx.wxNO then
                SetFRO(100)
                SetRRO(100)
                SetSRO(100)
            else
                return  -- Cancel
            end
        end

        -- Check for surface map and offer to apply Z compensation
        -- DISABLED: Surface map feature is currently broken
        -- local shouldContinue, mapResult = ApplySurfaceMap(false)  -- false = show dialog
        -- if not shouldContinue then
        --     return  -- User cancelled
        -- end

        -- Check for Run From Here AFTER all safety checks
        -- Only for gcode files, not MDI
        if not (tabNum == 0 and tabG_MdioneNum == 1) and
           not (tabNum == 5 and tabG_MditwoNum == 1) then
            local runFromHereResult = RunFromHere()
            if runFromHereResult == true then
                return  -- User cancelled
            end
            -- If false, continue with cycle start (either from beginning or after setup)
        end

        -- Check for laser-only G-code (T91) and offer conversion
        -- Only for gcode files, not MDI
        if not (tabNum == 0 and tabG_MdioneNum == 1) and
           not (tabNum == 5 and tabG_MditwoNum == 1) then
            local laserResult = CheckAndConvertLaserGCode()
            if laserResult == nil then
                return  -- User cancelled
            elseif laserResult == true then
                -- File was converted and loaded, now start it
                mc.mcCntlCycleStart(inst)
                return
            end
            -- If false, continue with normal cycle start
        end

        -- Tab numbers already parsed earlier for work offset check

        if tabNum == 0 and tabG_MdioneNum == 1 then
            scr.ExecMdi('mdi1')
        elseif tabNum == 5 and tabG_MditwoNum == 1 then
            scr.ExecMdi('mdi2')
        else
            mc.mcCntlCycleStart(inst)
        end
    end)
    
    if not status then
        mc.mcCntlSetLastError(inst, "CycleStart error: " .. tostring(err))
    end
end

-- Simplified cycle start for GCode only (no MDI check) - used by ProcessDeferredGCode
function CycleStartGCode()
    local inst = mc.mcGetInstance()
    local state = mc.mcCntlGetState(inst)

    -- If already running, just continue
    if state >= 100 and state < 200 then
        mc.mcCntlCycleStart(inst)
        return
    end

    if not RequireHomed() then return end

    -- Always run GCode, never MDI
    mc.mcCntlCycleStart(inst)
end

-- Check if G-code file uses T91 (laser) and convert those sections for laser operation
-- Returns: true if conversion was done and file was loaded, false otherwise, nil if user cancelled
function CheckAndConvertLaserGCode()
    local inst = mc.mcGetInstance()
    local filePath = mc.mcCntlGetGcodeFileName(inst)

    if not filePath or filePath == "" then
        return false
    end

    -- Check if this is already a converted laser file (by filename or path)
    local fileName = filePath:match("([^\\]+)$") or ""
    if fileName:match("^laser_converted") or filePath:match("\\VectorGCode\\") then
        -- Already converted - just run it
        return false
    end

    -- Read the entire file
    local file = io.open(filePath, "r")
    if not file then
        return false
    end
    local content = file:read("*all")
    file:close()

    -- Check if file already has laser vector mode markers
    if content:match("LASER VECTOR MODE ENABLED") or content:match("M2004") then
        -- Already has laser commands - just run it
        return false
    end

    -- Scan for tool commands (T followed by digits)
    -- Remove comments first for accurate scanning
    local cleanContent = content:gsub("%(.-%)",""):gsub(";[^\n]*","")

    local toolsFound = {}
    for tool in cleanContent:gmatch("T(%d+)") do
        local toolNum = tonumber(tool)
        if toolNum then
            toolsFound[toolNum] = true
        end
    end

    -- Check if T91 is used anywhere
    local hasT91 = toolsFound[91] == true
    if not hasT91 then
        return false
    end

    -- Count other tools for dialog message
    local otherTools = {}
    for toolNum, _ in pairs(toolsFound) do
        if toolNum ~= 91 then
            table.insert(otherTools, "T" .. toolNum)
        end
    end
    table.sort(otherTools)

    -- Build dialog message
    local infoMessage
    if #otherTools == 0 then
        infoMessage = "This G-code file uses T91 (Laser).\n\n" ..
            "The file will be converted for laser vector mode:\n" ..
            "• Laser ON after Z plunges complete\n" ..
            "• Laser OFF before Z retracts\n\n" ..
            "Enter desired laser power percentage:"
    else
        infoMessage = "This G-code file uses T91 (Laser) along with:\n" ..
            table.concat(otherTools, ", ") .. "\n\n" ..
            "Only T91 sections will be converted for laser:\n" ..
            "• Laser ON after Z plunges (T91 only)\n" ..
            "• Laser OFF before Z retracts or tool change\n\n" ..
            "Enter desired laser power percentage:"
    end

    -- Show laser power dialog
    local dlg = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Laser Vector Mode",
                            wx.wxDefaultPosition, wx.wxSize(380, -1))
    local panel = wx.wxPanel(dlg, wx.wxID_ANY)
    local sizer = wx.wxBoxSizer(wx.wxVERTICAL)

    -- Info text
    local infoText = wx.wxStaticText(panel, wx.wxID_ANY, infoMessage)
    infoText:Wrap(350)
    sizer:Add(infoText, 0, wx.wxALL + wx.wxEXPAND, 10)

    -- Power input row
    local powerSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    local powerLabel = wx.wxStaticText(panel, wx.wxID_ANY, "Laser Power:")
    local powerInput = wx.wxTextCtrl(panel, wx.wxID_ANY, "50",
                                     wx.wxDefaultPosition, wx.wxSize(60, -1))
    local percentLabel = wx.wxStaticText(panel, wx.wxID_ANY, "%")
    powerSizer:Add(powerLabel, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxRIGHT, 8)
    powerSizer:Add(powerInput, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxRIGHT, 4)
    powerSizer:Add(percentLabel, 0, wx.wxALIGN_CENTER_VERTICAL)
    sizer:Add(powerSizer, 0, wx.wxALL + wx.wxALIGN_CENTER, 10)

    -- Buttons
    local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    local btnConvert = wx.wxButton(panel, wx.wxID_OK, "Convert && Run")
    local btnSkip = wx.wxButton(panel, wx.wxID_NO, "Run Without Changes")
    local btnCancel = wx.wxButton(panel, wx.wxID_CANCEL, "Cancel")
    btnSizer:Add(btnConvert, 0, wx.wxRIGHT, 8)
    btnSizer:Add(btnSkip, 0, wx.wxRIGHT, 8)
    btnSizer:Add(btnCancel, 0)
    sizer:Add(btnSizer, 0, wx.wxALL + wx.wxALIGN_CENTER, 10)

    panel:SetSizer(sizer)
    sizer:Fit(dlg)
    dlg:Centre(wx.wxBOTH)

    -- Focus on power input
    powerInput:SetFocus()
    powerInput:SetSelection(-1, -1)

    local result = dlg:ShowModal()
    local powerPercent = tonumber(powerInput:GetValue())
    dlg:Destroy()

    if result == wx.wxID_CANCEL then
        return nil  -- User cancelled entirely
    end

    if result == wx.wxID_NO then
        return false  -- User wants to run without laser conversion
    end

    -- Validate power
    if not powerPercent or powerPercent < 1 or powerPercent > 100 then
        wx.wxMessageBox("Invalid power percentage. Must be 1-100.",
                       "Laser Error", wx.wxOK + wx.wxICON_ERROR)
        return nil
    end

    -- Convert the G-code
    local convertedContent = ConvertGCodeForLaser(content, powerPercent)

    if not convertedContent then
        wx.wxMessageBox("Failed to convert G-code for laser operation.",
                       "Laser Error", wx.wxOK + wx.wxICON_ERROR)
        return nil
    end

    -- Generate temp filename based on original
    local baseName = fileName:match("(.+)%.[^.]+$") or fileName
    local tempPath = string.format("C:\\Mach4Hobby\\Laser_Files\\VectorGCode\\laser_converted_%s.nc", baseName)

    -- Ensure directory exists
    os.execute("cmd /c mkdir \"C:\\Mach4Hobby\\Laser_Files\\VectorGCode\" 2>NUL")

    local outFile = io.open(tempPath, "w")
    if not outFile then
        wx.wxMessageBox("Failed to create converted laser file.",
                       "Laser Error", wx.wxOK + wx.wxICON_ERROR)
        return nil
    end
    outFile:write(convertedContent)
    outFile:close()

    -- Load the converted file
    mc.mcCntlCloseGCodeFile(inst)
    mc.mcCntlLoadGcodeFile(inst, tempPath)
    mc.mcCntlSetLastError(inst, string.format("Laser mode: %.0f%% power - T91 sections converted", powerPercent))

    return true
end

-- Convert G-code content for laser vector mode
-- Inserts M62 P9 (laser ON) after Z reaches cutting depth, M63 P9 (laser OFF) before retracts
-- Only modifies sections where T91 is the active tool
function ConvertGCodeForLaser(content, powerPercent)
    local LASER_GATE = 9  -- Output number for laser gate
    local PWM_FREQ = 3000  -- Hz

    local lines = {}
    for line in content:gmatch("[^\r\n]+") do
        table.insert(lines, line)
    end

    local output = {}
    local currentZ = 999  -- Start high (assume retracted)
    local laserOn = false
    local headerInserted = false
    local pendingZMoves = {}  -- Buffer Z moves to find final Z before XY
    local currentTool = 0  -- Track current tool number
    local laserToolActive = false  -- True when T91 is the active tool

    -- Helper to extract Z value from a line
    local function getZValue(line)
        local cleanLine = line:gsub("%(.-%)",""):gsub(";.*",""):upper()
        local z = cleanLine:match("Z([%-]?%d*%.?%d+)")
        return z and tonumber(z) or nil
    end

    -- Helper to check if line has XY movement
    local function hasXYMove(line)
        local cleanLine = line:gsub("%(.-%)",""):gsub(";.*",""):upper()
        return cleanLine:match("[XY][%-]?%d*%.?%d+") ~= nil
    end

    -- Helper to check if line is Z-only move (no X or Y)
    local function isZOnlyMove(line)
        local cleanLine = line:gsub("%(.-%)",""):gsub(";.*",""):upper()
        local hasZ = cleanLine:match("Z[%-]?%d*%.?%d+")
        local hasX = cleanLine:match("X[%-]?%d*%.?%d+")
        local hasY = cleanLine:match("Y[%-]?%d*%.?%d+")
        return hasZ and not hasX and not hasY
    end

    -- Helper to extract tool number from a line
    local function getToolNumber(line)
        local cleanLine = line:gsub("%(.-%)",""):gsub(";.*",""):upper()
        local tool = cleanLine:match("T(%d+)")
        return tool and tonumber(tool) or nil
    end

    -- Helper to check if line has M6 tool change
    local function hasToolChange(line)
        local cleanLine = line:gsub("%(.-%)",""):gsub(";.*",""):upper()
        return cleanLine:match("M0?6[^0-9]") or cleanLine:match("M0?6$")
    end

    -- Insert laser setup header
    local function insertLaserHeader()
        if headerInserted then return end
        headerInserted = true

        table.insert(output, "(--- LASER VECTOR MODE ENABLED ---)")
        table.insert(output, string.format("M2003 (LASER_VECTOR_PWM_PERCENTAGE=%.1f)", powerPercent))
        table.insert(output, string.format("M2003 (LASER_VECTOR_FREQUENCY=%d)", PWM_FREQ))
        table.insert(output, "M2004 (Enable Laser Vector Mode)")
        table.insert(output, "(--- END LASER SETUP ---)")
        table.insert(output, "")
    end

    -- Turn laser off helper
    local function turnLaserOff(reason)
        if laserOn then
            table.insert(output, string.format("M63 P%d (Laser OFF - %s)", LASER_GATE, reason))
            laserOn = false
        end
    end

    -- Process lines
    for i, line in ipairs(lines) do
        local cleanLine = line:gsub("%(.-%)",""):gsub(";.*",""):upper()
        local zVal = getZValue(line)
        local hasXY = hasXYMove(line)
        local isZOnly = isZOnlyMove(line)
        local toolNum = getToolNumber(line)
        local isToolChange = hasToolChange(line)

        -- Track tool changes
        if toolNum then
            -- Tool number specified - this is a tool select (T## before M6)
            -- or could be T## M6 on same line
            if isToolChange then
                -- T## M6 on same line - tool is changing now
                turnLaserOff("tool change")
                -- Flush pending Z moves
                for _, pendingLine in ipairs(pendingZMoves) do
                    table.insert(output, pendingLine)
                end
                pendingZMoves = {}

                currentTool = toolNum
                laserToolActive = (toolNum == 91)

                -- Insert laser header before first T91 usage
                if laserToolActive and not headerInserted then
                    insertLaserHeader()
                end

                table.insert(output, line)
            else
                -- Just T## without M6 - tool select, change happens on next M6
                -- Store it but don't activate yet
                table.insert(output, line)
                -- Track the pending tool for when M6 comes
                currentTool = toolNum
            end
        elseif isToolChange then
            -- M6 without T## on this line - use previously selected tool
            turnLaserOff("tool change")
            -- Flush pending Z moves
            for _, pendingLine in ipairs(pendingZMoves) do
                table.insert(output, pendingLine)
            end
            pendingZMoves = {}

            laserToolActive = (currentTool == 91)

            -- Insert laser header before first T91 usage
            if laserToolActive and not headerInserted then
                insertLaserHeader()
            end

            table.insert(output, line)
        elseif not laserToolActive then
            -- Not in laser tool section - just pass through
            -- Flush any pending Z moves first
            for _, pendingLine in ipairs(pendingZMoves) do
                table.insert(output, pendingLine)
            end
            pendingZMoves = {}
            table.insert(output, line)
        else
            -- Laser tool is active - apply laser logic

            -- Handle Z-only moves (potential plunge or retract sequences)
            if isZOnly and zVal then
                if zVal > currentZ then
                    -- Z is going UP (retract) - turn laser OFF before this move
                    turnLaserOff("before retract")
                    -- Flush any pending Z moves first
                    for _, pendingLine in ipairs(pendingZMoves) do
                        table.insert(output, pendingLine)
                    end
                    pendingZMoves = {}
                    table.insert(output, line)
                    currentZ = zVal
                else
                    -- Z is going DOWN (plunge) - buffer it, don't turn laser on yet
                    table.insert(pendingZMoves, line)
                    currentZ = zVal
                end
            elseif hasXY then
                -- XY movement - if we have pending Z moves (plunges), flush them and turn laser ON
                if #pendingZMoves > 0 then
                    for _, pendingLine in ipairs(pendingZMoves) do
                        table.insert(output, pendingLine)
                    end
                    pendingZMoves = {}

                    -- Now turn laser ON before the XY move
                    if not laserOn and headerInserted then
                        table.insert(output, string.format("M62 P%d (Laser ON - at cutting depth)", LASER_GATE))
                        laserOn = true
                    end
                end

                -- Check if this line also has Z
                if zVal then
                    if zVal > currentZ then
                        -- Retract during XY move - turn off laser first
                        turnLaserOff("before retract")
                    end
                    currentZ = zVal
                end

                -- Check for G0 rapid XY moves (should have laser off)
                local isRapid = cleanLine:match("^%s*G0?0[%sXYZ]") or cleanLine:match("%sG0?0[%sXYZ]")
                if isRapid and laserOn then
                    turnLaserOff("rapid move")
                end

                table.insert(output, line)
            else
                -- Non-motion line or other command
                -- Flush pending Z moves if any
                if #pendingZMoves > 0 then
                    for _, pendingLine in ipairs(pendingZMoves) do
                        table.insert(output, pendingLine)
                    end
                    pendingZMoves = {}
                end

                -- Check for M30/M2 (end of program) to insert laser shutdown
                if cleanLine:match("M30") or cleanLine:match("M0?2[^0-9]") or cleanLine:match("M0?2$") then
                    turnLaserOff("end of program")
                    if headerInserted then
                        table.insert(output, "M2005 (Disable Laser Vector Mode)")
                    end
                end

                table.insert(output, line)
            end
        end
    end

    -- Ensure laser is off at end if still on
    turnLaserOff("end of file")

    -- Ensure laser mode is disabled at end
    if headerInserted then
        local lastLines = table.concat(output, "\n")
        if not lastLines:match("M2005") then
            table.insert(output, "M2005 (Disable Laser Vector Mode)")
        end
    end

    return table.concat(output, "\n")
end

-- Cancel G68 with a confirmation modal
function CancelG68()
    if mc.mcCntlGetPoundVar(inst, 4016) ~= 68 then
        mc.mcCntlSetLastError(inst, "No active G68 rotation.")
        return false
    end

    local a  = mc.mcCntlGetPoundVar(inst, mc.SV_ROTATION)
    local cx = mc.mcCntlGetPoundVar(inst, mc.SV_ROTATION_X)
    local cy = mc.mcCntlGetPoundVar(inst, mc.SV_ROTATION_Y)
    local msg = string.format("Cancel rotation (send G69)?\n\nAngle: %.4f°\nCenter: X%.4f  Y%.4f", a, cx, cy)

    if wx.wxMessageBox(msg, "G69 Confirm", wx.wxYES_NO + wx.wxICON_QUESTION) == wx.wxYES then
        local ok = (mc.mcCntlGcodeExecuteWait(inst, "G69") == mc.MERROR_NOERROR)
        mc.mcCntlSetLastError(inst, ok and "G68 cancelled." or "Failed to send G69.")
        return ok
    end

    mc.mcCntlSetLastError(inst, "Kept current rotation.")
    return false
end

-- Recover from file hold then reset
function RecoverThenReset()
    mc.mcCntlCycleStop(inst)
	--mc.mcFileHoldRelease(inst)
	mc.mcCntlMachineStateClear(inst)
    mc.mcCntlReset(inst)
    mc.mcCntlFileRewind(inst)
end

function SecondsToTime(seconds)
    if seconds == 0 then
        return "00:00:00.00"
    else
        local hours = string.format("%02.f", math.floor(seconds/3600))
        local mins = string.format("%02.f", math.floor((seconds/60) - (hours*60)))
        local secs = string.format("%05.2f",(seconds - (hours*3600) - (mins*60)))
        return hours .. ":" .. mins .. ":" .. secs
    end
end

-- Load modules
--Master module
package.loaded.mcRegister = nil
mm = require "mcRegister"
--ErrorCheck module Added 11-4-16
package.loaded.mcErrorCheck = nil
mcErrorCheck = require "mcErrorCheck"
--Trace module
package.loaded.mcTrace = nil
mcTrace = require "mcTrace"


-- Get fixture offset pound variables
function GetFixOffsetVars()
    local fixture = mc.mcCntlGetPoundVar(inst, mc.SV_MOD_GROUP_14)
    local pval = mc.mcCntlGetPoundVar(inst, mc.SV_BUFP)
    local poundVarX, fixNum, fixString
    
    if fixture ~= 54.1 then
        fixNum = math.floor(fixture) - 53
        poundVarX = 5201 + (fixNum * 20)  -- 5221 for G54, 5241 for G55, etc.
        fixString = string.format('G%.0f', fixture)
    else
        fixNum = pval + 6
        if pval <= 50 then
            poundVarX = 6981 + (pval * 20)  -- 7001 for P1, 7021 for P2, etc.
        else
            poundVarX = 7981 + (pval * 20)  -- 8001 for P51, etc.
        end
        fixString = string.format('G54.1 P%.0f', pval)
    end
    
    return poundVarX, poundVarX + 1, poundVarX + 2, fixNum, fixString
end


-- Enable/disable buttons based on axis configuration
function ButtonEnable()
    local axes = {'X','Y','Z','A','B','C'}
    for i, axis in ipairs(axes) do
        local enabled = tostring(mc.mcAxisIsEnabled(inst, i-1))
        scr.SetProperty('btnPos' .. axis, 'Enabled', enabled)
        scr.SetProperty('btnNeg' .. axis, 'Enabled', enabled)
        scr.SetProperty('btnZero' .. axis, 'Enabled', enabled)
        scr.SetProperty('btnRef' .. axis, 'Enabled', enabled)
    end
end


-- Monitor function: runs constantly checking all axis states
function SyncMPG()
    -- Initialize tracking
    state.axis_rates = state.axis_rates or {[0] = -1, [1] = -1, [2] = -1}
    state.mpg0_inc = state.mpg0_inc or -1
    
    -- Check for rate change on any axis
    local changedRate = nil
    for axis = 0, 2 do
        if mc.mcAxisIsEnabled(inst, axis) == 1 then
            local rate = mc.mcJogGetRate(inst, axis)
            if rate ~= state.axis_rates[axis] then
                -- SAFETY FIX: Never sync 100% rate to prevent dangerous jog rate corruption
                -- This prevents the shift-jog bug from setting default rate to 100%
                if rate ~= 100 then
                    changedRate = rate
                    --mc.mcCntlSetLastError(inst, "SyncMPG: Rate change detected")
                end
                -- Always update tracking regardless of sync decision
                state.axis_rates[axis] = rate
                if changedRate then
                    break
                end
            end
        end
    end
    
    -- Check for increment change
    local changedInc = nil
    local currentInc = mc.mcMpgGetInc(inst, 0)
    if currentInc ~= state.mpg0_inc and currentInc > 0 then
        changedInc = currentInc
        --mc.mcCntlSetLastError(inst, "SyncMPG: Increment change detected")
        state.mpg0_inc = currentInc
    end
    
    -- Sync if anything changed
    if changedRate or changedInc then
        SyncAllAxes(changedRate, changedInc)
    end
end

-- Sync function: applies rate and/or increment to all enabled axes
function SyncAllAxes(rate, increment)
    for axis = 0, 2 do
        if mc.mcAxisIsEnabled(inst, axis) == 1 then
            if rate then
                mc.mcJogSetRate(inst, axis, rate)
                state.axis_rates[axis] = rate
            end
            if increment then
                mc.mcJogSetInc(inst, axis, increment)
            end
        end
    end
    -- Update the UI controls when rate changes
    if rate then
        scr.SetProperty("slJogRate", "Value", tostring(rate)) -- The DRO will auto-update since they share code 391
    end
end

-- Machine Park function. Rapids to park position (X min+1, Y max-1, Z at safe height)
-- If tool loaded: Z then X then Y (sequential for safety)
-- If no tool (T0): Z then X and Y together
function MachinePark()
    if not RequireHomed() then return end
    local xMin = mc.mcAxisGetSoftlimitMin(inst, mc.X_AXIS)
    local yMax = mc.mcAxisGetSoftlimitMax(inst, mc.Y_AXIS)
    local parkX = xMin + 1
    local parkY = yMax - 1
    local currentTool = mc.mcToolGetCurrent(inst)

    local gcode
    if currentTool ~= 0 then
        -- Tool loaded: Z first, then X, then Y (sequential)
        gcode = string.format("G00 G53 Z0\nG00 G53 X%.4f\nG00 G53 Y%.4f", parkX, parkY)
    else
        -- No tool: Z first, then X and Y together
        gcode = string.format("G00 G53 Z0\nG00 G53 X%.4f Y%.4f", parkX, parkY)
    end
    mc.mcCntlMdiExecute(inst, gcode)
end


-- Return to Machine Zero function - Rapids Z to safe height, then XY to machine zero
function ReturnToMachineZero()
    if not RequireHomed() then return end
    mc.mcCntlMdiExecute(inst, "G00 G53 Z0\nG00 G53 X0 Y0")
end


-- Toggle Soft Limits
function ToggleSoftLimits(action)
    action = action or "toggle"
    if action == "enable" then
        scr.DoFunctionName("Soft Limits On")
    elseif action == "disable" then
        scr.DoFunctionName("Soft Limits Off")
    else  -- toggle
        scr.DoFunctionName("Soft Limits Toggle")
    end
end


-- Keyboard Inputs Toggle function
function KeyboardInputsToggle(action)
    if action == "initialize" then
        KeyboardInputsToggle()
        KeyboardInputsToggle()
        return
    end

    local iReg = mc.mcIoGetHandle(inst, "Keyboard/Enable")
    local iReg2 = mc.mcIoGetHandle(inst, "Keyboard/EnableKeyboardJog")
   
    local setState = action == "enable" and 1 or
                     action == "disable" and 0 or
                     1 - mc.mcIoGetState(iReg)
   
    mc.mcIoSetState(iReg, setState)
    mc.mcIoSetState(iReg2, setState)
end


-- Toggle Height Offset function (G43/G49)
function ToggleHeightOffset()
    local offsetMode = mc.mcCntlGetPoundVar(inst, mc.SV_MOD_GROUP_8)
    
    if offsetMode == 49 then
        local tool = mc.mcToolGetCurrent(inst)
        mc.mcCntlGcodeExecute(inst, string.format("G43 H%d", tool))
    elseif offsetMode ~= 49 then
        mc.mcCntlGcodeExecute(inst, "G49")
    end
end


-- Set Work Offset function (G54-G59, G54.1 P1-P100)
function SetWorkOffset(value)
    local base = math.floor(value)
    local pValue = math.floor((value - base) * 100 + 0.5)

    if pValue == 0 then
        local gcode = string.format("G%d", base)
        mc.mcCntlGcodeExecute(inst, gcode)
    else
        local gcode = string.format("G54.1 P%d", pValue)
        mc.mcCntlGcodeExecute(inst, gcode)
    end
end


-- Deploy/Retract Virtual Tool (T90 air nozzle, T91 laser)
function DeployVirtual(toolName, action)
    local toolMap = {
        airnozzle = 90,
        laser = 91
    }
    local toolNum = toolMap[string.lower(toolName)]
    local currentTool = mc.mcToolGetCurrent(inst)
    
    -- Default to toggle if no action specified
    action = action and string.lower(action) or ((currentTool == toolNum) and "retract" or "deploy")
    
    if action == "deploy" then
        mc.mcCntlMdiExecute(inst, string.format("M6 T%d", toolNum))
    elseif action == "retract" then
        mc.mcCntlMdiExecute(inst, "M6 T0")
    end
end


-- Retract virtual tool bypass m6
function SafeRetractVirtual()
    local currentTool = mc.mcToolGetCurrent(inst)
    if currentTool >= 90 then
        mc.mcSignalSetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT1), 0)  -- Laser deploy
        mc.mcSignalSetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT7), 0)  -- Air nozzle deploy
        mc.mcSignalSetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT9), 0)  -- Laser fire
        mc.mcRegSetValue(mc.mcRegGetHandle(inst, "ESS/Laser/Test_Mode_Activate"), 0)
        mc.mcToolSetCurrent(inst, 0)
        mc.mcCntlSetPoundVar(inst, 550, 0)
    end
end


-- Set Laser Power (1-100%)
function SetLaserPower(power)
    power = math.max(1, math.min(100, power or 1))
    local hReg = mc.mcRegGetHandle(inst, "ESS/Laser/Vector/GCode_PWM_Percentage")
    if hReg ~= 0 then
        mc.mcRegSetValue(hReg, power)
    end
end


-- Measure Current Tool function
function MeasureCurrentTool()
    local state = mc.mcCntlGetState(inst)

    if state ~= mc.MC_STATE_IDLE then
        wx.wxMessageBox("Machine must be idle to measure tool", "Cannot Measure Tool", wx.wxOK + wx.wxICON_WARNING)
        return
    end

    mc.mcCntlMdiExecute(inst, "M310")
end


function ToggleAuxOutput(target, action)
    local outputMap = {
        -- Output mapping - add new targets here
        dustCollect = mc.OSIG_OUTPUT4,
        dustBoot = mc.OSIG_OUTPUT3,
        vacRear = mc.OSIG_OUTPUT5,
        vacFront = mc.OSIG_OUTPUT6,
        coolantMist = mc.OSIG_MISTON
    }
    
    local output = outputMap[target]
    local handle = mc.mcSignalGetHandle(inst, output)
    local currentState = mc.mcSignalGetState(handle)

    local newState
    if action == "enable" then
        newState = 1
    elseif action == "disable" then
        newState = 0
    else 
        newState = 1 - currentState
    end

    mc.mcSignalSetState(handle, newState)
    local stateText = newState == 1 and "ON" or "OFF"
    --mc.mcCntlSetLastError(inst, string.format("%s: %s", target, stateText))
end


function SetCenter(axis)
    axis = string.lower(axis)
    local axisIndex = axis == "x" and 0 or (axis == "y" and 1 or nil)
    local pv = axis == "x" and 300 or (axis == "y" and 301 or nil)
    
    if not axisIndex then return end
    
    local currentPos = mc.mcAxisGetMachinePos(inst, axisIndex)
    local storedPos = mc.mcCntlGetPoundVar(inst, pv)
    
    if storedPos == 0 then
        -- First call - store current position
        mc.mcCntlSetPoundVar(inst, pv, currentPos)
        mc.mcCntlSetLastError(inst, string.format("%s: First point set at %.4f", 
                                                  string.upper(axis), currentPos))
    else
        -- Second call - calculate center and set datum
        local center = (storedPos + currentPos) / 2
        local workOffset = center - currentPos
        mc.mcAxisSetPos(inst, axisIndex, -workOffset)
        mc.mcCntlSetPoundVar(inst, pv, 0)
        mc.mcCntlSetLastError(inst, string.format("%s: Center set at machine %.4f", 
                                                  string.upper(axis), center))
    end
end


function ToggleAutomation(target, action)
    local automationMap = {
        -- Automation mapping - using output signals for immediate UI updates
        dustAuto = mc.OSIG_OUTPUT50,
        vacAuto = mc.OSIG_OUTPUT51,
        bootAuto = mc.OSIG_OUTPUT52,
        mistAuto = mc.OSIG_OUTPUT53
    }

    local output = automationMap[target]
    local handle = mc.mcSignalGetHandle(inst, output)
    local currentState = mc.mcSignalGetState(handle)

    local newState
    if action == "enable" then
        newState = 1
    elseif action == "disable" then
        newState = 0
    else  -- default to toggle
        newState = 1 - currentState
    end

    mc.mcSignalSetState(handle, newState)
    local stateText = newState == 1 and "ENABLED" or "DISABLED"
    mc.mcCntlSetLastError(inst, string.format("%s Auto: %s", target, stateText))
end


function ToggleLaserEnable(action)
    local hregActivate = mc.mcRegGetHandle(inst, "ESS/Laser/Test_Mode_Activate")
    local currentState = mc.mcRegGetValue(hregActivate)
    
    local newState = action == "enable" and 1 or
                     action == "disable" and 0 or
                     1 - currentState
    
    if newState == 0 then
        mc.mcRegSetValue(hregActivate, 0)
        mc.mcSignalSetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT9), 0)
    else
        mc.mcRegSetValue(mc.mcRegGetHandle(inst, "ESS/Laser/Test_Mode_Enable"), 1)
        mc.mcSignalSetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT9), 1)
        mc.mcRegSetValue(hregActivate, 1)
    end
end


function SelectToolDialog()
    local inst = mc.mcGetInstance()
    local currentTool = mc.mcToolGetCurrent(inst)
    
    -- Build list of available tools
    local tools = {}
    local toolStrings = {}
    
    -- Add T0
    table.insert(tools, 0)
    table.insert(toolStrings, "T0 - No Tool")
    
    -- Find tools with descriptions
    for t = 1, 99 do
        local desc = mc.mcToolGetDesc(inst, t)
        if desc and desc ~= "" then
            table.insert(tools, t)
            table.insert(toolStrings, string.format("T%d - %s", t, desc))
        end
    end
    
    -- Create simple selection dialog
    local choice = wx.wxGetSingleChoice(
        "Select tool to change to:",
        "Tool Selection",
        toolStrings,
        wx.NULL
    )
    
    -- If user made a selection
    if choice ~= "" then
        -- Find which tool was selected
        for i, str in ipairs(toolStrings) do
            if str == choice then
                local selectedTool = tools[i]
                
                -- Execute tool change if different from current
                if selectedTool ~= currentTool then
                    local state = mc.mcCntlGetState(inst)
                    if state == mc.MC_STATE_IDLE then
                        mc.mcCntlMdiExecute(inst, string.format("T%d M6", selectedTool))
                    else
                        wx.wxMessageBox("Machine must be idle to change tools", "Cannot Change Tool")
                    end
                end
                break
            end
        end
    end
end


-- Timer for SpindleToolDialog input settling
SpindleToolSettleTimer = wx.wxTimer()
SpindleToolSettleTimer:Connect(wx.wxEVT_TIMER, function(event)
    SpindleToolCheckAfterSettle()
end)

function SafeToReleaseTool()
    local spindleStopped = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.ISIG_INPUT14)) == 1
    local axesStill = mc.mcCntlIsStill(inst) == 1
    return spindleStopped and axesStill
end

-- Main spindle tool dialog function - stateless design
function SpindleToolDialog()
    local buttonState = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.ISIG_INPUT8))
    local hClamp = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT2)
    
    if buttonState == 0 then
        -- Button LOW - ensure clamp closed and check tool
        local clampWasOpen = mc.mcSignalGetState(hClamp) == 1
        mc.mcSignalSetState(hClamp, 0)

        -- Button press was refused during a program: don't ask for the tool or change offsets
        if not clampWasOpen and mc.mcCntlGetState(inst) ~= mc.MC_STATE_IDLE then
            return
        end
        
        -- Always restart the timer when button is LOW
        SpindleToolSettleTimer:Stop()  -- Cancel any pending timer
        
        -- Use longer delay if clamp was open, short delay if already closed
        local delay = clampWasOpen and 1500 or 100
        SpindleToolSettleTimer:Start(delay, wx.wxTIMER_ONE_SHOT)
        
    else
        if not SafeToReleaseTool() then
            mc.mcCntlSetLastError(inst, "Tool release blocked - spindle or axes still moving")
            return
        end

        -- Button HIGH - open clamp and cancel pending check
        mc.mcSignalSetState(hClamp, 1)
        SpindleToolSettleTimer:Stop()
        
        if SpindleDialogHandle then
            SpindleDialogHandle:EndModal(wx.wxID_CANCEL)
        end
    end
end

-- Timer callback - runs after settle delay
function SpindleToolCheckAfterSettle()
    -- Verify button is still LOW
    if mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.ISIG_INPUT8)) ~= 0 then
        return
    end
    
    -- Check tool presence
    local toolPresent = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.ISIG_INPUT17))
    
    if toolPresent == 0 then
        mc.mcToolSetCurrent(inst, 0)
        mc.mcCntlGcodeExecuteWait(inst, "G49")
        return
    end
    
    -- Tool present, show dialog
    if SpindleDialogHandle then return end
    
    -- Get last tool from PV550
    local lastTool = mc.mcCntlGetPoundVar(inst, 550)
    lastTool = (lastTool < 90 and lastTool > 0) and lastTool or 0
    
    -- Build tool list
    local tools = {}
    local toolStrings = {}
    local defaultIndex = 0
    
    for t = 1, 89 do
        local desc = mc.mcToolGetDesc(inst, t)
        if desc and desc ~= "" then
            table.insert(tools, t)
            table.insert(toolStrings, string.format("T%d - %s", t, desc))
            if t == lastTool then defaultIndex = #tools - 1 end
        end
    end
    
    -- Create and show dialog
    SpindleDialogHandle = wx.wxSingleChoiceDialog(wx.NULL,
        "Select tool currently in spindle:", "Tool Selection",
        toolStrings)
    
    SpindleDialogHandle:SetSelection(defaultIndex)
    local result = SpindleDialogHandle:ShowModal()
    
    -- Get selected tool or fall back to last tool
    local selectedTool = (result == wx.wxID_OK) 
        and tools[SpindleDialogHandle:GetSelection() + 1] 
        or lastTool

    SpindleDialogHandle:Destroy()
    SpindleDialogHandle = nil
    
    -- If virtual tool active, retract it
    SafeRetractVirtual()
    
    -- Clear then reapply offset
    mc.mcCntlGcodeExecuteWait(inst, "G49")
    mc.mcToolSetCurrent(inst, selectedTool)

    if selectedTool ~= 0 then
        mc.mcCntlGcodeExecuteWait(inst, string.format("G43 H%d", selectedTool))
        mc.mcCntlSetPoundVar(inst, 550, selectedTool)
    end
end

-- Helper for Input 17 state changes
function SpindleToolPresenceChanged(state)
    if SpindleDialogHandle and state == 0 then
        -- Tool removed while dialog open - close it
        SpindleDialogHandle:EndModal(wx.wxID_CANCEL)
        mc.mcToolSetCurrent(inst, 0)
        mc.mcCntlGcodeExecuteWait(inst, "G49")
        mc.mcCntlSetLastError(inst, "Tool removed - Set to T0")
    end
end


-- Dust collection and vacuum automation function
function DustAutomation()
    local hRunning = mc.mcSignalGetHandle(inst, mc.OSIG_RUNNING_GCODE)
    local running = mc.mcSignalGetState(hRunning)
    local machState = mc.mcCntlGetState(inst)
    local wasInFile = mc.mcCntlGetPoundVar(inst, 405)
    
    -- Check if this is a file run (100-199), not MDI/script (200-299)
    local isFileRun = (machState >= 100 and machState < 200)
    
    -- Get automation modes from output signals
    local dustAuto = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT50)) == 1
    local vacAuto = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT51)) == 1
    local bootAuto = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT52)) == 1
    local mistAuto = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT53)) == 1

    -- Program file started
    if running == 1 and isFileRun and wasInFile == 0 then
        mc.mcCntlSetPoundVar(inst, 405, 1)
        if dustAuto then
            ToggleAuxOutput("dustCollect", "enable")
        end
        if mistAuto then
            ToggleAuxOutput("coolantMist", "enable")
        end

    -- Program file stopped
    elseif running == 0 and wasInFile == 1 then
        mc.mcCntlSetPoundVar(inst, 405, 0)
        if dustAuto then ToggleAuxOutput("dustCollect", "disable") end
        if bootAuto then ToggleAuxOutput("dustBoot", "disable") end
        if vacAuto then
            ToggleAuxOutput("vacRear", "disable")
            ToggleAuxOutput("vacFront", "disable")
        end
        if mistAuto then ToggleAuxOutput("coolantMist", "disable") end
    end
end




UILastStates = {}
UIFlashCounter = 0

-- Buffer level tracking (5-second rolling minimum)
BufferLevelHistory = {}
BufferLevelHistoryIndex = 0
BufferLevelHistoryMax = 50  -- 5 seconds at 100ms intervals
BufferLevelRegHandle = nil  -- Cached register handle

-- The feed, rapid and spindle controls lock during a tool change (PV 499) and while probing (PV 497)
function OverridesLocked(inst)
    return mc.mcCntlGetPoundVar(inst, 499) == 1 or mc.mcCntlGetPoundVar(inst, 497) == 1
end

UIStates = {
    -- Maintenance button: amber when anything is overdue. Its Left Up
    -- script in the Screen Editor should be: MaintenanceDialog()
    btnMaintenance = {
        check = function(inst)
            return #MaintenanceDue() > 0 and "due" or "ok"
        end,
        states = {
            due = {bg = "#FFA500", fg = "#000000", label = "Maintenance\nDue"},
            ok = {bg = "#4B4B4B", fg = "#FFFFFF", label = "Maintenance"}
        }
    },

    btnSetCenterX = {
        check = function(inst)
            return mc.mcCntlGetPoundVar(inst, 300) == 0 and "off" or "on"
        end,
        states = {
            on = {bg = "#00FF00", fg = "#000000", label = "X Set\nFinal"},
            off = {bg = "#4B4B4B", fg = "#FFFFFF", label = "X Set\nInitial"}
        }
    },

    btnSetCenterY = {
        check = function(inst)
            return mc.mcCntlGetPoundVar(inst, 301) == 0 and "off" or "on"
        end,
        states = {
            on = {bg = "#00FF00", fg = "#000000", label = "Y Set\nFinal"},
            off = {bg = "#4B4B4B", fg = "#FFFFFF", label = "Y Set\nInitial"}
        }
    },

    btnG54 = {
        check = {pvar = mc.SV_MOD_GROUP_14, equals = 54},
        states = {on = {bg = "#00FF00", fg = "#000000"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },
    
    btnG55 = {
        check = {pvar = mc.SV_MOD_GROUP_14, equals = 55},
        states = {on = {bg = "#00FF00", fg = "#000000"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },
    
    btnG56 = {
        check = {pvar = mc.SV_MOD_GROUP_14, equals = 56},
        states = {on = {bg = "#00FF00", fg = "#000000"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },
    
    btnG57 = {
        check = {pvar = mc.SV_MOD_GROUP_14, equals = 57},
        states = {on = {bg = "#00FF00", fg = "#000000"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },
    
    btnG58 = {
        check = {pvar = mc.SV_MOD_GROUP_14, equals = 58},
        states = {on = {bg = "#00FF00", fg = "#000000"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },
    
    btnG59 = {
        check = {pvar = mc.SV_MOD_GROUP_14, equals = 59},
        states = {on = {bg = "#00FF00", fg = "#000000"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },
    
    btnG541P = {
        check = {pvar = mc.SV_MOD_GROUP_14, equals = 54.1},
        states = {on = {bg = "#00FF00", fg = "#000000"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },

    btnHeightOffset = {
        check = {pvar = mc.SV_MOD_GROUP_8, notequals = 49},
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Height Offset\nENABLED"}, 
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Height Offset\nDISABLED"}}
    },

    btnG68Rotate = {
        check = {pvar = 4016, notequals = 69},
        states = {on = {bg = "#00FF00", fg = "#000000", label = "G68 Rotation\nACTIVE"}, 
                  off = {bg = "#4B4B4B", fg = "#FFFFFF", label = "G68 Rotation\nOFF"}}
    },
 
    btnKeyboardEnable = {
        check = {io = "Keyboard/Enable"},
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Keyboard\nENABLED"}, 
                  off = {bg = "#90EE90", fg = "#404040", label = "Keyboard\nDISABLED"}}
    },
    
    btnDustBoot = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT3)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        disabled = function(inst)
            local state = mc.mcCntlGetState(inst)
            local inM6 = state == mc.MC_STATE_MRUN_MACROH or state == mc.MC_STATE_MRUN_MACROH_HOLD
            return inM6 or mc.mcToolGetCurrent(inst) > 89
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Dust Boot\nDOWN"},
                off = {bg = "#FF0000", fg = "#FFFFFF", label = "Dust Boot\nUP"},
                disabled = {bg = "#808080", fg = "#C0C0C0", label = "Dust Boot\nLOCKED"}}
    },

    ledHOffset = {
        check = {pvar = mc.SV_MOD_GROUP_8, notequals = 49},
        states = {on = {bg = "#00FF00"}, 
                  off = {bg = "#4B4B4B"}}
    },
    
    ledG68Active = {
        check = {pvar = 4016, notequals = 69},
        states = {on = {bg = "#00FF00"}, 
                  off = {bg = "#4B4B4B"}}
    },

    btnDustCollect = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT4)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Dust Collect\nON"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Dust Collect\nOFF"}}
    },
    
    -- Dust Auto Mode
    btnDustAuto = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT50)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Dust Auto\nENABLED"},
                off = {bg = "#FF0000", fg = "#FFFFFF", label = "Dust Auto\nDISABLED"}}
    },
    
    -- Dust Boot Auto Mode
    btnBootAuto = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT52)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Boot Auto\nENABLED"},
                off = {bg = "#FF0000", fg = "#FFFFFF", label = "Boot Auto\nDISABLED"}}
    },
    
    -- Rear Vacuum
    btnVacRear = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT5)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Rear Vacuum\nON"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Rear Vacuum\nOFF"}}
    },
    
    -- Front Vacuum
    btnVacFront = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT6)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Front Vacuum\nON"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Front Vacuum\nOFF"}}
    },
    
    -- Vacuum Auto Mode
    btnVacAuto = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT51)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Vac Auto\nENABLED"},
                off = {bg = "#FF0000", fg = "#FFFFFF", label = "Vac Auto\nDISABLED"}}
    },

    -- Mist Toggle
    btnMistToggle = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_MISTON)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Mist\nON"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Mist\nOFF"}}
    },

    -- Mist Auto Mode
    btnMistAuto = {
        check = function(inst)
            local h = mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT53)
            return mc.mcSignalGetState(h) == 1 and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Mist Auto\nENABLED"},
                off = {bg = "#FF0000", fg = "#FFFFFF", label = "Mist Auto\nDISABLED"}}
    },

    -- === SYSTEM CONTROL BUTTONS ===
    
    -- Soft Limits
    btnSoftLimits = {
        check = function(inst)
            local state = mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.OSIG_SOFTLIMITS_ON))
            return (state == 1) and "on" or "off"
        end,
        flashFreq = 9,  -- Slower flash - every 15 cycles (3.3 Hz)
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Soft Limits\nENABLED"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Soft Limits\nDISABLED"},
                  off_flash = {bg = "#FFFF00", fg = "#000000", label = "Soft Limits\nDISABLED"}}
    },
    
    -- Keyboard Jog (already exists but including for completeness)
    btnKeyboardJog = {
        check = {io = "Keyboard/Enable"},
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Keyboard\nInputs ENABLED"},
                  off = {bg = "#90EE90", fg = "#808080", label = "Keyboard\nInputs DISABLED"}}
    },
    
    -- Reference All Axes / Homing Status
    btnRefAllAxes = {
        check = function(inst)
            local state = mc.mcCntlGetState(inst)
            if state == mc.MC_STATE_HOME then return "homing" end
            
            local x = mc.mcAxisIsHomed(inst, mc.X_AXIS)
            local y = mc.mcAxisIsHomed(inst, mc.Y_AXIS)
            local z = mc.mcAxisIsHomed(inst, mc.Z_AXIS)
            
            return (x == 1 and y == 1 and z == 1) and "homed" or "unhomed"
        end,
        flashFreq = 5,
        states = {homed = {bg = "#4B4B4B", fg = "#FFFFFF", label = "XYZ\nHomed"},
                  unhomed = {bg = "#FFFF00", fg = "#000000", label = "HOME\nREQUIRED"},
                  unhomed_flash = {bg = "#FF0000", fg = "#FFFFFF", label = "HOME\nREQUIRED"},
                  homing = {bg = "#FFFF00", fg = "#000000", label = "HOMING..."},
                  homing_flash = {bg = "#4B4B4B", fg = "#FFFFFF", label = "HOMING..."},
                  bypassed = {bg = "#FF8800", fg = "#000000", label = "HOMING\nBYPASSED"}}
    },
    
    -- Custom Fixture Table
    btnCustomFixtureTable = {
        check = function(inst) return "off" end,  -- Static button
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"}}
    },
    
    -- Target Move
    btnTargetMove = {
        check = function(inst) return "off" end,  -- Static button
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF", label = "Target\nMove"}}
    },
    
    -- === TOOL/PROBE BUTTONS ===
    
    -- Laser Deploy
    btnLaserDeploy = {
        check = function(inst)
            local tool = mc.mcToolGetCurrent(inst)
            return (tool == 91) and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Retract\nLaser"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Deploy\nLaser"}}
    },
    
    -- Laser Activate
    btnLaserActivate = {
        check = function(inst)
            local hreg = mc.mcRegGetHandle(inst, "ESS/Laser/Test_Mode_Activate")
            if hreg ~= 0 then
                return mc.mcRegGetValue(hreg) == 1 and "on" or "off"
            end
            return "off"
        end,
        disabled = function(inst)
            return mc.mcToolGetCurrent(inst) ~= 91
        end,
        flashFreq = 5,  -- Fast flash for danger (10 Hz)
        states = {on = {bg = "#FF6600", fg = "#FFFF00", label = "Laser FIRING\nClick to DISABLE"},
                  on_flash = {bg = "#FFFF00", fg = "#FF0000", label = "Laser FIRING\nClick to DISABLE"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Activate Laser\nClick to ENABLE"},
                  disabled = {bg = "#808080", fg = "#C0C0C0", label = "Laser Inactive\nDeploy First"}}
    },
    
    -- Probe Deploy
    btnProbeDeploy = {
        check = function(inst)
            local tool = mc.mcToolGetCurrent(inst)
            return (tool == 1) and "on" or "off"
        end,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Drop Probe\nChange to T0"},
                  off = {bg = "#FF0000", fg = "#FFFFFF", label = "Pick Up Probe\nChange to T1"}}
    },
    
    -- === STATUS LEDS ===
    
    -- Spindle On LED
    ledSpindleOn = {
        check = {signal = mc.OSIG_SPINDLEON},
        states = {on = {bg = "#00FF00"},
                  off = {bg = "#4B4B4B"}}
    },
    
    -- Machine Enabled LED
    ledMachineEnabled = {
        check = {signal = mc.OSIG_MACHINE_ENABLED},
        states = {on = {bg = "#00FF00"},
                  off = {bg = "#FF0000"}}
    },
    
    -- Plate Align LED (G68 status)
    ledPlateAlign = {
        check = function(inst)
            return math.abs((mc.mcCntlGetPoundVar(inst, 4016) or 0) - 69) == 0 and "off" or "on"
        end,
        states = {on = {bg = "#00FF00"},
                  off = {bg = "#4B4B4B"}}
    },

    btnPause = {
        check = {signal = mc.OSIG_FEEDHOLD},
        flashFreq = 5,
        states = {on = {bg = "#FF8800", fg = "#000000", label = "PAUSED"},
                  on_flash = {bg = "#4B4B4B", fg = "#FFFFFF", label = "PAUSED"},
                  off = {bg = "#FFFF00", fg = "#000000", label = "Pause"}}
    },

    btnToggleSpindle = {
        check = {signal = mc.OSIG_SPINDLEON},
        disabled = OverridesLocked,
        states = {on = {bg = "#00FF00", fg = "#000000", label = "Spindle\nON"},
                off = {bg = "#4B4B4B", fg = "#FFFFFF", label = "Spindle\nOFF"},
                disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    -- === OVERRIDE BUTTONS (disabled by OverridesLocked) ===

    -- Feed Rate Override buttons
    btnFRO200 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnFRO150 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnFRO100 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnFRO50 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnFRO5 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    -- Rapid Rate Override buttons
    btnRRO100 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnRRO50 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnRRO10 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    -- Spindle RPM Override buttons
    btnSRO150 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnSRO125 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnSRO100 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnSRO75 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

    btnSRO50 = {
        check = function(inst) return "off" end,
        disabled = OverridesLocked,
        states = {off = {bg = "#4B4B4B", fg = "#FFFFFF"},
                  disabled = {bg = "#808080", fg = "#C0C0C0"}}
    },

}



-- Main UI Update Function - Call from PLC
function UpdateUIStates()
    local inst = mc.mcGetInstance()
    
    -- Update button/LED appearances
    for elementName, config in pairs(UIStates) do
        local currentState
        
        -- Check if disabled first (overrides normal state)
        if config.disabled and config.disabled(inst) then
            currentState = "disabled"
        else
            -- Determine normal state
            if type(config.check) == "function" then
                currentState = config.check(inst)
            else
                if config.check.pvar then
                    local val = mc.mcCntlGetPoundVar(inst, config.check.pvar)
                    if config.check.equals then
                        currentState = (val == config.check.equals) and "on" or "off"
                    else -- must be notequals
                        currentState = (val ~= config.check.notequals) and "on" or "off"
                    end
                elseif config.check.signal then
                    local h = mc.mcSignalGetHandle(inst, config.check.signal)
                    currentState = mc.mcSignalGetState(h) == 1 and "on" or "off"
                elseif config.check.io then
                    local h = mc.mcIoGetHandle(inst, config.check.io)
                    currentState = mc.mcIoGetState(h) == 1 and "on" or "off"
                end
            end
        end
        
        -- Handle flashing states
        if currentState and config.states[currentState .. "_flash"] then
            -- This state has a flash alternate
            local freq = config.flashFreq or 10  -- Default 10 PLC cycles per flash
            local flashOn = (math.floor(UIFlashCounter / freq) % 2) == 0
            currentState = flashOn and currentState or (currentState .. "_flash")
        end
        
        -- Update if state changed
        if UILastStates[elementName] ~= currentState then
            UILastStates[elementName] = currentState
            local stateProps = config.states[currentState]
            
            -- Update properties - let it fail if element doesn't exist
            if stateProps.bg then 
                scr.SetProperty(elementName, 'Bg Color', stateProps.bg) 
            end
            if stateProps.fg then 
                scr.SetProperty(elementName, 'Fg Color', stateProps.fg) 
            end
            if stateProps.label then 
                scr.SetProperty(elementName, 'Label', stateProps.label) 
            end
            if config.disabled then
                scr.SetProperty(elementName, 'Enabled', currentState == "disabled" and '0' or '1')
            end
        end
    end
    
    -- Increment flash counter
    UIFlashCounter = (UIFlashCounter + 1) % 1000  -- Reset at 1000 to prevent overflow
end


function UpdateDynamicLabels()
    local inst = mc.mcGetInstance()
    scr.SetProperty('CycleTime', 'Label', SecondsToTime(mc.mcCntlGetRunTime(inst)))

    local t = mc.mcToolGetCurrent(inst) or 0
    scr.SetProperty('lblToolPreview', 'Label', t > 0 and string.format("T%d - %s", t, mc.mcToolGetDesc(inst, t) or "") or "T0 - No Tool")

    -- Machine state display
    local machState = mc.mcCntlGetState(inst)
    local stateText = "Unknown"
    if machState == 0 then stateText = "Idle"
    elseif machState == 4 then stateText = "Jogging"
    elseif machState == 100 then stateText = "Running"
    elseif machState == 101 then stateText = "Paused"
    elseif machState == 102 then stateText = "Feed Hold"
    elseif machState >= 100 and machState < 200 then stateText = "File Run"
    elseif machState >= 200 and machState < 300 then stateText = "MDI/Macro"
    elseif machState == mc.MC_STATE_MRUN_MACROH then stateText = "M6 Running"
    elseif machState == mc.MC_STATE_MRUN_MACROH_HOLD then stateText = "M6 Hold"
    elseif machState == mc.MC_STATE_HOME then stateText = "Homing"
    end
    scr.SetProperty('lblMachState', 'Label', string.format("%s (%d)", stateText, machState))

    -- G68 Rotation Display
    local g68Mode = mc.mcCntlGetPoundVar(inst, 4016)
    local rotationAngle = 0

    if g68Mode == 68 then  -- G68 is active
        rotationAngle = mc.mcCntlGetPoundVar(inst, mc.SV_ROTATION) or 0
    end

    -- Format the angle display (show 0 if G69 is active or no rotation)
    local angleText = string.format("%.3f°", rotationAngle)
    scr.SetProperty('lblG68Rot', 'Label', angleText)

    -- Buffer level tracking (5-second rolling minimum)
    BufferLevelRegHandle = BufferLevelRegHandle or mc.mcRegGetHandle(inst, "ESS/Current_Buffer_Level")
    local bufferLevel = mc.mcRegGetValue(BufferLevelRegHandle)
    if bufferLevel then
        -- Circular buffer - overwrite oldest entry (no table shifting)
        BufferLevelHistoryIndex = (BufferLevelHistoryIndex % BufferLevelHistoryMax) + 1
        BufferLevelHistory[BufferLevelHistoryIndex] = bufferLevel
        -- Find minimum
        local minLevel = bufferLevel
        for i = 1, #BufferLevelHistory do
            if BufferLevelHistory[i] < minLevel then minLevel = BufferLevelHistory[i] end
        end
        scr.SetProperty('lblBufferRecentLow', 'Label', string.format("%.1f", minLevel))
    end

    -- Disable Feed Hold and the override sliders and DROs during M6 and probing
    local enabledStr = OverridesLocked(inst) and '0' or '1'
    scr.SetProperty('togFeedHold', 'Enabled', enabledStr)
    -- Disable sliders
    scr.SetProperty('slideFRO', 'Enabled', enabledStr)
    scr.SetProperty('slideRRO', 'Enabled', enabledStr)
    scr.SetProperty('slideSRO', 'Enabled', enabledStr)
    -- Disable DROs
    scr.SetProperty('droRapidRate', 'Enabled', enabledStr)
    scr.SetProperty('droFeedRateOver', 'Enabled', enabledStr)
    scr.SetProperty('droSpinRPMOVR', 'Enabled', enabledStr)




    -- Sync jog rate UI with actual jog rate
    local actualRate = mc.mcJogGetRate(inst, 0)  -- Use X axis as reference
    -- SAFETY FIX: Don't update UI to 100% to prevent jog rate corruption
    -- This prevents shift-jog on X-axis from corrupting the default rate
    if actualRate ~= 100 then
        local uiRateStr = scr.GetProperty("slJogRate", "Value")
        if uiRateStr ~= nil then
            local uiRate = tonumber(uiRateStr) or 0
            if math.abs(actualRate - uiRate) > 0.1 then
                scr.SetProperty("slJogRate", "Value", tostring(actualRate))
                -- droJogRate will auto-update since they share DRO code 391
            end
        end
    end

end




-- System Settings Configuration
SYSTEM_SETTINGS = {
    {
        title = "Touch Probe (T1)",
        settings = {
            {var = 511, label = "Probe Diameter +X", unit = "in",
             tooltip = "Effective diameter of the probe tip in the +X direction."},
            {var = 512, label = "Probe Diameter -X", unit = "in",
             tooltip = "Effective diameter of the probe tip in the -X direction."},
            {var = 513, label = "Probe Diameter +Y", unit = "in",
             tooltip = "Effective diameter of the probe tip in the +Y direction."},
            {var = 514, label = "Probe Diameter -Y", unit = "in",
             tooltip = "Effective diameter of the probe tip in the -Y direction."},
            {var = 515, label = "Probe Tip Z Offset", unit = "in",
             tooltip = "Effective Z probe diameter compensation for spring-loaded probes."},
            {var = 516, label = "Fast Feed", unit = "ipm",
             tooltip = "Initial fast approach speed for probing."},
            {var = 517, label = "Slow Feed", unit = "ipm",
             tooltip = "Final slow approach speed for accurate measurement."},
            {var = 518, label = "Max Travel", unit = "in",
             tooltip = "Maximum probe travel before aborting."},
            {var = 519, label = "Backoff 1", unit = "in",
             tooltip = "Distance to retract after first probe contact."},
            {var = 520, label = "Backoff 2", unit = "in",
             tooltip = "Distance to retract after final measurement."}
        }
    },
    {
        title = "Tool Change",
        settings = {
            {var = 523, label = "Tool Change Retract Height", unit = "in",
             tooltip = "Amount to retract above the tool holder for tool changes within a group."},
            {var = 524, label = "Pullout Distance", unit = "in",
             tooltip = "Y distance to pull tool forward after grabbing a tool."},
            {var = 525, label = "Approach Feed", unit = "ipm",
             tooltip = "Feedrate when approaching tool holders."},
            {var = 534, label = "Air Nozzle Clearance", unit = "in",
             tooltip = "Z clearance above tool holder for air nozzle blow-off before pickup."}
        }
    },
    {
        title = "Height Setter",
        settings = {
            {var = 526, label = "Station X", unit = "in",
             tooltip = "X machine coordinate of tool height setter."},
            {var = 527, label = "Station Y", unit = "in",
             tooltip = "Y machine coordinate of tool height setter."},
            {var = 528, label = "Spindle Rim Z", unit = "in",
             tooltip = "Z machine coordinate of spindle rim (reference for all tool heights)."},
            {var = 529, label = "Max Probe Depth", unit = "in",
             tooltip = "Maximum Z depth when searching for height setter."},
            {var = 530, label = "Fast Feed", unit = "ipm",
             tooltip = "Initial approach speed for height measurement."},
            {var = 531, label = "Slow Feed", unit = "ipm",
             tooltip = "Final approach speed for accurate measurement."},
            {var = 532, label = "Retract", unit = "in",
             tooltip = "Distance to retract between measurements."},
            {var = 533, label = "Spindle Probe X Offset", unit = "in",
             tooltip = "X offset for probing spindle rim with T0 (typically 0.85\")."},
            {var = 535, label = "T1 Uses Own Signal", unit = "", checkbox = true, default = 1,
             tooltip = "Ticked: measuring T1 stops when the touch probe triggers (G31.1).\nUnticked: it stops when the height setter triggers (G31)."}
        }
    },
    {
        title = "Laser (T91)",
        settings = {
            {var = 545, label = "Laser Height Offset", unit = "in",
             tooltip = "Additional height offset added to T91 measurements (focus distance from housing to focal point). Typically 0.3\" for most lasers."}
        }
    }
}

-- Keytop Settings Configuration
KEYTOP_SETTINGS = {
    {
        title = "Fixture",
        settings = {
            {var = 540, label = "Left Bore X (Machine)", unit = "in",
             tooltip = "X machine coordinate of left calibration bore center."},
            {var = 541, label = "Left Bore Y (Machine)", unit = "in",
             tooltip = "Y machine coordinate of left calibration bore center."}
        }
    },
    {
        title = "Trim",
        settings = {
            {var = 544, label = "Usual Removal Depth", unit = "in", default = 0.07,
             tooltip = "Removal depth the Trim window starts with. It can still be changed for each trim (0.001 to 0.25)."},
            {var = 568, label = "Front Trim Y (G55)", unit = "in", default = -1.1893,
             tooltip = "Where the front trim cuts the key fronts (-1.2400 to -1.1400). A higher number, such as -1.1800, takes off more.\nThe shaping toolpath's front cuts move with it. The first section of a piano to be trimmed locks the line for both, so this only affects pianos not trimmed yet."}
        }
    },
    {
        title = "Probe Keys: Where It Touches",
        settings = {
            {var = 569, label = "Top Touch Y (G55)", unit = "in", default = 0,
             tooltip = "Where along each key its top is touched (-1.0000 to 0.3000). A lower number is closer to the front.\nShape checks the glued keytops at the same place."},
            {var = 570, label = "Front Probe Depth", unit = "in", default = 0.15,
             tooltip = "How far below its own measured top each key's front is touched (0.0500 to 0.2000)."},
            {var = 571, label = "Side Probe Depth", unit = "in", default = 0.15,
             tooltip = "How far below its own measured top each key's left and right sides are touched (0.0500 to 0.2000)."},
            {var = 572, label = "Shoulder Probe Depth", unit = "in", default = 0.15,
             tooltip = "How far below its own measured top each key's shoulders are touched (0.0500 to 0.2000)."}
        }
    },
    {
        title = "Probe Keys: Key Placement Limits",
        settings = {
            {var = 546, label = "Height Difference", unit = "in", default = 0.025,
             tooltip = "Probe Keys warns about keys this much higher or lower than the keys next to them."},
            {var = 547, label = "Front Position", unit = "in", default = 0.020,
             tooltip = "Probe Keys warns about keys this much further forward or back than the median key."},
            {var = 548, label = "Turned", unit = "deg", default = 1.0,
             tooltip = "Probe Keys warns when a key is turned left or right by more than this."}
        }
    },
    {
        title = "Probe Keys: Side and Shoulder Readings",
        settings = {
            {var = 551, label = "X Reading Exclusion", unit = "in", default = 0.012,
             tooltip = "Side readings on the front of a key this far from that side's median are left out of the slot check.\nMake still uses every reading."},
            {var = 552, label = "Extra Side Probes", unit = "in", default = 0.010,
             tooltip = "A side that is out of straight by more than this gets four extra touches."},
            {var = 553, label = "Shoulder Spread", unit = "in", default = 0.060,
             tooltip = "Probe Keys warns when the shoulder readings across the half differ by more than this."},
            {var = 554, label = "Upper/Lower Shoulder", unit = "in", default = 0.015,
             tooltip = "Probe Keys tells you when the two halves' shoulder lengths differ by this much."}
        }
    },
    {
        title = "Make Toolpath: Key Height Limits",
        settings = {
            {var = 542, label = "Lowest Key Height", unit = "in", default = 0.20,
             tooltip = "Make refuses keys that probe lower than this above the fixture."},
            {var = 543, label = "Highest Key Height", unit = "in", default = 0.55,
             tooltip = "Make refuses keys that probe higher than this above the fixture.\nFronts of keys over about 0.555 are cut in three depths."}
        }
    },
    {
        title = "Make Toolpath: Finish",
        settings = {
            {var = 566, label = "Edge Chamfer", unit = "in", default = 0.0135,
             tooltip = "How far the top edges are taken down."},
            {var = 567, label = "Front Corners", unit = "in", default = 0.085,
             tooltip = "Radius of the two front corners."}
        }
    },
    {
        title = "Make Toolpath: Cuts",
        settings = {
            {var = 573, label = "Top Rough Depth (T17)", unit = "in", default = 0.050,
             tooltip = "How far below the trimmed wood T17 cuts between the keytops.\nRaise it if glue is left between the keys."},
            {var = 584, label = "Top Finish Depth (T19)", unit = "in", default = 0.050,
             tooltip = "How far below the trimmed wood T19 cuts along the sides of the keytops."},
            {var = 585, label = "Corner Rough Depth (T14)", unit = "in", default = 0.050,
             tooltip = "How far below the trimmed wood the 1/16\" bit cuts in the shoulder corners."},
            {var = 586, label = "Corner Finish Depth (T16)", unit = "in", default = 0.050,
             tooltip = "How far below the trimmed wood the 1/32\" bit cuts in the shoulder corners. It breaks easily when it cuts deep."},
            {var = 574, label = "Top Rough Stock", unit = "in", default = 0.010,
             tooltip = "What T17 leaves on the sides of the keytops for T19."},
            {var = 575, label = "Front Rough Stock", unit = "in", default = 0.013,
             tooltip = "What T17 leaves on the fronts for T11 and T12."},
            {var = 576, label = "Front Rough Step", unit = "in", default = 0.025,
             tooltip = "How much T17 takes off the fronts with each row. Smaller is gentler but slower."}
        }
    },
    {
        title = "Make Toolpath: Feeds",
        settings = {
            {var = 577, label = "Top Rough Feed (T17)", unit = "ipm", default = 80,
             tooltip = "How fast T17 moves while it cuts between the keytops."},
            {var = 578, label = "Top Finish Feed (T19)", unit = "ipm", default = 50,
             tooltip = "How fast T19 moves while it cuts."},
            {var = 579, label = "Corner Feed (T14, T16)", unit = "ipm", default = 40,
             tooltip = "The 1/32\" bit breaks easily, so raise it in small steps."},
            {var = 580, label = "Chamfer Feed (T13)", unit = "ipm", default = 90,
             tooltip = "How fast T13 moves while it cuts."},
            {var = 581, label = "Front Rough Feed (T17)", unit = "ipm", default = 40,
             tooltip = "Too fast can pull the glued fronts off."},
            {var = 582, label = "Front Finish Feed (T11, T12)", unit = "ipm", default = 35,
             tooltip = "Too fast can pull the glued fronts off."},
            {var = 583, label = "Underpass Feed (T18)", unit = "ipm", default = 100,
             tooltip = "How fast T18 moves while it cuts."}
        }
    },
    {
        title = "Shape: Glued Keytop Check",
        settings = {
            {var = 555, label = "Height Tolerance", unit = "in", default = 0.005,
             tooltip = "Shape flags new keytops that sit this much higher or lower than expected, on average."}
        }
    }
}

local function LoadSettings(sections)
    -- Loop through sections first
    for _, section in ipairs(sections) do
        -- Then loop through settings within each section
        for _, setting in ipairs(section.settings) do
            -- Read as text: mcProfileGetDouble turned defaults such as 0.0135 into 0
            local value = tonumber((mc.mcProfileGetString(inst, "SystemSettings", "PV" .. setting.var, tostring(setting.default or 0))))
            mc.mcCntlSetPoundVar(inst, setting.var, value)
        end
    end
end
LoadSettings(SYSTEM_SETTINGS)
LoadSettings(KEYTOP_SETTINGS)


-- Settings window shared by System Settings and Keytop Settings
local function ShowSettings(title, sections)
    local VALUE_FORMAT = "%.4f"
    
    -- Create dialog
    local dialog = wx.wxDialog(wx.NULL, wx.wxID_ANY, title,
                              wx.wxDefaultPosition, wx.wxSize(450, 500))
    dialog:Centre()
    local panel = wx.wxPanel(dialog, wx.wxID_ANY)
    local mainSizer = wx.wxBoxSizer(wx.wxVERTICAL)
    local scroll = wx.wxScrolledWindow(panel, wx.wxID_ANY)
    scroll:SetScrollRate(0, 20)
    local scrollSizer = wx.wxBoxSizer(wx.wxVERTICAL)
    local inputs = {}
    local labels = {}
    
    -- Calculate maximum label width for consistent alignment
    local maxLabelWidth = 0
    for _, section in ipairs(sections) do
        for _, setting in ipairs(section.settings) do
            local testLabel = wx.wxStaticText(scroll, wx.wxID_ANY, setting.label .. ":")
            local width = testLabel:GetBestSize():GetWidth()
            if width > maxLabelWidth then
                maxLabelWidth = width
            end
            testLabel:Destroy()
        end
    end
    
    -- Build UI for each section
    for _, section in ipairs(sections) do
        -- Section header
        local header = wx.wxStaticText(scroll, wx.wxID_ANY, section.title)
        header:SetFont(wx.wxFont(10, wx.wxFONTFAMILY_DEFAULT, 
                                wx.wxFONTSTYLE_NORMAL, wx.wxFONTWEIGHT_BOLD))
        scrollSizer:Add(header, 0, wx.wxALL, 10)
        -- Create grid for settings - FIX: Use 0 for dynamic rows
        local grid = wx.wxFlexGridSizer(0, 3, 5, 10)
        grid:AddGrowableCol(1)
        for _, setting in ipairs(section.settings) do
            -- Read current value from pound variable
            local currentValue = mc.mcCntlGetPoundVar(inst, setting.var)
            local displayValue = string.format(VALUE_FORMAT, currentValue)
            -- Create controls with fixed widths for alignment
            local label = wx.wxStaticText(scroll, wx.wxID_ANY, setting.label .. ":",
                                         wx.wxDefaultPosition, wx.wxSize(maxLabelWidth, -1),
                                         wx.wxALIGN_RIGHT)
            local input
            if setting.checkbox then
                input = wx.wxCheckBox(scroll, wx.wxID_ANY, "")
                input:SetValue(currentValue == 1)
            else
                input = wx.wxTextCtrl(scroll, wx.wxID_ANY, displayValue,
                                      wx.wxDefaultPosition, wx.wxSize(120, -1))
            end
            -- Fixed width for unit labels to maintain alignment
            local unit = wx.wxStaticText(scroll, wx.wxID_ANY, setting.unit,
                                        wx.wxDefaultPosition, wx.wxSize(30, -1))
            input:SetToolTip(setting.tooltip)
            grid:Add(label, 0, wx.wxALIGN_RIGHT + wx.wxALIGN_CENTER_VERTICAL)
            grid:Add(input, 0, wx.wxEXPAND)
            grid:Add(unit, 0, wx.wxALIGN_LEFT + wx.wxALIGN_CENTER_VERTICAL)
            inputs[setting.var] = input
            labels[setting.var] = setting.label
        end
        scrollSizer:Add(grid, 0, wx.wxALL + wx.wxEXPAND, 10)
        scrollSizer:Add(wx.wxStaticLine(scroll, wx.wxID_ANY), 0, 
                       wx.wxEXPAND + wx.wxLEFT + wx.wxRIGHT, 10)
    end
    
    scroll:SetSizer(scrollSizer)
    scroll:FitInside()
    mainSizer:Add(scroll, 1, wx.wxEXPAND + wx.wxALL, 5)
    -- Button panel
    local btnPanel = wx.wxPanel(panel, wx.wxID_ANY)
    local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    local btnOK = wx.wxButton(btnPanel, wx.wxID_OK, "Save")
    local btnCancel = wx.wxButton(btnPanel, wx.wxID_CANCEL, "Cancel")
    btnSizer:AddStretchSpacer()
    btnSizer:Add(btnOK, 0, wx.wxALL, 5)
    btnSizer:Add(btnCancel, 0, wx.wxALL, 5)
    btnPanel:SetSizer(btnSizer)
    mainSizer:Add(btnPanel, 0, wx.wxEXPAND + wx.wxALL, 5)
    panel:SetSizer(mainSizer)
    if dialog:ShowModal() == wx.wxID_OK then
        for var, input in pairs(inputs) do
            local value = input:GetValue()
            if type(value) == "boolean" then
                value = value and 1 or 0
            else
                value = tonumber(value)
            end
            local old, new = string.format(VALUE_FORMAT, (mc.mcCntlGetPoundVar(inst, var))), string.format(VALUE_FORMAT, value)
            if MachineLog and old ~= new then MachineLog.Write("Setting", labels[var], old, new) end
            mc.mcCntlSetPoundVar(inst, var, value)
            mc.mcProfileWriteDouble(inst, "SystemSettings", "PV" .. var, value)
        end
        mc.mcProfileFlush(inst)
        mc.mcCntlSetLastError(inst, "Settings saved")
    end
    dialog:Destroy()
end

function SystemSettings()
    ShowSettings("Machine Settings", SYSTEM_SETTINGS)
end

function KeytopSettings()
    ShowSettings("Keytop Settings", KEYTOP_SETTINGS)
end

-- Used by the settings buttons on the production screen, to keep operators from changing them by accident
function OpenWithPassword(openSettings)
    local PASSWORD = "1497"
    local typed = wx.wxGetPasswordFromUser("Enter the password to open these settings.", "Password")
    if typed == PASSWORD then
        openSettings()
    elseif typed ~= "" then
        wx.wxMessageBox("Wrong password.", "Password", wx.wxOK + wx.wxICON_WARNING)
    end
end


-- PLC Execution Time Stats
PLCStats = {times = {}, last = os.clock()}
function GetPLCStats(execTime)
    table.insert(PLCStats.times, execTime)
    -- Print every 10 seconds
    if os.clock() - PLCStats.last > 10 and #PLCStats.times > 0 then
        table.sort(PLCStats.times)
        local n = #PLCStats.times
        mc.mcCntlSetLastError(inst, string.format(
            "PLC: %.4f/%.4f/%.4fms", 
            PLCStats.times[1], 
            PLCStats.times[math.ceil(n/2)], 
            PLCStats.times[n]
        ))
        PLCStats.times = {}
        PLCStats.last = os.clock()
    end
end


-- Initialize dialog system registers
function InitDialogSystem()
    package.loaded.mcRegister = nil
    local mcReg = require "mcRegister"
    
    local registers = {
        {"DialogRequest", "Dialog request flag", "0"},
        {"DialogResponse", "Dialog response flag", "0"},
        {"DialogType", "Dialog type string", ""},
        {"DialogParam1", "Dialog parameter 1", ""},
        {"DialogParam2", "Dialog parameter 2", ""},
        {"DialogParam3", "Dialog parameter 3", ""},
        {"DialogResult", "Dialog result value", "0"},
        {"DialogResultData", "Dialog result data", ""},
        {"DialogFieldData", "Serialized field definitions", ""},
        {"DialogProfileSection", "Profile section for persistence", ""},
        {"DialogButtonLabels", "OK/Cancel button labels", ""},
        {"DialogValidation", "Validation results", ""},
        {"DialogEnableStates", "Enable/disable states", ""},
        {"DialogSequence", "Dialog sequence number", "0"},
        {"DialogError", "Dialog error flag", "0"},
        {"DialogCallback", "Callback request flag", "0"},
        {"DialogCallbackType", "Type of callback", ""},
        {"DialogCallbackData", "Callback data", ""},
        {"DialogCallbackResult", "Callback result", ""},
        -- Deferred G-code loading (for loading files after macro returns)
        {"DeferredGCodeFile", "File path for deferred loading", ""},
        {"DeferredGCodeRequest", "Request flag for deferred loading", "0"}
    }
    local created = 0
    local existing = 0
    
    for _, reg in ipairs(registers) do
        local name, desc, initial = reg[1], reg[2], reg[3]
        local handle = mc.mcRegGetHandle(inst, "iRegs0/" .. name)
        
        if handle == 0 then
            mcReg.Add(inst, "iRegs0", name, desc, initial, false)
            created = created + 1
        else
            existing = existing + 1
        end
    end
    if created > 0 then
        mc.mcCntlSetLastError(inst, string.format("Dialog registers: %d created, %d existing", created, existing))
    end
end
InitDialogSystem()

-- Clean up orphaned dialog temp files on startup
function CleanupTemp()
    local tempPath = "C:\\Mach4Hobby\\Profiles\\BLP\\Temp\\"
    
    if wx.wxDirExists(tempPath) then
        local dir = wx.wxDir(tempPath)
        if dir:IsOpened() then
            local found, filename = dir:GetFirst("dialog_*.lua")
            while found do
                os.remove(tempPath .. filename)
                found, filename = dir:GetNext()
            end

            found, filename = dir:GetFirst("dialog_*.txt")
            while found do
                os.remove(tempPath .. filename)
                found, filename = dir:GetNext()
            end
        end
    end
end
CleanupTemp()

-- Where the fixture is, saved for the trim by ProbeScripts.ProbeKeys. The key heights stay in the logs.
function ClearTrimSetup()
    os.remove("C:\\Mach4Hobby\\Profiles\\BLP\\Temp\\TrimSetup.txt")
end

-- The front vacuum is off when Mach4 starts, so the saved position is cleared. When only the screen
-- is loaded again, the vacuum is still holding the fixture and the position stays good.
if mc.mcSignalGetState(mc.mcSignalGetHandle(inst, mc.OSIG_OUTPUT6)) == 0 then
    ClearTrimSetup()
end

-- Process deferred G-code loading (called from PLC when machine is idle)
-- Macros can't load G-code files directly (error -18), so they write a marker file.
-- This function checks for the marker, loads the G-code, and deletes the marker.
function ProcessDeferredGCode()
    local markerPath = "C:\\Mach4Hobby\\Profiles\\BLP\\Temp\\DeferredGCode.txt"
    local markerFile = io.open(markerPath, "r")
    if not markerFile then return end

    local filePath = markerFile:read("*all")
    markerFile:close()
    os.remove(markerPath)

    if filePath and filePath ~= "" then
        local inst = mc.mcGetInstance()
        local rc = mc.mcCntlLoadGcodeFile(inst, filePath)
        if rc ~= mc.MERROR_NOERROR then
            mc.mcCntlSetLastError(inst, string.format("Program not started - could not load %s (error %d)", filePath, rc))
            return
        end
        CycleStartGCode()
    end
end

-- Process dialog requests from PLC
function ProcessDialogRequest()
    local inst = mc.mcGetInstance()
    
    local hRequest = mc.mcRegGetHandle(inst, "iRegs0/DialogRequest")
    if hRequest == 0 then return end
    
    local request = mc.mcRegGetValue(hRequest)
    if request ~= 1 then return end
    
    -- Clear request immediately
    mc.mcRegSetValue(hRequest, 0)
    
    local hType = mc.mcRegGetHandle(inst, "iRegs0/DialogType")
    local dialogType = mc.mcRegGetValueString(hType)
    
    if dialogType == "SHOW_DIALOG" then
        -- Call the new ShowDialogScreen function
        ShowDialogScreen(inst)
        
        -- Set response flag
        local hResponse = mc.mcRegGetHandle(inst, "iRegs0/DialogResponse")
        mc.mcRegSetValue(hResponse, 1)
        
    elseif dialogType == "DEBUG" then
        -- Keep debug handling for testing
        local hParam1 = mc.mcRegGetHandle(inst, "iRegs0/DialogParam1")
        local param1 = mc.mcRegGetValueString(hParam1)
        
        local result = wx.wxMessageBox(
            string.format("Debug Dialog\nParam1: %s", param1),
            "Screen Dialog Test",
            wx.wxYES_NO + wx.wxICON_QUESTION
        )
        
        local hResult = mc.mcRegGetHandle(inst, "iRegs0/DialogResult")
        mc.mcRegSetValue(hResult, result == wx.wxYES and 1 or 0)

        local hResponse = mc.mcRegGetHandle(inst, "iRegs0/DialogResponse")
        mc.mcRegSetValue(hResponse, 1)

    elseif dialogType == "SHOW_HEATMAP" then
        -- Show heatmap dialog for surface map visualization
        ShowHeatmapScreen(inst)

        local hResponse = mc.mcRegGetHandle(inst, "iRegs0/DialogResponse")
        mc.mcRegSetValue(hResponse, 1)
    end
end


-- Heatmap Dialog Screen Generator for Surface Map visualization
function ShowHeatmapScreen(inst)
    local tempPath = "C:\\Mach4Hobby\\Profiles\\BLP\\Temp\\"
    local sequence = mc.mcRegGetValue(mc.mcRegGetHandle(inst, "iRegs0/DialogSequence"))
    local dataFile = tempPath .. string.format("heatmap_data_%d.lua", sequence)
    local requestFile = tempPath .. string.format("heatmap_request_%d.txt", sequence)
    local responseFile = tempPath .. string.format("heatmap_response_%d.txt", sequence)

    -- Read data from file
    local dataFunc = loadfile(dataFile)
    if not dataFunc then
        mc.mcCntlSetLastError(inst, "ShowHeatmapScreen: No data file found")
        -- Write failure response
        local respFile = io.open(responseFile, "w")
        if respFile then
            respFile:write("apply=false\n")
            respFile:close()
        end
        return
    end

    local data = dataFunc()
    if not data or not data.grid then
        mc.mcCntlSetLastError(inst, "ShowHeatmapScreen: Invalid data file")
        local respFile = io.open(responseFile, "w")
        if respFile then
            respFile:write("apply=false\n")
            respFile:close()
        end
        return
    end

    local xCount = data.xCount
    local yCount = data.yCount
    local zMin = data.zMin
    local zMax = data.zMax
    local gridWidth = data.gridWidth or 1
    local gridHeight = data.gridHeight or 1
    local grid = data.grid

    -- Validate grid data
    local gridValid = true
    if not grid or #grid ~= yCount then
        gridValid = false
    else
        for row = 1, yCount do
            if not grid[row] or #grid[row] ~= xCount then
                gridValid = false
                break
            end
        end
    end

    local applyMap = false

    if not gridValid then
        -- Show simple dialog if grid is invalid
        local result = wx.wxMessageBox(
            string.format("Grid probing complete.\n\nPoints: %d x %d\nZ Range: %.4f to %.4f\n\nApply surface map?",
                xCount, yCount, zMin, zMax),
            "Surface Map Complete",
            wx.wxYES_NO + wx.wxICON_QUESTION)
        applyMap = (result == wx.wxYES)
    else
        -- Bilinear interpolation helper (grid is 1-indexed from Lua file, convert to 0-indexed internally)
        local function getInterpolatedZ(gridRow, gridCol)
            gridRow = math.max(0, math.min(gridRow, yCount - 1))
            gridCol = math.max(0, math.min(gridCol, xCount - 1))
            local r0 = math.floor(gridRow)
            local r1 = math.min(r0 + 1, yCount - 1)
            local c0 = math.floor(gridCol)
            local c1 = math.min(c0 + 1, xCount - 1)
            -- Grid is 1-indexed from Lua file
            local z00 = grid[r0 + 1][c0 + 1]
            local z01 = grid[r0 + 1][c1 + 1]
            local z10 = grid[r1 + 1][c0 + 1]
            local z11 = grid[r1 + 1][c1 + 1]
            local fracRow = gridRow - r0
            local fracCol = gridCol - c0
            local z0 = z00 + (z01 - z00) * fracCol
            local z1 = z10 + (z11 - z10) * fracCol
            return z0 + (z1 - z0) * fracRow
        end

        -- Color mapping: blue (low) -> cyan -> green -> yellow -> red (high)
        local function zToRGB(z)
            if zMax == zMin then return 0, 255, 0 end
            local t = math.max(0, math.min(1, (z - zMin) / (zMax - zMin)))
            local r, g, b
            if t < 0.25 then
                local s = t / 0.25
                r, g, b = 0, math.floor(255 * s), 255
            elseif t < 0.5 then
                local s = (t - 0.25) / 0.25
                r, g, b = 0, 255, math.floor(255 * (1 - s))
            elseif t < 0.75 then
                local s = (t - 0.5) / 0.25
                r, g, b = math.floor(255 * s), 255, 0
            else
                local s = (t - 0.75) / 0.25
                r, g, b = 255, math.floor(255 * (1 - s)), 0
            end
            return r, g, b
        end

        -- Calculate image dimensions based on physical aspect ratio
        local physWidth = math.max(0.001, gridWidth)
        local physHeight = math.max(0.001, gridHeight)
        local maxPixels = 400
        local scale
        if physWidth >= physHeight then
            scale = maxPixels / physWidth
        else
            scale = maxPixels / physHeight
        end
        local imgWidth = math.max(50, math.min(800, math.floor(physWidth * scale)))
        local imgHeight = math.max(50, math.min(800, math.floor(physHeight * scale)))

        -- Create heatmap image
        local img = wx.wxImage(imgWidth, imgHeight)
        local imgWidthM1 = math.max(1, imgWidth - 1)
        local imgHeightM1 = math.max(1, imgHeight - 1)
        local xCountM1 = math.max(1, xCount - 1)
        local yCountM1 = math.max(1, yCount - 1)

        for py = 0, imgHeight - 1 do
            for px = 0, imgWidth - 1 do
                local col = (px / imgWidthM1) * xCountM1
                local row = ((imgHeightM1 - py) / imgHeightM1) * yCountM1
                local z = getInterpolatedZ(row, col)
                local r, g, b = zToRGB(z)
                img:SetRGB(px, py, r, g, b)
            end
        end

        -- Create color scale bar
        local scaleWidth = 30
        local scaleImg = wx.wxImage(scaleWidth, imgHeight)
        for y = 0, imgHeight - 1 do
            local t = 1 - (y / imgHeightM1)
            local z = zMin + t * (zMax - zMin)
            local r, g, b = zToRGB(z)
            for x = 0, scaleWidth - 1 do
                scaleImg:SetRGB(x, y, r, g, b)
            end
        end

        -- Create dialog
        local dlg = wx.wxDialog(wx.NULL, wx.wxID_ANY, "Surface Map Heatmap",
            wx.wxDefaultPosition, wx.wxDefaultSize,
            wx.wxDEFAULT_DIALOG_STYLE + wx.wxRESIZE_BORDER)
        local panel = wx.wxPanel(dlg, wx.wxID_ANY)
        local mainSizer = wx.wxBoxSizer(wx.wxVERTICAL)

        -- Info text
        local infoText = string.format("Grid: %d x %d    Z Range: %.4f to %.4f (%.4f total)",
            xCount, yCount, zMin, zMax, zMax - zMin)
        mainSizer:Add(wx.wxStaticText(panel, wx.wxID_ANY, infoText), 0, wx.wxALL + wx.wxALIGN_CENTER, 10)

        -- Horizontal sizer for scale bar + heatmap
        local hSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)

        -- Scale bar with labels
        local scaleSizer = wx.wxBoxSizer(wx.wxVERTICAL)
        scaleSizer:Add(wx.wxStaticText(panel, wx.wxID_ANY, string.format("%.4f", zMax)), 0, wx.wxALIGN_CENTER, 0)
        scaleSizer:Add(wx.wxStaticBitmap(panel, wx.wxID_ANY, wx.wxBitmap(scaleImg)), 1, wx.wxEXPAND, 0)
        scaleSizer:Add(wx.wxStaticText(panel, wx.wxID_ANY, string.format("%.4f", zMin)), 0, wx.wxALIGN_CENTER, 0)
        hSizer:Add(scaleSizer, 0, wx.wxALL + wx.wxEXPAND, 5)

        -- Heatmap
        hSizer:Add(wx.wxStaticBitmap(panel, wx.wxID_ANY, wx.wxBitmap(img)), 1, wx.wxALL + wx.wxALIGN_CENTER, 5)
        mainSizer:Add(hSizer, 1, wx.wxALL + wx.wxEXPAND, 5)

        -- Apply/Abort buttons
        local btnSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
        local applyBtn = wx.wxButton(panel, wx.wxID_OK, "Apply")
        local abortBtn = wx.wxButton(panel, wx.wxID_CANCEL, "Abort")
        btnSizer:Add(applyBtn, 0, wx.wxALL, 5)
        btnSizer:Add(abortBtn, 0, wx.wxALL, 5)
        mainSizer:Add(btnSizer, 0, wx.wxALL + wx.wxALIGN_CENTER, 5)

        panel:SetSizer(mainSizer)
        mainSizer:Fit(dlg)
        dlg:Centre()

        local result = dlg:ShowModal()

        -- Clean up
        img:Destroy()
        scaleImg:Destroy()
        wx.wxSafeYield()
        collectgarbage("collect")
        collectgarbage("collect")
        dlg:Destroy()

        applyMap = (result == wx.wxID_OK)
    end

    -- Write response
    local respFile = io.open(responseFile, "w")
    if respFile then
        respFile:write(string.format("apply=%s\n", applyMap and "true" or "false"))
        respFile:close()
    end

    -- Clean up request files
    os.remove(requestFile)
    os.remove(dataFile)
end


-- Dynamic Dialog Screen Generator 
function ShowDialogScreen(inst)
    local tempPath = "C:\\Mach4Hobby\\Profiles\\BLP\\Temp\\"
    local sequence = mc.mcRegGetValue(mc.mcRegGetHandle(inst, "iRegs0/DialogSequence"))
    local requestFile = tempPath .. string.format("dialog_request_%d.txt", sequence)
    local responseFile = tempPath .. string.format("dialog_response_%d.txt", sequence)
    local fieldsFile = tempPath .. string.format("dialog_fields_%d.lua", sequence)
    
    -- Read fields from file
    local fieldsFunc = loadfile(fieldsFile)
    if not fieldsFunc then
        mc.mcCntlSetLastError(inst, "ShowDialogScreen: No fields file found")
        return nil
    end
    
    local fields = fieldsFunc()
    
    -- Read request parameters
    local file = io.open(requestFile, "r")
    if not file then
        mc.mcCntlSetLastError(inst, "ShowDialogScreen: No request file found")
        return nil
    end
    
    local request = {}
    for line in file:lines() do
        local key, value = line:match("^([^=]+)=(.*)$")
        if key then
            request[key] = value
        end
    end
    file:close()
    
    -- Create dialog with optional width from request (nil = auto-fit)
    local dialogWidth = tonumber(request.width)
    local dialog = wx.wxDialog(wx.NULL, wx.wxID_ANY, request.title or "Dialog",
                               wx.wxDefaultPosition, dialogWidth and wx.wxSize(dialogWidth, -1) or wx.wxDefaultSize)

    local panel = wx.wxPanel(dialog, wx.wxID_ANY)
    if dialogWidth then
        panel:SetMinSize(wx.wxSize(dialogWidth - 20, -1))
    end
    local sizer = wx.wxBoxSizer(wx.wxVERTICAL)
    
    local controls = {}
    local validationLabels = {}
    local connections = {}
    
    -- Helper to track connections
    local function connectAndTrack(control, id, event, handler)
        control:Connect(id, event, handler)
        table.insert(connections, {control = control, id = id, event = event})
    end
    
    -- Helper for horizontal lines
    local function HLine(p) return wx.wxStaticLine(p, wx.wxID_ANY) end
    
    -- Trigger all field updates
    local function triggerUpdates()
        -- enableIf names the checkbox that has to be ticked for this field to be used
        for _, field in ipairs(fields) do
            if field.enableIf then
                local enabled = controls[field.enableIf]:GetValue()
                controls[field.key]:Enable(enabled)
                controls[field.key .. "_label"]:Enable(enabled)
            end
        end

        panel:Layout()
    end
    
    -- Build each field
    for _, field in ipairs(fields) do
        
        if field.type == "instructions" then
            local text = wx.wxStaticText(panel, wx.wxID_ANY, field.text)
            local font = text:GetFont()
            -- bold = true: full-size bold callout; color = {r, g, b}: text colour
            if field.bold then
                font:SetWeight(wx.wxFONTWEIGHT_BOLD)
            else
                font:SetPointSize(font:GetPointSize() - 1)
            end
            text:SetFont(font)
            if type(field.color) == "table" then
                text:SetForegroundColour(wx.wxColour(field.color[1], field.color[2], field.color[3]))
            end
            if dialogWidth then text:Wrap(dialogWidth - 40) end  -- Wrap text to fit dialog with margins
            if field.tooltip then text:SetToolTip(field.tooltip) end
            sizer:Add(text, 0, wx.wxALL + wx.wxEXPAND, 10)
            
        elseif field.type == "direction" then
            local label = wx.wxStaticText(panel, wx.wxID_ANY, field.label)
            sizer:Add(label, 0, wx.wxALIGN_CENTER + wx.wxTOP, 10)
            
            -- Direction grid with full functionality
            local gridPanel = wx.wxPanel(panel, wx.wxID_ANY)
            local dirGrid = wx.wxGridSizer(3, 3, 5, 5)
            local buttons = {}
            local selectedDirection = field.default or 0
            
            local positions = {nil, 2, nil, 1, nil, 0, nil, 3, nil}
            
            for i = 1, 9 do
                if positions[i] then
                    local idx = positions[i]
                    local labels = {[0]="+X", [1]="-X", [2]="+Y", [3]="-Y"}
                    buttons[idx] = wx.wxToggleButton(gridPanel, wx.wxID_ANY, labels[idx])
                    buttons[idx]:SetMinSize(wx.wxSize(50, 30))
                    if field.tooltip then buttons[idx]:SetToolTip(field.tooltip) end
                    dirGrid:Add(buttons[idx], 0, wx.wxEXPAND)
                    
                    if idx == selectedDirection then
                        buttons[idx]:SetValue(true)
                    end
                    
                    connectAndTrack(buttons[idx], wx.wxID_ANY, wx.wxEVT_COMMAND_TOGGLEBUTTON_CLICKED,
                        function(event)
                            for j = 0, 3 do
                                buttons[j]:SetValue(j == idx)
                            end
                            selectedDirection = idx
                            
                            -- Handle onChange callback if present
                            if field.onChange then
                                triggerUpdates()
                            end
                        end)
                else
                    dirGrid:Add(wx.wxStaticText(gridPanel, wx.wxID_ANY, ""), 0, wx.wxEXPAND)
                end
            end
            
            controls[field.key] = {
                GetValue = function() return selectedDirection end,
                SetValue = function(newDir)
                    selectedDirection = newDir
                    for i = 0, 3 do
                        buttons[i]:SetValue(i == newDir)
                    end
                end,
                Enable = function(state)
                    for i = 0, 3 do buttons[i]:Enable(state) end
                end,
                buttons = buttons,
                EnableButton = function(idx, state)
                    if buttons[idx] then buttons[idx]:Enable(state) end
                end,
                EnableAxis = function(axis, state)
                    if axis == "X" then
                        buttons[0]:Enable(state)  -- +X
                        buttons[1]:Enable(state)  -- -X
                    elseif axis == "Y" then
                        buttons[2]:Enable(state)  -- +Y
                        buttons[3]:Enable(state)  -- -Y
                    end
                end
            }
            
            -- Handle constraintHandler if present
            if field.constraintHandler then
                -- Apply constraints based on field definition
                if field.disableXIfProbeY then
                    controls[field.key].EnableAxis("X", false)
                elseif field.disableYIfProbeX then
                    controls[field.key].EnableAxis("Y", false)
                end
            end
            
            gridPanel:SetSizer(dirGrid)
            sizer:Add(gridPanel, 0, wx.wxALIGN_CENTER + wx.wxALL, 10)
            
        elseif field.type == "radio" then
            local radioBox = wx.wxRadioBox(panel, wx.wxID_ANY, field.label,
                                          wx.wxDefaultPosition, wx.wxDefaultSize,
                                          field.options, field.columns or 2,
                                          wx.wxRA_SPECIFY_COLS)
            radioBox:SetSelection(field.default or 0)
            if field.tooltip then radioBox:SetToolTip(field.tooltip) end
            if field.disabledOptions then
                for _, idx in ipairs(field.disabledOptions) do
                    radioBox:Enable(idx, false)
                end
            end
            controls[field.key] = radioBox
            sizer:Add(radioBox, 0, wx.wxEXPAND + wx.wxALL, 5)

            connectAndTrack(radioBox, wx.wxID_ANY, wx.wxEVT_COMMAND_RADIOBOX_SELECTED,
                function(event)
                    if field.onChange then
                        triggerUpdates()
                    end
                end)

        elseif field.type == "choice" then
            local row = wx.wxBoxSizer(wx.wxHORIZONTAL)

            local label = wx.wxStaticText(panel, wx.wxID_ANY, field.label)
            label:SetMinSize(wx.wxSize(140, -1))
            controls[field.key .. "_label"] = label
            row:Add(label, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxALL, 5)

            local choice = wx.wxChoice(panel, wx.wxID_ANY, wx.wxDefaultPosition,
                                       wx.wxSize(180, -1), field.options)
            choice:SetSelection(field.default or 0)
            if field.tooltip then choice:SetToolTip(field.tooltip) end
            controls[field.key] = choice
            row:Add(choice, 1, wx.wxEXPAND + wx.wxALL, 5)

            sizer:Add(row, 0, wx.wxEXPAND)

            connectAndTrack(choice, wx.wxID_ANY, wx.wxEVT_COMMAND_CHOICE_SELECTED,
                function(event)
                    if field.onChange then
                        triggerUpdates()
                    end
                end)

        elseif field.type == "number" then
            local row = wx.wxBoxSizer(wx.wxHORIZONTAL)

            local label = wx.wxStaticText(panel, wx.wxID_ANY, field.label)
            label:SetMinSize(wx.wxSize(140, -1))
            controls[field.key .. "_label"] = label
            row:Add(label, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxALL, 5)

            -- Format based on whether it's an integer or decimal field
            local formatStr = field.isInteger and "%d" or string.format("%%.%df", field.decimals or 4)
            local textCtrl = wx.wxTextCtrl(panel, wx.wxID_ANY,
                string.format(formatStr, field.default or 0))
            textCtrl:SetMinSize(wx.wxSize(100, -1))
            if field.tooltip then textCtrl:SetToolTip(field.tooltip) end
            controls[field.key] = textCtrl
            row:Add(textCtrl, 1, wx.wxEXPAND + wx.wxALL, 5)
            
            sizer:Add(row, 0, wx.wxEXPAND)
            
            -- Validation label if validate present
            if field.validate then
                local validLabel = wx.wxStaticText(panel, wx.wxID_ANY, "")
                local font = validLabel:GetFont()
                font:SetPointSize(font:GetPointSize() - 1)
                validLabel:SetFont(font)
                validLabel:SetForegroundColour(wx.wxColour(200, 0, 0))
                if dialogWidth then validLabel:Wrap(dialogWidth - 180) end  -- Wrap text to fit available width
                sizer:Add(validLabel, 0, wx.wxEXPAND + wx.wxLEFT, 160)
                validationLabels[field.key] = validLabel
            end
            
            connectAndTrack(textCtrl, wx.wxID_ANY, wx.wxEVT_TEXT,
                function(event)
                    local value = tonumber(textCtrl:GetValue())
                    
                    -- Handle validation
                    if field.validate and value then
                        local isValid = true
                        local errorMsg = ""
                        
                        if field.validateMin and value < field.validateMin then
                            isValid = false
                            errorMsg = field.validateMsg or string.format("Must be >= %g", field.validateMin)
                        elseif field.validateMax and value > field.validateMax then
                            isValid = false
                            errorMsg = field.validateMsg or string.format("Must be <= %g", field.validateMax)
                        end
                        
                        if validationLabels[field.key] then
                            validationLabels[field.key]:SetLabel(isValid and "" or errorMsg)
                            if dialogWidth then validationLabels[field.key]:Wrap(dialogWidth - 180) end
                        end
                        textCtrl:SetForegroundColour(isValid and wx.wxBLACK or wx.wxColour(200, 0, 0))
                        textCtrl:Refresh()
                    end
                    
                    if field.onChange then
                        triggerUpdates()
                    end
                end)
            
        elseif field.type == "text" then
            local row = wx.wxBoxSizer(wx.wxHORIZONTAL)
            
            local label = wx.wxStaticText(panel, wx.wxID_ANY, field.label)
            label:SetMinSize(wx.wxSize(140, -1))
            controls[field.key .. "_label"] = label
            row:Add(label, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxALL, 5)
            
            local textCtrl = wx.wxTextCtrl(panel, wx.wxID_ANY, field.default or "")
            textCtrl:SetMinSize(wx.wxSize(150, -1))
            if field.tooltip then textCtrl:SetToolTip(field.tooltip) end
            controls[field.key] = textCtrl
            row:Add(textCtrl, 1, wx.wxEXPAND + wx.wxALL, 5)
            
            sizer:Add(row, 0, wx.wxEXPAND)
            
            connectAndTrack(textCtrl, wx.wxID_ANY, wx.wxEVT_TEXT,
                function(event)
                    if field.onChange then
                        triggerUpdates()
                    end
                end)
            
        elseif field.type == "checkbox" then
            local checkbox = wx.wxCheckBox(panel, wx.wxID_ANY, field.label)
            checkbox:SetValue(field.default == 1)
            if field.tooltip then checkbox:SetToolTip(field.tooltip) end
            controls[field.key] = checkbox
            sizer:Add(checkbox, 0, wx.wxALL, 5)
            
            connectAndTrack(checkbox, wx.wxID_ANY, wx.wxEVT_COMMAND_CHECKBOX_CLICKED,
                function(event)
                    if field.onChange then
                        triggerUpdates()
                    end
                end)
            
        elseif field.type == "description" then
            local text = wx.wxStaticText(panel, wx.wxID_ANY, field.text or "")
            local font = text:GetFont()
            font:SetPointSize(font:GetPointSize() - 1)
            font:SetStyle(wx.wxFONTSTYLE_ITALIC)
            text:SetFont(font)
            text:SetForegroundColour(wx.wxColour(60, 60, 60))
            controls[field.key] = text
            sizer:Add(text, 0, wx.wxEXPAND + wx.wxALL, 10)
            
        elseif field.type == "separator" then
            sizer:Add(HLine(panel), 0, wx.wxEXPAND + wx.wxALL, 10)
            
        elseif field.type == "grid" then
            local gridSizer = wx.wxFlexGridSizer(0, field.columns or 2, 5, field.spacing or 10)
            for col = 0, (field.columns or 2) - 1 do
                gridSizer:AddGrowableCol(col)
            end
            
            for _, child in ipairs(field.children) do
                local itemPanel = wx.wxPanel(panel, wx.wxID_ANY)
                local itemRow = wx.wxBoxSizer(wx.wxHORIZONTAL)
                
                local label = wx.wxStaticText(itemPanel, wx.wxID_ANY, child.label)
                label:SetMinSize(wx.wxSize(50, -1))
                controls[child.key .. "_label"] = label
                itemRow:Add(label, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxRIGHT, 2)
                
                local textCtrl = wx.wxTextCtrl(itemPanel, wx.wxID_ANY,
                    string.format("%.4f", child.default or 0))
                textCtrl:SetMinSize(wx.wxSize(child.width or 60, -1))
                if child.tooltip then textCtrl:SetToolTip(child.tooltip) end
                controls[child.key] = textCtrl
                itemRow:Add(textCtrl, 1, wx.wxEXPAND)
                
                connectAndTrack(textCtrl, wx.wxID_ANY, wx.wxEVT_TEXT,
                    function(event)
                        if child.onChange then
                            triggerUpdates()
                        end
                    end)
                
                itemPanel:SetSizer(itemRow)
                gridSizer:Add(itemPanel, 1, wx.wxEXPAND)
            end
            
            sizer:Add(gridSizer, 0, wx.wxEXPAND + wx.wxALL, 5)
            
        elseif field.type == "section" then
            local staticBox = wx.wxStaticBox(panel, wx.wxID_ANY, field.label)
            local boxSizer = wx.wxStaticBoxSizer(staticBox, wx.wxVERTICAL)
            
            local inner = wx.wxPanel(panel, wx.wxID_ANY)
            local innerSizer = wx.wxBoxSizer(wx.wxVERTICAL)
            
            for _, child in ipairs(field.children) do
                if child.type == "instructions" then
                    local text = wx.wxStaticText(inner, wx.wxID_ANY, child.text)
                    if child.tooltip then text:SetToolTip(child.tooltip) end
                    innerSizer:Add(text, 0, wx.wxALL, 5)

                elseif child.type == "number" then
                    local row = wx.wxBoxSizer(wx.wxHORIZONTAL)
                    local label = wx.wxStaticText(inner, wx.wxID_ANY, child.label)
                    label:SetMinSize(wx.wxSize(120, -1))
                    row:Add(label, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxALL, 5)
                    
                    local textCtrl = wx.wxTextCtrl(inner, wx.wxID_ANY,
                        string.format("%.4f", child.default or 0))
                    if child.tooltip then textCtrl:SetToolTip(child.tooltip) end
                    controls[child.key] = textCtrl
                    row:Add(textCtrl, 1, wx.wxEXPAND + wx.wxALL, 5)
                    
                    connectAndTrack(textCtrl, wx.wxID_ANY, wx.wxEVT_TEXT,
                        function(event)
                            if child.onChange then
                                triggerUpdates()
                            end
                        end)
                    
                    innerSizer:Add(row, 0, wx.wxEXPAND)

                elseif child.type == "radio" then
                    local radioBox = wx.wxRadioBox(inner, wx.wxID_ANY, child.label or "",
                                                  wx.wxDefaultPosition, wx.wxDefaultSize,
                                                  child.options, child.columns or 2,
                                                  wx.wxRA_SPECIFY_COLS)
                    radioBox:SetSelection(child.default or 0)
                    if child.tooltip then radioBox:SetToolTip(child.tooltip) end
                    controls[child.key] = radioBox
                    innerSizer:Add(radioBox, 0, wx.wxEXPAND + wx.wxALL, 5)

                    connectAndTrack(radioBox, wx.wxID_ANY, wx.wxEVT_COMMAND_RADIOBOX_SELECTED,
                        function(event)
                            if child.onChange then
                                triggerUpdates()
                            end
                        end)

                elseif child.type == "checkbox" then
                    local checkbox = wx.wxCheckBox(inner, wx.wxID_ANY, child.label)
                    checkbox:SetValue(child.default == 1)
                    if child.tooltip then checkbox:SetToolTip(child.tooltip) end
                    controls[child.key] = checkbox
                    innerSizer:Add(checkbox, 0, wx.wxALL, 5)

                    connectAndTrack(checkbox, wx.wxID_ANY, wx.wxEVT_COMMAND_CHECKBOX_CLICKED,
                        function(event)
                            if child.onChange then
                                triggerUpdates()
                            end
                        end)
                end
            end

            inner:SetSizer(innerSizer)
            boxSizer:Add(inner, 0, wx.wxEXPAND)
            sizer:Add(boxSizer, 0, wx.wxEXPAND + wx.wxALL, 5)
        end
    end
    
    -- Initial update
    triggerUpdates()
    
    -- Buttons
    sizer:Add(HLine(panel), 0, wx.wxEXPAND + wx.wxALL, 10)
    local buttonSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    
    local ALT_MODAL_RESULT = 2  -- distinct from wxID_OK/wxID_CANCEL, used only for the optional third button

    local okButton = wx.wxButton(panel, wx.wxID_OK, request.okLabel or "OK")
    okButton:SetDefault()
    local cancelButton = wx.wxButton(panel, wx.wxID_CANCEL, request.cancelLabel or "Cancel")

    buttonSizer:Add(okButton, 0, wx.wxALL, 5)
    buttonSizer:Add(cancelButton, 0, wx.wxALL, 5)

    local altButton = nil
    if request.altLabel and request.altLabel ~= "" then
        altButton = wx.wxButton(panel, wx.wxID_ANY, request.altLabel)
        altButton:Connect(wx.wxEVT_COMMAND_BUTTON_CLICKED, function(event)
            dialog:EndModal(ALT_MODAL_RESULT)
        end)
        buttonSizer:Add(altButton, 0, wx.wxALL, 5)
    end

    sizer:Add(buttonSizer, 0, wx.wxALIGN_CENTER + wx.wxALL, 10)
    
    panel:SetSizer(sizer)
    
    local root = wx.wxBoxSizer(wx.wxVERTICAL)
    root:Add(panel, 1, wx.wxEXPAND + wx.wxLEFT + wx.wxRIGHT, 10)
    dialog:SetSizer(root)
    dialog:Fit()
    dialog:Centre()
    
    -- Show and collect results
    local result = nil
    local modalResult = dialog:ShowModal()
    local buttonPressed = "cancel"
    if modalResult == wx.wxID_OK or modalResult == ALT_MODAL_RESULT then
        buttonPressed = (modalResult == ALT_MODAL_RESULT) and "alt" or "ok"
        result = {}

        -- Collect all values
        for _, field in ipairs(fields) do
            if controls[field.key] and field.key then
                if field.type == "direction" then
                    result[field.key] = controls[field.key].GetValue()
                elseif field.type == "radio" then
                    result[field.key] = controls[field.key]:GetSelection()
                elseif field.type == "choice" then
                    result[field.key] = controls[field.key]:GetSelection()
                elseif field.type == "number" then
                    result[field.key] = tonumber(controls[field.key]:GetValue())
                elseif field.type == "text" then
                    result[field.key] = controls[field.key]:GetValue()
                elseif field.type == "checkbox" then
                    result[field.key] = controls[field.key]:GetValue()
                end
            end
            
            -- Collect grid children
            if field.type == "grid" and field.children then
                for _, child in ipairs(field.children) do
                    if controls[child.key] then
                        result[child.key] = tonumber(controls[child.key]:GetValue())
                    end
                end
            end
            
            -- Collect section children
            if field.type == "section" and field.children then
                for _, child in ipairs(field.children) do
                    if controls[child.key] then
                        if child.type == "number" then
                            result[child.key] = tonumber(controls[child.key]:GetValue())
                        elseif child.type == "radio" then
                            result[child.key] = controls[child.key]:GetSelection()
                        elseif child.type == "checkbox" then
                            result[child.key] = controls[child.key]:GetValue()
                        end
                    end
                end
            end
        end
    end
    
    -- Cleanup
    for _, conn in ipairs(connections) do
        pcall(function()
            conn.control:Disconnect(conn.id, conn.event)
        end)
    end
    connections = nil
    controls = nil
    validationLabels = nil
    
    wx.wxSafeYield()
    collectgarbage("collect")
    collectgarbage("collect")
    
    dialog:Destroy()
    
    -- Write response
    local respFile = io.open(responseFile, "w")
    if respFile then
        if result then
            respFile:write("success=true\n")
            respFile:write(string.format("dialogButton=%s\n", buttonPressed))
            for k, v in pairs(result) do
                respFile:write(string.format("%s=%s\n", k, tostring(v)))
            end
        else
            respFile:write("success=false\n")
        end
        respFile:close()
    end
    
    -- Clean up request files
    os.remove(requestFile)
    os.remove(fieldsFile)
    
    return result
end




if MachineLog then
    MachineLog.Start()
    MachineLog.TrackActions({
        "CycleStart", "CycleStop", "RecoverThenReset", "RefAllHome", "ToggleSpindle",
        "MachinePark", "ReturnToMachineZero", "TargetMove", "MeasureCurrentTool", "SelectToolDialog",
        "DeployVirtual", "SetWorkOffset", "CancelG68", "SetCenter", "ToggleHeightOffset",
        "ToggleSoftLimits", "KeyboardInputsToggle", "ToggleAuxOutput", "ToggleAutomation",
        "ToggleLaserEnable", "SetFRO", "SetRRO", "SetSRO", "SystemSettings", "KeytopSettings", "MaintenanceDialog"
    })
end

--Must be at the END of the script
UIUpdateTimer = wx.wxTimer()
UIUpdateTimer:Connect(wx.wxEVT_TIMER, function(event)
    UIFlashCounter = (UIFlashCounter + 1) % 1000
    UpdateUIStates()
    UpdateDynamicLabels()
    ButtonEnable()
    if MachineLog then MachineLog.Poll() end
end)
UIUpdateTimer:Start(100)