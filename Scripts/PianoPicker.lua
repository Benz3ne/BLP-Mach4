-- ===== PIANO PICKER =====
-- The "Select piano" window of the Key Cutting tab (KeyCutting.lua). It asks for an existing
-- piano or a new one. A new piano whose serial number is already in use is offered the existing
-- piano first, so one piano doesn't end up under two names.
--
-- Pianos are named <Make>_<Serial>, like their folders in Logs.

local PianoPicker = {}

local WIDTH, LIST_HEIGHT = 460, 300
local GAP = 10

local function split(name)
    return name:match("^(.*)_([^_]*)$")
end

-- "Steinway_423387" as "Steinway, serial 423387"
function PianoPicker.title(name)
    local make, serial = split(name)
    return make and make .. ", serial " .. serial or name
end

-- "Hallet Davis" and "HalletDavis" are the same make
local function plain(make)
    return (make:lower():gsub("[^%w]", ""))
end

-- The existing piano with this serial number, preferably of the same make, or nil
local function findSerial(pianos, make, serial)
    local found = nil
    for _, piano in ipairs(pianos) do
        local itsMake, itsSerial = split(piano.name)
        if tonumber(itsSerial) == tonumber(serial) then
            if plain(itsMake) == plain(make) then return piano end
            found = found or piano
        end
    end
    return found
end

-- What is wrong with a new piano's make or serial number, or nil
local function problem(make, serial)
    if make == "" then return "Enter the make." end
    if make:find('[\\/:*?"<>|]') then return 'The make can\'t contain \\ / : * ? " < > or |' end
    if not serial:match("^%d+$") then return "Enter the serial number, digits only." end
    return nil
end

