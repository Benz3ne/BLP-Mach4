-- ===== 3D TOOLPATH VIEW =====
-- Reads a half's .tap file and shows it in its own window: the finished keytops
-- with every cutting pass around them. Opened from the Key Cutting tab.
--
-- Drag to turn, right-drag to slide, wheel to zoom. The slider steps through the cut.
-- It only looks at files. It never moves the machine or changes a toolpath.

local ToolpathView = {}

local inst = mc.mcGetInstance()


-- ---------- Settings (inches, G55) ----------

ToolpathView.FIRST_KEY_X, ToolpathView.KEY_SPACING, ToolpathView.KEYS_PER_HALF = 1.75, 1.7, 26
local FIRST_KEY_X, KEY_SPACING, KEYS_PER_HALF =
    ToolpathView.FIRST_KEY_X, ToolpathView.KEY_SPACING, ToolpathView.KEYS_PER_HALF

local PLASTIC = 0.070               -- thickness of the keytop plastic
local FRONT_Y = -1.351              -- front edge of the finished keytop
local FRONT_BOTTOM_Z = -0.575       -- lower edge of the front plastic
local FRONT_PLASTIC_Y = -1.2        -- the front plastic is everything ahead of this
local DATUM_Y = -1.25               -- keys are turned about this point
local MIDDLE_Y = 1.8                -- where the view is centered on a key
local QUEUED_FILE = "FinalShapingWithBlowOff.tap"   -- what M211 queues: the .tap plus blow-off
local FOLLOW_MS = 500               -- how often the slider catches up with a running cut

local VIEWS = {
    {label = "3D",    turn = -35, tilt = 35},
    {label = "Top",   turn = 0,   tilt = 90},
    {label = "Front", turn = 0,   tilt = 0},
    {label = "Side",  turn = 90,  tilt = 0},
}

local BACKGROUND = "#F7F8FA"
local PLASTIC_COLOR, WOOD_COLOR = {250, 248, 240}, {205, 172, 125}
local EDGE_COLOR, PROBE_COLOR, RAPID_COLOR, TOOL_BODY_COLOR = "#8A8F94", "#D35400", "#B0B7BE", "#C0392B"

local TOOLS = {
    [15] = {color = "#8E9AA6", label = "Top rough"},     -- only in toolpaths made before T17 took this over
    [19] = {color = "#1F5FBF", label = "Top finish"},
    [14] = {color = "#E0218A", label = "Corners rough"},
    [16] = {color = "#7D3C98", label = "Corners"},
    [13] = {color = "#C0392B", label = "Chamfer"},
    [17] = {color = "#5D6D7E", label = "Rough"},
    [11] = {color = "#148F77", label = "Front left"},
    [12] = {color = "#B7950B", label = "Front right"},
    [18] = {color = "#6E2C00", label = "Underpass"},
}


-- ---------- Reading a .tap file ----------

local function titleCase(text)
    return (text:lower():gsub("^%l", string.upper))
end

-- Which key position (1-26) an X belongs to
local function positionAt(x)
    return math.max(1, math.min(KEYS_PER_HALF, math.floor((x - FIRST_KEY_X) / KEY_SPACING + 0.5) + 1))
end