-- Asks which piano to work on. pianos: {name, newest, newestHalf}, newest first.
-- Returns its name and the half to show, or nil when cancelled.
function PianoPicker.choose(parent, pianos)
    local dialog = wx.wxDialog(parent, wx.wxID_ANY, "Select piano", wx.wxDefaultPosition, wx.wxDefaultSize,
        wx.wxDEFAULT_DIALOG_STYLE)
    local font = dialog:GetFont()
    font:SetPointSize(12)
    dialog:SetFont(font)

    -- ----- The question -----

    local start = wx.wxPanel(dialog, wx.wxID_ANY)
    local existingButton = wx.wxButton(start, wx.wxID_ANY, "Select an existing piano",
        wx.wxDefaultPosition, wx.wxSize(WIDTH, 60))
    local newButton = wx.wxButton(start, wx.wxID_ANY, "Create a new piano",
        wx.wxDefaultPosition, wx.wxSize(WIDTH, 60))
    existingButton:Enable(#pianos > 0)
    local startSizer = wx.wxBoxSizer(wx.wxVERTICAL)
    startSizer:Add(existingButton, 0, wx.wxBOTTOM, GAP)
    startSizer:Add(newButton, 0, 0, 0)
    start:SetSizer(startSizer)

    -- ----- Existing pianos -----

    local existing = wx.wxPanel(dialog, wx.wxID_ANY)
    local list = wx.wxListBox(existing, wx.wxID_ANY, wx.wxDefaultPosition, wx.wxSize(WIDTH, LIST_HEIGHT))
    for _, piano in ipairs(pianos) do
        list:Append(PianoPicker.title(piano.name) .. os.date("   (%b %d, %Y)", piano.newest))
    end
    local existingSizer = wx.wxBoxSizer(wx.wxVERTICAL)
    existingSizer:Add(wx.wxStaticText(existing, wx.wxID_ANY, "Last used first:"), 0, wx.wxBOTTOM, GAP / 2)
    existingSizer:Add(list, 0, 0, 0)
    existing:SetSizer(existingSizer)

    -- ----- A new piano -----

    local new = wx.wxPanel(dialog, wx.wxID_ANY)
    local makeBox = wx.wxTextCtrl(new, wx.wxID_ANY, "")
    local serialBox = wx.wxTextCtrl(new, wx.wxID_ANY, "")
    local newSizer = wx.wxFlexGridSizer(2, 2, GAP, GAP)
    newSizer:AddGrowableCol(1)
    newSizer:Add(wx.wxStaticText(new, wx.wxID_ANY, "Make"), 0, wx.wxALIGN_CENTER_VERTICAL)
    newSizer:Add(makeBox, 1, wx.wxEXPAND)
    newSizer:Add(wx.wxStaticText(new, wx.wxID_ANY, "Serial number"), 0, wx.wxALIGN_CENTER_VERTICAL)
    newSizer:Add(serialBox, 1, wx.wxEXPAND)
    new:SetSizer(newSizer)
    new:SetMinSize(wx.wxSize(WIDTH, -1))

    -- ----- Buttons -----

    local backButton = wx.wxButton(dialog, wx.wxID_ANY, "Back", wx.wxDefaultPosition, wx.wxSize(110, 40))
    local okButton = wx.wxButton(dialog, wx.wxID_OK, "OK", wx.wxDefaultPosition, wx.wxSize(110, 40))
    local cancelButton = wx.wxButton(dialog, wx.wxID_CANCEL, "Cancel", wx.wxDefaultPosition, wx.wxSize(110, 40))
    local buttonSizer = wx.wxBoxSizer(wx.wxHORIZONTAL)
    buttonSizer:Add(backButton, 0, 0, 0)
    buttonSizer:AddStretchSpacer(1)
    buttonSizer:Add(okButton, 0, wx.wxRIGHT, GAP)
    buttonSizer:Add(cancelButton, 0, 0, 0)

    local sizer = wx.wxBoxSizer(wx.wxVERTICAL)
    for _, panel in ipairs({start, existing, new}) do sizer:Add(panel, 0, wx.wxALL, 2 * GAP) end
    sizer:Add(buttonSizer, 0, wx.wxEXPAND + wx.wxLEFT + wx.wxRIGHT + wx.wxBOTTOM, 2 * GAP)
    dialog:SetSizer(sizer)

    local function showPanel(shown)
        for _, panel in ipairs({start, existing, new}) do panel:Show(panel == shown) end
        backButton:Show(shown ~= start)
        okButton:Show(shown ~= start)
        okButton:SetDefault()
        sizer:SetSizeHints(dialog)
        dialog:Fit()
        dialog:Centre()
    end

    -- ----- Answers -----

    local chosen, chosenHalf = nil, nil
    local function finish(name, half)
        chosen, chosenHalf = name, half
        dialog:EndModal(wx.wxID_OK)
    end

    local function useSelected()
        local piano = pianos[list:GetSelection() + 1]
        if piano then finish(piano.name, piano.newestHalf) end
    end

    local function createPiano()
        local make = makeBox:GetValue():match("^%s*(.-)%s*$")
        local serial = serialBox:GetValue():match("^%s*(.-)%s*$")
        local wrong = problem(make, serial)
        if wrong then
            wx.wxMessageBox(wrong, "New piano", wx.wxOK + wx.wxICON_WARNING, dialog)
            return
        end

        local name = string.format("%s_%d", make, tonumber(serial))
        local same = findSerial(pianos, make, serial)
        if same then
            local isSameMake = plain(split(same.name)) == plain(make)
            local answer = wx.wxMessageBox(string.format(
                "There is already a piano with this serial number:\n\n%s\nLast used %s\n\n" ..
                "Yes: use that piano\nNo: %s", PianoPicker.title(same.name), os.date("%b %d, %Y", same.newest),
                isSameMake and "go back" or "create " .. PianoPicker.title(name)),
                "Piano already exists", wx.wxYES_NO + wx.wxICON_QUESTION, dialog)
            if answer == wx.wxYES then
                finish(same.name, same.newestHalf)
                return
            end
            if isSameMake then return end
        end
        finish(name, "Lower")
    end

    dialog:Connect(existingButton:GetId(), wx.wxEVT_COMMAND_BUTTON_CLICKED, function()
        list:SetSelection(0)
        showPanel(existing)
        list:SetFocus()
    end)
    dialog:Connect(newButton:GetId(), wx.wxEVT_COMMAND_BUTTON_CLICKED, function()
        showPanel(new)
        makeBox:SetFocus()
    end)
    dialog:Connect(backButton:GetId(), wx.wxEVT_COMMAND_BUTTON_CLICKED, function() showPanel(start) end)
    dialog:Connect(list:GetId(), wx.wxEVT_COMMAND_LISTBOX_DOUBLECLICKED, useSelected)
    dialog:Connect(wx.wxID_OK, wx.wxEVT_COMMAND_BUTTON_CLICKED, function()
        if existing:IsShown() then useSelected() else createPiano() end
    end)

    showPanel(start)
    dialog:ShowModal()
    dialog:Destroy()
    return chosen, chosenHalf
end

return PianoPicker