-- Splits a .tap into operations. Each move is {x1, y1, z1, x2, y2, z2, line = file line} and is
-- filed under the key position it is at, so drawing only visits the keys on show.
function ToolpathView.read(path)
    local operations, current = {}, nil
    local diameters = {}
    local shoulder, lipFillet       -- only in files made by KeyToolpaths.lua
    local x, y, z, motion, lineNumber = nil, nil, nil, 0, 0

    local function file(moves, position, move)
        moves[position] = moves[position] or {}
        table.insert(moves[position], move)
    end

    -- A move along several keys is cut into one piece for each
    local function addMove(moves, x1, y1, z1, x2, y2, z2)
        local from, to = positionAt(x1), positionAt(x2)
        local step = from <= to and 1 or -1
        local px, py, pz = x1, y1, z1
        for position = from, to, step do
            local qx, qy, qz = x2, y2, z2
            if position ~= to then
                qx = FIRST_KEY_X + (position - 1 + step / 2) * KEY_SPACING
                local share = (qx - x1) / (x2 - x1)
                qy, qz = y1 + (y2 - y1) * share, z1 + (z2 - z1) * share
            end
            file(moves, position, {px, py, pz, qx, qy, qz, line = lineNumber})
            px, py, pz = qx, qy, qz
        end
    end

    for line in io.lines(path) do
        lineNumber = lineNumber + 1
        local comment = line:match("^%(([^()]*)%)")
        if comment then
            -- "(L TOP FACE FINISH)" starts an operation; "(T19 D=0.228 ...)" describes a tool
            shoulder = shoulder or tonumber(comment:match("SHOULDER=([%d.]+)"))
            lipFillet = lipFillet or tonumber(comment:match("LIP=([%d.]+)"))
            local tool, diameter = comment:match("^T(%d+) D=([%d.]+)")
            if tool then diameters[tonumber(tool)] = tonumber(diameter) end
            local name = comment:match("^[LU] (.+)")
            if name then
                current = {name = titleCase(name), firstLine = lineNumber, moves = {}, rapids = {}}
                table.insert(operations, current)
                x, y, z = nil, nil, nil     -- the tool change leaves the last position
            end
        elseif current and not line:find("G53") then
            current.tool = current.tool or tonumber(line:match("T(%d+) M6"))
            for code in line:gmatch("G(%d+)") do
                if tonumber(code) <= 3 then motion = tonumber(code) end
            end
            local newX = tonumber(line:match("X(%-?[%d.]+)")) or x
            local newY = tonumber(line:match("Y(%-?[%d.]+)")) or y
            local newZ = tonumber(line:match("Z(%-?[%d.]+)")) or z
            local moved = newX ~= x or newY ~= y or newZ ~= z
            local i, j = line:match("I(%-?[%d.]+)"), line:match("J(%-?[%d.]+)")
            if x and y and z and moved and motion <= 1 then
                addMove(motion == 0 and current.rapids or current.moves, x, y, z, newX, newY, newZ)
            elseif x and y and z and motion >= 2 and i and j then
                local cx, cy = x + tonumber(i), y + tonumber(j)
                local radius = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2)
                local from, to = math.atan(y - cy, x - cx), math.atan(newY - cy, newX - cx)
                if motion == 2 and to >= from then to = to - 2 * math.pi end
                if motion == 3 and to <= from then to = to + 2 * math.pi end
                local pieces = math.ceil(math.abs(to - from) / math.rad(20))
                local px, py, pz = x, y, z
                for piece = 1, pieces do
                    local a = from + (to - from) * piece / pieces
                    local qx, qy = cx + radius * math.cos(a), cy + radius * math.sin(a)
                    local qz = z + (newZ - z) * piece / pieces
                    addMove(current.moves, px, py, pz, qx, qy, qz)
                    px, py, pz = qx, qy, qz
                end
            end
            x, y, z = newX, newY, newZ
        end
    end
    return {operations = operations, lineCount = lineNumber, diameters = diameters,
        shoulder = shoulder, lipFillet = lipFillet}
end

-- The operation that owns a line of the file
function ToolpathView.operationAt(toolpath, line)
    local found = nil
    for _, operation in ipairs(toolpath.operations) do
        if line >= operation.firstLine then found = operation end
    end
    return found
end

-- Line of the shaping file that is being cut now, or nil when it isn't running
function ToolpathView.runningLine()
    local file = mc.mcCntlGetGcodeFileName(inst):match("[^\\]+$")
    local state = mc.mcCntlGetState(inst)
    if file ~= QUEUED_FILE or state < 100 or state >= 200 then return nil end
    return mc.mcCntlGetGcodeLineNbr(inst)
end


-- ---------- The window ----------

-- Opens the window on one half. The half comes from KeyCutting.lua's readHalf. Returns the view with:
--   view.show(half, position)   show another half or key
--   view.update(half)           the half on show was read again from its files
--   view.isOpen()
function ToolpathView.open(parent, firstHalf, firstPosition)
    local half, position, showAll = firstHalf, firstPosition, false
    local turn, tilt = VIEWS[1].turn, VIEWS[1].tilt
    local target = {x = 0, y = MIDDLE_Y, z = 0}
    local scale = 100               -- pixels per inch
    local line = 0                  -- the cut is shown up to this line of the file
    local layers = {keytop = true, probe = false, rapids = false}
    for tool in pairs(TOOLS) do layers[tool] = true end
    local open = true

    local frame = wx.wxFrame(parent, wx.wxID_ANY, "Toolpath", wx.wxDefaultPosition, wx.wxSize(1100, 720),
        wx.wxDEFAULT_FRAME_STYLE + wx.wxFRAME_FLOAT_ON_PARENT + wx.wxFRAME_NO_TASKBAR)
    local body = wx.wxPanel(frame, wx.wxID_ANY)
    local canvas = wx.wxPanel(body, wx.wxID_ANY)
    canvas:SetBackgroundStyle(wx.wxBG_STYLE_PAINT)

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

    local picture, pictureIsOld = nil, true
    local function redraw()
        pictureIsOld = true
        canvas:Refresh(false)
    end

    -- ----- Turning inches into pixels -----
    -- right and up are the screen directions, toward points at the viewer. All in machine axes.

    local right, up, toward = {}, {}, {}
    local centerX, centerY = 0, 0

    local function aim()
        local a, b = math.rad(turn), math.rad(tilt)
        right = {math.cos(a), math.sin(a)}
        up = {-math.sin(a) * math.sin(b), math.cos(a) * math.sin(b), math.cos(b)}
        toward = {math.sin(a) * math.cos(b), -math.cos(a) * math.cos(b), math.sin(b)}
        local size = canvas:GetClientSize()
        centerX, centerY = size:GetWidth() / 2, size:GetHeight() / 2
    end

    local function project(x, y, z)
        local dx, dy, dz = x - target.x, y - target.y, z - target.z
        return math.floor(centerX + (dx * right[1] + dy * right[2]) * scale + 0.5),
            math.floor(centerY - (dx * up[1] + dy * up[2] + dz * up[3]) * scale + 0.5)
    end

    local function shownKeys()
        if not showAll then return {half.keys[position]} end
        local keys = {}
        for i, key in ipairs(half.keys) do keys[i] = key end
        table.sort(keys, function(a, b) return a.x * toward[1] < b.x * toward[1] end)   -- farthest first
        return keys
    end

    -- ----- Drawing -----

    -- The finished keytop: white plastic on top and in front, wood under it
    local function drawKeytop(dc, key)
        local topZ = half.keyHeight + PLASTIC

        local function shaded(color, light)
            return string.format("#%02X%02X%02X", math.floor(color[1] * light), math.floor(color[2] * light),
                math.floor(color[3] * light))
        end
        local function wall(a, b, lowZ, highZ, color, light)
            local shade = shaded(color, light)
            dc:SetPen(pen(shade))
            dc:SetBrush(brush(shade))
            dc:DrawPolygon({{project(a[1], a[2], lowZ)}, {project(b[1], b[2], lowZ)},
                {project(b[1], b[2], highZ)}, {project(a[1], a[2], highZ)}})
        end

        -- The outline runs counterclockwise, so each wall faces to the right of its direction
        local walls = {}
        for i = 1, #key.outline - 1 do
            local a, b = key.outline[i], key.outline[i + 1]
            local dx, dy = b[1] - a[1], b[2] - a[2]
            local length = math.sqrt(dx * dx + dy * dy)
            local facing = (dy * toward[1] - dx * toward[2]) / length
            if facing > 0.001 then
                local near = (a[1] + b[1]) * toward[1] + (a[2] + b[2]) * toward[2]
                -- A fixed light from the front left, in ten steps
                local light = 0.78 + 0.18 * math.floor((dx * 0.85 - dy * 0.5) / length * 10 + 0.5) / 10
                table.insert(walls, {a = a, b = b, near = near, light = light})
            end
        end
        table.sort(walls, function(a, b) return a.near < b.near end)
        for _, w in ipairs(walls) do
            local isFront = w.a[2] < FRONT_PLASTIC_Y and w.b[2] < FRONT_PLASTIC_Y
            local plasticBottom = isFront and FRONT_BOTTOM_Z or half.keyHeight
            wall(w.a, w.b, FRONT_BOTTOM_Z, plasticBottom, WOOD_COLOR, w.light)
            wall(w.a, w.b, plasticBottom, topZ, PLASTIC_COLOR, w.light)
        end

        local top = {}
        for i, p in ipairs(key.outline) do top[i] = {project(p[1], p[2], topZ)} end
        dc:SetPen(pen(EDGE_COLOR))
        dc:SetBrush(brush(shaded(PLASTIC_COLOR, 1)))
        dc:DrawPolygon(top)
    end

    -- Is this point on the viewer's side of the key? Then it is drawn over the keytop, else under it.
    local function inFrontOfKey(key, x, y, z)
        if z > half.keyHeight + PLASTIC and toward[3] > 0.001 then return true end
        local size = key.size
        local a = math.rad(-size.angle)
        local dx, dy = x - size.x, y - DATUM_Y - half.frontShift
        local across = dx * math.cos(a) - dy * math.sin(a)
        local isTail = y > half.shoulderY
        local left = -size.width / 2 + (isTail and half.tailInset(size, "left", y) or 0)
        local rightSide = size.width / 2 - (isTail and half.tailInset(size, "right", y) or 0)
        if toward[1] > 0.001 and across > rightSide then return true end
        if toward[1] < -0.001 and across < left then return true end
        return toward[2] < -0.001 and y < FRONT_Y + half.frontShift
    end

    local function drawMoves(dc, key, inFront)
        for _, operation in ipairs(half.toolpath.operations) do
            for _, layer in ipairs({"rapids", "moves"}) do
                local isOn = layers[operation.tool] and (layer == "moves" or layers.rapids)
                if isOn and operation.firstLine <= line then
                    dc:SetPen(pen(layer == "rapids" and RAPID_COLOR or TOOLS[operation.tool].color))
                    for _, m in ipairs(operation[layer][key.position] or {}) do
                        if m.line > line then break end
                        if inFrontOfKey(key, (m[1] + m[4]) / 2, (m[2] + m[5]) / 2, (m[3] + m[6]) / 2) == inFront then
                            local x1, y1 = project(m[1], m[2], m[3])
                            local x2, y2 = project(m[4], m[5], m[6])
                            dc:DrawLine(x1, y1, x2, y2)
                        end
                    end
                end
            end
        end
    end

    local function drawProbes(dc, key)
        dc:SetPen(pen(PROBE_COLOR))
        dc:SetBrush(brush(PROBE_COLOR))
        for _, side in ipairs(key.points) do
            for _, p in ipairs(side) do
                local x, y = project(p.x, p.y, half.keyHeight)
                dc:DrawCircle(x, y, 3)
            end
        end
    end

    -- The cutter at the end of the shown part of the cut
    local function drawTool(dc)
        local operation = ToolpathView.operationAt(half.toolpath, line)
        if not operation or line >= half.toolpath.lineCount then return end
        local last = nil
        for _, layer in ipairs({operation.moves, operation.rapids}) do
            for _, moves in pairs(layer) do
                for _, m in ipairs(moves) do
                    if m.line > line then break end
                    if not last or m.line >= last.line then last = m end
                end
            end
        end
        if not last then return end
        local radius = (half.toolpath.diameters[operation.tool] or 0.25) / 2
        dc:SetPen(pen(TOOL_BODY_COLOR, 2))
        dc:SetBrush(wx.wxTRANSPARENT_BRUSH)
        for _, height in ipairs({0, 0.6}) do
            local ring = {}
            for i = 1, 24 do
                local a = math.rad(i * 15)
                ring[i] = {project(last[4] + radius * math.cos(a), last[5] + radius * math.sin(a), last[6] + height)}
            end
            dc:DrawPolygon(ring)
        end
        for _, side in ipairs({-1, 1}) do
            local x, y = last[4] + side * radius * right[1], last[5] + side * radius * right[2]
            local x1, y1 = project(x, y, last[6])
            local x2, y2 = project(x, y, last[6] + 0.6)
            dc:DrawLine(x1, y1, x2, y2)
        end
    end

    local function paint(dc)
        aim()
        dc:SetBackground(brush(BACKGROUND))
        dc:Clear()
        for _, key in ipairs(shownKeys()) do
            if half.toolpath and key.outline then drawMoves(dc, key, false) end
            if layers.keytop and key.outline then drawKeytop(dc, key) end
            if half.toolpath and key.outline then drawMoves(dc, key, true) end
            if layers.probe and key.points then drawProbes(dc, key) end
        end
        if half.toolpath then drawTool(dc) end
    end

    -- ----- Controls -----

    local title = wx.wxStaticText(body, wx.wxID_ANY, "")
    title:SetFont(wx.wxFont(13, wx.wxFONTFAMILY_SWISS, wx.wxFONTSTYLE_NORMAL, wx.wxFONTWEIGHT_BOLD))
    local slider = wx.wxSlider(body, wx.wxID_ANY, 1, 1, 2)
    local progress = wx.wxStaticText(body, wx.wxID_ANY, "")

    local function button(sizer, label, action)
        local control = wx.wxButton(body, wx.wxID_ANY, label, wx.wxDefaultPosition, wx.wxSize(62, 32))
        sizer:Add(control, 0, wx.wxRIGHT, 4)
        body:Connect(control:GetId(), wx.wxEVT_COMMAND_BUTTON_CLICKED, function()
            action()
            redraw()
        end)
    end

    local function fit()
        local size = canvas:GetClientSize()
        local first, last = position, position
        if showAll then first, last = 1, KEYS_PER_HALF end
        target.x = FIRST_KEY_X + ((first + last) / 2 - 1) * KEY_SPACING
        target.y, target.z = MIDDLE_Y, 0
        aim()
        -- Size of the box around the shown keys, as seen from here
        local wide, long, high = (last - first + 1) * KEY_SPACING, 7.5, 1.5
        local seenWide = math.abs(right[1]) * wide + math.abs(right[2]) * long
        local seenHigh = math.abs(up[1]) * wide + math.abs(up[2]) * long + math.abs(up[3]) * high
        scale = 0.95 * math.min(size:GetWidth() / seenWide, size:GetHeight() / seenHigh)
    end

    local function describe()
        local keyText = showAll and "all keys" or "key " .. half.keys[position].number
        local preview = half.isPreview and ", preview before the trim" or ""
        title:SetLabel(half.folder:gsub("_", " ") .. ", " .. keyText .. preview)
        if not half.toolpath then
            progress:SetLabel("No toolpath made yet")
        else
            local operation = ToolpathView.operationAt(half.toolpath, line)
            progress:SetLabel(line >= half.toolpath.lineCount and "Whole cut" or
                operation and string.format("%s (T%d)", operation.name, operation.tool) or "Start")
        end
        body:Layout()
    end

    local function showLine(newLine)
        line = newLine
        slider:SetValue(line)
        describe()
    end

    local function showKey(newPosition)
        showAll = false
        position = math.max(1, math.min(KEYS_PER_HALF, newPosition))
        fit()
        describe()
    end

    local function showEveryKey()
        showAll = true
        fit()
        describe()
    end

    local viewRow = wx.wxBoxSizer(wx.wxHORIZONTAL)
    viewRow:Add(title, 1, wx.wxALIGN_CENTER_VERTICAL)
    button(viewRow, "< Key", function() showKey(position - 1) end)
    button(viewRow, "Key >", function() showKey(position + 1) end)
    button(viewRow, "All keys", showEveryKey)
    viewRow:AddSpacer(16)
    for _, view in ipairs(VIEWS) do
        button(viewRow, view.label, function()
            turn, tilt = view.turn, view.tilt
            fit()
        end)
    end
    viewRow:AddSpacer(16)
    button(viewRow, "+", function() scale = scale * 1.4 end)
    button(viewRow, "-", function() scale = scale / 1.4 end)

    local layerRow = wx.wxWrapSizer(wx.wxHORIZONTAL)
    local function layerBox(id, label, color)
        local swatch = wx.wxPanel(body, wx.wxID_ANY, wx.wxDefaultPosition, wx.wxSize(12, 12))
        swatch:SetBackgroundColour(wx.wxColour(color))
        local control = wx.wxCheckBox(body, wx.wxID_ANY, label)
        control:SetValue(layers[id])
        local pair = wx.wxBoxSizer(wx.wxHORIZONTAL)     -- so a line break can't come between them
        pair:Add(swatch, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxRIGHT, 4)
        pair:Add(control, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxRIGHT, 10)
        layerRow:Add(pair)
        body:Connect(control:GetId(), wx.wxEVT_COMMAND_CHECKBOX_CLICKED, function()
            layers[id] = control:GetValue()
            redraw()
        end)
    end
    layerBox("keytop", "Keytop", "#FAF8F0")
    layerBox("probe", "Probed points", PROBE_COLOR)
    for _, tool in ipairs({17, 19, 14, 16, 13, 11, 12, 18}) do
        layerBox(tool, TOOLS[tool].label, TOOLS[tool].color)
    end
    layerBox("rapids", "Rapids", RAPID_COLOR)

    local stepRow = wx.wxBoxSizer(wx.wxHORIZONTAL)
    stepRow:Add(slider, 1, wx.wxALIGN_CENTER_VERTICAL)
    progress:SetMinSize(wx.wxSize(200, -1))
    stepRow:Add(progress, 0, wx.wxALIGN_CENTER_VERTICAL + wx.wxLEFT, 8)

    local column = wx.wxBoxSizer(wx.wxVERTICAL)
    column:Add(viewRow, 0, wx.wxEXPAND + wx.wxALL, 8)
    column:Add(layerRow, 0, wx.wxEXPAND + wx.wxLEFT + wx.wxRIGHT + wx.wxBOTTOM, 8)
    column:Add(canvas, 1, wx.wxEXPAND)
    column:Add(stepRow, 0, wx.wxEXPAND + wx.wxALL, 8)
    body:SetSizer(column)

    -- ----- Events -----

    canvas:Connect(wx.wxEVT_PAINT, function()
        local size = canvas:GetClientSize()
        local w, h = math.max(1, size:GetWidth()), math.max(1, size:GetHeight())
        if not picture or picture:GetWidth() ~= w or picture:GetHeight() ~= h then
            picture = wx.wxBitmap(w, h)
            pictureIsOld = true
        end
        local memory = wx.wxMemoryDC()
        memory:SelectObject(picture)
        if pictureIsOld then
            paint(memory)
            pictureIsOld = false
        end
        local dc = wx.wxPaintDC(canvas)
        dc:Blit(0, 0, w, h, memory, 0, 0)
        dc:delete()
        memory:SelectObject(wx.wxNullBitmap)
        memory:delete()
    end)

    canvas:Connect(wx.wxEVT_SIZE, function(event)
        fit()
        redraw()
        event:Skip()
    end)

    local lastX, lastY = 0, 0
    local function startDrag(event)
        lastX, lastY = event:GetX(), event:GetY()
        event:Skip()
    end
    canvas:Connect(wx.wxEVT_LEFT_DOWN, startDrag)
    canvas:Connect(wx.wxEVT_RIGHT_DOWN, startDrag)

    canvas:Connect(wx.wxEVT_MOTION, function(event)
        local dx, dy = event:GetX() - lastX, event:GetY() - lastY
        if event:LeftIsDown() then
            turn = turn - dx * 0.4
            tilt = math.max(0, math.min(90, tilt + dy * 0.4))
        elseif event:RightIsDown() then
            target.x = target.x - (dx * right[1] - dy * up[1]) / scale
            target.y = target.y - (dx * right[2] - dy * up[2]) / scale
            target.z = target.z + dy * up[3] / scale
        else
            return
        end
        lastX, lastY = event:GetX(), event:GetY()
        redraw()
    end)

    canvas:Connect(wx.wxEVT_MOUSEWHEEL, function(event)
        scale = scale * (event:GetWheelRotation() > 0 and 1.2 or 1 / 1.2)
        redraw()
    end)

    body:Connect(slider:GetId(), wx.wxEVT_COMMAND_SLIDER_UPDATED, function()
        showLine(slider:GetValue())
        redraw()
    end)

    -- While the half is being shaped, the slider follows the machine
    local timer = wx.wxTimer(frame)
    frame:Connect(wx.wxEVT_TIMER, function()
        local running = half.toolpath and ToolpathView.runningLine()
        if running then
            running = math.min(running, half.toolpath.lineCount)
            if running ~= line then
                showLine(running)
                redraw()
            end
        end
    end)

    frame:Connect(wx.wxEVT_CLOSE_WINDOW, function()
        open = false
        timer:Stop()
        frame:Hide()
        wx.wxGetTopLevelParent(parent):Raise()      -- else Mach4 ignores the next click
        frame:Destroy()
    end)

    -- ----- What the Key Cutting tab uses -----

    local view = {}

    function view.isOpen()
        return open
    end

    local function takeHalf(newHalf)
        local isNewToolpath = line == 0 or half.toolpath ~= newHalf.toolpath
        half = newHalf
        if isNewToolpath then
            local lineCount = half.toolpath and half.toolpath.lineCount or 2
            slider:SetRange(1, lineCount)
            showLine(lineCount)
        end
    end

    function view.show(newHalf, newPosition)
        takeHalf(newHalf)
        showKey(newPosition)
        redraw()
        frame:Raise()
    end

    function view.update(newHalf)
        if newHalf.folder ~= half.folder then return end
        takeHalf(newHalf)
        redraw()
    end

    view.show(firstHalf, firstPosition)
    if ToolpathView.runningLine() then showEveryKey() end   -- so the cutter is in sight
    frame:CentreOnScreen()
    frame:Show(true)
    timer:Start(FOLLOW_MS)
    return view
end

return ToolpathView
